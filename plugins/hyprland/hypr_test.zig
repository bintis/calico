// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Tests for the Hyprland IPC client (hypr.zig). A fake Hyprland serves reply
//! fixtures on the request socket and counts the connections. The tests write
//! the events to the event socket.
const std = @import("std");
const linux = std.os.linux;
const hypr = @import("ipc.zig");
const api = @import("shell").sdk;
const loop_mod = api.loop_mod;
const config = api.config;

// Reply fixtures in the JSON layout of Hyprland 0.57.2 (src/ipc/s1/Commands.cpp).
const workspaces_json =
    \\[{
    \\    "address": "0x5581a0",
    \\    "id": 1,
    \\    "type": "numbered",
    \\    "name": "1",
    \\    "monitor": "DP-1",
    \\    "monitorID": 0,
    \\    "windows": 2,
    \\    "hasfullscreen": false,
    \\    "lastwindow": "0x55d161f000",
    \\    "lastwindowtitle": "Tabs",
    \\    "ispersistent": false,
    \\    "tiledLayout": "scrolling"
    \\},{
    \\    "address": "0x5581b0",
    \\    "id": 2,
    \\    "type": "numbered",
    \\    "name": "2",
    \\    "monitor": "DP-1",
    \\    "monitorID": 0,
    \\    "windows": 1,
    \\    "hasfullscreen": false,
    \\    "lastwindow": "0x55d1620000",
    \\    "lastwindowtitle": "Chat",
    \\    "ispersistent": false,
    \\    "tiledLayout": "scrolling"
    \\},{
    \\    "address": "0x5581c0",
    \\    "type": "special",
    \\    "name": "special:minimized",
    \\    "monitor": "DP-1",
    \\    "monitorID": null,
    \\    "windows": 0,
    \\    "hasfullscreen": false,
    \\    "lastwindow": "0x0",
    \\    "lastwindowtitle": "",
    \\    "ispersistent": false,
    \\    "tiledLayout": "scrolling"
    \\}]
;

// The special workspace with an id has an empty line, as Hyprland prints it.
const monitors_json =
    \\[{
    \\    "id": 0,
    \\    "name": "DP-1",
    \\    "description": "LG Electronics LG ULTRAGEAR+ 0x0001",
    \\    "make": "LG Electronics",
    \\    "model": "LG ULTRAGEAR+",
    \\    "serial": "0x0001",
    \\    "width": 3840,
    \\    "height": 2160,
    \\    "physicalWidth": 600,
    \\    "physicalHeight": 340,
    \\    "refreshRate": 159.97501,
    \\    "x": 0,
    \\    "y": 0,
    \\    "activeWorkspace": {
    \\        "address": "0x5581a0",
    \\        "id": 1,
    \\        "type": "numbered",
    \\        "name": "1"
    \\    },
    \\    "specialWorkspace": {
    \\        "address": "0x5581c0",
    \\        "id": -98,
    \\
    \\        "type": "special",
    \\        "name": "special:minimized"
    \\    },
    \\    "reserved": [0, 40, 0, 0],
    \\    "scale": 2.00,
    \\    "transform": 0,
    \\    "focused": true,
    \\    "dpmsStatus": true,
    \\    "vrr": false,
    \\    "solitary": "0",
    \\    "solitaryBlockedBy": null,
    \\    "activelyTearing": false,
    \\    "tearingBlockedBy": null,
    \\    "directScanoutTo": "0",
    \\    "directScanoutBlockedBy": null,
    \\    "disabled": false,
    \\    "currentFormat": "XRGB8888",
    \\    "mirrorOf": "none",
    \\    "availableModes": ["3840x2160@159.98Hz","3840x2160@144.00Hz","3840x2160@120.00Hz",
    \\"3840x2160@60.00Hz","2560x1440@159.98Hz","2560x1440@120.00Hz","2560x1440@60.00Hz",
    \\"1920x1080@159.98Hz","1920x1080@120.00Hz","1920x1080@60.00Hz","1280x720@60.00Hz",
    \\"1024x768@60.00Hz","800x600@60.00Hz","640x480@60.00Hz"],
    \\    "colorManagementPreset": "srgb",
    \\    "sdrBrightness": 1.00,
    \\    "sdrSaturation": 1.00,
    \\    "sdrMinLuminance": 0.20,
    \\    "sdrMaxLuminance": 80,
    \\    "hardwareCursorsInUse": true,
    \\    "hardwareDetails": {
    \\        "backend": "drm",
    \\        "hdr": true,
    \\        "chroma": false,
    \\        "bt2020": true,
    \\        "vrrCapable": true
    \\    }
    \\},{
    \\    "id": 1,
    \\    "name": "HDMI-A-1",
    \\    "description": "Dell Inc. DELL U2720Q 0x0002",
    \\    "make": "Dell Inc.",
    \\    "model": "DELL U2720Q",
    \\    "serial": "0x0002",
    \\    "width": 2160,
    \\    "height": 3840,
    \\    "physicalWidth": 600,
    \\    "physicalHeight": 340,
    \\    "refreshRate": 60.00000,
    \\    "x": 1920,
    \\    "y": 0,
    \\    "activeWorkspace": {
    \\        "address": "0x5581b0",
    \\        "id": 2,
    \\        "type": "numbered",
    \\        "name": "2"
    \\    },
    \\    "specialWorkspace": {
    \\        "address": "",
    \\        "type": "",
    \\        "name": ""
    \\    },
    \\    "reserved": [0, 0, 0, 0],
    \\    "scale": 1.50,
    \\    "transform": 1,
    \\    "focused": false,
    \\    "dpmsStatus": true,
    \\    "vrr": false,
    \\    "disabled": false,
    \\    "currentFormat": "XRGB8888",
    \\    "mirrorOf": "none",
    \\    "availableModes": ["3840x2160@60.00Hz","2560x1440@60.00Hz","1920x1080@60.00Hz"],
    \\    "colorManagementPreset": "srgb",
    \\    "sdrBrightness": 1.00,
    \\    "sdrSaturation": 1.00,
    \\    "hardwareDetails": {
    \\        "backend": "drm",
    \\        "hdr": false,
    \\        "chroma": false,
    \\        "bt2020": false,
    \\        "vrrCapable": false
    \\    }
    \\}]
