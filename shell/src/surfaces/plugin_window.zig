// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Dropdown windows of plugin applets. A plugin with `window = "<command>"`
//! opens the command in a terminal window next to its applet. The window
//! slides in from the bar edge (a Hyprland window rule sets float, size,
//! position and animation). A second click on the applet closes it.
const std = @import("std");
const theme = @import("../theme.zig");
const proc = @import("../core/proc.zig");
const plugins_mod = @import("../services/plugins.zig");
const Bar = @import("bar.zig").Bar;
const bar_dock = @import("bar_dock.zig");

pub const default_w: f32 = 960;
pub const default_h: f32 = 620;

/// Window class of the dropdown of plugin `id`. Ghostty accepts only a
/// valid GTK application ID ("a.b.c": letters, digits and "_", no element
/// starts with a digit). Other characters of the id become "_".
pub fn className(buf: []u8, id: []const u8) ?[]const u8 {
    const prefix = "calico.drop.";
    if (id.len == 0 or buf.len < prefix.len + id.len + 1) return null;
    var n: usize = (std.fmt.bufPrint(buf, prefix, .{}) catch return null).len;
    if (std.ascii.isDigit(id[0])) {
        buf[n] = 'p';
        n += 1;
    }
    for (id) |ch| {
        buf[n] = if (std.ascii.isAlphanumeric(ch) or ch == '_') ch else '_';
        n += 1;
    }
    return buf[0..n];
}

pub const Geometry = struct { x: f32, y: f32, w: f32, h: f32 };

/// Place a w × h window next to the bar on an output of size `out`, centered
/// on the bar-local point `at` along the bar.
pub fn place(pos: anytype, out: [2]f32, at: [2]f32, size: [2]f32, bar: f32, gap: f32) Geometry {
    const w = @min(size[0], out[0] - 16);
    const h = @min(size[1], out[1] - 16);
    const cx = std.math.clamp(at[0] - w / 2, 8, @max(8, out[0] - w - 8));
    const cy = std.math.clamp(at[1] - h / 2, 8, @max(8, out[1] - h - 8));
    return switch (pos) {
        .top => .{ .x = cx, .y = bar + gap, .w = w, .h = h },
        .bottom => .{ .x = cx, .y = out[1] - bar - gap - h, .w = w, .h = h },
        .left => .{ .x = bar + gap, .y = cy, .w = w, .h = h },
        .right => .{ .x = out[0] - bar - gap - w, .y = cy, .w = w, .h = h },
    };
}

/// Open or close the dropdown window of plugin `idx`. `at` is the click
/// point in bar coordinates.
pub fn toggle(b: *Bar, idx: usize, at: [2]f32) void {
    const sh = b.shell;
    const p = &sh.plugins.items[idx];
    var cls_buf: [72]u8 = undefined;
    const cls = className(&cls_buf, p.id.slice()) orelse return;
    if (sh.comp.stale and sh.comp.available) sh.comp.call(.refresh, .{});
    for (sh.comp.snapshot.clients) |cl| {
        if (std.mem.eql(u8, cl.class, cls) or std.mem.eql(u8, cl.initialClass, cls)) {
            sh.comp.call(.closeWindow, .{cl.address});
            return;
        }
    }
    const out = b.output.logicalSize(sh);
    var origin: [2]f32 = .{ 0, 0 };
    if (sh.comp.snapshot.monitor(b.output.nameText())) |m| {
        origin = .{ @floatFromInt(m.x), @floatFromInt(m.y) };
    }
    var size: [2]f32 = .{
        if (p.window_w > 0) @floatFromInt(p.window_w) else default_w,
        if (p.window_h > 0) @floatFromInt(p.window_h) else default_h,
    };
    // The option "window_size" ("WxH") overrides the manifest size.
    if (p.options.find("window_size")) |o| {
        var it = std.mem.splitScalar(u8, o.current(), 'x');
        const ws = std.fmt.parseFloat(f32, it.next() orelse "") catch size[0];
        const hs = std.fmt.parseFloat(f32, it.next() orelse "") catch size[1];
        size = .{ ws, hs };
    }
    const pos = bar_dock.edge(sh);
    const bar_h: f32 = @floatFromInt(bar_dock.thickness(sh));
    const g = place(pos, out, at, size, bar_h, theme.popup_gap);
    sh.comp.call(.placeFloating, .{ cls, .{ origin[0] + g.x, origin[1] + g.y, g.w, g.h }, pos });
    launch(p, cls);
}

/// Open or close the dropdown of plugin `idx` from the end of the bar on
/// the focused output (control command "plugins trigger <id> window").
pub fn toggleFocused(sh: anytype, idx: usize) void {
    const o = sh.focusedOutput() orelse return;
    const b = o.bar orelse return;
    const w: f32 = @floatFromInt(b.surface.width);
    const h: f32 = @floatFromInt(b.surface.height);
    toggle(b, idx, .{ @max(0, w - 200), @max(0, h - 200) });
}

