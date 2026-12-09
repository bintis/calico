// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Outlines of the bar body and of the bar islands ([bar] style in shell.toml).
//! rect, rounded and pill draw a rounded box. The other styles draw a polygon (a zui path).
//! Text and icons stay upright. inset() gives the room that slanted or pointed ends take,
//! so the content stays inside the shape.
const std = @import("std");
const zui = @import("zui");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const ui_mod = @import("../ui/ui.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
pub const Style = config.BarStyle;

pub const Side = enum { left, right };

/// True when the style draws a polygon path (not a rounded box).
pub fn isPolygon(style: Style) bool {
    return profile(style) != null;
}

/// Corner radius of a box style for a shape of height h. Polygon styles give 0.
pub fn radius(style: Style, h: f32) f32 {
    return switch (style) {
        .rounded => @min(10, h * 0.34),
        .pill => h * 0.5,
        else => 0,
    };
}

/// Most points of one end and of an outline. Sizes of the clip buffers.
pub const max_profile = 8;
pub const max_poly = 2 * max_profile;
const clip_cap = 2 * max_poly;
const path_cap = clip_cap + 1;
const edge_cap = 2 * clip_cap;
/// Largest depth of an end, in units of the shape height.
pub const max_depth: f32 = 0.6;

pub const End = config.ShapeEnd;

/// The left end of a polygon style. A point is (x, y) in units of the shape
/// height: x from the left side of the bounding box, y from the top edge.
/// The points go from the top edge (y = 0) to the bottom edge (y = 1).
/// `end` gives the right end: a mirror image, a half turn, or the same
/// line moved to the right (a notch on the left gives a point on the right).
pub const Profile = struct {
    pts: [max_profile][2]f32 = @splat(.{ 0, 0 }),
    n: u8 = 0,
    end: End = .mirror,

    pub fn of(end: End, pts: []const [2]f32) Profile {
        var p: Profile = .{ .end = end };
        for (pts[0..@min(pts.len, max_profile)]) |pt| {
            p.pts[p.n] = pt;
            p.n += 1;
        }
        return p;
    }

    pub fn slice(p: *const Profile) []const [2]f32 {
        return p.pts[0..p.n];
    }

    /// The largest x: the depth of the end.
    pub fn depth(p: *const Profile) f32 {
        var d: f32 = 0;
        for (p.slice()) |pt| d = @max(d, pt[0]);
        return d;
    }

    /// x of the line at the height y (0 ... 1).
    pub fn at(p: *const Profile, y: f32) f32 {
        const s = p.slice();
        if (s.len == 0) return 0;
        if (y <= s[0][1]) return s[0][0];
        for (s[0 .. s.len - 1], s[1..]) |a, b| {
            if (y > b[1]) continue;
            const span = b[1] - a[1];
            if (span <= 0) return b[0];
            return a[0] + (b[0] - a[0]) * (y - a[1]) / span;
        }
        return s[s.len - 1][0];
    }
};

// The edges of the slanted end lean 14 degrees from the vertical (tan = 0.249).
const lean = Profile.of(.rotate, &.{ .{ 0.25, 0 }, .{ 0, 1 } });
const diamond = Profile.of(.mirror, &.{ .{ 0.36, 0 }, .{ 0, 0.5 }, .{ 0.36, 1 } });
// An arrow: the left end has a notch, the right end has a point.
const arrow = Profile.of(.shift, &.{ .{ 0, 0 }, .{ 0.36, 0.5 }, .{ 0, 1 } });
// Cuts at the top-left and the bottom-right corners.
const chamfer = Profile.of(.rotate, &.{ .{ 0.3, 0 }, .{ 0, 0.3 }, .{ 0, 1 } });

/// The profile of the custom style ([bar] custom_shape and custom_end).
pub var custom: Profile = lean;
var custom_src: config.FixedText(96) = .{};
var custom_set = false;

/// Makes the custom style follow the configuration. A text that is not a
/// profile gives the slanted end.
pub fn useCustom(text: []const u8, end: End) void {
    if (custom_set and custom.end == end and std.mem.eql(u8, custom_src.slice(), text)) return;
    custom_src.set(text);
    custom_set = true;
    custom = parseProfile(text) orelse lean;
    custom.end = end;
}

/// Reads "x,y x,y ..." (2 to 8 points, see Profile). The first point gets
/// y = 0 and the last point gets y = 1. Null when the text is not a profile.
pub fn parseProfile(text: []const u8) ?Profile {
    var p: Profile = .{};
    var it = std.mem.tokenizeAny(u8, text, " ;\t");
    while (it.next()) |tok| {
        if (p.n == max_profile) return null;
        const comma = std.mem.indexOfScalar(u8, tok, ',') orelse return null;
        const x = std.fmt.parseFloat(f32, tok[0..comma]) catch return null;
        const y = std.fmt.parseFloat(f32, tok[comma + 1 ..]) catch return null;
        if (!(x >= 0 and x <= max_depth and y >= 0 and y <= 1)) return null;
        if (p.n > 0 and y <= p.pts[p.n - 1][1]) return null;
        p.pts[p.n] = .{ x, y };
        p.n += 1;
    }
    if (p.n < 2) return null;
    p.pts[0][1] = 0;
    p.pts[p.n - 1][1] = 1;
    return p;
}

/// Writes the points of p as "x,y x,y ...".
pub fn formatProfile(buf: []u8, p: *const Profile) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (p.slice(), 0..) |pt, i| {
        w.print("{s}{d:.2},{d:.2}", .{ if (i > 0) " " else "", pt[0], pt[1] }) catch break;
    }
    return w.buffered();
}

