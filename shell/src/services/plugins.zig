// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! User-extensible Bar Applet & Desktop Widget plugin engine.
//! Scans $XDG_CONFIG_HOME/calico-shell/plugins/<id>/plugin.toml (+ $XDG_DATA_DIRS)
//! and runs manifest scripts non-blockingly via proc.Pool with zero idle heap.
const std = @import("std");
const c = @import("c");
const linux = std.os.linux;
const api = @import("../compositor/api.zig");
const config = @import("../core/config.zig");
const files = @import("../core/files.zig");
const loop_mod = @import("../core/loop.zig");
const proc = @import("../core/proc.zig");
const i18n = @import("../core/i18n.zig");
const clipboard = @import("clipboard.zig");
const timer_mod = @import("../core/timer.zig");
const Shell = @import("../shell.zig").Shell;
const theme = @import("../theme.zig");
pub const opts_mod = @import("plugin_opts.zig");

pub const max_plugins = 12;
pub const max_menu = 6;

pub const Kind = enum(u8) { applet, widget, both, compositor };
const Text = config.FixedText;

/// Wallpaper provider contribution: plugin.toml keys "wallpaper.<field>".
/// The commands run in the plugin directory. "apply" gets the media path as
/// $1. "ready" and "state" are paths (see expandPath).
pub const Wallpaper = struct {
    /// Starts the provider. The provider makes the ready path when it can
    /// take commands.
    start: Text(160) = .{},
    stop: Text(160) = .{},
    apply: Text(160) = .{},
    @"resume": Text(160) = .{},
    /// Prints the path of the media on screen (one line).
    media: Text(160) = .{},
    ready: Text(160) = .{},
    /// A file that changes when the media changes.
    state: Text(160) = .{},

    pub fn declared(w: *const Wallpaper) bool {
        return w.start.len > 0 and w.ready.len > 0;
    }

    fn setKey(w: *Wallpaper, key: []const u8, v: []const u8) void {
        inline for (@typeInfo(Wallpaper).@"struct".field_names) |name| {
            if (std.mem.eql(u8, key, name)) @field(w, name).set(v);
        }
    }
};

/// Reserved workspace contribution: plugin.toml keys "workspace.<field>".
/// The windows of one application stay on one workspace. A different
/// window cannot stay on that workspace (services/ws_reserve.zig).
pub const Workspace = struct {
    /// The window class of the application.
    class: Text(64) = .{},
    /// The name that the bar shows when the user gave the workspace no name.
    name: Text(24) = .{},
    /// The workspace number, 1 to 16. An option with the key "workspace"
    /// replaces it.
    id: Text(4) = .{},

    pub fn declared(w: *const Workspace) bool {
        return w.class.len > 0;
    }

    fn setKey(w: *Workspace, key: []const u8, v: []const u8) void {
        if (std.mem.eql(u8, key, "class")) w.class.set(v);
        if (std.mem.eql(u8, key, "name")) w.name.set(v);
        if (std.mem.eql(u8, key, "id")) w.id.set(v);
    }
};

/// The workspace that the enabled plugin p reserves. 0: none.
pub fn reservedWs(p: *const Plugin) i64 {
    if (!p.enabled or !p.workspace.declared()) return 0;
    const text = if (p.options.find("workspace")) |o| o.current() else p.workspace.id.slice();
    const n = std.fmt.parseInt(i64, text, 10) catch return 0;
    return if (n >= 1 and n <= 16) n else 0;
}

pub const Plugin = struct {
    id: Text(48) = .{},
    name: Text(64) = .{},
    dir: Text(384) = .{},
    kind: Kind = .both,
    /// Compositor contribution: the plugin.toml key "compositor.driver".
    driver: api.DriverId = .none,
    zone: config.BarZone = .right,
    /// The default zone of an earlier release (see applyState).
    zone_was: ?config.BarZone = null,
    /// The format of the state file. 0: an earlier release wrote the file.
    state_version: u8 = 0,
    enabled: bool = true,
    interval_ms: u32 = 5000,
    icon: Text(32) = .{},
    exec: Text(256) = .{},
    on_click: Text(256) = .{},
    on_right_click: Text(256) = .{},
    on_scroll_up: Text(256) = .{},
    on_scroll_down: Text(256) = .{},
    /// One line shown in the settings program.
    description: Text(96) = .{},
    /// The Chinese name and description. Empty: `name` and `description`.
    name_zh: Text(64) = .{},
    description_zh: Text(96) = .{},
    /// Command of the dropdown window. A click on the applet opens it in a
    /// terminal below the applet; the next click closes it.
    window: Text(256) = .{},
    /// Terminal of the dropdown window: ghostty (default), kitty or foot.
    terminal: Text(24) = .{},
    window_w: u16 = 0,
    window_h: u16 = 0,
    /// Runs after an option changes in the settings program.
    on_settings: Text(256) = .{},
    /// Show only the icon in the bar (no text).
    icon_only: bool = false,
    options: opts_mod.Options = .{},
    wallpaper: Wallpaper = .{},
    workspace: Workspace = .{},
    x: i16 = 24,
    y: i16 = 80,
    w: u16 = 260,
    h: u16 = 132,
    // Runtime output state
    text: Text(128) = .{},
    sub: Text(128) = .{},
    detail: Text(160) = .{},
    badge: Text(24) = .{},
    out_icon: Text(32) = .{},
    accent_hex: ?u24 = null,
    progress: ?u8 = null,
    act1_lbl: Text(32) = .{},
    act1_cmd: Text(192) = .{},
    act2_lbl: Text(32) = .{},
    act2_cmd: Text(192) = .{},
    menu_lbl: [max_menu]Text(40) = @splat(.{}),
    menu_cmd: [max_menu]Text(192) = @splat(.{}),
    menu_n: u8 = 0,
    next_run_ns: u64 = 0,
    running: bool = false,

    pub fn isApplet(p: *const Plugin) bool {
        return p.hasSlot() and p.zone != .off;
    }

    /// True when a custom bar layout can show the plugin. The slot is the
    /// choice of the user there, so the zone has no effect.
    pub fn hasSlot(p: *const Plugin) bool {
        return p.enabled and (p.kind == .applet or p.kind == .both);
    }

    pub fn isWidget(p: *const Plugin) bool {
        return p.enabled and (p.kind == .widget or p.kind == .both);
    }

    pub fn hasWindow(p: *const Plugin) bool {
        return p.window.len > 0;
    }

    pub fn hasMenu(p: *const Plugin) bool {
        return p.menu_n > 0 or p.act1_lbl.len > 0 or p.act2_lbl.len > 0;
    }

    /// The name in the language of the user. `name` stays the key of a slot.
    pub fn title(p: *const Plugin) []const u8 {
        if (i18n.lang == .zh and p.name_zh.len > 0) return p.name_zh.slice();
        return p.name.slice();
    }

    /// The description in the language of the user.
    pub fn about(p: *const Plugin) []const u8 {
        if (i18n.lang == .zh and p.description_zh.len > 0) return p.description_zh.slice();
        return p.description.slice();
    }
};

