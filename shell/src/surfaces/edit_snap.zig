// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Alignment geometry of the desktop Edit Mode (surfaces/editmode.zig).
//!   - `snap`: magnetic snap of one moving rectangle.
//!   - `autoAlign`: one-step tidy of a list of rectangles.
//! All values are logical pixels, local to one output. The file keeps no
//! state and draws nothing.
//!
//! The two functions use the same targets on each axis:
//!   - the low edge and the high edge of the work area,
//!   - the center of the output (for the center of the rectangle),
//!   - the low edge, the high edge and the center of each other rectangle,
//!   - the position next to each other rectangle. A neighbour (a rectangle
//!     that overlaps on the other axis) keeps the gap of the frame.
const std = @import("std");
const Rect = @import("../ui/ui.zig").Rect;

/// Largest distance of a magnetic snap.
pub const snap_dist: f32 = 8;
/// Largest distance that `autoAlign` moves a rectangle to a target.
pub const align_dist: f32 = 2 * snap_dist;
/// Grid step of `autoAlign`. The grid starts at the low edge of the work area.
pub const grid: f32 = 8;
/// Largest number of rectangles that `autoAlign` moves.
pub const max_rects = 32;
/// `autoAlign` repeats its pass until no rectangle moves, at most this often.
const max_passes = 4;

/// The part of a rectangle that moves on one axis.
pub const Part = enum {
    /// The two edges move together. The length does not change.
    all,
    /// Only the low edge (left or top) moves.
    lo,
    /// Only the high edge (right or bottom) moves.
    hi,
};

/// The moving parts of a rectangle. The default is a move of the full rectangle.
pub const Grab = struct {
    x: Part = .all,
    y: Part = .all,
};

/// The fixed geometry of one output.
pub const Frame = struct {
    out_w: f32,
    out_h: f32,
    /// The work area. A rectangle stays inside it.
    area: Rect,
    /// The gap between two neighbours.
    gap: f32 = 0,
};

/// The size limits of a resize.
pub const Limits = struct {
    min_w: f32 = 1,
    min_h: f32 = 1,
    max_w: f32 = std.math.inf(f32),
    max_h: f32 = std.math.inf(f32),
};

/// The guide lines of one axis. The low edge, the center and the high edge
/// of the moving rectangle give at most one line each.
pub const Guides = struct {
    pos: [3]f32 = @splat(0),
    n: u8 = 0,

    pub fn slice(g: *const Guides) []const f32 {
        return g.pos[0..g.n];
    }

    fn add(g: *Guides, v: f32) void {
        for (g.slice()) |p| if (@abs(p - v) < 0.5) return;
        if (g.n == g.pos.len) return;
        g.pos[g.n] = v;
        g.n += 1;
    }
};

/// The result of `snap`.
pub const Snap = struct {
    rect: Rect,
    /// X positions of the vertical guide lines.
    gx: Guides = .{},
    /// Y positions of the horizontal guide lines.
    gy: Guides = .{},
};

/// A rectangle on one axis.
const Span = struct {
    lo: f32,
    len: f32,

    fn hi(s: Span) f32 {
        return s.lo + s.len;
    }

    fn mid(s: Span) f32 {
        return s.lo + s.len * 0.5;
    }

    fn overlaps(a: Span, b: Span) bool {
        return a.lo < b.hi() and b.lo < a.hi();
    }
};

fn spanOf(r: Rect, horizontal: bool) Span {
    return if (horizontal) .{ .lo = r.x, .len = r.w } else .{ .lo = r.y, .len = r.h };
}

/// `v` in the range `lo..hi`. The low limit wins when the range is empty.
fn limit(v: f32, lo: f32, hi: f32) f32 {
    return @max(lo, @min(v, hi));
}

