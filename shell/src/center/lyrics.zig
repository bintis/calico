// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
const std = @import("std");

pub const Line = struct { ms: u32, text: []const u8 };

pub fn parse(arena: std.mem.Allocator, text: []const u8) ![]Line {
    var out: std.ArrayList(Line) = .empty;
    var plain = true;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        var line = std.mem.trimEnd(u8, raw, " \r");
        var stamps: [8]u32 = undefined;
        var count: usize = 0;
        while (line.len > 0 and line[0] == '[') {
            const end = std.mem.indexOfScalar(u8, line, ']') orelse break;
            if (stamp(line[1..end])) |ms| {
                if (count < stamps.len) {
                    stamps[count] = ms;
                    count += 1;
                }
            } else if (count == 0 and isTag(line[1..end])) {
                line = "";
                break;
            } else break;
            line = line[end + 1 ..];
        }
        const words = std.mem.trim(u8, line, " ");
        if (count == 0) {
            if (words.len > 0 or out.items.len > 0) try out.append(arena, .{ .ms = 0, .text = words });
            continue;
        }
        plain = false;
        for (stamps[0..count]) |ms| try out.append(arena, .{ .ms = ms, .text = words });
    }
    if (!plain) {
        var stamped: std.ArrayList(Line) = .empty;
        for (out.items) |l| if (l.ms > 0 or l.text.len > 0) try stamped.append(arena, l);
        std.mem.sort(Line, stamped.items, {}, struct {
            fn less(_: void, a: Line, b: Line) bool {
                return a.ms < b.ms;
            }
        }.less);
        return stamped.items;
    }
    return out.items;
}

fn isTag(inner: []const u8) bool {
    const colon = std.mem.indexOfScalar(u8, inner, ':') orelse return false;
    for (inner[0..colon]) |ch| if (!std.ascii.isAlphabetic(ch)) return false;
    return colon > 0;
}

fn stamp(inner: []const u8) ?u32 {
    const colon = std.mem.indexOfScalar(u8, inner, ':') orelse return null;
    const minutes = std.fmt.parseInt(u32, inner[0..colon], 10) catch return null;
    const rest = inner[colon + 1 ..];
    const dot = std.mem.indexOfAny(u8, rest, ".:") orelse rest.len;
    const seconds = std.fmt.parseInt(u32, rest[0..dot], 10) catch return null;
    var fraction: u32 = 0;
    if (dot < rest.len) {
        const digits = rest[dot + 1 ..];
        const value = std.fmt.parseInt(u32, digits, 10) catch return null;
        fraction = switch (digits.len) {
            1 => value * 100,
            2 => value * 10,
            3 => value,
            else => return null,
        };
    }
    return (minutes * 60 + seconds) * 1000 + fraction;
}

pub fn timed(lines: []const Line) bool {
    for (lines) |l| if (l.ms > 0) return true;
    return false;
}

pub fn current(lines: []const Line, ms: u32) ?usize {
    var found: ?usize = null;
    for (lines, 0..) |l, i| {
        if (l.ms > ms) break;
        found = i;
    }
    return found;
}

pub fn lrcPath(buffer: []u8, music: []const u8) ?[]const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, music, '.') orelse return null;
    if (std.mem.lastIndexOfScalar(u8, music, '/')) |slash| if (slash > dot) return null;
    return std.fmt.bufPrint(buffer, "{s}.lrc", .{music[0..dot]}) catch null;
}

test "timed lyrics are sorted and repeated stamps expand" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "[ti:Song]\n[ar:Someone]\n[00:12.50]second\n[00:01.00][00:20.1]first\n";
    const lines = try parse(arena.allocator(), text);
    try std.testing.expectEqual(@as(usize, 3), lines.len);
    try std.testing.expectEqual(@as(u32, 1000), lines[0].ms);
    try std.testing.expectEqualStrings("second", lines[1].text);
    try std.testing.expectEqual(@as(u32, 20100), lines[2].ms);
    try std.testing.expectEqual(@as(?usize, 1), current(lines, 15000));
    try std.testing.expectEqual(@as(?usize, null), current(lines, 500));
}

test "plain lyrics stay in order" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const lines = try parse(arena.allocator(), "one\ntwo\n\nthree");
    try std.testing.expect(!timed(lines));
    try std.testing.expectEqual(@as(usize, 4), lines.len);
}

test "lrc path next to the music file" {
    var buffer: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/m/a/b.lrc", lrcPath(&buffer, "/m/a/b.flac").?);
    try std.testing.expect(lrcPath(&buffer, "/m/a.dir/b") == null);
}
