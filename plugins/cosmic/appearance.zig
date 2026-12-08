// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The appearance push of the cosmic driver (docs/compositors.md, section
//! "cosmic", "Appearance"). cosmic-comp reads cosmic-config: one RON file for
//! each key in `$XDG_CONFIG_HOME/cosmic/<id>/v1/<key>`. This file maps the
//! values of the `[hyprland]` section of shell.toml to these keys.
//!
//! - A key is written only when its text changes, through a temporary file
//!   and a rename.
//! - A key with a struct value (xkb_config, input_default, input_touchpad)
//!   changes only the mapped fields. The other fields of the user stay. Without
//!   a file of the user or of the system, the start is the default value of
//!   cosmic-comp. A new sub-struct gets the fields that have no default.
//! - cosmic-comp 1.12.0 reads the theme again only when the key
//!   com.system76.CosmicTheme.Mode/v1/is_dark changes. After a change of a
//!   theme key the driver writes is_dark again with the same value.
//!
//! No allocation: all text is in buffers on the stack.
const std = @import("std");
const api = @import("shell").sdk;
const ron = @import("ron.zig");

const files = api.files;
const Hyprland = api.config.Config.Hyprland;

const comp_id = "com.system76.CosmicComp";
const mode_id = "com.system76.CosmicTheme.Mode";
const theme_ids = [_][]const u8{
    "com.system76.CosmicTheme.Dark",
    "com.system76.CosmicTheme.Light",
};

/// The largest key file that the driver reads.
const max_text = 8 << 10;

/// The result of one push.
pub const Stats = struct {
    /// Keys written.
    written: u8 = 0,
    /// Keys that could not be read or written.
    failed: u8 = 0,
};

/// The directories of one push.
pub const Dirs = struct {
    /// The XDG configuration directory (for example ~/.config).
    config: []const u8,
    /// XDG_DATA_DIRS: the system defaults of cosmic-config.
    data: []const u8 = "/usr/local/share:/usr/share",
};

/// The directories from the environment of the process.
pub fn envDirs(buf: []u8) ?Dirs {
    const xdg = api.proc.env("XDG_CONFIG_HOME", "");
    const home = api.proc.env("HOME", "");
    const config = if (xdg.len > 0) xdg else std.fmt.bufPrint(buf, "{s}/.config", .{home}) catch
        return null;
    if (config.len == 0 or config[0] != '/') return null;
    const data = api.proc.env("XDG_DATA_DIRS", "");
    return .{ .config = config, .data = if (data.len > 0) data else "/usr/local/share:/usr/share" };
}

fn keyPath(buf: []u8, base: []const u8, id: []const u8, key: []const u8) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/cosmic/{s}/v1/{s}", .{ base, id, key }, 0) catch null;
}

/// The text of a key in the file of the user.
fn readUser(buf: []u8, d: Dirs, id: []const u8, key: []const u8) ?[]const u8 {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    return files.readStack(keyPath(&pbuf, d.config, id, key) orelse return null, buf);
}

/// The text of a key in the first system default (XDG_DATA_DIRS).
fn readSystem(buf: []u8, d: Dirs, id: []const u8, key: []const u8) ?[]const u8 {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    var it = std.mem.tokenizeScalar(u8, d.data, ':');
    while (it.next()) |dir| {
        const p = keyPath(&pbuf, dir, id, key) orelse continue;
        if (files.readStack(p, buf)) |t| return t;
    }
    return null;
}

/// Write the key file of the user in one atomic step.
fn writeKey(s: *Stats, d: Dirs, id: []const u8, key: []const u8, text: []const u8) void {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = keyPath(&pbuf, d.config, id, key) orelse {
        s.failed += 1;
        return;
    };
    _ = files.makePath(std.fs.path.dirname(path) orelse "");
    if (files.writeAtomic(path, text)) s.written += 1 else s.failed += 1;
}

/// Write a key with a complete value when the file of the user differs.
fn put(s: *Stats, d: Dirs, id: []const u8, key: []const u8, text: []const u8) void {
    var buf: [max_text]u8 = undefined;
    if (readUser(&buf, d, id, key)) |old| {
        if (std.mem.eql(u8, std.mem.trim(u8, old, " \t\r\n"), text)) return;
    }
    writeKey(s, d, id, key, text);
}

/// One field of a struct key: the path of ron.set and the value text.
const Edit = struct { path: []const []const u8, value: []const u8 };

/// Change fields of a struct key. The other text of the key stays. The
/// start is the file of the user, else the system default, else `empty`.
fn patch(
    s: *Stats,
    d: Dirs,
    id: []const u8,
    key: []const u8,
    empty: []const u8,
    edits: []const Edit,
) void {
    var base: [max_text]u8 = undefined;
    var bufs: [2][max_text]u8 = undefined;
    const user = readUser(&base, d, id, key);
    const start = user orelse readSystem(&base, d, id, key) orelse empty;
    var text = start;
    for (edits, 0..) |e, i| text = ron.set(&bufs[i % 2], text, e.path, e.value) orelse {
        s.failed += 1;
        return;
    };
    if (user != null and std.mem.eql(u8, start, text)) return;
    writeKey(s, d, id, key, text);
}