pub const SlotRef = struct {
    mgr: *Manager = undefined,
    idx: usize = 0,
};

pub const Manager = struct {
    shell: *Shell = undefined,
    items: [max_plugins]Plugin = @splat(.{}),
    slots: [max_plugins]SlotRef = @splat(.{}),
    n: usize = 0,
    timer: timer_mod.Timer = .{},
    /// An install command runs (calicoctl plugins install).
    installing: bool = false,
    /// A plugin switch changed: the shell selects the compositor driver again.
    driver_dirty: bool = false,

    pub fn init(m: *Manager, sh: *Shell) !void {
        m.* = .{ .shell = sh };
        for (&m.slots, 0..) |*sr, i| sr.* = .{ .mgr = m, .idx = i };
        try m.timer.init(&sh.loop, m, onTick);
        m.reload();
    }

    pub fn deinit(m: *Manager) void {
        m.timer.deinit(&m.shell.loop);
    }

    pub fn slice(m: *const Manager) []const Plugin {
        return m.items[0..m.n];
    }

    pub fn find(m: *Manager, id: []const u8) ?usize {
        for (m.items[0..m.n], 0..) |*p, i| if (p.id.eqlStr(id)) return i;
        return null;
    }

    pub fn reload(m: *Manager) void {
        m.n = scanInto(m.shell.gpa, &m.items);
        const now = loop_mod.nowNs();
        for (m.items[0..m.n], 0..) |*p, i| {
            p.next_run_ns = now;
            if (p.enabled and p.exec.len > 0) m.runOne(i);
        }
        m.syncTimer();
        m.contributionsChanged();
        m.redrawAll();
    }

    /// The enabled plugins changed: the desktop checks its wallpaper provider.
    fn contributionsChanged(m: *Manager) void {
        m.driver_dirty = true;
        if (m.shell.desk) |sh| @import("../surfaces/desktop.zig").providerChanged(sh);
        @import("ws_reserve.zig").enforce(m.shell);
    }

    fn syncTimer(m: *Manager) void {
        for (m.items[0..m.n]) |*p| {
            if (p.enabled and p.exec.len > 0 and p.interval_ms > 0) {
                m.timer.after(500);
                return;
            }
        }
        m.timer.cancel();
    }

    fn redrawAll(m: *Manager) void {
        m.shell.invalidateBars();
        for (&m.shell.outputs) |*o| if (o.used) if (o.desktop) |d| d.surface.invalidate();
    }

    pub fn runOne(m: *Manager, idx: usize) void {
        if (idx >= m.n) return;
        const p = &m.items[idx];
        if (!p.enabled or p.exec.len == 0 or p.running) return;
        var cmd_buf: [2048]u8 = undefined;
        const cmd = buildShellCmd(&cmd_buf, p, p.exec.slice()) orelse return;
        p.running = true;
        const step_ms: u64 = if (p.interval_ms == 0) 0 else @max(250, p.interval_ms);
        p.next_run_ns = if (step_ms > 0) loop_mod.nowNs() + step_ms * std.time.ns_per_ms else 0;
        if (!m.shell.procs.run(&.{ "/bin/sh", "-c", cmd }, &m.slots[idx], onExecDone)) {
            p.running = false;
        }
    }

    pub fn trigger(m: *Manager, idx: usize, action: []const u8) bool {
        if (idx >= m.n) return false;
        const p = &m.items[idx];
        const eql = std.mem.eql;
        const raw = if (eql(u8, action, "right"))
            p.on_right_click.slice()
        else if (eql(u8, action, "up"))
            p.on_scroll_up.slice()
        else if (eql(u8, action, "down"))
            p.on_scroll_down.slice()
        else if (eql(u8, action, "action1"))
            p.act1_cmd.slice()
        else if (eql(u8, action, "action2"))
            p.act2_cmd.slice()
        else
            p.on_click.slice();
        if (raw.len > 0) {
            var cmd_buf: [2048]u8 = undefined;
            if (buildShellCmd(&cmd_buf, p, raw)) |cmd| {
                _ = proc.launch(&.{ "/bin/sh", "-c", cmd });
            }
        }
        p.next_run_ns = loop_mod.nowNs();
        m.runOne(idx);
        return true;
    }

    pub fn triggerMenu(m: *Manager, idx: usize, menu_idx: usize) bool {
        if (idx >= m.n) return false;
        const p = &m.items[idx];
        if (menu_idx >= p.menu_n) return false;
        const raw = p.menu_cmd[menu_idx].slice();
        if (raw.len > 0) {
            var cmd_buf: [2048]u8 = undefined;
            if (buildShellCmd(&cmd_buf, p, raw)) |cmd| {
                _ = proc.launch(&.{ "/bin/sh", "-c", cmd });
            }
        }
        p.next_run_ns = loop_mod.nowNs();
        m.runOne(idx);
        return true;
    }

    pub fn command(m: *Manager, rest: []const u8, w: *std.Io.Writer) void {
        const eql = std.mem.eql;
        var it = std.mem.tokenizeScalar(u8, rest, ' ');
        const sub = it.next() orelse "list";
        if (eql(u8, sub, "list")) {
            for (m.items[0..m.n]) |*p| {
                w.print(
                    "{s}\t{s}\t{s}\tenabled={}\tx={d}\ty={d}\tw={d}\th={d}\ttext={s}\n",
                    .{
                        p.id.slice(),
                        @tagName(p.kind),
                        @tagName(p.zone),
                        p.enabled,
                        p.x,
                        p.y,
                        p.w,
                        p.h,
                        p.text.slice(),
                    },
                ) catch {};
            }
            if (m.n == 0) w.writeAll("empty\n") catch {};
            return;
        }
        if (eql(u8, sub, "reload")) {
            m.reload();
            w.print("ok count={d}\n", .{m.n}) catch {};
            return;
        }
        if (eql(u8, sub, "scaffold")) {
            const id = it.next() orelse return errW(w, "missing id");
            const ks = it.next() orelse "both";
            const k = std.meta.stringToEnum(Kind, ks) orelse .both;
            if (!scaffoldPlugin(null, id, k)) return errW(w, "scaffold failed");
            m.reload();
            w.print("ok {s}\n", .{id}) catch {};
            return;
        }
        if (eql(u8, sub, "install")) {
            if (m.installing) return errW(w, "an install is running");
            var ub: [256]u8 = undefined;
            const url = installUrl(&ub, it.rest()) orelse return errW(w, "bad URL");
            var db: [512]u8 = undefined;
            const argv = installArgv(&db, url) orelse return errW(w, "no config folder");
            if (!m.shell.procs.run(&argv, m, onInstallDone)) return errW(w, "cannot start git");
            m.installing = true;
            w.print("ok installing {s}\n", .{url}) catch {};
            return;
        }
        if (eql(u8, sub, "remove")) {
            const id = it.next() orelse return errW(w, "missing id");
            if (!removeUserPlugin(null, id)) return errW(w, "not a user plugin");
            m.reload();
            w.print("ok {s}\n", .{id}) catch {};
            return;
        }
        const id = it.next() orelse return errW(w, "missing id");
        const idx = m.find(id) orelse return errW(w, "plugin not found");
        const p = &m.items[idx];
        if (eql(u8, sub, "enable")) {
            p.enabled = true;
            _ = saveManifest(p);
            m.runOne(idx);
        } else if (eql(u8, sub, "disable")) {
            p.enabled = false;
            _ = saveManifest(p);
        } else if (eql(u8, sub, "zone")) {
            const zs = it.next() orelse return errW(w, "missing zone");
            p.zone = std.meta.stringToEnum(config.BarZone, zs) orelse return errW(w, "bad zone");
            _ = saveManifest(p);
        } else if (eql(u8, sub, "move")) {
            const xs = it.next() orelse return errW(w, "missing x");
            const ys = it.next() orelse return errW(w, "missing y");
            p.x = std.fmt.parseInt(i16, xs, 10) catch return errW(w, "bad x");
            p.y = std.fmt.parseInt(i16, ys, 10) catch return errW(w, "bad y");
            _ = saveManifest(p);
        } else if (eql(u8, sub, "resize")) {
            const ws = it.next() orelse return errW(w, "missing w");
            const hs = it.next() orelse return errW(w, "missing h");
            const pw = std.fmt.parseInt(u16, ws, 10) catch return errW(w, "bad w");
            const ph = std.fmt.parseInt(u16, hs, 10) catch return errW(w, "bad h");
            p.w = std.math.clamp(pw, 140, 800);
            p.h = std.math.clamp(ph, 80, 600);
            _ = saveManifest(p);
        } else if (eql(u8, sub, "options") or eql(u8, sub, "option")) {
            if (eql(u8, sub, "options")) {
                for (p.options.slice()) |*o| w.print("{s}\t{s}\t{s}\t{s}\n", .{
                    o.key.slice(), @tagName(o.kind), o.current(), o.spec.slice(),
                }) catch {};
                return;
            }
            const key = it.next() orelse return errW(w, "missing key");
            const value = std.mem.trim(u8, it.rest(), " ");
            const usage = "\nusage: calicoctl plugins options ID";
            const o = p.options.find(key) orelse return errW(w, "unknown option" ++ usage);
            const valid = switch (o.kind) {
                .toggle => eql(u8, value, "true") or eql(u8, value, "false"),
                .choice => for (0..o.choiceCount()) |i| {
                    if (eql(u8, o.choiceAt(i).?.value, value)) break true;
                } else false,
            };
            if (!valid) return errW(w, "invalid value" ++ usage);
            p.options.set(key, value);
            _ = saveManifest(p);
            var cmd_buf: [2048]u8 = undefined;
            const hook = p.on_settings.slice();
            if (hook.len > 0) if (buildShellCmd(&cmd_buf, p, hook)) |cmd| {
                _ = proc.launch(&.{ "/bin/sh", "-c", cmd });
            };
            w.writeAll("ok\n") catch {};
        } else if (eql(u8, sub, "trigger")) {
            const action = it.next() orelse "click";
            if (eql(u8, action, "window")) {
                @import("../surfaces/plugin_window.zig").toggleFocused(m.shell, idx);
            } else _ = m.trigger(idx, action);
        } else {
            return errW(w, "unknown plugins command");
        }
        m.syncTimer();
        m.contributionsChanged();
        m.redrawAll();
        w.writeAll("ok\n") catch {};
    }
};

