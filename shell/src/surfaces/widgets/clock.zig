// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Clock widget: an analog dial on the glass card. The dial has 12 hour
//! marks, minute dots on large dials, hour and minute hands and an optional
//! second hand in the accent color. A short date line shows under the dial
//! (tall card) or a digital time and the date show beside it (wide card).
//!
//! Cost: about 80 scene items and no path rasterization per redraw. The
//! hands are boxes in rotated groups, so a new second does not create new
//! atlas entries. The desktop redraws the widget once per second only when
//! seconds are on, else once per minute.
const std = @import("std");
const zui = @import("zui");
const i18n = @import("../../core/i18n.zig");
const theme = @import("../../theme.zig");
const clock = @import("../../core/clock.zig");
const calendar = @import("../../core/calendar.zig");
const ui_mod = @import("../../ui/ui.zig");
const card = @import("card.zig");
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

const tau = std.math.tau;

/// Smallest card size in logical pixels.
pub const min_size = [2]f32{ 140, 140 };
/// Card size of a new clock widget (dial with the date line under it).
pub const default_size = [2]f32{ 216, 248 };

/// Height of the date line under the dial.
const date_h: f32 = 20;
/// Space between the dial and the date line.
const date_gap: f32 = 8;

/// Hand angles in radians, clockwise from 12 o'clock.
pub const Angles = struct { hour: f32, minute: f32, second: f32 };

/// Compute the hand angles. The minute hand moves with the seconds and the
/// hour hand moves with the minutes, as on a mechanical clock.
pub fn angles(hour: u8, minute: u8, second: u8) Angles {
    const s: f32 = @floatFromInt(@min(second, 59));
    const m = @as(f32, @floatFromInt(@min(minute, 59))) + s / 60.0;
    const h = @as(f32, @floatFromInt(hour % 12)) + m / 60.0;
    return .{ .hour = h / 12.0 * tau, .minute = m / 60.0 * tau, .second = s / 60.0 * tau };
}

/// Where the parts of the clock go inside the card.
pub const Layout = struct {
    /// Square box of the dial.
    dial: Rect,
    /// Text area: the date line (tall) or the time and the date (wide).
    text: ?Rect,
    /// True when the text is beside the dial.
    wide: bool,
};

/// Fit the dial and the text into the card rectangle r.
pub fn layout(r: Rect) Layout {
    const p = card.pad;
    const in_w = @max(0, r.w - 2 * p);
    const in_h = @max(0, r.h - 2 * p);
    if (r.w >= r.h * 1.45) {
        // Wide card: dial at the left, digital time and date at the right.
        const d = @min(in_h, in_w * 0.5);
        const dial: Rect = .{ .x = r.x + p, .y = r.y + (r.h - d) / 2, .w = d, .h = d };
        const tx = dial.x + d + 18;
        return .{
            .dial = dial,
            .text = .{ .x = tx, .y = r.y + p, .w = @max(0, r.x + r.w - p - tx), .h = in_h },
            .wide = true,
        };
    }
    const text_room = date_h + date_gap;
    const with_text = in_h - text_room >= 96 and in_w >= 96;
    const avail_h = if (with_text) in_h - text_room else in_h;
    const d = @min(in_w, avail_h);
    const top = r.y + p + (avail_h - d) / 2;
    const dial: Rect = .{ .x = r.x + (r.w - d) / 2, .y = top, .w = d, .h = d };
    const text: ?Rect = if (with_text)
        .{ .x = r.x + p, .y = dial.y + d + date_gap, .w = in_w, .h = date_h }
    else
        null;
    return .{ .dial = dial, .text = text, .wide = false };
}

/// Rotation by angle a (clockwise on screen) around the point (cx, cy).
fn rotation(a: f32, cx: f32, cy: f32) [6]f32 {
    const c = @cos(a);
    const s = @sin(a);
    return .{ c, s, -s, c, cx, cy };
}

/// One hand or mark along the 12 o'clock axis of a rotated group: a
/// rounded bar from radius `from` to radius `to` (to > from, both may be
/// negative for the tail side).
fn bar(ui: *Ui, from: f32, to: f32, w: f32, col: zui.Color) void {
    ui.box(0, .{ .x = -w / 2, .y = -to, .w = w, .h = to - from }, w / 2, col);
}

