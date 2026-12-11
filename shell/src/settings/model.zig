// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The state of the settings program (design 2.9) without drawing: the
//! pages, the text and values of shell.toml, and the edits. Every edit
//! changes the file text in place (core/config.zig setValue: comments and
//! unknown keys stay) and writes it at once through a temporary file and
//! rename; the shell applies it through inotify.
const std = @import("std");
const c = @import("c");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const gtk_themes = @import("../services/gtk_themes.zig");
const cursor_theme = @import("../services/cursor_theme.zig");

const gtk_alt_helper = gtk_themes.theme_name ++ "-alt";

pub const Page = enum(u8) {
    appearance,
    bar,
    dock,
    launcher,
    desktop,
    displays,
    center,
    compositor,
    workspaces,
    window_rules,
    shortcuts,
    ime,
    sound,
    network,
    notifications,
    lock,
    resources,
    plugins,
    advanced,
    about,
};

/// The title of page p in the current language.
/// The catalog key is "settings.page.<tag>". A page without a text does not compile.
/// The name of the plugin of the active compositor driver (settings/caps_gate.zig).
pub var compositor_name: config.FixedText(64) = .{};

pub fn title(p: Page) []const u8 {
    return switch (p) {
        .compositor => if (compositor_name.len > 0)
            compositor_name.slice()
        else
            i18n.t("settings.page.hyprland"),
        inline else => |tag| i18n.t("settings.page." ++ @tagName(tag)),
    };
}

pub fn parsePageArg(name: []const u8) ?Page {
    if (std.meta.stringToEnum(Page, name)) |p| return p;
    const eql = std.ascii.eqlIgnoreCase;
    if (eql(name, "hyprland")) return .compositor;
    if (eql(name, "display") or eql(name, "monitor") or eql(name, "monitors")) return .displays;
    if (eql(name, "power")) return .lock;
    if (eql(name, "workspace")) return .workspaces;
    if (eql(name, "rules") or eql(name, "window-rules")) return .window_rules;
    if (eql(name, "plugin")) return .plugins;
    if (eql(name, "audio")) return .sound;
    if (eql(name, "wifi")) return .network;
    if (eql(name, "theme")) return .appearance;
    if (eql(name, "fcitx") or eql(name, "fcitx5") or eql(name, "input")) return .ime;
    if (eql(name, "adv") or eql(name, "log") or eql(name, "debug")) return .advanced;
    return null;
}

/// Choices of the segmented controls (values as written to the file).
pub const timeout_choices = [_]u32{ 3000, 5000, 8000, 15000 };
pub var timeout_labels = textsIn(&timeout_keys, .en);
pub const lock_choices = [_]f64{ 0, 5, 10, 15, 30 };
pub var lock_labels = textsIn(&lock_keys, .en);
pub const off_choices = [_]f64{ 0, 1, 5, 10, 30 };
pub var off_labels = textsIn(&off_keys, .en);
pub const font_scale_choices = [_]f64{ 0.90, 1.00, 1.10, 1.20, 1.30 };
pub const font_scale_labels = [_][]const u8{ "90%", "100%", "110%", "120%", "130%" };
pub const ime_scale_choices = [_]f64{ 0.85, 1.00, 1.15, 1.30, 1.50 };
pub const ime_scale_labels = [_][]const u8{ "85%", "100%", "115%", "130%", "150%" };
pub const mon_scale_choices = [_]?f64{ null, 1.0, 1.25, 1.5, 1.75, 2.0 };
pub var mon_scale_labels = [_][]const u8{
    i18n.tIn("settings.model.keep", .en),
    "100%",
    "125%",
    "150%",
    "175%",
    "200%",
};
pub const scroll_col_choices = [_]f64{ 0.40, 0.55, 0.70, 0.85, 1.0 };
pub const scroll_col_labels = [_][]const u8{ "40%", "55%", "70%", "85%", "100%" };
pub const repeat_rates = [_]u16{ 25, 35, 50 };
pub const repeat_delays = [_]u16{ 600, 350, 250 };
pub var repeat_labels = textsIn(&repeat_keys, .en);

// The labels above are variables. syncLabels() writes them in the current
// language. The pages read them through the same names as before.
const timeout_keys = [_][]const u8{
    "settings.model.sec_3",
    "settings.model.sec_5",
    "settings.model.sec_8",
    "settings.model.sec_15",
};
const lock_keys = [_][]const u8{
    "settings.common.never",
    "settings.model.min_5",
    "settings.model.min_10",
    "settings.model.min_15",
    "settings.model.min_30",
};
const off_keys = [_][]const u8{
    "settings.common.never",
    "settings.model.min_1",
    "settings.model.min_5",
    "settings.model.min_10",
    "settings.model.min_30",
};
const repeat_keys = [_][]const u8{
    "settings.model.repeat_normal",
    "settings.model.repeat_fast",
    "settings.model.repeat_max",
};

