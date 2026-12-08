// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Compositor SDK: the generated include file of a driver. A driver renders
//! the settings of the shell as text in the language of its compositor. The
//! functions here write that text and add the include line to the
//! configuration file of the user.
const std = @import("std");
const files = @import("../core/files.zig");

/// Add `snippet` (the include line) to the end of the file `path` of the
/// user. The file must exist. A file that contains one of `markers` has the
/// include line already and does not change. `a` is an arena.
pub fn ensureHook(
    a: std.mem.Allocator,
    path: [:0]const u8,
    markers: []const []const u8,
    snippet: []const u8,
) bool {
    const text = files.read(a, path, 256 << 10) orelse return false;
    for (markers) |m| if (std.mem.indexOf(u8, text, m) != null) return true;
    return files.writeAtomicSlices(path, &.{ text, snippet });
}

/// Write `text` to the include file `path` in one atomic step. `dir` is the
/// directory of the file. This function makes the directory if necessary.
pub fn sync(dir: []const u8, path: []const u8, text: []const u8) bool {
    _ = files.makePath(dir);
    return files.writeAtomic(path, text);
}

/// True when the include file `path` holds `text` already. Then the driver
/// does not write the file and does not send it to the compositor again.
pub fn same(a: std.mem.Allocator, path: [:0]const u8, text: []const u8) bool {
    const old = files.read(a, path, 1 << 16) orelse return false;
    return std.mem.eql(u8, old, text);
}

test "ensureHook adds the include line one time and same compares the text" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const user = files.joinZ(a, &.{ dir, "user.conf" }).?;
    const gen = files.joinZ(a, &.{ dir, "gen" }).?;
    const out = files.joinZ(a, &.{ gen, "out.conf" }).?;
    const markers = [_][]const u8{"gen/out.conf"};
    const line = "include gen/out.conf\n";
    try std.testing.expect(!ensureHook(a, user, &markers, line));
    try std.testing.expect(files.writeAtomic(user, "a = 1\n"));
    try std.testing.expect(ensureHook(a, user, &markers, line));
    try std.testing.expect(ensureHook(a, user, &markers, line));
    try std.testing.expectEqualStrings("a = 1\n" ++ line, files.read(a, user, 1 << 10).?);
    try std.testing.expect(!same(a, out, "x"));
    try std.testing.expect(sync(gen, out, "x"));
    try std.testing.expect(same(a, out, "x"));
}
