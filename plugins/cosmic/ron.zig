// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! A small editor for RON text, the format of cosmic-config. `set` changes
//! one field of a struct value and keeps all other text of the file. The
//! cosmic driver uses it for keys that also hold values of the user (for
//! example the keyboard layout in xkb_config). It does not allocate.
const std = @import("std");

/// A part of the text: `t[a..b]`.
pub const Span = struct { a: usize, b: usize };

fn isIdent(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_';
}

/// The first index at or after `i` that is not a space or a comment.
fn skipSpace(t: []const u8, i: usize) usize {
    var k = i;
    while (k < t.len) {
        if (std.ascii.isWhitespace(t[k])) {
            k += 1;
        } else if (std.mem.startsWith(u8, t[k..], "//")) {
            k = std.mem.indexOfScalarPos(u8, t, k, '\n') orelse t.len;
        } else if (std.mem.startsWith(u8, t[k..], "/*")) {
            k = if (std.mem.indexOfPos(u8, t, k + 2, "*/")) |e| e + 2 else t.len;
        } else break;
    }
    return k;
}

/// The end of the value that starts at `i`: the index of the next comma or
/// closing bracket outside of brackets and strings, or `end`.
fn valueEnd(t: []const u8, i: usize, end: usize) usize {
    var depth: usize = 0;
    var k = i;
    while (k < end) : (k += 1) {
        switch (t[k]) {
            '(', '[', '{' => depth += 1,
            ')', ']', '}' => {
                if (depth == 0) return k;
                depth -= 1;
            },
            ',' => if (depth == 0) return k,
            '"' => {
                k += 1;
                while (k < end and t[k] != '"') : (k += 1) {
                    if (t[k] == '\\') k += 1;
                }
            },
            else => {},
        }
    }
    return end;
}

/// The index of the bracket that closes the bracket at `open`, or `end`.
fn closeOf(t: []const u8, open: usize, end: usize) usize {
    var k = open + 1;
    while (k < end) {
        k = valueEnd(t, k, end);
        if (k >= end or t[k] != ',') return k;
        k += 1;
    }
    return end;
}

fn trimmed(t: []const u8, s: Span) Span {
    var b = s.b;
    while (b > s.a and std.ascii.isWhitespace(t[b - 1])) b -= 1;
    return .{ .a = @min(skipSpace(t, s.a), b), .b = b };
}

/// The fields of a struct value: the text between its brackets. A value
/// `Some(x)` is the struct value `x`. A struct name before the bracket is
/// allowed. Null for other values (for example `None` or a number).
pub fn structBody(t: []const u8, value: Span) ?Span {
    var v = trimmed(t, value);
    while (true) {
        var k = v.a;
        while (k < v.b and isIdent(t[k])) k += 1;
        const name = t[v.a..k];
        k = skipSpace(t, k);
        if (k >= v.b or t[k] != '(' or closeOf(t, k, v.b) != v.b - 1) return null;
        const inner = trimmed(t, .{ .a = k + 1, .b = v.b - 1 });
        if (!std.mem.eql(u8, name, "Some")) return inner;
        v = inner;
    }
}

/// The value of the field `name` in the struct body `body`. Null when the
/// struct has no such field. error.Bad when the text is not a struct body.
pub fn field(t: []const u8, body: Span, name: []const u8) error{Bad}!?Span {
    var i = body.a;
    while (true) {
        i = skipSpace(t, i);
        if (i >= body.b) return null;
        const start = i;
        while (i < body.b and isIdent(t[i])) i += 1;
        if (i == start) return error.Bad;
        const key = t[start..i];
        i = skipSpace(t, i);
        if (i >= body.b or t[i] != ':') return error.Bad;
        const vs = skipSpace(t, i + 1);
        const ve = valueEnd(t, vs, body.b);
        if (std.mem.eql(u8, key, name)) return trimmed(t, .{ .a = vs, .b = ve });
        i = ve;
        if (i < body.b and t[i] == ',') i += 1 else if (i < body.b) return error.Bad;
    }
}

/// A path part is `name`, `name?` or `name?;fields`. The '?' marks a field
/// of the type Option: a new value of it is `Some(...)`. The text after ';'
/// is the other fields of a new struct value (the fields without a default).
const Part = struct { name: []const u8, opt: bool, fill: []const u8 };

fn parsePart(part: []const u8) Part {
    const semi = std.mem.indexOfScalar(u8, part, ';');
    const head = part[0 .. semi orelse part.len];
    const fill = if (semi) |i| part[i + 1 ..] else "";
    const opt = std.mem.endsWith(u8, head, "?");
    return .{ .name = head[0 .. head.len - @intFromBool(opt)], .opt = opt, .fill = fill };
}

/// Write the value of the field `parts[0]`. The value of the last part is
/// `value`; the parts before it become new struct values.
fn writeValue(w: *std.Io.Writer, parts: []const []const u8, value: []const u8) !void {
    if (parts.len == 1) return w.writeAll(value);
    const p = parsePart(parts[0]);
    try w.writeAll(if (p.opt) "Some((" else "(");
    if (p.fill.len > 0) try w.print("{s}, ", .{p.fill});
    try w.print("{s}: ", .{parsePart(parts[1]).name});
    try writeValue(w, parts[1..], value);
    try w.writeAll(if (p.opt) "))" else ")");
}

