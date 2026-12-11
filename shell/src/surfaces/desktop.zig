// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The desktop (design 2.4, 2.15, M5): one BACKGROUND layer surface per
//! output ("calico-desktop", four anchors, exclusive -1, keyboard on demand)
//! with the wallpaper and, on the first output, the icons of the desktop
//! directory.
//! - Wallpaper: the cosmic-bg setting (Path or Color) or "wallpaper PATH".
//!   A thread decodes it to cover the output and cuts it into tiles of at
//!   most 1024 px (zui picture class). A change cross-fades in 600 ms.
//! - Icons: a grid (cell 96 x 104, icon 64 at 100 %; 150 % and 75 %),
//!   sorted by name, time or size, folders first. A drag saves every
//!   position ($XDG_STATE_HOME/calico-shell/desktop-<output>.tsv); a taken
//!   cell gives the nearest free cell. Click, Ctrl+click and rubber band
//!   select; double click opens (xdg-open, or the Exec of a .desktop file).
//!   inotify rescans the directory.
//! - Context menu (calico-menu): new folder, terminal, sort, icon size,
//!   wallpaper, refresh; on icons: open, show in the file manager, rename,
//!   move to the trash (never delete).
//! The prototype draws with a swap chain; the exported dmabuf of 2.15 comes later.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const linux = std.os.linux;
const c = @import("c");
const zui = @import("zui");
const theme = @import("../theme.zig");
const loop_mod = @import("../core/loop.zig");
const memory = @import("../core/memory.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const files = @import("../core/files.zig");
const watch_mod = @import("../core/watch.zig");
const proc = @import("../core/proc.zig");
const ui_mod = @import("../ui/ui.zig");
const apps_mod = @import("../services/apps.zig");
const mime = @import("../services/mime.zig");
const trash = @import("../services/trash.zig");
const wallpaper = @import("../services/wallpaper.zig");
const provider = @import("../services/wallpaper_provider.zig");
const menu_mod = @import("menu.zig");
const desktop_menu = @import("desktop_menu.zig");
const taskmgr = @import("../services/taskmgr.zig");
const desktop_icons = @import("desktop_icons.zig");
const widgets_desk = @import("widgets_desk.zig");
const config = @import("../core/config.zig");
const live_config = @import("../core/live_config.zig");
const clip_mod = @import("../services/clipboard.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const SizeMode = desktop_icons.SizeMode;
pub const SortMode = desktop_icons.SortMode;
pub const Grid = desktop_icons.Grid;
pub const gridFor = desktop_icons.gridFor;
pub const Kind = enum { dir, file, app };

pub const Entry = struct {
    name: []const u8,
    path: [:0]const u8,
    kind: Kind,
    label: []const u8,
    icon: []const u8,
    mtime: i64,
    size: u64,
    app: ?apps_mod.App = null,
};

const id_icon: u32 = 0x1000;
const fade_ms: f32 = 180;
const double_click_ns: u64 = 400 * std.time.ns_per_ms;
const drag_start: f32 = 5;
const max_entries = 512;

// --- shared state ------------------------------------------------------------

/// State of all desktops: the directory entries, the watches, the menu and
/// the wallpaper source.
pub const Shared = struct {
    shell: *Shell,
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    dir: ?[:0]u8 = null,
    entries: std.ArrayList(Entry) = .empty,
    scan_gen: u32 = 0,
    dir_watch: watch_mod.Watch = .{},
    config_watch: watch_mod.Watch = .{},
    menu: menu_mod.Menu = undefined,
    source: wallpaper.Source = .none,
    source_path: []u8 = &.{},
    source_gen: u32 = 1,
    primary: ?*Desktop = null,
    // The wallpaper provider contribution (services/wallpaper_provider.zig).
    prov_timer: timer_mod.Timer = .{},
    prov_watch: watch_mod.Watch = .{},
    prov_watched: bool = false,
    prov_on: bool = false,
    prov_inited: bool = false,
    prov_tries: u8 = 0,
    prov_id: config.FixedText(48) = .{},
    prov_path: config.FixedText(256) = .{},
    pal_efd: i32 = -1,
    pal_handler: loop_mod.Handler = undefined,
    pal_thread: ?std.Thread = null,
    pal_path: config.FixedText(512) = .{},
    pal_pending: config.FixedText(512) = .{},
    pal_has_pending: bool = false,
    pal_result: wallpaper.Palette = .{},

    fn create(shell: *Shell) !*Shared {
        const gpa = shell.gpa;
        const sh = try gpa.create(Shared);
        errdefer gpa.destroy(sh);
        sh.* = .{ .shell = shell, .gpa = gpa, .arena = .init(gpa) };
        try sh.menu.init(shell);
        var tmp: std.heap.ArenaAllocator = .init(gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        if (files.desktopDir(a)) |d| sh.dir = gpa.dupeSentinel(u8, d, 0) catch null;
        sh.dir_watch.init(&shell.loop, sh, onDirChange) catch {};
        if (sh.dir) |d| _ = sh.dir_watch.add(d, watch_mod.dir_changes);
        sh.config_watch.init(&shell.loop, sh, onConfigChange) catch {};
        const mask = linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.CREATE;
        const dirs = [_]?[:0]const u8{ wallpaper.cosmicDir(a), wallpaper.stateDir(a) };
        for (dirs) |dir| if (dir) |d| {
            _ = files.makePath(d);
            _ = sh.config_watch.add(d, mask);
        };
        sh.config_watch.delay_ms = 100;
        sh.prov_timer.init(&shell.loop, sh, onProviderReady) catch {};
        const efd_rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(efd_rc) == .SUCCESS) {
            sh.pal_efd = @intCast(efd_rc);
            sh.pal_handler = .{ .context = sh, .ready = onPaletteDone };
            shell.loop.add(sh.pal_efd, linux.EPOLL.IN, &sh.pal_handler) catch {
                _ = linux.close(sh.pal_efd);
                sh.pal_efd = -1;
            };
        }
        sh.readSource();
        sh.scan();
        sh.syncDynamicWallpaper(shell.config.current.desktop, true);
        return sh;
    }

    fn destroy(sh: *Shared) void {
        if (sh.pal_thread) |t| t.join();
        sh.pal_thread = null;
        if (sh.pal_efd >= 0) {
            sh.shell.loop.remove(sh.pal_efd);
            _ = linux.close(sh.pal_efd);
            sh.pal_efd = -1;
        }
        sh.prov_timer.deinit(&sh.shell.loop);
        if (sh.prov_watched) sh.prov_watch.deinit();
        sh.menu.deinit();
        sh.dir_watch.deinit();
        sh.config_watch.deinit();
        sh.entries.deinit(sh.gpa);
        sh.arena.deinit();
        if (sh.dir) |d| sh.gpa.free(d);
        sh.gpa.free(sh.source_path);
        sh.gpa.destroy(sh);
    }

    fn syncDynamicWallpaper(sh: *Shared, cfg: config.Config.Desktop, force: bool) void {
        const path = cfg.dynamic_path.slice();
        const plugs = sh.shell.plugins.slice();
        const prov = provider.find(plugs);
        const id: []const u8 = if (prov) |p| p.id.slice() else "";
        const on = cfg.dynamic_wallpaper and prov != null;
        const changed = force or !sh.prov_inited or sh.prov_on != on or
            !sh.prov_path.eqlStr(path) or !sh.prov_id.eqlStr(id);
        if (!changed) return;
        const mode_changed = !sh.prov_inited or sh.prov_on != on;
        // A provider that the user just disabled gets one stop command.
        const old = if (sh.prov_on and prov == null)
            provider.byId(plugs, sh.prov_id.slice())
        else
            null;
        sh.prov_inited = true;
        sh.prov_on = on;
        sh.prov_path.set(path);
        sh.prov_id.set(id);
        sh.prov_timer.cancel();
        sh.prov_tries = 0;
        sh.watchProvider(if (on) prov else null);
        if (on) {
            sh.prov_tries = if (provider.sync(prov.?, true, path)) 0 else 200;
            sh.prov_timer.after(if (sh.prov_tries == 0) 120 else 180);
            sh.requestDynamicPalette(path);
        } else if (prov orelse old) |p| _ = provider.sync(p, false, "");
        var it = sh.eachDesktop();
        while (it.next()) |d| {
            d.freeze_timer.cancel();
            d.surface.setLayer(if (on) .bottom else .background);
            if (on) {
                if (mode_changed) d.clearWallpaperState();
            } else d.req_gen = 0;
            d.surface.invalidate();
        }
        if (!on and sh.source == .path) sh.requestDynamicPalette(sh.source_path);
    }

    /// Watch the state directory of the provider, or stop the watch (null).
    fn watchProvider(sh: *Shared, prov: ?*const provider.Plugin) void {
        if (sh.prov_watched) sh.prov_watch.deinit();
        sh.prov_watched = false;
        const p = prov orelse return;
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const dir = provider.stateDir(&buf, p) orelse return;
        sh.prov_watch.init(&sh.shell.loop, sh, onProviderState) catch return;
        sh.prov_watched = true;
        sh.prov_watch.delay_ms = 100;
        _ = sh.prov_watch.add(dir, linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.CREATE);
    }

    /// Ask the provider for its media path. onProviderMedia gets the answer.
    fn queryProviderMedia(sh: *Shared) void {
        if (!sh.prov_on) return;
        const p = provider.find(sh.shell.plugins.slice()) orelse return;
        var buf: [2048]u8 = undefined;
        const cmd = provider.mediaCmd(&buf, p) orelse return;
        _ = sh.shell.procs.run(&.{ "/bin/sh", "-c", cmd }, sh, onProviderMedia);
    }

    fn requestDynamicPalette(sh: *Shared, cfg_path: []const u8) void {
        if (cfg_path.len == 0) return sh.queryProviderMedia();
        const active = cfg_path;
        if (active.len == 0 or active.len > sh.pal_path.bytes.len or sh.pal_efd < 0) return;
        if (sh.pal_thread != null) {
            sh.pal_pending.set(active);
            sh.pal_has_pending = true;
            return;
        }
        sh.pal_path.set(active);
        sh.pal_result = .{};
        sh.pal_thread = std.Thread.spawn(.{}, paletteWorker, .{sh}) catch null;
    }

    pub fn eachDesktop(sh: *Shared) DesktopIterator {
        return .{ .shell = sh.shell };
    }

    fn invalidateAll(sh: *Shared) void {
        var it = sh.eachDesktop();
        while (it.next()) |d| {
            d.freeze_timer.cancel();
            d.surface.invalidate();
        }
    }

    /// Read the wallpaper source; a change starts a new wallpaper everywhere.
    fn readSource(sh: *Shared) void {
        var tmp: std.heap.ArenaAllocator = .init(sh.gpa);
        defer tmp.deinit();
        sh.setSource(wallpaper.readSource(tmp.allocator()));
    }

    fn setSource(sh: *Shared, next: wallpaper.Source) void {
        const same = switch (next) {
            .none => sh.source == .none,
            .color => |rgb| sh.source == .color and std.mem.eql(f32, &sh.source.color, &rgb),
            .path => |p| sh.source == .path and std.mem.eql(u8, sh.source.path, p),
        };
        if (same) return;
        switch (next) {
            .path => |p| {
                const owned = sh.gpa.dupe(u8, p) catch return;
                sh.gpa.free(sh.source_path);
                sh.source_path = owned;
                sh.source = .{ .path = owned };
            },
            else => sh.source = next,
        }
        sh.source_gen +%= 1;
        sh.invalidateAll();
    }

    fn scan(sh: *Shared) void {
        sh.entries.clearRetainingCapacity();
        _ = sh.arena.reset(.retain_capacity);
        sh.scan_gen +%= 1;
        const a = sh.arena.allocator();
        const dir_path = sh.dir orelse return;
        const dir = c.opendir(dir_path.ptr) orelse return;
        defer _ = c.closedir(dir);
        var tmp: std.heap.ArenaAllocator = .init(sh.gpa);
        defer tmp.deinit();
        var db: ?mime.Db = null;
        const lang = proc.language();
        while (c.readdir(dir)) |item| {
            if (sh.entries.items.len == max_entries) break;
            const raw = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&item.*.d_name)), 0);
            if (raw.len == 0 or raw[0] == '.') continue;
            const name = a.dupe(u8, raw) catch continue;
            const path = files.joinZ(a, &.{ dir_path, name }) orelse continue;
            var st: linux.Statx = undefined;
            const mask: linux.STATX = .{ .TYPE = true, .MODE = true, .SIZE = true, .MTIME = true };
            if (linux.errno(linux.statx(linux.AT.FDCWD, path.ptr, 0, mask, &st)) != .SUCCESS) continue;
            const is_dir = st.mode & linux.S.IFMT == linux.S.IFDIR;
            var e: Entry = .{ .name = name, .path = path, .kind = if (is_dir) .dir else .file, .label = name, .icon = "", .mtime = st.mtime.sec, .size = st.size };
            if (!is_dir and std.mem.endsWith(u8, name, ".desktop")) if (files.read(a, path, 64 << 10)) |text| {
                if (apps_mod.parse(name, text, lang)) |app| {
                    e.kind = .app;
                    e.app = app;
                    e.label = app.name;
                    e.icon = app.icon;
                } else |_| {}
            };
            if (e.kind != .app) {
                if (db == null) db = mime.Db.load(tmp.allocator());
                const m = if (is_dir) mime.directory else db.?.guess(name);
                var out: [5][]const u8 = undefined;
                for (db.?.iconNames(tmp.allocator(), m, &out)) |n| if (sh.shell.icons.exists(n)) {
                    e.icon = a.dupe(u8, n) catch "";
                    break;
                };
            }
            sh.entries.append(sh.gpa, e) catch break;
        }
    }
};

