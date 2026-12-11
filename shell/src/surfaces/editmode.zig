// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Floating Desktop Studio ("calico-edit"):
//! - Compact two-zone floating Studio Bar (h=52, L3 glass, shape-aware):
//!   [ Studio ] | [ + Widgets ][ Appearance ][ Layout ] | [ Undo ][ Reset ] | [ Cancel ][ Done ]
//! - On-demand recessed-segmented popovers (includes .auto theme + rect/rounded/pill shape).
//! - Direct widget drag-move with magnetic snap guides + 4 corner resize pills + size badge.
//!   The snap targets and the "Auto align" action are in edit_snap.zig.
//! - Right-click on a widget opens its context menu: settings, reset size, remove.
//! - Snapshot/Revert on cancel/Esc; Done persists via live_config.persistEditState.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const c = @import("c");
const zui = @import("zui");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const live_config = @import("../core/live_config.zig");
const timer_mod = @import("../core/timer.zig");
const surface_mod = @import("../core/surface.zig");
const ui_mod = @import("../ui/ui.zig");
const vlist = @import("../ui/vlist.zig");
const widgets_desk = @import("widgets_desk.zig");
const edit_snap = @import("edit_snap.zig");
const edit_app = @import("edit_appearance.zig");
const edit_bar = @import("edit_bar.zig");
const edit_obj = @import("edit_objects.zig");
const edit_field = @import("edit_field.zig");
const bar_dock = @import("bar_dock.zig");
const schema = @import("edit_schema.zig");
const menu_mod = @import("menu.zig");
const wopt = @import("widgets/options.zig");
const plugins_mod = @import("../services/plugins.zig");
const shell_mod = @import("../shell.zig");

const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const namespace = "calico-edit";
pub const studio_bar_h: f32 = 52;

pub const Popover = enum(u8) { none, widgets, appearance, bar, dock, arrange, all, inspect };

pub const Drag = struct {
    /// Not `.none`: a drag of an object of edit_objects.zig.
    obj: edit_obj.DragKind = .none,
    /// The value at the start of the drag (a height).
    base: f32 = 0,
    resize: bool = false,
    idx: usize = 0,
    corner: u8 = 0,
    start: [2]f32 = .{ 0, 0 },
    orig: Rect = .{},
    moved: bool = false,
    plugin: bool = false,
};

const max_hist = 24;
const History = struct {
    items: [max_hist]config.Config = undefined,
    len: usize = 0,
    cur: usize = 0,

    fn initWith(cfg: config.Config) History {
        var h: History = .{ .len = 1, .cur = 0 };
        h.items[0] = cfg;
        return h;
    }

    fn push(h: *History, cfg: config.Config) void {
        if (h.cur + 1 < h.len) h.len = h.cur + 1;
        if (h.len == max_hist) {
            for (0..max_hist - 1) |i| h.items[i] = h.items[i + 1];
            h.len = max_hist - 1;
        }
        h.items[h.len] = cfg;
        h.cur = h.len;
        h.len += 1;
    }
};

const id_bar_bg: u32 = 0x100;
const id_pop_bg: u32 = 0x101;
const id_tab_w: u32 = 0x110; // + 0..5: the tabs, in the order of Popover
const id_undo: u32 = 0x120;
const id_redo: u32 = 0x121;
const id_reset: u32 = 0x122;
const id_cancel: u32 = 0x123;
const id_done: u32 = 0x124;
const id_pop_sbar: u32 = 0x125;
const id_grid: u32 = 0x126;

const id_w_body: u32 = 0x200; // + idx
const id_w_corner: u32 = 0x240; // + idx*4 + corner(0..3)
const id_p_body: u32 = 0x280; // + plugin idx
const id_p_corner: u32 = 0x2A0; // + plugin idx*4 + corner

const id_w_opt: u32 = 0x300; // + 0..wopt.id_span
const id_w_add: u32 = 0x310; // + WidgetKind

comptime {
    std.debug.assert(id_w_opt + wopt.id_span <= id_w_add);
}
pub const id_theme: u32 = 0x320; // + 0..5
pub const id_shape: u32 = 0x330; // + 0..2
pub const id_accent: u32 = 0x340; // + 0..5
pub const id_wall_col: u32 = 0x348;
pub const id_open_set: u32 = 0x358;
pub const id_bar_en: u32 = 0x360;
pub const id_bar_pos: u32 = 0x362; // + 0..3
const id_dock_en: u32 = 0x366;
const id_dock_pos: u32 = 0x368; // + 0..3
const id_dock_st: u32 = 0x370; // + 0..3
const id_desk_ic: u32 = 0x378;
pub const id_isl_en: u32 = 0x37A;
pub const id_isl_look: u32 = 0x37C; // + 0..1
pub const id_isl_dock: u32 = 0x37E;
pub const id_auto_align: u32 = 0x380;

pub const themes = [_]theme.ThemeMode{ .auto, .glass, .liquid, .dark, .light, .custom };
const shapes = [_]theme.ShapeStyle{ .rect, .rounded, .pill };
const bar_pos = [_]config.BarPosition{ .top, .bottom, .left, .right };
const isl_looks = [_]config.IslandLook{ .separate, .nested };
const dock_pos = [_]config.DockPosition{ .bottom, .left, .right, .top };
const dock_st = [_]config.DockStyle{ .glass, .pill, .full, .minimal };
const accents = [_]theme.AccentPreset{ .sand, .blue, .indigo, .emerald, .amber, .rose };

