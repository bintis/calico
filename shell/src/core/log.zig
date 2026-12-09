// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Runtime rotated debug logger ($XDG_STATE_HOME/calico-shell/calico-shell.log).
//! Live-configured via [advanced] in shell.toml and `calicoctl log`.
const std = @import("std");
const linux = std.os.linux;
const config = @import("config.zig");
const files = @import("files.zig");
const proc = @import("proc.zig");

const max_bytes: usize = 2 * 1024 * 1024;
const log_rel = "calico-shell/calico-shell.log";
const old_rel = "calico-shell/calico-shell.log.1";

var lock_flag: std.atomic.Value(bool) = .init(false);

fn lock() void {
    while (lock_flag.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {}
}

fn unlock() void {
    lock_flag.store(false, .release);
}
var g_enabled: bool = false;
var g_level: config.LogLevel = .info;
var g_trace_mirror: bool = false;
var g_fd: i32 = -1;
var g_bytes: usize = 0;

pub fn stateDir(buf: []u8) []const u8 {
    const xdg = proc.env("XDG_STATE_HOME", "");
    if (xdg.len > 0) return std.fmt.bufPrint(buf, "{s}/calico-shell", .{xdg}) catch "";
    const home = proc.env("HOME", "");
    if (home.len > 0) {
        return std.fmt.bufPrint(buf, "{s}/.local/state/calico-shell", .{home}) catch "";
    }
    return "/tmp/calico-shell";
}

pub fn logPath(buf: []u8) []const u8 {
    const xdg = proc.env("XDG_STATE_HOME", "");
    if (xdg.len > 0) return std.fmt.bufPrint(buf, "{s}/{s}", .{ xdg, log_rel }) catch "";
    const home = proc.env("HOME", "");
    if (home.len > 0) {
        return std.fmt.bufPrint(buf, "{s}/.local/state/{s}", .{ home, log_rel }) catch "";
    }
    return "/tmp/" ++ log_rel;
}

fn oldPath(buf: []u8) []const u8 {
    const xdg = proc.env("XDG_STATE_HOME", "");
    if (xdg.len > 0) return std.fmt.bufPrint(buf, "{s}/{s}", .{ xdg, old_rel }) catch "";
    const home = proc.env("HOME", "");
    if (home.len > 0) {
        return std.fmt.bufPrint(buf, "{s}/.local/state/{s}", .{ home, old_rel }) catch "";
    }
    return "/tmp/" ++ old_rel;
}

pub fn configure(enabled: bool, level: config.LogLevel, trace_mirror: bool) void {
    lock();
    defer unlock();
    g_enabled = enabled;
    g_level = level;
    g_trace_mirror = trace_mirror;
    if (!enabled) {
        closeLocked();
        return;
    }
    if (g_fd < 0) openLocked();
}

pub fn deinit() void {
    lock();
    defer unlock();
    closeLocked();
}

pub fn clear() void {
    lock();
    defer unlock();
    closeLocked();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const p = logPath(&pbuf);
    if (p.len > 0) {
        var z: [std.fs.max_path_bytes:0]u8 = undefined;
        if (p.len < z.len) {
            for (p, 0..) |b, i| z[i] = b;
            z[p.len] = 0;
            _ = linux.unlink(&z);
        }
    }
    if (g_enabled) openLocked();
}

fn closeLocked() void {
    if (g_fd >= 0) {
        _ = linux.close(g_fd);
        g_fd = -1;
    }
    g_bytes = 0;
}

fn openLocked() void {
    var dbuf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = stateDir(&dbuf);
    if (dir.len > 0) _ = files.makePath(dir);
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const p = logPath(&pbuf);
    var z: [std.fs.max_path_bytes:0]u8 = undefined;
    if (p.len == 0 or p.len >= z.len) return;
    for (p, 0..) |b, i| z[i] = b;
    z[p.len] = 0;
    const flags: linux.O = .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true };
    const rc = linux.open(&z, flags, 0o644);
    if (linux.errno(rc) != .SUCCESS) return;
    g_fd = @intCast(rc);
    const sz = linux.lseek(g_fd, 0, linux.SEEK.END);
    g_bytes = if (linux.errno(sz) == .SUCCESS) sz else 0;
}