pub fn draw(ui: *Ui, r: Rect, now_s: i64, show_seconds: bool, op: f32) void {
    card.draw(ui, r, op);
    const t = clock.local(now_s);
    const lay = layout(r);
    drawDial(ui, lay.dial, t, show_seconds, op);
    const tr = lay.text orelse return;
    const date = i18n.fmt(ui, "surfaces.widgets.date", .{
        calendar.weekdayShortSun0(t.weekday),
        calendar.monthShort(t.month),
        t.day,
    });
    if (!lay.wide) {
        ui.fitted(
            tr,
            date,
            theme.footnote,
            card.scaleAlpha(theme.text_secondary, op),
            .medium,
            .center,
        );
        return;
    }
    const time_txt = if (show_seconds)
        ui.fmt("{d:0>2}:{d:0>2}:{d:0>2}", .{ t.hour, t.minute, t.second })
    else
        ui.fmt("{d:0>2}:{d:0>2}", .{ t.hour, t.minute });
    const time_sz: f32 = std.math.clamp(tr.h * 0.30, 22, 40);
    const block_h = time_sz + 8 + date_h;
    const ty = tr.y + (tr.h - block_h) / 2;
    ui.fitted(
        .{ .x = tr.x, .y = ty, .w = tr.w, .h = time_sz + 8 },
        time_txt,
        time_sz,
        card.scaleAlpha(theme.text_primary, op),
        .bold,
        .start,
    );
    ui.fitted(
        .{ .x = tr.x, .y = ty + time_sz + 8, .w = tr.w, .h = date_h },
        date,
        theme.footnote,
        card.scaleAlpha(theme.text_secondary, op),
        .medium,
        .start,
    );
}

fn drawDial(ui: *Ui, dial: Rect, t: clock.Local, show_seconds: bool, op: f32) void {
    const rad = dial.w / 2;
    if (rad < 24) return;
    const cx = dial.x + rad;
    const cy = dial.y + rad;
    const k = op;

    // Face: a soft inner shadow, a slightly lighter disc and a glass rim.
    // The face is a tint over the card glass, so it follows the light and
    // dark themes and stays legible on any wallpaper.
    const face = if (theme.is_light) theme.rgb(0xFFFFFF, 0.55) else theme.rgb(0xFFFFFF, 0.06);
    ui.shadow(dial, rad, card.scaleAlpha(theme.drop_shadow, k * 0.6), 10, 2);
    ui.boxEdge(0, dial, rad, card.scaleAlpha(face, k), card.scaleAlpha(theme.separator, k));
    ui.ring(dial, rad, 1, &.{
        .{ .color = card.scaleAlpha(theme.rim_top, k), .position = 0 },
        .{ .color = card.scaleAlpha(theme.rim_bottom, k), .position = 1 },
    });

    const mark_out = rad - @max(5, rad * 0.07);
    // Minute dots between the hour marks (only when there is room).
    if (rad >= 64) {
        const dot: f32 = if (rad >= 96) 2.2 else 1.8;
        const dot_col = card.scaleAlpha(theme.text_tertiary, k);
        for (0..60) |i| {
            if (i % 5 == 0) continue;
            const a = @as(f32, @floatFromInt(i)) / 60.0 * tau;
            const px = cx + @sin(a) * (mark_out - 1);
            const py = cy - @cos(a) * (mark_out - 1);
            ui.box(
                0,
                .{ .x = px - dot / 2, .y = py - dot / 2, .w = dot, .h = dot },
                dot / 2,
                dot_col,
            );
        }
    }
    // Hour marks: longer and stronger at 12, 3, 6 and 9.
    for (0..12) |i| {
        const quarter = i % 3 == 0;
        const len = rad * (if (quarter) @as(f32, 0.15) else 0.09);
        const w: f32 = if (quarter) @max(3, rad * 0.035) else @max(2, rad * 0.022);
        const col = if (quarter) theme.text_primary else theme.text_secondary;
        ui.push(0, .{ .transform = rotation(@as(f32, @floatFromInt(i)) / 12.0 * tau, cx, cy) });
        bar(ui, mark_out - len, mark_out, w, card.scaleAlpha(col, k));
        ui.pop();
    }

    // Hands, back to front: hour, minute, second.
    const an = angles(t.hour, t.minute, t.second);
    const hand_col = card.scaleAlpha(theme.text_primary, k);
    const shade = card.scaleAlpha(theme.drop_shadow, k);
    const hour_w = @max(4, rad * 0.075);
    const min_w = @max(3, rad * 0.05);
    ui.push(0, .{ .transform = rotation(an.hour, cx, cy) });
    ui.shadow(
        .{ .x = -hour_w / 2, .y = -rad * 0.52, .w = hour_w, .h = rad * 0.62 },
        hour_w / 2,
        shade,
        4,
        1,
    );
    bar(ui, -rad * 0.10, rad * 0.52, hour_w, hand_col);
    ui.pop();
    ui.push(0, .{ .transform = rotation(an.minute, cx, cy) });
    ui.shadow(
        .{ .x = -min_w / 2, .y = -rad * 0.76, .w = min_w, .h = rad * 0.88 },
        min_w / 2,
        shade,
        4,
        1,
    );
    bar(ui, -rad * 0.12, rad * 0.76, min_w, hand_col);
    ui.pop();

    const cap = @max(4, rad * 0.06);
    ui.box(0, .{ .x = cx - cap, .y = cy - cap, .w = 2 * cap, .h = 2 * cap }, cap, hand_col);
    if (show_seconds) {
        const acc = card.scaleAlpha(theme.accent, k);
        const sec_w = @max(1.5, rad * 0.016);
        ui.push(0, .{ .transform = rotation(an.second, cx, cy) });
        bar(ui, -rad * 0.20, rad * 0.86, sec_w, acc);
        // Counterweight on the tail.
        const cw = @max(3, rad * 0.035);
        ui.box(0, .{ .x = -cw, .y = rad * 0.20 - cw, .w = 2 * cw, .h = 2 * cw }, cw, acc);
        ui.pop();
        const sc = @max(2.5, rad * 0.035);
        ui.box(0, .{ .x = cx - sc, .y = cy - sc, .w = 2 * sc, .h = 2 * sc }, sc, acc);
    } else {
        const inner = cap * 0.45;
        ui.box(
            0,
            .{ .x = cx - inner, .y = cy - inner, .w = 2 * inner, .h = 2 * inner },
            inner,
            card.scaleAlpha(face, k),
        );
    }
}

