// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The installed applications for the process tables: the friendly name and
//! the icon of a process. The desktop entries load once, and only the used
//! texts stay in memory. A lookup is a binary
//! search in a fixed array and allocates nothing.
const std = @import("std");
const shell = @import("shell");
const ui_mod = shell.ui;

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
pub const none: u16 = std.math.maxInt(u16);

/// Programs that run other programs. Their name says nothing about the app.
const launchers = [_][]const u8{
    "sh",   "bash",     "zsh",       "fish",   "env",     "python",     "python3",
    "perl", "node",     "java",      "ruby",   "flatpak", "snap",       "electron",
    "wine", "xdg-open", "systemctl", "pkexec", "sudo",    "gtk-launch", "gapplication",
};

const Key = struct { hash: u64, app: u16, rank: u8 };

fn hashOf(text: []const u8) u64 {
    var h = std.hash.Wyhash.init(17);
    for (text) |ch| h.update(&.{std.ascii.toLower(ch)});
    return h.final();
}

/// The program name of an Exec line, and true when the line has no words
/// after it except options and field codes.
pub fn execName(exec: []const u8) struct { name: []const u8, plain: bool } {
    var it = std.mem.tokenizeAny(u8, exec, " \t\"");
    var name: []const u8 = "";
    var plain = true;
    while (it.next()) |word| {
        if (name.len == 0) {
            // "env NAME=value program" starts the program.
            if (std.mem.eql(u8, word, "env")) continue;
            if (std.mem.indexOfScalar(u8, word, '=') != null) continue;
            name = std.fs.path.basename(word);
        } else if (word[0] != '-' and word[0] != '%') plain = false;
    }
    return .{ .name = name, .plain = plain };
}

pub const Entry = struct { name: []const u8, icon: []const u8, terminal: bool };

pub const Index = struct {
    gpa: std.mem.Allocator,
    entries: []Entry = &.{},
    /// The texts of the entries.
    text: []u8 = &.{},
    icons: shell.appicons.Icons,
    keys: [2048]Key = undefined,
    n: usize = 0,

    pub fn init(gpa: std.mem.Allocator) Index {
        return .{ .gpa = gpa, .icons = .init(gpa) };
    }

    pub fn deinit(x: *Index) void {
        x.icons.deinit();
        x.gpa.free(x.entries);
        x.gpa.free(x.text);
    }

    pub fn load(x: *Index) void {
        var apps: shell.apps.Apps = .init(x.gpa);
        defer apps.deinit();
        apps.load();
        x.keep(apps.list.items) catch return;
        for (apps.list.items, 0..) |*app, i| {
            if (i >= none) break;
            const id: u16 = @intCast(i);
            const sfx = ".desktop";
            const stem = if (std.mem.endsWith(u8, app.id, sfx))
                app.id[0 .. app.id.len - sfx.len]
            else
                app.id;
            x.add(stem, id, 0);
            if (std.mem.lastIndexOfScalar(u8, stem, '.')) |dot| x.add(stem[dot + 1 ..], id, 2);
            const ex = execName(app.exec);
            if (ex.plain) x.add(ex.name, id, 1);
            x.add(app.wm_class, id, 3);
        }
        std.sort.pdq(Key, x.keys[0..x.n], {}, struct {
            fn less(_: void, p: Key, q: Key) bool {
                if (p.hash != q.hash) return p.hash < q.hash;
                if (p.rank != q.rank) return p.rank < q.rank;
                return p.app < q.app;
            }
        }.less);
    }

    /// Keep the name and the icon of each application.
    fn keep(x: *Index, list: []const shell.apps.App) !void {
        var size: usize = 0;
        for (list) |*app| size += app.name.len + app.icon.len;
        x.text = try x.gpa.alloc(u8, size);
        const entries = try x.gpa.alloc(Entry, list.len);
        var w: std.Io.Writer = .fixed(x.text);
        for (list, entries) |*app, *e| e.* = .{
            .name = put(&w, app.name),
            .icon = put(&w, app.icon),
            .terminal = app.terminal,
        };
        x.entries = entries;
    }

    fn put(w: *std.Io.Writer, text: []const u8) []const u8 {
        const at = w.end;
        w.writeAll(text) catch return "";
        return w.buffer[at..w.end];
    }

    fn add(x: *Index, text: []const u8, app: u16, rank: u8) void {
        if (text.len < 2 or x.n >= x.keys.len) return;
        for (launchers) |l| if (std.ascii.eqlIgnoreCase(l, text)) return;
        x.keys[x.n] = .{ .hash = hashOf(text), .app = app, .rank = rank };
        x.n += 1;
    }

    /// The application of a program name, or `none`.
    pub fn find(x: *const Index, name: []const u8) u16 {
        const want = hashOf(name);
        var lo: usize = 0;
        var hi: usize = x.n;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (x.keys[mid].hash < want) lo = mid + 1 else hi = mid;
        }
        return if (lo < x.n and x.keys[lo].hash == want) x.keys[lo].app else none;
    }

    pub fn nameOf(x: *const Index, app: u16) []const u8 {
        return if (app < x.entries.len) x.entries[app].name else "";
    }

    /// True for a program that runs in a terminal (it has no own window).
    pub fn inTerminal(x: *const Index, app: u16) bool {
        return app < x.entries.len and x.entries[app].terminal;
    }

    pub fn drawIcon(x: *Index, ui: *Ui, app: u16, r: Rect) void {
        if (app >= x.entries.len) return;
        const a = &x.entries[app];
        x.icons.draw(ui, a.icon, r, a.name);
    }
};

test "execName finds the program after env and its variables" {
    const eq = std.testing.expectEqualStrings;
    try eq("firefox", execName("/usr/bin/firefox --new-window %u").name);
    try std.testing.expect(execName("/usr/bin/firefox --new-window %u").plain);
    try eq("code", execName("env GDK=1 code %F").name);
    try std.testing.expect(!execName("calico-shell settings").plain);
}

test "the index keeps its own texts" {
    var x: Index = .init(std.testing.allocator);
    defer x.deinit();
    const list = [_]shell.apps.App{
        .{ .id = "a.desktop", .name = "Alpha", .icon = "alpha" },
        .{ .id = "b.desktop", .name = "Beta", .terminal = true },
    };
    try x.keep(&list);
    try std.testing.expectEqualStrings("Alpha", x.nameOf(0));
    try std.testing.expectEqualStrings("alpha", x.entries[0].icon);
    try std.testing.expectEqualStrings("Beta", x.nameOf(1));
    try std.testing.expect(x.inTerminal(1) and !x.inTerminal(0));
    try std.testing.expectEqualStrings("", x.nameOf(2));
}

test "a program name finds its desktop entry" {
    var x: Index = .init(std.testing.allocator);
    defer x.deinit();
    x.add("firefox", 4, 1);
    x.add("firefox", 2, 0);
    x.add("bash", 9, 0);
    std.sort.pdq(Key, x.keys[0..x.n], {}, struct {
        fn less(_: void, p: Key, q: Key) bool {
            return if (p.hash != q.hash) p.hash < q.hash else p.rank < q.rank;
        }
    }.less);
    try std.testing.expectEqual(@as(u16, 2), x.find("Firefox"));
    try std.testing.expectEqual(none, x.find("bash"));
}
