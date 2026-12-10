// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The performance page: a rail with one card for each resource, and the graph
//! and the values of the selected resource. A graph shows the last 60 samples.
//! The newest sample is at the right edge, also when the history is short.
const std = @import("std");
const shell = @import("shell");
const zui = @import("zui");
const theme = shell.theme;
const i18n = shell.i18n;
const stats = shell.stats;
const ui_mod = shell.ui;
const app_mod = @import("app.zig");
const fmt = @import("fmt.zig");
const scales = @import("scales.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const App = app_mod.App;
const Resource = app_mod.PerfResource;
const History = stats.History;

pub const id_res: u32 = 0x3000;
/// The area of the CPU graph (the right click menu).
pub const id_graph: u32 = 0x3010;
pub const samples = 60;
const core_samples = 30;
const rail_w: f32 = 208;

pub fn resName(res: Resource) []const u8 {
    return switch (res) {
        .cpu => i18n.t("taskmgr.perf.cpu"),
        .memory => i18n.t("taskmgr.perf.memory"),
        .disk => i18n.t("taskmgr.perf.disk"),
        .network => i18n.t("taskmgr.perf.network"),
        .gpu => i18n.t("taskmgr.perf.gpu"),
    };
}

/// The color of a resource. Each color is readable on its theme.
fn resColor(res: Resource) zui.Color {
    const light = theme.is_light;
    return theme.rgb(switch (res) {
        .cpu => if (light) 0x0F6CBD else 0x4CA6EE,
        .memory => if (light) 0x8B3FC7 else 0xB98AF2,
        .disk => if (light) 0x3E8A1E else 0x74C353,
        .network => if (light) 0xB5560B else 0xF0994A,
        .gpu => if (light) 0x0B7F86 else 0x3FC1C9,
    }, 1);
}

/// The second line of a graph: kernel time, write, send.
fn secondColor(res: Resource) zui.Color {
    const light = theme.is_light;
    return theme.rgb(switch (res) {
        .cpu => if (light) 0xC2410C else 0xF59E6B,
        .disk => if (light) 0x0B7F86 else 0x5FD0C5,
        else => if (light) 0x8B3FC7 else 0xC9A2F7,
    }, 1);
}

fn peak(hs: []const *const History) f64 {
    var buf: [samples]f32 = undefined;
    var top: f32 = 0;
    for (hs) |h| for (h.ordered(&buf)) |v| {
        top = @max(top, v);
    };
    return top;
}

/// The part of the plot that `n` samples of `cap` use, at the right edge.
pub fn spanOf(r: Rect, n: usize, cap: usize) Rect {
    const k = @as(f32, @floatFromInt(@min(n, cap) -| 1)) / @as(f32, @floatFromInt(cap - 1));
    return .{ .x = r.x + r.w * (1 - k), .y = r.y, .w = r.w * k, .h = r.h };
}

fn line(
    ui: *Ui,
    r: Rect,
    h: *const History,
    max: f64,
    color: zui.Color,
    comptime cap: usize,
    w: f32,
    fill: f32,
) void {
    var buf: [cap]f32 = undefined;
    const got = h.ordered(&buf);
    if (got.len < 2) return;
    const k: f32 = @floatCast(1 / @max(1, max));
    for (got) |*v| v.* *= k;
    chart(ui, spanOf(r, got.len, cap), got, color, w, fill);
}

/// A line chart of values (0..1, oldest first). A segment is one box from
/// the line to the bottom, with a gradient across the line: no color above,
/// the line, then the area color (the last stop also fills the rest). Equal
/// values side by side are one box. ui.sparkline turns its boxes, and zui then
/// keeps three groups for each segment: approximately 1 KB, against 0.2 KB.
fn chart(ui: *Ui, r: Rect, values: []const f32, color: zui.Color, w: f32, fill_alpha: f32) void {
    const step = r.w / @as(f32, @floatFromInt(values.len - 1));
    const look: Look = .{
        .color = color,
        .below = theme.alpha(color, fill_alpha),
        .w = w,
        .soft = 0.5 / @max(0.5, ui.scale),
        .bottom = r.y + r.h,
    };
    var run = [2][2]f32{ pointAt(ui, r, step, values[0], 0), undefined };
    var open = false;
    for (values[1..], 1..) |value, i| {
        const to = pointAt(ui, r, step, value, i);
        // Two samples on one pixel: the next segment starts at the older one.
        if (to[0] <= run[if (open) 1 else 0][0]) continue;
        if (open and run[0][1] == run[1][1] and to[1] == run[1][1]) {
            run[1] = to;
            continue;
        }
        if (open) {
            segment(ui, run, look);
            run[0] = run[1];
        }
        run[1] = to;
        open = true;
    }
    if (open) segment(ui, run, look);
}

const Look = struct { color: zui.Color, below: zui.Color, w: f32, soft: f32, bottom: f32 };

fn segment(ui: *Ui, run: [2][2]f32, look: Look) void {
    const s = Segment.of(run[0], run[1], look.w, look.bottom);
    const w = look.w;
    const stops = [4]zui.Stop{
        .{ .color = theme.alpha(look.color, 0), .position = s.position(-w / 2 - look.soft) },
        .{ .color = look.color, .position = s.position(-w / 2 + look.soft) },
        .{ .color = look.color, .position = s.position(w / 2 - look.soft) },
        .{ .color = look.below, .position = s.position(w / 2 + look.soft) },
    };
    ui.scene.item(0, .{ .box = .{ .rect = s.box, .fill = .{ .gradient = .{
        .linear = .{ .angle_degrees = s.angle, .stops = &stops },
    } } } });
}

/// The point of a value. Its x is on a device pixel, so two boxes that touch
/// show no seam.
fn pointAt(ui: *const Ui, r: Rect, step: f32, value: f32, i: usize) [2]f32 {
    const x = r.x + step * @as(f32, @floatFromInt(i));
    return .{ ui.snap(x), r.y + r.h * (1 - std.math.clamp(value, 0, 1)) };
}

/// The box around a line segment, and the direction across the line.
const Segment = struct {
    box: Rect,
    /// The direction of the gradient, down across the line (zui: 0 is up).
    angle: f32,
    /// The distance from the line to the center of the box.
    offset: f32,
    reach: f32,

    fn of(from: [2]f32, to: [2]f32, w: f32, bottom: f32) Segment {
        const dx = to[0] - from[0];
        const dy = to[1] - from[1];
        const len = @sqrt(dx * dx + dy * dy);
        const across = [2]f32{ -dy / len, dx / len };
        // A whole pixel above the line. The box goes to the bottom, or below
        // it for a line on the bottom.
        const top = @floor(@min(from[1], to[1]) - w / 2 - 0.5);
        const low = @max(bottom, @ceil(@max(from[1], to[1]) + w / 2 + 0.5));
        const box: Rect = .{ .x = from[0], .y = top, .w = dx, .h = low - top };
        const cx = box.x + box.w / 2 - from[0];
        const cy = box.y + box.h / 2 - from[1];
        return .{
            .box = box,
            .angle = std.math.radiansToDegrees(std.math.atan2(across[0], -across[1])),
            .offset = cx * across[0] + cy * across[1],
            .reach = @abs(box.w * across[0]) + @abs(box.h * across[1]),
        };
    }

    /// The gradient position of the points `d` below the line.
    fn position(s: Segment, d: f32) f32 {
        return (d - s.offset) / s.reach + 0.5;
    }
};

fn sizePair(buf: []u8, used_kib: u64, total_kib: u64) []const u8 {
    const u = @as(f64, @floatFromInt(used_kib)) / (1024.0 * 1024.0);
    const t = @as(f64, @floatFromInt(total_kib)) / (1024.0 * 1024.0);
    return std.fmt.bufPrint(buf, "{d:.1} / {d:.1} GB", .{ u, t }) catch "";
}

fn usedKib(a: *const App) u64 {
    return a.sample.mem.total_kib -| a.sample.mem.available_kib;
}

pub fn draw(a: *App, ui: *Ui, area: Rect) void {
    var y = area.y + 10;
    for (0..5) |i| {
        const res: Resource = @fromBackingInt(@intCast(i));
        if (res == .gpu and a.ready and !a.sample.gpu.present()) continue;
        card(a, ui, .{ .x = area.x + 10, .y = y, .w = rail_w - 20, .h = 60 }, res);
        y += 64;
    }
    ui.box(0, .{ .x = area.x + rail_w, .y = area.y, .w = 1, .h = area.h }, 0, theme.separator);
    const main: Rect = .{
        .x = area.x + rail_w + 22,
        .y = area.y + 12,
        .w = area.w - rail_w - 44,
        .h = area.h - 24,
    };
    if (main.w < 80 or main.h < 160) return;
    drawMain(a, ui, main);
}

fn card(a: *App, ui: *Ui, r: Rect, res: Resource) void {
    const sel = a.perf == res;
    const rad = @min(theme.r_s, 10);
    if (sel) ui.box(0, r, rad, theme.alpha(theme.accent, if (theme.is_light) 0.14 else 0.20));
    _ = ui.button(id_res + @as(u32, @backingInt(res)), r, rad);
    const color = resColor(res);
    const g: Rect = .{ .x = r.x + 10, .y = r.y + 12, .w = 56, .h = 36 };
    ui.boxEdge(0, g, 3, theme.alpha(color, 0.06), theme.alpha(color, 0.55));
    const plot = ui_mod.inset(g, 1);
    const s = &a.sample;
    var b: [64]u8 = undefined;
    const value = switch (res) {
        .cpu => blk: {
            line(ui, plot, &a.cpu_hist, 100, color, core_samples, 1.2, 0.18);
            const mhz = s.cpu_mhz orelse break :blk fmt.whole(&b, s.cpu_pct);
            const f = .{ s.cpu_pct, mhz / 1000 };
            break :blk std.fmt.bufPrint(&b, "{d:.0}%  {d:.2} GHz", f) catch "";
        },
        .memory => blk: {
            line(ui, plot, &a.mem_hist, 100, color, core_samples, 1.2, 0.18);
            break :blk sizePair(&b, usedKib(a), s.mem.total_kib);
        },
        .disk => blk: {
            const top = scales.niceRate(peak(&.{ &a.disk_r_hist, &a.disk_w_hist }));
            line(ui, plot, &a.disk_r_hist, top, color, core_samples, 1.2, 0.18);
            line(ui, plot, &a.disk_w_hist, top, color, core_samples, 1.2, 0.10);
            break :blk fmt.rate(&b, s.disk_read_bps +| s.disk_write_bps);
        },
        .network => blk: {
            const top = scales.niceRate(peak(&.{ &a.net_rx_hist, &a.net_tx_hist }));
            line(ui, plot, &a.net_rx_hist, top, color, core_samples, 1.2, 0.18);
            line(ui, plot, &a.net_tx_hist, top, color, core_samples, 1.2, 0.10);
            break :blk fmt.rate(&b, s.net_rx_bps +| s.net_tx_bps);
        },
        .gpu => blk: {
            line(ui, plot, &a.gpu_hist, 100, color, core_samples, 1.2, 0.18);
            const busy = s.gpu.busy orelse 0;
            const t = s.gpu.temp orelse break :blk fmt.whole(&b, busy);
            break :blk std.fmt.bufPrint(&b, "{d:.0}%  {d:.0} °C", .{ busy, t }) catch "";
        },
    };
    const tx = g.x + g.w + 12;
    const tw = r.x + r.w - 6 - tx;
    const ink = theme.text_primary;
    ui.fitted(
        .{ .x = tx, .y = r.y + 11, .w = tw, .h = 20 },
        resName(res),
        theme.body,
        ink,
        .medium,
        .start,
    );
    const vr: Rect = .{ .x = tx, .y = r.y + 30, .w = tw, .h = 18 };
    ui.fitted(vr, value, theme.footnote, theme.text_secondary, .regular, .start);
}

// ---- the selected resource -------------------------------------------------------

fn drawMain(a: *App, ui: *Ui, r: Rect) void {
    const s = &a.sample;
    const name = resName(a.perf);
    const nw = ui.textWidth(name, theme.title1, .bold) + 2;
    ui.label(
        .{ .x = r.x, .y = r.y, .w = nw, .h = 32 },
        name,
        theme.title1,
        theme.text_primary,
        .bold,
        .start,
    );
    var mb: [32]u8 = undefined;
    const model = switch (a.perf) {
        .cpu => s.cpuModelSlice(),
        .gpu => s.gpu.labelSlice(),
        .memory => fmt.mem(&mb, s.mem.total_kib),
        else => "",
    };
    const mr: Rect = .{ .x = r.x + nw + 20, .y = r.y, .w = r.w - nw - 20, .h = 32 };
    ui.fitted(mr, model, theme.title3, theme.text_secondary, .regular, .end);

    const gh = if (a.perf == .cpu)
        cpuGraphHeight(r.w, r.h)
    else
        std.math.clamp(r.h * 0.46, 120, 420);
    const gr: Rect = .{ .x = r.x, .y = r.y + graph_top, .w = r.w, .h = gh };
    if (a.perf == .cpu) {
        // The captions above and below the graph are part of the area.
        a.cpu_area = .{ .x = gr.x, .y = gr.y - 21, .w = gr.w, .h = gr.h + 43 };
        ui.hit(a.cpu_area, id_graph);
    }
    drawGraph(a, ui, gr);
    var y = gr.y + gr.h + graph_foot;
    if (a.perf == .memory) y = memoryBar(a, ui, .{ .x = r.x, .y = y, .w = r.w, .h = 20 });
    drawValues(a, ui, .{ .x = r.x, .y = y, .w = r.w, .h = r.y + r.h - y });
}

/// The title above a graph, and the captions below it.
const graph_top: f32 = 64;
const graph_foot: f32 = 34;
/// The largest number of values below the CPU graph.
const cpu_values = 8;

/// The CPU graph takes all the height that its values do not use.
fn cpuGraphHeight(w: f32, h: f32) f32 {
    const cols = valueCols(w);
    const lines: f32 = @floatFromInt((cpu_values + cols - 1) / cols);
    return @max(120, h - graph_top - graph_foot - lines * value_h);
}

fn caption(ui: *Ui, r: Rect, text: []const u8, alignment: ui_mod.Align) void {
    ui.fitted(r, text, theme.caption, theme.text_secondary, .regular, alignment);
}

fn drawGraph(a: *App, ui: *Ui, r: Rect) void {
    const pair: ?[2]*const History = switch (a.perf) {
        .disk => .{ &a.disk_r_hist, &a.disk_w_hist },
        .network => .{ &a.net_rx_hist, &a.net_tx_hist },
        else => null,
    };
    const max: f64 = if (pair) |p| scales.niceRate(peak(&p)) else 100;
    const logical = a.perf == .cpu and a.cpu_graph == .logical;
    const secs = samples * a.update_speed.periodNs() / std.time.ns_per_s;
    var b: [64]u8 = undefined;
    const top = if (pair != null) fmt.rate(&b, @intFromFloat(max)) else "100%";
    const head: Rect = .{ .x = r.x, .y = r.y - 21, .w = r.w, .h = 18 };
    const what = switch (a.perf) {
        .memory => i18n.t("taskmgr.perf.memory_use"),
        .disk, .network => i18n.t("taskmgr.perf.throughput"),
        .cpu => if (logical)
            i18n.print(&b, "taskmgr.perf.percent_over", .{secs})
        else
            i18n.t("taskmgr.perf.percent"),
        else => i18n.t("taskmgr.perf.utilization"),
    };
    caption(ui, head, what, .start);
    caption(ui, head, top, .end);

    if (logical) drawCores(a, ui, r) else drawPlot(a, ui, r, pair, max);

    const foot: Rect = .{ .x = r.x, .y = r.y + r.h + 4, .w = r.w, .h = 18 };
    // The caption above the processors has the time already.
    if (!logical) {
        caption(ui, foot, i18n.print(&b, "taskmgr.perf.seconds", .{secs}), .start);
        caption(ui, foot, "0", .end);
    }
    // The second text is empty when the graph has one line.
    const keys: [2][]const u8 = switch (a.perf) {
        .cpu => .{
            i18n.t("taskmgr.perf.total_util"),
            if (a.show_kernel) i18n.t("taskmgr.perf.kernel_time") else "",
        },
        .disk => .{ i18n.t("taskmgr.perf.read"), i18n.t("taskmgr.perf.write") },
        .network => .{ i18n.t("taskmgr.perf.receive"), i18n.t("taskmgr.perf.send") },
        else => return,
    };
    const w0 = ui.textWidth(keys[0], theme.caption, .regular);
    const w1 = ui.textWidth(keys[1], theme.caption, .regular);
    const second_w = if (keys[1].len > 0) w1 + 31 else 0;
    var x = foot.x + (foot.w - (w0 + 17 + second_w)) / 2;
    const inks = [2]zui.Color{ resColor(a.perf), secondColor(a.perf) };
    for (keys, inks, [2]f32{ w0, w1 }) |text, ink, w| {
        if (text.len == 0) continue;
        ui.box(0, .{ .x = x, .y = foot.y + 7.5, .w = 12, .h = 3 }, 1.5, ink);
        caption(ui, .{ .x = x + 17, .y = foot.y, .w = w + 2, .h = foot.h }, text, .start);
        x += w + 41;
    }
}

/// The large graph of the selected resource.
fn drawPlot(a: *App, ui: *Ui, r: Rect, pair: ?[2]*const History, max: f64) void {
    const color = resColor(a.perf);
    const second = secondColor(a.perf);
    ui.box(0, r, 4, theme.alpha(color, 0.04));
    const plot = ui_mod.inset(r, 1);
    const grid = theme.alpha(theme.text_primary, if (theme.is_light) 0.08 else 0.07);
    for (1..6) |i| {
        const x = ui.snap(plot.x + plot.w * @as(f32, @floatFromInt(i)) / 6);
        ui.box(0, .{ .x = x, .y = plot.y, .w = 1, .h = plot.h }, 0, grid);
    }
    for (1..4) |i| {
        const y = ui.snap(plot.y + plot.h * @as(f32, @floatFromInt(i)) / 4);
        ui.box(0, .{ .x = plot.x, .y = y, .w = plot.w, .h = 1 }, 0, grid);
    }
    ui.push(0, .{ .clip = .{ .rect = plot } });
    if (pair) |p| {
        line(ui, plot, p[0], max, color, samples, 1.6, 0.18);
        line(ui, plot, p[1], max, second, samples, 1.6, 0.08);
    } else switch (a.perf) {
        .cpu => {
            line(ui, plot, &a.cpu_hist, 100, color, samples, 1.6, 0.18);
            if (a.show_kernel) line(ui, plot, &a.cpu_sys_hist, 100, second, samples, 1.2, 0.10);
        },
        .memory => line(ui, plot, &a.mem_hist, 100, color, samples, 1.6, 0.18),
        else => line(ui, plot, &a.gpu_hist, 100, color, samples, 1.6, 0.18),
    }
    ui.pop();
    ui.boxEdge(0, r, 4, theme.clear, theme.alpha(color, 0.50));
}

/// One bar for the whole memory: in use, cached, free.
fn memoryBar(a: *App, ui: *Ui, r: Rect) f32 {
    const m = a.sample.mem;
    if (m.total_kib == 0) return r.y;
    const color = resColor(.memory);
    const total: f32 = @floatFromInt(m.total_kib);
    const used = r.w * @as(f32, @floatFromInt(usedKib(a))) / total;
    const cached_kib = @min(m.available_kib, m.cached_kib +| m.buffers_kib);
    const cached = r.w * @as(f32, @floatFromInt(cached_kib)) / total;
    ui.push(0, .{ .clip = .{ .rect = r, .radius = 4 } });
    ui.box(0, r, 0, theme.alpha(color, 0.08));
    ui.box(0, .{ .x = r.x, .y = r.y, .w = used, .h = r.h }, 0, theme.alpha(color, 0.75));
    ui.box(
        0,
        .{ .x = r.x + used + 1, .y = r.y, .w = cached, .h = r.h },
        0,
        theme.alpha(color, 0.32),
    );
    ui.pop();
    ui.boxEdge(0, r, 4, theme.clear, theme.alpha(color, 0.50));
    return r.y + r.h + 18;
}

/// The height of one line of values.
const value_h: f32 = 50;

/// The values below the graph, in columns of equal width.
const Values = struct {
    ui: *Ui,
    r: Rect,
    cols: usize,
    n: usize = 0,

    fn put(v: *Values, label: []const u8, value: []const u8) void {
        if (value.len == 0) return;
        const w = v.r.w / @as(f32, @floatFromInt(v.cols));
        const x = v.r.x + w * @as(f32, @floatFromInt(v.n % v.cols));
        const y = v.r.y + value_h * @as(f32, @floatFromInt(v.n / v.cols));
        v.n += 1;
        if (y + 42 > v.r.y + v.r.h) return;
        const lr: Rect = .{ .x = x, .y = y, .w = w - 12, .h = 16 };
        v.ui.fitted(lr, label, theme.footnote, theme.text_secondary, .regular, .start);
        const vr: Rect = .{ .x = x, .y = y + 17, .w = w - 12, .h = 24 };
        v.ui.fitted(vr, value, theme.title3, theme.text_primary, .medium, .start);
    }
};

fn valueCols(w: f32) usize {
    return if (w > 560) 4 else 3;
}

fn drawValues(a: *App, ui: *Ui, r: Rect) void {
    var v: Values = .{ .ui = ui, .r = r, .cols = valueCols(r.w) };
    const s = &a.sample;
    var b: [64]u8 = undefined;
    const bp = std.fmt.bufPrint;
    switch (a.perf) {
        .cpu => {
            v.put(i18n.t("taskmgr.perf.utilization"), fmt.whole(&b, s.cpu_pct));
            if (s.cpu_mhz) |m| v.put(
                i18n.t("taskmgr.perf.speed"),
                bp(&b, "{d:.2} GHz", .{m / 1000}) catch "",
            );
            if (s.cpu_temp) |t| v.put(
                i18n.t("taskmgr.perf.temp"),
                bp(&b, "{d:.0} °C", .{t}) catch "",
            );
            v.put(i18n.t("taskmgr.perf.load_avg"), s.loadAvgSlice());
            v.put(i18n.t("taskmgr.misc.processes"), fmt.int(&b, s.proc_total));
            v.put(i18n.t("taskmgr.misc.threads"), fmt.int(&b, s.thread_total));
            v.put(i18n.t("taskmgr.perf.cores"), fmt.int(&b, s.core_n));
            v.put(i18n.t("taskmgr.perf.up_time"), fmt.uptime(&b));
        },
        .memory => {
            v.put(i18n.t("taskmgr.perf.in_use"), fmt.mem(&b, usedKib(a)));
            v.put(i18n.t("taskmgr.perf.available"), fmt.mem(&b, s.mem.available_kib));
            v.put(
                i18n.t("taskmgr.perf.cached"),
                fmt.mem(&b, s.mem.cached_kib +| s.mem.buffers_kib),
            );
            if (s.mem.swap_total_kib > 0) {
                v.put(
                    i18n.t("taskmgr.perf.swap"),
                    sizePair(&b, s.mem.swapUsedKib(), s.mem.swap_total_kib),
                );
            }
        },
        .disk => {
            v.put(i18n.t("taskmgr.perf.read"), fmt.rate(&b, s.disk_read_bps));
            v.put(i18n.t("taskmgr.perf.write"), fmt.rate(&b, s.disk_write_bps));
            if (s.root) |m| {
                const f = .{ m.used_gib, m.total_gib };
                v.put(i18n.t("taskmgr.perf.root_full"), bp(&b, "{d:.0} / {d:.0} GB", f) catch "");
            }
        },
        .network => {
            v.put(i18n.t("taskmgr.perf.receive"), fmt.rate(&b, s.net_rx_bps));
            v.put(i18n.t("taskmgr.perf.send"), fmt.rate(&b, s.net_tx_bps));
        },
        .gpu => {
            v.put(i18n.t("taskmgr.perf.utilization"), fmt.whole(&b, s.gpu.busy orelse 0));
            if (s.gpu.vram_total > 0) {
                const pair = sizePair(&b, s.gpu.vram_used / 1024, s.gpu.vram_total / 1024);
                v.put(i18n.t("taskmgr.perf.vram"), pair);
            }
            if (s.gpu.temp) |t| v.put(
                i18n.t("taskmgr.perf.temp"),
                bp(&b, "{d:.0} °C", .{t}) catch "",
            );
            if (s.gpu.power_w) |w| v.put(
                i18n.t("taskmgr.perf.power"),
                bp(&b, "{d:.0} W", .{w}) catch "",
            );
        },
    }
}

/// The columns of the grid of `n` processors in an area of `w` x `h`. A cell
/// is wider than high. An empty cell at the end makes a grid less suitable.
fn gridCols(n: usize, w: f32, h: f32) usize {
    var best: usize = 1;
    var best_cost = std.math.inf(f32);
    for (1..n + 1) |cols| {
        const rows = (n + cols - 1) / cols;
        const cw = w / @as(f32, @floatFromInt(cols));
        const ch = h / @as(f32, @floatFromInt(rows));
        const empty: f32 = @floatFromInt(rows * cols - n);
        const cost = @abs(@log(cw / ch / 1.6)) + 2 * empty / @as(f32, @floatFromInt(n));
        if (cost >= best_cost) continue;
        best = cols;
        best_cost = cost;
    }
    return best;
}

/// A small graph for each logical processor, in the area of the large graph.
fn drawCores(a: *App, ui: *Ui, r: Rect) void {
    const n: usize = a.sample.core_n;
    if (n == 0) return;
    const cols = gridCols(n, r.w, r.h);
    const rows = (n + cols - 1) / cols;
    const gap: f32 = 6;
    const w = (r.w - gap * @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols));
    const h = (r.h - gap * @as(f32, @floatFromInt(rows - 1))) / @as(f32, @floatFromInt(rows));
    const color = resColor(.cpu);
    const second = secondColor(.cpu);
    for (0..n) |i| {
        const cr: Rect = .{
            .x = ui.snap(r.x + @as(f32, @floatFromInt(i % cols)) * (w + gap)),
            .y = ui.snap(r.y + @as(f32, @floatFromInt(i / cols)) * (h + gap)),
            .w = w,
            .h = h,
        };
        ui.boxEdge(0, cr, 3, theme.alpha(color, 0.04), theme.alpha(color, 0.30));
        const plot = ui_mod.inset(cr, 1);
        line(ui, plot, &a.core_hist[i], 100, color, samples, 1.1, 0.18);
        if (a.show_kernel) line(ui, plot, &a.core_sys_hist[i], 100, second, samples, 1.0, 0.10);
    }
}