;

const kitty_json =
    \\{
    \\    "address": "0x55d161e7b0",
    \\    "mapped": true,
    \\    "hidden": false,
    \\    "visible": true,
    \\    "acceptsInput": true,
    \\    "at": [10, 50],
    \\    "size": [900, 1000],
    \\    "workspace": {
    \\        "address": "0x5581a0",
    \\        "id": 1,
    \\        "type": "numbered",
    \\        "name": "1"
    \\    },
    \\    "floating": false,
    \\    "monitor": 0,
    \\    "class": "kitty",
    \\    "title": "zsh",
    \\    "initialClass": "kitty",
    \\    "initialTitle": "kitty",
    \\    "pid": 4100,
    \\    "xwayland": false,
    \\    "pinned": false,
    \\    "fullscreen": 0,
    \\    "fullscreenClient": 0,
    \\    "grouped": [],
    \\    "tags": [],
    \\    "swallowing": "0x0",
    \\    "focusHistoryID": 1,
    \\    "inhibitingIdle": false,
    \\    "stableId": "18000001"
    \\}
;

// The title has JSON escapes. The parser must allocate this one string.
const firefox_json =
    \\{
    \\    "address": "0x55d161f000",
    \\    "mapped": true,
    \\    "hidden": false,
    \\    "at": [920, 50],
    \\    "size": [990, 1000],
    \\    "workspace": {
    \\        "address": "0x5581a0",
    \\        "id": 1,
    \\        "type": "numbered",
    \\        "name": "1"
    \\    },
    \\    "floating": false,
    \\    "monitor": 0,
    \\    "class": "firefox",
    \\    "title": "Tabs \"quoted\" \\ end",
    \\    "initialClass": "firefox",
    \\    "initialTitle": "Mozilla Firefox",
    \\    "pid": 4200,
    \\    "fullscreen": 0,
    \\    "focusHistoryID": 0,
    \\    "stableId": "18000002"
    \\}
;

const telegram_json =
    \\{
    \\    "address": "0x55d1620000",
    \\    "mapped": true,
    \\    "hidden": false,
    \\    "at": [2000, 80],
    \\    "size": [800, 900],
    \\    "workspace": {
    \\        "address": "0x5581b0",
    \\        "id": 2,
    \\        "type": "numbered",
    \\        "name": "2"
    \\    },
    \\    "floating": true,
    \\    "monitor": 1,
    \\    "class": "org.telegram.desktop",
    \\    "title": "Chat",
    \\    "initialClass": "org.telegram.desktop",
    \\    "initialTitle": "Telegram",
    \\    "pid": 4300,
    \\    "fullscreen": 0,
    \\    "focusHistoryID": 2,
    \\    "stableId": "18000003"
    \\}
;

const mpv_json =
    \\{
    \\    "address": "0x55d1621000",
    \\    "mapped": true,
    \\    "hidden": false,
    \\    "at": [100, 100],
    \\    "size": [640, 360],
    \\    "workspace": {
    \\        "address": "0x5581a0",
    \\        "id": 1,
    \\        "type": "numbered",
    \\        "name": "1"
    \\    },
    \\    "floating": true,
    \\    "monitor": 0,
    \\    "class": "mpv",
    \\    "title": "video.mkv",
    \\    "initialClass": "mpv",
    \\    "initialTitle": "mpv",
    \\    "pid": 4400,
    \\    "fullscreen": 0,
    \\    "focusHistoryID": 0,
    \\    "stableId": "18000004"
    \\}
;

// The plain reply of the "imecursor" command in the patched Hyprland:
// state (1 = exact box), x, y, w, h, monitor.
const ime_cursor_reply = "1,640,420,2,18,DP-1";

const clients_json = "[" ++ kitty_json ++ "," ++ firefox_json ++ "," ++ telegram_json ++ "]";
const clients_with_mpv_json = "[" ++ kitty_json ++ "," ++ firefox_json ++ "," ++ telegram_json ++
    "," ++ mpv_json ++ "]";

/// A blocking Unix listening socket at \`path\`.
fn listenAt(path: []const u8) !i32 {
    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    if (path.len >= addr.path.len) return error.SkipZigTest;
    _ = try std.fmt.bufPrint(&addr.path, "{s}", .{path});
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return error.Socket;
    const fd: i32 = @intCast(rc);
    errdefer _ = linux.close(fd);
    const len = @sizeOf(linux.sockaddr.un);
    if (linux.errno(linux.bind(fd, @ptrCast(&addr), len)) != .SUCCESS) return error.Bind;
    if (linux.errno(linux.listen(fd, 8)) != .SUCCESS) return error.Listen;
    return fd;
}

fn sendAll(fd: i32, text: []const u8) void {
    var done: usize = 0;
    while (done < text.len) {
        const n = linux.write(fd, text.ptr + done, text.len - done);
        if (linux.errno(n) != .SUCCESS) return;
        done += n;
    }
}

