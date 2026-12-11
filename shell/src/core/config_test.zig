// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Unit tests for shell/src/core/config.zig and extended config schemas.
const std = @import("std");
const theme = @import("../theme.zig");
const cfg = @import("config.zig");

const Error = cfg.Error;
const Config = cfg.Config;
const parse = cfg.parse;
const setValue = cfg.setValue;

test "defaults: an empty or missing file" {
    var err: Error = .{};
    const c = try parse("", &err);
    try std.testing.expect(c.dock.enabled);
    try std.testing.expect(!c.barBeside());
    try std.testing.expectEqual(cfg.Autohide.overlap, c.dock.hideMode(c.barBeside()));
    try std.testing.expect(c.dock.magnify);
    try std.testing.expect(c.dock.show_library);
    try std.testing.expect(!c.dock.collapse_apps);
    try std.testing.expect(c.dock.previews and c.bar.hover_hud);
    try std.testing.expect(!c.bar.ime_icon);
    try std.testing.expectEqual(@as(u16, 52), c.dock.icon_size);
    try std.testing.expect(c.dock.pins == null);
    try std.testing.expectEqual(cfg.default_pins.len, c.pins().n);
    try std.testing.expect(!c.bar.clock_seconds);
    try std.testing.expect(!c.widgets.clock_seconds);
    try std.testing.expectEqual(cfg.SwitcherStyle.flip, c.switcher.style);
    try std.testing.expect(c.switcher.reflections and c.switcher.hover_lift and c.switcher.morph);
    try std.testing.expect(c.desktop.icons);
    try std.testing.expect(c.desktop.icon_size == null and c.desktop.sort == null);
    try std.testing.expect(!c.notifications.dnd);
    try std.testing.expectEqual(@as(u32, 5000), c.notifications.timeout_ms);
    try std.testing.expectEqual(@as(u64, 600_000), cfg.minutesMs(c.lock.lock_after_min));
    try std.testing.expectEqual(@as(u64, 0), cfg.minutesMs(c.lock.screen_off_after_min));
    try std.testing.expect(!c.appearance.reduce_motion);
    try std.testing.expectEqual(cfg.LauncherView.grid, c.launcher.view);
    try std.testing.expectEqual(cfg.GridAnchor.bottom_center, c.osd.anchor);
    try std.testing.expect(!c.advanced.log_enabled);
    try std.testing.expect(c.advanced.guide_on_start);
}