fn sharedOf(context: *anyopaque) *Shared {
    return @ptrCast(@alignCast(context));
}

fn onDirChange(context: *anyopaque) void {
    const sh = sharedOf(context);
    sh.scan();
    sh.invalidateAll();
}

fn onConfigChange(context: *anyopaque) void {
    const sh = sharedOf(context);
    sh.readSource();
}

/// The state file of the provider changed: ask the provider for its media.
fn onProviderState(context: *anyopaque) void {
    const sh = sharedOf(context);
    if (sh.prov_on) sh.requestDynamicPalette("");
}

fn onProviderMedia(context: *anyopaque, output: []const u8) void {
    const sh = sharedOf(context);
    if (!sh.prov_on) return;
    const media = std.mem.trim(u8, output, " \t\r\n");
    const path = if (media.len > 0) media else sh.prov_path.slice();
    if (path.len > 0) sh.requestDynamicPalette(path);
}

fn paletteWorker(sh: *Shared) void {
    sh.pal_result = wallpaper.extractFromPath(sh.gpa, sh.pal_path.slice());
    const one: u64 = 1;
    _ = linux.write(sh.pal_efd, std.mem.asBytes(&one).ptr, 8);
}

fn onPaletteDone(context: *anyopaque, _: u32) void {
    const sh = sharedOf(context);
    var count: u64 = 0;
    _ = linux.read(sh.pal_efd, std.mem.asBytes(&count).ptr, 8);
    if (sh.pal_thread) |t| t.join();
    sh.pal_thread = null;
    const pal = sh.pal_result;
    if (pal.valid and !paletteEq(sh.shell.dynamic_palette, pal)) {
        sh.shell.applyWallpaperPalette(pal);
    }
    if (sh.pal_has_pending) {
        sh.pal_has_pending = false;
        sh.pal_path.set(sh.pal_pending.slice());
        sh.pal_result = .{};
        sh.pal_thread = std.Thread.spawn(.{}, paletteWorker, .{sh}) catch null;
    }
}

fn paletteEq(a: wallpaper.Palette, b: wallpaper.Palette) bool {
    return a.valid and b.valid and a.accent == b.accent and
        a.accent_light == b.accent_light and a.tint == b.tint and
        a.tint_light == b.tint_light and a.is_light == b.is_light;
}

fn onProviderReady(context: *anyopaque) void {
    const sh = sharedOf(context);
    if (!sh.prov_on) return;
    const p = provider.find(sh.shell.plugins.slice()) orelse return;
    if (sh.prov_tries == 200) {
        // Re-stack calico-desktop above the provider in Layer.bottom so icons/widgets
        // and desktop right-click stay interactive over the live video.
        var it = sh.eachDesktop();
        while (it.next()) |d| {
            d.surface.raiseAboveSiblings(.bottom);
            d.surface.invalidate();
        }
        return;
    }
    if (provider.ready(p)) {
        provider.show(p, sh.prov_path.slice());
        sh.prov_tries = 200;
        sh.prov_timer.after(220);
    } else if (sh.prov_tries < 25) {
        sh.prov_tries += 1;
        sh.prov_timer.after(120);
    }
}

const DesktopIterator = struct {
    shell: *Shell,
    i: usize = 0,
    pub fn next(it: *DesktopIterator) ?*Desktop {
        while (it.i < it.shell.outputs.len) {
            const o = &it.shell.outputs[it.i];
            it.i += 1;
            if (o.used) if (o.desktop) |d| return d;
        }
        return null;
    }
};

// --- one desktop ---------------------------------------------------------------

const Layer = desktop_icons.Layer;
const tileKey = desktop_icons.tileKey;
const drawLayer = desktop_icons.drawLayer;

const Placed = struct {
    entry: u32,
    col: u16,
    row: u16,
    wrap_font: f32 = 0,
    split: usize = 0,
    line2: [120]u8 = undefined,
    line2_len: usize = 0,
};

const Press = struct {
    button: surface_mod.Button,
    at: [2]f32,
    icon: ?usize,
    ctrl: bool,
    moved: bool = false,
};

const Edit = struct {
    name: [256]u8 = undefined,
    name_len: usize = 0,
    text: [256]u8 = undefined,
    len: usize = 0,
};

