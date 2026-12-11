// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The liquid bridge between an island and the Dock (island mode). When the
//! end of a panel comes near the Dock body, the two bodies flow together like
//! two drops of water. The shape is the smooth minimum of the two rounded
//! boxes (signed distance fields, k = merge_k). A gap wider than merge_k shows
//! no bridge.
//! The Dock is on its own surface, so the bar surface draws only the part of
//! the merged shape that neither body covers. It draws this part as columns,
//! one device pixel wide: plain boxes, no path, so nothing goes into the path
//! atlas and the two bodies are never drawn over each other.
const std = @import("std");
const zui = @import("zui");
const ui_mod = @import("../ui/ui.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// The reach of the smooth minimum: two bodies nearer than this flow together.
pub const merge_k: f32 = 24;

/// The signed distance from (x, y) to the rounded box r (radius rad).
fn roundBox(r: Rect, rad: f32, x: f32, y: f32) f32 {
    const qx = @abs(x - (r.x + r.w / 2)) - r.w / 2 + rad;
    const qy = @abs(y - (r.y + r.h / 2)) - r.h / 2 + rad;
    const out = @sqrt(@max(qx, 0) * @max(qx, 0) + @max(qy, 0) * @max(qy, 0));
    return out + @min(@max(qx, qy), 0) - rad;
}

/// The polynomial smooth minimum.
pub fn smin(a: f32, b: f32, k: f32) f32 {
    if (k <= 0) return @min(a, b);
    const h = @max(k - @abs(a - b), 0) / k;
    return @min(a, b) - h * h * k * 0.25;
}

/// The top of the area where f(y) <= 0 in the column at x, between the top
/// y0 (outside) and the middle y1. Null: the column is outside at y1.
fn top(comptime f: anytype, ctx: anytype, x: f32, y0: f32, y1: f32) ?f32 {
    if (f(ctx, x, y1) > 0) return null;
    var lo = y0;
    var hi = y1;
    for (0..16) |_| {
        const mid = (lo + hi) / 2;
        if (f(ctx, x, mid) > 0) lo = mid else hi = mid;
    }
    return hi;
}

/// Two bodies side by side. `ext`: each body reaches this far past the seam
/// (the middle of the gap) and is cut there, so its round end gets flat.
/// `k`: the reach of the smooth minimum.
const Pair = struct { a: Rect, b: Rect, rad: f32, ext: f32 = 0, k: f32 = merge_k };

/// The reach of the smooth minimum for flat ends that reach ext of rad past
/// the seam: merge_k for round ends, 0 for fully flat ends. Two flat ends
/// that touch are one body, and a smooth minimum puts a bulge at the seam.
fn reach(rad: f32, ext: f32) f32 {
    if (rad <= 0) return merge_k;
    return merge_k * std.math.clamp(1 - ext / rad, 0, 1);
}

fn seam(p: Pair) f32 {
    return (p.a.x + p.a.w + p.b.x) / 2;
}

/// The left body: longer by ext to the right, cut at the seam.
fn left(p: Pair, x: f32, y: f32) f32 {
    const r: Rect = .{ .x = p.a.x, .y = p.a.y, .w = p.a.w + p.ext, .h = p.a.h };
    return if (p.ext > 0) @max(roundBox(r, p.rad, x, y), x - seam(p)) else roundBox(r, p.rad, x, y);
}

/// The right body: longer by ext to the left, cut at the seam.
fn right(p: Pair, x: f32, y: f32) f32 {
    const r: Rect = .{ .x = p.b.x - p.ext, .y = p.b.y, .w = p.b.w + p.ext, .h = p.b.h };
    return if (p.ext > 0) @max(roundBox(r, p.rad, x, y), seam(p) - x) else roundBox(r, p.rad, x, y);
}

fn merged(p: Pair, x: f32, y: f32) f32 {
    return smin(left(p, x, y), right(p, x, y), p.k);
}

fn bodies(p: Pair, x: f32, y: f32) f32 {
    return @min(left(p, x, y), right(p, x, y));
}

/// The strength of the bridge for the gap between a and b: 0 (none) to 1.
pub fn strength(a: Rect, b: Rect) f32 {
    const gap = if (a.x < b.x) b.x - (a.x + a.w) else a.x - (b.x + b.w);
    return std.math.clamp(1 - gap / merge_k, 0, 1);
}

/// Draw the bridge between the bodies a and b (same height, side by side,
/// corner radius rad) in the color fill. `ext`: see Pair. `scale`: device
/// pixels per unit.
pub fn draw(ui: *Ui, a_in: Rect, b_in: Rect, rad: f32, ext: f32, fill: zui.Color, scale: f32) void {
    if (strength(a_in, b_in) <= 0) return;
    const k = reach(rad, ext);
    if (k < 0.5) return;
    const l = if (a_in.x < b_in.x) a_in else b_in;
    const r = if (a_in.x < b_in.x) b_in else a_in;
    const p: Pair = .{ .a = l, .b = r, .rad = rad, .ext = ext, .k = k };
    const cy = l.y + l.h / 2;
    const y0 = @min(l.y, r.y) - merge_k;
    const step = 1 / @max(scale, 1);
    var x = l.x + l.w - rad;
    const x_end = r.x + rad;
    while (x < x_end) : (x += step) {
        const cx = x + step / 2;
        const mt = top(merged, p, cx, y0, cy) orelse continue;
        const bt = top(bodies, p, cx, y0, cy);
        // The part above the bodies, and the same part below them.
        const end = if (bt) |t| t + 0.5 * step else cy + (cy - mt);
        if (end - mt <= 0.05) continue;
        ui.box(0, .{ .x = x, .y = mt, .w = step, .h = end - mt }, 0, fill);
        if (bt) |t| {
            const h = end - mt;
            ui.box(0, .{ .x = x, .y = cy + (cy - t) - 0.5 * step, .w = step, .h = h }, 0, fill);
        }
    }
}

test "far bodies have no bridge, near bodies flow together" {
    const a: Rect = .{ .x = 0, .y = 0, .w = 100, .h = 40 };
    try std.testing.expectEqual(@as(f32, 0), strength(a, .{ .x = 200, .y = 0, .w = 100, .h = 40 }));
    try std.testing.expect(strength(a, .{ .x = 110, .y = 0, .w = 100, .h = 40 }) > 0.5);
    const p: Pair = .{ .a = a, .b = .{ .x = 110, .y = 0, .w = 100, .h = 40 }, .rad = 20 };
    // The middle of the gap is inside the merged shape but outside both bodies.
    try std.testing.expect(merged(p, 105, 20) < 0);
    try std.testing.expect(bodies(p, 105, 20) > 0);
    // Two touching bodies that reach past the seam are one body: the seam line
    // is inside at the middle and near the top.
    const b: Rect = .{ .x = 100, .y = 0, .w = 100, .h = 40 };
    const t: Pair = .{ .a = a, .b = b, .rad = 20, .ext = 20 };
    try std.testing.expect(bodies(t, 99.5, 20) < 0);
    try std.testing.expect(bodies(t, 99.5, 2) < 0);
    try std.testing.expect(bodies(t, 100.5, 2) < 0);
    // The smooth minimum is never above the plain minimum.
    try std.testing.expect(smin(3, 5, merge_k) <= 3);
    // Fully flat ends get no bulge: the reach is 0 and the shape is the bodies.
    try std.testing.expectEqual(@as(f32, 0), reach(20, 20));
    try std.testing.expectEqual(merge_k, reach(20, 0));
    const f: Pair = .{ .a = a, .b = b, .rad = 20, .ext = 20, .k = reach(20, 20) };
    try std.testing.expect(merged(f, 100, -1) > 0);
}
