// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Flip 3D geometry and drawing for the window switcher (Windows 7 Flip 3D
//! look, drawn in 2D). A small 3D stage: the camera is at the origin and
//! looks along +z (vertical field of view 40 degrees). Every window is a
//! plane with its real size (one common scale), turned 22 degrees about its
//! vertical axis (right side away). Card k stands at c0 + k * delta: the
//! front card is at about (40 %, 57 %) of the output and card 7 at about
//! (78 %, 24 %). A card at stack offset s < 0 leaves forward and down.
//!
//! zui only has 2D affine transforms, so a card is cut into vertical
//! strips. The projected left and right edge of each strip are exact in x;
//! y uses the middle line of the strip plus a shear; there are enough
//! strips that neighbor strips meet within a pixel (up to 192 on the front
//! card; the outline covers the edge). The strips are quads of one colored glyph page (an
//! RGBA atlas: one 1024 x 1024 page per card holds its thumbnail). A
//! picture per strip would take a whole 1024 texture layer per strip in
//! zui (size classes by the long side).
const std = @import("std");
const zui = @import("zui");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// At most this many cards are drawn; the others wait behind.
pub const visible = 10;
pub const fov_deg: f32 = 40;
pub const yaw_deg: f32 = 22;
pub const Preset = enum { cascade, cover_flow };
/// Screen place (part of the output) of the front card and of card back_k.
pub const front_at = [2]f32{ 0.40, 0.57 };
pub const back_at = [2]f32{ 0.78, 0.24 };
pub const back_k: f32 = 7;
/// The largest window gets this part of the output height on the front card.
pub const front_height: f32 = 0.62;
/// Distance between cards along z, in widths of a full-output card.
pub const depth_step: f32 = 0.38;
/// Leaving card, per unit of stack offset: left, down (parts of the output) and nearer (part of z0).
pub const leave = [3]f32{ 0.10, 0.32, 0.42 };
/// Critically damped spring of the stack position: 1 % left within 200 ms.
pub const omega: f32 = 42;
pub const max_strips = 192;
pub const min_strips = 6;
/// Projected width (logical px) per strip, and the height change per
/// strip: the top and bottom edge of a strip are straight at the slope of
/// its middle line, so neighbor strips differ by half the height change.
const strip_px: f32 = 28;
const strip_dh: f32 = 1.4;

pub const Column = struct { x: f32, top: f32, bot: f32 };

pub fn smoothstep(t: f32) f32 {
    const u = std.math.clamp(t, 0.0, 1.0);
    return u * u * (3.0 - 2.0 * u);
}

