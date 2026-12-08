// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Installed applications: the desktop entries of $XDG_DATA_HOME and
//! $XDG_DATA_DIRS (first entry of an id wins), search scores for the
//! launcher, window class to application matching for the dock, and
//! launching (field codes removed, own session).
const std = @import("std");
const c = @import("c");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const memory = @import("../core/memory.zig");
const loop = @import("../core/loop.zig");
const i18n = @import("../core/i18n.zig");

pub const settings_id = "com.calico.Settings.desktop";
/// The built-in desktop entry of the settings app. The names come from the services catalog.
/// shell/data/com.calico.Settings.desktop has the same text.
pub const settings_desktop = desktopEntry();

fn desktopEntry() []const u8 {
    const name = "services.apps.settings_name";
    const comment = "services.apps.settings_comment";
    const keywords = "services.apps.settings_keywords";
    return "[Desktop Entry]\n" ++
        "Type=Application\n" ++
        "Name=" ++ i18n.tIn(name, .en) ++ "\n" ++
        "Name[zh]=" ++ i18n.tIn(name, .zh) ++ "\n" ++
        "Name[zh_CN]=" ++ i18n.tIn(name, .zh) ++ "\n" ++
        "Comment=" ++ i18n.tIn(comment, .en) ++ "\n" ++
        "Comment[zh]=" ++ i18n.tIn(comment, .zh) ++ "\n" ++
        "Comment[zh_CN]=" ++ i18n.tIn(comment, .zh) ++ "\n" ++
        "Exec=calico-shell settings\n" ++
        "Icon=calico-shell\n" ++
        "Terminal=false\n" ++
        "Categories=Settings;DesktopSettings;System;\n" ++
        // Search finds the app with the words of every language.
        "Keywords=Calico;Shell;" ++ i18n.tIn(
        keywords,
        .en,
    ) ++ i18n.tIn(keywords, .zh) ++ "\n" ++
        "StartupWMClass=com.calico.Settings\n" ++
        "StartupNotify=false";
}

/// The locale that selects Name[...] and Comment[...] of desktop entries.
/// The process locale is used when it has the UI language (it keeps a region such as zh_TW).
/// Else the locale of the UI language ([appearance] language) is used.
pub fn entryLocale() []const u8 {
    const env = proc.language();
    if (i18n.ofTag(env) == i18n.lang) return env;
    return switch (i18n.lang) {
        .en => "en_US",
        .zh => "zh_CN",
    };
}

pub const App = struct {
    id: []const u8,
    name: []const u8,
    comment: []const u8 = "",
    exec: []const u8 = "",
    icon: []const u8 = "",
    wm_class: []const u8 = "",
    keywords: []const u8 = "",
    categories: []const u8 = "",
    terminal: bool = false,
};

