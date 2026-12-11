// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Interactive Onboarding & Compositor Keybindings HUD ("calico-guide").
//! Shows compositor-specific default shortcuts, click-to-launch actions,
//! customizable shortcut capture (persisted in guide.toml), and live
//! style/layout combo presets.
const std = @import("std");
const c = @import("c");
const i18n = @import("../core/i18n.zig");
const config = @import("../core/config.zig");
const live_config = @import("../core/live_config.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const timer_mod = @import("../core/timer.zig");
const surface_mod = @import("../core/surface.zig");
const ui_mod = @import("../ui/ui.zig");
const vlist = @import("../ui/vlist.zig");
const comp_mod = @import("../compositor/api.zig");
const keyscan = @import("../services/keyscan.zig");
const keybinds = @import("../core/keybinds.zig");
const theme = @import("../theme.zig");
const shell_mod = @import("../shell.zig");

const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const namespace = "calico-guide";
const margin: f32 = 36;
const panel_w: f32 = 860;
const panel_h: f32 = 600;
const n_comps: usize = 4;
const n_cards: usize = 8;

const id_close: u32 = 0x10;
const id_dont_show: u32 = 0x11;
const id_open_edit: u32 = 0x12;
const id_open_set: u32 = 0x13;
const id_reset_keys: u32 = 0x14;
const id_sbar: u32 = 0x15;
const id_comp_tab: u32 = 0x20; // + 0..3
const id_preset: u32 = 0x30; // + 0..3
const id_launch: u32 = 0x40; // + 0..7
const id_rebind: u32 = 0x60; // + 0..7
const id_provision: u32 = 0x70;

const tag_root = ui_mod.tag("guide.root", 0);
const tag_cards = ui_mod.tag("guide.cards", 0);
const tag_comp_thumb = ui_mod.tag("guide.comp_thumb", 0);

pub const Action = enum(u8) {
    launcher,
    terminal,
    switcher,
    close_win,
    overview,
    edit_mode,
    settings,
    clipboard,
};

const CardSpec = struct {
    title_key: []const u8,
    sub_key: []const u8,
    icon: ui_mod.Icon,
    act: Action,
    keys: [n_comps][]const u8, // 0=niri, 1=hyprland, 2=umbriel, 3=cosmic
};

const cards = [_]CardSpec{
    .{
        .title_key = "surfaces.guide.card_launcher",
        .sub_key = "surfaces.guide.card_launcher_sub",
        .icon = .apps,
        .act = .launcher,
        .keys = .{ "Super + D", "Super + R", "Super + R", "Super" },
    },
    .{
        .title_key = "surfaces.guide.card_term",
        .sub_key = "surfaces.guide.card_term_sub",
        .icon = .terminal,
        .act = .terminal,
        .keys = .{ "Super + T", "Super + Return", "Super + Return", "Super + T" },
    },
    .{
        .title_key = "surfaces.guide.card_switcher",
        .sub_key = "surfaces.guide.card_switcher_sub",
        .icon = .window,
        .act = .switcher,
        .keys = .{ "Alt + Tab", "Alt + Tab", "Alt + Tab", "Alt + Tab" },
    },
    .{
        .title_key = "surfaces.guide.card_overview",
        .sub_key = "surfaces.guide.card_overview_sub",
        .icon = .grid,
        .act = .overview,
        .keys = .{ "Super + O", "Super + S", "Super + S", "Super + W" },
    },
    .{
        .title_key = "surfaces.guide.card_close",
        .sub_key = "surfaces.guide.card_close_sub",
        .icon = .close,
        .act = .close_win,
        .keys = .{ "Super + Q", "Super + Q", "Super + Q", "Super + Q" },
    },
    .{
        .title_key = "surfaces.guide.card_edit",
        .sub_key = "surfaces.guide.card_edit_sub",
        .icon = .sparkle,
        .act = .edit_mode,
        .keys = .{ "Super + Shift + E", "Super + E", "Super + E", "Super + E" },
    },
    .{
        .title_key = "surfaces.guide.card_clip",
        .sub_key = "surfaces.guide.card_clip_sub",
        .icon = .copy,
        .act = .clipboard,
        .keys = .{ "Super + V", "Super + V", "Super + V", "Super + V" },
    },
    .{
        .title_key = "surfaces.guide.card_settings",
        .sub_key = "surfaces.guide.card_settings_sub",
        .icon = .settings,
        .act = .settings,
        .keys = .{ "Super + ,", "Super + I", "Super + I", "Super + ," },
    },
};

const comp_names = [n_comps][]const u8{ "Niri", "Hyprland", "Umbriel", "COSMIC" };

const PresetSpec = struct {
    title_key: []const u8,
    bar_islands: []const u8,
    island_look: []const u8,
    beside_dock: []const u8,
    dock_en: []const u8,
    switcher: []const u8,
    theme_mode: []const u8,
};

const presets = [_]PresetSpec{
    .{
        .title_key = "surfaces.guide.pre_niri",
        .bar_islands = "true",
        .island_look = "\"separate\"",
        .beside_dock = "false",
        .dock_en = "true",
        .switcher = "\"niri\"",
        .theme_mode = "\"auto\"",
    },
    .{
        .title_key = "surfaces.guide.pre_nested",
        .bar_islands = "true",
        .island_look = "\"nested\"",
        .beside_dock = "false",
        .dock_en = "true",
        .switcher = "\"flip\"",
        .theme_mode = "\"liquid\"",
    },
    .{
        .title_key = "surfaces.guide.pre_beside",
        .bar_islands = "true",
        .island_look = "\"nested\"",
        .beside_dock = "true",
        .dock_en = "true",
        .switcher = "\"cover_flow\"",
        .theme_mode = "\"auto\"",
    },
    .{
        .title_key = "surfaces.guide.pre_umbriel",
        .bar_islands = "false",
        .island_look = "\"separate\"",
        .beside_dock = "false",
        .dock_en = "false",
        .switcher = "\"umbriel\"",
        .theme_mode = "\"dark\"",
    },
};

pub const Guide = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    output: ?*Output = null,
    startup_shown: bool = false,
    active_comp: u8 = 0,
    active_preset: ?u8 = null,
    editing_card: ?u8 = null,
    custom_keys: [n_comps][n_cards]config.FixedText(32) = @splat(@splat(.{})),
    loaded: bool = false,
    closing: bool = false,
    close_timer: timer_mod.Timer = .{},
    vscroll: vlist.SmoothScroll = .{},
    sbar_rect: Rect = .{},
    scan_arena: ?std.heap.ArenaAllocator = null,
    scan: keyscan.Scan = .{},
    scanned_comp: i8 = -1,
    provision_note: keyscan.ProvisionState = .unknown,

    pub fn init(g: *Guide, sh: *Shell) void {
        g.* = .{ .shell = sh };
        g.close_timer.init(&sh.loop, g, onCloseDone) catch {};
    }

    pub fn deinit(g: *Guide) void {
        g.finishClose();
        g.deinitScan();
        g.close_timer.deinit(&g.shell.loop);
    }

    pub fn isOpen(g: *const Guide) bool {
        return g.surface != null and !g.closing;
    }

    pub fn forgetOutput(g: *Guide, o: *Output) void {
        if (g.output == o) g.finishClose();
    }

    pub fn toggle(g: *Guide, o: ?*Output) void {
        if (g.isOpen()) g.close() else g.open(o);
    }

    pub fn open(g: *Guide, output: ?*Output) void {
        const sh = g.shell;
        if (sh.lock.active()) return;
        const o = output orelse sh.focusedOutput() orelse return;
        if (g.isOpen() and g.output == o) return;
        if (g.surface != null) g.finishClose();
        if (!g.loaded) g.loadKeys();
        g.rescan();
        g.active_comp = switch (sh.comp.driver) {
            .niri, .none => 0,
            .hyprland => 1,
            .umbriel => 2,
            .cosmic => 3,
        };
        g.editing_card = null;
        g.closing = false;
        g.vscroll.reset();

        const out_sz = o.logicalSize(sh);
        const pw = @min(panel_w, out_sz[0] * 0.90);
        const ph = @min(panel_h, out_sz[1] * 0.88);
        const cfg: surface_mod.Config = .{
            .namespace = namespace,
            .layer = .overlay,
            .anchor = 0,
            .width = @intFromFloat(@ceil(pw + 2 * margin)),
            .height = @intFromFloat(@ceil(ph + 2 * margin)),
            .exclusive = -1,
            .keyboard = .exclusive,
        };
        const v: surface_mod.View = .{ .context = g, .build = build, .event = event };
        const s = Surface.create(sh, o, cfg, v) catch return;
        g.surface = s;
        g.output = o;
        s.setInput(&.{.{ .x = margin, .y = margin, .w = pw, .h = ph }});
        ui_mod.motion.popIn(s, tag_root, 0.94);
        s.invalidate();
    }

    pub fn close(g: *Guide) void {
        const s = g.surface orelse return;
        if (g.closing) return;
        g.editing_card = null;
        g.vscroll.sbar.active = false;
        if (!ui_mod.animOn()) return g.finishClose();
        g.closing = true;
        ui_mod.motion.popOut(s, tag_root, 0.96);
        s.setInput(&.{});
        var cfg = s.config;
        cfg.keyboard = .none;
        s.reconfigure(cfg);
        g.close_timer.after(ui_mod.motion.close_delay_ms);
    }

    fn finishClose(g: *Guide) void {
        g.close_timer.cancel();
        if (g.surface) |s| s.destroy();
        g.surface = null;
        g.output = null;
        g.editing_card = null;
        g.closing = false;
        g.vscroll.sbar.active = false;
    }

    fn keyLabel(g: *const Guide, comp_idx: usize, card_idx: usize) []const u8 {
        const ov = g.custom_keys[comp_idx][card_idx].slice();
        if (ov.len > 0) return ov;
        if (g.scanKeyLabel(comp_idx, card_idx)) |label| return label;
        return cards[card_idx].keys[comp_idx];
    }

    fn keysPath(g: *const Guide, buf: []u8) ?[]const u8 {
        var arena_st: std.heap.ArenaAllocator = .init(g.shell.gpa);
        defer arena_st.deinit();
        const base = files.baseDir(arena_st.allocator(), "XDG_CONFIG_HOME", ".config") orelse
            return null;
        return std.fmt.bufPrint(buf, "{s}/{s}/guide.toml", .{ base, config.dir_name }) catch null;
    }

    fn loadKeys(g: *Guide) void {
        g.loaded = true;
        var pbuf: [std.fs.max_path_bytes]u8 = undefined;
        const p = g.keysPath(&pbuf) orelse return;
        const text = files.readPath(g.shell.gpa, p, 32 * 1024) orelse return;
        defer g.shell.gpa.free(text);
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const lhs = std.mem.trim(u8, line[0..eq], " \t");
            const rhs = std.mem.trim(u8, line[eq + 1 ..], " \t\"");
            const dot = std.mem.indexOfScalar(u8, lhs, '.') orelse continue;
            const ci = std.fmt.parseInt(usize, lhs[0..dot], 10) catch continue;
            const ki = std.fmt.parseInt(usize, lhs[dot + 1 ..], 10) catch continue;
            if (ci < n_comps and ki < n_cards) g.custom_keys[ci][ki].set(rhs);
        }
    }

    fn saveKeys(g: *const Guide) void {
        var pbuf: [std.fs.max_path_bytes]u8 = undefined;
        const p = g.keysPath(&pbuf) orelse return;
        if (std.fs.path.dirname(p)) |dir| _ = files.makePath(dir);
        var buf: [4096]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        for (0..n_comps) |ci| {
            for (0..n_cards) |ki| {
                const s = g.custom_keys[ci][ki].slice();
                if (s.len > 0) w.print("{d}.{d} = \"{s}\"\n", .{ ci, ki, s }) catch {};
            }
        }
        _ = files.writeAtomic(p, w.buffered());
    }

    /// The compositor tab index of the running session, or -1.
    fn runningComp(g: *const Guide) i8 {
        return switch (g.shell.comp.driver) {
            .niri => 0,
            .hyprland => 1,
            .umbriel => 2,
            .cosmic => 3,
            .none => -1,
        };
    }

    /// Scan the configuration of the active compositor read-only.
    fn rescan(g: *Guide) void {
        if (g.scan_arena) |*ar| ar.deinit();
        g.scan_arena = .init(g.shell.gpa);
        const a = g.scan_arena.?.allocator();
        const drv = g.shell.comp.driver;
        if (!keyscan.supported(drv)) {
            g.scan = .{};
        } else {
            g.scan = keyscan.scan(a, drv);
        }
        g.scanned_comp = g.runningComp();
    }

    pub fn deinitScan(g: *Guide) void {
        if (g.scan_arena) |*ar| ar.deinit();
        g.scan_arena = null;
    }

    /// Display text of the key of one card for the running compositor:
    /// the combo of the user configuration when the scan found one, the
    /// canonical combo when the action is not bound, else the static table.
    fn scanKeyLabel(g: *const Guide, comp_idx: usize, card_idx: usize) ?[]const u8 {
        if (@as(i8, @intCast(comp_idx)) != g.scanned_comp) return null;
        if (@as(i8, @intCast(comp_idx)) != g.runningComp()) return null;
        const st = g.scan.stateOf(canonicalAction(cards[card_idx].act));
        if (st.bound) return displayCombo(st.combo) orelse st.combo;
        return null;
    }

    fn scanBound(g: *const Guide, comp_idx: usize, card_idx: usize) bool {
        if (@as(i8, @intCast(comp_idx)) != g.runningComp()) return true;
        if (!keyscan.supported(g.shell.comp.driver)) return true;
        return g.scan.stateOf(canonicalAction(cards[card_idx].act)).bound;
    }

    pub fn command(g: *Guide, rest: []const u8, w: *std.Io.Writer) void {
        var it = std.mem.tokenizeScalar(u8, rest, ' ');
        const sub = it.next() orelse "toggle";
        if (std.mem.eql(u8, sub, "state")) {
            w.print("guide open={} on_start={} compositor={s}\n", .{
                g.isOpen(),
                g.shell.config.current.advanced.guide_on_start,
                // The compositor of the session (the driver), not the tab of
                // the panel: the tab is a UI selection and has a default of
                // zero before the panel ever opens.
                comp_names[
                    switch (g.shell.comp.driver) {
                        .niri, .none => @as(usize, 0),
                        .hyprland => 1,
                        .umbriel => 2,
                        .cosmic => 3,
                    }
                ],
            }) catch {};
        } else if (std.mem.eql(u8, sub, "open")) {
            g.open(null);
            w.writeAll("ok\n") catch {};
        } else if (std.mem.eql(u8, sub, "close")) {
            g.close();
            w.writeAll("ok\n") catch {};
        } else if (std.mem.eql(u8, sub, "keys")) {
            if (!g.loaded) g.loadKeys();
            for (0..n_comps) |ci| for (0..n_cards) |ki| w.print("{d}.{d}\t{s}\t{s}\n", .{
                ci, ki, @tagName(cards[ki].act), g.keyLabel(ci, ki),
            }) catch {};
        } else if (std.mem.eql(u8, sub, "key")) {
            if (!g.loaded) g.loadKeys();
            const pos = it.next() orelse "";
            const dot = std.mem.indexOfScalar(u8, pos, '.') orelse pos.len;
            const ci = std.fmt.parseInt(usize, pos[0..dot], 10) catch n_comps;
            const ki = std.fmt.parseInt(usize, pos[@min(dot + 1, pos.len)..], 10) catch n_cards;
            if (ci >= n_comps or ki >= n_cards) {
                w.writeAll("error: expected COMP.CARD (see: guide keys)\n") catch {};
                return;
            }
            g.custom_keys[ci][ki].set(std.mem.trim(u8, it.rest(), " "));
            g.saveKeys();
            w.writeAll("ok\n") catch {};
        } else if (std.mem.eql(u8, sub, "toggle")) {
            g.toggle(null);
            w.writeAll("ok\n") catch {};
        } else {
            w.writeAll("error: unknown guide command\n") catch {};
        }
    }
};