test "the processor grid fills its area with wide cells" {
    try std.testing.expectEqual(@as(usize, 1), gridCols(1, 620, 400));
    try std.testing.expectEqual(@as(usize, 4), gridCols(8, 620, 170));
    try std.testing.expectEqual(@as(usize, 4), gridCols(16, 620, 400));
    // A wide window gets more columns.
    try std.testing.expect(gridCols(16, 2000, 400) > 4);
}

test "the CPU graph leaves the height of its values" {
    try std.testing.expectEqual(@as(f32, 600 - 64 - 34 - 100), cpuGraphHeight(620, 600));
    try std.testing.expectEqual(@as(f32, 420 - 64 - 34 - 150), cpuGraphHeight(380, 420));
    try std.testing.expectEqual(@as(f32, 120), cpuGraphHeight(380, 200));
}

test "the gradient of a segment follows its line" {
    for ([_][2]f32{ .{ 20, 50 }, .{ 20, 10 }, .{ 12, 90 } }) |to| {
        const from = [2]f32{ 10, 30 };
        const s = Segment.of(from, to, 1.6, 100);
        const a = std.math.degreesToRadians(s.angle);
        const dir = [2]f32{ @sin(a), -@cos(a) };
        // The formula of zui.frag, at both ends and 3 px across the line.
        for ([_][2]f32{ from, to }) |p| for ([_]f32{ 0, 3 }) |d| {
            const x = p[0] + d * dir[0] - (s.box.x + s.box.w / 2);
            const y = p[1] + d * dir[1] - (s.box.y + s.box.h / 2);
            const t = (x * dir[0] + y * dir[1]) / s.reach + 0.5;
            try std.testing.expectApproxEqAbs(s.position(d), t, 0.001);
        };
        try std.testing.expect(dir[1] > 0);
        try std.testing.expect(s.box.y < @min(from[1], to[1]) and s.box.y + s.box.h == 100);
    }
}

test "a short history stays at the right edge of the plot" {
    const r: Rect = .{ .x = 10, .y = 0, .w = 590, .h = 50 };
    const part = spanOf(r, 2, 60);
    try std.testing.expectApproxEqAbs(@as(f32, 600), part.x + part.w, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 10), part.w, 0.01);
    try std.testing.expectEqual(r.w, spanOf(r, 60, 60).w);
}
