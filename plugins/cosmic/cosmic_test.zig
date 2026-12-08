// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Tests of the cosmic-comp driver. The model tests use records with proxy
//! addresses that no function reads. The last test talks to a compositor. It
//! runs only when CALICO_COSMIC_LIVE is set (see docs/compositors.md).
const std = @import("std");
const api = @import("shell").sdk;
const c = api.cimport;
const wl = @import("wl.zig");
const appearance = @import("appearance.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// A proxy address for a record of a test. No function reads the object.
fn fake(comptime T: type, n: usize) *T {
    return @ptrFromInt(0x1000 * n);
}

fn array(values: []u32) c.struct_wl_array {
    return .{ .size = values.len * 4, .alloc = values.len * 4, .data = values.ptr };
}

const state_maximized: u32 = c.ZCOSMIC_TOPLEVEL_HANDLE_V1_STATE_MAXIMIZED;
const state_minimized: u32 = c.ZCOSMIC_TOPLEVEL_HANDLE_V1_STATE_MINIMIZED;
const state_activated: u32 = c.ZCOSMIC_TOPLEVEL_HANDLE_V1_STATE_ACTIVATED;
const state_fullscreen: u32 = c.ZCOSMIC_TOPLEVEL_HANDLE_V1_STATE_FULLSCREEN;

/// One output, one group, two workspaces ("1" is active) and two windows.
const Model = struct {
    head: api.Header = .{},
    d: wl.Cosmic = undefined,
    out: wl.Output = undefined,
    group: wl.Group = undefined,
    spaces: [2]wl.Space = undefined,
    windows: [2]wl.Window = undefined,

    fn init(m: *Model) !void {
        const gpa = std.testing.allocator;
        const d = &m.d;
        d.* = .{ .gpa = gpa, .head = &m.head, .arenas = .{ .init(gpa), .init(gpa) } };
        m.out = .{ .d = d, .proxy = fake(c.struct_wl_output, 1), .x = 100, .y = 50 };
        m.out.width = 1920;
        m.out.height = 1080;
        m.out.name.set("DP-1");
        m.group = .{ .d = d, .proxy = fake(c.struct_ext_workspace_group_handle_v1, 2) };
        m.group.out = &m.out;
        // The second workspace arrives first: the coordinates give the order.
        for (&m.spaces, 0..) |*s, i| {
            s.* = .{ .d = d, .proxy = fake(c.struct_ext_workspace_handle_v1, 3 + i) };
            s.group = &m.group;
            s.seq = @intCast(2 - i);
            s.coords = .{ @intCast(i), 0 };
        }
        wl.spaceName(&m.spaces[0], null, "1");
        wl.spaceName(&m.spaces[1], null, "2");
        wl.spaceState(&m.spaces[0], null, c.EXT_WORKSPACE_HANDLE_V1_STATE_ACTIVE);
        for (&m.windows, 0..) |*w, i| {
            w.* = .{ .d = d, .ext = fake(c.struct_ext_foreign_toplevel_handle_v1, 5 + i) };
            w.id = @intCast(i + 1);
        }
        try d.outputs.append(gpa, &m.out);
        try d.groups.append(gpa, &m.group);
        try d.spaces.append(gpa, &m.spaces[1]);
        try d.spaces.append(gpa, &m.spaces[0]);
        for (&m.windows) |*w| try d.windows.append(gpa, w);
        wl.extAppId(&m.windows[0], null, "com.system76.CosmicFiles");
        wl.extTitle(&m.windows[0], null, "Files");
        wl.extAppId(&m.windows[1], null, "com.mitchellh.ghostty");
        wl.extTitle(&m.windows[1], null, "Terminal");
        wl.cosmicSpaceEnter(&m.windows[0], null, m.spaces[0].proxy);
        wl.cosmicSpaceEnter(&m.windows[1], null, m.spaces[1].proxy);
    }

    fn deinit(m: *Model) void {
        const d = &m.d;
        d.outputs.deinit(d.gpa);
        d.groups.deinit(d.gpa);
        d.spaces.deinit(d.gpa);
        d.windows.deinit(d.gpa);
        for (&d.arenas) |*arena| arena.deinit();
    }

    fn state(m: *Model, window: usize, values: []u32) void {
        var a = array(values);
        wl.cosmicState(&m.windows[window], null, &a);
    }
};

test "rows: the workspaces, the monitor and the windows of the model" {
    var m: Model = .{};
    try m.init();
    defer m.deinit();
    var active = [_]u32{ state_activated, state_maximized };
    m.state(0, &active);
    wl.cosmicGeometry(&m.windows[0], null, m.out.proxy, 10, 20, 800, 600);
    // An event with a wl_output of the shell: the driver does not use it.
    wl.cosmicGeometry(&m.windows[0], null, fake(c.struct_wl_output, 99), 1, 1, 1, 1);
    m.d.refresh();
    const snap = m.head.snapshot;
    try expect(m.head.changed and !m.head.stale);
    try expectEqual(1, snap.serial);
    try expectEqual(2, snap.workspaces.len);
    try expectEqual(1, snap.workspaces[0].id);
    try expectEqualStrings("1", snap.workspaces[0].name);
    try expectEqualStrings("DP-1", snap.workspaces[1].monitor);
    try expectEqual(1, snap.workspaces[1].windows);
    const mon = snap.monitor("DP-1").?;
    try expect(mon.focused);
    try expectEqual(1, mon.activeWorkspace.id);
    try expectEqual(1920, mon.width);
    try expectEqual(2, snap.clients.len);
    const files = snap.clients[0];
    try expectEqualStrings("c1", files.address);
    try expectEqualStrings("c1", snap.active);
    try expectEqualStrings("com.system76.CosmicFiles", files.class);
    try expectEqualStrings("Files", files.title);
    try expectEqual(1, files.fullscreen);
    try expectEqual(1, files.workspace.id);
    try expectEqual([2]i64{ 110, 70 }, files.at);
    try expectEqual([2]i64{ 800, 600 }, files.size);
    try expectEqual(2, snap.clients[1].workspace.id);
    try expectEqualStrings("com.system76.CosmicFiles", m.head.focus_class.slice());
    try expect(m.head.focus_changed);
    try expect(m.d.find("c2") == &m.windows[1]);
    try expect(m.d.find("c9") == null and m.d.find("0x1") == null);
    try expect(m.d.spaceById(2) == &m.spaces[1]);
}

test "rows: a minimized window is on the minimized workspace and is not active" {
    var m: Model = .{};
    try m.init();
    defer m.deinit();
    var active = [_]u32{state_activated};
    m.state(1, &active);
    var hidden = [_]u32{ state_minimized, state_fullscreen };
    m.state(1, &hidden);
    m.d.refresh();
    const cl = m.head.snapshot.clients[1];
    try expect(cl.minimized());
    try expectEqual(2, cl.fullscreen);
    try expectEqualStrings("", m.head.snapshot.active);
    try expectEqual(0, m.head.snapshot.workspaces[1].windows);
}

test "rows: the last activated window is not active on a hidden workspace" {
    var m: Model = .{};
    try m.init();
    defer m.deinit();
    var active = [_]u32{state_activated};
    var none = [_]u32{};
    m.state(1, &active);
    m.state(1, &none);
    m.d.refresh();
    // Workspace "2" of the window is not the active workspace.
    try expectEqualStrings("", m.head.snapshot.active);
    wl.spaceState(&m.spaces[0], null, 0);
    wl.spaceState(&m.spaces[1], null, c.EXT_WORKSPACE_HANDLE_V1_STATE_ACTIVE);
    m.d.refresh();
    try expectEqualStrings("c2", m.head.snapshot.active);
    try expectEqual(2, m.head.snapshot.monitor("DP-1").?.activeWorkspace.id);
}

test "refresh: a title sets title_changed, no change keeps the rows" {
    var m: Model = .{};
    try m.init();
    defer m.deinit();
    m.d.refresh();
    m.head.changed = false;
    const first = m.head.snapshot;
    m.d.refresh();
    try expectEqual(first.serial, m.head.snapshot.serial);
    try expect(!m.head.changed and !m.head.title_changed);
    wl.extTitle(&m.windows[0], null, "Files: Home");
    try expect(m.d.dirty_titles and !m.d.dirty);
    m.d.refresh();
    try expect(m.head.title_changed and !m.head.changed);
    try expectEqualStrings("Files: Home", m.head.snapshot.clients[0].title);
    // The rows of the last snapshot are valid until the next refresh.
    try expectEqualStrings("Files", first.clients[0].title);
}

test "copy cuts long text at a code point border" {
    var m: Model = .{};
    try m.init();
    defer m.deinit();
    // 70 code points of 3 bytes and the end of the C text.
    var long: [211]u8 = @splat(0);
    for (0..70) |i| @memcpy(long[i * 3 ..][0..3], "\u{4e2d}");
    wl.extTitle(&m.windows[0], null, &long);
    const title = m.windows[0].title.slice();
    try expectEqual(192, title.len);
    try expect(std.unicode.utf8ValidateSlice(title));
}

test "layoutOf reads the layout of the xkb_config file" {
    const raw =
        \\(
        \\    rules: "",
        \\    model: "pc105",
        \\    layout: "us,de",
        \\    variant: ",nodeadkeys",
        \\    options: None,
        \\)
    ;
    try expectEqualStrings("us,de", wl.layoutOf(raw));
    try expectEqualStrings("", wl.layoutOf("(old_layout: \"x\")"));
    try expectEqualStrings("", wl.layoutOf(""));
}

test "the driver has the verbs of the cosmic column and no other verb" {
    const D = wl.Cosmic;
    const yes = [_]api.Verb{
        .deinit,          .refresh,     .focusWindow,        .closeWindow, .moveWindow,
        .setMinimized,    .moveInstant, .toggleMaximize,     .focusWorkspace, .showDesktop,
        .setLayoutMode,   .setWorkspaceLayout, .keyboardLayouts, .applyConfig, .exit,
    };
    inline for (@typeInfo(api.Verb).@"enum".field_names) |name| {
        const wanted = std.mem.indexOfScalar(api.Verb, &yes, @field(api.Verb, name)) != null;
        try expectEqual(wanted, @hasDecl(D, name));
    }
    try expect(@hasDecl(D, "start") and @hasDecl(D, "toggleFullscreen"));
    // Section 2.2 of the plan: the payload of the union is 1 KiB at most.
    try expect(@sizeOf(D) <= 1024);
}

test "all declarations of the driver compile" {
    std.testing.refAllDecls(wl);
    std.testing.refAllDecls(wl.Cosmic);
}

test "pushTiling writes autotile and optional autotile_behavior RON files" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const root = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    const d: appearance.Dirs = .{ .config = root };
    const s1 = appearance.pushTiling(d, true, false);
    try expectEqual(appearance.Stats{ .written = 1 }, s1);
    var kb: [std.fs.max_path_bytes]u8 = undefined;
    var rb: [64]u8 = undefined;
    const at_path = try std.fmt.bufPrintSentinel(
        &kb,
        "{s}/cosmic/com.system76.CosmicComp/v1/autotile",
        .{root},
        0,
    );
    try expectEqualStrings("true", api.files.readStack(at_path, &rb).?);
    var bb: [std.fs.max_path_bytes]u8 = undefined;
    const bh_path = try std.fmt.bufPrintSentinel(
        &bb,
        "{s}/cosmic/com.system76.CosmicComp/v1/autotile_behavior",
        .{root},
        0,
    );
    try expect(api.files.readStack(bh_path, &rb) == null);
    try expectEqual(appearance.Stats{}, appearance.pushTiling(d, true, false));
    const s2 = appearance.pushTiling(d, false, true);
    try expectEqual(appearance.Stats{ .written = 2 }, s2);
    try expectEqualStrings("false", api.files.readStack(at_path, &rb).?);
    try expectEqualStrings("PerWorkspace", api.files.readStack(bh_path, &rb).?);
    try expect(@hasDecl(wl.Cosmic, "setLayoutMode"));
    try expect(@hasDecl(wl.Cosmic, "setWorkspaceLayout"));
}

