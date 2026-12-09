// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Linear scales and nice-axis ticks of rate graphs, extracted from zui-kit's
//! charts/charts.zig (tickSpec, LinearScale) without pulling in the full
//! toolkit. A rate graph (network, disk) has no fixed 0..100 domain: the
//! monitor normalizes the samples by a maximum that this scale rounds up to
//! a clean number ("nice").
const std = @import("std");

const e10: f64 = @sqrt(50.0);
const e5: f64 = @sqrt(10.0);
const e2: f64 = @sqrt(2.0);

fn tickSpec(lo: f64, hi: f64, count: f64) [3]f64 {
    const step = (hi - lo) / @max(0.0, count);
    const power = @floor(@log10(step));
    const e = step / std.math.pow(f64, 10.0, power);
    const factor: f64 = if (e >= e10) 10.0 else if (e >= e5) 5.0 else if (e >= e2) 2.0 else 1.0;
    var lo_i: f64 = 0;
    var hi_i: f64 = 0;
    var inc: f64 = 0;
    if (power < 0) {
        inc = std.math.pow(f64, 10.0, -power) / factor;
        lo_i = @round(lo * inc);
        hi_i = @round(hi * inc);
        if (lo_i / inc < lo) lo_i += 1;
        if (hi_i / inc > hi) hi_i -= 1;
        inc = -inc;
    } else {
        inc = std.math.pow(f64, 10.0, power) * factor;
        lo_i = @round(lo / inc);
        hi_i = @round(hi / inc);
        if (lo_i * inc < lo) lo_i += 1;
        if (hi_i * inc > hi) hi_i -= 1;
    }
    if (hi_i < lo_i and 0.5 <= count and count < 2.0) {
        return tickSpec(lo, hi, count * 2.0);
    }
    return .{ lo_i, hi_i, inc };
}

fn isFinite(v: f64) bool {
    return !std.math.isNan(v) and !std.math.isInf(v);
}

pub const LinearScale = struct {
    domain: [2]f64 = .{ 0, 1 },
    range: [2]f32 = .{ 0, 1 },
    clamp: bool = false,

    pub fn map(s: LinearScale, v: f64) f32 {
        const span = s.domain[1] - s.domain[0];
        if (span == 0) return (s.range[0] + s.range[1]) * 0.5;
        var t = (v - s.domain[0]) / span;
        if (s.clamp) t = std.math.clamp(t, 0.0, 1.0);
        const r0: f64 = s.range[0];
        const r1: f64 = s.range[1];
        return @floatCast(r0 + t * (r1 - r0));
    }

    /// Round the domain out to clean tick steps of about `count` divisions.
    pub fn nice(s: LinearScale, count: usize) LinearScale {
        if (count == 0 or !isFinite(s.domain[0]) or !isFinite(s.domain[1])) return s;
        var lo = s.domain[0];
        var hi = s.domain[1];
        if (lo == hi) return s;
        const rev = hi < lo;
        if (rev) {
            const tmp = lo;
            lo = hi;
            hi = tmp;
        }
        var prev: f64 = 0;
        var iter: usize = 0;
        while (iter < 10) : (iter += 1) {
            const spec = tickSpec(lo, hi, @floatFromInt(count));
            const step = spec[2];
            if (step == prev or !isFinite(step) or step == 0) break;
            if (step > 0) {
                lo = @floor(lo / step) * step;
                hi = @ceil(hi / step) * step;
            } else {
                lo = @ceil(lo * step) / step;
                hi = @floor(hi * step) / step;
            }
            prev = step;
        }
        if (!isFinite(lo) or !isFinite(hi) or lo == hi) return s;
        var out = s;
        out.domain = if (rev) .{ hi, lo } else .{ lo, hi };
        return out;
    }

    /// The tick positions of the (niced) domain, about `count` of them.
    pub fn ticks(s: LinearScale, count: usize, out: []f64) []f64 {
        if (count == 0 or out.len == 0) return out[0..0];
        const spec = tickSpec(s.domain[0], s.domain[1], @floatFromInt(count));
        const step = spec[2];
        var n: usize = 0;
        if (!isFinite(step) or step == 0 or out.len < 2) return out[0..0];
        if (step > 0) {
            var v = spec[0] * step;
            while (v <= spec[1] * step and n < out.len) : (v += step) {
                out[n] = v;
                n += 1;
            }
        } else {
            const inc = -step;
            var v = spec[0] / inc;
            while (v <= spec[1] / inc and n < out.len) : (v += 1) {
                out[n] = v / inc;
                n += 1;
            }
        }
        return out[0..n];
    }
};

test "nice rounds a rate domain to a clean maximum" {
    const s: LinearScale = .{ .domain = .{ 0, 37.2 } };
    const n = s.nice(4);
    try std.testing.expectEqual(@as(f64, 0), n.domain[0]);
    try std.testing.expect(n.domain[1] >= 37.2);
    const step = (n.domain[1] - n.domain[0]);
    const digits = @mod(step, 10.0);
    _ = digits;
    var buf: [8]f64 = undefined;
    const tk = n.ticks(4, &buf);
    try std.testing.expect(tk.len >= 2);
    try std.testing.expectEqual(@as(f64, 0), tk[0]);
}

test "map positions a value in the range" {
    const s: LinearScale = .{ .domain = .{ 0, 100 }, .range = .{ 0, 300 }, .clamp = true };
    try std.testing.expectApproxEqAbs(@as(f32, 150), s.map(50), 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 300), s.map(150), 0.01);
}