pub const EditMode = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    output: ?*Output = null,
    popover: Popover = .none,
    selected: ?usize = null,
    /// The selection of other objects, the grid and the band (edit_objects.zig).
    obj: edit_obj.State = .{},
    /// True while the Studio is open: a Dock that hides stays in view.
    dock_hold: bool = false,
    /// The widget of the open context menu (index and kind at open time).
    menu_idx: usize = 0,
    menu_kind: config.WidgetKind = .clock,
    drag: ?Drag = null,
    pointer: [2]f32 = .{ 0, 0 },
    /// The guide lines of the active snaps (edit_snap.zig).
    guides_x: edit_snap.Guides = .{},
    guides_y: edit_snap.Guides = .{},
    hist: ?*History = null,
    initial_cfg: config.Config = .{},
    drag_dirty: bool = false,
    app_subtab: u8 = 0,
    bar_target_isl: u8 = 0,
    closing: bool = false,
    close_timer: timer_mod.Timer = .{},
    pop_vscroll: vlist.SmoothScroll = .{},
    pop_sbar_rect: Rect = .{},
    slider_tracks: [8]Rect = @splat(.{}),
    drag_slider: ?u8 = null,

    pub fn init(em: *EditMode, shell: *Shell) void {
        em.* = .{ .shell = shell };
        em.close_timer.init(&shell.loop, em, onCloseDone) catch {};
    }

    pub fn deinit(em: *EditMode) void {
        em.finishClose();
        em.close_timer.deinit(&em.shell.loop);
    }

    pub fn isOpen(em: *const EditMode) bool {
        return em.surface != null and !em.closing;
    }

    pub fn toggle(em: *EditMode, output: ?*Output) void {
        if (em.isOpen()) em.close(true) else em.open(output);
    }

    pub fn open(em: *EditMode, output: ?*Output) void {
        const sh = em.shell;
        if (sh.lock.active() or sh.switcher.isOpen()) return;
        const o = output orelse sh.focusedOutput() orelse return;
        if (em.isOpen() and em.output == o) return;
        if (em.surface != null) {
            if (!em.closing) em.close(true);
            em.finishClose();
        }
        if (sh.popup.openPage() != .none) sh.popup.close();
        sh.preview.close();
        if (sh.launcher.isOpen()) sh.launcher.close();
        if (sh.clipboard_ui.isOpen()) sh.clipboard_ui.close();
        if (sh.desk) |d| if (d.menu.isOpen()) d.menu.close();

        const s = Surface.create(sh, o, .{
            .namespace = namespace,
            .layer = .overlay,
            .anchor = surface_mod.anchor_all,
            .exclusive = -1,
            .keyboard = .exclusive,
        }, .{ .context = em, .build = build, .event = event }) catch return;
        em.surface = s;
        em.output = o;
        em.closing = false;
        em.initial_cfg = sh.config.current;
        em.obj = .{};
        em.popover = .none;
        em.selected = null;
        em.drag = null;
        em.drag_slider = null;
        em.pop_vscroll.reset();
        em.clearGuides();
        em.drag_dirty = false;
        if (em.hist) |h| sh.gpa.destroy(h);
        em.hist = sh.gpa.create(History) catch null;
        if (em.hist) |h| h.* = History.initWith(sh.config.current);
        ui_mod.motion.slideIn(s, tag_bar, 0, -16);
        s.invalidate();
        em.holdDock(true);
    }

    pub fn cancel(em: *EditMode) void {
        const sh = em.shell;
        const old = sh.config.current;
        sh.config.current = em.initial_cfg;
        sh.config.applyLive(old);
        em.holdDock(em.dock_hold);
        em.close(false);
    }

    pub fn close(em: *EditMode, save: bool) void {
        const sh = em.shell;
        if (em.closing) return;
        em.holdDock(false);
        edit_field.stop(em);
        sh.setCursorShape(c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
        em.selected = null;
        em.closeMenu();
        em.drag = null;
        em.drag_slider = null;
        em.clearGuides();
        if (em.hist) |h| sh.gpa.destroy(h);
        em.hist = null;
        if (save) sh.config.persistEditState(em.initial_cfg);
        const s = em.surface orelse {
            em.output = null;
            em.popover = .none;
            return;
        };
        if (!ui_mod.animOn()) return em.finishClose();
        em.closing = true;
        ui_mod.motion.slideOut(s, tag_bar, 0, -14);
        if (em.popover != .none) ui_mod.motion.popOut(s, tag_pop, 0.96);
        s.setInput(&.{});
        var cfg = s.config;
        cfg.keyboard = .none;
        s.reconfigure(cfg);
        em.close_timer.after(ui_mod.motion.close_delay_ms);
    }

    fn finishClose(em: *EditMode) void {
        em.close_timer.cancel();
        if (em.surface) |s| s.destroy();
        em.surface = null;
        em.output = null;
        em.popover = .none;
        em.closing = false;
        em.pop_vscroll.sbar.active = false;
    }

    /// True when the shell context menu is open for Edit Mode.
    fn menuOpen(em: *EditMode) bool {
        const m = &em.shell.context_menu;
        return m.isOpen() and m.context == @as(*anyopaque, @ptrCast(em));
    }

    /// Close the context menu when Edit Mode owns it.
    fn closeMenu(em: *EditMode) void {
        if (em.menuOpen()) em.shell.context_menu.close();
    }

    pub fn forgetOutput(em: *EditMode, o: *Output) void {
        if (em.output == o) {
            em.close(true);
            em.finishClose();
        }
    }

    pub fn undo(em: *EditMode) void {
        const h = em.hist orelse return;
        if (h.cur == 0) return;
        h.cur -= 1;
        const old = em.shell.config.current;
        em.shell.config.current = h.items[h.cur];
        em.shell.config.applyLive(old);
        em.holdDock(em.dock_hold);
        if (em.surface) |s| s.invalidate();
    }

    /// Keeps the Dock of the output in view while the Studio is open.
    fn holdDock(em: *EditMode, on: bool) void {
        em.dock_hold = on;
        const o = em.output orelse return;
        if (o.bar) |b| return bar_dock.syncHold(b);
        if (o.dock) |d| d.hold(on);
    }

    pub fn redo(em: *EditMode) void {
        const h = em.hist orelse return;
        if (h.cur + 1 >= h.len) return;
        h.cur += 1;
        const old = em.shell.config.current;
        em.shell.config.current = h.items[h.cur];
        em.shell.config.applyLive(old);
        em.holdDock(em.dock_hold);
        if (em.surface) |s| s.invalidate();
    }

    pub fn applyMut(em: *EditMode, next: config.Config, push: bool) void {
        const sh = em.shell;
        const old = sh.config.current;
        sh.config.current = next;
        sh.config.applyLive(old);
        em.holdDock(em.dock_hold);
        if (push) if (em.hist) |h| h.push(next);
        if (em.surface) |s| s.invalidate();
    }

    fn clearGuides(em: *EditMode) void {
        em.guides_x = .{};
        em.guides_y = .{};
    }

    /// The rectangle of the drag `d` after a pointer move of `delta` and the
    /// magnetic snap. Keeps the guide lines of the snap for the next frame.
    pub fn snapDrag(
        em: *EditMode,
        d: *const Drag,
        delta: [2]f32,
        grab: edit_snap.Grab,
        others: *const Rects,
        fr: edit_snap.Frame,
        lim: edit_snap.Limits,
    ) Rect {
        const o = &d.orig;
        const want: Rect = .{
            .x = if (grab.x == .hi) o.x else o.x + delta[0],
            .y = if (grab.y == .hi) o.y else o.y + delta[1],
            .w = switch (grab.x) {
                .all => o.w,
                .lo => o.w - delta[0],
                .hi => o.w + delta[0],
            },
            .h = switch (grab.y) {
                .all => o.h,
                .lo => o.h - delta[1],
                .hi => o.h + delta[1],
            },
        };
        const res = edit_snap.snap(want, grab, others.slice(), fr, lim);
        em.guides_x = res.gx;
        em.guides_y = res.gy;
        return res.rect;
    }

    pub fn command(em: *EditMode, rest: []const u8, w: *std.Io.Writer) void {
        const eql = std.mem.eql;
        var words = std.mem.tokenizeScalar(u8, rest, ' ');
        const sub = words.next() orelse "toggle";
        if (eql(u8, sub, "toggle")) {
            em.toggle(null);
        } else if (eql(u8, sub, "enter") or eql(u8, sub, "open")) {
            em.open(null);
        } else if (eql(u8, sub, "exit") or eql(u8, sub, "close")) {
            em.close(true);
        } else if (eql(u8, sub, "cancel")) {
            em.cancel();
        } else if (eql(u8, sub, "undo")) {
            em.undo();
        } else if (eql(u8, sub, "reset")) {
            if (em.isOpen()) handleClick(em, id_reset);
        } else if (eql(u8, sub, "popover")) {
            const p = words.next() orelse "none";
            em.popover = std.meta.stringToEnum(Popover, p) orelse .none;
            em.pop_vscroll.reset();
            if (em.surface) |s| {
                if (em.popover != .none) ui_mod.motion.slideIn(s, tag_pop, 0, -10);
                s.invalidate();
            }
        } else if (eql(u8, sub, "state")) {
            const cfg = em.shell.config.current;
            const can_undo = if (em.hist) |h| h.cur > 0 else false;
            const wn = if (cfg.widgets.enabled) cfg.widgetList().n else 0;
            const fmt = "edit open={} bar_h={d:.0} popover={s} widgets={d}" ++
                " theme={s} shape={s} undo={}\n";
            w.print(fmt, .{
                em.isOpen(), studio_bar_h,                   @tagName(em.popover),
                wn,          @tagName(cfg.appearance.theme), @tagName(cfg.appearance.shape),
                can_undo,
            }) catch {};
            edit_obj.writeState(em, w);
            return;
        } else switch (edit_obj.command(em, sub, words.rest(), w)) {
            .ok => {},
            .failed => return,
            .unknown => {
                w.print("unknown edit command: {s}\n", .{rest}) catch {};
                return;
            },
        }
        w.writeAll("ok\n") catch {};
    }
};