fn launch(p: *const plugins_mod.Plugin, cls: []const u8) void {
    var inner_buf: [2048]u8 = undefined;
    const inner = plugins_mod.buildShellCmd(&inner_buf, p, p.window.slice()) orelse return;
    var class_buf: [96]u8 = undefined;
    var title_buf: [96]u8 = undefined;
    // The option "terminal" overrides the manifest terminal.
    const opt_term: []const u8 = if (p.options.find("terminal")) |o| o.current() else "";
    const term = if (opt_term.len > 0)
        opt_term
    else if (p.terminal.len > 0) p.terminal.slice() else "ghostty";
    const eql = std.mem.eql;
    const title = p.name.slice();
    // The window follows the shell appearance. The plugin option
    // "background" = "terminal" keeps the colors of the terminal.
    const opt_bg: []const u8 = if (p.options.find("background")) |o| o.current() else "";
    var col_buf: [3][48]u8 = undefined;
    const col = if (eql(u8, opt_bg, "terminal")) null else themeArgs(&col_buf, term);
    var argv: [16][]const u8 = undefined;
    var n: usize = 0;
    if (eql(u8, term, "kitty") or eql(u8, term, "foot")) {
        const id_flag: []const u8 = if (eql(u8, term, "kitty")) "--class" else "--app-id";
        for ([_][]const u8{ term, id_flag, cls, "--title", title }) |a| {
            argv[n] = a;
            n += 1;
        }
    } else {
        argv[0] = "ghostty";
        argv[1] = std.fmt.bufPrint(&class_buf, "--class={s}", .{cls}) catch return;
        argv[2] = "--gtk-single-instance=false";
        argv[3] = std.fmt.bufPrint(&title_buf, "--title={s}", .{title}) catch return;
        n = 4;
    }
    if (col) |cs| for (cs) |a| {
        // kitty and foot take "-o key=value"; ghostty takes "--key=value".
        if (!eql(u8, argv[0], "ghostty")) {
            argv[n] = "-o";
            n += 1;
        }
        argv[n] = a;
        n += 1;
    };
    if (eql(u8, argv[0], "ghostty")) {
        argv[n] = "-e";
        n += 1;
    }
    for ([_][]const u8{ "/bin/sh", "-c", inner }) |a| {
        argv[n] = a;
        n += 1;
    }
    _ = proc.launch(argv[0..n]);
}

/// Terminal options for the shell colors: background, text and window opacity.
fn themeArgs(buf: *[3][48]u8, term: []const u8) ?[3][]const u8 {
    const eql = std.mem.eql;
    const bg = theme.base_bg_hex;
    const fg = theme.text_hex;
    const alpha = std.math.clamp(theme.window_bg[3], 0, 1);
    const keys: [3][]const u8 = if (eql(u8, term, "kitty"))
        .{ "background=#", "foreground=#", "background_opacity=" }
    else if (eql(u8, term, "foot"))
        .{ "colors.background=", "colors.foreground=", "colors.alpha=" }
    else
        .{ "--background=", "--foreground=", "--background-opacity=" };
    return .{
        std.fmt.bufPrint(&buf[0], "{s}{x:0>6}", .{ keys[0], bg }) catch return null,
        std.fmt.bufPrint(&buf[1], "{s}{x:0>6}", .{ keys[1], fg }) catch return null,
        std.fmt.bufPrint(&buf[2], "{s}{d:.2}", .{ keys[2], alpha }) catch return null,
    };
}

test "dropdown window placement follows the bar edge" {
    const Pos = enum { top, bottom, left, right };
    const g = place(Pos.top, .{ 1920, 1080 }, .{ 1900, 20 }, .{ 960, 620 }, 40, 8);
    try std.testing.expectEqual(@as(f32, 1920 - 960 - 8), g.x);
    try std.testing.expectEqual(@as(f32, 48), g.y);
    const r = place(Pos.right, .{ 1920, 1080 }, .{ 20, 500 }, .{ 960, 620 }, 40, 8);
    try std.testing.expectEqual(@as(f32, 1920 - 40 - 8 - 960), r.x);
    try std.testing.expectEqual(@as(f32, 190), r.y);
}

test "dropdown window colors follow the shell theme" {
    var buf: [3][48]u8 = undefined;
    const k = themeArgs(&buf, "kitty").?;
    try std.testing.expect(std.mem.startsWith(u8, k[0], "background=#"));
    try std.testing.expectEqual(@as(usize, 18), k[0].len);
    const g = themeArgs(&buf, "ghostty").?;
    try std.testing.expect(std.mem.startsWith(u8, g[2], "--background-opacity=0."));
}

test "dropdown window class is a valid GTK application ID" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("calico.drop.qqtui", className(&buf, "qqtui").?);
    try std.testing.expectEqualStrings("calico.drop.my_plug", className(&buf, "my-plug").?);
    try std.testing.expectEqualStrings("calico.drop.p2fa", className(&buf, "2fa").?);
    try std.testing.expect(className(&buf, "") == null);
}