/// The end line of a polygon style. Null for the box styles.
pub fn profile(style: Style) ?*const Profile {
    return switch (style) {
        .rect, .rounded, .pill => null,
        .parallelogram => &lean,
        .diamond => &diamond,
        .chevron => &arrow,
        .notch => &chamfer,
        .custom => &custom,
    };
}

/// Horizontal size of a slanted end, a point or a corner cut, for a shape of height h.
pub fn endDepth(style: Style, h: f32) f32 {
    const p = profile(style) orelse return 0;
    return p.depth() * h;
}

/// Distance from the side of the bounding box to the shape edge at height y.
/// y is measured from the top of the shape (0 ..= h).
pub fn edgeX(style: Style, side: Side, h: f32, y: f32) f32 {
    const p = profile(style) orelse return 0;
    if (h <= 0) return 0;
    const t = std.math.clamp(y / h, 0, 1);
    return h * switch (side) {
        .left => p.at(t),
        .right => switch (p.end) {
            .mirror => p.at(t),
            .rotate => p.at(1 - t),
            .shift => p.depth() - p.at(t),
        },
    };
}

fn sideMax(style: Style, h: f32, y: f32) f32 {
    return @max(edgeX(style, .left, h, y), edgeX(style, .right, h, y));
}

/// The horizontal inset that keeps content of the rows m ..= h - m inside the shape.
/// One value for the two sides, so centered content stays centered.
pub fn inset(style: Style, h: f32, m: f32) f32 {
    const p = profile(style) orelse return 0;
    const lo = std.math.clamp(m, 0, h * 0.5);
    const hi = h - lo;
    var best = @max(sideMax(style, h, lo), sideMax(style, h, hi));
    // An end is widest at a point of its line.
    for (p.slice()) |pt| {
        for ([_]f32{ pt[1] * h, (1 - pt[1]) * h }) |y| {
            if (y > lo and y < hi) best = @max(best, sideMax(style, h, y));
        }
    }
    // The margin keeps a whole number whole in spite of the f32 rounding.
    return @max(0, @ceil(best - 0.01));
}

/// The corner points of a polygon style in r, clockwise from the top-left.
/// Box styles give an empty slice.
pub fn corners(pts: *[max_poly][2]f32, style: Style, r: Rect) [][2]f32 {
    const p = profile(style) orelse return pts[0..0];
    const s = p.slice();
    if (s.len < 2 or r.w <= 0 or r.h <= 0) return pts[0..0];
    const d = p.depth();
    // An end is never deeper than half the width.
    const k: f32 = if (d * r.h > r.w * 0.5) r.w * 0.5 / d else r.h;
    const x1 = r.x + r.w;
    var n: usize = 0;
    pts[n] = .{ r.x + s[0][0] * k, r.y };
    n += 1;
    // The right end, from the top to the bottom.
    for (0..s.len) |j| {
        const i = if (p.end == .rotate) s.len - 1 - j else j;
        const x = if (p.end == .shift) d - s[i][0] else s[i][0];
        const y = if (p.end == .rotate) 1 - s[i][1] else s[i][1];
        pts[n] = .{ x1 - x * k, r.y + y * r.h };
        n += 1;
    }
    // The left end, from the bottom to the top.
    var i = s.len - 1;
    while (i > 0) : (i -= 1) {
        pts[n] = .{ r.x + s[i][0] * k, r.y + s[i][1] * r.h };
        n += 1;
    }
    return pts[0..n];
}

