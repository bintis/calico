// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Compositor SDK: JSON lines on a UNIX socket. One request is one line of
//! JSON text. One reply is one line. An event stream has one line for each
//! event. This file has no name of a compositor.
const std = @import("std");
const linux = std.os.linux;
const sock = @import("sock.zig");

/// The longest line that a request or a reader accepts.
pub const max_line = 4 << 20;
/// A reader that is empty releases a buffer larger than this.
const keep = 16 << 10;

/// Connect to `path` and send `line` and a newline. A send or a blocking read on
/// the descriptor waits 300 ms at most. Null: no connection, or no full send.
pub fn open(path: []const u8, line: []const u8) ?i32 {
    const fd = sock.connect(path) orelse return null;
    const t = std.mem.asBytes(&linux.timeval{ .sec = 0, .usec = 300_000 });
    for ([_]u32{ linux.SO.RCVTIMEO, linux.SO.SNDTIMEO }) |opt|
        _ = linux.setsockopt(fd, linux.SOL.SOCKET, opt, t, t.len);
    var iov: [2]std.posix.iovec_const = undefined;
    for (&iov, [2][]const u8{ line, "\n" }) |*v, s| v.* = .{ .base = s.ptr, .len = s.len };
    if (linux.writev(fd, &iov, 2) == line.len + 1) return fd;
    _ = linux.close(fd);
    return null;
}

/// One request on a short connection. The result is the reply line without
/// its newline. `a` holds the reply: with a fixed buffer allocator, the
/// request uses no heap memory.
pub fn request(a: std.mem.Allocator, path: []const u8, line: []const u8) ![]const u8 {
    const fd = open(path, line) orelse return error.Connect;
    defer _ = linux.close(fd);
    var out: std.ArrayList(u8) = .empty;
    while (out.items.len < max_line) {
        try out.ensureUnusedCapacity(a, 256);
        const n = linux.read(fd, out.unusedCapacitySlice().ptr, out.capacity - out.items.len);
        if (linux.errno(n) != .SUCCESS or n == 0) return error.Read;
        out.items.len += n;
        const end = std.mem.indexOfScalarPos(u8, out.items, out.items.len - n, '\n');
        if (end) |e| return out.items[0..e];
    }
    return error.TooLong;
}

/// The lines of a non-blocking stream, for example an event stream. The
/// reader has one buffer. It moves no bytes: the buffer is empty again when
/// all lines of a burst are returned.
pub const Reader = struct {
    fd: i32 = -1,
    buf: std.ArrayList(u8) = .empty,
    /// The start of the bytes that `next` did not return.
    at: usize = 0,
    /// True after `next` or `burst` found that the stream ended: the peer closed
    /// it, a read failed or the buffer is longer than `max_line`.
    closed: bool = false,

    /// The next full line without its newline. Null: no full line waits.
    /// The line is valid until the next call.
    pub fn next(r: *Reader, gpa: std.mem.Allocator) ?[]const u8 {
        var from = r.at;
        while (true) {
            if (std.mem.indexOfScalarPos(u8, r.buf.items, from, '\n')) |end| {
                defer r.at = end + 1;
                return r.buf.items[r.at..end];
            }
            const seen = r.buf.items.len - r.at;
            if (!r.fill(gpa)) return null;
            from = r.at + seen;
        }
    }

    /// All full lines that wait now, without the last newline. A stream that
    /// sends full states can then parse only the newest line of each kind.
    /// Null: no full line waits. The text is valid until the next call.
    pub fn burst(r: *Reader, gpa: std.mem.Allocator) ?[]const u8 {
        while (r.fill(gpa)) {}
        const rest = r.buf.items[r.at..];
        const end = std.mem.lastIndexOfScalar(u8, rest, '\n') orelse return null;
        r.at += end + 1;
        return rest[0..end];
    }

    /// Read one time. Before the read, an empty buffer starts again at 0 and
    /// releases memory above `keep`. False: no byte waits, or the stream ended.
    fn fill(r: *Reader, gpa: std.mem.Allocator) bool {
        if (r.fd < 0) r.closed = true;
        if (r.closed) return false;
        if (r.at == r.buf.items.len) {
            r.at = 0;
            if (r.buf.capacity > keep) r.buf.clearAndFree(gpa);
            r.buf.clearRetainingCapacity();
        }
        var waiting: i32 = 0; // bytes that wait in the socket
        _ = linux.ioctl(r.fd, linux.T.FIONREAD, @intFromPtr(&waiting));
        r.buf.ensureUnusedCapacity(gpa, @max(256, @abs(waiting))) catch {
            r.closed = true;
            return false;
        };
        const free = r.buf.unusedCapacitySlice();
        const rc = linux.recvfrom(r.fd, free.ptr, free.len, linux.MSG.DONTWAIT, null, null);
        const e = linux.errno(rc);
        if (e == .AGAIN or e == .INTR) return false;
        r.closed = e != .SUCCESS or rc == 0 or r.buf.items.len + rc > max_line;
        if (!r.closed) r.buf.items.len += rc;
        return !r.closed;
    }

    /// Close the descriptor and release the buffer.
    pub fn deinit(r: *Reader, gpa: std.mem.Allocator) void {
        if (r.fd >= 0) _ = linux.close(r.fd);
        r.buf.deinit(gpa);
        r.* = .{};
    }
};

