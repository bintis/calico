// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The reply rules of the control socket, for the shell and the clients.
//! A request is one line: optional flags ("-j" or "--json"), then the command.
//! A reply is plain text. An error reply starts with "error:". A usage error
//! also has a line that starts with "usage:". The JSON mode converts the
//! "key=value" text of a successful reply; error replies stay plain text.
//! This file has no GPU dependencies.
const std = @import("std");
const table = @import("table.zig");

pub const Request = struct {
    json: bool = false,
    text: []const u8,
};

/// Removes the leading flags of a request line.
pub fn parseRequest(line: []const u8) Request {
    var req: Request = .{ .text = std.mem.trim(u8, line, " \t\r\n") };
    while (true) {
        var it = std.mem.tokenizeScalar(u8, req.text, ' ');
        const first = it.next() orelse return req;
        if (!std.mem.eql(u8, first, "-j") and !std.mem.eql(u8, first, "--json")) return req;
        req.json = true;
        req.text = std.mem.trim(u8, req.text[first.len..], " ");
    }
}

pub const exit_ok: u8 = 0;
pub const exit_error: u8 = 1;
pub const exit_usage: u8 = 2;

/// The exit code of a client for a reply.
pub fn exitCode(reply: []const u8) u8 {
    const legacy_usage = std.mem.startsWith(u8, reply, "unknown ") or
        std.mem.startsWith(u8, reply, "invalid ");
    if (legacy_usage) return exit_usage;
    if (!std.mem.startsWith(u8, reply, "error:")) return exit_ok;
    if (std.mem.indexOf(u8, reply, "usage:") != null) return exit_usage;
    return exit_error;
}

/// Writes the reply with the error rules: every error starts with "error:",
/// and an unknown or invalid word gets the valid words and a usage line.
pub fn writeNormalized(
    w: *std.Io.Writer,
    prog: []const u8,
    verb: []const u8,
    reply: []const u8,
) !void {
    const ns = table.find(verb);
    const body = if (std.mem.startsWith(u8, reply, "error: "))
        reply["error: ".len..]
    else
        reply;
    if (std.mem.startsWith(u8, body, "unknown command")) {
        return table.writeBadNamespace(w, prog, verb);
    }
    const usage = std.mem.startsWith(u8, body, "unknown ") or
        std.mem.startsWith(u8, body, "invalid ");
    if (!usage or std.mem.indexOf(u8, body, "usage:") != null) return w.writeAll(reply);
    const line = std.mem.trimEnd(u8, body, "\n .");
    try w.print("error: {s}.", .{line});
    if (ns) |n| if (n.commands.len > 0) {
        try w.writeAll(" Valid: ");
        try table.writeValid(w, n);
        try w.writeAll(".");
    };
    try w.print("\nusage: {s} help {s}\n", .{ prog, if (ns) |n| n.name else "" });
}

// --- JSON -----------------------------------------------------------------

pub fn writeJsonString(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |ch| switch (ch) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\t' => try w.writeAll("\\t"),
        '\r' => try w.writeAll("\\r"),
        0...8, 11, 12, 14...31 => try w.print("\\u{x:0>4}", .{ch}),
        else => try w.writeByte(ch),
    };
    try w.writeByte('"');
}

fn isNumber(s: []const u8) bool {
    const digits = if (s.len > 0 and s[0] == '-') s[1..] else s;
    if (digits.len == 0 or digits.len > 20) return false;
    if (digits[0] == '0' and digits.len > 1 and digits[1] != '.') return false;
    var dot = false;
    for (digits, 0..) |ch, i| {
        if (ch == '.' and !dot and i > 0 and i + 1 < digits.len) {
            dot = true;
        } else if (!std.ascii.isDigit(ch)) return false;
    }
    return true;
}

/// A JSON value for a word: a number, a bool or a string.
pub fn writeJsonValue(w: *std.Io.Writer, s: []const u8) !void {
    const word = std.mem.eql(u8, s, "true") or std.mem.eql(u8, s, "false") or
        std.mem.eql(u8, s, "null");
    if (word or isNumber(s)) {
        return w.writeAll(s);
    }
    return writeJsonString(w, s);
}

