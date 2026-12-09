// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The drawing of the task manager window. The layout follows the Windows
//! Task Manager: a title bar, a navigation rail on the left with a filter
//! box, pages in the content area, and a status bar at the bottom. The look
//! is the Calico theme: every color, radius and glass effect comes from
//! theme.zig, so dark, light, Liquid Glass and the shape styles all apply.
const std = @import("std");
const shell = @import("shell");
const zui = @import("zui");
const theme = shell.theme;
const i18n = shell.i18n;
const stats = shell.stats;
const ui_mod = shell.ui;
const monitor = @import("monitor.zig");
const extras = @import("extras.zig");
const scales = @import("scales.zig");
const app_mod = @import("app.zig");
const vlist = @import("vlist.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const App = app_mod.App;
const Page = app_mod.Page;

pub const header_h: f32 = 48;
pub const nav_w: f32 = 170;
pub const status_h: f32 = 26;
pub const row_h: f32 = 28;
pub const col_header_h: f32 = 30;

// Hit ids. Rows and cells use ranges: table rows 0x2000+, the performance
// resource rail 0x3000+, startup rows 0x4000+, startup toggles 0x5000+,
// user rows 0x6000+, service rows 0x7000+.
pub const id_win_drag: u32 = 0x00F0;
pub const id_win_min: u32 = 0x00F1;
pub const id_win_max: u32 = 0x00F2;
pub const id_win_close: u32 = 0x00F3;
pub const id_nav_base: u32 = 0x0100;
pub const id_search: u32 = 0x0180;
pub const id_end_task: u32 = 0x0190;
pub const id_history_reset: u32 = 0x0191;
pub const id_col_base: u32 = 0x1000;
pub const id_row_base: u32 = 0x2000;
pub const id_perf_base: u32 = 0x3000;
pub const id_startup_base: u32 = 0x4000;
pub const id_startup_toggle: u32 = 0x5000;
pub const id_user_base: u32 = 0x6000;
pub const id_service_base: u32 = 0x7000;
// The "Run new task" input of the command bar.
pub const id_run_task: u32 = 0x0192;
// The context menu entries (menu item index) and the priority submenu.
pub const id_menu_base: u32 = 0x8000;
pub const id_prio_base: u32 = 0x8080;
// The service menu entries (service action index).
pub const id_svc_menu_base: u32 = 0x80C0;
// Process tree collapse hits (group rows and parent rows).
pub const id_collapse_base: u32 = 0x9000;

fn navLabel(page: Page) []const u8 {
    return switch (page) {
        .processes => i18n.t("taskmgr.nav.processes"),
        .performance => i18n.t("taskmgr.nav.performance"),
        .app_history => i18n.t("taskmgr.nav.app_history"),
        .startup => i18n.t("taskmgr.nav.startup"),
        .users => i18n.t("taskmgr.nav.users"),
        .details => i18n.t("taskmgr.nav.details"),
        .services => i18n.t("taskmgr.nav.services"),
    };
}

fn stateText(s: monitor.ProcState) []const u8 {
    return switch (s) {
        .running => i18n.t("taskmgr.state.running"),
        .sleeping => i18n.t("taskmgr.state.sleeping"),
        .stopped => i18n.t("taskmgr.state.stopped"),
        .zombie => i18n.t("taskmgr.state.zombie"),
        .idle => i18n.t("taskmgr.state.idle"),
        .dead => i18n.t("taskmgr.state.dead"),
        else => i18n.t("taskmgr.state.idle"),
    };
}

pub fn build(a: *App, ui: *Ui, now_ns: u64) void {
    ui.has_backdrop = theme.is_liquid;
    ui.self_backdrop = theme.is_liquid;
    if (theme.is_liquid) ui_mod.liquid.drawWindowBackdrop(ui, ui.bounds());
    drawTitlebar(a, ui);
    drawNav(a, ui);
    const content: Rect = .{
        .x = nav_w,
        .y = header_h,
        .w = @max(1, ui.width - nav_w),
        .h = @max(1, ui.height - header_h - status_h),
    };
    // The Windows Task Manager reads as one opaque surface. The glass theme
    // keeps its translucency, but the table area gets a stronger backing so
    // the rows and the heat cells stay readable over a bright wallpaper.
    if (theme.is_liquid) {
        const back_alpha = if (theme.is_light) @as(f32, 0.90) else 0.86;
        ui.box(0, content, 0, theme.alpha(theme.glass_l2, back_alpha));
    }
    ui.push(0, .{ .clip = .{ .rect = content } });
    switch (a.page) {
        .processes => drawProcessTable(a, ui, content, false),
        .performance => drawPerformance(a, ui, content),
        .app_history => drawHistory(a, ui, content),
        .startup => drawStartup(a, ui, content),
        .users => drawUsers(a, ui, content),
        .details => drawProcessTable(a, ui, content, true),
        .services => drawServices(a, ui, content),
    }
    ui.pop();
    drawStatusBar(a, ui);
    drawMenu(a, ui);
    _ = now_ns;
}

// ---- title bar ------------------------------------------------------------------

fn drawTitlebar(a: *App, ui: *Ui) void {
    _ = a;
    const r: Rect = .{ .w = ui.width, .h = header_h };
    ui.hit(.{ .x = 0, .y = 0, .w = ui.width - 3 * 34 - 24, .h = header_h }, id_win_drag);
    ui.label(
        .{ .x = 16, .y = 0, .w = 300, .h = header_h },
        i18n.t("taskmgr.window.title"),
        theme.title3,
        theme.text_primary,
        .bold,
        .start,
    );
    ui.separator(.{ .x = 0, .y = header_h - 1, .w = r.w, .h = 1 });
    windowControls(ui);
}

fn windowControls(ui: *Ui) void {
    const s: f32 = 28;
    const gap: f32 = 6;
    const y: f32 = 10;
    const rad = theme.controlRadius(s);
    const close_r: Rect = .{ .x = ui.width - 12 - s, .y = y, .w = s, .h = s };
    const max_r: Rect = .{ .x = close_r.x - gap - s, .y = y, .w = s, .h = s };
    const min_r: Rect = .{ .x = max_r.x - gap - s, .y = y, .w = s, .h = s };

    const min_hot = ui.button(id_win_min, min_r, rad) or ui.pressed == id_win_min;
    const min_col = if (min_hot) theme.text_primary else theme.text_secondary;
    ui.box(0, .{ .x = min_r.x + 9, .y = min_r.y + 13.5, .w = 10, .h = 1.5 }, 0.75, min_col);

    const max_hot = ui.button(id_win_max, max_r, rad) or ui.pressed == id_win_max;
    const max_col = if (max_hot) theme.text_primary else theme.text_secondary;
    const sq: Rect = .{ .x = max_r.x + 9, .y = max_r.y + 9, .w = 10, .h = 10 };
    ui.scene.item(0, .{ .box = .{
        .rect = sq,
        .radii = @splat(@as(f32, 1.8)),
        .fill = .{ .color = theme.clear },
        .edge = .{ .color = max_col, .width = 1.5 },
    } });

    const cls_pr = ui.pressed == id_win_close;
    const cls_hov = ui.hover == id_win_close;
    const cls_bg = if (cls_pr)
        theme.alpha(theme.destructive, 0.92)
    else if (cls_hov)
        theme.destructive
    else
        theme.clear;
    ui.box(id_win_close | 0x4000_0000, close_r, rad, cls_bg);
    ui.hit(close_r, id_win_close);
    const cls_fg = if (cls_pr or cls_hov) theme.on_accent else theme.text_secondary;
    ui.icon(.{ .x = close_r.x + 8, .y = close_r.y + 8, .w = 12, .h = 12 }, .close, cls_fg);
}

// ---- navigation rail --------------------------------------------------------------

fn drawNav(a: *App, ui: *Ui) void {
    const r: Rect = .{ .x = 0, .y = header_h, .w = nav_w, .h = ui.height - header_h };
    ui.box(0, r, 0, theme.alpha(theme.glass_l1, if (theme.is_light) 0.5 else 0.35));
    ui.box(0, .{ .x = nav_w - 1, .y = header_h, .w = 1, .h = r.h }, 0, theme.separator);

    var y: f32 = header_h + 12;
    const sh: f32 = 32;
    // The filter box (Windows: the search box above the navigation list).
    const sr: Rect = .{ .x = 10, .y = y, .w = nav_w - 20, .h = sh };
    const editing = a.editing_filter;
    ui.boxEdge(
        0,
        sr,
        theme.controlRadius(sh),
        if (editing) theme.alpha(theme.accent, 0.10) else theme.card,
        if (editing) theme.alpha(theme.accent, 0.6) else theme.outline,
    );
    ui.hit(sr, id_search);
    ui.icon(.{ .x = sr.x + 9, .y = sr.y + 9, .w = 14, .h = 14 }, .search, theme.text_tertiary);
    const text_r: Rect = .{ .x = sr.x + 30, .y = sr.y, .w = sr.w - 38, .h = sh };
    if (a.filter_len > 0 or editing) {
        var tb: [max_filter_utf8]u8 = undefined;
        const shown = filterShown(a, &tb);
        ui.fitted(text_r, shown, theme.body, theme.text_primary, .regular, .start);
        if (editing) {
            const cx = text_r.x + ui.textWidth(shown, theme.body, .regular) + 1;
            ui.box(0, .{ .x = cx, .y = sr.y + 8, .w = 1.5, .h = sh - 16 }, 0, theme.accent);
        }
    } else {
        ui.fitted(text_r, i18n.t("taskmgr.misc.search"), theme.body,
            theme.text_tertiary, .regular, .start);
    }
    y += sh + 14;

    for (0..Page.count()) |pi| {
        const page: Page = @enumFromInt(pi);
        const ir: Rect = .{ .x = 6, .y = y, .w = nav_w - 12, .h = 34 };
        const id = id_nav_base + @as(u32, @intCast(pi));
        const sel = a.page == page;
        if (sel) {
            ui.box(0, ir, theme.controlRadius(ir.h), theme.alpha(theme.accent, 0.16));
            ui.box(
                0,
                .{ .x = ir.x, .y = ir.y + 7, .w = 3, .h = ir.h - 14 },
                1.5,
                theme.accent,
            );
        } else {
            _ = ui.button(id, ir, theme.controlRadius(ir.h));
        }
        if (sel) ui.hit(ir, id);
        const col = if (sel) theme.text_primary else theme.text_secondary;
        const weight: ui_mod.Weight = if (sel) .medium else .regular;
        ui.icon(
            .{ .x = ir.x + 10, .y = ir.y + (ir.h - 15) / 2, .w = 15, .h = 15 },
            navIcon(page),
            if (sel) theme.accent else theme.text_tertiary,
        );
        ui.fitted(
            .{ .x = ir.x + 34, .y = ir.y, .w = ir.w - 40, .h = ir.h },
            navLabel(page),
            theme.body,
            col,
            weight,
            .start,
        );
        y += ir.h + 2;
    }
}

fn navIcon(page: Page) ui_mod.Icon {
    return switch (page) {
        .processes => .window,
        .performance => .cpu,
        .app_history => .list,
        .startup => .apps,
        .users => .user,
        .details => .list,
        .services => .settings,
    };
}

const max_filter_utf8 = app_mod.max_filter + 72;

fn filterShown(a: *const App, buf: []u8) []const u8 {
    const base = a.filterSlice();
    if (a.preedit_len == 0) return base;
    const n = @min(base.len, buf.len);
    for (0..n) |i| buf[i] = base[i];
    var len = n;
    const pn = @min(@as(usize, a.preedit_len), buf.len - len);
    for (a.preedit[0..pn], 0..) |ch, i| buf[len + i] = ch;
    len += pn;
    return buf[0..len];
}

// ---- shared table pieces ------------------------------------------------------------

const Col = struct {
    title: []const u8,
    w: f32,
    alignment: ui_mod.Align = .start,
};

/// Scale the width of the first column so the row of columns fills `width`.
/// The value columns keep their reference size, like the fixed-width number
/// columns of the Windows Task Manager.
fn flexCols(cols: []Col, width: f32) void {
    if (cols.len == 0) return;
    var rest: f32 = 0;
    for (cols[1..]) |col| rest += col.w;
    cols[0].w = @max(cols[0].w, width - rest);
}

fn tableHeader(ui: *Ui, area: Rect, x0: f32, cols: []const Col, sort_col: u8, desc: bool) void {
    const hr: Rect = .{ .x = x0, .y = area.y, .w = area.w - (x0 - area.x) - 12, .h = col_header_h };
    // A quiet band: white cards glare in a light theme, so the header uses a
    // weak tint of the window background instead.
    const band = if (theme.is_light)
        theme.alpha(theme.text_primary, 0.05)
    else
        theme.alpha(theme.card, 0.55);
    ui.box(0, hr, 0, band);
    ui.separator(.{ .x = hr.x, .y = hr.y + hr.h - 1, .w = hr.w, .h = 1 });
    var x = hr.x + 12;
    for (cols, 0..) |col, i| {
        // A thin edge between the columns (Windows: the column separators).
        if (i > 0) {
            ui.box(
                0,
                .{ .x = x - 4, .y = hr.y + 6, .w = 1, .h = hr.h - 12 },
                0,
                theme.separator,
            );
        }
        const cr: Rect = .{ .x = x, .y = hr.y, .w = col.w - 8, .h = hr.h };
        const id = id_col_base + @as(u32, @intCast(i));
        const hot = ui.button(id, cr, theme.controlRadius(20));
        const sorted = sort_col == i;
        const color = if (sorted) theme.accent else if (hot)
            theme.text_primary
        else
            theme.text_secondary;
        const weight: ui_mod.Weight = if (sorted) .medium else .regular;
        const tx: Rect = .{ .x = cr.x + 4, .y = cr.y, .w = cr.w - 8, .h = cr.h };
        ui.fitted(tx, col.title, theme.footnote, color, weight, col.alignment);
        if (sorted) {
            const ay = cr.y + cr.h / 2 + (if (desc) @as(f32, 3) else -1);
            const title_w = ui.textWidth(col.title, theme.footnote, weight);
            const ax = cr.x + 4 + @min(title_w + 4, cr.w - 16);
            const tri: [3][2]f32 = if (desc)
                .{ .{ ax, ay - 4 }, .{ ax + 5, ay - 4 }, .{ ax + 2.5, ay + 1 } }
            else
                .{ .{ ax, ay + 1 }, .{ ax + 5, ay + 1 }, .{ ax + 2.5, ay - 4 } };
            var cmds: [8]zui.Command = undefined;
            var n: usize = 0;
            cmds[n] = .{ .move = tri[0] };
            cmds[n + 1] = .{ .line = tri[1] };
            cmds[n + 2] = .{ .line = tri[2] };
            cmds[n + 3] = .close;
            n += 4;
            ui.scene.item(0, .{ .path = .{
                .commands = cmds[0..n],
                .fill = .{ .color = theme.accent },
            } });
        }
        x += col.w;
    }
}

fn fmtMem(ui: *Ui, kib: u64) []const u8 {
    var buf: [32]u8 = undefined;
    const s = stats.formatMemKib(&buf, kib);
    return ui.fmt("{s}", .{s});
}

fn fmtRate(ui: *Ui, bps: u64) []const u8 {
    var buf: [32]u8 = undefined;
    const s = stats.formatRate(&buf, bps);
    return ui.fmt("{s}", .{s});
}

// ---- process tables (Processes and Details) -------------------------------------------

fn procColsDetails() [8]Col {
    return .{
        .{ .title = i18n.t("taskmgr.col.name"), .w = 180 },
        .{ .title = i18n.t("taskmgr.col.pid"), .w = 76, .alignment = .end },
        .{ .title = i18n.t("taskmgr.col.status"), .w = 86 },
        .{ .title = i18n.t("taskmgr.col.user"), .w = 100 },
        .{ .title = i18n.t("taskmgr.col.cpu"), .w = 64, .alignment = .end },
        .{ .title = i18n.t("taskmgr.col.memory"), .w = 96, .alignment = .end },
        .{ .title = i18n.t("taskmgr.col.threads"), .w = 66, .alignment = .end },
        .{ .title = i18n.t("taskmgr.col.ppid"), .w = 96, .alignment = .end },
    };
}

// The Processes table: the columns of the Windows Task Manager (the Status
// column shows only the suspended leaf, which Linux does not have).
fn procCols() [5]Col {
    return .{
        .{ .title = i18n.t("taskmgr.col.name"), .w = 280 },
        .{ .title = i18n.t("taskmgr.col.cpu"), .w = 92, .alignment = .end },
        .{ .title = i18n.t("taskmgr.col.memory"), .w = 108, .alignment = .end },
        .{ .title = i18n.t("taskmgr.col.disk"), .w = 112, .alignment = .end },
        .{ .title = i18n.t("taskmgr.col.gpu"), .w = 92, .alignment = .end },
    };
}

fn drawProcessTable(a: *App, ui: *Ui, area: Rect, details: bool) void {
    const x0 = area.x + 16;
    // The command bar (Windows: "Run new task" left, search right in the
    // rail). The end-task button stays at the right edge.
    drawCommandBar(a, ui, .{ .x = x0, .y = area.y + 8, .w = area.w - 32 - 124, .h = 26 }, details);
    const end_r: Rect = .{ .x = area.x + area.w - 128, .y = area.y + 8, .w = 112, .h = 26 };
    drawEndTaskButton(a, ui, end_r);
    // The columns fill the full table width: the name column takes the
    // slack, the value columns stay at the Windows reference width.
    const full_w = area.w - 32 - 12 - 12;
    var cols_det = procColsDetails();
    var cols_proc = procCols();
    flexCols(&cols_det, full_w);
    flexCols(&cols_proc, full_w);
    const head_area: Rect = .{ .x = area.x, .y = area.y + 40, .w = area.w, .h = col_header_h };
    if (details) {
        const idx = a.sortColIndex(true) orelse 255;
        tableHeader(ui, head_area, x0, &cols_det, @intCast(idx), a.sort_desc);
    } else {
        const idx = a.sortColIndex(false) orelse 255;
        tableHeader(ui, head_area, x0, &cols_proc, @intCast(idx), a.sort_desc);
    }
    const view: Rect = .{
        .x = x0,
        .y = head_area.y + col_header_h,
        .w = area.w - 32,
        .h = area.y + area.h - head_area.y - col_header_h - 4,
    };
    drawProcRows(a, ui, view, details, if (details) &cols_det else &cols_proc);
}

fn drawEndTaskButton(a: *App, ui: *Ui, r: Rect) void {
    const armed = a.end_arm_pid != 0;
    const has_sel = a.selectedProc() != null;
    // The Windows button is quiet: a flat background with red text. The
    // armed state of the confirm step inverts it.
    const fill = if (!has_sel)
        theme.card
    else if (armed)
        theme.alpha(theme.destructive, 0.85)
    else
        theme.alpha(theme.destructive, 0.10);
    const rad = theme.controlRadius(r.h);
    ui.box(0, r, rad, fill);
    if (has_sel) {
        _ = ui.button(id_end_task, r, rad);
    }
    const fg = if (!has_sel)
        theme.text_tertiary
    else if (armed)
        theme.on_accent
    else
        theme.destructive;
    const txt = if (armed) i18n.t("taskmgr.misc.end_task_arm") else i18n.t("taskmgr.misc.end_task");
    const tw = ui.textWidth(txt, theme.footnote, .medium);
    ui.label(
        .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h },
        txt,
        theme.footnote,
        fg,
        .medium,
        if (tw + 12 > r.w) .start else .center,
    );
}

