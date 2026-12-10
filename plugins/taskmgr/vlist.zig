// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The logic of the virtual tables: column widths and their resize handles,
//! the scrollbar thumb, the scroll position and the scroll anchor. The row
//! geometry and the smooth scroll come from the shell (ui/vlist.zig). This
//! file draws nothing; table.zig draws.
const std = @import("std");
const shell = @import("shell");
const ui_mod = shell.ui;
const list = shell.vlist;

const Rect = ui_mod.Rect;

pub const row_h: f32 = 30;
pub const header_h: f32 = 32;
pub const max_cols = 12;
/// The rows that the anchor remembers. A taller view uses its first rows.
pub const max_anchor = 64;

/// Every column of every table. A column id is also the sort key.
pub const Column = enum(u8) {
    name,
    pid,
    status,
    user,
    cpu,
    memory,
    disk,
    gpu,
    threads,
    ppid,
    nice,
    vram,
    publisher,
    kind,
    processes,
    cpu_time,
    io_read,
    io_write,
    proto,
    local,
    remote,

    pub const count = @typeInfo(Column).@"enum".field_names.len;

    /// Text columns sort up first, number columns sort down first.
    pub fn descFirst(col: Column) bool {
        return switch (col) {
            .cpu, .memory, .disk, .gpu, .threads, .vram => true,
            .processes, .cpu_time, .io_read, .io_write => true,
            else => false,
        };
    }
};

/// A column of a page. The first column of a page takes the free width.
pub const Def = struct {
    id: Column,
    w: f32,
    min: f32 = 56,
    end: bool = false,
};

/// A column at its place of the last layout. x starts at the table edge.
pub const Placed = struct {
    id: Column = .name,
    x: f32 = 0,
    w: f32 = 0,
    min: f32 = 0,
    end: bool = false,
};

/// Place the columns in `total` pixels. `widths` holds the user widths
/// (0: the default). When the columns do not fit, each value column gives
/// width down to its minimum.
pub fn layout(
    defs: []const Def,
    widths: *const [Column.count]f32,
    total: f32,
    out: *[max_cols]Placed,
) usize {
    var n = @min(defs.len, out.len);
    if (n == 0) return 0;
    // The last columns go when even the minimum widths do not fit.
    var least: f32 = 0;
    for (defs[0..n]) |d| least += d.min;
    while (n > 2 and least > total) {
        n -= 1;
        least -= defs[n].min;
    }
    var rest: f32 = 0;
    var spare: f32 = 0;
    for (defs[1..n], out[1..n]) |d, *p| {
        const own = widths[@backingInt(d.id)];
        const w = @max(d.min, if (own > 0) own else d.w);
        p.* = .{ .id = d.id, .w = w, .min = d.min, .end = d.end };
        rest += w;
        spare += w - d.min;
    }
    const lack = defs[0].min + rest - total;
    if (lack > 0 and spare > 0) {
        const k = @min(1, lack / spare);
        rest = 0;
        for (out[1..n]) |*p| {
            p.w = @round(p.w - (p.w - p.min) * k);
            rest += p.w;
        }
    }
    const first = @max(defs[0].min, total - rest);
    out[0] = .{ .id = defs[0].id, .w = first, .min = defs[0].min, .end = defs[0].end };
    var x: f32 = 0;
    for (out[0..n]) |*p| {
        p.x = x;
        x += p.w;
    }
    return n;
}

/// Move the edge between two neighbour columns by `dx`. Their sum stays, so
/// the edge follows the pointer and no other column moves.
pub fn resize(a: Placed, b: Placed, dx: f32) [2]f32 {
    const low = @min(0, a.min - a.w);
    const high = @max(0, b.w - b.min);
    const d = std.math.clamp(@round(dx), low, high);
    return .{ a.w + d, b.w - d };
}

pub const min_thumb: f32 = 36;

pub const Thumb = struct { y: f32, h: f32 };

/// The thumb of a track with the height `track`, or null when all rows fit.
pub fn thumb(track: f32, content: f32, pos: f32) ?Thumb {
    if (track <= 0 or content <= track + 0.5) return null;
    const h = @min(track, @max(min_thumb, track * track / content));
    const k = std.math.clamp(pos / (content - track), 0, 1);
    return .{ .y = k * (track - h), .h = h };
}