/// The data of one axis for a snap or an alignment.
const Axis = struct {
    horizontal: bool,
    part: Part = .all,
    /// The moving rectangle on this axis.
    span: Span,
    /// The moving rectangle on the other axis.
    cross: Span,
    area: Span,
    /// The center of the output.
    center: f32,
    gap: f32,
    min_len: f32 = 1,
    max_len: f32 = std.math.inf(f32),

    fn init(r: Rect, fr: Frame, horizontal: bool) Axis {
        return .{
            .horizontal = horizontal,
            .span = spanOf(r, horizontal),
            .cross = spanOf(r, !horizontal),
            .area = spanOf(fr.area, horizontal),
            .center = (if (horizontal) fr.out_w else fr.out_h) * 0.5,
            .gap = fr.gap,
        };
    }

    /// The moving line: the high edge for `.hi`, else the low edge.
    fn line(a: *const Axis) f32 {
        return if (a.part == .hi) a.span.hi() else a.span.lo;
    }

    fn setLine(a: *Axis, v: f32) void {
        switch (a.part) {
            .all => a.span.lo = v,
            .lo => {
                const fixed = a.span.hi();
                a.span = .{ .lo = v, .len = fixed - v };
            },
            .hi => a.span.len = v - a.span.lo,
        }
    }

    /// The lowest and the highest permitted position of the moving line.
    /// The limits are the work area and, for a resize, the size limits.
    fn travel(a: *const Axis) [2]f32 {
        const lo = a.span.lo;
        const hi = a.span.hi();
        return switch (a.part) {
            .all => .{ a.area.lo, a.area.hi() - a.span.len },
            .lo => .{ @max(a.area.lo, hi - a.max_len), hi - a.min_len },
            .hi => .{ lo + a.min_len, @min(a.area.hi(), lo + a.max_len) },
        };
    }

    /// Puts the moving line inside its permitted range.
    fn confine(a: *Axis) void {
        const tr = a.travel();
        a.setLine(limit(a.line(), tr[0], tr[1]));
    }
};

/// One pass over the targets of an axis. The first pass finds the smallest
/// shift of the moving part. The second pass runs after the shift: it
/// collects a guide line for each target that the rectangle is on.
const Pass = struct {
    part: Part,
    lo: f32,
    mid: f32,
    hi: f32,
    /// Largest distance of a target.
    dist: f32,
    /// The permitted shift.
    min_d: f32,
    max_d: f32,
    best: ?f32 = null,
    guides: ?*Guides = null,

    fn init(a: *const Axis, dist: f32) Pass {
        const tr = a.travel();
        const at = a.line();
        return .{
            .part = a.part,
            .lo = a.span.lo,
            .mid = a.span.mid(),
            .hi = a.span.hi(),
            .dist = dist,
            .min_d = tr[0] - at,
            .max_d = tr[1] - at,
        };
    }

    /// `target` is a position for the line of the rectangle that is at `from`.
    /// The first of two targets at the same distance wins.
    fn offer(p: *Pass, from: f32, target: f32) void {
        const d = target - from;
        if (p.guides) |g| {
            if (@abs(d) < 0.01) g.add(target);
            return;
        }
        if (@abs(d) > p.dist or d < p.min_d - 0.001 or d > p.max_d + 0.001) return;
        if (p.best) |b| if (@abs(d) >= @abs(b)) return;
        p.best = d;
    }

    fn low(p: *Pass, target: f32) void {
        if (p.part != .hi) p.offer(p.lo, target);
    }

    fn high(p: *Pass, target: f32) void {
        if (p.part != .lo) p.offer(p.hi, target);
    }

    fn center(p: *Pass, target: f32) void {
        if (p.part == .all) p.offer(p.mid, target);
    }

    /// The targets that the frame gives.
    fn frame(p: *Pass, a: *const Axis) void {
        p.low(a.area.lo);
        p.high(a.area.hi());
        p.center(a.center);
    }

    /// The targets that the rectangle `o` gives.
    fn rect(p: *Pass, a: *const Axis, o: Rect) void {
        const s = spanOf(o, a.horizontal);
        const g = if (a.cross.overlaps(spanOf(o, !a.horizontal))) a.gap else 0;
        p.low(s.lo);
        p.high(s.hi());
        p.center(s.mid());
        p.low(s.hi() + g);
        p.high(s.lo - g);
    }
};

/// Moves `a.span` to the nearest target. Adds the guide lines of the result.
fn snapAxis(a: *Axis, others: []const Rect, guides: *Guides) void {
    var p = Pass.init(a, snap_dist);
    p.frame(a);
    for (others) |o| p.rect(a, o);
    const d = p.best orelse return;
    a.setLine(a.line() + d);
    p = Pass.init(a, 0);
    p.guides = guides;
    p.frame(a);
    for (others) |o| p.rect(a, o);
}