// The command bar of the process tables: the "Run new task" box.
fn drawCommandBar(a: *App, ui: *Ui, r: Rect, details: bool) void {
    if (details) return;
    const icon_w: f32 = 20;
    const br: Rect = .{ .x = r.x, .y = r.y, .w = @min(300, r.w), .h = r.h };
    const editing = a.editing_run;
    ui.boxEdge(
        0,
        br,
        theme.controlRadius(br.h),
        if (editing) theme.alpha(theme.accent, 0.10) else theme.card,
        if (editing) theme.alpha(theme.accent, 0.6) else theme.outline,
    );
    ui.hit(br, id_run_task);
    ui.icon(.{ .x = br.x + 8, .y = br.y + 6, .w = 14, .h = 14 }, .play, theme.text_tertiary);
    const text_r: Rect = .{ .x = br.x + 8 + icon_w, .y = br.y, .w = br.w - icon_w - 16, .h = br.h };
    if (a.run_len > 0 or editing) {
        ui.fitted(text_r, a.run_buf[0..a.run_len], theme.footnote,
            theme.text_primary, .regular, .start);
        if (editing) {
            const run_w = ui.textWidth(a.run_buf[0..a.run_len], theme.footnote, .regular);
            const cx = text_r.x + run_w + 1;
            ui.box(0, .{ .x = cx, .y = br.y + 6, .w = 1.5, .h = br.h - 12 }, 0, theme.accent);
        }
    } else {
        const label = i18n.t("taskmgr.misc.run_task");
        ui.fitted(text_r, label, theme.footnote, theme.text_tertiary, .regular, .start);
    }
}