/// The scroll position that puts the top of the thumb at `top`.
pub fn posOfThumb(track: f32, content: f32, top: f32) f32 {
    const t = thumb(track, content, 0) orelse return 0;
    const run = track - t.h;
    if (run <= 0) return 0;
    return std.math.clamp(top / run, 0, 1) * (content - track);
}

/// The half-open range of the rows between two offsets.
pub fn visible(total: usize, from: f32, to: f32) [2]usize {
    const g = list.geometry(.{ .total = total }, .{ .main = row_h });
    const r = list.visible(g, from, to);
    return .{ @intCast(r[0]), @intCast(r[1]) };
}

/// The keys of the visible rows before a change of the row list. The scroll
/// position then moves by the median move of these rows: new rows above the
/// view do not push the view, and one row that jumps does not pull it.
pub const Anchor = struct {
    first: usize = 0,
    keys: [max_anchor]u64 = undefined,
    n: usize = 0,

    pub fn add(a: *Anchor, key: u64) void {
        if (a.n >= a.keys.len) return;
        a.keys[a.n] = key;
        a.n += 1;
    }

    /// The move of the view in rows. `now` has the keys of the new list.
    pub fn shift(a: *const Anchor, ctx: anytype, total: usize) i32 {
        var moves: [max_anchor]i32 = undefined;
        var n: usize = 0;
        for (0..total) |row| {
            const key = ctx.keyAt(row);
            const at = std.mem.indexOfScalar(u64, a.keys[0..a.n], key) orelse continue;
            if (n >= moves.len) break;
            moves[n] = @as(i32, @intCast(row)) - @as(i32, @intCast(a.first + at));
            n += 1;
        }
        if (n == 0) return 0;
        std.sort.pdq(i32, moves[0..n], {}, std.sort.asc(i32));
        return moves[n / 2];
    }
};

/// The state of one table. It lives as long as the window.
pub const Table = struct {
    scroll: list.SmoothScroll = .{},
    widths: [Column.count]f32 = @splat(0),
    sort: Column = .name,
    desc: bool = false,
    /// The key of the selected row (0: none).
    sel: u64 = 0,
    /// The geometry of the last build, for the events.
    cols: [max_cols]Placed = @splat(.{}),
    cols_n: usize = 0,
    rows: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    pub fn setTotal(t: *Table, total: usize) void {
        t.scroll.extent = @as(f32, @floatFromInt(total)) * row_h;
    }

    pub fn viewH(t: *const Table) f32 {
        return @max(1, t.rows.h);
    }

    pub fn rowsPerPage(t: *const Table) usize {
        return @max(1, @as(usize, @intFromFloat(@floor(t.viewH() / row_h))) -| 1);
    }

    pub fn toTop(t: *Table) void {
        t.scroll.pos = 0;
        t.scroll.target = 0;
    }

    pub fn show(t: *Table, row: usize) void {
        const top = @as(f32, @floatFromInt(row)) * row_h;
        t.scroll.ensureVisible(top, top + row_h, t.viewH());
    }

    /// Move the view with its rows. The top of the list stays the top.
    pub fn moveRows(t: *Table, rows: i32) void {
        if (rows == 0 or t.scroll.pos < 1) return;
        const d = @as(f32, @floatFromInt(rows)) * row_h;
        t.scroll.pos = @max(0, t.scroll.pos + d);
        t.scroll.target = @max(0, t.scroll.target + d);
        _ = t.scroll.clamp(t.viewH());
    }

    /// Put the view at `pos` now (the thumb drag).
    pub fn jump(t: *Table, pos: f32) void {
        t.scroll.pos = pos;
        t.scroll.target = pos;
        _ = t.scroll.clamp(t.viewH());
    }

    /// The same column again flips the direction.
    pub fn sortBy(t: *Table, col: Column) void {
        if (t.sort == col) {
            t.desc = !t.desc;
        } else {
            t.sort = col;
            t.desc = col.descFirst();
        }
    }
};

const test_defs = [_]Def{
    .{ .id = .name, .w = 200, .min = 140 },
    .{ .id = .cpu, .w = 90, .min = 60, .end = true },
    .{ .id = .memory, .w = 110, .min = 70, .end = true },
};

test "the first column takes the free width" {
    var out: [max_cols]Placed = @splat(.{});
    const widths: [Column.count]f32 = @splat(0);
    try std.testing.expectEqual(@as(usize, 3), layout(&test_defs, &widths, 700, &out));
    try std.testing.expectEqual(@as(f32, 500), out[0].w);
    try std.testing.expectEqual(@as(f32, 590), out[2].x);
}

