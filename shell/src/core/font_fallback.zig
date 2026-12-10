// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The font choice of text.zig for one code point: the class of the code
//! point, its text or emoji presentation, and the fontconfig search for a
//! font when no open font has the glyph.
const std = @import("std");
const c = @import("c");
const memory = @import("memory.zig");

pub const Class = enum {
    /// The code point draws nothing and takes no room.
    drop,
    /// Tab, line break: one space.
    space,
    /// HarfBuzz hides it. It stays in the font of the code point before it.
    hidden,
    /// A mark on the code point before it (accent, keycap, skin tone).
    mark,
    base,
};

pub const zwj: u21 = 0x200d;
const vs_text: u21 = 0xfe0e;
const vs_emoji: u21 = 0xfe0f;

pub fn classOf(cp: u21) Class {
    return switch (cp) {
        '\t', '\n', '\r', 0x2028, 0x2029 => .space,
        0...0x08, 0x0b, 0x0c, 0x0e...0x1f, 0x7f...0x9f => .drop,
        // The default ignorable code points of Unicode.
        0xad, 0x34f, 0x61c, 0x115f, 0x1160, 0x17b4, 0x17b5, 0x180b...0x180f => .hidden,
        0x200b...0x200f, 0x202a...0x202e, 0x2060...0x206f, 0x3164 => .hidden,
        0xfe00...0xfe0f, 0xfeff, 0xffa0, 0xfff0...0xfff8 => .hidden,
        0x1bca0...0x1bca3, 0x1d173...0x1d17a, 0xe0000...0xe0fff => .hidden,
        0x300...0x34e, 0x350...0x36f => .mark,
        0x1ab0...0x1aff, 0x1dc0...0x1dff, 0x20d0...0x20ff, 0xfe20...0xfe2f => .mark,
        0x1f3fb...0x1f3ff => .mark,
        else => .base,
    };
}

/// Emoji_Presentation of Unicode: color without a variation selector.
const emoji_default = [_][2]u21{
    .{ 0x231a, 0x231b },   .{ 0x23e9, 0x23ec },   .{ 0x23f0, 0x23f0 },   .{ 0x23f3, 0x23f3 },
    .{ 0x25fd, 0x25fe },   .{ 0x2614, 0x2615 },   .{ 0x2648, 0x2653 },   .{ 0x267f, 0x267f },
    .{ 0x2693, 0x2693 },   .{ 0x26a1, 0x26a1 },   .{ 0x26aa, 0x26ab },   .{ 0x26bd, 0x26be },
    .{ 0x26c4, 0x26c5 },   .{ 0x26ce, 0x26ce },   .{ 0x26d4, 0x26d4 },   .{ 0x26ea, 0x26ea },
    .{ 0x26f2, 0x26f3 },   .{ 0x26f5, 0x26f5 },   .{ 0x26fa, 0x26fa },   .{ 0x26fd, 0x26fd },
    .{ 0x2705, 0x2705 },   .{ 0x270a, 0x270b },   .{ 0x2728, 0x2728 },   .{ 0x274c, 0x274c },
    .{ 0x274e, 0x274e },   .{ 0x2753, 0x2755 },   .{ 0x2757, 0x2757 },   .{ 0x2795, 0x2797 },
    .{ 0x27b0, 0x27b0 },   .{ 0x27bf, 0x27bf },   .{ 0x2b1b, 0x2b1c },   .{ 0x2b50, 0x2b50 },
    .{ 0x2b55, 0x2b55 },   .{ 0x1f004, 0x1f004 }, .{ 0x1f0cf, 0x1f0cf }, .{ 0x1f18e, 0x1f18e },
    .{ 0x1f191, 0x1f19a }, .{ 0x1f1e6, 0x1f1ff }, .{ 0x1f201, 0x1f201 }, .{ 0x1f21a, 0x1f21a },
    .{ 0x1f22f, 0x1f22f }, .{ 0x1f232, 0x1f236 }, .{ 0x1f238, 0x1f23a }, .{ 0x1f250, 0x1f251 },
    .{ 0x1f300, 0x1f320 }, .{ 0x1f32d, 0x1f335 }, .{ 0x1f337, 0x1f37c }, .{ 0x1f37e, 0x1f393 },
    .{ 0x1f3a0, 0x1f3ca }, .{ 0x1f3cf, 0x1f3d3 }, .{ 0x1f3e0, 0x1f3f0 }, .{ 0x1f3f4, 0x1f3f4 },
    .{ 0x1f3f8, 0x1f43e }, .{ 0x1f440, 0x1f440 }, .{ 0x1f442, 0x1f4fc }, .{ 0x1f4ff, 0x1f53d },
    .{ 0x1f54b, 0x1f54e }, .{ 0x1f550, 0x1f567 }, .{ 0x1f57a, 0x1f57a }, .{ 0x1f595, 0x1f596 },
    .{ 0x1f5a4, 0x1f5a4 }, .{ 0x1f5fb, 0x1f64f }, .{ 0x1f680, 0x1f6c5 }, .{ 0x1f6cc, 0x1f6cc },
    .{ 0x1f6d0, 0x1f6d2 }, .{ 0x1f6d5, 0x1f6d8 }, .{ 0x1f6dc, 0x1f6df }, .{ 0x1f6eb, 0x1f6ec },
    .{ 0x1f6f4, 0x1f6fc }, .{ 0x1f7e0, 0x1f7eb }, .{ 0x1f7f0, 0x1f7f0 }, .{ 0x1f90c, 0x1f93a },
    .{ 0x1f93c, 0x1f945 }, .{ 0x1f947, 0x1f9ff }, .{ 0x1fa70, 0x1fa7c }, .{ 0x1fa80, 0x1fa8a },
    .{ 0x1fa8e, 0x1fac6 }, .{ 0x1fac8, 0x1fac8 }, .{ 0x1facd, 0x1fadc }, .{ 0x1fadf, 0x1faea },
    .{ 0x1faef, 0x1faf8 },
};