test "reader gives full lines and keeps a partial line" {
    const gpa = std.testing.allocator;
    var fds: [2]i32 = undefined;
    try std.testing.expect(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM, 0, &fds) == 0);
    var r: Reader = .{ .fd = fds[0] };
    defer r.deinit(gpa);
    try std.testing.expect(r.next(gpa) == null and !r.closed);
    const parts = [2][]const u8{ "{\"a\":1}\n{\"b\"", ":2}\n\n" };
    _ = linux.write(fds[1], parts[0].ptr, parts[0].len);
    try std.testing.expectEqualStrings("{\"a\":1}", r.next(gpa).?);
    try std.testing.expect(r.next(gpa) == null and !r.closed);
    _ = linux.write(fds[1], parts[1].ptr, parts[1].len);
    try std.testing.expectEqualStrings("{\"b\":2}", r.next(gpa).?);
    try std.testing.expectEqualStrings("", r.next(gpa).?);
    try std.testing.expect(r.next(gpa) == null and r.buf.items.len == 0);
    // A line that is longer than the kept buffer: the reader releases the buffer.
    const long = try gpa.alloc(u8, keep + 4000);
    defer gpa.free(long);
    @memset(long, 'x');
    long[long.len - 1] = '\n';
    try std.testing.expect(linux.write(fds[1], long.ptr, long.len) == long.len);
    try std.testing.expectEqual(long.len - 1, r.next(gpa).?.len);
    try std.testing.expect(r.next(gpa) == null and r.buf.capacity <= keep);
    _ = linux.close(fds[1]);
    try std.testing.expect(r.next(gpa) == null and r.closed);
}

test "burst gives all full lines in one text and keeps a partial line" {
    const gpa = std.testing.allocator;
    var fds: [2]i32 = undefined;
    try std.testing.expect(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM, 0, &fds) == 0);
    var r: Reader = .{ .fd = fds[0] };
    defer r.deinit(gpa);
    const first = "{\"a\":1}\n{\"b\":2}\n{\"c\"";
    _ = linux.write(fds[1], first.ptr, first.len);
    try std.testing.expectEqualStrings("{\"a\":1}\n{\"b\":2}", r.burst(gpa).?);
    _ = linux.write(fds[1], ":3}\n", 4);
    try std.testing.expectEqualStrings("{\"c\":3}", r.burst(gpa).?);
    try std.testing.expect(r.burst(gpa) == null and !r.closed);
    _ = linux.close(fds[1]);
    try std.testing.expect(r.burst(gpa) == null and r.closed);
}

test "request sends one line and gives the reply line" {
    // An abstract socket: the test makes no file.
    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    const name = try std.fmt.bufPrint(addr.path[1..], "calico-jsonl-{d}", .{linux.getpid()});
    const server: i32 = @intCast(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM, 0));
    defer _ = linux.close(server);
    try std.testing.expect(linux.bind(server, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)) == 0);
    try std.testing.expect(linux.listen(server, 1) == 0);
    const Peer = struct {
        fn run(listener: i32) void {
            const fd: i32 = @intCast(linux.accept(listener, null, null));
            defer _ = linux.close(fd);
            var got: [16]u8 = undefined;
            const n = linux.read(fd, &got, got.len);
            const ok = std.mem.eql(u8, got[0..n], "\"Ping\"\n");
            const reply: []const u8 = if (ok) "{\"Ok\":1}\n" else "{\"Err\":1}\n";
            _ = linux.write(fd, reply.ptr, reply.len);
        }
    };
    const peer = try std.Thread.spawn(.{}, Peer.run, .{server});
    defer peer.join();
    var buf: [512]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buf);
    const reply = try request(fba.allocator(), addr.path[0 .. name.len + 1], "\"Ping\"");
    try std.testing.expectEqualStrings("{\"Ok\":1}", reply);
}
