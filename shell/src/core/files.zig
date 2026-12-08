// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Small file helpers on raw Linux calls: paths with a zero end, whole-file
//! read, atomic write (temporary file and rename), directories with their
//! parents, and the XDG base and user directories.
const std = @import("std");
const linux = std.os.linux;
const proc = @import("proc.zig");

pub fn joinZ(a: std.mem.Allocator, parts: []const []const u8) ?[:0]u8 {
    var list: std.ArrayList(u8) = .empty;
    for (parts, 0..) |p, i| {
        if (i > 0 and (list.items.len == 0 or list.items[list.items.len - 1] != '/')) list.append(a, '/') catch return null;
        const part = if (i > 0) std.mem.trimStart(u8, p, "/") else p;
        list.appendSlice(a, part) catch return null;
    }
    return list.toOwnedSliceSentinel(a, 0) catch null;
}

/// The whole file (at most limit bytes), or null.
pub fn read(a: std.mem.Allocator, path: [:0]const u8, limit: usize) ?[]u8 {
    const rc = linux.open(path.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var out: std.ArrayList(u8) = .empty;
    while (out.items.len < limit) {
        var chunk: [16384]u8 = undefined;
        const n = linux.read(fd, &chunk, chunk.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        out.appendSlice(a, chunk[0..@min(n, limit - out.items.len)]) catch return null;
    }
    return out.items;
}

/// Read the whole file at a non-sentinel path (at most limit bytes), or null.
pub fn readPath(a: std.mem.Allocator, path: []const u8, limit: usize) ?[]u8 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{path}, 0) catch return null;
    return read(a, z, limit);
}

/// D-Bus session bus address from env, or unix:path=$XDG_RUNTIME_DIR/bus.
pub fn busAddress(a: std.mem.Allocator) []const u8 {
    const addr = proc.env("DBUS_SESSION_BUS_ADDRESS", "");
    if (addr.len > 0) return addr;
    const runtime = proc.env("XDG_RUNTIME_DIR", "");
    if (runtime.len == 0) return "";
    var w: std.Io.Writer.Allocating = .init(a);
    w.writer.print("unix:path={s}/bus", .{runtime}) catch return "";
    return w.written();
}

/// Build $XDG_CONFIG_HOME/<rel> (or $HOME/.config/<rel>) into buf.
pub fn configSubdir(buf: []u8, rel: []const u8) ?[]const u8 {
    const xdg = proc.env("XDG_CONFIG_HOME", "");
    if (xdg.len > 0) return std.fmt.bufPrint(buf, "{s}/{s}", .{ xdg, rel }) catch null;
    const home = proc.env("HOME", "");
    if (home.len == 0) return null;
    return std.fmt.bufPrint(buf, "{s}/.config/{s}", .{ home, rel }) catch null;
}

/// True for safe single-segment names (1..48 chars of [A-Za-z0-9._-], not . or ..).
pub fn validSlug(name: []const u8) bool {
    if (name.len == 0 or name.len > 48) return false;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    for (name) |ch| {
        if (!(std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '_' or ch == '-')) return false;
    }
    return true;
}

/// Read up to buf.len bytes into a caller-provided stack buffer (zero heap).
pub fn readStack(path: [:0]const u8, buf: []u8) ?[]const u8 {
    const rc = linux.open(path.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var total: usize = 0;
    while (total < buf.len) {
        const n = linux.read(fd, buf[total..].ptr, buf.len - total);
        const e = linux.errno(n);
        if (e == .INTR) continue;
        if (e != .SUCCESS or n == 0) break;
        total += n;
    }
    return buf[0..total];
}

/// Write a file through "<path>.tmp" and rename (readers never see a part).
pub fn writeAtomic(path: []const u8, bytes: []const u8) bool {
    return writeAtomicSlices(path, &.{bytes});
}

/// Write multiple slices atomically via "<path>.tmp" without concatenation.
pub fn writeAtomicSlices(path: []const u8, parts: []const []const u8) bool {
    var b1: [std.fs.max_path_bytes]u8 = undefined;
    var b2: [std.fs.max_path_bytes]u8 = undefined;
    const final = std.fmt.bufPrintSentinel(&b1, "{s}", .{path}, 0) catch return false;
    const tmp = std.fmt.bufPrintSentinel(&b2, "{s}.tmp", .{path}, 0) catch return false;
    const flags: linux.O = .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true };
    const rc = linux.open(tmp.ptr, flags, 0o644);
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    var ok = true;
    for (parts) |bytes| {
        var done: usize = 0;
        while (done < bytes.len) {
            const n = linux.write(fd, bytes[done..].ptr, bytes.len - done);
            const e = linux.errno(n);
            if (e == .INTR) continue;
            if (e != .SUCCESS or n == 0) {
                ok = false;
                break;
            }
            done += n;
        }
        if (!ok) break;
    }
    _ = linux.close(fd);
    if (!ok) {
        _ = linux.unlink(tmp.ptr);
        return false;
    }
    return linux.errno(linux.rename(tmp.ptr, final.ptr)) == .SUCCESS;
}

