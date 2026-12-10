// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The table of every list page: the header with the sort mark and the resize
//! handles, the visible rows and the scrollbar. Only the rows in the view are
//! laid out and drawn, so the cost of a frame does not grow with the list.
const std = @import("std");
const shell = @import("shell");
const theme = shell.theme;
const i18n = shell.i18n;
const ui_mod = shell.ui;
const zui = @import("zui");
const app_mod = @import("app.zig");
const cells = @import("cells.zig");
const vlist = @import("vlist.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const App = app_mod.App;
const Table = vlist.Table;

pub const id_col: u32 = 0x1000;
pub const id_resize: u32 = 0x1100;
pub const id_rows: u32 = 0x2000;
pub const id_bar: u32 = 0x2001;

/// The free strip at the right edge of the rows for the scrollbar.
pub const bar_w: f32 = 14;
/// The space at each side of a cell text.
pub const pad: f32 = 10;

pub fn title(page: app_mod.Page, col: vlist.Column) []const u8 {
    return switch (col) {
        .name => switch (page) {
            .connections => i18n.t("taskmgr.conn.process"),
            .users => i18n.t("taskmgr.col.user"),
            else => i18n.t("taskmgr.col.name"),
        },
        .pid => i18n.t("taskmgr.col.pid"),
        .status => i18n.t("taskmgr.col.status"),
        .user => i18n.t("taskmgr.col.user"),
        .cpu => i18n.t("taskmgr.col.cpu"),
        .memory => i18n.t("taskmgr.col.memory"),
        .disk => i18n.t("taskmgr.col.disk"),
        .gpu => i18n.t("taskmgr.col.gpu"),
        .threads => i18n.t("taskmgr.col.threads"),
        .ppid => i18n.t("taskmgr.col.ppid"),
        .nice => i18n.t("taskmgr.col.nice"),
        .vram => i18n.t("taskmgr.col.vram"),
        .publisher => i18n.t("taskmgr.col.publisher"),
        .kind => i18n.t("taskmgr.col.type"),
        .processes => i18n.t("taskmgr.col.processes"),
        .cpu_time => i18n.t("taskmgr.col.cpu_time"),
        .io_read => i18n.t("taskmgr.col.io_read"),
        .io_write => i18n.t("taskmgr.col.io_write"),
        .proto => i18n.t("taskmgr.conn.proto"),
        .local => i18n.t("taskmgr.conn.local"),
        .remote => i18n.t("taskmgr.conn.remote"),
    };
}

/// Lay out and draw the table of the current page in `area`.
pub fn draw(a: *App, ui: *Ui, area: Rect) void {
    const t = a.table();
    var dbuf: [vlist.max_cols]vlist.Def = undefined;
    const defs = a.defs(a.page, &dbuf);
    t.cols_n = vlist.layout(defs, &t.widths, @max(1, area.w - bar_w), &t.cols);
    t.rows = .{
        .x = area.x,
        .y = area.y + vlist.header_h,
        .w = area.w,
        .h = @max(1, area.h - vlist.header_h),
    };
    t.setTotal(a.rowCount());
    if (t.scroll.step(ui.now_ns, t.rows.h)) ui.retry = true;
    ui.hit(t.rows, id_rows);
    if (a.rowCount() == 0) {
        drawEmpty(a, ui, t.rows);
    } else {
        drawRows(a, ui, t);
        drawBar(a, ui, t);
    }
    drawHeader(a, ui, t, ui_mod.row(area, 0, vlist.header_h));
}

fn drawHeader(a: *App, ui: *Ui, t: *const Table, hr: Rect) void {
    for (t.cols[0..t.cols_n], 0..) |col, i| {
        const r: Rect = .{ .x = hr.x + col.x, .y = hr.y, .w = col.w, .h = hr.h };
        const id = id_col + @as(u32, @intCast(i));
        const hot = ui.button(id, ui_mod.insetXY(r, 2, 3), @min(6, theme.controlRadius(26)));
        const sorted = t.sort == col.id;
        const ink = if (sorted or hot) theme.text_primary else theme.text_secondary;
        const weight: ui_mod.Weight = if (sorted) .medium else .regular;
        const text = title(a.page, col.id);
        const mark: f32 = if (sorted) 15 else 0;
        const room = @max(0, r.w - 2 * pad - mark);
        const tw = @min(room, ui.textWidth(text, theme.footnote, weight));
        // The mark stands before a right-aligned title and after a left one.
        const tx = if (col.end) r.x + r.w - pad - tw else r.x + pad;
        ui.fitted(
            .{ .x = tx, .y = r.y, .w = tw + 1, .h = r.h },
            text,
            theme.footnote,
            ink,
            weight,
            .start,
        );
        if (!sorted) continue;
        const mx = if (col.end) tx - mark else tx + tw + 5;
        ui.icon(
            .{ .x = mx, .y = r.y + (r.h - 10) / 2, .w = 10, .h = 10 },
            if (t.desc) .chevron_down else .chevron_up,
            theme.accent,
        );
    }
    for (1..t.cols_n) |i| {
        const x = hr.x + t.cols[i].x;
        const id = id_resize + @as(u32, @intCast(i - 1));
        const active = ui.hover == id or ui.pressed == id;
        const w: f32 = if (active) 2 else 1;
        const line: Rect = .{ .x = x - w / 2, .y = hr.y + 8, .w = w, .h = hr.h - 16 };
        ui.box(0, line, 0, if (active) theme.accent else theme.separator);
        ui.hit(.{ .x = x - 5, .y = hr.y, .w = 10, .h = hr.h }, id);
    }
    ui.separator(.{ .x = hr.x, .y = hr.y + hr.h - 1, .w = hr.w, .h = 1 });
}

/// The row under a point, or null outside the rows.
pub fn rowAt(a: *const App, at: [2]f32) ?usize {
    const t = &a.tables[@backingInt(a.page)];
    if (!ui_mod.contains(t.rows, at) or at[0] > t.rows.x + t.rows.w - bar_w) return null;
    const y = at[1] - t.rows.y + t.scroll.pos;
    if (y < 0) return null;
    const row: usize = @intFromFloat(@floor(y / vlist.row_h));
    return if (row < a.rowCount()) row else null;
}

/// True when the point is on the chevron of this row.
pub fn onChevron(a: *const App, row: usize, at: [2]f32) bool {
    if (a.page != .processes or row >= a.rows_n) return false;
    const t = &a.tables[@backingInt(a.page)];
    const x = at[0] - t.rows.x;
    return switch (a.rows[row]) {
        .group => x < 30,
        .proc => |pr| blk: {
            const left = cells.indentOf(pr.depth);
            break :blk pr.has_children and x >= left - 4 and x < left + cells.chevron_w;
        },
    };
}

fn drawRows(a: *App, ui: *Ui, t: *const Table) void {
    const pos = ui.snap(t.scroll.pos);
    const range = vlist.visible(a.rowCount(), pos, pos + t.rows.h);
    const hover = if (a.pointer) |p| a.hoverRow(p) else null;
    const rad = @min(6, theme.controlRadius(vlist.row_h));
    ui.push(0, .{ .clip = .{ .rect = t.rows } });
    defer ui.pop();
    for (range[0]..range[1]) |row| {
        const r: Rect = .{
            .x = t.rows.x,
            .y = t.rows.y + @as(f32, @floatFromInt(row)) * vlist.row_h - pos,
            .w = t.rows.w - bar_w,
            .h = vlist.row_h,
        };
        const sel = t.sel != 0 and a.keyAt(row) == t.sel;
        const back = ui_mod.insetXY(r, 0, 1);
        if (sel) {
            ui.box(0, back, rad, theme.alpha(theme.accent, if (theme.is_light) 0.16 else 0.20));
        } else if (hover == row) ui.box(0, back, rad, theme.hover);
        cells.draw(a, ui, t, row, r);
        if (sel) ui.box(0, .{ .x = r.x, .y = r.y + 8, .w = 3, .h = r.h - 16 }, 1.5, theme.accent);
    }
}

fn drawBar(a: *App, ui: *Ui, t: *const Table) void {
    const th = vlist.thumb(t.rows.h, t.scroll.extent, t.scroll.pos) orelse return;
    const track: Rect = .{
        .x = t.rows.x + t.rows.w - bar_w,
        .y = t.rows.y,
        .w = bar_w,
        .h = t.rows.h,
    };
    ui.hit(track, id_bar);
    const held = a.drag == .thumb;
    const hot = held or ui.hover == id_bar;
    const awake = hot or ui.now_ns < a.bar_until_ns;
    const w: f32 = if (hot) 8 else 4;
    const x = track.x + track.w - w - 2;
    // At rest the thumb is faint. The pointer or a scroll makes it strong.
    const ink = if (held)
        theme.accent
    else
        theme.alpha(theme.text_primary, if (hot) 0.55 else if (awake) 0.40 else 0.16);
    const rail = theme.alpha(theme.text_primary, if (hot) 0.06 else 0);
    ui.box(0, .{ .x = x, .y = track.y, .w = w, .h = track.h }, w / 2, rail);
    // At rest the thumb fades. In motion it stays with the pointer.
    const still = !held and t.scroll.pos == t.scroll.target;
    const tag = if (still) ui_mod.tag("taskmgr.thumb", 0) else 0;
    ui.box(tag, .{ .x = x, .y = track.y + th.y, .w = w, .h = th.h }, w / 2, ink);
}

fn drawEmpty(a: *App, ui: *Ui, r: Rect) void {
    const busy = switch (a.page) {
        .services => !a.services_ready,
        .connections => !a.conns_ready,
        else => !a.ready,
    };
    const text = if (busy)
        i18n.t("taskmgr.misc.loading")
    else if (a.filter_len > 0)
        i18n.t("taskmgr.search.none")
    else switch (a.page) {
        .startup => i18n.t("taskmgr.startup.empty"),
        .services => i18n.t("taskmgr.services.empty"),
        .connections => i18n.t("taskmgr.conn.empty"),
        else => i18n.t("taskmgr.history.empty"),
    };
    const y = r.y + @min(140, r.h * 0.34);
    const icon: ui_mod.Icon = if (busy) .repeat else if (a.filter_len > 0) .search else .list;
    ui.icon(
        ui_mod.centered(.{ .x = r.x, .y = y, .w = r.w, .h = 28 }, 28, 28),
        icon,
        theme.text_tertiary,
    );
    const tr: Rect = .{ .x = r.x, .y = y + 38, .w = r.w, .h = 22 };
    ui.fitted(tr, text, theme.body, theme.text_secondary, .regular, .center);
}
