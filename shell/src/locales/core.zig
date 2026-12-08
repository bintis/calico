// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! UI text of the core (clock, dates, shared words): English and Chinese side by side.
//! Keys are "core.<area>.<item>" in code: i18n.t("core.<area>.<item>").
//! Rules (src/core/i18n.zig checks them when the code compiles):
//! - Every entry has en and zh.
//! - All languages use the same placeholders. Use argument indexes
//!   ("{1s} {0d}") when a language needs another word order.
//! Keep the entries sorted by key inside each area.
const Text = @import("../core/i18n.zig").Text;

// ---- clock -----------------------------------------------------------------
// Arguments: hour (1..12), minute[, second].
pub const @"clock.am" = Text{
    .en = "{d}:{d:0>2} AM",
    .zh = "上午 {d}:{d:0>2}",
};
pub const @"clock.am_s" = Text{
    .en = "{d}:{d:0>2}:{d:0>2} AM",
    .zh = "上午 {d}:{d:0>2}:{d:0>2}",
};
/// Characters that the bar clock can show (warmed up before the first tick).
pub const @"clock.glyphs" = Text{
    .en = "0123456789: ,AMPDFJNOSTWacdeghilnoprtuvy",
    .zh = "0123456789: 月日周一二三四五六上午下",
};
pub const @"clock.pm" = Text{
    .en = "{d}:{d:0>2} PM",
    .zh = "下午 {d}:{d:0>2}",
};
pub const @"clock.pm_s" = Text{
    .en = "{d}:{d:0>2}:{d:0>2} PM",
    .zh = "下午 {d}:{d:0>2}:{d:0>2}",
};

// ---- date ------------------------------------------------------------------
// Arguments: month text (core.month.*), day, weekday text (core.weekday.*).
pub const @"date.md" = Text{ .en = "{0s} {1d}", .zh = "{0s}月{1d}日" };
// Arguments: month text (core.month.*), day, weekday text (core.weekday_long.*).
pub const @"date.md_wdl" = Text{
    .en = "{2s}, {0s} {1d}",
    .zh = "{0s}月{1d}日 {2s}",
};
pub const @"date.md_wd" = Text{
    .en = "{2s}, {0s} {1d}",
    .zh = "{0s}月{1d}日 {2s}",
};
// Arguments: year, month text (core.month_long.*).
pub const @"date.ym" = Text{ .en = "{1s} {0d}", .zh = "{0d}年 {1s}月" };
// Arguments: year, month text (core.month.*), day, weekday text.
pub const @"date.ymd_wd" = Text{
    .en = "{3s}, {1s} {2d}, {0d}",
    .zh = "{0d}年 {1s}月{2d}日 {3s}",
};

// ---- month: short name (en) or number (zh) ------------------------------------
pub const @"month.1" = Text{ .en = "Jan", .zh = "1" };
pub const @"month.2" = Text{ .en = "Feb", .zh = "2" };
pub const @"month.3" = Text{ .en = "Mar", .zh = "3" };
pub const @"month.4" = Text{ .en = "Apr", .zh = "4" };
pub const @"month.5" = Text{ .en = "May", .zh = "5" };
pub const @"month.6" = Text{ .en = "Jun", .zh = "6" };
pub const @"month.7" = Text{ .en = "Jul", .zh = "7" };
pub const @"month.8" = Text{ .en = "Aug", .zh = "8" };
pub const @"month.9" = Text{ .en = "Sep", .zh = "9" };
pub const @"month.10" = Text{ .en = "Oct", .zh = "10" };
pub const @"month.11" = Text{ .en = "Nov", .zh = "11" };
pub const @"month.12" = Text{ .en = "Dec", .zh = "12" };

// ---- month_long: full name (en) or number (zh) --------------------------------
pub const @"month_long.1" = Text{ .en = "January", .zh = "1" };
pub const @"month_long.2" = Text{ .en = "February", .zh = "2" };
pub const @"month_long.3" = Text{ .en = "March", .zh = "3" };
pub const @"month_long.4" = Text{ .en = "April", .zh = "4" };
pub const @"month_long.5" = Text{ .en = "May", .zh = "5" };
pub const @"month_long.6" = Text{ .en = "June", .zh = "6" };
pub const @"month_long.7" = Text{ .en = "July", .zh = "7" };
pub const @"month_long.8" = Text{ .en = "August", .zh = "8" };
pub const @"month_long.9" = Text{ .en = "September", .zh = "9" };
pub const @"month_long.10" = Text{ .en = "October", .zh = "10" };
pub const @"month_long.11" = Text{ .en = "November", .zh = "11" };
pub const @"month_long.12" = Text{ .en = "December", .zh = "12" };

// ---- weekday: short name in dates ------------------------------------------
pub const @"weekday.sun" = Text{ .en = "Sun", .zh = "周日" };
pub const @"weekday.mon" = Text{ .en = "Mon", .zh = "周一" };
pub const @"weekday.tue" = Text{ .en = "Tue", .zh = "周二" };
pub const @"weekday.wed" = Text{ .en = "Wed", .zh = "周三" };
pub const @"weekday.thu" = Text{ .en = "Thu", .zh = "周四" };
pub const @"weekday.fri" = Text{ .en = "Fri", .zh = "周五" };
pub const @"weekday.sat" = Text{ .en = "Sat", .zh = "周六" };

// ---- weekday_long: full name -----------------------------------------------
pub const @"weekday_long.sun" = Text{ .en = "Sunday", .zh = "星期日" };
pub const @"weekday_long.mon" = Text{ .en = "Monday", .zh = "星期一" };
pub const @"weekday_long.tue" = Text{ .en = "Tuesday", .zh = "星期二" };
pub const @"weekday_long.wed" = Text{ .en = "Wednesday", .zh = "星期三" };
pub const @"weekday_long.thu" = Text{ .en = "Thursday", .zh = "星期四" };
pub const @"weekday_long.fri" = Text{ .en = "Friday", .zh = "星期五" };
pub const @"weekday_long.sat" = Text{ .en = "Saturday", .zh = "星期六" };

// ---- weekday_min: calendar column header -------------------------------------
pub const @"weekday_min.sun" = Text{ .en = "Su", .zh = "日" };
pub const @"weekday_min.mon" = Text{ .en = "Mo", .zh = "一" };
pub const @"weekday_min.tue" = Text{ .en = "Tu", .zh = "二" };
pub const @"weekday_min.wed" = Text{ .en = "We", .zh = "三" };
pub const @"weekday_min.thu" = Text{ .en = "Th", .zh = "四" };
pub const @"weekday_min.fri" = Text{ .en = "Fr", .zh = "五" };
pub const @"weekday_min.sat" = Text{ .en = "Sa", .zh = "六" };

// ---- language names (always in their own language) -------------------------
pub const @"lang.auto" = Text{ .en = "Automatic (system)", .zh = "自动（跟随系统）" };
pub const @"lang.en" = Text{ .en = "English", .zh = "English" };
pub const @"lang.zh" = Text{ .en = "简体中文", .zh = "简体中文" };
