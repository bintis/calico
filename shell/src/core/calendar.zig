// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
const std = @import("std");

pub const Date = struct { year: i32, month: u8, day: u8 };

pub fn daysFromCivil(d: Date) i64 {
    const y: i64 = if (d.month <= 2) d.year - 1 else d.year;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const m: i64 = d.month;
    const mp = if (m > 2) m - 3 else m + 9;
    const doy = @divFloor(153 * mp + 2, 5) + d.day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

pub fn weekdayMonday0(d: Date) u8 {
    return @intCast(@mod(daysFromCivil(d) + 3, 7));
}

pub fn daysInMonth(year: i32, month: u8) u8 {
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        else => if (@mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0)) 29 else 28,
    };
}

pub const Month = struct {
    year: i32,
    month: u8,
    first: u8,
    days: u8,

    pub fn of(year: i32, month: u8) Month {
        return .{
            .year = year,
            .month = month,
            .first = weekdayMonday0(.{ .year = year, .month = month, .day = 1 }),
            .days = daysInMonth(year, month),
        };
    }

    pub fn shift(m: Month, delta: i32) Month {
        const index = m.year * 12 + (m.month - 1) + delta;
        return of(@divFloor(index, 12), @intCast(@mod(index, 12) + 1));
    }

    pub fn cell(m: Month, day: u8) [2]u8 {
        const at = m.first + day - 1;
        return .{ at % 7, at / 7 };
    }
};

const i18n = @import("i18n.zig");

const sun0_keys = .{ "sun", "mon", "tue", "wed", "thu", "fri", "sat" };

/// The calendar column header of a weekday (Monday = 0): "一", "月", "Mo".
pub fn weekdayMin(monday0: usize) []const u8 {
    return pick("core.weekday_min.", (monday0 + 1) % 7);
}

/// The short weekday name (Sunday = 0): "周三", "水", "Wed".
pub fn weekdayShortSun0(sunday0: usize) []const u8 {
    return pick("core.weekday.", sunday0 % 7);
}

/// The short weekday name (Monday = 0).
pub fn weekdayShort(monday0: usize) []const u8 {
    return pick("core.weekday.", (monday0 + 1) % 7);
}

/// The full weekday name (Monday = 0): "星期三", "水曜日", "Wednesday".
pub fn weekdayLong(monday0: usize) []const u8 {
    return pick("core.weekday_long.", (monday0 + 1) % 7);
}

/// The month in dates: "Dec" in English, "12" in Chinese.
pub fn monthShort(month: u8) []const u8 {
    return monthPick("core.month.", month);
}

/// The month in a month title: "December" in English, "12" otherwise.
pub fn monthLong(month: u8) []const u8 {
    return monthPick("core.month_long.", month);
}

fn pick(comptime prefix: []const u8, sunday0: usize) []const u8 {
    inline for (sun0_keys, 0..) |k, i| if (i == sunday0) return i18n.t(prefix ++ k);
    unreachable;
}

fn monthPick(comptime prefix: []const u8, month: u8) []const u8 {
    inline for (1..13) |m| if (m == month) return i18n.t(prefix ++ std.fmt.comptimePrint(
        "{d}",
        .{m},
    ));
    return "?";
}

test "known weekdays" {
    try std.testing.expectEqual(@as(u8, 2), weekdayMonday0(.{ .year = 2026, .month = 12, .day = 2 }));
    try std.testing.expectEqual(@as(u8, 3), weekdayMonday0(.{ .year = 1970, .month = 1, .day = 1 }));
    try std.testing.expectEqual(@as(u8, 29), daysInMonth(2024, 2));
    try std.testing.expectEqual(@as(u8, 28), daysInMonth(2100, 2));
}

test "month grid and shifting" {
    const m = Month.of(2026, 12);
    try std.testing.expectEqual(@as(u8, 1), m.first);
    try std.testing.expectEqual([2]u8{ 2, 0 }, m.cell(2));
    const next = m.shift(1);
    try std.testing.expectEqual(@as(i32, 2027), next.year);
    try std.testing.expectEqual(@as(u8, 1), next.month);
    try std.testing.expectEqual(@as(u8, 11), m.shift(-1).month);
}
