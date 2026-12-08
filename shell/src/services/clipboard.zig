// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Native Wayland clipboard manager and history (wlr-data-control-unstable-v1).
//! - Watches the regular Wayland selection (ignoring middle-click primary
//!   selection) and stores up to 32 deduplicated entries on disk in
//!   $XDG_CACHE_HOME/calico-shell/clipboard/ (index.tsv + clip-<id>.<ext>).
//! - Only fixed metadata (~7 KiB) stays resident in RAM; image/text payloads
//!   stay on disk so the idle daemon RSS stays <= 16 MiB.
//! - Supports text, images (PNG/JPEG/WebP), and desktop/file-manager file
//!   copy/cut/paste (x-special/gnome-copied-files + text/uri-list).
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const loop_mod = @import("../core/loop.zig");
const memory = @import("../core/memory.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const trash = @import("trash.zig");
const i18n = @import("../core/i18n.zig");

pub const max_items = 32;
const max_text_bytes: usize = 256 << 10;
const max_image_bytes: usize = 8 << 20;
const self_marker_mime = "application/x-calico-shell-self";

pub const Kind = enum(u8) { text, files, image };

pub const Item = struct {
    id: u64 = 0,
    kind: Kind = .text,
    pinned: bool = false,
    cut: bool = false,
    time_s: i64 = 0,
    hash: u64 = 0,
    ext: [8]u8 = @splat(0),
    ext_len: u8 = 0,
    preview: [160]u8 = @splat(0),
    preview_len: u8 = 0,
    img_w: u16 = 0,
    img_h: u16 = 0,
    byte_len: u32 = 0,

    pub fn extText(it: *const Item) []const u8 {
        return it.ext[0..it.ext_len];
    }

    pub fn previewText(it: *const Item) []const u8 {
        return it.preview[0..it.preview_len];
    }

    pub fn mimeType(it: *const Item) [:0]const u8 {
        return switch (it.kind) {
            .text => "text/plain;charset=utf-8",
            .files => "x-special/gnome-copied-files",
            .image => blk: {
                const e = it.extText();
                if (std.mem.eql(u8, e, "jpg")) break :blk "image/jpeg";
                if (std.mem.eql(u8, e, "webp")) break :blk "image/webp";
                break :blk "image/png";
            },
        };
    }
};

const OfferFlags = struct {
    has_gnome_files: bool = false,
    has_uri_list: bool = false,
    has_png: bool = false,
    has_webp: bool = false,
    has_jpeg: bool = false,
    has_utf8: bool = false,
    has_text: bool = false,
    is_self: bool = false,

    fn hasFiles(f: OfferFlags) bool {
        return f.has_gnome_files or f.has_uri_list;
    }

    fn hasImage(f: OfferFlags) bool {
        return f.has_png or f.has_webp or f.has_jpeg;
    }

    fn hasText(f: OfferFlags) bool {
        return f.has_utf8 or f.has_text;
    }
};

const PendingOffer = struct {
    cb: *Clipboard = undefined,
    offer: ?*c.struct_zwlr_data_control_offer_v1 = null,
    flags: OfferFlags = .{},
};

const ActiveRead = struct {
    fd: i32 = -1,
    kind: Kind = .text,
    ext: [8]u8 = @splat(0),
    ext_len: u8 = 0,
    limit: usize = max_text_bytes,
    data: std.ArrayList(u8) = .empty,
    handler: loop_mod.Handler = undefined,
};

pub const Clipboard = struct {
    gpa: std.mem.Allocator,
    loop: *loop_mod.Loop,
    display: ?*c.struct_wl_display = null,
    manager: ?*c.struct_zwlr_data_control_manager_v1 = null,
    device: ?*c.struct_zwlr_data_control_device_v1 = null,
    pending: [4]PendingOffer = @splat(.{}),
    active_offer: ?*c.struct_zwlr_data_control_offer_v1 = null,
    current_flags: OfferFlags = .{},
    read: ActiveRead = .{},

    // Active self-owned Wayland selection source (freed on cancelled/replace).
    owned_source: ?*c.struct_zwlr_data_control_source_v1 = null,
    owned_kind: Kind = .text,
    owned_cut: bool = false,
    owned_ext: [8]u8 = @splat(0),
    owned_ext_len: u8 = 0,
    owned_id: u64 = 0,
    owned_payload: []u8 = &.{},

    // Disk-backed history metadata ring (newest first).
    cache_dir: [512]u8 = @splat(0),
    cache_dir_len: usize = 0,
    items: [max_items]Item = @splat(.{}),
    item_n: usize = 0,
    next_id: u64 = 1,

    // Currently cut desktop file path hashes (for ghosted icon rendering).
    cut_hashes: [16]u64 = @splat(0),
    cut_n: usize = 0,

    changed: bool = false,
    cut_changed: bool = false,

    // Core Wayland drag-and-drop receiver (wl_data_device_manager <= v3).
    dnd_mgr: ?*c.struct_wl_data_device_manager = null,
    dnd_ver: u32 = 0,
    dnd_dev: ?*c.struct_wl_data_device = null,
    dnd_offer: ?*c.struct_wl_data_offer = null,
    dnd_offer_uri: bool = false,
    dnd_offer_gnome: bool = false,
    dnd_surface: ?*c.struct_wl_surface = null,
    dnd_x: f32 = 0,
    dnd_y: f32 = 0,
    dnd_fd: i32 = -1,
    dnd_handler: loop_mod.Handler = undefined,
    dnd_data: std.ArrayList(u8) = .empty,
    dnd_ctx: ?*anyopaque = null,
    on_dnd_target: ?*const fn (*anyopaque, *c.struct_wl_surface) bool = null,
    on_dnd_drop: ?*const fn (*anyopaque, *c.struct_wl_surface, f32, f32, []const u8) void = null,

    pub fn init(cb: *Clipboard, gpa: std.mem.Allocator, loop: *loop_mod.Loop, display: ?*c.struct_wl_display) void {
        cb.* = .{ .gpa = gpa, .loop = loop, .display = display };
        ignoreSigpipe();
        var tmp: std.heap.ArenaAllocator = .init(gpa);
        defer tmp.deinit();
        if (files.baseDir(tmp.allocator(), "XDG_CACHE_HOME", ".cache")) |base| {
            if (std.fmt.bufPrint(&cb.cache_dir, "{s}/calico-shell/clipboard", .{base})) |d| {
                cb.cache_dir_len = d.len;
                _ = files.makePath(d);
            } else |_| {}
        }
        cb.loadIndex();
    }

    pub fn deinit(cb: *Clipboard) void {
        cb.cancelRead();
        cb.dropOwned();
        if (cb.active_offer) |o| c.zwlr_data_control_offer_v1_destroy(o);
        cb.active_offer = null;
        for (&cb.pending) |*p| if (p.offer) |o| {
            c.zwlr_data_control_offer_v1_destroy(o);
            p.offer = null;
        };
        if (cb.device) |d| c.zwlr_data_control_device_v1_destroy(d);
        if (cb.manager) |m| c.zwlr_data_control_manager_v1_destroy(m);
        cb.device = null;
        cb.manager = null;
        cb.cancelDndRead();
        if (cb.dnd_offer) |o| c.wl_data_offer_destroy(o);
        if (cb.dnd_dev) |d| c.wl_data_device_destroy(d);
        if (cb.dnd_mgr) |m| c.wl_data_device_manager_destroy(m);
        cb.dnd_offer = null;
        cb.dnd_dev = null;
        cb.dnd_mgr = null;
        cb.dnd_data.deinit(cb.gpa);
        cb.read.data.deinit(cb.gpa);
    }

    pub fn bind(
        cb: *Clipboard,
        reg: ?*c.struct_wl_registry,
        name: u32,
        id: []const u8,
        ver: u32,
    ) bool {
        if (std.mem.eql(u8, id, "zwlr_data_control_manager_v1") and cb.manager == null) {
            const iface = &c.zwlr_data_control_manager_v1_interface;
            cb.manager = @ptrCast(c.wl_registry_bind(reg, name, iface, @min(ver, 2)));
            return true;
        }
        if (std.mem.eql(u8, id, "wl_data_device_manager") and cb.dnd_mgr == null) {
            cb.dnd_ver = @min(ver, 3);
            const iface = &c.wl_data_device_manager_interface;
            cb.dnd_mgr = @ptrCast(c.wl_registry_bind(reg, name, iface, cb.dnd_ver));
            return true;
        }
        return false;
    }

    pub fn start(cb: *Clipboard, seat: ?*c.struct_wl_seat) void {
        const s = seat orelse return;
        if (cb.manager) |m| if (cb.device == null) {
            cb.device = c.zwlr_data_control_manager_v1_get_data_device(m, s);
            if (cb.device) |d| {
                _ = c.zwlr_data_control_device_v1_add_listener(d, &device_listener, cb);
            }
        };
        if (cb.dnd_mgr) |dm| if (cb.dnd_dev == null) {
            cb.dnd_dev = c.wl_data_device_manager_get_data_device(dm, s);
            if (cb.dnd_dev) |dd| _ = c.wl_data_device_add_listener(dd, &dnd_device_listener, cb);
        };
    }

    fn cancelDndRead(cb: *Clipboard) void {
        if (cb.dnd_fd >= 0) {
            cb.loop.remove(cb.dnd_fd);
            _ = linux.close(cb.dnd_fd);
            cb.dnd_fd = -1;
        }
        cb.dnd_data.clearRetainingCapacity();
    }

    pub fn dirText(cb: *const Clipboard) []const u8 {
        return cb.cache_dir[0..cb.cache_dir_len];
    }

    pub fn hasFiles(cb: *const Clipboard) bool {
        if (cb.owned_source != null and cb.owned_kind == .files) return true;
        if (cb.current_flags.hasFiles()) return true;
        return false;
    }

    pub fn hasImage(cb: *const Clipboard) bool {
        if (cb.owned_source != null and cb.owned_kind == .image) return true;
        return cb.current_flags.hasImage();
    }

    pub fn isCutPath(cb: *const Clipboard, path: []const u8) bool {
        if (cb.cut_n == 0) return false;
        const h = std.hash.Wyhash.hash(0, path);
        for (cb.cut_hashes[0..cb.cut_n]) |ch| if (ch == h) return true;
        return false;
    }

    pub fn payloadPath(cb: *const Clipboard, buf: *[std.fs.max_path_bytes]u8, it: Item) ?[:0]const u8 {
        if (cb.cache_dir_len == 0) return null;
        return std.fmt.bufPrintSentinel(buf, "{s}/clip-{d}.{s}", .{ cb.dirText(), it.id, it.extText() }, 0) catch null;
    }

    /// Read payload bytes of a history item from disk (caller frees from a).
    pub fn readItemPayload(cb: *const Clipboard, a: std.mem.Allocator, it: Item) ?[]u8 {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const p = cb.payloadPath(&buf, it) orelse return null;
        return files.read(a, p, max_image_bytes);
    }

    /// Put UTF-8 text into the Wayland clipboard and history.
    pub fn setText(cb: *Clipboard, text: []const u8) void {
        if (text.len == 0) return;
        cb.clearCutPaths();
        _ = cb.record(.text, "txt", text, false, 0, 0);
        const id = if (cb.item_n > 0) cb.items[0].id else 0;
        cb.setOwned(.text, false, "txt", text, id);
    }

    /// Put local file paths into the Wayland clipboard as GNOME copied-files + uri-list.
    pub fn setFiles(cb: *Clipboard, paths: []const []const u8, cut: bool) void {
        if (paths.len == 0) return;
        var tmp: std.heap.ArenaAllocator = .init(cb.gpa);
        defer tmp.deinit();
        const payload = encodeGnomeFiles(tmp.allocator(), paths, cut) orelse return;
        cb.setCutPaths(if (cut) paths else &.{});
        _ = cb.record(.files, "uris", payload, cut, 0, 0);
        const id = if (cb.item_n > 0) cb.items[0].id else 0;
        cb.setOwned(.files, cut, "uris", payload, id);
    }

    /// Restore history entry `index` to the active Wayland clipboard.
    pub fn activate(cb: *Clipboard, index: usize) bool {
        if (index >= cb.item_n) return false;
        const it = cb.items[index];
        if (it.kind != .files and cb.cache_dir_len > 0) {
            var pbuf: [std.fs.max_path_bytes]u8 = undefined;
            const p = cb.payloadPath(&pbuf, it) orelse return false;
            if (!files.exists(p)) return false;
            if (index > 0) {
                const moved = cb.items[index];
                std.mem.copyBackwards(Item, cb.items[1 .. index + 1], cb.items[0..index]);
                cb.items[0] = moved;
                cb.items[0].time_s = loop_mod.realtimeS();
                cb.saveIndex();
            }
            cb.clearCutPaths();
            cb.setOwned(it.kind, false, it.extText(), &.{}, it.id);
            cb.changed = true;
            return true;
        }
        var tmp: std.heap.ArenaAllocator = .init(cb.gpa);
        defer tmp.deinit();
        const bytes = cb.readItemPayload(tmp.allocator(), it) orelse return false;
        if (index > 0) {
            const moved = cb.items[index];
            std.mem.copyBackwards(Item, cb.items[1 .. index + 1], cb.items[0..index]);
            cb.items[0] = moved;
            cb.items[0].time_s = loop_mod.realtimeS();
            cb.saveIndex();
        }
        if (it.kind == .files and it.cut) {
            var cut_flag = false;
            const list = parseFileList(tmp.allocator(), bytes, &cut_flag);
            cb.setCutPaths(if (cut_flag) list else &.{});
        } else {
            cb.clearCutPaths();
        }
        cb.setOwned(it.kind, it.cut, it.extText(), bytes, it.id);
        cb.changed = true;
        return true;
    }

    pub fn togglePin(cb: *Clipboard, index: usize) void {
        if (index >= cb.item_n) return;
        cb.items[index].pinned = !cb.items[index].pinned;
        cb.saveIndex();
        cb.changed = true;
    }

    pub fn remove(cb: *Clipboard, index: usize) void {
        if (index >= cb.item_n) return;
        cb.unlinkItem(cb.items[index]);
        if (index + 1 < cb.item_n) {
            std.mem.copyForwards(Item, cb.items[index .. cb.item_n - 1], cb.items[index + 1 .. cb.item_n]);
        }
        cb.item_n -= 1;
        cb.saveIndex();
        cb.changed = true;
    }

    pub fn clearUnpinned(cb: *Clipboard) void {
        var keep: usize = 0;
        for (0..cb.item_n) |i| {
            if (cb.items[i].pinned) {
                cb.items[keep] = cb.items[i];
                keep += 1;
            } else {
                cb.unlinkItem(cb.items[i]);
            }
        }
        cb.item_n = keep;
        cb.saveIndex();
        cb.changed = true;
    }

    /// Paste files from the current clipboard into dest_dir. Returns number of pasted entries.
    /// Optionally appends created basenames (allocated from out_alloc) to out_names.
    pub fn pasteFilesToDir(cb: *Clipboard, dest_dir: []const u8, out_alloc: ?std.mem.Allocator, out_names: ?*std.ArrayList([]u8)) usize {
        var tmp: std.heap.ArenaAllocator = .init(cb.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const payload: []const u8 = blk: {
            if (cb.owned_source != null and cb.owned_kind == .files and cb.owned_payload.len > 0) break :blk cb.owned_payload;
            if (cb.current_flags.hasFiles() and cb.item_n > 0 and cb.items[0].kind == .files) {
                if (cb.readItemPayload(a, cb.items[0])) |b| break :blk b;
            }
            if (cb.active_offer) |o| {
                if (cb.current_flags.has_gnome_files) {
                    if (cb.readOfferSync(a, o, "x-special/gnome-copied-files", max_text_bytes)) |b| break :blk b;
                }
                if (cb.current_flags.has_uri_list) {
                    if (cb.readOfferSync(a, o, "text/uri-list", max_text_bytes)) |b| break :blk b;
                }
            }
            return 0;
        };
        var is_cut = false;
        const paths = parseFileList(a, payload, &is_cut);
        if (paths.len == 0) return 0;
        var pasted: usize = 0;
        for (paths) |src| {
            var dst_buf: [std.fs.max_path_bytes]u8 = undefined;
            const created = copyOrMoveOne(src, dest_dir, is_cut, &dst_buf) orelse continue;
            pasted += 1;
            if (out_alloc) |oa| if (out_names) |list| {
                const base = std.fs.path.basename(created);
                if (oa.dupe(u8, base)) |duped| list.append(oa, duped) catch oa.free(duped) else |_| {}
            };
        }
        if (is_cut and pasted > 0) {
            cb.clearCutPaths();
            if (cb.owned_source != null and cb.owned_kind == .files and cb.owned_cut) {
                cb.dropOwned();
                if (cb.device) |d| c.zwlr_data_control_device_v1_set_selection(d, null);
            }
            if (cb.item_n > 0 and cb.items[0].kind == .files) cb.items[0].cut = false;
        }
        return pasted;
    }

    // --- internal ---

    fn setCutPaths(cb: *Clipboard, paths: []const []const u8) void {
        const had = cb.cut_n > 0;
        cb.cut_n = 0;
        for (paths) |p| {
            if (cb.cut_n == cb.cut_hashes.len) break;
            cb.cut_hashes[cb.cut_n] = std.hash.Wyhash.hash(0, p);
            cb.cut_n += 1;
        }
        if (had or cb.cut_n > 0) cb.cut_changed = true;
    }

    fn clearCutPaths(cb: *Clipboard) void {
        if (cb.cut_n > 0) {
            cb.cut_n = 0;
            cb.cut_changed = true;
        }
    }

    fn dropOwned(cb: *Clipboard) void {
        if (cb.owned_source) |s| c.zwlr_data_control_source_v1_destroy(s);
        cb.owned_source = null;
        if (cb.owned_payload.len > 0) cb.gpa.free(cb.owned_payload);
        cb.owned_payload = &.{};
        cb.owned_id = 0;
        cb.owned_ext_len = 0;
    }

    fn setOwned(cb: *Clipboard, kind: Kind, cut: bool, ext: []const u8, payload: []const u8, item_id: u64) void {
        const stream_from_disk = cb.cache_dir_len > 0 and item_id != 0 and kind != .files and (payload.len == 0 or payload.len > 16384);
        const copy: []u8 = if (stream_from_disk) &.{} else (cb.gpa.dupe(u8, payload) catch return);
        cb.dropOwned();
        cb.owned_kind = kind;
        cb.owned_cut = cut;
        cb.owned_id = if (stream_from_disk) item_id else 0;
        cb.owned_ext_len = @intCast(@min(ext.len, cb.owned_ext.len));
        @memcpy(cb.owned_ext[0..cb.owned_ext_len], ext[0..cb.owned_ext_len]);
        cb.owned_payload = copy;
        cb.current_flags = switch (kind) {
            .text => .{ .has_utf8 = true, .has_text = true, .is_self = true },
            .files => .{ .has_gnome_files = true, .has_uri_list = true, .has_utf8 = true, .is_self = true },
            .image => .{
                .has_png = std.mem.eql(u8, ext, "png"),
                .has_jpeg = std.mem.eql(u8, ext, "jpg"),
                .has_webp = std.mem.eql(u8, ext, "webp"),
                .is_self = true,
            },
        };
        const m = cb.manager orelse return;
        const dev = cb.device orelse return;
        const src = c.zwlr_data_control_manager_v1_create_data_source(m) orelse return;
        _ = c.zwlr_data_control_source_v1_add_listener(src, &source_listener, cb);
        c.zwlr_data_control_source_v1_offer(src, self_marker_mime);
        switch (kind) {
            .text => {
                c.zwlr_data_control_source_v1_offer(src, "text/plain;charset=utf-8");
                c.zwlr_data_control_source_v1_offer(src, "text/plain");
                c.zwlr_data_control_source_v1_offer(src, "UTF8_STRING");
            },
            .files => {
                c.zwlr_data_control_source_v1_offer(src, "x-special/gnome-copied-files");
                c.zwlr_data_control_source_v1_offer(src, "text/uri-list");
                c.zwlr_data_control_source_v1_offer(src, "text/plain;charset=utf-8");
                c.zwlr_data_control_source_v1_offer(src, "UTF8_STRING");
            },
            .image => {
                if (std.mem.eql(u8, ext, "jpg")) {
                    c.zwlr_data_control_source_v1_offer(src, "image/jpeg");
                } else if (std.mem.eql(u8, ext, "webp")) {
                    c.zwlr_data_control_source_v1_offer(src, "image/webp");
                } else {
                    c.zwlr_data_control_source_v1_offer(src, "image/png");
                }
            },
        }
        c.zwlr_data_control_device_v1_set_selection(dev, src);
        cb.owned_source = src;
        if (cb.display) |d| _ = c.wl_display_flush(d);
    }

    pub fn record(cb: *Clipboard, kind: Kind, ext: []const u8, bytes: []const u8, cut: bool, img_w: u16, img_h: u16) bool {
        if (bytes.len == 0) return false;
        const h = std.hash.Wyhash.hash(0, bytes);
        // Deduplicate: bump existing matching entry to top.
        for (0..cb.item_n) |i| {
            if (cb.items[i].kind == kind and cb.items[i].hash == h and cb.items[i].byte_len == bytes.len) {
                var found = cb.items[i];
                found.time_s = loop_mod.realtimeS();
                found.cut = cut;
                if (i > 0) std.mem.copyBackwards(Item, cb.items[1 .. i + 1], cb.items[0..i]);
                cb.items[0] = found;
                cb.saveIndex();
                cb.changed = true;
                return true;
            }
        }
        // Evict oldest unpinned entry if full.
        if (cb.item_n == max_items) {
            var evict: ?usize = null;
            var k: usize = cb.item_n;
            while (k > 0) {
                k -= 1;
                if (!cb.items[k].pinned) {
                    evict = k;
                    break;
                }
            }
            const idx = evict orelse (max_items - 1);
            cb.unlinkItem(cb.items[idx]);
            if (idx + 1 < cb.item_n) {
                std.mem.copyForwards(Item, cb.items[idx .. cb.item_n - 1], cb.items[idx + 1 .. cb.item_n]);
            }
            cb.item_n -= 1;
        }
        var it: Item = .{
            .id = cb.next_id,
            .kind = kind,
            .cut = cut,
            .time_s = loop_mod.realtimeS(),
            .hash = h,
            .img_w = img_w,
            .img_h = img_h,
            .byte_len = @intCast(@min(bytes.len, std.math.maxInt(u32))),
        };
        cb.next_id += 1;
        it.ext_len = @intCast(@min(ext.len, it.ext.len));
        @memcpy(it.ext[0..it.ext_len], ext[0..it.ext_len]);
        fillPreview(&it, bytes);

        if (cb.cache_dir_len > 0) {
            var pbuf: [std.fs.max_path_bytes]u8 = undefined;
            if (cb.payloadPath(&pbuf, it)) |p| _ = files.writeAtomic(p, bytes);
        }
        if (cb.item_n > 0) {
            std.mem.copyBackwards(Item, cb.items[1 .. cb.item_n + 1], cb.items[0..cb.item_n]);
        }
        cb.items[0] = it;
        cb.item_n += 1;
        cb.saveIndex();
        cb.changed = true;
        return true;
    }

    fn unlinkItem(cb: *Clipboard, it: Item) void {
        if (it.id != 0 and it.id == cb.owned_id) {
            cb.dropOwned();
            if (cb.device) |d| c.zwlr_data_control_device_v1_set_selection(d, null);
        }
        var pbuf: [std.fs.max_path_bytes]u8 = undefined;
        if (cb.payloadPath(&pbuf, it)) |p| _ = linux.unlink(p.ptr);
    }

    fn cancelRead(cb: *Clipboard) void {
        if (cb.read.fd >= 0) {
            cb.loop.remove(cb.read.fd);
            _ = linux.close(cb.read.fd);
            cb.read.fd = -1;
        }
        cb.read.data.clearAndFree(cb.gpa);
    }

    fn beginReceive(cb: *Clipboard, offer: *c.struct_zwlr_data_control_offer_v1, flags: OfferFlags) void {
        cb.cancelRead();
        var kind: Kind = .text;
        var ext: []const u8 = "txt";
        var mime: [:0]const u8 = "text/plain;charset=utf-8";
        var limit: usize = max_text_bytes;
        if (flags.has_gnome_files) {
            kind = .files;
            ext = "uris";
            mime = "x-special/gnome-copied-files";
        } else if (flags.has_uri_list) {
            kind = .files;
            ext = "uris";
            mime = "text/uri-list";
        } else if (flags.has_png) {
            kind = .image;
            ext = "png";
            mime = "image/png";
            limit = max_image_bytes;
        } else if (flags.has_webp) {
            kind = .image;
            ext = "webp";
            mime = "image/webp";
            limit = max_image_bytes;
        } else if (flags.has_jpeg) {
            kind = .image;
            ext = "jpg";
            mime = "image/jpeg";
            limit = max_image_bytes;
        } else if (flags.has_utf8) {
            mime = "text/plain;charset=utf-8";
        } else if (flags.has_text) {
            mime = "text/plain";
        } else return;

        var fds: [2]i32 = undefined;
        if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true })) != .SUCCESS) return;
        c.zwlr_data_control_offer_v1_receive(offer, mime.ptr, fds[1]);
        _ = linux.close(fds[1]);
        if (cb.display) |d| _ = c.wl_display_flush(d);

        cb.read.fd = fds[0];
        cb.read.kind = kind;
        cb.read.ext_len = @intCast(@min(ext.len, cb.read.ext.len));
        @memcpy(cb.read.ext[0..cb.read.ext_len], ext[0..cb.read.ext_len]);
        cb.read.limit = limit;
        cb.read.data.clearRetainingCapacity();
        cb.read.handler = .{ .context = cb, .ready = onReadReady };
        cb.loop.add(fds[0], linux.EPOLL.IN, &cb.read.handler) catch {
            _ = linux.close(fds[0]);
            cb.read.fd = -1;
        };
    }

    fn finishRead(cb: *Clipboard) void {
        const bytes = cb.read.data.items;
        const kind = cb.read.kind;
        const ext = cb.read.ext[0..cb.read.ext_len];
        const large = cb.read.data.capacity > 64 << 10;
        defer {
            cb.cancelRead();
            if (large) memory.trimHeap();
        }
        if (bytes.len == 0) return;
        if (kind == .files) {
            var tmp: std.heap.ArenaAllocator = .init(cb.gpa);
            defer tmp.deinit();
            var is_cut = false;
            const list = parseFileList(tmp.allocator(), bytes, &is_cut);
            if (list.len > 0) {
                cb.setCutPaths(if (is_cut) list else &.{});
                _ = cb.record(.files, "uris", bytes, is_cut, 0, 0);
            } else {
                // Non-file URI list (e.g. http URL): store as plain text.
                const trimmed = std.mem.trim(u8, bytes, " \r\n\t");
                if (trimmed.len > 0) _ = cb.record(.text, "txt", trimmed, false, 0, 0);
            }
        } else if (kind == .image) {
            const dims = imageDims(bytes);
            _ = cb.record(.image, ext, bytes, false, dims[0], dims[1]);
        } else {
            const trimmed = std.mem.trim(u8, bytes, " \r\n\t");
            if (trimmed.len > 0) _ = cb.record(.text, "txt", bytes, false, 0, 0);
        }
    }

    fn readOfferSync(cb: *Clipboard, a: std.mem.Allocator, offer: *c.struct_zwlr_data_control_offer_v1, mime: [:0]const u8, limit: usize) ?[]u8 {
        var fds: [2]i32 = undefined;
        if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true })) != .SUCCESS) return null;
        c.zwlr_data_control_offer_v1_receive(offer, mime.ptr, fds[1]);
        _ = linux.close(fds[1]);
        if (cb.display) |d| _ = c.wl_display_flush(d);
        defer _ = linux.close(fds[0]);
        var out: std.ArrayList(u8) = .empty;
        var pfd = [1]linux.pollfd{.{ .fd = fds[0], .events = linux.POLL.IN, .revents = 0 }};
        const deadline = loop_mod.nowNs() + 180 * std.time.ns_per_ms;
        while (out.items.len < limit) {
            const now = loop_mod.nowNs();
            if (now >= deadline) break;
            const wait_ms: i32 = @intCast(@min(50, (deadline - now) / std.time.ns_per_ms + 1));
            const prc = linux.poll(&pfd, 1, wait_ms);
            if (linux.errno(prc) != .SUCCESS or prc == 0) continue;
            var chunk: [16384]u8 = undefined;
            const n = linux.read(fds[0], &chunk, chunk.len);
            const e = linux.errno(n);
            if (e == .AGAIN) continue;
            if (e != .SUCCESS or n == 0) break;
            out.appendSlice(a, chunk[0..@min(n, limit - out.items.len)]) catch break;
        }
        return if (out.items.len > 0) out.items else null;
    }

    fn loadIndex(cb: *Clipboard) void {
        if (cb.cache_dir_len == 0) return;
        var tmp: std.heap.ArenaAllocator = .init(cb.gpa);
        defer tmp.deinit();
        var pbuf: [std.fs.max_path_bytes]u8 = undefined;
        const p = std.fmt.bufPrintSentinel(&pbuf, "{s}/index.tsv", .{cb.dirText()}, 0) catch return;
        const text = files.read(tmp.allocator(), p, 64 << 10) orelse return;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            if (cb.item_n == max_items) break;
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (line.len == 0 or line[0] == '#') continue;
            var f = std.mem.splitScalar(u8, line, '\t');
            const id = std.fmt.parseInt(u64, f.next() orelse continue, 10) catch continue;
            const kind = std.meta.stringToEnum(Kind, f.next() orelse continue) orelse continue;
            const pinned = std.mem.eql(u8, f.next() orelse "0", "1");
            const cut = std.mem.eql(u8, f.next() orelse "0", "1");
            const time_s = std.fmt.parseInt(i64, f.next() orelse "0", 10) catch 0;
            const hash = std.fmt.parseInt(u64, f.next() orelse "0", 16) catch 0;
            const img_w = std.fmt.parseInt(u16, f.next() orelse "0", 10) catch 0;
            const img_h = std.fmt.parseInt(u16, f.next() orelse "0", 10) catch 0;
            const byte_len = std.fmt.parseInt(u32, f.next() orelse "0", 10) catch 0;
            const ext = f.next() orelse "txt";
            const preview = f.rest();
            var it: Item = .{
                .id = id,
                .kind = kind,
                .pinned = pinned,
                .cut = cut,
                .time_s = time_s,
                .hash = hash,
                .img_w = img_w,
                .img_h = img_h,
                .byte_len = byte_len,
            };
            it.ext_len = @intCast(@min(ext.len, it.ext.len));
            @memcpy(it.ext[0..it.ext_len], ext[0..it.ext_len]);
            it.preview_len = @intCast(@min(preview.len, it.preview.len));
            @memcpy(it.preview[0..it.preview_len], preview[0..it.preview_len]);
            var fbuf: [std.fs.max_path_bytes]u8 = undefined;
            const fp = cb.payloadPath(&fbuf, it) orelse continue;
            if (!files.exists(fp)) continue;
            cb.items[cb.item_n] = it;
            cb.item_n += 1;
            if (id >= cb.next_id) cb.next_id = id + 1;
        }
    }

    fn saveIndex(cb: *const Clipboard) void {
        if (cb.cache_dir_len == 0) return;
        var tmp: std.heap.ArenaAllocator = .init(cb.gpa);
        defer tmp.deinit();
        var out: std.Io.Writer.Allocating = .init(tmp.allocator());
        const w = &out.writer;
        w.writeAll("# calico-shell clipboard v1\n") catch return;
        for (cb.items[0..cb.item_n]) |it| {
            w.print("{d}\t{s}\t{d}\t{d}\t{d}\t{x}\t{d}\t{d}\t{d}\t{s}\t{s}\n", .{
                it.id,
                @tagName(it.kind),
                @as(u8, if (it.pinned) 1 else 0),
                @as(u8, if (it.cut) 1 else 0),
                it.time_s,
                it.hash,
                it.img_w,
                it.img_h,
                it.byte_len,
                it.extText(),
                it.previewText(),
            }) catch return;
        }
        var pbuf: [std.fs.max_path_bytes]u8 = undefined;
        const p = std.fmt.bufPrint(&pbuf, "{s}/index.tsv", .{cb.dirText()}) catch return;
        _ = files.writeAtomic(p, out.written());
    }
};