/// The polygon of a polygon style in r as path commands. Box styles give an empty slice.
pub fn outline(buf: *[path_cap]zui.Command, style: Style, r: Rect) []const zui.Command {
    var pts: [max_poly][2]f32 = undefined;
    return polygon(buf, corners(&pts, style, r));
}

fn polygon(buf: []zui.Command, pts: []const [2]f32) []const zui.Command {
    if (pts.len < 3 or pts.len + 1 > buf.len) return buf[0..0];
    buf[0] = .{ .move = pts[0] };
    for (pts[1..], 1..) |p, i| buf[i] = .{ .line = p };
    buf[pts.len] = .close;
    return buf[0 .. pts.len + 1];
}

/// The widest band (logical px) that one path can cover at an output scale.
/// zui draws a path into one atlas page of zui.glyph_side device pixels,
/// so a wider path is not drawn. A band edge is on a multiple of 4 logical px,
/// which is a full device pixel at the scales 1, 1.25, 1.5, 1.75 and 2.
pub fn bandWidth(scale: f32) f32 {
    const side: f32 = @floatFromInt(zui.glyph_side);
    const w = (side - 32) / @max(scale, 1);
    return @max(64, @floor(w / 4) * 4);
}

/// Keeps the part of the closed polygon pts on one side of the vertical line x
/// (the right side when keep_right is true). Sutherland-Hodgman clip with one plane.
fn clipHalf(out: [][2]f32, pts: []const [2]f32, x: f32, keep_right: bool) []const [2]f32 {
    var n: usize = 0;
    for (pts, 0..) |p, i| {
        const q = pts[(i + 1) % pts.len];
        const p_in = if (keep_right) p[0] >= x else p[0] <= x;
        const q_in = if (keep_right) q[0] >= x else q[0] <= x;
        if (p_in and n < out.len) {
            out[n] = p;
            n += 1;
        }
        if (p_in != q_in and n < out.len) {
            const t = (x - p[0]) / (q[0] - p[0]);
            out[n] = .{ x, p[1] + (q[1] - p[1]) * t };
            n += 1;
        }
    }
    return out[0..n];
}

/// The part of the closed polygon pts between the vertical lines x0 and x1.
pub fn clipBand(out: *[clip_cap][2]f32, pts: []const [2]f32, x0: f32, x1: f32) []const [2]f32 {
    var mid: [clip_cap][2]f32 = undefined;
    return clipHalf(out, clipHalf(&mid, pts, x0, true), x1, false);
}

/// The parts of the edges of the closed polygon pts between x0 and x1,
/// as move/line pairs. The cut lines of the band are not edges.
fn bandEdges(
    out: *[edge_cap]zui.Command,
    pts: []const [2]f32,
    x0: f32,
    x1: f32,
) []const zui.Command {
    var n: usize = 0;
    for (pts, 0..) |p, i| {
        const q = pts[(i + 1) % pts.len];
        const lo = @max(x0, @min(p[0], q[0]));
        const hi = @min(x1, @max(p[0], q[0]));
        if (hi < lo or n + 2 > out.len) continue;
        if (p[0] == q[0]) {
            // A vertical edge on a cut line belongs to the band on its right.
            if (p[0] < x0 or p[0] >= x1) continue;
            out[n] = .{ .move = p };
            out[n + 1] = .{ .line = q };
        } else {
            const ya = p[1] + (q[1] - p[1]) * (lo - p[0]) / (q[0] - p[0]);
            const yb = p[1] + (q[1] - p[1]) * (hi - p[0]) / (q[0] - p[0]);
            if (hi == lo) continue;
            out[n] = .{ .move = .{ lo, ya } };
            out[n + 1] = .{ .line = .{ hi, yb } };
        }
        n += 2;
    }
    return out[0..n];
}

/// The top edge of a polygon style in r (the segment that gets the light rim).
fn topEdge(style: Style, r: Rect) [2][2]f32 {
    var buf: [max_poly][2]f32 = undefined;
    const pts = corners(&buf, style, r);
    const y = r.y + 0.5;
    if (pts.len < 2) return .{ .{ r.x, y }, .{ r.x + r.w, y } };
    return .{ .{ pts[0][0], y }, .{ pts[1][0], y } };
}