fn errW(w: *std.Io.Writer, msg: []const u8) void {
    w.print("error: {s}\n", .{msg}) catch {};
}

fn onInstallDone(ctx: *anyopaque, output: []const u8) void {
    const m: *Manager = @ptrCast(@alignCast(ctx));
    m.installing = false;
    switch (installResult(output)) {
        .ok => |id| {
            std.log.info("plugins: installed {s}", .{id});
            m.reload();
        },
        .err => |msg| std.log.warn("plugins: install failed: {s}", .{msg}),
    }
}

fn onTick(ctx: *anyopaque) void {
    const m: *Manager = @ptrCast(@alignCast(ctx));
    const now = loop_mod.nowNs();
    var any = false;
    for (m.items[0..m.n], 0..) |*p, i| {
        if (!p.enabled or p.exec.len == 0 or p.interval_ms == 0) continue;
        any = true;
        if (!p.running and p.next_run_ns != 0 and now >= p.next_run_ns) m.runOne(i);
    }
    if (any) m.timer.after(500);
}

fn onExecDone(ctx: *anyopaque, output: []const u8) void {
    const sr: *SlotRef = @ptrCast(@alignCast(ctx));
    const m = sr.mgr;
    if (sr.idx >= m.n) return;
    const p = &m.items[sr.idx];
    p.running = false;
    if (parsePluginOutput(p, output)) m.redrawAll();
}

