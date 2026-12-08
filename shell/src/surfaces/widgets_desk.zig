// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Desktop widgets drawn directly on the primary Desktop surface
//! (0 extra Wayland surfaces, 0 extra textures, ~64 bytes of state).
//! This file does the layout, the dispatch and the plugin widgets. Each
//! built-in widget is one module in widgets/:
//!   - clock:    analog dial with the date (widgets/clock.zig)
//!   - calendar: interactive month grid (widgets/calendar.zig)
//! Both use the same glass card (widgets/card.zig). The options and the list
//! edits that settings and Edit Mode share are in widgets/options.zig.
const std = @import("std");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const loop = @import("../core/loop.zig");
const ui_mod = @import("../ui/ui.zig");
const shell_mod = @import("../shell.zig");
const card = @import("widgets/card.zig");
const clock_w = @import("widgets/clock.zig");
const calendar_w = @import("widgets/calendar.zig");
const options = @import("widgets/options.zig");
const Shell = shell_mod.Shell;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// Hit-test ID range reserved for interactive widget buttons on the desktop.
pub const id_base: u32 = 0x8000;
const id_cal: u32 = id_base + 1; // + 0..calendar_w.id_span
const id_plug_act1: u32 = id_base + 128; // + 0..11
const id_plug_act2: u32 = id_base + 144; // + 0..11

comptime {
    std.debug.assert(id_cal + calendar_w.id_span <= id_plug_act1);
}

pub const State = struct {
    calendar: calendar_w.State = .{},
};

/// Smallest size of a plugin widget card.
const plugin_min = [2]f32{ 240, 136 };

pub fn minSize(kind: config.WidgetKind) [2]f32 {
    return switch (kind) {
        .clock => clock_w.min_size,
        .calendar => calendar_w.min_size,
    };
}

/// Smallest logical distance (px) of a widget to an edge of its work area.
pub const margin: f32 = 12;

/// Top and bottom logical clearance (px) so widgets never sit behind the bar.
pub fn barClearance(bar: config.Config.Bar) [2]f32 {
    if (!bar.enabled) return .{ margin, margin };
    const bh: f32 = @floatFromInt(@max(@as(u32, bar.height), theme.bar_height));
    return switch (bar.position) {
        .top => .{ bh + margin, margin },
        .bottom => .{ margin, bh + margin },
        .left, .right => .{ margin, margin },
    };
}

/// Resolve a WidgetSpec into clamped output-local logical coordinates,
/// respecting the active bar height (`theme.bar_height`) and `bar.position`.
/// Negative `spec.x` anchors from the right edge (`out_w - w + spec.x`).
pub fn resolveRectForBar(spec: config.WidgetSpec, out_w: f32, out_h: f32, bar: config.Config.Bar) Rect {
    return resolveSized(spec.x, spec.y, spec.w, spec.h, minSize(spec.kind), out_w, out_h, bar);
}

/// Resolve a plugin widget rectangle (plugins have no WidgetKind).
pub fn resolvePluginRect(
    x: i16,
    y: i16,
    w: u16,
    h: u16,
    out_w: f32,
    out_h: f32,
    bar: config.Config.Bar,
) Rect {
    return resolveSized(x, y, w, h, plugin_min, out_w, out_h, bar);
}

fn resolveSized(
    sx: i16,
    sy: i16,
    sw: u16,
    sh: u16,
    mins: [2]f32,
    out_w: f32,
    out_h: f32,
    bar: config.Config.Bar,
) Rect {
    const pad_x = margin;
    const clear = barClearance(bar);
    const top_min = clear[0];
    const bot_pad = clear[1];
    const max_w = @max(mins[0], out_w - 2 * pad_x);
    const max_h = @max(mins[1], out_h - top_min - bot_pad);
    const w = std.math.clamp(@as(f32, @floatFromInt(sw)), mins[0], max_w);
    const h = std.math.clamp(@as(f32, @floatFromInt(sh)), mins[1], max_h);
    const raw_x: f32 = if (sx < 0)
        out_w - w + @as(f32, @floatFromInt(sx))
    else
        @as(f32, @floatFromInt(sx));
    const raw_y: f32 = @as(f32, @floatFromInt(sy));
    const max_x = @max(pad_x, out_w - w - pad_x);
    const max_y = @max(top_min, out_h - h - bot_pad);
    return .{
        .x = @round(std.math.clamp(raw_x, pad_x, max_x)),
        .y = @round(std.math.clamp(raw_y, top_min, max_y)),
        .w = @round(w),
        .h = @round(h),
    };
}