pub const Desktop = struct {
    shell: *Shell,
    output: *Output,
    shared: *Shared,
    surface: *Surface,
    icons_on: bool = false,
    size_mode: SizeMode = .medium,
    sort: SortMode = .name,
    positions: std.StringHashMapUnmanaged([2]u16) = .empty,
    selected: std.StringHashMapUnmanaged(void) = .empty,
    placed: std.ArrayList(Placed) = .empty,
    occupied: std.ArrayList(?u32) = .empty,
    grid: Grid = .{},
    layout_gen: u32 = 0,
    layout_size: [2]u32 = .{ 0, 0 },
    layout_dirty: bool = true,
    press: ?Press = null,
    pointer: [2]f32 = .{ 0, 0 },
    dragging: bool = false,
    rubber: ?Rect = null,
    rubber_base: std.ArrayList(bool) = .empty,
    last_click: ?struct { icon: usize, ns: u64 } = null,
    edit: ?Edit = null,
    menu_at: [2]f32 = .{ 0, 0 },
    /// The plugin id of the open widget menu.
    menu_plugin: config.FixedText(48) = .{},
    view_items: [6]menu_mod.Entry = undefined,
    sort_items: [3]menu_mod.Entry = undefined,
    new_items: [3]menu_mod.Entry = undefined,
    wstate: widgets_desk.State = .{},
    // Wallpaper.
    job: wallpaper.Job = undefined,
    job_again: bool = false,
    decoded: ?wallpaper.Tiles = null,
    current: Layer = .{},
    previous: ?Layer = null,
    pending: ?Layer = null,
    serial: u16 = 0,
    req_gen: u32 = 0,
    req_size: [2]u32 = .{ 0, 0 },
    fade_timer: timer_mod.Timer = .{},
    freeze_timer: timer_mod.Timer = .{},
    last_canvas: ?*zui.Canvas = null,
    /// After a cross-fade: 1 = rebuild once without the old tiles, 2 = trim.
    trim: u8 = 0,
    decode_ms: u64 = 0,

    pub fn create(shell: *Shell, output: *Output) !*Desktop {
        if (shell.desk == null) shell.desk = try Shared.create(shell);
        const sh = shell.desk.?;
        const d = try shell.gpa.create(Desktop);
        errdefer shell.gpa.destroy(d);
        d.* = .{ .shell = shell, .output = output, .shared = sh, .surface = undefined };
        d.job = .{ .gpa = shell.gpa, .loop = &shell.loop, .context = d, .done = onDecoded };
        try d.job.init();
        errdefer d.job.deinit();
        try d.fade_timer.init(&shell.loop, d, onFadeEnd);
        errdefer d.fade_timer.deinit(&shell.loop);
        try d.freeze_timer.init(&shell.loop, d, onFreeze);
        errdefer d.freeze_timer.deinit(&shell.loop);
        d.surface = try Surface.create(shell, output, .{
            .namespace = theme.desktop_namespace,
            .layer = if (sh.prov_on) .bottom else .background,
            .anchor = surface_mod.anchor_all,
            .exclusive = -1,
            .keyboard = .on_demand,
        }, .{ .context = d, .build = build, .event = event });
        if (sh.primary == null) {
            sh.primary = d;
            d.icons_on = shell.config.current.desktop.icons;
        }
        d.load();
        d.applyChoices(shell.config.current.desktop);
        return d;
    }

    pub fn destroy(d: *Desktop) void {
        const sh = d.shared;
        const gpa = d.shell.gpa;
        sh.menu.forgetOutput(d.output);
        for (&d.shell.outputs) |*o| if (o.desktop == d) {
            o.desktop = null;
        };
        if (sh.primary == d) {
            sh.primary = null;
            var it = sh.eachDesktop();
            if (it.next()) |other| {
                sh.primary = other;
                other.icons_on = d.shell.config.current.desktop.icons;
                other.load();
                other.surface.invalidate();
            }
        }
        d.surface.destroy();
        d.job.deinit();
        d.fade_timer.deinit(&d.shell.loop);
        d.freeze_timer.deinit(&d.shell.loop);
        if (d.decoded) |*t| t.deinit(gpa);
        d.clearPositions();
        d.positions.deinit(gpa);
        d.clearSelection();
        d.selected.deinit(gpa);
        d.placed.deinit(gpa);
        d.occupied.deinit(gpa);
        d.rubber_base.deinit(gpa);
        gpa.destroy(d);
    }

    // --- selection and positions ---

    pub fn isSelected(d: *const Desktop, name: []const u8) bool {
        return d.selected.contains(name);
    }

    fn select(d: *Desktop, name: []const u8, on: bool) void {
        const gpa = d.shell.gpa;
        if (on) {
            if (d.selected.contains(name)) return;
            const key = gpa.dupe(u8, name) catch return;
            d.selected.put(gpa, key, {}) catch gpa.free(key);
        } else if (d.selected.fetchRemove(name)) |kv| gpa.free(kv.key);
    }

    fn clearSelection(d: *Desktop) void {
        var it = d.selected.keyIterator();
        while (it.next()) |k| d.shell.gpa.free(k.*);
        d.selected.clearRetainingCapacity();
    }

    fn selectOnly(d: *Desktop, name: []const u8) void {
        if (d.selected.count() == 1 and d.selected.contains(name)) return;
        d.clearSelection();
        d.select(name, true);
    }

    pub fn setPosition(d: *Desktop, name: []const u8, cell: [2]u16) void {
        const gpa = d.shell.gpa;
        if (d.positions.getPtr(name)) |p| {
            p.* = cell;
            return;
        }
        const key = gpa.dupe(u8, name) catch return;
        d.positions.put(gpa, key, cell) catch gpa.free(key);
    }

    fn dropPosition(d: *Desktop, name: []const u8) void {
        if (d.positions.fetchRemove(name)) |kv| d.shell.gpa.free(kv.key);
    }

    fn clearPositions(d: *Desktop) void {
        var it = d.positions.keyIterator();
        while (it.next()) |k| d.shell.gpa.free(k.*);
        d.positions.clearRetainingCapacity();
    }

    fn statePath(d: *Desktop, a: std.mem.Allocator) ?[:0]u8 {
        const state = files.baseDir(a, "XDG_STATE_HOME", ".local/state") orelse return null;
        var name_buf: [128]u8 = undefined;
        const name = std.fmt.bufPrint(
            &name_buf,
            "calico-shell/desktop-{s}.tsv",
            .{d.output.nameText()},
        ) catch return null;
        return files.joinZ(a, &.{ state, name });
    }

    /// Positions: $XDG_STATE_HOME/calico-shell/desktop-<output>.tsv, lines
    /// "row<TAB>column<TAB>name" (the format of the cosmic-files patch, so
    /// the first start imports cosmic-files/desktop-positions-<output>.tsv).
    /// Comment lines "# size S" and "# sort S" keep the menu choices.
    fn load(d: *Desktop) void {
        d.layout_dirty = true;
        var tmp: std.heap.ArenaAllocator = .init(d.shell.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const path = d.statePath(a) orelse return;
        const text = files.read(a, path, 1 << 20) orelse blk: {
            const state = files.baseDir(a, "XDG_STATE_HOME", ".local/state") orelse return;
            const name = std.fmt.allocPrint(a, "cosmic-files/desktop-positions-{s}.tsv", .{d.output.nameText()}) catch return;
            break :blk files.read(a, files.joinZ(a, &.{ state, name }) orelse return, 1 << 20) orelse return;
        };
        d.clearPositions();
        parsePositions(d, text);
    }

    pub fn save(d: *Desktop) void {
        var tmp: std.heap.ArenaAllocator = .init(d.shell.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const path = d.statePath(a) orelse return;
        if (!files.makePath(std.fs.path.dirname(path) orelse return)) return;
        var out: std.Io.Writer.Allocating = .init(a);
        const w = &out.writer;
        w.print(
            "# calico-shell desktop icons: row, column, name\n# size {s}\n# sort {s}\n",
            .{ @tagName(d.size_mode), @tagName(d.sort) },
        ) catch return;
        var it = d.positions.iterator();
        while (it.next()) |kv| w.print("{d}\t{d}\t{s}\n", .{ kv.value_ptr[1], kv.value_ptr[0], kv.key_ptr.* }) catch return;
        _ = files.writeAtomic(path, out.written());
    }

    // --- layout ---

    pub fn layout(d: *Desktop) void {
        const gpa = d.shell.gpa;
        const sh = d.shared;
        d.layout_dirty = false;
        d.layout_gen = sh.scan_gen;
        d.layout_size = .{ d.surface.width, d.surface.height };
        d.grid = gridFor(@floatFromInt(d.surface.width), @floatFromInt(d.surface.height), d.size_mode);
        d.placed.clearRetainingCapacity();
        const g = d.grid;
        const cells = @as(usize, g.cols) * g.rows;
        d.occupied.resize(gpa, cells) catch return;
        @memset(d.occupied.items, null);
        if (!d.icons_on) return;
        const entries = sh.entries.items;
        var order: std.ArrayList(u32) = .empty;
        defer order.deinit(gpa);
        for (0..entries.len) |i| order.append(gpa, @intCast(i)) catch return;
        std.mem.sort(u32, order.items, SortContext{ .entries = entries, .mode = d.sort }, SortContext.less);
        var later: std.ArrayList(u32) = .empty;
        defer later.deinit(gpa);
        for (order.items) |i| {
            if (d.positions.get(entries[i].name)) |p| if (p[0] < g.cols and p[1] < g.rows) {
                const k = @as(usize, p[0]) * g.rows + p[1];
                if (d.occupied.items[k] == null) {
                    d.place(i, p[0], p[1]);
                    continue;
                }
            };
            later.append(gpa, i) catch {};
        }
        var k: usize = 0;
        for (later.items) |i| {
            while (k < cells and d.occupied.items[k] != null) k += 1;
            if (k == cells) break;
            d.place(i, @intCast(k / g.rows), @intCast(k % g.rows));
        }
    }

    fn place(d: *Desktop, entry: u32, col: u16, row: u16) void {
        d.placed.append(d.shell.gpa, .{ .entry = entry, .col = col, .row = row }) catch return;
        d.occupied.items[@as(usize, col) * d.grid.rows + row] = @intCast(d.placed.items.len - 1);
    }

    fn ensureLayout(d: *Desktop) void {
        if (d.layout_dirty or d.layout_gen != d.shared.scan_gen or d.layout_size[0] != d.surface.width or d.layout_size[1] != d.surface.height) d.layout();
    }

    pub fn entryOf(d: *const Desktop, p: Placed) *const Entry {
        return &d.shared.entries.items[p.entry];
    }

    fn isFree(d: *const Desktop, col: i32, row: i32) bool {
        if (col < 0 or row < 0 or col >= d.grid.cols or row >= d.grid.rows) return false;
        return d.occupied.items[@as(usize, @intCast(col)) * d.grid.rows + @as(usize, @intCast(row))] == null;
    }

    /// The free cell nearest to a cell (or the cell itself).
    fn nearestFree(d: *const Desktop, want: [2]u16) ?[2]u16 {
        const wc: i32 = want[0];
        const wr: i32 = want[1];
        if (d.isFree(wc, wr)) return want;
        var ring: i32 = 1;
        const max_ring: i32 = @max(d.grid.cols, d.grid.rows);
        while (ring <= max_ring) : (ring += 1) {
            var best: ?[2]i32 = null;
            var best_dist: i32 = std.math.maxInt(i32);
            var dc: i32 = -ring;
            while (dc <= ring) : (dc += 1) {
                var dr: i32 = -ring;
                while (dr <= ring) : (dr += 1) {
                    if (@max(@abs(dc), @abs(dr)) != ring) continue;
                    if (!d.isFree(wc + dc, wr + dr)) continue;
                    const dist = dc * dc + dr * dr;
                    if (dist < best_dist) {
                        best_dist = dist;
                        best = .{ wc + dc, wr + dr };
                    }
                }
            }
            if (best) |b| return .{ @intCast(b[0]), @intCast(b[1]) };
        }
        return null;
    }

    /// Move the selected icons by delta (logical pixels) and save. The first
    /// drag saves every position.
    fn drop(d: *Desktop, delta: [2]f32) void {
        const g = d.grid;
        if (d.positions.count() == 0) for (d.placed.items) |p| d.setPosition(d.entryOf(p).name, .{ p.col, p.row });
        for (d.placed.items, 0..) |p, i| {
            const k = @as(usize, p.col) * g.rows + p.row;
            d.occupied.items[k] = if (d.isSelected(d.entryOf(p).name)) null else @intCast(i);
        }
        for (d.placed.items, 0..) |*p, i| {
            const e = d.entryOf(p.*);
            if (!d.isSelected(e.name)) continue;
            const r = g.cell(p.col, p.row);
            const want = g.cellAt(r.x + g.cw / 2 + delta[0], r.y + g.ch / 2 + delta[1]);
            const cell = d.nearestFree(want) orelse continue;
            d.occupied.items[@as(usize, cell[0]) * g.rows + cell[1]] = @intCast(i);
            p.col = cell[0];
            p.row = cell[1];
            d.setPosition(e.name, cell);
        }
        d.save();
        d.layout_dirty = true;
    }

    // --- actions ---

    fn open(d: *Desktop, e: *const Entry) void {
        if (e.app) |app| {
            d.shell.apps.launch(app);
        } else _ = proc.launch(&.{ "xdg-open", e.path });
    }

    fn openSelected(d: *Desktop) void {
        var n: usize = 0;
        for (d.placed.items) |p| {
            const e = d.entryOf(p);
            if (!d.isSelected(e.name)) continue;
            d.open(e);
            n += 1;
            if (n == 16) break;
        }
    }

    fn trashSelected(d: *Desktop) void {
        var tmp: std.heap.ArenaAllocator = .init(d.shell.gpa);
        defer tmp.deinit();
        const root = trash.root(tmp.allocator()) orelse return;
        for (d.placed.items) |p| {
            const e = d.entryOf(p);
            if (!d.isSelected(e.name)) continue;
            trash.move(root, e.path, loop_mod.realtimeS()) catch |err| {
                if (err == error.CrossDevice) _ = proc.launch(&.{ "gio", "trash", e.path });
                std.debug.print("calico-shell: trash {s}: {s}\n", .{ e.path, @errorName(err) });
                continue;
            };
            d.dropPosition(e.name);
        }
        d.clearSelection();
        if (d.positions.count() > 0) d.save();
    }

    fn createNewItem(d: *Desktop, base: []const u8, ext: []const u8, is_dir: bool) void {
        const dir = d.shared.dir orelse return;
        var name_buf: [96]u8 = undefined;
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        var n: u32 = 1;
        while (n < 100) : (n += 1) {
            const name = if (n == 1)
                std.fmt.bufPrint(&name_buf, "{s}{s}", .{ base, ext }) catch return
            else
                std.fmt.bufPrint(&name_buf, "{s} {d}{s}", .{ base, n, ext }) catch return;
            const path = std.fmt.bufPrintSentinel(
                &path_buf,
                "{s}/{s}",
                .{ dir, name },
                0,
            ) catch return;
            const rc = if (is_dir)
                linux.mkdir(path.ptr, 0o755)
            else
                linux.open(
                    path.ptr,
                    .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true },
                    0o644,
                );
            const e = linux.errno(rc);
            if (e == .EXIST) continue;
            if (e != .SUCCESS) return;
            if (!is_dir) _ = linux.close(@intCast(rc));
            if (d.positions.count() > 0) {
                if (d.nearestFree(d.grid.cellAt(d.menu_at[0], d.menu_at[1]))) |cell| {
                    d.setPosition(name, cell);
                }
                d.save();
            }
            d.selectOnly(name);
            d.startEdit(name);
            d.shared.scan();
            d.shared.invalidateAll();
            return;
        }
    }

    fn openTerminal(d: *Desktop, in_selected: bool) void {
        var dir: []const u8 = d.shared.dir orelse return;
        if (in_selected) for (d.placed.items) |p| {
            const e = d.entryOf(p);
            if (!d.isSelected(e.name)) continue;
            if (e.kind == .dir) dir = e.path;
            break;
        };
        const sh_cmd = "cd \"$1\" && exec ${TERMINAL:-ghostty}";
        _ = proc.launch(&.{ "/bin/sh", "-c", sh_cmd, "sh", dir });
    }

    fn openDesktopFolder(d: *Desktop) void {
        const dir = d.shared.dir orelse return;
        _ = proc.launch(&.{ "xdg-open", dir });
    }

    fn copySelection(d: *Desktop, mode: enum { copy, cut, paths }) void {
        var tmp: std.heap.ArenaAllocator = .init(d.shell.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        var paths: std.ArrayList([]const u8) = .empty;
        for (d.placed.items) |p| {
            const e = d.entryOf(p);
            if (d.isSelected(e.name)) paths.append(a, e.path) catch break;
        }
        if (paths.items.len == 0) return;
        if (mode == .paths) {
            var w: std.Io.Writer.Allocating = .init(a);
            for (paths.items, 0..) |p, i| {
                if (i > 0) w.writer.writeByte('\n') catch break;
                w.writer.writeAll(p) catch break;
            }
            d.shell.clipboard.setText(w.written());
            return;
        }
        d.shell.clipboard.setFiles(paths.items, mode == .cut);
        d.surface.invalidate();
    }

    fn duplicateSelected(d: *Desktop) void {
        const dir = d.shared.dir orelse return;
        var tmp: std.heap.ArenaAllocator = .init(d.shell.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        var created: std.ArrayList([]const u8) = .empty;
        for (d.placed.items) |p| {
            const e = d.entryOf(p);
            if (!d.isSelected(e.name)) continue;
            var dst_buf: [std.fs.max_path_bytes]u8 = undefined;
            const out = clip_mod.copyOrMoveOne(e.path, dir, false, &dst_buf) orelse continue;
            if (a.dupe(u8, std.fs.path.basename(out))) |name| created.append(a, name) catch {} else |_| {}
        }
        if (created.items.len == 0) return;
        d.clearSelection();
        for (created.items) |name| d.select(name, true);
        d.shared.scan();
        d.shared.invalidateAll();
    }

    fn placeFree(d: *Desktop, name: []const u8, target: [2]u16) void {
        if (d.nearestFree(target)) |cell| {
            d.setPosition(name, cell);
            const k = @as(usize, cell[0]) * d.grid.rows + cell[1];
            if (k < d.occupied.items.len) d.occupied.items[k] = 0;
        }
    }

    fn pasteClipboard(d: *Desktop) void {
        const dir = d.shared.dir orelse return;
        var tmp: std.heap.ArenaAllocator = .init(d.shell.gpa);
        defer tmp.deinit();
        var names: std.ArrayList([]u8) = .empty;
        if (d.shell.clipboard.pasteFilesToDir(dir, tmp.allocator(), &names) == 0) return;
        d.clearSelection();
        if (d.positions.count() > 0) {
            d.ensureLayout();
            const tgt = d.grid.cellAt(d.menu_at[0], d.menu_at[1]);
            for (names.items) |name| d.placeFree(name, tgt);
            d.save();
        }
        for (names.items) |name| d.select(name, true);
        d.shared.scan();
        d.shared.invalidateAll();
    }

    fn dropPaths(
        d: *Desktop,
        paths: []const []const u8,
        is_cut: bool,
        at: ?[2]f32,
        explicit_cell: ?[2]u16,
    ) usize {
        const dir = d.shared.dir orelse return 0;
        if (paths.len == 0) return 0;
        d.ensureLayout();
        const pt = at orelse d.menu_at;
        const target = explicit_cell orelse d.grid.cellAt(pt[0], pt[1]);
        var count: usize = 0;
        d.clearSelection();
        for (paths) |src| {
            var dst_buf: [std.fs.max_path_bytes]u8 = undefined;
            const out = clip_mod.copyOrMoveOne(src, dir, is_cut, &dst_buf) orelse continue;
            const name = std.fs.path.basename(out);
            d.placeFree(name, target);
            d.select(name, true);
            count += 1;
        }
        if (count > 0) {
            d.save();
            d.shared.scan();
            d.shared.invalidateAll();
        }
        return count;
    }

    fn toggleShowIcons(d: *Desktop) void {
        const next = !d.shell.config.current.desktop.icons;
        d.shell.config.current.desktop.icons = next;
        _ = d.shell.config.save("desktop", "icons", if (next) "true" else "false");
        applyConfig(d.shell, d.shell.config.current.desktop);
    }

    fn autoArrange(d: *Desktop) void {
        d.clearPositions();
        d.save();
        d.layout_dirty = true;
        d.surface.invalidate();
    }

    fn showInFiles(d: *Desktop, e: *const Entry) void {
        var buffer: [std.fs.max_path_bytes * 3 + 16]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buffer);
        w.writeAll("file://") catch return;
        trash.percentEncode(&w, e.path) catch return;
        const dir = d.shared.dir orelse return;
        const script = "gdbus call --session --dest org.freedesktop.FileManager1 --object-path /org/freedesktop/FileManager1 " ++
            "--method org.freedesktop.FileManager1.ShowItems \"['$1']\" '' >/dev/null 2>&1 || xdg-open \"$2\"";
        _ = proc.launch(&.{ "/bin/sh", "-c", script, "sh", w.buffered(), dir });
    }

    fn startEdit(d: *Desktop, name: []const u8) void {
        if (name.len > 255) return;
        var e: Edit = .{ .name_len = name.len, .len = name.len };
        @memcpy(e.name[0..name.len], name);
        @memcpy(e.text[0..name.len], name);
        d.edit = e;
        d.surface.invalidate();
    }

    fn renameItem(d: *Desktop, old: []const u8, next: []const u8) bool {
        if (next.len == 0 or std.mem.eql(u8, next, old) or
            std.mem.indexOfScalar(u8, next, '/') != null) return false;
        if (std.mem.eql(u8, next, ".") or std.mem.eql(u8, next, "..")) return false;
        const dir = d.shared.dir orelse return false;
        var b1: [std.fs.max_path_bytes]u8 = undefined;
        var b2: [std.fs.max_path_bytes]u8 = undefined;
        const from = std.fmt.bufPrintSentinel(&b1, "{s}/{s}", .{ dir, old }, 0) catch return false;
        const to = std.fmt.bufPrintSentinel(&b2, "{s}/{s}", .{ dir, next }, 0) catch return false;
        const rn = linux.renameat2(
            linux.AT.FDCWD,
            from.ptr,
            linux.AT.FDCWD,
            to.ptr,
            .{ .NOREPLACE = true },
        );
        if (linux.errno(rn) != .SUCCESS) return false;
        if (d.positions.get(old)) |p| {
            d.dropPosition(old);
            d.setPosition(next, p);
            d.save();
        }
        d.select(old, false);
        d.select(next, true);
        d.shared.scan();
        d.shared.invalidateAll();
        return true;
    }

    fn commitEdit(d: *Desktop) void {
        const e = d.edit orelse return;
        d.edit = null;
        d.surface.invalidate();
        defer d.armFreezeIfIdle();
        _ = d.renameItem(e.name[0..e.name_len], std.mem.trim(u8, e.text[0..e.len], " "));
    }

    fn applyChoices(d: *Desktop, cfg: config.Config.Desktop) void {
        var changed = false;
        if (cfg.icon_size) |v| {
            const m = std.meta.stringToEnum(SizeMode, @tagName(v)) orelse .medium;
            if (m != d.size_mode) {
                d.size_mode = m;
                changed = true;
            }
        }
        if (cfg.sort) |v| {
            const m = std.meta.stringToEnum(SortMode, @tagName(v)) orelse .name;
            if (m != d.sort) {
                d.sort = m;
                changed = true;
            }
        }
        if (changed) d.autoArrange();
    }

    const openMenu = desktop_menu.openMenu;

    // --- wallpaper ---

    fn isDynamic(d: *const Desktop) bool {
        return d.shared.prov_on;
    }

    fn hasDynamicOverlay(d: *const Desktop) bool {
        if (d.icons_on) return true;
        if (d.shared.primary == d and d.shell.config.current.widgets.enabled) return true;
        return false;
    }

    fn clearWallpaperState(d: *Desktop) void {
        d.fade_timer.cancel();
        d.freeze_timer.cancel();
        if (d.decoded) |*t| t.deinit(d.shell.gpa);
        d.decoded = null;
        d.job_again = false;
        d.current = .{};
        d.previous = null;
        d.pending = null;
        d.req_gen = 0;
        d.req_size = .{ 0, 0 };
        if (d.surface.canvas != null) d.trim = 1;
    }

    fn applyPaletteIfChanged(d: *Desktop, pal: wallpaper.Palette) void {
        if (!pal.valid or paletteEq(d.shell.dynamic_palette, pal)) return;
        d.shell.applyWallpaperPalette(pal);
    }

    fn request(d: *Desktop, size: [2]u32) void {
        if (d.isDynamic()) return;
        const sh = d.shared;
        d.req_gen = sh.source_gen;
        d.req_size = size;
        switch (sh.source) {
            .none => {},
            .color => |rgb| {
                d.job_again = false;
                d.startFade(.{ .kind = .color, .color = rgb });
            },
            .path => |p| {
                if (d.job.busy()) {
                    d.job_again = true;
                } else if (!d.job.start(
                    p,
                    size[0],
                    size[1],
                )) std.debug.print("calico-shell: the wallpaper decode did not start\n", .{});
            },
        }
    }

    fn startFade(d: *Desktop, layer: Layer) void {
        d.freeze_timer.cancel();
        var next = layer;
        d.serial +%= 1;
        next.serial = d.serial;
        d.previous = if (d.current.kind != .none) d.current else null;
        d.current = next;
        d.pending = null;
        if (!ui_mod.animOn()) {
            d.previous = null;
            d.trim = 1;
            d.fade_timer.cancel();
            d.surface.invalidate();
            return;
        }
        d.surface.animateAfterBuild(ui_mod.tag("desk.wall", next.serial), .{
            .property = .opacity,
            .from = .{ 0, 0 },
            .to = .{ 1, 1 },
            .duration_ms = fade_ms,
            .curve = theme.inout,
        });
        d.fade_timer.after(@intFromFloat(fade_ms + 20));
        d.surface.invalidate();
    }

    fn uploadTileSet(ui: *Ui, set: u8, t: *const wallpaper.Tiles) bool {
        const fmt: zui.Format = if (t.bc7) .bc7 else .rgba8;
        for (t.list, 0..) |img, i| {
            var b: [32]u8 = undefined;
            const k = tileKey(&b, set, i);
            ui.canvas.atlas.picture(k, .{
                .format = fmt,
                .width = img.width,
                .height = img.height,
                .levels = 1,
                .bytes = img.pixels,
                .mips = false,
            }) catch return false;
        }
        var b0: [32]u8 = undefined;
        return t.list.len > 0 and ui.canvas.atlas.pictureSize(tileKey(&b0, set, 0)) != null;
    }

    fn layerFromTiles(set: u8, t: *const wallpaper.Tiles) Layer {
        return .{
            .kind = .tiles,
            .set = set,
            .width = t.width,
            .height = t.height,
            .cols = t.cols,
            .rows = t.rows,
            .tile_w = t.tile_w,
            .tile_h = t.tile_h,
        };
    }

    /// Give the decoded tiles to the canvas (the key set not on screen).
    fn uploadDecoded(d: *Desktop, ui: *Ui) void {
        var t = d.decoded orelse return;
        d.decoded = null;
        defer {
            t.deinit(d.shell.gpa);
            memory.trimHeap();
        }
        if (d.isDynamic()) return;
        var set: u8 = 0;
        if (d.current.kind == .tiles) {
            set = d.current.set ^ 1;
        } else if (d.previous) |p| if (p.kind == .tiles) {
            set = p.set ^ 1;
        };
        if (d.previous) |p| if (p.kind == .tiles and p.set == set) {
            d.previous = null;
        };
        if (uploadTileSet(ui, set, &t)) {
            d.pending = layerFromTiles(set, &t);
            return;
        }
        if (!t.bc7) return;
        const path = switch (d.shared.source) {
            .path => |p| p,
            else => return,
        };
        var rgba = wallpaper.decodeFileRgba(d.shell.gpa, path, t.width, t.height) catch return;
        defer rgba.deinit(d.shell.gpa);
        d.applyPaletteIfChanged(rgba.pal);
        if (uploadTileSet(ui, set, &rgba)) d.pending = layerFromTiles(set, &rgba);
    }

    fn restoreCurrentFromCache(d: *Desktop, ui: *Ui, path: []const u8, w: u32, h: u32) bool {
        if (d.isDynamic() or w == 0 or h == 0 or path.len == 0) return false;
        var t = wallpaper.loadCached(d.shell.gpa, path, w, h) orelse return false;
        defer {
            t.deinit(d.shell.gpa);
            memory.trimHeap();
        }
        var fb: ?wallpaper.Tiles = null;
        defer if (fb) |*x| x.deinit(d.shell.gpa);
        const src = if (uploadTileSet(ui, d.current.set, &t)) &t else blk: {
            if (!t.bc7) return false;
            fb = wallpaper.decodeFileRgba(d.shell.gpa, path, w, h) catch return false;
            if (!uploadTileSet(ui, d.current.set, &(fb.?))) return false;
            break :blk &(fb.?);
        };
        const serial = d.current.serial;
        d.current = layerFromTiles(d.current.set, src);
        d.current.serial = serial;
        d.applyPaletteIfChanged(src.pal);
        return true;
    }

    fn drawWallpaper(d: *Desktop, ui: *Ui) void {
        if (d.isDynamic()) {
            d.last_canvas = ui.canvas;
            if (d.decoded) |*t| {
                t.deinit(d.shell.gpa);
                d.decoded = null;
            }
            if (d.current.kind != .none or d.previous != null or d.pending != null) {
                d.current = .{};
                d.previous = null;
                d.pending = null;
                d.trim = 1;
            }
            return;
        }
        const size: [2]u32 = .{ @intFromFloat(@round(ui.width * ui.scale)), @intFromFloat(@round(ui.height * ui.scale)) };
        const reopened = d.last_canvas != null and d.last_canvas != ui.canvas;
        d.last_canvas = ui.canvas;
        ui.gradient(ui.bounds(), 0, 160, &.{
            .{ .color = theme.rgb(0x1E2530, 1), .position = 0 },
            .{ .color = theme.rgb(0x2A2433, 1), .position = 1 },
        });
        if (reopened and d.current.kind == .tiles) {
            var b0: [32]u8 = undefined;
            if (ui.canvas.atlas.pictureSize(tileKey(&b0, d.current.set, 0)) == null) {
                const path: []const u8 = if (d.job.path.len > 0) d.job.path else switch (d.shared.source) {
                    .path => |p| p,
                    else => "",
                };
                const cw = if (d.current.width > 0) d.current.width else size[0];
                const ch = if (d.current.height > 0) d.current.height else size[1];
                if (!d.restoreCurrentFromCache(ui, path, cw, ch)) d.req_gen = 0;
            }
        }
        if (size[0] > 0 and size[1] > 0 and (d.req_gen != d.shared.source_gen or d.req_size[0] != size[0] or d.req_size[1] != size[1])) d.request(size);
        d.uploadDecoded(ui);
        if (d.pending) |p| {
            var ready = true;
            for (0..p.count()) |i| {
                var b: [32]u8 = undefined;
                if (ui.canvas.pictureUse(tileKey(&b, p.set, i)) == null) ready = false;
            }
            if (ready) d.startFade(p) else ui.retry = true;
        }
        if (d.previous) |p| drawLayer(ui, p);
        drawLayer(ui, d.current);
    }

    fn idleBusy(d: *const Desktop) bool {
        return d.press != null or d.dragging or d.rubber != null or d.edit != null or
            d.shared.menu.isOpen();
    }

    fn canSuspendHidden(d: *const Desktop) bool {
        return d.isDynamic() and !d.hasDynamicOverlay() and !d.idleBusy() and d.trim == 0;
    }

    fn armFreezeIfIdle(d: *Desktop) void {
        if (d.canSuspendHidden() and !d.freeze_timer.armed and d.surface.canvas != null) {
            d.freeze_timer.after(600);
        }
    }

    pub fn tick(d: *Desktop) void {
        if (d.surface.case == .none) d.surface.case = .tick;
        d.surface.invalidate();
    }
};

fn parsePositions(d: *Desktop, text: []const u8) void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.startsWith(u8, line, "# size ")) {
            d.size_mode = std.meta.stringToEnum(SizeMode, line[7..]) orelse .medium;
        } else if (std.mem.startsWith(u8, line, "# sort ")) {
            d.sort = std.meta.stringToEnum(SortMode, line[7..]) orelse .name;
        }
        if (line.len == 0 or line[0] == '#') continue;
        var parts = std.mem.splitScalar(u8, line, '\t');
        const row = std.fmt.parseInt(u16, parts.next() orelse continue, 10) catch continue;
        const col = std.fmt.parseInt(u16, parts.next() orelse continue, 10) catch continue;
        const name = parts.rest();
        if (name.len > 0) d.setPosition(name, .{ col, row });
    }
}