/// "/bin/sh -c" text that runs `cmd` in the plugin directory with the
/// CALICO_PLUGIN_* and CALICO_OPT_* environment.
pub fn buildShellCmd(buf: []u8, p: *const Plugin, cmd: []const u8) ?[]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    p.options.exportEnv(&w) catch return null;
    const id = p.id.slice();
    const dir = p.dir.slice();
    // The shell service has a short PATH; add the user profiles for user programs.
    w.writeAll("export PATH=\"$PATH:$HOME/.nix-profile/bin:/etc/profiles/per-user/$USER/bin:" ++
        "$HOME/.local/bin\" && ") catch return null;
    exportTheme(&w) catch return null;
    w.print("export CALICO_PLUGIN_ID='{s}' CALICO_PLUGIN_DIR='{s}' && cd '{s}' && {s}", .{
        id, dir, dir, cmd,
    }) catch return null;
    return w.buffered();
}

/// Export the shell appearance for plugin commands: CALICO_THEME_BG, _FG and
/// _ACCENT (#rrggbb), _OPACITY (window opacity, 0.00 to 1.00), _LIGHT (1 or 0),
/// CALICO_GLASS_OPACITY (the opacity slider, 0.20 to 1.00) and
/// CALICO_PANEL_OPACITY (the opacity of the glass panels, for example the
/// input method candidate window, 0.00 to 1.00).
fn exportTheme(w: *std.Io.Writer) !void {
    try w.print("export CALICO_THEME_BG='#{x:0>6}' CALICO_THEME_FG='#{x:0>6}' " ++
        "CALICO_THEME_ACCENT='#{x:0>6}' CALICO_THEME_OPACITY={d:.2} " ++
        "CALICO_GLASS_OPACITY={d:.2} CALICO_PANEL_OPACITY={d:.2} " ++
        "CALICO_THEME_LIGHT={d} && ", .{
        theme.base_bg_hex,            theme.text_hex,  theme.accent_hex,
        theme.window_bg[3],           theme.glass_raw, std.math.clamp(theme.glass_l2[3], 0, 1),
        @intFromBool(theme.is_light),
    });
}

/// Expand a contribution path. "~/x" and "$VAR/x" use the environment. The
/// XDG base directories get their standard defaults. Other relative paths are
/// relative to the plugin directory.
pub fn expandPath(buf: []u8, p: *const Plugin, raw: []const u8) ?[:0]const u8 {
    if (raw.len == 0) return null;
    const home = proc.env("HOME", "");
    var head: []const u8 = "";
    var mid: []const u8 = "";
    var rest = raw;
    if (raw[0] == '~') {
        head = home;
        rest = raw[1..];
    } else if (raw[0] == '$') {
        const end = std.mem.indexOfScalar(u8, raw, '/') orelse raw.len;
        const name = raw[1..end];
        rest = raw[end..];
        const dirs = .{
            .{ "XDG_RUNTIME_DIR", "" },            .{ "XDG_STATE_HOME", "/.local/state" },
            .{ "XDG_CONFIG_HOME", "/.config" },    .{ "XDG_CACHE_HOME", "/.cache" },
            .{ "XDG_DATA_HOME", "/.local/share" }, .{ "HOME", "" },
        };
        inline for (dirs) |d| if (std.mem.eql(u8, name, d[0])) {
            head = proc.env(d[0], "");
            if (head.len == 0 and d[1].len > 0) {
                head = home;
                mid = d[1];
            }
        };
        if (head.len == 0) return null;
    } else if (raw[0] != '/') {
        head = p.dir.slice();
        mid = "/";
    }
    if (raw[0] != '/' and head.len == 0) return null;
    return std.fmt.bufPrintSentinel(buf, "{s}{s}{s}", .{ head, mid, rest }, 0) catch null;
}

pub fn scanInto(gpa: std.mem.Allocator, out: *[max_plugins]Plugin) usize {
    var count: usize = 0;
    var db: [512]u8 = undefined;
    if (files.configSubdir(&db, "calico-shell/plugins")) |udir| scanDir(gpa, udir, out, &count);
    const data_dirs = proc.env("XDG_DATA_DIRS", "");
    var it = std.mem.tokenizeScalar(u8, data_dirs, ':');
    while (it.next()) |base| {
        var pb: [512]u8 = undefined;
        const pdir = std.fmt.bufPrint(&pb, "{s}/calico-shell/plugins", .{base}) catch continue;
        scanDir(gpa, pdir, out, &count);
    }
    // The plugins of the package itself: <exe>/../../share/calico-shell/plugins.
    var eb: [512]u8 = undefined;
    const n = linux.readlink("/proc/self/exe", &eb, eb.len);
    if (linux.errno(n) == .SUCCESS and n < eb.len) {
        const exe = eb[0..n];
        if (std.fs.path.dirname(exe)) |bin| if (std.fs.path.dirname(bin)) |prefix| {
            var pb: [600]u8 = undefined;
            if (std.fmt.bufPrint(&pb, "{s}/share/calico-shell/plugins", .{prefix})) |pdir| {
                scanDir(gpa, pdir, out, &count);
            } else |_| {}
        };
    }
    return count;
}

fn scanDir(
    gpa: std.mem.Allocator,
    base: []const u8,
    out: *[max_plugins]Plugin,
    count: *usize,
) void {
    var bz: [520]u8 = undefined;
    const dir_z = std.fmt.bufPrintSentinel(&bz, "{s}", .{base}, 0) catch return;
    const dir = c.opendir(dir_z.ptr) orelse return;
    defer _ = c.closedir(dir);
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    while (c.readdir(dir)) |ent| {
        const id = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
        if (!files.validSlug(id) or id[0] == '.') continue;
        var dup = false;
        for (out[0..count.*]) |*e| if (e.id.eqlStr(id)) {
            dup = true;
            break;
        };
        if (dup) continue;
        var pb: [560]u8 = undefined;
        const mf = std.fmt.bufPrintSentinel(
            &pb,
            "{s}/{s}/plugin.toml",
            .{ base, id },
            0,
        ) catch continue;
        const bytes = files.read(tmp.allocator(), mf, 64 << 10) orelse continue;
        var p: Plugin = .{};
        p.id.set(id);
        p.name.set(id);
        var pdir: [384]u8 = undefined;
        p.dir.set(std.fmt.bufPrint(&pdir, "{s}/{s}", .{ base, id }) catch "");
        parseManifest(&p, bytes);
        const at = slotFor(out[0..count.*], p.driver, api.detect(proc.env)) orelse continue;
        var sb: [512]u8 = undefined;
        if (statePath(&sb, id)) |sp| {
            if (files.read(tmp.allocator(), sp, 16 << 10)) |state| applyState(&p, state);
        }
        out[at] = p;
        count.* = at + 1;
    }
}

