// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//
// calico-iface-check: read-only interface checks for a private test compositor
// (WAYLAND_DISPLAY of a nested Hyprland). Each mode prints result lines.
//
// Usage:
//   calico-iface-check lock HOLD_MS
//       Lock the session (ext-session-lock-v1). Each lock surface gets a
//       single-pixel buffer (dark blue, wp_viewporter to full size) and a
//       subsurface with a 200x100 red shm buffer at 100,100. Prints
//       "locked" when the compositor confirms, holds HOLD_MS, then unlocks.
//   calico-iface-check dmabuf RENDER_NODE HOLD_MS
//       Read the default dmabuf feedback, allocate ARGB8888 buffers with GBM
//       on RENDER_NODE (one with the tiled modifiers of the main tranche, one
//       LINEAR), fill them on the CPU and show each on a layer surface
//       ("calico-dmabuf-check", 256x256 at 100,100 and 100,400).
//   calico-iface-check window TITLE HOLD_MS [MINIMIZE_MS]
//       Show an xdg_toplevel (shm, 400x300). With MINIMIZE_MS, the window
//       asks to be minimized (xdg_toplevel.set_minimized) after that time.
const std = @import("std");
const c = @import("c");
const linux = std.os.linux;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buffer: [1024]u8 = undefined;
    const s = std.fmt.bufPrint(&buffer, fmt ++ "\n", args) catch return;
    _ = linux.write(1, s.ptr, s.len);
}

fn nowMs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1000 + @as(u64, @intCast(ts.nsec)) / 1_000_000;
}

const LockOut = struct {
    state: *State = undefined,
    output: ?*c.struct_wl_output = null,
    surface: ?*c.struct_wl_surface = null,
    lock_surface: ?*c.struct_ext_session_lock_surface_v1 = null,
    viewport: ?*c.struct_wp_viewport = null,
    child: ?*c.struct_wl_surface = null,
    sub: ?*c.struct_wl_subsurface = null,
};

const State = struct {
    display: *c.struct_wl_display,
    compositor: ?*c.struct_wl_compositor = null,
    subcompositor: ?*c.struct_wl_subcompositor = null,
    shm: ?*c.struct_wl_shm = null,
    viewporter: ?*c.struct_wp_viewporter = null,
    pixels: ?*c.struct_wp_single_pixel_buffer_manager_v1 = null,
    lock_manager: ?*c.struct_ext_session_lock_manager_v1 = null,
    layer_shell: ?*c.struct_zwlr_layer_shell_v1 = null,
    dmabuf: ?*c.struct_zwp_linux_dmabuf_v1 = null,
    dmabuf_version: u32 = 0,
    wm: ?*c.struct_xdg_wm_base = null,
    outputs: [8]?*c.struct_wl_output = @splat(null),
    output_count: usize = 0,
    locked: bool = false,
    finished: bool = false,
    lock_outs: [8]LockOut = @splat(.{}),
    table: ?[*]const u8 = null,
    table_size: usize = 0,
    main_device: u64 = 0,
    tranche: u32 = 0,
    tranches_done: u32 = 0,
    feedback_done: bool = false,
    argb: [64]u64 = undefined,
    argb_n: usize = 0,
    formats_in_first: usize = 0,
    configured: bool = false,
    width: u32 = 0,
    height: u32 = 0,
    serial: u32 = 0,
    frame_done: bool = false,
    params_failed: bool = false,
    closed: bool = false,
};

fn self(data: ?*anyopaque) *State {
    return @ptrCast(@alignCast(data.?));
}

fn bind(r: ?*c.struct_wl_registry, name: u32, iface: *const c.struct_wl_interface, version: u32) ?*anyopaque {
    return c.wl_registry_bind(r, name, iface, version);
}

