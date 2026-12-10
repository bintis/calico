// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The value text of the task manager. Every function writes into the buffer
//! of the caller, so a frame allocates nothing for its numbers.
const std = @import("std");
const shell = @import("shell");
const linux = std.os.linux;

/// A percent value with one decimal. A value that rounds to zero is "0%".
pub fn pct(buf: []u8, v: f32) []const u8 {
    if (v < 0.05) return "0%";
    return std.fmt.bufPrint(buf, "{d:.1}%", .{v}) catch "";
}

/// The red of an action that ends something. The theme red is too weak for
/// text on a light surface.
pub fn danger() @TypeOf(shell.theme.destructive) {
    return if (shell.theme.is_light) shell.theme.rgb(0xC42B3A, 1) else shell.theme.destructive;
}

/// A whole percent value (totals).
pub fn whole(buf: []u8, v: f32) []const u8 {
    return std.fmt.bufPrint(buf, "{d:.0}%", .{v}) catch "";
}

pub fn mem(buf: []u8, size_kib: u64) []const u8 {
    const mb = @as(f64, @floatFromInt(size_kib)) / 1024.0;
    if (mb < 1000) return std.fmt.bufPrint(buf, "{d:.1} MB", .{mb}) catch "";
    if (mb < 10 * 1024) return std.fmt.bufPrint(buf, "{d:.2} GB", .{mb / 1024.0}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1} GB", .{mb / 1024.0}) catch "";
}

pub fn rate(buf: []u8, bps: u64) []const u8 {
    if (bps == 0) return "0 KB/s";
    const kb = @as(f64, @floatFromInt(bps)) / 1024.0;
    if (kb < 10) return std.fmt.bufPrint(buf, "{d:.1} KB/s", .{@max(0.1, kb)}) catch "";
    if (kb < 1000) return std.fmt.bufPrint(buf, "{d:.0} KB/s", .{kb}) catch "";
    const mb = kb / 1024.0;
    if (mb < 1000) return std.fmt.bufPrint(buf, "{d:.1} MB/s", .{mb}) catch "";
    return std.fmt.bufPrint(buf, "{d:.2} GB/s", .{mb / 1024.0}) catch "";
}

pub fn int(buf: []u8, v: anytype) []const u8 {
    return std.fmt.bufPrint(buf, "{d}", .{v}) catch "";
}

/// KiB with group separators: "253,952 K".
pub fn kib(buf: []u8, v: u64) []const u8 {
    var digits: [24]u8 = undefined;
    const raw = std.fmt.bufPrint(&digits, "{d}", .{v}) catch return "";
    var n: usize = 0;
    for (raw, 0..) |ch, i| {
        if (n + 4 > buf.len) return "";
        if (i > 0 and (raw.len - i) % 3 == 0) {
            buf[n] = ',';
            n += 1;
        }
        buf[n] = ch;
        n += 1;
    }
    buf[n] = ' ';
    buf[n + 1] = 'K';
    return buf[0 .. n + 2];
}

/// CPU seconds: "h:mm:ss".
pub fn span(buf: []u8, secs: u64) []const u8 {
    const f = .{ secs / 3600, secs / 60 % 60, secs % 60 };
    return std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}", f) catch "";
}

/// The time since the start of the machine: "d:hh:mm:ss".
pub fn uptime(buf: []u8) []const u8 {
    var ts: linux.timespec = undefined;
    if (linux.errno(linux.clock_gettime(.BOOTTIME, &ts)) != .SUCCESS) return "";
    const secs: u64 = @intCast(@max(0, ts.sec));
    const f = .{ secs / 86400, secs / 3600 % 24, secs / 60 % 60, secs % 60 };
    return std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}:{d:0>2}", f) catch "";
}

test "values keep one form for each size" {
    var b: [32]u8 = undefined;
    const eq = std.testing.expectEqualStrings;
    try eq("0%", pct(&b, 0.04));
    try eq("2.3%", pct(&b, 2.31));
    try eq("1.3 MB", mem(&b, 1330));
    try eq("1.50 GB", mem(&b, 1536 * 1024));
    try eq("31.2 GB", mem(&b, 32716000));
    try eq("0 KB/s", rate(&b, 0));
    try eq("0.1 KB/s", rate(&b, 1));
    try eq("500 KB/s", rate(&b, 500 * 1024));
    try eq("1.5 MB/s", rate(&b, 1536 * 1024));
    try eq("253,952 K", kib(&b, 253952));
    try eq("52 K", kib(&b, 52));
    try eq("1:01:05", span(&b, 3665));
}