/// The texts of the catalog keys in language l.
pub fn textsIn(comptime keys: []const []const u8, l: i18n.Lang) [keys.len][]const u8 {
    var out: [keys.len][]const u8 = undefined;
    inline for (keys, 0..) |k, i| out[i] = i18n.tIn(k, l);
    return out;
}

/// The texts of the catalog keys in the current language.
pub fn texts(comptime keys: []const []const u8) [keys.len][]const u8 {
    return textsIn(keys, i18n.lang);
}

var labels_gen: ?u32 = null;

/// Writes the label variables again after a language change.
/// Returns true when it wrote them. Call it before each frame is drawn.
pub fn syncLabels() bool {
    if (labels_gen == i18n.generation) return false;
    labels_gen = i18n.generation;
    timeout_labels = texts(&timeout_keys);
    lock_labels = texts(&lock_keys);
    off_labels = texts(&off_keys);
    mon_scale_labels[0] = i18n.t("settings.model.keep");
    repeat_labels = texts(&repeat_keys);
    return true;
}

pub const Model = struct {
    gpa: std.mem.Allocator,
    /// The file path ("" in tests: nothing is written).
    path: [:0]const u8 = "",
    text: []u8 = &.{},
    cfg: config.Config = .{},
    /// The parse error of the file text (the shell keeps its last valid values).
    err: ?config.Error = null,
    write_failed: bool = false,
    page: Page = .appearance,
    /// Changes since start (tests and the trace line).
    writes: u32 = 0,

    pub fn deinit(m: *Model) void {
        m.gpa.free(m.text);
        if (m.path.len > 0) m.gpa.free(m.path);
    }

    /// Read the file again (start, and changes by other programs).
    pub fn load(m: *Model) void {
        if (m.path.len == 0) return;
        var tmp: std.heap.ArenaAllocator = .init(m.gpa);
        defer tmp.deinit();
        const text = files.read(tmp.allocator(), m.path, 1 << 20) orelse "";
        if (std.mem.eql(u8, text, m.text) and m.text.len > 0) return;
        m.setText(text);
    }

    fn setText(m: *Model, text: []const u8) void {
        const copy = m.gpa.dupe(u8, text) catch return;
        m.gpa.free(m.text);
        m.text = copy;
        var err: config.Error = .{};
        if (config.parse(m.text, &err)) |cfg| {
            m.cfg = cfg;
            m.err = null;
            // The settings program shows its text in the language of the file.
            _ = i18n.apply(cfg.appearance.language);
        } else |_| m.err = err;
    }

    /// Set one key (literal: TOML text; null removes the key) and save.
    pub fn set(m: *Model, section: []const u8, key: []const u8, literal: ?[]const u8) void {
        var tmp: std.heap.ArenaAllocator = .init(m.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        var base: []const u8 = m.text;
        if (base.len == 0)
            // i18n: data (the header comment of a new shell.toml)
            base = ("# Calico 外壳的设置。设置程序（calico-shell settings）也写这个文件。\nversion = 1\n");
        const next = config.setValue(a, base, section, key, literal) catch return;
        const keep = m.cfg;
        m.setText(next);
        // The other values of a broken file stay as shown.
        if (m.err != null) m.cfg = keep;
        m.writes += 1;
        if (m.path.len == 0) return;
        if (std.fs.path.dirname(m.path)) |dir| _ = files.makePath(dir);
        m.write_failed = !files.writeAtomic(m.path, m.text);
    }

    pub fn setBool(m: *Model, section: []const u8, key: []const u8, value: bool) void {
        m.set(section, key, if (value) "true" else "false");
    }

    pub fn setInt(m: *Model, section: []const u8, key: []const u8, value: u64) void {
        var buffer: [24]u8 = undefined;
        m.set(section, key, std.fmt.bufPrint(&buffer, "{d}", .{value}) catch return);
    }

    pub fn setNumber(m: *Model, section: []const u8, key: []const u8, value: f64) void {
        var buffer: [32]u8 = undefined;
        m.set(section, key, std.fmt.bufPrint(&buffer, "{d}", .{value}) catch return);
    }

    pub fn setChoice(m: *Model, section: []const u8, key: []const u8, tag: []const u8) void {
        var buffer: [48]u8 = undefined;
        m.set(section, key, std.fmt.bufPrint(&buffer, "\"{s}\"", .{tag}) catch return);
    }

    pub fn setString(m: *Model, section: []const u8, key: []const u8, value: []const u8) void {
        var tmp: std.heap.ArenaAllocator = .init(m.gpa);
        defer tmp.deinit();
        const lit = config.quote(tmp.allocator(), value) catch return;
        m.set(section, key, lit);
    }

    pub fn setPins(m: *Model, pins: config.Pins) void {
        var tmp: std.heap.ArenaAllocator = .init(m.gpa);
        defer tmp.deinit();
        const lit = config.stringArray(tmp.allocator(), &pins) catch return;
        m.set("dock", "pins", lit);
    }

    /// Edit Mode also writes the counts of the layout. With an old custom_layout key and
    /// no layout the bar has no applets, so these keys leave with the layout.
    pub fn clearBarLayout(m: *Model) void {
        for ([_][]const u8{ "layout", "custom_layout", "island_count", "slot_count" }) |k| {
            m.set("bar", k, null);
        }
    }

    pub fn setBarLayout(m: *Model, b: *const config.Config.Bar) void {
        if (!b.custom_layout) return m.clearBarLayout();
        // A layout that starts beside the Dock needs the key to stay there.
        if (b.beside_dock) |on| {
            if (m.cfg.bar.beside_dock == null) m.setBool("bar", "beside_dock", on);
        }
        var buf: [1024]u8 = undefined;
        const dsl = config.Config.Bar.formatLayout(b, &buf);
        m.setString("bar", "layout", dsl);
    }

    pub fn addPin(m: *Model, id: []const u8) void {
        var pins = m.cfg.pins();
        if (!pins.add(id)) return;
        m.setPins(pins);
    }

    pub fn removePin(m: *Model, index: usize) void {
        var pins = m.cfg.pins();
        pins.remove(index);
        m.setPins(pins);
    }

    pub fn setWorkspaceMode(m: *Model, ws_idx: usize, mode: ?config.LayoutMode) void {
        if (ws_idx >= 9) return;
        var modes = m.cfg.tiling.ws_modes;
        modes[ws_idx] = mode;
        var raw: [256]u8 = undefined;
        const val = config.formatWsModes(&raw, modes);
        if (val.len == 0) {
            m.set("tiling", "workspace_modes", null);
        } else {
            m.setString("tiling", "workspace_modes", val);
        }
    }

    pub fn resetPins(m: *Model) void {
        m.set("dock", "pins", null);
    }

    pub fn setMonitors(m: *Model, list: *const config.MonitorList) void {
        if (list.n == 0) {
            m.set("hyprland", "monitors", null);
            return;
        }
        var tmp: std.heap.ArenaAllocator = .init(m.gpa);
        defer tmp.deinit();
        const lit = config.monitorArrayLiteral(tmp.allocator(), list) catch return;
        m.set("hyprland", "monitors", lit);
    }

    pub fn setCapsuleOrder(m: *Model, order: [4]config.CapsuleItem) void {
        var buf: [64]u8 = undefined;
        m.setString("bar", "capsule_order", config.formatCapsuleOrder(&buf, order));
    }

    /// Saves the zone of one applet. The off zone hides the applet from the bar.
    pub fn setAppletZone(m: *Model, ap: config.BarApplet, zone: config.BarZone) void {
        var key: [32]u8 = undefined;
        const k = std.fmt.bufPrint(&key, "item_{s}", .{@tagName(ap)}) catch return;
        m.setChoice("bar", k, @tagName(zone));
    }

    /// Saves one applet move: the zone of the applet and the applet order.
    pub fn setAppletMove(m: *Model, mv: AppletMove) void {
        const zone = m.cfg.bar.zoneOf(mv.applet, m.cfg.barBeside());
        if (zone != mv.zone) m.setAppletZone(mv.applet, mv.zone);
        var buf: [256]u8 = undefined;
        m.setString("bar", "item_order", config.formatOrder(config.BarApplet, &buf, &mv.order));
    }

    pub fn setHexColor(m: *Model, section: []const u8, key: []const u8, hex: u24) void {
        var buf: [7]u8 = undefined;
        m.setString(section, key, config.formatHexColor(&buf, hex));
    }
};

pub fn FixedList(comptime cap: usize, comptime Elem: type) type {
    return struct {
        items: [cap]Elem = @splat(.{}),
        n: usize = 0,
        pub fn slice(l: *const @This()) []const Elem {
            return l.items[0..l.n];
        }
        pub fn contains(l: *const @This(), s: []const u8) bool {
            for (l.items[0..l.n]) |*it| if (it.eqlStr(s)) return true;
            return false;
        }
        pub fn add(l: *@This(), s: []const u8) void {
            if (l.n >= l.items.len or s.len == 0 or l.contains(s)) return;
            l.items[l.n].set(s);
            l.n += 1;
        }
    };
}

pub const IconThemeList = FixedList(24, config.SmallText);
pub const PathChoiceList = FixedList(12, config.FixedPath);

/// Returns true when an index.theme file declares non-empty Directories= (excluding cursor-only themes).
pub fn hasIconThemeDirectories(text: []const u8) bool {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.startsWith(u8, line, "Directories=")) {
            const val = std.mem.trim(u8, line["Directories=".len..], " \t");
            if (val.len > 0) return true;
        }
    }
    return false;
}