/// The slot of a plugin in the full or partial list, or null when the plugin
/// does not load. `driver` is the compositor contribution of the plugin
/// (`.none`: no contribution). `want` is the compositor of the session.
/// The driver of a different compositor uses no slot. The driver plugin of the
/// session always loads (plan 2.5): in a full list it replaces the last plugin.
fn slotFor(list: []const Plugin, driver: api.DriverId, want: api.DriverId) ?usize {
    if (driver != .none and driver != want) return null;
    if (list.len < max_plugins) return list.len;
    if (driver == .none) return null;
    for (list) |*e| if (e.driver == driver) return null;
    return max_plugins - 1;
}

test "the driver plugin of the session loads when the plugin list is full" {
    var list: [max_plugins]Plugin = @splat(.{});
    const full: []const Plugin = &list;
    try std.testing.expectEqual(@as(?usize, 3), slotFor(list[0..3], .none, .hyprland));
    try std.testing.expectEqual(@as(?usize, 3), slotFor(list[0..3], .hyprland, .hyprland));
    try std.testing.expectEqual(@as(?usize, null), slotFor(list[0..3], .niri, .hyprland));
    try std.testing.expectEqual(@as(?usize, null), slotFor(full, .none, .hyprland));
    try std.testing.expectEqual(@as(?usize, null), slotFor(full, .niri, .hyprland));
    try std.testing.expectEqual(@as(?usize, max_plugins - 1), slotFor(full, .hyprland, .hyprland));
    list[4].driver = .hyprland;
    try std.testing.expectEqual(@as(?usize, null), slotFor(full, .hyprland, .hyprland));
}

fn unquote(raw: []const u8) []const u8 {
    const t = std.mem.trim(u8, raw, " \t\r");
    if (t.len >= 2 and t[0] == '"' and t[t.len - 1] == '"') return t[1 .. t.len - 1];
    return t;
}

pub fn parseManifest(p: *Plugin, text: []const u8) void {
    const eql = std.mem.eql;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == '[') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const k = std.mem.trim(u8, line[0..eq], " \t");
        const v = unquote(line[eq + 1 ..]);
        inline for (.{
            "name",         "icon",           "exec",           "on_click", "on_right_click",
            "on_scroll_up", "on_scroll_down", "description",    "window",   "terminal",
            "on_settings",  "name_zh",        "description_zh",
        }) |f| if (eql(u8, k, f)) @field(p, f).set(v);
        if (eql(u8, k, "option")) p.options.define(v);
        if (std.mem.startsWith(u8, k, "wallpaper.")) p.wallpaper.setKey(k[10..], v);
        if (std.mem.startsWith(u8, k, "workspace.")) p.workspace.setKey(k[10..], v);
        if (std.mem.startsWith(u8, k, "opt.")) p.options.set(k[4..], v);
        if (eql(u8, k, "window_w"))
            p.window_w = std.math.clamp(std.fmt.parseInt(u16, v, 10) catch 0, 0, 4000);
        if (eql(u8, k, "window_h"))
            p.window_h = std.math.clamp(std.fmt.parseInt(u16, v, 10) catch 0, 0, 4000);
        if (eql(u8, k, "kind")) p.kind = std.meta.stringToEnum(Kind, v) orelse p.kind;
        if (eql(u8, k, "compositor.driver"))
            p.driver = std.meta.stringToEnum(api.DriverId, v) orelse p.driver;
        if (eql(u8, k, "zone")) p.zone = std.meta.stringToEnum(config.BarZone, v) orelse p.zone;
        if (eql(u8, k, "zone_was")) p.zone_was = std.meta.stringToEnum(config.BarZone, v);
        if (eql(u8, k, "state_version"))
            p.state_version = std.fmt.parseInt(u8, v, 10) catch 0;
        if (eql(u8, k, "enabled")) p.enabled = !eql(u8, v, "false");
        if (eql(u8, k, "icon_only")) p.icon_only = eql(u8, v, "true");
        if (eql(u8, k, "interval_ms"))
            p.interval_ms = std.fmt.parseInt(u32, v, 10) catch p.interval_ms;
        if (eql(u8, k, "x")) p.x = std.fmt.parseInt(i16, v, 10) catch p.x;
        if (eql(u8, k, "y")) p.y = std.fmt.parseInt(i16, v, 10) catch p.y;
        if (eql(u8, k, "w")) p.w = std.math.clamp(std.fmt.parseInt(u16, v, 10) catch p.w, 140, 800);
        if (eql(u8, k, "h")) p.h = std.math.clamp(std.fmt.parseInt(u16, v, 10) catch p.h, 80, 600);
    }
}

/// State file of a plugin outside the user plugin directory (a plugin that
/// a package installs): it keeps the switch, the position and the options.
fn statePath(buf: []u8, id: []const u8) ?[:0]const u8 {
    var db: [384]u8 = undefined;
    const dir = files.configSubdir(&db, "calico-shell/plugin-state") orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}.toml", .{ dir, id }, 0) catch null;
}

/// Put the saved state of the user over the manifest. Each save writes all
/// keys, so a file of an earlier release can hold a zone that was only the
/// default. Such a zone (`zone_was`) does not replace the new default.
fn applyState(p: *Plugin, state: []const u8) void {
    const default = p.zone;
    p.state_version = 0;
    parseManifest(p, state);
    if (p.state_version == 0 and p.zone_was == p.zone) p.zone = default;
}

test "a saved default zone of an earlier release does not replace the new default" {
    const manifest = "kind = \"applet\"\nzone = \"off\"\nzone_was = \"right\"\n";
    const old = "enabled = true\nzone = \"right\"\n";
    var p: Plugin = .{};
    parseManifest(&p, manifest);
    try std.testing.expect(p.hasSlot() and !p.isApplet());
    applyState(&p, old);
    try std.testing.expectEqual(config.BarZone.off, p.zone);
    // The user selected a different zone.
    applyState(&p, "zone = \"left\"\n");
    try std.testing.expectEqual(config.BarZone.left, p.zone);
    // The user turned the icon on in this release.
    p.zone = .off;
    applyState(&p, "state_version = 1\n" ++ old);
    try std.testing.expect(p.isApplet() and p.zone == .right);
    // A plugin that did not change its default keeps the saved zone.
    var q: Plugin = .{ .zone = .off };
    applyState(&q, old);
    try std.testing.expectEqual(config.BarZone.right, q.zone);
}