/// The display form of a canonical combo: "SUPER + R" -> "Super + R".
fn displayCombo(combo: []const u8) ?[]const u8 {
    if (combo.len == 0 or combo.len > 63) return null;
    const Static = struct {
        var buf: [64]u8 = undefined;
    };
    var n: usize = 0;
    var cap = true;
    for (combo) |ch| {
        if (ch == ' ') {
            cap = true;
            Static.buf[n] = ch;
        } else if (cap) {
            Static.buf[n] = std.ascii.toUpper(ch);
            cap = false;
        } else {
            Static.buf[n] = std.ascii.toLower(ch);
        }
        n += 1;
    }
    return Static.buf[0..n];
}

fn canonicalAction(act: Action) keybinds.Action {
    return switch (act) {
        .launcher => .launcher,
        .terminal => .terminal,
        .switcher => .switcher,
        .close_win => .close_win,
        .overview => .overview,
        .edit_mode => .edit_mode,
        .settings => .settings,
        .clipboard => .clipboard,
    };
}

fn onCloseDone(ctx: *anyopaque) void {
    const g = guideOf(ctx);
    if (g.closing) g.finishClose();
}

fn guideOf(ctx: *anyopaque) *Guide {
    return @ptrCast(@alignCast(ctx));
}

fn panelRect(g: *const Guide, ui: *const Ui) Rect {
    _ = g;
    return .{ .x = margin, .y = margin, .w = ui.width - 2 * margin, .h = ui.height - 2 * margin };
}