pub const Stage = struct {
    size: [2]f32,
    focal: f32,
    c0: [3]f32,
    delta: [3]f32,
    out: [3]f32,
    sigma: f32,
    cos: f32,
    sin: f32,
    preset: Preset = .cascade,
    floor_y: f32 = 0,
    card_count: usize = 8,
    front_w: f32 = 0,
    adaptive: bool = false,

    /// size: the output (logical); largest: the largest window size.
    pub fn init(size: [2]f32, largest: [2]f32) Stage {
        const w = size[0];
        const h = size[1];
        const focal = (h / 2) / @tan(std.math.degreesToRadians(fov_deg) / 2);
        const z0 = focal;
        const c0 = [3]f32{ (front_at[0] - 0.5) * w, (0.5 - front_at[1]) * h, z0 };
        const zb = z0 + back_k * depth_step * front_height * w;
        const cb = [3]f32{ (back_at[0] - 0.5) * w * zb / focal, (0.5 - back_at[1]) * h * zb / focal, zb };
        const yaw = std.math.degreesToRadians(yaw_deg);
        const sigma = @min(front_height * h / @max(1, largest[1]), 0.70 * w / @max(1, largest[0]));
        return .{
            .size = size,
            .focal = focal,
            .c0 = c0,
            .delta = .{ (cb[0] - c0[0]) / back_k, (cb[1] - c0[1]) / back_k, (cb[2] - c0[2]) / back_k },
            .out = .{ leave[0] * w, leave[1] * h, leave[2] * z0 },
            .sigma = sigma,
            .cos = @cos(yaw),
            .sin = @sin(yaw),
            .preset = .cascade,
            .floor_y = -0.30 * h,
            .card_count = 8,
            .front_w = largest[0] * sigma,
            .adaptive = false,
        };
    }

    /// Adaptive stage supporting both Cascade (3D waterfall) and Cover Flow
    /// (glass-floor symmetric fan).
    pub fn initWithPreset(size: [2]f32, largest: [2]f32, count: usize, preset: Preset) Stage {
        const w = size[0];
        const h = size[1];
        const focal = (h / 2) / @tan(std.math.degreesToRadians(fov_deg) / 2);
        const z0 = focal;
        const c_clamped: usize = @max(1, count);
        const floor_y: f32 = -0.30 * h;
        switch (preset) {
            .cascade => {
                const cf: f32 = @floatFromInt(c_clamped);
                const t = std.math.clamp((cf - 2.0) / 5.0, 0.0, 1.0);
                const fx = 0.46 + (front_at[0] - 0.46) * t;
                const fy = 0.54 + (front_at[1] - 0.54) * t;
                const fh = 0.66 + (front_height - 0.66) * t;
                var c0 = [3]f32{ (fx - 0.5) * w, (0.5 - fy) * h, z0 };
                const zb = z0 + back_k * depth_step * fh * w;
                const cb = [3]f32{ (back_at[0] - 0.5) * w * zb / focal, (0.5 - back_at[1]) * h * zb / focal, zb };
                const yaw = std.math.degreesToRadians(yaw_deg);
                const sigma = @min(fh * h / @max(1, largest[1]), 0.70 * w / @max(1, largest[0]));
                const delta = [3]f32{ (cb[0] - c0[0]) / back_k, (cb[1] - c0[1]) / back_k, (cb[2] - c0[2]) / back_k };
                // Center the stack on the output. Move every card by one x
                // offset, so the left edge of the front card and the right
                // edge of the last card are at the same distance from the
                // middle. Without this, a short stack sits right of center.
                const kb = @min(back_k, cf - 1.0);
                const zk = z0 + kb * delta[2];
                const xk = c0[0] + kb * delta[0];
                const hw = 0.5 * largest[0] * sigma * @cos(yaw);
                const inv0 = 1.0 / z0;
                const invk = 1.0 / zk;
                c0[0] += (hw * (inv0 - invk) - c0[0] * inv0 - xk * invk) / (inv0 + invk);
                return .{
                    .size = size,
                    .focal = focal,
                    .c0 = c0,
                    .delta = delta,
                    .out = .{ leave[0] * w, leave[1] * h, leave[2] * z0 },
                    .sigma = sigma,
                    .cos = @cos(yaw),
                    .sin = @sin(yaw),
                    .preset = .cascade,
                    .floor_y = floor_y,
                    .card_count = c_clamped,
                    .front_w = largest[0] * sigma,
                    .adaptive = true,
                };
            },
            .cover_flow => {
                const fh: f32 = 0.56;
                const sigma = @min(fh * h / @max(1, largest[1]), 0.56 * w / @max(1, largest[0]));
                const fw = @max(0.28 * w, largest[0] * sigma);
                const c0 = [3]f32{ 0, floor_y + 0.5 * largest[1] * sigma, z0 };
                return .{
                    .size = size,
                    .focal = focal,
                    .c0 = c0,
                    .delta = .{ 0.22 * fw, 0, 0.14 * fw },
                    .out = .{ 0, 0, 0 },
                    .sigma = sigma,
                    .cos = 1,
                    .sin = 0,
                    .preset = .cover_flow,
                    .floor_y = floor_y,
                    .card_count = c_clamped,
                    .front_w = fw,
                    .adaptive = true,
                };
            },
        }
    }

    /// Center of the card at stack offset s.
    pub fn center(st: Stage, s: f32) [3]f32 {
        const d = if (s >= 0) st.delta else st.out;
        return .{ st.c0[0] + s * d[0], st.c0[1] + s * d[1], st.c0[2] + s * d[2] };
    }

    pub fn project(st: Stage, p: [3]f32) [2]f32 {
        const z = @max(1, p[2]);
        return .{ st.size[0] / 2 + st.focal * p[0] / z, st.size[1] / 2 - st.focal * p[1] / z };
    }

    const Pose = struct { c: [3]f32, cos_y: f32, sin_y: f32 };

    fn poseFor(st: Stage, s: f32, card_h: f32) Pose {
        switch (st.preset) {
            .cascade => {
                var c = st.center(s);
                if (st.adaptive and st.card_count > 5 and s > 4.0) {
                    const tail = s - 4.0;
                    c[1] -= 0.008 * tail * tail * st.size[1];
                }
                return .{ .c = c, .cos_y = st.cos, .sin_y = st.sin };
            },
            .cover_flow => {
                const abs_s = @abs(s);
                const sign: f32 = if (s > 0) 1.0 else if (s < 0) -1.0 else 0.0;
                const sm = smoothstep(abs_s);
                const extra = @max(0.0, abs_s - 1.0);
                const side_base = 0.54 * st.front_w;
                const shingle_step = 0.22 * st.front_w;
                const cx = sign * (sm * side_base + extra * shingle_step);
                const cy = st.floor_y + card_h * 0.5;
                const cz = st.c0[2] + sm * 0.42 * st.front_w + extra * 0.14 * st.front_w;
                const yaw = std.math.degreesToRadians(54.0) * sm * sign;
                return .{ .c = .{ cx, cy, cz }, .cos_y = @cos(yaw), .sin_y = -@sin(yaw) };
            },
        }
    }

    /// The strip columns of a card with this window shape at stack offset s
    /// (out.len >= max_strips + 1). Fewer strips for small cards.
    pub fn columns(st: Stage, s: f32, shape: [2]f32, out: []Column) []Column {
        return st.columnsFor(s, shape, 0, out);
    }

    /// Preset-aware columns with per-offset yaw, floor alignment (.cover_flow),
    /// and draw-time hover lift (logical screen px upward).
    pub fn columnsFor(st: Stage, s: f32, shape: [2]f32, lift_y: f32, out: []Column) []Column {
        const w = shape[0] * st.sigma;
        const h = shape[1] * st.sigma;
        const pose = st.poseFor(s, h);
        const left = st.columnYaw(pose.c, -w / 2, h, pose.cos_y, pose.sin_y);
        const right = st.columnYaw(pose.c, w / 2, h, pose.cos_y, pose.sin_y);
        const dh = @abs((left.bot - left.top) - (right.bot - right.top));
        const want: usize = @intFromFloat(@ceil(@max(@abs(right.x - left.x) / strip_px, dh / strip_dh)));
        const abs_s = @abs(s);
        // Far cards get fewer strips, but a steep card (a large height
        // change from left to right) keeps enough strips: neighbor strips
        // then meet within about strip_dh / 2 px at the top and the bottom
        // edge, with no visible stair steps.
        const steep: usize = @intFromFloat(@min(96.0, @ceil(dh / strip_dh)));
        const depth_cap: usize = @max(steep, if (abs_s >= 3.0) @as(usize, 16) else if (abs_s >= 1.2) @as(usize, 32) else max_strips);
        // Even strip count so 2-column tiled glyph pages split cleanly at n / 2.
        const max_even = @min(depth_cap, out.len - 1) & ~@as(usize, 1);
        const want_even = (want + 1) & ~@as(usize, 1);
        const n = std.math.clamp(want_even, min_strips, @max(min_strips, max_even));
        for (0..n + 1) |i| {
            const a = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
            var col = st.columnYaw(pose.c, (a - 0.5) * w, h, pose.cos_y, pose.sin_y);
            if (lift_y != 0) {
                col.top -= lift_y;
                col.bot -= lift_y;
            }
            out[i] = col;
        }
        return out[0 .. n + 1];
    }

    fn columnYaw(st: Stage, c: [3]f32, u: f32, h: f32, cos_y: f32, sin_y: f32) Column {
        const x = c[0] + u * cos_y;
        const z = c[2] + u * sin_y;
        const top = st.project(.{ x, c[1] + h / 2, z });
        const bot = st.project(.{ x, c[1] - h / 2, z });
        return .{ .x = top[0], .top = top[1], .bot = bot[1] };
    }
};