fn global(data: ?*anyopaque, r: ?*c.struct_wl_registry, name: u32, interface: [*c]const u8, version: u32) callconv(.c) void {
    const s = self(data);
    const id = std.mem.span(interface);
    const eql = std.mem.eql;
    if (eql(u8, id, "wl_compositor")) s.compositor = @ptrCast(bind(r, name, &c.wl_compositor_interface, @min(version, 4)));
    if (eql(u8, id, "wl_subcompositor")) s.subcompositor = @ptrCast(bind(r, name, &c.wl_subcompositor_interface, 1));
    if (eql(u8, id, "wl_shm")) s.shm = @ptrCast(bind(r, name, &c.wl_shm_interface, 1));
    if (eql(u8, id, "wp_viewporter")) s.viewporter = @ptrCast(bind(r, name, &c.wp_viewporter_interface, 1));
    if (eql(u8, id, "wp_single_pixel_buffer_manager_v1")) s.pixels = @ptrCast(bind(r, name, &c.wp_single_pixel_buffer_manager_v1_interface, 1));
    if (eql(u8, id, "ext_session_lock_manager_v1")) s.lock_manager = @ptrCast(bind(r, name, &c.ext_session_lock_manager_v1_interface, 1));
    if (eql(u8, id, "zwlr_layer_shell_v1")) s.layer_shell = @ptrCast(bind(r, name, &c.zwlr_layer_shell_v1_interface, @min(version, 4)));
    if (eql(u8, id, "xdg_wm_base")) {
        s.wm = @ptrCast(bind(r, name, &c.xdg_wm_base_interface, 1));
        _ = c.xdg_wm_base_add_listener(s.wm, &wm_listener, s);
    }
    if (eql(u8, id, "zwp_linux_dmabuf_v1")) {
        s.dmabuf_version = @min(version, 4);
        s.dmabuf = @ptrCast(bind(r, name, &c.zwp_linux_dmabuf_v1_interface, s.dmabuf_version));
    }
    if (eql(u8, id, "wl_output") and s.output_count < s.outputs.len) {
        s.outputs[s.output_count] = @ptrCast(bind(r, name, &c.wl_output_interface, 1));
        s.output_count += 1;
    }
}
fn globalRemove(_: ?*anyopaque, _: ?*c.struct_wl_registry, _: u32) callconv(.c) void {}
const registry_listener: c.struct_wl_registry_listener = .{ .global = global, .global_remove = globalRemove };

fn ping(_: ?*anyopaque, wm: ?*c.struct_xdg_wm_base, serial: u32) callconv(.c) void {
    c.xdg_wm_base_pong(wm, serial);
}
const wm_listener: c.struct_xdg_wm_base_listener = .{ .ping = ping };

/// Dispatch events for up to ms milliseconds, or until done() is true.
fn pump(s: *State, ms: u64, done: ?*const fn (*State) bool) bool {
    const end = nowMs() + ms;
    while (true) {
        if (done) |f| if (f(s)) return true;
        const now = nowMs();
        if (now >= end) return false;
        while (c.wl_display_prepare_read(s.display) != 0) _ = c.wl_display_dispatch_pending(s.display);
        _ = c.wl_display_flush(s.display);
        var fds = [_]c.struct_pollfd{.{ .fd = c.wl_display_get_fd(s.display), .events = c.POLLIN, .revents = 0 }};
        const n = c.poll(&fds, 1, @intCast(@min(end - now, 100)));
        if (n > 0) _ = c.wl_display_read_events(s.display) else c.wl_display_cancel_read(s.display);
        _ = c.wl_display_dispatch_pending(s.display);
        if (c.wl_display_get_error(s.display) != 0) {
            say("error: protocol error {d}", .{c.wl_display_get_error(s.display)});
            return false;
        }
    }
}