fn build(ctx: *anyopaque, ui: *Ui) void {
    const g = guideOf(ctx);
    const pr = panelRect(g, ui);
    ui.push(tag_root, .{});
    defer ui.pop();
    ui.glass(pr, .l3, theme.r_xl);

    const pad: f32 = 24;
    const ix = pr.x + pad;
    const iw = pr.w - 2 * pad;
    var y = pr.y + 20;

    // Header: Sparkle + Title + Compositor selector tabs.
    ui.icon(.{ .x = ix, .y = y + 6, .w = 22, .h = 22 }, .sparkle, theme.accent);
    ui.fitted(
        .{ .x = ix + 30, .y = y, .w = iw - 350, .h = 28 },
        i18n.t("surfaces.guide.title"),
        theme.title2,
        theme.text_primary,
        .bold,
        .start,
    );
    ui.fitted(
        .{ .x = ix + 30, .y = y + 26, .w = iw - 350, .h = 18 },
        i18n.t("surfaces.guide.subtitle"),
        theme.footnote,
        theme.text_secondary,
        .regular,
        .start,
    );
    drawSegTabs(ui, ix + iw - 332, y + 4, 332, 32, g.active_comp);
    y += 56;

    // Keybinding status banner of the running compositor.
    if (bannerKey(g)) |bk| {
        const bh: f32 = 34;
        const br: Rect = .{ .x = ix, .y = y, .w = iw, .h = bh };
        ui.boxEdge(0, br, theme.r_s, theme.alpha(theme.accent, 0.10), theme.alpha(theme.accent, 0.4));
        const btn_w: f32 = if (showProvisionBtn(g)) 170 else 0;
        ui.fitted(
            ui_mod.insetXY(.{ .x = br.x, .y = br.y, .w = br.w - btn_w - 8, .h = br.h }, 12, 0),
            bannerText(bk),
            theme.footnote,
            theme.text_primary,
            .medium,
            .start,
        );
        if (showProvisionBtn(g)) {
            const pbr: Rect = .{ .x = br.x + br.w - btn_w - 6, .y = br.y + 4, .w = btn_w, .h = bh - 8 };
            pillBtn(ui, id_provision, pbr, i18n.t("surfaces.guide.banner_write"), false, false);
        }
        y += bh + 8;
    }

    // Quick Style & Layout Combo Presets Strip.
    ui.label(
        .{ .x = ix, .y = y, .w = 240, .h = 20 },
        i18n.t("surfaces.guide.presets_hdr"),
        theme.caption,
        theme.text_secondary,
        .bold,
        .start,
    );
    const rst_w: f32 = 104;
    const rst_r: Rect = .{ .x = ix + iw - rst_w, .y = y - 2, .w = rst_w, .h = 24 };
    pillBtn(ui, id_reset_keys, rst_r, i18n.t("surfaces.guide.reset_keys"), false, false);
    y += 26;

    const pw = (iw - 3 * 10) / 4;
    inline for (presets, 0..) |pr_spec, pi| {
        const bx = ix + @as(f32, @floatFromInt(pi)) * (pw + 10);
        const br: Rect = .{ .x = bx, .y = y, .w = pw, .h = 34 };
        const on = g.active_preset != null and g.active_preset.? == pi;
        pillBtn(ui, id_preset + @as(u32, @intCast(pi)), br, i18n.t(pr_spec.title_key), on, false);
    }
    y += 44;

    // Scrollable 2-column Keybinding Cards Viewport.
    const foot_h: f32 = 54;
    const vp_h = @max(120, pr.y + pr.h - foot_h - y - 10);
    const vp: Rect = .{ .x = ix, .y = y, .w = iw, .h = vp_h };
    const card_h: f32 = 82;
    const rows: f32 = @floatFromInt((n_cards + 1) / 2);
    g.vscroll.extent = rows * card_h + (rows - 1) * 10;
    if (g.vscroll.step(ui.now_ns, vp.h)) ui.retry = true;
    const sy = ui.snap(g.vscroll.pos);
    g.sbar_rect = .{ .x = pr.x + pr.w - 14, .y = vp.y, .w = 10, .h = vp.h };

    ui.push(0, .{ .clip = .{ .rect = vp, .radius = theme.r_m } });
    ui.push(tag_cards, .{ .transform = .{ 1, 0, 0, 1, 0, -sy } });
    const grid_w = if (g.vscroll.extent > vp.h + 1) iw - 12 else iw;
    const cw = (grid_w - 12) / 2;
    inline for (cards, 0..) |card, ci| {
        const col: f32 = @floatFromInt(ci % 2);
        const row: f32 = @floatFromInt(ci / 2);
        const cr: Rect = .{
            .x = vp.x + col * (cw + 12),
            .y = vp.y + row * (card_h + 10),
            .w = cw,
            .h = card_h,
        };
        drawCard(g, ui, cr, ci, card);
    }
    ui.pop();
    ui.pop();
    ui.scrollbarWithId(id_sbar, g.sbar_rect, g.vscroll.extent, g.vscroll.pos);

    // Footer bar.
    const fy = pr.y + pr.h - foot_h + 6;
    ui.box(0, .{ .x = ix, .y = fy - 8, .w = iw, .h = 1 }, 0, theme.separator);
    const b_edit: Rect = .{ .x = ix, .y = fy, .w = 128, .h = 34 };
    pillBtn(ui, id_open_edit, b_edit, i18n.t("surfaces.guide.btn_studio"), false, false);
    const b_set: Rect = .{ .x = b_edit.x + 136, .y = fy, .w = 112, .h = 34 };
    pillBtn(ui, id_open_set, b_set, i18n.t("surfaces.guide.btn_settings"), false, false);

    const b_close: Rect = .{ .x = ix + iw - 96, .y = fy, .w = 96, .h = 34 };
    pillBtn(ui, id_close, b_close, i18n.t("surfaces.guide.btn_close"), true, true);
    const b_dont: Rect = .{ .x = b_close.x - 144, .y = fy, .w = 134, .h = 34 };
    pillBtn(ui, id_dont_show, b_dont, i18n.t("surfaces.guide.btn_dont_show"), false, false);
}

