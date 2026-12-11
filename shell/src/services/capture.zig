// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Window thumbnails through wl_shm and hyprland-toplevel-export-v1, or
//! ext-image-copy-capture-v1 when the Hyprland protocol is absent. A request
//! names a window by its address and a largest thumbnail size in device pixels.
//! Hyprland: the handle is the low 32 bits of the address ("0x..."). ext: the
//! driver gives the handle (api.Header.toplevelHandle); other drivers get no
//! thumbnail. The compositor copies the window into a memfd buffer; on "ready" the pixels
//! are box-filtered down to the thumbnail size and kept as premultiplied
//! rgba8 until the caller uploads them (take, then done). At most two
//! captures run at the same time (a full window buffer can be large); the
//! others wait in a queue. A failed capture keeps no thumbnail. A capture
//! with no result after stall_ms fails, so a lost frame does not block the queue.
//! Hyprland gives no frame for a window outside its monitor, so such a window
//! gets no capture. The preview then shows the cached thumbnail.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const loop_mod = @import("../core/loop.zig");
const timer_mod = @import("../core/timer.zig");
const comp_mod = @import("../compositor/api.zig");
const Shell = @import("../shell.zig").Shell;
const built = @import("build_options");
const hyprland_built = built.hyprland;
/// The drivers with window handles for ext-image-copy-capture-v1.
const ext_built = built.cosmic or built.umbriel;

const max_jobs = 2;
const max_queue = 64;
const max_thumbs = 64;
/// The limit of the cached (uploaded) thumbnail pixels in bytes.
const max_kept_bytes: usize = 4 << 20;
const max_work = 8;
/// The largest width and height of a window frame in pixels.
const max_side: u32 = 16384;
/// A capture with no ready or failed event after this time fails.
const stall_ms: u64 = 1000;

pub const Address = struct {
    bytes: [32]u8 = undefined,
    len: u8 = 0,

    pub fn from(text: []const u8) Address {
        var a: Address = .{};
        a.len = @intCast(@min(text.len, a.bytes.len));
        @memcpy(a.bytes[0..a.len], text[0..a.len]);
        return a;
    }

    pub fn slice(a: *const Address) []const u8 {
        return a.bytes[0..a.len];
    }

    pub fn eql(a: *const Address, text: []const u8) bool {
        return std.mem.eql(u8, a.slice(), text);
    }
};

/// The toplevel handle of a window address: the low 32 bits of the
/// hexadecimal address of hyprctl clients.
pub fn handleOf(address: []const u8) ?u32 {
    const digits = if (std.mem.startsWith(u8, address, "0x")) address[2..] else address;
    const value = std.fmt.parseInt(u64, digits, 16) catch return null;
    return @truncate(value);
}

/// True when the window is fully outside its monitor. Hyprland copies a window
/// frame only when the window touches its monitor, so the frame never comes.
/// Example: a window of the scrolling layout outside the screen.
fn offScreen(snap: comp_mod.Snapshot, address: []const u8) bool {
    const cl = for (snap.clients) |cl| {
        if (std.mem.eql(u8, cl.address, address)) break cl;
    } else return false;
    const m = for (snap.monitors) |m| {
        if (m.id == cl.monitor) break m;
    } else return false;
    return !touches(cl.at, cl.size, m);
}

/// True when the window box (logical pixels) and the monitor box overlap.
fn touches(at: [2]i64, size: [2]i64, m: comp_mod.MonitorRow) bool {
    const ms = m.logicalSize();
    const x: f32 = @floatFromInt(at[0]);
    const y: f32 = @floatFromInt(at[1]);
    const mx: f32 = @floatFromInt(m.x);
    const my: f32 = @floatFromInt(m.y);
    return x < mx + ms[0] and x + @as(f32, @floatFromInt(size[0])) > mx and
        y < my + ms[1] and y + @as(f32, @floatFromInt(size[1])) > my;
}

pub const Thumb = struct {
    address: Address = .{},
    width: u32 = 0,
    height: u32 = 0,
    /// Premultiplied rgba8 pixels. They stay after the upload, as the cached thumbnail.
    pixels: ?[]u8 = null,
    /// True until a caller uploads the pixels (see done).
    fresh: bool = false,
    /// The clock at the last capture or use.
    used: u64 = 0,
    /// Counts the captures of this address.
    serial: u32 = 0,
};

const Request = struct { address: Address, max: [2]u32 };

const Job = struct {
    cap: *Capture = undefined,
    used: bool = false,
    request: Request = undefined,
    frame: ?*c.struct_hyprland_toplevel_export_frame_v1 = null,
    source: ?*c.struct_ext_image_capture_source_v1 = null,
    session: ?*c.struct_ext_image_copy_capture_session_v1 = null,
    ext_frame: ?*c.struct_ext_image_copy_capture_frame_v1 = null,
    buffer: ?*c.struct_wl_buffer = null,
    map: ?[*]u8 = null,
    size: usize = 0,
    format: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    stride: u32 = 0,
    shm_ok: bool = false,
    y_invert: bool = false,
    /// The monotonic clock at the start of the capture.
    started_ns: u64 = 0,
};

const Work = struct {
    address: Address = .{},
    max: [2]u32 = .{ 1, 1 },
    map: ?[*]u8 = null,
    size: usize = 0,
    format: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    stride: u32 = 0,
    y_invert: bool = false,
    epoch: u32 = 0,
    out_pixels: ?[]u8 = null,
    out_w: u32 = 0,
    out_h: u32 = 0,
};