/// A fake Hyprland: a thread answers the request socket, and the test owns the
/// event socket.
const Fake = struct {
    tmp: std.testing.TmpDir,
    runtime_buf: [std.fs.max_path_bytes]u8 = undefined,
    runtime_len: usize = 0,
    loop: loop_mod.Loop = undefined,
    request_fd: i32 = -1,
    events_fd: i32 = -1,
    events_conn: i32 = -1,
    thread: ?std.Thread = null,
    connections: std.atomic.Value(u32) = .init(0),
    head: api.Header = .{},
    log: [4096]u8 = undefined,
    log_len: usize = 0,
    clients: []const u8 = clients_json,
    active: []const u8 = firefox_json,
    verb_reply: []const u8 = "ok",

    fn start(f: *Fake) !void {
        const n = try f.tmp.dir.realPath(std.testing.io, &f.runtime_buf);
        f.runtime_len = n;
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        _ = linux.mkdir(try std.fmt.bufPrintSentinel(&buf, "{s}/hypr", .{f.runtime()}, 0), 0o700);
        _ = linux.mkdir(try std.fmt.bufPrintSentinel(&buf, "{s}/hypr/s", .{f.runtime()}, 0), 0o700);
        f.request_fd = try listenAt(try f.socketPath(&buf));
        const events = try std.fmt.bufPrint(&buf, "{s}/hypr/s/.socket2.sock", .{f.runtime()});
        f.events_fd = try listenAt(events);
        f.loop = try loop_mod.Loop.init();
        f.thread = try std.Thread.spawn(.{}, serve, .{f});
    }

    fn runtime(f: *const Fake) []const u8 {
        return f.runtime_buf[0..f.runtime_len];
    }

    fn socketPath(f: *const Fake, buf: []u8) ![]const u8 {
        return std.fmt.bufPrint(buf, "{s}/hypr/s/.socket.sock", .{f.runtime()});
    }

    /// Connect \`h\` to this fake. Hypr.init makes the first refresh.
    fn attach(f: *Fake, h: *hypr.Hypr, gpa: std.mem.Allocator) !void {
        h.init(&f.head, gpa, &f.loop, f.runtime(), "s");
        if (!h.head.available) return error.SkipZigTest;
        const rc = linux.accept4(f.events_fd, null, null, linux.SOCK.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return error.Accept;
        f.events_conn = @intCast(rc);
    }

    fn stop(f: *Fake) void {
        // The shutdown ends the accept call of the thread.
        if (f.request_fd >= 0) _ = linux.shutdown(f.request_fd, linux.SHUT.RDWR);
        if (f.thread) |t| {
            t.join();
            f.loop.deinit();
        }
        for ([_]i32{ f.request_fd, f.events_fd, f.events_conn }) |fd| {
            if (fd >= 0) _ = linux.close(fd);
        }
        f.tmp.cleanup();
    }

    fn serve(f: *Fake) void {
        while (true) {
            const rc = linux.accept4(f.request_fd, null, null, linux.SOCK.CLOEXEC);
            if (linux.errno(rc) != .SUCCESS) return;
            const conn: i32 = @intCast(rc);
            defer _ = linux.close(conn);
            var buf: [2048]u8 = undefined;
            const n = linux.read(conn, &buf, buf.len);
            if (linux.errno(n) != .SUCCESS) continue;
            const request = buf[0..n];
            const line = std.fmt.bufPrint(f.log[f.log_len..], "{s}\n", .{request}) catch "";
            f.log_len += line.len;
            _ = f.connections.fetchAdd(1, .acq_rel);
            if (!std.mem.startsWith(u8, request, "[[BATCH]]")) {
                sendAll(conn, f.reply(request));
                continue;
            }
            // Hyprland puts "\n\n\n" between the replies of a batch and writes
            // them as one reply.
            var all: [64 << 10]u8 = undefined;
            var len: usize = 0;
            var items = std.mem.splitScalar(u8, request["[[BATCH]]".len..], ';');
            while (items.next()) |item| {
                const gap: []const u8 = if (len == 0) "" else "\n\n\n";
                const rest = all[len..];
                const part = std.fmt.bufPrint(rest, "{s}{s}", .{ gap, f.reply(item) }) catch break;
                len += part.len;
            }
            sendAll(conn, all[0..len]);
        }
    }

    fn reply(f: *const Fake, command: []const u8) []const u8 {
        if (std.mem.eql(u8, command, "j/workspaces")) return workspaces_json;
        if (std.mem.startsWith(u8, command, "j/monitors")) return monitors_json;
        if (std.mem.eql(u8, command, "j/clients")) return f.clients;
        if (std.mem.eql(u8, command, "j/activewindow")) return f.active;
        if (std.mem.eql(u8, command, "imecursor")) return ime_cursor_reply;
        for ([_][]const u8{ "dispatch ", "eval ", "setcursor " }) |verb| {
            if (std.mem.startsWith(u8, command, verb)) return f.verb_reply;
        }
        return "unknown request";
    }

    /// The requests since the last call, one request in each line.
    fn requests(f: *Fake) []const u8 {
        defer f.log_len = 0;
        return f.log[0..f.log_len];
    }

    fn count(f: *const Fake) u32 {
        return f.connections.load(.acquire);
    }

    /// Write event lines to the event socket and let \`h\` read them.
    fn emit(f: *Fake, h: *hypr.Hypr, events: []const u8) void {
        sendAll(f.events_conn, events);
        h.handler.ready(h.handler.context, 0);
    }
};

test "the snapshot monitor row has 13 fields and allocates less than Monitor" {
    try std.testing.expectEqual(27, @typeInfo(hypr.Monitor).@"struct".field_names.len);
    const row_fields = @typeInfo(api.MonitorRow).@"struct".field_names;
    try std.testing.expectEqual(13, row_fields.len);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const opts = std.json.ParseOptions{ .ignore_unknown_fields = true, .allocate = .alloc_always };
    const parse = std.json.parseFromSliceLeaky;
    var full_count = std.testing.FailingAllocator.init(arena.allocator(), .{});
    const full = try parse([]const hypr.Monitor, full_count.allocator(), monitors_json, opts);
    var row_count = std.testing.FailingAllocator.init(arena.allocator(), .{});
    const rows = try parse([]const api.MonitorRow, row_count.allocator(), monitors_json, opts);
    // The row does not copy the mode list and the hardware strings.
    try std.testing.expect(row_count.allocated_bytes * 2 < full_count.allocated_bytes);
    try std.testing.expect(row_count.allocations * 2 < full_count.allocations);
    try std.testing.expectEqual(2, rows.len);
    inline for (row_fields) |name| {
        try std.testing.expectEqualDeep(@field(full[0], name), @field(rows[0], name));
        try std.testing.expectEqualDeep(@field(full[1], name), @field(rows[1], name));
    }
    try std.testing.expectEqualStrings("special:minimized", rows[0].specialWorkspace.name);
    try std.testing.expectEqual([2]f32{ 1920, 1080 }, rows[0].logicalSize());
    // The second monitor has a rotation of 90 degrees.
    try std.testing.expectEqual([2]f32{ 2560, 1440 }, rows[1].logicalSize());
}

test "refresh loads the four parts of the snapshot with one batch request" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    try std.testing.expectEqual(1, fake.count());
    try std.testing.expectEqualStrings(
        "[[BATCH]]j/workspaces;j/clients;j/activewindow;j/monitors\n",
        fake.requests(),
    );
    const snap = h.head.snapshot;
    try std.testing.expectEqual(3, snap.workspaces.len);
    try std.testing.expectEqualStrings("special:minimized", snap.workspaces[2].name);
    try std.testing.expectEqual(2, snap.monitors.len);
    try std.testing.expectEqual(1, snap.monitors[0].activeWorkspace.id);
    try std.testing.expectEqual(-98, snap.monitors[0].specialWorkspace.id);
    try std.testing.expectEqual(3, snap.clients.len);
    try std.testing.expectEqualStrings("0x55d161f000", snap.active);
    try std.testing.expectEqualStrings("firefox", snap.activeClient().?.class);
    try std.testing.expect(!h.head.stale and h.head.changed);
    // The arenas do not grow when the same replies come again. The reply text
    // has about 7 KiB. The monitor rows have their own small arena.
    for (0..7) |i| {
        h.stale_monitors = i % 2 == 0;
        h.refresh();
        try std.testing.expectEqual(1 + 1 + i, fake.count());
        try std.testing.expect(h.arenas[0].queryCapacity() <= 16 << 10);
        try std.testing.expect(h.arenas[1].queryCapacity() <= 16 << 10);
        try std.testing.expect(h.arenas[2].queryCapacity() <= 4 << 10);
    }
    try std.testing.expectEqualStrings("DP-1", h.head.snapshot.monitors[0].name);
    try std.testing.expectEqualStrings("firefox", h.head.snapshot.activeClient().?.class);
}