/// Resolve a WidgetSpec into clamped output-local logical coordinates using
/// the default top bar clearance (`theme.bar_height`).
pub fn resolveRect(spec: config.WidgetSpec, out_w: f32, out_h: f32) Rect {
    return resolveRectForBar(spec, out_w, out_h, .{
        .enabled = true,
        .position = .top,
        .height = @intCast(@min(theme.bar_height, std.math.maxInt(u16))),
    });
}

/// Encode a logical x coordinate back into `WidgetSpec.x`, preserving negative
/// right-edge anchoring whenever the widget sits closer to the right edge.
pub fn specXFromRect(x: f32, w: f32, out_w: f32) i16 {
    const right_gap = out_w - (x + w);
    if (right_gap < x) {
        const neg = @round(x + w - out_w);
        if (neg < 0) return @intFromFloat(std.math.clamp(neg, -32000, -1));
    }
    return @intFromFloat(std.math.clamp(@round(x), 0, 32000));
}

/// Draw all configured widgets on the primary Desktop surface.
pub fn drawAll(st: *State, sh: *Shell, ui: *Ui) void {
    const cfg = sh.config.current;
    const wcfg = cfg.widgets;
    const op = std.math.clamp(@as(f32, @floatFromInt(wcfg.opacity)) / 100.0, 0.30, 1.0);
    if (wcfg.enabled) {
        const wl = cfg.widgetList();
        const now_s = loop.realtimeS() + sh.clock_offset_s;
        for (wl.slice()) |spec| {
            const r = resolveRectForBar(spec, ui.width, ui.height, cfg.bar);
            switch (spec.kind) {
                .clock => clock_w.draw(ui, r, now_s, wcfg.clock_seconds, op),
                .calendar => calendar_w.draw(&st.calendar, ui, r, now_s, op, id_cal),
            }
        }
    }
    for (sh.plugins.slice(), 0..) |*p, i| {
        if (!p.isWidget()) continue;
        drawPluginWidget(
            ui,
            p,
            i,
            resolvePluginRect(p.x, p.y, p.w, p.h, ui.width, ui.height, cfg.bar),
            op,
        );
    }
}

/// Index of the plugin widget under `at` (output-local logical coordinates).
/// The last drawn widget is on top, so the last match wins.
pub fn pluginWidgetAt(sh: *Shell, at: [2]f32, out_w: f32, out_h: f32) ?usize {
    const bar = sh.config.current.bar;
    var found: ?usize = null;
    for (sh.plugins.slice(), 0..) |*p, i| {
        if (!p.isWidget()) continue;
        const r = resolvePluginRect(p.x, p.y, p.w, p.h, out_w, out_h, bar);
        if (at[0] >= r.x and at[0] < r.x + r.w and at[1] >= r.y and at[1] < r.y + r.h) found = i;
    }
    return found;
}

fn drawPluginWidget(
    ui: *Ui,
    p: *const @import("../services/plugins.zig").Plugin,
    idx: usize,
    r: Rect,
    op: f32,
) void {
    card.draw(ui, r, op);
    const pad_x: f32 = 16;
    const bg_hex: u24 = if (theme.is_light) 0xF5F2EB else 0x161820;
    const acc = if (p.accent_hex) |hx|
        theme.rgb(theme.ensureContrast(hx, bg_hex, 3.5), 1)
    else
        theme.accent;
    const ic_nm = if (p.out_icon.len > 0) p.out_icon.slice() else p.icon.slice();
    const ic = std.meta.stringToEnum(ui_mod.Icon, ic_nm) orelse .sparkle;
    ui.icon(.{ .x = r.x + pad_x, .y = r.y + 14, .w = 15, .h = 15 }, ic, acc);
    const hr: Rect = .{ .x = r.x + pad_x + 22, .y = r.y + 12, .w = r.w - 2 * pad_x - 22, .h = 20 };
    ui.fitted(hr, p.name.slice(), theme.body, theme.text_secondary, .medium, .start);
    const main_t = if (p.text.len > 0) p.text.slice() else "…";
    const mr: Rect = .{ .x = r.x + pad_x, .y = r.y + 38, .w = r.w - 2 * pad_x, .h = 26 };
    ui.fitted(mr, main_t, theme.title2, theme.text_primary, .bold, .start);
    if (p.sub.len > 0) {
        const sr: Rect = .{ .x = r.x + pad_x, .y = r.y + 66, .w = r.w - 2 * pad_x, .h = 18 };
        ui.fitted(sr, p.sub.slice(), theme.footnote, theme.text_secondary, .regular, .start);
    }
    const ay = r.y + r.h - 36;
    if (p.progress) |pv| {
        const frac = @as(f32, @floatFromInt(pv)) / 100.0;
        const bar_y = @min(r.y + 90, ay - 12);
        const bar: Rect = .{ .x = r.x + pad_x, .y = bar_y, .w = r.w - 2 * pad_x, .h = 5 };
        ui.box(0, bar, 2.5, theme.track);
        ui.box(0, .{ .x = bar.x, .y = bar.y, .w = @max(4, bar.w * frac), .h = 5 }, 2.5, acc);
    }
    var ax = r.x + pad_x;
    const acts = [_]struct { lbl: []const u8, id: u32 }{
        .{ .lbl = p.act1_lbl.slice(), .id = id_plug_act1 + @as(u32, @intCast(idx)) },
        .{ .lbl = p.act2_lbl.slice(), .id = id_plug_act2 + @as(u32, @intCast(idx)) },
    };
    for (acts) |a| {
        if (a.lbl.len == 0) continue;
        const bw = @max(@as(f32, 54), ui.textWidth(a.lbl, theme.caption, .medium) + 20);
        const br: Rect = .{ .x = ax, .y = ay, .w = bw, .h = 24 };
        const rad = theme.controlRadius(24);
        ui.boxEdge(0, br, rad, theme.card_hover, theme.outline);
        _ = ui.button(a.id, br, rad);
        ui.label(br, a.lbl, theme.caption, theme.text_primary, .medium, .center);
        ax += bw + 8;
    }
}