pub const Look = struct { alpha: f32, tone: f32 };

/// Opacity and brightness at stack offset s with n cards: the leaving card
/// and the card coming in at the back fade; deeper cards are darker. Cards
/// in place stay opaque: the strips of a card meet with antialiased edges,
/// and a transparent card would show thin lines of what is behind.
pub fn look(s: f32, n: usize) Look {
    const nf: f32 = @floatFromInt(n);
    const front = std.math.clamp(1 + s, 0, 1);
    const back = std.math.clamp(nf - s, 0, 1) * std.math.clamp(@as(f32, visible) - s, 0, 1);
    const deep = @max(s, 0);
    return .{ .alpha = front * back, .tone = @max(0.5, 1 - 0.08 * deep) };
}

/// Preset-aware card opacity and dimming.
pub fn lookFor(st: Stage, s: f32, n: usize) Look {
    return switch (st.preset) {
        .cascade => look(s, n),
        .cover_flow => blk: {
            const a = @abs(s);
            const alpha: f32 = if (a <= 4.2) 1.0 else std.math.clamp((5.0 - a) / 0.8, 0.0, 1.0);
            break :blk .{ .alpha = alpha, .tone = @max(0.56, 1.0 - 0.10 * a) };
        },
    };
}

/// Stack offset of entry j when the stack position is p (n entries): in
/// (-1, n - 1]. Below 0 the card leaves at the front; it comes in again at
/// the back (offset + n).
pub fn offsetOf(j: usize, p: f32, n: usize) f32 {
    if (n == 0) return 0;
    const nf: f32 = @floatFromInt(n);
    var m = @mod(@as(f32, @floatFromInt(j)) - p, nf);
    if (m > nf - 1) m -= nf;
    return m;
}

/// Signed symmetric stack offset for Cover Flow: wraps into [-left_span, nf - left_span)
/// where left_span = @min(4.0, @floor((nf - 1.0) / 2.0)) for n >= 3 (and 0.5 for n == 2
/// so sliding away from 0 stays continuous).
pub fn offsetSigned(j: usize, p: f32, n: usize) f32 {
    if (n <= 1) return 0;
    const nf: f32 = @floatFromInt(n);
    const left_span: f32 = if (n == 2) 0.5 else @min(4.0, @floor((nf - 1.0) / 2.0));
    var m = @mod(@as(f32, @floatFromInt(j)) - p, nf);
    if (m >= nf - left_span) m -= nf;
    return m;
}

/// The stack position: a spring follows the target. A new target keeps the
/// speed, so fast Tabs speed it up.
pub const Spring = struct {
    p: f32 = 0,
    v: f32 = 0,
    target: f32 = 0,
    /// The natural frequency in rad/s.
    omega: f32 = omega,
    /// The damping ratio. 1 or more: no overshoot. Less than 1: an overshoot.
    zeta: f32 = 1,

    pub fn advance(sp: *Spring, dt: f32) void {
        if (sp.settled()) return;
        const w = sp.omega;
        const x = sp.p - sp.target;
        if (sp.zeta < 1) {
            const a = sp.zeta * w;
            const wd = w * @sqrt(1 - sp.zeta * sp.zeta);
            const e = @exp(-a * dt);
            const c = @cos(wd * dt);
            const s = @sin(wd * dt);
            sp.p = sp.target + e * (x * c + (sp.v + a * x) / wd * s);
            sp.v = e * (sp.v * c - (a * sp.v + w * w * x) / wd * s);
        } else {
            const e = @exp(-w * dt);
            const t = (sp.v + w * x) * dt;
            sp.p = sp.target + (x + t) * e;
            sp.v = (sp.v - w * t) * e;
        }
        if (@abs(sp.p - sp.target) < 5e-4 and @abs(sp.v) < 5e-3) {
            sp.p = sp.target;
            sp.v = 0;
        }
    }

    pub fn settled(sp: *const Spring) bool {
        return sp.p == sp.target and sp.v == 0;
    }

    /// Jump (no motion), keep the offset to the target.
    pub fn reset(sp: *Spring, target: f32) void {
        sp.p = target + (sp.p - sp.target);
        sp.target = target;
    }
};

/// Exponential-friction inertial fling with velocity-matched handoff to Spring.
pub const Fling = struct {
    active: bool = false,
    p: f32 = 0,
    v: f32 = 0,
    friction: f32 = 5.5,

    pub fn launch(fl: *Fling, p: f32, v: f32) void {
        fl.active = true;
        fl.p = p;
        fl.v = v;
    }

    pub fn cancel(fl: *Fling) void {
        fl.active = false;
        fl.v = 0;
    }

    pub fn advance(fl: *Fling, dt: f32, snap: bool, spring: *Spring) bool {
        if (!fl.active) return false;
        const decay = @exp(-fl.friction * dt);
        const step_dp = if (fl.friction > 1e-4) fl.v * (1.0 - decay) / fl.friction else fl.v * dt;
        fl.p += step_dp;
        fl.v *= decay;
        spring.p = fl.p;
        spring.v = fl.v;
        spring.target = fl.p;
        if (snap and @abs(fl.v) < 1.8) {
            fl.active = false;
            const lead: f32 = if (fl.v > 0.35) 0.22 else if (fl.v < -0.35) -0.22 else 0.0;
            spring.target = @round(fl.p + lead);
            spring.p = fl.p;
            spring.v = fl.v;
            return false;
        }
        if (!snap and @abs(fl.v) < 0.05) {
            fl.active = false;
            fl.v = 0;
            spring.v = 0;
            spring.target = fl.p;
            return false;
        }
        return true;
    }
};

