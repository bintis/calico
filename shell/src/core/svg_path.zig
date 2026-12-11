// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The custom end of the bar shape as SVG path data ([bar] custom_shape).
//! A profile is the left end of the shape. It goes from the top edge (y = 0)
//! to the bottom edge (y = 1). x and y are in units of the shape height.
//! Each segment between two points is a line, a circular arc, a quadratic
//! curve or a cubic curve. The text form is SVG path data (M, L, A, Q, C).
//! The parser also reads H, V, S, T, Z and relative commands.
//! The file form (bar-shape.svg) is an SVG document with the same path.
//! The file uses 100 units for the shape height.
const std = @import("std");
const cfg_bar = @import("config_bar.zig");

pub const End = cfg_bar.ShapeEnd;
/// Most points of one end.
pub const max_profile = 8;
/// Largest depth of an end, in units of the shape height.
pub const max_depth: f32 = 0.6;
/// Lines for one arc or curve when the shape is flattened.
pub const steps = 8;
/// Most points of one flattened end.
pub const max_flat = (max_profile - 1) * steps + 1;
/// Most bytes of the text form (custom_shape). Seven cubic curves fit.
pub const max_text = 384;
/// Units for one shape height in the SVG file.
pub const file_scale: f32 = 100;
/// The SVG file in the configuration folder ($XDG_CONFIG_HOME/calico-shell).
pub const file_name = "bar-shape.svg";
/// The id of the path element that the shell reads from the file.
pub const path_id = "calico-end";

pub const Kind = enum(u8) { line, arc, quad, cubic };

/// One segment from point i to point i + 1.
pub const Seg = struct {
    kind: Kind = .line,
    /// Arc: the signed distance from the middle of the chord to the middle
    /// of the arc. A positive value bends to the left of the travel
    /// direction. For a left end this is into the shape. The size is at
    /// most half the chord (a half circle).
    bulge: f32 = 0,
    /// The control point of a quadratic curve, or the first control point
    /// of a cubic curve.
    c1: [2]f32 = .{ 0, 0 },
    /// The second control point of a cubic curve.
    c2: [2]f32 = .{ 0, 0 },
};

