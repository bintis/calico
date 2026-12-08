// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Move files to the trash (freedesktop.org Trash specification 1.0, home
//! trash only): $XDG_DATA_HOME/Trash/info/<name>.trashinfo is created first
//! (O_EXCL reserves the name), then the file is renamed into Trash/files.
//! A file on another file system gives error.CrossDevice; the caller then
//! uses "gio trash". Files are never deleted.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const files = @import("../core/files.zig");

pub const Error = error{ NoTrash, CrossDevice, Failed, NameTooLong };

/// $XDG_DATA_HOME/Trash (default ~/.local/share/Trash).
pub fn root(a: std.mem.Allocator) ?[]const u8 {
    const data = files.baseDir(a, "XDG_DATA_HOME", ".local/share") orelse return null;
    return std.fmt.allocPrint(a, "{s}/Trash", .{data}) catch null;
}

/// Move one file or directory (absolute path) into the trash at trash_root.
pub fn move(trash_root: []const u8, path: []const u8, now_s: i64) Error!void {
    var b_files: [std.fs.max_path_bytes]u8 = undefined;
    var b_info: [std.fs.max_path_bytes]u8 = undefined;
    const files_dir = std.fmt.bufPrint(&b_files, "{s}/files", .{trash_root}) catch return error.NameTooLong;
    const info_dir = std.fmt.bufPrint(&b_info, "{s}/info", .{trash_root}) catch return error.NameTooLong;
    if (!files.makePath(files_dir) or !files.makePath(info_dir)) return error.NoTrash;
    const base = std.fs.path.basename(path);
    var info_text: [std.fs.max_path_bytes * 3 + 128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&info_text);
    w.writeAll("[Trash Info]\nPath=") catch return error.NameTooLong;
    percentEncode(&w, path) catch return error.NameTooLong;
    var date: [32]u8 = undefined;
    w.print("\nDeletionDate={s}\n", .{localDate(&date, now_s)}) catch return error.NameTooLong;
    const text = w.buffered();
    var n: u32 = 1;
    while (n < 10000) : (n += 1) {
        var b_name: [512]u8 = undefined;
        const name = uniqueName(&b_name, base, n) orelse return error.NameTooLong;
        var b_ipath: [std.fs.max_path_bytes]u8 = undefined;
        var b_fpath: [std.fs.max_path_bytes]u8 = undefined;
        var b_src: [std.fs.max_path_bytes]u8 = undefined;
        const ipath = std.fmt.bufPrintSentinel(&b_ipath, "{s}/info/{s}.trashinfo", .{ trash_root, name }, 0) catch return error.NameTooLong;
        const fpath = std.fmt.bufPrintSentinel(&b_fpath, "{s}/files/{s}", .{ trash_root, name }, 0) catch return error.NameTooLong;
        const src = std.fmt.bufPrintSentinel(&b_src, "{s}", .{path}, 0) catch return error.NameTooLong;
        const rc = linux.open(ipath.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o600);
        const e = linux.errno(rc);
        if (e == .EXIST) continue;
        if (e != .SUCCESS) return error.NoTrash;
        const fd: i32 = @intCast(rc);
        const written = linux.write(fd, text.ptr, text.len);
        _ = linux.close(fd);
        if (linux.errno(written) != .SUCCESS or written != text.len) {
            _ = linux.unlink(ipath.ptr);
            return error.Failed;
        }
        const mv = linux.errno(linux.renameat2(linux.AT.FDCWD, src.ptr, linux.AT.FDCWD, fpath.ptr, .{ .NOREPLACE = true }));
        if (mv == .SUCCESS) return;
        _ = linux.unlink(ipath.ptr);
        if (mv == .EXIST) continue;
        if (mv == .XDEV) return error.CrossDevice;
        return error.Failed;
    }
    return error.Failed;
}

