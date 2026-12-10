// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Starts the task manager window (the calico-taskmgr binary). The context
//! menus and the "taskmgr open" command use open(). The bar icon uses the
//! same command (plugins/taskmgr/run.sh).
const std = @import("std");
const c = @import("c");
const linux = std.os.linux;
const api = @import("../compositor/api.zig");
const config = @import("../core/config.zig");
const proc = @import("../core/proc.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;

/// The application id of the window (plugins/taskmgr/main.zig).
const class = "com.calico.Taskmgr";
const name = "calico-taskmgr";
const PathBuf = [std.fs.max_path_bytes]u8;

fn executable(buf: *PathBuf, comptime fmt: []const u8, args: anytype) ?[:0]const u8 {
    const p = std.fmt.bufPrintSentinel(buf, fmt, args, 0) catch return null;
    return if (c.access(p.ptr, c.X_OK) == 0) p else null;
}

fn inPath(buf: *PathBuf, dirs: []const u8) ?[:0]const u8 {
    var it = std.mem.tokenizeScalar(u8, dirs, ':');
    while (it.next()) |dir| {
        if (executable(buf, "{s}/" ++ name, .{dir})) |p| return p;
    }
    return null;
}

/// The path of the binary, or null when it is not installed. The installed
/// binary comes first. The binary next to the shell is the build tree.
pub fn find(buf: *PathBuf) ?[:0]const u8 {
    if (inPath(buf, proc.env("PATH", ""))) |p| return p;
    // The shell service has a short PATH: look in the user profiles also.
    const home = proc.env("HOME", "");
    if (home.len > 0) {
        if (executable(buf, "{s}/.nix-profile/bin/" ++ name, .{home})) |p| return p;
        if (executable(buf, "{s}/.local/bin/" ++ name, .{home})) |p| return p;
    }
    const user = proc.env("USER", "");
    const profile = "/etc/profiles/per-user/{s}/bin/" ++ name;
    if (user.len > 0) if (executable(buf, profile, .{user})) |p| return p;
    var exe: PathBuf = undefined;
    const n = linux.readlink("/proc/self/exe", &exe, exe.len);
    if (linux.errno(n) == .SUCCESS and n < exe.len) {
        const dir = std.fs.path.dirname(exe[0..n]) orelse "";
        if (executable(buf, "{s}/" ++ name, .{dir})) |p| return p;
    }
    const own = proc.env("CALICO_TASKMGR", "");
    return if (own.len > 0) executable(buf, "{s}", .{own}) else null;
}

pub fn available() bool {
    var buf: PathBuf = undefined;
    return find(&buf) != null;
}

fn windowOf(clients: []const api.Client) ?*const api.Client {
    for (clients) |*cl| {
        const cls = if (cl.class.len > 0) cl.class else cl.initialClass;
        if (std.mem.eql(u8, cls, class)) return cl;
    }
    return null;
}

/// Raise the open window, or start the program. False: the program is not
/// installed or does not start.
pub fn open(sh: *Shell, output: ?*Output) bool {
    if (sh.comp.stale and sh.comp.available) sh.comp.call(.refresh, .{});
    if (windowOf(sh.comp.snapshot.clients)) |cl| {
        // The calls below can replace the snapshot: keep the address.
        var addr: config.FixedText(48) = .{};
        addr.set(cl.address);
        const out = output orelse sh.focusedOutput();
        if (cl.minimized() and out != null) {
            sh.restoreWindow(addr.slice(), out.?);
        } else sh.comp.call(.focusWindow, .{addr.slice()});
        return true;
    }
    var buf: PathBuf = undefined;
    return proc.launch(&.{find(&buf) orelse return false});
}

test "the search reads each PATH directory and takes executable files only" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: PathBuf = undefined;
    const dir = dir_buf[0..try tmp.dir.realPath(std.testing.io, &dir_buf)];
    var list_buf: PathBuf = undefined;
    const list = try std.fmt.bufPrint(&list_buf, "/nonexistent::{s}", .{dir});
    var buf: PathBuf = undefined;
    try std.testing.expect(inPath(&buf, list) == null);

    var file_buf: PathBuf = undefined;
    const path = try std.fmt.bufPrintSentinel(&file_buf, "{s}/" ++ name, .{dir}, 0);
    try std.testing.expect(@import("../core/files.zig").writeAtomic(path, "#!/bin/sh\n"));
    _ = linux.chmod(path.ptr, 0o644);
    try std.testing.expect(inPath(&buf, list) == null);
    _ = linux.chmod(path.ptr, 0o755);
    try std.testing.expectEqualStrings(path, inPath(&buf, list).?);
}

test "the open window is found by its class" {
    const clients = [_]api.Client{
        .{ .address = "0x1", .class = "kitty" },
        .{ .address = "0x2", .initialClass = class },
    };
    try std.testing.expectEqualStrings("0x2", windowOf(&clients).?.address);
    try std.testing.expect(windowOf(clients[0..1]) == null);
}