/// The left end of a polygon style. A point is (x, y) in units of the shape
/// height: x from the left side of the bounding box, y from the top edge.
/// The points go from the top edge (y = 0) to the bottom edge (y = 1).
/// `end` gives the right end: a mirror image, a half turn, or the same
/// line moved to the right (a notch on the left gives a point on the right).
pub const Profile = struct {
    pts: [max_profile][2]f32 = @splat(.{ 0, 0 }),
    segs: [max_profile - 1]Seg = @splat(.{}),
    n: u8 = 0,
    end: End = .mirror,

    /// A profile of straight lines through pts.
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

    /// True when one or more segments are not straight lines.
    pub fn curved(p: *const Profile) bool {
        if (p.n < 2) return false;
        for (p.segs[0 .. p.n - 1]) |s| if (s.kind != .line) return true;
        return false;
    }

    /// The point at t (0 ... 1) on segment i.
    pub fn point(p: *const Profile, i: usize, t: f32) [2]f32 {
        const a = p.pts[i];
        const b = p.pts[i + 1];
        const s = p.segs[i];
        const u = 1 - t;
        switch (s.kind) {
            .line => return lerp(a, b, t),
            .quad => return .{
                u * u * a[0] + 2 * u * t * s.c1[0] + t * t * b[0],
                u * u * a[1] + 2 * u * t * s.c1[1] + t * t * b[1],
            },
            .cubic => {
                const k0 = u * u * u;
                const k1 = 3 * u * u * t;
                const k2 = 3 * u * t * t;
                const k3 = t * t * t;
                return .{
                    k0 * a[0] + k1 * s.c1[0] + k2 * s.c2[0] + k3 * b[0],
                    k0 * a[1] + k1 * s.c1[1] + k2 * s.c2[1] + k3 * b[1],
                };
            },
            .arc => return arcPoint(a, b, s.bulge, t),
        }
    }

    /// The points of the end with arcs and curves cut into short lines.
    /// The points stay inside the box of the end.
    pub fn flat(p: *const Profile, buf: *[max_flat][2]f32) []const [2]f32 {
        if (p.n == 0) return buf[0..0];
        var n: usize = 0;
        buf[0] = p.pts[0];
        n = 1;
        for (0..p.n - 1) |i| {
            const k: usize = if (p.segs[i].kind == .line) 1 else steps;
            for (1..k + 1) |j| {
                const t = @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(k));
                const q = p.point(i, t);
                buf[n] = .{ std.math.clamp(q[0], 0, max_depth), std.math.clamp(q[1], 0, 1) };
                n += 1;
            }
        }
        return buf[0..n];
    }

    /// The largest x: the depth of the end.
    pub fn depth(p: *const Profile) f32 {
        var buf: [max_flat][2]f32 = undefined;
        var d: f32 = 0;
        for (p.flat(&buf)) |pt| d = @max(d, pt[0]);
        return d;
    }

    /// x of the line at the height y (0 ... 1).
    pub fn at(p: *const Profile, y: f32) f32 {
        var buf: [max_flat][2]f32 = undefined;
        const s = p.flat(&buf);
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

    /// Sets the kind of segment i. A new arc or curve bends a little into
    /// the shape, so the change is visible.
    pub fn setKind(p: *Profile, i: usize, kind: Kind) void {
        if (i + 1 >= p.n) return;
        const s = &p.segs[i];
        if (s.kind == kind) return;
        const a = p.pts[i];
        const b = p.pts[i + 1];
        const nrm = normal(a, b);
        const bend: f32 = 0.12;
        s.kind = kind;
        s.bulge = @min(bend, 0.5 * dist(a, b));
        const m = lerp(a, b, 0.5);
        s.c1 = clampBox(.{ m[0] + nrm[0] * 2 * bend, m[1] + nrm[1] * 2 * bend });
        if (kind == .cubic) {
            const p1 = lerp(a, b, 1.0 / 3.0);
            const p2 = lerp(a, b, 2.0 / 3.0);
            s.c1 = clampBox(.{ p1[0] + nrm[0] * bend * 1.5, p1[1] + nrm[1] * bend * 1.5 });
            s.c2 = clampBox(.{ p2[0] + nrm[0] * bend * 1.5, p2[1] + nrm[1] * bend * 1.5 });
        }
    }

    /// Sets the arc bulge of segment i so that the arc goes through q.
    /// A line becomes an arc.
    pub fn bendTo(p: *Profile, i: usize, q: [2]f32) void {
        if (i + 1 >= p.n) return;
        const a = p.pts[i];
        const b = p.pts[i + 1];
        const half = 0.5 * dist(a, b);
        if (half <= 0.001) return;
        const nrm = normal(a, b);
        const m = lerp(a, b, 0.5);
        const s = (q[0] - m[0]) * nrm[0] + (q[1] - m[1]) * nrm[1];
        p.segs[i].kind = .arc;
        p.segs[i].bulge = std.math.clamp(s, -half, half);
    }

    /// Adds the point pt before point j. The segment j - 1 splits into
    /// two segments of the same kind.
    pub fn insert(p: *Profile, j: usize, pt: [2]f32) void {
        if (p.n >= max_profile or j == 0 or j >= p.n) return;
        const old = p.segs[j - 1];
        var k: usize = p.n;
        while (k > j) : (k -= 1) {
            p.pts[k] = p.pts[k - 1];
            if (k - 1 < p.segs.len) p.segs[k - 1] = p.segs[k - 2];
        }
        p.pts[j] = pt;
        p.n += 1;
        p.segs[j - 1] = .{};
        p.segs[j] = .{};
        if (old.kind != .line) {
            p.setKind(j - 1, old.kind);
            p.setKind(j, old.kind);
        }
    }

    /// Removes point k (not the first, not the last). The segment before
    /// the point stays and goes to the next point.
    pub fn remove(p: *Profile, k: usize) void {
        if (k == 0 or k + 1 >= p.n) return;
        var i = k;
        while (i + 1 < p.n) : (i += 1) {
            p.pts[i] = p.pts[i + 1];
            if (i + 1 < p.segs.len) p.segs[i] = p.segs[i + 1];
        }
        p.n -= 1;
        // The kept segment keeps its kind. Its controls fit the new points.
        const kind = p.segs[k - 1].kind;
        p.segs[k - 1] = .{};
        p.setKind(k - 1, kind);
    }
};

fn lerp(a: [2]f32, b: [2]f32, t: f32) [2]f32 {
    return .{ a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t };
}