fn shmBuffer(s: *State, w: u32, h: u32, argb: u32) ?*c.struct_wl_buffer {
    const shm = s.shm orelse return null;
    const size: usize = @as(usize, w) * h * 4;
    const rc = linux.memfd_create("calico-iface-check", linux.MFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    if (linux.errno(linux.ftruncate(fd, @intCast(size))) != .SUCCESS) return null;
    const addr = linux.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
    if (linux.errno(addr) != .SUCCESS) return null;
    const pixels: [*]u32 = @ptrFromInt(addr);
    @memset(pixels[0 .. size / 4], argb);
    _ = linux.munmap(@ptrFromInt(addr), size);
    const pool = c.wl_shm_create_pool(shm, fd, @intCast(size)) orelse return null;
    defer c.wl_shm_pool_destroy(pool);
    return c.wl_shm_pool_create_buffer(pool, 0, @intCast(w), @intCast(h), @intCast(w * 4), c.WL_SHM_FORMAT_ARGB8888);
}

// --- lock ------------------------------------------------------------------

fn locked(data: ?*anyopaque, _: ?*c.struct_ext_session_lock_v1) callconv(.c) void {
    self(data).locked = true;
}
fn finished(data: ?*anyopaque, _: ?*c.struct_ext_session_lock_v1) callconv(.c) void {
    self(data).finished = true;
}
const lock_listener: c.struct_ext_session_lock_v1_listener = .{ .locked = locked, .finished = finished };

fn lockConfigure(data: ?*anyopaque, ls: ?*c.struct_ext_session_lock_surface_v1, serial: u32, w: u32, h: u32) callconv(.c) void {
    const o: *LockOut = @ptrCast(@alignCast(data.?));
    const s = o.state;
    c.ext_session_lock_surface_v1_ack_configure(ls, serial);
    say("lock-surface configure {d}x{d}", .{ w, h });
    const background = c.wp_single_pixel_buffer_manager_v1_create_u32_rgba_buffer(s.pixels, 0, 0, 0x80000000, 0xffffffff);
    if (o.viewport == null) o.viewport = c.wp_viewporter_get_viewport(s.viewporter, o.surface);
    c.wp_viewport_set_destination(o.viewport, @intCast(w), @intCast(h));
    c.wl_surface_attach(o.surface, background, 0, 0);
    c.wl_surface_damage(o.surface, 0, 0, @intCast(w), @intCast(h));
    if (o.child == null) {
        o.child = c.wl_compositor_create_surface(s.compositor);
        o.sub = c.wl_subcompositor_get_subsurface(s.subcompositor, o.child, o.surface);
        c.wl_subsurface_set_position(o.sub, 100, 100);
        c.wl_subsurface_set_desync(o.sub);
        const red = shmBuffer(s, 200, 100, 0xffff0000);
        c.wl_surface_attach(o.child, red, 0, 0);
        c.wl_surface_damage(o.child, 0, 0, 200, 100);
        c.wl_surface_commit(o.child);
    }
    c.wl_surface_commit(o.surface);
}
const lock_surface_listener: c.struct_ext_session_lock_surface_v1_listener = .{ .configure = lockConfigure };

fn isLocked(s: *State) bool {
    return s.locked or s.finished;
}

fn runLock(s: *State, hold_ms: u64) u8 {
    const manager = s.lock_manager orelse {
        say("result lock: no ext_session_lock_manager_v1", .{});
        return 1;
    };
    if (s.pixels == null or s.viewporter == null or s.subcompositor == null) {
        say("result lock: missing wp_single_pixel_buffer_manager_v1, wp_viewporter or wl_subcompositor", .{});
        return 1;
    }
    const lock = c.ext_session_lock_manager_v1_lock(manager);
    _ = c.ext_session_lock_v1_add_listener(lock, &lock_listener, s);
    for (s.outputs[0..s.output_count], 0..) |output, i| {
        const o = &s.lock_outs[i];
        o.* = .{ .state = s, .output = output };
        o.surface = c.wl_compositor_create_surface(s.compositor);
        o.lock_surface = c.ext_session_lock_v1_get_lock_surface(lock, o.surface, output);
        _ = c.ext_session_lock_surface_v1_add_listener(o.lock_surface, &lock_surface_listener, o);
    }
    const start = nowMs();
    _ = pump(s, 5000, isLocked);
    if (s.finished) {
        say("result lock: finished (the compositor denied the lock)", .{});
        return 1;
    }
    if (!s.locked) {
        say("result lock: no locked event in 5 s", .{});
        return 1;
    }
    say("locked after {d} ms; outputs={d}; subsurface=yes", .{ nowMs() - start, s.output_count });
    _ = pump(s, hold_ms, null);
    c.ext_session_lock_v1_unlock_and_destroy(lock);
    _ = c.wl_display_roundtrip(s.display);
    say("unlocked", .{});
    return 0;
}

// --- dmabuf ----------------------------------------------------------------

const ARGB8888: u32 = 0x34325241;
const LINEAR: u64 = 0;
const INVALID: u64 = 0x00ffffffffffffff;

fn fbDone(data: ?*anyopaque, _: ?*c.struct_zwp_linux_dmabuf_feedback_v1) callconv(.c) void {
    self(data).feedback_done = true;
}
fn fbTable(data: ?*anyopaque, _: ?*c.struct_zwp_linux_dmabuf_feedback_v1, fd: i32, size: u32) callconv(.c) void {
    const s = self(data);
    const addr = linux.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
    _ = linux.close(fd);
    if (linux.errno(addr) != .SUCCESS) return;
    s.table = @ptrFromInt(addr);
    s.table_size = size;
}
fn devOf(array: [*c]c.struct_wl_array) u64 {
    const a = array.*;
    if (a.size < 8) return 0;
    const p: *align(1) const u64 = @ptrCast(a.data);
    return p.*;
}
fn fbMain(data: ?*anyopaque, _: ?*c.struct_zwp_linux_dmabuf_feedback_v1, device: [*c]c.struct_wl_array) callconv(.c) void {
    self(data).main_device = devOf(device);
}
fn fbTrancheDone(data: ?*anyopaque, _: ?*c.struct_zwp_linux_dmabuf_feedback_v1) callconv(.c) void {
    self(data).tranches_done += 1;
}
fn fbTarget(data: ?*anyopaque, _: ?*c.struct_zwp_linux_dmabuf_feedback_v1, device: [*c]c.struct_wl_array) callconv(.c) void {
    const s = self(data);
    say("feedback tranche {d} target device {d}:{d}", .{ s.tranches_done, devMajor(devOf(device)), devMinor(devOf(device)) });
}
fn fbFormats(data: ?*anyopaque, _: ?*c.struct_zwp_linux_dmabuf_feedback_v1, indices: [*c]c.struct_wl_array) callconv(.c) void {
    const s = self(data);
    const table = s.table orelse return;
    const a = indices.*;
    const list: [*]align(1) const u16 = @ptrCast(a.data);
    const n = a.size / 2;
    if (s.tranches_done == 0) s.formats_in_first = n;
    for (list[0..n]) |index| {
        const at = @as(usize, index) * 16;
        if (at + 16 > s.table_size) continue;
        const format = std.mem.readInt(u32, table[at..][0..4], .little);
        const modifier = std.mem.readInt(u64, table[at + 8 ..][0..8], .little);
        if (s.tranches_done == 0 and format == ARGB8888 and s.argb_n < s.argb.len) {
            s.argb[s.argb_n] = modifier;
            s.argb_n += 1;
        }
    }
}
fn fbFlags(data: ?*anyopaque, _: ?*c.struct_zwp_linux_dmabuf_feedback_v1, flags: u32) callconv(.c) void {
    say("feedback tranche {d} flags {d}", .{ self(data).tranches_done, flags });
}
const feedback_listener: c.struct_zwp_linux_dmabuf_feedback_v1_listener = .{
    .done = fbDone,
    .format_table = fbTable,
    .main_device = fbMain,
    .tranche_done = fbTrancheDone,
    .tranche_target_device = fbTarget,
    .tranche_formats = fbFormats,
    .tranche_flags = fbFlags,
};

fn devMajor(d: u64) u64 {
    return ((d >> 8) & 0xfff) | ((d >> 32) & ~@as(u64, 0xfff));
}
fn devMinor(d: u64) u64 {
    return (d & 0xff) | ((d >> 12) & ~@as(u64, 0xff));
}

fn feedbackDone(s: *State) bool {
    return s.feedback_done;
}

fn layerConfigure(data: ?*anyopaque, l: ?*c.struct_zwlr_layer_surface_v1, serial: u32, w: u32, h: u32) callconv(.c) void {
    const s = self(data);
    c.zwlr_layer_surface_v1_ack_configure(l, serial);
    s.configured = true;
    s.width = w;
    s.height = h;
}
fn layerClosed(data: ?*anyopaque, _: ?*c.struct_zwlr_layer_surface_v1) callconv(.c) void {
    self(data).closed = true;
}
const layer_listener: c.struct_zwlr_layer_surface_v1_listener = .{ .configure = layerConfigure, .closed = layerClosed };

fn frameDone(data: ?*anyopaque, cb: ?*c.struct_wl_callback, _: u32) callconv(.c) void {
    self(data).frame_done = true;
    c.wl_callback_destroy(cb);
}
const frame_listener: c.struct_wl_callback_listener = .{ .done = frameDone };

fn paramsCreated(_: ?*anyopaque, _: ?*c.struct_zwp_linux_buffer_params_v1, _: ?*c.struct_wl_buffer) callconv(.c) void {}
fn paramsFailed(data: ?*anyopaque, _: ?*c.struct_zwp_linux_buffer_params_v1) callconv(.c) void {
    self(data).params_failed = true;
}
const params_listener: c.struct_zwp_linux_buffer_params_v1_listener = .{ .created = paramsCreated, .failed = paramsFailed };

fn isConfigured(s: *State) bool {
    return s.configured or s.closed;
}
fn isShown(s: *State) bool {
    return s.frame_done or s.params_failed;
}

fn showDmabuf(s: *State, gbm: *c.struct_gbm_device, label: []const u8, modifiers: []const u64, y: i32, color: u32) bool {
    const bo = c.gbm_bo_create_with_modifiers2(gbm, 256, 256, c.GBM_FORMAT_ARGB8888, modifiers.ptr, @intCast(modifiers.len), c.GBM_BO_USE_RENDERING) orelse {
        say("result dmabuf {s}: gbm_bo_create_with_modifiers2 failed", .{label});
        return false;
    };
    var stride: u32 = 0;
    var map_data: ?*anyopaque = null;
    const mapped = c.gbm_bo_map(bo, 0, 0, 256, 256, c.GBM_BO_TRANSFER_WRITE, &stride, &map_data);
    if (mapped == null) {
        say("result dmabuf {s}: gbm_bo_map failed", .{label});
        return false;
    }
    const bytes: [*]u8 = @ptrCast(mapped);
    for (0..256) |row| {
        const line: [*]align(1) u32 = @ptrCast(bytes + row * stride);
        @memset(line[0..256], color);
    }
    c.gbm_bo_unmap(bo, map_data);
    const modifier = c.gbm_bo_get_modifier(bo);
    const planes: usize = @intCast(c.gbm_bo_get_plane_count(bo));
    const params = c.zwp_linux_dmabuf_v1_create_params(s.dmabuf);
    _ = c.zwp_linux_buffer_params_v1_add_listener(params, &params_listener, s);
    for (0..planes) |i| {
        const fd = c.gbm_bo_get_fd_for_plane(bo, @intCast(i));
        c.zwp_linux_buffer_params_v1_add(params, fd, @intCast(i), c.gbm_bo_get_offset(bo, @intCast(i)), c.gbm_bo_get_stride_for_plane(bo, @intCast(i)), @intCast(modifier >> 32), @intCast(modifier & 0xffffffff));
        _ = c.close(fd);
    }
    const buffer = c.zwp_linux_buffer_params_v1_create_immed(params, 256, 256, ARGB8888, 0);
    s.configured = false;
    s.frame_done = false;
    s.params_failed = false;
    const surface = c.wl_compositor_create_surface(s.compositor);
    const top: u32 = @intCast(c.ZWLR_LAYER_SHELL_V1_LAYER_TOP);
    const l = c.zwlr_layer_shell_v1_get_layer_surface(
        s.layer_shell,
        surface,
        null,
        top,
        "calico-dmabuf-check",
    );
    _ = c.zwlr_layer_surface_v1_add_listener(l, &layer_listener, s);
    c.zwlr_layer_surface_v1_set_size(l, 256, 256);
    const anchor: u32 = @intCast(c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT);
    c.zwlr_layer_surface_v1_set_anchor(l, anchor);
    c.zwlr_layer_surface_v1_set_margin(l, y, 0, 0, 100);
    c.wl_surface_commit(surface);
    if (!pump(s, 3000, isConfigured) or s.closed) {
        say("result dmabuf {s}: layer surface not configured", .{label});
        return false;
    }
    c.wl_surface_attach(surface, buffer, 0, 0);
    c.wl_surface_damage(surface, 0, 0, 256, 256);
    const cb = c.wl_surface_frame(surface);
    _ = c.wl_callback_add_listener(cb, &frame_listener, s);
    c.wl_surface_commit(surface);
    _ = pump(s, 3000, isShown);
    if (s.params_failed) {
        say("result dmabuf {s}: compositor rejected the buffer (modifier 0x{x}, planes {d})", .{ label, modifier, planes });
        return false;
    }
    if (!s.frame_done) {
        say("result dmabuf {s}: no frame callback in 3 s (modifier 0x{x})", .{ label, modifier });
        return false;
    }
    say("shown dmabuf {s} modifier=0x{x} planes={d} stride={d} at 100,{d} color=0x{x}", .{ label, modifier, planes, c.gbm_bo_get_stride_for_plane(bo, 0), y, color });
    return true;
}

fn runDmabuf(s: *State, node: [:0]const u8, hold_ms: u64) u8 {
    if (s.dmabuf == null or s.layer_shell == null) {
        say("result dmabuf: no zwp_linux_dmabuf_v1 or zwlr_layer_shell_v1", .{});
        return 1;
    }
    say("zwp_linux_dmabuf_v1 version {d}", .{s.dmabuf_version});
    if (s.dmabuf_version < 4) {
        say("result dmabuf: version < 4, no feedback", .{});
        return 1;
    }
    const feedback = c.zwp_linux_dmabuf_v1_get_default_feedback(s.dmabuf);
    _ = c.zwp_linux_dmabuf_feedback_v1_add_listener(feedback, &feedback_listener, s);
    if (!pump(s, 3000, feedbackDone)) {
        say("result dmabuf: no feedback done event", .{});
        return 1;
    }
    var st: c.struct_stat = undefined;
    const fd = c.open(node.ptr, c.O_RDWR | c.O_CLOEXEC);
    if (fd < 0 or c.fstat(fd, &st) != 0) {
        say("result dmabuf: cannot open {s}", .{node});
        return 1;
    }
    say("feedback main device {d}:{d}; render node {s} is {d}:{d}; tranches={d}; formats in first tranche={d}", .{
        devMajor(s.main_device), devMinor(s.main_device), node, devMajor(st.st_rdev), devMinor(st.st_rdev), s.tranches_done, s.formats_in_first,
    });
    var tiled: [64]u64 = undefined;
    var tiled_n: usize = 0;
    for (s.argb[0..s.argb_n]) |m| {
        say("feedback ARGB8888 modifier 0x{x}", .{m});
        if (m != LINEAR and m != INVALID) {
            tiled[tiled_n] = m;
            tiled_n += 1;
        }
    }
    const gbm = c.gbm_create_device(fd) orelse {
        say("result dmabuf: gbm_create_device failed", .{});
        return 1;
    };
    say("gbm backend {s}", .{std.mem.span(c.gbm_device_get_backend_name(gbm))});
    var ok = true;
    if (tiled_n > 0) {
        ok = showDmabuf(s, gbm, "tiled", tiled[0..tiled_n], 100, 0xff20c040) and ok;
    } else say("result dmabuf tiled: no tiled ARGB8888 modifier in the main tranche", .{});
    const linear = [_]u64{LINEAR};
    ok = showDmabuf(s, gbm, "linear", &linear, 400, 0xff2040e0) and ok;
    say("ready", .{});
    _ = pump(s, hold_ms, null);
    return if (ok) 0 else 1;
}

// --- window ----------------------------------------------------------------

fn surfaceConfigure(data: ?*anyopaque, xs: ?*c.struct_xdg_surface, serial: u32) callconv(.c) void {
    const s = self(data);
    c.xdg_surface_ack_configure(xs, serial);
    s.configured = true;
}
const xdg_surface_listener: c.struct_xdg_surface_listener = .{ .configure = surfaceConfigure };
fn topConfigure(_: ?*anyopaque, _: ?*c.struct_xdg_toplevel, _: i32, _: i32, _: [*c]c.struct_wl_array) callconv(.c) void {}
fn topClose(data: ?*anyopaque, _: ?*c.struct_xdg_toplevel) callconv(.c) void {
    self(data).closed = true;
}
fn topBounds(_: ?*anyopaque, _: ?*c.struct_xdg_toplevel, _: i32, _: i32) callconv(.c) void {}
fn topCaps(_: ?*anyopaque, _: ?*c.struct_xdg_toplevel, _: [*c]c.struct_wl_array) callconv(.c) void {}
const toplevel_listener: c.struct_xdg_toplevel_listener = .{
    .configure = topConfigure,
    .close = topClose,
    .configure_bounds = topBounds,
    .wm_capabilities = topCaps,
};

fn runWindow(s: *State, title: [:0]const u8, hold_ms: u64, minimize_ms: u64) u8 {
    const wm = s.wm orelse {
        say("result window: no xdg_wm_base", .{});
        return 1;
    };
    const surface = c.wl_compositor_create_surface(s.compositor);
    const xs = c.xdg_wm_base_get_xdg_surface(wm, surface);
    _ = c.xdg_surface_add_listener(xs, &xdg_surface_listener, s);
    const top = c.xdg_surface_get_toplevel(xs);
    _ = c.xdg_toplevel_add_listener(top, &toplevel_listener, s);
    c.xdg_toplevel_set_title(top, title.ptr);
    c.xdg_toplevel_set_app_id(top, "calico.iface.check");
    c.wl_surface_commit(surface);
    if (!pump(s, 3000, isConfigured)) {
        say("result window: not configured", .{});
        return 1;
    }
    c.wl_surface_attach(surface, shmBuffer(s, 400, 300, 0xff3060a0), 0, 0);
    c.wl_surface_damage(surface, 0, 0, 400, 300);
    c.wl_surface_commit(surface);
    _ = c.wl_display_roundtrip(s.display);
    say("window shown title={s}", .{title});
    if (minimize_ms > 0) {
        _ = pump(s, minimize_ms, null);
        c.xdg_toplevel_set_minimized(top);
        _ = c.wl_display_flush(s.display);
        say("window minimize requested", .{});
    }
    _ = pump(s, hold_ms, null);
    return 0;
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) {
        say(
            "usage: calico-iface-check lock HOLD_MS | dmabuf RENDER_NODE HOLD_MS | window " ++
                "TITLE HOLD_MS [MINIMIZE_MS]",
            .{},
        );
        return 2;
    }
    const display = c.wl_display_connect(null) orelse {
        say("result: no Wayland display", .{});
        return 1;
    };
    defer c.wl_display_disconnect(display);
    var s: State = .{ .display = display };
    const registry = c.wl_display_get_registry(display);
    _ = c.wl_registry_add_listener(registry, &registry_listener, &s);
    _ = c.wl_display_roundtrip(display);
    _ = c.wl_display_roundtrip(display);
    const mode = args[1];
    const num = struct {
        fn f(v: []const u8) u64 {
            return std.fmt.parseInt(u64, v, 10) catch 0;
        }
    }.f;
    if (std.mem.eql(u8, mode, "lock")) return runLock(&s, num(args[2]));
    if (std.mem.eql(u8, mode, "dmabuf") and args.len >= 4) return runDmabuf(&s, args[2], num(args[3]));
    if (std.mem.eql(u8, mode, "window") and args.len >= 4) return runWindow(&s, args[2], num(args[3]), if (args.len > 4) num(args[4]) else 0);
    say("unknown mode {s}", .{mode});
    return 2;
}