/// "name" for n = 1, else "stem.n.ext" ("name.n" without an extension).
pub fn uniqueName(buffer: []u8, base: []const u8, n: u32) ?[]const u8 {
    if (n <= 1) return std.fmt.bufPrint(buffer, "{s}", .{base}) catch null;
    const dot = std.mem.lastIndexOfScalar(u8, base, '.');
    if (dot) |d| if (d > 0) return std.fmt.bufPrint(buffer, "{s}.{d}{s}", .{ base[0..d], n, base[d..] }) catch null;
    return std.fmt.bufPrint(buffer, "{s}.{d}", .{ base, n }) catch null;
}

/// RFC 2396 path escaping (unreserved characters and "/" stay).
pub fn percentEncode(w: *std.Io.Writer, path: []const u8) !void {
    for (path) |ch| {
        const keep = std.ascii.isAlphanumeric(ch) or ch == '/' or ch == '-' or ch == '_' or ch == '.' or ch == '~';
        if (keep) try w.writeByte(ch) else try w.print("%{X:0>2}", .{ch});
    }
}

fn localDate(buffer: *[32]u8, now_s: i64) []const u8 {
    var t: c.time_t = @intCast(now_s);
    var tm: c.struct_tm = undefined;
    if (c.localtime_r(&t, &tm) == null) return "1970-01-01T00:00:00";
    return std.fmt.bufPrint(buffer, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}", .{
        @as(u32, @intCast(tm.tm_year + 1900)), @as(u32, @intCast(tm.tm_mon + 1)), @as(u32, @intCast(tm.tm_mday)),
        @as(u32, @intCast(tm.tm_hour)),        @as(u32, @intCast(tm.tm_min)),     @as(u32, @intCast(tm.tm_sec)),
    }) catch "1970-01-01T00:00:00";
}

test "trash names and escaping" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("a.txt", uniqueName(&b, "a.txt", 1).?);
    try std.testing.expectEqualStrings("a.2.txt", uniqueName(&b, "a.txt", 2).?);
    try std.testing.expectEqualStrings(".bashrc.3", uniqueName(&b, ".bashrc", 3).?);
    try std.testing.expectEqualStrings("dir.2", uniqueName(&b, "dir", 2).?);
    var out: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&out);
    try percentEncode(&w, "/home/u/桌面/a b.txt");
    try std.testing.expectEqualStrings("/home/u/%E6%A1%8C%E9%9D%A2/a%20b.txt", w.buffered());
}

test "move a file into a trash directory" {
    var template = "/tmp/calico-trash-test-XXXXXX".*;
    const dir = c.mkdtemp(&template) orelse return error.SkipZigTest;
    const d = std.mem.span(dir);
    var b1: [256]u8 = undefined;
    var b2: [256]u8 = undefined;
    const file = try std.fmt.bufPrintSentinel(&b1, "{s}/note.txt", .{d}, 0);
    const trash_root = try std.fmt.bufPrint(&b2, "{s}/Trash", .{d});
    for (0..2) |_| {
        const fd = linux.open(file.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .CLOEXEC = true }, 0o644);
        try std.testing.expect(linux.errno(fd) == .SUCCESS);
        _ = linux.close(@intCast(fd));
        try move(trash_root, file, 0);
    }
    try std.testing.expect(!files.exists(file));
    var b3: [256]u8 = undefined;
    const names = [_][]const u8{ "files/note.txt", "files/note.2.txt", "info/note.txt.trashinfo", "info/note.2.txt.trashinfo" };
    for (names) |n| {
        const p = try std.fmt.bufPrintSentinel(&b3, "{s}/{s}", .{ trash_root, n }, 0);
        try std.testing.expect(files.exists(p));
        _ = linux.unlink(p.ptr);
    }
    for ([_][]const u8{ "Trash/files", "Trash/info", "Trash", "" }) |n| {
        const p = try std.fmt.bufPrintSentinel(&b3, "{s}/{s}", .{ d, n }, 0);
        _ = linux.rmdir(p.ptr);
    }
}
