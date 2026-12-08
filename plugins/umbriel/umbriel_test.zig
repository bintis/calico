// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The tests of the umbriel driver. The fixtures are lines that umbriel 0.1.0
//! (commit a69b802) sent in a nested session (2026-12-08).
const std = @import("std");
const linux = std.os.linux;
const api = @import("shell").sdk;
const ipc = @import("ipc.zig");
const rules = @import("rules.zig");
const appearance = @import("appearance.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

const ev_workspaces =
    "{\"data\":[{\"active\":true,\"focused\":true,\"focused_window\":\"3773f95b53dd346cb6e04" ++
    "de90bb480cd\",\"home_output\":null,\"id\":\"ws-1\",\"index\":1,\"layout\":\"scrolling\"" ++
    ",\"layout_override\":false,\"name\":\"1\",\"named\":false,\"occupied\":true,\"output\":" ++
    "\"WL-1\",\"persistent\":false,\"previous\":false,\"urgent\":false,\"window_count\":1},{" ++
    "\"active\":false,\"focused\":false,\"focused_window\":\"\",\"home_output\":null,\"id\":" ++
    "\"ws-2\",\"index\":2,\"layout\":\"scrolling\",\"layout_override\":false,\"name\":\"2\"," ++
    "\"named\":false,\"occupied\":false,\"output\":\"WL-1\",\"persistent\":false,\"previous" ++
    "\":false,\"urgent\":false,\"window_count\":0}],\"event\":\"workspaces\"}";
const ev_windows =
    "{\"data\":[{\"active\":false,\"app_id\":\"com.calico.Settings\",\"border_effect\":{\"na" ++
    "me\":\"\",\"overlay\":\"\",\"pool\":\"\",\"source\":\"default\",\"suppressed\":false}," ++
    "\"column\":-1,\"content_type\":\"none\",\"floating\":true,\"focused\":false,\"fullscree" ++
    "n\":false,\"h\":1000,\"id\":\"3773f95b53dd346cb6e04de90bb480cd\",\"maximized\":false,\"" ++
    "maximized_to_edges\":false,\"minimizable\":true,\"minimized\":true,\"output\":\"WL-1\"," ++
    "\"parent\":\"\",\"pid\":169,\"pinned\":false,\"region\":null,\"row\":-1,\"scratchpad\":" ++
    "\"\",\"tab_hidden\":false,\"tab_index\":-1,\"tabbed\":false,\"title\":\"Calico 设置\",\"t" ++
    "itle_bar\":false,\"urgent\":false,\"visible\":false,\"w\":942,\"window_effect\":{\"name" ++
    "\":\"\",\"pool\":\"\",\"source\":\"default\",\"suppressed\":false},\"windowed_fullscree" ++
    "n\":false,\"workspace\":\"ws-1\",\"x\":537,\"xdg_tag\":\"\",\"xwayland\":false,\"y\":50" ++
    "}],\"event\":\"windows\"}";
const ev_outputs =
    "{\"data\":[{\"active_workspace\":\"ws-1\",\"adaptive_sync\":true,\"config_name\":null," ++
    "\"description\":\"Wayland output 1\",\"direct_scanout\":{\"active\":false,\"commit_seq" ++
    "\":220,\"commits\":219,\"reason\":\"composited\",\"scanout_commits\":0,\"window\":null}" ++
    ",\"enabled\":true,\"focused\":true,\"hdr_active\":false,\"logical_size\":{\"height\":10" ++
    "52,\"width\":1916},\"make\":\"\",\"model\":\"\",\"modes\":[{\"current\":true,\"height\"" ++
    ":1052,\"preferred\":false,\"refresh_mhz\":0,\"width\":1916}],\"name\":\"WL-1\",\"physic" ++
    "al_size\":{\"height_mm\":0,\"width_mm\":0},\"position\":{\"x\":0,\"y\":0},\"powered\":t" ++
    "rue,\"scale\":1.0,\"serial\":\"\",\"transform\":\"normal\",\"usable_area\":{\"height\":" ++
    "1020,\"width\":1916,\"x\":0,\"y\":32}}],\"event\":\"outputs\"}";
const ev_overview = "{\"data\":{\"mode\":\"workspaces\",\"open\":true},\"event\":\"overview\"}";
const ev_layouts = "{\"data\":{\"current_index\":0,\"names\":[\"English (US)\",\"German, x\"]}," ++
    "\"event\":\"keyboard_layout\"}";
const ev_no_windows = "{\"data\":[],\"event\":\"windows\"}";
const window_id = "3773f95b53dd346cb6e04de90bb480cd";

fn burst(h: *ipc.Umbriel, comptime lines: []const []const u8) void {
    comptime var text: []const u8 = "";
    inline for (lines, 0..) |line, i| text = text ++ (if (i > 0) "\n" else "") ++ line;
    h.applyBurst(text);
}

test "the events of umbriel make the snapshot" {
    var head: api.Header = .{};
    var h: ipc.Umbriel = undefined;
    h.init(&head, std.testing.allocator);
    defer h.deinit();
    // The newer windows line wins over the older one in the same burst.
    burst(&h, &.{ ev_windows, ev_outputs, ev_workspaces, ev_no_windows, ev_windows, ev_overview });
    h.refresh();
    const snap = head.snapshot;
    try expect(!head.stale and head.changed and head.focus_changed);
    try expectEqual(2, snap.workspaces.len);
    try expectEqual(2, snap.workspaces[1].id);
    try expectEqual(1, snap.workspaces[0].windows);
    try expectEqualStrings("WL-1", snap.workspaces[0].monitor);
    try expectEqual(1, snap.clients.len);
    const cl = snap.clients[0];
    try expectEqualStrings(window_id, cl.address);
    try expectEqualStrings("com.calico.Settings", cl.class);
    try expectEqualStrings("Calico 设置", cl.title);
    try expect(cl.floating and cl.minimized() and cl.special());
    try expectEqual([2]i64{ 537, 50 }, cl.at);
    try expectEqual([2]i64{ 942, 1000 }, cl.size);
    try expectEqualStrings(window_id, snap.active);
    try expectEqualStrings("com.calico.Settings", head.focus_class.slice());
    const monitor = snap.monitor("WL-1").?;
    try expectEqualStrings("Wayland output 1", monitor.description);
    try expect(monitor.focused and monitor.activeWorkspace.id == 1);
    try expectEqual([2]f32{ 1916, 1052 }, monitor.logicalSize());
    try expect(h.overviewActive());
    var layouts: api.config.FixedText(64) = .{};
    burst(&h, &.{ev_layouts});
    h.keyboardLayouts(&layouts);
    try expectEqualStrings("English (US),German", layouts.slice());
    // A new title only is a cheap change.
    head.changed = false;
    const renamed = comptime blk: {
        const at = std.mem.indexOf(u8, ev_windows, "Calico 设置").?;
        break :blk ev_windows[0..at] ++ "Calico 2" ++ ev_windows[at + "Calico 设置".len ..];
    };
    burst(&h, &.{renamed});
    h.refresh();
    try expect(head.title_changed and !head.changed);
    try expectEqualStrings("Calico 2", head.snapshot.clients[0].title);
    // The window closes.
    burst(&h, &.{ev_no_windows});
    h.refresh();
    try expect(head.changed);
    try expectEqual(0, head.snapshot.clients.len);
    try expectEqualStrings("", head.snapshot.active);
}

test "an unknown line, a bad line and unknown fields do no harm" {
    var head: api.Header = .{};
    var h: ipc.Umbriel = undefined;
    h.init(&head, std.testing.allocator);
    defer h.deinit();
    burst(&h, &.{
        "{\"data\":[],\"event\":\"layers\"}",
        "{\"data\":[{\"id\":\"ws-1\",\"index\":1,\"new\":{\"a\":[1]}}],\"event\":\"workspaces\"}",
        "{\"data\":[{\"id\":7}],\"event\":\"windows\"}",
        "not json",
    });
    h.refresh();
    try expectEqual(1, head.snapshot.workspaces.len);
    try expectEqual(0, head.snapshot.clients.len);
    try expectEqual(null, ipc.familyOf("{\"data\":[{\"title\":\"\\\"event\\\":\\\"x\"}]}"));
    try expectEqual(ipc.Family.overview, ipc.familyOf(ev_overview).?);
}

test "the subscription asks for the families of the plan" {
    try expectEqualStrings("{\"cmd\":\"subscribe\",\"events\":[\"workspaces\",\"windows\"," ++
        "\"outputs\",\"keyboard_layout\",\"overview\"]}", ipc.subscribe);
}

test "an action is one JSON line of umbriel" {
    var buffer: [160]u8 = undefined;
    try expectEqualStrings(
        "{\"cmd\":\"action\",\"action\":\"workspace-switch\",\"workspace\":2}",
        ipc.actionLine(&buffer, "\"action\":\"workspace-switch\",\"workspace\":{d}", .{2}).?,
    );
    try expectEqualStrings(window_id, ipc.windowId(window_id).?);
    try expectEqual(null, ipc.windowId("0x55d161e7b0"));
    try expectEqual(null, ipc.windowId("ab\"c"));
}

test "the driver has the verbs of the umbriel column" {
    const D = ipc.Umbriel;
    const verbs = [_]api.Verb{
        .deinit,          .refresh,        .focusWindow,     .closeWindow,
        .moveWindow,      .setMinimized,   .toggleMaximize,  .toggleFloat,
        .focusWorkspace,  .setLayoutMode,  .overviewActive,  .overviewToggle,
        .queryCaret,      .keyboardLayouts, .exit,           .moveInstant,     .applyConfig,
    };
    inline for (@typeInfo(api.Verb).@"enum".field_names) |name| {
        const listed = std.mem.indexOfScalar(api.Verb, &verbs, @field(api.Verb, name)) != null;
        try expectEqual(listed, @hasDecl(D, name));
    }
    try expect(@hasDecl(D, "start") and @hasDecl(D, "toggleFullscreen"));
    // Section 2.2 of the plan: the payload of the union is 1 KiB at most.
    try expect(@sizeOf(D) <= 1024);
    const caps = api.caps(.umbriel);
    try expect(caps.windows and caps.minimize and caps.geometry and caps.layouts);
    try expect(caps.overview == .native and !caps.ws_fixed and caps.rules);
    try expect(caps.appearance);
}

test "ime_cursor event updates head.ime_cursor without marking snapshot stale" {
    var head: api.Header = .{};
    head.stale = false;
    var h: ipc.Umbriel = undefined;
    h.init(&head, std.testing.allocator);
    defer h.deinit();
    h.applyBurst(
        "{\"event\":\"ime_cursor\",\"data\":{\"valid\":true,\"exact\":true," ++
            "\"x\":320,\"y\":240,\"w\":2,\"h\":18,\"output\":\"DP-1\"}}",
    );
    try std.testing.expect(!head.stale);
    try std.testing.expect(head.ime_cursor.changed);
    try std.testing.expect(head.ime_cursor.valid and head.ime_cursor.exact);
    try std.testing.expectEqual(@as(i32, 320), head.ime_cursor.x);
    try std.testing.expectEqual(@as(i32, 240), head.ime_cursor.y);
    try std.testing.expectEqual(@as(i32, 18), head.ime_cursor.h);
}

test "the rules are umbriel window_rule tables" {
    var list: [3]rules.Rule = @splat(.{});
    list[0].class.set("org.telegram.desktop");
    list[0].title.set("Media *");
    list[0].place = .float;
    list[0].workspace.set("3");
    list[0].width = 1280;
    list[0].height = 720;
    list[0].position = .center;
    list[0].opacity = 90;
    list[0].pin = true;
    list[1].class.set("mpv");
    list[1].workspace.set("chat");
    list[1].position = .at;
    list[1].x = 10;
    list[1].y = 20;
    list[1].state = .fullscreen;
    // The third rule matches nothing, so it is not valid and has no text.
    var buf: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try rules.render(&list, &w);
    try expectEqualStrings(
        \\# Generated by calico-shell settings (Window Rules page).
        \\# Manual edits will be overwritten.
        \\
        \\[[window_rule]]
        \\match.app_id = "^org\\.telegram\\.desktop$"
        \\match.title = "^Media .*$"
        \\default_floating = true
        \\default_workspace = 3
        \\default_floating_size_px = { width = 1280, height = 720 }
        \\default_position = { x = 0, y = 0, anchor = "center" }
        \\opacity = 0.90
        \\default_pinned = true
        \\
        \\[[window_rule]]
        \\match.app_id = "^mpv$"
        \\default_workspace = "chat"
        \\default_position = { x = 10, y = 20, anchor = "top_left" }
        \\default_fullscreen = true
        \\
    , w.buffered());
}

/// Run the loop of the test for `ms` milliseconds.
fn pump(loop: *api.loop_mod.Loop, ms: i32) void {
    var events: [8]linux.epoll_event = undefined;
    var left = ms;
    while (left > 0) : (left -= 50) {
        for (loop.poll(&events, 50)) |ev| api.loop_mod.Loop.run(ev);
    }
}

// The live test. CALICO_UMBRIEL_LIVE is "dump" or "<action>:<title part>[:<n>]".
// The actions are the verbs of the driver. The test connects to
// $UMBRIEL_SOCKET, does the action and prints the rows.
test "the appearance values are TOML values of umbriel keys" {
    var cfg: api.config.Config = .{};
    cfg.hyprland.gaps_in = 6;
    cfg.hyprland.gaps_out = 10;
    cfg.hyprland.border_preset = .blue;
    cfg.hyprland.follow_mouse = 2;
    cfg.hyprland.anim_speed = .fast;
    cfg.hyprland.sensitivity = -0.25;
    cfg.appearance.cursor_theme.set("Bibata");
    var v: appearance.Values = undefined;
    appearance.render(cfg, &v);
    const want = [_][2][]const u8{
        .{ "layout.gap", "6" },
        .{ "layout.struts.left", "4" },
        .{ "colors.border.focused", "\"#6cb4eecc\"" },
        .{ "appearance.blur.enabled", "true" },
        .{ "animation.duration_ms", "180" },
        .{ "input.focus.follows_mouse", "\"off\"" },
        .{ "input.mouse.sensitivity", "-0.25" },
        .{ "input.cursor.theme", "\"Bibata\"" },
        .{ "input.cursor.size", "" },
    };
    for (want) |kv| {
        const p = for (v) |p| {
            if (std.mem.eql(u8, p.key, kv[0])) break p;
        } else return error.NoKey;
        try expectEqualStrings(kv[1], p.value.slice());
    }
    // Each key is present one time.
    for (v, 0..) |p, i| for (v[i + 1 ..]) |q| try expect(!std.mem.eql(u8, p.key, q.key));
}

test "a request sets a key with a JSON string or removes the override" {
    var buf: [256]u8 = undefined;
    var p: appearance.Pair = .{ .key = "input.cursor.theme" };
    p.value.set("\"Bibata\"");
    try expectEqualStrings(
        "{\"cmd\":\"config-set\",\"args\":[\"input.cursor.theme\",\"\\\"Bibata\\\"\"]}",
        appearance.requestLine(&buf, p).?,
    );
    p.value.set("");
    try expectEqualStrings(
        "{\"cmd\":\"config-unset\",\"args\":[\"input.cursor.theme\"]}",
        appearance.requestLine(&buf, p).?,
    );
    // A theme name with a quote is not sent: the override is removed.
    var cfg: api.config.Config = .{};
    cfg.appearance.cursor_theme.set("a\"b");
    var v: appearance.Values = undefined;
    appearance.render(cfg, &v);
    try expectEqualStrings("", v[appearance.count - 2].value.slice());
}

test "the first sync records; a later sync sends only changed keys" {
    var sent: appearance.Sent = .{};
    var cfg: api.config.Config = .{};
    // No socket at this path: a request fails and the key stays changed.
    const nowhere = "/nonexistent/umbriel.sock";
    try expectEqual(@as(usize, 0), appearance.sync(&sent, true, cfg, nowhere));
    try expectEqual(@as(usize, 0), appearance.sync(&sent, false, cfg, nowhere));
    cfg.hyprland.gaps_in = 12;
    // layout.gap and the four struts change.
    try expectEqual(@as(usize, 5), appearance.sync(&sent, false, cfg, nowhere));
    try expectEqual(@as(usize, 5), appearance.sync(&sent, false, cfg, nowhere));
}

test "live: print the rows of an umbriel session" {
    const mode = api.proc.env("CALICO_UMBRIEL_LIVE", "");
    if (mode.len == 0) return;
    var loop = try api.loop_mod.Loop.init();
    defer loop.deinit();
    var head: api.Header = .{};
    var d: ipc.Umbriel = undefined;
    d.start(&head, std.testing.allocator, &loop);
    defer d.deinit();
    pump(&loop, 300);
    d.refresh();
    var parts = std.mem.splitScalar(u8, mode, ':');
    const action = parts.first();
    const what = parts.next() orelse "";
    const arg = parts.next() orelse "0";
    const n = std.fmt.parseInt(i64, arg, 10) catch 0;
    var address: []const u8 = "";
    for (head.snapshot.clients) |cl| {
        if (what.len > 0 and std.mem.indexOf(u8, cl.title, what) != null) address = cl.address;
    }
    const eql = std.mem.eql;
    if (eql(u8, action, "workspace")) d.focusWorkspace(n);
    if (eql(u8, action, "focus")) d.focusWindow(address);
    if (eql(u8, action, "close")) d.closeWindow(address);
    if (eql(u8, action, "move")) d.moveWindow(address, arg);
    if (eql(u8, action, "minimize")) d.setMinimized(address, true, 0);
    if (eql(u8, action, "restore")) d.setMinimized(address, false, n);
    if (eql(u8, action, "maximize")) d.toggleMaximize(address);
    if (eql(u8, action, "fullscreen")) d.toggleFullscreen(address);
    if (eql(u8, action, "float")) d.toggleFloat();
    const mode_n: api.config.LayoutMode = if (n == 1) .scroll else if (n == 2) .float else .tile;
    if (eql(u8, action, "layout")) d.setLayoutMode(mode_n, .{});
    if (eql(u8, action, "overview")) d.overviewToggle();
    if (eql(u8, action, "kbnext")) d.keyboardLayoutNext();
    if (eql(u8, action, "exit")) d.exit();
    if (!eql(u8, action, "dump")) pump(&loop, 700);
    d.refresh();
    const snap = head.snapshot;
    const print = std.debug.print;
    print("\nlive available={} closed={} overview={}\n", .{
        head.available, d.stream.closed, d.overviewActive(),
    });
    const mon_fmt = "monitor {d} {s} {d}x{d}+{d}+{d} scale={d} transform={d} active={d} " ++
        "focused={}\n";
    for (snap.monitors) |m| print(mon_fmt, .{
        m.id,    m.name,      m.width,              m.height,  m.x, m.y,
        m.scale, m.transform, m.activeWorkspace.id, m.focused,
    });
    for (snap.workspaces) |w| print("workspace {d} name={s} monitor={s} windows={d}\n", .{
        w.id, w.name, w.monitor, w.windows,
    });
    for (d.windows, snap.clients) |w, cl| {
        print("window {s} ws={d}:{s} class={s} title=\"{s}\" at={d},{d} size={d}x{d} " ++
            "floating={} fullscreen={d} minimized={}\n", .{
            cl.address, cl.workspace.id, cl.workspace.name, cl.class,       cl.title,
            cl.at[0],   cl.at[1],        cl.size[0],        cl.size[1],     cl.floating,
            cl.fullscreen, w.minimized,
        });
    }
    var layouts: api.config.FixedText(64) = .{};
    d.keyboardLayouts(&layouts);
    print("active={s} focus_class={s} layouts={s}\n", .{
        snap.active, head.focus_class.slice(), layouts.slice(),
    });
}