/// True when two value texts are equal, also as numbers ("0" and "0.0").
pub fn sameValue(x: []const u8, y: []const u8) bool {
    if (std.mem.eql(u8, x, y)) return true;
    const fx = std.fmt.parseFloat(f64, x) catch return false;
    const fy = std.fmt.parseFloat(f64, y) catch return false;
    return @abs(fx - fy) < 1e-6;
}

/// Set the field at `path` of the struct value `t` to `value`. The result
/// is in `out`, or it is `t` when the field holds the value already. A path
/// part that is missing, or that is `None`, gets a new value. Null when `t`
/// is not a struct value or `out` is too small.
pub fn set(out: []u8, t: []const u8, path: []const []const u8, value: []const u8) ?[]const u8 {
    var body = structBody(t, .{ .a = 0, .b = t.len }) orelse return null;
    var w: std.Io.Writer = .fixed(out);
    for (path, 0..) |part, k| {
        const found = field(t, body, parsePart(part).name) catch return null;
        if (found) |v| {
            if (k + 1 == path.len and sameValue(t[v.a..v.b], value)) return t;
            if (k + 1 < path.len) {
                if (structBody(t, v)) |inner| {
                    body = inner;
                    continue;
                }
            }
            // Replace the value (a leaf, or None for a struct).
            w.writeAll(t[0..v.a]) catch return null;
            writeValue(&w, path[k..], value) catch return null;
            w.writeAll(t[v.b..]) catch return null;
            return w.buffered();
        }
        // Add the field at the end of the struct body.
        const end = body.b;
        const sep: []const u8 = if (end == body.a) "" else if (t[end - 1] == ',') " " else ", ";
        w.writeAll(t[0..end]) catch return null;
        w.print("{s}{s}: ", .{ sep, parsePart(part).name }) catch return null;
        writeValue(&w, path[k..], value) catch return null;
        w.writeAll(",") catch return null;
        w.writeAll(t[end..]) catch return null;
        return w.buffered();
    }
    return null;
}

const expectEqualStrings = std.testing.expectEqualStrings;

test "set changes one field and keeps the other text" {
    var buf: [512]u8 = undefined;
    const xkb =
        \\(
        \\    rules: "",
        \\    model: "pc104",
        \\    layout: "us,de",
        \\    variant: ",",
        \\    options: Some("grp:alt_shift_toggle"),
        \\    repeat_delay: 600,
        \\    repeat_rate: 25,
        \\)
    ;
    const got = set(&buf, xkb, &.{"repeat_rate"}, "40").?;
    try expectEqualStrings(
        \\(
        \\    rules: "",
        \\    model: "pc104",
        \\    layout: "us,de",
        \\    variant: ",",
        \\    options: Some("grp:alt_shift_toggle"),
        \\    repeat_delay: 600,
        \\    repeat_rate: 40,
        \\)
    , got);
    // The same value gives back the input text.
    try std.testing.expect(set(&buf, xkb, &.{"repeat_delay"}, "600").?.ptr == xkb.ptr);
}

test "set descends into Some and makes missing or None parts" {
    var buf: [512]u8 = undefined;
    const input = "(state: Enabled, acceleration: Some((profile: Some(Flat), speed: 0.0)), " ++
        "scroll_config: None, tap_config: Some((enabled: true, drag: true)))";
    var b2: [512]u8 = undefined;
    const one = set(&buf, input, &.{ "acceleration?", "speed" }, "-0.30").?;
    const two = set(&b2, one, &.{ "scroll_config?", "natural_scroll" }, "Some(true)").?;
    try expectEqualStrings("(state: Enabled, acceleration: Some((profile: Some(Flat), " ++
        "speed: -0.30)), scroll_config: Some((natural_scroll: Some(true))), " ++
        "tap_config: Some((enabled: true, drag: true)))", two);
    try std.testing.expect(set(&buf, two, &.{ "acceleration?", "speed" }, "-0.3").?.ptr == two.ptr);
    const added = set(&buf, "(\n    state: Enabled,\n)", &.{ "acceleration?", "speed" }, "0.50").?;
    try expectEqualStrings("(\n    state: Enabled, acceleration: Some((speed: 0.50)),\n)", added);
    try expectEqualStrings("(a: 1,)", set(&buf, "()", &.{"a"}, "1").?);
    const filled = set(&buf, "(s: None)", &.{ "s?;method: None", "n" }, "Some(true)").?;
    try expectEqualStrings("(s: Some((method: None, n: Some(true))))", filled);
}

test "set refuses text that is not a struct value" {
    var buf: [64]u8 = undefined;
    try std.testing.expect(set(&buf, "true", &.{"a"}, "1") == null);
    try std.testing.expect(set(&buf, "(a 1)", &.{"a"}, "2") == null);
    try std.testing.expect(set(&buf, "(a: 1) x", &.{"a"}, "2") == null);
    try std.testing.expect(set(buf[0..4], "(a: 1)", &.{"a"}, "22") == null);
}