fn onReadReady(context: *anyopaque, events: u32) void {
    const cb: *Clipboard = @ptrCast(@alignCast(context));
    if (cb.read.fd < 0) return;
    while (cb.read.data.items.len < cb.read.limit) {
        var chunk: [16384]u8 = undefined;
        const n = linux.read(cb.read.fd, &chunk, chunk.len);
        const e = linux.errno(n);
        if (e == .AGAIN) {
            if (events & (linux.EPOLL.HUP | linux.EPOLL.ERR) != 0) cb.finishRead();
            return;
        }
        if (e != .SUCCESS or n == 0) {
            cb.finishRead();
            return;
        }
        const room = cb.read.limit - cb.read.data.items.len;
        cb.read.data.appendSlice(cb.gpa, chunk[0..@min(n, room)]) catch {
            cb.cancelRead();
            return;
        };
    }
    cb.finishRead();
}

// --- Wayland listeners -------------------------------------------------------

fn cbOf(data: ?*anyopaque) *Clipboard {
    return @ptrCast(@alignCast(data.?));
}

fn onOfferMime(
    data: ?*anyopaque,
    _: ?*c.struct_zwlr_data_control_offer_v1,
    mime_c: [*c]const u8,
) callconv(.c) void {
    const slot: *PendingOffer = @ptrCast(@alignCast(data.?));
    const m = std.mem.span(mime_c);
    const eql = std.mem.eql;
    inline for (.{
        .{ self_marker_mime, "is_self" },
        .{ "x-special/gnome-copied-files", "has_gnome_files" },
        .{ "text/uri-list", "has_uri_list" },
        .{ "image/png", "has_png" },
        .{ "image/webp", "has_webp" },
        .{ "image/jpeg", "has_jpeg" },
        .{ "text/plain;charset=utf-8", "has_utf8" },
        .{ "UTF8_STRING", "has_utf8" },
        .{ "text/plain", "has_text" },
    }) |pair| if (eql(u8, m, pair[0])) {
        @field(slot.flags, pair[1]) = true;
        return;
    };
}
const offer_listener: c.struct_zwlr_data_control_offer_v1_listener = .{ .offer = onOfferMime };