pub const Capture = struct {
    gpa: std.mem.Allocator,
    shm: ?*c.struct_wl_shm = null,
    manager: ?*c.struct_hyprland_toplevel_export_manager_v1 = null,
    /// The globals of ext-image-copy-capture-v1 (used without "manager").
    sources: ?*c.struct_ext_foreign_toplevel_image_capture_source_manager_v1 = null,
    copier: ?*c.struct_ext_image_copy_capture_manager_v1 = null,
    jobs: [max_jobs]Job = @splat(.{}),
    queue: [max_queue]Request = undefined,
    queue_n: usize = 0,
    thumbs: [max_thumbs]Thumb = @splat(.{}),
    thumb_n: usize = 0,
    /// The clock of the thumbnail use (see Thumb.used).
    clock: u64 = 0,
    /// Optional off-main-thread downscale worker (attached via attachLoop).
    loop: ?*loop_mod.Loop = null,
    efd: i32 = -1,
    handler: loop_mod.Handler = undefined,
    epoch: u32 = 1,
    pending: [max_work]Work = @splat(.{}),
    pending_n: usize = 0,
    active: [max_work]Work = @splat(.{}),
    active_n: usize = 0,
    worker: ?std.Thread = null,
    /// Fails the captures that run for longer than stall_ms (attached via attachLoop).
    stall: timer_mod.Timer = .{},
    /// Called after a capture ended (ready or failed).
    notify_context: ?*anyopaque = null,
    notify: ?*const fn (context: *anyopaque) void = null,
    captured: u32 = 0,
    failed: u32 = 0,

    pub fn init(gpa: std.mem.Allocator) Capture {
        return .{ .gpa = gpa };
    }

    pub fn attachLoop(
        cap: *Capture,
        lp: *loop_mod.Loop,
        ctx: *anyopaque,
        cb: *const fn (context: *anyopaque) void,
    ) void {
        cap.notify_context = ctx;
        cap.notify = cb;
        if (cap.efd >= 0) return;
        const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) return;
        cap.efd = @intCast(rc);
        cap.loop = lp;
        cap.handler = .{ .context = cap, .ready = onWorkerDone };
        lp.add(cap.efd, linux.EPOLL.IN, &cap.handler) catch {
            _ = linux.close(cap.efd);
            cap.efd = -1;
            cap.loop = null;
            return;
        };
        cap.stall.init(lp, cap, onStall) catch {};
    }

    pub fn deinit(cap: *Capture) void {
        cap.clear();
        while (cap.thumb_n > 0) cap.drop(cap.thumb_n - 1);
        if (cap.efd >= 0) {
            if (cap.loop) |lp| {
                lp.remove(cap.efd);
                cap.stall.deinit(lp);
            }
            _ = linux.close(cap.efd);
            cap.efd = -1;
            cap.loop = null;
        }
        if (hyprland_built) if (cap.manager) |m| c.hyprland_toplevel_export_manager_v1_destroy(m);
        if (cap.shm) |s| c.wl_shm_destroy(s);
        if (ext_built) if (cap.sources) |m| {
            c.ext_foreign_toplevel_image_capture_source_manager_v1_destroy(m);
        };
        if (ext_built) if (cap.copier) |m| c.ext_image_copy_capture_manager_v1_destroy(m);
        cap.manager = null;
        cap.shm = null;
        cap.sources = null;
        cap.copier = null;
    }

    /// Registry globals: wl_shm, hyprland_toplevel_export_manager_v1 and the
    /// two managers of ext-image-copy-capture-v1.
    pub fn bind(cap: *Capture, registry: ?*c.struct_wl_registry, name: u32, id: []const u8) bool {
        if (std.mem.eql(u8, id, "wl_shm") and cap.shm == null) {
            cap.shm = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_shm_interface, 1));
            return true;
        }
        if (ext_built) if (cap.bindExt(registry, name, id)) return true;
        if (!hyprland_built) return false;
        if (std.mem.eql(u8, id, "hyprland_toplevel_export_manager_v1") and cap.manager == null) {
            cap.manager = @ptrCast(c.wl_registry_bind(registry, name, &c.hyprland_toplevel_export_manager_v1_interface, 1));
            return true;
        }
        return false;
    }

    fn bindExt(cap: *Capture, registry: ?*c.struct_wl_registry, name: u32, id: []const u8) bool {
        if (std.mem.eql(u8, id, "ext_image_copy_capture_manager_v1")) {
            const i = &c.ext_image_copy_capture_manager_v1_interface;
            if (cap.copier == null) cap.copier = @ptrCast(c.wl_registry_bind(registry, name, i, 1));
            return true;
        }
        if (std.mem.eql(u8, id, "ext_foreign_toplevel_image_capture_source_manager_v1")) {
            const i = &c.ext_foreign_toplevel_image_capture_source_manager_v1_interface;
            if (cap.sources == null)
                cap.sources = @ptrCast(c.wl_registry_bind(registry, name, i, 1));
            return true;
        }
        return false;
    }

    pub fn available(cap: *const Capture) bool {
        const ext = cap.sources != null and cap.copier != null;
        return cap.shm != null and (cap.manager != null or ext);
    }

    /// Capture this window once (or upgrade the requested max size if already
    /// queued or running so moving a card to the front always gets full detail).
    pub fn request(cap: *Capture, address: []const u8, max_w: u32, max_h: u32) void {
        if (!cap.available() or address.len == 0) return;
        const mw = @max(1, max_w);
        const mh = @max(1, max_h);
        for (&cap.jobs) |*j| if (j.used and j.request.address.eql(address)) {
            j.request.max[0] = @max(j.request.max[0], mw);
            j.request.max[1] = @max(j.request.max[1], mh);
            return;
        };
        for (cap.queue[0..cap.queue_n]) |*q| if (q.address.eql(address)) {
            q.max[0] = @max(q.max[0], mw);
            q.max[1] = @max(q.max[1], mh);
            return;
        };
        if (cap.queue_n == max_queue) return;
        cap.queue[cap.queue_n] = .{ .address = .from(address), .max = .{ mw, mh } };
        cap.queue_n += 1;
        cap.pump();
    }

    /// Stop every capture. The thumbnails stay as cached thumbnails.
    pub fn clear(cap: *Capture) void {
        cap.epoch +%= 1;
        cap.queue_n = 0;
        for (&cap.jobs) |*j| if (j.used) cap.finish(j);
        cap.stall.cancel();
        for (cap.pending[0..cap.pending_n]) |*w| {
            if (w.map) |m| _ = linux.munmap(m, w.size);
            w.* = .{};
        }
        cap.pending_n = 0;
        if (cap.worker) |th| {
            th.join();
            cap.worker = null;
            if (cap.efd >= 0) {
                var cnt: u64 = 0;
                _ = linux.read(cap.efd, std.mem.asBytes(&cnt).ptr, 8);
            }
            for (cap.active[0..cap.active_n]) |*w| {
                if (w.out_pixels) |p| cap.gpa.free(p);
                w.* = .{};
            }
            cap.active_n = 0;
        }
        for (cap.thumbs[0..cap.thumb_n]) |*t| t.fresh = false;
        cap.trim();
    }

    /// The thumbnail of a window with pixels waiting for upload.
    pub fn take(cap: *Capture, address: []const u8) ?*Thumb {
        const t = cap.find(address) orelse return null;
        return if (t.fresh) t else null;
    }

    /// The caller has uploaded the pixels of take. The pixels stay as the cached thumbnail.
    /// The pointer `t` is not valid after this call.
    pub fn done(cap: *Capture, t: *Thumb) void {
        if (!t.fresh) return;
        t.fresh = false;
        cap.trim();
    }

    /// The last thumbnail of a window, also after its upload. The call marks it as used.
    pub fn cached(cap: *Capture, address: []const u8) ?*Thumb {
        const t = cap.find(address) orelse return null;
        if (t.pixels == null) return null;
        cap.clock += 1;
        t.used = cap.clock;
        return t;
    }

    /// Drop the thumbnails of closed windows. Each item of `alive` has an address.
    pub fn prune(cap: *Capture, alive: anytype) void {
        var i: usize = 0;
        while (i < cap.thumb_n) {
            const open = for (alive) |a| {
                if (cap.thumbs[i].address.eql(a.address)) break true;
            } else false;
            if (open) i += 1 else cap.drop(i);
        }
    }

    /// Drop the uploaded thumbnails with the oldest use until they fit max_kept_bytes.
    fn trim(cap: *Capture) void {
        while (true) {
            var bytes: usize = 0;
            for (cap.thumbs[0..cap.thumb_n]) |t| {
                if (!t.fresh) if (t.pixels) |p| {
                    bytes += p.len;
                };
            }
            if (bytes <= max_kept_bytes) return;
            cap.drop(cap.oldestKept() orelse return);
        }
    }

    /// The uploaded thumbnail with the oldest use. Null when all thumbnails wait for upload.
    fn oldestKept(cap: *const Capture) ?usize {
        var best: ?usize = null;
        for (cap.thumbs[0..cap.thumb_n], 0..) |t, i| {
            if (t.fresh) continue;
            if (best == null or t.used < cap.thumbs[best.?].used) best = i;
        }
        return best;
    }

    fn drop(cap: *Capture, i: usize) void {
        if (cap.thumbs[i].pixels) |p| cap.gpa.free(p);
        cap.thumb_n -= 1;
        cap.thumbs[i] = cap.thumbs[cap.thumb_n];
        cap.thumbs[cap.thumb_n] = .{};
    }

    pub fn busy(cap: *const Capture, address: []const u8) bool {
        for (&cap.jobs) |*j| if (j.used and j.request.address.eql(address)) return true;
        for (cap.queue[0..cap.queue_n]) |q| if (q.address.eql(address)) return true;
        for (cap.pending[0..cap.pending_n]) |w| if (w.address.eql(address)) return true;
        for (cap.active[0..cap.active_n]) |w| if (w.address.eql(address)) return true;
        return false;
    }

    fn find(cap: *Capture, address: []const u8) ?*Thumb {
        for (cap.thumbs[0..cap.thumb_n]) |*t| if (t.address.eql(address)) return t;
        return null;
    }

    fn pump(cap: *Capture) void {
        if (!cap.available()) return;
        for (&cap.jobs) |*j| {
            if (j.used) continue;
            if (cap.queue_n == 0) break;
            const req = cap.queue[0];
            const n = cap.queue_n;
            std.mem.copyForwards(Request, cap.queue[0 .. n - 1], cap.queue[1..n]);
            cap.queue_n -= 1;
            j.* = .{ .cap = cap, .used = true, .request = req, .started_ns = loop_mod.nowNs() };
            if (!cap.start(j)) j.* = .{};
        }
        cap.armStall();
    }

    /// Set the stall timer to the time limit of the oldest running capture.
    fn armStall(cap: *Capture) void {
        const now = loop_mod.nowNs();
        var wait: ?u64 = null;
        for (cap.jobs) |j| {
            if (!j.used) continue;
            const left = stall_ms -| (now -| j.started_ns) / std.time.ns_per_ms;
            wait = @min(wait orelse left, left);
        }
        if (wait) |ms| cap.stall.after(@max(1, ms)) else cap.stall.cancel();
    }

    /// The stall timer fired. Fail the captures that are older than stall_ms.
    fn onStall(context: *anyopaque) void {
        const cap: *Capture = @ptrCast(@alignCast(context));
        const now = loop_mod.nowNs();
        for (&cap.jobs) |*j| {
            if (j.used and now -| j.started_ns >= stall_ms * std.time.ns_per_ms) cap.end(j, false);
        }
        cap.armStall();
    }

    /// Start the capture of a job. False: the window has no handle.
    fn start(cap: *Capture, j: *Job) bool {
        const address = j.request.address.slice();
        if (hyprland_built) if (cap.manager) |manager| {
            const handle = handleOf(address) orelse return false;
            const sh: *Shell = @fieldParentPtr("capture", cap);
            if (offScreen(sh.comp.snapshot, address)) return false;
            j.frame = c.hyprland_toplevel_export_manager_v1_capture_toplevel(manager, 0, handle);
            const f = j.frame orelse {
                cap.end(j, false);
                return true;
            };
            _ = c.hyprland_toplevel_export_frame_v1_add_listener(f, &frame_listener, j);
            return true;
        };
        if (!ext_built) return false;
        const sh: *Shell = @fieldParentPtr("capture", cap);
        const handle = sh.comp.toplevelHandle(address) orelse return false;
        const create = c.ext_foreign_toplevel_image_capture_source_manager_v1_create_source;
        j.source = create(cap.sources, handle);
        j.session = c.ext_image_copy_capture_manager_v1_create_session(cap.copier, j.source, 0);
        const s = j.session orelse {
            cap.end(j, false);
            return true;
        };
        _ = c.ext_image_copy_capture_session_v1_add_listener(s, &session_listener, j);
        return true;
    }

    fn finish(cap: *Capture, j: *Job) void {
        _ = cap;
        if (hyprland_built) if (j.frame) |f| c.hyprland_toplevel_export_frame_v1_destroy(f);
        if (ext_built) {
            if (j.ext_frame) |f| c.ext_image_copy_capture_frame_v1_destroy(f);
            if (j.session) |s| c.ext_image_copy_capture_session_v1_destroy(s);
            if (j.source) |s| c.ext_image_capture_source_v1_destroy(s);
        }
        if (j.buffer) |b| c.wl_buffer_destroy(b);
        if (j.map) |m| _ = linux.munmap(m, j.size);
        j.* = .{};
    }

    /// A capture ended: offload downscale off the main thread when a loop is attached.
    fn end(cap: *Capture, j: *Job, ok: bool) void {
        if (ok and cap.efd >= 0 and j.map != null) {
            cap.enqueueWork(j);
            cap.finish(j);
            cap.pump();
            cap.spawnWorkerIfIdle();
            return;
        }
        if (ok) cap.keep(j) else cap.failed += 1;
        cap.finish(j);
        cap.pump();
        if (cap.notify) |f| f(cap.notify_context.?);
    }

    fn enqueueWork(cap: *Capture, j: *Job) void {
        const map = j.map orelse return;
        const item: Work = .{
            .address = j.request.address,
            .max = j.request.max,
            .map = map,
            .size = j.size,
            .format = j.format,
            .width = j.width,
            .height = j.height,
            .stride = j.stride,
            .y_invert = j.y_invert,
            .epoch = cap.epoch,
        };
        for (cap.pending[0..cap.pending_n]) |*old| {
            if (old.address.eql(j.request.address.slice())) {
                if (old.map) |om| _ = linux.munmap(om, old.size);
                var merged = item;
                merged.max[0] = @max(merged.max[0], old.max[0]);
                merged.max[1] = @max(merged.max[1], old.max[1]);
                old.* = merged;
                j.map = null;
                return;
            }
        }
        if (cap.pending_n < max_work) {
            cap.pending[cap.pending_n] = item;
            cap.pending_n += 1;
            j.map = null;
            return;
        }
        // Fallback when ring is saturated: downscale synchronously.
        cap.keep(j);
    }

    fn spawnWorkerIfIdle(cap: *Capture) void {
        if (cap.worker != null or cap.pending_n == 0) return;
        for (0..cap.pending_n) |k| {
            cap.active[k] = cap.pending[k];
            cap.pending[k] = .{};
        }
        cap.active_n = cap.pending_n;
        cap.pending_n = 0;
        cap.worker = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, workerMain, .{cap}) catch {
            for (cap.active[0..cap.active_n]) |*w| processWork(cap.gpa, w);
            cap.harvestActive();
            return;
        };
    }

    fn installThumb(cap: *Capture, addr: Address, pixels: []u8, width: u32, height: u32) void {
        const t = cap.find(addr.slice()) orelse blk: {
            if (cap.thumb_n == max_thumbs) cap.drop(cap.oldestKept() orelse {
                cap.gpa.free(pixels);
                return;
            });
            cap.thumbs[cap.thumb_n] = .{ .address = addr };
            cap.thumb_n += 1;
            break :blk &cap.thumbs[cap.thumb_n - 1];
        };
        if (t.pixels) |old| cap.gpa.free(old);
        t.pixels = pixels;
        t.width = width;
        t.height = height;
        t.serial +%= 1;
        t.fresh = true;
        cap.clock += 1;
        t.used = cap.clock;
        cap.captured += 1;
    }

    fn harvestActive(cap: *Capture) void {
        for (cap.active[0..cap.active_n]) |*w| {
            if (w.out_pixels) |px| {
                if (w.epoch == cap.epoch) {
                    cap.installThumb(w.address, px, w.out_w, w.out_h);
                } else {
                    cap.gpa.free(px);
                }
            }
            w.* = .{};
        }
        cap.active_n = 0;
    }

    fn keep(cap: *Capture, j: *Job) void {
        const map = j.map orelse return;
        const fit = fitSize(j.width, j.height, j.request.max[0], j.request.max[1]);
        const pixels = cap.gpa.alloc(u8, @as(usize, fit[0]) * fit[1] * 4) catch return;
        downscale(
            map[0..j.size],
            j.format,
            j.width,
            j.height,
            j.stride,
            j.y_invert,
            pixels,
            fit[0],
            fit[1],
        );
        cap.installThumb(j.request.address, pixels, fit[0], fit[1]);
    }
};

