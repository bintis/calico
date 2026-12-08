// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Window rules: the model and the file. The model has no compositor types.
//! A rule matches a new window by its class and its title. A rule sets the
//! layout, the workspace, the size, the position, the opacity and the state
//! of the window.
//! The settings program writes the rules to the file
//! $XDG_CONFIG_HOME/calico-shell/window-rules.toml. The active compositor
//! driver renders them (docs/compositors.md, "Window rules"). The shell
//! process does not read this file.
//! A pattern is plain text. The character "*" matches any text.
const std = @import("std");
const config = @import("config.zig");

pub const max_rules = 32;
pub const pattern_cap = 96;
pub const name_cap = 32;
pub const file_name = "window-rules.toml";
/// A buffer of this size holds the file text of a full list.
pub const text_cap = 16 * 1024;
/// A driver renders a full list into a buffer of this size.
pub const render_cap = 64 * 1024;

pub const Pattern = config.FixedText(pattern_cap);
pub const Place = enum { keep, float, tile };
pub const Position = enum { keep, center, at };
pub const State = enum { normal, maximize, fullscreen };

/// One rule. A field with the default value has no effect.
pub const Rule = struct {
    class: Pattern = .{},
    title: Pattern = .{},
    place: Place = .keep,
    /// The number or the name of the workspace.
    workspace: config.FixedText(name_cap) = .{},
    /// The size in pixels. The size has an effect when the two values are not 0.
    width: u16 = 0,
    height: u16 = 0,
    position: Position = .keep,
    /// The position in pixels on the monitor, for the position "at".
    x: u16 = 0,
    y: u16 = 0,
    /// The opacity in percent (1 to 100). 0 keeps the opacity.
    opacity: u8 = 0,
    state: State = .normal,
    pin: bool = false,

    /// True when the rule has a pattern and each value can go into the file.
    pub fn valid(r: *const Rule) bool {
        if (r.class.len == 0 and r.title.len == 0) return false;
        if (r.opacity > 100) return false;
        return textOk(r.class.slice()) and textOk(r.title.slice()) and textOk(r.workspace.slice());
    }
};

/// The rule fields that a compositor driver can render. The settings program
/// does not show the row of a field that the active driver cannot render.
pub const Caps = struct {
    title: bool = false,
    place: bool = false,
    workspace: bool = false,
    size: bool = false,
    position: bool = false,
    center: bool = false,
    opacity: bool = false,
    maximize: bool = false,
    fullscreen: bool = false,
    pin: bool = false,
};

/// Text that a TOML string holds without escapes.
pub fn textOk(s: []const u8) bool {
    for (s) |ch| if (ch < 0x20 or ch == 0x7f or ch == '"' or ch == '\\') return false;
    return true;
}

pub const List = struct {
    items: [max_rules]Rule = @splat(.{}),
    n: u8 = 0,

    pub fn slice(l: *const List) []const Rule {
        return l.items[0..l.n];
    }

    /// Replace the rule at index. Without an index, add the rule at the end.
    /// False when the rule is not valid or the list is full.
    pub fn put(l: *List, index: ?usize, rule: Rule) bool {
        const i = index orelse l.n;
        if (!rule.valid() or i > l.n or i >= max_rules) return false;
        l.items[i] = rule;
        if (i == l.n) l.n += 1;
        return true;
    }

    pub fn remove(l: *List, index: usize) void {
        if (index >= l.n) return;
        for (index..l.n - 1) |i| l.items[i] = l.items[i + 1];
        l.n -= 1;
    }
};

/// Two integers with one separator character between them: "1280x720" or "100,80".
pub fn parsePair(comptime T: type, text: []const u8, seps: []const u8) ?[2]T {
    const at = std.mem.indexOfAnyPos(u8, text, 1, seps) orelse return null;
    const a = std.fmt.parseInt(T, std.mem.trim(u8, text[0..at], " "), 10) catch return null;
    const b = std.fmt.parseInt(T, std.mem.trim(u8, text[at + 1 ..], " "), 10) catch return null;
    return .{ a, b };
}

/// Write the file text of the rules. A field with the default value has no line.
pub fn write(rules: []const Rule, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try w.writeAll("# Window rules of calico-shell. The settings program writes this file.\n");
    const info = @typeInfo(Rule).@"struct";
    const def: Rule = .{};
    for (rules) |*r| {
        try w.writeAll("\n[[rule]]\n");
        inline for (info.field_names, info.field_types) |name, F| {
            const v = @field(r, name);
            switch (@typeInfo(F)) {
                .bool => if (v) try w.print("{s} = true\n", .{name}),
                .int => if (v != @field(def, name)) try w.print("{s} = {d}\n", .{ name, v }),
                .@"enum" => if (v != @field(def, name))
                    try w.print("{s} = \"{s}\"\n", .{ name, @tagName(v) }),
                else => if (v.len > 0) try w.print("{s} = \"{s}\"\n", .{ name, v.slice() }),
            }
        }
    }
}