/// Magnetic snap of the rectangle `r` that the user moves or resizes.
/// `others` are the rectangles that do not move.
/// 1. The moving part goes inside the work area. A resize also keeps `lim`.
/// 2. On each axis the moving part goes to the nearest target that is at
///    most `snap_dist` away. A target that puts the rectangle outside the work
///    area or outside `lim` does not count.
/// 3. The result has a guide line for each target that the moving part is on.
/// A resize moves only the edges that `grab` names.
pub fn snap(r: Rect, grab: Grab, others: []const Rect, fr: Frame, lim: Limits) Snap {
    var ax = Axis.init(r, fr, true);
    ax.part = grab.x;
    ax.min_len = lim.min_w;
    ax.max_len = lim.max_w;
    var ay = Axis.init(r, fr, false);
    ay.part = grab.y;
    ay.min_len = lim.min_h;
    ay.max_len = lim.max_h;
    ax.confine();
    ay.confine();
    ax.cross = ay.span;
    ay.cross = ax.span;
    var res: Snap = .{ .rect = r };
    snapAxis(&ax, others, &res.gx);
    snapAxis(&ay, others, &res.gy);
    res.rect = .{ .x = ax.span.lo, .y = ay.span.lo, .w = ax.span.len, .h = ay.span.len };
    return res;
}

/// One alignment pass on one axis. Returns true when a rectangle moved.
fn alignAxis(rects: []Rect, fixed: []const Rect, fr: Frame, horizontal: bool) bool {
    // The order of the low edges. The insertion sort keeps the list order
    // of equal edges. The list is short.
    var order: [max_rects]u8 = undefined;
    for (rects, 0..) |r, i| {
        const lo = spanOf(r, horizontal).lo;
        var j = i;
        while (j > 0 and spanOf(rects[order[j - 1]], horizontal).lo > lo) : (j -= 1) {
            order[j] = order[j - 1];
        }
        order[j] = @intCast(i);
    }
    var moved = false;
    for (order[0..rects.len], 0..) |ri, k| {
        const a = Axis.init(rects[ri], fr, horizontal);
        var p = Pass.init(&a, align_dist);
        p.frame(&a);
        for (fixed) |o| p.rect(&a, o);
        for (order[0..k]) |oi| p.rect(&a, rects[oi]);
        const lo = a.span.lo;
        const on_grid = a.area.lo + @round((lo - a.area.lo) / grid) * grid;
        const tr = a.travel();
        const next = @round(limit(if (p.best) |d| lo + d else on_grid, tr[0], tr[1]));
        if (next == lo) continue;
        if (horizontal) rects[ri].x = next else rects[ri].y = next;
        moved = true;
    }
    return moved;
}

/// Tidies `rects` in place. Returns true when a rectangle moved.
/// `fixed` rectangles do not move: they only give targets.
/// The sizes do not change. The X axis and the Y axis use the same rule:
/// 1. The rectangles are taken in the order of their low edge (left or top).
///    Rectangles with the same low edge keep the list order.
/// 2. A rectangle moves to the nearest target that is at most `align_dist`
///    away. The targets come from the frame, from `fixed` and from the
///    rectangles that were taken before. So nearly equal edges get one value.
/// 3. A rectangle with no such target moves to the nearest grid position.
/// 4. The rectangle stays inside the work area.
/// The pass runs again until no rectangle moves (at most `max_passes` times).
/// Thus a second call usually changes nothing.
pub fn autoAlign(rects: []Rect, fixed: []const Rect, fr: Frame) bool {
    const list = rects[0..@min(rects.len, max_rects)];
    var moved = false;
    for (0..max_passes) |_| {
        const mx = alignAxis(list, fixed, fr, true);
        const my = alignAxis(list, fixed, fr, false);
        if (!mx and !my) break;
        moved = true;
    }
    return moved;
}

// A 1920x1080 output with a 44 px bar at the top and a 12 px margin.
const test_frame: Frame = .{
    .out_w = 1920,
    .out_h = 1080,
    .area = .{ .x = 12, .y = 56, .w = 1896, .h = 1012 },
    .gap = 12,
};

fn expectRect(x: f32, y: f32, w: f32, h: f32, r: Rect) !void {
    try std.testing.expectEqual(x, r.x);
    try std.testing.expectEqual(y, r.y);
    try std.testing.expectEqual(w, r.w);
    try std.testing.expectEqual(h, r.h);
}

fn expectGuides(want: []const f32, g: Guides) !void {
    try std.testing.expectEqualSlices(f32, want, g.slice());
}

test "snap: no target in range keeps the rectangle and gives no guide" {
    const res = snap(.{ .x = 700, .y = 200, .w = 100, .h = 100 }, .{}, &.{}, test_frame, .{});
    try expectRect(700, 200, 100, 100, res.rect);
    try expectGuides(&.{}, res.gx);
    try expectGuides(&.{}, res.gy);
}