fn onCloseDone(ctx: *anyopaque) void {
    const em = emOf(ctx);
    if (em.closing) em.finishClose();
}

fn emOf(ctx: *anyopaque) *EditMode {
    return @ptrCast(@alignCast(ctx));
}

/// The texts of the studio bar and their widths in the current language.
const StudioText = struct {
    title: []const u8,
    title_w: f32,
    /// In the order of Popover: add, appearance, bar, dock, desktop, all.
    tabs: [6][]const u8,
    tab_w: f32,
    btns: [5][]const u8, // done, cancel, reset, undo, redo
    btn_w: [5]f32,

    fn of(ui: *Ui) StudioText {
        var s: StudioText = .{
            .title = i18n.t("surfaces.edit.title"),
            .title_w = 0,
            .tabs = .{
                i18n.t("surfaces.edit.tab_add"),
                i18n.t("surfaces.edit.tab_appearance"),
                i18n.t("surfaces.edit.tab_bar"),
                i18n.t("surfaces.edit.tab_dock"),
                i18n.t("surfaces.edit.tab_desktop"),
                i18n.t("surfaces.edit.tab_all"),
            },
            .tab_w = 0,
            .btns = .{
                i18n.t("surfaces.edit.accept"),
                i18n.t("surfaces.common.cancel"),
                i18n.t("surfaces.edit.reset"),
                i18n.t("surfaces.edit.undo"),
                i18n.t("surfaces.edit.redo"),
            },
            .btn_w = undefined,
        };
        s.title_w = @ceil(ui.textWidth(s.title, theme.body, .bold));
        for (s.tabs) |t| s.tab_w = @max(
            s.tab_w,
            @ceil(ui.textWidth(t, theme.footnote, .medium)) + 20,
        );
        s.btn_w[0] = @max(60, @ceil(ui.textWidth(s.btns[0], theme.body, .bold)) + 24);
        for (1..s.btns.len) |i| s.btn_w[i] = @max(
            52,
            @ceil(ui.textWidth(s.btns[i], theme.footnote, .medium)) + 20,
        );
        return s;
    }

    /// The tab control is at least 380 wide.
    fn segW(s: StudioText) f32 {
        return @max(380, s.tab_w * 6);
    }

    /// The bar width that shows all texts in full. 38: the grid switch.
    fn need(s: StudioText) f32 {
        var w = 22 + s.title_w + 12 + s.segW() + 10 + 38 + 12;
        for (s.btn_w) |bw| w += bw + 6;
        return w;
    }
};

fn studioBarRect(ui: *Ui, bar_cfg: config.Config.Bar) Rect {
    const w: f32 = @min(@max(860, StudioText.of(ui).need()), ui.width - 32);
    const top_y: f32 = if (bar_cfg.enabled and bar_cfg.position == .top)
        @as(f32, @floatFromInt(bar_cfg.height)) + 14
    else
        16;
    return .{ .x = @round((ui.width - w) / 2), .y = top_y, .w = w, .h = studio_bar_h };
}

pub fn drawSeg(
    ui: *Ui,
    base: u32,
    r: Rect,
    labels: []const []const u8,
    sel: ?usize,
) void {
    const n: f32 = @floatFromInt(@max(labels.len, 1));
    const tr = theme.trackRadius(r.h);
    const hr = theme.controlRadius(r.h - 6);
    const tbg = if (theme.is_light) theme.track else theme.inner_shadow;
    const thumb = if (theme.is_light)
        theme.rgb(0xFFFFFF, 0.94)
    else
        theme.alpha(theme.rim_top, 0.24);
    ui.boxEdge(0, r, tr, tbg, theme.outline);
    const sw = (r.w - 6) / n;
    for (labels, 0..) |l, i| {
        const fi: f32 = @floatFromInt(i);
        const sr: Rect = .{ .x = r.x + 3 + sw * fi, .y = r.y + 3, .w = sw, .h = r.h - 6 };
        const id = base + @as(u32, @intCast(i));
        const on = sel != null and sel.? == i;
        if (on) {
            ui.glide(base | 0x0100_0000, sr, hr, thumb);
            ui.boxEdge(base | 0x0200_0000, sr, hr, theme.clear, theme.alpha(theme.accent, 0.45));
        } else {
            const hv = if (ui.hover == id) theme.hover else theme.clear;
            ui.box(id | 0x4000_0000, sr, hr, hv);
        }
        ui.hit(sr, id);
        const col = if (on) theme.text_primary else theme.text_secondary;
        const lr = ui_mod.insetXY(sr, 4, 0);
        ui.fitted(lr, l, theme.footnote, col, if (on) .bold else .medium, .center);
    }
}

pub fn popToggle(
    ui: *Ui,
    id: u32,
    ix: f32,
    y: f32,
    iw: f32,
    txt: []const u8,
    on: bool,
) void {
    const lr: Rect = .{ .x = ix, .y = y, .w = iw - 60, .h = 24 };
    ui.label(lr, txt, theme.body, theme.text_primary, .medium, .start);
    ui.toggle(id, .{ .x = ix + iw - 44, .y = y - 2, .w = 44, .h = 28 }, on);
}

pub fn studioBtn(
    ui: *Ui,
    id: ?u32,
    r: Rect,
    rad: f32,
    fill: zui.Color,
    edge: ?zui.Color,
    txt: []const u8,
    fg: zui.Color,
    bold: bool,
) void {
    const tag_bg: zui.Tag = if (id) |hid| hid | 0x4000_0000 else 0;
    if (edge) |e| ui.boxEdge(tag_bg, r, rad, fill, e) else ui.box(tag_bg, r, rad, fill);
    if (id) |hid| _ = ui.button(hid, r, rad);
    const sz = if (bold) theme.body else theme.footnote;
    ui.label(r, txt, sz, fg, if (bold) .bold else .medium, .center);
}