fn isEmojiDefault(cp: u21) bool {
    if (cp < emoji_default[0][0]) return false;
    for (emoji_default) |r| if (cp <= r[1]) return cp >= r[0];
    return false;
}

/// One code point of a text.
pub const Item = struct {
    cp: u21,
    class: Class,
    /// The emoji font is the first choice.
    emoji: bool,
    /// The bytes are text[at..end].
    at: usize,
    end: usize,
};

/// The code points of a text. An invalid byte is an item of the class drop,
/// so a title that was cut in a character keeps its other characters.
pub const Iterator = struct {
    bytes: []const u8,
    i: usize = 0,

    pub fn next(it: *Iterator) ?Item {
        if (it.i >= it.bytes.len) return null;
        const at = it.i;
        const cp = decode(it.bytes, at) orelse {
            it.i += 1;
            return .{ .cp = 0xfffd, .class = .drop, .emoji = false, .at = at, .end = it.i };
        };
        it.i += std.unicode.utf8CodepointSequenceLength(cp) catch 1;
        const emoji = switch (decode(it.bytes, it.i) orelse 0) {
            vs_text => false,
            vs_emoji => true,
            else => isEmojiDefault(cp),
        };
        return .{ .cp = cp, .class = classOf(cp), .emoji = emoji, .at = at, .end = it.i };
    }
};

fn decode(bytes: []const u8, at: usize) ?u21 {
    if (at >= bytes.len) return null;
    const n = std.unicode.utf8ByteSequenceLength(bytes[at]) catch return null;
    if (at + n > bytes.len) return null;
    return std.unicode.utf8Decode(bytes[at..][0..n]) catch null;
}

/// True when the text shows nothing: empty, spaces, control characters.
pub fn isBlank(bytes: []const u8) bool {
    var it: Iterator = .{ .bytes = bytes };
    while (it.next()) |item| if (item.class == .base) switch (item.cp) {
        ' ', 0xa0, 0x1680, 0x2000...0x200a, 0x202f, 0x205f, 0x3000 => {},
        else => return false,
    };
    return true;
}

/// The largest cut position <= `at` that does not divide a character from
/// its marks, its variation selector or its joined emoji.
pub fn cutPoint(bytes: []const u8, at: usize) usize {
    var it: Iterator = .{ .bytes = bytes };
    var cut: usize = 0;
    var joined = false;
    while (it.next()) |item| {
        if (item.at > at) break;
        const tail = item.class == .mark or item.class == .hidden;
        if (!tail and !joined) cut = item.at;
        joined = item.cp == zwj;
    }
    return if (at >= bytes.len) bytes.len else cut;
}

/// A font file that fontconfig selected.
pub const Match = struct {
    /// The slot (text.zig openSlots) or the code point (find).
    tag: u21 = 0,
    index: c_int = 0,
    len: u16 = 0,
    path: [512]u8 = undefined,

    pub fn file(m: *const Match) [:0]const u8 {
        return m.path[0..m.len :0];
    }
};