test "clock hand angles" {
    const eps = 1e-4;
    const noon = angles(12, 0, 0);
    try std.testing.expectApproxEqAbs(@as(f32, 0), noon.hour, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 0), noon.minute, eps);
    const three = angles(15, 0, 0);
    try std.testing.expectApproxEqAbs(@as(f32, tau / 4.0), three.hour, eps);
    // 6:30: the hour hand is half way between 6 and 7.
    const half = angles(6, 30, 0);
    try std.testing.expectApproxEqAbs(@as(f32, tau * 6.5 / 12.0), half.hour, eps);
    try std.testing.expectApproxEqAbs(@as(f32, tau / 2.0), half.minute, eps);
    const sec = angles(0, 0, 45);
    try std.testing.expectApproxEqAbs(@as(f32, tau * 0.75), sec.second, eps);
}

test "clock layout keeps the dial square and inside the card" {
    const tall = layout(.{ .x = 10, .y = 20, .w = default_size[0], .h = default_size[1] });
    try std.testing.expect(!tall.wide);
    try std.testing.expectEqual(tall.dial.w, tall.dial.h);
    try std.testing.expect(tall.text != null);
    try std.testing.expect(tall.text.?.y + tall.text.?.h <= 20 + default_size[1]);
    // An old config with the 316 x 142 card gets the wide layout.
    const wide = layout(.{ .x = 0, .y = 0, .w = 316, .h = 142 });
    try std.testing.expect(wide.wide);
    try std.testing.expect(wide.dial.x + wide.dial.w <= wide.text.?.x);
    const small = layout(.{ .x = 0, .y = 0, .w = min_size[0], .h = min_size[1] });
    try std.testing.expect(small.dial.w >= 100);
    try std.testing.expect(small.dial.y >= 0 and small.dial.y + small.dial.h <= min_size[1]);
}