fn processWork(gpa: std.mem.Allocator, w: *Work) void {
    const map = w.map orelse return;
    defer {
        _ = linux.munmap(map, w.size);
        w.map = null;
    }
    const fit = fitSize(w.width, w.height, w.max[0], w.max[1]);
    const pixels = gpa.alloc(u8, @as(usize, fit[0]) * fit[1] * 4) catch return;
    downscale(
        map[0..w.size],
        w.format,
        w.width,
        w.height,
        w.stride,
        w.y_invert,
        pixels,
        fit[0],
        fit[1],
    );
    w.out_pixels = pixels;
    w.out_w = fit[0];
    w.out_h = fit[1];
}

fn workerMain(cap: *Capture) void {
    for (cap.active[0..cap.active_n]) |*w| processWork(cap.gpa, w);
    const one: u64 = 1;
    _ = linux.write(cap.efd, std.mem.asBytes(&one).ptr, 8);
}

fn onWorkerDone(context: *anyopaque, _: u32) void {
    const cap: *Capture = @ptrCast(@alignCast(context));
    var cnt: u64 = 0;
    _ = linux.read(cap.efd, std.mem.asBytes(&cnt).ptr, 8);
    if (cap.worker) |th| {
        th.join();
        cap.worker = null;
    }
    cap.harvestActive();
    cap.spawnWorkerIfIdle();
    if (cap.notify) |f| f(cap.notify_context.?);
}

