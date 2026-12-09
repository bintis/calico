// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Virtual list geometry, Fenwick-tree variable-height cache, and smooth
//! viewport scrolling (extracted from zui-kit's layout/list.zig without
//! pulling in the full toolkit).
const std = @import("std");
const config = @import("../core/config.zig");
const ui_mod = @import("ui.zig");
const Rect = ui_mod.Rect;

/// Smooth scroll decay time constant tuned so a typical wheel/page step
/// settles within ~200 ms.
pub const scroll_tau_ms: f32 = 45;

pub const Spec = struct {
    total: u64 = 0,
    estimate: f32 = 0,
    rows: u32 = 0,
    per_row: u32 = 0,
};

pub const Geometry = struct {
    cols: u64 = 1,
    pitch: f32 = 0,
    total: u64 = 0,
    extent: f32 = 0,
    cell: f32 = 0,
    gap_x: f32 = 0,
    gap_y: f32 = 0,

    pub fn itemRect(g: Geometry, origin_x: f32, origin_y: f32, index: u64) Rect {
        const col: f32 = @floatFromInt(index % g.cols);
        const row: f32 = @floatFromInt(index / g.cols);
        const w = if (g.cell > 0) g.cell else 0;
        const h = @max(0, g.pitch - g.gap_y);
        return .{
            .x = origin_x + col * (w + g.gap_x),
            .y = origin_y + row * g.pitch,
            .w = w,
            .h = h,
        };
    }
};

pub const Fit = struct {
    gap: [2]f32 = .{ 0, 0 },
    main: f32 = 0,
    cross: f32 = 0,
    room: f32 = 0,
    wrap: bool = false,
    grow: bool = false,
};

/// Compute virtual grid/list geometry (columns, pitch, extent, cell width).
pub fn geometry(sp: Spec, fit: Fit) Geometry {
    var cols: u64 = 1;
    var cell = fit.cross;
    if (fit.wrap and fit.cross > 0) {
        const room = fit.room + fit.gap[0];
        const fits: u64 = @intFromFloat(@max(0, @floor(room / (fit.cross + fit.gap[0]))));
        cols = if (sp.per_row > 0) sp.per_row else @max(1, fits);
        const spaces: f32 = @floatFromInt(cols - 1);
        const share = (fit.room - fit.gap[0] * spaces) / @as(f32, @floatFromInt(cols));
        if (fit.grow or sp.per_row > 0) cell = share;
    }
    const total = if (sp.rows > 0) @min(sp.total, @as(u64, sp.rows) * cols) else sp.total;
    const pitch = (if (fit.main > 0) fit.main else sp.estimate) + fit.gap[1];
    const lines: f32 = @floatFromInt((total + cols - 1) / cols);
    const extent = if (lines == 0) 0 else lines * pitch - fit.gap[1];
    return .{
        .cols = cols,
        .pitch = pitch,
        .total = total,
        .extent = extent,
        .cell = cell,
        .gap_x = fit.gap[0],
        .gap_y = fit.gap[1],
    };
}

/// Top offset of item `index` inside the virtual list.
pub fn start(g: Geometry, index: u64) f32 {
    return @as(f32, @floatFromInt(index / g.cols)) * g.pitch;
}

/// Half-open visible index range `[first, end)` intersecting `[from, to]`.
pub fn visible(g: Geometry, from: f32, to: f32) [2]u64 {
    if (g.pitch <= 0 or g.total == 0) return .{ 0, 0 };
    const first: u64 = @intFromFloat(@floor(@max(0, from) / g.pitch));
    const last: u64 = @intFromFloat(@ceil(@max(0, to) / g.pitch));
    return .{ @min(first * g.cols, g.total), @min(last * g.cols, g.total) };
}

/// Visible index range expanded by `overscan_rows` rows before and after.
pub fn visibleOverscan(g: Geometry, from: f32, to: f32, overscan_rows: u64) [2]usize {
    const pad = @as(f32, @floatFromInt(overscan_rows)) * g.pitch;
    const r = visible(g, from - pad, to + pad);
    return .{ @intCast(r[0]), @intCast(r[1]) };
}

