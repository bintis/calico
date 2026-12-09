// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The virtual-list math of zui-kit (layout/list.zig), cut to the uniform-row
//! case of this window: a single column of fixed-pitch rows. Given the row
//! count and the row pitch, `visible` answers which rows the viewport covers
//! and `start` answers the y offset of one row. The renderer draws only this
//! window of rows; the cost of a frame does not grow with the length of the
//! list.
const std = @import("std");

pub const Geometry = struct {
    pitch: f32 = 0,
    total: u64 = 0,
    extent: f32 = 0,
};

/// The geometry of a uniform list of `total` rows with the pitch `row_h`.
pub fn geometry(total: u64, row_h: f32) Geometry {
    if (row_h <= 0 or total == 0) return .{ .pitch = @max(1, row_h), .total = total };
    return .{
        .pitch = row_h,
        .total = total,
        .extent = @as(f32, @floatFromInt(total)) * row_h,
    };
}

/// The y offset of `index` inside the list content.
pub fn start(g: Geometry, index: u64) f32 {
    return @as(f32, @floatFromInt(@min(index, g.total))) * g.pitch;
}

/// The half-open row range [first, last) the offsets [from, to) cover.
/// The range never leaves the list.
pub fn visible(g: Geometry, from: f32, to: f32) [2]u64 {
    if (g.pitch <= 0 or g.total == 0) return .{ 0, 0 };
    const first: u64 = @intFromFloat(@floor(@max(0, from) / g.pitch));
    const last: u64 = @intFromFloat(@ceil(@max(0, to) / g.pitch));
    return .{ @min(first, g.total), @min(last, g.total) };
}

test "the visible range follows the offsets and stays inside the list" {
    const g = geometry(100, 30);
    try std.testing.expectEqual(@as(f32, 3000), g.extent);
    try std.testing.expectEqual([2]u64{ 0, 4 }, visible(g, 0, 100));
    try std.testing.expectEqual([2]u64{ 1, 3 }, visible(g, 35, 70));
    try std.testing.expectEqual([2]u64{ 0, 1 }, visible(g, -50, 10));
    try std.testing.expectEqual([2]u64{ 0, 100 }, visible(g, 0, 100000));
    try std.testing.expectEqual([2]u64{ 0, 0 }, visible(.{}, 0, 100));
    try std.testing.expectEqual(@as(f32, 90), start(g, 3));
    try std.testing.expectEqual(@as(f32, 3000), start(g, 100));
}