/// The fontconfig configuration. It is open only for a search.
pub const Search = struct {
    config: ?*c.FcConfig,

    pub fn init() Search {
        return .{ .config = c.FcInitLoadConfigAndFonts() };
    }

    pub fn deinit(s: Search) void {
        if (s.config) |cfg| c.FcConfigDestroy(cfg);
        // FcDefaultSubstitute loads the default configuration. FcFini frees it.
        c.FcFini();
        memory.trimHeap();
    }

    /// The font of the pattern `p`. With `need`, the font must have this
    /// code point. False: no such font. `tag` stays as it is.
    pub fn match(s: Search, p: *c.FcPattern, need: ?u21, out: *Match) bool {
        _ = c.FcConfigSubstitute(s.config, p, c.FcMatchPattern);
        c.FcDefaultSubstitute(p);
        var res: c.FcResult = undefined;
        const m = c.FcFontMatch(s.config, p, &res) orelse return false;
        defer c.FcPatternDestroy(m);
        if (need) |cp| {
            var set: ?*c.FcCharSet = null;
            if (c.FcPatternGetCharSet(m, "charset", 0, &set) != c.FcResultMatch) return false;
            if (c.FcCharSetHasChar(set, cp) == 0) return false;
        }
        var path: [*c]c.FcChar8 = null;
        if (c.FcPatternGetString(m, "file", 0, &path) != c.FcResultMatch) return false;
        out.index = 0;
        _ = c.FcPatternGetInteger(m, "index", 0, &out.index);
        const span = std.mem.span(@as([*:0]const u8, @ptrCast(path)));
        const z = std.fmt.bufPrintSentinel(&out.path, "{s}", .{span}, 0) catch return false;
        out.len = @intCast(z.len);
        return true;
    }
};

/// Find a font for each code point of `cps`. Code points with one common
/// font give one match. The result is in `out`.
pub fn find(cps: []const u21, out: []Match) []Match {
    const search: Search = .init();
    defer search.deinit();
    var n: usize = 0;
    for (cps) |cp| {
        if (n >= out.len) break;
        var buf: [64]u8 = undefined;
        const name = std.fmt.bufPrintSentinel(
            &buf,
            "sans-serif:charset={x}:weight=regular",
            .{cp},
            0,
        ) catch continue;
        const p = c.FcNameParse(name.ptr) orelse continue;
        defer c.FcPatternDestroy(p);
        const m = &out[n];
        m.tag = cp;
        if (!search.match(p, cp, m)) continue;
        const known = for (out[0..n]) |*o| {
            if (o.index == m.index and std.mem.eql(u8, o.file(), m.file())) break true;
        } else false;
        if (!known) n += 1;
    }
    return out[0..n];
}

test "code point classes" {
    const t = std.testing;
    try t.expectEqual(Class.drop, classOf(0x07));
    try t.expectEqual(Class.drop, classOf(0x9b));
    try t.expectEqual(Class.space, classOf('\n'));
    try t.expectEqual(Class.hidden, classOf(0x200b));
    try t.expectEqual(Class.hidden, classOf(zwj));
    try t.expectEqual(Class.hidden, classOf(0xfe0f));
    try t.expectEqual(Class.mark, classOf(0x301));
    try t.expectEqual(Class.mark, classOf(0x1f3fd));
    for ([_]u21{ 'a', 0x2733, 0x2802, 0x4e2d, 0x1f600 }) |cp| {
        try t.expectEqual(Class.base, classOf(cp));
    }
}

test "text and emoji presentation" {
    const Case = struct { []const u8, bool };
    for ([_]Case{
        .{ "\u{2733}", false },          .{ "\u{2733}\u{fe0f}", true },
        .{ "\u{2733}\u{fe0e}", false },  .{ "\u{1f600}", true },
        .{ "\u{1f600}\u{fe0e}", false }, .{ "\u{231a}", true },
        .{ "1\u{fe0f}\u{20e3}", true },  .{ "1", false },
        .{ "\u{2802}", false },          .{ "\u{1f1ef}\u{1f1f5}", true },
    }) |case| {
        var it: Iterator = .{ .bytes = case[0] };
        try std.testing.expectEqual(case[1], it.next().?.emoji);
    }
}

test "an invalid byte does not stop the text" {
    var it: Iterator = .{ .bytes = "a\xe4\xb8" };
    try std.testing.expectEqual('a', it.next().?.cp);
    try std.testing.expectEqual(Class.drop, it.next().?.class);
    try std.testing.expectEqual(Class.drop, it.next().?.class);
    try std.testing.expectEqual(null, it.next());
}

test "a blank text" {
    for ([_][]const u8{ "", " \t\n", "\u{200b}\u{3000}", "\x07" }) |v| {
        try std.testing.expect(isBlank(v));
    }
    for ([_][]const u8{ "a", " \u{2733}", "\u{4e2d}" }) |v| try std.testing.expect(!isBlank(v));
}

test "a cut keeps a character whole" {
    const t = std.testing;
    try t.expectEqual(2, cutPoint("abc", 2));
    try t.expectEqual(3, cutPoint("abc", 3));
    // The selector stays with its character.
    try t.expectEqual(1, cutPoint("a\u{2733}\u{fe0f}b", 4));
    try t.expectEqual(7, cutPoint("a\u{2733}\u{fe0f}b", 7));
    // Man, joiner, laptop: one emoji.
    try t.expectEqual(0, cutPoint("\u{1f468}\u{200d}\u{1f4bb}", 7));
    try t.expectEqual(1, cutPoint("xe\u{301}", 2));
}