/// Draw-time card hover elevation state (tau ~85 ms, up to 18 logical px).
pub const HoverState = struct {
    index: ?usize = null,
    lift: f32 = 0,

    pub const max_lift: f32 = 18.0;
    const tau_s: f32 = 0.085;

    pub fn advance(hs: *HoverState, dt: f32, target_index: ?usize, moving: bool, enabled: bool) bool {
        const effective: ?usize = if (enabled and !moving) target_index else null;
        if (effective != hs.index) {
            if (effective) |idx| {
                hs.index = idx;
                hs.lift = 0;
            } else if (hs.lift <= 0.1) {
                hs.index = null;
                hs.lift = 0;
                return false;
            }
        }
        const goal: f32 = if (effective != null and effective == hs.index) max_lift else 0.0;
        const k = 1.0 - @exp(-dt / tau_s);
        hs.lift += (goal - hs.lift) * k;
        if (@abs(goal - hs.lift) < 0.08) {
            hs.lift = goal;
            if (goal == 0.0) hs.index = null;
            return false;
        }
        return true;
    }

    pub fn liftFor(hs: *const HoverState, i: usize) f32 {
        return if (hs.index == i) hs.lift else 0.0;
    }

    pub fn reset(hs: *HoverState) void {
        hs.index = null;
        hs.lift = 0;
    }
};

/// Smoothly gliding floating label plate position, width, and speed-reactive opacity.
pub const LabelGlide = struct {
    init_done: bool = false,
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 240,
    alpha: f32 = 1,

    pub fn reset(lg: *LabelGlide) void {
        lg.* = .{};
    }

    pub fn advance(lg: *LabelGlide, dt: f32, target_x: f32, target_y: f32, target_w: f32, fast_moving: bool) bool {
        const target_a: f32 = if (fast_moving) 0.55 else 1.0;
        if (!lg.init_done) {
            lg.init_done = true;
            lg.x = target_x;
            lg.y = target_y;
            lg.w = target_w;
            lg.alpha = target_a;
            return false;
        }
        const k_pos = 1.0 - @exp(-dt / 0.065);
        const k_a = 1.0 - @exp(-dt / 0.080);
        lg.x += (target_x - lg.x) * k_pos;
        lg.y += (target_y - lg.y) * k_pos;
        lg.w += (target_w - lg.w) * k_pos;
        lg.alpha += (target_a - lg.alpha) * k_a;
        const done = @abs(target_x - lg.x) < 0.35 and
            @abs(target_y - lg.y) < 0.35 and
            @abs(target_w - lg.w) < 0.35 and
            @abs(target_a - lg.alpha) < 0.01;
        if (done) {
            lg.x = target_x;
            lg.y = target_y;
            lg.w = target_w;
            lg.alpha = target_a;
            return false;
        }
        return true;
    }
};

pub fn easeOut(u: f32) f32 {
    const v = 1 - std.math.clamp(u, 0, 1);
    return 1 - v * v * v;
}

/// Move columns toward a rectangle (close: the card flies to its window).
pub fn toward(cols: []Column, r: Rect, k: f32) void {
    const n: f32 = @floatFromInt(cols.len - 1);
    for (cols, 0..) |*col, i| {
        const a = @as(f32, @floatFromInt(i)) / n;
        col.x += (r.x + r.w * a - col.x) * k;
        col.top += (r.y - col.top) * k;
        col.bot += (r.y + r.h - col.bot) * k;
    }
}

/// Corners: top left, top right, bottom right, bottom left.
pub fn corners(cols: []const Column) [4][2]f32 {
    const a = cols[0];
    const b = cols[cols.len - 1];
    return .{ .{ a.x, a.top }, .{ b.x, b.top }, .{ b.x, b.bot }, .{ a.x, a.bot } };
}

pub fn boundsOf(q: [4][2]f32) Rect {
    var lo = q[0];
    var hi = q[0];
    for (q[1..]) |p| for (0..2) |a| {
        lo[a] = @min(lo[a], p[a]);
        hi[a] = @max(hi[a], p[a]);
    };
    return .{ .x = lo[0], .y = lo[1], .w = hi[0] - lo[0], .h = hi[1] - lo[1] };
}

/// Point in a convex quadrilateral (either winding).
pub fn insideQuad(q: [4][2]f32, p: [2]f32) bool {
    var pos = false;
    var neg = false;
    for (0..4) |i| {
        const a = q[i];
        const b = q[(i + 1) % 4];
        const cross = (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]);
        if (cross > 0) pos = true;
        if (cross < 0) neg = true;
    }
    return !(pos and neg);
}

/// Union hit test of a card's resting quad and its hover-lifted quad so hovering
/// near the lower rim never flickers as the card elevates.
pub fn insideHoverUnion(rest_q: [4][2]f32, lift_y: f32, p: [2]f32) bool {
    if (insideQuad(rest_q, p)) return true;
    if (lift_y == 0) return false;
    var lifted = rest_q;
    for (&lifted) |*pt| pt[1] -= lift_y;
    return insideQuad(lifted, p);
}

/// 2D affine matrix mapping (0..w, 0..h) onto the card's full column span.
pub fn cardAffine(cols: []const Column, w: f32, h: f32) [6]f32 {
    if (cols.len < 2 or w <= 0 or h <= 0) return .{ 1, 0, 0, 1, 0, 0 };
    return stripTransform(cols[0], cols[cols.len - 1], w, h);
}

/// The affine transform that maps a strip (local 0..sw x 0..sh) onto the
/// columns l and r: x exact, y by the middle line and the mean height.
pub fn stripTransform(l: Column, r: Column, sw: f32, sh: f32) [6]f32 {
    const ml = (l.top + l.bot) / 2;
    const mr = (r.top + r.bot) / 2;
    const hm = ((l.bot - l.top) + (r.bot - r.top)) / 2;
    return .{ (r.x - l.x) / sw, (mr - ml) / sw, 0, hm / sh, l.x, ml - hm / 2 };
}

/// Draw a texture region (glyph page pixels) over the columns.
pub fn drawStrips(ui: *Ui, page: u32, src: Rect, cols: []const Column, alpha: f32, tone: f32) void {
    if (cols.len < 2 or src.w <= 0 or src.h <= 0) return;
    const n = cols.len - 1;
    const sw = src.w / @as(f32, @floatFromInt(n));
    for (0..n) |i| {
        const m = stripTransform(cols[i], cols[i + 1], sw, src.h);
        const quad = [1]zui.Quad{.{
            .dest = .{ .x = 0, .y = 0, .w = sw, .h = src.h },
            .source = .{ .x = src.x + sw * @as(f32, @floatFromInt(i)), .y = src.y, .w = sw, .h = src.h },
        }};
        ui.scene.push(0, .{ .transform = m, .alpha = alpha, .tone = .{ 1, tone } });
        ui.scene.item(0, .{ .glyphs = .{ .page = page, .quads = &quad, .color = .{ 1, 1, 1, 1 } } });
        ui.scene.pop();
    }
}

