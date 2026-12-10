// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The frame of the task manager window: the title bar with the search box, the
//! navigation rail, the command bar with the totals, and the status bar. The
//! layout follows the Windows 11 Task Manager, the look is the Calico theme:
//! every color, radius and glass effect comes from theme.zig.
//! - table.zig and cells.zig: the list pages.
//! - perf.zig: the performance page.
//! - panels.zig: the menus and the inspector.
//! - pages.zig: the settings page and the run dialog.
const std = @import("std");
const shell = @import("shell");
const zui = @import("zui");
const theme = shell.theme;
const i18n = shell.i18n;
const ui_mod = shell.ui;
const app_mod = @import("app.zig");
const fmt = @import("fmt.zig");
const pages = @import("pages.zig");
const panels = @import("panels.zig");
const perf = @import("perf.zig");
const table = @import("table.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const App = app_mod.App;
const Page = app_mod.Page;

pub const header_h: f32 = 48;
pub const nav_w: f32 = 188;
pub const command_h: f32 = 50;
pub const status_h: f32 = 28;
const margin: f32 = 12;

// Hit ids of the frame. The other files have their own ranges.
pub const id_edge: u32 = 0x00E0;
pub const id_win_drag: u32 = 0x00F0;
pub const id_win_min: u32 = 0x00F1;
pub const id_win_max: u32 = 0x00F2;
pub const id_win_close: u32 = 0x00F3;
pub const id_nav: u32 = 0x0100;
pub const id_nav_run: u32 = 0x0110;
pub const id_nav_settings: u32 = 0x0111;
pub const id_search: u32 = 0x0180;
pub const id_search_clear: u32 = 0x0181;
pub const id_end_task: u32 = 0x0190;
pub const id_history_reset: u32 = 0x0191;
pub const id_chip: u32 = 0x01B0;

pub fn pageLabel(page: Page) []const u8 {
    return switch (page) {
        .processes => i18n.t("taskmgr.nav.processes"),
        .performance => i18n.t("taskmgr.nav.performance"),
        .app_history => i18n.t("taskmgr.nav.app_history"),
        .startup => i18n.t("taskmgr.nav.startup"),
        .users => i18n.t("taskmgr.nav.users"),
        .details => i18n.t("taskmgr.nav.details"),
        .services => i18n.t("taskmgr.nav.services"),
        .connections => i18n.t("taskmgr.nav.connections"),
        .settings => i18n.t("taskmgr.nav.settings"),
    };
}

fn pageIcon(page: Page) ui_mod.Icon {
    return switch (page) {
        .processes => .grid,
        .performance => .cpu,
        .app_history => .calendar,
        .startup => .power,
        .users => .user,
        .details => .list,
        .services => .sliders,
        .connections => .globe,
        .settings => .settings,
    };
}

pub fn build(a: *App, ui: *Ui, now_ns: u64) void {
    ui.has_backdrop = theme.is_liquid;
    ui.self_backdrop = theme.is_liquid;
    if (theme.is_liquid) ui_mod.liquid.drawWindowBackdrop(ui, ui.bounds());
    const content: Rect = .{
        .x = nav_w,
        .y = header_h,
        .w = @max(1, ui.width - nav_w),
        .h = @max(1, ui.height - header_h - status_h),
    };
    // Glass keeps its translucency. The tables get a stronger back, so the
    // text stays readable over a bright wallpaper.
    if (theme.is_liquid) {
        const back: f32 = if (theme.is_light) 0.80 else 0.72;
        const full: Rect = .{
            .x = nav_w,
            .y = header_h,
            .w = content.w,
            .h = ui.height - header_h,
        };
        ui.box(0, full, 0, theme.alpha(theme.glass_l2, back));
    }
    drawNav(a, ui);
    switch (a.page) {
        .performance => perf.draw(a, ui, content),
        .settings => pages.drawSettings(a, ui, content),
        else => drawList(a, ui, content, now_ns),
    }
    drawStatus(a, ui, now_ns);
    drawTitlebar(a, ui);
    edgeHits(ui);
    panels.drawMenus(a, ui);
    pages.drawRunDialog(a, ui, now_ns);
}

fn drawList(a: *App, ui: *Ui, r: Rect, now_ns: u64) void {
    drawCommands(a, ui, ui_mod.row(r, 0, command_h), now_ns);
    var area: Rect = .{
        .x = r.x + margin,
        .y = r.y + command_h,
        .w = r.w - 2 * margin,
        .h = r.h - command_h,
    };
    if (a.page.isProc() and a.inspector_open) {
        const w = panels.inspectorWidth(a, r.w);
        const ir: Rect = .{ .x = r.x + r.w - margin - w, .y = area.y, .w = w, .h = area.h - 10 };
        area.w -= w + 12;
        panels.drawInspector(a, ui, ir);
    }
    table.draw(a, ui, area);
}

// ---- command bar ---------------------------------------------------------------

/// A quiet button with a text. Returns its width. `right` is its right edge.
fn textButton(ui: *Ui, id: u32, right: f32, y: f32, label: []const u8, on: bool, danger: u2) f32 {
    const w = ui.textWidth(label, theme.body, .medium) + 30;
    const r: Rect = .{ .x = right - w, .y = y, .w = w, .h = 30 };
    const rad = theme.controlRadius(r.h);
    const fill = if (danger == 2) fmt.danger() else theme.card;
    ui.boxEdge(0, r, rad, fill, if (danger == 2) fmt.danger() else theme.outline);
    if (on) _ = ui.button(id, r, rad);
    const ink = if (!on)
        theme.text_tertiary
    else if (danger == 2)
        theme.rgb(0xFFFFFF, 1)
    else if (danger == 1)
        fmt.danger()
    else
        theme.text_primary;
    ui.label(r, label, theme.body, ink, .medium, .center);
    return w;
}

fn drawCommands(a: *App, ui: *Ui, r: Rect, now_ns: u64) void {
    const y = r.y + (r.h - 30) / 2;
    var right = r.x + r.w - margin;
    if (a.page.isProc()) {
        const on = a.endTarget() != null;
        const armed = on and a.endArmed(now_ns);
        const label = if (armed) i18n.t("taskmgr.misc.end_task_arm") else i18n.t(
            "taskmgr.misc.end_task",
        );
        right -= textButton(ui, id_end_task, right, y, label, on, if (armed) 2 else 1) + 12;
    } else if (a.page == .app_history) {
        const label = i18n.t("taskmgr.history.reset");
        right -= textButton(ui, id_history_reset, right, y, label, a.history.n > 0, 0) + 12;
    }
    const name = pageLabel(a.page);
    const x = r.x + margin + table.pad;
    const tw = ui.textWidth(name, theme.title2, .bold) + 2;
    ui.label(
        .{ .x = x, .y = r.y, .w = tw, .h = r.h },
        name,
        theme.title2,
        theme.text_primary,
        .bold,
        .start,
    );
    drawTotals(a, ui, x + tw + 16, right, y);
}

/// The totals of the machine. A click shows the graph. The width of each
/// field is fixed, so the numbers do not move the layout.
fn drawTotals(a: *App, ui: *Ui, left: f32, right: f32, y: f32) void {
    const widths = [4]f32{ 96, 110, 132, 138 };
    var n: usize = widths.len;
    var total: f32 = 0;
    for (widths) |w| total += w + 6;
    while (n > 0 and left + total > right) {
        n -= 1;
        total -= widths[n] + 6;
    }
    const s = &a.sample;
    var x = right - total + 6;
    for (0..n) |i| {
        const res: app_mod.PerfResource = @fromBackingInt(@intCast(i));
        const r: Rect = .{ .x = x, .y = y, .w = widths[i], .h = 30 };
        x += widths[i] + 6;
        const rad = theme.controlRadius(r.h);
        ui.box(0, r, rad, theme.card);
        _ = ui.button(id_chip + @as(u32, @intCast(i)), r, rad);
        var b: [32]u8 = undefined;
        const value = if (!a.ready) i18n.t("taskmgr.misc.na") else switch (res) {
            .cpu => fmt.whole(&b, s.cpu_pct),
            .memory => fmt.whole(&b, s.mem.usedPercent()),
            .disk => fmt.rate(&b, s.disk_read_bps +| s.disk_write_bps),
            else => fmt.rate(&b, s.net_rx_bps +| s.net_tx_bps),
        };
        const tr = ui_mod.insetXY(r, 12, 0);
        ui.fitted(tr, perf.resName(res), theme.footnote, theme.text_secondary, .regular, .start);
        ui.label(tr, value, theme.footnote, theme.text_primary, .medium, .end);
    }
}

// ---- title bar -----------------------------------------------------------------

/// The search box in the middle of the title bar.
pub fn searchRect(width: f32) Rect {
    const w = std.math.clamp(width * 0.36, 220, 430);
    return .{ .x = @round(width / 2 - w / 2), .y = (header_h - 30) / 2, .w = w, .h = 30 };
}

fn drawTitlebar(a: *App, ui: *Ui) void {
    const sr = searchRect(ui.width);
    ui.hit(.{ .x = 0, .y = 0, .w = ui.width, .h = header_h }, id_win_drag);
    // The brand mark: the application icon (shell/data/calico-taskmgr.svg).
    const ir: Rect = .{ .x = 14, .y = (header_h - 24) / 2, .w = 24, .h = 24 };
    brand: {
        if (a.apps) |x| if (x.icons.exists("calico-taskmgr")) {
            x.icons.draw(ui, "calico-taskmgr", ir, "");
            break :brand;
        };
        // The icon is not installed: three bars on an accent tile.
        const tile = ui_mod.centered(ir, 20, 20);
        ui.box(0, tile, @min(5, theme.controlRadius(20)), theme.accent);
        const base = tile.y + tile.h - 5;
        for ([_]f32{ 6, 10, 7 }, 0..) |h, i| {
            const x = tile.x + 4.5 + @as(f32, @floatFromInt(i)) * 4.2;
            ui.box(0, .{ .x = x, .y = base - h, .w = 2.6, .h = h }, 1, theme.on_accent);
        }
    }
    const tr: Rect = .{ .x = 46, .y = 0, .w = @max(0, sr.x - 56), .h = header_h };
    ui.fitted(tr, i18n.t("taskmgr.window.title"), theme.title3, theme.text_primary, .bold, .start);
    drawSearch(a, ui, sr);
    ui.separator(.{ .x = 0, .y = header_h - 1, .w = ui.width, .h = 1 });
    windowButtons(ui);
}

/// A one-line text input: the box, the text with the preedit of the input
/// method, and the caret. A long text shows its end.
pub fn input(
    ui: *Ui,
    id: u32,
    r: Rect,
    value: []const u8,
    pre: []const u8,
    hint: []const u8,
    on: bool,
) void {
    ui.hit(r, id);
    const size = theme.body;
    ui.push(0, .{ .clip = .{ .rect = r } });
    defer ui.pop();
    if (value.len == 0 and pre.len == 0) {
        ui.fitted(r, hint, size, theme.text_tertiary, .regular, .start);
    }
    const vw = ui.textWidth(value, size, .regular);
    const pw = ui.textWidth(pre, size, .regular);
    const x = r.x - @max(0, vw + pw + 3 - r.w);
    const ink = theme.text_primary;
    ui.label(.{ .x = x, .y = r.y, .w = vw + 2, .h = r.h }, value, size, ink, .regular, .start);
    if (pre.len > 0) {
        ui.label(
            .{ .x = x + vw, .y = r.y, .w = pw + 2, .h = r.h },
            pre,
            size,
            ink,
            .regular,
            .start,
        );
        ui.box(0, .{ .x = x + vw, .y = r.y + r.h / 2 + 9, .w = pw, .h = 1 }, 0, ink);
    }
    if (on) ui.box(
        0,
        .{ .x = x + vw + pw + 1, .y = r.y + r.h / 2 - 8, .w = 1.5, .h = 16 },
        0,
        theme.accent,
    );
}

pub fn inputBox(ui: *Ui, id: u32, r: Rect, on: bool) void {
    const edge = if (on)
        theme.alpha(theme.accent, 0.8)
    else if (ui.hover == id)
        theme.alpha(theme.text_primary, 0.22)
    else
        theme.outline;
    ui.boxEdge(0, r, theme.controlRadius(r.h), if (on) theme.card_hover else theme.card, edge);
    ui.hit(r, id);
}

fn drawSearch(a: *App, ui: *Ui, r: Rect) void {
    const on = a.editing_filter;
    inputBox(ui, id_search, r, on);
    const ink = if (on or a.filter_len > 0) theme.text_secondary else theme.text_tertiary;
    ui.icon(.{ .x = r.x + 11, .y = r.y + 8, .w = 14, .h = 14 }, .search, ink);
    const clear = a.filter_len > 0;
    const tr: Rect = .{
        .x = r.x + 34,
        .y = r.y,
        .w = r.w - 34 - @as(f32, if (clear) 34 else 12),
        .h = r.h,
    };
    const pre = if (on) a.preedit[0..a.preedit_len] else "";
    input(ui, id_search, tr, a.filterSlice(), pre, i18n.t("taskmgr.search.placeholder"), on);
    if (!clear) return;
    const cr: Rect = .{ .x = r.x + r.w - 27, .y = r.y + 4, .w = 22, .h = 22 };
    const hot = ui.button(id_search_clear, cr, theme.controlRadius(22));
    ui.icon(ui_mod.inset(cr, 6), .close, if (hot) theme.text_primary else theme.text_secondary);
}

fn windowButtons(ui: *Ui) void {
    const s: f32 = 30;
    const y = (header_h - s) / 2;
    const rad = theme.controlRadius(s);
    var r: Rect = .{ .x = ui.width - 12 - s, .y = y, .w = s, .h = s };
    const down = ui.pressed == id_win_close;
    const hot = down or ui.hover == id_win_close;
    const red = theme.alpha(fmt.danger(), if (down) 0.8 else if (hot) 1 else 0);
    ui.box(id_win_close | 0x4000_0000, r, rad, red);
    ui.hit(r, id_win_close);
    const close_ink = if (hot) theme.rgb(0xFFFFFF, 1) else theme.text_secondary;
    ui.icon(ui_mod.centered(r, 12, 12), .close, close_ink);

    r.x -= s + 4;
    const max_hot = ui.button(id_win_max, r, rad);
    const max_ink = if (max_hot) theme.text_primary else theme.text_secondary;
    const q = ui_mod.centered(r, 10, 10);
    // Hyprland calls every window maximized, so one sign serves both states.
    ui.boxEdge(0, q, 2, theme.clear, max_ink);

    r.x -= s + 4;
    const min_hot = ui.button(id_win_min, r, rad);
    const min_ink = if (min_hot) theme.text_primary else theme.text_secondary;
    ui.box(0, ui_mod.centered(r, 10, 1.2), 0, min_ink);
}

/// The window has no frame of its own, so its edges are resize handles.
fn edgeHits(ui: *Ui) void {
    const e: f32 = 5;
    const k: f32 = 12;
    const w = ui.width;
    const h = ui.height;
    ui.hit(.{ .x = 0, .y = 0, .w = w, .h = e }, id_edge + 1);
    ui.hit(.{ .x = 0, .y = h - e, .w = w, .h = e }, id_edge + 2);
    ui.hit(.{ .x = 0, .y = 0, .w = e, .h = h }, id_edge + 4);
    ui.hit(.{ .x = w - e, .y = 0, .w = e, .h = h }, id_edge + 8);
    ui.hit(.{ .x = 0, .y = 0, .w = e, .h = k }, id_edge + 5);
    ui.hit(.{ .x = 0, .y = h - k, .w = e, .h = k }, id_edge + 6);
    ui.hit(.{ .x = w - e, .y = 0, .w = e, .h = k }, id_edge + 9);
    ui.hit(.{ .x = w - k, .y = h - k, .w = k, .h = k }, id_edge + 10);
}

// ---- navigation rail -------------------------------------------------------------

fn drawNav(a: *App, ui: *Ui) void {
    const r: Rect = .{ .x = 0, .y = header_h, .w = nav_w, .h = ui.height - header_h };
    ui.box(0, .{ .x = nav_w - 1, .y = r.y, .w = 1, .h = r.h }, 0, theme.separator);
    var y = r.y + 10;
    for (0..Page.mainCount()) |i| {
        const page: Page = @fromBackingInt(@intCast(i));
        navItem(
            ui,
            y,
            pageLabel(page),
            pageIcon(page),
            id_nav + @as(u32, @intCast(i)),
            a.page == page,
        );
        y += 38;
    }
    const fy = ui.height - 10 - 2 * 38;
    ui.separator(.{ .x = 12, .y = fy - 8, .w = nav_w - 25, .h = 1 });
    navItem(ui, fy, i18n.t("taskmgr.nav.run_new_task"), .plus, id_nav_run, false);
    navItem(ui, fy + 38, pageLabel(.settings), .settings, id_nav_settings, a.page == .settings);
}

fn navItem(ui: *Ui, y: f32, label: []const u8, icon: ui_mod.Icon, id: u32, sel: bool) void {
    const r: Rect = .{ .x = 8, .y = y, .w = nav_w - 17, .h = 36 };
    const rad = theme.controlRadius(r.h);
    if (sel) {
        const fill = theme.alpha(theme.accent, if (theme.is_light) 0.14 else 0.22);
        ui.glide(ui_mod.tag("taskmgr.nav", 0), r, rad, fill);
    }
    _ = ui.button(id, r, rad);
    const ink = if (sel) theme.accent else theme.text_secondary;
    ui.icon(.{ .x = r.x + 13, .y = r.y + 10, .w = 16, .h = 16 }, icon, ink);
    const tr: Rect = .{ .x = r.x + 40, .y = r.y, .w = r.w - 50, .h = r.h };
    const tc = if (sel) theme.text_primary else theme.text_secondary;
    ui.fitted(tr, label, theme.body, tc, if (sel) .medium else .regular, .start);
}

// ---- status bar ------------------------------------------------------------------

fn drawStatus(a: *App, ui: *Ui, now_ns: u64) void {
    const r: Rect = .{
        .x = nav_w,
        .y = ui.height - status_h,
        .w = ui.width - nav_w,
        .h = status_h,
    };
    ui.separator(.{ .x = r.x, .y = r.y, .w = r.w, .h = 1 });
    const tr = ui_mod.insetXY(r, margin + table.pad, 0);
    var b: [128]u8 = undefined;
    var ub: [32]u8 = undefined;
    const paused = a.update_speed == .paused;
    const tail = if (paused)
        i18n.t("taskmgr.misc.paused")
    else
        i18n.print(&b, "taskmgr.status.uptime", .{fmt.uptime(&ub)});
    const tail_ink = if (paused) theme.warning else theme.text_secondary;
    const tw = @ceil(partsWidth(ui, tail)) + 2;
    drawParts(ui, .{ .x = tr.x + tr.w - tw, .y = tr.y, .w = tw, .h = tr.h }, tail, tail_ink);
    const left: Rect = .{ .x = tr.x, .y = tr.y, .w = @max(0, tr.w - tw - 16), .h = tr.h };
    if (a.notice != .none and now_ns < a.notice_until_ns) {
        const text = switch (a.notice) {
            .prio_denied => i18n.t("taskmgr.misc.prio_denied"),
            else => i18n.t("taskmgr.misc.end_denied"),
        };
        ui.fitted(left, text, theme.footnote, fmt.danger(), .medium, .start);
        return;
    }
    if (!a.ready) return;
    const text = switch (a.page) {
        .services => i18n.print(&b, "taskmgr.status.services", .{a.idx_n}),
        .connections => i18n.print(&b, "taskmgr.status.conns", .{a.idx_n}),
        .startup => i18n.print(&b, "taskmgr.status.startups", .{a.idx_n}),
        .app_history => i18n.t("taskmgr.history.hint"),
        else => i18n.print(
            &b,
            "taskmgr.status.procs",
            .{ a.sample.proc_total, a.sample.thread_total },
        ),
    };
    drawParts(ui, left, text, theme.text_secondary);
}

/// The next part of a text: only ASCII characters, or only others.
fn partLen(text: []const u8) usize {
    for (text, 0..) |ch, i| if ((ch < 0x80) != (text[0] < 0x80)) return i;
    return text.len;
}

fn partsWidth(ui: *Ui, text: []const u8) f32 {
    var w: f32 = 0;
    var rest = text;
    while (rest.len > 0) {
        const n = partLen(rest);
        w += ui.textWidth(rest[0..n], theme.footnote, .regular);
        rest = rest[n..];
    }
    return w;
}

/// Draw a status text with numbers that change each second. The words are
/// parts of their own, so a new number does not shape them again. The large
/// Han font then stays closed (Text.park).
fn drawParts(ui: *Ui, r: Rect, text: []const u8, ink: zui.Color) void {
    if (partsWidth(ui, text) > r.w) {
        return ui.fitted(r, text, theme.footnote, ink, .regular, .start);
    }
    var x = r.x;
    var rest = text;
    while (rest.len > 0) {
        const n = partLen(rest);
        const w = ui.textWidth(rest[0..n], theme.footnote, .regular);
        const pr: Rect = .{ .x = x, .y = r.y, .w = w, .h = r.h };
        ui.label(pr, rest[0..n], theme.footnote, ink, .regular, .start);
        x += w;
        rest = rest[n..];
    }
}

test "a status text splits at the numbers" {
    try std.testing.expectEqual(@as(usize, 3), partLen("12 \u{4e2a}\u{00b7} 3"));
    try std.testing.expectEqual(@as(usize, 5), partLen("\u{4e2a}\u{00b7} 3"));
    try std.testing.expectEqual(@as(usize, 2), partLen("ab"));
}