/// A glass shape: a fill with a soft top sheen, a 1 px rim and a light top edge.
pub fn draw(ui: *Ui, r: Rect, style: Style, fill: zui.Color) void {
    if (!isPolygon(style)) {
        const rad = radius(style, r.h);
        if (theme.is_liquid) {
            ui.drawLiquidChrome(r, rad, fill, .l1, false);
            return;
        }
        ui.blur(hitRect(style, r), rad);
        // The ring is the edge: a box edge under it drew a doubled corner.
        ui.box(0, r, rad, fill);
        if (theme.rim_k > 0.004) ui.ring(r, rad, 1, &.{
            .{ .color = theme.rim_top, .position = 0 },
            .{ .color = theme.rim_bottom, .position = 1 },
        });
        return;
    }
    ui.blur(hitRect(style, r), radius(style, r.h));
    // A flat fill: the same color as the Rounded and Pill islands (boxEdge
    // has no sheen, so a gradient here made the polygon styles lighter).
    bands(ui, r, style, .{ .color = fill }, true);
    if (theme.is_liquid) {
        const stops = [_]zui.Stop{
            .{ .color = theme.sheen, .position = 0 },
            .{ .color = theme.rgb(0xFFFFFF, 0), .position = 0.52 },
        };
        bands(ui, r, style, .{ .gradient = .{ .linear = .{
            .angle_degrees = 180, .stops = &stops,
        } } }, false);
    }
    // The top edge is horizontal, so a 1 px box draws it at any width.
    const e = topEdge(style, r);
    ui.box(0, .{ .x = e[0][0], .y = r.y, .w = e[1][0] - e[0][0], .h = 1 }, 0, theme.rim_top);
}

/// A flat shape without rim and sheen, for small previews (the settings app).
pub fn flat(ui: *Ui, r: Rect, style: Style, color: zui.Color) void {
    if (!isPolygon(style)) return ui.box(0, r, radius(style, r.h), color);
    bands(ui, r, style, .{ .color = color }, false);
}

/// Fills (and strokes with the rim when rim is true) a polygon style in r.
/// The middle of the shape is a rectangle, so a box draws it at any width.
/// Only the two ends are paths. Each end is drawn in local coordinates under
/// a translation, so its path does not change when the island moves or gets
/// wider. zui then rasterizes it once and keeps it in the path atlas: a bar
/// that changes often does not fill the atlas with new band paths.
fn bands(ui: *Ui, r: Rect, style: Style, fill: zui.Fill, rim: bool) void {
    const d = endDepth(style, r.h);
    // A seam is on a multiple of 4 logical px: a full device pixel at the
    // scales 1, 1.25, 1.5, 1.75 and 2 (no antialiased gap between the parts).
    const s0 = @ceil((r.x + d + 1) / 4) * 4;
    const s1 = @floor((r.x + r.w - d - 1) / 4) * 4;
    if (d <= 0 or s1 - s0 < 4) return wideBands(ui, r, style, fill, rim);
    const mid: Rect = .{ .x = s0, .y = r.y, .w = s1 - s0, .h = r.h };
    ui.scene.item(0, .{ .box = .{ .rect = mid, .fill = fill } });
    if (rim) for ([_]f32{ r.y, r.y + r.h }) |y| {
        ui.box(0, .{ .x = s0, .y = y - 0.5, .w = s1 - s0, .h = 1 }, 0, theme.rim_l1);
    };
    // Left end: origin at the left seam. Right end: origin at the right seam.
    endPart(ui, style, r, .{ s0, r.y }, r.x - 1 - s0, 0, fill, rim);
    endPart(ui, style, r, .{ s1, r.y }, 0, r.x + r.w + 1 - s1, fill, rim);
}

/// One end of a polygon style: the part of the shape between the local
/// vertical lines x0 and x1, drawn with its origin at the point o.
fn endPart(
    ui: *Ui,
    style: Style,
    r: Rect,
    o: [2]f32,
    x0: f32,
    x1: f32,
    fill: zui.Fill,
    rim: bool,
) void {
    var pts_buf: [max_poly][2]f32 = undefined;
    const local: Rect = .{ .x = r.x - o[0], .y = 0, .w = r.w, .h = r.h };
    const pts = corners(&pts_buf, style, local);
    if (pts.len == 0) return;
    ui.scene.push(0, .{ .transform = .{ 1, 0, 0, 1, o[0], o[1] } });
    defer ui.scene.pop();
    var part: [clip_cap][2]f32 = undefined;
    var cmds: [path_cap]zui.Command = undefined;
    ui.scene.item(0, .{ .path = .{
        .commands = polygon(&cmds, clipBand(&part, pts, x0, x1)),
        .fill = fill,
    } });
    if (!rim) return;
    var edges: [edge_cap]zui.Command = undefined;
    ui.scene.item(0, .{ .path = .{
        .commands = bandEdges(&edges, pts, x0, x1),
        .stroke = .{ .width = 1, .color = theme.rim_l1, .join = .round },
    } });
}