test "refresh borrows strings from the reply text and decodes escapes" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    // "class" and "title" keep their distance in the reply text. Thus the
    // parser did not copy them.
    const kitty = h.head.snapshot.clients[0];
    const class_at = std.mem.indexOf(u8, kitty_json, "\"kitty\"").?;
    const title_at = std.mem.indexOf(u8, kitty_json, "\"zsh\"").?;
    const distance = @intFromPtr(kitty.title.ptr) - @intFromPtr(kitty.class.ptr);
    try std.testing.expectEqual(title_at - class_at, distance);
    try std.testing.expectEqualStrings("kitty", kitty.class);
    try std.testing.expectEqualStrings("zsh", kitty.title);
    // A title with JSON escapes is the only string that the parser allocates.
    try std.testing.expectEqualStrings("Tabs \"quoted\" \\ end", h.head.snapshot.clients[1].title);
    try std.testing.expectEqualStrings("firefox", h.head.snapshot.clients[1].initialClass);
    // A title event still replaces a borrowed title.
    fake.emit(&h, "windowtitlev2>>55d161e7b0,vim \"a\"\n");
    try std.testing.expectEqualStrings("vim \"a\"", h.head.snapshot.clients[0].title);
    try std.testing.expect(!h.head.stale and h.head.title_changed);
}

test "a query reads a reply that is larger than one read" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 300 windows: more than 150 KiB of JSON, and more than the socket buffer.
    var big: std.ArrayList(u8) = .empty;
    try big.append(a, '[');
    for (0..300) |i| {
        if (i > 0) try big.append(a, ',');
        try big.appendSlice(a, if (i == 299) telegram_json else kitty_json);
    }
    try big.append(a, ']');
    try std.testing.expect(big.items.len > 150 << 10);
    fake.clients = big.items;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const clients = hypr.queryClients(a, try fake.socketPath(&buf));
    try std.testing.expectEqual(300, clients.len);
    try std.testing.expectEqualStrings("0x55d161e7b0", clients[298].address);
    try std.testing.expectEqualStrings("org.telegram.desktop", clients[299].class);
    try std.testing.expectEqual(1, fake.count());
    try std.testing.expectEqualStrings("j/clients\n", fake.requests());
}