fn drawStudioBar(em: *EditMode, ui: *Ui, bar: Rect) void {
    const r = theme.trackRadius(bar.h);
    ui.glass(bar, .l3, r);
    ui.hit(bar, id_bar_bg);

    const bx = bar.x + 14;
    const cy = bar.y + bar.h / 2;
    ui.icon(.{ .x = bx, .y = cy - 8, .w = 16, .h = 16 }, .sparkle, theme.accent);
    const st = StudioText.of(ui);
    const br_r: Rect = .{ .x = bx + 22, .y = bar.y, .w = st.title_w, .h = bar.h };
    ui.label(br_r, st.title, theme.body, theme.text_primary, .bold, .start);

    // The buttons on the right side. The width of a button follows its text.
    const btn_h: f32 = 32;
    const by = bar.y + (bar.h - btn_h) / 2;
    const br = theme.controlRadius(btn_h);
    const can_undo = if (em.hist) |h| h.cur > 0 else false;
    const can_redo = if (em.hist) |h| h.cur + 1 < h.len else false;
    const ids = [_]?u32{
        id_done,
        id_cancel,
        id_reset,
        if (can_undo) id_undo else null,
        if (can_redo) id_redo else null,
    };
    var x = bar.x + bar.w - 12;
    for (st.btns, ids, 0..) |txt, id, i| {
        x -= st.btn_w[i];
        const rr: Rect = .{ .x = x, .y = by, .w = st.btn_w[i], .h = btn_h };
        if (i == 0) {
            studioBtn(ui, id, rr, br, theme.primary_btn, null, txt, theme.on_primary_btn, true);
        } else {
            const fill = if (i == 1) theme.card_hover else theme.card;
            const fg = if (id == null) theme.text_tertiary else theme.text_primary;
            studioBtn(ui, id, rr, br, fill, theme.outline, txt, fg, false);
        }
        x -= 6;
    }
    // The grid switch (edit_objects.zig).
    const grid_on = em.obj.grid_on;
    const grid_r: Rect = .{ .x = x - 32, .y = by, .w = 32, .h = btn_h };
    const grid_fill = if (grid_on) theme.alpha(theme.accent, 0.24) else theme.card;
    studioBtn(ui, id_grid, grid_r, br, grid_fill, theme.outline, "", theme.text_primary, false);
    const grid_col = if (grid_on) theme.accent else theme.text_secondary;
    ui.icon(ui_mod.centered(grid_r, 14, 14), .grid, grid_col);

    // The tabs are between the title and the buttons.
    const seg_x = br_r.x + st.title_w + 12;
    const seg_room = @max(0, grid_r.x - 10 - seg_x);
    const seg_r: Rect = .{ .x = seg_x, .y = bar.y + 9, .w = @min(seg_room, st.segW()), .h = 34 };
    const active_tab: ?usize = switch (em.popover) {
        .none, .inspect => null,
        else => @as(usize, @backingInt(em.popover)) - 1,
    };
    drawSeg(ui, id_tab_w, seg_r, &st.tabs, active_tab);
}

/// The widget options that the widgets popover shows, in display order.
/// The settings page shows the same list (settings/pages_widgets.zig).
pub fn widgetOptions() []const wopt.Option {
    return &wopt.all;
}

/// Height of one option row in the widgets popover.
const pop_row_h: f32 = 36;
/// Height of one "add widget" card in the widgets popover.
const add_card_h: f32 = 62;
/// Height of the widgets popover: option rows, the hint and the add cards.
const widgets_pop_h: f32 = blk: {
    const rows: f32 = @floatFromInt((wopt.kinds.len + 1) / 2);
    const opts: f32 = @floatFromInt(widgetOptions().len);
    break :blk 32 + pop_row_h * opts + 2 + 24 + rows * (add_card_h + 10) - 10;
};

/// One stepper row of a popover: the label at the left, then - value +.
/// The minus button has id `base`, the plus button has id `base + 1`.
pub fn popStepper(
    ui: *Ui,
    base: u32,
    ix: f32,
    y: f32,
    iw: f32,
    txt: []const u8,
    value: []const u8,
) void {
    const bw: f32 = 28;
    const vw: f32 = @max(52, @ceil(ui.textWidth(value, theme.footnote, .medium)) + 12);
    const lr: Rect = .{ .x = ix, .y = y, .w = iw - 2 * bw - vw - 8, .h = 24 };
    ui.fitted(lr, txt, theme.body, theme.text_primary, .medium, .start);
    const plus_r: Rect = .{ .x = ix + iw - bw, .y = y - 2, .w = bw, .h = bw };
    const val_r: Rect = .{ .x = plus_r.x - vw, .y = y - 2, .w = vw, .h = bw };
    const minus_r: Rect = .{ .x = val_r.x - bw, .y = y - 2, .w = bw, .h = bw };
    const rad = theme.controlRadius(bw);
    const parts = [_]struct { r: Rect, id: u32, icon: ui_mod.Icon }{
        .{ .r = minus_r, .id = base, .icon = .minus },
        .{ .r = plus_r, .id = base + 1, .icon = .plus },
    };
    for (parts) |p| {
        ui.boxEdge(0, p.r, rad, theme.card_hover, theme.outline);
        _ = ui.button(p.id, p.r, rad);
        ui.icon(ui_mod.centered(p.r, 14, 14), p.icon, theme.text_primary);
    }
    ui.label(val_r, value, theme.footnote, theme.text_secondary, .medium, .center);
}

const tag_bar = ui_mod.tag("edit.bar", 0);
const tag_pop = ui_mod.tag("edit.pop", 0);
const tag_pop_scroll = ui_mod.tag("edit.pop_scroll", 0);