/// Bands for a shape without a rectangular middle (too narrow for the two
/// ends and a seam): a wide shape is cut into vertical bands of at most
/// bandWidth(ui.scale).
fn wideBands(ui: *Ui, r: Rect, style: Style, fill: zui.Fill, rim: bool) void {
    var pts_buf: [max_poly][2]f32 = undefined;
    const pts = corners(&pts_buf, style, r);
    if (pts.len == 0) return;
    const n = @max(1, @ceil(r.w / bandWidth(ui.scale)));
    var x0 = r.x - 1;
    var k: f32 = 1;
    while (k <= n) : (k += 1) {
        const x1 = if (k == n) r.x + r.w + 1 else @round((r.x + r.w * k / n) / 4) * 4;
        var part: [clip_cap][2]f32 = undefined;
        var cmds: [path_cap]zui.Command = undefined;
        ui.scene.item(
            0,
            .{ .path = .{
                .commands = polygon(&cmds, clipBand(&part, pts, x0, x1)),
                .fill = fill,
            } },
        );
        if (rim) {
            var edges: [edge_cap]zui.Command = undefined;
            ui.scene.item(0, .{ .path = .{
                .commands = bandEdges(&edges, pts, x0, x1),
                .stroke = .{ .width = 1, .color = theme.rim_l1, .join = .round },
            } });
        }
        x0 = x1;
    }
}

/// The click area
/// The gaps between slanted islands then stay click-through for the most part.
pub fn hitRect(style: Style, r: Rect) Rect {
    const d = @round(endDepth(style, r.h) * 0.5);
    if (d <= 0 or r.w <= 2 * d) return r;
    return .{ .x = r.x + d, .y = r.y, .w = r.w - 2 * d, .h = r.h };
}

/// Area of a polygon (shoelace formula), for the tests.
fn area(pts: []const [2]f32) f32 {
    var s: f32 = 0;
    for (pts, 0..) |p, i| {
        const q = pts[(i + 1) % pts.len];
        s += p[0] * q[1] - q[0] * p[1];
    }
    return @abs(s) * 0.5;
}

test "bar_shape edges and insets" {
    const h: f32 = 30;
    // Box styles have no slanted ends.
    for ([_]Style{ .rect, .rounded, .pill }) |s| {
        try std.testing.expectEqual(@as(f32, 0), inset(s, h, 3));
        try std.testing.expect(!isPolygon(s));
    }
    // Parallelogram: the left end is in at the top, the right end is in at the bottom.
    const d = endDepth(.parallelogram, h);
    try std.testing.expectApproxEqAbs(@as(f32, 7.5), d, 0.001);
    try std.testing.expectApproxEqAbs(d, edgeX(.parallelogram, .left, h, 0), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), edgeX(.parallelogram, .left, h, h), 0.001);
    try std.testing.expectApproxEqAbs(d, edgeX(.parallelogram, .right, h, h), 0.001);
    // Content rows 3 ..= 27: inset = d * 27 / 30 = 6.75, rounded up to 7.
    try std.testing.expectEqual(@as(f32, 7), inset(.parallelogram, h, 3));
    // Diamond: the points are at the middle row.
    try std.testing.expectEqual(@as(f32, 0), edgeX(.diamond, .left, h, 15));
    try std.testing.expectEqual(@as(f32, 0), edgeX(.diamond, .right, h, 15));
    // Chevron: the notch is deepest at the middle row of the left end.
    try std.testing.expectApproxEqAbs(endDepth(.chevron, h), edgeX(.chevron, .left, h, 15), 0.001);
    try std.testing.expectEqual(@as(f32, 11), inset(.chevron, h, 3));
    // Notch: content below the corner cut needs no inset.
    try std.testing.expectEqual(@as(f32, 0), inset(.notch, h, 10));
    try std.testing.expectEqual(@as(f32, 6), inset(.notch, h, 3));
    // A larger margin never needs more room.
    for ([_]Style{ .parallelogram, .diamond, .chevron, .notch }) |s| {
        try std.testing.expect(inset(s, h, 8) <= inset(s, h, 2));
    }
}

