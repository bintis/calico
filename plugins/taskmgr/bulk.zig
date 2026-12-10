// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Large tables with a count. A table has room for the largest machine, but
//! a process that never writes the unused end has no memory pages for it.
//! A type names its tables in `pub const bulk`. The default value of such a
//! type must not be copied as a whole: the copy also writes the unused end.

/// Set the default value of every field, except the tables.
pub fn reset(comptime T: type, p: *T) void {
    if (!comptime hasBulk(T)) {
        p.* = .{};
        return;
    }
    const blank: T = comptime .{};
    inline for (@typeInfo(T).@"struct".field_names) |f| {
        if (comptime isTable(T, f)) continue;
        const F = @FieldType(T, f);
        if (comptime hasBulk(F)) reset(F, &@field(p, f)) else @field(p, f) = @field(blank, f);
    }
}

/// Copy every field, except the tables.
pub fn copyRest(comptime T: type, to: *T, from: *const T) void {
    inline for (@typeInfo(T).@"struct".field_names) |f| {
        if (comptime !isTable(T, f)) @field(to, f) = @field(from, f);
    }
}

/// Copy the used part of a table.
pub fn copy(comptime T: type, to: []T, from: []const T) void {
    for (to, from) |*d, *v| d.* = v.*;
}

fn hasBulk(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "bulk");
}

fn isTable(comptime T: type, comptime name: []const u8) bool {
    @setEvalBranchQuota(10_000);
    for (T.bulk) |b| if (@import("std").mem.eql(u8, b, name)) return true;
    return false;
}

test "reset leaves the tables alone, also in a nested type" {
    const testing = @import("std").testing;
    const Inner = struct {
        n: usize = 0,
        items: [4]u8 = undefined,
        pub const bulk = [_][]const u8{"items"};
    };
    const Outer = struct {
        speed: u8 = 3,
        inner: Inner = .{},
        rows: [2]u8 = undefined,
        pub const bulk = [_][]const u8{"rows"};
    };
    var o: Outer = .{ .speed = 9, .inner = .{ .n = 2, .items = @splat(7) }, .rows = @splat(8) };
    reset(Outer, &o);
    try testing.expectEqual(@as(u8, 3), o.speed);
    try testing.expectEqual(@as(usize, 0), o.inner.n);
    try testing.expectEqual([4]u8{ 7, 7, 7, 7 }, o.inner.items);
    try testing.expectEqual([2]u8{ 8, 8 }, o.rows);
}