/// The banner message of the scan, or null when nothing needs attention.
const Banner = enum { provisioned, missing, parse, conflicts, unbound_all, session };

fn bannerText(b: Banner) []const u8 {
    return switch (b) {
        .provisioned => i18n.t("surfaces.guide.banner_provisioned"),
        .missing => i18n.t("surfaces.guide.banner_missing"),
        .parse => i18n.t("surfaces.guide.banner_parse"),
        .conflicts => i18n.t("surfaces.guide.banner_conflicts"),
        .unbound_all => i18n.t("surfaces.guide.banner_unbound_all"),
        .session => i18n.t("surfaces.guide.banner_session"),
    };
}

fn bannerKey(g: *const Guide) ?Banner {
    const rc = g.runningComp();
    if (rc < 0) return null;
    if (!keyscan.supported(g.shell.comp.driver)) return null;
    if (g.provision_note == .merged or keyscan.startup == .merged) return .provisioned;
    if (keyscan.startup == .provisioned and !g.scan.explicit_config) return .missing;
    if (!g.scan.config_exists) return .missing;
    if (g.scan.parse_error) return .parse;
    if (g.scan.conflict_count > 0) return .conflicts;
    var unbound: usize = 0;
    for (0..n_cards) |ci| {
        if (!g.scan.stateOf(canonicalAction(cards[ci].act)).bound) unbound += 1;
    }
    // The compositor reads the file of its command line: the guide does not
    // write it, so an unbound key only gets a note.
    if (g.scan.explicit_config) return if (unbound > 0) .session else null;
    if (unbound == n_cards) return .unbound_all;
    return null;
}