fn drawProcRows(a: *App, ui: *Ui, view: Rect, details: bool, cols: []Col) void {
    if (view.h <= 0) return;
    // The virtual list of zui-kit (vlist.zig): only the rows of the viewport
    // are hit-tested and drawn, the frame cost does not grow with the list.
    const g = vlist.geometry(a.rows_n, row_h);
    const range = vlist.visible(g, a.scroll_pos, a.scroll_pos + view.h);
    const first: usize = @intCast(range[0]);
    const last: usize = @intCast(range[1]);
    ui.push(0, .{ .clip = .{ .rect = view } });
    ui.push(0, .{ .transform = .{ 1, 0, 0, 1, 0, -a.scroll_pos } });
    var buf32: [32]u8 = undefined;
    var row_i = first;
    while (row_i < last) : (row_i += 1) {
        const ry: Rect = .{
            .x = view.x,
            .y = view.y + vlist.start(g, row_i),
            .w = view.w,
            .h = row_h,
        };
        const row = a.rows[row_i];
        switch (row) {
            .group => |grp| drawGroupRow(a, ui, ry, grp, row_i, cols),
            .proc => |pr| {
                const p = a.sample.procs[pr.proc_idx];
                const id = id_row_base + @as(u32, @intCast(row_i));
                const sel = p.pid == a.sel_pid and p.start_epoch == a.sel_start;
                const hot_r: Rect = .{ .x = ry.x, .y = ry.y, .w = ry.w, .h = ry.h };
                if (sel) {
                    ui.box(0, hot_r, 0, theme.alpha(theme.accent, 0.18));
                    ui.hit(hot_r, id);
                } else if (!ui.button(id, hot_r, 0)) {
                    ui.hit(hot_r, id);
                }
                if (details) {
                    drawDetailRow(a, ui, ry, p, &buf32, cols);
                } else {
                    drawProcRow(a, ui, ry, p, pr, row_i, cols);
                }
            },
        }
    }
    ui.pop();
    ui.pop();
    ui.scrollbar(view, g.extent, a.scroll_pos);
}

// A section header row of the Processes page (Apps / Background processes)
// with the collapse chevron, the count and the rollup of the section.
fn drawGroupRow(a: *App, ui: *Ui, ry: Rect, group: app_mod.Group,
    row_i: usize, cols: []Col) void
{
    // Windows draws the section header as a flat band across the table.
    ui.box(0, ry, 0, theme.alpha(theme.text_primary, if (theme.is_light) 0.05 else 0.07));
    const hr = ry;
    const id = id_collapse_base + @as(u32, @intCast(row_i));
    if (!ui.button(id, hr, 0)) ui.hit(hr, id);
    const collapsed = a.group_collapsed[@intFromEnum(group)];
    chevron(ui, ry.x + 8, ry.y + ry.h / 2, collapsed, theme.text_secondary);
    const title = switch (group) {
        .apps => i18n.t("taskmgr.group.apps"),
        .background => i18n.t("taskmgr.group.background"),
    };
    const gs = a.group_stats[@intFromEnum(group)];
    var nb: [24]u8 = undefined;
    const cnt = std.fmt.bufPrint(&nb, " ({d})", .{gs.count}) catch "";
    ui.label(
        .{ .x = ry.x + 22, .y = ry.y, .w = 260, .h = ry.h },
        ui.fmt("{s}{s}", .{ title, cnt }),
        theme.footnote,
        theme.text_primary,
        .medium,
        .start,
    );
    // The rollup of the section under the data columns (Windows: same heat).
    var x = ry.x + 12 + cols[0].w;
    heatCell(ui, x, ry.y, cols[1].w, ry.h, gs.cpu);
    cellText(ui, x, ry.y, cols[1].w - 12, ry.h, fmtNum(ui, gs.cpu), theme.text_primary, .end);
    x += cols[1].w;
    heatCell(ui, x, ry.y, cols[2].w, ry.h, memPctOfTotal(a, gs.mem_kib));
    cellText(ui, x, ry.y, cols[2].w - 12, ry.h, fmtMemRollup(ui, gs.mem_kib), theme.text_primary, .end);
    x += cols[2].w;
    cellText(ui, x, ry.y, cols[3].w - 12, ry.h, fmtDisk(ui, gs.disk_bps), theme.text_primary, .end);
    x += cols[3].w;
    if (gs.gpu > 0.05) {
        heatCell(ui, x, ry.y, cols[4].w, ry.h, gs.gpu);
        cellText(ui, x, ry.y, cols[4].w - 12, ry.h, fmtNum(ui, gs.gpu), theme.text_primary, .end);
    }
}

// The expand/collapse chevron: right when collapsed, down when expanded.
fn chevron(ui: *Ui, x: f32, cy: f32, collapsed: bool, color: zui.Color) void {
    var cmds: [4]zui.Command = undefined;
    if (collapsed) {
        cmds[0] = .{ .move = .{ x, cy - 4 } };
        cmds[1] = .{ .line = .{ x + 4, cy } };
        cmds[2] = .{ .line = .{ x, cy + 4 } };
    } else {
        cmds[0] = .{ .move = .{ x - 1, cy - 2 } };
        cmds[1] = .{ .line = .{ x + 3, cy + 2 } };
        cmds[2] = .{ .line = .{ x + 7, cy - 2 } };
    }
    cmds[3] = .close;
    ui.scene.item(0, .{ .path = .{
        .commands = cmds[0..4],
        .fill = .{ .color = color },
    } });
}

// The heat cell of the Windows Task Manager: the usage color fills the
// whole cell, the alpha grows with the value (0..100 scale). Cells under
// half a percent stay empty.
fn heatCell(ui: *Ui, x: f32, y: f32, w: f32, h: f32, pct: f32) void {
    if (pct < 0.5 or w <= 4) return;
    const alpha = 0.26 + std.math.clamp(pct / 100.0, 0, 1.0) * 0.54;
    ui.box(0, .{ .x = x, .y = y, .w = w, .h = h }, 1, theme.alpha(theme.usageColor(pct), alpha));
}

// The disk rate of the Windows Task Manager: a byte rate under a KiB, a
// KiB rate under a MiB, MB/s with one decimal above.
fn fmtDisk(ui: *Ui, bps: u64) []const u8 {
    var buf: [32]u8 = undefined;
    if (bps < 1024) {
        const s = std.fmt.bufPrint(&buf, "{d}", .{bps}) catch "";
        return ui.fmt("{s} B/s", .{s});
    }
    if (bps < 1024 * 1024) {
        const s = std.fmt.bufPrint(&buf, "{d}", .{bps / 1024}) catch "";
        return ui.fmt("{s} K/s", .{s});
    }
    const mb = @as(f64, @floatFromInt(bps)) / (1024.0 * 1024.0);
    const s = std.fmt.bufPrint(&buf, "{d:.1}", .{mb}) catch "";
    return ui.fmt("{s} MB/s", .{s});
}

// The memory value of the Windows Task Manager: whole MB under a GB (one
// decimal under 10 MB so small processes do not read as zero), GB with one
// decimal above.
fn fmtMemMb(ui: *Ui, kib: u64) []const u8 {
    var buf: [32]u8 = undefined;
    if (kib >= 1024 * 1024) {
        const gb = @as(f64, @floatFromInt(kib)) / (1024.0 * 1024.0);
        const s = std.fmt.bufPrint(&buf, "{d:.1}", .{gb}) catch "";
        return ui.fmt("{s} G", .{s});
    }
    if (kib < 10 * 1024) {
        const mb = @as(f64, @floatFromInt(kib)) / 1024.0;
        const s = std.fmt.bufPrint(&buf, "{d:.1}", .{mb}) catch "";
        return ui.fmt("{s} M", .{s});
    }
    {
        const s = std.fmt.bufPrint(&buf, "{d}", .{kib / 1024}) catch "";
        return ui.fmt("{s} M", .{s});
    }
}