const SortContext = struct {
    entries: []const Entry,
    mode: SortMode,
    fn less(ctx: SortContext, a: u32, b: u32) bool {
        const x = ctx.entries[a];
        const y = ctx.entries[b];
        const xd = x.kind == .dir;
        const yd = y.kind == .dir;
        if (xd != yd) return xd;
        switch (ctx.mode) {
            .name => {},
            .mtime => if (x.mtime != y.mtime) return x.mtime > y.mtime,
            .size => if (x.size != y.size) return x.size > y.size,
        }
        return std.mem.lessThan(u8, x.label, y.label);
    }
};

fn desktopOf(context: *anyopaque) *Desktop {
    return @ptrCast(@alignCast(context));
}

fn onDecoded(context: *anyopaque) void {
    const d = desktopOf(context);
    d.freeze_timer.cancel();
    var t = d.job.take();
    d.decode_ms = d.job.ms;
    if (d.isDynamic()) {
        d.job_again = false;
        if (t) |*x| x.deinit(d.shell.gpa);
        return;
    }
    if (d.job_again) {
        d.job_again = false;
        if (t) |*x| x.deinit(d.shell.gpa);
        d.req_gen = 0;
    } else if (t) |x| {
        d.applyPaletteIfChanged(x.pal);
        if (d.decoded) |*old| old.deinit(d.shell.gpa);
        d.decoded = x;
    } else std.debug.print("calico-shell: the wallpaper {s} could not be decoded\n", .{d.job.path});
    d.surface.invalidate();
}