/// Draw a 1x1, 2x1, 1x2 or 2x2 multi-page high-resolution card texture over the
/// columns (up to 2044 x 2044 device pixels without modifying zui).
pub fn drawStripsTiled(
    ui: *Ui,
    pages: [4]?u32,
    page_cols: u8,
    page_rows: u8,
    size: [2]u32,
    tile: [2]u32,
    cols: []const Column,
    alpha: f32,
    tone: f32,
) void {
    if (page_cols <= 1 and page_rows <= 1) {
        if (pages[0]) |pg| drawStrips(ui, pg, .{ .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) }, cols, alpha, tone);
        return;
    }
    const n = cols.len - 1;
    const pc: usize = @max(1, @min(page_cols, 2));
    const pr: usize = @max(1, @min(page_rows, 2));
    const tw: f32 = @floatFromInt(tile[0]);
    const th: f32 = @floatFromInt(tile[1]);
    const total_h: f32 = @floatFromInt(size[1]);
    const per_col: usize = if (pc == 2) @max(1, n / 2) else n;
    const sw: f32 = tw / @as(f32, @floatFromInt(per_col));
    for (0..n) |i| {
        const cx: usize = if (pc == 2 and i >= per_col) 1 else 0;
        const i_local: usize = if (cx == 1) i - per_col else i;
        const sx = sw * @as(f32, @floatFromInt(i_local));
        const m = stripTransform(cols[i], cols[i + 1], sw, total_h);
        ui.scene.push(0, .{ .transform = m, .alpha = alpha, .tone = .{ 1, tone } });
        for (0..pr) |cy| {
            const pg = pages[cy * 2 + cx] orelse continue;
            const dy: f32 = if (cy == 0) 0 else th;
            const qh: f32 = if (cy == 0) @min(th, total_h) else @max(1, total_h - th);
            const quad = [1]zui.Quad{.{
                .dest = .{ .x = 0, .y = dy, .w = sw, .h = qh },
                .source = .{ .x = sx, .y = 0, .w = sw, .h = qh },
            }};
            ui.scene.item(0, .{ .glyphs = .{ .page = pg, .quads = &quad, .color = .{ 1, 1, 1, 1 } } });
        }
        ui.scene.pop();
    }
}

/// The reflection mirrors the lowest refl_depth of the card height. zui has no
/// alpha gradient for page quads, so thin bands with falling alpha make the fade:
/// alpha = refl_alpha * (1 - t)^2, 0 at the far edge. One band per refl_band_px.
pub const refl_depth: f32 = 0.18;
const refl_alpha: f32 = 0.20;
const refl_tone: f32 = 0.70;
const refl_band_px: f32 = 6.0;
const max_refl_bands: usize = 16;
const ReflBand = struct { v0: f32, v1: f32, alpha: f32 };

/// Band k of n (band 0 touches the card). The bands tile the depth without gaps.
fn reflBand(k: usize, n: usize) ReflBand {
    const kf: f32 = @floatFromInt(k);
    const nf: f32 = @floatFromInt(n);
    const fade = 1.0 - (kf + 0.5) / nf;
    const v1 = 1.0 - refl_depth * kf / nf;
    return .{ .v0 = v1 - refl_depth / nf, .v1 = v1, .alpha = refl_alpha * fade * fade };
}

fn reflBandCount(cols: []const Column) usize {
    const h = @max(cols[0].bot - cols[0].top, cols[cols.len - 1].bot - cols[cols.len - 1].top);
    const want: usize = @intFromFloat(@ceil(@max(0.0, h * refl_depth) / refl_band_px));
    return std.math.clamp(want, 2, max_refl_bands);
}

fn reflectionStride(cols_len: usize) usize {
    if (cols_len > 32) return 4;
    if (cols_len > 16) return 2;
    return 1;
}

/// Map a band (depth d0..d1) of strip l..r. Both band edges use the mean strip
/// height, so neighbor bands meet exactly. Negative Y scale mirrors vertically:
/// y_local = src_band_h (the card side) maps to the band top.
fn reflStripTransform(
    l: Column,
    r: Column,
    sw: f32,
    src_band_h: f32,
    d0: f32,
    d1: f32,
    gap_y: f32,
) ?[6]f32 {
    const h = (@max(1.0, l.bot - l.top) + @max(1.0, r.bot - r.top)) * 0.5;
    const hm = (d1 - d0) * h;
    if (hm <= 0.1) return null;
    const ml = l.bot + gap_y + d1 * h;
    const mr = r.bot + gap_y + d1 * h;
    return .{ (r.x - l.x) / sw, (mr - ml) / sw, 0, -hm / src_band_h, l.x, ml };
}

fn drawReflStrip(
    ui: *Ui,
    page: u32,
    l: Column,
    r: Column,
    src_x: f32,
    src_y: f32,
    sw: f32,
    src_band_h: f32,
    d0: f32,
    d1: f32,
    gap_y: f32,
    alpha: f32,
    tone: f32,
) void {
    if (sw <= 0.01 or src_band_h <= 0.01) return;
    const m = reflStripTransform(l, r, sw, src_band_h, d0, d1, gap_y) orelse return;
    const quad = [1]zui.Quad{.{
        .dest = .{ .x = 0, .y = 0, .w = sw, .h = src_band_h },
        .source = .{ .x = src_x, .y = src_y, .w = sw, .h = src_band_h },
    }};
    ui.scene.push(0, .{ .transform = m, .alpha = alpha, .tone = .{ 1, tone } });
    ui.scene.item(0, .{ .glyphs = .{ .page = page, .quads = &quad, .color = .{ 1, 1, 1, 1 } } });
    ui.scene.pop();
}