test "bar_shape outlines are closed polygons inside the box" {
    var buf: [path_cap]zui.Command = undefined;
    const r: Rect = .{ .x = 10, .y = 4, .w = 120, .h = 30 };
    try std.testing.expectEqual(@as(usize, 0), outline(&buf, .pill, r).len);
    try std.testing.expectEqual(@as(usize, 5), outline(&buf, .parallelogram, r).len);
    for ([_]Style{ .parallelogram, .diamond, .chevron, .notch }) |s| {
        const cmds = outline(&buf, s, r);
        try std.testing.expect(cmds[0] == .move);
        try std.testing.expect(cmds[cmds.len - 1] == .close);
        for (cmds) |c| switch (c) {
            .move, .line => |p| {
                try std.testing.expect(p[0] >= r.x and p[0] <= r.x + r.w);
                try std.testing.expect(p[1] >= r.y and p[1] <= r.y + r.h);
            },
            else => {},
        };
    }
    // A wide shape splits into bands. The bands keep the area and the edges of the polygon.
    try std.testing.expectEqual(@as(f32, 496), bandWidth(2));
    try std.testing.expectEqual(@as(f32, 992), bandWidth(1));
    var pts_buf: [max_poly][2]f32 = undefined;
    const wide: Rect = .{ .x = 6, .y = 4, .w = 1908, .h = 32 };
    for ([_]Style{ .parallelogram, .diamond, .chevron, .notch }) |s| {
        const pts = corners(&pts_buf, s, wide);
        var whole: f32 = 0;
        var cut: f32 = 0;
        var part: [clip_cap][2]f32 = undefined;
        whole = area(pts);
        const cuts = [_]f32{ wide.x - 1, 500, 1000, 1500, wide.x + wide.w + 1 };
        var edge_len: f32 = 0;
        for (cuts[0 .. cuts.len - 1], cuts[1..]) |a, b| {
            cut += area(clipBand(&part, pts, a, b));
            var edges: [edge_cap]zui.Command = undefined;
            const ec = bandEdges(&edges, pts, a, b);
            var i: usize = 0;
            while (i + 1 < ec.len) : (i += 2) edge_len += std.math.hypot(
                ec[i + 1].line[0] - ec[i].move[0],
                ec[i + 1].line[1] - ec[i].move[1],
            );
        }
        try std.testing.expectApproxEqAbs(whole, cut, 0.5);
        var perimeter: f32 = 0;
        for (pts, 0..) |p, i| {
            const q = pts[(i + 1) % pts.len];
            perimeter += std.math.hypot(q[0] - p[0], q[1] - p[1]);
        }
        try std.testing.expectApproxEqAbs(perimeter, edge_len, 0.5);
    }
    // The click area drops half of each slanted end.
    const hr = hitRect(.parallelogram, r);
    try std.testing.expectEqual(@as(f32, 14), hr.x);
    try std.testing.expectEqual(@as(f32, 112), hr.w);
}

test "bar_shape custom profile" {
    const p = parseProfile("0.30,0 0.00,0.50 0.30,1").?;
    try std.testing.expectEqual(@as(u8, 3), p.n);
    var text: [96]u8 = undefined;
    try std.testing.expectEqualStrings("0.30,0.00 0.00,0.50 0.30,1.00", formatProfile(&text, &p));
    // The end points go to the top and the bottom edge.
    const q = parseProfile("0.2,0.1 0.1,0.9").?;
    try std.testing.expectEqual(@as(f32, 0), q.pts[0][1]);
    try std.testing.expectEqual(@as(f32, 1), q.pts[1][1]);
    for ([_][]const u8{ "", "0.2,0", "0.2,0 0.9,1", "0.2,0.5 0.1,0.5", "a,b c,d" }) |bad| {
        try std.testing.expect(parseProfile(bad) == null);
    }
    const saved = custom;
    defer custom = saved;
    custom = p;
    custom.end = .shift;
    const h: f32 = 30;
    try std.testing.expectApproxEqAbs(@as(f32, 9), endDepth(.custom, h), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), edgeX(.custom, .left, h, 15), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 9), edgeX(.custom, .right, h, 15), 0.001);
    var buf: [max_poly][2]f32 = undefined;
    const pts = corners(&buf, .custom, .{ .x = 0, .y = 0, .w = 120, .h = h });
    try std.testing.expectEqual(@as(usize, 6), pts.len);
}