test "parse every option" {
    const text =
        \\version = 1
        \\# comment
        \\[dock]
        \\enabled = false   # trailing comment
        \\pins = ["a.desktop", "b#c.desktop"]
        \\autohide = "always"
        \\magnify = false
        \\show_library = false
        \\collapse_apps = true
        \\previews = false
        \\icon_size = 64
        \\[bar]
        \\clock_seconds = true
        \\hover_hud = false
        \\ime_icon = true
        \\left = ["workspaces"]
        \\[desktop]
        \\icons = false
        \\icon_size = "large"
        \\sort = "mtime"
        \\[notifications]
        \\dnd = true
        \\timeout_ms = 8000
        \\[lock]
        \\lock_after_min = 0.5
        \\screen_off_after_min = 3
        \\[appearance]
        \\reduce_motion = true
        \\[launcher]
        \\view = "list"
        \\[osd]
        \\anchor = "top_right"
        \\margin_x = 24
        \\margin_y = 48
        \\[advanced]
        \\log_enabled = true
        \\log_level = "debug"
        \\log_trace = true
        \\guide_on_start = false
        \\[future]
        \\anything = whatever
        \\
    ;
    var err: Error = .{};
    const c = try parse(text, &err);
    try std.testing.expect(!c.dock.enabled);
    try std.testing.expectEqual(@as(usize, 2), c.dock.pins.?.n);
    try std.testing.expectEqualStrings("b#c.desktop", c.dock.pins.?.get(1));
    try std.testing.expectEqual(cfg.Autohide.always, c.dock.autohide);
    try std.testing.expect(!c.dock.magnify);
    try std.testing.expect(!c.dock.show_library);
    try std.testing.expect(c.dock.collapse_apps);
    try std.testing.expect(!c.dock.previews and !c.bar.hover_hud);
    try std.testing.expect(c.bar.ime_icon);
    try std.testing.expectEqual(@as(u16, 64), c.dock.icon_size);
    try std.testing.expect(c.bar.clock_seconds);
    try std.testing.expect(!c.desktop.icons);
    try std.testing.expectEqual(cfg.DeskSize.large, c.desktop.icon_size.?);
    try std.testing.expectEqual(cfg.DeskSort.mtime, c.desktop.sort.?);
    try std.testing.expect(c.notifications.dnd);
    try std.testing.expectEqual(@as(u32, 8000), c.notifications.timeout_ms);
    try std.testing.expectEqual(@as(u64, 30_000), cfg.minutesMs(c.lock.lock_after_min));
    try std.testing.expectEqual(@as(u64, 180_000), cfg.minutesMs(c.lock.screen_off_after_min));
    try std.testing.expect(c.appearance.reduce_motion);
    try std.testing.expectEqual(cfg.LauncherView.list, c.launcher.view);
    try std.testing.expectEqual(cfg.GridAnchor.top_right, c.osd.anchor);
    try std.testing.expectEqual(@as(u16, 24), c.osd.margin_x);
    try std.testing.expectEqual(@as(u16, 48), c.osd.margin_y);
    try std.testing.expect(c.advanced.log_enabled and c.advanced.log_trace);
    try std.testing.expectEqual(cfg.LogLevel.debug, c.advanced.log_level);
    try std.testing.expect(!c.advanced.guide_on_start);
}

test "an empty pin list and a list over several lines" {
    var err: Error = .{};
    const empty = try parse("[dock]\npins = []\n", &err);
    try std.testing.expectEqual(@as(usize, 0), empty.dock.pins.?.n);
    try std.testing.expectEqual(@as(usize, 0), empty.pins().n);
    const multi = try parse(
        "[dock]\npins = [\n  \"x.desktop\", # one\n  \"y.desktop\",\n]\nmagnify = false\n",
        &err,
    );
    try std.testing.expectEqual(@as(usize, 2), multi.dock.pins.?.n);
    try std.testing.expect(!multi.dock.magnify);
}

test "errors carry the line number" {
    const cases = [_]struct { text: []const u8, line: u32 }{
        .{ .text = "[dock]\nenabled = yes\n", .line = 2 },
        .{ .text = "\n\n[dock\n", .line = 3 },
        .{ .text = "[bar]\nclock_seconds\n", .line = 2 },
        .{ .text = "[dock]\nicon_size = 500\n", .line = 2 },
        .{ .text = "[dock]\nautohide = \"sometimes\"\n", .line = 2 },
        .{ .text = "[dock]\nautohide = overlap\n", .line = 2 },
        .{ .text = "[notifications]\ntimeout_ms = 5s\n", .line = 2 },
        .{ .text = "[lock]\nlock_after_min = -1\n", .line = 2 },
        .{ .text = "# x\n[dock]\npins = [\"a\",\n\"b\"\n", .line = 3 },
        .{ .text = "[dock]\npins = [\"a\" \"b\"]\n", .line = 2 },
        .{ .text = "[desktop]\nsort = \"name\nicons = true\n", .line = 2 },
        .{ .text = "[launcher]\nview = \"tiles\"\n", .line = 2 },
    };
    for (cases) |case| {
        var err: Error = .{};
        try std.testing.expectError(error.Invalid, parse(case.text, &err));
        try std.testing.expectEqual(case.line, err.line);
        try std.testing.expect(err.message.len > 0);
    }
}