/// Scan locally installed XDG icon themes under $HOME/.local/share/icons and $XDG_DATA_DIRS/icons.
pub fn scanIconThemes(gpa: std.mem.Allocator) IconThemeList {
    var list: IconThemeList = .{};
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    const a = tmp.allocator();

    const home = proc.env("HOME", "");
    if (home.len > 0) {
        if (files.joinZ(a, &.{ home, ".local/share/icons" })) |dir| scanIconDir(a, dir, &list);
    }
    const xdg_dirs = proc.env(
        "XDG_DATA_DIRS",
        "/run/current-system/sw/share:/usr/local/share:/usr/share",
    );
    var it = std.mem.splitScalar(u8, xdg_dirs, ':');
    while (it.next()) |base| {
        const trimmed = std.mem.trim(u8, base, " \t");
        if (trimmed.len == 0) continue;
        if (files.joinZ(a, &.{ trimmed, "icons" })) |dir| scanIconDir(a, dir, &list);
    }
    sortThemeList(&list);
    return list;
}

/// Simple insertion sort so theme chips stay in deterministic alphabetical order.
fn sortThemeList(list: *IconThemeList) void {
    var i: usize = 1;
    while (i < list.n) : (i += 1) {
        const key = list.items[i];
        var j = i;
        while (j > 0 and std.ascii.lessThanIgnoreCase(key.slice(), list.items[j - 1].slice())) : (j -= 1) {
            list.items[j] = list.items[j - 1];
        }
        list.items[j] = key;
    }
}