fn onDataOffer(data: ?*anyopaque, _: ?*c.struct_zwlr_data_control_device_v1, id: ?*c.struct_zwlr_data_control_offer_v1) callconv(.c) void {
    const cb = cbOf(data);
    const offer = id orelse return;
    const slot = for (&cb.pending) |*p| {
        if (p.offer == null) break p;
    } else blk: {
        if (cb.pending[0].offer) |old| c.zwlr_data_control_offer_v1_destroy(old);
        break :blk &cb.pending[0];
    };
    slot.* = .{ .cb = cb, .offer = offer, .flags = .{} };
    _ = c.zwlr_data_control_offer_v1_add_listener(offer, &offer_listener, slot);
}

fn takePending(cb: *Clipboard, offer: *c.struct_zwlr_data_control_offer_v1) OfferFlags {
    for (&cb.pending) |*p| if (p.offer == offer) {
        const flags = p.flags;
        p.offer = null;
        p.flags = .{};
        return flags;
    };
    return .{};
}

fn onSelection(data: ?*anyopaque, _: ?*c.struct_zwlr_data_control_device_v1, id: ?*c.struct_zwlr_data_control_offer_v1) callconv(.c) void {
    const cb = cbOf(data);
    if (cb.active_offer) |old| c.zwlr_data_control_offer_v1_destroy(old);
    cb.active_offer = id;
    const offer = id orelse {
        cb.current_flags = .{};
        cb.clearCutPaths();
        return;
    };
    const flags = takePending(cb, offer);
    cb.current_flags = flags;
    if (flags.is_self) return;
    if (!flags.hasFiles()) cb.clearCutPaths();
    cb.beginReceive(offer, flags);
}