pub const Apps = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    list: std.ArrayList(App) = .empty,
    loaded: bool = false,
    /// Monotonic time of the last launch (0: no launch is pending).
    launched_ns: u64 = 0,

    pub fn init(gpa: std.mem.Allocator) Apps {
        return .{ .gpa = gpa, .arena = .init(gpa) };
    }

    pub fn deinit(a: *Apps) void {
        a.list.deinit(a.gpa);
        a.arena.deinit();
    }

    pub fn reload(a: *Apps) void {
        a.loaded = false;
        a.list.clearRetainingCapacity();
        _ = a.arena.reset(.retain_capacity);
        a.load();
    }

    pub fn load(a: *Apps) void {
        if (a.loaded) return;
        a.loaded = true;
        {
            var tmp: std.heap.ArenaAllocator = .init(a.gpa);
            defer tmp.deinit();
            const scratch = tmp.allocator();
            var dirs: std.ArrayList([]const u8) = .empty;
            const home = proc.env("HOME", "");
            if (proc.env("XDG_DATA_HOME", "").len > 0) {
                dirs.append(scratch, proc.env("XDG_DATA_HOME", "")) catch {};
            } else if (home.len > 0) dirs.append(scratch, std.fmt.allocPrint(scratch, "{s}/.local/share", .{home}) catch "") catch {};
            const data_dirs = proc.env("XDG_DATA_DIRS", "/usr/local/share:/usr/share");
            var it = std.mem.tokenizeScalar(u8, data_dirs, ':');
            while (it.next()) |d| dirs.append(scratch, d) catch {};
            const lang = entryLocale();
            var seen: std.StringHashMapUnmanaged(void) = .empty;
            var dir_buf: [512]u8 = undefined;
            for (dirs.items) |d| {
                const path = std.fmt.bufPrintSentinel(
                    &dir_buf, "{s}/applications", .{d}, 0,
                ) catch continue;
                a.scan(scratch, &seen, path, lang);
            }
            a.addBuiltin(lang);
        }
        std.mem.sort(App, a.list.items, {}, lessByName);
        memory.trimHeap();
    }

    fn addBuiltin(a: *Apps, lang: []const u8) void {
        for (a.list.items) |app| if (std.mem.eql(u8, app.id, settings_id)) return;
        if (parse(settings_id, settings_desktop, lang)) |app| {
            a.list.append(a.gpa, app) catch {};
        } else |_| {}
    }

    fn dupeOpt(arena: std.mem.Allocator, s: []const u8) ![]const u8 {
        return if (s.len == 0) "" else try arena.dupe(u8, s);
    }

    fn scan(
        a: *Apps,
        seen_alloc: std.mem.Allocator,
        seen: *std.StringHashMapUnmanaged(void),
        dir_path: [:0]const u8,
        lang: []const u8,
    ) void {
        const arena = a.arena.allocator();
        const dir = c.opendir(dir_path.ptr) orelse return;
        defer _ = c.closedir(dir);
        var tmp: std.heap.ArenaAllocator = .init(a.gpa);
        defer tmp.deinit();
        var fbuf: [std.fs.max_path_bytes]u8 = undefined;
        while (c.readdir(dir)) |entry| {
            _ = tmp.reset(.{ .retain_with_limit = 64 << 10 });
            const scratch = tmp.allocator();
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.*.d_name)), 0);
            if (!std.mem.endsWith(u8, name, ".desktop")) continue;
            if (seen.contains(name)) continue;
            if (seen_alloc.alloc(u8, name.len)) |sk| {
                var sw = std.Io.Writer.fixed(sk);
                sw.writeAll(name) catch {};
                seen.put(seen_alloc, sk, {}) catch {};
            } else |_| {}
            const full = std.fmt.bufPrintSentinel(
                &fbuf, "{s}/{s}", .{ dir_path, name }, 0,
            ) catch continue;
            const text = files.read(scratch, full, 64 << 10) orelse continue;
            if (parse(name, text, lang)) |parsed| {
                const app: App = .{
                    .id = dupeOpt(arena, parsed.id) catch continue,
                    .name = dupeOpt(arena, parsed.name) catch continue,
                    .comment = dupeOpt(arena, parsed.comment) catch continue,
                    .exec = dupeOpt(arena, parsed.exec) catch continue,
                    .icon = dupeOpt(arena, parsed.icon) catch continue,
                    .wm_class = dupeOpt(arena, parsed.wm_class) catch continue,
                    .keywords = dupeOpt(arena, parsed.keywords) catch continue,
                    .categories = dupeOpt(arena, parsed.categories) catch continue,
                    .terminal = parsed.terminal,
                };
                a.list.append(a.gpa, app) catch {};
            } else |_| {}
        }
    }

    /// The application of a window class (StartupWMClass, desktop id, name).
    pub fn forClass(a: *Apps, class: []const u8) ?*const App {
        a.load();
        if (class.len == 0) return null;
        for (a.list.items) |*app| if (app.wm_class.len > 0 and std.ascii.eqlIgnoreCase(app.wm_class, class)) return app;
        for (a.list.items) |*app| {
            const stem = app.id[0 .. app.id.len - ".desktop".len];
            if (std.ascii.eqlIgnoreCase(stem, class)) return app;
            if (std.mem.lastIndexOfScalar(u8, stem, '.')) |dot| if (std.ascii.eqlIgnoreCase(stem[dot + 1 ..], class)) return app;
        }
        for (a.list.items) |*app| if (std.ascii.eqlIgnoreCase(app.name, class)) return app;
        return null;
    }

    pub fn byId(a: *Apps, id: []const u8) ?*const App {
        a.load();
        for (a.list.items) |*app| if (std.mem.eql(u8, app.id, id)) return app;
        return null;
    }

    /// Time after a launch in which the first new window gets the focus.
    pub const launch_focus_ns: u64 = 10 * std.time.ns_per_s;

    /// True when the last launch is less than launch_focus_ns before now.
    /// The call clears the launch time, so only one window gets the focus.
    pub fn takeLaunch(a: *Apps, now: u64) bool {
        const t = a.launched_ns;
        a.launched_ns = 0;
        return t != 0 and now -| t < launch_focus_ns;
    }

    pub fn launch(a: *Apps, app: App) void {
        a.launched_ns = loop.nowNs();
        if (std.mem.eql(
            u8,
            app.id,
            settings_id,
        ) and std.mem.eql(u8, app.exec, "calico-shell settings")) {
            _ = launchSelfSettings();
            return;
        }
        var buffer: [2048]u8 = undefined;
        const command = cleanExec(&buffer, app.exec) orelse return;
        _ = proc.launchShell(command);
    }
};

