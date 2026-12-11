// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The system monitor cell of the islands beside the Dock (the resources applet,
//! [bar] beside_dock). The small cell shows CPU, memory and GPU as live charts
//! of the sysmon history, with the value above each chart.
//! When the pointer stays on the cell for open_delay_ms, the cell grows on a
//! spring with a small overshoot, and the full view comes out of it: the full
//! view has its final layout from the start, and the cell cuts it (no scale, so
//! the text is never squeezed). The small view fades out in the first 25 % of
//! the motion. Then the columns of the full view come one after the other from
//! the left, and each chart is drawn from the left. After the pointer
//! leaves, the cell stays open for close_delay_ms (hysteresis), then closes.
const std = @import("std");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const stats = @import("../center/stats.zig");
const flip = @import("flip.zig");
const smoothstep = ui_mod.liquid.smoothstep;
const SysMon = @import("../services/sysmon.zig").SysMon;
const Kind = @import("../services/sysmon.zig").Metric;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Icon = ui_mod.Icon;

/// The pointer must stay this long on the cell before the cell opens.
pub const open_delay_ms: f32 = 120;
/// The cell stays open this long after the pointer left it.
pub const close_delay_ms: f32 = 400;
/// The samples in the chart of the small view (2 s each).
const small_samples = 24;
/// The samples in the chart of the full view.
const full_samples = 60;

/// The motion state of the cell. One per bar.
pub const Anim = struct {
    /// Stiffness 400 (omega 20), damping ratio 0.75: a small overshoot.
    open: flip.Spring = .{ .omega = 20, .zeta = 0.75 },
    /// The time of the pointer on the cell.
    dwell_ms: f32 = 0,
    /// The time left before the cell closes.
    hold_ms: f32 = 0,
    /// The values on screen. They move to the samples. Below 0: no value yet.
    cpu: f32 = -1,
    mem: f32 = -1,
    gpu: f32 = -1,
};

/// The sizes of the bar beside the Dock (bar_beside.Metrics).
/// abs: the values are amounts ([resources] absolute_values).
/// hw: the width of the top row of a full column with the longest note (headWidth).
pub const Sizes = struct { icon: f32, glyph: f32, t1: f32, t2: f32, abs: bool = false, hw: f32 };

/// Notes such as "VRAM 100%" and "99.9/128G" are not cut.
pub fn headWidth(ui: *Ui, t2: f32) f32 {
    const vram = ui.textWidth("VRAM 100%", t2, .medium);
    const note = @max(vram, ui.textWidth("99.9/128G", t2, .medium));
    return @ceil(30 + @round(t2 * 0.95) + ui.textWidth("GPU", t2, .medium) + note);
}

/// Move the cell for one build. hot: the pointer is on the cell. Returns true
/// while something moves, so the bar builds one more frame.
pub fn step(a: *Anim, m: *SysMon, hot: bool, dt_ms: f32, snap: bool) bool {
    var busy = false;
    if (hot) {
        a.dwell_ms += dt_ms;
        a.hold_ms = close_delay_ms;
        busy = a.dwell_ms < open_delay_ms;
    } else {
        a.dwell_ms = 0;
        a.hold_ms = @max(0, a.hold_ms - dt_ms);
        busy = a.hold_ms > 0;
    }
    const stay = !hot and a.hold_ms > 0 and a.open.target == 1;
    const open = (hot and a.dwell_ms >= open_delay_ms) or stay;
    a.open.target = if (open) 1 else 0;
    // The full view shows the temperatures and the network: sample them too.
    m.island_open = open;
    if (snap) {
        a.open.p = a.open.target;
        a.open.v = 0;
    } else if (!a.open.settled()) {
        a.open.advance(dt_ms / 1000);
        busy = true;
    }
    const gpu: f32 = m.gpu_pct orelse -1;
    // The GPU column comes or goes: the width changes. The panel measures the cell
    // before this step, so it must build one more frame. Else the new column is
    // outside the panel until the next build.
    if ((a.gpu >= 0) != (gpu >= 0)) busy = true;
    inline for (.{ .{ &a.cpu, m.cpu_pct }, .{ &a.mem, m.mem_pct }, .{ &a.gpu, gpu } }) |pair| {
        const v = pair[0];
        if (snap or v.* < 0 or pair[1] < 0) v.* = pair[1] else {
            v.* = ui_mod.approach(v.*, pair[1], dt_ms, 220);
            if (v.* != pair[1]) busy = true;
        }
    }
    return busy;
}