fn onPrimarySelection(data: ?*anyopaque, _: ?*c.struct_zwlr_data_control_device_v1, id: ?*c.struct_zwlr_data_control_offer_v1) callconv(.c) void {
    const cb = cbOf(data);
    const offer = id orelse return;
    _ = takePending(cb, offer);
    c.zwlr_data_control_offer_v1_destroy(offer);
}

fn onFinished(data: ?*anyopaque, _: ?*c.struct_zwlr_data_control_device_v1) callconv(.c) void {
    const cb = cbOf(data);
    if (cb.device) |d| c.zwlr_data_control_device_v1_destroy(d);
    cb.device = null;
}

const device_listener: c.struct_zwlr_data_control_device_v1_listener = .{
    .data_offer = onDataOffer,
    .selection = onSelection,
    .finished = onFinished,
    .primary_selection = onPrimarySelection,
};

const WriteArgs = struct {
    gpa: std.mem.Allocator,
    fd: i32,
    bytes: []u8,
};

const FileWriteArgs = struct {
    gpa: std.mem.Allocator,
    fd: i32,
    path: [:0]u8,
};

fn asyncWriteThread(args: WriteArgs) void {
    defer args.gpa.free(args.bytes);
    writeAllClose(args.fd, args.bytes);
}

fn asyncStreamFileThread(args: FileWriteArgs) void {
    defer args.gpa.free(args.path);
    streamFileClose(args.path, args.fd);
}