/// The write button shows only when the default user file exists and parses
/// (the write then merges the Calico keys into it, with a backup). A missing
/// configuration is already provisioned at startup. A compositor that reads
/// the file of its command line gets no button.
fn showProvisionBtn(g: *const Guide) bool {
    if (g.runningComp() < 0) return false;
    if (!keyscan.supported(g.shell.comp.driver)) return false;
    return g.scan.config_exists and !g.scan.explicit_config and !g.scan.parse_error;
}

fn drawSegTabs(ui: *Ui, x: f32, y: f32, w: f32, h: f32, sel: u8) void {
    const tr = theme.trackRadius(h);
    const bg = if (theme.is_light) theme.track else theme.inner_shadow;
    ui.boxEdge(0, .{ .x = x, .y = y, .w = w, .h = h }, tr, bg, theme.outline);
    const sw = (w - 6) / @as(f32, @floatFromInt(n_comps));
    for (comp_names, 0..) |nm, i| {
        const sr: Rect = .{
            .x = x + 3 + @as(f32, @floatFromInt(i)) * sw,
            .y = y + 3,
            .w = sw,
            .h = h - 6,
        };
        const id = id_comp_tab + @as(u32, @intCast(i));
        const on = sel == i;
        if (on) {
            const fl = if (theme.is_light)
                theme.rgb(0xFFFFFF, 0.94)
            else
                theme.alpha(theme.rim_top, 0.24);
            const sr_r = theme.controlRadius(sr.h);
            ui.glide(tag_comp_thumb, sr, sr_r, fl);
            const ec = theme.alpha(theme.accent, 0.55);
            ui.boxEdge(tag_comp_thumb | 2, sr, sr_r, theme.clear, ec);
        } else {
            const hv = if (ui.hover == id) theme.hover else theme.clear;
            ui.box(id | 0x4000_0000, sr, theme.controlRadius(sr.h), hv);
        }
        ui.hit(sr, id);
        const col = if (on) theme.text_primary else theme.text_secondary;
        ui.fitted(sr, nm, theme.footnote, col, if (on) .bold else .medium, .center);
    }
}

