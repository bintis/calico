// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Local time and the clock text of the bar, in the UI language (core/i18n.zig).
//! Examples: "12月2日 周三 11:20", "12月2日(水) 11:20", "Wed, Dec 2 11:20".
const std = @import("std");
const c = @import("c");
const i18n = @import("i18n.zig");
const calendar = @import("calendar.zig");

pub const Local = struct { year: i32 = 2026, month: u8, day: u8, weekday: u8, hour: u8, minute: u8, second: u8 = 0 };

/// The glyphs that the clock text can contain in the current language
/// (warmed up before the first minute tick).
pub fn glyphs() []const u8 {
    return i18n.t("core.clock.glyphs");
}

pub fn local(realtime_s: i64) Local {
    var t: c.time_t = @intCast(realtime_s);
    var tm: c.struct_tm = undefined;
    _ = c.localtime_r(&t, &tm);
    return .{
        .year = @intCast(tm.tm_year + 1900),
        .month = @intCast(tm.tm_mon + 1),
        .day = @intCast(tm.tm_mday),
        .weekday = @intCast(tm.tm_wday),
        .hour = @intCast(tm.tm_hour),
        .minute = @intCast(tm.tm_min),
        .second = @intCast(@min(tm.tm_sec, 59)),
    };
}

/// The clock text with the date and 24-hour time ([bar] defaults).
pub fn format(buffer: []u8, t: Local) []const u8 {
    return formatOptions(buffer, t, true, true, false);
}

/// The clock text with seconds ([bar] clock_seconds).
pub fn formatSeconds(buffer: []u8, t: Local) []const u8 {
    return formatOptions(buffer, t, true, true, true);
}

/// The date part: month, day and short weekday ("12月2日 周三").
pub fn formatDate(buffer: []u8, t: Local) []const u8 {
    return i18n.print(buffer, "core.date.md_wd", .{
        calendar.monthShort(t.month), t.day, calendar.weekdayShortSun0(t.weekday),
    });
}

/// Flexible clock text for [bar] clock_date, clock_24h and clock_seconds.
pub fn formatOptions(buffer: []u8, t: Local, show_date: bool, use_24h: bool, show_seconds: bool) []const u8 {
    var w: std.Io.Writer = .fixed(buffer);
    if (show_date) {
        var dbuf: [64]u8 = undefined;
        w.print("{s} ", .{formatDate(&dbuf, t)}) catch return "";
    }
    if (use_24h) {
        if (show_seconds) {
            w.print("{d:0>2}:{d:0>2}:{d:0>2}", .{ t.hour, t.minute, t.second }) catch return "";
        } else {
            w.print("{d:0>2}:{d:0>2}", .{ t.hour, t.minute }) catch return "";
        }
        return w.buffered();
    }
    const h12: u8 = if (t.hour % 12 == 0) 12 else t.hour % 12;
    const pm = t.hour >= 12;
    (if (show_seconds) (if (pm)
        i18n.write(&w, "core.clock.pm_s", .{ h12, t.minute, t.second })
    else
        i18n.write(&w, "core.clock.am_s", .{ h12, t.minute, t.second })) else if (pm)
        i18n.write(&w, "core.clock.pm", .{ h12, t.minute })
    else
        i18n.write(&w, "core.clock.am", .{ h12, t.minute })) catch return "";
    return w.buffered();
}

test "clock text in two languages" {
    const saved = i18n.lang;
    defer i18n.lang = saved;
    var buffer: [64]u8 = undefined;
    const s: Local = .{ .month = 12, .day = 2, .weekday = 3, .hour = 9, .minute = 5, .second = 7 };
    const pm: Local = .{
        .month = 12,
        .day = 2,
        .weekday = 3,
        .hour = 14,
        .minute = 5,
        .second = 9,
    };
    i18n.lang = .zh;
    try std.testing.expectEqualStrings("12月2日 周三 09:05", format(&buffer, s));
    try std.testing.expectEqualStrings("12月2日 周三 09:05:07", formatSeconds(&buffer, s));
    try std.testing.expectEqualStrings(
        "下午 2:05:09",
        formatOptions(&buffer, pm, false, false, true),
    );
    i18n.lang = .en;
    try std.testing.expectEqualStrings("Wed, Dec 2 09:05", format(&buffer, s));
    try std.testing.expectEqualStrings(
        "Wed, Dec 2 2:05 PM",
        formatOptions(&buffer, pm, true, false, false),
    );
}
