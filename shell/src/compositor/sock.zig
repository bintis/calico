// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Compositor SDK: UNIX socket helpers of the drivers. Connect, send one
//! request and read the reply (300 ms timeout), read event lines.
const std = @import("std");
const linux = std.os.linux;

pub fn connect(p: []const u8) ?i32 {
    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    if (p.len == 0 or p.len >= addr.path.len) return null;
    _ = std.fmt.bufPrint(&addr.path, "{s}", .{p}) catch return null;
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    if (linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) != .SUCCESS) {
        _ = linux.close(fd);
        return null;
    }
    return fd;
}

/// Send both parts as one request. A fixed buffer allocator cuts a longer reply.
pub fn request(a: std.mem.Allocator, p: []const u8, parts: [2][]const u8) ![]u8 {
    const fd = connect(p) orelse return error.Connect;
    defer _ = linux.close(fd);
    const t = std.mem.asBytes(&linux.timeval{ .sec = 0, .usec = 300_000 });
    for ([_]u32{ linux.SO.RCVTIMEO, linux.SO.SNDTIMEO }) |opt|
        _ = linux.setsockopt(fd, linux.SOL.SOCKET, opt, t, t.len);
    var iov: [2]std.posix.iovec_const = undefined;
    for (&iov, parts) |*v, s| v.* = .{ .base = s.ptr, .len = s.len };
    if (linux.writev(fd, &iov, 2) != parts[0].len + parts[1].len) return error.Write;
    var out: std.ArrayList(u8) = .empty;
    while (out.items.len < 4 << 20) {
        if (out.capacity == out.items.len) {
            var waiting: i32 = 0; // reply bytes that wait in the socket
            _ = linux.ioctl(fd, linux.T.FIONREAD, @intFromPtr(&waiting));
            out.ensureTotalCapacityPrecise(a, out.capacity + @abs(waiting) + 256) catch break;
        }
        const n = linux.read(fd, out.unusedCapacitySlice().ptr, out.capacity - out.items.len);
        if (linux.errno(n) != .SUCCESS) return error.Read;
        if (n == 0) break;
        out.items.len += n;
    }
    return out.items;
}

/// The lines that wait in a non-blocking socket. `line` holds a partial
/// line between two wakes of the socket. A line longer than 4096 bytes is cut.
pub const Lines = struct {
    fd: i32,
    gpa: std.mem.Allocator,
    line: *std.ArrayList(u8),
    chunk: [4096]u8 = undefined,
    at: usize = 0,
    end: usize = 0,
    returned: bool = false,
    /// True after `next` gave null because the peer closed the socket.
    closed: bool = false,

    /// The next full line without its newline. Null when no more bytes wait.
    pub fn next(r: *Lines) ?[]const u8 {
        if (r.returned) r.line.clearRetainingCapacity();
        r.returned = false;
        while (true) {
            while (r.at < r.end) {
                const byte = r.chunk[r.at];
                r.at += 1;
                r.returned = byte == '\n';
                if (r.returned) return r.line.items;
                if (r.line.items.len < r.chunk.len) r.line.append(r.gpa, byte) catch {};
            }
            const rc = linux.recvfrom(r.fd, &r.chunk, r.chunk.len, linux.MSG.DONTWAIT, null, null);
            const e = linux.errno(rc);
            if (e == .AGAIN) return null;
            r.closed = e != .SUCCESS or rc == 0;
            if (r.closed) return null;
            r.at = 0;
            r.end = rc;
        }
    }
};