fn writeSlice(fd: i32, bytes: []const u8) bool {
    var pos: usize = 0;
    while (pos < bytes.len) {
        const rc = linux.write(fd, bytes[pos..].ptr, bytes.len - pos);
        const e = linux.errno(rc);
        if (e == .INTR) continue;
        if (e == .AGAIN) {
            var pfd = [1]linux.pollfd{.{ .fd = fd, .events = linux.POLL.OUT, .revents = 0 }};
            _ = linux.poll(&pfd, 1, 200);
            continue;
        }
        if (e != .SUCCESS or rc == 0) return false;
        pos += rc;
    }
    return true;
}

fn writeAllClose(fd: i32, bytes: []const u8) void {
    defer _ = linux.close(fd);
    _ = writeSlice(fd, bytes);
}

fn streamFileClose(path: [:0]const u8, fd: i32) void {
    defer _ = linux.close(fd);
    const rc = linux.open(path.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return;
    const rfd: i32 = @intCast(rc);
    defer _ = linux.close(rfd);
    var chunk: [16384]u8 = undefined;
    while (true) {
        const n = linux.read(rfd, &chunk, chunk.len);
        const e = linux.errno(n);
        if (e == .INTR) continue;
        if (e != .SUCCESS or n == 0) break;
        if (!writeSlice(fd, chunk[0..n])) break;
    }
}

fn onSourceSend(data: ?*anyopaque, _: ?*c.struct_zwlr_data_control_source_v1, mime_c: [*c]const u8, fd: i32) callconv(.c) void {
    const cb = cbOf(data);
    const mime = std.mem.span(mime_c);
    if (cb.owned_payload.len == 0) {
        if (cb.owned_id != 0 and cb.cache_dir_len > 0) {
            var path_buf: [std.fs.max_path_bytes]u8 = undefined;
            const p = std.fmt.bufPrintSentinel(&path_buf, "{s}/clip-{d}.{s}", .{ cb.dirText(), cb.owned_id, cb.owned_ext[0..cb.owned_ext_len] }, 0) catch {
                _ = linux.close(fd);
                return;
            };
            const owned_path = cb.gpa.dupeSentinel(u8, p, 0) catch {
                _ = linux.close(fd);
                return;
            };
            const th = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, asyncStreamFileThread, .{FileWriteArgs{ .gpa = cb.gpa, .fd = fd, .path = owned_path }}) catch {
                cb.gpa.free(owned_path);
                streamFileClose(p, fd);
                return;
            };
            th.detach();
            return;
        }
        _ = linux.close(fd);
        return;
    }
    if (cb.owned_kind == .files) {
        var tmp: std.heap.ArenaAllocator = .init(cb.gpa);
        defer tmp.deinit();
        if (std.mem.eql(u8, mime, "x-special/gnome-copied-files")) {
            writeAllClose(fd, cb.owned_payload);
            return;
        }
        if (std.mem.eql(u8, mime, "text/uri-list")) {
            const uris = gnomeToUriList(tmp.allocator(), cb.owned_payload) orelse "";
            writeAllClose(fd, uris);
            return;
        }
        var is_cut = false;
        const paths = parseFileList(tmp.allocator(), cb.owned_payload, &is_cut);
        const joined = std.mem.join(tmp.allocator(), "\n", paths) catch "";
        writeAllClose(fd, joined);
        return;
    }
    if (cb.owned_payload.len <= 32768) {
        writeAllClose(fd, cb.owned_payload);
        return;
    }
    const dup = cb.gpa.dupe(u8, cb.owned_payload) catch {
        _ = linux.close(fd);
        return;
    };
    const th = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, asyncWriteThread, .{WriteArgs{ .gpa = cb.gpa, .fd = fd, .bytes = dup }}) catch {
        cb.gpa.free(dup);
        writeAllClose(fd, cb.owned_payload);
        return;
    };
    th.detach();
}

fn onSourceCancelled(data: ?*anyopaque, source: ?*c.struct_zwlr_data_control_source_v1) callconv(.c) void {
    const cb = cbOf(data);
    if (cb.owned_source == source) {
        cb.dropOwned();
    } else if (source) |s| {
        c.zwlr_data_control_source_v1_destroy(s);
    }
}

const source_listener: c.struct_zwlr_data_control_source_v1_listener = .{
    .send = onSourceSend,
    .cancelled = onSourceCancelled,
};

fn ignoreSigpipe() void {
    const act: linux.Sigaction = .{
        .handler = .{ .handler = linux.SIG.IGN },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    _ = linux.sigaction(linux.SIG.PIPE, &act, null);
}

// --- helpers: preview, image dims, URI encoding/decoding, file copy/move -----

fn fillPreview(it: *Item, bytes: []const u8) void {
    var buf: [160]u8 = undefined;
    const text: []const u8 = switch (it.kind) {
        .image => blk: {
            const kb = @max(1, (bytes.len + 512) / 1024);
            var up: [8]u8 = undefined;
            for (it.extText(), 0..) |ch, i| up[i] = std.ascii.toUpper(ch);
            const tag = up[0..it.ext_len];
            if (it.img_w > 0 and it.img_h > 0) {
                const dims = i18n.print(
                    &buf,
                    "services.clipboard.image_dims",
                    .{ tag, it.img_w, it.img_h, kb },
                );
                break :blk if (dims.len > 0) dims else i18n.t("services.clipboard.image");
            }
            const size = i18n.print(&buf, "services.clipboard.image_size", .{ tag, kb });
            break :blk if (size.len > 0) size else i18n.t("services.clipboard.image");
        },
        .files => blk: {
            var count: usize = 0;
            var first_name: []const u8 = "";
            var first_buf: [128]u8 = undefined;
            var lines = std.mem.splitScalar(u8, bytes, '\n');
            while (lines.next()) |raw| {
                const line = std.mem.trim(u8, raw, " \r\t");
                if (!std.mem.startsWith(u8, line, "file://")) continue;
                count += 1;
                if (count == 1) {
                    const dec = decodeFileUri(&first_buf, line) orelse "";
                    first_name = std.fs.path.basename(dec);
                }
            }
            const verb = if (it.cut)
                i18n.t("services.clipboard.cut")
            else
                i18n.t("services.clipboard.copied");
            if (count <= 1) {
                break :blk std.fmt.bufPrint(
                    &buf,
                    "[{s}] {s}",
                    .{
                        verb,
                        if (first_name.len > 0) first_name else i18n.t("services.clipboard.file"),
                    },
                ) catch i18n.t("services.clipboard.file");
            }
            const many = i18n.print(&buf, "services.clipboard.files", .{ verb, first_name, count });
            break :blk if (many.len > 0) many else i18n.t("services.clipboard.file");
        },
        .text => blk: {
            var n: usize = 0;
            var prev_space = true;
            for (bytes) |ch| {
                if (n >= buf.len - 4) break;
                if (ch == '\r' or ch == '\n' or ch == '\t' or ch == ' ') {
                    if (!prev_space) {
                        buf[n] = ' ';
                        n += 1;
                        prev_space = true;
                    }
                } else if (ch >= 0x20) {
                    buf[n] = ch;
                    n += 1;
                    prev_space = false;
                }
            }
            // Trim any trailing incomplete UTF-8 continuation bytes.
            while (n > 0 and (buf[n - 1] & 0xC0) == 0x80) n -= 1;
            if (n > 0 and buf[n - 1] >= 0xC0) n -= 1;
            break :blk std.mem.trimEnd(u8, buf[0..n], " ");
        },
    };
    it.preview_len = @intCast(@min(text.len, it.preview.len));
    @memcpy(it.preview[0..it.preview_len], text[0..it.preview_len]);
}

pub fn imageDims(bytes: []const u8) [2]u16 {
    // PNG header (width at 16..20, height at 20..24, big-endian).
    if (bytes.len >= 24 and std.mem.eql(u8, bytes[0..8], "\x89PNG\r\n\x1a\n")) {
        const w = std.mem.readInt(u32, bytes[16..20], .big);
        const h = std.mem.readInt(u32, bytes[20..24], .big);
        return .{ @intCast(@min(w, 65535)), @intCast(@min(h, 65535)) };
    }
    // WebP header.
    if (bytes.len >= 16 and std.mem.eql(u8, bytes[0..4], "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP")) {
        var w: c_int = 0;
        var h: c_int = 0;
        if (c.WebPGetInfo(bytes.ptr, bytes.len, &w, &h) != 0 and w > 0 and h > 0) {
            return .{ @intCast(@min(w, 65535)), @intCast(@min(h, 65535)) };
        }
    }
    // JPEG header via libturbojpeg (header-only, no pixel alloc).
    if (bytes.len >= 4 and bytes[0] == 0xff and bytes[1] == 0xd8) {
        if (c.tj3Init(c.TJINIT_DECOMPRESS)) |handle| {
            defer c.tj3Destroy(handle);
            if (c.tj3DecompressHeader(handle, bytes.ptr, bytes.len) == 0) {
                const w = c.tj3Get(handle, c.TJPARAM_JPEGWIDTH);
                const h = c.tj3Get(handle, c.TJPARAM_JPEGHEIGHT);
                if (w > 0 and h > 0) return .{ @intCast(@min(w, 65535)), @intCast(@min(h, 65535)) };
            }
        }
    }
    return .{ 0, 0 };
}

pub fn encodeGnomeFiles(a: std.mem.Allocator, paths: []const []const u8, cut: bool) ?[]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    w.writeAll(if (cut) "cut" else "copy") catch return null;
    for (paths) |p| {
        w.writeAll("\nfile://") catch return null;
        trash.percentEncode(w, p) catch return null;
    }
    return out.written();
}

