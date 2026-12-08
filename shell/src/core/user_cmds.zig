// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! User-defined commands of the right-click menus (key "commands" in the
//! [desktop] section of shell.toml). Each entry is one string:
//!
//!     "label|mode|target|icon|command"
//!
//! mode: background or terminal. target: desktop (the background menu),
//! files (the file icon menu) or both. icon: a name of the shell icon set,
//! or empty. The command is the rest of the string (it can contain "|").
//! The parser ignores broken entries and entries after the maximum count.
const std = @import("std");
const config = @import("config.zig");
const runner = @import("../services/runner.zig");

/// The maximum count. The desktop menu has room for 24 entries in total.
pub const max = 6;

pub const Mode = enum(u8) { background, terminal };
pub const Target = enum(u8) { desktop, files, both };

pub const Command = struct {
    label: config.SmallText = .{},
    command: config.FixedText(200) = .{},
    mode: Mode = .background,
    target: Target = .desktop,
    icon: config.FixedText(24) = .{},

    /// True when the command shows in the file icon menu (on_files) or in
    /// the background menu (not on_files).
    pub fn shows(c: *const Command, on_files: bool) bool {
        return c.target == .both or c.target == (if (on_files) Target.files else .desktop);
    }
};

pub const List = struct {
    items: [max]Command = @splat(.{}),
    n: usize = 0,

    pub fn slice(l: *const List) []const Command {
        return l.items[0..l.n];
    }

    /// Add a command. Returns false when the list is full.
    pub fn add(l: *List, c: Command) bool {
        if (l.n >= max) return false;
        l.items[l.n] = c;
        l.n += 1;
        return true;
    }

    pub fn remove(l: *List, index: usize) void {
        if (index >= l.n) return;
        for (index..l.n - 1) |i| l.items[i] = l.items[i + 1];
        l.n -= 1;
    }

    /// Swap the entry at index with the entry above it.
    pub fn moveUp(l: *List, index: usize) void {
        if (index == 0 or index >= l.n) return;
        std.mem.swap(Command, &l.items[index - 1], &l.items[index]);
    }

    /// The indexes of the commands for one menu, in list order.
    pub fn forMenu(l: *const List, on_files: bool, out: *[max]u8) []const u8 {
        var n: usize = 0;
        for (l.slice(), 0..) |*c, i| if (c.shows(on_files)) {
            out[n] = @intCast(i);
            n += 1;
        };
        return out[0..n];
    }
};

/// One entry from its string, or null when the entry is broken.
pub fn parseEntry(item: []const u8) ?Command {
    var parts = std.mem.splitScalar(u8, item, '|');
    const label = std.mem.trim(u8, parts.next() orelse return null, " \t");
    const mode_s = std.mem.trim(u8, parts.next() orelse return null, " \t");
    const mode = std.meta.stringToEnum(Mode, mode_s) orelse return null;
    const target_s = std.mem.trim(u8, parts.next() orelse return null, " \t");
    const target = std.meta.stringToEnum(Target, target_s) orelse return null;
    const icon = std.mem.trim(u8, parts.next() orelse return null, " \t");
    const command = std.mem.trim(u8, parts.rest(), " \t");
    if (label.len == 0 or command.len == 0) return null;
    var c: Command = .{ .mode = mode, .target = target };
    c.label.set(label);
    c.command.set(command);
    c.icon.set(icon);
    return c;
}

/// Write one entry as its string. A "|" in the label or the icon becomes
/// a space, so the string parses back to the same entry.
pub fn writeEntry(w: *std.Io.Writer, c: *const Command) std.Io.Writer.Error!void {
    const parts = [_][]const u8{
        c.label.slice(), "|", @tagName(c.mode), "|", @tagName(c.target), "|", c.icon.slice(),
    };
    for (parts, 0..) |part, i| {
        if (i % 2 == 1) {
            try w.writeAll(part);
        } else for (part) |b| try w.writeByte(if (b == '|') ' ' else b);
    }
    try w.print("|{s}", .{c.command.slice()});
}

/// The list as a TOML array literal (for the settings program), or null
/// when buf is too small.
pub fn literal(l: *const List, buf: []u8) ?[]const u8 {
    var w = std.Io.Writer.fixed(buf);
    writeLiteral(&w, l) catch return null;
    return w.buffered();
}

