// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Text of the user interface in English and Chinese.
//!
//! Each owner has one catalog file in src/locales/ (core, center, settings,
//! system, surfaces, services). An entry holds the text of all languages side by side:
//!
//!     pub const @"bar.islands" = Text{ .en = "Islands", .zh = "分段" };
//!
//! Code gets a text with a comptime key "<owner>.<name>":
//!
//!     ui.label(r, i18n.t("settings.bar.islands"), ...);
//!     i18n.print(&buf, "center.weather.feels_like", .{temp});
//!
//! The compiler checks each key. A missing language is a compile error,
//! because Text has no default values. The compiler also checks that all
//! languages use the same placeholders. At run time, t() is one array index
//! and print() is one switch, so the text costs no allocation and no lookup.
//!
//! The language comes from [appearance] language in shell.toml. The value
//! "auto" reads LC_ALL, LC_MESSAGES and LANG, in this order.
const std = @import("std");

/// A supported language. The order is the order of the fields of Text.
pub const Lang = enum(u8) { en, zh };
const lang_count = @typeInfo(Lang).@"enum".field_names.len;

/// The language setting: a fixed language or "auto" (from the environment).
pub const Choice = enum(u8) { auto, en, zh };

/// One catalog entry: the text in each language. Placeholders use the
/// std.fmt syntax. Use an argument index ("{1s} {0d}") when a language needs
/// another word order.
pub const Text = struct { en: []const u8, zh: []const u8 };

/// The current language. Change it only with apply().
pub var lang: Lang = .en;
/// Increments when the language changes. Caches of drawn text compare it.
pub var generation: u32 = 0;

const owners = .{
    .core = @import("../locales/core.zig"),
    .center = @import("../locales/center.zig"),
    .settings = @import("../locales/settings.zig"),
    .system = @import("../locales/system.zig"),
    .surfaces = @import("../locales/surfaces.zig"),
    .services = @import("../locales/services.zig"),
    .shortcuts = @import("../locales/shortcuts.zig"),
    // The catalog of the task manager plugin (plugins/taskmgr). The shell
    // does not reference these keys; the taskmgr binary does.
    .taskmgr = @import("../locales/taskmgr.zig"),
};

/// The text of key in the current language.
pub fn t(comptime key: []const u8) []const u8 {
    const all = comptime table(key);
    return all[@intFromEnum(lang)];
}

/// The text of key in the current language as a 0-terminated string (for C APIs).
pub fn tZ(comptime key: []const u8) [:0]const u8 {
    const all = comptime table(key);
    return switch (lang) {
        inline else => |l| comptime std.fmt.comptimePrint("{s}", .{all[@intFromEnum(l)]}),
    };
}

/// The text of key in language l.
pub fn tIn(comptime key: []const u8, l: Lang) []const u8 {
    const all = comptime table(key);
    return all[@intFromEnum(l)];
}

/// Format key with args into buf. Return "" when buf is too small.
pub fn print(buf: []u8, comptime key: []const u8, args: anytype) []const u8 {
    const e = comptime entry(key);
    return switch (lang) {
        inline else => |l| std.fmt.bufPrint(buf, @field(e, @tagName(l)), args) catch "",
    };
}

/// Format key with args through a writer.
pub fn write(w: *std.Io.Writer, comptime key: []const u8, args: anytype) std.Io.Writer.Error!void {
    const e = comptime entry(key);
    switch (lang) {
        inline else => |l| try w.print(@field(e, @tagName(l)), args),
    }
}

/// Format key with args with the frame allocator of a Ui (ui.fmt).
pub fn fmt(ui: anytype, comptime key: []const u8, args: anytype) []const u8 {
    const e = comptime entry(key);
    return switch (lang) {
        inline else => |l| ui.fmt(@field(e, @tagName(l)), args),
    };
}

/// Format key with args into buf. Returns an empty text when buf is too small.
pub fn fmtBuf(buf: []u8, comptime key: []const u8, args: anytype) []const u8 {
    const e = comptime entry(key);
    return switch (lang) {
        inline else => |l| std.fmt.bufPrint(buf, @field(e, @tagName(l)), args) catch buf[0..0],
    };
}

