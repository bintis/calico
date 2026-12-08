// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! File types for the desktop icons: the media type of a file name from the
//! shared MIME database (globs2 in $XDG_DATA_HOME/mime and
//! $XDG_DATA_DIRS/mime) or a small built-in table, and the icon names to try
//! for a media type (icon theme contexts MimeTypes and Places, design 5.7).
const std = @import("std");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");

pub const directory = "inode/directory";
pub const unknown = "application/octet-stream";

/// The text of the database files, read once for one directory scan.
pub const Db = struct {
    globs: []const u8 = "",
    generic: []const u8 = "",

    pub fn load(a: std.mem.Allocator) Db {
        var globs: std.ArrayList(u8) = .empty;
        var generic: std.ArrayList(u8) = .empty;
        var dirs: std.ArrayList([]const u8) = .empty;
        if (files.baseDir(a, "XDG_DATA_HOME", ".local/share")) |d| dirs.append(a, d) catch {};
        var it = std.mem.tokenizeScalar(u8, proc.env("XDG_DATA_DIRS", "/usr/local/share:/usr/share"), ':');
        while (it.next()) |d| dirs.append(a, d) catch {};
        for (dirs.items) |d| {
            if (files.joinZ(a, &.{ d, "mime/globs2" })) |p| if (files.read(a, p, 4 << 20)) |t| {
                globs.appendSlice(a, t) catch {};
                globs.append(a, '\n') catch {};
            };
            if (files.joinZ(a, &.{ d, "mime/generic-icons" })) |p| if (files.read(a, p, 1 << 20)) |t| {
                generic.appendSlice(a, t) catch {};
                generic.append(a, '\n') catch {};
            };
        }
        return .{ .globs = globs.items, .generic = generic.items };
    }

    /// The media type of a file name (highest weight, then longest glob).
    pub fn guess(db: *const Db, name: []const u8) []const u8 {
        var best: []const u8 = "";
        var best_weight: u32 = 0;
        var best_len: usize = 0;
        var best_cs = false;
        var lines = std.mem.splitScalar(u8, db.globs, '\n');
        while (lines.next()) |line| {
            if (line.len == 0 or line[0] == '#') continue;
            var parts = std.mem.splitScalar(u8, line, ':');
            const weight = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue;
            const mime = parts.next() orelse continue;
            const glob = parts.next() orelse continue;
            const flags = parts.rest();
            const cs = std.mem.indexOf(u8, flags, "cs") != null;
            if (!globMatch(glob, name, cs)) continue;
            // Order: weight, then case-sensitive globs, then longer globs.
            const better = best.len == 0 or weight > best_weight or (weight == best_weight and
                ((cs and !best_cs) or (cs == best_cs and glob.len > best_len)));
            if (better) {
                best = mime;
                best_weight = weight;
                best_len = glob.len;
                best_cs = cs;
            }
        }
        if (best.len > 0) return best;
        return builtin(name) orelse unknown;
    }

    /// The generic icon of a media type (generic-icons file), or null.
    pub fn genericIcon(db: *const Db, mime: []const u8) ?[]const u8 {
        var lines = std.mem.splitScalar(u8, db.generic, '\n');
        while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            if (std.mem.eql(u8, line[0..colon], mime)) return std.mem.trim(u8, line[colon + 1 ..], " \r");
        }
        return null;
    }

    /// Icon names to try, best first (at most 5).
    pub fn iconNames(db: *const Db, a: std.mem.Allocator, mime: []const u8, out: *[5][]const u8) [][]const u8 {
        var n: usize = 0;
        if (std.mem.eql(u8, mime, directory)) {
            out[0] = "folder";
            out[1] = "inode-directory";
            return out[0..2];
        }
        if (a.dupe(u8, mime)) |dashed| {
            std.mem.replaceScalar(u8, dashed, '/', '-');
            out[n] = dashed;
            n += 1;
        } else |_| {}
        if (db.genericIcon(mime)) |g| {
            out[n] = g;
            n += 1;
        }
        const slash = std.mem.indexOfScalar(u8, mime, '/') orelse mime.len;
        const media = mime[0..slash];
        const known = [_][]const u8{ "audio", "video", "image", "text", "font", "package" };
        for (known) |k| if (std.mem.eql(u8, media, k)) {
            out[n] = std.fmt.allocPrint(a, "{s}-x-generic", .{k}) catch "text-x-generic";
            n += 1;
            break;
        };
        out[n] = if (std.mem.eql(u8, media, "application")) "application-x-generic" else "text-x-generic";
        n += 1;
        out[n] = "unknown";
        n += 1;
        return out[0..n];
    }
};

