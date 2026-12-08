// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The wallpaper provider contribution. A plugin declares the
//! "wallpaper.*" keys in plugin.toml (see docs/plugins.md). The provider draws
//! a live wallpaper below the desktop surface. The shell finds the provider
//! among the enabled plugins and runs its commands. The shell knows no
//! provider by name. A disabled plugin is never a provider.
const std = @import("std");
const linux = std.os.linux;
const proc = @import("../core/proc.zig");
const plugins = @import("plugins.zig");
pub const Plugin = plugins.Plugin;

/// The first enabled plugin that declares a wallpaper provider.
pub fn find(list: []const Plugin) ?*const Plugin {
    for (list) |*p| if (p.enabled and p.wallpaper.declared()) return p;
    return null;
}

/// The plugin with this id, also when it is disabled. The shell uses it once
/// to stop a provider after the user disables its plugin.
pub fn byId(list: []const Plugin, id: []const u8) ?*const Plugin {
    if (id.len == 0) return null;
    for (list) |*p| if (p.id.eqlStr(id) and p.wallpaper.declared()) return p;
    return null;
}

/// Run a provider command in the background. The shell gives `arg` as $1.
pub fn run(p: *const Plugin, cmd: []const u8, arg: []const u8) bool {
    if (cmd.len == 0) return false;
    var cmd_buf: [320]u8 = undefined;
    const full = std.fmt.bufPrint(&cmd_buf, "{s} \"$1\"", .{cmd}) catch return false;
    var sh_buf: [2048]u8 = undefined;
    const line = plugins.buildShellCmd(&sh_buf, p, full) orelse return false;
    return proc.launch(&.{ "/bin/sh", "-c", line, "sh", arg });
}

/// True when `path` exists; for a Unix domain socket, also probes liveness
/// so a stale dead socket file from an earlier session does not count as ready.
pub fn pathReady(path: [:0]const u8) bool {
    var st: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, path.ptr, 0, .{ .TYPE = true }, &st);
    if (linux.errno(rc) != .SUCCESS) return false;
    if ((st.mode & linux.S.IFMT) != linux.S.IFSOCK) return true;
    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    if (path.len == 0 or path.len >= addr.path.len) return false;
    _ = std.fmt.bufPrint(&addr.path, "{s}", .{path}) catch return false;
    const flags = linux.SOCK.STREAM | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC;
    const s = linux.socket(linux.AF.UNIX, flags, 0);
    if (linux.errno(s) != .SUCCESS) return false;
    const fd: i32 = @intCast(s);
    defer _ = linux.close(fd);
    const e = linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)));
    return e == .SUCCESS or e == .INPROGRESS or e == .AGAIN;
}

/// True when the ready path of the provider exists and (if a socket) accepts connections.
pub fn ready(p: *const Plugin) bool {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = plugins.expandPath(&buf, p, p.wallpaper.ready.slice()) orelse return false;
    return pathReady(path);
}

/// Show `media` (apply), or show the last media again (resume).
pub fn show(p: *const Plugin, media: []const u8) void {
    const w = &p.wallpaper;
    _ = if (media.len > 0) run(p, w.apply.slice(), media) else run(p, w.@"resume".slice(), "");
}

/// Bring the provider to the wanted state. Returns true when the provider
/// was started: the caller then waits for the ready path and calls show.
pub fn sync(p: *const Plugin, enabled: bool, media: []const u8) bool {
    if (!enabled) {
        _ = run(p, p.wallpaper.stop.slice(), "");
        return false;
    }
    if (ready(p)) {
        show(p, media);
        return false;
    }
    return run(p, p.wallpaper.start.slice(), "");
}

/// Command line that prints the media path of the provider.
pub fn mediaCmd(buf: []u8, p: *const Plugin) ?[]const u8 {
    if (p.wallpaper.media.len == 0) return null;
    return plugins.buildShellCmd(buf, p, p.wallpaper.media.slice());
}

/// Directory that holds the state file of the provider (the shell watches it).
pub fn stateDir(buf: []u8, p: *const Plugin) ?[:0]const u8 {
    var full: [std.fs.max_path_bytes]u8 = undefined;
    const path = plugins.expandPath(&full, p, p.wallpaper.state.slice()) orelse return null;
    const dir = std.fs.path.dirname(path) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}", .{dir}, 0) catch null;
}

test "provider lookup ignores disabled plugins" {
    var list: [2]Plugin = .{ .{}, .{} };
    list[0].id.set("off");
    list[0].enabled = false;
    list[0].wallpaper.start.set("./w.sh start");
    list[0].wallpaper.ready.set("/run/w.sock");
    list[1].id.set("plain");
    try std.testing.expect(find(&list) == null);
    try std.testing.expect(byId(&list, "off") == &list[0]);
    list[0].enabled = true;
    try std.testing.expect(find(&list) == &list[0]);
}

test "pathReady rejects stale Unix sockets and accepts listening ones" {
    var pbuf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(
        &pbuf,
        "/tmp/calico-wp-{d}.sock",
        .{linux.getpid()},
        0,
    );
    _ = linux.unlink(path.ptr);
    defer _ = linux.unlink(path.ptr);
    try std.testing.expect(!pathReady(path));
    try std.testing.expect(pathReady("/dev/null"));

    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    _ = try std.fmt.bufPrint(&addr.path, "{s}", .{path});
    const flags = linux.SOCK.STREAM | linux.SOCK.CLOEXEC;
    const s = linux.socket(linux.AF.UNIX, flags, 0);
    try std.testing.expect(linux.errno(s) == .SUCCESS);
    const srv: i32 = @intCast(s);
    var srv_open = true;
    defer if (srv_open) {
        _ = linux.close(srv);
    };

    const brc = linux.bind(srv, @ptrCast(&addr), @sizeOf(linux.sockaddr.un));
    try std.testing.expect(linux.errno(brc) == .SUCCESS);
    try std.testing.expect(!pathReady(path));

    try std.testing.expect(linux.errno(linux.listen(srv, 4)) == .SUCCESS);
    try std.testing.expect(pathReady(path));

    _ = linux.close(srv);
    srv_open = false;
    try std.testing.expect(!pathReady(path));
}