fn dist(a: [2]f32, b: [2]f32) f32 {
    return std.math.hypot(b[0] - a[0], b[1] - a[1]);
}

/// The unit normal on the left of the travel direction from a to b.
/// y goes down, so for a downward line the left side is +x.
fn normal(a: [2]f32, b: [2]f32) [2]f32 {
    const len = dist(a, b);
    if (len <= 0) return .{ 1, 0 };
    return .{ (b[1] - a[1]) / len, -(b[0] - a[0]) / len };
}

fn clampBox(q: [2]f32) [2]f32 {
    return .{ std.math.clamp(q[0], 0, max_depth), std.math.clamp(q[1], 0, 1) };
}

/// The point at t on the arc from a to b with the bulge s.
fn arcPoint(a: [2]f32, b: [2]f32, s: f32, t: f32) [2]f32 {
    const half = 0.5 * dist(a, b);
    if (half <= 0.0001 or @abs(s) <= 0.0001) return lerp(a, b, t);
    const r = (half * half + s * s) / (2 * @abs(s));
    const nrm = normal(a, b);
    const m = lerp(a, b, 0.5);
    const off = if (s > 0) s - r else s + r;
    const c: [2]f32 = .{ m[0] + nrm[0] * off, m[1] + nrm[1] * off };
    // tan(angle / 4) = |s| / half. A positive turn is clockwise on screen.
    const sweep = 4 * std.math.atan(@abs(s) / half);
    const ang = (if (s > 0) sweep else -sweep) * t;
    const dx = a[0] - c[0];
    const dy = a[1] - c[1];
    const cs = @cos(ang);
    const sn = @sin(ang);
    return .{ c[0] + dx * cs - dy * sn, c[1] + dx * sn + dy * cs };
}

/// Reads custom_shape. The text is SVG path data in units of the shape
/// height. The old form "x,y x,y ..." (straight lines) also loads.
/// Null when the text is not a profile.
pub fn parse(text: []const u8) ?Profile {
    const t = std.mem.trim(u8, text, " \t\r\n");
    if (t.len > 0 and std.ascii.isAlphabetic(t[0])) return parsePath(t, 1);
    return parsePoints(t);
}

/// Reads "x,y x,y ..." (2 to 8 points). The first point gets y = 0 and the
/// last point gets y = 1.
fn parsePoints(text: []const u8) ?Profile {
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
    return finish(&p);
}

/// Checks the points and sets the first y to 0 and the last y to 1.
fn finish(p: *Profile) ?Profile {
    if (p.n < 2) return null;
    p.pts[0][1] = 0;
    p.pts[p.n - 1][1] = 1;
    return p.*;
}

/// A small error at the edge of the box is accepted (an editor rounds).
const tolerance: f32 = 0.02;

const Lexer = struct {
    s: []const u8,
    i: usize = 0,

    fn skip(l: *Lexer) void {
        while (l.i < l.s.len) : (l.i += 1) {
            const c = l.s[l.i];
            if (c != ' ' and c != ',' and c != '\t' and c != '\n' and c != '\r') break;
        }
    }

    /// The next command letter, or null when a number (or the end) is next.
    fn command(l: *Lexer) ?u8 {
        l.skip();
        if (l.i >= l.s.len or !std.ascii.isAlphabetic(l.s[l.i])) return null;
        const c = l.s[l.i];
        if (c == 'e' or c == 'E') return null;
        l.i += 1;
        return c;
    }

    fn done(l: *Lexer) bool {
        l.skip();
        return l.i >= l.s.len;
    }

    fn number(l: *Lexer) ?f32 {
        l.skip();
        const start = l.i;
        var i = l.i;
        if (i < l.s.len and (l.s[i] == '-' or l.s[i] == '+')) i += 1;
        var dot = false;
        var digits = false;
        while (i < l.s.len) : (i += 1) {
            const c = l.s[i];
            if (std.ascii.isDigit(c)) {
                digits = true;
            } else if (c == '.' and !dot) {
                dot = true;
            } else break;
        }
        if (!digits) return null;
        if (i < l.s.len and (l.s[i] == 'e' or l.s[i] == 'E')) {
            var j = i + 1;
            if (j < l.s.len and (l.s[j] == '-' or l.s[j] == '+')) j += 1;
            if (j < l.s.len and std.ascii.isDigit(l.s[j])) {
                i = j;
                while (i < l.s.len and std.ascii.isDigit(l.s[i])) i += 1;
            }
        }
        l.i = i;
        return std.fmt.parseFloat(f32, l.s[start..i]) catch null;
    }

    /// An arc flag: one digit 0 or 1, with or without a separator.
    fn flag(l: *Lexer) ?bool {
        l.skip();
        if (l.i >= l.s.len) return null;
        const c = l.s[l.i];
        if (c != '0' and c != '1') return null;
        l.i += 1;
        return c == '1';
    }
};