test "dispatch, eval and setcursor send one request and do not allocate" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    _ = fake.requests();
    const before = fake.count();
    h.head.stale = false;
    // An allocation fails here. A verb needs only the stack.
    h.gpa = std.testing.failing_allocator;
    h.dispatch("hl.dsp.focus({ workspace = 2 })");
    h.eval("x = 1; y = 2");
    h.setCursor("Bibata", 24);
    h.gpa = std.testing.allocator;
    try std.testing.expectEqual(before + 3, fake.count());
    try std.testing.expectEqualStrings(
        "dispatch hl.dsp.focus({ workspace = 2 })\neval x = 1; y = 2\nsetcursor Bibata 24\n",
        fake.requests(),
    );
    try std.testing.expect(h.head.stale);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try fake.socketPath(&buf);
    try std.testing.expect(hypr.evalSocket(std.testing.failing_allocator, path, "z = 3"));
    try std.testing.expectEqualStrings("eval z = 3\n", fake.requests());
    // A reply that is longer than the stack buffer is cut. It is not an error.
    const long: [6000]u8 = @splat('e');
    fake.verb_reply = &long;
    try std.testing.expect(hypr.evalSocket(std.testing.failing_allocator, path, "bad()"));
    try std.testing.expect(!hypr.evalSocket(std.testing.failing_allocator, "/nonexistent", "x"));
}

test "activewindowv2 moves the focus without a request" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    const before = fake.count();
    h.head.changed = false;
    // Firefox has the focus (history 0). The focus moves to Telegram (history 2).
    fake.emit(&h, "activewindow>>org.telegram.desktop,Chat\nactivewindowv2>>55d1620000\n");
    try std.testing.expectEqual(before, fake.count());
    try std.testing.expect(!h.head.stale and h.head.changed);
    try std.testing.expectEqualStrings("0x55d1620000", h.head.snapshot.active);
    const focused = h.head.snapshot.activeClient().?;
    try std.testing.expectEqualStrings("org.telegram.desktop", focused.class);
    try std.testing.expectEqualStrings("org.telegram.desktop", h.head.focus_class.slice());
    const clients = h.head.snapshot.clients;
    try std.testing.expectEqual(2, clients[0].focusHistoryID);
    try std.testing.expectEqual(1, clients[1].focusHistoryID);
    try std.testing.expectEqual(0, clients[2].focusHistoryID);
    // Hyprland sends the event again when the title of the focused window
    // changes. Then nothing changes here.
    h.head.changed = false;
    fake.emit(&h, "activewindowv2>>55d1620000\n");
    try std.testing.expect(!h.head.stale and !h.head.changed);
    try std.testing.expectEqual(1, clients[1].focusHistoryID);
    // No window has the focus. The focus history stays.
    fake.emit(&h, "activewindow>>,\nactivewindowv2>>\n");
    try std.testing.expect(!h.head.stale and h.head.changed);
    try std.testing.expectEqualStrings("", h.head.snapshot.active);
    try std.testing.expect(h.head.snapshot.activeClient() == null);
    try std.testing.expectEqual(0, clients[2].focusHistoryID);
    // A window that the snapshot does not have makes the snapshot stale.
    fake.emit(&h, "activewindowv2>>55d1621000\n");
    try std.testing.expect(h.head.stale);
    try std.testing.expectEqual(before, fake.count());
}

test "window events refresh windows and workspaces, and the monitor rows stay" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    _ = fake.requests();
    try std.testing.expect(!h.head.stale and !h.stale_monitors);
    const windows_batch = "[[BATCH]]j/workspaces;j/clients;j/activewindow\n";
    const rows = h.head.snapshot.monitors;
    // A window opens and gets the focus. The snapshot does not have it.
    fake.clients = clients_with_mpv_json;
    fake.active = mpv_json;
    fake.emit(&h, "activewindowv2>>55d1621000\nopenwindow>>55d1621000,1,mpv,video.mkv\n");
    try std.testing.expect(h.head.stale and !h.stale_monitors);
    try std.testing.expectEqual(1, h.head.opened_n);
    h.refresh();
    try std.testing.expectEqualStrings(windows_batch, fake.requests());
    try std.testing.expectEqual(4, h.head.snapshot.clients.len);
    try std.testing.expectEqualStrings("0x55d1621000", h.head.snapshot.active);
    try std.testing.expectEqual(3, h.head.snapshot.workspaces.len);
    // The monitor rows are the same memory, and their strings are valid.
    try std.testing.expectEqual(rows.ptr, h.head.snapshot.monitors.ptr);
    try std.testing.expectEqualStrings("DP-1", h.head.snapshot.monitors[0].name);
    try std.testing.expectEqualStrings("special:minimized", rows[0].specialWorkspace.name);
    try std.testing.expectEqualStrings("HDMI-A-1", h.head.snapshot.monitor("HDMI-A-1").?.name);
    // More window events and one more refresh: the rows stay again.
    fake.clients = clients_json;
    fake.active = firefox_json;
    fake.emit(&h, "closewindow>>55d1621000\nmovewindowv2>>55d161e7b0,2,2\n");
    try std.testing.expect(h.head.stale and !h.stale_monitors);
    h.refresh();
    try std.testing.expectEqualStrings(windows_batch, fake.requests());
    try std.testing.expectEqual(3, h.head.snapshot.clients.len);
    try std.testing.expectEqualStrings("LG Electronics LG ULTRAGEAR+ 0x0001", rows[0].description);
    // A workspace event makes the monitors stale also.
    fake.emit(&h, "workspacev2>>2,2\n");
    try std.testing.expect(h.head.stale and h.stale_monitors);
    h.refresh();
    try std.testing.expectEqualStrings(
        "[[BATCH]]j/workspaces;j/clients;j/activewindow;j/monitors\n",
        fake.requests(),
    );
    try std.testing.expectEqual(2, h.head.snapshot.monitors.len);
    try std.testing.expectEqualStrings("DP-1", h.head.snapshot.monitors[0].name);
    // A verb makes all parts stale, as before.
    h.eval("x = 1");
    try std.testing.expect(h.head.stale and h.stale_monitors);
}