/// The largest size with the aspect ratio of w x h inside max_w x max_h (no upscale).
pub fn fitSize(w: u32, h: u32, max_w: u32, max_h: u32) [2]u32 {
    if (w == 0 or h == 0) return .{ 1, 1 };
    const sx = @as(f32, @floatFromInt(max_w)) / @as(f32, @floatFromInt(w));
    const sy = @as(f32, @floatFromInt(max_h)) / @as(f32, @floatFromInt(h));
    const k = @min(1, @min(sx, sy));
    return .{
        @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(w)) * k)))),
        @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(h)) * k)))),
    };
}

pub fn supported(format: u32) bool {
    return switch (format) {
        c.WL_SHM_FORMAT_ARGB8888, c.WL_SHM_FORMAT_XRGB8888, c.WL_SHM_FORMAT_ABGR8888, c.WL_SHM_FORMAT_XBGR8888 => true,
        c.WL_SHM_FORMAT_ARGB2101010, c.WL_SHM_FORMAT_XRGB2101010, c.WL_SHM_FORMAT_ABGR2101010, c.WL_SHM_FORMAT_XBGR2101010 => true,
        else => false,
    };
}

/// One source pixel as premultiplied r, g, b, a.
fn texel(src: []const u8, at: usize, format: u32) [4]u32 {
    const p = src[at..][0..4];
    return switch (format) {
        c.WL_SHM_FORMAT_ARGB8888 => .{ p[2], p[1], p[0], p[3] },
        c.WL_SHM_FORMAT_XRGB8888 => .{ p[2], p[1], p[0], 255 },
        c.WL_SHM_FORMAT_ABGR8888 => .{ p[0], p[1], p[2], p[3] },
        c.WL_SHM_FORMAT_XBGR8888 => .{ p[0], p[1], p[2], 255 },
        else => blk: {
            const v = std.mem.readInt(u32, p, .little);
            const hi = (v >> 20) & 0x3ff;
            const mid = (v >> 10) & 0x3ff;
            const lo = v & 0x3ff;
            const a: u32 = switch (format) {
                c.WL_SHM_FORMAT_ARGB2101010, c.WL_SHM_FORMAT_ABGR2101010 => (v >> 30) * 85,
                else => 255,
            };
            break :blk switch (format) {
                c.WL_SHM_FORMAT_ARGB2101010, c.WL_SHM_FORMAT_XRGB2101010 => .{ hi >> 2, mid >> 2, lo >> 2, a },
                else => .{ lo >> 2, mid >> 2, hi >> 2, a },
            };
        },
    };
}

