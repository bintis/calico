// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Control socket: $XDG_RUNTIME_DIR/calico-shell.sock. One command per
//! connection, one text answer. Commands: quit, state, anim, tick, trim.
const std = @import("std");
const linux = std.os.linux;

pub const max_cmd_bytes: usize = 4096;
pub const max_reply_bytes: usize = 65536;

pub fn listen(path: []const u8) !i32 {
    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    if (path.len >= addr.path.len) return error.PathTooLong;
    @memcpy(addr.path[0..path.len], path);
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
    if (linux.errno(rc) != .SUCCESS) return error.Socket;
    const fd: i32 = @intCast(rc);
    errdefer _ = linux.close(fd);
    var z: [109]u8 = @splat(0);
    @memcpy(z[0..path.len], path);
    _ = linux.unlink(@ptrCast(&z));
    if (linux.errno(linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) != .SUCCESS) return error.Bind;
    if (linux.errno(linux.listen(fd, 4)) != .SUCCESS) return error.Listen;
    return fd;
}

/// Accept one connection and read its command. The caller answers with
/// reply() and then closes the connection.
pub fn accept(fd: i32, buffer: []u8) ?struct { conn: i32, command: []const u8 } {
    const rc = linux.accept4(fd, null, null, linux.SOCK.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return null;
    const conn: i32 = @intCast(rc);
    const n = linux.read(conn, buffer.ptr, buffer.len);
    if (linux.errno(n) != .SUCCESS) {
        _ = linux.close(conn);
        return null;
    }
    return .{ .conn = conn, .command = std.mem.trim(u8, buffer[0..n], " \n") };
}

pub fn reply(conn: i32, text: []const u8) void {
    _ = linux.write(conn, text.ptr, text.len);
    _ = linux.close(conn);
}

/// Client side: send a command and copy the answer to out.
pub fn send(path: []const u8, command: []const u8, out: []u8) ![]const u8 {
    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    if (path.len >= addr.path.len) return error.PathTooLong;
    @memcpy(addr.path[0..path.len], path);
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return error.Socket;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    if (linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) != .SUCCESS) return error.Connect;
    _ = linux.write(fd, command.ptr, command.len);
    _ = linux.shutdown(fd, linux.SHUT.WR);
    var used: usize = 0;
    while (used < out.len) {
        const n = linux.read(fd, out[used..].ptr, out.len - used);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        used += n;
    }
    return out[0..used];
}
