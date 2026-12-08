// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! XDG Desktop Portal FileChooser client (org.freedesktop.portal.FileChooser).
//! Runs on a short-lived worker thread with a private SyncBus connection and
//! wakes the main epoll loop via eventfd, keeping zero idle sockets or memory.
const std = @import("std");
const linux = std.os.linux;
const config = @import("../core/config.zig");
const dbus = @import("../core/dbus.zig");
const files = @import("../core/files.zig");
const loop_mod = @import("../core/loop.zig");
const memory = @import("../core/memory.zig");

pub const Kind = enum(u8) {
    none,
    wallpaper_dir,
    dynamic_video,
    avatar_image,
    app_icon,
    tray_icon_dir,
};

pub const DoneFn = *const fn (ctx: *anyopaque, kind: Kind, path: ?[]const u8) void;

pub const Picker = struct {
    gpa: std.mem.Allocator = undefined,
    loop: ?*loop_mod.Loop = null,
    efd: i32 = -1,
    handler: loop_mod.Handler = undefined,
    thread: ?std.Thread = null,
    busy: bool = false,
    seq: u32 = 0,
    kind: Kind = .none,
    directory: bool = false,
    title_buf: [64]u8 = @splat(0),
    title_len: u8 = 0,
    /// The folder that the chooser shows first. Empty: the portal default.
    folder_buf: [512]u8 = undefined,
    folder_len: u16 = 0,
    ok: bool = false,
    result: config.FixedPath = .{},
    cb_ctx: *anyopaque = undefined,
    cb: ?DoneFn = null,

    pub fn init(
        p: *Picker,
        gpa: std.mem.Allocator,
        loop: *loop_mod.Loop,
        ctx: *anyopaque,
        cb: DoneFn,
    ) void {
        p.* = .{ .gpa = gpa, .loop = loop, .cb_ctx = ctx, .cb = cb };
        const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) return;
        p.efd = @intCast(rc);
        p.handler = .{ .context = p, .ready = onReady };
        loop.add(p.efd, linux.EPOLL.IN, &p.handler) catch {
            _ = linux.close(p.efd);
            p.efd = -1;
        };
    }

    pub fn deinit(p: *Picker) void {
        if (p.thread) |t| t.join();
        p.thread = null;
        p.busy = false;
        if (p.efd >= 0) {
            if (p.loop) |lp| lp.remove(p.efd);
            _ = linux.close(p.efd);
            p.efd = -1;
        }
    }

    pub fn open(p: *Picker, kind: Kind, title: []const u8, directory: bool) bool {
        return p.openAt(kind, title, directory, "");
    }

    /// Like open, but the chooser shows folder first. An empty folder or a
    /// folder that is too long uses the portal default.
    pub fn openAt(
        p: *Picker,
        kind: Kind,
        title: []const u8,
        directory: bool,
        folder: []const u8,
    ) bool {
        if (p.efd < 0 or p.busy) return false;
        // The worker thread reads the folder later, so keep a copy.
        // Keep one byte for the NUL that the portal needs.
        const fit = folder.len < p.folder_buf.len;
        p.folder_len = if (fit) @intCast(folder.len) else 0;
        for (0..p.folder_len) |i| p.folder_buf[i] = folder[i];
        p.folder_buf[p.folder_len] = 0;
        p.seq +%= 1;
        p.kind = kind;
        p.directory = directory;
        p.ok = false;
        p.result.len = 0;
        const n = @min(title.len, p.title_buf.len);
        for (0..n) |i| p.title_buf[i] = title[i];
        p.title_len = @intCast(n);
        p.busy = true;
        p.thread = std.Thread.spawn(.{}, workerMain, .{p}) catch {
            p.busy = false;
            return false;
        };
        return true;
    }

    fn titleSlice(p: *const Picker) []const u8 {
        return p.title_buf[0..p.title_len];
    }
};

fn onReady(ctx: *anyopaque, _: u32) void {
    const p: *Picker = @ptrCast(@alignCast(ctx));
    var cnt: u64 = 0;
    _ = linux.read(p.efd, std.mem.asBytes(&cnt).ptr, 8);
    if (p.thread) |t| t.join();
    p.thread = null;
    p.busy = false;
    const kind = p.kind;
    p.kind = .none;
    if (p.cb) |cb| cb(p.cb_ctx, kind, if (p.ok) p.result.slice() else null);
}

