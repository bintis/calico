// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Per-app input method rules: the [ime] app_rules key of shell.toml.
//! A rule fixes one window class to one fcitx5 input method.
//! The text form of a rule is "CLASS=IM", for example "firefox=keyboard-us".
//! The last "=" splits the text. The class match ignores case.
const std = @import("std");
const config = @import("config.zig");

pub const max_rules = 16;
pub const class_cap = 96;
pub const im_cap = 64;
/// A buffer of this size holds the TOML literal of a full list.
pub const literal_cap = 4096;

pub const Rule = struct {
    class: config.FixedText(class_cap) = .{},
    im: config.FixedText(im_cap) = .{},

    /// The rule of "CLASS=IM", or null when the text is not valid.
    pub fn parse(text: []const u8) ?Rule {
        const eq = std.mem.lastIndexOfScalar(u8, text, '=') orelse return null;
        return make(text[0..eq], text[eq + 1 ..]);
    }

    /// A rule from a class and an input method id (spaces trimmed), or null.
    pub fn make(class: []const u8, im: []const u8) ?Rule {
        const c = std.mem.trim(u8, class, " \t");
        const m = std.mem.trim(u8, im, " \t");
        if (!valid(c, class_cap) or !valid(m, im_cap)) return null;
        if (std.mem.indexOfScalar(u8, m, '=') != null) return null;
        var r: Rule = .{};
        r.class.set(c);
        r.im.set(m);
        return r;
    }
};

/// Text that a TOML string holds without escapes.
fn valid(s: []const u8, cap: usize) bool {
    if (s.len == 0 or s.len > cap) return false;
    for (s) |ch| if (ch < 0x20 or ch == 0x7f or ch == '"' or ch == '\\') return false;
    return true;
}

pub const List = struct {
    items: [max_rules]Rule = @splat(.{}),
    n: u8 = 0,

    pub fn slice(l: *const List) []const Rule {
        return l.items[0..l.n];
    }

    /// The index of the rule for a window class, or null.
    pub fn find(l: *const List, class: []const u8) ?usize {
        if (class.len == 0) return null;
        for (l.slice(), 0..) |*r, i| {
            if (std.ascii.eqlIgnoreCase(r.class.slice(), class)) return i;
        }
        return null;
    }

    /// The input method id for a window class, or null when no rule matches.
    pub fn match(l: *const List, class: []const u8) ?[]const u8 {
        const i = l.find(class) orelse return null;
        return l.items[i].im.slice();
    }

    /// Add a rule, or replace the rule of the same class. False when full.
    pub fn put(l: *List, rule: Rule) bool {
        if (l.find(rule.class.slice())) |i| {
            l.items[i] = rule;
            return true;
        }
        if (l.n >= max_rules) return false;
        l.items[l.n] = rule;
        l.n += 1;
        return true;
    }

    pub fn remove(l: *List, index: usize) void {
        if (index >= l.n) return;
        for (index..l.n - 1) |i| l.items[i] = l.items[i + 1];
        l.n -= 1;
    }

    /// The rules as a TOML string array in buffer, or null when it is too small.
    pub fn literal(l: *const List, buffer: []u8) ?[]const u8 {
        var w: std.Io.Writer = .fixed(buffer);
        w.writeByte('[') catch return null;
        for (l.slice(), 0..) |*r, i| {
            const sep = if (i > 0) ", " else "";
            w.print("{s}\"{s}={s}\"", .{ sep, r.class.slice(), r.im.slice() }) catch return null;
        }
        w.writeByte(']') catch return null;
        return w.buffered();
    }
};

