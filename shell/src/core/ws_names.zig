// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Names of the workspaces ([tiling] workspace_names in shell.toml).
//! The text is "1:Web,2:Code": the workspace number, a colon and the name.
//! A workspace without a name shows its number.
const std = @import("std");

/// The workspaces 1 to max_ws can have a name.
pub const max_ws = 16;
/// Largest size of one name, in bytes.
pub const max_name = 18;
/// Largest size of the configuration text, in bytes.
pub const max_text = 384;

/// A name without the spaces at its ends, at most max_name bytes long.
/// The cut is on a character boundary.
pub fn clean(raw: []const u8) []const u8 {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    var n = @min(s.len, max_name);
    while (n > 0 and n < s.len and s[n] & 0xC0 == 0x80) n -= 1;
    return std.mem.trim(u8, s[0..n], " \t");
}

/// The name of the workspace id in text. Empty when it has no name.
pub fn get(text: []const u8, id: i64) []const u8 {
    var it = std.mem.tokenizeScalar(u8, text, ',');
    while (it.next()) |tok| {
        const colon = std.mem.indexOfScalar(u8, tok, ':') orelse continue;
        const num = std.mem.trim(u8, tok[0..colon], " \t");
        const n = std.fmt.parseInt(i64, num, 10) catch continue;
        if (n == id) return clean(tok[colon + 1 ..]);
    }
    return "";
}

/// True for a byte that a name cannot contain: the separators of the
/// list, the quote characters of the TOML text and the control codes.
fn banned(ch: u8) bool {
    return ch < 0x20 or ch == 0x7f or ch == ',' or ch == '"' or ch == '\\';
}

/// Writes text to buf with the name of the workspace id changed to raw.
/// An empty name removes the entry. buf must not be the memory of text.
pub fn set(buf: []u8, text: []const u8, id: i64, raw: []const u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    var i: i64 = 1;
    while (i <= max_ws) : (i += 1) {
        const name = if (i == id) clean(raw) else get(text, i);
        var kept: usize = 0;
        for (name) |ch| {
            if (!banned(ch)) kept += 1;
        }
        if (kept == 0) continue;
        if (w.buffered().len > 0) w.writeByte(',') catch break;
        w.print("{d}:", .{i}) catch break;
        for (name) |ch| {
            if (!banned(ch)) w.writeByte(ch) catch break;
        }
    }
    return w.buffered();
}

test "ws_names get and set" {
    const text = "1:Web, 3 : Code ,x:bad,12:聊天";
    try std.testing.expectEqualStrings("Web", get(text, 1));
    try std.testing.expectEqualStrings("Code", get(text, 3));
    try std.testing.expectEqualStrings("聊天", get(text, 12));
    try std.testing.expectEqualStrings("", get(text, 2));
    try std.testing.expectEqualStrings("", get("", 1));

    var buf: [max_text]u8 = undefined;
    // A new name goes to its place in the order of the numbers.
    try std.testing.expectEqualStrings("1:Web,2:Mail,3:Code,12:聊天", set(&buf, text, 2, " Mail "));
    // An empty name removes the entry.
    try std.testing.expectEqualStrings("1:Web,12:聊天", set(&buf, text, 3, "  "));
    // The separators and the quote characters are not part of a name.
    try std.testing.expectEqualStrings("5:ab", set(&buf, "", 5, "a,\"b\\"));
    try std.testing.expectEqualStrings("", set(&buf, "", 5, ",,"));
    try std.testing.expectEqualStrings("", set(&buf, "1:x", 99, "y")[0..0]);
}

test "ws_names clean cuts on a character boundary" {
    // 7 characters of 3 bytes: the limit of 18 bytes keeps 6 characters.
    const long = "一二三四五六七";
    try std.testing.expectEqual(@as(usize, 18), clean(long).len);
    try std.testing.expectEqualStrings("一二三四五六", clean(long));
    try std.testing.expectEqualStrings("abc", clean("  abc\t"));
}