/// Scan installed GTK themes under $HOME/.themes, $HOME/.local/share/themes and
/// $XDG_DATA_DIRS/themes. A GTK theme has gtk-3.0/gtk.css or gtk-4.0/gtk.css.
/// GTK has "Adwaita" built in, so the list always has it.
/// The cursor size choices ([appearance] cursor_size). 0: no change.
pub const cursor_sizes = [_]u8{ 0, 24, 32, 48 };

/// Scan the installed XCursor themes (see services/cursor_theme.zig).
pub fn scanCursorThemes(gpa: std.mem.Allocator) IconThemeList {
    var list: IconThemeList = .{};
    cursor_theme.scan(gpa, &list);
    sortThemeList(&list);
    return list;
}

pub fn scanGtkThemes(gpa: std.mem.Allocator) IconThemeList {
    var list: IconThemeList = .{};
    list.add("Adwaita");
    var tmp = std.heap.ArenaAllocator.init(gpa);
    defer tmp.deinit();
    const a = tmp.allocator();
    const home = proc.env("HOME", "");
    if (home.len > 0) {
        if (files.joinZ(a, &.{ home, ".themes" })) |dir| scanGtkDir(a, dir, &list);
        if (files.joinZ(a, &.{ home, ".local/share/themes" })) |dir| scanGtkDir(a, dir, &list);
    }
    const xdg_dirs = proc.env(
        "XDG_DATA_DIRS",
        "/run/current-system/sw/share:/usr/local/share:/usr/share",
    );
    var it = std.mem.splitScalar(u8, xdg_dirs, ':');
    while (it.next()) |base| {
        const trimmed = std.mem.trim(u8, base, " \t");
        if (trimmed.len == 0) continue;
        if (files.joinZ(a, &.{ trimmed, "themes" })) |dir| scanGtkDir(a, dir, &list);
    }
    sortThemeList(&list);
    return list;
}

fn scanGtkDir(a: std.mem.Allocator, dir_path: [:0]const u8, list: *IconThemeList) void {
    const dir = c.opendir(dir_path.ptr) orelse return;
    defer _ = c.closedir(dir);
    while (c.readdir(dir)) |ent| {
        if (list.n >= list.items.len) break;
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
        if (name.len == 0 or name[0] == '.' or name.len > 64) continue;
        // The -alt theme is only a reload helper of the Materia theme (services/gtk_themes.zig).
        if (std.mem.eql(u8, name, gtk_alt_helper)) continue;
        if (list.contains(name)) continue;
        const g3 = files.joinZ(a, &.{ dir_path, name, "gtk-3.0", "gtk.css" }) orelse continue;
        const g4 = files.joinZ(a, &.{ dir_path, name, "gtk-4.0", "gtk.css" }) orelse continue;
        if (files.exists(g3) or files.exists(g4)) list.add(name);
    }
}

