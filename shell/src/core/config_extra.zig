// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Shared fixed-text helpers and extended settings schemas (OSD 9-grid,
//! runtime debug logging, and onboarding guide).
const std = @import("std");

pub fn FixedText(comptime cap: usize) type {
    return struct {
        const Self = @This();
        bytes: [cap]u8 = @splat(0),
        len: u16 = 0,

        pub fn slice(t: *const Self) []const u8 {
            return t.bytes[0..t.len];
        }

        pub fn set(t: *Self, value: []const u8) void {
            const s = std.fmt.bufPrint(&t.bytes, "{s}", .{value[0..@min(value.len, cap)]}) catch "";
            t.len = @intCast(s.len);
        }

        pub fn fmt(t: *Self, comptime f: []const u8, args: anytype) void {
            const s: []const u8 = std.fmt.bufPrint(&t.bytes, f, args) catch "";
            t.len = @intCast(s.len);
        }

        pub fn eql(a: Self, b: Self) bool {
            return std.mem.eql(u8, a.slice(), b.slice());
        }

        pub fn eqlStr(a: *const Self, s: []const u8) bool {
            return std.mem.eql(u8, a.slice(), s);
        }
    };
}

pub const SmallText = FixedText(64);
pub const FixedPath = FixedText(256);

pub const GridAnchor = enum(u8) {
    top_left,
    top_center,
    top_right,
    center_left,
    center,
    center_right,
    bottom_left,
    bottom_center,
    bottom_right,
};

pub const Osd = struct {
    anchor: GridAnchor = .bottom_center,
    margin_x: u16 = 32,
    margin_y: u16 = 96,
};

pub const LogLevel = enum(u8) { err, warn, info, debug };

pub const Advanced = struct {
    log_enabled: bool = false,
    log_level: LogLevel = .info,
    log_trace: bool = false,
    guide_on_start: bool = true,
};