fn stateText(buf: []u8, state: u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    if (state & wl.maximized != 0) w.writeAll("maximized ") catch {};
    if (state & wl.minimized != 0) w.writeAll("minimized ") catch {};
    if (state & wl.activated != 0) w.writeAll("activated ") catch {};
    if (state & wl.fullscreen != 0) w.writeAll("fullscreen ") catch {};
    return w.buffered();
}

/// Read the events of the compositor for `ms` milliseconds.
fn pump(display: *c.struct_wl_display, ms: u32) void {
    var left: i64 = ms;
    while (left > 0) : (left -= 25) {
        _ = c.wl_display_roundtrip(display);
        _ = std.os.linux.nanosleep(&.{ .sec = 0, .nsec = 25 * std.time.ns_per_ms }, null);
    }
    _ = c.wl_display_roundtrip(display);
}

// The live test. CALICO_COSMIC_LIVE is "dump" or "<action>:<title part>[:<n>]".
// The actions are the verbs of the driver. The test connects to the
// compositor, does the action and prints the rows and the window states.
test "live: print the rows of a cosmic-comp session" {
    const mode = api.proc.env("CALICO_COSMIC_LIVE", "");
    if (mode.len == 0) return;
    const display = c.wl_display_connect(null) orelse return error.NoDisplay;
    defer c.wl_display_disconnect(display);
    api.host.display = display;
    defer api.host.display = null;
    var head: api.Header = .{};
    var loop: api.loop_mod.Loop = undefined;
    var d: wl.Cosmic = undefined;
    d.start(&head, std.testing.allocator, &loop);
    defer {
        d.deinit();
        _ = c.wl_display_roundtrip(display);
    }
    // The compositor sends the state of a new handle at its next refresh.
    for (0..80) |_| {
        pump(display, 25);
        var live: usize = 0;
        for (d.windows.items) |w| live += @intFromBool(w.live);
        if (d.info != null and d.spaces.items.len > 0 and live == d.windows.items.len) break;
    }
    d.refresh();
    var parts = std.mem.splitScalar(u8, mode, ':');
    const action = parts.first();
    const what = parts.next() orelse "";
    const n = std.fmt.parseInt(i64, parts.next() orelse "0", 10) catch 0;
    var address: []const u8 = "";
    for (head.snapshot.clients) |cl| {
        if (what.len > 0 and std.mem.indexOf(u8, cl.title, what) != null) address = cl.address;
    }
    const eql = std.mem.eql;
    if (eql(u8, action, "workspace")) d.focusWorkspace(n);
    if (eql(u8, action, "focus")) d.focusWindow(address);
    if (eql(u8, action, "close")) d.closeWindow(address);
    if (eql(u8, action, "move")) d.moveWindow(address, parts.buffer[parts.buffer.len - 1 ..]);
    if (eql(u8, action, "minimize")) d.setMinimized(address, true, 0);
    if (eql(u8, action, "restore")) d.setMinimized(address, false, n);
    if (eql(u8, action, "maximize")) d.toggleMaximize(address);
    if (eql(u8, action, "fullscreen")) d.toggleFullscreen(address);
    if (!eql(u8, action, "dump")) pump(display, 700);
    d.refresh();
    const snap = head.snapshot;
    const print = std.debug.print;
    print("\nlive available={} manager_v={d} caps=0x{x} seat={} outputs={d}\n", .{
        head.available, d.manager_v, d.caps, d.seat != null, d.outputs.items.len,
    });
    const mon_fmt = "monitor {d} {s} {d}x{d}+{d}+{d} scale={d} active={d} focused={}\n";
    for (snap.monitors) |m| print(mon_fmt, .{
        m.id, m.name, m.width, m.height, m.x, m.y, m.scale, m.activeWorkspace.id, m.focused,
    });
    for (snap.workspaces) |w| print("workspace {d} name={s} monitor={s} windows={d}\n", .{
        w.id, w.name, w.monitor, w.windows,
    });
    for (d.windows.items, snap.clients) |w, cl| {
        var buf: [64]u8 = undefined;
        print("window {s} ws={d} class={s} title=\"{s}\" at={d},{d} size={d}x{d} state={s}\n", .{
            cl.address,               cl.workspace.id, cl.class,   cl.title,
            cl.at[0],                 cl.at[1],        cl.size[0], cl.size[1],
            stateText(&buf, w.state),
        });
    }
    var layouts: api.config.FixedText(64) = .{};
    d.keyboardLayouts(&layouts);
    print("active={s} focus_class={s} layouts={s}\n", .{
        snap.active, head.focus_class.slice(), layouts.slice(),
    });
}
