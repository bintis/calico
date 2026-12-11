// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The saved state of the window: $XDG_CONFIG_HOME/calico-shell/taskmgr.toml.
//! It has the update speed, the extra columns, the CPU graph, the width of the
//! inspector, and the sort and the column widths of each table.
const std = @import("std");
const shell = @import("shell");
const files = shell.files;
const app_mod = @import("app.zig");
const vlist = @import("vlist.zig");

const App = app_mod.App;
const Page = app_mod.Page;
const Column = vlist.Column;

fn filePath(buf: []u8) ?[]const u8 {
    return files.configSubdir(buf, "calico-shell/taskmgr.toml");
}

pub fn load(a: *App) void {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const rel = filePath(&pbuf) orelse return;
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&zbuf, "{s}", .{rel}, 0) catch return;
    var text: [4096]u8 = undefined;
    parse(a, files.readStack(path, &text) orelse return);
}

pub fn save(a: *const App) void {
    var dbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (files.configSubdir(&dbuf, "calico-shell")) |dir| _ = files.makePath(dir);
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = filePath(&pbuf) orelse return;
    var text: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&text);
    print(a, &w) catch return;
    _ = files.writeAtomic(path, w.buffered());
}

/// Set one key ("set KEY VALUE" of calico-taskmgr). Returns the new line of
/// the key in out, or null when the key or the value is not valid.
pub fn setKey(a: *App, key: []const u8, value: []const u8, out: []u8) ?[]const u8 {
    var in: [256]u8 = undefined;
    parse(a, std.fmt.bufPrint(&in, "{s} = {s}", .{ key, value }) catch return null);
    var w: std.Io.Writer = .fixed(out);
    print(a, &w) catch return null;
    var lines = std.mem.splitScalar(u8, w.buffered(), '\n');
    while (lines.next()) |l| {
        const own = std.mem.startsWith(u8, l, key) and std.mem.startsWith(u8, l[key.len..], " =");
        if (!own) continue;
        return if (std.mem.indexOf(u8, l, std.mem.trim(u8, value, "\"")) != null) l else null;
    }
    return null;
}

/// Read the lines `key = value`. A wrong line keeps the default.
pub fn parse(a: *App, text: []const u8) void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const eq = std.mem.indexOfScalar(u8, raw, '=') orelse continue;
        const key = std.mem.trim(u8, raw[0..eq], " \t");
        const value = std.mem.trim(u8, raw[eq + 1 ..], " \t\r\"");
        if (std.mem.eql(u8, key, "update_speed")) {
            a.update_speed = std.meta.stringToEnum(app_mod.UpdateSpeed, value) orelse continue;
        } else if (std.mem.eql(u8, key, "show_cols")) {
            a.show_cols = std.fmt.parseInt(u8, value, 10) catch continue;
        } else if (std.mem.eql(u8, key, "cpu_graph")) {
            a.cpu_graph = std.meta.stringToEnum(app_mod.CpuGraph, value) orelse continue;
        } else if (std.mem.eql(u8, key, "kernel_times")) {
            const Bool = enum { false, true };
            const on = std.meta.stringToEnum(Bool, value) orelse continue;
            a.show_kernel = on == .true;
        } else if (std.mem.eql(u8, key, "inspector_width")) {
            const w = std.fmt.parseInt(u16, value, 10) catch continue;
            a.inspector_w = @floatFromInt(std.math.clamp(w, 200, 600));
        } else if (std.mem.startsWith(u8, key, "sort_")) {
            const page = std.meta.stringToEnum(Page, key["sort_".len..]) orelse continue;
            parseSort(a, page, value);
        } else if (std.mem.startsWith(u8, key, "widths_")) {
            const page = std.meta.stringToEnum(Page, key["widths_".len..]) orelse continue;
            parseWidths(&a.tables[@backingInt(page)], value);
        }
    }
}

/// "cpu desc" or "name asc". The page must have the column.
fn parseSort(a: *App, page: Page, value: []const u8) void {
    var it = std.mem.tokenizeScalar(u8, value, ' ');
    const col = std.meta.stringToEnum(Column, it.next() orelse return) orelse return;
    var buf: [vlist.max_cols]vlist.Def = undefined;
    for (a.defs(page, &buf)) |d| if (d.id == col) {
        const t = &a.tables[@backingInt(page)];
        t.sort = col;
        t.desc = std.mem.eql(u8, it.next() orelse "asc", "desc");
        return;
    };
}