/// The opacity of the small view at the progress p. It is gone before the
/// columns of the full view come, so two texts are never over each other.
pub fn smallAlpha(p: f32) f32 {
    return 1 - smoothstep(0, 0.25, p);
}

/// The opacity of column i of the full view at the progress p. The columns
/// come one after the other, from the left.
pub fn colAlpha(p: f32, i: usize) f32 {
    const d: f32 = 0.07 * @as(f32, @floatFromInt(i));
    return smoothstep(0.35 + d, 0.75 + d, p);
}

fn columns(a: *const Anim) f32 {
    return if (a.gpu >= 0) 3 else 2;
}

fn smallCol(ui: *Ui, s: Sizes) f32 {
    const widest = if (s.abs) "88.8G" else "100%";
    return @max(s.glyph + 12, @ceil(ui.textWidth(widest, s.t2, .medium)) + 10);
}

fn fullCol(s: Sizes) f32 {
    return @max(@round(s.icon * 2.4), s.hw);
}

/// The width of the small view and of the full view.
pub fn widths(a: *const Anim, ui: *Ui, s: Sizes) [2]f32 {
    const n = columns(a);
    return .{ n * smallCol(ui, s) + 8, (n + 1) * fullCol(s) + 12 };
}

/// The width of the cell in this build. cap: the free room of the side.
pub fn width(a: *const Anim, ui: *Ui, s: Sizes, cap: f32) f32 {
    const w = widths(a, ui, s);
    const grown = w[0] + (w[1] - w[0]) * @max(0, a.open.p);
    return @round(@max(w[0], @min(cap, grown)));
}

/// Where and how to draw the cell (draw).
pub const Place = struct {
    /// The cell in the local coordinates of the cell.
    r: Rect,
    rad: f32,
    /// The pointer is on the cell (a soft plate under the small view).
    hot: bool,
    /// The largest width of the cell: the free room of the side.
    cap: f32,
};

/// The columns of the full view in the width w: their width, and true when
/// the GPU column has room. The network column always stays; the GPU column
/// leaves first when the room is small.
pub fn fullLayout(s: Sizes, w: f32, gpu: bool) struct { fw: f32, gpu: bool } {
    const min_col = @round(s.icon * 1.5);
    const avail = @max(0, w - 12);
    if (gpu) {
        const fw = @min(fullCol(s), avail / 4);
        if (fw >= min_col) return .{ .fw = fw, .gpu = true };
    }
    return .{ .fw = @min(fullCol(s), avail / 3), .gpu = false };
}