/// True when the plugin directory is writable (not a package in the store).
fn isWritable(p: *const Plugin) bool {
    var db: [400]u8 = undefined;
    const dir = std.fmt.bufPrintSentinel(&db, "{s}", .{p.dir.slice()}, 0) catch return false;
    return c.access(dir.ptr, c.W_OK) == 0;
}

fn saveState(p: *const Plugin) bool {
    var db: [384]u8 = undefined;
    const dir = files.configSubdir(&db, "calico-shell/plugin-state") orelse return false;
    if (!files.makePath(dir)) return false;
    var sb: [512]u8 = undefined;
    const path = statePath(&sb, p.id.slice()) orelse return false;
    var buf: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.writeAll("state_version = 1\n") catch return false;
    w.print("enabled = {}\nzone = \"{s}\"\nx = {d}\ny = {d}\nw = {d}\nh = {d}\n", .{
        p.enabled, @tagName(p.zone), p.x, p.y, p.w, p.h,
    }) catch return false;
    for (p.options.constSlice()) |*o| {
        if (o.value.len == 0) continue;
        w.print("opt.{s} = \"{s}\"\n", .{ o.key.slice(), o.value.slice() }) catch return false;
    }
    return files.writeAtomic(path, w.buffered());
}

pub fn saveManifest(p: *const Plugin) bool {
    if (p.dir.len == 0) return false;
    if (!isWritable(p)) return saveState(p);
    var pb: [420]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(
        &pb,
        "{s}/plugin.toml",
        .{p.dir.slice()},
        0,
    ) catch return false;
    var buf: [8192]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.print(
        "name = \"{s}\"\nkind = \"{s}\"\nzone = \"{s}\"\nenabled = {}\ninterval_ms = {d}\n" ++
            "icon = \"{s}\"\nexec = \"{s}\"\non_click = \"{s}\"\non_right_click = \"{s}\"\n" ++
            "on_scroll_up = \"{s}\"\non_scroll_down = \"{s}\"\n" ++
            "x = {d}\ny = {d}\nw = {d}\nh = {d}\n",
        .{
            p.name.slice(),         @tagName(p.kind),         @tagName(p.zone),
            p.enabled,              p.interval_ms,            p.icon.slice(),
            p.exec.slice(),         p.on_click.slice(),       p.on_right_click.slice(),
            p.on_scroll_up.slice(), p.on_scroll_down.slice(), p.x,
            p.y,                    p.w,                      p.h,
        },
    ) catch return false;
    const texts = .{
        "description", "window", "terminal", "on_settings", "name_zh", "description_zh",
    };
    inline for (texts) |f| {
        if (@field(p, f).len > 0) w.print(f ++ " = \"{s}\"\n", .{@field(p, f).slice()}) catch
            return false;
    }
    inline for (@typeInfo(Wallpaper).@"struct".field_names) |name| {
        const t = &@field(p.wallpaper, name);
        if (t.len > 0) w.print("wallpaper." ++ name ++ " = \"{s}\"\n", .{t.slice()}) catch
            return false;
    }
    if (p.driver != .none) w.print("compositor.driver = \"{t}\"\n", .{p.driver}) catch return false;
    if (p.icon_only) w.writeAll("icon_only = true\n") catch return false;
    if (p.zone_was) |z| w.print("zone_was = \"{t}\"\n", .{z}) catch return false;
    inline for (.{ "class", "name", "id" }) |name| {
        const t = &@field(p.workspace, name);
        if (t.len > 0) w.print("workspace." ++ name ++ " = \"{s}\"\n", .{t.slice()}) catch
            return false;
    }
    if (p.window_w > 0) w.print("window_w = {d}\n", .{p.window_w}) catch return false;
    if (p.window_h > 0) w.print("window_h = {d}\n", .{p.window_h}) catch return false;
    p.options.write(&w) catch return false;
    return files.writeAtomic(path, w.buffered());
}

fn outputHash(p: *const Plugin) u64 {
    var h = std.hash.Wyhash.init(0);
    inline for (.{
        &p.text,     &p.sub,      &p.detail,   &p.badge,    &p.out_icon,
        &p.act1_lbl, &p.act1_cmd, &p.act2_lbl, &p.act2_cmd,
    }) |f| h.update(f.slice());
    h.update(std.mem.asBytes(&p.menu_n));
    for (0..p.menu_n) |mi| {
        h.update(p.menu_lbl[mi].slice());
        h.update(p.menu_cmd[mi].slice());
    }
    h.update(std.mem.asBytes(&p.accent_hex));
    h.update(std.mem.asBytes(&p.progress));
    return h.final();
}

pub fn parsePluginOutput(p: *Plugin, stdout: []const u8) bool {
    const eql = std.mem.eql;
    const before = outputHash(p);
    const kvs = .{
        .{ "text", "text" },            .{ "sub", "sub" },                .{ "detail", "detail" },
        .{ "badge", "badge" },          .{ "icon", "out_icon" },          .{ "action1_label", "act1_lbl" },
        .{ "action1_cmd", "act1_cmd" }, .{ "action2_label", "act2_lbl" }, .{ "action2_cmd", "act2_cmd" },
    };
    inline for (kvs) |pair| @field(p, pair[1]).len = 0;
    for (0..max_menu) |mi| {
        p.menu_lbl[mi].len = 0;
        p.menu_cmd[mi].len = 0;
    }
    p.menu_n = 0;
    p.accent_hex = null;
    p.progress = null;

    var kv = false;
    var first_plain: []const u8 = "";
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;
        if (first_plain.len == 0) first_plain = line;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const k = std.mem.trim(u8, line[0..eq], " \t");
        const v = std.mem.trim(u8, line[eq + 1 ..], " \t");
        var matched = false;
        inline for (kvs) |pair| if (eql(u8, k, pair[0])) {
            @field(p, pair[1]).set(v);
            matched = true;
        };
        if (eql(u8, k, "menu") and p.menu_n < max_menu) {
            const bar = std.mem.indexOfScalar(u8, v, '|');
            const lbl = std.mem.trim(u8, if (bar) |bi| v[0..bi] else v, " \t");
            const cmd = std.mem.trim(u8, if (bar) |bi| v[bi + 1 ..] else "", " \t");
            if (lbl.len > 0) {
                p.menu_lbl[p.menu_n].set(lbl);
                p.menu_cmd[p.menu_n].set(cmd);
                p.menu_n += 1;
            }
            matched = true;
        } else if (eql(u8, k, "accent")) {
            p.accent_hex = config.parseHexColor(v);
            matched = true;
        } else if (eql(u8, k, "progress")) {
            p.progress = @min(std.fmt.parseInt(u8, v, 10) catch 0, 100);
            matched = true;
        }
        if (matched) kv = true;
    }
    if (!kv and first_plain.len > 0) p.text.set(first_plain);
    return outputHash(p) != before;
}