/// Draw a faded mirrored glass-floor reflection for a single-page or quadrant card
/// without allocating offscreen zui layers (uses Group.alpha + Group.tone + negative Y).
pub fn drawReflection(
    ui: *Ui,
    page: u32,
    src: Rect,
    cols: []const Column,
    alpha: f32,
    tone: f32,
    floor_boost_y: f32,
) void {
    if (cols.len < 2 or src.w <= 0 or src.h <= 0 or alpha < 0.01) return;
    const n = cols.len - 1;
    const nf: f32 = @floatFromInt(n);
    const stride = reflectionStride(cols.len);
    const lift_fade = 1.0 - 0.30 * std.math.clamp(floor_boost_y / HoverState.max_lift, 0.0, 1.0);
    const gap_y = 2.0 * floor_boost_y + 4.0;
    const bands = reflBandCount(cols);
    for (0..bands) |k| {
        const b = reflBand(k, bands);
        const ba = alpha * b.alpha * lift_fade;
        if (ba < 0.005) continue;
        const bt = tone * refl_tone;
        const d0 = 1.0 - b.v1;
        const d1 = 1.0 - b.v0;
        const src_y = src.y + b.v0 * src.h;
        const src_bh = @max(1.0, (b.v1 - b.v0) * src.h);
        var i: usize = 0;
        while (i < n) {
            const next = @min(n, i + stride);
            const sx = src.x + src.w * (@as(f32, @floatFromInt(i)) / nf);
            const sw = src.w * (@as(f32, @floatFromInt(next - i)) / nf);
            drawReflStrip(ui, page, cols[i], cols[next], sx, src_y, sw, src_bh, d0, d1, gap_y, ba, bt);
            i = next;
        }
    }
}

/// Draw a faded mirrored glass-floor reflection for a tiled (1x1 / 2x1 / 1x2 / 2x2) card.
pub fn drawReflectionTiled(
    ui: *Ui,
    pages: [4]?u32,
    page_cols: u8,
    page_rows: u8,
    size: [2]u32,
    tile: [2]u32,
    cols: []const Column,
    alpha: f32,
    tone: f32,
    floor_boost_y: f32,
) void {
    if (cols.len < 2 or size[0] == 0 or size[1] == 0 or alpha < 0.01) return;
    if (page_cols <= 1 and page_rows <= 1) {
        if (pages[0]) |pg| drawReflection(ui, pg, .{ .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) }, cols, alpha, tone, floor_boost_y);
        return;
    }
    const n = cols.len - 1;
    const pc: usize = @max(1, @min(page_cols, 2));
    const pr: usize = @max(1, @min(page_rows, 2));
    const tw: f32 = @floatFromInt(tile[0]);
    const th: f32 = @floatFromInt(tile[1]);
    const total_h: f32 = @floatFromInt(size[1]);
    const per_col: usize = if (pc == 2) @max(1, n / 2) else n;
    const stride = reflectionStride(cols.len);
    const lift_fade = 1.0 - 0.30 * std.math.clamp(floor_boost_y / HoverState.max_lift, 0.0, 1.0);
    const gap_y = 2.0 * floor_boost_y + 4.0;

    const bands = reflBandCount(cols);
    for (0..bands) |k| {
        const b = reflBand(k, bands);
        const ba = alpha * b.alpha * lift_fade;
        if (ba < 0.005) continue;
        const bt = tone * refl_tone;
        const d0 = 1.0 - b.v1;
        const d1 = 1.0 - b.v0;
        // Each band reads from the page row that holds its top edge.
        const src_y0 = b.v0 * total_h;
        const row_idx: usize = if (pr == 2 and src_y0 >= th) 1 else 0;
        const row_y: f32 = if (row_idx == 1) th else 0;
        const row_end: f32 = if (pr == 2 and row_idx == 0) th else total_h;
        const local_y = src_y0 - row_y;
        const src_bh = @max(1.0, @min(b.v1 * total_h, row_end) - src_y0);

        for (0..pc) |cx| {
            const pg = pages[row_idx * 2 + cx] orelse continue;
            const seg_start: usize = if (cx == 0) 0 else per_col;
            const seg_end: usize = if (cx == 0) per_col else n;
            const seg_n: f32 = @floatFromInt(@max(1, seg_end - seg_start));
            var i: usize = seg_start;
            while (i < seg_end) {
                const next = @min(seg_end, i + stride);
                const sx = tw * (@as(f32, @floatFromInt(i - seg_start)) / seg_n);
                const sw = tw * (@as(f32, @floatFromInt(next - i)) / seg_n);
                drawReflStrip(ui, pg, cols[i], cols[next], sx, local_y, sw, src_bh, d0, d1, gap_y, ba, bt);
                i = next;
            }
        }
    }
}

/// A line of this width from a to b (a rotated box).
pub fn line(ui: *Ui, a: [2]f32, b: [2]f32, width: f32, color: zui.Color) void {
    const dx = b[0] - a[0];
    const dy = b[1] - a[1];
    const len = @sqrt(dx * dx + dy * dy);
    if (len < 0.5) return;
    ui.push(0, .{ .transform = .{ dx / len, dy / len, -dy / len, dx / len, a[0], a[1] } });
    ui.box(0, .{ .x = -width / 2, .y = -width / 2, .w = len + width, .h = width }, width / 2, color);
    ui.pop();
}

/// The light outline of a card (also hides the small steps between strips).
pub fn outline(ui: *Ui, q: [4][2]f32, alpha: f32) void {
    const color = theme.rgb(0xFFFFFF, 0.42 * alpha);
    for (0..4) |i| line(ui, q[i], q[(i + 1) % 4], 1.2, color);
}

/// A soft shadow under a card: one blurred box under the projected outline.
pub fn shadow(ui: *Ui, q: [4][2]f32, alpha: f32) void {
    const b = boundsOf(q);
    const r = ui_mod.insetXY(b, b.w * 0.06, b.h * 0.05);
    ui.shadow(r, 12, theme.rgb(0, 0.45 * alpha), 36, 16);
}