/// Draw the cell.
pub fn draw(a: *const Anim, ui: *Ui, m: *const SysMon, s: Sizes, at: Place) void {
    const r = at.r;
    const rad = at.rad;
    const p = a.open.p;
    const sa = smallAlpha(p);
    ui.push(0, .{ .clip = .{ .rect = r, .radius = rad } });
    defer ui.pop();
    var buf: [full_samples]f32 = undefined;
    if (sa > 0.01) {
        ui.push(0, .{ .alpha = sa });
        if (at.hot) ui.box(0, r, rad, theme.hover);
        const cw = smallCol(ui, s);
        const few = buf[0..small_samples];
        var col: Rect = .{ .x = r.x + 4 - @round(8 * p), .y = r.y, .w = cw, .h = r.h };
        const cpu_t = valueOf(ui, m, .cpu, a.cpu);
        smallMetric(ui, s, .cpu, a.cpu, cpu_t, m.cpu_hist.ordered(few), col);
        col.x += cw;
        const mem_t = valueOf(ui, m, .memory, a.mem);
        smallMetric(ui, s, .memory, a.mem, mem_t, m.mem_hist.ordered(few), col);
        col.x += cw;
        if (a.gpu >= 0) {
            const gpu_t = valueOf(ui, m, .gpu, a.gpu);
            smallMetric(ui, s, .monitor, a.gpu, gpu_t, m.gpu_hist.ordered(few), col);
        }
        ui.pop();
    }
    if (p < 0.3) return;
    // The full view has the layout of its final width from the start.
    const lay = fullLayout(s, @min(widths(a, ui, s)[1], at.cap), a.gpu >= 0);
    const fw = lay.fw;
    var col: Rect = .{ .x = r.x + 6, .y = r.y, .w = fw, .h = r.h };
    const cpu_note = if (m.cpu_temp) |t| ui.fmt("{d:.0}\u{00B0}C", .{t}) else "";
    const cpu: Metric = .{
        .icon = .cpu,
        .name = "CPU",
        .v = a.cpu,
        .text = valueOf(ui, m, .cpu, a.cpu),
        .note = cpu_note,
    };
    fullMetric(ui, s, p, 0, cpu, m.cpu_hist.ordered(&buf), col);
    col.x += fw;
    // With amounts the note gives the total: "9.9G" and "/31G".
    const mem_note = if (m.absolute)
        ui.fmt("/{d:.0}G", .{m.mem_total_gib})
    else
        ui.fmt("{d:.1}/{d:.0}G", .{ m.mem_used_gib, m.mem_total_gib });
    const mem: Metric = .{
        .icon = .memory,
        .name = "RAM",
        .v = a.mem,
        .text = valueOf(ui, m, .memory, a.mem),
        .note = mem_note,
    };
    fullMetric(ui, s, p, 1, mem, m.mem_hist.ordered(&buf), col);
    col.x += fw;
    var n: usize = 2;
    if (lay.gpu) {
        const gpu_note = if (m.vram_pct) |v|
            (if (m.absolute) ui.fmt("GPU {d:.0}%", .{a.gpu}) else ui.fmt("VRAM {d:.0}%", .{v}))
        else if (m.gpu_temp) |t| ui.fmt("{d:.0}\u{00B0}C", .{t}) else "";
        const metric: Metric = .{
            .icon = .monitor,
            .name = "GPU",
            .v = a.gpu,
            .text = valueOf(ui, m, .gpu, a.gpu),
            .note = gpu_note,
        };
        fullMetric(ui, s, p, n, metric, m.gpu_hist.ordered(&buf), col);
        col.x += fw;
        n += 1;
    }
    netColumn(ui, m, s, p, n, col);
}

/// The text of a value: the moving percent `v`, or the amount of `k`.
fn valueOf(ui: *Ui, m: *const SysMon, k: Kind, v: f32) []const u8 {
    return if (m.absolute) m.valueText(ui, k) else ui.fmt("{d:.0}%", .{v});
}

/// One column of the small view: the value `text` at the top, the chart below.
/// `v` (a percent) gives the color.
fn smallMetric(
    ui: *Ui,
    s: Sizes,
    icon: Icon,
    v: f32,
    text: []const u8,
    hist: []const f32,
    r: Rect,
) void {
    const col = theme.usageColor(v);
    const x = r.x;
    const w = r.w;
    const chart: Rect = .{
        .x = x + 3,
        .y = r.y + @round(r.h * 0.52),
        .w = w - 6,
        .h = @round(r.h * 0.36),
    };
    ui.sparkline(chart, hist, theme.alpha(col, 0.9), 1.5, 0.22);
    const g = @round(s.glyph * 0.62);
    const top = r.y + @round(r.h * 0.1);
    const ir: Rect = .{ .x = x + @round((w - g) / 2), .y = top, .w = g, .h = g };
    ui.icon(ir, icon, theme.text_secondary);
    const txt = if (v >= 85) col else theme.text_primary;
    const tr: Rect = .{ .x = x, .y = top + g, .w = w, .h = s.t2 + 4 };
    ui.label(tr, text, s.t2, txt, .medium, .center);
}

/// The text of one column of the full view.
const Metric = struct { icon: Icon, name: []const u8, v: f32, text: []const u8, note: []const u8 };

