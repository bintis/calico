// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The cells of the table rows of every page. Numbers are right aligned with
//! digits of one width. A usage cell has a tint that grows with the value.
const std = @import("std");
const shell = @import("shell");
const zui = @import("zui");
const theme = shell.theme;
const i18n = shell.i18n;
const ui_mod = shell.ui;
const app_mod = @import("app.zig");
const extras = @import("extras.zig");
const fmt = @import("fmt.zig");
const monitor = @import("monitor.zig");
const names = @import("names.zig");
const table = @import("table.zig");
const vlist = @import("vlist.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const App = app_mod.App;
const Table = vlist.Table;

pub const id_toggle: u32 = 0x5000;

pub const chevron_w: f32 = 20;
const icon_w: f32 = 18;

/// The x of the chevron of a process row, from the table edge.
pub fn indentOf(depth: u8) f32 {
    return 10 + @as(f32, @floatFromInt(@min(depth, 8))) * 18;
}

pub fn stateText(s: monitor.ProcState) []const u8 {
    return switch (s) {
        .running => i18n.t("taskmgr.state.running"),
        .stopped => i18n.t("taskmgr.state.stopped"),
        .zombie => i18n.t("taskmgr.state.zombie"),
        .idle => i18n.t("taskmgr.state.idle"),
        .dead => i18n.t("taskmgr.state.dead"),
        .disk_sleep => i18n.t("taskmgr.state.disk_sleep"),
        .sleeping, .other => i18n.t("taskmgr.state.sleeping"),
    };
}

pub fn draw(a: *App, ui: *Ui, t: *const Table, row: usize, r: Rect) void {
    if (a.page.isProc()) {
        switch (a.rows[row]) {
            .group => |g| drawGroup(a, ui, t, g, r),
            .proc => |pr| drawProc(a, ui, t, pr, r),
        }
        return;
    }
    const i = a.idx[row];
    switch (a.page) {
        .app_history => drawHistory(a, ui, t, i, r),
        .startup => drawStartup(a, ui, t, i, r),
        .users => drawUser(a, ui, t, i, r),
        .services => drawService(a, ui, t, i, r),
        .connections => drawConn(a, ui, t, i, r),
        else => {},
    }
}

// ---- parts -------------------------------------------------------------------

fn cellRect(r: Rect, col: vlist.Placed) Rect {
    return .{ .x = r.x + col.x, .y = r.y, .w = col.w, .h = r.h };
}

fn text(ui: *Ui, r: Rect, col: vlist.Placed, value: []const u8, color: zui.Color) void {
    const cr = ui_mod.insetXY(cellRect(r, col), table.pad, 0);
    ui.fitted(cr, value, theme.body, color, .regular, if (col.end) .end else .start);
}

fn chevron(ui: *Ui, x: f32, r: Rect, open: bool) void {
    const box: Rect = .{ .x = x, .y = r.y + (r.h - 12) / 2, .w = 12, .h = 12 };
    ui.icon(box, if (open) .chevron_down else .chevron_right, theme.text_secondary);
}

/// The name cell from `x`: the icon of the application or a quiet glyph, the
/// name, and the number of processes of a closed or open tree.
fn name(
    a: *App,
    ui: *Ui,
    r: Rect,
    col: vlist.Placed,
    x: f32,
    app: u16,
    glyph: ui_mod.Icon,
    value: []const u8,
    count: u32,
) void {
    const ib: Rect = .{ .x = r.x + x, .y = r.y + (r.h - icon_w) / 2, .w = icon_w, .h = icon_w };
    if (app != names.none and a.apps != null) {
        a.apps.?.drawIcon(ui, app, ib);
    } else ui.icon(ui_mod.inset(ib, 2), glyph, theme.text_tertiary);
    const tx = x + icon_w + 8;
    const room = @max(0, col.w - tx - table.pad);
    var b: [16]u8 = undefined;
    const num = if (count > 1) std.fmt.bufPrint(&b, "({d})", .{count}) catch "" else "";
    const nw = if (num.len > 0) ui.textWidth(num, theme.body, .regular) + 6 else 0;
    const tw = @min(ui.textWidth(value, theme.body, .regular) + 1, @max(0, room - nw));
    const tr: Rect = .{ .x = r.x + tx, .y = r.y, .w = tw, .h = r.h };
    ui.fitted(tr, value, theme.body, theme.text_primary, .regular, .start);
    if (num.len == 0) return;
    const nr: Rect = .{ .x = tr.x + tw + 6, .y = r.y, .w = nw, .h = r.h };
    ui.label(nr, num, theme.body, theme.text_tertiary, .regular, .start);
}

/// The strength of a usage tint (0..1). Small values must differ also, so the
/// scale is a square root.
pub fn heat(pct: f32) f32 {
    if (!(pct >= 0.1)) return 0;
    return @sqrt(std.math.clamp(pct, 0, 100) / 100);
}

fn usage(ui: *Ui, r: Rect, col: vlist.Placed, pct: f32, value: []const u8) void {
    const h = heat(pct);
    if (h > 0) {
        const hue = if (pct >= 90) fmt.danger() else if (pct >= 70) theme.warning else theme.accent;
        const top: f32 = if (theme.is_light) 0.34 else 0.40;
        const box = ui_mod.insetXY(cellRect(r, col), 1, 1);
        ui.box(0, box, @min(4, theme.controlRadius(r.h)), theme.alpha(hue, 0.06 + top * h));
    }
    text(ui, r, col, value, if (h > 0) theme.text_primary else theme.text_tertiary);
}

fn memPct(a: *const App, kib: u64) f32 {
    const total = a.sample.mem.total_kib;
    if (total == 0) return 0;
    return @as(f32, @floatFromInt(kib)) / @as(f32, @floatFromInt(total)) * 100;
}

/// A disk rate has no maximum: 200 MB/s has the full tint.
fn diskPct(bps: u64) f32 {
    return @min(69, @as(f32, @floatFromInt(bps)) / (200.0 * 1024 * 1024) * 100);
}

fn useCell(a: *App, ui: *Ui, r: Rect, col: vlist.Placed, u: *const app_mod.Usage) void {
    var b: [32]u8 = undefined;
    switch (col.id) {
        .cpu => usage(ui, r, col, u.cpu, fmt.pct(&b, u.cpu)),
        .memory => usage(ui, r, col, memPct(a, u.mem_kib), fmt.mem(&b, u.mem_kib)),
        .disk => usage(ui, r, col, diskPct(u.disk_bps), fmt.rate(&b, u.disk_bps)),
        .gpu => usage(ui, r, col, u.gpu, fmt.pct(&b, u.gpu)),
        .vram => {
            const ink = if (u.vram_kib == 0) theme.text_tertiary else theme.text_secondary;
            text(ui, r, col, if (u.vram_kib == 0) "0" else fmt.mem(&b, u.vram_kib), ink);
        },
        else => {},
    }
}

// ---- processes and details ---------------------------------------------------

fn drawGroup(a: *App, ui: *Ui, t: *const Table, g: app_mod.Group, r: Rect) void {
    const gi = @backingInt(g);
    const label = switch (g) {
        .apps => i18n.t("taskmgr.group.apps"),
        .background => i18n.t("taskmgr.group.background"),
        .system => i18n.t("taskmgr.group.system"),
    };
    chevron(ui, r.x + indentOf(0), r, a.group_open[gi]);
    const u = &a.group_sum[gi];
    const x = r.x + indentOf(0) + chevron_w;
    // The text stays in the name column. The count shows only when it fits.
    const end = r.x + t.cols[0].w - table.pad;
    const tw = @min(ui.textWidth(label, theme.body, .medium) + 1, @max(0, end - x));
    ui.fitted(
        .{ .x = x, .y = r.y, .w = tw, .h = r.h },
        label,
        theme.body,
        theme.text_primary,
        .medium,
        .start,
    );
    var b: [32]u8 = undefined;
    const num = std.fmt.bufPrint(&b, "({d})", .{u.count}) catch "";
    const nr: Rect = .{ .x = x + tw + 6, .y = r.y, .w = 70, .h = r.h };
    if (nr.x + ui.textWidth(num, theme.body, .regular) <= end)
        ui.label(nr, num, theme.body, theme.text_tertiary, .regular, .start);
    // The sums of the section. They have no tint: the rows below have it.
    for (t.cols[1..t.cols_n]) |col| {
        const value = switch (col.id) {
            .cpu => fmt.pct(&b, u.cpu),
            .memory => fmt.mem(&b, u.mem_kib),
            .disk => fmt.rate(&b, u.disk_bps),
            .gpu => fmt.pct(&b, u.gpu),
            else => continue,
        };
        text(ui, r, col, value, theme.text_secondary);
    }
    ui.separator(.{ .x = r.x, .y = r.y + r.h - 1, .w = r.w, .h = 1 });
}

fn drawProc(a: *App, ui: *Ui, t: *const Table, pr: app_mod.ProcRow, r: Rect) void {
    const p = &a.sample.procs[pr.idx];
    const details = a.page == .details;
    var b: [32]u8 = undefined;
    for (t.cols[0..t.cols_n]) |col| switch (col.id) {
        .name => {
            const tree = !details and a.filter_len == 0;
            const x = if (tree) indentOf(pr.depth) + chevron_w else table.pad;
            if (pr.has_children) chevron(ui, r.x + indentOf(pr.depth), r, pr.expanded);
            const glyph: ui_mod.Icon = if (p.kernel)
                .cpu
            else if (p.uid != a.self_uid)
                .settings
            else
                .window;
            // A child row shows its program. The root row shows the application.
            const label = if (details or pr.depth > 0) p.nameSlice() else a.procName(pr.idx);
            const count = if (pr.has_children) a.sum[pr.idx].count else 0;
            name(a, ui, r, col, x, a.app_of[pr.idx], glyph, label, count);
        },
        .pid => text(ui, r, col, fmt.int(&b, p.pid), theme.text_secondary),
        .ppid => text(ui, r, col, fmt.int(&b, p.ppid), theme.text_secondary),
        .threads => text(ui, r, col, fmt.int(&b, p.threads), theme.text_secondary),
        .nice => text(ui, r, col, fmt.int(&b, p.nice), theme.text_secondary),
        .user => text(ui, r, col, userName(a, p.uid, &b), theme.text_secondary),
        .status => text(ui, r, col, stateText(p.state), switch (p.state) {
            .running => theme.text_primary,
            .zombie, .dead => theme.warning,
            else => theme.text_secondary,
        }),
        .memory => if (details) {
            text(ui, r, col, fmt.kib(&b, p.mem_kib), theme.text_secondary);
        } else useCell(a, ui, r, col, &a.sum[pr.idx]),
        else => useCell(a, ui, r, col, &a.sum[pr.idx]),
    };
}

pub fn userName(a: *const App, uid: u32, buf: []u8) []const u8 {
    const n = a.users.name(uid);
    return if (n.len > 0) n else fmt.int(buf, uid);
}

// ---- the other pages ---------------------------------------------------------

fn appOf(a: *const App, program: []const u8) u16 {
    const x = a.apps orelse return names.none;
    return x.find(program);
}

fn drawHistory(a: *App, ui: *Ui, t: *const Table, i: usize, r: Rect) void {
    const e = &a.history.entries[i];
    var b: [32]u8 = undefined;
    for (t.cols[0..t.cols_n]) |col| switch (col.id) {
        .name => {
            const app = appOf(a, e.nameSlice());
            const label = if (app != names.none) a.apps.?.nameOf(app) else e.nameSlice();
            name(a, ui, r, col, table.pad, app, .window, label, 0);
        },
        .cpu_time => text(ui, r, col, fmt.span(&b, e.cpuSeconds()), strong(e.cpuSeconds())),
        .io_read => text(
            ui,
            r,
            col,
            fmt.mem(&b, e.io_read_bytes / 1024),
            strong(e.io_read_bytes / 1024),
        ),
        .io_write => text(
            ui,
            r,
            col,
            fmt.mem(&b, e.io_write_bytes / 1024),
            strong(e.io_write_bytes / 1024),
        ),
        else => {},
    };
}

fn strong(v: u64) zui.Color {
    return if (v > 0) theme.text_primary else theme.text_tertiary;
}

fn drawStartup(a: *App, ui: *Ui, t: *const Table, i: usize, r: Rect) void {
    const s = &a.startups[i];
    for (t.cols[0..t.cols_n]) |col| switch (col.id) {
        .name => name(a, ui, r, col, table.pad, appOf(a, s.execSlice()), .window, s.nameSlice(), 0),
        .publisher => {
            const who = s.publisherSlice();
            text(ui, r, col, if (who.len > 0) who else s.execSlice(), theme.text_secondary);
        },
        .kind => text(ui, r, col, if (s.user_entry)
            i18n.t("taskmgr.startup.user_item")
        else
            i18n.t("taskmgr.startup.system_item"), theme.text_secondary),
        .status => {
            const cr = cellRect(r, col);
            const sw: Rect = .{ .x = cr.x + table.pad, .y = r.y, .w = 40, .h = r.h };
            const lr: Rect = .{ .x = sw.x + 50, .y = r.y, .w = @max(0, col.w - 70), .h = r.h };
            const label = if (s.enabled)
                i18n.t("taskmgr.startup.enabled")
            else
                i18n.t("taskmgr.startup.disabled");
            const ink = if (s.enabled) theme.text_primary else theme.text_secondary;
            ui.fitted(lr, label, theme.body, ink, .regular, .start);
            ui.toggle(id_toggle + @as(u32, @intCast(i)), sw, s.enabled);
        },
        else => {},
    };
}

fn drawUser(a: *App, ui: *Ui, t: *const Table, i: usize, r: Rect) void {
    const u = &a.user_rows[i];
    var b: [32]u8 = undefined;
    for (t.cols[0..t.cols_n]) |col| switch (col.id) {
        .name => {
            const glyph: ui_mod.Icon = if (u.uid < 1000) .settings else .user;
            name(a, ui, r, col, table.pad, names.none, glyph, userName(a, u.uid, &b), 0);
        },
        .processes => text(ui, r, col, fmt.int(&b, u.use.count), theme.text_secondary),
        else => useCell(a, ui, r, col, &u.use),
    };
}

/// A colored dot and a state text.
fn stateCell(
    ui: *Ui,
    r: Rect,
    col: vlist.Placed,
    label: []const u8,
    dot: zui.Color,
    ink: zui.Color,
) void {
    const cr = cellRect(r, col);
    const x = cr.x + table.pad;
    ui.box(0, .{ .x = x, .y = r.y + r.h / 2 - 3, .w = 6, .h = 6 }, 3, dot);
    const tr: Rect = .{ .x = x + 13, .y = r.y, .w = @max(0, col.w - 2 * table.pad - 13), .h = r.h };
    ui.fitted(tr, label, theme.body, ink, .regular, .start);
}

fn drawService(a: *App, ui: *Ui, t: *const Table, i: usize, r: Rect) void {
    const s = &a.services[i];
    for (t.cols[0..t.cols_n]) |col| switch (col.id) {
        .name => name(a, ui, r, col, table.pad, names.none, .settings, s.nameSlice(), 0),
        .kind => text(ui, r, col, if (s.user_scope)
            i18n.t("taskmgr.startup.user_item")
        else
            i18n.t("taskmgr.startup.system_item"), theme.text_secondary),
        .status => {
            const label = if (s.running)
                i18n.t("taskmgr.services.running")
            else
                i18n.t("taskmgr.services.stopped");
            const dot = if (s.running) theme.success else theme.track;
            const ink = if (s.running) theme.text_primary else theme.text_tertiary;
            stateCell(ui, r, col, label, dot, ink);
        },
        else => {},
    };
}

fn connState(st: monitor.TcpState) []const u8 {
    return switch (st) {
        .established => i18n.t("taskmgr.conn.established"),
        .listen => i18n.t("taskmgr.conn.listen"),
        .time_wait => i18n.t("taskmgr.conn.time_wait"),
        .close_wait => i18n.t("taskmgr.conn.close_wait"),
        .syn_sent => i18n.t("taskmgr.conn.syn_sent"),
        .syn_recv => i18n.t("taskmgr.conn.syn_recv"),
        .fin_wait => i18n.t("taskmgr.conn.fin_wait"),
        .last_ack => i18n.t("taskmgr.conn.last_ack"),
        .closing => i18n.t("taskmgr.conn.closing"),
        .unconnected => i18n.t("taskmgr.conn.unconnected"),
        else => i18n.t("taskmgr.misc.na"),
    };
}

fn drawConn(a: *App, ui: *Ui, t: *const Table, i: usize, r: Rect) void {
    const cn = &a.conns[i];
    const owned = cn.pid != 0;
    var b: [32]u8 = undefined;
    for (t.cols[0..t.cols_n]) |col| switch (col.id) {
        .name => {
            const app = if (owned) appOf(a, cn.nameSlice()) else names.none;
            const label = if (!owned)
                i18n.t("taskmgr.conn.other_user")
            else if (app != names.none) a.apps.?.nameOf(app) else cn.nameSlice();
            name(a, ui, r, col, table.pad, app, if (owned) .window else .lock, label, 0);
        },
        .pid => if (owned)
            text(ui, r, col, fmt.int(&b, cn.pid), theme.text_secondary)
        else
            text(ui, r, col, i18n.t("taskmgr.misc.na"), theme.text_tertiary),
        .proto => text(ui, r, col, switch (cn.proto) {
            .tcp4 => "TCP",
            .tcp6 => "TCPv6",
            .udp4 => "UDP",
            .udp6 => "UDPv6",
        }, theme.text_secondary),
        .local => text(ui, r, col, cn.localSlice(), theme.text_primary),
        .remote => text(ui, r, col, cn.remoteSlice(), theme.text_secondary),
        .status => stateCell(ui, r, col, connState(cn.state), switch (cn.state) {
            .established => theme.success,
            .listen => theme.accent,
            .time_wait, .close_wait, .closing, .last_ack, .fin_wait => theme.warning,
            else => theme.track,
        }, theme.text_secondary),
        else => {},
    };
}

test "the tint grows with the value and is off for idle rows" {
    try std.testing.expectEqual(@as(f32, 0), heat(0));
    try std.testing.expectEqual(@as(f32, 0), heat(0.05));
    try std.testing.expect(heat(1) < heat(6) and heat(6) < heat(50));
    try std.testing.expectEqual(@as(f32, 1), heat(250));
    try std.testing.expectEqual(@as(f32, 0), heat(std.math.nan(f32)));
}