fn onFadeEnd(context: *anyopaque) void {
    const d = desktopOf(context);
    if (d.previous == null) return;
    d.previous = null;
    d.trim = 1;
    d.surface.invalidate();
}

fn onFreeze(context: *anyopaque) void {
    const d = desktopOf(context);
    if (d.surface.canvas == null or !d.canSuspendHidden()) return;
    if (d.surface.dirty or d.surface.more or d.surface.waiting) return d.freeze_timer.after(600);
    d.surface.suspendHidden();
}

pub fn onMenu(context: *anyopaque, id: u32) void {
    const d = desktopOf(context);
    switch (id) {
        1 => d.createNewItem(i18n.t("surfaces.common.new_folder"), "", true),
        51 => d.createNewItem(i18n.t("surfaces.desktop.default_text"), ".txt", false),
        52 => d.createNewItem(i18n.t("surfaces.desktop.default_note"), ".md", false),
        2 => d.openTerminal(false),
        4 => {
            d.shared.scan();
            d.shared.readSource();
            d.shared.invalidateAll();
        },
        5 => d.pasteClipboard(),
        6 => d.shell.clipboard_ui.open(d.output),
        7 => d.openDesktopFolder(),
        8 => _ = live_config.openSettingsPage("displays"),
        9 => _ = live_config.openSettingsPage("appearance"),
        14 => _ = live_config.openSettings(),
        desktop_menu.id_taskmgr => _ = taskmgr.open(d.shell, d.output),
        15, desktop_menu.id_widget_edit => d.shell.edit_mode.open(d.output),
        desktop_menu.id_widget_settings => _ = live_config.openSettingsPage("plugins"),
        desktop_menu.id_widget_disable, desktop_menu.id_widget_remove => desktop_menu.runWidget(d, id),
        11...13 => {
            d.sort = @fromBackingInt(@intCast(id - 11));
            d.autoArrange();
        },
        21...23 => {
            d.size_mode = @fromBackingInt(@intCast(id - 21));
            d.autoArrange();
        },
        24 => d.toggleShowIcons(),
        25 => d.autoArrange(),
        31 => d.openSelected(),
        32, 33 => for (d.placed.items) |p| {
            const e = d.entryOf(p);
            if (!d.isSelected(e.name)) continue;
            if (id == 32) d.showInFiles(e) else d.startEdit(e.name);
            break;
        },
        34 => d.trashSelected(),
        35 => d.copySelection(.cut),
        36 => d.copySelection(.copy),
        37 => d.copySelection(.paths),
        38 => d.duplicateSelected(),
        39 => d.openTerminal(true),
        40 => desktop_menu.runSelected(d),
        desktop_menu.id_user...desktop_menu.id_user + 9 => desktop_menu.runUser(d, id),
        else => {},
    }
    d.surface.invalidate();
    d.armFreezeIfIdle();
}