fn scanIconDir(a: std.mem.Allocator, dir_path: [:0]const u8, list: *IconThemeList) void {
    const dir = c.opendir(dir_path.ptr) orelse return;
    defer _ = c.closedir(dir);
    while (c.readdir(dir)) |ent| {
        if (list.n >= list.items.len) break;
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
        if (name.len == 0 or name[0] == '.') continue;
        if (std.mem.eql(u8, name, "hicolor") or std.mem.eql(u8, name, "locolor") or std.mem.eql(u8, name, "default")) continue;
        if (list.contains(name)) continue;
        const idx_path = files.joinZ(a, &.{ dir_path, name, "index.theme" }) orelse continue;
        const body = files.read(a, idx_path, 16 << 10) orelse continue;
        if (hasIconThemeDirectories(body)) list.add(name);
    }
}

pub fn fileBaseName(path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| {
        if (slash + 1 < path.len) return path[slash + 1 ..];
    }
    return path;
}

fn hasAnyExt(name: []const u8, exts: []const []const u8) bool {
    for (exts) |ext| {
        if (name.len > ext.len and std.ascii.endsWithIgnoreCase(name, ext)) return true;
    }
    return false;
}

fn scanFilesInDir(
    a: std.mem.Allocator,
    dir_path: [:0]const u8,
    exts: []const []const u8,
    list: *PathChoiceList,
) void {
    const dir = c.opendir(dir_path.ptr) orelse return;
    defer _ = c.closedir(dir);
    while (c.readdir(dir)) |ent| {
        if (list.n >= list.items.len) break;
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
        if (name.len == 0 or name[0] == '.' or !hasAnyExt(name, exts)) continue;
        if (files.joinZ(a, &.{ dir_path, name })) |full| list.add(full);
    }
}

fn scanHomeDirs(
    gpa: std.mem.Allocator,
    subs: []const []const u8,
    exts: []const []const u8,
    extra: ?[]const u8,
) PathChoiceList {
    var list: PathChoiceList = .{};
    const home = proc.env("HOME", "");
    if (home.len == 0) return list;
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    const a = tmp.allocator();
    if (extra) |ef| if (files.joinZ(a, &.{ home, ef })) |fp| if (files.exists(fp)) list.add(fp);
    for (subs) |sub| if (files.joinZ(a, &.{ home, sub })) |d| scanFilesInDir(a, d, exts, &list);
    return list;
}

pub fn scanVideoFiles(gpa: std.mem.Allocator) PathChoiceList {
    return scanHomeDirs(
        gpa,
        &.{ "Pictures/Wallpapers", "Videos" },
        &.{ ".mp4", ".webm", ".mkv", ".mov" },
        null,
    );
}

pub fn scanAvatarFiles(gpa: std.mem.Allocator) PathChoiceList {
    return scanHomeDirs(
        gpa,
        &.{ "Pictures/Avatars", "Pictures" },
        &.{ ".png", ".jpg", ".jpeg", ".webp" },
        ".face",
    );
}

/// The index of value in choices, or null.
pub fn indexOf(comptime T: type, choices: []const T, value: T) ?usize {
    for (choices, 0..) |v, i| if (v == value) return i;
    return null;
}

/// The zones of the applet list in the settings, from top to bottom.
pub const list_zones = [_]config.BarZone{ .left, .center, .right, .off };
/// One row of the applet list: a zone header or an applet.
pub const AppletRow = union(enum) { zone: config.BarZone, applet: config.BarApplet };
pub const applet_row_count = list_zones.len + @typeInfo(config.AppletOrder).array.len;
pub const AppletList = [applet_row_count]AppletRow;
pub const AppletMove = struct {
    applet: config.BarApplet,
    zone: config.BarZone,
    order: config.AppletOrder,
};

/// Makes the applet list: each zone header, then the applets of that zone in draw order.
/// `beside`: the islands are beside the Dock (other default zones and order).
pub fn appletList(b: *const config.Config.Bar, beside: bool) AppletList {
    var out: AppletList = undefined;
    var n: usize = 0;
    for (list_zones) |z| {
        out[n] = .{ .zone = z };
        n += 1;
        for (b.order(beside)) |ap| if (b.zoneOf(ap, beside) == z) {
            out[n] = .{ .applet = ap };
            n += 1;
        };
    }
    return out;
}

/// Moves items[from] to index to. The items between move one step.
pub fn moveItem(comptime T: type, items: []T, from: usize, to: usize) void {
    if (from >= items.len or to >= items.len) return;
    const item = items[from];
    var i = from;
    while (i < to) : (i += 1) items[i] = items[i + 1];
    while (i > to) : (i -= 1) items[i] = items[i - 1];
    items[to] = item;
}