/// Variable-height Fenwick-tree (BIT) prefix sum cache for O(log n) virtual
/// list indexing and window queries.
pub const HeightCache = struct {
    count: usize = 0,
    default_pitch: f32 = 0,
    gap: f32 = 0,
    heights: []f32 = &.{},
    bit: []f64 = &.{},

    pub fn deinit(self: *HeightCache, gpa: std.mem.Allocator) void {
        if (self.heights.len != 0) gpa.free(self.heights);
        if (self.bit.len != 0) gpa.free(self.bit);
        self.* = .{};
    }

    pub fn reset(
        self: *HeightCache,
        gpa: std.mem.Allocator,
        total: u64,
        pitch: f32,
        gap: f32,
    ) void {
        const n: usize = @intCast(@min(total, 1_000_000));
        if (n == self.count and pitch == self.default_pitch and gap == self.gap) return;
        if (n > self.heights.len) {
            const nh = gpa.alloc(f32, n) catch {
                self.count = 0;
                return;
            };
            const nb = gpa.alloc(f64, n + 1) catch {
                gpa.free(nh);
                self.count = 0;
                return;
            };
            if (self.heights.len != 0) gpa.free(self.heights);
            if (self.bit.len != 0) gpa.free(self.bit);
            self.heights = nh;
            self.bit = nb;
        }
        self.count = n;
        self.default_pitch = pitch;
        self.gap = gap;
        @memset(self.heights[0..n], -1);
        @memset(self.bit[0 .. n + 1], 0);
    }

    pub fn setHeight(self: *HeightCache, index: u64, h: f32) void {
        if (index >= self.count) return;
        const i: usize = @intCast(index);
        const wanted = @max(0, h) + self.gap;
        const prev: f64 = if (self.heights[i] >= 0) self.heights[i] else self.default_pitch;
        if (@abs(wanted - prev) < 0.01) {
            self.heights[i] = wanted;
            return;
        }
        self.heights[i] = wanted;
        const delta: f64 = @as(f64, wanted) - prev;
        var k: usize = i + 1;
        while (k <= self.count) : (k += k & (~k +% 1)) self.bit[k] += delta;
    }

    pub fn prefix(self: *const HeightCache, index: u64) f32 {
        const n: usize = @intCast(@min(index, self.count));
        var sum: f64 = @as(f64, @floatFromInt(n)) * self.default_pitch;
        var k: usize = n;
        while (k > 0) : (k -= k & (~k +% 1)) sum += self.bit[k];
        return @floatCast(@max(0, sum));
    }

    pub fn totalExtent(self: *const HeightCache) f32 {
        if (self.count == 0) return 0;
        return @max(0, self.prefix(self.count) - self.gap);
    }

    pub fn indexAt(self: *const HeightCache, offset: f32) u64 {
        if (self.count == 0 or offset <= 0) return 0;
        var lo: usize = 0;
        var hi: usize = self.count;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.prefix(mid + 1) <= offset) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    pub fn visible(self: *const HeightCache, from: f32, to: f32) [2]u64 {
        if (self.count == 0 or to <= 0) return .{ 0, 0 };
        const first = self.indexAt(from);
        const last = @min(self.indexAt(to) + 1, self.count);
        return .{ @min(first, self.count), @max(first, last) };
    }
};

/// Smooth 200ms eased scroll state + scrollbar drag helper shared by
/// virtualized lists and panels.
pub const SmoothScroll = struct {
    pos: f32 = 0,
    target: f32 = 0,
    extent: f32 = 0,
    last_ns: u64 = 0,
    sbar: ui_mod.ScrollDrag = .{},

    pub fn reset(sc: *SmoothScroll) void {
        sc.pos = 0;
        sc.target = 0;
        sc.extent = 0;
        sc.last_ns = 0;
        sc.sbar = .{};
    }

    pub fn maxScroll(sc: *const SmoothScroll, view_h: f32) f32 {
        return @max(0, sc.extent - @max(1, view_h));
    }

    pub fn clamp(sc: *SmoothScroll, view_h: f32) bool {
        const lim = sc.maxScroll(view_h);
        const nt = std.math.clamp(sc.target, 0, lim);
        const np = std.math.clamp(sc.pos, 0, lim);
        const changed = nt != sc.target or np != sc.pos;
        sc.target = nt;
        sc.pos = np;
        return changed;
    }

    pub fn scrollBy(sc: *SmoothScroll, dy: f32, view_h: f32) bool {
        const lim = sc.maxScroll(view_h);
        const next = std.math.clamp(sc.target + dy, 0, lim);
        const pos_clamped = std.math.clamp(sc.pos, 0, lim);
        if (next == sc.target and pos_clamped == sc.pos) return false;
        sc.target = next;
        sc.pos = if (config.animOn()) pos_clamped else next;
        return true;
    }

    pub fn ensureVisible(sc: *SmoothScroll, item_top: f32, item_bot: f32, view_h: f32) void {
        const lim = sc.maxScroll(view_h);
        sc.target = std.math.clamp(sc.target, 0, lim);
        if (item_top < sc.target) sc.target = item_top;
        if (item_bot > sc.target + view_h) sc.target = @min(lim, item_bot - view_h);
        if (!config.animOn()) sc.pos = sc.target;
    }

    pub fn drag(
        sc: *SmoothScroll,
        start_drag: bool,
        bar_y: f32,
        bar_h: f32,
        pointer_y: f32,
    ) bool {
        const next = sc.sbar.drag(start_drag, bar_y, bar_h, sc.extent, sc.pos, pointer_y);
        if (next == sc.pos and next == sc.target and !start_drag) return false;
        sc.pos = next;
        sc.target = next;
        return true;
    }

    /// Advance animated scroll position toward `target`. Returns true while
    /// still moving so the caller can keep scheduling frames.
    pub fn step(sc: *SmoothScroll, now_ns: u64, view_h: f32) bool {
        _ = sc.clamp(view_h);
        if (!config.animOn() or sc.sbar.active) {
            sc.pos = sc.target;
            sc.last_ns = now_ns;
            return false;
        }
        if (sc.pos == sc.target) {
            sc.last_ns = now_ns;
            return false;
        }
        const dt = ui_mod.frameMs(now_ns, &sc.last_ns);
        sc.pos = ui_mod.approach(sc.pos, sc.target, dt, scroll_tau_ms);
        return sc.pos != sc.target;
    }
};