pub fn gnomeToUriList(a: std.mem.Allocator, gnome: []const u8) ?[]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    var lines = std.mem.splitScalar(u8, gnome, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (!std.mem.startsWith(u8, line, "file://")) continue;
        w.writeAll(line) catch return null;
        w.writeAll("\r\n") catch return null;
    }
    return out.written();
}

pub fn decodeFileUri(buf: []u8, uri: []const u8) ?[]const u8 {
    var rest = uri;
    if (std.mem.startsWith(u8, rest, "file://localhost/")) {
        rest = rest["file://localhost".len..];
    } else if (std.mem.startsWith(u8, rest, "file://")) {
        rest = rest["file://".len..];
    } else return null;
    if (rest.len == 0 or rest[0] != '/') return null;
    var n: usize = 0;
    var i: usize = 0;
    while (i < rest.len) {
        if (n >= buf.len) return null;
        if (rest[i] == '%' and i + 2 < rest.len) {
            const hi = std.fmt.charToDigit(rest[i + 1], 16) catch null;
            const lo = std.fmt.charToDigit(rest[i + 2], 16) catch null;
            if (hi != null and lo != null) {
                buf[n] = (hi.? << 4) | lo.?;
                n += 1;
                i += 3;
                continue;
            }
        }
        buf[n] = rest[i];
        n += 1;
        i += 1;
    }
    return buf[0..n];
}

pub fn parseFileList(a: std.mem.Allocator, payload: []const u8, is_cut: *bool) [][]const u8 {
    is_cut.* = false;
    var list: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, payload, '\n');
    var first = true;
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0 or line[0] == '#') continue;
        if (first) {
            first = false;
            if (std.mem.eql(u8, line, "cut")) {
                is_cut.* = true;
                continue;
            }
            if (std.mem.eql(u8, line, "copy")) continue;
        }
        if (decodeFileUri(&pbuf, line)) |dec| {
            if (a.dupe(u8, dec)) |owned| list.append(a, owned) catch {} else |_| {}
        }
    }
    return list.items;
}

/// Build a non-colliding destination path in dest_dir:
/// "<base>" if free, else "<stem> - Copy<ext>", "<stem> - Copy (2)<ext>", ...
/// The suffix is in the UI language (services.clipboard.copy_suffix).
/// Directories never split on '.' so "Project.v1" becomes "Project.v1 - Copy".
/// The copy suffix with a number, for example " - Copy (2)".
fn copySuffixN(buf: *[64]u8, n: u32) []const u8 {
    return i18n.print(buf, "services.clipboard.copy_suffix_n", .{n});
}

pub fn uniqueDestPath(
    buf: *[std.fs.max_path_bytes]u8,
    dest_dir: []const u8,
    base: []const u8,
    is_dir: bool,
) ?[:0]const u8 {
    if (std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ dest_dir, base }, 0)) |p| {
        if (!files.exists(p)) return p;
    } else |_| return null;

    const dot = if (is_dir) null else std.mem.lastIndexOfScalar(u8, base, '.');
    const has_ext = dot != null and dot.? > 0;
    const stem = if (has_ext) base[0..dot.?] else base;
    const ext = if (has_ext) base[dot.?..] else "";

    var suffix_buf: [64]u8 = undefined;
    var n: u32 = 1;
    while (n < 1000) : (n += 1) {
        const p = if (n == 1)
            std.fmt.bufPrintSentinel(
                buf,
                "{s}/{s}{s}{s}",
                .{ dest_dir, stem, i18n.t("services.clipboard.copy_suffix"), ext },
                0,
            )
        else
            std.fmt.bufPrintSentinel(
                buf, "{s}/{s}{s}{s}", .{ dest_dir, stem, copySuffixN(&suffix_buf, n), ext }, 0,
            );
        const path = p catch return null;
        if (!files.exists(path)) return path;
    }
    return null;
}

fn isSameOrDescendant(src: []const u8, dst: []const u8) bool {
    const s = std.mem.trimEnd(u8, src, "/");
    const d = std.mem.trimEnd(u8, dst, "/");
    if (s.len == 0 or d.len < s.len) return false;
    if (!std.mem.startsWith(u8, d, s)) return false;
    return d.len == s.len or d[s.len] == '/';
}

/// Copy or move one source path into dest_dir. Returns destination slice in dst_buf.
pub fn copyOrMoveOne(
    src: []const u8,
    dest_dir: []const u8,
    is_cut: bool,
    dst_buf: *[std.fs.max_path_bytes]u8,
) ?[]const u8 {
    var src_buf: [std.fs.max_path_bytes]u8 = undefined;
    const src_z = std.fmt.bufPrintSentinel(&src_buf, "{s}", .{src}, 0) catch return null;
    var st: linux.Statx = undefined;
    const mask: linux.STATX = .{ .TYPE = true, .MODE = true, .SIZE = true };
    const rc = linux.statx(linux.AT.FDCWD, src_z.ptr, linux.AT.SYMLINK_NOFOLLOW, mask, &st);
    if (linux.errno(rc) != .SUCCESS) return null;
    const base = std.fs.path.basename(src);
    if (base.len == 0 or std.mem.eql(u8, base, ".") or std.mem.eql(u8, base, "..")) return null;
    const kind = st.mode & linux.S.IFMT;
    const is_dir = kind == linux.S.IFDIR;
    if (is_dir and isSameOrDescendant(src, dest_dir)) return null;
    if (is_cut) {
        if (std.fs.path.dirname(src)) |parent| {
            const p1 = std.mem.trimEnd(u8, parent, "/");
            const p2 = std.mem.trimEnd(u8, dest_dir, "/");
            if (std.mem.eql(u8, p1, p2)) return null;
        }
    }
    const dst_z = uniqueDestPath(dst_buf, dest_dir, base, is_dir) orelse return null;
    if (is_cut) {
        const mv = linux.errno(linux.renameat2(
            linux.AT.FDCWD, src_z.ptr, linux.AT.FDCWD, dst_z.ptr, .{ .NOREPLACE = true },
        ));
        if (mv == .SUCCESS) return dst_z;
        if (mv == .XDEV) {
            if (copyTree(src_z, dst_z, kind, @intCast(st.mode & 0o777), 0)) {
                _ = removeTree(src_z);
                return dst_z;
            }
        }
        return null;
    }
    if (copyTree(src_z, dst_z, kind, @intCast(st.mode & 0o777), 0)) return dst_z;
    return null;
}