fn textLen(buf: []u8, comptime f: []const u8, args: anytype) usize {
    return (std.fmt.bufPrint(buf, f, args) catch return 0).len;
}

/// The default values of cosmic-comp 1.12.0 for keys without a file.
const xkb_default = "(rules: \"\", model: \"pc104\", layout: \"us\", variant: \"\", " ++
    "options: None, repeat_delay: 600, repeat_rate: 25)";
const input_empty = "(state: Enabled)";
/// A new ScrollConfig needs all its fields (MissingStructField otherwise).
const scroll_part = "scroll_config?;method: None, scroll_button: None, scroll_factor: None";

/// The values that the driver writes. Each value is the full RON text.
pub const Values = struct {
    gaps: [24]u8 = undefined,
    gaps_len: usize = 0,
    hint: [8]u8 = undefined,
    hint_len: usize = 0,
    rate: [8]u8 = undefined,
    rate_len: usize = 0,
    delay: [8]u8 = undefined,
    delay_len: usize = 0,
    speed: [16]u8 = undefined,
    speed_len: usize = 0,

    /// The gap between two windows of Hyprland is 2 * gaps_in, and the gap
    /// at the screen edge is gaps_out. In cosmic-comp the gap between windows
    /// is the second number and the gap at the edge is the sum of the two
    /// numbers. An edge gap smaller than the window gap is not possible.
    pub fn of(hc: Hyprland) Values {
        var v: Values = .{};
        const inner: u32 = @as(u32, hc.gaps_in) * 2;
        const outer: u32 = @as(u32, hc.gaps_out) -| inner;
        v.gaps_len = textLen(&v.gaps, "({d}, {d})", .{ outer, inner });
        v.hint_len = textLen(&v.hint, "{d}", .{hc.border_size});
        v.rate_len = textLen(&v.rate, "{d}", .{hc.kb_repeat_rate});
        v.delay_len = textLen(&v.delay, "{d}", .{hc.kb_repeat_delay});
        const sens = std.math.clamp(hc.sensitivity, -1.0, 1.0);
        v.speed_len = textLen(&v.speed, "{d:.2}", .{sens});
        return v;
    }
};

fn boolText(b: bool) []const u8 {
    return if (b) "true" else "false";
}

fn someBool(b: bool) []const u8 {
    return if (b) "Some(true)" else "Some(false)";
}

/// The window hint color of a border preset. "glass" and "accent" use the
/// accent color of COSMIC (None).
pub fn windowHint(preset: anytype) []const u8 {
    return switch (preset) {
        .blue => "Some((red: 0.424, green: 0.706, blue: 0.933))",
        .emerald => "Some((red: 0.424, green: 0.796, blue: 0.545))",
        .amber => "Some((red: 0.941, green: 0.706, blue: 0.353))",
        else => "None",
    };
}

/// Write the mapped values of `hc` to the cosmic-config keys in `d`.
pub fn push(d: Dirs, hc: Hyprland) Stats {
    var s: Stats = .{};
    const v = Values.of(hc);
    put(&s, d, comp_id, "active_hint", boolText(hc.border_size > 0));
    put(&s, d, comp_id, "focus_follows_cursor", boolText(hc.follow_mouse == 1));
    put(&s, d, comp_id, "cursor_follows_focus", boolText(hc.cursor_follows_focus));
    put(&s, d, comp_id, "edge_snap_threshold", if (hc.snap) "10" else "0");
    patch(&s, d, comp_id, "xkb_config", xkb_default, &.{
        .{ .path = &.{"repeat_rate"}, .value = v.rate[0..v.rate_len] },
        .{ .path = &.{"repeat_delay"}, .value = v.delay[0..v.delay_len] },
    });
    const speed: Edit = .{
        .path = &.{ "acceleration?;profile: None", "speed" },
        .value = v.speed[0..v.speed_len],
    };
    const scroll = [_][]const u8{ scroll_part, "natural_scroll" };
    patch(&s, d, comp_id, "input_default", input_empty, &.{
        speed, .{ .path = &scroll, .value = someBool(hc.mouse_natural_scroll) },
    });
    patch(&s, d, comp_id, "input_touchpad", input_empty, &.{
        speed, .{ .path = &scroll, .value = someBool(hc.touchpad_natural_scroll) },
    });
    const before = s.written;
    for (theme_ids) |id| {
        put(&s, d, id, "gaps", v.gaps[0..v.gaps_len]);
        put(&s, d, id, "active_hint", v.hint[0..v.hint_len]);
        put(&s, d, id, "window_hint", windowHint(hc.border_preset));
    }
    if (s.written != before) {
        // Write is_dark again with the same value: cosmic-comp then reads the theme.
        var buf: [64]u8 = undefined;
        const mode = readUser(&buf, d, mode_id, "is_dark") orelse
            readSystem(&buf, d, mode_id, "is_dark") orelse "true";
        writeKey(&s, d, mode_id, "is_dark", std.mem.trim(u8, mode, " \t\r\n"));
    }
    return s;
}