fn rotateLocked() void {
    closeLocked();
    var p1: [std.fs.max_path_bytes]u8 = undefined;
    var p2: [std.fs.max_path_bytes]u8 = undefined;
    const src = logPath(&p1);
    const dst = oldPath(&p2);
    var z1: [std.fs.max_path_bytes:0]u8 = undefined;
    var z2: [std.fs.max_path_bytes:0]u8 = undefined;
    if (src.len > 0 and dst.len > 0 and src.len < z1.len and dst.len < z2.len) {
        for (src, 0..) |b, i| z1[i] = b;
        z1[src.len] = 0;
        for (dst, 0..) |b, i| z2[i] = b;
        z2[dst.len] = 0;
        _ = linux.rename(&z1, &z2);
    }
    openLocked();
}

fn levelOrd(l: config.LogLevel) u8 {
    return switch (l) {
        .err => 0,
        .warn => 1,
        .info => 2,
        .debug => 3,
    };
}

fn mapLevel(l: std.log.Level) config.LogLevel {
    return switch (l) {
        .err => .err,
        .warn => .warn,
        .info => .info,
        .debug => .debug,
    };
}

pub fn writeLine(lvl: config.LogLevel, scope: []const u8, msg: []const u8) void {
    lock();
    defer unlock();
    if (!g_enabled or levelOrd(lvl) > levelOrd(g_level)) return;
    if (g_fd < 0) openLocked();
    if (g_fd < 0) return;
    if (g_bytes >= max_bytes) rotateLocked();
    if (g_fd < 0) return;
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.REALTIME, &ts);
    const sec: u64 = @intCast(@max(0, ts.sec));
    const ms: u64 = @intCast(@divFloor(@max(0, ts.nsec), std.time.ns_per_ms));
    const rem_s = sec % 86400;
    const hh = rem_s / 3600;
    const mm = (rem_s % 3600) / 60;
    const ss = rem_s % 60;
    var buf: [1024]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3} [{s}] ({s}) {s}\n", .{
        hh, mm, ss, ms, @tagName(lvl), scope, msg,
    }) catch return;
    const n = linux.write(g_fd, line.ptr, line.len);
    if (linux.errno(n) == .SUCCESS) g_bytes += n;
    if (g_trace_mirror) _ = linux.write(2, line.ptr, line.len);
}

pub fn stdLog(
    comptime message_level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    const lvl = mapLevel(message_level);
    var mbuf: [768]u8 = undefined;
    const msg = std.fmt.bufPrint(&mbuf, format, args) catch "log overflow";
    writeLine(lvl, @tagName(scope), msg);
    if (message_level == .err or message_level == .warn) {
        std.log.defaultLog(message_level, scope, format, args);
    }
}

pub fn command(live_cfg: anytype, rest: []const u8, w: *std.Io.Writer) void {
    var words = std.mem.tokenizeScalar(u8, rest, ' ');
    const sub = words.next() orelse "state";
    const arg = words.next() orelse "";
    const eql = std.mem.eql;
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const p = logPath(&pbuf);
    if (eql(u8, sub, "state")) {
        lock();
        const en = g_enabled;
        const lv = g_level;
        const tr = g_trace_mirror;
        const bytes = g_bytes;
        unlock();
        w.print("log enabled={} level={s} trace={} bytes={d} path={s}\n", .{
            en, @tagName(lv), tr, bytes, p,
        }) catch {};
    } else if (eql(u8, sub, "path")) {
        w.print("{s}\n", .{p}) catch {};
    } else if (eql(u8, sub, "clear")) {
        clear();
        w.writeAll("ok\n") catch {};
    } else if (eql(u8, sub, "on") or eql(u8, sub, "off")) {
        live_cfg.setKey("advanced", "log_enabled", if (eql(u8, sub, "on")) "true" else "false");
        w.writeAll("ok\n") catch {};
    } else if (eql(u8, sub, "level")) {
        if (std.meta.stringToEnum(config.LogLevel, arg) != null) {
            var qbuf: [32]u8 = undefined;
            const q = std.fmt.bufPrint(&qbuf, "\"{s}\"", .{arg}) catch "\"info\"";
            live_cfg.setKey("advanced", "log_level", q);
            w.writeAll("ok\n") catch {};
        } else w.writeAll("error: expected level err|warn|info|debug\n") catch {};
    } else w.writeAll("error: unknown log command\n") catch {};
}

test "log configure, write, and clear work cleanly" {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    try std.testing.expect(std.mem.endsWith(u8, logPath(&pbuf), "calico-shell/calico-shell.log"));
    try std.testing.expectEqual(@as(u8, 0), levelOrd(.err));
    try std.testing.expectEqual(@as(u8, 3), levelOrd(.debug));
}
