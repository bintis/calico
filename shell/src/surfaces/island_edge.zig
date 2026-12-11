// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The edge of an island as a progress bar (island mode, [bar] beside_dock).
//! A plugin with a value ("progress=NN" in its output, plugins.zig) draws the
//! value on the edge of its panel. The line starts at the middle of the top
//! side and goes clockwise. Equal steps of the value are equal lengths of the
//! edge, also on the round corners. A full value draws the full edge in the
//! success color.
//! The line is the ring of ui.zig (Ui.ring). Clip rectangles cut the ring at
//! the end of the value, so no new path goes into the path atlas.
const std = @import("std");
const zui = @import("zui");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// The width of the line.
pub const line_w: f32 = 2;

/// One quarter of the edge: the first straight part, the corner, the second
/// straight part. Coordinates: x along the first part, y along the second.
const Quarter = struct {
    /// The length of the first straight part.
    a: f32,
    /// The length of the second straight part.
    b: f32,
    /// The corner radius.
    k: f32,

    fn len(q: Quarter) f32 {
        return q.a + q.b + std.math.pi * q.k / 2;
    }

    /// The part of the quarter box before the length `t`, and the center of
    /// the line at `t`. Box: x0, y0, x1, y1 in quarter coordinates.
    fn cut(q: Quarter, t: f32) struct { box: [4]f32, head: [2]f32 } {
        const w_x = q.a + q.k;
        const w_y = q.b + q.k;
        const e = line_w / 2;
        if (t <= q.a) return .{ .box = .{ 0, 0, t, w_y }, .head = .{ t, e } };
        const arc = std.math.pi * q.k / 2;
        if (t <= q.a + arc) {
            const th = (t - q.a) / @max(q.k, 0.001);
            const px = q.a + q.k * @sin(th);
            const py = q.k - q.k * @cos(th);
            const head: [2]f32 = .{ q.a + (q.k - e) * @sin(th), q.k - (q.k - e) * @cos(th) };
            // A cut across the line: vertical in the first half of the corner,
            // horizontal in the second half.
            if (th < @as(f32, std.math.pi) / 4) return .{ .box = .{ 0, 0, px, w_y }, .head = head };
            return .{ .box = .{ 0, 0, w_x, py }, .head = head };
        }
        const y = q.k + @min(t - q.a - arc, q.b);
        return .{ .box = .{ 0, 0, w_x, y }, .head = .{ w_x - e, y } };
    }
};

/// The quarter `i` (0: top right, 1: bottom right, 2: bottom left, 3: top
/// left) of the rounded rectangle r.
fn quarter(r: Rect, k: f32, i: usize) Quarter {
    const hw = r.w / 2 - k;
    const hh = r.h / 2 - k;
    return if (i % 2 == 0) .{ .a = hw, .b = hh, .k = k } else .{ .a = hh, .b = hw, .k = k };
}

/// A point of quarter `i` in the coordinates of r.
fn place(r: Rect, i: usize, p: [2]f32) [2]f32 {
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    return switch (i) {
        0 => .{ cx + p[0], r.y + p[1] },
        1 => .{ r.x + r.w - p[1], cy + p[0] },
        2 => .{ cx - p[0], r.y + r.h - p[1] },
        else => .{ r.x + p[1], cy - p[0] },
    };
}

/// A box of quarter `i` in the coordinates of r. The box grows by the line
/// width on the outer sides, so the cut never touches the outer edge.
fn placeBox(r: Rect, i: usize, b: [4]f32) Rect {
    const p0 = place(r, i, .{ b[0], b[1] });
    const p1 = place(r, i, .{ b[2], b[3] });
    const x0 = @min(p0[0], p1[0]);
    const y0 = @min(p0[1], p1[1]);
    return .{ .x = x0, .y = y0, .w = @max(p0[0], p1[0]) - x0, .h = @max(p0[1], p1[1]) - y0 };
}

/// Draw the value `percent` (0 to 100) on the edge of r (corner radius `radius`).
pub fn draw(ui: *Ui, r: Rect, radius: f32, percent: u8) void {
    drawTinted(ui, r, radius, percent, theme.success);
}

/// Draw the value like draw. A full value (100) uses the color `full`.
pub fn drawTinted(ui: *Ui, r: Rect, radius: f32, percent: u8, full: zui.Color) void {
    if (r.w <= 4 * line_w or r.h <= 4 * line_w) return;
    const k = std.math.clamp(radius, 0, @min(r.w, r.h) / 2);
    const done = percent >= 100;
    const color = if (done) full else theme.accent;
    const stops = [_]zui.Stop{
        .{ .color = color, .position = 0 },
        .{ .color = color, .position = 1 },
    };
    if (done) return ui.ring(r, k, line_w, &stops);
    const total = 4 * quarter(r, k, 0).len();
    var t = total * @as(f32, @floatFromInt(percent)) / 100;
    for (0..4) |i| {
        if (t <= 0) break;
        const q = quarter(r, k, i);
        const c = q.cut(@min(t, q.len()));
        ui.push(0, .{ .clip = .{ .rect = placeBox(r, i, c.box) } });
        ui.ring(r, k, line_w, &stops);
        ui.pop();
        if (t < q.len()) {
            // The head of the line: a small round light.
            const h = place(r, i, c.head);
            const d = 2 * line_w + 2;
            ui.box(0, .{ .x = h[0] - d / 2, .y = h[1] - d / 2, .w = d, .h = d }, d / 2, color);
        }
        t -= q.len();
    }
}

test "equal values are equal lengths of the edge" {
    const r: Rect = .{ .x = 0, .y = 0, .w = 200, .h = 40 };
    const q = quarter(r, 20, 0);
    // A pill: no second straight part.
    try std.testing.expectEqual(@as(f32, 80), q.a);
    try std.testing.expectEqual(@as(f32, 0), q.b);
    // The middle of the first part cuts at x = 40 of the quarter.
    const c = q.cut(40);
    try std.testing.expectEqual(@as(f32, 40), c.box[2]);
    // The end of the quarter is the middle of the right side.
    const end = q.cut(q.len());
    const p = place(r, 0, end.head);
    try std.testing.expectApproxEqAbs(@as(f32, 199), p[0], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 20), p[1], 0.01);
}

test "the quarters go clockwise from the middle of the top side" {
    const r: Rect = .{ .x = 0, .y = 0, .w = 100, .h = 60 };
    try std.testing.expectEqual([2]f32{ 50, 0 }, place(r, 0, .{ 0, 0 }));
    try std.testing.expectEqual([2]f32{ 100, 30 }, place(r, 1, .{ 0, 0 }));
    try std.testing.expectEqual([2]f32{ 50, 60 }, place(r, 2, .{ 0, 0 }));
    try std.testing.expectEqual([2]f32{ 0, 30 }, place(r, 3, .{ 0, 0 }));
}