/// Format key with args through obj.print(format, args), for builders that
/// own the memory of the text (center/layout.zig Builder).
pub fn printWith(obj: anytype, comptime key: []const u8, args: anytype) anyerror![]const u8 {
    const e = comptime entry(key);
    return switch (lang) {
        inline else => |l| try obj.print(@field(e, @tagName(l)), args),
    };
}

/// Set the language from the setting. Return true when it changed.
pub fn apply(choice: Choice) bool {
    const next: Lang = switch (choice) {
        .auto => detect(),
        .en => .en,
        .zh => .zh,
    };
    if (next == lang) return false;
    lang = next;
    generation +%= 1;
    return true;
}

/// The language of the process environment: the first of LC_ALL,
/// LC_MESSAGES and LANG that is set and is not "C" or "POSIX".
pub fn detect() Lang {
    return fromValues(.{ getenv("LC_ALL"), getenv("LC_MESSAGES"), getenv("LANG") });
}

fn getenv(name: [:0]const u8) ?[]const u8 {
    const v = std.c.getenv(name) orelse return null;
    return std.mem.sliceTo(v, 0);
}

/// The language of locale values in priority order. A value without a
/// supported language ("fr_FR") gives English.
pub fn fromValues(values: [3]?[]const u8) Lang {
    for (values) |optional| {
        const v = optional orelse continue;
        const end = std.mem.indexOfAny(u8, v, ".@") orelse v.len;
        const tag = v[0..end];
        if (tag.len == 0 or std.mem.eql(u8, tag, "C") or std.mem.eql(u8, tag, "POSIX")) continue;
        return ofTag(tag);
    }
    return .en;
}

/// The language of a tag like "zh_CN", "zh-TW" or "en". Other languages give English.
pub fn ofTag(tag: []const u8) Lang {
    const n = std.mem.indexOfAny(u8, tag, "_-") orelse tag.len;
    const code = tag[0..n];
    if (std.ascii.eqlIgnoreCase(code, "zh")) return .zh;
    return .en;
}

/// The BCP 47 tag of a language (for fontconfig and web requests).
pub fn langTag(l: Lang) []const u8 {
    return switch (l) {
        .en => "en",
        .zh => "zh-cn",
    };
}

// ---- comptime checks -------------------------------------------------------

fn entry(comptime key: []const u8) Text {
    comptime {
        const dot = std.mem.indexOfScalar(u8, key, '.') orelse
            @compileError("i18n: the key \"" ++ key ++ "\" has no owner (use <owner>.<name>)");
        const owner = key[0..dot];
        const name = key[dot + 1 ..];
        if (!@hasField(@TypeOf(owners), owner))
            @compileError("i18n: unknown owner \"" ++ owner ++ "\" in \"" ++ key ++ "\"");
        const C = @field(owners, owner);
        if (!@hasDecl(C, name))
            @compileError("i18n: no text \"" ++ name ++ "\" in src/locales/" ++ owner ++ ".zig");
        const e: Text = @field(C, name);
        check(key, e);
        return e;
    }
}

fn table(comptime key: []const u8) [lang_count][]const u8 {
    const e = comptime entry(key);
    var all: [lang_count][]const u8 = undefined;
    inline for (@typeInfo(Lang).@"enum".field_names, 0..) |n, i| all[i] = @field(e, n);
    return all;
}

/// Compile error when a language is empty or uses other placeholders than English.
fn check(comptime key: []const u8, comptime e: Text) void {
    comptime {
        const ref = signature(e.en);
        for (.{"zh"}) |n| {
            const s = @field(e, n);
            if (s.len == 0 and e.en.len != 0)
                @compileError("i18n: empty " ++ n ++ " text for \"" ++ key ++ "\"");
            if (!std.mem.eql(u8, signature(s), ref))
                @compileError("i18n: the placeholders of " ++ n ++ " do not match en for \"" ++
                    key ++ "\": " ++ signature(s) ++ " vs " ++ ref);
        }
    }
}