/// Read the rules from the file text. A line that is not valid has no effect.
/// A rule that is not valid is not in the result.
pub fn parse(text: []const u8) List {
    var l: List = .{};
    var cur: ?Rule = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.eql(u8, line, "[[rule]]")) {
            if (cur) |r| _ = l.put(null, r);
            cur = .{};
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const val = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (cur) |*r| setField(r, std.mem.trim(u8, line[0..eq], " \t"), val);
    }
    if (cur) |r| _ = l.put(null, r);
    return l;
}

fn setField(r: *Rule, key: []const u8, val: []const u8) void {
    const info = @typeInfo(Rule).@"struct";
    const text = std.mem.trim(u8, val, "\"");
    inline for (info.field_names, info.field_types) |name, F| {
        if (std.mem.eql(u8, key, name)) switch (@typeInfo(F)) {
            .bool => @field(r, name) = std.mem.eql(u8, val, "true"),
            .int => @field(r, name) = std.fmt.parseInt(F, val, 10) catch return,
            .@"enum" => @field(r, name) = std.meta.stringToEnum(F, text) orelse return,
            else => if (text.len <= @field(r, name).bytes.len) @field(r, name).set(text),
        };
    }
}

fn testRule(class: []const u8, title: []const u8) Rule {
    var r: Rule = .{};
    r.class.set(class);
    r.title.set(title);
    return r;
}

test "window rule needs a pattern and text without escapes" {
    try std.testing.expect(!(Rule{}).valid());
    try std.testing.expect(testRule("firefox", "").valid());
    try std.testing.expect(testRule("", "Picture-in-Picture").valid());
    try std.testing.expect(!testRule("fire\"fox", "").valid());
    try std.testing.expect(!testRule("firefox", "a\\b").valid());
    var r = testRule("firefox", "");
    r.opacity = 101;
    try std.testing.expect(!r.valid());
}

test "window rule list adds, replaces, removes and stops at max_rules" {
    var l: List = .{};
    try std.testing.expect(l.put(null, testRule("a", "")));
    try std.testing.expect(l.put(null, testRule("b", "")));
    try std.testing.expect(l.put(0, testRule("c", "")));
    try std.testing.expect(!l.put(5, testRule("d", "")));
    try std.testing.expect(!l.put(null, .{}));
    try std.testing.expectEqualStrings("c", l.slice()[0].class.slice());
    l.remove(0);
    try std.testing.expectEqual(@as(usize, 1), l.slice().len);
    try std.testing.expectEqualStrings("b", l.slice()[0].class.slice());
    l.remove(7);
    while (l.n < max_rules) try std.testing.expect(l.put(null, testRule("x", "")));
    try std.testing.expect(!l.put(null, testRule("y", "")));
    try std.testing.expect(l.put(max_rules - 1, testRule("z", "")));
}

test "window rule pairs parse with one separator" {
    try std.testing.expectEqual([2]u16{ 1280, 720 }, parsePair(u16, "1280x720", "xX*").?);
    try std.testing.expectEqual([2]i32{ -40, 80 }, parsePair(i32, " -40 , 80 ", ",").?);
    try std.testing.expect(parsePair(u16, "1280", "x") == null);
    try std.testing.expect(parsePair(u16, "x720", "x") == null);
    try std.testing.expect(parsePair(u16, "-1x720", "x") == null);
}

test "window rule file text round-trips and a full list fits text_cap" {
    var l: List = .{};
    var r = testRule("org.telegram.desktop", "Media *");
    r.place = .float;
    r.workspace.set("3");
    r.width = 1280;
    r.height = 720;
    r.position = .at;
    r.x = 40;
    r.y = 80;
    r.opacity = 90;
    r.state = .maximize;
    r.pin = true;
    try std.testing.expect(l.put(null, r));
    try std.testing.expect(l.put(null, testRule("a=b # c", "")));
    var buf: [text_cap]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try write(l.slice(), &w);
    const second = "[[rule]]\nclass = \"a=b # c\"\n";
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), second) != null);
    const back = parse(w.buffered());
    try std.testing.expectEqual(@as(u8, 2), back.n);
    try std.testing.expectEqualDeep(l.slice()[0], back.slice()[0]);
    try std.testing.expectEqualStrings("a=b # c", back.slice()[1].class.slice());

    var full: List = .{};
    const long: [pattern_cap]u8 = @splat('w');
    r.class.set(&long);
    r.title.set(&long);
    r.workspace.set(long[0..name_cap]);
    while (full.n < max_rules) try std.testing.expect(full.put(null, r));
    w = .fixed(&buf);
    try write(full.slice(), &w);
    try std.testing.expectEqual(@as(u8, max_rules), parse(w.buffered()).n);
}

test "window rule file ignores bad lines and drops a rule without a pattern" {
    const l = parse(
        \\class = "before-the-first-header"
        \\[[rule]]
        \\place = "float"
        \\[[rule]]
        \\class = "kitty"
        \\place = "sideways"
        \\opacity = many
        \\unknown = 1
        \\pin = true
        \\
    );
    try std.testing.expectEqual(@as(u8, 1), l.n);
    try std.testing.expectEqualStrings("kitty", l.slice()[0].class.slice());
    try std.testing.expectEqual(Place.keep, l.slice()[0].place);
    try std.testing.expect(l.slice()[0].pin);
}