// The rollup memory of a section header: MB with one decimal.
fn fmtMemRollup(ui: *Ui, kib: u64) []const u8 {
    var buf: [32]u8 = undefined;
    if (kib >= 1024 * 1024) {
        const gb = @as(f64, @floatFromInt(kib)) / (1024.0 * 1024.0);
        const s = std.fmt.bufPrint(&buf, "{d:.1}", .{gb}) catch "";
        return ui.fmt("{s} G", .{s});
    }
    const mb = @as(f64, @floatFromInt(kib)) / 1024.0;
    const s = std.fmt.bufPrint(&buf, "{d:.1}", .{mb}) catch "";
    return ui.fmt("{s} M", .{s});
}

// The memory value of the Details table: whole KiB with group separators
// ("253,952 K"), like the Windows Task Manager.
fn fmtMemK(ui: *Ui, kib: u64) []const u8 {
    var digits: [24]u8 = undefined;
    const raw = std.fmt.bufPrint(&digits, "{d}", .{kib}) catch return "";
    var grouped: [36]u8 = undefined;
    var n: usize = 0;
    for (raw, 0..) |ch, i| {
        if (i > 0 and (raw.len - i) % 3 == 0 and n + 1 < grouped.len) {
            grouped[n] = ',';
            n += 1;
        }
        if (n + 1 >= grouped.len) break;
        grouped[n] = ch;
        n += 1;
    }
    return ui.fmt("{s} K", .{grouped[0..n]});
}

// The CPU and GPU numbers of the Processes table of the Windows Task
// Manager: the number with one decimal, no percent sign.
fn fmtNum(ui: *Ui, pct: f32) []const u8 {
    var buf: [24]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{d:.1}", .{pct}) catch "";
    return ui.fmt("{s}", .{s});
}

fn drawProcRow(a: *App, ui: *Ui, ry: Rect, p: monitor.Proc,
    pr: app_mod.ProcRow, row_i: usize, cols: []Col) void
{
    const x0 = ry.x + 12;
    const ty = ry.y;
    const th = ry.h;
    // The tree: the indent of the depth, then the collapse chevron of a
    // parent (its own hit target) or the zombie badge.
    const indent: f32 = @as(f32, @floatFromInt(pr.depth)) * 18;
    var nx = x0 + indent;
    if (pr.has_children) {
        const cid = id_collapse_base + @as(u32, @intCast(row_i));
        const cr: Rect = .{ .x = nx + 2, .y = ry.y + 6, .w = 16, .h = ry.h - 12 };
        ui.hit(cr, cid);
        chevron(ui, nx + 6, ry.y + ry.h / 2, a.isPidCollapsed(p.pid), theme.text_secondary);
    }
    nx += 18;
    const name_color = if (p.state == .zombie) theme.warning else theme.text_primary;
    cellText(ui, nx, ty, x0 + cols[0].w - 4 - nx, th, p.nameSlice(), name_color, .start);
    var x = x0 + cols[0].w;
    // CPU, memory, disk and GPU cells with the heat fill behind the value.
    heatCell(ui, x, ty, cols[1].w, th, p.cpu_pct);
    cellText(ui, x, ty, cols[1].w - 12, th, fmtNum(ui, p.cpu_pct), theme.text_primary, .end);
    x += cols[1].w;
    heatCell(ui, x, ty, cols[2].w, th, memPctOfTotal(a, p.mem_kib));
    cellText(ui, x, ty, cols[2].w - 12, th, fmtMemMb(ui, p.mem_kib), theme.text_primary, .end);
    x += cols[2].w;
    const disk_pct = diskHeatPct(a, p.disk_bps);
    heatCell(ui, x, ty, cols[3].w, th, disk_pct);
    cellText(ui, x, ty, cols[3].w - 12, th, fmtDisk(ui, p.disk_bps), theme.text_primary, .end);
    x += cols[3].w;
    if (p.gpu_pct > 0.05 or p.vram_kib > 0) {
        heatCell(ui, x, ty, cols[4].w, th, p.gpu_pct);
        cellText(ui, x, ty, cols[4].w - 12, th, fmtNum(ui, p.gpu_pct), theme.text_primary, .end);
    } else {
        cellText(ui, x, ty, cols[4].w - 12, th, i18n.t("taskmgr.misc.na"),
            theme.text_tertiary, .end);
    }
}

// The disk heat scales by the busiest process of the sample (the column is
// a rate, not a percent).
fn diskHeatPct(a: *App, bps: u64) f32 {
    if (bps == 0) return 0;
    var max_bps: u64 = 1;
    for (a.sample.procs[0..a.sample.proc_n]) |*p| max_bps = @max(max_bps, p.disk_bps);
    const pct = @as(f32, @floatFromInt(bps)) / @as(f32, @floatFromInt(max_bps)) * 60;
    return std.math.clamp(pct, 0, 60);
}

fn drawDetailRow(a: *App, ui: *Ui, ry: Rect, p: monitor.Proc, buf: []u8, cols: []Col) void {
    var x = ry.x + 12;
    const ty = ry.y;
    const th = ry.h;
    cellText(ui, x, ty, cols[0].w - 16, th, p.nameSlice(), theme.text_primary, .start);
    x += cols[0].w;
    const pid_s = std.fmt.bufPrint(buf, "{d}", .{p.pid}) catch "";
    cellText(ui, x, ty, cols[1].w - 16, th, ui.fmt("{s}", .{pid_s}), theme.text_primary, .end);
    x += cols[1].w;
    cellText(ui, x, ty, cols[2].w - 16, th, stateText(p.state), theme.text_secondary, .start);
    x += cols[2].w;
    const uname = a.users.name(p.uid);
    cellText(ui, x, ty, cols[3].w - 16, th, uname, theme.text_secondary, .start);
    x += cols[3].w;
    cellPct(a, ui, x, ty, cols[4].w - 20, th, p.cpu_pct, buf);
    x += cols[4].w;
    cellText(ui, x, ty, cols[5].w - 16, th, fmtMemK(ui, p.mem_kib), theme.text_primary, .end);
    x += cols[5].w;
    const thr = std.fmt.bufPrint(buf, "{d}", .{p.threads}) catch "";
    cellText(ui, x, ty, cols[6].w - 16, th, ui.fmt("{s}", .{thr}), theme.text_primary, .end);
    x += cols[6].w;
    const ppid_s = std.fmt.bufPrint(buf, "{d}", .{p.ppid}) catch "";
    cellText(ui, x, ty, cols[7].w - 16, th, ui.fmt("{s}", .{ppid_s}), theme.text_secondary, .end);
}

fn memPctOfTotal(a: *App, kib: u64) f32 {
    const total = a.sample.mem.total_kib;
    if (total == 0) return 0;
    const pct = @as(f32, @floatFromInt(kib)) / @as(f32, @floatFromInt(total)) * 100;
    return std.math.clamp(pct, 0, 100);
}

fn cellText(
    ui: *Ui,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    text: []const u8,
    color: zui.Color,
    alignment: ui_mod.Align,
) void {
    if (w <= 4) return;
    const rr: Rect = .{ .x = x, .y = y, .w = w, .h = h };
    ui.fitted(rr, text, theme.footnote, color, .regular, alignment);
}

fn cellPct(a: *App, ui: *Ui, x: f32, y: f32, w: f32, h: f32, pct: f32, buf: []u8) void {
    _ = a;
    if (w <= 4) return;
    // The Details table of the Windows Task Manager shows plain values: no
    // percent sign, no heat, no bar.
    const s = std.fmt.bufPrint(buf, "{d:0>2}", .{@as(u32, @intFromFloat(pct))}) catch "";
    const rr: Rect = .{ .x = x, .y = y, .w = w, .h = h };
    ui.fitted(rr, ui.fmt("{s}", .{s}), theme.footnote, theme.text_primary, .regular, .end);
}

// ---- the process context menu ---------------------------------------------------------

pub const menu_row_h: f32 = 28;
const menu_sep_h: f32 = 9;
const menu_pad: f32 = 5;
pub const menu_width: f32 = 226;
const prio_width: f32 = 168;
pub const svc_menu_width: f32 = 170;

fn menuItemLabel(item: app_mod.MenuItem) []const u8 {
    return switch (item) {
        .end_task => i18n.t("taskmgr.menu.end_task"),
        .end_tree => i18n.t("taskmgr.menu.end_tree"),
        .priority => i18n.t("taskmgr.menu.priority"),
        .open_location => i18n.t("taskmgr.menu.open_location"),
        .copy => i18n.t("taskmgr.menu.copy"),
        .go_details => i18n.t("taskmgr.menu.go_details"),
        else => "",
    };
}

fn prioLabel(idx: usize) []const u8 {
    return switch (idx) {
        0 => i18n.t("taskmgr.prio.high"),
        1 => i18n.t("taskmgr.prio.above"),
        2 => i18n.t("taskmgr.prio.normal"),
        3 => i18n.t("taskmgr.prio.below"),
        else => i18n.t("taskmgr.prio.idle"),
    };
}

/// The total height of the menu panel (rows plus separators and padding).
pub fn menuHeight() f32 {
    var h: f32 = 2 * menu_pad;
    for (0..app_mod.MenuItem.count()) |i| {
        const item: app_mod.MenuItem = @enumFromInt(i);
        h += if (item == .sep1 or item == .sep2) menu_sep_h else menu_row_h;
    }
    return h;
}