fn writeLiteral(w: *std.Io.Writer, l: *const List) std.Io.Writer.Error!void {
    var one: [400]u8 = undefined;
    try w.writeByte('[');
    for (l.slice(), 0..) |*c, i| {
        if (i > 0) try w.writeAll(", ");
        var ew = std.Io.Writer.fixed(&one);
        try writeEntry(&ew, c);
        try w.writeByte('"');
        for (ew.buffered()) |b| switch (b) {
            '"', '\\' => try w.print("\\{c}", .{b}),
            '\n' => try w.writeAll("\\n"),
            '\t' => try w.writeAll("\\t"),
            else => try w.writeByte(b),
        };
        try w.writeByte('"');
    }
    try w.writeByte(']');
}

/// The CALICO_FILES variable and the cwd: "$1" is the directory, "$2" the
/// command, the rest are the file paths. CALICO_FILES holds the paths, one
/// per line. The command then runs with "/bin/sh -c" and gets the paths as
/// "$@".
pub const start_script = "cd -- \"$1\" || exit; shift; c=$1; shift; " ++
    "CALICO_FILES=$(printf '%s\\n' \"$@\"); export CALICO_FILES; " ++
    "exec /bin/sh -c \"$c\" calico \"$@\"";

/// Build the argv that runs c in dir with the file paths. Returns false
/// when a terminal is needed and none is found, or when the paths do not
/// fit in the argv.
pub fn build(
    out: *runner.Argv,
    c: *const Command,
    dir: []const u8,
    paths: []const []const u8,
    terminal: []const u8,
    preferred: []const u8,
    has: runner.Installed,
) bool {
    if (c.mode == .terminal) {
        if (!runner.terminalPrefix(out, terminal, preferred, has)) return false;
        // The hold script waits for Enter after the command ends.
        for ([_][]const u8{ "/bin/sh", "-c", runner.hold, "sh", dir }) |s| out.add(s);
    }
    const head = [_][]const u8{ "/bin/sh", "-c", start_script, "sh", dir, c.command.slice() };
    for (head) |s| out.add(s);
    if (out.len + paths.len > out.items.len) return false;
    for (paths) |p| out.add(p);
    return true;
}

test "parse and write user commands" {
    const c = parseEntry(" Open in Code | background | files | folder | code \"$@\" | cat").?;
    try std.testing.expectEqualStrings("Open in Code", c.label.slice());
    try std.testing.expectEqual(Mode.background, c.mode);
    try std.testing.expectEqual(Target.files, c.target);
    try std.testing.expectEqualStrings("folder", c.icon.slice());
    try std.testing.expectEqualStrings("code \"$@\" | cat", c.command.slice());
    try std.testing.expect(parseEntry("x|bogus|files||ls") == null);
    try std.testing.expect(parseEntry("x|terminal|nowhere||ls") == null);
    try std.testing.expect(parseEntry("|terminal|both||ls") == null);
    try std.testing.expect(parseEntry("x|terminal|both||  ") == null);
    try std.testing.expect(parseEntry("x|terminal|both") == null);

    var list: List = .{};
    try std.testing.expect(list.add(c));
    var d = parseEntry("Top|terminal|desktop||htop").?;
    d.label.set("A|B");
    try std.testing.expect(list.add(d));
    var buf: [1024]u8 = undefined;
    const lit = literal(&list, &buf).?;
    const want = "[\"Open in Code|background|files|folder|code \\\"$@\\\" | cat\", " ++
        "\"A B|terminal|desktop||htop\"]";
    try std.testing.expectEqualStrings(want, lit);
}