fn readPx(comptime mode: u8, src: []const u8, at: usize, format: u32) [4]u32 {
    return switch (mode) {
        0 => .{ src[at + 2], src[at + 1], src[at], 255 },
        1 => .{ src[at + 2], src[at + 1], src[at], src[at + 3] },
        2 => .{ src[at], src[at + 1], src[at + 2], 255 },
        3 => .{ src[at], src[at + 1], src[at + 2], src[at + 3] },
        else => texel(src, at, format),
    };
}

fn downscaleMode(
    comptime mode: u8,
    src: []const u8,
    format: u32,
    w: u32,
    h: u32,
    stride: u32,
    y_invert: bool,
    out: []u8,
    tw: u32,
    th: u32,
) void {
    if (tw == w and th == h) {
        for (0..th) |ty| {
            const row = (if (y_invert) h - 1 - ty else ty) * stride;
            const out_row = ty * tw * 4;
            for (0..tw) |tx| {
                const v = readPx(mode, src, row + tx * 4, format);
                const o = out[out_row + tx * 4 ..][0..4];
                o.* = .{ @intCast(v[0]), @intCast(v[1]), @intCast(v[2]), @intCast(v[3]) };
            }
        }
        return;
    }
    if (tw * 2 >= w and th * 2 >= h) {
        const step_x: i64 = @divTrunc(@as(i64, w) << 16, tw);
        const step_y: i64 = @divTrunc(@as(i64, h) << 16, th);
        const max_x: i64 = @as(i64, w - 1) << 16;
        const max_y: i64 = @as(i64, h - 1) << 16;
        var fy: i64 = (step_y >> 1) - 32768;
        for (0..th) |ty| {
            const cy = std.math.clamp(fy, 0, max_y);
            const y0: usize = @intCast(cy >> 16);
            const y1: usize = @min(y0 + 1, h - 1);
            const wy1: u32 = @intCast(((cy & 0xFFFF) + 128) >> 8);
            const wy0: u32 = 256 - wy1;
            const r0 = (if (y_invert) h - 1 - y0 else y0) * stride;
            const r1 = (if (y_invert) h - 1 - y1 else y1) * stride;
            const out_row = ty * tw * 4;
            var fx: i64 = (step_x >> 1) - 32768;
            for (0..tw) |tx| {
                const cx = std.math.clamp(fx, 0, max_x);
                const x0: usize = @intCast(cx >> 16);
                const x1: usize = @min(x0 + 1, w - 1);
                const wx1: u32 = @intCast(((cx & 0xFFFF) + 128) >> 8);
                const wx0: u32 = 256 - wx1;
                const a = readPx(mode, src, r0 + x0 * 4, format);
                const b = readPx(mode, src, r0 + x1 * 4, format);
                const cc = readPx(mode, src, r1 + x0 * 4, format);
                const d = readPx(mode, src, r1 + x1 * 4, format);
                const o = out[out_row + tx * 4 ..][0..4];
                inline for (0..4) |k| {
                    const top = a[k] * wx0 + b[k] * wx1;
                    const bot = cc[k] * wx0 + d[k] * wx1;
                    o[k] = @intCast((top * wy0 + bot * wy1 + 32768) >> 16);
                }
                fx += step_x;
            }
            fy += step_y;
        }
        return;
    }
    const sx_n: usize = @min(4, @max(1, (w + tw - 1) / tw));
    const sy_n: usize = @min(4, @max(1, (h + th - 1) / th));
    const total: u32 = @intCast(sx_n * sy_n);
    const step_x: u64 = (@as(u64, w) << 16) / tw;
    const step_y: u64 = (@as(u64, h) << 16) / th;
    const sub_x: u64 = step_x / sx_n;
    const sub_y: u64 = step_y / sy_n;
    const half_x: u64 = sub_x >> 1;
    const half_y: u64 = sub_y >> 1;
    var y_base: u64 = 0;
    for (0..th) |ty| {
        const out_row = ty * tw * 4;
        var rows: [4]usize = undefined;
        var sy_fp = y_base + half_y;
        for (0..sy_n) |sy_i| {
            const sy: usize = @min(h - 1, @as(usize, @intCast(sy_fp >> 16)));
            rows[sy_i] = (if (y_invert) h - 1 - sy else sy) * stride;
            sy_fp += sub_y;
        }
        var x_base: u64 = 0;
        for (0..tw) |tx| {
            var sum: [4]u32 = @splat(0);
            var sx_fp = x_base + half_x;
            for (0..sx_n) |_| {
                const sx: usize = @min(w - 1, @as(usize, @intCast(sx_fp >> 16))) * 4;
                for (0..sy_n) |sy_i| {
                    const v = readPx(mode, src, rows[sy_i] + sx, format);
                    inline for (0..4) |k| sum[k] += v[k];
                }
                sx_fp += sub_x;
            }
            const o = out[out_row + tx * 4 ..][0..4];
            inline for (0..4) |k| o[k] = @intCast((sum[k] + total / 2) / total);
            x_base += step_x;
        }
        y_base += step_y;
    }
}