/// The rect of the open menu, clamped into the window.
pub fn menuRect(a: *const App, ui: *Ui) Rect {
    const w = menu_width;
    const h = menuHeight();
    const x = std.math.clamp(a.menu_xy[0], 4, @max(4, ui.width - w - 4));
    const y = std.math.clamp(a.menu_xy[1], 4, @max(4, ui.height - h - 4));
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn menuRow(r: Rect, y: f32) Rect {
    return .{ .x = r.x + menu_pad, .y = y, .w = r.w - 2 * menu_pad, .h = menu_row_h };
}

// The menu panel: one column of items with the two separators, the danger
// color of the end items, the chevron of the priority submenu.
fn drawMenu(a: *App, ui: *Ui) void {
    if (!a.menu_open) return;
    if (a.menu_svc >= 0) {
        drawServiceMenu(a, ui);
        return;
    }
    const r = menuRect(a, ui);
    ui.push(0, .{ .clip = .{ .rect = ui.bounds() } });
    ui.glass(r, .l2, theme.r_m);
    const target = a.menuProc();
    var y = r.y + menu_pad;
    for (0..app_mod.MenuItem.count()) |i| {
        const item: app_mod.MenuItem = @enumFromInt(i);
        if (item == .sep1 or item == .sep2) {
            ui.separator(.{ .x = r.x + 12, .y = y + menu_sep_h / 2, .w = r.w - 24, .h = 1 });
            y += menu_sep_h;
            continue;
        }
        const row = menuRow(r, y);
        y += menu_row_h;
        const enabled = switch (item) {
            .end_task, .end_tree => target != null and target.?.state.endable(),
            .open_location => target != null,
            .go_details => a.page != .details,
            else => target != null,
        };
        const id = id_menu_base + @as(u32, @intCast(i));
        if (enabled) {
            _ = ui.button(id, row, theme.r_s);
        }
        const danger = item == .end_task or item == .end_tree;
        const color = if (!enabled)
            theme.text_tertiary
        else if (danger)
            theme.destructive
        else
            theme.text_primary;
        ui.fitted(
            .{ .x = row.x + 12, .y = row.y, .w = row.w - 40, .h = row.h },
            menuItemLabel(item),
            theme.body,
            color,
            .regular,
            .start,
        );
        if (item == .priority) {
            ui.icon(
                .{ .x = row.x + row.w - 22, .y = row.y + (row.h - 14) / 2, .w = 14, .h = 14 },
                .chevron_right,
                theme.text_secondary,
            );
        }
    }
    if (a.menu_prio_open) drawPrioSubmenu(a, ui, r);
    ui.pop();
}

// The service menu (Windows: Start / Stop / Restart on the service rows).
// The entries run the service manager command of the system (sv or
// systemctl); the result depends on the permission of the user.
fn drawServiceMenu(a: *App, ui: *Ui) void {
    const svc = a.menuService() orelse return;
    const labels = [_][]const u8{
        i18n.t("taskmgr.svc.start"),
        i18n.t("taskmgr.svc.stop"),
        i18n.t("taskmgr.svc.restart"),
        i18n.t("taskmgr.svc.copy"),
    };
    const n: f32 = @floatFromInt(labels.len);
    const w = svc_menu_width;
    const h = 2 * menu_pad + n * menu_row_h;
    const x = std.math.clamp(a.menu_xy[0], 4, @max(4, ui.width - w - 4));
    const yy = std.math.clamp(a.menu_xy[1], 4, @max(4, ui.height - h - 4));
    const r: Rect = .{ .x = x, .y = yy, .w = w, .h = h };
    ui.push(0, .{ .clip = .{ .rect = ui.bounds() } });
    ui.glass(r, .l2, theme.r_m);
    var y = r.y + menu_pad;
    for (labels, 0..) |label, i| {
        const row = menuRow(r, y);
        y += menu_row_h;
        const id = id_svc_menu_base + @as(u32, @intCast(i));
        // Start helps a service that is down; stop and restart help one that
        // runs. Windows still shows every entry; a disabled entry reads as
        // unavailable, which is more honest than a click without effect.
        const enabled = switch (i) {
            0 => !svc.running,
            1, 2 => svc.running,
            else => true,
        };
        if (enabled) {
            _ = ui.button(id, row, theme.r_s);
        }
        ui.fitted(
            .{ .x = row.x + 12, .y = row.y, .w = row.w - 20, .h = row.h },
            label,
            theme.body,
            if (enabled) theme.text_primary else theme.text_tertiary,
            .regular,
            .start,
        );
    }
    ui.pop();
}

// The priority submenu beside the main menu: a radio list of the nice values.
fn drawPrioSubmenu(a: *App, ui: *Ui, main: Rect) void {
    const n: f32 = @floatFromInt(app_mod.prio_nice.len);
    const h = 2 * menu_pad + n * menu_row_h;
    var x = main.x + main.w - 2;
    if (x + prio_width > ui.width - 4) x = main.x - prio_width + 2;
    // The submenu opens beside the priority row.
    var py = main.y + menu_pad;
    for (0..@intFromEnum(app_mod.MenuItem.priority)) |i| {
        const item: app_mod.MenuItem = @enumFromInt(i);
        py += if (item == .sep1 or item == .sep2) menu_sep_h else menu_row_h;
    }
    const r: Rect = .{ .x = x, .y = py, .w = prio_width, .h = h };
    ui.glass(r, .l2, theme.r_m);
    const cur_nice: i8 = if (a.menuProc()) |p| p.nice else 0;
    var y = r.y + menu_pad;
    for (app_mod.prio_nice, 0..) |nice, i| {
        const row = menuRow(r, y);
        y += menu_row_h;
        const id = id_prio_base + @as(u32, @intCast(i));
        _ = ui.button(id, row, theme.r_s);
        const on = nice == cur_nice;
        if (on) {
            ui.icon(
                .{ .x = row.x + 6, .y = row.y + (row.h - 12) / 2, .w = 12, .h = 12 },
                .check,
                theme.accent,
            );
        }
        // Linux: the priority is the nice value. The label shows it in
        // parentheses next to the level name.
        var nb: [24]u8 = undefined;
        const ns = std.fmt.bufPrint(&nb, "({d})", .{nice}) catch "";
        ui.fitted(
            .{ .x = row.x + 24, .y = row.y, .w = row.w - 32, .h = row.h },
            ui.fmt("{s} {s}", .{ prioLabel(i), ns }),
            theme.body,
            theme.text_primary,
            .regular,
            .start,
        );
    }
}

// ---- performance page ---------------------------------------------------------------

fn drawPerformance(a: *App, ui: *Ui, area: Rect) void {
    const rail_w: f32 = 150;
    var y = area.y + 12;
    const res = [_]app_mod.PerfResource{ .cpu, .memory, .disk, .network, .gpu };
    for (res, 0..) |res_kind, i| {
        const rr: Rect = .{ .x = area.x + 8, .y = y, .w = rail_w - 16, .h = 44 };
        const id = id_perf_base + @as(u32, @intCast(i));
        const sel = a.perf == res_kind;
        if (sel) {
            ui.box(0, rr, theme.controlRadius(12), theme.alpha(theme.accent, 0.14));
        } else {
            _ = ui.button(id, rr, theme.controlRadius(12));
        }
        const r_name = perfResName(res_kind);
        ui.fitted(
            .{ .x = rr.x + 10, .y = rr.y + 3, .w = rr.w - 16, .h = 18 },
            r_name,
            theme.footnote,
            if (sel) theme.text_primary else theme.text_secondary,
            .medium,
            .start,
        );
        const pct = perfResPct(a, res_kind);
        var pb: [16]u8 = undefined;
        const ps = std.fmt.bufPrint(&pb, "{d:.0}%", .{pct}) catch "";
        ui.fitted(
            .{ .x = rr.x + 10, .y = rr.y + 20, .w = rr.w - 16, .h = 20 },
            ui.fmt("{s}", .{ps}),
            theme.title3,
            theme.usageColor(pct),
            .medium,
            .start,
        );
        y += rr.h + 4;
    }
    const sep: Rect = .{ .x = area.x + rail_w, .y = area.y + 8, .w = 1, .h = area.h - 16 };
    ui.box(0, sep, 0, theme.separator);

    const main: Rect = .{
        .x = area.x + rail_w + 16,
        .y = area.y + 10,
        .w = area.w - rail_w - 32,
        .h = area.h - 20,
    };
    drawPerfMain(a, ui, main);
}

fn perfResName(res: app_mod.PerfResource) []const u8 {
    return switch (res) {
        .cpu => i18n.t("taskmgr.perf.cpu"),
        .memory => i18n.t("taskmgr.perf.memory"),
        .disk => i18n.t("taskmgr.perf.disk"),
        .network => i18n.t("taskmgr.perf.network"),
        .gpu => i18n.t("taskmgr.perf.gpu"),
    };
}

fn perfResPct(a: *App, res: app_mod.PerfResource) f32 {
    return switch (res) {
        .cpu => a.sample.cpu_pct,
        .memory => a.sample.mem.usedPercent(),
        .disk => blk: {
            const total = a.sample.disk_read_bps + a.sample.disk_write_bps;
            const peak = @max(histMax(&a.disk_r_hist), histMax(&a.disk_w_hist));
            if (peak == 0) break :blk 0;
            break :blk std.math.clamp(@as(f32, @floatFromInt(total)) / peak * 100, 0, 100);
        },
        .network => blk: {
            const total = a.sample.net_rx_bps + a.sample.net_tx_bps;
            const peak = @max(histMax(&a.net_rx_hist), histMax(&a.net_tx_hist));
            if (peak == 0) break :blk 0;
            break :blk std.math.clamp(@as(f32, @floatFromInt(total)) / peak * 100, 0, 100);
        },
        .gpu => a.sample.gpu.busy orelse 0,
    };
}

fn histMax(h: *const stats.History) f32 {
    var out: [120]f32 = undefined;
    var peak: f32 = 0;
    for (h.ordered(&out)) |v| peak = @max(peak, v);
    return peak;
}

fn drawPerfMain(a: *App, ui: *Ui, r: Rect) void {
    var y = r.y;
    // Title: the resource name and the headline value.
    const name = perfResName(a.perf);
    const name_r: Rect = .{ .x = r.x, .y = y, .w = 220, .h = 24 };
    ui.label(name_r, name, theme.title2, theme.text_primary, .bold, .start);
    y += 4;
    const graph: Rect = .{ .x = r.x, .y = y + 24, .w = r.w, .h = @max(120, r.h * 0.42) };
    y = graph.y + graph.h + 14;
    drawPerfGraph(a, ui, graph);
    drawPerfDetails(a, ui, .{ .x = r.x, .y = y, .w = r.w, .h = r.y + r.h - y });
}

fn drawPerfGraph(a: *App, ui: *Ui, r: Rect) void {
    ui.glass(r, .l1, theme.r_m);
    const gr = ui_mod.insetXY(r, 14, 12);
    // The grid lines at 25/50/75% of the graph maximum.
    for (1..4) |i| {
        const gy = gr.y + gr.h * @as(f32, @floatFromInt(i)) / 4;
        ui.box(0, .{ .x = gr.x, .y = gy, .w = gr.w, .h = 1 }, 0, theme.alpha(theme.separator, 0.5));
    }
    var vals: [120]f32 = undefined;
    var vals2: [120]f32 = undefined;
    var head_buf: [40]u8 = undefined;
    var head: []const u8 = "";
    var max_label: []const u8 = "";
    var max_buf: [40]u8 = undefined;
    switch (a.perf) {
        .cpu => {
            const got = a.cpu_hist.ordered(&vals);
            head = std.fmt.bufPrint(&head_buf, "{d:.0}%", .{a.sample.cpu_pct}) catch "";
            ui.sparkline(gr, got, theme.accent, 2, 0.18);
            max_label = "100%";
        },
        .memory => {
            const got = a.mem_hist.ordered(&vals);
            head = std.fmt.bufPrint(&head_buf, "{d:.0}%", .{a.sample.mem.usedPercent()}) catch "";
            ui.sparkline(gr, got, theme.accent, 2, 0.18);
            max_label = "100%";
        },
        .gpu => {
            const got = a.gpu_hist.ordered(&vals);
            head = std.fmt.bufPrint(&head_buf, "{d:.0}%", .{a.sample.gpu.busy orelse 0}) catch "";
            ui.sparkline(gr, got, theme.accent, 2, 0.18);
            max_label = "100%";
        },
        .network => {
            const peak = @max(1024, @max(histMax(&a.net_rx_hist), histMax(&a.net_tx_hist)));
            const scale: scales.LinearScale = .{ .domain = .{ 0, peak } };
            const nice = scale.nice(4);
            const rx = a.net_rx_hist.ordered(&vals);
            const tx = a.net_tx_hist.ordered(&vals2);
            normInto(vals[0..], rx, nice.domain[1]);
            normInto(vals2[0..], tx, nice.domain[1]);
            ui.sparkline(gr, vals[0..], theme.accent, 2, 0.15);
            ui.sparkline(gr, vals2[0..], theme.usageColor(60), 1.5, 0.08);
            head = rateText(&head_buf, a.sample.net_rx_bps + a.sample.net_tx_bps);
            max_label = rateText(&max_buf, @intFromFloat(nice.domain[1]));
        },
        .disk => {
            const peak = @max(1024, @max(histMax(&a.disk_r_hist), histMax(&a.disk_w_hist)));
            const scale: scales.LinearScale = .{ .domain = .{ 0, peak } };
            const nice = scale.nice(4);
            const rd = a.disk_r_hist.ordered(&vals);
            const wr = a.disk_w_hist.ordered(&vals2);
            normInto(vals[0..], rd, nice.domain[1]);
            normInto(vals2[0..], wr, nice.domain[1]);
            ui.sparkline(gr, vals[0..], theme.accent, 2, 0.15);
            ui.sparkline(gr, vals2[0..], theme.usageColor(60), 1.5, 0.08);
            head = rateText(&head_buf, a.sample.disk_read_bps + a.sample.disk_write_bps);
            max_label = rateText(&max_buf, @intFromFloat(nice.domain[1]));
        },
    }
    // Headline value inside the graph, and the axis maximum at the top right.
    ui.label(
        .{ .x = r.x + 16, .y = r.y + 8, .w = 200, .h = 34 },
        head,
        theme.title1,
        theme.text_primary,
        .bold,
        .start,
    );
    ui.label(
        .{ .x = r.x + r.w - 170, .y = r.y + 8, .w = 150, .h = 18 },
        i18n.fmt(ui, "taskmgr.perf.of_max", .{max_label}),
        theme.caption,
        theme.text_tertiary,
        .regular,
        .end,
    );
    ui.label(
        .{ .x = r.x + r.w - 170, .y = r.y + r.h - 22, .w = 150, .h = 16 },
        "0",
        theme.caption,
        theme.text_tertiary,
        .regular,
        .end,
    );
}

fn normInto(dst: []f32, src: []const f32, max: f64) void {
    if (max <= 0) return;
    const inv: f32 = @floatCast(1.0 / max);
    for (dst[0..src.len], src) |*d, v| d.* = v * inv;
}

fn rateText(buf: []u8, bps: u64) []const u8 {
    return stats.formatRate(buf, bps);
}

fn detailRow(ui: *Ui, x: f32, y: f32, w: f32, label: []const u8, value: []const u8) void {
    const lr: Rect = .{ .x = x, .y = y, .w = 150, .h = 18 };
    const vr: Rect = .{ .x = x + 150, .y = y, .w = w - 150, .h = 18 };
    ui.fitted(lr, label, theme.footnote, theme.text_secondary, .regular, .start);
    ui.fitted(vr, value, theme.footnote, theme.text_primary, .regular, .start);
}

fn drawPerfDetails(a: *App, ui: *Ui, r: Rect) void {
    const col_w = (r.w - 20) / 2;
    const lx = r.x;
    const rx = r.x + col_w + 20;
    var ly = r.y + 6;
    var ry = r.y + 6;
    const step: f32 = 24;
    var b64: [64]u8 = undefined;
    const s = &a.sample;
    switch (a.perf) {
        .cpu => {
            detailRow(ui, lx, ly, col_w, i18n.t("taskmgr.perf.model"), s.cpuModelSlice());
            ly += step;
            detailRow(ui, lx, ly, col_w, i18n.t("taskmgr.perf.load_avg"), s.loadAvgSlice());
            ly += step;
            var ub: [48]u8 = undefined;
            detailRow(ui, lx, ly, col_w, i18n.t("taskmgr.perf.up_time"), uptimeText(&ub));
            ly += step;
            if (s.cpu_temp) |t| {
                const v = std.fmt.bufPrint(&b64, "{d:.0} °C", .{t}) catch "";
                detailRow(ui, rx, ry, col_w, i18n.t("taskmgr.perf.temp"), ui.fmt("{s}", .{v}));
                ry += step;
            }
            if (s.cpu_mhz) |mhz| {
                const v = std.fmt.bufPrint(&b64, "{d:.2} GHz", .{mhz / 1000}) catch "";
                detailRow(ui, rx, ry, col_w, "cpu MHz", ui.fmt("{s}", .{v}));
                ry += step;
            }
            const pc = std.fmt.bufPrint(&b64, "{d}", .{s.core_n}) catch "";
            detailRow(ui, rx, ry, col_w, i18n.t("taskmgr.perf.handles"), ui.fmt("{s}", .{pc}));
            ry += step;
            drawCoreGrid(a, ui, .{ .x = rx, .y = ry + 2, .w = col_w, .h = r.y + r.h - ry - 4 });
        },
        .memory => {
            const used = s.mem.total_kib -| s.mem.available_kib;
            var vb: [96]u8 = undefined;
            const v = std.fmt.bufPrint(&vb, "{s} / {s}", .{
                stats.formatMemKib(b64[0..32], used),
                stats.formatMemKib(b64[32..64], s.mem.total_kib),
            }) catch "";
            detailRow(ui, lx, ly, col_w, i18n.t("taskmgr.perf.memory"), ui.fmt("{s}", .{v}));
            ly += step;
            const cached = s.mem.cached_kib +| s.mem.buffers_kib;
            detailRow(ui, lx, ly, col_w, i18n.t("taskmgr.perf.cached"), fmtMem(ui, cached));
            ly += step;
            var sb: [96]u8 = undefined;
            const sv = std.fmt.bufPrint(&sb, "{s} / {s}", .{
                stats.formatMemKib(b64[0..32], s.mem.swapUsedKib()),
                stats.formatMemKib(b64[32..64], s.mem.swap_total_kib),
            }) catch "";
            detailRow(ui, rx, ry, col_w, i18n.t("taskmgr.perf.swap"), ui.fmt("{s}", .{sv}));
            ry += step;
        },
        .disk => {
            detailRow(ui, lx, ly, col_w, i18n.t("taskmgr.perf.read"), fmtRate(ui, s.disk_read_bps));
            ly += step;
            detailRow(ui, lx, ly, col_w, i18n.t("taskmgr.perf.write"),
                fmtRate(ui, s.disk_write_bps));
            ly += step;
            if (s.root) |ms| {
                var vb: [96]u8 = undefined;
                const v = std.fmt.bufPrint(&vb, "{d:.0}% ({d:.0} / {d:.0} GiB)",
                    .{ ms.pct, ms.used_gib, ms.total_gib }) catch "";
                detailRow(ui, rx, ry, col_w, i18n.t("taskmgr.perf.root_full"), ui.fmt("{s}", .{v}));
                ry += step;
                const br: Rect = .{ .x = rx, .y = ry + 4, .w = col_w - 8, .h = 5 };
                ui.box(0, br, 2.5, theme.track);
                const fill_r: Rect = .{ .x = br.x, .y = br.y, .w = br.w * ms.pct / 100, .h = br.h };
                ui.box(0, fill_r, 2.5, theme.usageColor(ms.pct));
                ry += 18;
            }
        },
        .network => {
            detailRow(ui, lx, ly, col_w, i18n.t("taskmgr.perf.receive"), fmtRate(ui, s.net_rx_bps));
            ly += step;
            detailRow(ui, lx, ly, col_w, i18n.t("taskmgr.perf.send"), fmtRate(ui, s.net_tx_bps));
            ly += step;
        },
        .gpu => {
            detailRow(ui, lx, ly, col_w, i18n.t("taskmgr.perf.model"), s.gpu.labelSlice());
            ly += step;
            if (s.gpu.temp) |t| {
                const v = std.fmt.bufPrint(&b64, "{d:.0} °C", .{t}) catch "";
                detailRow(ui, lx, ly, col_w, i18n.t("taskmgr.perf.temp"), ui.fmt("{s}", .{v}));
                ly += step;
            }
            if (s.gpu.power_w) |w| {
                const v = std.fmt.bufPrint(&b64, "{d:.0} W", .{w}) catch "";
                detailRow(ui, lx, ly, col_w, "Power", ui.fmt("{s}", .{v}));
                ly += step;
            }
            if (s.gpu.vram_total > 0) {
                var vb: [128]u8 = undefined;
                const v = std.fmt.bufPrint(&vb, "{s} / {s}", .{
                    bytesText(b64[0..32], s.gpu.vram_used),
                    bytesText(b64[32..64], s.gpu.vram_total),
                }) catch "";
                detailRow(ui, rx, ry, col_w, i18n.t("taskmgr.perf.vram"), ui.fmt("{s}", .{v}));
                ry += step;
            }
        },
    }
}

fn bytesText(buf: []u8, bytes: u64) []const u8 {
    return stats.formatMemKib(buf, bytes / 1024);
}

fn uptimeText(buf: []u8) []const u8 {
    return stats.formatUptime(buf);
}

fn drawCoreGrid(a: *App, ui: *Ui, r: Rect) void {
    const n = a.sample.core_n;
    if (n == 0 or r.w <= 40 or r.h <= 10) return;
    const cols: usize = if (n > 16) 8 else if (n > 4) 4 else 2;
    const gap: f32 = 5;
    const cw = (r.w - gap * @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols));
    const rows = (n + cols - 1) / cols;
    const rows_f: f32 = @floatFromInt(rows);
    const ch = @min((r.h - gap * (rows_f - 1)) / rows_f, 30);
    if (ch < 8) return;
    for (0..n) |i| {
        const cx = r.x + @as(f32, @floatFromInt(i % cols)) * (cw + gap);
        const cy = r.y + @as(f32, @floatFromInt(i / cols)) * (ch + gap);
        const cell: Rect = .{ .x = cx, .y = cy, .w = cw, .h = ch };
        ui.boxEdge(0, cell, 4, theme.alpha(theme.card, 0.6), theme.outline);
        const pct = a.sample.core_pct[i];
        const fh = @max(1, (cell.h - 6) * std.math.clamp(pct / 100, 0, 1));
        ui.box(
            0,
            .{ .x = cell.x + 3, .y = cell.y + cell.h - 3 - fh, .w = cell.w - 6, .h = fh },
            2,
            theme.usageColor(pct),
        );
    }
}