test "queryCaret reads the caret box and does not allocate" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    _ = fake.requests();
    h.gpa = std.testing.failing_allocator;
    h.queryCaret();
    h.gpa = std.testing.allocator;
    try std.testing.expectEqualStrings("imecursor\n", fake.requests());
    const expected: api.ImeCursor = .{
        .valid = true,
        .exact = true,
        .x = 640,
        .y = 420,
        .w = 2,
        .h = 18,
        .seq = 1,
        .changed = true,
    };
    try std.testing.expectEqual(expected, h.head.ime_cursor);
    fake.emit(&h, "imecursor>>2,100,200,800,600,DP-1\n");
    try std.testing.expectEqual(2, h.head.ime_cursor.seq);
    try std.testing.expect(h.head.ime_cursor.valid and !h.head.ime_cursor.exact and !h.head.stale);
    try std.testing.expectEqual(800, h.head.ime_cursor.w);
}

test "the row parser reads each field as std.json does, and null keeps the default" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const opts = std.json.ParseOptions{ .ignore_unknown_fields = true };
    const parse = std.json.parseFromSliceLeaky;
    // The same fields without the `jsonParse` hook: std.json parses each field.
    const Ref = struct { id: i64 = 0, name: []const u8 = "" };
    const Plain = struct {
        address: []const u8 = "",
        class: []const u8 = "",
        initialClass: []const u8 = "",
        title: []const u8 = "",
        pid: i64 = 0,
        floating: bool = false,
        mapped: bool = true,
        hidden: bool = false,
        fullscreen: i64 = 0,
        monitor: i64 = 0,
        workspace: Ref = .{},
        focusHistoryID: i64 = 0,
        at: [2]i64 = .{ 0, 0 },
        size: [2]i64 = .{ 0, 0 },
    };
    const names = @typeInfo(api.Client).@"struct".field_names;
    try std.testing.expectEqual(@typeInfo(Plain).@"struct".field_names.len, names.len);
    const rows = try parse([]api.Client, a, clients_with_mpv_json, opts);
    const plain = try parse([]Plain, a, clients_with_mpv_json, opts);
    try std.testing.expectEqual(4, rows.len);
    for (rows, plain) |row, p| {
        inline for (names) |n| {
            if (comptime std.mem.eql(u8, n, "workspace")) {
                try std.testing.expectEqual(p.workspace.id, row.workspace.id);
                try std.testing.expectEqualStrings(p.workspace.name, row.workspace.name);
            } else try std.testing.expectEqualDeep(@field(p, n), @field(row, n));
        }
    }
    try std.testing.expectEqualStrings("Tabs \"quoted\" \\ end", rows[1].title);
    try std.testing.expectEqual([2]i64{ 2000, 80 }, rows[2].at);
    // Older Hyprland versions send "id": null for a named workspace.
    const named =
        \\[{"id": null, "name": "mail", "monitor": null, "windows": 2, "extra": [1, {"a": null}]},
        \\ {"name": "x", "windows": 1, "id": 7, "id": 8}]
    ;
    const spaces = try parse([]api.Workspace, a, named, opts);
    try std.testing.expectEqual(2, spaces.len);
    try std.testing.expectEqual(0, spaces[0].id);
    try std.testing.expectEqualStrings("mail", spaces[0].name);
    try std.testing.expectEqualStrings("", spaces[0].monitor);
    try std.testing.expectEqual(2, spaces[0].windows);
    try std.testing.expectEqual(8, spaces[1].id);
    const client = try parse(api.Client, a,
        \\{"workspace": {"id": null, "name": "mail"}}
    , opts);
    try std.testing.expectEqualStrings("mail", client.workspace.name);
    try std.testing.expect(client.mapped and client.workspace.id == 0);
    try std.testing.expectEqualStrings("", (try parse(api.Client, a, "{}", opts)).address);
    try std.testing.expectError(error.UnexpectedToken, parse([]api.Client, a, "[1]", opts));
    const bad_pid = parse([]api.Client, a, "[{\"pid\": \"x\"}]", opts);
    try std.testing.expectError(error.InvalidCharacter, bad_pid);
}

// Tests for the public verbs. Each test
// checks the request text and the number of requests.
const special_clients_json =
    \\[{"address": "0xa1", "workspace": {"id": -98, "name": "special:minimized"}},
    \\{"address": "0xa2", "workspace": {"id": -99, "name": "special:scratch"}},
    \\{"address": "0xa3", "workspace": {"id": 1, "name": "1"}}]
;

/// The Lua line that moves a window to the workspace ws.
fn moveLine(comptime ws: []const u8, comptime follow: bool, comptime a: []const u8) []const u8 {
    return "hl.dispatch(hl.dsp.window.move({ workspace = \"" ++ ws ++ "\", follow = " ++
        (if (follow) "true" else "false") ++ ", window = \"address:" ++ a ++ "\" }))\n";
}

/// The Lua line that focuses a window.
fn focusLine(comptime address: []const u8) []const u8 {
    return "hl.dispatch(hl.dsp.focus({ window = \"address:" ++ address ++ "\" }))\n";
}

test "minimized and special read the workspace of the window" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}), .clients = special_clients_json };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    const clients = h.head.snapshot.clients;
    try std.testing.expectEqual(3, clients.len);
    try std.testing.expect(clients[0].minimized() and clients[0].special());
    try std.testing.expect(!clients[1].minimized() and clients[1].special());
    try std.testing.expect(!clients[2].minimized() and !clients[2].special());
}