fn isKey(word: []const u8) ?usize {
    const eq = std.mem.indexOfScalar(u8, word, '=') orelse return null;
    if (eq == 0) return null;
    for (word[0..eq]) |ch| {
        const ok = std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '.' or ch == '-';
        if (!ok) return null;
    }
    return eq;
}

/// One "key=value" pair of a line. A value runs to the next key, so
/// "title=A B C" keeps the spaces.
const Pair = struct { key: []const u8, value: []const u8 };

const LineIter = struct {
    line: []const u8,
    pos: usize = 0,
    head_end: usize = 0,

    /// The words before the first pair ("bar" in "bar enabled=true").
    fn head(it: *LineIter) []const u8 {
        var pos: usize = 0;
        while (nextWord(it.line, &pos)) |word| {
            if (isKey(word.text) != null) {
                it.pos = word.start;
                return std.mem.trim(u8, it.line[0..word.start], " ");
            }
        }
        it.pos = it.line.len;
        return std.mem.trim(u8, it.line, " ");
    }

    fn next(it: *LineIter) ?Pair {
        var pos = it.pos;
        const first = nextWord(it.line, &pos) orelse return null;
        const eq = isKey(first.text) orelse return null;
        var end = first.start + first.text.len;
        while (nextWord(it.line, &pos)) |word| {
            if (isKey(word.text) != null) break;
            end = word.start + word.text.len;
        }
        it.pos = end;
        return .{ .key = first.text[0..eq], .value = it.line[first.start + eq + 1 .. end] };
    }
};

const Word = struct { start: usize, text: []const u8 };

fn nextWord(line: []const u8, pos: *usize) ?Word {
    var i: usize = pos[0..1][0];
    while (i < line.len and line[i] == ' ') i += 1;
    if (i >= line.len) return null;
    const start = i;
    while (i < line.len and line[i] != ' ') i += 1;
    pos.* = i;
    return .{ .start = start, .text = line[start..i] };
}

fn hasPairs(line: []const u8) bool {
    var it: LineIter = .{ .line = line };
    _ = it.head();
    return it.pos < line.len;
}

fn writeLineValue(w: *std.Io.Writer, line: []const u8) !void {
    if (!hasPairs(line)) {
        if (std.mem.indexOfScalar(u8, line, '\t') == null) return writeJsonValue(w, line);
        try w.writeByte('[');
        var fields = std.mem.splitScalar(u8, line, '\t');
        var i: usize = 0;
        while (fields.next()) |f| : (i += 1) {
            if (i > 0) try w.writeByte(',');
            try writeJsonValue(w, f);
        }
        return w.writeByte(']');
    }
    try w.writeByte('{');
    try writeLinePairs(w, line, true);
    try w.writeByte('}');
}

/// Writes the pairs of a line; with the head as "ok": true or "head": "...".
fn writeLinePairs(w: *std.Io.Writer, line: []const u8, with_head: bool) !void {
    var it: LineIter = .{ .line = line };
    const head = it.head();
    var first = true;
    if (with_head and head.len > 0) {
        if (std.mem.eql(u8, head, "ok")) {
            try w.writeAll("\"ok\":true");
        } else {
            try w.writeAll("\"head\":");
            try writeJsonString(w, head);
        }
        first = false;
    }
    while (it.next()) |p| {
        if (!first) try w.writeByte(',');
        first = false;
        try writeJsonString(w, p.key);
        try w.writeByte(':');
        try writeJsonValue(w, p.value);
    }
}

fn isRootLine(line: []const u8) bool {
    var it: LineIter = .{ .line = line };
    return it.head().len == 0 and it.pos < line.len;
}