fn copyTree(
    src_z: [:0]const u8,
    dst_z: [:0]const u8,
    kind: u16,
    mode: linux.mode_t,
    depth: u8,
) bool {
    if (depth > 32) return false;
    if (kind == linux.S.IFREG) return copyRegularFile(src_z, dst_z, mode);
    if (kind == linux.S.IFLNK) {
        var link_buf: [std.fs.max_path_bytes]u8 = undefined;
        const n = linux.readlink(src_z.ptr, &link_buf, link_buf.len - 1);
        if (linux.errno(n) != .SUCCESS) return false;
        link_buf[n] = 0;
        const target: [*:0]const u8 = @ptrCast(&link_buf);
        return linux.errno(linux.symlink(target, dst_z.ptr)) == .SUCCESS;
    }
    if (kind != linux.S.IFDIR) return false;
    const dmode: linux.mode_t = if (mode != 0) mode else 0o755;
    if (linux.errno(linux.mkdir(dst_z.ptr, dmode)) != .SUCCESS) return false;
    const dir = c.opendir(src_z.ptr) orelse return false;
    defer _ = c.closedir(dir);
    var ok = true;
    while (c.readdir(dir)) |ent| {
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
        var sb: [std.fs.max_path_bytes]u8 = undefined;
        var db: [std.fs.max_path_bytes]u8 = undefined;
        const child_src = std.fmt.bufPrintSentinel(&sb, "{s}/{s}", .{ src_z, name }, 0) catch {
            ok = false;
            continue;
        };
        const child_dst = std.fmt.bufPrintSentinel(&db, "{s}/{s}", .{ dst_z, name }, 0) catch {
            ok = false;
            continue;
        };
        var cst: linux.Statx = undefined;
        const cmask: linux.STATX = .{ .TYPE = true, .MODE = true };
        const crc = linux.statx(
            linux.AT.FDCWD, child_src.ptr, linux.AT.SYMLINK_NOFOLLOW, cmask, &cst,
        );
        if (linux.errno(crc) != .SUCCESS) {
            ok = false;
            continue;
        }
        const ck = cst.mode & linux.S.IFMT;
        const cm: linux.mode_t = @intCast(cst.mode & 0o777);
        if (!copyTree(child_src, child_dst, ck, cm, depth + 1)) ok = false;
    }
    return ok;
}

pub fn removeTree(path_z: [:0]const u8) bool {
    var st: linux.Statx = undefined;
    const rc = linux.statx(
        linux.AT.FDCWD, path_z.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true }, &st,
    );
    if (linux.errno(rc) != .SUCCESS) return false;
    if ((st.mode & linux.S.IFMT) != linux.S.IFDIR) {
        return linux.errno(linux.unlink(path_z.ptr)) == .SUCCESS;
    }
    if (c.opendir(path_z.ptr)) |dir| {
        defer _ = c.closedir(dir);
        while (c.readdir(dir)) |ent| {
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            var cb_buf: [std.fs.max_path_bytes]u8 = undefined;
            const child = std.fmt.bufPrintSentinel(&cb_buf, "{s}/{s}", .{ path_z, name }, 0) catch
                continue;
            _ = removeTree(child);
        }
    }
    return linux.errno(linux.rmdir(path_z.ptr)) == .SUCCESS;
}

// --- core Wayland drag-and-drop (wl_data_device) -----------------------------

fn dndOfferMime(
    data: ?*anyopaque,
    _: ?*c.struct_wl_data_offer,
    mime: [*c]const u8,
) callconv(.c) void {
    const cb: *Clipboard = @ptrCast(@alignCast(data.?));
    if (mime == null) return;
    const s = std.mem.span(mime);
    if (std.mem.eql(u8, s, "text/uri-list")) cb.dnd_offer_uri = true;
    if (std.mem.eql(u8, s, "x-special/gnome-copied-files")) cb.dnd_offer_gnome = true;
}
fn dndOfferU32(_: ?*anyopaque, _: ?*c.struct_wl_data_offer, _: u32) callconv(.c) void {}
const dnd_offer_listener: c.struct_wl_data_offer_listener = .{
    .offer = dndOfferMime,
    .source_actions = dndOfferU32,
    .action = dndOfferU32,
};

fn dndDataOffer(
    data: ?*anyopaque,
    _: ?*c.struct_wl_data_device,
    offer: ?*c.struct_wl_data_offer,
) callconv(.c) void {
    const cb: *Clipboard = @ptrCast(@alignCast(data.?));
    if (cb.dnd_offer) |old| c.wl_data_offer_destroy(old);
    cb.dnd_offer = offer;
    cb.dnd_offer_uri = false;
    cb.dnd_offer_gnome = false;
    if (offer) |o| _ = c.wl_data_offer_add_listener(o, &dnd_offer_listener, cb);
}

fn dndEnter(
    data: ?*anyopaque,
    _: ?*c.struct_wl_data_device,
    serial: u32,
    surface: ?*c.struct_wl_surface,
    x: c.wl_fixed_t,
    y: c.wl_fixed_t,
    offer: ?*c.struct_wl_data_offer,
) callconv(.c) void {
    const cb: *Clipboard = @ptrCast(@alignCast(data.?));
    cb.dnd_surface = surface;
    cb.dnd_x = @floatCast(c.wl_fixed_to_double(x));
    cb.dnd_y = @floatCast(c.wl_fixed_to_double(y));
    const o = offer orelse return;
    const sf = surface orelse return;
    var ok_target = false;
    if (cb.on_dnd_target) |f| if (cb.dnd_ctx) |cx| {
        ok_target = f(cx, sf);
    };
    const mime: ?[*:0]const u8 = if (!ok_target)
        null
    else if (cb.dnd_offer_gnome)
        "x-special/gnome-copied-files"
    else if (cb.dnd_offer_uri)
        "text/uri-list"
    else
        null;
    c.wl_data_offer_accept(o, serial, mime);
    if (cb.dnd_ver >= 3) {
        const acts: u32 = if (mime != null)
            c.WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY | c.WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE
        else
            c.WL_DATA_DEVICE_MANAGER_DND_ACTION_NONE;
        const pref: u32 = if (mime != null)
            c.WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY
        else
            c.WL_DATA_DEVICE_MANAGER_DND_ACTION_NONE;
        c.wl_data_offer_set_actions(o, acts, pref);
    }
}

fn dndLeave(data: ?*anyopaque, _: ?*c.struct_wl_data_device) callconv(.c) void {
    const cb: *Clipboard = @ptrCast(@alignCast(data.?));
    cb.dnd_surface = null;
}

fn dndMotion(
    data: ?*anyopaque,
    _: ?*c.struct_wl_data_device,
    _: u32,
    x: c.wl_fixed_t,
    y: c.wl_fixed_t,
) callconv(.c) void {
    const cb: *Clipboard = @ptrCast(@alignCast(data.?));
    cb.dnd_x = @floatCast(c.wl_fixed_to_double(x));
    cb.dnd_y = @floatCast(c.wl_fixed_to_double(y));
}

fn dndDrop(data: ?*anyopaque, _: ?*c.struct_wl_data_device) callconv(.c) void {
    const cb: *Clipboard = @ptrCast(@alignCast(data.?));
    const o = cb.dnd_offer orelse return;
    const mime: [*:0]const u8 = if (cb.dnd_offer_gnome)
        "x-special/gnome-copied-files"
    else if (cb.dnd_offer_uri)
        "text/uri-list"
    else
        return;
    cb.cancelDndRead();
    var fds: [2]i32 = .{ -1, -1 };
    if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true })) != .SUCCESS) return;
    c.wl_data_offer_receive(o, mime, fds[1]);
    _ = linux.close(fds[1]);
    if (cb.display) |d| _ = c.wl_display_flush(d);
    cb.dnd_fd = fds[0];
    cb.dnd_handler = .{ .context = cb, .ready = onDndPipe };
    cb.loop.add(cb.dnd_fd, linux.EPOLL.IN | linux.EPOLL.HUP, &cb.dnd_handler) catch {
        cb.cancelDndRead();
    };
}

fn onDndPipe(context: *anyopaque, _: u32) void {
    const cb: *Clipboard = @ptrCast(@alignCast(context));
    if (cb.dnd_fd < 0) return;
    var buf: [4096]u8 = undefined;
    while (true) {
        const n = linux.read(cb.dnd_fd, &buf, buf.len);
        const e = linux.errno(n);
        if (e == .AGAIN) return;
        if (e == .INTR) continue;
        if (e != .SUCCESS or n == 0) break;
        if (cb.dnd_data.items.len + n <= max_text_bytes) {
            cb.dnd_data.ensureUnusedCapacity(cb.gpa, n) catch break;
            for (buf[0..n]) |b| cb.dnd_data.appendAssumeCapacity(b);
        }
    }
    if (cb.dnd_offer) |o| {
        if (cb.dnd_ver >= 3) c.wl_data_offer_finish(o);
        c.wl_data_offer_destroy(o);
        cb.dnd_offer = null;
    }
    const sf = cb.dnd_surface;
    const x = cb.dnd_x;
    const y = cb.dnd_y;
    const has_data = cb.dnd_data.items.len > 0;
    if (cb.dnd_fd >= 0) {
        cb.loop.remove(cb.dnd_fd);
        _ = linux.close(cb.dnd_fd);
        cb.dnd_fd = -1;
    }
    if (has_data) if (sf) |s| if (cb.on_dnd_drop) |f| if (cb.dnd_ctx) |cx| {
        f(cx, s, x, y, cb.dnd_data.items);
    };
    cb.dnd_data.clearAndFree(cb.gpa);
    cb.dnd_surface = null;
}