/// Moves the applet in row from to row to. The zone header above the
/// new row gives the new zone. Row 0 (the first header) always stays first.
/// Returns null when row from is a header or when the row does not change.
pub fn moveAppletRow(list: AppletList, from: usize, to: usize) ?AppletMove {
    if (from >= list.len or list[from] != .applet) return null;
    const dest = std.math.clamp(to, 1, list.len - 1);
    if (dest == from) return null;
    var rows = list;
    moveItem(AppletRow, &rows, from, dest);
    var mv: AppletMove = .{ .applet = list[from].applet, .zone = .off, .order = undefined };
    var zone: config.BarZone = .off;
    var n: usize = 0;
    for (rows) |row| switch (row) {
        .zone => |z| zone = z,
        .applet => |ap| {
            mv.order[n] = ap;
            n += 1;
            if (ap == mv.applet) mv.zone = zone;
        },
    };
    return mv;
}

test "applet list: move inside a zone, across zones and to the off zone" {
    const eq = std.testing.expectEqual;
    const list = appletList(&.{}, false);
    try eq(AppletRow{ .zone = .left }, list[0]);
    try eq(AppletRow{ .applet = .launcher }, list[1]);
    try eq(AppletRow{ .zone = .center }, list[4]);
    try eq(AppletRow{ .applet = .clock }, list[5]);
    // The weather and the battery are off in the usual bar.
    try eq(AppletRow{ .zone = .off }, list[list.len - 3]);
    // Inside a zone: workspaces moves above launcher.
    const swap = moveAppletRow(list, 2, 1).?;
    try eq(config.BarZone.left, swap.zone);
    try eq(config.BarApplet.workspaces, swap.order[0]);
    try eq(config.BarApplet.launcher, swap.order[1]);
    // A drop on row 0 stops below the first header.
    try eq(swap, moveAppletRow(list, 2, 0).?);
    // One step up from the first center applet ends the left zone.
    const up = moveAppletRow(list, 5, 4).?;
    try eq(config.BarApplet.clock, up.applet);
    try eq(config.BarZone.left, up.zone);
    // A drop on the center header from above starts the center zone.
    const down = moveAppletRow(list, 1, 4).?;
    try eq(config.BarZone.center, down.zone);
    try eq(config.BarApplet.launcher, down.order[2]);
    // A drop on the last row is the end of the off zone.
    const off = moveAppletRow(list, 1, list.len - 1).?;
    try eq(config.BarZone.off, off.zone);
    try eq(config.BarApplet.launcher, off.order[off.order.len - 1]);
    // Headers do not move, and a drop on the same row changes nothing.
    try std.testing.expect(moveAppletRow(list, 4, 1) == null);
    try std.testing.expect(moveAppletRow(list, 3, 3) == null);
    var ints = [_]u8{ 0, 1, 2, 3 };
    moveItem(u8, &ints, 3, 1);
    try std.testing.expectEqualSlices(u8, &.{ 0, 3, 1, 2 }, &ints);
}

test "applet moves write the zone and the order" {
    var m: Model = .{ .gpa = std.testing.allocator };
    defer m.deinit();
    m.setAppletMove(moveAppletRow(appletList(&m.cfg.bar, false), 5, 4).?);
    try std.testing.expectEqual(config.BarZone.left, m.cfg.bar.item_clock);
    try std.testing.expect(std.mem.indexOf(u8, m.text, "item_clock = \"left\"") != null);
    m.setAppletMove(moveAppletRow(appletList(&m.cfg.bar, false), 2, 1).?);
    try std.testing.expectEqual(config.BarApplet.workspaces, m.cfg.bar.item_order[0]);
    try std.testing.expect(std.mem.indexOf(u8, m.text, "item_order = \"workspaces,") != null);
}

test "the off zone hides an applet and keeps its place in the order" {
    const eq = std.testing.expectEqual;
    var m: Model = .{ .gpa = std.testing.allocator };
    defer m.deinit();
    m.setAppletZone(.clock, .off);
    try eq(config.BarZone.off, m.cfg.bar.zoneOf(.clock, false));
    try std.testing.expect(std.mem.indexOf(u8, m.text, "item_clock = \"off\"") != null);
    const list = appletList(&m.cfg.bar, false);
    try eq(AppletRow{ .zone = .off }, list[list.len - 4]);
    try eq(AppletRow{ .applet = .clock }, list[list.len - 3]);
    try eq(config.default_applet_order, m.cfg.bar.item_order);
    m.setAppletZone(.clock, .center);
    try eq(AppletRow{ .applet = .clock }, appletList(&m.cfg.bar, false)[5]);
}