// ---- startup apps ---------------------------------------------------------------------

fn drawStartup(a: *App, ui: *Ui, area: Rect) void {
    const cols = [_]Col{
        .{ .title = i18n.t("taskmgr.col.name"), .w = 240 },
        .{ .title = i18n.t("taskmgr.col.publisher"), .w = 200 },
        .{ .title = i18n.t("taskmgr.col.type"), .w = 90 },
        .{ .title = i18n.t("taskmgr.col.status"), .w = 110 },
    };
    const x0 = area.x + 16;
    const head: Rect = .{ .x = area.x, .y = area.y + 8, .w = area.w, .h = col_header_h };
    tableHeader(ui, head, x0, &cols, 255, false);
    if (a.startup_n == 0) {
        ui.label(
            .{ .x = x0, .y = head.y + 60, .w = 300, .h = 22 },
            i18n.t("taskmgr.startup.empty"),
            theme.body,
            theme.text_tertiary,
            .regular,
            .start,
        );
        return;
    }
    const rows_area: Rect = .{
        .x = x0,
        .y = head.y + col_header_h,
        .w = area.w - 32,
        .h = @max(0, area.y + area.h - head.y - col_header_h - 4),
    };
    if (rows_area.h <= 0) return;
    const g = vlist.geometry(a.startup_n, row_h);
    const range = vlist.visible(g, a.scroll_pos, a.scroll_pos + rows_area.h);
    ui.push(0, .{ .clip = .{ .rect = rows_area } });
    ui.push(0, .{ .transform = .{ 1, 0, 0, 1, 0, -a.scroll_pos } });
    var row_i: usize = @intCast(range[0]);
    while (row_i < range[1]) : (row_i += 1) {
        const sp = &a.startups[row_i];
        const ry: Rect = .{
            .x = x0,
            .y = rows_area.y + vlist.start(g, row_i),
            .w = rows_area.w - 12,
            .h = row_h,
        };
        const i = row_i;
        const id = id_startup_base + @as(u32, @intCast(i));
        _ = ui.button(id, ry, 0);
        var x = ry.x + 12;
        cellText(ui, x, ry.y, cols[0].w - 16, row_h, sp.nameSlice(), theme.text_primary, .start);
        x += cols[0].w;
        cellText(ui, x, ry.y, cols[1].w - 16, row_h, sp.publisherSlice(),
            theme.text_secondary, .start);
        x += cols[1].w;
        const kind = if (sp.user_entry)
            i18n.t("taskmgr.startup.user_item")
        else
            i18n.t("taskmgr.startup.system_item");
        cellText(ui, x, ry.y, cols[2].w - 16, row_h, kind, theme.text_secondary, .start);
        x += cols[2].w;
        // The status cell is its own hit: a click toggles the entry.
        const tid = id_startup_toggle + @as(u32, @intCast(i));
        const tr: Rect = .{ .x = x, .y = ry.y + 3, .w = cols[3].w - 24, .h = row_h - 6 };
        const on = sp.enabled;
        const pill_fill = if (on)
            theme.alpha(theme.success, 0.22)
        else
            theme.alpha(theme.warning, 0.20);
        const pill_col = if (on) theme.success else theme.warning;
        _ = ui.button(tid, tr, theme.controlRadius(tr.h));
        ui.box(0, tr, theme.controlRadius(tr.h), pill_fill);
        const stxt = if (on)
            i18n.t("taskmgr.startup.enabled")
        else
            i18n.t("taskmgr.startup.disabled");
        ui.label(tr, stxt, theme.caption, pill_col, .medium, .center);
    }
    ui.pop();
    ui.pop();
    ui.scrollbar(rows_area, g.extent, a.scroll_pos);
}