test "ime rule parse splits at the last equal sign and trims" {
    const r = Rule.parse(" org.app=x = keyboard-us ").?;
    try std.testing.expectEqualStrings("org.app=x", r.class.slice());
    try std.testing.expectEqualStrings("keyboard-us", r.im.slice());
    try std.testing.expect(Rule.parse("firefox") == null);
    try std.testing.expect(Rule.parse("=rime") == null);
    try std.testing.expect(Rule.parse("firefox=") == null);
    try std.testing.expect(Rule.parse("fire\"fox=rime") == null);
    try std.testing.expect(Rule.make("kitty", "a=b") == null);
}

test "ime rule match ignores case and put replaces the same class" {
    var l: List = .{};
    try std.testing.expect(l.put(Rule.parse("firefox=keyboard-us").?));
    try std.testing.expect(l.put(Rule.parse("org.telegram.desktop=rime").?));
    try std.testing.expectEqualStrings("keyboard-us", l.match("Firefox").?);
    try std.testing.expectEqualStrings("rime", l.match("org.telegram.desktop").?);
    try std.testing.expect(l.match("kitty") == null);
    try std.testing.expect(l.match("") == null);
    try std.testing.expect(l.put(Rule.parse("FIREFOX=mozc").?));
    try std.testing.expectEqual(@as(u8, 2), l.n);
    try std.testing.expectEqualStrings("mozc", l.match("firefox").?);
    l.remove(0);
    try std.testing.expect(l.match("firefox") == null);
    try std.testing.expectEqualStrings("rime", l.match("org.telegram.desktop").?);
}

test "ime rule list is full at max_rules and the literal round-trips" {
    var l: List = .{};
    var name: [16]u8 = undefined;
    for (0..max_rules) |i| {
        const c = try std.fmt.bufPrint(&name, "app{d}", .{i});
        try std.testing.expect(l.put(Rule.make(c, "rime").?));
    }
    try std.testing.expect(!l.put(Rule.make("more", "rime").?));
    var buf: [literal_cap]u8 = undefined;
    const lit = l.literal(&buf).?;
    try std.testing.expect(std.mem.startsWith(u8, lit, "[\"app0=rime\", \"app1=rime\""));
    var small: [8]u8 = undefined;
    try std.testing.expect(l.literal(&small) == null);
    const empty: List = .{};
    try std.testing.expectEqualStrings("[]", empty.literal(&buf).?);
}

test "ime section of shell.toml parses rules and the indicator switch" {
    var err: config.Error = .{};
    const cfg = try config.parse(
        \\[ime]
        \\osd_enabled = false
        \\app_rules = ["firefox=keyboard-us",
        \\  "org.telegram.desktop=rime"]
    , &err);
    try std.testing.expect(!cfg.ime.osd_enabled);
    try std.testing.expectEqual(@as(u8, 2), cfg.ime.app_rules.n);
    try std.testing.expectEqualStrings("rime", cfg.ime.app_rules.match("org.telegram.desktop").?);
    const def = try config.parse("", &err);
    try std.testing.expect(def.ime.osd_enabled);
    try std.testing.expectEqual(@as(u8, 0), def.ime.app_rules.n);
    const bad = "[ime]\napp_rules = [\"firefox\"]\n";
    try std.testing.expectError(error.Invalid, config.parse(bad, &err));
    const not_array = "[ime]\napp_rules = \"firefox=rime\"\n";
    try std.testing.expectError(error.Invalid, config.parse(not_array, &err));
}

test "ime rule literal written by setValue parses back" {
    const a = std.testing.allocator;
    var l: List = .{};
    _ = l.put(Rule.make("firefox", "keyboard-us").?);
    _ = l.put(Rule.make("jp.app", "mozc").?);
    var buf: [literal_cap]u8 = undefined;
    const text = try config.setValue(a, "version = 1\n", "ime", "app_rules", l.literal(&buf).?);
    defer a.free(text);
    var err: config.Error = .{};
    const cfg = try config.parse(text, &err);
    try std.testing.expectEqual(@as(u8, 2), cfg.ime.app_rules.n);
    try std.testing.expectEqualStrings("mozc", cfg.ime.app_rules.match("JP.APP").?);
}