pub fn scaffoldPlugin(base_override: ?[]const u8, id: []const u8, kind: Kind) bool {
    if (!files.validSlug(id)) return false;
    var b: [512]u8 = undefined;
    const base_dir = base_override orelse
        (files.configSubdir(&b, "calico-shell/plugins") orelse return false);
    var db: [512]u8 = undefined;
    const dir = std.fmt.bufPrint(&db, "{s}/{s}", .{ base_dir, id }) catch return false;
    if (!files.makePath(dir)) return false;
    var p: Plugin = .{};
    p.id.set(id);
    p.name.set(id);
    p.dir.set(dir);
    p.kind = kind;
    p.zone = if (kind == .widget) .off else .right;
    p.interval_ms = 5000;
    p.icon.set("sparkle");
    p.exec.set("./run.sh");
    p.on_click.set("./run.sh click");
    if (!saveManifest(&p)) return false;
    var sb: [540]u8 = undefined;
    const sh_p = std.fmt.bufPrintSentinel(&sb, "{s}/run.sh", .{dir}, 0) catch return false;
    const script =
        "#!/bin/sh\n" ++
        "cfile=\"$CALICO_PLUGIN_DIR/.count\"\n" ++
        "n=$(cat \"$cfile\" 2>/dev/null || echo 0)\n" ++
        "if [ \"$1\" = \"click\" ]; then n=$((n + 1)); echo \"$n\" > \"$cfile\"; fi\n" ++
        "echo \"text=Calico #$n\"\n" ++
        "echo \"sub=Plugin $CALICO_PLUGIN_ID\"\n" ++
        "echo \"badge=$n\"\n" ++
        "echo \"progress=$(( (n * 17 + 40) % 101 ))\"\n" ++
        "echo \"action1_label=+1\"\n" ++
        "echo \"action1_cmd=./run.sh click\"\n";
    if (!files.writeAtomic(sh_p, script)) return false;
    _ = linux.chmod(sh_p.ptr, 0o755);
    return true;
}

// --- Install and remove -----------------------------------------------------

/// The install command. $1 is a git URL, $2 is the user plugin folder.
/// The plugin is the repository root when it has plugin.toml, else the
/// calico-plugin/ folder of the repository. The plugin id is the repository
/// name in lowercase. The script prints "ok <id>" or "error: <reason>".
pub const install_script =
    \\export PATH="$PATH:$HOME/.nix-profile/bin:/etc/profiles/per-user/$USER/bin:/run/current-system/sw/bin"
    \\export GIT_TERMINAL_PROMPT=0
    \\url=$1; dest=$2
    \\name=${url%/}; name=${name%.git}; name=${name##*/}
    \\id=$(printf '%s' "$name" | tr 'A-Z' 'a-z')
    \\case "$id" in ''|.*|*[!a-z0-9._-]*) echo "error: bad plugin id: $id"; exit 1;; esac
    \\if [ -e "$dest/$id" ]; then echo "error: $id is already installed"; exit 1; fi
    \\command -v git >/dev/null 2>&1 || { echo "error: git is not installed"; exit 1; }
    \\mkdir -p "$dest" || { echo "error: cannot make $dest"; exit 1; }
    \\tmp=$(mktemp -d "$dest/.install-XXXXXX") || { echo "error: cannot make a temporary folder"; exit 1; }
    \\trap 'rm -rf "$tmp"' EXIT
    \\if ! git clone -q --depth 1 -- "$url" "$tmp/repo" 2>"$tmp/err"; then
    \\  echo "error: git clone failed: $(tail -n 1 "$tmp/err")"; exit 1
    \\fi
    \\src=$tmp/repo
    \\[ -f "$src/plugin.toml" ] || src=$tmp/repo/calico-plugin
    \\[ -f "$src/plugin.toml" ] || { echo "error: no plugin.toml in the repository root or calico-plugin/"; exit 1; }
    \\rm -rf "$src/.git"
    \\mv "$src" "$dest/$id" || { echo "error: cannot move the plugin to $dest/$id"; exit 1; }
    \\printf '%s\n' "$url" > "$dest/$id/.source"
    \\echo "ok $id"
;

/// Make a git URL from user input. "owner/repo" becomes a GitHub URL.
/// Accepts https:// URLs. Returns null for other input.
pub fn installUrl(buf: []u8, raw: []const u8) ?[]const u8 {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len == 0 or s.len > 200) return null;
    for (s) |ch| if (ch <= ' ' or ch == '\'' or ch == '"' or ch == '\\' or ch == 0x7f) return null;
    if (std.mem.startsWith(u8, s, "https://")) {
        const rest = s["https://".len..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
        if (slash == 0 or slash + 1 >= rest.len) return null;
        return std.fmt.bufPrint(buf, "{s}", .{s}) catch null;
    }
    // owner/repo shorthand
    const slash = std.mem.indexOfScalar(u8, s, '/') orelse return null;
    const owner = s[0..slash];
    const repo = s[slash + 1 ..];
    if (!files.validSlug(owner) or !files.validSlug(repo)) return null;
    if (owner[0] == '.' or owner[0] == '-' or repo[0] == '.' or repo[0] == '-') return null;
    return std.fmt.bufPrint(buf, "https://github.com/{s}", .{s}) catch null;
}

/// The argv of the install command for url (see install_script).
/// dest_buf holds the user plugin folder.
pub fn installArgv(dest_buf: []u8, url: []const u8) ?[6][]const u8 {
    const dest = files.configSubdir(dest_buf, "calico-shell/plugins") orelse return null;
    return .{ "/bin/sh", "-c", install_script, "calico-plugin-install", url, dest };
}

/// The result line of the install command: the plugin id or the error text.
pub const InstallResult = union(enum) { ok: []const u8, err: []const u8 };

