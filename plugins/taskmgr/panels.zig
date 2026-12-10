// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The floating and docked panels: the context menus of the processes, the
//! services and the CPU graph, the column chooser and the process inspector.
const std = @import("std");
const shell = @import("shell");
const zui = @import("zui");
const theme = shell.theme;
const i18n = shell.i18n;
const clock = shell.clock;
const ui_mod = shell.ui;
const app_mod = @import("app.zig");
const cells = @import("cells.zig");
const fmt = @import("fmt.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const App = app_mod.App;
const MenuItem = app_mod.MenuItem;

pub const id_menu: u32 = 0x8000;
pub const id_prio: u32 = 0x8080;
pub const id_service: u32 = 0x80C0;
pub const id_column: u32 = 0x8200;
/// The menu of the CPU graph, and its list of graphs.
pub const id_graph_change: u32 = 0x8300;
pub const id_graph_kernel: u32 = 0x8301;
pub const id_graph_kind: u32 = 0x8310;
pub const id_inspector_close: u32 = 0x8210;
/// The window behind an open menu. A click closes the menu.
pub const id_dismiss: u32 = 0x8211;
pub const id_divider: u32 = 0x8212;
pub const service_items = 4;

const row_h: f32 = 30;
const sep_h: f32 = 9;
const pad: f32 = 5;
const menu_w: f32 = 220;
const prio_w: f32 = 190;

/// Place a menu at the pointer. It opens to the other side of the pointer
/// when the space below or to the right is too small.
pub fn place(at: [2]f32, w: f32, h: f32, bw: f32, bh: f32) Rect {
    const edge: f32 = 6;
    var x = at[0] + 1;
    var y = at[1] + 1;
    if (x + w > bw - edge) x = at[0] - w;
    if (y + h > bh - edge) y = at[1] - h;
    return .{
        .x = std.math.clamp(x, edge, @max(edge, bw - edge - w)),
        .y = std.math.clamp(y, edge, @max(edge, bh - edge - h)),
        .w = w,
        .h = h,
    };
}

pub fn drawMenus(a: *App, ui: *Ui) void {
    if (!a.menu_open and !a.cols_menu_open) return;
    ui.hit(ui.bounds(), id_dismiss);
    if (a.cols_menu_open) return drawColumns(a, ui);
    switch (a.menu_kind) {
        .proc => drawProcMenu(a, ui),
        .service => drawServiceMenu(a, ui),
        .graph => drawGraphMenu(a, ui),
    }
}

fn panel(ui: *Ui, r: Rect) void {
    const rad = @min(theme.r_m, 12);
    ui.shadow(r, rad, theme.rgb(0x000000, if (theme.is_light) 0.18 else 0.40), 24, 8);
    // The menu lies on text, so its back is opaque.
    const hex = theme.mixHex(theme.base_bg_hex, 0xFFFFFF, if (theme.is_light) 0.5 else 0.07);
    ui.boxEdge(0, r, rad, theme.rgb(hex, 1), theme.alpha(theme.text_primary, 0.14));
    ui.hit(r, 0);
}

fn menuRow(ui: *Ui, r: Rect, y: f32, id: u32, label: []const u8, on: bool, danger: bool) void {
    const row: Rect = .{ .x = r.x + pad, .y = y, .w = r.w - 2 * pad, .h = row_h };
    if (on) _ = ui.button(id, row, @min(theme.r_xs, 7));
    const ink = if (!on) theme.text_tertiary else if (danger) fmt.danger() else theme.text_primary;
    const tr: Rect = .{ .x = row.x + 12, .y = y, .w = row.w - 24, .h = row_h };
    ui.fitted(tr, label, theme.body, ink, .regular, .start);
}

/// A row with room for a check mark. Returns the rectangle of its text.
fn checkRow(ui: *Ui, r: Rect, y: f32, id: u32, label: []const u8, checked: bool) Rect {
    const row: Rect = .{ .x = r.x + pad, .y = y, .w = r.w - 2 * pad, .h = row_h };
    _ = ui.button(id, row, @min(theme.r_xs, 7));
    if (checked) ui.icon(.{ .x = row.x + 9, .y = y + 8, .w = 14, .h = 14 }, .check, theme.accent);
    const tr: Rect = .{ .x = row.x + 32, .y = y, .w = row.w - 42, .h = row_h };
    ui.fitted(tr, label, theme.body, theme.text_primary, .regular, .start);
    return tr;
}

/// The arrow of a row that opens a list beside the menu.
fn subArrow(ui: *Ui, r: Rect, y: f32, ink: zui.Color) void {
    const x = r.x + r.w - pad - 21;
    ui.icon(.{ .x = x, .y = y + 9, .w = 12, .h = 12 }, .chevron_right, ink);
}

/// The place of the list beside the row at `row_y` of the menu `main`.
fn subPlace(ui: *Ui, main: Rect, row_y: f32, w: f32, rows: usize) Rect {
    const h = 2 * pad + row_h * @as(f32, @floatFromInt(rows));
    var x = main.x + main.w - 3;
    if (x + w > ui.width - 6) x = main.x - w + 3;
    return .{ .x = x, .y = @min(row_y - pad, ui.height - 6 - h), .w = w, .h = h };
}

fn itemLabel(item: MenuItem) []const u8 {
    return switch (item) {
        .end_task => i18n.t("taskmgr.menu.end_task"),
        .end_tree => i18n.t("taskmgr.menu.end_tree"),
        .priority => i18n.t("taskmgr.menu.priority"),
        .open_location => i18n.t("taskmgr.menu.open_location"),
        .copy => i18n.t("taskmgr.menu.copy"),
        .go_details => i18n.t("taskmgr.menu.go_details"),
        .properties => i18n.t("taskmgr.menu.properties"),
        .sep1, .sep2 => "",
    };
}

fn drawProcMenu(a: *App, ui: *Ui) void {
    var h: f32 = 2 * pad;
    for (0..MenuItem.count()) |i| {
        h += if (@as(MenuItem, @fromBackingInt(@intCast(i))).isSep()) sep_h else row_h;
    }
    const r = place(a.menu_xy, menu_w, h, ui.width, ui.height);
    panel(ui, r);
    const p = a.menuProc();
    var y = r.y + pad;
    var prio_y = y;
    for (0..MenuItem.count()) |i| {
        const item: MenuItem = @fromBackingInt(@intCast(i));
        if (item.isSep()) {
            ui.separator(.{ .x = r.x + 12, .y = y + 4, .w = r.w - 24, .h = 1 });
            y += sep_h;
            continue;
        }
        const on = if (p) |pp| switch (item) {
            .end_task, .end_tree => pp.state.endable() and !pp.kernel,
            .open_location => !pp.kernel,
            .go_details => a.page != .details,
            else => true,
        } else false;
        const danger = item == .end_task or item == .end_tree;
        menuRow(ui, r, y, id_menu + @as(u32, @intCast(i)), itemLabel(item), on, danger);
        if (item == .priority) {
            prio_y = y;
            subArrow(ui, r, y, if (on) theme.text_secondary else theme.text_tertiary);
        }
        y += row_h;
    }
    if (a.menu_sub_open and p != null) drawPriority(ui, r, prio_y, p.?.nice);
}

fn prioLabel(i: usize) []const u8 {
    return switch (i) {
        0 => i18n.t("taskmgr.prio.high"),
        1 => i18n.t("taskmgr.prio.above"),
        2 => i18n.t("taskmgr.prio.normal"),
        3 => i18n.t("taskmgr.prio.below"),
        else => i18n.t("taskmgr.prio.idle"),
    };
}

fn drawPriority(ui: *Ui, main: Rect, row_y: f32, nice_now: i8) void {
    const r = subPlace(ui, main, row_y, prio_w, app_mod.prio_nice.len);
    panel(ui, r);
    for (app_mod.prio_nice, 0..) |nice, i| {
        const ry = r.y + pad + row_h * @as(f32, @floatFromInt(i));
        const id = id_prio + @as(u32, @intCast(i));
        const tr = checkRow(ui, r, ry, id, prioLabel(i), nice == nice_now);
        var b: [8]u8 = undefined;
        const ns = std.fmt.bufPrint(&b, "{d}", .{nice}) catch "";
        ui.label(tr, ns, theme.footnote, theme.text_tertiary, .regular, .end);
    }
}

fn drawGraphMenu(a: *App, ui: *Ui) void {
    const r = place(a.menu_xy, menu_w, 2 * pad + 2 * row_h, ui.width, ui.height);
    panel(ui, r);
    const y = r.y + pad;
    _ = checkRow(ui, r, y, id_graph_change, i18n.t("taskmgr.menu.graph_change"), false);
    subArrow(ui, r, y, theme.text_secondary);
    const kernel = i18n.t("taskmgr.menu.graph_kernel");
    _ = checkRow(ui, r, y + row_h, id_graph_kernel, kernel, a.show_kernel);
    if (!a.menu_sub_open) return;

    const sr = subPlace(ui, r, y, prio_w, app_mod.CpuGraph.count);
    panel(ui, sr);
    for (0..app_mod.CpuGraph.count) |i| {
        const kind: app_mod.CpuGraph = @fromBackingInt(@intCast(i));
        const label = switch (kind) {
            .overall => i18n.t("taskmgr.menu.graph_overall"),
            .logical => i18n.t("taskmgr.perf.cores"),
        };
        const ry = sr.y + pad + row_h * @as(f32, @floatFromInt(i));
        const id = id_graph_kind + @as(u32, @intCast(i));
        _ = checkRow(ui, sr, ry, id, label, kind == a.cpu_graph);
    }
}

fn drawServiceMenu(a: *App, ui: *Ui) void {
    const svc = a.menuService() orelse return;
    const labels = [service_items][]const u8{
        i18n.t("taskmgr.svc.start"),
        i18n.t("taskmgr.svc.stop"),
        i18n.t("taskmgr.svc.restart"),
        i18n.t("taskmgr.svc.copy"),
    };
    const r = place(a.menu_xy, 180, 2 * pad + service_items * row_h + sep_h, ui.width, ui.height);
    panel(ui, r);
    var y = r.y + pad;
    for (labels, 0..) |label, i| {
        if (i == 3) {
            ui.separator(.{ .x = r.x + 12, .y = y + 4, .w = r.w - 24, .h = 1 });
            y += sep_h;
        }
        const on = switch (i) {
            0 => !svc.running,
            1, 2 => svc.running,
            else => true,
        };
        menuRow(ui, r, y, id_service + @as(u32, @intCast(i)), label, on, false);
        y += row_h;
    }
}

fn drawColumns(a: *App, ui: *Ui) void {
    const h = 2 * pad + 28 + row_h * app_mod.extra_count;
    const r = place(a.cols_menu_xy, 190, h, ui.width, ui.height);
    panel(ui, r);
    const hr: Rect = .{ .x = r.x + 17, .y = r.y + pad, .w = r.w - 34, .h = 28 };
    ui.fitted(
        hr,
        i18n.t("taskmgr.col.choose"),
        theme.footnote,
        theme.text_secondary,
        .regular,
        .start,
    );
    for (0..app_mod.extra_count) |i| {
        const col: app_mod.ExtraCol = @fromBackingInt(@intCast(i));
        const y = r.y + pad + 28 + row_h * @as(f32, @floatFromInt(i));
        const on = a.show_cols & (@as(u8, 1) << @intCast(i)) != 0;
        const label = switch (col) {
            .pid => i18n.t("taskmgr.col.pid"),
            .user => i18n.t("taskmgr.col.user"),
            .threads => i18n.t("taskmgr.col.threads"),
            .nice => i18n.t("taskmgr.col.nice"),
            .vram => i18n.t("taskmgr.col.vram"),
        };
        _ = checkRow(ui, r, y, id_column + @as(u32, @intCast(i)), label, on);
    }
}

// ---- inspector -------------------------------------------------------------------

pub const inspector_min: f32 = 240;

/// The inspector leaves at least the half of the page to the table.
pub fn inspectorWidth(a: *const App, page_w: f32) f32 {
    return std.math.clamp(a.inspector_w, inspector_min, @max(inspector_min, @min(560, page_w / 2)));
}

fn pairRow(ui: *Ui, r: Rect, y: *f32, label: []const u8, value: []const u8) void {
    if (y.* + 24 > r.y + r.h) return;
    const lw = @min(118, r.w * 0.42);
    const lr: Rect = .{ .x = r.x, .y = y.*, .w = lw - 8, .h = 24 };
    ui.fitted(lr, label, theme.footnote, theme.text_secondary, .regular, .start);
    const vr: Rect = .{ .x = r.x + lw, .y = y.*, .w = r.w - lw, .h = 24 };
    ui.fitted(vr, value, theme.footnote, theme.text_primary, .regular, .start);
    y.* += 24;
}

/// The length of the longest start of `text` that fits in `w`.
fn fitLen(ui: *Ui, text: []const u8, w: f32) usize {
    if (ui.textWidth(text, theme.footnote, .regular) <= w) return text.len;
    var lo: usize = 0;
    var hi = text.len;
    while (hi - lo > 1) {
        const mid = lo + (hi - lo) / 2;
        const part = text[0..start(text, mid)];
        if (ui.textWidth(part, theme.footnote, .regular) <= w) lo = mid else hi = mid;
    }
    return start(text, lo);
}

/// The start of the code point at `at`.
fn start(text: []const u8, at: usize) usize {
    var i = at;
    while (i > 0 and i < text.len and text[i] & 0xC0 == 0x80) i -= 1;
    return i;
}

/// A label and its text on as many lines as fit (at most `max`).
fn block(ui: *Ui, r: Rect, y: *f32, label: []const u8, value: []const u8, max: usize) void {
    if (y.* + 42 > r.y + r.h) return;
    const lr: Rect = .{ .x = r.x, .y = y.*, .w = r.w, .h = 20 };
    ui.fitted(lr, label, theme.footnote, theme.text_secondary, .regular, .start);
    y.* += 21;
    var rest = value;
    for (0..max) |i| {
        if (rest.len == 0 or y.* + 18 > r.y + r.h) break;
        const last = i + 1 == max or y.* + 36 > r.y + r.h;
        const n = if (last) rest.len else @max(1, fitLen(ui, rest, r.w));
        const tr: Rect = .{ .x = r.x, .y = y.*, .w = r.w, .h = 18 };
        ui.fitted(tr, rest[0..n], theme.footnote, theme.text_primary, .regular, .start);
        rest = rest[n..];
        y.* += 18;
    }
    y.* += 12;
}

pub fn drawInspector(a: *App, ui: *Ui, r: Rect) void {
    // The divider: the gap between the table and the panel.
    const hot = ui.hover == id_divider or a.drag == .divider;
    const grip: Rect = .{ .x = r.x - 7.5, .y = r.y + r.h / 2 - 18, .w = 3, .h = 36 };
    const ink = if (hot) theme.accent else theme.alpha(theme.text_primary, 0.18);
    ui.box(0, grip, 1.5, ink);
    ui.hit(.{ .x = r.x - 11, .y = r.y, .w = 10, .h = r.h }, id_divider);

    ui.settingsCard(r, @min(theme.r_m, 12), 0);
    const in = ui_mod.insetXY(r, 16, 12);
    const cr: Rect = .{ .x = in.x + in.w - 24, .y = in.y, .w = 28, .h = 28 };
    const close_hot = ui.button(id_inspector_close, cr, theme.controlRadius(28));
    ui.icon(
        ui_mod.inset(cr, 8),
        .close,
        if (close_hot) theme.text_primary else theme.text_secondary,
    );
    const p = a.selectedProc() orelse {
        const tr: Rect = .{ .x = in.x, .y = in.y, .w = in.w - 34, .h = 28 };
        ui.fitted(
            tr,
            i18n.t("taskmgr.insp.none"),
            theme.body,
            theme.text_secondary,
            .regular,
            .start,
        );
        return;
    };
    const i = a.indexOf(p);
    const title = a.procName(i);
    const ib: Rect = .{ .x = in.x, .y = in.y + 2, .w = 24, .h = 24 };
    const has_app = a.apps != null and a.app_of[i] != @import("names.zig").none;
    if (has_app) a.apps.?.drawIcon(ui, a.app_of[i], ib);
    const tx: f32 = if (has_app) 34 else 0;
    const tr: Rect = .{ .x = in.x + tx, .y = in.y, .w = in.w - 34 - tx, .h = 28 };
    ui.fitted(tr, title, theme.title3, theme.text_primary, .bold, .start);

    var y = in.y + 40;
    var b: [64]u8 = undefined;
    pairRow(ui, in, &y, i18n.t("taskmgr.insp.pid"), fmt.int(&b, p.pid));
    pairRow(ui, in, &y, i18n.t("taskmgr.insp.ppid"), fmt.int(&b, p.ppid));
    pairRow(ui, in, &y, i18n.t("taskmgr.insp.user"), cells.userName(a, p.uid, &b));
    pairRow(ui, in, &y, i18n.t("taskmgr.insp.status"), cells.stateText(p.state));
    pairRow(ui, in, &y, i18n.t("taskmgr.insp.cpu"), fmt.pct(&b, p.cpu_pct));
    pairRow(ui, in, &y, i18n.t("taskmgr.insp.memory"), fmt.mem(&b, p.mem_kib));
    pairRow(ui, in, &y, i18n.t("taskmgr.insp.vmem"), fmt.mem(&b, p.vmem_bytes / 1024));
    pairRow(ui, in, &y, i18n.t("taskmgr.col.disk"), fmt.rate(&b, p.disk_bps));
    pairRow(ui, in, &y, i18n.t("taskmgr.insp.threads"), fmt.int(&b, p.threads));
    pairRow(ui, in, &y, i18n.t("taskmgr.insp.nice"), fmt.int(&b, p.nice));
    if (p.start_epoch > 0) {
        const local = clock.local(@intCast(p.start_epoch));
        pairRow(
            ui,
            in,
            &y,
            i18n.t("taskmgr.insp.started"),
            clock.formatOptions(&b, local, true, true, true),
        );
    }
    y += 8;
    if (y < in.y + in.h) ui.separator(.{ .x = in.x, .y = y, .w = in.w, .h = 1 });
    y += 10;
    const mine = a.sample.sel_pid == p.pid;
    const na = i18n.t("taskmgr.misc.na");
    const cmd = if (mine and a.sample.selCmdlineSlice().len > 0) a.sample.selCmdlineSlice() else na;
    const exe = if (mine and a.sample.selExeSlice().len > 0) a.sample.selExeSlice() else na;
    block(ui, in, &y, i18n.t("taskmgr.insp.exe"), exe, 3);
    block(ui, in, &y, i18n.t("taskmgr.insp.cmdline"), cmd, 6);
}

test "a menu opens to the side that has space" {
    const free = place(.{ 100, 100 }, 200, 300, 900, 600);
    try std.testing.expectEqual(@as(f32, 101), free.x);
    const corner = place(.{ 880, 590 }, 200, 300, 900, 600);
    try std.testing.expectEqual(@as(f32, 680), corner.x);
    try std.testing.expectEqual(@as(f32, 290), corner.y);
    const tight = place(.{ 100, 200 }, 200, 500, 900, 520);
    try std.testing.expectEqual(@as(f32, 6), tight.y);
}