fn pillBtn(ui: *Ui, id: u32, r: Rect, label: []const u8, active: bool, primary: bool) void {
    const rad = theme.controlRadius(r.h);
    const fill = if (primary)
        theme.primary_btn
    else if (active)
        theme.alpha(theme.accent, 0.22)
    else if (ui.hover == id)
        theme.hover
    else
        theme.card_hover;
    const edge = if (primary)
        theme.accent
    else if (active)
        theme.accent
    else
        theme.outline;
    ui.boxEdge(id | 0x4000_0000, r, rad, fill, edge);
    _ = ui.button(id, r, rad);
    const ink = if (primary) theme.on_primary_btn else theme.text_primary;
    const wt: ui_mod.Weight = if (active or primary) .bold else .medium;
    ui.fitted(ui_mod.insetXY(r, 8, 0), label, theme.footnote, ink, wt, .center);
}

fn drawCard(g: *const Guide, ui: *Ui, cr: Rect, ci: usize, comptime spec: CardSpec) void {
    const lid = id_launch + @as(u32, @intCast(ci));
    const rid = id_rebind + @as(u32, @intCast(ci));
    const hov = ui.hover == lid;
    const bg = if (hov) theme.card_hover else theme.card;
    ui.boxEdge(lid | 0x4000_0000, cr, theme.r_m, bg, theme.outline);
    ui.hit(.{ .x = cr.x, .y = cr.y, .w = cr.w - 134, .h = cr.h }, lid);

    const ibox: Rect = .{ .x = cr.x + 12, .y = cr.y + (cr.h - 36) / 2, .w = 36, .h = 36 };
    ui.box(0, ibox, theme.r_s, theme.alpha(theme.accent, 0.16));
    ui.icon(ui_mod.centered(ibox, 20, 20), spec.icon, theme.accent);

    ui.fitted(
        .{ .x = cr.x + 58, .y = cr.y + 14, .w = cr.w - 200, .h = 22 },
        i18n.t(spec.title_key),
        theme.body,
        theme.text_primary,
        .bold,
        .start,
    );
    ui.fitted(
        .{ .x = cr.x + 58, .y = cr.y + 40, .w = cr.w - 200, .h = 20 },
        i18n.t(spec.sub_key),
        theme.caption,
        theme.text_secondary,
        .regular,
        .start,
    );

    const editing = g.editing_card != null and g.editing_card.? == ci;
    const key_txt = if (editing)
        i18n.t("surfaces.guide.press_key")
    else if (!g.scanBound(g.active_comp, ci))
        i18n.t("surfaces.guide.key_unbound")
    else
        g.keyLabel(g.active_comp, ci);
    const kr: Rect = .{ .x = cr.x + cr.w - 130, .y = cr.y + (cr.h - 28) / 2, .w = 118, .h = 28 };
    const k_bg = if (editing)
        theme.alpha(theme.accent, 0.32)
    else if (ui.hover == rid)
        theme.alpha(theme.accent, 0.18)
    else
        theme.inner_shadow;
    const k_ed = if (editing) theme.accent else theme.outline;
    ui.boxEdge(rid | 0x4000_0000, kr, 7, k_bg, k_ed);
    _ = ui.button(rid, kr, 7);
    ui.fitted(ui_mod.insetXY(kr, 6, 0), key_txt, theme.caption, theme.text_primary, .bold, .center);
}