test "snap: center of the output" {
    const res = snap(.{ .x = 815, .y = 494, .w = 300, .h = 100 }, .{}, &.{}, test_frame, .{});
    try expectRect(810, 490, 300, 100, res.rect);
    try expectGuides(&.{960}, res.gx);
    try expectGuides(&.{540}, res.gy);
}

test "snap: edges of the work area" {
    const tl = snap(.{ .x = 17, .y = 60, .w = 300, .h = 100 }, .{}, &.{}, test_frame, .{});
    try expectRect(12, 56, 300, 100, tl.rect);
    try expectGuides(&.{12}, tl.gx);
    try expectGuides(&.{56}, tl.gy);
    const br = snap(.{ .x = 1603, .y = 965, .w = 300, .h = 100 }, .{}, &.{}, test_frame, .{});
    try expectRect(1608, 968, 300, 100, br.rect);
    try expectGuides(&.{1908}, br.gx);
    try expectGuides(&.{1068}, br.gy);
}

test "snap: the rectangle stays inside the work area" {
    const res = snap(.{ .x = -50, .y = 2000, .w = 300, .h = 100 }, .{}, &.{}, test_frame, .{});
    try expectRect(12, 968, 300, 100, res.rect);
    try expectGuides(&.{12}, res.gx);
    try expectGuides(&.{1068}, res.gy);
    // The left edge of the other rectangle is 6 px away, but that position
    // is outside the work area. The margin (2 px away) is the target.
    const others = [_]Rect{.{ .x = 1612, .y = 300, .w = 280, .h = 150 }};
    const far = snap(.{ .x = 1606, .y = 600, .w = 300, .h = 100 }, .{}, &others, test_frame, .{});
    try expectRect(1608, 600, 300, 100, far.rect);
    try expectGuides(&.{1908}, far.gx);
}

test "snap: edges and center of another rectangle" {
    const others = [_]Rect{.{ .x = 400, .y = 300, .w = 200, .h = 150 }};
    const left = snap(.{ .x = 404, .y = 600, .w = 120, .h = 80 }, .{}, &others, test_frame, .{});
    try expectRect(400, 600, 120, 80, left.rect);
    try expectGuides(&.{400}, left.gx);
    try expectGuides(&.{}, left.gy);
    const mid = snap(.{ .x = 443, .y = 600, .w = 120, .h = 80 }, .{}, &others, test_frame, .{});
    try expectRect(440, 600, 120, 80, mid.rect);
    try expectGuides(&.{500}, mid.gx);
    const right = snap(.{ .x = 477, .y = 600, .w = 120, .h = 80 }, .{}, &others, test_frame, .{});
    try expectRect(480, 600, 120, 80, right.rect);
    try expectGuides(&.{600}, right.gx);
    const top = snap(.{ .x = 700, .y = 295, .w = 120, .h = 80 }, .{}, &others, test_frame, .{});
    try expectRect(700, 300, 120, 80, top.rect);
    try expectGuides(&.{300}, top.gy);
    // The same width: the two edges and the center are on a target.
    const same = snap(.{ .x = 403, .y = 600, .w = 200, .h = 80 }, .{}, &others, test_frame, .{});
    try expectRect(400, 600, 200, 80, same.rect);
    try expectGuides(&.{ 400, 600, 500 }, same.gx);
}

test "snap: a neighbour keeps the gap, another rectangle gives its edge" {
    const others = [_]Rect{.{ .x = 400, .y = 300, .w = 200, .h = 150 }};
    // The rectangle overlaps the other on the Y axis: it is a neighbour.
    const near = snap(.{ .x = 607, .y = 320, .w = 120, .h = 80 }, .{}, &others, test_frame, .{});
    try expectRect(612, 320, 120, 80, near.rect);
    try expectGuides(&.{612}, near.gx);
    const before = snap(.{ .x = 265, .y = 320, .w = 120, .h = 80 }, .{}, &others, test_frame, .{});
    try expectRect(268, 320, 120, 80, before.rect);
    try expectGuides(&.{388}, before.gx);
    // No overlap on the Y axis: the left edge goes to the right edge.
    const far = snap(.{ .x = 607, .y = 600, .w = 120, .h = 80 }, .{}, &others, test_frame, .{});
    try expectRect(600, 600, 120, 80, far.rect);
    try expectGuides(&.{600}, far.gx);
}