fn drawPopover(em: *EditMode, ui: *Ui, bar: Rect) void {
    if (em.popover == .none) return;
    ui.push(tag_pop, .{});
    defer ui.pop();
    const cfg = em.shell.config.current;
    const pw: f32 = if (em.popover == .inspect) 360 else 440;
    const raw_h: f32 = switch (em.popover) {
        .none => 0,
        .widgets => widgets_pop_h + edit_obj.add_cards_h,
        .appearance => edit_app.contentHeight(em, cfg),
        .bar => edit_bar.contentHeight(em, cfg) + edit_obj.barExtraHeight() + 8,
        .dock => edit_obj.dockHeight(),
        .arrange => edit_obj.deskHeight(),
        .all => edit_obj.allHeight(em),
        .inspect => edit_obj.inspectHeight(em, &cfg),
    };
    const py = bar.y + bar.h + 10;
    const max_h = @max(@as(f32, 180), ui.height - py - 18);
    const ph = @min(raw_h, max_h);
    em.pop_vscroll.extent = raw_h;
    if (em.pop_vscroll.step(ui.now_ns, ph)) ui.retry = true;
    const sy = ui.snap(em.pop_vscroll.pos);

    const max_px = @max(@as(f32, 16), ui.width - pw - 16);
    // The inspector is at the side that has no selected item.
    const mid_px = @round(bar.x + (bar.w - pw) / 2);
    const side_px: f32 = if (edit_obj.inspectLeft(em, ui.width)) 16 else max_px;
    const px = std.math.clamp(if (em.popover == .inspect) side_px else mid_px, 16, max_px);
    const pr: Rect = .{ .x = px, .y = py, .w = pw, .h = ph };
    ui.glass(pr, .l3, theme.r_l);
    ui.hit(pr, id_pop_bg);

    const pad: f32 = 16;
    const sbar_pad: f32 = if (raw_h > ph + 1) 12 else 0;
    const ix = pr.x + pad;
    const iw = pr.w - 2 * pad - sbar_pad;
    em.pop_sbar_rect = .{ .x = pr.x + 2, .y = pr.y, .w = pr.w - 6, .h = pr.h };
    const clip_r: Rect = .{ .x = pr.x + 4, .y = pr.y + 4, .w = pr.w - 8, .h = pr.h - 8 };
    ui.push(0, .{ .clip = .{ .rect = clip_r, .radius = theme.r_l } });
    ui.push(tag_pop_scroll, .{ .transform = .{ 1, 0, 0, 1, 0, -sy } });
    var y = pr.y + pad;

    switch (em.popover) {
        .none => {},
        .widgets => {
            var vbuf: [16]u8 = undefined;
            for (widgetOptions(), 0..) |o, i| {
                const base = id_w_opt + 2 * @as(u32, @intCast(i));
                switch (o.control) {
                    .toggle => popToggle(
                        ui,
                        base,
                        ix,
                        y,
                        iw,
                        wopt.label(i),
                        wopt.isOn(cfg.widgets, i),
                    ),
                    .stepper => popStepper(
                        ui,
                        base,
                        ix,
                        y,
                        iw,
                        wopt.label(i),
                        wopt.valueText(&vbuf, cfg.widgets, i),
                    ),
                }
                y += pop_row_h;
            }
            y += 2;
            const hr: Rect = .{ .x = ix, .y = y, .w = iw, .h = 18 };
            ui.label(
                hr,
                i18n.t("surfaces.edit.add_hint"),
                theme.caption,
                theme.text_tertiary,
                .medium,
                .start,
            );
            y += 24;
            y = edit_obj.drawAddCards(ui, ix, y, iw);
            const cw = (iw - 10) / 2;
            for (wopt.kinds, 0..) |k, i| {
                const col: f32 = @floatFromInt(i % 2);
                const row: f32 = @floatFromInt(i / 2);
                const cr: Rect = .{
                    .x = ix + col * (cw + 10),
                    .y = y + row * (add_card_h + 10),
                    .w = cw,
                    .h = add_card_h,
                };
                ui.boxEdge(0, cr, theme.r_m, theme.card, theme.outline);
                _ = ui.button(id_w_add + @as(u32, @intCast(i)), cr, theme.r_m);
                const tr: Rect = .{ .x = cr.x + 12, .y = cr.y + 10, .w = cr.w - 24, .h = 20 };
                const sr: Rect = .{ .x = cr.x + 12, .y = cr.y + 32, .w = cr.w - 24, .h = 18 };
                ui.label(tr, wopt.kindTitle(k), theme.body, theme.text_primary, .bold, .start);
                ui.fitted(
                    sr,
                    wopt.kindSub(k),
                    theme.caption,
                    theme.text_secondary,
                    .regular,
                    .start,
                );
            }
        },
        .appearance => edit_app.draw(em, ui, ix, y, iw),
        .bar => {
            edit_bar.draw(em, ui, ix, y, iw);
            const more_y = y + edit_bar.contentHeight(em, cfg) - 16;
            edit_obj.drawBarExtra(em, ui, ix, more_y, iw);
        },
        .dock => edit_obj.drawDock(em, ui, ix, y, iw),
        .arrange => edit_obj.drawDesk(em, ui, ix, y, iw),
        .all => edit_obj.drawAll(em, ui, ix, y, iw),
        .inspect => edit_obj.drawInspect(em, ui, ix, y, iw),
    }
    ui.pop();
    ui.pop();
    ui.scrollbarWithId(id_pop_sbar, em.pop_sbar_rect, raw_h, em.pop_vscroll.pos);
}

pub fn pluginRect(pl: *const plugins_mod.Plugin, w: f32, h: f32, bar: config.Config.Bar) Rect {
    return widgets_desk.resolvePluginRect(pl.x, pl.y, pl.w, pl.h, w, h, bar);
}

pub fn invalidateDesktops(sh: *Shell) void {
    for (&sh.outputs) |*o| if (o.used) if (o.desktop) |d| d.surface.invalidate();
}

fn drawSelFrame(ui: *Ui, r: Rect, bid: u32, fill: zui.Color, edge: zui.Color, ew: f32) void {
    const halo_r = if (theme.shape == .rect) @as(f32, 0) else theme.r_l + 3;
    ui.scene.item(0, .{ .box = .{
        .rect = .{ .x = r.x - 3, .y = r.y - 3, .w = r.w + 6, .h = r.h + 6 },
        .radii = @splat(halo_r),
        .fill = .{ .color = fill },
        .edge = .{ .color = edge, .width = ew },
    } });
    ui.hit(r, bid);
}

fn drawCornerHandle(ui: *Ui, pt: [2]f32, id: u32) void {
    const cr: f32 = if (theme.shape == .rect) 0 else 5;
    const hr: Rect = .{ .x = pt[0] - 5, .y = pt[1] - 5, .w = 10, .h = 10 };
    ui.boxEdge(0, hr, cr, theme.rgb(0xFFFFFF, 0.96), theme.accent);
    ui.hit(.{ .x = pt[0] - 9, .y = pt[1] - 9, .w = 18, .h = 18 }, id);
}

fn drawWidgetsOverlay(em: *EditMode, ui: *Ui) void {
    const cfg = em.shell.config.current;
    if (!cfg.widgets.enabled) return;
    const wl = cfg.widgetList();
    for (wl.slice(), 0..) |spec, i| {
        const r = widgets_desk.resolveRectForBar(spec, ui.width, ui.height, cfg.bar);
        const sel = em.selected != null and em.selected.? == i;
        const bid = id_w_body + @as(u32, @intCast(i));
        const hov = ui.hover == bid;
        const def_e = theme.alpha(theme.outline, 0.8);
        const edge = if (sel) theme.accent else if (hov) theme.rim_top else def_e;
        const fl = if (sel) theme.alpha(theme.accent, 0.08) else theme.clear;
        drawSelFrame(ui, r, bid, fl, edge, if (sel) 2 else 1);
        if (sel) {
            const rw: u32 = @intFromFloat(r.w);
            const rh: u32 = @intFromFloat(r.h);
            const sz_txt = ui.fmt("{d}×{d}", .{ rw, rh });
            const bw = ui.textWidth(sz_txt, theme.caption, .medium) + 14;
            const br: Rect = .{ .x = r.x + 8, .y = r.y - 12, .w = bw, .h = 22 };
            ui.boxEdge(0, br, theme.controlRadius(22), theme.glass_l3, theme.outline);
            ui.label(br, sz_txt, theme.caption, theme.text_primary, .medium, .center);
            const corners = [4][2]f32{
                .{ r.x, r.y }, .{ r.x + r.w, r.y }, .{ r.x + r.w, r.y + r.h }, .{ r.x, r.y + r.h },
            };
            for (corners, 0..) |pt, ci| {
                drawCornerHandle(ui, pt, id_w_corner + @as(u32, @intCast(i * 4 + ci)));
            }
        }
    }
    for (em.shell.plugins.slice(), 0..) |*p, pi| {
        if (!p.isWidget()) continue;
        const r = pluginRect(p, ui.width, ui.height, cfg.bar);
        const pid = id_p_body + @as(u32, @intCast(pi));
        const p_fill: f32 = if (edit_obj.pluginPicked(em, pi)) 0.16 else 0.06;
        drawSelFrame(ui, r, pid, theme.alpha(theme.accent, p_fill), theme.accent, 1.5);
        const cid = id_p_corner + @as(u32, @intCast(pi * 4 + 2));
        drawCornerHandle(ui, .{ r.x + r.w, r.y + r.h }, cid);
    }
}