fn applyPreset(sh: *Shell, pi: usize) void {
    const p = presets[pi];
    // The islands beside the Dock are the taskbar: the Dock stays in view (its default
    // with these islands). An old autohide key would hide the clock with the Dock.
    const beside = std.mem.eql(u8, p.beside_dock, "true");
    if (beside) _ = sh.config.save("dock", "autohide", null);
    sh.config.setKey("bar", "islands", p.bar_islands);
    sh.config.setKey("bar", "island_look", p.island_look);
    sh.config.setKey("bar", "beside_dock", p.beside_dock);
    sh.config.setKey("dock", "enabled", p.dock_en);
    sh.config.setKey("switcher", "style", p.switcher);
    sh.config.setKey("appearance", "theme", p.theme_mode);
}

fn runAction(g: *Guide, act: Action) void {
    const sh = g.shell;
    const out = g.output;
    switch (act) {
        .launcher => {
            g.close();
            sh.launcher.open(out);
        },
        .terminal => _ = proc.launchShell("ghostty || foot || kitty || alacritty"),
        .switcher => {
            g.close();
            sh.switcher.open(false, true, switch (sh.config.current.switcher.style) {
                .flip => .flip,
                .cover_flow => .cover_flow,
                .grid => .grid,
                .niri => .niri,
                .umbriel => .umbriel,
            });
        },
        .close_win => sh.comp.call(.closeWindow, .{""}),
        .overview => {
            const next: config.LayoutMode = if (sh.layout_mode == .tile) .scroll else .tile;
            sh.setLayoutMode(next, true);
        },
        .edit_mode => {
            g.close();
            sh.edit_mode.open(out);
        },
        .clipboard => {
            g.close();
            sh.clipboard_ui.open(out);
        },
        .settings => _ = live_config.openSettings(),
    }
}