test "a layout that starts beside the Dock writes the beside_dock key" {
    var m: Model = .{ .gpa = std.testing.allocator };
    defer m.deinit();
    m.setBool("bar", "islands", true);
    try std.testing.expect(m.cfg.barBeside());
    var b = m.cfg.bar;
    b.ensureCustom(m.cfg.barBeside());
    m.setBarLayout(&b);
    try std.testing.expect(m.err == null and m.cfg.bar.custom_layout and m.cfg.barBeside());
    const key =
        "layout = \"L:weather,media | R:tray,ime,network,volume,battery,notifications,clock\"";
    try std.testing.expect(std.mem.indexOf(u8, m.text, key) != null);
    m.setBool("bar", "custom_layout", true);
    b.resetLayout();
    m.setBarLayout(&b);
    try std.testing.expect(!m.cfg.bar.custom_layout and m.cfg.barBeside());
}

test "edits change the text and the values" {
    var m: Model = .{ .gpa = std.testing.allocator };
    defer m.deinit();
    m.setBool("dock", "enabled", false);
    try std.testing.expect(!m.cfg.dock.enabled);
    try std.testing.expect(std.mem.indexOf(u8, m.text, "version = 1") != null);
    m.setChoice("dock", "autohide", "never");
    try std.testing.expectEqual(config.Autohide.never, m.cfg.dock.autohide);
    m.setInt("dock", "icon_size", 64);
    try std.testing.expectEqual(@as(u16, 64), m.cfg.dock.icon_size);
    m.setNumber("lock", "lock_after_min", 15);
    try std.testing.expectEqual(@as(u64, 900_000), config.minutesMs(m.cfg.lock.lock_after_min));
    m.addPin("x.desktop");
    try std.testing.expectEqual(config.default_pins.len + 1, m.cfg.pins().n);
    m.removePin(0);
    try std.testing.expectEqual(config.default_pins.len, m.cfg.pins().n);
    try std.testing.expectEqualStrings("x.desktop", m.cfg.pins().get(config.default_pins.len - 1));
    m.resetPins();
    try std.testing.expect(m.cfg.dock.pins == null);
    try std.testing.expect(m.err == null);
    try std.testing.expectEqual(@as(u32, 7), m.writes);
}

test "a broken file keeps its error and the shown values" {
    var m: Model = .{ .gpa = std.testing.allocator };
    defer m.deinit();
    m.setText("[dock]\nenabled = maybe\n");
    try std.testing.expectEqual(@as(u32, 2), m.err.?.line);
    m.setBool("bar", "clock_seconds", true);
    try std.testing.expect(m.err != null);
    m.setBool("dock", "enabled", true);
    try std.testing.expect(m.err == null);
    try std.testing.expect(m.cfg.bar.clock_seconds);
}

test "choices" {
    try std.testing.expectEqual(@as(?usize, 1), indexOf(u32, &timeout_choices, 5000));
    try std.testing.expectEqual(@as(?usize, null), indexOf(u32, &timeout_choices, 4000));
    try std.testing.expectEqual(@as(?Page, .displays), parsePageArg("displays"));
    try std.testing.expectEqual(@as(?Page, .displays), parsePageArg("display"));
    try std.testing.expectEqual(@as(?Page, .displays), parsePageArg("monitor"));
    try std.testing.expectEqual(@as(?Page, .lock), parsePageArg("power"));
}

test "icon theme filtering and model v2 setters" {
    try std.testing.expect(hasIconThemeDirectories("[Icon Theme]\nName=COSMIC\nDirectories=16x16/apps,32x32/apps\n"));
    try std.testing.expect(!hasIconThemeDirectories("[Icon Theme]\nName=Bibata-Modern-Ice\nInherits=hicolor\n"));

    var m: Model = .{ .gpa = std.testing.allocator };
    defer m.deinit();
    m.setCapsuleOrder(.{ .window, .music, .clock, .weather });
    try std.testing.expectEqual(config.CapsuleItem.window, m.cfg.bar.capsule_order[0]);
    try std.testing.expectEqual(config.CapsuleItem.weather, m.cfg.bar.capsule_order[3]);
    m.setHexColor("appearance", "custom_accent", 0x38BDF8);
    try std.testing.expectEqual(@as(u24, 0x38BDF8), m.cfg.appearance.custom_accent);

    var ml: config.MonitorList = .{};
    var r: config.MonitorRule = .{};
    r.output.set("DP-2");
    r.mode.set("3840x2160@159.97");
    r.scale = 1.5;
    r.bitdepth = 10;
    r.cm = .hdr;
    r.vrr = 1;
    _ = ml.upsert(r);
    m.setMonitors(&ml);
    try std.testing.expectEqual(@as(usize, 1), m.cfg.hyprland.monitors.n);
    try std.testing.expectEqual(config.ColorMgmt.hdr, m.cfg.hyprland.monitors.items[0].cm);
}