fn build(ctx: *anyopaque, ui: *Ui) void {
    const em = emOf(ctx);
    ui.box(0, ui.bounds(), 0, theme.rgb(0x000000, if (theme.is_light) 0.10 else 0.22));
    const snap_c = theme.alpha(theme.accent, 0.75);
    for (em.guides_x.slice()) |gx| {
        ui.box(0, .{ .x = gx, .y = 0, .w = 1, .h = ui.height }, 0, snap_c);
    }
    for (em.guides_y.slice()) |gy| {
        ui.box(0, .{ .x = 0, .y = gy, .w = ui.width, .h = 1 }, 0, snap_c);
    }
    edit_obj.drawGrid(em, ui);
    drawWidgetsOverlay(em, ui);
    edit_obj.drawOverlay(em, ui);
    const bar = studioBarRect(ui, em.shell.config.current.bar);
    ui.push(tag_bar, .{});
    drawStudioBar(em, ui, bar);
    ui.pop();
    drawPopover(em, ui, bar);
}

/// The size limits of a plugin widget resize.
const plugin_limits: edit_snap.Limits = .{ .min_w = 160, .min_h = 90, .max_w = 800, .max_h = 600 };

comptime {
    std.debug.assert(config.max_widgets <= edit_snap.max_rects);
}

/// The alignment frame of an output: its size, the work area of the widgets
/// (the limits of widgets_desk.resolveRectForBar) and the gap of neighbours.
pub fn snapFrame(w: f32, h: f32, bar: config.Config.Bar) edit_snap.Frame {
    const m = widgets_desk.margin;
    const clear = widgets_desk.barClearance(bar);
    return .{
        .out_w = w,
        .out_h = h,
        .area = .{ .x = m, .y = clear[0], .w = w - 2 * m, .h = h - clear[0] - clear[1] },
        .gap = m,
    };
}

/// A list of widget rectangles of one output (output-local logical px).
pub const Rects = struct {
    items: [config.max_widgets + plugins_mod.max_plugins]Rect = undefined,
    n: usize = 0,

    pub fn slice(l: *const Rects) []const Rect {
        return l.items[0..l.n];
    }

    /// Adds the desktop widgets. `skip` is the index of a widget to leave out.
    pub fn addWidgets(l: *Rects, em: *const EditMode, w: f32, h: f32, skip: ?usize) void {
        const cfg = &em.shell.config.current;
        if (!cfg.widgets.enabled) return;
        const wl = cfg.widgetList();
        for (wl.slice(), 0..) |spec, i| {
            if (skip != null and skip.? == i) continue;
            l.items[l.n] = widgets_desk.resolveRectForBar(spec, w, h, cfg.bar);
            l.n += 1;
        }
    }

    /// Adds the plugin widgets. `skip` is the index of a plugin to leave out.
    pub fn addPlugins(l: *Rects, em: *const EditMode, w: f32, h: f32, skip: ?usize) void {
        for (em.shell.plugins.slice(), 0..) |*p, i| {
            if (!p.isWidget()) continue;
            if (skip != null and skip.? == i) continue;
            l.items[l.n] = pluginRect(p, w, h, em.shell.config.current.bar);
            l.n += 1;
        }
    }
};

/// "Auto align": tidies the desktop widgets of `next` with the rule of
/// edit_snap.autoAlign. Returns false when no widget moves.
/// The plugin widgets stay in position and give targets. A plugin keeps its
/// position in its manifest, so an undo step cannot restore it.
fn autoAlign(em: *EditMode, next: *config.Config) bool {
    const s = em.surface orelse return false;
    if (!next.widgets.enabled) return false;
    const out_w: f32 = @floatFromInt(@max(1, s.width));
    const out_h: f32 = @floatFromInt(@max(1, s.height));
    const wl = wopt.list(next);
    var rects: [config.max_widgets]Rect = undefined;
    for (wl.slice(), 0..) |spec, i| {
        rects[i] = widgets_desk.resolveRectForBar(spec, out_w, out_h, next.bar);
    }
    var fixed: Rects = .{};
    fixed.addPlugins(em, out_w, out_h, null);
    const fr = snapFrame(out_w, out_h, next.bar);
    if (!edit_snap.autoAlign(rects[0..wl.n], fixed.slice(), fr)) return false;
    var moved = false;
    for (rects[0..wl.n], 0..) |r, i| {
        const old = widgets_desk.resolveRectForBar(wl.items[i], out_w, out_h, next.bar);
        if (r.x == old.x and r.y == old.y) continue;
        wl.items[i].x = widgets_desk.specXFromRect(r.x, r.w, out_w);
        wl.items[i].y = @intFromFloat(std.math.clamp(@round(r.y), 0, out_h));
        moved = true;
    }
    return moved;
}