/// Converts a plain text reply to JSON. Rules: "ok" is {"ok":true}.
/// Lines that start with a pair merge into one object. Other lines become
/// items (objects, arrays of tab fields, or strings). One item alone is the
/// value; several items are an array (or "items" next to the merged pairs).
pub fn writeJson(w: *std.Io.Writer, text: []const u8) !void {
    const body = std.mem.trimEnd(u8, text, "\n");
    if (std.mem.eql(u8, body, "ok")) return w.writeAll("{\"ok\":true}\n");
    var root: usize = 0;
    var items: usize = 0;
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (isRootLine(line)) root += 1 else items += 1;
    }
    if (root == 0 and items == 0) return w.writeAll("{}\n");
    if (root == 0 and items == 1) {
        lines.reset();
        while (lines.next()) |line| if (line.len > 0) try writeLineValue(w, line);
        return w.writeAll("\n");
    }
    if (root > 0) try w.writeByte('{');
    var first = true;
    lines.reset();
    while (lines.next()) |line| {
        if (line.len == 0 or !isRootLine(line)) continue;
        if (!first) try w.writeByte(',');
        first = false;
        try writeLinePairs(w, line, false);
    }
    if (items > 0) {
        try w.writeAll(if (root > 0) ",\"items\":[" else "[");
        first = true;
        lines.reset();
        while (lines.next()) |line| {
            if (line.len == 0 or isRootLine(line)) continue;
            if (!first) try w.writeByte(',');
            first = false;
            try writeLineValue(w, line);
        }
        try w.writeByte(']');
    }
    if (root > 0) try w.writeByte('}');
    try w.writeAll("\n");
}

fn expectJson(text: []const u8, want: []const u8) !void {
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeJson(&w, text);
    try std.testing.expectEqualStrings(want, w.buffered());
}

test "request flags" {
    const a = parseRequest("-j bar state\n");
    try std.testing.expect(a.json);
    try std.testing.expectEqualStrings("bar state", a.text);
    const b = parseRequest("--json  -j net state");
    try std.testing.expect(b.json);
    try std.testing.expectEqualStrings("net state", b.text);
    const c = parseRequest("notify -j");
    try std.testing.expect(!c.json);
    try std.testing.expectEqualStrings("notify -j", c.text);
}

test "exit codes" {
    try std.testing.expectEqual(exit_ok, exitCode("ok\n"));
    try std.testing.expectEqual(exit_ok, exitCode("bar enabled=true\n"));
    try std.testing.expectEqual(exit_error, exitCode("error: bad password\n"));
    try std.testing.expectEqual(exit_usage, exitCode("error: unknown x.\nusage: calicoctl help\n"));
    try std.testing.expectEqual(exit_usage, exitCode("unknown command: x\n"));
}

test "json conversion" {
    try expectJson("ok\n", "{\"ok\":true}\n");
    try expectJson(
        "media present=true playing=false player=mpd title=A B C\n",
        "{\"head\":\"media\",\"present\":true,\"playing\":false," ++
            "\"player\":\"mpd\",\"title\":\"A B C\"}\n",
    );
    try expectJson("a.b=1\nc.d=x y\n", "{\"a.b\":1,\"c.d\":\"x y\"}\n");
    try expectJson("1\tfoot\tHi\n2\tbar\tYo\n", "[[1,\"foot\",\"Hi\"],[2,\"bar\",\"Yo\"]]\n");
    try expectJson("rounded\n", "\"rounded\"\n");
    try expectJson("ok state=idle\n", "{\"ok\":true,\"state\":\"idle\"}\n");
    try expectJson("n=007 v=-1.5 q=\"x\"\n", "{\"n\":\"007\",\"v\":-1.5,\"q\":\"\\\"x\\\"\"}\n");
    try expectJson("x=1\nline two\n", "{\"x\":1,\"items\":[\"line two\"]}\n");
}

test "normalized errors name the valid words" {
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeNormalized(&w, "calicoctl", "net", "error: unknown net command\n");
    try std.testing.expectEqualStrings(
        "error: unknown net command. Valid: state, wifi, rescan, disconnect.\n" ++
            "usage: calicoctl help net\n",
        w.buffered(),
    );
    w = .fixed(&buf);
    try writeNormalized(&w, "calicoctl", "brightnes", "unknown command: brightnes\n");
    try std.testing.expectEqualStrings(
        "error: unknown command \"brightnes\". Did you mean \"brightness\"?\n" ++
            "usage: calicoctl help\n",
        w.buffered(),
    );
    w = .fixed(&buf);
    try writeNormalized(&w, "calicoctl", "bar", "bar enabled=true\n");
    try std.testing.expectEqualStrings("bar enabled=true\n", w.buffered());
}
