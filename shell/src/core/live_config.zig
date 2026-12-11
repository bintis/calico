// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The live settings of the shell (design 2.8). At start the shell reads
//! $XDG_CONFIG_HOME/calico-shell/shell.toml (no file: the defaults, the same
//! behavior as before the file existed). inotify watches the directory
//! (IN_CLOSE_WRITE, IN_MOVED_TO, IN_DELETE of "shell.toml"); the first
//! event arms a 100 ms timer, so a burst of writes gives one reload. A
//! reload parses into a new Config. On an error the old Config stays and
//! the shell posts a notification with the line number. Else only the
//! parts that changed are updated (docks, bars, desktops, notifications,
//! idle timeouts, reduce motion).
//! Command-line options win over the file (--no-dock, --lock-after,
//! --screen-off-after).
const std = @import("std");
const linux = std.os.linux;
const config = @import("config.zig");
const log_mod = @import("log.zig");
const i18n = @import("i18n.zig");
const files = @import("files.zig");
const svg_path = @import("svg_path.zig");
const loop_mod = @import("loop.zig");
const timer_mod = @import("timer.zig");
const proc = @import("proc.zig");
const report = @import("report.zig");
const theme = @import("../theme.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Bar = @import("../surfaces/bar.zig").Bar;
const Dock = @import("../surfaces/dock.zig").Dock;
const bar_dock = @import("../surfaces/bar_dock.zig");
const bar_mod = @import("../surfaces/bar.zig");
const desktop_mod = @import("../surfaces/desktop.zig");
const wallpaper = @import("../services/wallpaper.zig");
const fcitx_themes = @import("../services/fcitx_themes.zig");
const gtk_themes = @import("../services/gtk_themes.zig");
const cursor_theme = @import("../services/cursor_theme.zig");

pub const debounce_ms: u64 = 100;

pub const Live = struct {
    shell: *Shell = undefined,
    current: config.Config = .{},
    dir: [512]u8 = undefined,
    dir_len: usize = 0,
    fd: i32 = -1,
    handler: loop_mod.Handler = undefined,
    debounce: timer_mod.Timer = .{},
    seconds: timer_mod.Timer = .{},
    /// Successful loads (0: the defaults without a file).
    generation: u32 = 0,
    file_found: bool = false,
    errors: u32 = 0,
    error_line: u32 = 0,
    error_message: []const u8 = "",
    /// Monotonic time of the first change event of the pending reload.
    event_ns: u64 = 0,
    /// Time from the first change event to the end of the last apply.
    apply_delay_us: u64 = 0,
    applied_realtime_ms: i64 = 0,

    /// Read the file and start the watch. Call before the lock and the
    /// surfaces start (they read current). Never fails: without a file or
    /// without inotify the shell runs with the defaults.
    pub fn init(l: *Live, shell: *Shell) void {
        l.* = .{ .shell = shell };
        var tmp: std.heap.ArenaAllocator = .init(shell.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        if (files.baseDir(a, "XDG_CONFIG_HOME", ".config")) |base| {
            const dir = std.fmt.bufPrint(&l.dir, "{s}/{s}", .{ base, config.dir_name }) catch "";
            l.dir_len = dir.len;
        }
        l.debounce.init(&shell.loop, l, onDebounce) catch {};
        l.seconds.init(&shell.loop, l, onSecond) catch {};
        l.watch();
        if (l.load()) |cfg| {
            l.current = cfg;
        }
        l.startValues();
    }

    pub fn deinit(l: *Live) void {
        const loop = &l.shell.loop;
        l.debounce.deinit(loop);
        l.seconds.deinit(loop);
        if (l.fd >= 0) {
            loop.remove(l.fd);
            _ = linux.close(l.fd);
            l.fd = -1;
        }
    }

    fn dirText(l: *const Live) []const u8 {
        return l.dir[0..l.dir_len];
    }

    pub fn path(l: *const Live, buffer: []u8) ?[:0]const u8 {
        if (l.dir_len == 0) return null;
        return std.fmt.bufPrintSentinel(buffer, "{s}/{s}", .{ l.dirText(), config.file_name }, 0) catch null;
    }

    fn watch(l: *Live) void {
        if (l.dir_len == 0) return;
        // The directory must exist to be watched (mode 0700, no file in it).
        if (!files.makePath(l.dirText())) return;
        const rc = linux.inotify_init1(linux.IN.CLOEXEC | linux.IN.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) return;
        l.fd = @intCast(rc);
        var buffer: [520]u8 = undefined;
        const dir = std.fmt.bufPrintSentinel(&buffer, "{s}", .{l.dirText()}, 0) catch return;
        const mask = linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.DELETE | linux.IN.MOVED_FROM;
        if (linux.errno(linux.inotify_add_watch(l.fd, dir.ptr, mask)) != .SUCCESS) {
            _ = linux.close(l.fd);
            l.fd = -1;
            return;
        }
        l.handler = .{ .context = l, .ready = onInotify };
        l.shell.loop.add(l.fd, linux.EPOLL.IN, &l.handler) catch {
            _ = linux.close(l.fd);
            l.fd = -1;
        };
    }

    /// Read and parse the file. Null on a parse error (then a notification
    /// is posted and the caller keeps its Config).
    fn load(l: *Live) ?config.Config {
        var tmp: std.heap.ArenaAllocator = .init(l.shell.gpa);
        defer tmp.deinit();
        var buffer: [600]u8 = undefined;
        const p = l.path(&buffer) orelse return .{};
        const text = files.read(tmp.allocator(), p, 1 << 20) orelse {
            l.file_found = false;
            l.error_line = 0;
            l.error_message = "";
            return .{};
        };
        l.file_found = true;
        var err: config.Error = .{};
        const cfg = config.parse(text, &err) catch {
            l.errors += 1;
            l.error_line = err.line;
            l.error_message = err.message;
            l.notifyError(err);
            return null;
        };
        l.error_line = 0;
        l.error_message = "";
        l.generation += 1;
        return cfg;
    }

    fn notifyError(l: *Live, err: config.Error) void {
        // At start the shell has not read a language from the file yet.
        // Apply the language of the current Config (the defaults at start).
        _ = i18n.apply(l.current.appearance.language);
        var buffer: [512]u8 = undefined;
        var body = i18n.print(
            &buffer,
            "services.live_config.error_body",
            .{ err.line, err.text() },
        );
        if (body.len == 0) body = i18n.t("services.live_config.error_short");
        _ = l.shell.notes.add(
            .{
                .app = i18n.t("services.apps.settings_name"),
                .summary = i18n.t("services.live_config.error_summary"),
                .body = body,
                .icon = "dialog-warning",
            },
            loop_mod.realtimeS(),
            loop_mod.nowNs(),
        ) catch {};
    }

    /// Values used before the surfaces exist (lock options, notes, motion).
    fn startValues(l: *Live) void {
        const s = l.shell;
        const cfg = l.current;
        log_mod.configure(cfg.advanced.log_enabled, cfg.advanced.log_level, cfg.advanced.log_trace);
        log_mod.writeLine(.info, "shell", "startup configuration applied");
        _ = i18n.apply(cfg.appearance.language);
        config.reduce_motion = cfg.appearance.reduce_motion;
        config.animations = cfg.appearance.animations;
        if (!s.dynamic_palette.valid) {
            if (wallpaper.loadCachedPalette(s.gpa)) |cached| s.dynamic_palette = cached;
        }
        theme.applyAppearance(cfg.appearance, s.activePalette());
        theme.applyImeScale(@floatCast(cfg.ime.scale));
        theme.bar_height = theme.effectiveBarHeight(cfg.bar.height, cfg.barFloats());
        _ = fcitx_themes.syncThemes(
            null,
            null,
            cfg.appearance.ime_skin,
            theme.is_light,
            theme.accent_hex,
            false,
        );
        gtk_themes.sync(&cfg.appearance);
        // Hyprland is not connected yet. hyprland.lua holds the cursor of the session.
        cursor_theme.apply(&cfg.appearance, null);
        _ = s.text.setFont(cfg.appearance.font_family, @floatCast(cfg.appearance.font_scale));
        s.icons.setTheme(cfg.appearance.icon_theme.slice());
        s.layout_mode = cfg.tiling.mode;
        s.tiled = cfg.tiling.mode != .float;
        s.ws_modes = cfg.tiling.ws_modes;
        if (!s.options.lock.lock_after_cli) s.options.lock.lock_after_ms = config.minutesMs(cfg.lock.lock_after_min);
        if (!s.options.lock.screen_off_cli) s.options.lock.screen_off_after_ms = config.minutesMs(cfg.lock.screen_off_after_min);
        s.notes.dnd = cfg.notifications.dnd;
        s.notes.default_timeout_ms = cfg.notifications.timeout_ms;
        s.tray.setOverride(cfg.bar.icon_override, cfg.bar.icon_override_dir.slice());
        if (needsSecondTimer(cfg)) l.armSecond();
    }

    /// Apply an in-memory Config mutation immediately (used by Edit Mode).
    pub fn applyLive(l: *Live, old: config.Config) void {
        l.apply(old, l.current);
    }

    /// Persist fields edited in Edit Mode to shell.toml atomically (and sync
    /// hyprland.lua if compositor settings changed).
    pub fn persistEditState(l: *Live, before: config.Config) void {
        const cur = l.current;
        var tmp: std.heap.ArenaAllocator = .init(l.shell.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        var path_buf: [600]u8 = undefined;
        const p = l.path(&path_buf) orelse return;
        const old_text = files.read(a, p, 1 << 20) orelse "";
        const hdr = config.file_header;
        var text: []const u8 = if (old_text.len == 0) hdr else old_text;
        _ = diffSection(a, &text, "dock", cur.dock, before.dock);
        _ = diffSection(a, &text, "bar", cur.bar, before.bar);
        // The key "layout" holds these fields. They are not keys of the file.
        for ([_][]const u8{ "custom_layout", "island_count", "slot_count" }) |k| {
            text = config.setValue(a, text, "bar", k, null) catch text;
        }
        if (!cur.bar.layoutEql(&before.bar)) {
            if (!cur.bar.custom_layout) {
                text = config.setValue(a, text, "bar", "layout", null) catch text;
            } else {
                var lbuf: [1024]u8 = undefined;
                const dsl = config.Config.Bar.formatLayout(&cur.bar, &lbuf);
                if (config.quote(a, dsl)) |lit| {
                    text = config.setValue(a, text, "bar", "layout", lit) catch text;
                } else |_| {}
            }
        }
        _ = diffSection(a, &text, "desktop", cur.desktop, before.desktop);
        _ = diffSection(a, &text, "osd", cur.osd, before.osd);
        _ = diffSection(a, &text, "switcher", cur.switcher, before.switcher);
        _ = diffSection(a, &text, "widgets", cur.widgets, before.widgets);
        if (!optEql(cur.widgets.items, before.widgets.items)) {
            if (cur.widgets.items) |*wl| {
                if (config.widgetArrayLiteral(a, wl)) |lit| {
                    text = config.setValue(a, text, "widgets", "items", lit) catch text;
                } else |_| {}
            } else text = config.setValue(a, text, "widgets", "items", null) catch text;
        }
        _ = diffSection(a, &text, "appearance", cur.appearance, before.appearance);
        const hypr_dirty = diffSection(a, &text, "hyprland", cur.hyprland, before.hyprland);
        // The page "All" of the Desktop Studio changes keys of each section.
        inline for (.{
            "notifications", "lock",      "launcher", "tiling",   "sound",
            "power",         "resources", "ime",      "advanced",
        }) |sec| _ = diffSection(a, &text, sec, @field(cur, sec), @field(before, sec));
        _ = files.makePath(l.dirText());
        _ = files.writeAtomic(p, text);
        if (hypr_dirty) l.syncHyprLua();
    }

    /// Persist a single key into shell.toml and apply live immediately.
    pub fn setKey(l: *Live, section: []const u8, key: []const u8, value: []const u8) void {
        if (l.save(section, key, value)) l.reload();
    }

    /// Reload now (also the "config reload" command).
    pub fn reload(l: *Live) void {
        const next = l.load() orelse return;
        const old = l.current;
        l.current = next;
        l.apply(old, next);
        const now = loop_mod.nowNs();
        l.apply_delay_us = if (l.event_ns != 0) (now - l.event_ns) / std.time.ns_per_us else 0;
        l.event_ns = 0;
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.REALTIME, &ts);
        l.applied_realtime_ms = @as(i64, @intCast(ts.sec)) * 1000 + @divFloor(@as(i64, @intCast(ts.nsec)), std.time.ns_per_ms);
    }

    /// Update only the parts whose values changed.
    fn apply(l: *Live, old: config.Config, new: config.Config) void {
        const s = l.shell;
        var redraw_all = false;
        // A new language changes all text, so every surface draws again.
        // The app names (Name[...] of the desktop entries) also follow the language.
        // The fonts follow it in text.setFont below (Han glyph shapes of the language).
        if (old.appearance.language != new.appearance.language and
            i18n.apply(new.appearance.language))
        {
            redraw_all = true;
            if (s.apps.loaded) {
                s.apps.reload();
                s.launcher.meta.clearRetainingCapacity();
            }
        }
        if (old.appearance.reduce_motion != new.appearance.reduce_motion or
            old.appearance.animations != new.appearance.animations)
        {
            config.reduce_motion = new.appearance.reduce_motion;
            config.animations = new.appearance.animations;
            redraw_all = true;
        }
        const appearance_visual_changed =
            old.appearance.theme != new.appearance.theme or
            old.appearance.shape != new.appearance.shape or
            old.appearance.ime_skin != new.appearance.ime_skin or
            old.appearance.accent != new.appearance.accent or
            old.appearance.wallpaper_colors != new.appearance.wallpaper_colors or
            old.appearance.glass_opacity != new.appearance.glass_opacity or
            old.appearance.glass_rim != new.appearance.glass_rim or
            old.appearance.glass_tint != new.appearance.glass_tint or
            old.appearance.custom_bg != new.appearance.custom_bg or
            old.appearance.custom_card != new.appearance.custom_card or
            old.appearance.custom_text != new.appearance.custom_text or
            old.appearance.custom_accent != new.appearance.custom_accent or
            old.appearance.custom_auto_shade != new.appearance.custom_auto_shade;
        if (appearance_visual_changed) {
            theme.applyAppearance(new.appearance, s.activePalette());
            _ = fcitx_themes.syncThemes(
                null,
                null,
                new.appearance.ime_skin,
                theme.is_light,
                theme.accent_hex,
                false,
            );
            const border_accent_changed = old.appearance.theme != new.appearance.theme or
                old.appearance.wallpaper_colors != new.appearance.wallpaper_colors or
                old.appearance.custom_accent != new.appearance.custom_accent;
            const shape_changed = old.appearance.shape != new.appearance.shape;
            const accent_border = new.hyprland.border_preset == .accent and border_accent_changed;
            if (shape_changed or accent_border) {
                l.syncHyprLua();
            }
            redraw_all = true;
        }
        // GTK color file and GTK settings. sync starts a process only for changed values.
        gtk_themes.sync(&new.appearance);
        if (!old.appearance.cursor_theme.eql(new.appearance.cursor_theme) or
            old.appearance.cursor_size != new.appearance.cursor_size)
        {
            cursor_theme.apply(&new.appearance, &s.comp);
            s.comp.call(.applyConfig, .{ l.current, false });
        }
        if (!old.appearance.icon_theme.eql(new.appearance.icon_theme)) {
            s.icons.setTheme(new.appearance.icon_theme.slice());
            for (s.surfaces.items) |sf| {
                if (sf.canvas) |cv| cv.pictureTrim(0);
            }
            redraw_all = true;
        }
        if (s.text.setFont(new.appearance.font_family, @floatCast(new.appearance.font_scale))) {
            for (s.surfaces.items) |sf| {
                if (sf.canvas) |cv| for (sf.glyphs.pages.items) |p| cv.atlas.glyphDrop(p.id);
                sf.glyphs.reset();
                sf.invalidate();
            }
            s.resetGlyphs();
            redraw_all = true;
        }
        if (redraw_all) for (s.surfaces.items) |sf| sf.invalidate();
        const want_sec = needsSecondTimer(new);
        if (want_sec != needsSecondTimer(old)) {
            if (want_sec) l.armSecond() else l.seconds.cancel();
            s.invalidateBars();
        }
        // A change of the override keys reads the override folders again.
        if (old.bar.icon_override != new.bar.icon_override or
            !old.bar.icon_override_dir.eql(new.bar.icon_override_dir))
        {
            s.tray.setOverride(new.bar.icon_override, new.bar.icon_override_dir.slice());
        }
        // Islands or a shaped body add a margin. A change of that margin changes the bar height.
        const pill_toggled = old.barFloats() != new.barFloats();
        // The place of the bar surface. Beside the Dock the place follows the Dock.
        const docks = s.options.dock;
        const bar_moved = !std.meta.eql(bar_dock.place(&old, docks), bar_dock.place(&new, docks));
        const bar_geom = old.bar.enabled != new.bar.enabled or
            bar_moved or
            old.bar.height != new.bar.height or
            pill_toggled;
        if (bar_geom) {
            theme.bar_height = theme.effectiveBarHeight(new.bar.height, new.barFloats());
            const recreate = bar_moved or
                old.bar.height != new.bar.height or
                pill_toggled;
            l.syncBars(recreate);
            s.popup.close();
            // The content of the Dock follows the place of the bar.
            s.invalidateDocks();
        } else if (!std.meta.eql(old.bar, new.bar) or
            old.resources.usage_bars != new.resources.usage_bars or
            old.resources.absolute_values != new.resources.absolute_values)
        {
            s.sysmon.absolute = new.resources.absolute_values;
            // An applet can be new in the bar: read its values now.
            bar_mod.readValues(s);
            s.invalidateBars();
        }
        const old_res = old.bar.hasSlotKind(.resources, bar_dock.on(&old, docks));
        if (old_res != new.bar.hasSlotKind(.resources, bar_dock.on(&new, docks))) {
            s.sysmon.syncActive();
        }
        if (old.resources.show_gpu != new.resources.show_gpu or
            old.resources.show_vram != new.resources.show_vram)
        {
            s.sysmon.show_gpu = new.resources.show_gpu;
            s.sysmon.show_vram = new.resources.show_vram;
            if (s.sysmon.running) s.sysmon.sample();
            if (s.popup.center.app) |ca| {
                ca.show_gpu = new.resources.show_gpu;
                ca.show_vram = new.resources.show_vram;
            }
            s.invalidateBars();
            if (s.popup.openPage() == .resources or s.popup.openPage() == .center) {
                s.popup.relayout();
            }
        }
        const od = old.dock;
        const nd = new.dock;
        // The tips and the previews use the old place and the old switches.
        if (!std.meta.eql(od, nd) or !std.meta.eql(old.bar, new.bar)) {
            s.preview.close();
            s.ws_hover.close();
        }
        if (od.enabled != nd.enabled or od.icon_size != nd.icon_size or od.position != nd.position or od.margin != nd.margin) {
            l.syncDocks(od.icon_size != nd.icon_size or od.position != nd.position or od.margin != nd.margin);
        } else if (od.autohide != nd.autohide or od.magnify != nd.magnify or
            od.style != nd.style or od.radius != nd.radius or od.opacity != nd.opacity or
            od.show_library != nd.show_library or od.collapse_apps != nd.collapse_apps or
            !optEql(od.pins, nd.pins))
        {
            s.invalidateDocks();
            // The panels of the bar beside the Dock have the look of the Dock body.
            if (bar_dock.on(&new, docks)) s.invalidateBars();
        }
        if (!std.meta.eql(old.desktop, new.desktop)) {
            if (!old.desktop.icon_set.eql(new.desktop.icon_set)) {
                @import("../surfaces/desktop_icons.zig").bumpSetGen();
            }
            desktop_mod.applyConfig(s, new.desktop);
        }
        if (old.widgets.enabled != new.widgets.enabled or
            old.widgets.opacity != new.widgets.opacity or
            old.widgets.clock_seconds != new.widgets.clock_seconds or
            !optEql(old.widgets.items, new.widgets.items))
        {
            for (&s.outputs) |*o| if (o.used) if (o.desktop) |d| d.surface.invalidate();
        }
        const on = new.notifications;
        s.notes.default_timeout_ms = on.timeout_ms;
        if (old.notifications.dnd != on.dnd and s.notes.dnd != on.dnd) {
            s.notes.toggleDnd();
            s.invalidateBars();
        }
        if (old.launcher.view != new.launcher.view) s.launcher.setView(new.launcher.view, false);
        if (!std.meta.eql(old.launcher, new.launcher)) s.launcher.configChanged();
        if (!std.meta.eql(old.switcher, new.switcher)) if (s.switcher.surface) |sf| sf.invalidate();
        if (old.tiling.mode != new.tiling.mode and s.layout_mode != new.tiling.mode) {
            s.setLayoutMode(new.tiling.mode, false);
        }
        if (!old.tiling.workspace_names.eql(new.tiling.workspace_names)) s.invalidateBars();
        if (!std.meta.eql(old.tiling.ws_modes, new.tiling.ws_modes)) {
            s.ws_modes = new.tiling.ws_modes;
            for (0..9) |wi| {
                if (old.tiling.ws_modes[wi] != new.tiling.ws_modes[wi]) {
                    const m = new.tiling.ws_modes[wi] orelse s.layout_mode;
                    const ws: i64 = @intCast(wi + 1);
                    s.comp.call(.setWorkspaceLayout, .{ ws, m, new.hyprland });
                }
            }
            s.invalidateBars();
            if (s.popup.openPage() == .tiling) if (s.popup.surface) |p| p.invalidate();
        }
        if (!std.meta.eql(old.profile, new.profile)) {
            s.invalidateBars();
            if (s.popup.surface) |p| p.invalidate();
        }
        if (!std.meta.eql(old.advanced, new.advanced)) {
            log_mod.configure(
                new.advanced.log_enabled,
                new.advanced.log_level,
                new.advanced.log_trace,
            );
            log_mod.writeLine(.info, "config", "updated advanced logging settings");
        }
        // Each [hyprland] change goes to hyprland.lua, also a manual edit of
        // shell.toml. When the settings program wrote the same file first,
        // the text is equal and Hyprland does not evaluate it again.
        if (!std.meta.eql(old.hyprland, new.hyprland))
            l.shell.comp.call(.applyConfig, .{ l.current, false });
        // Blur regions or compositor blur: every surface sends its blur again.
        if (old.hyprland.native_blur != new.hyprland.native_blur)
            for (s.surfaces.items) |sf| sf.invalidate();
        if (!std.meta.eql(old.lock, new.lock)) {
            const lock_ms = if (s.options.lock.lock_after_cli) s.lock.options.lock_after_ms else config.minutesMs(new.lock.lock_after_min);
            const off_ms = if (s.options.lock.screen_off_cli) s.lock.options.screen_off_after_ms else config.minutesMs(new.lock.screen_off_after_min);
            s.lock.setTimeouts(lock_ms, off_ms);
        }
        if (old.ime.overlay != new.ime.overlay) s.syncImeOverlay();
        if (old.ime.scale != new.ime.scale) {
            theme.applyImeScale(@floatCast(new.ime.scale));
            _ = fcitx_themes.syncThemes(
                null,
                null,
                new.appearance.ime_skin,
                theme.is_light,
                theme.accent_hex,
                false,
            );
            s.ime.scaleChanged();
        }
    }

    /// Create, remove or recreate the bars (position/height/enabled changed).
    fn syncBars(l: *Live, recreate: bool) void {
        const s = l.shell;
        const want = l.current.bar.enabled;
        for (&s.outputs) |*o| if (o.used) {
            if (o.bar) |b| if (!want or recreate) {
                s.popup.forgetOutput(o);
                s.traymenu.forgetOutput(o);
                o.bar = null;
                b.destroy();
            };
            if (want and o.bar == null and !s.excluded(o)) o.bar = Bar.create(s, o) catch null;
        };
    }

    /// Create or remove the docks (and recreate them for a new icon size).
    fn syncDocks(l: *Live, recreate: bool) void {
        const s = l.shell;
        const want = s.options.dock and l.current.dock.enabled;
        for (&s.outputs) |*o| if (o.used) {
            if (o.dock) |d| if (!want or recreate) {
                o.dock = null;
                d.destroy();
            };
            if (want and o.dock == null and !s.excluded(o)) o.dock = Dock.create(s, o) catch null;
        };
    }

    /// Persist generated hyprland.lua and evaluate live when shell modifies
    /// tiling/gaps directly (e.g. from the bar tiling popup).
    pub fn syncHyprLua(l: *Live) void {
        l.shell.comp.call(.applyConfig, .{ l.current, true });
    }

    /// Write one key of shell.toml from the shell (the launcher view). The
    /// text changes in place (config.setValue keeps comments and unknown
    /// keys), then a temporary file and rename. The caller sets the value in
    /// current first, so the inotify reload that follows changes nothing.
    pub fn save(l: *Live, section: []const u8, key: []const u8, literal: ?[]const u8) bool {
        var tmp: std.heap.ArenaAllocator = .init(l.shell.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        var buffer: [600]u8 = undefined;
        const p = l.path(&buffer) orelse return false;
        const old = files.read(a, p, 1 << 20) orelse "";
        const base = if (old.len == 0) config.file_header else old;
        const next = config.setValue(a, base, section, key, literal) catch return false;
        _ = files.makePath(l.dirText());
        return files.writeAtomic(p, next);
    }

    fn armSecond(l: *Live) void {
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.REALTIME, &ts);
        const ms: u64 = 1000 - @as(u64, @intCast(@divFloor(ts.nsec, std.time.ns_per_ms)));
        l.seconds.after(@max(1, ms));
    }

    /// "config [reload]" and "report".
    pub fn command(l: *Live, verb: []const u8, rest: []const u8, w: *std.Io.Writer) void {
        if (std.mem.eql(u8, verb, "report")) {
            report.collect().write(w) catch {};
            return;
        }
        if (std.mem.eql(u8, rest, "path")) {
            var pb: [600]u8 = undefined;
            w.print("{s}\n", .{l.path(&pb) orelse "-"}) catch {};
            return;
        }
        // "config get|set|unset|list|keys": ctl/server.zig serves them (generic, all keys).
        if (std.mem.eql(u8, rest, "reload")) l.reload();
        const cfg = l.current;
        var buffer: [600]u8 = undefined;
        w.print("config generation={d} file={s} found={} errors={d} error_line={d} error={s} watching={}\n", .{
            l.generation, l.path(&buffer) orelse "-", l.file_found, l.errors, l.error_line, l.error_message, l.fd >= 0,
        }) catch {};
        const pins = cfg.pins();
        w.print("config dock.enabled={} dock.autohide={s} dock.magnify={} dock.icon_size={d} dock.pins={d} bar.clock_seconds={} desktop.icons={} desktop.icon_size={s} desktop.sort={s}\n", .{
            cfg.dock.enabled,                                  @tagName(cfg.dock.hideMode(bar_dock.active(l.shell))),
            cfg.dock.magnify,                                  cfg.dock.icon_size,
            pins.n,                                            cfg.bar.clock_seconds,
            cfg.desktop.icons,                                 if (cfg.desktop.icon_size) |v| @tagName(v) else "menu",
            if (cfg.desktop.sort) |v| @tagName(v) else "menu",
        }) catch {};
        w.print("config notifications.dnd={} notifications.timeout_ms={d} lock_after_ms={d} screen_off_after_ms={d} reduce_motion={} applied_realtime_ms={d} apply_delay_us={d}\n", .{
            l.shell.notes.dnd,    cfg.notifications.timeout_ms, l.shell.lock.options.lock_after_ms, l.shell.lock.options.screen_off_after_ms,
            config.reduce_motion, l.applied_realtime_ms,        l.apply_delay_us,
        }) catch {};
        w.print("config launcher.view={s}\n", .{@tagName(cfg.launcher.view)}) catch {};
    }
};

fn diffSection(
    a: std.mem.Allocator,
    txt: *[]const u8,
    sec: []const u8,
    cur: anytype,
    prev: @TypeOf(cur),
) bool {
    var dirty = false;
    const st = @typeInfo(@TypeOf(cur)).@"struct";
    inline for (st.field_names, st.field_types) |fname, ftype| {
        const cv = @field(cur, fname);
        const pv = @field(prev, fname);
        const ti = @typeInfo(ftype);
        var b: [48]u8 = undefined;
        var lit: ?[]const u8 = null;
        if (ftype == bool) {
            if (cv != pv) lit = if (cv) "true" else "false";
        } else if (ftype == ?bool) {
            // null removes the key. The value then follows its default.
            if (!std.meta.eql(cv, pv)) {
                const val: ?[]const u8 = if (cv) |on| (if (on) "true" else "false") else null;
                txt.* = config.setValue(a, txt.*, sec, fname, val) catch txt.*;
                dirty = true;
            }
        } else if (ftype == ?u24) {
            if (!std.meta.eql(cv, pv)) {
                var hbuf: [16]u8 = undefined;
                const val: ?[]const u8 = if (cv) |hx|
                    (std.fmt.bufPrint(&hbuf, "\"#{x:0>6}\"", .{hx}) catch null)
                else
                    null;
                txt.* = config.setValue(a, txt.*, sec, fname, val) catch txt.*;
                dirty = true;
            }
        } else if (@typeInfo(ftype) == .@"struct" and @hasField(ftype, "bytes") and
            @hasDecl(ftype, "slice"))
        {
            if (!cv.eql(pv)) {
                const val: ?[]const u8 = if (cv.len > 0)
                    (config.quote(a, cv.slice()) catch null)
                else
                    null;
                txt.* = config.setValue(a, txt.*, sec, fname, val) catch txt.*;
                dirty = true;
            }
        } else if (ti == .optional and @typeInfo(ti.optional.child) == .@"enum") {
            if (cv != pv) {
                var ebuf: [48]u8 = undefined;
                const val: ?[]const u8 = if (cv) |tag|
                    (std.fmt.bufPrint(&ebuf, "\"{s}\"", .{@tagName(tag)}) catch null)
                else
                    null;
                txt.* = config.setValue(a, txt.*, sec, fname, val) catch txt.*;
                dirty = true;
            }
        } else if (ti == .@"enum") {
            if (cv != pv) lit = std.fmt.bufPrint(&b, "\"{s}\"", .{@tagName(cv)}) catch null;
        } else if (ftype == u24) {
            if (cv != pv) lit = std.fmt.bufPrint(&b, "\"#{x:0>6}\"", .{cv}) catch null;
        } else if (ti == .int and ftype != u24) {
            if (cv != pv) lit = std.fmt.bufPrint(&b, "{d}", .{cv}) catch null;
        } else if (ftype == f64) {
            if (cv != pv) lit = std.fmt.bufPrint(&b, "{d:.2}", .{cv}) catch null;
        }
        if (lit) |val| {
            txt.* = config.setValue(a, txt.*, sec, fname, val) catch txt.*;
            dirty = true;
        }
    }
    return dirty;
}

fn optEql(a: anytype, b: @TypeOf(a)) bool {
    if (a == null and b == null) return true;
    if (a == null or b == null) return false;
    return a.?.eql(&b.?);
}

fn needsSecondTimer(cfg: config.Config) bool {
    if (cfg.bar.clock_seconds) return true;
    if (cfg.widgets.enabled and cfg.widgets.clock_seconds) {
        const wl = cfg.widgetList();
        if (wl.contains(.clock)) return true;
    }
    return false;
}

fn liveOf(context: *anyopaque) *Live {
    return @ptrCast(@alignCast(context));
}

fn onInotify(context: *anyopaque, _: u32) void {
    const l = liveOf(context);
    var buffer: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
    var hit = false;
    var shape = false;
    while (true) {
        const n = linux.read(l.fd, &buffer, buffer.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        var i: usize = 0;
        while (i + @sizeOf(linux.inotify_event) <= n) {
            const ev: *const linux.inotify_event = @ptrCast(@alignCast(&buffer[i]));
            const name = ev.getName() orelse "";
            if (std.mem.eql(u8, name, config.file_name)) hit = true;
            if (std.mem.eql(u8, name, svg_path.file_name)) shape = true;
            i += @sizeOf(linux.inotify_event) + ev.len;
        }
    }
    // The new shell.toml gives a reload event of its own.
    if (shape) importShape(l);
    if (!hit or l.debounce.armed) return;
    l.event_ns = loop_mod.nowNs();
    l.debounce.after(debounce_ms);
}

/// Reads the bar shape file (bar-shape.svg) after a change, for example
/// from an SVG editor. The path of the file becomes [bar] custom_shape, and
/// the bar uses the custom style. A file without a valid path changes nothing.
fn importShape(l: *Live) void {
    if (l.dir_len == 0) return;
    var tmp: std.heap.ArenaAllocator = .init(l.shell.gpa);
    defer tmp.deinit();
    var path_buf: [600]u8 = undefined;
    const dir = l.dirText();
    const p = std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}", .{ dir, svg_path.file_name }, 0) catch
        return;
    const doc = files.read(tmp.allocator(), p, 64 << 10) orelse return;
    const prof = svg_path.parseDocument(doc) orelse return;
    var text_buf: [svg_path.max_text]u8 = undefined;
    const text = svg_path.formatProfile(&text_buf, &prof);
    const b = &l.current.bar;
    if (b.style == .custom and std.mem.eql(u8, text, b.custom_shape.slice())) return;
    var lit_buf: [svg_path.max_text + 2]u8 = undefined;
    const lit = std.fmt.bufPrint(&lit_buf, "\"{s}\"", .{text}) catch return;
    if (!l.save("bar", "custom_shape", lit)) return;
    _ = l.save("bar", "style", "\"custom\"");
}

fn onDebounce(context: *anyopaque) void {
    liveOf(context).reload();
}

fn onSecond(context: *anyopaque) void {
    const l = liveOf(context);
    const cfg = l.current;
    if (!needsSecondTimer(cfg)) return;
    l.armSecond();
    if (cfg.bar.clock_seconds) {
        for (&l.shell.outputs) |*o| if (o.used) if (o.bar) |b| b.tick();
    }
    if (cfg.widgets.enabled and cfg.widgets.clock_seconds) {
        if (l.shell.desk) |sh| if (sh.primary) |d| d.surface.invalidate();
    }
}

/// Start the settings program: "<this executable> settings [--page PAGE]" (own session).
pub fn openSettings() bool {
    return openSettingsPage(null);
}

pub fn openSettingsPage(page: ?[]const u8) bool {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const exe = proc.selfExe(&buffer);
    if (page) |p| {
        if (p.len > 0) return proc.launch(&.{ exe, "settings", "--page", p });
    }
    return proc.launch(&.{ exe, "settings" });
}
