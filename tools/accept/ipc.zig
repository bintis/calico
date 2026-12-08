// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Low-level IPC, filesystem, timing, and /proc helpers for calico-shell-accept.
const std = @import("std");
const linux = std.os.linux;

pub const Dirent64 = extern struct {
    ino: u64,
    off: i64,
    reclen: u16,
    dtype: u8,
    name: [1]u8,
};

pub fn sleepMs(ms: u64) void {
    const ts: linux.timespec = .{
        .sec = @intCast(ms / 1000),
        .nsec = @intCast((ms % 1000) * std.time.ns_per_ms),
    };
    _ = linux.nanosleep(&ts, null);
}

pub fn nowMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, @intCast(ts.sec)) * 1000 + @divFloor(@as(i64, @intCast(ts.nsec)), 1_000_000);
}

pub fn pathExists(path: []const u8) bool {
    var z: [std.fs.max_path_bytes]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&z, "{s}", .{path}, 0) catch return false;
    return linux.errno(linux.access(p.ptr, 0)) == .SUCCESS;
}

pub fn isDir(path: []const u8) bool {
    var z: [std.fs.max_path_bytes]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&z, "{s}", .{path}, 0) catch return false;
    const rc = linux.open(p.ptr, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return false;
    _ = linux.close(@intCast(rc));
    return true;
}

pub fn makePath(path: []const u8) !void {
    if (path.len == 0 or path.len >= std.fs.max_path_bytes) return error.PathTooLong;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    @memcpy(buf[0..path.len], path);
    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i == path.len or buf[i] == '/') {
            const saved = if (i < path.len) buf[i] else 0;
            buf[i] = 0;
            const rc = linux.mkdir(@ptrCast(&buf), 0o755);
            const e = linux.errno(rc);
            if (e != .SUCCESS and e != .EXIST) return error.MkdirFailed;
            if (i < path.len) buf[i] = saved;
        }
    }
}

pub fn writeFile(path: []const u8, data: []const u8) !void {
    var z: [std.fs.max_path_bytes]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&z, "{s}", .{path}, 0) catch return error.PathTooLong;
    const rc = linux.open(
        p.ptr,
        .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true },
        0o644,
    );
    if (linux.errno(rc) != .SUCCESS) return error.OpenFailed;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var off: usize = 0;
    while (off < data.len) {
        const n = linux.write(fd, data[off..].ptr, data.len - off);
        if (linux.errno(n) != .SUCCESS or n == 0) return error.WriteFailed;
        off += n;
    }
}

pub fn readFileAlloc(a: std.mem.Allocator, path: []const u8, max_bytes: usize) ?[]u8 {
    var z: [std.fs.max_path_bytes]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&z, "{s}", .{path}, 0) catch return null;
    const rc = linux.open(p.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(a);
    var chunk: [4096]u8 = undefined;
    while (list.items.len < max_bytes) {
        const want = @min(chunk.len, max_bytes - list.items.len);
        const n = linux.read(fd, &chunk, want);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        list.appendSlice(a, chunk[0..n]) catch return null;
    }
    return list.toOwnedSlice(a) catch null;
}

pub fn readLinkBuf(path: []const u8, buf: []u8) ?[]const u8 {
    var z: [std.fs.max_path_bytes]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&z, "{s}", .{path}, 0) catch return null;
    const n = linux.readlink(p.ptr, buf.ptr, buf.len);
    if (linux.errno(n) != .SUCCESS or n == 0) return null;
    return buf[0..n];
}

pub fn removeTree(a: std.mem.Allocator, path: []const u8) void {
    var z: [std.fs.max_path_bytes]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&z, "{s}", .{path}, 0) catch return;
    const rc = linux.open(p.ptr, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) {
        _ = linux.unlink(p.ptr);
        return;
    }
    const fd: i32 = @intCast(rc);
    var dbuf: [4096]u8 align(@alignOf(Dirent64)) = undefined;
    while (true) {
        const n = linux.getdents64(fd, &dbuf, dbuf.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        var pos: usize = 0;
        while (pos < n) {
            const de: *const Dirent64 = @ptrCast(@alignCast(&dbuf[pos]));
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&de.name)), 0);
            pos += de.reclen;
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            const child = std.fmt.allocPrint(a, "{s}/{s}", .{ path, name }) catch continue;
            defer a.free(child);
            if (de.dtype == 4) removeTree(a, child) else {
                var cz: [std.fs.max_path_bytes]u8 = undefined;
                if (std.fmt.bufPrintSentinel(&cz, "{s}", .{child}, 0)) |cp| {
                    _ = linux.unlink(cp.ptr);
                } else |_| {}
            }
        }
    }
    _ = linux.close(fd);
    _ = linux.rmdir(p.ptr);
}

fn sendSock(addr: *const linux.sockaddr.un, addr_len: u32, cmd: []const u8, out: []u8) ![]const u8 {
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return error.SocketFailed;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    if (linux.errno(linux.connect(fd, @ptrCast(addr), addr_len)) != .SUCCESS)
        return error.ConnectFailed;
    if (cmd.len > 0) _ = linux.write(fd, cmd.ptr, cmd.len);
    _ = linux.shutdown(fd, linux.SHUT.WR);
    var used: usize = 0;
    while (used < out.len) {
        const n = linux.read(fd, out[used..].ptr, out.len - used);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        used += n;
    }
    return out[0..used];
}

pub fn sendUnix(path: []const u8, cmd: []const u8, out: []u8) ![]const u8 {
    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    if (path.len >= addr.path.len) return error.PathTooLong;
    @memcpy(addr.path[0..path.len], path);
    return sendSock(&addr, @sizeOf(linux.sockaddr.un), cmd, out);
}

pub fn sendAbstract(name: []const u8, cmd: []const u8, out: []u8) ![]const u8 {
    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    if (name.len + 1 >= addr.path.len) return error.PathTooLong;
    @memcpy(addr.path[1..][0..name.len], name);
    const len: u32 = @intCast(@offsetOf(linux.sockaddr.un, "path") + 1 + name.len);
    return sendSock(&addr, len, cmd, out);
}

pub fn parseKeyU64(text: []const u8, key: []const u8) ?u64 {
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (it.next()) |tok| {
        if (!std.mem.startsWith(u8, tok, key)) continue;
        if (tok.len <= key.len or tok[key.len] != '=') continue;
        return std.fmt.parseInt(u64, tok[key.len + 1 ..], 10) catch null;
    }
    return null;
}

pub fn parseProcKib(text: []const u8, prefix: []const u8) u64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, prefix)) continue;
        var it = std.mem.tokenizeAny(u8, line[prefix.len..], " \t");
        return std.fmt.parseInt(u64, it.next() orelse "0", 10) catch 0;
    }
    return 0;
}