/// The motion of column i: it fades in and slides from the left. Returns the
/// rectangle of the column in this frame, after the push of its alpha.
fn enterCol(ui: *Ui, p: f32, i: usize, r: Rect) Rect {
    const ca = colAlpha(p, i);
    ui.push(0, .{ .alpha = ca });
    var out = r;
    out.x -= @round(10 * (1 - ca));
    // A thin line between two columns.
    if (i > 0) {
        const line: Rect = .{ .x = r.x, .y = r.y + @round(r.h / 4), .w = 1, .h = @round(r.h / 2) };
        ui.box(0, line, 0, theme.separator);
    }
    return out;
}

/// One column of the full view: the name and a note at the top, the value
/// below, and the history as a chart that is drawn from the left.
fn fullMetric(ui: *Ui, s: Sizes, p: f32, i: usize, mt: Metric, hist: []const f32, r0: Rect) void {
    const r = enterCol(ui, p, i, r0);
    defer ui.pop();
    const col = theme.usageColor(mt.v);
    const d: f32 = 0.07 * @as(f32, @floatFromInt(i));
    const reveal = smoothstep(0.4 + d, 0.98, p);
    const pad: f32 = 10;
    const y1 = r.y + @round(r.h * 0.1);
    const row1: Rect = .{ .x = r.x + pad, .y = y1, .w = r.w - 2 * pad, .h = s.t2 + 2 };
    const big = @round(s.t1 * 1.3);
    const row2: Rect = .{ .x = row1.x, .y = row1.y + row1.h + 1, .w = row1.w, .h = big + 4 };
    const value = mt.text;
    const chart = chartRect(r, row2, @ceil(ui.textWidth(value, big, .bold)));
    const shown: Rect = .{ .x = chart.x, .y = r.y, .w = chart.w * reveal, .h = r.h };
    ui.push(0, .{ .clip = .{ .rect = shown } });
    ui.sparkline(chart, hist, theme.alpha(col, 0.5), 1.5, 0.1);
    ui.pop();
    const g = @round(s.t2 * 0.95);
    const ir: Rect = .{ .x = row1.x, .y = row1.y + @round((row1.h - g) / 2), .w = g, .h = g };
    ui.icon(ir, mt.icon, theme.text_tertiary);
    const name_w = @ceil(ui.textWidth(mt.name, s.t2, .medium));
    const nr: Rect = .{ .x = row1.x + g + 4, .y = row1.y, .w = name_w, .h = row1.h };
    ui.label(nr, mt.name, s.t2, theme.text_tertiary, .medium, .start);
    const note_x = row1.x + g + 10 + name_w;
    const note: Rect = .{ .x = note_x, .y = row1.y, .w = row1.x + row1.w - note_x, .h = row1.h };
    ui.fitted(note, mt.note, s.t2, theme.text_secondary, .medium, .end);
    const txt = if (mt.v >= 85) col else theme.text_primary;
    ui.label(row2, value, big, txt, .bold, .start);
}

/// The lowest chart that goes under the value. A lower column puts the chart
/// at the right of the value (a small Dock icon size).
const min_chart_h: f32 = 12;

/// The chart of a column `r` of the full view. The chart goes under the value
/// row `row2`, so that no text is on it. When the column is too low for that,
/// the chart goes into row2 at the right of the value. value_w: the width of
/// the value text.
fn chartRect(r: Rect, row2: Rect, value_w: f32) Rect {
    const below = row2.y + row2.h;
    const bottom = r.y + r.h - @round(r.h * 0.08);
    if (bottom - below >= min_chart_h) {
        return .{ .x = r.x + 4, .y = below, .w = r.w - 8, .h = bottom - below };
    }
    const x = row2.x + value_w + 6;
    return .{ .x = x, .y = row2.y + 2, .w = @max(0, r.x + r.w - 4 - x), .h = row2.h - 4 };
}

/// The network column of the full view: download above, upload below.
fn netColumn(ui: *Ui, m: *const SysMon, s: Sizes, p: f32, i: usize, r0: Rect) void {
    const r = enterCol(ui, p, i, r0);
    defer ui.pop();
    const g = @round(s.t2 * 0.95);
    const rows = [_]struct { icon: Icon, bps: u64 }{
        .{ .icon = .chevron_down, .bps = m.net_rx_bps },
        .{ .icon = .chevron_up, .bps = m.net_tx_bps },
    };
    const row_h = s.t1 + 4;
    var y = r.y + @round((r.h - 2 * row_h) / 2);
    for (rows) |row| {
        const ir: Rect = .{ .x = r.x + 10, .y = y + @round((row_h - g) / 2), .w = g, .h = g };
        ui.icon(ir, row.icon, theme.text_tertiary);
        var rb: [24]u8 = undefined;
        const t = stats.formatRate(&rb, row.bps);
        const tr: Rect = .{ .x = r.x + 14 + g, .y = y, .w = r.w - 20 - g, .h = row_h };
        ui.fitted(tr, t, s.t2, theme.text_primary, .medium, .start);
        y += row_h;
    }
}