fn launchSelfSettings() bool {
    const linux = std.os.linux;
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const rc = linux.readlink("/proc/self/exe", &buffer, buffer.len);
    if (linux.errno(rc) == .SUCCESS and rc > 0) {
        const exe = buffer[0..rc];
        const wrapped = "/.calico-shell-wrapped";
        if (std.mem.endsWith(u8, exe, wrapped)) {
            var alt: [std.fs.max_path_bytes]u8 = undefined;
            if (std.fmt.bufPrintSentinel(
                &alt,
                "{s}/calico-shell",
                .{exe[0 .. exe.len - wrapped.len]},
                0,
            )) |wrapper| {
                if (c.access(wrapper.ptr, c.X_OK) == 0) return proc.launch(&.{ wrapper, "settings" });
            } else |_| {}
        }
        return proc.launch(&.{ exe, "settings" });
    }
    return proc.launch(&.{ "calico-shell", "settings" });
}

fn lessByName(_: void, a: App, b: App) bool {
    return std.ascii.lessThanIgnoreCase(a.name, b.name);
}

pub fn parse(id: []const u8, text: []const u8, lang: []const u8) !App {
    var app: App = .{ .id = id, .name = "" };
    var in_entry = false;
    var name_rank: u8 = 0;
    var comment_rank: u8 = 0;
    var is_app = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            in_entry = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (!in_entry) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " ");
        const value = std.mem.trim(u8, line[eq + 1 ..], " ");
        if (std.mem.eql(u8, key, "Type")) {
            is_app = std.mem.eql(u8, value, "Application");
        } else if (std.mem.startsWith(u8, key, "Name")) {
            const rank = localeRank(key, "Name", lang);
            if (rank > name_rank) {
                name_rank = rank;
                app.name = value;
            }
        } else if (std.mem.startsWith(u8, key, "Comment")) {
            const rank = localeRank(key, "Comment", lang);
            if (rank > comment_rank) {
                comment_rank = rank;
                app.comment = value;
            }
        } else if (std.mem.eql(u8, key, "Exec")) {
            app.exec = value;
        } else if (std.mem.eql(u8, key, "Icon")) {
            app.icon = value;
        } else if (std.mem.eql(u8, key, "StartupWMClass")) {
            app.wm_class = value;
        } else if (std.mem.eql(u8, key, "Keywords")) {
            app.keywords = value;
        } else if (std.mem.eql(u8, key, "Categories")) {
            app.categories = value;
        } else if (std.mem.eql(u8, key, "Terminal")) {
            app.terminal = std.mem.eql(u8, value, "true");
        } else if (std.mem.eql(u8, key, "NoDisplay") or std.mem.eql(u8, key, "Hidden")) {
            if (std.mem.eql(u8, value, "true")) return error.Hidden;
        }
    }
    if (!is_app or app.name.len == 0 or app.exec.len == 0) return error.NotApp;
    return app;
}