/// Tilted trapezoid drop shadow matching the card's affine column span.
pub fn shadowCols(ui: *Ui, cols: []const Column, alpha: f32) void {
    if (cols.len < 2 or alpha < 0.01) return;
    const l = cols[0];
    const r = cols[cols.len - 1];
    const w = @max(1.0, @abs(r.x - l.x));
    const h = @max(1.0, ((l.bot - l.top) + (r.bot - r.top)) * 0.5);
    const m = cardAffine(cols, w, h);
    const box = ui_mod.insetXY(.{ .x = 0, .y = 0, .w = w, .h = h }, w * 0.05, h * 0.04);
    ui.push(0, .{ .transform = m });
    ui.shadow(box, 10, theme.rgb(0, 0.44 * alpha), 34, 14);
    ui.pop();
}

/// The desktop card texture (a sky gradient), premultiplied rgba8.
pub fn desktopPixels(out: []u8, w: u32, h: u32) void {
    const top = [3]f32{ 0x1E, 0x4C, 0x8F };
    const mid = [3]f32{ 0x3D, 0x7C, 0xC9 };
    const low = [3]f32{ 0x7F, 0xB6, 0xE6 };
    for (0..h) |y| for (0..w) |x| {
        const t = (@as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(h)) * 0.8 + @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(w)) * 0.2);
        const o = out[(y * w + x) * 4 ..][0..4];
        for (0..3) |k| {
            const v = if (t < 0.55) top[k] + (mid[k] - top[k]) * t / 0.55 else mid[k] + (low[k] - mid[k]) * (t - 0.55) / 0.45;
            o[k] = @intFromFloat(std.math.clamp(v, 0, 255));
        }
        o[3] = 255;
    };
}

test "front card is a trapezoid at the front place; the stack goes up and right" {
    const st = Stage.init(.{ 1920, 1080 }, .{ 1920, 1080 });
    var buf: [max_strips + 1]Column = undefined;
    const cols = st.columns(0, .{ 1920, 1080 }, &buf);
    const l = cols[0];
    const r = cols[cols.len - 1];
    // The right edge is farther: shorter.
    try std.testing.expect(r.bot - r.top < (l.bot - l.top) * 0.95);
    // Card height about 62 % of the output (at the center line).
    const c = st.project(st.center(0));
    try std.testing.expectApproxEqAbs(@as(f32, 0.40 * 1920), c[0], 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.57 * 1080), c[1], 0.5);
    const b = st.project(st.center(back_k));
    try std.testing.expectApproxEqAbs(back_at[0] * 1920, b[0], 0.5);
    try std.testing.expectApproxEqAbs(back_at[1] * 1080, b[1], 0.5);
    // Many strips for the front card, few for a far one.
    try std.testing.expect(cols.len - 1 >= 32);
    var far: [max_strips + 1]Column = undefined;
    try std.testing.expect(st.columns(7, .{ 1920, 1080 }, &far).len - 1 < 24);
    // Neighbor strips meet: the end of one strip is the start of the next
    // (x exact; the middle line within a pixel).
    for (0..cols.len - 2) |i| {
        const m0 = stripTransform(cols[i], cols[i + 1], 10, 100);
        const m1 = stripTransform(cols[i + 1], cols[i + 2], 10, 100);
        const end_x = m0[0] * 10 + m0[4];
        try std.testing.expectApproxEqAbs(m1[4], end_x, 1e-3);
        const end_top = m0[1] * 10 + m0[5];
        try std.testing.expectApproxEqAbs(m1[5], end_top, 1.0);
    }
}

test "leaving card goes down and toward the viewer" {
    const st = Stage.init(.{ 1920, 1080 }, .{ 1920, 1080 });
    const a = st.project(st.center(0));
    const b = st.project(st.center(-0.5));
    try std.testing.expect(b[1] > a[1]);
    try std.testing.expect(st.center(-0.5)[2] < st.center(0)[2]);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), look(-0.5, 5).alpha, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0), look(5, 5).alpha, 1e-5);
    try std.testing.expect(look(2, 5).tone < look(0, 5).tone);
}

test "spring reaches the target in about 220 ms without overshoot" {
    var sp: Spring = .{ .p = 0, .target = 1 };
    var t: f32 = 0;
    var top: f32 = 0;
    while (t < 0.22) : (t += 1.0 / 240.0) {
        sp.advance(1.0 / 240.0);
        top = @max(top, sp.p);
    }
    try std.testing.expect(sp.p > 0.98);
    try std.testing.expect(top <= 1.0001);
    var k: usize = 0;
    while (k < 240) : (k += 1) sp.advance(1.0 / 240.0);
    try std.testing.expect(sp.settled());
    // A new target while moving keeps the speed (no jump).
    var q: Spring = .{ .p = 0, .target = 1 };
    q.advance(0.05);
    const p0 = q.p;
    q.target += 1;
    try std.testing.expectEqual(p0, q.p);
    q.advance(1.0 / 240.0);
    try std.testing.expect(q.p > p0);
}

test "stack offsets wrap" {
    try std.testing.expectEqual(@as(f32, 0), offsetOf(1, 1, 4));
    try std.testing.expectEqual(@as(f32, 3), offsetOf(0, 1, 4));
    try std.testing.expectApproxEqAbs(@as(f32, -0.5), offsetOf(1, 1.5, 4), 1e-5);
    try std.testing.expectApproxEqAbs(offsetOf(2, 1, 4), offsetOf(2, 401, 4), 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), offsetOf(1, 0.4, 4), 1e-5);
}

test "quad hit test" {
    const q = [4][2]f32{ .{ 0, 10 }, .{ 100, 0 }, .{ 100, 80 }, .{ 0, 100 } };
    try std.testing.expect(insideQuad(q, .{ 50, 50 }));
    try std.testing.expect(!insideQuad(q, .{ 90, 0.5 }));
    try std.testing.expect(insideQuad(q, .{ 95, 5 }));
    try std.testing.expect(!insideQuad(q, .{ 120, 50 }));
}