/// Handle a left-click on an interactive widget sub-control. Returns true if consumed.
pub fn handleClick(st: *State, sh: *Shell, id: u32) bool {
    if (id < id_base) return false;
    if (calendar_w.handleClick(&st.calendar, id_cal, id)) return true;
    if (id >= id_plug_act1 and id < id_plug_act1 + sh.plugins.n) {
        return sh.plugins.trigger(id - id_plug_act1, "action1");
    }
    if (id >= id_plug_act2 and id < id_plug_act2 + sh.plugins.n) {
        return sh.plugins.trigger(id - id_plug_act2, "action2");
    }
    return false;
}

test "resolveRect anchors negative x from right edge and clamps within output" {
    const r = resolveRect(.{ .kind = .clock, .x = -24, .y = 56, .w = 316, .h = 142 }, 1920, 1080);
    try std.testing.expectEqual(@as(f32, 1580), r.x);
    try std.testing.expectEqual(@as(f32, 56), r.y);
    try std.testing.expectEqual(@as(f32, 316), r.w);
    const clamped = resolveRect(.{ .kind = .calendar, .x = 5000, .y = 5000, .w = 100, .h = 100 }, 1280, 720);
    try std.testing.expect(clamped.w >= minSize(.calendar)[0]);
    try std.testing.expect(clamped.h >= minSize(.calendar)[1]);
    try std.testing.expect(clamped.x + clamped.w <= 1280);
    try std.testing.expect(clamped.y + clamped.h <= 720);
}

test "resolveRectForBar respects top and bottom bar clearance" {
    const top_bar: config.Config.Bar = .{ .enabled = true, .position = .top, .height = 44 };
    const top_clamped = resolveRectForBar(.{ .kind = .clock, .x = 24, .y = 0, .w = 316, .h = 142 }, 1920, 1080, top_bar);
    try std.testing.expect(top_clamped.y >= 44 + 12);

    const bot_bar: config.Config.Bar = .{ .enabled = true, .position = .bottom, .height = 40 };
    const bot_clamped = resolveRectForBar(.{ .kind = .clock, .x = -24, .y = 2000, .w = 316, .h = 142 }, 1920, 1080, bot_bar);
    try std.testing.expect(bot_clamped.y + bot_clamped.h <= 1080 - 40 - 12);
    try std.testing.expectEqual(@as(f32, 1580), bot_clamped.x);

    const no_bar: config.Config.Bar = .{ .enabled = false, .position = .top, .height = 48 };
    const free_top = resolveRectForBar(.{ .kind = .clock, .x = 24, .y = 14, .w = 316, .h = 142 }, 1920, 1080, no_bar);
    try std.testing.expectEqual(@as(f32, 14), free_top.y);

    try std.testing.expectEqual(@as(i16, -24), specXFromRect(1580, 316, 1920));
    try std.testing.expectEqual(@as(i16, 96), specXFromRect(96, 304, 1920));
}

test "only the clock and calendar kinds exist and defaults fit their minimum" {
    try std.testing.expectEqual(@as(usize, 2), std.enums.values(config.WidgetKind).len);
    for (std.enums.values(config.WidgetKind)) |k| {
        const d = options.defaultSpec(k, 0);
        try std.testing.expectEqual(k, d.kind);
        const r = resolveRect(d, 1920, 1080);
        try std.testing.expectEqual(@as(f32, @floatFromInt(d.w)), r.w);
        try std.testing.expectEqual(@as(f32, @floatFromInt(d.h)), r.h);
    }
}

test {
    _ = clock_w;
    _ = calendar_w;
}