test "display state mode parsing, aux filtering, snapping and normalization" {
    const pages_display = @import("pages_display.zig");
    const hypr_mod = @import("../compositor/api.zig");

    const parsed = pages_display.parseMode("3840x2160@159.97Hz").?;
    try std.testing.expectEqual(@as(u32, 3840), parsed.w);
    try std.testing.expectEqual(@as(u32, 2160), parsed.h);
    try std.testing.expectApproxEqAbs(@as(f64, 159.97), parsed.hz, 0.01);

    const modes1 = [_][]const u8{ "3840x2160@159.97Hz", "3840x2160@120.00Hz", "2560x1440@144.00Hz" };
    const mons = [_]hypr_mod.Monitor{
        .{
            .name = "DP-2",
            .description = "LG Electronics LG ULTRAGEAR+",
            .make = "LG Electronics",
            .model = "LG ULTRAGEAR+",
            .focused = true,
            .x = 0,
            .y = 0,
            .width = 3840,
            .height = 2160,
            .refreshRate = 159.97,
            .scale = 1.5,
            .vrr = true,
            .currentFormat = "XRGB2101010",
            .colorManagementPreset = "edid",
            .availableModes = &modes1,
            .hardwareDetails = .{ .hdr = true, .bt2020 = true, .vrrCapable = true, .maxLuminance = 450 },
        },
        .{
            .name = "HDMI-A-1",
            .description = "UHD HDMI-SEPARATE 0x00000001",
            .x = 20000,
            .y = 20000,
            .width = 640,
            .height = 480,
            .refreshRate = 60.0,
            .scale = 1.0,
        },
        .{
            .name = "DP-3",
            .description = "Dell U2723QE",
            .x = 2560,
            .y = 0,
            .width = 2560,
            .height = 1440,
            .refreshRate = 60.0,
            .scale = 1.0,
        },
    };
    var ds: pages_display.DisplayState = .{};
    const empty_saved: config.MonitorList = .{};
    ds.loadFromMonitors(&mons, &empty_saved, false);
    try std.testing.expectEqual(@as(usize, 2), ds.count);
    try std.testing.expectEqual(@as(usize, 1), ds.aux_n);
    try std.testing.expectEqualStrings("HDMI-SEPARATE", ds.aux[0].displayName());
    try std.testing.expectEqual(@as(u8, 10), ds.entries[0].bitdepth);
    try std.testing.expectEqual(config.ColorMgmt.edid, ds.entries[0].cm);

    // Magnetic edge snap: DP-3 near right edge of DP-2 (2560) snaps to 2560, 0.
    const snapped = ds.snapPosition(1, 2530, 15, 80);
    try std.testing.expectEqual(@as(i32, 2560), snapped[0]);
    try std.testing.expectEqual(@as(i32, 0), snapped[1]);

    // Normalize negative positions back to (0, 0).
    ds.entries[1].x = -1200;
    ds.entries[1].y = -200;
    ds.normalizePositions();
    try std.testing.expectEqual(@as(i32, 0), ds.entries[1].x);
    try std.testing.expectEqual(@as(i32, 0), ds.entries[1].y);
    try std.testing.expectEqual(@as(i32, 1200), ds.entries[0].x);
    try std.testing.expectEqual(@as(i32, 200), ds.entries[0].y);

    // Exported MonitorList never includes HDMI-SEPARATE.
    const exported = ds.toMonitorList();
    try std.testing.expectEqual(@as(usize, 2), exported.n);
    try std.testing.expectEqualStrings("DP-2", exported.items[0].output.slice());
    try std.testing.expectEqualStrings("DP-3", exported.items[1].output.slice());
}

test "bar shape keys: the settings writer and the config parser agree" {
    var m: Model = .{ .gpa = std.testing.allocator };
    defer m.deinit();
    // The islands switch.
    m.setBool("bar", "islands", true);
    try std.testing.expect(m.err == null and m.cfg.barIslands() and m.cfg.barFloats());
    // Every style tile writes a value that the parser reads back.
    for (std.enums.values(config.BarStyle)) |s| {
        m.setChoice("bar", "style", @tagName(s));
        try std.testing.expect(m.err == null);
        try std.testing.expectEqual(@as(?config.BarStyle, s), m.cfg.bar.style);
        try std.testing.expectEqual(s, m.cfg.barStyle());
        try std.testing.expect(m.cfg.barIslands());
    }
    // "Follow appearance" removes the key: the style comes from the appearance shape.
    m.set("bar", "style", null);
    try std.testing.expect(m.err == null and m.cfg.bar.style == null);
    try std.testing.expect(std.mem.indexOf(u8, m.text, "style") == null);
    m.setChoice("appearance", "shape", "rect");
    try std.testing.expectEqual(config.BarStyle.rect, m.cfg.barStyle());
    // Islands off: a flush continuous bar, with or without a style key.
    m.setChoice("bar", "style", "chevron");
    m.setBool("bar", "islands", false);
    try std.testing.expect(m.err == null and !m.cfg.barIslands() and !m.cfg.barFloats());
}