test "a narrow table shrinks the value columns to their minimum" {
    var out: [max_cols]Placed = @splat(.{});
    const widths: [Column.count]f32 = @splat(0);
    _ = layout(&test_defs, &widths, 270, &out);
    try std.testing.expectEqual(@as(f32, 60), out[1].w);
    try std.testing.expectEqual(@as(f32, 70), out[2].w);
    try std.testing.expectEqual(@as(f32, 140), out[0].w);
    _ = layout(&test_defs, &widths, 305, &out);
    const sum = out[0].w + out[1].w + out[2].w;
    try std.testing.expectApproxEqAbs(@as(f32, 305), sum, 1);
}

test "a very narrow table hides its last columns" {
    var out: [max_cols]Placed = @splat(.{});
    const widths: [Column.count]f32 = @splat(0);
    try std.testing.expectEqual(@as(usize, 2), layout(&test_defs, &widths, 250, &out));
    try std.testing.expectEqual(@as(usize, 2), layout(&test_defs, &widths, 10, &out));
}

test "a column resize keeps the sum and the minimum widths" {
    const a: Placed = .{ .w = 100, .min = 60 };
    const b: Placed = .{ .w = 80, .min = 70 };
    try std.testing.expectEqual([2]f32{ 105, 75 }, resize(a, b, 5));
    try std.testing.expectEqual([2]f32{ 110, 70 }, resize(a, b, 500));
    try std.testing.expectEqual([2]f32{ 60, 120 }, resize(a, b, -500));
}

test "the thumb has a minimum height and maps back to the position" {
    try std.testing.expect(thumb(400, 300, 0) == null);
    const t = thumb(400, 40000, 0).?;
    try std.testing.expectEqual(min_thumb, t.h);
    const end = thumb(400, 40000, 39600).?;
    try std.testing.expectApproxEqAbs(@as(f32, 400), end.y + end.h, 0.01);
    const pos: f32 = 12345;
    const mid = thumb(400, 40000, pos).?;
    try std.testing.expectApproxEqAbs(pos, posOfThumb(400, 40000, mid.y), 0.5);
    try std.testing.expectEqual(@as(f32, 0), posOfThumb(400, 40000, -20));
    try std.testing.expectEqual(@as(f32, 39600), posOfThumb(400, 40000, 900));
}

test "only the rows in the view are visible" {
    try std.testing.expectEqual([2]usize{ 0, 4 }, visible(1000, 0, 4 * row_h));
    try std.testing.expectEqual([2]usize{ 10, 15 }, visible(1000, 10.5 * row_h, 14.5 * row_h));
    try std.testing.expectEqual([2]usize{ 0, 2 }, visible(2, 0, 9000));
    try std.testing.expectEqual([2]usize{ 0, 0 }, visible(0, 0, 9000));
}

const Keys = struct {
    list: []const u64,
    fn keyAt(k: Keys, row: usize) u64 {
        return k.list[row];
    }
};

test "the anchor follows inserted rows and ignores one row that jumps" {
    var a: Anchor = .{ .first = 2 };
    for ([_]u64{ 12, 13, 14, 15 }) |k| a.add(k);
    const added: Keys = .{ .list = &.{ 1, 2, 10, 11, 12, 13, 14, 15 } };
    try std.testing.expectEqual(@as(i32, 2), a.shift(added, added.list.len));
    const jumped: Keys = .{ .list = &.{ 15, 10, 12, 13, 14, 11 } };
    try std.testing.expectEqual(@as(i32, 0), a.shift(jumped, jumped.list.len));
    const gone: Keys = .{ .list = &.{ 1, 2 } };
    try std.testing.expectEqual(@as(i32, 0), a.shift(gone, gone.list.len));
}

test "the view stays at the top and moves with its rows below the top" {
    var t: Table = .{ .rows = .{ .x = 0, .y = 0, .w = 100, .h = 5 * row_h } };
    t.setTotal(100);
    t.moveRows(3);
    try std.testing.expectEqual(@as(f32, 0), t.scroll.pos);
    t.jump(10 * row_h);
    t.moveRows(3);
    try std.testing.expectEqual(13 * row_h, t.scroll.pos);
    t.moveRows(-50);
    try std.testing.expectEqual(@as(f32, 0), t.scroll.pos);
}
