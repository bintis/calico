// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The scale of the rate graphs (disk, network). A rate has no fixed maximum,
//! so the graph uses the next clean number above the highest sample.
const std = @import("std");

/// The smallest scale: an idle network draws a flat line, not noise.
pub const min_rate: f64 = 100 * 1024;

/// The next value of 1, 2, 5, 10, ... 500 KB, MB or GB above `peak` bytes.
pub fn niceRate(peak: f64) f64 {
    if (!std.math.isFinite(peak) or peak <= min_rate) return min_rate;
    var unit: f64 = 1024;
    while (unit < 1 << 50) : (unit *= 1024) {
        for ([_]f64{ 1, 2, 5, 10, 20, 50, 100, 200, 500 }) |k| {
            if (k * unit >= peak) return k * unit;
        }
    }
    return peak;
}

test "niceRate gives a clean maximum above the peak" {
    try std.testing.expectEqual(min_rate, niceRate(0));
    try std.testing.expectEqual(@as(f64, 200 * 1024), niceRate(101 * 1024));
    try std.testing.expectEqual(@as(f64, 1024 * 1024), niceRate(700 * 1024));
    try std.testing.expectEqual(@as(f64, 50 * 1024 * 1024), niceRate(37 * 1024 * 1024));
}