test "setMinimized and moveInstant send one request each" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    _ = fake.requests();
    const before = fake.count();
    // A verb needs only the stack.
    h.gpa = std.testing.failing_allocator;
    h.setMinimized("0xa1", true, 0);
    const minimize = comptime moveLine("special:minimized", false, "0xa1");
    try std.testing.expectEqualStrings("eval " ++ minimize ++ "\n", fake.requests());
    h.setMinimized("0xa1", false, 3);
    const restore = comptime moveLine("3", false, "0xa1") ++ focusLine("0xa1");
    try std.testing.expectEqualStrings("eval " ++ restore ++ "\n", fake.requests());
    const off = "hl.config({ animations = { enabled = false } })\n";
    const on = "hl.timer(function() hl.config({ animations = { enabled = true } }) end, " ++
        "{ timeout = 80, type = \"oneshot\" })\n";
    h.moveInstant("0xa1", true, 0, true);
    try std.testing.expectEqualStrings("eval " ++ off ++ minimize ++ on ++ "\n", fake.requests());
    h.moveInstant("0xa1", false, 3, false);
    try std.testing.expectEqualStrings("eval " ++ restore ++ "\n", fake.requests());
    try std.testing.expectEqual(before + 4, fake.count());
    h.gpa = std.testing.allocator;
}

test "showDesktop minimizes a batch and restores the windows that are minimized" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}), .clients = special_clients_json };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    _ = fake.requests();
    const before = fake.count();
    h.gpa = std.testing.failing_allocator;
    h.showDesktop(1, true, &.{ "0xa3", "0xb" });
    const hide = comptime moveLine("special:minimized", false, "0xa3") ++
        moveLine("special:minimized", false, "0xb");
    try std.testing.expectEqualStrings("eval " ++ hide ++ "\n", fake.requests());
    // Only 0xa1 is minimized. 0xa2 is on a scratchpad, 0xa3 is on workspace 1.
    h.showDesktop(4, false, &.{ "0xa1", "0xa2", "0xa3" });
    const show = comptime moveLine("4", false, "0xa1") ++ focusLine("0xa1");
    try std.testing.expectEqualStrings("eval " ++ show ++ "\n", fake.requests());
    try std.testing.expectEqual(before + 2, fake.count());
    // No window to move: no request.
    h.showDesktop(4, false, &.{ "0xa2", "0xa3" });
    h.showDesktop(4, true, &.{});
    try std.testing.expectEqual(before + 2, fake.count());
    h.gpa = std.testing.allocator;
}

test "closeWorkspace moves the windows and shows the destination in one request" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    _ = fake.requests();
    const before = fake.count();
    h.gpa = std.testing.failing_allocator;
    // Workspace 1 is on the screen of DP-1 and has kitty and firefox.
    h.closeWorkspace(1, 2);
    const moves = comptime moveLine("2", false, "0x55d161e7b0") ++
        moveLine("2", false, "0x55d161f000");
    const focus = "hl.dispatch(hl.dsp.focus({ workspace = 2 }))\n";
    try std.testing.expectEqualStrings("eval " ++ moves ++ focus ++ "\n", fake.requests());
    try std.testing.expectEqual(before + 1, fake.count());
    // Workspace 7 has no window and is not on a screen: no request.
    h.closeWorkspace(7, 1);
    try std.testing.expectEqual(before + 1, fake.count());
    // A workspace that is not on a screen: the view stays.
    h.gpa = std.testing.allocator;
    fake.clients = special_clients_json;
    h.refresh();
    _ = fake.requests();
    h.closeWorkspace(-99, 1);
    const move = comptime moveLine("1", false, "0xa2");
    try std.testing.expectEqualStrings("eval " ++ move ++ "\n", fake.requests());
    try std.testing.expectEqual(before + 3, fake.count());
}

test "reserve sends all moves in one request" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    _ = fake.requests();
    const before = fake.count();
    h.gpa = std.testing.failing_allocator;
    h.reserve(&.{
        .{ .address = "0xa1", .workspace = 9, .follow = true },
        .{ .address = "0xa2", .workspace = 4 },
    });
    const moves = comptime moveLine("9", true, "0xa1") ++ moveLine("4", false, "0xa2");
    try std.testing.expectEqualStrings("eval " ++ moves ++ "\n", fake.requests());
    h.reserve(&.{});
    try std.testing.expectEqual(before + 1, fake.count());
    h.gpa = std.testing.allocator;
}

test "placeFloating, focusByAppId and the overview verbs send one request each" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    _ = fake.requests();
    const before = fake.count();
    h.placeFloating("calico.drop.qqtui", .{ 100.4, 40.6, 480, 320 }, .top);
    try std.testing.expectEqualStrings("eval hl.window_rule({ name = \"calico.drop.qqtui\", " ++
        "match = { class = \"^calico.drop.qqtui$\" }, float = true, size = \"480 320\", " ++
        "move = \"100 41\", animation = \"slide top\" })\n", fake.requests());
    h.placeFloating("p", .{ 0, 0, 1, 1 }, .right);
    const right = "animation = \"slide right\" })\n";
    try std.testing.expect(std.mem.endsWith(u8, fake.requests(), right));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    hypr.focusByAppId(try fake.socketPath(&buf), "com.calico.Settings");
    try std.testing.expectEqualStrings(
        "eval hl.dispatch(hl.dsp.focus({ window = 'class:^com\\\\.calico\\\\.Settings$' }))\n",
        fake.requests(),
    );
    h.overviewToggle();
    try std.testing.expectEqualStrings("eval if hl.plugin and hl.plugin.hymission then " ++
        "hl.plugin.hymission.toggle(\"forceall\") end\n", fake.requests());
    // The fake does not know the state request. The answer is "not open".
    try std.testing.expect(!h.overviewActive());
    try std.testing.expect(!h.overviewActive());
    const state = "hymission-overview-state\n";
    try std.testing.expectEqualStrings(state ++ state, fake.requests());
    h.toggleFloat();
    h.queryCaret();
    try std.testing.expectEqualStrings(
        "dispatch hl.dsp.window.float({ action = \"toggle\" })\nimecursor\n",
        fake.requests(),
    );
    try std.testing.expectEqual(before + 8, fake.count());
}