/// Placeholder of "change wallpaper" (the center wallpaper page comes
/// later): the next image in the directory of the current one.
fn nextWallpaper(sh: *Shared) void {
    var tmp: std.heap.ArenaAllocator = .init(sh.gpa);
    defer tmp.deinit();
    const current = switch (sh.source) {
        .path => |p| p,
        else => "/run/current-system/sw/share/backgrounds/cosmic/-",
    };
    const next = wallpaper.nextImage(tmp.allocator(), current) orelse return;
    setWallpaper(sh, next);
}

fn setWallpaper(sh: *Shared, path: []const u8) void {
    var tmp: std.heap.ArenaAllocator = .init(sh.gpa);
    defer tmp.deinit();
    if (sh.shell.config.current.desktop.dynamic_wallpaper) {
        sh.shell.config.current.desktop.dynamic_wallpaper = false;
        _ = sh.shell.config.save("desktop", "dynamic_wallpaper", "false");
        sh.syncDynamicWallpaper(sh.shell.config.current.desktop, false);
    }
    if (!wallpaper.store(
        tmp.allocator(),
        path,
    )) std.debug.print("calico-shell: the wallpaper setting was not written\n", .{});
    sh.setSource(.{ .path = path });
}

fn ctrlHeld(shell: *Shell) bool {
    const st = shell.xkb_state orelse return false;
    return c.xkb_state_mod_name_is_active(st, c.XKB_MOD_NAME_CTRL, c.XKB_STATE_MODS_EFFECTIVE) > 0;
}

// --- drawing -------------------------------------------------------------------

fn wrapLabel(ui: *Ui, p: *Placed, text: []const u8, w: f32, size: f32) void {
    if (p.wrap_font == size) return;
    p.wrap_font = size;
    desktop_icons.wrapLine(ui, text, w, size, &p.split, &p.line2, &p.line2_len);
}

fn drawItem(d: *Desktop, ui: *Ui, i: usize, offset: [2]f32, ghost: bool) void {
    const g = d.grid;
    const p = &d.placed.items[i];
    const e = d.entryOf(p.*);
    var cell = g.cell(p.col, p.row);
    cell.x += offset[0];
    cell.y += offset[1];
    const id = id_icon + @as(u32, @intCast(i));
    const sel = d.isSelected(e.name);
    // The box ends below the last label line, so a one-line label does not
    // leave an empty band at the bottom.
    wrapLabel(ui, p, e.label, g.labelRect(cell).w, g.font);
    var item = g.itemRect(cell);
    if (p.line2_len == 0) item.h -= g.line();
    if (!ghost) {
        if (sel) {
            const bg = theme.rgb(0xFFFFFF, 0.16);
            const ed = theme.rgb(0xFFFFFF, 0.22);
            ui.boxEdge(0, item, theme.r_s, bg, ed);
        } else if (ui.hover == id and !d.dragging) {
            ui.box(0, item, theme.r_s, theme.rgb(0xFFFFFF, 0.08));
        }
        ui.hit(item, id);
    }
    const icon_r = g.iconRect(cell);
    const iset = d.shell.config.current.desktop.icon_set.slice();
    switch (e.kind) {
        .dir => {
            const custom = desktop_icons.drawCustomSetIcon(
                d.shell.gpa,
                ui,
                iset,
                true,
                e.name,
                icon_r,
            );
            if (!custom and !d.shell.icons.drawSystemFolder(ui, icon_r, e.label)) {
                desktop_icons.drawFolderIcon(ui, icon_r);
            }
        },
        .file => {
            const custom = desktop_icons.drawCustomSetIcon(
                d.shell.gpa,
                ui,
                iset,
                false,
                e.name,
                icon_r,
            );
            if (!custom and !d.shell.icons.drawSystemFile(ui, e.name, icon_r, e.label)) {
                desktop_icons.drawFileIcon(ui, icon_r, e.name);
            }
        },
        .app => {
            const ic = if (e.icon.len > 0) e.icon else "application-x-executable";
            d.shell.icons.draw(ui, ic, icon_r, e.label);
        },
    }
    const lr = g.labelRect(cell);
    const lh = g.line();
    if (d.edit) |ed| if (!ghost and std.mem.eql(u8, ed.name[0..ed.name_len], e.name)) {
        const text = ed.text[0..ed.len];
        const tw = @min(ui.textWidth(text, g.font, .medium) + 14, g.cw + 40);
        const field: Rect = .{ .x = cell.x + (g.cw - tw) / 2, .y = lr.y - 2, .w = tw, .h = lh + 6 };
        ui.boxEdge(0, field, theme.r_xs, theme.rgb(0xFFFFFF, 0.94), theme.accent);
        const shown = ui.fit(text, field.w - 12, g.font, .medium);
        const cw = ui.textWidth(shown, g.font, .medium);
        const caret_x = field.x + (field.w + cw) / 2 + 1;
        const txt_r = ui_mod.insetXY(field, 6, 0);
        ui.label(txt_r, shown, g.font, theme.rgb(0x1B1B1B, 1), .medium, .center);
        const caret: Rect = .{
            .x = @min(caret_x, field.x + field.w - 4),
            .y = field.y + 4,
            .w = 1.5,
            .h = field.h - 8,
        };
        ui.box(0, caret, 0, theme.rgb(0x3B6FD8, 1));
        return;
    };
    wrapLabel(ui, p, e.label, lr.w, g.font);
    const first = e.label[0..p.split];
    if (sel and !ghost) {
        const w1 = @min(ui.textWidth(first, g.font, .medium), lr.w) + 8;
        const sr: Rect = .{ .x = lr.x + (lr.w - w1) / 2, .y = lr.y - 1, .w = w1, .h = lh + 2 };
        ui.box(0, sr, theme.r_xs, theme.rgb(0x3B6FD8, 0.85));
    }
    const r1: Rect = .{ .x = lr.x, .y = lr.y, .w = lr.w, .h = lh };
    desktop_icons.drawLabel(ui, r1, first, g.font);
    if (p.line2_len > 0) {
        const r2: Rect = .{ .x = lr.x, .y = lr.y + lh, .w = lr.w, .h = lh };
        desktop_icons.drawLabel(ui, r2, p.line2[0..p.line2_len], g.font);
    }
}