// ---- users ------------------------------------------------------------------------------

fn drawUsers(a: *App, ui: *Ui, area: Rect) void {
    const cols = [_]Col{
        .{ .title = i18n.t("taskmgr.col.user"), .w = 180 },
        .{ .title = i18n.t("taskmgr.misc.processes"), .w = 110, .alignment = .end },
        .{ .title = i18n.t("taskmgr.col.cpu"), .w = 100, .alignment = .end },
        .{ .title = i18n.t("taskmgr.col.memory"), .w = 120, .alignment = .end },
        .{ .title = i18n.t("taskmgr.col.disk"), .w = 120, .alignment = .end },
    };
    const x0 = area.x + 16;
    ui.label(
        .{ .x = x0, .y = area.y + 8, .w = 420, .h = 20 },
        i18n.t("taskmgr.users.signout_na"),
        theme.caption,
        theme.text_tertiary,
        .regular,
        .start,
    );
    const head: Rect = .{ .x = area.x, .y = area.y + 32, .w = area.w, .h = col_header_h };
    tableHeader(ui, head, x0, &cols, 255, false);
    var b32: [32]u8 = undefined;
    const rows_area: Rect = .{
        .x = x0,
        .y = head.y + col_header_h,
        .w = area.w - 32,
        .h = @max(0, area.y + area.h - head.y - col_header_h - 4),
    };
    if (rows_area.h <= 0) return;
    const g = vlist.geometry(a.user_n, row_h);
    const range = vlist.visible(g, a.scroll_pos, a.scroll_pos + rows_area.h);
    ui.push(0, .{ .clip = .{ .rect = rows_area } });
    ui.push(0, .{ .transform = .{ 1, 0, 0, 1, 0, -a.scroll_pos } });
    var row_i: usize = @intCast(range[0]);
    while (row_i < range[1]) : (row_i += 1) {
        const ur = &a.user_rows[row_i];
        const ry: Rect = .{
            .x = x0,
            .y = rows_area.y + vlist.start(g, row_i),
            .w = rows_area.w - 12,
            .h = row_h,
        };
        const i = row_i;
        const id = id_user_base + @as(u32, @intCast(i));
        _ = ui.button(id, ry, 0);
        var x = ry.x + 12;
        const uname = a.users.name(ur.uid);
        var nb: [48]u8 = undefined;
        const shown = if (uname.len > 0)
            uname
        else
            std.fmt.bufPrint(&nb, "{d}", .{ur.uid}) catch "";
        cellText(ui, x, ry.y, cols[0].w - 16, row_h, shown, theme.text_primary, .start);
        x += cols[0].w;
        const pc = std.fmt.bufPrint(&b32, "{d}", .{ur.procs}) catch "";
        cellText(ui, x, ry.y, cols[1].w - 16, row_h, ui.fmt("{s}", .{pc}),
            theme.text_primary, .end);
        x += cols[1].w;
        cellPct(a, ui, x, ry.y, cols[2].w - 20, row_h, ur.cpu, &b32);
        x += cols[2].w;
        cellText(ui, x, ry.y, cols[3].w - 16, row_h, fmtMem(ui, ur.mem_kib),
            theme.text_primary, .end);
        x += cols[3].w;
        cellText(ui, x, ry.y, cols[4].w - 16, row_h, fmtRate(ui, ur.disk_bps),
            theme.text_primary, .end);
    }
    ui.pop();
    ui.pop();
    ui.scrollbar(rows_area, g.extent, a.scroll_pos);
}