test "snap: a resize moves only the grabbed edges" {
    const others = [_]Rect{.{ .x = 400, .y = 300, .w = 200, .h = 150 }};
    // The left edge is 3 px from the margin. It does not move.
    const se: Grab = .{ .x = .hi, .y = .hi };
    const a = snap(.{ .x = 15, .y = 500, .w = 381, .h = 100 }, se, &others, test_frame, .{});
    try expectRect(15, 500, 385, 100, a.rect);
    try expectGuides(&.{400}, a.gx);
    try expectGuides(&.{}, a.gy);
    const nw: Grab = .{ .x = .lo, .y = .lo };
    // The top edge goes to the gap below the other rectangle (450 + 12).
    const b = snap(.{ .x = 404, .y = 458, .w = 150, .h = 142 }, nw, &others, test_frame, .{});
    try expectRect(400, 462, 154, 138, b.rect);
    try expectGuides(&.{400}, b.gx);
    try expectGuides(&.{462}, b.gy);
}

test "snap: a resize keeps the size limits and the work area" {
    const others = [_]Rect{.{ .x = 198, .y = 300, .w = 200, .h = 150 }};
    const se: Grab = .{ .x = .hi, .y = .hi };
    const lim: Limits = .{ .min_w = 100, .min_h = 90 };
    // The target at 198 gives a width of 98: it does not count.
    const a = snap(.{ .x = 100, .y = 500, .w = 104, .h = 100 }, se, &others, test_frame, lim);
    try expectRect(100, 500, 104, 100, a.rect);
    try expectGuides(&.{}, a.gx);
    // A size below the limit goes to the limit.
    const b = snap(.{ .x = 100, .y = 500, .w = 40, .h = 20 }, se, &.{}, test_frame, lim);
    try expectRect(100, 500, 100, 90, b.rect);
    // The moving edge stops at the work area. The fixed edge stays.
    const c = snap(.{ .x = 1500, .y = 900, .w = 600, .h = 400 }, se, &.{}, test_frame, lim);
    try expectRect(1500, 900, 408, 168, c.rect);
    const nw: Grab = .{ .x = .lo, .y = .lo };
    const d = snap(.{ .x = -40, .y = -40, .w = 340, .h = 240 }, nw, &.{}, test_frame, lim);
    try expectRect(12, 56, 288, 144, d.rect);
}

test "autoAlign: nearly equal edges get one value, other positions go to the grid" {
    var rects = [_]Rect{
        .{ .x = 100, .y = 100, .w = 300, .h = 140 },
        .{ .x = 105, .y = 300, .w = 300, .h = 140 },
        .{ .x = 92, .y = 520, .w = 200, .h = 100 },
    };
    try std.testing.expect(autoAlign(&rects, &.{}, test_frame));
    try expectRect(92, 104, 300, 140, rects[0]);
    try expectRect(92, 304, 300, 140, rects[1]);
    try expectRect(92, 520, 200, 100, rects[2]);
    // The result is stable.
    try std.testing.expect(!autoAlign(&rects, &.{}, test_frame));
}

test "autoAlign: margin, neighbour gap, fixed rectangle and work area" {
    const fixed = [_]Rect{.{ .x = 1000, .y = 500, .w = 260, .h = 132 }};
    var rects = [_]Rect{
        // Near the top left margin.
        .{ .x = 20, .y = 60, .w = 300, .h = 140 },
        // A neighbour of the first rectangle, 10 px away.
        .{ .x = 330, .y = 64, .w = 200, .h = 140 },
        // Its left edge is 7 px from the left edge of the fixed rectangle.
        .{ .x = 1007, .y = 700, .w = 260, .h = 100 },
        // Outside the work area.
        .{ .x = 1700, .y = 1000, .w = 300, .h = 140 },
    };
    try std.testing.expect(autoAlign(&rects, &fixed, test_frame));
    try expectRect(12, 56, 300, 140, rects[0]);
    try expectRect(324, 56, 200, 140, rects[1]);
    try expectRect(1000, 704, 260, 100, rects[2]);
    try expectRect(1608, 928, 300, 140, rects[3]);
    try std.testing.expect(!autoAlign(&rects, &fixed, test_frame));
}

test "autoAlign: an empty list and a tidy list do not change" {
    var none: [0]Rect = .{};
    try std.testing.expect(!autoAlign(&none, &.{}, test_frame));
    var rects = [_]Rect{
        .{ .x = 12, .y = 56, .w = 300, .h = 140 },
        .{ .x = 12, .y = 208, .w = 300, .h = 140 },
    };
    try std.testing.expect(!autoAlign(&rects, &.{}, test_frame));
    try expectRect(12, 56, 300, 140, rects[0]);
    try expectRect(12, 208, 300, 140, rects[1]);
}