fn build(context: *anyopaque, ui: *Ui) void {
    const d = desktopOf(context);
    ui.has_backdrop = !d.isDynamic();
    d.drawWallpaper(ui);
    if (d.shared.primary == d) widgets_desk.drawAll(&d.wstate, d.shell, ui);
    if (d.icons_on) {
        d.ensureLayout();
        const delta: [2]f32 = if (d.press) |p| .{ d.pointer[0] - p.at[0], d.pointer[1] - p.at[1] } else .{ 0, 0 };
        for (0..d.placed.items.len) |i| {
            const entry = d.entryOf(d.placed.items[i]);
            const moving = d.dragging and d.isSelected(entry.name);
            const cut_ghost = d.shell.clipboard.isCutPath(entry.path);
            if (moving or cut_ghost) {
                ui.push(ui_mod.tag("desk.src", @intCast(i)), .{ .alpha = if (moving) 0.4 else 0.52 });
                drawItem(d, ui, i, .{ 0, 0 }, false);
                ui.pop();
            } else drawItem(d, ui, i, .{ 0, 0 }, false);
        }
        if (d.dragging) {
            ui.push(ui_mod.tag("desk.drag", 0), .{ .alpha = 0.85 });
            for (d.placed.items, 0..) |p, i| if (d.isSelected(d.entryOf(p).name)) drawItem(d, ui, i, delta, true);
            ui.pop();
        }
        if (d.rubber) |r| ui.boxEdge(0, r, 2, theme.rgb(0x6E9BF0, 0.18), theme.rgb(0x8FB3F5, 0.75));
    }
    // Free the picture blocks of the old wallpaper one rebuild after it
    // was last drawn (blocks in use by this rebuild stay).
    if (d.trim == 1) {
        d.trim = 2;
        ui.retry = true;
    } else if (d.trim == 2 and d.pending == null and d.decoded == null) {
        d.trim = 0;
        ui.canvas.pictureTrim(0);
        memory.trimHeap();
    }
    if (d.canSuspendHidden() and !ui.retry and d.surface.canvas != null) {
        if (!d.freeze_timer.armed) d.freeze_timer.after(600);
    } else {
        d.freeze_timer.cancel();
    }
}

fn rubberRect(a: [2]f32, b: [2]f32) Rect {
    return .{ .x = @min(a[0], b[0]), .y = @min(a[1], b[1]), .w = @abs(a[0] - b[0]), .h = @abs(a[1] - b[1]) };
}

fn overlaps(a: Rect, b: Rect) bool {
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h;
}

fn iconOf(d: *const Desktop, id: u32) ?usize {
    if (id < id_icon) return null;
    const i = id - id_icon;
    return if (i < d.placed.items.len) i else null;
}

fn pressed(d: *Desktop, s: *Surface, p: anytype) void {
    const gpa = d.shell.gpa;
    d.pointer = p.at;
    const icon = iconOf(d, p.id);
    const was_edit = d.edit != null;
    const had_sel = d.selected.count() > 0;
    if (was_edit) d.commitEdit();
    if (d.shared.menu.isOpen()) d.shared.menu.close();
    const ctrl = ctrlHeld(d.shell);
    d.press = .{ .button = p.button, .at = p.at, .icon = icon, .ctrl = ctrl };
    var changed = was_edit;
    switch (p.button) {
        .left => {
            changed = true;
            if (icon) |i| {
                const name = d.entryOf(d.placed.items[i]).name;
                const now = loop_mod.nowNs();
                if (d.last_click) |lc| if (lc.icon == i and now - lc.ns < double_click_ns and
                    !ctrl)
                {
                    d.last_click = null;
                    d.press = null;
                    d.selectOnly(name);
                    d.openSelected();
                    s.invalidate();
                    d.armFreezeIfIdle();
                    return;
                };
                d.last_click = .{ .icon = i, .ns = now };
                if (ctrl) {
                    d.select(name, !d.isSelected(name));
                } else if (!d.isSelected(name)) d.selectOnly(name);
            } else {
                d.last_click = null;
                if (!ctrl) d.clearSelection();
                d.rubber_base.clearRetainingCapacity();
                for (d.placed.items) |pl| {
                    d.rubber_base.append(gpa, d.isSelected(d.entryOf(pl).name)) catch {};
                }
            }
        },
        .right => if (icon) |i| {
            const name = d.entryOf(d.placed.items[i]).name;
            if (!d.isSelected(name)) {
                d.selectOnly(name);
                changed = true;
            }
        } else if (!ctrl and had_sel) {
            d.clearSelection();
            changed = true;
        },
        else => {},
    }
    if (changed) s.invalidate();
}

fn moved(d: *Desktop, s: *Surface, at: [2]f32) void {
    d.pointer = at;
    const p = &(d.press orelse return);
    if (p.button != .left) return;
    if (!p.moved and @abs(at[0] - p.at[0]) + @abs(at[1] - p.at[1]) < drag_start) return;
    p.moved = true;
    if (p.icon) |i| {
        if (d.isSelected(d.entryOf(d.placed.items[i]).name)) d.dragging = true;
    } else if (d.icons_on and d.rubber_base.items.len == d.placed.items.len) {
        const r = rubberRect(p.at, at);
        d.rubber = r;
        for (d.placed.items, 0..) |pl, k| {
            const inside = overlaps(r, d.grid.itemRect(d.grid.cell(pl.col, pl.row)));
            const on = if (p.ctrl) d.rubber_base.items[k] != inside else inside;
            d.select(d.entryOf(pl).name, on);
        }
    }
    s.invalidate();
}

fn released(d: *Desktop, s: *Surface, r: anytype) void {
    d.pointer = r.at;
    const p = d.press orelse return;
    d.press = null;
    switch (r.button) {
        .left => {
            if (!d.dragging and !p.moved and widgets_desk.handleClick(&d.wstate, d.shell, r.id)) {
                d.rubber = null;
                s.invalidate();
                d.armFreezeIfIdle();
                return;
            }
            if (d.dragging) {
                d.dragging = false;
                d.drop(.{ r.at[0] - p.at[0], r.at[1] - p.at[1] });
            } else if (p.icon) |i| if (!p.moved and !p.ctrl) {
                d.selectOnly(d.entryOf(d.placed.items[i]).name);
            };
            d.rubber = null;
        },
        .right => {
            if (p.icon == null and d.shared.primary == d) {
                const w: f32 = @floatFromInt(d.surface.width);
                const h: f32 = @floatFromInt(d.surface.height);
                if (widgets_desk.pluginWidgetAt(d.shell, r.at, w, h)) |i|
                    return desktop_menu.openWidgetMenu(d, r.at, i);
            }
            return d.openMenu(r.at, p.icon != null);
        },
        else => {},
    }
    s.invalidate();
    d.armFreezeIfIdle();
}

fn keyed(d: *Desktop, s: *Surface, k: anytype) void {
    defer {
        s.invalidate();
        d.armFreezeIfIdle();
    }
    if (d.edit) |*ed| {
        switch (k.sym) {
            0xff1b => d.edit = null,
            0xff0d, 0xff8d => d.commitEdit(),
            0xff08 => ed.len = files.popUtf8(&ed.text, ed.len),
            else => if (!k.ctrl and k.text.len > 0 and k.text[0] >= 0x20 and k.text[0] != 0x7f and ed.len + k.text.len <= ed.text.len) {
                @memcpy(ed.text[ed.len..][0..k.text.len], k.text);
                ed.len += k.text.len;
            },
        }
        return;
    }
    switch (k.sym) {
        0xff1b => d.clearSelection(),
        0xff0d, 0xff8d => d.openSelected(),
        0xffff => d.trashSelected(),
        0xffbf => if (d.selected.count() == 1) {
            var it = d.selected.keyIterator();
            if (it.next()) |name| d.startEdit(name.*);
        },
        0xffc2 => { // F5 refresh
            d.shared.scan();
            d.shared.readSource();
            d.shared.invalidateAll();
        },
        else => if (k.ctrl) switch (k.sym) {
            'a', 'A' => for (d.placed.items) |pl| d.select(d.entryOf(pl).name, true),
            'c', 'C' => d.copySelection(if (k.shift) .paths else .copy),
            'x', 'X' => d.copySelection(.cut),
            'v', 'V' => d.pasteClipboard(),
            else => {},
        },
    }
}

fn event(context: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const d = desktopOf(context);
    switch (ev) {
        .press => |p| {
            d.freeze_timer.cancel();
            pressed(d, s, p);
        },
        .motion => |at| moved(d, s, at),
        .release => |r| released(d, s, r),
        .key => |k| {
            d.freeze_timer.cancel();
            keyed(d, s, k);
        },
        .leave => d.armFreezeIfIdle(),
        .closed => d.destroy(),
        else => {},
    }
}

// --- shell interface -------------------------------------------------------------

/// Free every desktop and the shared state (shell exit).
/// A new [desktop] section of shell.toml: icons on the primary desktop,
/// icon size, sort and dynamic video wallpaper.
/// The enabled plugins changed (services/plugins.zig): check the provider.
pub fn providerChanged(sh: *Shared) void {
    sh.syncDynamicWallpaper(sh.shell.config.current.desktop, false);
}

pub fn applyConfig(shell: *Shell, cfg: config.Config.Desktop) void {
    const sh = shell.desk orelse return;
    sh.syncDynamicWallpaper(cfg, false);
    var it = sh.eachDesktop();
    while (it.next()) |d| {
        const on = cfg.icons and sh.primary == d;
        if (on != d.icons_on) {
            d.icons_on = on;
            if (on) d.load() else d.placed.clearRetainingCapacity();
            d.clearSelection();
            d.layout_dirty = true;
            d.surface.invalidate();
        }
        d.applyChoices(cfg);
    }
}