// ---- services -----------------------------------------------------------------------------

fn drawServices(a: *App, ui: *Ui, area: Rect) void {
    const cols = [_]Col{
        .{ .title = i18n.t("taskmgr.col.name"), .w = 300 },
        .{ .title = i18n.t("taskmgr.col.state"), .w = 140 },
    };
    const x0 = area.x + 16;
    const head: Rect = .{ .x = area.x, .y = area.y + 8, .w = area.w, .h = col_header_h };
    tableHeader(ui, head, x0, &cols, 255, false);
    if (a.service_kind == .none) {
        ui.label(
            .{ .x = x0, .y = head.y + 60, .w = 420, .h = 22 },
            i18n.t("taskmgr.services.empty"),
            theme.body,
            theme.text_tertiary,
            .regular,
            .start,
        );
        return;
    }
    const rows_area: Rect = .{
        .x = x0,
        .y = head.y + col_header_h,
        .w = area.w - 32,
        .h = @max(0, area.y + area.h - head.y - col_header_h - 4),
    };
    if (rows_area.h <= 0) return;
    const g = vlist.geometry(a.service_n, row_h);
    const range = vlist.visible(g, a.scroll_pos, a.scroll_pos + rows_area.h);
    ui.push(0, .{ .clip = .{ .rect = rows_area } });
    ui.push(0, .{ .transform = .{ 1, 0, 0, 1, 0, -a.scroll_pos } });
    var row_i: usize = @intCast(range[0]);
    while (row_i < range[1]) : (row_i += 1) {
        const svc = &a.services[row_i];
        const ry: Rect = .{
            .x = x0,
            .y = rows_area.y + vlist.start(g, row_i),
            .w = rows_area.w - 12,
            .h = row_h,
        };
        const i = row_i;
        const id = id_service_base + @as(u32, @intCast(i));
        _ = ui.button(id, ry, 0);
        var x = ry.x + 12;
        cellText(ui, x, ry.y, cols[0].w - 16, row_h, svc.nameSlice(), theme.text_primary, .start);
        x += cols[0].w;
        const st_col = if (svc.running) theme.success else theme.text_secondary;
        const st_txt = if (svc.running)
            i18n.t("taskmgr.services.running")
        else
            i18n.t("taskmgr.services.stopped");
        cellText(ui, x, ry.y, cols[1].w - 16, row_h, st_txt, st_col, .start);
    }
    ui.pop();
    ui.pop();
    ui.scrollbar(rows_area, g.extent, a.scroll_pos);
}

// ---- app history -----------------------------------------------------------------------------

fn drawHistory(a: *App, ui: *Ui, area: Rect) void {
    const cols = [_]Col{
        .{ .title = i18n.t("taskmgr.col.name"), .w = 240 },
        .{ .title = i18n.t("taskmgr.col.cpu_time"), .w = 130, .alignment = .end },
        .{ .title = i18n.t("taskmgr.detail.io_read"), .w = 140, .alignment = .end },
        .{ .title = i18n.t("taskmgr.detail.io_write"), .w = 140, .alignment = .end },
    };
    const x0 = area.x + 16;
    ui.label(
        .{ .x = x0, .y = area.y + 8, .w = 420, .h = 20 },
        i18n.t("taskmgr.history.hint"),
        theme.caption,
        theme.text_tertiary,
        .regular,
        .start,
    );
    // Reset button, right side of the hint row.
    const rr: Rect = .{ .x = area.x + area.w - 190, .y = area.y + 6, .w = 170, .h = 26 };
    const hot = ui.button(id_history_reset, rr, theme.controlRadius(rr.h));
    const fill = if (hot) theme.card_hover else theme.card;
    ui.boxEdge(0, rr, theme.controlRadius(rr.h), fill, theme.outline);
    ui.label(
        .{ .x = rr.x, .y = rr.y, .w = rr.w, .h = rr.h },
        i18n.t("taskmgr.history.reset"),
        theme.footnote,
        theme.text_primary,
        .medium,
        .center,
    );
    const head: Rect = .{ .x = area.x, .y = area.y + 36, .w = area.w, .h = col_header_h };
    tableHeader(ui, head, x0, &cols, 255, false);
    var b32: [32]u8 = undefined;
    // Sort copy: highest CPU time first. The entries array is small (96), sort a
    // copy of indexes each build.
    var idx: [extras.max_history]u16 = undefined;
    const n = a.history.n;
    for (0..n) |i| idx[i] = @intCast(i);
    std.sort.pdq(u16, idx[0..n], &a.history.entries, struct {
        fn f(entries: *[extras.max_history]extras.HistoryEntry, x: u16, yy: u16) bool {
            return entries[x].cpu_ticks > entries[yy].cpu_ticks;
        }
    }.f);
    const rows_area: Rect = .{
        .x = x0,
        .y = head.y + col_header_h,
        .w = area.w - 32,
        .h = @max(0, area.y + area.h - head.y - col_header_h - 4),
    };
    if (rows_area.h <= 0) return;
    const g = vlist.geometry(n, row_h);
    const range = vlist.visible(g, a.scroll_pos, a.scroll_pos + rows_area.h);
    ui.push(0, .{ .clip = .{ .rect = rows_area } });
    ui.push(0, .{ .transform = .{ 1, 0, 0, 1, 0, -a.scroll_pos } });
    var row_i: usize = @intCast(range[0]);
    while (row_i < range[1]) : (row_i += 1) {
        const ei = idx[row_i];
        const e = a.history.entries[ei];
        const ry: Rect = .{
            .x = x0,
            .y = rows_area.y + vlist.start(g, row_i),
            .w = rows_area.w - 12,
            .h = row_h,
        };
        var x = ry.x + 12;
        cellText(ui, x, ry.y, cols[0].w - 16, row_h, e.nameSlice(), theme.text_primary, .start);
        x += cols[0].w;
        const secs = e.cpuSeconds();
        const cs = std.fmt.bufPrint(&b32, "{d}:{d:0>2}", .{ secs / 60, secs % 60 }) catch "";
        cellText(ui, x, ry.y, cols[1].w - 16, row_h, ui.fmt("{s}", .{cs}),
            theme.text_primary, .end);
        x += cols[1].w;
        cellText(ui, x, ry.y, cols[2].w - 16, row_h, bytesTextUi(ui, e.io_read_bytes),
            theme.text_primary, .end);
        x += cols[2].w;
        cellText(ui, x, ry.y, cols[3].w - 16, row_h, bytesTextUi(ui, e.io_write_bytes),
            theme.text_primary, .end);
    }
    ui.pop();
    ui.pop();
    ui.scrollbar(rows_area, g.extent, a.scroll_pos);
}

fn bytesTextUi(ui: *Ui, bytes: u64) []const u8 {
    var buf: [32]u8 = undefined;
    const s = stats.formatMemKib(&buf, bytes / 1024);
    return ui.fmt("{s}", .{s});
}

// ---- status bar -------------------------------------------------------------------------------

fn drawStatusBar(a: *App, ui: *Ui) void {
    const r: Rect = .{ .x = 0, .y = ui.height - status_h, .w = ui.width, .h = status_h };
    ui.box(0, r, 0, theme.alpha(theme.glass_l1, if (theme.is_light) 0.5 else 0.4));
    ui.separator(.{ .x = 0, .y = r.y, .w = r.w, .h = 1 });
    var b96: [96]u8 = undefined;
    const procs = std.fmt.bufPrint(
        &b96,
        "{s} {d}  ·  {s} {d}",
        .{
            i18n.t("taskmgr.misc.processes"), a.sample.proc_total,
            i18n.t("taskmgr.misc.threads"),  a.sample.thread_total,
        },
    ) catch "";
    ui.label(
        .{ .x = nav_w + 16, .y = r.y, .w = 420, .h = r.h },
        ui.fmt("{s}", .{procs}),
        theme.caption,
        theme.text_secondary,
        .regular,
        .start,
    );
    if (a.prio_denied_until_ns != 0) {
        ui.label(
            .{ .x = nav_w + 16, .y = r.y, .w = 460, .h = r.h },
            i18n.t("taskmgr.misc.prio_denied"),
            theme.caption,
            theme.destructive,
            .regular,
            .start,
        );
    }
    var ub: [48]u8 = undefined;
    const up = i18n.print(&ub, "taskmgr.status.uptime", .{uptimeText(&b96)});
    var ub2: [64]u8 = undefined;
    const users = i18n.print(&ub2, "taskmgr.status.users", .{a.user_n});
    const tail = ui.fmt("{s}  ·  {s}", .{ users, up });
    const tw = ui.textWidth(tail, theme.caption, .regular);
    ui.label(
        .{ .x = ui.width - tw - 20, .y = r.y, .w = tw + 4, .h = r.h },
        tail,
        theme.caption,
        theme.text_secondary,
        .regular,
        .end,
    );
}