test "onOpened applies the layout mode, fits and focuses in one request" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    _ = fake.requests();
    const before = fake.count();
    var ws_modes: [16]?config.LayoutMode = @splat(null);
    ws_modes[1] = .float;
    // Workspace 1 has the default mode. Workspace 2 has its own mode (float).
    fake.emit(&h, "openwindow>>55d1621000,1,mpv,video.mkv\nopenwindow>>55d1622000,2,kitty,zsh\n");
    try std.testing.expectEqual(2, h.head.opened_n);
    // The verb needs only the stack.
    h.gpa = std.testing.failing_allocator;
    h.onOpened(.tile, &ws_modes, true);
    h.gpa = std.testing.allocator;
    try std.testing.expectEqual(0, h.head.opened_n);
    var fit_buf: [1536]u8 = undefined;
    var focus_buf: [512]u8 = undefined;
    var text: [4096]u8 = undefined;
    const float_on = "hl.dispatch(hl.dsp.window.float({ action = \"enable\", " ++
        "window = \"address:0x55d1622000\" }))\n";
    try std.testing.expectEqualStrings(try std.fmt.bufPrint(&text, "eval {s}{s}\n{s}\n", .{
        float_on,
        hypr.Hypr.fitFloatingLua(&fit_buf, "0x55d1622000").?,
        hypr.Hypr.focusLaunchedLua(&focus_buf, "0x55d1621000").?,
    }), fake.requests());
    try std.testing.expectEqual(before + 1, fake.count());
    // No new window: no request, also after an app launch.
    h.onOpened(.float, &ws_modes, true);
    try std.testing.expectEqual(before + 1, fake.count());
    // The default mode is float. Workspace 1 has its own mode (tile): no fit.
    ws_modes[0] = .tile;
    fake.emit(&h, "openwindow>>55d1621000,1,mpv,video.mkv\n");
    h.onOpened(.float, &ws_modes, false);
    try std.testing.expectEqualStrings("eval hl.dispatch(hl.dsp.window.float({ action = " ++
        "\"disable\", window = \"address:0x55d1621000\" }))\n\n", fake.requests());
    // A window on a workspace of the default mode (tile): no request.
    fake.emit(&h, "openwindow>>55d1621000,3,mpv,video.mkv\n");
    h.onOpened(.tile, &ws_modes, false);
    try std.testing.expectEqual(0, h.head.opened_n);
    try std.testing.expectEqual(before + 2, fake.count());
}

test "the onOpened request has room for eight float windows" {
    const address = "0xffffffffffffffffffffffffffffff";
    var fit_buf: [1536]u8 = undefined;
    var focus_buf: [512]u8 = undefined;
    const float_len = "hl.dispatch(hl.dsp.window.float({ action = \"disable\", ".len +
        "window = \"address:\" }))\n".len + address.len;
    const fit_len = hypr.Hypr.fitFloatingLua(&fit_buf, address).?.len + 1;
    const focus_len = hypr.Hypr.focusLaunchedLua(&focus_buf, address).?.len;
    // 10 KiB is the size of the buffer in Hypr.onOpened.
    try std.testing.expect(8 * (float_len + fit_len) + focus_len <= 10 << 10);
}

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

test "applyConfig writes hyprland.lua and loads it only when the text changes" {
    var fake: Fake = .{ .tmp = std.testing.tmpDir(.{}) };
    defer fake.stop();
    try fake.start();
    var h: hypr.Hypr = undefined;
    try fake.attach(&h, std.testing.allocator);
    defer h.deinit();
    _ = fake.requests();
    const before = fake.count();
    // The verb reads XDG_CONFIG_HOME. The test points it at an empty directory.
    var home_buf: [std.fs.max_path_bytes]u8 = undefined;
    const home = try std.fmt.bufPrintSentinel(&home_buf, "{s}/config", .{fake.runtime()}, 0);
    var old_buf: [std.fs.max_path_bytes]u8 = undefined;
    const old: ?[:0]const u8 = if (getenv("XDG_CONFIG_HOME")) |v|
        try std.fmt.bufPrintSentinel(&old_buf, "{s}", .{std.mem.span(v)}, 0)
    else
        null;
    try std.testing.expectEqual(0, setenv("XDG_CONFIG_HOME", home, 1));
    defer _ = if (old) |v| setenv("XDG_CONFIG_HOME", v, 1) else unsetenv("XDG_CONFIG_HOME");
    try std.testing.expectEqualStrings(home, std.mem.span(getenv("XDG_CONFIG_HOME").?));
    const cfg: config.Config = .{};
    var text: [std.fs.max_path_bytes + 64]u8 = undefined;
    const load = "eval dofile(\"{s}/calico-shell/hyprland.lua\")\n";
    const expected = try std.fmt.bufPrint(&text, load, .{home});
    h.applyConfig(cfg, false);
    try std.testing.expectEqualStrings(expected, fake.requests());
    // The file has the same text: no request.
    h.applyConfig(cfg, false);
    try std.testing.expectEqual(before + 1, fake.count());
    h.applyConfig(cfg, true);
    try std.testing.expectEqualStrings(expected, fake.requests());
    try std.testing.expectEqual(before + 2, fake.count());
}

test "the Hyprland driver has each verb of the SDK" {
    inline for (@typeInfo(api.Verb).@"enum".field_names) |v| {
        try std.testing.expect(@hasDecl(hypr.Hypr, v));
    }
}
