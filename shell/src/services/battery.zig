// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Battery state of the system from /sys/class/power_supply. One read on
//! demand (the lock screen reads at lock time and at the minute tick): no
//! thread, no timer, no allocation.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");

pub const State = struct {
    /// False: no system battery (a desktop computer). The UI hides the item.
    present: bool = false,
    percent: u8 = 0,
    charging: bool = false,
};

const root = "/sys/class/power_supply";

pub fn read() State {
    const dir = c.opendir(root) orelse return .{};
    defer _ = c.closedir(dir);
    while (c.readdir(dir)) |entry| {
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.*.d_name)), 0);
        if (name.len == 0 or name[0] == '.') continue;
        var kind: [16]u8 = undefined;
        var scope: [16]u8 = undefined;
        var capacity: [8]u8 = undefined;
        var status: [24]u8 = undefined;
        const st = parse(
            attr(name, "type", &kind),
            attr(name, "scope", &scope),
            attr(name, "capacity", &capacity),
            attr(name, "status", &status),
        );
        if (st.present) return st;
    }
    return .{};
}

fn attr(name: []const u8, leaf: []const u8, out: []u8) []const u8 {
    var pb: [192]u8 = undefined;
    const pattern = root ++ "/{s}/{s}";
    const path = std.fmt.bufPrintSentinel(&pb, pattern, .{ name, leaf }, 0) catch return "";
    const rc = linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return "";
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const n = linux.read(fd, out.ptr, out.len);
    if (linux.errno(n) != .SUCCESS) return "";
    return std.mem.trim(u8, out[0..n], " \t\r\n");
}

/// The state from the attribute texts of one power supply. A battery of a
/// device (mouse, headset: scope "Device") is not the system battery.
pub fn parse(kind: []const u8, scope: []const u8, capacity: []const u8, status: []const u8) State {
    if (!std.mem.eql(u8, kind, "Battery")) return .{};
    if (std.mem.eql(u8, scope, "Device")) return .{};
    const pct = std.fmt.parseInt(u8, capacity, 10) catch return .{};
    const charging = std.mem.eql(u8, status, "Charging") or std.mem.eql(u8, status, "Full");
    return .{ .present = true, .percent = @min(pct, 100), .charging = charging };
}

test "parse accepts a system battery only" {
    const a = parse("Battery", "", "82", "Discharging");
    try std.testing.expect(a.present and a.percent == 82 and !a.charging);
    const b = parse("Battery", "System", "100", "Full");
    try std.testing.expect(b.present and b.charging);
    try std.testing.expect(!parse("Mains", "", "", "").present);
    try std.testing.expect(!parse("Battery", "Device", "50", "Discharging").present);
    try std.testing.expect(!parse("Battery", "", "", "Unknown").present);
}