/// Push with the directories of the environment. The shell calls it through
/// the verb applyConfig, the settings program through the contribution apply.
pub fn pushEnv(config_home: ?[]const u8, hc: Hyprland) Stats {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    var d = envDirs(&buf) orelse return .{ .failed = 1 };
    if (config_home) |h| if (h.len > 0) {
        d.config = h;
    };
    return push(d, hc);
}

/// Write autotile (and optionally PerWorkspace behavior) to cosmic-config.
pub fn pushTiling(d: Dirs, tiled: bool, per_workspace: bool) Stats {
    var s: Stats = .{};
    put(&s, d, comp_id, "autotile", boolText(tiled));
    if (per_workspace) put(&s, d, comp_id, "autotile_behavior", "PerWorkspace");
    return s;
}

/// Push tiling keys with the directories of the environment.
pub fn pushTilingEnv(config_home: ?[]const u8, tiled: bool, per_workspace: bool) Stats {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    var d = envDirs(&buf) orelse return .{ .failed = 1 };
    if (config_home) |h| if (h.len > 0) {
        d.config = h;
    };
    return pushTiling(d, tiled, per_workspace);
}

test "push writes changed keys, keeps user fields and touches the mode" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const root = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    var cb: [std.fs.max_path_bytes]u8 = undefined;
    var db: [std.fs.max_path_bytes]u8 = undefined;
    var sb: [std.fs.max_path_bytes]u8 = undefined;
    const sys = try std.fmt.bufPrint(&sb, "{s}/sys", .{root});
    const d: Dirs = .{
        .config = try std.fmt.bufPrint(&cb, "{s}/config", .{root}),
        .data = try std.fmt.bufPrint(&db, "{s}/none:{s}", .{ root, sys }),
    };
    var kb: [std.fs.max_path_bytes]u8 = undefined;
    // A system default for the touchpad and a user file for the keyboard.
    const sys_tp = keyPath(&kb, sys, comp_id, "input_touchpad").?;
    try std.testing.expect(files.makePath(std.fs.path.dirname(sys_tp).?));
    const tp_text = "(state: Enabled, tap_config: Some((enabled: true)))";
    try std.testing.expect(files.writeAtomic(sys_tp, tp_text));
    const xkb = keyPath(&kb, d.config, comp_id, "xkb_config").?;
    try std.testing.expect(files.makePath(std.fs.path.dirname(xkb).?));
    const xkb_text = "(layout: \"us\", repeat_delay: 600, repeat_rate: 25)";
    try std.testing.expect(files.writeAtomic(xkb, xkb_text));

    var hc: Hyprland = .{};
    hc.gaps_in = 5;
    hc.gaps_out = 20;
    hc.kb_repeat_rate = 40;
    hc.sensitivity = -0.3;
    const s1 = push(d, hc);
    // 4 comp keys, xkb_config, the 2 input keys, 6 theme keys, is_dark.
    try std.testing.expectEqual(Stats{ .written = 14 }, s1);
    var rb: [max_text]u8 = undefined;
    const want_xkb = "(layout: \"us\", repeat_delay: 600, repeat_rate: 40)";
    try std.testing.expectEqualStrings(want_xkb, files.readStack(xkb, &rb).?);
    const tp = keyPath(&kb, d.config, comp_id, "input_touchpad").?;
    const want_tp = "(state: Enabled, tap_config: Some((enabled: true)), " ++
        "acceleration: Some((profile: None, speed: -0.30)), scroll_config: Some((method: None, " ++
        "scroll_button: None, scroll_factor: None, natural_scroll: Some(true))),)";
    try std.testing.expectEqualStrings(want_tp, files.readStack(tp, &rb).?);
    const in = keyPath(&kb, d.config, comp_id, "input_default").?;
    try std.testing.expectEqualStrings("(state: Enabled, acceleration: Some((profile: None, " ++
        "speed: -0.30)), scroll_config: Some((method: None, scroll_button: None, " ++
        "scroll_factor: None, natural_scroll: Some(false))),)", files.readStack(in, &rb).?);
    const gaps = keyPath(&kb, d.config, theme_ids[1], "gaps").?;
    try std.testing.expectEqualStrings("(10, 10)", files.readStack(gaps, &rb).?);
    const mode = keyPath(&kb, d.config, mode_id, "is_dark").?;
    try std.testing.expectEqualStrings("true", files.readStack(mode, &rb).?);
    // The same values again: no write.
    try std.testing.expectEqual(Stats{}, push(d, hc));
    // One theme value: the 2 theme keys and is_dark.
    hc.border_size = 3;
    try std.testing.expectEqual(Stats{ .written = 3 }, push(d, hc));
}