fn handleClick(em: *EditMode, id: u32) void {
    if (edit_field.click(em, id)) return;
    const sh = em.shell;
    var next = sh.config.current;
    switch (id) {
        id_done => return em.close(true),
        id_cancel => return em.cancel(),
        id_undo => return em.undo(),
        id_redo => return em.redo(),
        id_grid => {
            em.obj.grid_on = !em.obj.grid_on;
            if (em.surface) |s| s.invalidate();
            return;
        },
        id_reset => {
            // Reset discards the changes of this session. With no change in the
            // session, it gives the default widgets.
            const changed = if (em.hist) |h| h.len > 1 else false;
            if (changed) {
                next = em.initial_cfg;
            } else {
                next.widgets.items = config.defaultWidgets();
                next.widgets.enabled = true;
            }
            em.selected = null;
            em.obj.clear();
            return em.applyMut(next, true);
        },
        id_tab_w...id_tab_w + 5 => {
            const want: Popover = @fromBackingInt(@intCast(id - id_tab_w + 1));
            em.popover = if (em.popover == want) .none else want;
            em.pop_vscroll.reset();
            if (em.surface) |s| {
                if (em.popover != .none) ui_mod.motion.slideIn(s, tag_pop, 0, -10);
                s.invalidate();
            }
            return;
        },
        id_wall_col => next.appearance.wallpaper_colors = !next.appearance.wallpaper_colors,
        id_open_set => {
            em.close(true);
            _ = live_config.openSettings();
            return;
        },
        id_bar_en => next.bar.enabled = !next.bar.enabled,
        id_isl_en => next.bar.islands = !next.barIslands(),
        id_isl_dock => next.bar.beside_dock = !next.besideWanted(),
        id_auto_align => if (!autoAlign(em, &next)) return,
        id_dock_en => next.dock.enabled = !next.dock.enabled,
        id_desk_ic => next.desktop.icons = !next.desktop.icons,
        else => {
            if (id >= id_w_opt and id < id_w_opt + wopt.id_span) {
                wopt.change(&next.widgets, id - id_w_opt);
            } else if (id >= id_w_add and id < id_w_add + wopt.kinds.len) {
                next.widgets.enabled = true;
                if (!wopt.add(&next, wopt.kinds[id - id_w_add])) return;
                em.selected = wopt.list(&next).n - 1;
                em.popover = .none;
            } else if (id >= id_theme and id < id_theme + themes.len) {
                next.appearance.theme = themes[id - id_theme];
            } else if (id >= id_shape and id < id_shape + shapes.len) {
                next.appearance.shape = shapes[id - id_shape];
            } else if (id >= id_accent and id < id_accent + accents.len) {
                next.appearance.accent = accents[id - id_accent];
                next.appearance.wallpaper_colors = false;
            } else if (id >= id_bar_pos and id < id_bar_pos + bar_pos.len) {
                next.bar.position = bar_pos[id - id_bar_pos];
            } else if (id >= id_isl_look and id < id_isl_look + isl_looks.len) {
                next.bar.island_look = isl_looks[id - id_isl_look];
            } else if (id >= id_dock_pos and id < id_dock_pos + dock_pos.len) {
                next.dock.position = dock_pos[id - id_dock_pos];
            } else if (id >= id_dock_st and id < id_dock_st + dock_st.len) {
                next.dock.style = dock_st[id - id_dock_st];
            } else if (edit_app.handleClick(em, id, &next)) {
                // applied
            } else if (schema.handleClick(id, &next) or edit_obj.handleClick(em, id, &next) or
                edit_bar.handleClick(em, id, &next))
            {
                // applied
            } else return;
        },
    }
    em.applyMut(next, true);
}

/// Menu ids of the widget context menu.
const menu_settings: u32 = 1;
const menu_reset_size: u32 = 2;
const menu_remove: u32 = 3;

/// The default size (w, h) of a widget kind.
pub fn defaultSize(kind: config.WidgetKind) [2]u16 {
    const spec = wopt.defaultSpec(kind, 0);
    return .{ spec.w, spec.h };
}

/// Right-click on a widget: select the widget and open its context menu.
/// The menu uses the overlay layer, so it shows above the Edit Mode surface.
fn openWidgetMenu(em: *EditMode, s: *Surface, id: u32, at: [2]f32) void {
    const is_wc = id >= id_w_corner and id < id_w_corner + config.max_widgets * 4;
    const is_wb = id >= id_w_body and id < id_w_body + config.max_widgets;
    if (!is_wc and !is_wb) return;
    const idx = if (is_wc) (id - id_w_corner) / 4 else id - id_w_body;
    const wl = em.shell.config.current.widgetList();
    if (idx >= wl.n) return;
    const output = em.output orelse return;
    const sp = wl.items[idx];
    em.selected = idx;
    em.popover = .none;
    em.menu_idx = idx;
    em.menu_kind = sp.kind;
    const size = defaultSize(sp.kind);
    const entries = [_]menu_mod.Entry{
        .{
            .id = menu_settings,
            .label = i18n.t("surfaces.edit.widget_settings"),
            .icon = .settings,
        },
        .{
            .id = menu_reset_size,
            .label = i18n.t("surfaces.edit.widget_reset_size"),
            .icon = .restart,
            .enabled = sp.w != size[0] or sp.h != size[1],
        },
        .{ .kind = .separator },
        .{
            .id = menu_remove,
            .label = i18n.t("surfaces.edit.widget_remove"),
            .icon = .trash,
            .danger = true,
        },
    };
    const out: [2]f32 = .{ @floatFromInt(@max(1, s.width)), @floatFromInt(@max(1, s.height)) };
    em.shell.context_menu.openOn(.overlay, output, at, out, &entries, em, onWidgetMenu);
    s.invalidate();
}

/// Run the selected action of the widget context menu.
fn onWidgetMenu(ctx: *anyopaque, id: u32) void {
    const em = emOf(ctx);
    if (!em.isOpen()) return;
    var next = em.shell.config.current;
    const wl = wopt.list(&next);
    const idx = em.menu_idx;
    // An undo while the menu was open can move or remove the widget.
    if (idx >= wl.n or wl.items[idx].kind != em.menu_kind) return;
    switch (id) {
        menu_settings => {
            em.close(true);
            _ = live_config.openSettingsPage("desktop");
        },
        menu_reset_size => {
            const size = defaultSize(em.menu_kind);
            wl.items[idx].w = size[0];
            wl.items[idx].h = size[1];
            em.applyMut(next, true);
        },
        menu_remove => {
            if (!wopt.remove(&next, idx)) return;
            em.selected = null;
            em.applyMut(next, true);
        },
        else => {},
    }
}

