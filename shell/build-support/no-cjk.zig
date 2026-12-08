// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! i18n lint: user-visible text lives in shell/src/locales/ (see src/core/i18n.zig).
//! The lint fails on a Chinese or Japanese character in a string literal of a
//! Zig file in shell/src/, outside src/locales/. These literals stay allowed:
//! - literals inside test blocks (test data),
//! - literals on a line that has the comment "i18n: data", or right below
//!   such a comment line (data tables, for example pinyin or file names),
//! - all literals of a file whose first 12 lines contain "i18n: data file".
//! Use: no-cjk <file with git ls-files -z output>   (from the repository root)
const std = @import("std");
const Ast = std.zig.Ast;

const root = "shell/src/";
const skip = "shell/src/locales/";

/// True for code points of Hiragana, Katakana, CJK ideographs, CJK
/// punctuation and full-width forms.
fn isCjk(cp: u21) bool {
    return (cp >= 0x3000 and cp <= 0x30FF) or (cp >= 0x3400 and cp <= 0x9FFF) or
        (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFF00 and cp <= 0xFFEF);
}

fn hasCjk(text: []const u8) bool {
    var it = (std.unicode.Utf8View.init(text) catch return false).iterator();
    while (it.nextCodepoint()) |cp| if (isCjk(cp)) return true;
    return false;
}

fn lineStart(src: []const u8, offset: usize) usize {
    return if (std.mem.lastIndexOfScalar(u8, src[0..offset], '\n')) |i| i + 1 else 0;
}

fn marked(src: []const u8, offset: usize) bool {
    const start = lineStart(src, offset);
    const end = std.mem.indexOfScalarPos(u8, src, offset, '\n') orelse src.len;
    if (std.mem.indexOf(u8, src[start..end], "i18n: data") != null) return true;
    if (start == 0) return false;
    const prev = lineStart(src, start - 1);
    const line = std.mem.trim(u8, src[prev .. start - 1], " \t");
    return std.mem.startsWith(u8, line, "//") and std.mem.indexOf(u8, line, "i18n: data") != null;
}

/// The findings of one file: the line numbers of literals with CJK text.
pub fn findings(gpa: std.mem.Allocator, src: [:0]const u8, out: *std.ArrayList(usize)) !void {
    var head_lines: usize = 0;
    var head_end: usize = 0;
    while (head_end < src.len and head_lines < 12) : (head_end += 1) {
        if (src[head_end] == '\n') head_lines += 1;
    }
    if (std.mem.indexOf(u8, src[0..head_end], "i18n: data file") != null) return;
    var tree = try Ast.parse(gpa, src, .{});
    defer tree.deinit(gpa);
    // Byte spans of test blocks.
    var tests: std.ArrayList([2]usize) = .empty;
    defer tests.deinit(gpa);
    for (tree.rootDecls()) |decl| {
        if (tree.nodeTag(decl) != .test_decl) continue;
        const first = tree.firstToken(decl);
        const last = tree.lastToken(decl);
        try tests.append(gpa, .{ tree.tokenStart(first), tree.tokenStart(last) + 1 });
    }
    var tok: std.zig.Tokenizer = .init(src);
    var last_line: usize = 0;
    while (true) {
        const t = tok.next();
        if (t.tag == .eof) break;
        if (t.tag != .string_literal and t.tag != .multiline_string_literal_line and
            t.tag != .char_literal) continue;
        const text = src[t.loc.start..t.loc.end];
        if (!hasCjk(text)) continue;
        var in_test = false;
        for (tests.items) |sp| if (t.loc.start >= sp[0] and t.loc.start < sp[1]) {
            in_test = true;
            break;
        };
        if (in_test or marked(src, t.loc.start)) continue;
        const line = std.mem.count(u8, src[0..t.loc.start], "\n") + 1;
        if (line != last_line) try out.append(gpa, line);
        last_line = line;
    }
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return error.Usage;
    const cwd = std.Io.Dir.cwd();
    const listing = try cwd.readFileAlloc(io, args[1], gpa, .limited(16 << 20));
    defer gpa.free(listing);
    var total: usize = 0;
    var files: usize = 0;
    var lines: std.ArrayList(usize) = .empty;
    defer lines.deinit(gpa);
    var it = std.mem.splitScalar(u8, listing, 0);
    while (it.next()) |name| {
        if (!std.mem.startsWith(u8, name, root) or std.mem.startsWith(u8, name, skip)) continue;
        if (!std.mem.endsWith(u8, name, ".zig")) continue;
        const src = cwd.readFileAllocOptions(
            io,
            name,
            gpa,
            .limited(16 << 20),
            .of(u8),
            0,
        ) catch continue;
        defer gpa.free(src);
        lines.clearRetainingCapacity();
        try findings(gpa, src, &lines);
        if (lines.items.len == 0) continue;
        files += 1;
        total += lines.items.len;
        for (lines.items) |l| std.debug.print(
            "{s}:{d}: CJK text in a string literal; move it to shell/src/locales/ (i18n)\n",
            .{ name, l },
        );
    }
    if (total > 0) {
        std.debug.print("no-cjk: {d} lines in {d} files\n", .{ total, files });
        std.process.exit(1);
    }
}

test "literals with CJK text are found outside tests and marked lines" {
    const src =
        \\const a = "设置";
        \\const b = "Settings"; // 设置
        \\const c = "x"; const d = "日本語";
        \\// i18n: data
        \\const e = "拼音";
        \\const f = "数据"; // i18n: data
        \\test "t" { _ = "测试"; }
        \\
    ;
    var out: std.ArrayList(usize) = .empty;
    defer out.deinit(std.testing.allocator);
    try findings(std.testing.allocator, src, &out);
    try std.testing.expectEqualSlices(usize, &.{ 1, 3 }, out.items);
}

test "a data file is skipped" {
    var out: std.ArrayList(usize) = .empty;
    defer out.deinit(std.testing.allocator);
    try findings(std.testing.allocator, "//! i18n: data file\nconst a = \"汉字\";\n", &out);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}