/// mkdir -p (mode 0700 for new directories).
pub fn makePath(path: []const u8) bool {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len == 0 or path.len >= buffer.len) return false;
    @memcpy(buffer[0..path.len], path);
    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i < path.len and buffer[i] != '/') continue;
        const saved = buffer[i];
        buffer[i] = 0;
        const rc = linux.mkdir(@ptrCast(&buffer), 0o700);
        buffer[i] = saved;
        const e = linux.errno(rc);
        if (e != .SUCCESS and e != .EXIST) return false;
    }
    return true;
}

pub fn exists(path: [:0]const u8) bool {
    return linux.errno(linux.access(path.ptr, 0)) == .SUCCESS;
}

/// An XDG base directory: the variable, or HOME + the default part.
pub fn baseDir(a: std.mem.Allocator, name: [*:0]const u8, default: []const u8) ?[]const u8 {
    const v = proc.env(name, "");
    if (v.len > 0 and v[0] == '/') return v;
    const home = proc.env("HOME", "");
    if (home.len == 0) return null;
    return std.fmt.allocPrint(a, "{s}/{s}", .{ home, default }) catch null;
}

/// The desktop directory: XDG_DESKTOP_DIR, user-dirs.dirs, then ~/Desktop.
pub fn desktopDir(a: std.mem.Allocator) ?[:0]const u8 {
    const v = proc.env("XDG_DESKTOP_DIR", "");
    if (v.len > 0) return a.dupeSentinel(u8, v, 0) catch null;
    const home = proc.env("HOME", "");
    if (home.len == 0) return null;
    if (baseDir(a, "XDG_CONFIG_HOME", ".config")) |config| {
        if (joinZ(a, &.{ config, "user-dirs.dirs" })) |path| if (read(a, path, 64 << 10)) |text| {
            if (userDir(a, text, "XDG_DESKTOP_DIR", home)) |d| return d;
        };
    }
    return std.fmt.allocPrintSentinel(a, "{s}/Desktop", .{home}, 0) catch null;
}

/// One entry of user-dirs.dirs (KEY="$HOME/Part" or KEY="/abs/path").
pub fn userDir(a: std.mem.Allocator, text: []const u8, key: []const u8, home: []const u8) ?[:0]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, key)) continue;
        const rest = std.mem.trimStart(u8, line[key.len..], " ");
        if (rest.len < 3 or rest[0] != '=') continue;
        const value = std.mem.trim(u8, rest[1..], "\"");
        if (std.mem.startsWith(u8, value, "$HOME")) return std.fmt.allocPrintSentinel(a, "{s}{s}", .{ home, value[5..] }, 0) catch null;
        if (value.len > 0 and value[0] == '/') return a.dupeSentinel(u8, value, 0) catch null;
    }
    return null;
}

/// Drop one trailing UTF-8 code point from buf[0..len] and return the new length.
pub fn popUtf8(buf: []const u8, len: usize) usize {
    if (len == 0) return 0;
    var n = len - 1;
    while (n > 0 and (buf[n] & 0xC0) == 0x80) n -= 1;
    return n;
}

test "user-dirs entries" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "# comment\nXDG_DOWNLOAD_DIR=\"$HOME/Downloads\"\nXDG_DESKTOP_DIR=\"$HOME/桌面\"\n";
    try std.testing.expectEqualStrings("/home/u/桌面", userDir(a, text, "XDG_DESKTOP_DIR", "/home/u").?);
    try std.testing.expect(userDir(a, text, "XDG_MUSIC_DIR", "/home/u") == null);
    try std.testing.expectEqualStrings("/a/b", joinZ(a, &.{ "/a/", "/b" }).?);
}