fn event(ctx: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const em = emOf(ctx);
    if (em.closing) {
        if (ev == .closed) em.finishClose();
        return;
    }
    const cfg = em.shell.config.current;
    const out_w: f32 = @floatFromInt(@max(1, s.width));
    const out_h: f32 = @floatFromInt(@max(1, s.height));
    switch (ev) {
        .press => |p| {
            if (p.button != .left) return;
            em.pointer = p.at;
            if (edit_obj.press(em, p.id, p.at)) return s.invalidate();
            const wl = cfg.widgetList();
            const is_wc = p.id >= id_w_corner and p.id < id_w_corner + config.max_widgets * 4;
            const is_wb = p.id >= id_w_body and p.id < id_w_body + config.max_widgets;
            const is_pc = p.id >= id_p_corner and p.id < id_p_corner + plugins_mod.max_plugins * 4;
            const is_pb = p.id >= id_p_body and p.id < id_p_body + plugins_mod.max_plugins;
            if (is_wc or is_wb) {
                const idx = if (is_wc) (p.id - id_w_corner) / 4 else p.id - id_w_body;
                if (idx < wl.n) {
                    em.selected = idx;
                    edit_obj.pickWidget(em, idx, is_wb);
                    const sp = wl.items[idx];
                    const orig = widgets_desk.resolveRectForBar(sp, out_w, out_h, cfg.bar);
                    em.drag = .{
                        .resize = is_wc,
                        .idx = idx,
                        .corner = if (is_wc) @intCast((p.id - id_w_corner) % 4) else 0,
                        .start = p.at,
                        .orig = orig,
                    };
                    em.drag_dirty = false;
                    s.invalidate();
                }
                return;
            }
            if (is_pc or is_pb) {
                const idx = if (is_pc) (p.id - id_p_corner) / 4 else p.id - id_p_body;
                if (idx < em.shell.plugins.n) {
                    const orig = pluginRect(&em.shell.plugins.items[idx], out_w, out_h, cfg.bar);
                    edit_obj.pickPlugin(em, idx, is_pb);
                    em.drag = .{
                        .resize = is_pc,
                        .idx = idx,
                        .corner = if (is_pc) @intCast((p.id - id_p_corner) % 4) else 0,
                        .start = p.at,
                        .orig = orig,
                        .plugin = true,
                    };
                    s.invalidate();
                }
                return;
            }
            if (p.id == id_pop_sbar) {
                const sr = em.pop_sbar_rect;
                if (em.pop_vscroll.drag(true, sr.y, sr.h, p.at[1])) s.invalidate();
                return;
            }
            if (p.id >= edit_app.id_slider_base and p.id < edit_app.id_slider_base + 8) {
                const si: u8 = @intCast(p.id - edit_app.id_slider_base);
                em.drag_slider = si;
                em.drag_dirty = true;
                const tr = em.slider_tracks[si];
                const frac = (p.at[0] - tr.x) / @max(1.0, tr.w);
                edit_app.applySlider(em, @fromBackingInt(@intCast(si)), frac, false);
                return;
            }
            if (p.id == 0) {
                em.selected = null;
                em.popover = .none;
                s.invalidate();
            }
        },
        .motion => |at| {
            em.pointer = at;
            if (em.pop_vscroll.sbar.active) {
                const sr = em.pop_sbar_rect;
                if (em.pop_vscroll.drag(false, sr.y, sr.h, at[1])) s.invalidate();
                return;
            }
            if (em.drag_slider) |si| {
                const tr = em.slider_tracks[si];
                const frac = (at[0] - tr.x) / @max(1.0, tr.w);
                edit_app.applySlider(em, @fromBackingInt(@intCast(si)), frac, false);
                return;
            }
            const d = &(em.drag orelse return);
            if (d.obj != .none) return edit_obj.dragMove(em, at);
            const dx = at[0] - d.start[0];
            const dy = at[1] - d.start[1];
            const thr: f32 = if (d.resize) 2 else 3;
            if (!d.moved and @abs(dx) < thr and @abs(dy) < thr) return;
            d.moved = true;
            const fr = snapFrame(out_w, out_h, cfg.bar);
            var others: Rects = .{};
            if (d.plugin) {
                if (d.idx >= em.shell.plugins.n) return;
                const pl = &em.shell.plugins.items[d.idx];
                others.addWidgets(em, out_w, out_h, null);
                others.addPlugins(em, out_w, out_h, d.idx);
                // A plugin widget has one resize handle: the bottom right corner.
                const grab: edit_snap.Grab = if (d.resize) .{ .x = .hi, .y = .hi } else .{};
                const r = em.snapDrag(d, .{ dx, dy }, grab, &others, fr, plugin_limits);
                if (d.resize) {
                    pl.w = @intFromFloat(@round(r.w));
                    pl.h = @intFromFloat(@round(r.h));
                } else {
                    pl.x = widgets_desk.specXFromRect(r.x, r.w, out_w);
                    pl.y = @intFromFloat(std.math.clamp(@round(r.y), 0, out_h));
                    const delta: [2]f32 = .{ r.x - d.orig.x, r.y - d.orig.y };
                    edit_obj.groupFromPlugin(em, d.idx, delta, .{ out_w, out_h });
                }
                invalidateDesktops(em.shell);
                s.invalidate();
                return;
            }
            var next = em.shell.config.current;
            const wl = wopt.list(&next);
            if (d.idx >= wl.n) return;
            const it = &wl.items[d.idx];
            others.addWidgets(em, out_w, out_h, d.idx);
            others.addPlugins(em, out_w, out_h, null);
            var grab: edit_snap.Grab = .{};
            var lim: edit_snap.Limits = .{};
            if (d.resize) {
                // A resize moves the two edges of the grabbed corner.
                const mins = widgets_desk.minSize(it.kind);
                lim = .{ .min_w = mins[0], .min_h = mins[1] };
                grab = .{
                    .x = if (d.corner == 0 or d.corner == 3) .lo else .hi,
                    .y = if (d.corner == 0 or d.corner == 1) .lo else .hi,
                };
            }
            var r = em.snapDrag(d, .{ dx, dy }, grab, &others, fr, lim);
            if (!d.resize) {
                r = edit_obj.gridSnap(em, r);
                const delta: [2]f32 = .{ r.x - d.orig.x, r.y - d.orig.y };
                edit_obj.moveOthers(em, &next, delta, .{ out_w, out_h }, d.idx, null, null);
            }
            it.x = widgets_desk.specXFromRect(r.x, r.w, out_w);
            it.y = @intFromFloat(std.math.clamp(@round(r.y), 0, out_h));
            if (d.resize) {
                it.w = @intFromFloat(@round(r.w));
                it.h = @intFromFloat(@round(r.h));
            }
            em.drag_dirty = true;
            em.applyMut(next, false);
        },
        .scroll => |sc| {
            const vh = em.pop_sbar_rect.h;
            if (em.popover != .none and em.pop_vscroll.scrollBy(sc.dy * 24, vh)) {
                s.invalidate();
            }
        },
        .release => |r| {
            em.pop_vscroll.sbar.active = false;
            if (em.drag_slider != null) {
                em.drag_slider = null;
                if (em.drag_dirty) {
                    em.drag_dirty = false;
                    if (em.hist) |h| h.push(em.shell.config.current);
                }
                s.invalidate();
                return;
            }
            if (r.button == .right) return openWidgetMenu(em, s, r.id, r.at);
            if (r.button != .left) return;
            const pls = &em.shell.plugins;
            edit_obj.release(em);
            var was_drag = false;
            if (em.drag) |d| {
                was_drag = d.moved;
                if (d.plugin and d.moved and d.idx < pls.n) {
                    _ = plugins_mod.saveManifest(&pls.items[d.idx]);
                }
            }
            em.drag = null;
            em.clearGuides();
            if (em.drag_dirty) {
                em.drag_dirty = false;
                if (em.hist) |h| h.push(em.shell.config.current);
            }
            if (!was_drag and r.id != 0) handleClick(em, r.id);
            s.invalidate();
        },
        .key => |k| {
            if (edit_field.key(em, k.sym, k.text, k.ctrl)) return;
            if (k.sym == 0xff1b) {
                // Esc closes the context menu first: Edit Mode keeps the keyboard.
                if (em.menuOpen()) return em.closeMenu();
                return em.cancel();
            }
            if (k.sym == 0xff0d) return em.close(true);
            if (edit_obj.key(em, k.sym, k.ctrl, k.shift)) return;
            if (k.ctrl and (k.sym == 'z' or k.sym == 'Z')) return em.undo();
            // Delete or Backspace removes the selected widget at once: the key
            // press is already a deliberate action on the selection.
            if ((k.sym == 0xffff or k.sym == 0xff08) and em.selected != null) {
                var next = em.shell.config.current;
                if (wopt.remove(&next, em.selected.?)) {
                    em.selected = null;
                    em.applyMut(next, true);
                }
            }
        },
        .closed => em.close(true),
        else => {},
    }
}