fn event(ctx: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const g = guideOf(ctx);
    if (g.closing) return;
    switch (ev) {
        .key => |k| {
            if (g.editing_card) |ci| {
                if (k.sym == 0xff1b) {
                    g.editing_card = null;
                    s.invalidate();
                    return;
                }
                const kn = formatKeySym(k.sym, k.ctrl, k.shift);
                if (kn.len > 0) {
                    g.custom_keys[g.active_comp][ci].set(kn);
                    g.saveKeys();
                    g.editing_card = null;
                    s.invalidate();
                }
                return;
            }
            if (k.sym == 0xff1b) g.close();
        },
        .press => |pr| {
            if (pr.button == .left and pr.id == id_sbar) {
                if (g.vscroll.drag(true, g.sbar_rect.y, g.sbar_rect.h, pr.at[1])) s.invalidate();
            }
        },
        .motion => |at| {
            if (g.vscroll.sbar.active) {
                if (g.vscroll.drag(false, g.sbar_rect.y, g.sbar_rect.h, at[1])) s.invalidate();
            }
        },
        .scroll => |sc| {
            if (g.vscroll.scrollBy(sc.dy * 26, g.sbar_rect.h)) s.invalidate();
        },
        .release => |r| {
            g.vscroll.sbar.active = false;
            if (r.button != .left) return;
            if (r.id == id_close) return g.close();
            if (r.id == id_dont_show) {
                g.shell.config.setKey("advanced", "guide_on_start", "false");
                return g.close();
            }
            if (r.id == id_provision) {
                var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
                const exe = proc.selfExe(&exe_buf);
                var arena_st: std.heap.ArenaAllocator = .init(g.shell.gpa);
                defer arena_st.deinit();
                if (keyscan.provisionOver(arena_st.allocator(), g.shell.comp.driver, exe)) {
                    g.provision_note = .merged;
                    g.rescan();
                }
                s.invalidate();
                return;
            }
            if (r.id == id_open_edit) return runAction(g, .edit_mode);
            if (r.id == id_open_set) return runAction(g, .settings);
            if (r.id == id_reset_keys) {
                for (0..n_cards) |ki| g.custom_keys[g.active_comp][ki].set("");
                g.saveKeys();
                g.editing_card = null;
                s.invalidate();
                return;
            }
            if (r.id >= id_comp_tab and r.id < id_comp_tab + n_comps) {
                g.active_comp = @intCast(r.id - id_comp_tab);
                g.editing_card = null;
                ui_mod.motion.slideIn(s, tag_cards, 0, 8);
                s.invalidate();
                return;
            }
            if (r.id >= id_preset and r.id < id_preset + presets.len) {
                const pi = r.id - id_preset;
                g.active_preset = @intCast(pi);
                applyPreset(g.shell, pi);
                s.invalidate();
                return;
            }
            if (r.id >= id_rebind and r.id < id_rebind + n_cards) {
                const ci: u8 = @intCast(r.id - id_rebind);
                const same = g.editing_card != null and g.editing_card.? == ci;
                g.editing_card = if (same) null else ci;
                s.invalidate();
                return;
            }
            if (r.id >= id_launch and r.id < id_launch + n_cards) {
                runAction(g, cards[r.id - id_launch].act);
            }
        },
        .closed => g.close(),
        else => {},
    }
}

fn formatKeySym(sym: u32, ctrl: bool, shift: bool) []const u8 {
    // Skip bare modifier presses.
    if (sym >= 0xffe1 and sym <= 0xffee) return "";
    const Static = struct {
        var buf: [32]u8 = undefined;
    };
    var w: std.Io.Writer = .fixed(&Static.buf);
    if (ctrl) w.writeAll("Ctrl + ") catch {};
    if (shift) w.writeAll("Shift + ") catch {};
    if (sym == 0xff0d) {
        w.writeAll("Enter") catch {};
    } else if (sym == 0xff09) {
        w.writeAll("Tab") catch {};
    } else if (sym == ' ') {
        w.writeAll("Space") catch {};
    } else if (sym >= 'a' and sym <= 'z') {
        w.writeByte(@intCast(sym - 'a' + 'A')) catch {};
    } else if (sym >= 0x21 and sym <= 0x7e) {
        w.writeByte(@intCast(sym)) catch {};
    } else return "";
    return w.buffered();
}

test "guide compositor profiles provide valid defaults" {
    try std.testing.expectEqualStrings("Super + D", cards[0].keys[0]);
    try std.testing.expectEqualStrings("Super + R", cards[0].keys[1]);
    try std.testing.expectEqualStrings("Super + R", cards[0].keys[2]);
    try std.testing.expectEqualStrings("Super + S", cards[3].keys[2]);
    try std.testing.expectEqualStrings("Super + I", cards[7].keys[2]);
}