/// "cpu:90 memory:120".
fn parseWidths(t: *vlist.Table, value: []const u8) void {
    var it = std.mem.tokenizeScalar(u8, value, ' ');
    while (it.next()) |part| {
        const colon = std.mem.indexOfScalar(u8, part, ':') orelse continue;
        const col = std.meta.stringToEnum(Column, part[0..colon]) orelse continue;
        const w = std.fmt.parseInt(u16, part[colon + 1 ..], 10) catch continue;
        t.widths[@backingInt(col)] = @floatFromInt(@min(w, 2000));
    }
}

pub fn print(a: *const App, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try w.print("# The state of the task manager window.\n", .{});
    try w.print("update_speed = \"{s}\"\n", .{@tagName(a.update_speed)});
    try w.print("show_cols = {d}\n", .{a.show_cols});
    try w.print("cpu_graph = \"{s}\"\n", .{@tagName(a.cpu_graph)});
    try w.print("kernel_times = {}\n", .{a.show_kernel});
    try w.print("inspector_width = {d:.0}\n", .{a.inspector_w});
    for (&a.tables, 0..) |*t, i| {
        const page: Page = @fromBackingInt(@intCast(i));
        if (!page.hasTable()) continue;
        const dir = if (t.desc) "desc" else "asc";
        try w.print("sort_{s} = \"{s} {s}\"\n", .{ @tagName(page), @tagName(t.sort), dir });
        var any = false;
        for (t.widths, 0..) |width, c| {
            if (width <= 0) continue;
            if (any) try w.writeAll(" ") else try w.print("widths_{s} = \"", .{@tagName(page)});
            any = true;
            try w.print(
                "{s}:{d:.0}",
                .{ @tagName(@as(Column, @fromBackingInt(@intCast(c)))), width },
            );
        }
        if (any) try w.writeAll("\"\n");
    }
}

test "setKey changes one key and refuses a bad key or value" {
    const a = try std.testing.allocator.create(App);
    defer std.testing.allocator.destroy(a);
    a.* = .{};
    var out: [4096]u8 = undefined;
    const line = setKey(a, "update_speed", "low", &out) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("update_speed = \"low\"", line);
    try std.testing.expectEqual(app_mod.UpdateSpeed.low, a.update_speed);
    try std.testing.expect(setKey(a, "update_speed", "warp", &out) == null);
    try std.testing.expect(setKey(a, "no_such_key", "1", &out) == null);
}

test "the saved state reads back, and wrong lines keep the default" {
    const gpa = std.testing.allocator;
    const a = try gpa.create(App);
    defer gpa.destroy(a);
    const b = try gpa.create(App);
    defer gpa.destroy(b);
    a.* = .{};
    b.* = .{};
    a.update_speed = .low;
    a.show_cols = 5;
    a.cpu_graph = .logical;
    a.show_kernel = false;
    a.inspector_w = 333;
    a.tables[0].sort = .memory;
    a.tables[0].widths[@backingInt(Column.memory)] = 140;
    a.tables[0].widths[@backingInt(Column.gpu)] = 70;
    var text: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&text);
    try print(a, &w);
    parse(b, w.buffered());
    try std.testing.expectEqual(a.update_speed, b.update_speed);
    try std.testing.expectEqual(a.show_cols, b.show_cols);
    try std.testing.expectEqual(app_mod.CpuGraph.logical, b.cpu_graph);
    try std.testing.expect(!b.show_kernel);
    try std.testing.expectEqual(a.inspector_w, b.inspector_w);
    try std.testing.expectEqual(a.tables[0].sort, b.tables[0].sort);
    try std.testing.expectEqualSlices(f32, &a.tables[0].widths, &b.tables[0].widths);
    parse(b, "update_speed = \"warp\"\nsort_startup = \"cpu desc\"\nshow_cols = x\n");
    parse(b, "cpu_graph = \"numa\"\nkernel_times = maybe\n");
    try std.testing.expectEqual(app_mod.CpuGraph.logical, b.cpu_graph);
    try std.testing.expect(!b.show_kernel);
    try std.testing.expectEqual(a.update_speed, b.update_speed);
    try std.testing.expectEqual(Column.name, b.tables[@backingInt(Page.startup)].sort);
}