/// Smooth fixed-point downscale from shm frame to premultiplied rgba8 of tw x th.
pub fn downscale(
    src: []const u8,
    format: u32,
    w: u32,
    h: u32,
    stride: u32,
    y_invert: bool,
    out: []u8,
    tw: u32,
    th: u32,
) void {
    switch (format) {
        c.WL_SHM_FORMAT_XRGB8888 => downscaleMode(
            0,
            src,
            format,
            w,
            h,
            stride,
            y_invert,
            out,
            tw,
            th,
        ),
        c.WL_SHM_FORMAT_ARGB8888 => downscaleMode(
            1,
            src,
            format,
            w,
            h,
            stride,
            y_invert,
            out,
            tw,
            th,
        ),
        c.WL_SHM_FORMAT_XBGR8888 => downscaleMode(
            2,
            src,
            format,
            w,
            h,
            stride,
            y_invert,
            out,
            tw,
            th,
        ),
        c.WL_SHM_FORMAT_ABGR8888 => downscaleMode(
            3,
            src,
            format,
            w,
            h,
            stride,
            y_invert,
            out,
            tw,
            th,
        ),
        else => downscaleMode(
            4,
            src,
            format,
            w,
            h,
            stride,
            y_invert,
            out,
            tw,
            th,
        ),
    }
}

fn jobOf(data: ?*anyopaque) *Job {
    return @ptrCast(@alignCast(data.?));
}

const Frame = ?*c.struct_hyprland_toplevel_export_frame_v1;

fn onBuffer(data: ?*anyopaque, _: Frame, format: u32, width: u32, height: u32, stride: u32) callconv(.c) void {
    const j = jobOf(data);
    if (j.shm_ok or !supported(format) or bufferSize(width, height, stride) == null) return;
    if (stride < width * 4) return;
    j.* = .{ .cap = j.cap, .used = true, .request = j.request, .frame = j.frame, .format = format, .width = width, .height = height, .stride = stride, .shm_ok = true };
}