test "geometry and visible compute fixed-pitch and wrapping grid windows in O(1)" {
    const g = geometry(
        .{ .total = 100, .rows = 10 },
        .{ .gap = .{ 4, 4 }, .main = 30, .room = 500 },
    );
    try std.testing.expectEqual(@as(u64, 1), g.cols);
    try std.testing.expectEqual(@as(u64, 10), g.total);
    try std.testing.expectEqual(@as(f32, 34), g.pitch);
    try std.testing.expectEqual(@as(f32, 336), g.extent);
    try std.testing.expectEqual(@as(f32, 102), start(g, 3));
    try std.testing.expectEqual([2]u64{ 1, 3 }, visible(g, 35, 70));

    const grid = geometry(
        .{ .total = 100 },
        .{ .gap = .{ 10, 20 }, .main = 40, .cross = 100, .room = 350, .wrap = true, .grow = true },
    );
    try std.testing.expectEqual(@as(u64, 3), grid.cols);
    try std.testing.expectEqual(@as(f32, 110), grid.cell);
    try std.testing.expectEqual([2]usize{ 0, 9 }, visibleOverscan(grid, 0, 100, 1));
}

test "HeightCache tracks variable heights, prefix sums, and visible windows in O(log n)" {
    var hc: HeightCache = .{};
    defer hc.deinit(std.testing.allocator);
    hc.reset(std.testing.allocator, 1000, 44, 4);
    try std.testing.expectApproxEqAbs(@as(f32, 0), hc.prefix(0), 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 440), hc.prefix(10), 0.01);
    hc.setHeight(2, 120);
    hc.setHeight(5, 200);
    try std.testing.expectApproxEqAbs(@as(f32, 88), hc.prefix(2), 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 88 + 124), hc.prefix(3), 0.01);
    try std.testing.expectEqual(@as(u64, 2), hc.indexAt(150));
    try std.testing.expectEqual(@as(u64, 5), hc.indexAt(400));
    try std.testing.expectEqual([2]u64{ 2, 6 }, hc.visible(100, 450));
    try std.testing.expectApproxEqAbs(@as(f32, 1000 * 44 + 80 + 160 - 4), hc.totalExtent(), 0.1);
    // Repeated zero-height measurements with zero gap must stay idempotent.
    hc.reset(std.testing.allocator, 4, 40, 0);
    hc.setHeight(1, 0);
    hc.setHeight(1, 0);
    try std.testing.expectApproxEqAbs(@as(f32, 120), hc.totalExtent(), 0.01);
}

test "SmoothScroll eases toward target and snaps when animations disabled" {
    const prev_anim = config.animations;
    const prev_rm = config.reduce_motion;
    defer {
        config.animations = prev_anim;
        config.reduce_motion = prev_rm;
    }
    config.animations = true;
    config.reduce_motion = false;
    var sc: SmoothScroll = .{ .extent = 1000 };
    try std.testing.expect(sc.scrollBy(200, 400));
    try std.testing.expectEqual(@as(f32, 200), sc.target);
    try std.testing.expectEqual(@as(f32, 0), sc.pos);
    var now: u64 = 1000 * std.time.ns_per_ms;
    var steps: usize = 0;
    while (sc.step(now, 400) and steps < 60) : (steps += 1) {
        now += 16 * std.time.ns_per_ms;
    }
    try std.testing.expectEqual(@as(f32, 200), sc.pos);
    try std.testing.expect(steps >= 4 and steps <= 30);

    config.animations = false;
    try std.testing.expect(sc.scrollBy(120, 400));
    try std.testing.expectEqual(@as(f32, 320), sc.pos);
}