/// "*.ext" (suffix) and plain names; other globs do not match.
pub fn globMatch(glob: []const u8, name: []const u8, case_sensitive: bool) bool {
    if (glob.len == 0) return false;
    const wild = "*?[";
    if (glob[0] == '*') {
        const suffix = glob[1..];
        if (suffix.len == 0 or std.mem.indexOfAny(u8, suffix, wild) != null) return false;
        if (name.len <= suffix.len) return false;
        const tail = name[name.len - suffix.len ..];
        return if (case_sensitive) std.mem.eql(u8, tail, suffix) else std.ascii.eqlIgnoreCase(tail, suffix);
    }
    if (std.mem.indexOfAny(u8, glob, wild) != null) return false;
    return if (case_sensitive) std.mem.eql(u8, glob, name) else std.ascii.eqlIgnoreCase(glob, name);
}

const table = [_][2][]const u8{
    .{ "png", "image/png" },                               .{ "jpg", "image/jpeg" },                                                               .{ "jpeg", "image/jpeg" },
    .{ "gif", "image/gif" },                               .{ "webp", "image/webp" },                                                              .{ "svg", "image/svg+xml" },
    .{ "txt", "text/plain" },                              .{ "md", "text/markdown" },                                                             .{ "pdf", "application/pdf" },
    .{ "zip", "application/zip" },                         .{ "gz", "application/gzip" },                                                          .{ "tar", "application/x-tar" },
    .{ "xz", "application/x-xz" },                         .{ "7z", "application/x-7z-compressed" },                                               .{ "mp3", "audio/mpeg" },
    .{ "flac", "audio/flac" },                             .{ "ogg", "audio/ogg" },                                                                .{ "wav", "audio/x-wav" },
    .{ "mp4", "video/mp4" },                               .{ "mkv", "video/x-matroska" },                                                         .{ "webm", "video/webm" },
    .{ "sh", "application/x-shellscript" },                .{ "py", "text/x-python" },                                                             .{ "c", "text/x-csrc" },
    .{ "h", "text/x-chdr" },                               .{ "zig", "text/x-zig" },                                                               .{ "html", "text/html" },
    .{ "json", "application/json" },                       .{ "desktop", "application/x-desktop" },                                                .{ "iso", "application/x-cd-image" },
    .{ "odt", "application/vnd.oasis.opendocument.text" }, .{ "docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document" }, .{ "xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" },
};

fn builtin(name: []const u8) ?[]const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return null;
    if (dot == 0) return null;
    const ext = name[dot + 1 ..];
    for (table) |row| if (std.ascii.eqlIgnoreCase(row[0], ext)) return row[1];
    return null;
}

test "glob matching and guesses" {
    try std.testing.expect(globMatch("*.png", "a.PNG", false));
    try std.testing.expect(!globMatch("*.png", "a.PNG", true));
    try std.testing.expect(globMatch("Makefile", "makefile", false));
    try std.testing.expect(!globMatch("*.[ch]", "a.c", false));
    const db: Db = .{
        .globs = "50:text/x-csrc:*.c\n50:text/x-c++src:*.C:cs\n55:application/x-compressed-tar:*.tar.gz\n50:application/gzip:*.gz\n",
        .generic = "text/x-csrc:text-x-script\n",
    };
    try std.testing.expectEqualStrings("application/x-compressed-tar", db.guess("a.tar.gz"));
    try std.testing.expectEqualStrings("text/x-c++src", db.guess("b.C"));
    try std.testing.expectEqualStrings("text/x-csrc", db.guess("b.c"));
    try std.testing.expectEqualStrings("image/png", db.guess("p.png"));
    try std.testing.expectEqualStrings(unknown, db.guess("noext"));
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var out: [5][]const u8 = undefined;
    const names = db.iconNames(arena.allocator(), "text/x-csrc", &out);
    try std.testing.expectEqualStrings("text-x-csrc", names[0]);
    try std.testing.expectEqualStrings("text-x-script", names[1]);
    try std.testing.expectEqualStrings("text-x-generic", names[2]);
}