/// The bytes of a frame. null: the size is not usable. Hyprland gives a size of
/// almost 2^32 for a tiled window that is smaller than its borders.
fn bufferSize(width: u32, height: u32, stride: u32) ?usize {
    if (width == 0 or height == 0 or width > max_side or height > max_side) return null;
    const size = @as(usize, stride) * height;
    return if (size <= std.math.maxInt(i32)) size else null;
}

/// Make the shm buffer of a job: a memfd that stays mapped at j.map.
fn makeBuffer(j: *Job) error{NoBuffer}!void {
    const shm = j.cap.shm orelse return error.NoBuffer;
    if (!j.shm_ok) return error.NoBuffer;
    const size = bufferSize(j.width, j.height, j.stride) orelse return error.NoBuffer;
    const rc = linux.memfd_create("calico-capture", linux.MFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return error.NoBuffer;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    if (linux.errno(linux.ftruncate(fd, @intCast(size))) != .SUCCESS) return error.NoBuffer;
    const addr = linux.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
    if (linux.errno(addr) != .SUCCESS) return error.NoBuffer;
    j.map = @ptrFromInt(addr);
    j.size = size;
    const pool = c.wl_shm_create_pool(shm, fd, @intCast(size)) orelse return error.NoBuffer;
    const w: i32 = @intCast(j.width);
    const h: i32 = @intCast(j.height);
    j.buffer = c.wl_shm_pool_create_buffer(pool, 0, w, h, @intCast(j.stride), j.format);
    c.wl_shm_pool_destroy(pool);
    if (j.buffer == null) return error.NoBuffer;
}

fn onBufferDone(data: ?*anyopaque, frame: Frame) callconv(.c) void {
    const j = jobOf(data);
    makeBuffer(j) catch return j.cap.end(j, false);
    c.hyprland_toplevel_export_frame_v1_copy(frame, j.buffer, 1);
}

fn onDamage(_: ?*anyopaque, _: Frame, _: u32, _: u32, _: u32, _: u32) callconv(.c) void {}

fn onFlags(data: ?*anyopaque, _: Frame, flags: u32) callconv(.c) void {
    jobOf(data).y_invert = flags & c.HYPRLAND_TOPLEVEL_EXPORT_FRAME_V1_FLAGS_Y_INVERT != 0;
}

fn onReady(data: ?*anyopaque, _: Frame, _: u32, _: u32, _: u32) callconv(.c) void {
    const j = jobOf(data);
    j.cap.end(j, true);
}

fn onFailed(data: ?*anyopaque, _: Frame) callconv(.c) void {
    const j = jobOf(data);
    j.cap.end(j, false);
}

fn onDmabuf(_: ?*anyopaque, _: Frame, _: u32, _: u32, _: u32) callconv(.c) void {}

const frame_listener: c.struct_hyprland_toplevel_export_frame_v1_listener = .{
    .buffer = onBuffer,
    .damage = onDamage,
    .flags = onFlags,
    .ready = onReady,
    .failed = onFailed,
    .linux_dmabuf = onDmabuf,
    .buffer_done = onBufferDone,
};

// ext-image-copy-capture-v1: the session gives the buffer constraints, then
// "done". The shell makes the buffer and captures one frame into it.
const Session = ?*c.struct_ext_image_copy_capture_session_v1;
const ExtFrame = ?*c.struct_ext_image_copy_capture_frame_v1;

fn onExtSize(data: ?*anyopaque, _: Session, width: u32, height: u32) callconv(.c) void {
    const j = jobOf(data);
    j.width = width;
    j.height = height;
    j.stride = width *| 4;
}

fn onExtShm(data: ?*anyopaque, _: Session, format: u32) callconv(.c) void {
    const j = jobOf(data);
    if (j.shm_ok or !supported(format)) return;
    j.format = format;
    j.shm_ok = true;
}

fn onExtDevice(_: ?*anyopaque, _: Session, _: ?*c.struct_wl_array) callconv(.c) void {}

fn onExtDmabuf(_: ?*anyopaque, _: Session, _: u32, _: ?*c.struct_wl_array) callconv(.c) void {}

/// The constraints are complete. A later "done" (new constraints) changes nothing:
/// the frame then fails and the job ends.
fn onExtDone(data: ?*anyopaque, session: Session) callconv(.c) void {
    const j = jobOf(data);
    if (j.ext_frame != null) return;
    makeBuffer(j) catch return j.cap.end(j, false);
    const f = c.ext_image_copy_capture_session_v1_create_frame(session) orelse
        return j.cap.end(j, false);
    j.ext_frame = f;
    _ = c.ext_image_copy_capture_frame_v1_add_listener(f, &ext_frame_listener, j);
    c.ext_image_copy_capture_frame_v1_attach_buffer(f, j.buffer);
    c.ext_image_copy_capture_frame_v1_damage_buffer(f, 0, 0, @intCast(j.width), @intCast(j.height));
    c.ext_image_copy_capture_frame_v1_capture(f);
}

fn onExtStopped(data: ?*anyopaque, _: Session) callconv(.c) void {
    const j = jobOf(data);
    j.cap.end(j, false);
}

const session_listener: c.struct_ext_image_copy_capture_session_v1_listener = .{
    .buffer_size = onExtSize,
    .shm_format = onExtShm,
    .dmabuf_device = onExtDevice,
    .dmabuf_format = onExtDmabuf,
    .done = onExtDone,
    .stopped = onExtStopped,
};

fn onExtTransform(_: ?*anyopaque, _: ExtFrame, _: u32) callconv(.c) void {}

fn onExtDamage(_: ?*anyopaque, _: ExtFrame, _: i32, _: i32, _: i32, _: i32) callconv(.c) void {}

fn onExtTime(_: ?*anyopaque, _: ExtFrame, _: u32, _: u32, _: u32) callconv(.c) void {}

fn onExtReady(data: ?*anyopaque, _: ExtFrame) callconv(.c) void {
    const j = jobOf(data);
    j.cap.end(j, true);
}

fn onExtFailed(data: ?*anyopaque, _: ExtFrame, _: u32) callconv(.c) void {
    const j = jobOf(data);
    j.cap.end(j, false);
}

const ext_frame_listener: c.struct_ext_image_copy_capture_frame_v1_listener = .{
    .transform = onExtTransform,
    .damage = onExtDamage,
    .presentation_time = onExtTime,
    .ready = onExtReady,
    .failed = onExtFailed,
};

test "window handle is the low 32 bits of the address" {
    try std.testing.expectEqual(@as(?u32, 0xd161e7b0), handleOf("0x55d161e7b0"));
    try std.testing.expectEqual(@as(?u32, 3512854448), handleOf("d161e7b0"));
    try std.testing.expectEqual(@as(?u32, null), handleOf("0xzz"));
}

test "a window touches its monitor when a part of it is on the monitor" {
    const m: comp_mod.MonitorRow = .{ .x = 0, .y = 0, .width = 3840, .height = 2160, .scale = 2 };
    try std.testing.expect(touches(.{ 872, 11 }, .{ 1031, 1058 }, m));
    try std.testing.expect(touches(.{ -1028, 11 }, .{ 1031, 1058 }, m));
    try std.testing.expect(touches(.{ 1917, 11 }, .{ 1031, 1058 }, m));
    try std.testing.expect(!touches(.{ -1218, 11 }, .{ 1031, 1058 }, m));
    try std.testing.expect(!touches(.{ 2962, 11 }, .{ 1031, 1058 }, m));
    try std.testing.expect(!touches(.{ -1031, 11 }, .{ 1031, 1058 }, m));
    const right: comp_mod.MonitorRow = .{ .x = 1920, .y = 0, .width = 1920, .height = 1080 };
    try std.testing.expect(!touches(.{ 872, 11 }, .{ 1031, 1058 }, right));
    try std.testing.expect(touches(.{ 2962, 11 }, .{ 1031, 1058 }, right));
}

test "a frame with an unusable size has no buffer" {
    try std.testing.expectEqual(@as(?usize, 3840 * 4 * 2160), bufferSize(3840, 2160, 3840 * 4));
    try std.testing.expectEqual(@as(?usize, null), bufferSize(0, 100, 0));
    try std.testing.expectEqual(@as(?usize, null), bufferSize(0xFFFF_FFFB, 12, 0xFFFF_FFEC));
    try std.testing.expectEqual(@as(?usize, null), bufferSize(16, 0xFFFF_FFFB, 64));
}

test "thumbnail size keeps the aspect ratio" {
    try std.testing.expectEqual([2]u32{ 400, 225 }, fitSize(1920, 1080, 400, 260));
    try std.testing.expectEqual([2]u32{ 130, 260 }, fitSize(500, 1000, 400, 260));
    try std.testing.expectEqual([2]u32{ 100, 50 }, fitSize(100, 50, 400, 260));
}

test "downscale averages and flips" {
    // 2 x 2 XRGB8888: top row red, bottom row blue; to 1 x 2.
    const src = [_]u8{ 0, 0, 255, 0, 0, 0, 255, 0, 255, 0, 0, 0, 255, 0, 0, 0 };
    var out: [8]u8 = undefined;
    downscale(&src, c.WL_SHM_FORMAT_XRGB8888, 2, 2, 8, false, &out, 1, 2);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 0, 255, 255 }, &out);
    downscale(&src, c.WL_SHM_FORMAT_XRGB8888, 2, 2, 8, true, &out, 1, 2);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255, 255, 0, 0, 255 }, &out);
    var one: [4]u8 = undefined;
    downscale(&src, c.WL_SHM_FORMAT_XRGB8888, 2, 2, 8, false, &one, 1, 1);
    try std.testing.expectEqualSlices(u8, &.{ 128, 0, 128, 255 }, &one);
}

