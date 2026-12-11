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

        /// Copy value. A long value is cut at a character boundary.
        pub fn set(t: *Self, value: []const u8) void {
            const s = std.fmt.bufPrint(&t.bytes, "{s}", .{utf8Cut(value, cap)}) catch "";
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

/// The longest start of s that has a maximum of max bytes and does not cut
/// a UTF-8 character.
pub fn utf8Cut(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    var n = max;
    while (n > 0 and s[n] & 0xC0 == 0x80) n -= 1;
    return s[0..n];
}

test "a long text is cut at a character boundary" {
    var t: FixedText(3) = .{};
    t.set("ab\xc3\xa9");
    try std.testing.expectEqualStrings("ab", t.slice());
    try std.testing.expectEqualStrings("ab\xc3\xa9", utf8Cut("ab\xc3\xa9", 4));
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
