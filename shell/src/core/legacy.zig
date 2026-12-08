// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! One-time move of the user files of the old project name (Ryn-shell) to the
//! Calico names. For each pair, when the new folder does not exist and the old
//! folder is a real folder, the folder is renamed. Then a symbolic link with
//! the old name points to the new folder, so old hooks, scripts and Hyprland
//! configs that use the old paths still work. No file is copied or deleted.
const std = @import("std");
const linux = std.os.linux;

const Pair = struct { base: Base, old: []const u8, new: []const u8 };
const Base = enum { config, state, data, cache };

const pairs = [_]Pair{
    .{ .base = .config, .old = "ryn-shell", .new = "calico-shell" },
    .{ .base = .config, .old = "ryn-center", .new = "calico-center" },
    .{ .base = .config, .old = "ryn", .new = "calico" },
    .{ .base = .state, .old = "ryn-shell", .new = "calico-shell" },
    .{ .base = .data, .old = "ryn-shell", .new = "calico-shell" },
    .{ .base = .cache, .old = "ryn-shell", .new = "calico-shell" },
    .{ .base = .cache, .old = "ryn-center", .new = "calico-center" },
};

/// Move the folders of all pairs. env gives HOME and the XDG base folders.
/// Return the count of moved folders.
pub fn migrate(env: *const std.process.Environ.Map) usize {
    const home = env.get("HOME") orelse return 0;
    var moved: usize = 0;
    for (pairs) |p| {
        var bbuf: [std.fs.max_path_bytes]u8 = undefined;
        const base = baseDir(&bbuf, env, home, p.base) orelse continue;
        if (moveOne(base, p.old, p.new)) moved += 1;
    }
    return moved;
}

fn baseDir(buf: []u8, env: *const std.process.Environ.Map, home: []const u8, b: Base) ?[]const u8 {
    const name, const rel = switch (b) {
        .config => .{ "XDG_CONFIG_HOME", ".config" },
        .state => .{ "XDG_STATE_HOME", ".local/state" },
        .data => .{ "XDG_DATA_HOME", ".local/share" },
        .cache => .{ "XDG_CACHE_HOME", ".cache" },
    };
    if (env.get(name)) |v| if (v.len > 0 and v[0] == '/') return v;
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ home, rel }) catch null;
}

/// Rename base/old to base/new and link base/old -> new. True when it moved.
pub fn moveOne(base: []const u8, old: []const u8, new: []const u8) bool {
    var obuf: [std.fs.max_path_bytes]u8 = undefined;
    var nbuf: [std.fs.max_path_bytes]u8 = undefined;
    var tbuf: [256]u8 = undefined;
    const op = std.fmt.bufPrintSentinel(&obuf, "{s}/{s}", .{ base, old }, 0) catch return false;
    const np = std.fmt.bufPrintSentinel(&nbuf, "{s}/{s}", .{ base, new }, 0) catch return false;
    const target = std.fmt.bufPrintSentinel(&tbuf, "{s}", .{new}, 0) catch return false;
    // The new folder exists (or is a link): nothing to do.
    if (kind(np) != null) return false;
    if (kind(op) != linux.S.IFDIR) return false;
    if (linux.errno(linux.rename(op.ptr, np.ptr)) != .SUCCESS) return false;
    _ = linux.symlink(target.ptr, op.ptr);
    return true;
}

/// The file type of path (not following a symbolic link), or null.
fn kind(path: [:0]const u8) ?u32 {
    var st: linux.Statx = undefined;
    const rc = linux.statx(
        linux.AT.FDCWD,
        path.ptr,
        linux.AT.SYMLINK_NOFOLLOW,
        .{ .TYPE = true },
        &st,
    );
    if (linux.errno(rc) != .SUCCESS) return null;
    return st.mode & linux.S.IFMT;
}

test "moveOne renames the old folder and links the old name" {
    const files = @import("files.zig");
    const c = @import("c");
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmpl = "/tmp/calico-legacy-test-XXXXXX".*;
    const raw = c.mkdtemp(&tmpl) orelse return error.SkipZigTest;
    const base = std.mem.sliceTo(raw, 0);
    defer for ([_][]const u8{
        "/calico-shell/shell.toml",
        "/ryn-shell",
        "/calico-shell",
        "",
    }) |tail| {
        var d: [512]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&d, "{s}{s}", .{ base, tail }, 0) catch unreachable;
        if (linux.errno(linux.unlink(z.ptr)) != .SUCCESS) _ = linux.rmdir(z.ptr);
    };
    var p: [512]u8 = undefined;
    try std.testing.expect(files.makePath(try std.fmt.bufPrint(&p, "{s}/ryn-shell", .{base})));
    const old_file = try std.fmt.bufPrintSentinel(&p, "{s}/ryn-shell/shell.toml", .{base}, 0);
    try std.testing.expect(files.writeAtomic(old_file, "version = 1\n"));
    try std.testing.expect(moveOne(base, "ryn-shell", "calico-shell"));
    // The file is in the new folder and readable through the old name.
    var q: [512]u8 = undefined;
    const new_file = try std.fmt.bufPrintSentinel(&q, "{s}/calico-shell/shell.toml", .{base}, 0);
    const n1 = files.read(a, new_file, 64) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("version = 1\n", n1);
    const o1 = files.read(
        a,
        try std.fmt.bufPrintSentinel(&p, "{s}/ryn-shell/shell.toml", .{base}, 0),
        64,
    ) orelse
        return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("version = 1\n", o1);
    var lbuf: [64]u8 = undefined;
    const link = try std.fmt.bufPrintSentinel(&p, "{s}/ryn-shell", .{base}, 0);
    const n = linux.readlink(link.ptr, &lbuf, lbuf.len);
    try std.testing.expectEqualStrings("calico-shell", lbuf[0..n]);
    // A second run does nothing. A missing old folder does nothing.
    try std.testing.expect(!moveOne(base, "ryn-shell", "calico-shell"));
    try std.testing.expect(!moveOne(base, "ryn-center", "calico-center"));
}