test "thumbnails stay after the upload, and prune drops closed windows" {
    const gpa = std.testing.allocator;
    var cap: Capture = .init(gpa);
    defer cap.deinit();
    const px = struct {
        fn of(len: usize) []u8 {
            const p = std.testing.allocator.alloc(u8, len) catch unreachable;
            @memset(p, 0);
            return p;
        }
    }.of;
    cap.installThumb(.from("0xa"), px(4), 1, 1);
    try std.testing.expect(cap.take("0xa") != null);
    cap.done(cap.take("0xa").?);
    try std.testing.expect(cap.take("0xa") == null);
    try std.testing.expectEqual(@as(u32, 1), cap.cached("0xa").?.width);
    // The uploaded thumbnail with the oldest use goes first.
    cap.installThumb(.from("0xb"), px(max_kept_bytes / 2), 1, 1);
    cap.done(cap.take("0xb").?);
    cap.installThumb(.from("0xc"), px(max_kept_bytes / 2), 1, 1);
    cap.done(cap.take("0xc").?);
    try std.testing.expect(cap.cached("0xa") == null);
    try std.testing.expect(cap.cached("0xb") != null);
    const Win = struct { address: []const u8 };
    cap.prune(&[_]Win{.{ .address = "0xc" }});
    try std.testing.expectEqual(@as(usize, 1), cap.thumb_n);
    try std.testing.expect(cap.cached("0xc") != null);
}