pub fn deinitAll(shell: *Shell) void {
    for (&shell.outputs) |*o| if (o.used) if (o.desktop) |d| d.destroy();
    if (shell.desk) |sh| sh.destroy();
    shell.desk = null;
}

/// Control commands: "wallpaper [PATH|next]" and
/// "desktop [state|rescan|size large|medium|small|sort name|mtime|size]".
pub fn onDndTarget(ctx: *anyopaque, wl_surf: *c.struct_wl_surface) bool {
    const sh_shell: *Shell = @ptrCast(@alignCast(ctx));
    const sh = sh_shell.desk orelse return false;
    var it = sh.eachDesktop();
    while (it.next()) |d| if (d.surface.surface == wl_surf and d.icons_on) return true;
    return false;
}

pub fn onDndDrop(
    ctx: *anyopaque,
    wl_surf: *c.struct_wl_surface,
    x: f32,
    y: f32,
    raw: []const u8,
) void {
    const sh_shell: *Shell = @ptrCast(@alignCast(ctx));
    const sh = sh_shell.desk orelse return;
    var it = sh.eachDesktop();
    while (it.next()) |d| {
        if (d.surface.surface != wl_surf) continue;
        var tmp: std.heap.ArenaAllocator = .init(sh.gpa);
        defer tmp.deinit();
        var is_cut = false;
        const paths = clip_mod.parseFileList(tmp.allocator(), raw, &is_cut);
        _ = d.dropPaths(paths, is_cut, .{ x, y }, null);
        return;
    }
}

fn errW(w: *std.Io.Writer, msg: []const u8) void {
    w.print("error: {s}\n", .{msg}) catch {};
}

pub fn command(shell: *Shell, verb: []const u8, rest: []const u8, w: *std.Io.Writer) void {
    const eql = std.mem.eql;
    const sh = shell.desk orelse return errW(w, "no desktop");
    if (eql(u8, verb, "wallpaper")) {
        if (rest.len == 0 or eql(u8, rest, "state")) {
            switch (sh.source) {
                .none => w.writeAll("none\n") catch {},
                .color => |rgb| w.print("color {d:.3} {d:.3} {d:.3}\n", .{
                    rgb[0], rgb[1], rgb[2],
                }) catch {},
                .path => |p| w.print("{s}\n", .{p}) catch {},
            }
        } else if (eql(u8, rest, "next")) {
            nextWallpaper(sh);
            w.writeAll("ok\n") catch {};
        } else if (eql(u8, rest, "clear") or eql(u8, rest, "none")) {
            sh.source = .none;
            sh.source_gen +%= 1;
            var dit = sh.eachDesktop();
            while (dit.next()) |d| d.clearWallpaperState();
            sh.invalidateAll();
            w.writeAll("ok\n") catch {};
        } else {
            const p = if (std.mem.startsWith(u8, rest, "set "))
                std.mem.trim(u8, rest[4..], " ")
            else
                rest;
            var b: [std.fs.max_path_bytes]u8 = undefined;
            const z = std.fmt.bufPrintSentinel(&b, "{s}", .{p}, 0) catch
                return errW(w, "path too long");
            if (p.len == 0 or p[0] != '/' or !files.exists(z))
                return errW(w, "give the absolute path of an image");
            setWallpaper(sh, p);
            w.writeAll("ok\n") catch {};
        }
        return;
    }
    var words = std.mem.tokenizeScalar(u8, rest, ' ');
    const sub = words.next() orelse "state";
    const arg = words.next() orelse "";
    var it = sh.eachDesktop();
    if (eql(u8, sub, "rescan") or eql(u8, sub, "refresh")) {
        sh.scan();
        sh.invalidateAll();
    } else if (eql(u8, sub, "list")) {
        for (sh.entries.items) |e| w.print("{s}\t{s}\n", .{ @tagName(e.kind), e.name }) catch {};
        return;
    } else if (eql(u8, sub, "size") or eql(u8, sub, "icon-size")) {
        const mode = std.meta.stringToEnum(SizeMode, arg) orelse .medium;
        while (it.next()) |d| {
            d.size_mode = mode;
            d.autoArrange();
        }
    } else if (eql(u8, sub, "toggle-icons")) {
        const next = !shell.config.current.desktop.icons;
        shell.config.setKey("desktop", "icons", if (next) "true" else "false");
    } else if (eql(u8, sub, "sort")) {
        const mode = std.meta.stringToEnum(SortMode, arg) orelse .name;
        while (it.next()) |d| {
            d.sort = mode;
            d.autoArrange();
        }
    } else if (eql(u8, sub, "clean-up")) {
        if (sh.primary) |d| d.autoArrange();
    } else if (eql(u8, sub, "new-folder") or eql(u8, sub, "new-file")) {
        const d = sh.primary orelse return errW(w, "no primary desktop");
        const is_dir = eql(u8, sub, "new-folder");
        const full_name = std.mem.trim(u8, rest[sub.len..], " ");
        if (full_name.len == 0) {
            d.createNewItem(
                if (is_dir)
                    i18n.t("surfaces.common.new_folder")
                else
                    i18n.t("surfaces.desktop.default_text"),
                if (is_dir) "" else ".txt",
                is_dir,
            );
        } else {
            const dir = sh.dir orelse return errW(w, "no desktop dir");
            var pb: [std.fs.max_path_bytes]u8 = undefined;
            const path = clip_mod.uniqueDestPath(&pb, dir, full_name, is_dir) orelse
                return errW(w, "cannot pick item name");
            if (is_dir) {
                if (linux.errno(linux.mkdir(path.ptr, 0o755)) != .SUCCESS)
                    return errW(w, "mkdir failed");
            } else {
                const rc = linux.open(path.ptr, .{
                    .ACCMODE = .WRONLY,
                    .CREAT = true,
                    .EXCL = true,
                    .CLOEXEC = true,
                }, 0o644);
                if (linux.errno(rc) != .SUCCESS) return errW(w, "create file failed");
                _ = linux.close(@intCast(rc));
            }
            d.selectOnly(std.fs.path.basename(path));
            sh.scan();
            sh.invalidateAll();
        }
    } else if (eql(u8, sub, "paste")) {
        if (sh.primary) |d| d.pasteClipboard();
    } else if (eql(u8, sub, "copy") or eql(u8, sub, "cut")) {
        if (sh.primary) |d| {
            const nm = std.mem.trim(u8, rest[sub.len..], " ");
            if (nm.len > 0) d.selectOnly(nm);
            d.copySelection(if (eql(u8, sub, "cut")) .cut else .copy);
        }
    } else if (eql(u8, sub, "clear-selection")) {
        if (sh.primary) |d| {
            d.clearSelection();
            d.surface.invalidate();
        }
    } else if (eql(u8, sub, "drop")) {
        const d = sh.primary orelse return errW(w, "no primary desktop");
        if (arg.len == 0) return errW(w, "usage: desktop drop <path> [col row]");
        const col = if (words.next()) |s| std.fmt.parseInt(u16, s, 10) catch null else null;
        const row = if (words.next()) |s| std.fmt.parseInt(u16, s, 10) catch null else null;
        const cell: ?[2]u16 = if (col != null and row != null) .{ col.?, row.? } else null;
        if (d.dropPaths(&.{arg}, false, null, cell) == 0) return errW(w, "drop failed");
    } else if (eql(u8, sub, "select")) {
        if (sh.primary) |d| {
            const nm = std.mem.trim(u8, rest[sub.len..], " ");
            if (nm.len == 0 or eql(u8, nm, "none")) d.clearSelection() else d.selectOnly(nm);
            d.surface.invalidate();
        }
    } else if (eql(u8, sub, "duplicate")) {
        if (sh.primary) |d| {
            const nm = std.mem.trim(u8, rest[sub.len..], " ");
            if (nm.len > 0) d.selectOnly(nm);
            d.duplicateSelected();
        }
    } else if (eql(u8, sub, "rename")) {
        const d = sh.primary orelse return;
        const next_nm = std.mem.trim(u8, words.rest(), " ");
        if (arg.len == 0 or next_nm.len == 0)
            return errW(w, "usage: desktop rename <old> <new>");
        if (!d.renameItem(arg, next_nm)) return errW(w, "rename failed");
    } else if (eql(u8, sub, "trash") or eql(u8, sub, "delete")) {
        if (sh.primary) |d| {
            const nm = std.mem.trim(u8, rest[sub.len..], " ");
            if (nm.len > 0) d.selectOnly(nm);
            d.trashSelected();
        }
    } else if (eql(u8, sub, "state")) {
        w.print("desktop dir={s} entries={d} menu={} widgets={d}\n", .{
            if (sh.dir) |dd| dd else "-",
            sh.entries.items.len,
            sh.menu.isOpen(),
            if (shell.config.current.widgets.enabled) shell.config.current.widgetList().n else 0,
        }) catch {};
        while (it.next()) |d| {
            const sf = d.surface;
            w.print("surface waiting={} more={} dirty={} retry={} canvas={} pending_tiles={d}\n", .{ sf.waiting, sf.more, sf.dirty, sf.retry, sf.canvas != null, if (d.pending) |p| p.count() else 0 }) catch {};
            w.print("desktop output={s} size={d}x{d} icons={} placed={d} selected={d} size_mode={s} sort={s} wallpaper={s} tiles={d} fading={} pending={} decoding={} decode_ms={d} editing={}\n", .{
                d.output.nameText(),      d.surface.width,   d.surface.height,   d.icons_on,        d.placed.items.len, d.selected.count(), @tagName(d.size_mode), @tagName(d.sort),
                @tagName(d.current.kind), d.current.count(), d.previous != null, d.pending != null, d.job.busy(),       d.decode_ms,        d.edit != null,
            }) catch {};
            for (d.placed.items) |p| {
                const e = d.entryOf(p);
                const r = d.grid.itemRect(d.grid.cell(p.col, p.row));
                w.print("icon {d:.0},{d:.0},{d:.0},{d:.0} cell={d},{d} sel={} icon={s} name={s}\n", .{ r.x, r.y, r.w, r.h, p.col, p.row, d.isSelected(e.name), if (e.icon.len > 0) e.icon else "-", e.name }) catch {};
            }
        }
        return;
    } else {
        w.print("unknown desktop command: {s}\n", .{rest}) catch {};
        return;
    }
    w.writeAll("ok\n") catch {};
}