test "the config file reads user commands and skips broken entries" {
    var err: config.Error = .{};
    const text =
        \\[desktop]
        \\commands = [
        \\  "Edit|terminal|files|pencil|nvim \"$@\"",
        \\  "broken entry",
        \\  "Top|terminal|desktop||htop",
        \\  "Wall|background|both||swaybg",
        \\]
        \\icons = false
        \\
    ;
    const cfg = try config.parse(text, &err);
    try std.testing.expectEqual(@as(usize, 3), cfg.desktop.commands.n);
    try std.testing.expectEqualStrings("Edit", cfg.desktop.commands.items[0].label.slice());
    const nvim = cfg.desktop.commands.items[0].command.slice();
    try std.testing.expectEqualStrings("nvim \"$@\"", nvim);
    try std.testing.expect(!cfg.desktop.icons);
    // A value that is not an array gives an empty list, not an error.
    const bad = try config.parse("[desktop]\ncommands = 3\nicons = false\n", &err);
    try std.testing.expectEqual(@as(usize, 0), bad.desktop.commands.n);
    try std.testing.expect(!bad.desktop.icons);
    // Entries after the maximum count are ignored.
    var many: [2048]u8 = undefined;
    var w = std.Io.Writer.fixed(&many);
    try w.writeAll("[desktop]\ncommands = [");
    for (0..max + 3) |i| try w.print("\"C{d}|background|both||true\", ", .{i});
    try w.writeAll("]\n");
    const full = try config.parse(w.buffered(), &err);
    try std.testing.expectEqual(@as(usize, max), full.desktop.commands.n);
    // The settings literal parses back to the same list.
    var buf: [2048]u8 = undefined;
    var round: [2200]u8 = undefined;
    var rw = std.Io.Writer.fixed(&round);
    try rw.print("[desktop]\ncommands = {s}\n", .{literal(&cfg.desktop.commands, &buf).?});
    const again = try config.parse(rw.buffered(), &err);
    try std.testing.expect(std.meta.eql(cfg.desktop.commands, again.desktop.commands));
}

test "menu filter by target" {
    var list: List = .{};
    const entries = [_][]const u8{
        "A|background|desktop||a",
        "B|background|files||b",
        "C|terminal|both||c",
    };
    for (entries) |s|
        _ = list.add(parseEntry(s).?);
    var idx: [max]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &.{ 0, 2 }, list.forMenu(false, &idx));
    try std.testing.expectEqualSlices(u8, &.{ 1, 2 }, list.forMenu(true, &idx));
    list.moveUp(2);
    try std.testing.expectEqualStrings("C", list.items[1].label.slice());
    list.remove(0);
    try std.testing.expectEqual(@as(usize, 2), list.n);
    try std.testing.expectEqualSlices(u8, &.{ 0, 1 }, list.forMenu(true, &idx));
}

test "argv and environment for file targets" {
    const has = struct {
        fn f(name: []const u8) bool {
            return std.mem.eql(u8, name, "foot");
        }
    }.f;
    const bg = parseEntry("Zip|background|files||zip -r out.zip \"$@\"").?;
    var a: runner.Argv = .{};
    const sel = [_][]const u8{ "/home/u/Desktop/a b", "/home/u/Desktop/c" };
    try std.testing.expect(build(&a, &bg, "/home/u/Desktop", &sel, "", "", has));
    const s = a.slice();
    try std.testing.expectEqual(@as(usize, 8), s.len);
    try std.testing.expectEqualStrings("/bin/sh", s[0]);
    try std.testing.expectEqualStrings(start_script, s[2]);
    try std.testing.expectEqualStrings("/home/u/Desktop", s[4]);
    try std.testing.expectEqualStrings("zip -r out.zip \"$@\"", s[5]);
    try std.testing.expectEqualStrings("/home/u/Desktop/a b", s[6]);

    const term = parseEntry("Top|terminal|desktop||htop").?;
    var t: runner.Argv = .{};
    try std.testing.expect(build(&t, &term, "/d", &.{}, "auto", "", has));
    try std.testing.expectEqualStrings("foot", t.slice()[0]);
    try std.testing.expectEqualStrings(runner.hold, t.slice()[3]);
    try std.testing.expectEqualStrings("/d", t.slice()[5]);
    try std.testing.expectEqualStrings("/bin/sh", t.slice()[6]);
    try std.testing.expectEqualStrings("htop", t.slice()[t.len - 1]);
    var none: runner.Argv = .{};
    const no_term = struct {
        fn f(_: []const u8) bool {
            return false;
        }
    }.f;
    try std.testing.expect(!build(&none, &term, "/d", &.{}, "auto", "", no_term));
    var full: runner.Argv = .{};
    const many: [runner.max_argv][]const u8 = @splat("/d/x");
    try std.testing.expect(!build(&full, &bg, "/d", &many, "", "", has));
}