pub fn installResult(output: []const u8) InstallResult {
    var it = std.mem.splitBackwardsScalar(u8, std.mem.trim(u8, output, " \t\r\n"), '\n');
    const last = std.mem.trim(u8, it.first(), " \t\r");
    if (std.mem.startsWith(u8, last, "ok ")) return .{ .ok = last[3..] };
    if (std.mem.startsWith(u8, last, "error: ")) return .{ .err = last[7..] };
    return .{ .err = if (last.len > 0) last else "no output" };
}

/// True when the plugin is in the user plugin folder (so the user can remove it).
pub fn isUserPlugin(p: *const Plugin) bool {
    var db: [512]u8 = undefined;
    const base = files.configSubdir(&db, "calico-shell/plugins") orelse return false;
    const dir = p.dir.slice();
    return dir.len == base.len + 1 + p.id.len and std.mem.startsWith(u8, dir, base) and
        dir[base.len] == '/' and std.mem.eql(u8, dir[base.len + 1 ..], p.id.slice());
}

/// Delete the folder of user plugin id. Plugins of a package stay.
pub fn removeUserPlugin(base_override: ?[]const u8, id: []const u8) bool {
    if (!files.validSlug(id) or id[0] == '.') return false;
    var db: [512]u8 = undefined;
    const base = base_override orelse
        (files.configSubdir(&db, "calico-shell/plugins") orelse return false);
    var pb: [600]u8 = undefined;
    const dir = std.fmt.bufPrintSentinel(&pb, "{s}/{s}", .{ base, id }, 0) catch return false;
    var st: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, dir.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true }, &st);
    if (linux.errno(rc) != .SUCCESS) return false;
    if ((st.mode & linux.S.IFMT) != linux.S.IFDIR) return false;
    return clipboard.removeTree(dir);
}

test "wallpaper contribution keys and contribution paths" {
    var p: Plugin = .{};
    p.dir.set("/opt/plug");
    parseManifest(&p, "wallpaper.start = \"./w.sh start\"\nwallpaper.ready = \"/tmp/w.sock\"\n");
    try std.testing.expect(p.wallpaper.declared());
    try std.testing.expectEqualStrings("./w.sh start", p.wallpaper.start.slice());
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/opt/plug/s.json", expandPath(&buf, &p, "s.json").?);
    try std.testing.expectEqualStrings("/tmp/w.sock", expandPath(&buf, &p, "/tmp/w.sock").?);
    try std.testing.expect(expandPath(&buf, &p, "$NOT_A_DIR/x") == null);
    parseManifest(&p, "kind = \"compositor\"\ncompositor.driver = \"niri\"\n");
    const find = @import("compositor_provider.zig").find;
    var list = [_]Plugin{p};
    try std.testing.expectEqual(api.DriverId.niri, find(&list, .niri));
    try std.testing.expectEqual(api.DriverId.none, find(&list, .hyprland));
    list[0].enabled = false;
    try std.testing.expectEqual(api.DriverId.none, find(&list, .niri));
}

test "plugin manifest, kv output parser, and scaffold round trip" {
    var p: Plugin = .{};
    parseManifest(&p, "name = \"Demo\"\nkind = \"both\"\nzone = \"left\"\ninterval_ms = 1000\n");
    try std.testing.expectEqualStrings("Demo", p.title());
    parseManifest(&p, "name_zh = \"Demo zh\"\n");
    const was = i18n.lang;
    defer i18n.lang = was;
    i18n.lang = .zh;
    try std.testing.expectEqualStrings("Demo zh", p.title());
    i18n.lang = .en;
    try std.testing.expectEqualStrings("Demo", p.title());
    try std.testing.expectEqualStrings("Demo", p.name.slice());
    try std.testing.expectEqual(Kind.both, p.kind);
    try std.testing.expectEqual(config.BarZone.left, p.zone);
    const msg = "text=Hello\nsub=World\nprogress=75\naccent=#FF88CC\n";
    try std.testing.expect(parsePluginOutput(&p, msg));
    try std.testing.expectEqualStrings("Hello", p.text.slice());
    try std.testing.expectEqualStrings("World", p.sub.slice());
    try std.testing.expectEqual(@as(?u8, 75), p.progress);
    try std.testing.expectEqual(@as(?u24, 0xFF88CC), p.accent_hex);
    try std.testing.expect(!parsePluginOutput(&p, msg));
    try std.testing.expect(parsePluginOutput(&p, "Plain Output\n"));
    try std.testing.expectEqualStrings("Plain Output", p.text.slice());

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const base = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    try std.testing.expect(scaffoldPlugin(base, "demo-plug", .both));
    var list: [max_plugins]Plugin = @splat(.{});
    var cnt: usize = 0;
    scanDir(std.testing.allocator, base, &list, &cnt);
    try std.testing.expectEqual(@as(usize, 1), cnt);
    try std.testing.expectEqualStrings("demo-plug", list[0].id.slice());
}

test "install URL, install result and plugin removal" {
    var ub: [256]u8 = undefined;
    try std.testing.expectEqualStrings("https://github.com/bintis/qqtui", installUrl(&ub, " bintis/qqtui ").?);
    try std.testing.expectEqualStrings("https://github.com/bintis/qqtui.git", installUrl(&ub, "https://github.com/bintis/qqtui.git").?);
    try std.testing.expect(installUrl(&ub, "") == null);
    try std.testing.expect(installUrl(&ub, "qqtui") == null);
    try std.testing.expect(installUrl(&ub, "-x/y") == null);
    try std.testing.expect(installUrl(&ub, "https://") == null);
    try std.testing.expect(installUrl(&ub, "https://github.com/a b") == null);
    try std.testing.expect(installUrl(&ub, "file:///tmp/x") == null);

    try std.testing.expectEqualStrings("qqtui", installResult("ok qqtui\n").ok);
    try std.testing.expectEqualStrings("qqtui is already installed", installResult("error: qqtui is already installed\n").err);
    try std.testing.expectEqualStrings("no output", installResult("").err);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const base = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    try std.testing.expect(scaffoldPlugin(base, "gone", .applet));
    try std.testing.expect(!removeUserPlugin(base, ".."));
    try std.testing.expect(!removeUserPlugin(base, "missing"));
    try std.testing.expect(removeUserPlugin(base, "gone"));
    var list: [max_plugins]Plugin = @splat(.{});
    var cnt: usize = 0;
    scanDir(std.testing.allocator, base, &list, &cnt);
    try std.testing.expectEqual(@as(usize, 0), cnt);
}
