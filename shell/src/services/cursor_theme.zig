// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! XCursor themes ([appearance] cursor_theme and cursor_size).
//! Discovery: a cursor theme is a directory with a cursors/ subdir in an icon
//! dir. Apply: XCURSOR_THEME and XCURSOR_SIZE in the shell environment (apps
//! that the shell starts) and Hyprland setcursor. GTK gets the values through
//! services/gtk_themes.zig. Apps that Hyprland starts get them through the
//! hl.env lines of plugins/hyprland/lua.zig.

const std = @import("std");
const c = @import("c");
const config = @import("../core/config.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const gtk_themes = @import("gtk_themes.zig");
const Header = @import("../compositor/api.zig").Header;

/// Append the icon dirs to `out` in XDG order, plus ~/.icons and the system profile.
pub fn iconDirs(a: std.mem.Allocator, out: *std.ArrayList([:0]const u8)) void {
    const xdg_home = proc.env("XDG_DATA_HOME", "");
    if (xdg_home.len > 0) add(a, out, &.{ xdg_home, "icons" });
    const home = proc.env("HOME", "");
    if (home.len > 0) {
        add(a, out, &.{ home, ".icons" });
        add(a, out, &.{ home, ".local/share/icons" });
    }
    const data_dirs = proc.env("XDG_DATA_DIRS", "/usr/local/share:/usr/share");
    var it = std.mem.tokenizeScalar(u8, data_dirs, ':');
    while (it.next()) |d| add(a, out, &.{ d, "icons" });
    add(a, out, &.{"/run/current-system/sw/share/icons"});
}

fn add(a: std.mem.Allocator, out: *std.ArrayList([:0]const u8), parts: []const []const u8) void {
    const p = files.joinZ(a, parts) orelse return;
    out.append(a, p) catch {};
}

/// Add each cursor theme in `dir` to `list` (a settings FixedList).
pub fn scanDir(a: std.mem.Allocator, dir: [:0]const u8, list: anytype) void {
    const d = c.opendir(dir.ptr) orelse return;
    defer _ = c.closedir(d);
    while (c.readdir(d)) |ent| {
        if (list.n >= list.items.len) return;
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
        if (name.len == 0 or name[0] == '.' or list.contains(name)) continue;
        if (!gtk_themes.validThemeName(name)) continue;
        const cursors = files.joinZ(a, &.{ dir, name, "cursors" }) orelse continue;
        if (files.exists(cursors)) list.add(name);
    }
}

/// Add the cursor themes of all icon dirs to `list`.
pub fn scan(gpa: std.mem.Allocator, list: anytype) void {
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    var dirs: std.ArrayList([:0]const u8) = .empty;
    iconDirs(tmp.allocator(), &dirs);
    for (dirs.items) |d| scanDir(tmp.allocator(), d, list);
}

/// Apply the cursor to the shell environment and to Hyprland. An empty theme
/// and a size of 0 keep the current value. Call when the values change.
pub fn apply(ap: *const config.Config.Appearance, comp: ?*Header) void {
    const t = ap.cursor_theme.slice();
    if (t.len == 0 and ap.cursor_size == 0) return;
    var tbuf: [80]u8 = undefined;
    if (t.len > 0 and gtk_themes.validThemeName(t)) {
        const tz = std.fmt.bufPrintSentinel(&tbuf, "{s}", .{t}, 0) catch return;
        _ = c.setenv("XCURSOR_THEME", tz.ptr, 1);
    }
    var sbuf: [8]u8 = undefined;
    if (ap.cursor_size > 0) {
        const sz = std.fmt.bufPrintSentinel(&sbuf, "{d}", .{ap.cursor_size}, 0) catch return;
        _ = c.setenv("XCURSOR_SIZE", sz.ptr, 1);
        _ = c.setenv("HYPRCURSOR_SIZE", sz.ptr, 1);
    }
    const size = std.fmt.parseInt(u32, proc.env("XCURSOR_SIZE", "24"), 10) catch 24;
    if (comp) |h| h.call(.setCursor, .{ proc.env("XCURSOR_THEME", "default"), size });
}

test "cursor theme discovery finds directories with a cursors subdir" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const base = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    var buf: [512]u8 = undefined;
    // The scan skips hidden dirs and dirs without a cursors subdir.
    const rels = [_][]const u8{
        "Bibata/cursors", "Adwaita/cursors", "NeoLine/apps", ".hidden/cursors",
    };
    for (rels) |rel| {
        const p = try std.fmt.bufPrint(&buf, "{s}/{s}", .{ base, rel });
        try std.testing.expect(files.makePath(p));
    }
    var list: @import("../settings/model.zig").IconThemeList = .{};
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const dir = try std.fmt.bufPrintSentinel(&buf, "{s}", .{base}, 0);
    scanDir(arena.allocator(), dir, &list);
    scanDir(arena.allocator(), dir, &list);
    try std.testing.expectEqual(@as(usize, 2), list.n);
    try std.testing.expect(list.contains("Bibata"));
    try std.testing.expect(list.contains("Adwaita"));
    try std.testing.expect(!list.contains("NeoLine"));
    var dirs: std.ArrayList([:0]const u8) = .empty;
    iconDirs(arena.allocator(), &dirs);
    const last = dirs.items[dirs.items.len - 1];
    try std.testing.expectEqualStrings("/run/current-system/sw/share/icons", last);
}