/// Reads SVG path data. Coordinates are divided by scale. The path has one
/// subpath. Z is accepted and has no effect: the end is an open line.
pub fn parsePath(text: []const u8, scale: f32) ?Profile {
    var p: Profile = .{};
    var lx: Lexer = .{ .s = text };
    var cmd: u8 = 0;
    var cur: [2]f32 = .{ 0, 0 };
    // The last control point, for the reflection of S and T.
    var ctrl: [2]f32 = .{ 0, 0 };
    var prev: u8 = 0;
    while (!lx.done()) {
        if (lx.command()) |c| {
            cmd = c;
        } else if (cmd == 0 or cmd == 'Z' or cmd == 'z') {
            return null;
        }
        const rel = std.ascii.isLower(cmd);
        const up = std.ascii.toUpper(cmd);
        if (up == 'Z') continue;
        const base: [2]f32 = if (rel) cur else .{ 0, 0 };
        var seg: Seg = .{};
        var to: [2]f32 = undefined;
        switch (up) {
            'M' => {
                if (p.n > 0) return null;
                to = try2(&lx, base, scale) orelse return null;
                p.pts[0] = to;
                p.n = 1;
                cur = to;
                ctrl = to;
                // More pairs after M are lines.
                cmd = if (rel) 'l' else 'L';
                prev = 'M';
                continue;
            },
            'L' => to = try2(&lx, base, scale) orelse return null,
            'H' => to = .{ base[0] + (lx.number() orelse return null) / scale, cur[1] },
            'V' => to = .{ cur[0], base[1] + (lx.number() orelse return null) / scale },
            'Q', 'T' => {
                seg.kind = .quad;
                seg.c1 = cur;
                if (up == 'Q') {
                    seg.c1 = try2(&lx, base, scale) orelse return null;
                } else if (prev == 'Q' or prev == 'T') {
                    seg.c1 = .{ 2 * cur[0] - ctrl[0], 2 * cur[1] - ctrl[1] };
                }
                to = try2(&lx, base, scale) orelse return null;
                ctrl = seg.c1;
            },
            'C', 'S' => {
                seg.kind = .cubic;
                seg.c1 = cur;
                if (up == 'C') {
                    seg.c1 = try2(&lx, base, scale) orelse return null;
                } else if (prev == 'C' or prev == 'S') {
                    seg.c1 = .{ 2 * cur[0] - ctrl[0], 2 * cur[1] - ctrl[1] };
                }
                seg.c2 = try2(&lx, base, scale) orelse return null;
                to = try2(&lx, base, scale) orelse return null;
                ctrl = seg.c2;
            },
            'A' => {
                const rx = @abs(lx.number() orelse return null) / scale;
                const ry = @abs(lx.number() orelse return null) / scale;
                _ = lx.number() orelse return null;
                const large = lx.flag() orelse return null;
                const sweep = lx.flag() orelse return null;
                to = try2(&lx, base, scale) orelse return null;
                seg = arcSeg(cur, to, if (rx > 0) rx else ry, large, sweep);
            },
            else => return null,
        }
        if (p.n == 0 or p.n == max_profile) return null;
        if (up != 'Q' and up != 'T' and up != 'C' and up != 'S') ctrl = to;
        prev = up;
        p.segs[p.n - 1] = seg;
        p.pts[p.n] = to;
        p.n += 1;
        cur = to;
    }
    if (p.n < 2) return null;
    for (p.pts[0..p.n], 0..) |*pt, i| {
        if (pt[0] < -tolerance or pt[0] > max_depth + tolerance) return null;
        if (pt[1] < -tolerance or pt[1] > 1 + tolerance) return null;
        if (i > 0 and pt[1] < p.pts[i - 1][1] - tolerance) return null;
        pt.* = clampBox(pt.*);
    }
    for (p.segs[0 .. p.n - 1]) |*s| {
        s.c1 = clampBox(s.c1);
        s.c2 = clampBox(s.c2);
    }
    return finish(&p);
}