/// The placeholders of a format string, sorted, as "index:spec;" items.
/// "{d} of {s}" and "{1s} - {0d}" give the same signature.
pub fn signature(comptime s: []const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var items: []const []const u8 = &.{};
        var next: usize = 0;
        var i: usize = 0;
        while (i < s.len) : (i += 1) {
            if (s[i] == '}' and i + 1 < s.len and s[i + 1] == '}') {
                i += 1;
                continue;
            }
            if (s[i] != '{') continue;
            if (i + 1 < s.len and s[i + 1] == '{') {
                i += 1;
                continue;
            }
            const close = std.mem.indexOfScalarPos(u8, s, i, '}') orelse
                @compileError("i18n: open placeholder in \"" ++ s ++ "\"");
            var body: []const u8 = s[i + 1 .. close];
            var index = next;
            var d: usize = 0;
            while (d < body.len and std.ascii.isDigit(body[d])) d += 1;
            if (d > 0) {
                index = std.fmt.parseInt(usize, body[0..d], 10) catch unreachable;
                body = body[d..];
            } else next += 1;
            // Sorted insertion, so the order of placeholders does not matter.
            const item = std.fmt.comptimePrint("{d}:{s};", .{ index, body });
            var at: usize = items.len;
            while (at > 0 and std.mem.lessThan(u8, item, items[at - 1])) at -= 1;
            items = items[0..at] ++ .{item} ++ items[at..];
            i = close;
        }
        var out: []const u8 = "";
        for (items) |it| out = out ++ it;
        return out;
    }
}

test "every catalog entry is complete and consistent" {
    comptime {
        // All entries of all owners are checked in one comptime evaluation.
        @setEvalBranchQuota(50_000_000);
        for (@typeInfo(@TypeOf(owners)).@"struct".field_names) |owner| {
            const C = @field(owners, owner);
            for (@typeInfo(C).@"struct".decl_names) |name| {
                const v = @field(C, name);
                if (@TypeOf(v) == Text) check(owner ++ "." ++ name, v);
            }
        }
    }
}

test "placeholder signatures ignore order and escapes" {
    try std.testing.expectEqualStrings(
        comptime signature("{d} of {s}"),
        comptime signature("{1s} - {0d}"),
    );
    try std.testing.expectEqualStrings("", comptime signature("{{literal}}"));
    try std.testing.expect(!std.mem.eql(u8, comptime signature("{d}"), comptime signature("{s}")));
}

test "positional placeholders format in another order" {
    var buf: [32]u8 = undefined;
    const s = try std.fmt.bufPrint(&buf, "{1s}-{0d}", .{ 7, "x" });
    try std.testing.expectEqualStrings("x-7", s);
}

test "language from locale values" {
    try std.testing.expectEqual(Lang.zh, fromValues(.{ null, null, "zh_CN.UTF-8" }));
    try std.testing.expectEqual(Lang.en, fromValues(.{ "ja_JP.UTF-8", null, "zh_CN.UTF-8" }));
    try std.testing.expectEqual(Lang.en, fromValues(.{ null, null, "ja_JP.UTF-8" }));
    try std.testing.expectEqual(Lang.en, fromValues(.{ "C", "", "en_US" }));
    try std.testing.expectEqual(Lang.zh, fromValues(.{ "C.UTF-8", null, "zh-Hans-CN" }));
    try std.testing.expectEqual(Lang.en, fromValues(.{ null, null, null }));
    try std.testing.expectEqual(Lang.en, fromValues(.{ null, "fr_FR", "zh_CN" }));
}

test "apply switches the language and the text" {
    const saved = lang;
    defer lang = saved;
    _ = apply(.zh);
    try std.testing.expectEqualStrings(tIn("core.weekday.sun", .zh), t("core.weekday.sun"));
    try std.testing.expect(!std.mem.eql(u8, "Sun", t("core.weekday.sun")));
    _ = apply(.en);
    try std.testing.expectEqualStrings("Sun", t("core.weekday.sun"));
    try std.testing.expect(!apply(.en));
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("2:05 PM", print(&buf, "core.clock.pm", .{ 2, 5 }));
}