/// 1: plain key; 2: Key[lang without country]; 3: Key[lang].
pub fn localeRank(key: []const u8, base: []const u8, lang: []const u8) u8 {
    if (std.mem.eql(u8, key, base)) return 1;
    if (key.len < base.len + 3 or key[base.len] != '[' or key[key.len - 1] != ']') return 0;
    const l = key[base.len + 1 .. key.len - 1];
    if (std.mem.eql(u8, l, lang)) return 3;
    const short = lang[0 .. std.mem.indexOfScalar(u8, lang, '_') orelse lang.len];
    if (std.mem.eql(u8, l, short)) return 2;
    return 0;
}

/// Remove the field codes (%f %F %u %U %i %c %k ...) of an Exec line.
pub fn cleanExec(buffer: []u8, exec: []const u8) ?[]const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < exec.len) : (i += 1) {
        if (exec[i] == '%' and i + 1 < exec.len) {
            i += 1;
            if (exec[i] == '%') {
                if (n == buffer.len) return null;
                buffer[n] = '%';
                n += 1;
            }
            continue;
        }
        if (n == buffer.len) return null;
        buffer[n] = exec[i];
        n += 1;
    }
    return std.mem.trim(u8, buffer[0..n], " ");
}

fn lowerContains(hay: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return 0;
    if (needle.len > hay.len) return null;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i..][0..needle.len], needle)) return i;
    }
    return null;
}

/// Search score (0: no match). An empty query matches every application.
pub fn score(app: App, q: []const u8) i32 {
    if (q.len == 0) return 1;
    if (lowerContains(app.name, q)) |at| {
        if (at == 0) return 100;
        if (app.name[at - 1] == ' ' or app.name[at - 1] == '-') return 70;
        return 50;
    }
    if (lowerContains(app.id, q) != null) return 30;
    if (lowerContains(app.keywords, q) != null) return 25;
    if (lowerContains(app.comment, q) != null) return 10;
    return 0;
}

test "takeLaunch is true once and only soon after a launch" {
    var a: Apps = .init(std.testing.allocator);
    defer a.deinit();
    try std.testing.expect(!a.takeLaunch(5));
    a.launched_ns = 1000;
    try std.testing.expect(a.takeLaunch(1000 + Apps.launch_focus_ns - 1));
    try std.testing.expect(!a.takeLaunch(1001));
    a.launched_ns = 1000;
    try std.testing.expect(!a.takeLaunch(1000 + Apps.launch_focus_ns));
}

test "parse a desktop entry with locale names" {
    const text =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Files
        \\Name[zh_CN]=文件
        \\Exec=luciole %U
        \\Icon=system-file-manager
        \\[Desktop Action new]
        \\Name=New
    ;
    const app = try parse("luciole.desktop", text, "zh_CN");
    try std.testing.expectEqualStrings("文件", app.name);
    try std.testing.expectEqualStrings("luciole %U", app.exec);
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("luciole", cleanExec(&buffer, app.exec).?);
    try std.testing.expect(score(app, "fi") == 0);
    try std.testing.expect(score(app, "luc") > 0);
}

test "built-in Calico Settings desktop entry parses and matches search" {
    const en = try parse(settings_id, settings_desktop, "en_US");
    try std.testing.expectEqualStrings("Calico Settings", en.name);
    try std.testing.expectEqualStrings("com.calico.Settings", en.wm_class);
    try std.testing.expectEqualStrings("calico-shell settings", en.exec);
    try std.testing.expect(score(en, "settings") > 0);
    try std.testing.expect(score(en, "calico") > 0);
    try std.testing.expect(score(en, "设置") > 0);
    const zh = try parse(settings_id, settings_desktop, "zh_CN");
    try std.testing.expectEqualStrings("Calico 设置", zh.name);
    try std.testing.expect(score(zh, "settings") > 0);
    try std.testing.expect(score(zh, "设置") > 0);
}