fn try2(lx: *Lexer, base: [2]f32, scale: f32) ?[2]f32 {
    const x = lx.number() orelse return null;
    const y = lx.number() orelse return null;
    return .{ base[0] + x / scale, base[1] + y / scale };
}

/// An arc segment from SVG arc values. A radius smaller than half the chord
/// grows to half the chord, as in SVG. A large arc becomes a half circle.
fn arcSeg(a: [2]f32, b: [2]f32, r_in: f32, large: bool, sweep: bool) Seg {
    const half = 0.5 * dist(a, b);
    if (r_in <= 0 or half <= 0.0001) return .{};
    const r = @max(r_in, half);
    const d = @sqrt(@max(0, r * r - half * half));
    const s = @min(half, if (large) r + d else r - d);
    return .{ .kind = .arc, .bulge = if (sweep) s else -s };
}

/// Writes the profile as SVG path data. Coordinates are multiplied by scale.
pub fn format(buf: []u8, p: *const Profile, scale: f32) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    write(&w, p, scale) catch return w.buffered();
    return w.buffered();
}

/// The text of custom_shape for p (scale 1).
pub fn formatProfile(buf: []u8, p: *const Profile) []const u8 {
    return format(buf, p, 1);
}

fn write(w: *std.Io.Writer, p: *const Profile, scale: f32) !void {
    if (p.n == 0) return;
    try w.writeAll("M");
    try pair(w, p.pts[0], scale);
    for (p.segs[0 .. p.n - 1], p.pts[1..p.n], p.pts[0 .. p.n - 1]) |s, b, a| {
        switch (s.kind) {
            .line => try w.writeAll(" L"),
            .quad => {
                try w.writeAll(" Q");
                try pair(w, s.c1, scale);
                try w.writeAll(" ");
            },
            .cubic => {
                try w.writeAll(" C");
                try pair(w, s.c1, scale);
                try w.writeAll(" ");
                try pair(w, s.c2, scale);
                try w.writeAll(" ");
            },
            .arc => {
                // A bulge near 0 keeps a finite radius.
                const half = 0.5 * dist(a, b);
                const mag = std.math.clamp(@abs(s.bulge), 0.005, @max(0.005, half));
                const r = (half * half + mag * mag) / (2 * mag);
                try w.writeAll(" A");
                try num(w, r * scale);
                try w.writeAll(" ");
                try num(w, r * scale);
                try w.print(" 0 0 {d} ", .{@intFromBool(s.bulge >= 0)});
            },
        }
        try pair(w, b, scale);
    }
}

fn pair(w: *std.Io.Writer, pt: [2]f32, scale: f32) !void {
    try num(w, pt[0] * scale);
    try w.writeAll(" ");
    try num(w, pt[1] * scale);
}

/// Writes v with at most 3 decimals and no trailing zeros.
fn num(w: *std.Io.Writer, v: f32) !void {
    var buf: [32]u8 = undefined;
    var s: []const u8 = std.fmt.bufPrint(&buf, "{d:.3}", .{v}) catch return w.writeAll("0");
    if (std.mem.indexOfScalar(u8, s, '.') != null) {
        s = std.mem.trimEnd(u8, s, "0");
        s = std.mem.trimEnd(u8, s, ".");
    }
    if (std.mem.eql(u8, s, "-0")) s = "0";
    try w.writeAll(s);
}

/// Writes the SVG file for p. The path element with the id "calico-end" holds
/// the end. A dashed box shows the area where the points can go.
pub fn document(buf: []u8, p: *const Profile) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    writeDocument(&w, p) catch return "";
    return w.buffered();
}