test "the chart of a full column never covers the value" {
    const r: Rect = .{ .x = 0, .y = 0, .w = 120, .h = 76 };
    const row2: Rect = .{ .x = 10, .y = 23, .w = 100, .h = 25 };
    const tall = chartRect(r, row2, 30);
    try std.testing.expect(tall.y >= row2.y + row2.h);
    try std.testing.expect(tall.y + tall.h <= r.y + r.h);
    // A low column (Dock icon size 32): the chart is at the right of the value.
    const low_r: Rect = .{ .x = 0, .y = 0, .w = 120, .h = 44 };
    const low_row2: Rect = .{ .x = 10, .y = 18, .w = 100, .h = 21 };
    const low = chartRect(low_r, low_row2, 30);
    try std.testing.expect(low.x >= low_row2.x + 30);
    try std.testing.expect(low.y >= low_row2.y and low.y + low.h <= low_row2.y + low_row2.h);
    try std.testing.expect(low.x + low.w <= low_r.x + low_r.w);
}

test "the spring overshoots a little and settles" {
    var sp: flip.Spring = (Anim{}).open;
    sp.target = 1;
    var peak: f32 = 0;
    var t: usize = 0;
    while (!sp.settled()) : (t += 1) {
        sp.advance(1.0 / 120.0);
        peak = @max(peak, sp.p);
    }
    try std.testing.expect(peak > 1.0 and peak < 1.06);
    try std.testing.expectEqual(@as(f32, 1), sp.p);
    // About 0.5 s at 120 Hz.
    try std.testing.expect(t > 20 and t < 90);
}

test "the small view is gone before the columns come, one after the other" {
    try std.testing.expectEqual(@as(f32, 1), smallAlpha(0));
    try std.testing.expectEqual(@as(f32, 0), smallAlpha(0.3));
    try std.testing.expectEqual(@as(f32, 0), colAlpha(0.3, 0));
    try std.testing.expect(colAlpha(0.6, 0) > colAlpha(0.6, 3));
    for (0..4) |i| try std.testing.expectEqual(@as(f32, 1), colAlpha(1, i));
}

test "a small room keeps the network column and leaves out the GPU column" {
    const s: Sizes = .{ .icon = 52, .glyph = 22, .t1 = 16, .t2 = 12, .hw = 0 };
    const wide = fullLayout(s, 1000, true);
    try std.testing.expect(wide.gpu);
    try std.testing.expectEqual(fullCol(s), wide.fw);
    const small = fullLayout(s, 300, true);
    try std.testing.expect(!small.gpu);
    try std.testing.expectEqual(@as(f32, (300 - 12) / 3), small.fw);
}

test "a GPU column that comes asks for one more frame" {
    var m: SysMon = .{};
    var a: Anim = .{};
    _ = step(&a, &m, false, 16, false);
    m.gpu_pct = 12;
    try std.testing.expect(step(&a, &m, false, 16, false));
    try std.testing.expect(!step(&a, &m, false, 16, false));
}

test "the cell opens after the delay and closes after the hold" {
    var m: SysMon = .{};
    var a: Anim = .{};
    _ = step(&a, &m, true, 100, true);
    try std.testing.expectEqual(@as(f32, 0), a.open.p);
    _ = step(&a, &m, true, 30, true);
    try std.testing.expectEqual(@as(f32, 1), a.open.p);
    _ = step(&a, &m, false, 300, true);
    try std.testing.expectEqual(@as(f32, 1), a.open.p);
    _ = step(&a, &m, false, 200, true);
    try std.testing.expectEqual(@as(f32, 0), a.open.p);
}