test "setValue keeps comments and unknown keys" {
    const a = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = "# my settings\n[bar]\nleft = [\"workspaces\"] # mine\n\n" ++
        "[dock]\nenabled = true\npins = [\n  \"a.desktop\",\n]\nmagnify = true\n";
    var t = try setValue(arena, text, "dock", "enabled", "false");
    try std.testing.expect(std.mem.indexOf(u8, t, "enabled = false\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, t, "left = [\"workspaces\"] # mine") != null);
    t = try setValue(arena, t, "dock", "pins", "[\"b.desktop\"]");
    try std.testing.expect(
        std.mem.indexOf(u8, t, "pins = [\"b.desktop\"]\nmagnify = true") != null,
    );
    try std.testing.expect(std.mem.indexOf(u8, t, "a.desktop") == null);
    t = try setValue(arena, t, "bar", "clock_seconds", "true");
    try std.testing.expect(
        std.mem.indexOf(u8, t, "left = [\"workspaces\"] # mine\nclock_seconds = true\n") != null,
    );
    t = try setValue(arena, t, "lock", "lock_after_min", "5");
    try std.testing.expect(std.mem.endsWith(u8, t, "[lock]\nlock_after_min = 5\n"));
    t = try setValue(arena, t, "dock", "pins", null);
    try std.testing.expect(std.mem.indexOf(u8, t, "pins") == null);
    var err: Error = .{};
    const c = try parse(t, &err);
    try std.testing.expect(!c.dock.enabled);
    try std.testing.expect(c.bar.clock_seconds);
    try std.testing.expectEqual(@as(u64, 300_000), cfg.minutesMs(c.lock.lock_after_min));
    try std.testing.expect(c.dock.pins == null);
    t = try setValue(arena, "", "appearance", "reduce_motion", "true");
    try std.testing.expectEqualStrings("[appearance]\nreduce_motion = true\n", t);
    t = try setValue(arena, t, "", "version", "1");
    try std.testing.expectEqualStrings("version = 1\n[appearance]\nreduce_motion = true\n", t);
}

test "string arrays round trip" {
    const a = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var pins: cfg.Pins = .{};
    _ = pins.add("a \"q\".desktop");
    _ = pins.add("b\\c.desktop");
    const lit = try cfg.stringArray(arena, &pins);
    const text = try setValue(arena, "", "dock", "pins", lit);
    var err: Error = .{};
    const c = try parse(text, &err);
    try std.testing.expect(c.dock.pins.?.eql(&pins));
}

test "parse switcher styles including niri and umbriel" {
    var err: Error = .{};
    const cf = try parse("[switcher]\nstyle = \"cover_flow\"\n", &err);
    try std.testing.expectEqual(cfg.SwitcherStyle.cover_flow, cf.switcher.style);
    const cf_alias = try parse("[switcher]\nstyle = \"coverflow\"\n", &err);
    try std.testing.expectEqual(cfg.SwitcherStyle.cover_flow, cf_alias.switcher.style);
    const cas = try parse("[switcher]\nstyle = \"cascade\"\n", &err);
    try std.testing.expectEqual(cfg.SwitcherStyle.flip, cas.switcher.style);
    const nr = try parse("[switcher]\nstyle = \"niri\"\n", &err);
    try std.testing.expectEqual(cfg.SwitcherStyle.niri, nr.switcher.style);
    const um = try parse("[switcher]\nstyle = \"umbriel\"\n", &err);
    try std.testing.expectEqual(cfg.SwitcherStyle.umbriel, um.switcher.style);
    try std.testing.expectError(error.Invalid, parse("[switcher]\nstyle = \"carousel\"\n", &err));
}

test "parse extended bar layout, islands and hyprland options" {
    const text =
        \\[appearance]
        \\accent = "blue"
        \\font_family = "Noto Sans CJK SC"
        \\font_scale = 1.15
        \\[bar]
        \\position = "bottom"
        \\height = 38
        \\layout = "L:launcher,clock | L!:volume | C:clock | R:power"
        \\islands = true
        \\style = "chevron"
        \\[tiling]
        \\mode = "scroll"
        \\[hyprland]
        \\gaps_in = 8
        \\rounding = 10
        \\
    ;
    var err: Error = .{};
    const c = try parse(text, &err);
    try std.testing.expectEqual(cfg.Accent.blue, c.appearance.accent);
    try std.testing.expect(c.bar.custom_layout);
    try std.testing.expectEqual(@as(u8, 4), c.bar.island_count);
    try std.testing.expectEqual(@as(u8, 5), c.bar.slot_count);
    try std.testing.expect(c.barIslands());
    try std.testing.expectEqual(cfg.BarStyle.chevron, c.barStyle());
    try std.testing.expectEqual(@as(u16, 10), c.effectiveRounding());
}

test "bar style: the old rounded value loads as pill" {
    var err: Error = .{};
    const c = try parse("[bar]\nstyle = \"rounded\"\n", &err);
    try std.testing.expectEqual(cfg.BarStyle.pill, c.barStyle());
    // A rounded appearance gives pill islands when the bar has no style key.
    const d = try parse("[appearance]\nshape = \"rounded\"\n", &err);
    try std.testing.expectEqual(cfg.BarStyle.pill, d.barStyle());
    // A custom shape in SVG path form loads.
    const e = try parse("[bar]\ncustom_shape = \"M0.3 0 A0.5 0.5 0 0 1 0.3 1\"\n", &err);
    try std.testing.expectEqualStrings("M0.3 0 A0.5 0.5 0 0 1 0.3 1", e.bar.custom_shape.slice());
}

test "calm motion" {
    cfg.reduce_motion = true;
    defer cfg.reduce_motion = false;
    const m = cfg.calm(.{
        .property = .translation, .to = .{ 0, 10 }, .duration_ms = 300,
        .curve = theme.snappy, .repeat = 6, .alternate = true,
    });
    try std.testing.expectEqual(@as(u16, 1), m.repeat);
    try std.testing.expectEqual(@as(f32, 10), m.from.?[1]);
}

test "islands are beside the Dock by default, and a key of the user stays" {
    const expect = std.testing.expect;
    var err: Error = .{};
    const on = try parse("[bar]\nislands = true\n", &err);
    try expect(on.barBeside() and on.bar.look(true) == .nested);
    try expect(on.dock.hideMode(true) == .never);
    // The pill shape turns the islands on too.
    try expect((try parse("[appearance]\nshape = \"pill\"\n", &err)).barBeside());

    // The floating islands at the edge of the bar.
    for ([_][]const u8{
        "[bar]\nislands = false\n",
        "[bar]\nislands = true\nbeside_dock = false\n",
        "[bar]\nislands = true\nposition = \"left\"\n",
        "[bar]\nislands = true\nlayout = \"L:launcher | C:clock\"\n",
        "[bar]\nislands = true\nenabled = false\n",
        "[bar]\nislands = true\n[dock]\nenabled = false\n",
        "[bar]\nislands = true\n[dock]\nposition = \"left\"\n",
        "[bar]\nislands = true\n[dock]\nstyle = \"full\"\n",
    }) |text| {
        const c = try parse(text, &err);
        try expect(!c.barBeside());
        try expect(c.bar.look(false) == .separate and c.dock.hideMode(false) == .overlap);
    }

    const own = try parse(
        \\[bar]
        \\islands = true
        \\beside_dock = true
        \\layout = "L:workspaces | R:clock"
        \\island_look = "separate"
        \\item_weather = "off"
        \\[dock]
        \\autohide = "always"
        \\
    , &err);
    try expect(own.barBeside() and own.bar.look(true) == .separate);
    try expect(own.bar.zoneOf(.weather, true) == .off);
    try expect(own.dock.hideMode(true) == .always);
}