fn writeDocument(w: *std.Io.Writer, p: *const Profile) !void {
    try w.writeAll(
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<!-- Calico bar shape: the left end of each bar island.
        \\     The shell reads the d attribute of the path with the id calico-end.
        \\     The path goes from the top edge (y = 0) to the bottom edge (y = 100).
        \\     x goes from 0 to 60 (the dashed box). One path, no transform.
        \\     Use M, L, H, V, A, Q, T, C and S. The right end comes from the
        \\     "Right end" setting. Save the file: the bar changes at once. -->
        \\<svg xmlns="http://www.w3.org/2000/svg" width="320" height="320"
        \\     viewBox="-20 -10 100 120">
        \\  <rect x="0" y="0" width="60" height="100" fill="none" stroke="#888888"
        \\        stroke-width="0.5" stroke-dasharray="2 2"/>
        \\  <path id="calico-end" fill="none" stroke="#d4a050" stroke-width="1.5"
        \\        d="
    );
    try write(w, p, file_scale);
    try w.writeAll(
        \\"/>
        \\</svg>
        \\
    );
}

/// The path data of the end in an SVG document: the d attribute of the
/// element with id="calico-end", else of the first path element.
pub fn pathData(doc: []const u8) ?[]const u8 {
    const at_dq = std.mem.indexOf(u8, doc, "id=\"" ++ path_id ++ "\"");
    const at_sq = std.mem.indexOf(u8, doc, "id='" ++ path_id ++ "'");
    if (at_dq orelse at_sq) |at| {
        const open = std.mem.lastIndexOfScalar(u8, doc[0..at], '<') orelse return null;
        const close = std.mem.indexOfScalarPos(u8, doc, at, '>') orelse return null;
        return attr(doc[open..close], "d");
    }
    const open = std.mem.indexOf(u8, doc, "<path") orelse return null;
    const close = std.mem.indexOfScalarPos(u8, doc, open, '>') orelse return null;
    return attr(doc[open..close], "d");
}

/// The value of the attribute name in the text of one element.
fn attr(elem: []const u8, comptime name: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, elem, i, name ++ "=")) |at| {
        i = at + name.len + 1;
        if (at == 0 or !std.ascii.isWhitespace(elem[at - 1])) continue;
        if (i >= elem.len) return null;
        const q = elem[i];
        if (q != '"' and q != '\'') continue;
        const end = std.mem.indexOfScalarPos(u8, elem, i + 1, q) orelse return null;
        return elem[i + 1 .. end];
    }
    return null;
}

/// Reads the end from the text of an SVG file. Null when the file has no
/// valid path.
pub fn parseDocument(doc: []const u8) ?Profile {
    return parsePath(pathData(doc) orelse return null, file_scale);
}

fn expectSame(a: *const Profile, b: *const Profile) !void {
    try std.testing.expectEqual(a.n, b.n);
    for (a.slice(), b.slice()) |p, q| {
        try std.testing.expectApproxEqAbs(p[0], q[0], 0.002);
        try std.testing.expectApproxEqAbs(p[1], q[1], 0.002);
    }
    for (a.segs[0 .. a.n - 1], b.segs[0 .. b.n - 1]) |s, t| {
        try std.testing.expectEqual(s.kind, t.kind);
        switch (s.kind) {
            .line => {},
            .arc => try std.testing.expectApproxEqAbs(s.bulge, t.bulge, 0.003),
            .quad => {
                try std.testing.expectApproxEqAbs(s.c1[0], t.c1[0], 0.002);
                try std.testing.expectApproxEqAbs(s.c1[1], t.c1[1], 0.002);
            },
            .cubic => for ([_][2][2]f32{ .{ s.c1, t.c1 }, .{ s.c2, t.c2 } }) |c| {
                try std.testing.expectApproxEqAbs(c[0][0], c[1][0], 0.002);
                try std.testing.expectApproxEqAbs(c[0][1], c[1][1], 0.002);
            },
        }
    }
}

test "svg_path round trip of lines, arcs and curves" {
    const pts = [_][2]f32{ .{ 0.3, 0 }, .{ 0, 0.3 }, .{ 0.2, 0.6 }, .{ 0.1, 0.8 }, .{ 0.3, 1 } };
    var p = Profile.of(.rotate, &pts);
    p.segs[1] = .{ .kind = .arc, .bulge = 0.1 };
    p.segs[2] = .{ .kind = .quad, .c1 = .{ 0.4, 0.7 } };
    p.segs[3] = .{ .kind = .cubic, .c1 = .{ 0, 0.85 }, .c2 = .{ 0.05, 0.95 } };
    var buf: [512]u8 = undefined;
    const text = formatProfile(&buf, &p);
    try std.testing.expectEqualStrings(
        "M0.3 0 L0 0.3 A0.213 0.213 0 0 1 0.2 0.6 Q0.4 0.7 0.1 0.8 C0 0.85 0.05 0.95 0.3 1",
        text,
    );
    const q = parse(text).?;
    try expectSame(&p, &q);
    // The file form uses 100 units for the height.
    var doc_buf: [2048]u8 = undefined;
    const doc = document(&doc_buf, &p);
    const scaled = "M30 0 L0 30 A21.25 21.25 0 0 1 20 60";
    try std.testing.expect(std.mem.indexOf(u8, doc, scaled) != null);
    const r = parseDocument(doc).?;
    try expectSame(&p, &r);
    // A negative bulge gives the sweep flag 0.
    p.segs[1].bulge = -0.15;
    const back = parse(formatProfile(&buf, &p)).?;
    try std.testing.expectApproxEqAbs(@as(f32, -0.15), back.segs[1].bulge, 0.003);
}