fn dndSelection(
    _: ?*anyopaque,
    _: ?*c.struct_wl_data_device,
    _: ?*c.struct_wl_data_offer,
) callconv(.c) void {}
const dnd_device_listener: c.struct_wl_data_device_listener = .{
    .data_offer = dndDataOffer,
    .enter = dndEnter,
    .leave = dndLeave,
    .motion = dndMotion,
    .drop = dndDrop,
    .selection = dndSelection,
};

fn copyRegularFile(src: [:0]const u8, dst: [:0]const u8, mode: linux.mode_t) bool {
    const r_rc = linux.open(src.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(r_rc) != .SUCCESS) return false;
    const rfd: i32 = @intCast(r_rc);
    defer _ = linux.close(rfd);
    const w_rc = linux.open(dst.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, if (mode != 0) mode else 0o644);
    if (linux.errno(w_rc) != .SUCCESS) return false;
    const wfd: i32 = @intCast(w_rc);
    var ok = true;
    var chunk: [16384]u8 = undefined;
    while (true) {
        const n = linux.read(rfd, &chunk, chunk.len);
        const re = linux.errno(n);
        if (re == .INTR) continue;
        if (re != .SUCCESS) {
            ok = false;
            break;
        }
        if (n == 0) break;
        var pos: usize = 0;
        while (pos < n) {
            const wn = linux.write(wfd, chunk[pos..n].ptr, n - pos);
            const we = linux.errno(wn);
            if (we == .INTR) continue;
            if (we != .SUCCESS or wn == 0) {
                ok = false;
                break;
            }
            pos += wn;
        }
        if (!ok) break;
    }
    _ = linux.close(wfd);
    if (!ok) _ = linux.unlink(dst.ptr);
    return ok;
}

// --- tests -------------------------------------------------------------------

test "gnome-copied-files encode, uri-list convert and UTF-8 percent decode" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const paths = [_][]const u8{ "/home/u/桌面/hello world.txt", "/home/u/notes.md" };
    const encoded = encodeGnomeFiles(a, &paths, true).?;
    try std.testing.expect(std.mem.startsWith(u8, encoded, "cut\nfile:///home/u/%E6%A1%8C%E9%9D%A2/hello%20world.txt\nfile:///home/u/notes.md"));
    const uris = gnomeToUriList(a, encoded).?;
    try std.testing.expect(std.mem.indexOf(u8, uris, "file:///home/u/notes.md\r\n") != null);
    var is_cut = false;
    const parsed = parseFileList(a, encoded, &is_cut);
    try std.testing.expect(is_cut);
    try std.testing.expectEqual(@as(usize, 2), parsed.len);
    try std.testing.expectEqualStrings("/home/u/桌面/hello world.txt", parsed[0]);
    try std.testing.expectEqualStrings("/home/u/notes.md", parsed[1]);
}

test "copy and cut file paste with collision-free naming" {
    var tmpl = "/tmp/calico-clip-test-XXXXXX".*;
    const raw_dir = c.mkdtemp(&tmpl) orelse return error.SkipZigTest;
    const root = std.mem.span(raw_dir);
    var b1: [256]u8 = undefined;
    var b2: [256]u8 = undefined;
    var b3: [256]u8 = undefined;
    const src_dir = try std.fmt.bufPrint(&b1, "{s}/src", .{root});
    const dst_dir = try std.fmt.bufPrint(&b2, "{s}/dst", .{root});
    try std.testing.expect(files.makePath(src_dir));
    try std.testing.expect(files.makePath(dst_dir));
    const src_file = try std.fmt.bufPrintSentinel(&b3, "{s}/readme.txt", .{src_dir}, 0);
    try std.testing.expect(files.writeAtomic(src_file, "hello calico\n"));

    var d1: [std.fs.max_path_bytes]u8 = undefined;
    const p1 = copyOrMoveOne(src_file, dst_dir, false, &d1).?;
    try std.testing.expect(std.mem.endsWith(u8, p1, "/readme.txt"));
    var d2: [std.fs.max_path_bytes]u8 = undefined;
    const p2 = copyOrMoveOne(src_file, dst_dir, false, &d2).?;
    try std.testing.expect(std.mem.endsWith(u8, p2, "/readme - Copy.txt"));

    // Cut moves src_file into dst_dir as "readme - Copy (2).txt" and removes src_file.
    var d3: [std.fs.max_path_bytes]u8 = undefined;
    const p3 = copyOrMoveOne(src_file, dst_dir, true, &d3).?;
    try std.testing.expect(std.mem.endsWith(u8, p3, "/readme - Copy (2).txt"));
    try std.testing.expect(!files.exists(src_file));

    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const p1z = try arena.allocator().dupeSentinel(u8, p1, 0);
    const p2z = try arena.allocator().dupeSentinel(u8, p2, 0);
    const p3z = try arena.allocator().dupeSentinel(u8, p3, 0);
    try std.testing.expectEqualStrings(
        "hello calico\n",
        files.read(arena.allocator(), p1z, 1024).?,
    );
    _ = linux.unlink(p1z.ptr);
    _ = linux.unlink(p2z.ptr);
    _ = linux.unlink(p3z.ptr);
    const sdz = try arena.allocator().dupeSentinel(u8, src_dir, 0);
    const ddz = try arena.allocator().dupeSentinel(u8, dst_dir, 0);
    const rz = try arena.allocator().dupeSentinel(u8, root, 0);
    _ = linux.rmdir(sdz.ptr);
    _ = linux.rmdir(ddz.ptr);
    _ = linux.rmdir(rz.ptr);
}

test "history deduplication, pin retention and PNG dimension header" {
    var loop = try loop_mod.Loop.init();
    defer loop.deinit();
    var cb: Clipboard = undefined;
    cb = .{ .gpa = std.testing.allocator, .loop = &loop };
    defer cb.deinit();
    try std.testing.expect(cb.record(.text, "txt", "first item", false, 0, 0));
    try std.testing.expect(cb.record(.text, "txt", "second item", false, 0, 0));
    try std.testing.expectEqual(@as(usize, 2), cb.item_n);
    try std.testing.expectEqualStrings("second item", cb.items[0].previewText());
    // Recording "first item" again bumps it to index 0 without duplicating.
    try std.testing.expect(cb.record(.text, "txt", "first item", false, 0, 0));
    try std.testing.expectEqual(@as(usize, 2), cb.item_n);
    try std.testing.expectEqualStrings("first item", cb.items[0].previewText());
    cb.togglePin(0);
    cb.clearUnpinned();
    try std.testing.expectEqual(@as(usize, 1), cb.item_n);
    try std.testing.expect(cb.items[0].pinned);

    // Fake 24-byte PNG header with 1920x1080 dimensions.
    var png = [_]u8{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n', 0, 0, 0, 13, 'I', 'H', 'D', 'R', 0, 0, 0x07, 0x80, 0, 0, 0x04, 0x38 };
    const dims = imageDims(&png);
    try std.testing.expectEqual(@as(u16, 1920), dims[0]);
    try std.testing.expectEqual(@as(u16, 1080), dims[1]);
}

test "recursive dotted folder copy and self-descendant guard" {
    var tmpl = "/tmp/calico-dir-copy-XXXXXX".*;
    const raw = c.mkdtemp(&tmpl) orelse return error.SkipZigTest;
    const root = std.mem.span(raw);
    var b1: [256]u8 = undefined;
    var b2: [256]u8 = undefined;
    var b3: [256]u8 = undefined;
    const folder = try std.fmt.bufPrint(&b1, "{s}/Project.v1.2", .{root});
    const nested = try std.fmt.bufPrint(&b2, "{s}/sub", .{folder});
    try std.testing.expect(files.makePath(nested));
    const leaf = try std.fmt.bufPrintSentinel(&b3, "{s}/note.txt", .{nested}, 0);
    try std.testing.expect(files.writeAtomic(leaf, "nested ok"));

    // Copying a folder into itself or a descendant must be rejected.
    var guard_buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.testing.expect(copyOrMoveOne(folder, folder, false, &guard_buf) == null);
    try std.testing.expect(copyOrMoveOne(folder, nested, false, &guard_buf) == null);

    // Duplicating a dotted folder into the same parent keeps full name before " - Copy" (the test
    // language is English).
    var dup_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dup = copyOrMoveOne(folder, root, false, &dup_buf).?;
    try std.testing.expect(std.mem.endsWith(u8, dup, "/Project.v1.2 - Copy"));

    var chk: [std.fs.max_path_bytes]u8 = undefined;
    const dup_leaf = try std.fmt.bufPrintSentinel(&chk, "{s}/sub/note.txt", .{dup}, 0);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("nested ok", files.read(arena.allocator(), dup_leaf, 64).?);

    var rz: [256]u8 = undefined;
    const root_z = try std.fmt.bufPrintSentinel(&rz, "{s}", .{root}, 0);
    _ = removeTree(root_z);
}