fn workerMain(p: *Picker) void {
    defer {
        const one: u64 = 1;
        _ = linux.write(p.efd, std.mem.asBytes(&one).ptr, 8);
    }
    var arena: std.heap.ArenaAllocator = .init(p.gpa);
    defer {
        arena.deinit();
        memory.trimHeap();
    }
    const a = arena.allocator();
    const addr = files.busAddress(a);
    if (addr.len == 0) return;
    var bus = dbus.SyncBus.open(a, addr) catch return;
    defer bus.close();

    const rule =
        "type='signal',sender='org.freedesktop.portal.Desktop'," ++
        "interface='org.freedesktop.portal.Request',member='Response'";
    _ = bus.call(a, .{
        .destination = "org.freedesktop.DBus",
        .path = "/org/freedesktop/DBus",
        .interface = "org.freedesktop.DBus",
        .member = "AddMatch",
        .signature = "s",
        .args = &.{.{ .string = rule }},
    }) catch return;

    var tok_buf: [32]u8 = undefined;
    const tok = std.fmt.bufPrint(&tok_buf, "calico_pick_{d}", .{p.seq}) catch "calico_pick";
    const v_tok = dbus.variant(a, "s", .{ .string = tok }) catch return;
    const v_dir = dbus.variant(a, "b", .{ .boolean = p.directory }) catch return;
    var opts_buf = [_]dbus.Entry{
        .{ .key = .{ .string = "handle_token" }, .value = v_tok },
        .{ .key = .{ .string = "directory" }, .value = v_dir },
        undefined,
    };
    var n_opts: usize = 2;
    if (p.folder_len > 0) {
        // current_folder is a byte array ('ay') that ends with a NUL.
        const z = p.folder_buf[0 .. p.folder_len + 1];
        const v_folder = dbus.variant(a, "ay", .{ .bytes = z }) catch return;
        opts_buf[2] = .{ .key = .{ .string = "current_folder" }, .value = v_folder };
        n_opts = 3;
    }
    const opts = opts_buf[0..n_opts];
    const reply = bus.call(a, .{
        .destination = "org.freedesktop.portal.Desktop",
        .path = "/org/freedesktop/portal/desktop",
        .interface = "org.freedesktop.portal.FileChooser",
        .member = "OpenFile",
        .signature = "ssa{sv}",
        .args = &.{
            .{ .string = "" },
            .{ .string = p.titleSlice() },
            .{ .dict = opts },
        },
    }) catch return;
    const req_path = reply.arg(0).str() orelse "";

    bus.setTimeoutSec(120);
    while (true) {
        const m = bus.nextMessage(a) catch return;
        if (m.kind != .signal) continue;
        if (!m.is("org.freedesktop.portal.Request", "Response")) continue;
        if (req_path.len > 0 and !std.mem.eql(u8, m.path, req_path)) continue;
        const code = m.arg(0).number() orelse 1;
        if (code != 0) return;
        const uris = m.arg(1).get("uris") orelse return;
        const first = uris.first() orelse return;
        var decoded: [256]u8 = undefined;
        if (decodeFileUri(first, &decoded)) |path| {
            p.result.set(path);
            p.ok = true;
        }
        return;
    }
}

fn hexNibble(ch: u8) ?u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => null,
    };
}

/// Convert a file:// URI (with percent-encoding) to a local POSIX path.
pub fn decodeFileUri(uri: []const u8, out: []u8) ?[]const u8 {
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
        if (n >= out.len) return null;
        if (rest[i] == '%' and i + 2 < rest.len) {
            if (hexNibble(rest[i + 1])) |hi| if (hexNibble(rest[i + 2])) |lo| {
                out[n] = (hi << 4) | lo;
                n += 1;
                i += 3;
                continue;
            };
        }
        out[n] = rest[i];
        n += 1;
        i += 1;
    }
    while (n > 1 and out[n - 1] == '/') n -= 1;
    return out[0..n];
}

test "decodeFileUri decodes ASCII, spaces, UTF-8 Chinese, and rejects non-file" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings(
        "/home/alice/Pictures/Wallpapers",
        decodeFileUri("file:///home/alice/Pictures/Wallpapers/", &buf).?,
    );
    try std.testing.expectEqualStrings(
        "/home/alice/My Walls/壁纸",
        decodeFileUri("file:///home/alice/My%20Walls/%E5%A3%81%E7%BA%B8/", &buf).?,
    );
    try std.testing.expectEqualStrings(
        "/tmp/a.mp4",
        decodeFileUri("file://localhost/tmp/a.mp4", &buf).?,
    );
    try std.testing.expectEqualStrings("/", decodeFileUri("file:///", &buf).?);
    try std.testing.expect(decodeFileUri("https://example.com/a", &buf) == null);
}