test "svg_path reads relative and short commands" {
    // Relative lines, H and V, implicit lines after m, and Z.
    const p = parsePath("m 30,0 -30,30 v 40 h 20 l 10 30 z", 100).?;
    try std.testing.expectEqual(@as(u8, 5), p.n);
    try std.testing.expectApproxEqAbs(@as(f32, 0.7), p.pts[2][1], 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), p.pts[3][0], 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), p.pts[4][0], 0.001);
    // A relative arc with flags that have no separator, and a large arc.
    const a = parsePath("M0 0a2.5.5e1 0 100 5", 5).?;
    try std.testing.expectEqual(Kind.arc, a.segs[0].kind);
    try std.testing.expectApproxEqAbs(@as(f32, -0.5), a.segs[0].bulge, 0.001);
    // S reflects the second control point of the cubic before it.
    const s = parsePath("M0 0 C0.1 0.1 0.2 0.2 0.2 0.5 S0.1 0.9 0 1", 1).?;
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), s.segs[1].c1[0], 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.8), s.segs[1].c1[1], 0.001);
    // The old point form still loads.
    const old = parse("0.3,0 0,0.5 0.3,1").?;
    try std.testing.expectEqual(@as(u8, 3), old.n);
    try std.testing.expect(!old.curved());
    const bad_texts = [_][]const u8{
        "",     "M0 0",                "M0 0 L0.9 1", "M0 0 X1 1",
        "L0 1", "M0 0 L0 1 M0 0 L0 1",
    };
    for (bad_texts) |bad| {
        try std.testing.expect(parse(bad) == null);
    }
}

test "svg_path arcs and curves stay in the box when flattened" {
    var p = Profile.of(.mirror, &.{ .{ 0.3, 0 }, .{ 0.3, 1 } });
    p.setKind(0, .arc);
    p.bendTo(0, .{ -1, 0.5 });
    // The bulge is at most half the chord: a half circle into -x, clamped to the box.
    try std.testing.expectApproxEqAbs(@as(f32, -0.5), p.segs[0].bulge, 0.001);
    var buf: [max_flat][2]f32 = undefined;
    const pts = p.flat(&buf);
    try std.testing.expectEqual(@as(usize, steps + 1), pts.len);
    try std.testing.expectApproxEqAbs(@as(f32, 0), p.at(0.5), 0.001);
    for (pts) |pt| try std.testing.expect(pt[0] >= 0 and pt[0] <= max_depth);
    // The middle of a positive arc is on the +x side of the chord.
    p.bendTo(0, .{ 0.4, 0.5 });
    const mid = p.point(0, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), mid[0], 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), mid[1], 0.001);
}

test "svg_path insert and remove keep the segments" {
    var p = Profile.of(.mirror, &.{ .{ 0.3, 0 }, .{ 0, 0.5 }, .{ 0.3, 1 } });
    p.setKind(0, .cubic);
    p.insert(1, .{ 0.1, 0.25 });
    try std.testing.expectEqual(@as(u8, 4), p.n);
    try std.testing.expectEqual(Kind.cubic, p.segs[0].kind);
    try std.testing.expectEqual(Kind.cubic, p.segs[1].kind);
    try std.testing.expectEqual(Kind.line, p.segs[2].kind);
    p.remove(2);
    try std.testing.expectEqual(@as(u8, 3), p.n);
    try std.testing.expectEqual(Kind.cubic, p.segs[1].kind);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), p.pts[2][0], 0.001);
}