test "cover_flow floor alignment and left/right symmetry" {
    const st = Stage.initWithPreset(.{ 1920, 1080 }, .{ 1920, 1080 }, 8, .cover_flow);
    var c0_big: [max_strips + 1]Column = undefined;
    var c0_small: [max_strips + 1]Column = undefined;
    const big = st.columnsFor(0, .{ 1920, 1080 }, 0, &c0_big);
    const small = st.columnsFor(0, .{ 800, 500 }, 0, &c0_small);
    // Center card stands flat and bottom-aligned on floor_y (~80% down screen).
    try std.testing.expectApproxEqAbs(big[0].bot - big[0].top, big[big.len - 1].bot - big[big.len - 1].top, 1e-2);
    try std.testing.expectApproxEqAbs(@as(f32, 0.80 * 1080), big[0].bot, 1.0);
    try std.testing.expectApproxEqAbs(big[0].bot, small[0].bot, 1e-2);
    // Left (-1) and right (+1) side cards mirror cleanly across screen center.
    var c_neg: [max_strips + 1]Column = undefined;
    var c_pos: [max_strips + 1]Column = undefined;
    const neg = st.columnsFor(-1, .{ 1920, 1080 }, 0, &c_neg);
    const pos = st.columnsFor(1, .{ 1920, 1080 }, 0, &c_pos);
    try std.testing.expectApproxEqAbs(neg[0].x + pos[pos.len - 1].x, 1920, 0.5);
    try std.testing.expectApproxEqAbs(neg[neg.len - 1].x + pos[0].x, 1920, 0.5);
    try std.testing.expectApproxEqAbs(neg[0].bot - neg[0].top, pos[pos.len - 1].bot - pos[pos.len - 1].top, 0.5);
    // Symmetric lookFor fade.
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), lookFor(st, 0, 8).alpha, 1e-5);
    try std.testing.expectApproxEqAbs(lookFor(st, -2, 8).tone, lookFor(st, 2, 8).tone, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), lookFor(st, 5.0, 8).alpha, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), lookFor(st, -5.0, 8).alpha, 1e-5);
}

test "offsetSigned wraps symmetrically for Cover Flow" {
    try std.testing.expectEqual(@as(f32, 0), offsetSigned(0, 0, 1));
    try std.testing.expectApproxEqAbs(@as(f32, -1), offsetSigned(0, 1, 3), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1), offsetSigned(2, 1, 3), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, -4), offsetSigned(0, 4, 10), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 5), offsetSigned(9, 4, 10), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, -0.2), offsetSigned(0, 0.2, 2), 1e-5);
}

test "fling decays and hands off velocity-matched to spring" {
    var fl: Fling = .{};
    var sp: Spring = .{};
    fl.launch(1.0, 8.0);
    var steps: usize = 0;
    while (fl.advance(1.0 / 120.0, true, &sp)) : (steps += 1) {
        if (steps > 240) break;
    }
    try std.testing.expect(!fl.active);
    try std.testing.expect(sp.p > 1.8);
    try std.testing.expect(sp.v > 0);
    try std.testing.expectApproxEqAbs(@round(sp.target), sp.target, 1e-5);
    // Spring settles cleanly to target.
    for (0..240) |_| sp.advance(1.0 / 120.0);
    try std.testing.expect(sp.settled());
    // Free-coast mode (snap = false) settles without rounding.
    fl.launch(0.3, 1.0);
    while (fl.advance(1.0 / 120.0, false, &sp)) {}
    try std.testing.expect(!fl.active);
    try std.testing.expectEqual(@as(f32, 0), sp.v);
}

test "hover state lifts and insideHoverUnion prevents flicker" {
    var hs: HoverState = .{};
    var animating = true;
    for (0..60) |_| animating = hs.advance(1.0 / 60.0, 2, false, true);
    try std.testing.expect(!animating);
    try std.testing.expectEqual(@as(?usize, 2), hs.index);
    try std.testing.expectApproxEqAbs(HoverState.max_lift, hs.lift, 0.15);
    // Moving lowers the card back down.
    for (0..60) |_| animating = hs.advance(1.0 / 60.0, 2, true, true);
    try std.testing.expect(!animating);
    try std.testing.expectEqual(@as(?usize, null), hs.index);
    try std.testing.expectEqual(@as(f32, 0), hs.lift);

    const rest = [4][2]f32{ .{ 100, 200 }, .{ 300, 200 }, .{ 300, 400 }, .{ 100, 400 } };
    try std.testing.expect(insideHoverUnion(rest, 18, .{ 200, 395 })); // inside resting bottom
    try std.testing.expect(insideHoverUnion(rest, 18, .{ 200, 186 })); // inside lifted top
    try std.testing.expect(!insideHoverUnion(rest, 18, .{ 200, 175 })); // outside both
}

test "reflection bands tile the depth and fade to transparent" {
    const cols = [_]Column{
        .{ .x = 0, .top = 0, .bot = 600 },
        .{ .x = 100, .top = 10, .bot = 590 },
    };
    const n = reflBandCount(&cols);
    try std.testing.expect(n >= 2 and n <= max_refl_bands);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), reflBand(0, n).v1, 1e-5);
    try std.testing.expectApproxEqAbs(1.0 - refl_depth, reflBand(n - 1, n).v0, 1e-5);
    for (1..n) |k| {
        try std.testing.expectApproxEqAbs(reflBand(k - 1, n).v0, reflBand(k, n).v1, 1e-5);
        try std.testing.expect(reflBand(k, n).alpha < reflBand(k - 1, n).alpha);
    }
    try std.testing.expect(reflBand(n - 1, n).alpha < 0.01 * refl_alpha);
    // Neighbor bands meet on screen: the near edge of band k is the far edge of band k - 1.
    const a = reflBand(0, n);
    const b = reflBand(1, n);
    const ma = reflStripTransform(cols[0], cols[1], 100, 10, 1 - a.v1, 1 - a.v0, 4).?;
    const mb = reflStripTransform(cols[0], cols[1], 100, 10, 1 - b.v1, 1 - b.v0, 4).?;
    try std.testing.expectApproxEqAbs(ma[5], mb[3] * 10 + mb[5], 1e-3);
    // The near edge of band 0 touches the card bottom plus the gap.
    try std.testing.expectApproxEqAbs(@as(f32, 604), ma[3] * 10 + ma[5], 1e-3);
}
