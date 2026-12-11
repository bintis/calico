// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Objects of the Desktop Studio (surfaces/editmode.zig): the bar, the Dock, the
//! floating islands and the selection of several items.
//! - The overlay draws a frame on each object. A press selects the object and
//!   starts a drag. A drag on the empty desktop selects all items in its band.
//! - The inspector shows the values of the selection (position, size, applets).
//! - The pages "Dock", "Desktop" and "All" use the generic controls of
//!   edit_schema.zig.
//! - `command` gives the same actions to the control socket ("calicoctl edit").
//! Each action changes a copy of the Config. The Studio applies the copy
//! (EditMode.applyMut), so undo, redo, cancel and done cover all actions.
const std = @import("std");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const widgets_desk = @import("widgets_desk.zig");
const edit_snap = @import("edit_snap.zig");
const edit_bar = @import("edit_bar.zig");
const edit_app = @import("edit_appearance.zig");
const schema = @import("edit_schema.zig");
const edit_field = @import("edit_field.zig");
const ed_mod = @import("editmode.zig");
const bar_dock = @import("bar_dock.zig");
const bar_pill = @import("bar_pill.zig");
const island_float = @import("island_float.zig");
const wopt = @import("widgets/options.zig");
const plugins_mod = @import("../services/plugins.zig");
const edit_ctl = @import("edit_ctl.zig");

const EditMode = ed_mod.EditMode;
const Config = config.Config;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const DragKind = enum(u8) { none, island, island_dock, island_h, bar, bar_h, dock, band };

/// The place in the bar for the island of a drag: its zone, the island that
/// comes after it (or the count of the islands), and the line of the indicator.
pub const Drop = struct { zone: config.BarZone, before: u8, line: Rect };

pub const Main = enum(u8) { none, island, bar, dock };

pub const id_bar: u32 = 0x800;
pub const id_dock: u32 = 0x801;
pub const id_bar_grip: u32 = 0x802;
pub const id_isl: u32 = 0x810; // + island
pub const id_isl_grip: u32 = 0x830; // + island
const id_geo: u32 = 0x900; // x, y, w, h: minus and plus
const id_accent: u32 = 0x908;
const id_zone: u32 = 0x90A; // floating, left, center, right
const id_remove: u32 = 0x90E;
const id_w_reset: u32 = 0x90F;
const id_align: u32 = 0x910; // 6 edges, 2 distributions
const id_add_float: u32 = 0x920;
const id_add_isl: u32 = 0x921;
const id_grid_on: u32 = 0x922;
const id_grid_step: u32 = 0x924; // minus, plus
const id_sec: u32 = 0x940; // + section

const max_isl = config.max_islands;
const grid_steps = [_]u8{ 8, 12, 16, 24, 32, 48, 64 };
pub const add_cards_h: f32 = 72;

pub const State = struct {
    /// The selected object that is not a widget.
    main: Main = .none,
    island: u8 = 0,
    /// The selected widgets, islands and plugin widgets, one bit for each index.
    widgets: u16 = 0,
    islands: u32 = 0,
    plugins: u16 = 0,
    grid_on: bool = false,
    grid_step: u8 = 16,
    /// The section of the page "All".
    section: u8 = 0,
    /// The selection band of a drag on the empty desktop.
    band: ?Rect = null,
    drop: ?Drop = null,
    field: ?edit_field.Field = null,
    /// The rects of the items at the start of a drag.
    orig_w: [config.max_widgets]Rect = @splat(.{}),
    orig_i: [max_isl]Rect = @splat(.{}),
    orig_p: [plugins_mod.max_plugins]Rect = @splat(.{}),

    pub fn clear(st: *State) void {
        st.main = .none;
        st.widgets = 0;
        st.islands = 0;
        st.plugins = 0;
        st.band = null;
        st.drop = null;
    }
};

pub fn bit(i: usize) u32 {
    return @as(u32, 1) << @intCast(i);
}

pub fn wMask(em: *const EditMode) u32 {
    return em.obj.widgets | (if (em.selected) |i| bit(i) else 0);
}

pub fn iMask(em: *const EditMode) u32 {
    return em.obj.islands | (if (em.obj.main == .island) bit(em.obj.island) else 0);
}

pub fn count(em: *const EditMode) usize {
    return @as(usize, @popCount(wMask(em))) + @popCount(iMask(em)) + @popCount(em.obj.plugins);
}

fn singleWidget(em: *const EditMode) ?usize {
    const m = wMask(em);
    return if (count(em) == 1 and m != 0) @ctz(m) else null;
}

fn singleIsland(em: *const EditMode) ?u8 {
    const m = iMask(em);
    return if (count(em) == 1 and m != 0) @intCast(@ctz(m)) else null;
}

fn singlePlugin(em: *const EditMode) ?usize {
    const m = em.obj.plugins;
    return if (count(em) == 1 and m != 0) @ctz(m) else null;
}

pub fn pluginPicked(em: *const EditMode, idx: usize) bool {
    return em.obj.plugins & bit(idx) != 0;
}

fn plugRect(em: *const EditMode, idx: usize, size: [2]f32) Rect {
    const bar = em.shell.config.current.bar;
    return ed_mod.pluginRect(&em.shell.plugins.items[idx], size[0], size[1], bar);
}

pub fn outSize(em: *const EditMode) [2]f32 {
    const s = em.surface orelse return .{ 1, 1 };
    return .{ @floatFromInt(@max(1, s.width)), @floatFromInt(@max(1, s.height)) };
}

/// Removes the items of the selection that the Config does not have.
fn sanitize(em: *EditMode, cfg: *const Config) void {
    const st = &em.obj;
    const wn = cfg.widgetList().n;
    st.widgets &= @intCast(bit(wn) - 1);
    if (em.selected) |i| {
        if (i >= wn) em.selected = null;
    }
    st.islands &= bit(cfg.bar.island_count) - 1;
    var keep: u32 = 0;
    for (em.shell.plugins.slice(), 0..) |*p, i| {
        if (p.isWidget()) keep |= bit(i);
    }
    st.plugins &= @intCast(keep);
    const main_ok = st.island < cfg.bar.island_count;
    if (st.main == .island and !main_ok) st.main = .none;
}

/// The rectangle of island `idx` on the output. The width is that of its surface.
pub fn islandRect(em: *const EditMode, cfg: *const Config, idx: usize) Rect {
    const isl = &cfg.bar.islands_def[idx];
    var r: Rect = .{
        .x = @floatFromInt(isl.x),
        .y = @floatFromInt(isl.y),
        .w = island_float.empty_w,
        .h = bar_pill.floatHeight(isl),
    };
    if (em.output) |o| {
        if (em.shell.floats.rectOf(o, @intCast(idx))) |fr| r.w = fr.w;
    }
    return r;
}

pub fn widgetRect(cfg: *const Config, idx: usize, size: [2]f32) Rect {
    const wl = cfg.widgetList();
    return widgets_desk.resolveRectForBar(wl.items[idx], size[0], size[1], cfg.bar);
}

/// The strip of the bar surface on the output.
pub fn barStrip(em: *const EditMode, size: [2]f32) ?Rect {
    const o = em.output orelse return null;
    const b = o.bar orelse return null;
    const sw: f32 = @floatFromInt(b.surface.width);
    const sh: f32 = @floatFromInt(b.surface.height);
    if (sw <= 0 or sh <= 0) return null;
    return switch (bar_dock.edge(em.shell)) {
        .top, .left => .{ .w = sw, .h = sh },
        .bottom => .{ .y = size[1] - sh, .w = sw, .h = sh },
        .right => .{ .x = size[0] - sw, .w = sw, .h = sh },
    };
}

fn inBand(strip: Rect, at: [2]f32, m: f32) bool {
    return at[0] >= strip.x - m and at[0] <= strip.x + strip.w + m and
        at[1] >= strip.y - m and at[1] <= strip.y + strip.h + m;
}

/// The bounds of the applets of an island in the bar, on the bar surface.
/// Null: the bar shows no applet of the island.
fn slotBounds(em: *const EditMode, cfg: *const Config, idx: usize) ?Rect {
    const o = em.output orelse return null;
    const b = o.bar orelse return null;
    var lo: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
    var hi: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) };
    for (cfg.bar.slots[0..cfg.bar.slot_count], 0..) |sl, si| {
        const r = b.slot_rects[si];
        if (sl.island != idx or r.w <= 0 or r.h <= 0) continue;
        lo = .{ @min(lo[0], r.x), @min(lo[1], r.y) };
        hi = .{ @max(hi[0], r.x + r.w), @max(hi[1], r.y + r.h) };
    }
    if (hi[0] <= lo[0]) return null;
    return .{ .x = lo[0] - 4, .y = lo[1] - 1, .w = hi[0] - lo[0] + 8, .h = hi[1] - lo[1] + 2 };
}

const empty_w: f32 = 56;

/// The place of an island in the bar that shows no applet. The bar does not draw
/// it, so the Studio shows a placeholder: after the island before it in its zone,
/// or before the next one, or at the start of the zone.
fn emptyRect(em: *const EditMode, cfg: *const Config, idx: usize, strip: Rect) Rect {
    const zone = cfg.bar.islands_def[idx].zone;
    const h = @min(@max(16, strip.h - 8), 36);
    var r: Rect = .{ .y = (strip.h - h) / 2, .w = empty_w, .h = h };
    var gaps: f32 = 0;
    var found = false;
    var i = idx;
    while (i > 0 and !found) {
        i -= 1;
        if (cfg.bar.islands_def[i].zone != zone) continue;
        const near = slotBounds(em, cfg, i) orelse {
            gaps += 1;
            continue;
        };
        const x = near.x + near.w + 8 + gaps * (empty_w + 8);
        r = .{ .x = x, .y = near.y, .w = empty_w, .h = near.h };
        found = true;
    }
    i = idx + 1;
    while (i < cfg.bar.island_count and !found) : (i += 1) {
        if (cfg.bar.islands_def[i].zone != zone) continue;
        const near = slotBounds(em, cfg, i) orelse continue;
        r = .{ .x = near.x - (gaps + 1) * (empty_w + 8), .y = near.y, .w = empty_w, .h = near.h };
        found = true;
    }
    if (!found) r.x = gaps * (empty_w + 8) + switch (zone) {
        .left, .off => 16,
        .center => (strip.w - empty_w) / 2,
        .right => strip.w - (gaps * 2 + 1) * (empty_w + 8) - 8,
    };
    r.x = strip.x + std.math.clamp(r.x, 0, @max(0, strip.w - empty_w));
    r.y += strip.y;
    return r;
}

/// The rectangle of an island in the bar on the output: the bounds of its
/// applets, or the placeholder of an island with no applet in view.
pub fn dockedRect(em: *const EditMode, cfg: *const Config, idx: usize, strip: Rect) ?Rect {
    if (em.output == null or em.output.?.bar == null) return null;
    const r = slotBounds(em, cfg, idx) orelse return emptyRect(em, cfg, idx, strip);
    return .{ .x = strip.x + r.x, .y = strip.y + r.y, .w = r.w, .h = r.h };
}

/// The place in the bar for island `self` when the pointer holds it at `at`.
fn dropAt(em: *const EditMode, cfg: *const Config, strip: Rect, at: [2]f32, self: usize) Drop {
    var best: ?usize = null;
    var best_r: Rect = .{};
    var best_d: f32 = strip.w * 0.25;
    for (0..cfg.bar.island_count) |i| {
        if (i == self or cfg.bar.islands_def[i].floating()) continue;
        const r = dockedRect(em, cfg, i, strip) orelse continue;
        const dist = @abs(at[0] - (r.x + r.w / 2));
        if (dist >= best_d) continue;
        best = i;
        best_r = r;
        best_d = dist;
    }
    if (best) |bi| {
        const after = at[0] > best_r.x + best_r.w / 2;
        const x = if (after) best_r.x + best_r.w + 3 else best_r.x - 6;
        return .{
            .zone = cfg.bar.islands_def[bi].zone,
            .before = @intCast(if (after) bi + 1 else bi),
            .line = .{ .x = x, .y = best_r.y - 3, .w = 3, .h = best_r.h + 6 },
        };
    }
    // No island is near: the third of the bar gives the zone.
    const third = strip.w / 3;
    const zone: config.BarZone = if (at[0] < strip.x + third)
        .left
    else if (at[0] < strip.x + 2 * third)
        .center
    else
        .right;
    const line: Rect = .{ .x = at[0] - 1, .y = strip.y + 4, .w = 3, .h = @max(8, strip.h - 8) };
    return .{ .zone = zone, .before = cfg.bar.island_count, .line = line };
}

/// Puts island `idx` into the bar at the place of `drop`.
fn applyDrop(em: *EditMode, next: *Config, idx: u8, drop: Drop) void {
    if (idx >= next.bar.island_count) return;
    // An island in the bar needs a layout of the user. The islands of a preset
    // come after the floating islands: a place at the end stays at the end.
    const last = drop.before >= next.bar.island_count;
    next.bar.ensureCustom(next.barBeside());
    next.bar.islands_def[idx].zone = drop.zone;
    var to: u8 = if (last) next.bar.island_count else drop.before;
    if (to > idx) to -= 1;
    if (to != idx) next.bar.moveIsland(idx, to);
    em.obj.clear();
    em.obj.main = .island;
    em.obj.island = to;
    em.bar_target_isl = to;
}

pub fn captureOrig(em: *EditMode) void {
    const cfg = &em.shell.config.current;
    const size = outSize(em);
    for (0..cfg.widgetList().n) |i| em.obj.orig_w[i] = widgetRect(cfg, i, size);
    for (0..cfg.bar.island_count) |i| em.obj.orig_i[i] = islandRect(em, cfg, i);
    for (0..em.shell.plugins.n) |i| em.obj.orig_p[i] = plugRect(em, i, size);
}

/// A press on a widget selects it. A widget of a multiple selection keeps the
/// selection: the drag then moves all its items.
pub fn pickWidget(em: *EditMode, idx: usize, body: bool) void {
    const st = &em.obj;
    if (!body or st.widgets & bit(idx) == 0) {
        st.clear();
        st.widgets = @intCast(bit(idx));
    }
    st.main = .none;
    if (body) em.popover = .inspect;
    captureOrig(em);
}

/// A press on a plugin widget selects it, as a press on a widget does.
pub fn pickPlugin(em: *EditMode, idx: usize, body: bool) void {
    const st = &em.obj;
    if (!body or st.plugins & bit(idx) == 0) {
        st.clear();
        em.selected = null;
        st.plugins = @intCast(bit(idx));
    }
    if (body) em.popover = .inspect;
    captureOrig(em);
}

pub fn pickIsland(em: *EditMode, idx: u8) void {
    const st = &em.obj;
    if (st.islands & bit(idx) == 0) {
        st.clear();
        st.islands = bit(idx);
    }
    em.selected = null;
    st.main = .island;
    st.island = idx;
    em.bar_target_isl = idx;
    em.popover = .inspect;
    captureOrig(em);
}

pub fn pickMain(em: *EditMode, main: Main) void {
    em.obj.clear();
    em.selected = null;
    em.obj.main = main;
    em.popover = switch (main) {
        .bar => .bar,
        .dock => .dock,
        else => .none,
    };
    em.pop_vscroll.reset();
}

// --- overlay -------------------------------------------------------------------

fn frame(ui: *Ui, r: Rect, id: u32, sel: bool) void {
    const hov = ui.hover == id;
    const idle = if (hov) theme.rim_top else theme.alpha(theme.outline, 0.8);
    const edge = if (sel) theme.accent else idle;
    const fill = if (sel) theme.alpha(theme.accent, 0.10) else theme.clear;
    const out: Rect = .{ .x = r.x - 3, .y = r.y - 3, .w = r.w + 6, .h = r.h + 6 };
    ui.boxEdge(0, out, @min(out.h / 2, theme.r_l + 3), fill, edge);
    ui.hit(out, id);
}

fn grip(ui: *Ui, cx: f32, cy: f32, id: u32) void {
    const r: Rect = .{ .x = cx - 14, .y = cy - 4, .w = 28, .h = 8 };
    ui.boxEdge(0, r, 4, theme.rgb(0xFFFFFF, 0.96), theme.accent);
    ui.hit(.{ .x = r.x - 4, .y = r.y - 6, .w = r.w + 8, .h = r.h + 12 }, id);
}

/// The grid lines. A step below 16 shows each second line.
pub fn drawGrid(em: *const EditMode, ui: *Ui) void {
    if (!em.obj.grid_on) return;
    var step: f32 = @floatFromInt(em.obj.grid_step);
    if (step < 16) step *= 2;
    const col = theme.alpha(theme.text_primary, 0.07);
    var x = step;
    while (x < ui.width) : (x += step) ui.box(0, .{ .x = x, .w = 1, .h = ui.height }, 0, col);
    var y = step;
    while (y < ui.height) : (y += step) ui.box(0, .{ .y = y, .w = ui.width, .h = 1 }, 0, col);
}

/// The frames of the bar, the Dock and the floating islands, and the band.
pub fn drawOverlay(em: *EditMode, ui: *Ui) void {
    const cfg = &em.shell.config.current;
    const st = &em.obj;
    const size: [2]f32 = .{ ui.width, ui.height };
    sanitize(em, cfg);
    const o = em.output orelse return;
    if (barStrip(em, size)) |strip| {
        const sel = st.main == .bar;
        const b = o.bar.?;
        // The bar with its own strip: the room between the islands selects the bar.
        if (!bar_dock.active(em.shell)) ui.hit(strip, id_bar);
        if (cfg.barIslands() and b.island_n > 0) {
            for (b.islands[0..b.island_n]) |r| {
                if (r.h < 4) continue;
                frame(
                    ui,
                    .{ .x = strip.x + r.x, .y = strip.y + r.y, .w = r.w, .h = r.h },
                    id_bar,
                    sel,
                );
            }
        } else frame(ui, strip, id_bar, sel);
        // The height of the bar: a grip at its inner edge. Beside the Dock the
        // panels have the height of the Dock.
        const edge = bar_dock.edge(em.shell);
        if (sel and !bar_dock.active(em.shell) and (edge == .top or edge == .bottom)) {
            const gy = if (edge == .top) strip.y + strip.h + 2 else strip.y - 2;
            // The grip is at the side: the Studio bar is at the center.
            grip(ui, strip.x + @min(160, strip.w / 4), gy, id_bar_grip);
        }
    }
    if (o.dock) |d| {
        if (!d.hidden) frame(ui, d.screenRect(ui.width, ui.height), id_dock, st.main == .dock);
    }
    if (cfg.bar.island_count > 0) {
        const mask = iMask(em);
        const strip = barStrip(em, size);
        for (0..cfg.bar.island_count) |i| {
            if (!cfg.bar.islands_def[i].floating()) {
                // An island in the bar: a press selects it, a drag moves it.
                const dr = dockedRect(em, cfg, i, strip orelse continue) orelse continue;
                const picked = mask & bit(i) != 0;
                if (slotBounds(em, cfg, i) == null) {
                    // An island with no applet in view: a placeholder.
                    ui.boxEdge(0, dr, dr.h / 2, theme.alpha(theme.accent, 0.10), theme.outline);
                    ui.icon(ui_mod.centered(dr, 12, 12), .plus, theme.text_secondary);
                }
                const inner: Rect = .{ .x = dr.x + 3, .y = dr.y + 3, .w = dr.w - 6, .h = dr.h - 6 };
                frame(ui, inner, id_isl + @as(u32, @intCast(i)), picked);
                continue;
            }
            const r = islandRect(em, cfg, i);
            // The surface moves in the frame that shows this frame.
            const isl = cfg.bar.islands_def[i];
            em.shell.floats.moveTo(o, @intCast(i), isl.x, isl.y);
            const sel = mask & bit(i) != 0;
            frame(ui, r, id_isl + @as(u32, @intCast(i)), sel);
            if (!sel or @popCount(mask) != 1) continue;
            grip(ui, r.x + r.w / 2, r.y + r.h + 3, id_isl_grip + @as(u32, @intCast(i)));
            const txt = ui.fmt("{d:.0}, {d:.0} · {d:.0}", .{ r.x, r.y, r.h });
            const bw = ui.textWidth(txt, theme.caption, .medium) + 14;
            const br: Rect = .{ .x = r.x, .y = r.y - 30, .w = bw, .h = 22 };
            ui.boxEdge(0, br, theme.controlRadius(22), theme.glass_l3, theme.outline);
            ui.label(br, txt, theme.caption, theme.text_primary, .medium, .center);
        }
    }
    if (st.band) |r| ui.boxEdge(0, r, 2, theme.alpha(theme.accent, 0.12), theme.accent);
    if (st.drop) |dp| ui.box(0, dp.line, 1.5, theme.accent);
}

// --- pointer and keys ----------------------------------------------------------

/// Starts the action of a press on an object or on the empty desktop.
pub fn press(em: *EditMode, id: u32, at: [2]f32) bool {
    const cfg = &em.shell.config.current;
    // A press out of the text field ends the edit of its text.
    edit_field.blur(em, id);
    if (id == 0) {
        em.obj.clear();
        em.selected = null;
        em.popover = .none;
        em.drag = .{ .obj = .band, .start = at };
        return true;
    }
    if (id == id_bar or id == id_bar_grip) {
        pickMain(em, .bar);
        em.drag = .{
            .obj = if (id == id_bar) .bar else .bar_h,
            .start = at,
            .base = @floatFromInt(cfg.bar.height),
        };
        return true;
    }
    if (id == id_dock) {
        pickMain(em, .dock);
        em.drag = .{ .obj = .dock, .start = at };
        return true;
    }
    if (id >= id_isl and id < id_isl + max_isl) {
        const idx: u8 = @intCast(id - id_isl);
        if (idx >= cfg.bar.island_count) return true;
        pickIsland(em, idx);
        const size = outSize(em);
        const docked: ?Rect = if (cfg.bar.islands_def[idx].floating())
            null
        else if (barStrip(em, size)) |strip|
            dockedRect(em, cfg, idx, strip)
        else
            null;
        em.drag = if (docked) |dr|
            .{ .obj = .island_dock, .idx = idx, .start = at, .orig = dr }
        else
            .{ .obj = .island, .idx = idx, .start = at, .orig = islandRect(em, cfg, idx) };
        return true;
    }
    if (id >= id_isl_grip and id < id_isl_grip + max_isl) {
        const idx: u8 = @intCast(id - id_isl_grip);
        if (idx >= cfg.bar.island_count) return true;
        em.drag = .{
            .obj = .island_h,
            .idx = idx,
            .start = at,
            .base = bar_pill.floatHeight(&cfg.bar.islands_def[idx]),
        };
        return true;
    }
    return false;
}

fn edgeAt(at: [2]f32, size: [2]f32) ?config.BarPosition {
    if (at[1] < size[1] * 0.22) return .top;
    if (at[1] > size[1] * 0.78) return .bottom;
    if (at[0] < size[0] * 0.15) return .left;
    if (at[0] > size[0] * 0.85) return .right;
    return null;
}

/// With the grid on, a position with no magnetic guide goes to the grid.
pub fn gridSnap(em: *const EditMode, r: Rect) Rect {
    if (!em.obj.grid_on) return r;
    const step: f32 = @floatFromInt(em.obj.grid_step);
    var out = r;
    if (em.guides_x.n == 0) out.x = @round(r.x / step) * step;
    if (em.guides_y.n == 0) out.y = @round(r.y / step) * step;
    return out;
}

pub fn placeWidget(next: *Config, idx: usize, r: Rect, size: [2]f32) void {
    const wl = wopt.list(next);
    if (idx >= wl.n) return;
    const it = &wl.items[idx];
    it.x = widgets_desk.specXFromRect(r.x, r.w, size[0]);
    it.y = @intFromFloat(std.math.clamp(@round(r.y), 0, size[1]));
}

pub fn placeIsland(next: *Config, idx: usize, r: Rect, size: [2]f32) void {
    if (idx >= next.bar.island_count) return;
    const isl = &next.bar.islands_def[idx];
    isl.x = @intFromFloat(std.math.clamp(@round(r.x), 0, @max(0, size[0] - 16)));
    isl.y = @intFromFloat(std.math.clamp(@round(r.y), 0, @max(0, size[1] - 16)));
}

fn placePlugin(em: *const EditMode, idx: usize, r: Rect, size: [2]f32) void {
    if (idx >= em.shell.plugins.n) return;
    const pl = &em.shell.plugins.items[idx];
    pl.x = widgets_desk.specXFromRect(r.x, r.w, size[0]);
    pl.y = @intFromFloat(std.math.clamp(@round(r.y), 0, size[1]));
}

/// A plugin keeps its position in its manifest. Writes the manifests of the
/// selected plugin widgets and draws the desktops again.
fn savePlugins(em: *const EditMode) void {
    if (em.obj.plugins == 0) return;
    for (0..em.shell.plugins.n) |i| {
        if (pluginPicked(em, i)) _ = plugins_mod.saveManifest(&em.shell.plugins.items[i]);
    }
    ed_mod.invalidateDesktops(em.shell);
}

/// The drag of a plugin widget moves the other items of a multiple selection.
pub fn groupFromPlugin(em: *EditMode, idx: usize, delta: [2]f32, size: [2]f32) void {
    if (count(em) < 2 or !pluginPicked(em, idx)) return;
    var next = em.shell.config.current;
    moveOthers(em, &next, delta, size, null, null, idx);
    em.drag_dirty = true;
    em.applyMut(next, false);
}

/// Moves the other items of a multiple selection with the dragged item.
/// `skip_w`, `skip_i`: the dragged widget or island.
pub fn moveOthers(
    em: *const EditMode,
    next: *Config,
    delta: [2]f32,
    size: [2]f32,
    skip_w: ?usize,
    skip_i: ?usize,
    skip_p: ?usize,
) void {
    if (count(em) < 2) return;
    const wm = wMask(em);
    for (0..wopt.list(next).n) |i| {
        if (wm & bit(i) == 0 or (skip_w != null and skip_w.? == i)) continue;
        var r = em.obj.orig_w[i];
        r.x += delta[0];
        r.y += delta[1];
        placeWidget(next, i, r, size);
    }
    const im = iMask(em);
    for (0..next.bar.island_count) |i| {
        if (im & bit(i) == 0 or (skip_i != null and skip_i.? == i)) continue;
        if (!next.bar.islands_def[i].floating()) continue;
        var r = em.obj.orig_i[i];
        r.x += delta[0];
        r.y += delta[1];
        placeIsland(next, i, r, size);
    }
    for (0..em.shell.plugins.n) |i| {
        if (!pluginPicked(em, i) or (skip_p != null and skip_p.? == i)) continue;
        var r = em.obj.orig_p[i];
        r.x += delta[0];
        r.y += delta[1];
        placePlugin(em, i, r, size);
    }
}

/// The pointer moved in a drag of an object.
pub fn dragMove(em: *EditMode, at: [2]f32) void {
    const d = &(em.drag orelse return);
    const size = outSize(em);
    const dx = at[0] - d.start[0];
    const dy = at[1] - d.start[1];
    if (!d.moved and @abs(dx) < 3 and @abs(dy) < 3) return;
    d.moved = true;
    const cur = &em.shell.config.current;
    var next = em.shell.config.current;
    var changed = false;
    switch (d.obj) {
        .none => return,
        .band => {
            em.obj.band = .{
                .x = @min(d.start[0], at[0]),
                .y = @min(d.start[1], at[1]),
                .w = @abs(dx),
                .h = @abs(dy),
            };
            if (em.surface) |s| s.invalidate();
            return;
        },
        .bar => {
            // Beside the Dock the place of the bar is that of the Dock.
            const edge = edgeAt(at, size) orelse return;
            if (bar_dock.active(em.shell) or edge == cur.bar.position) return;
            next.bar.position = edge;
            changed = true;
        },
        .dock => {
            const edge = edgeAt(at, size) orelse return;
            const pos: config.DockPosition = switch (edge) {
                .top => .top,
                .bottom => .bottom,
                .left => .left,
                .right => .right,
            };
            if (pos == cur.dock.position) return;
            next.dock.position = pos;
            changed = true;
        },
        .bar_h => {
            const sign: f32 = if (cur.bar.position == .bottom) -1 else 1;
            const r = config.num_ranges.bar[0];
            const h = std.math.clamp(@round(d.base + sign * dy), @as(f32, r[1]), @as(f32, r[2]));
            next.bar.height = @intFromFloat(h);
            changed = next.bar.height != cur.bar.height;
        },
        .island_h => {
            const lo = theme.item_height + 4;
            const h = std.math.clamp(@round(d.base + dy), lo, @as(f32, config.max_island_h));
            next.bar.islands_def[d.idx].h = @intFromFloat(h);
            changed = next.bar.islands_def[d.idx].h != cur.bar.islands_def[d.idx].h;
        },
        .island => {
            const fr: edit_snap.Frame = .{
                .out_w = size[0],
                .out_h = size[1],
                .area = .{ .w = size[0], .h = size[1] },
                .gap = 8,
            };
            var others: ed_mod.Rects = .{};
            others.addWidgets(em, size[0], size[1], null);
            others.addPlugins(em, size[0], size[1], null);
            const im = iMask(em);
            for (0..cur.bar.island_count) |i| {
                if (!cur.bar.islands_def[i].floating() or im & bit(i) != 0) continue;
                if (others.n >= others.items.len) break;
                others.items[others.n] = islandRect(em, cur, i);
                others.n += 1;
            }
            const r = gridSnap(em, em.snapDrag(d, .{ dx, dy }, .{}, &others, fr, .{}));
            placeIsland(&next, d.idx, r, size);
            moveOthers(em, &next, .{ r.x - d.orig.x, r.y - d.orig.y }, size, null, d.idx, null);
            changed = true;
            // On the bar: the indicator shows where the island goes on release.
            em.obj.drop = null;
            if (barStrip(em, size)) |strip| {
                if (count(em) == 1 and inBand(strip, at, 0)) {
                    em.obj.drop = dropAt(em, cur, strip, at, d.idx);
                }
            }
        },
        .island_dock => {
            const strip = barStrip(em, size) orelse return;
            if (inBand(strip, at, 14)) {
                em.obj.drop = dropAt(em, cur, strip, at, d.idx);
                if (em.surface) |s| s.invalidate();
                return;
            }
            // The pointer left the bar: the island floats.
            em.obj.drop = null;
            const isl = &next.bar.islands_def[d.idx];
            isl.zone = .off;
            const fh = bar_pill.floatHeight(isl);
            const r: Rect = .{
                .x = at[0] - d.orig.w / 2,
                .y = at[1] - fh / 2,
                .w = d.orig.w,
                .h = fh,
            };
            placeIsland(&next, d.idx, r, size);
            d.obj = .island;
            d.start = at;
            d.orig = r;
            em.obj.islands = bit(d.idx);
            changed = true;
        },
    }
    if (!changed) return;
    em.drag_dirty = true;
    em.applyMut(next, false);
}

fn intersects(a: Rect, b: Rect) bool {
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h;
}

/// The end of a band drag: selects the widgets and the islands in the band.
pub fn release(em: *EditMode) void {
    const d = em.drag orelse return;
    if (d.moved and d.obj != .band and count(em) > 1) savePlugins(em);
    if (d.obj == .island or d.obj == .island_dock) {
        const drop = em.obj.drop orelse return;
        em.obj.drop = null;
        if (!d.moved) return;
        var next = em.shell.config.current;
        applyDrop(em, &next, @intCast(d.idx), drop);
        em.drag_dirty = true;
        em.applyMut(next, false);
        return;
    }
    if (d.obj != .band) return;
    const band = em.obj.band orelse return;
    const cfg = &em.shell.config.current;
    const size = outSize(em);
    const st = &em.obj;
    st.clear();
    em.selected = null;
    if (cfg.widgets.enabled) {
        for (0..cfg.widgetList().n) |i| {
            if (!intersects(band, widgetRect(cfg, i, size))) continue;
            st.widgets |= @intCast(bit(i));
            if (em.selected == null) em.selected = i;
        }
    }
    for (em.shell.plugins.slice(), 0..) |*p, i| {
        if (!p.isWidget()) continue;
        if (intersects(band, plugRect(em, i, size))) st.plugins |= @intCast(bit(i));
    }
    if (cfg.bar.island_count > 0) {
        const strip = barStrip(em, size);
        for (0..cfg.bar.island_count) |i| {
            const r = if (cfg.bar.islands_def[i].floating())
                islandRect(em, cfg, i)
            else
                dockedRect(em, cfg, i, strip orelse continue) orelse continue;
            if (intersects(band, r)) st.islands |= bit(i);
        }
    }
    if (st.islands != 0 and em.selected == null) {
        st.main = .island;
        st.island = @intCast(@ctz(st.islands));
        em.bar_target_isl = st.island;
    }
    if (count(em) > 0) em.popover = .inspect;
    captureOrig(em);
}

pub fn selectAll(em: *EditMode) void {
    const cfg = &em.shell.config.current;
    const st = &em.obj;
    st.clear();
    const wn = if (cfg.widgets.enabled) cfg.widgetList().n else 0;
    st.widgets = @intCast(bit(wn) - 1);
    em.selected = if (wn > 0) 0 else null;
    for (em.shell.plugins.slice(), 0..) |*p, i| {
        if (p.isWidget()) st.plugins |= @intCast(bit(i));
    }
    if (cfg.bar.island_count > 0) {
        for (0..cfg.bar.island_count) |i| {
            if (cfg.bar.islands_def[i].floating()) st.islands |= bit(i);
        }
    }
    if (count(em) > 0) em.popover = .inspect;
    captureOrig(em);
    if (em.surface) |s| s.invalidate();
}

/// Keys of the selection. True: the key had an action.
pub fn key(em: *EditMode, sym: u32, ctrl: bool, shift: bool) bool {
    if (ctrl and (sym == 'y' or sym == 'Y' or sym == 'Z' or (shift and sym == 'z'))) {
        em.redo();
        return true;
    }
    if (ctrl and (sym == 'a' or sym == 'A')) {
        selectAll(em);
        return true;
    }
    if (ctrl) return false;
    if (sym == 'g' or sym == 'G') {
        em.obj.grid_on = !em.obj.grid_on;
        if (em.surface) |s| s.invalidate();
        return true;
    }
    if (count(em) == 0) return false;
    const step: f32 = if (shift) 10 else if (em.obj.grid_on) @floatFromInt(em.obj.grid_step) else 1;
    const delta: ?[2]f32 = switch (sym) {
        0xff51 => .{ -step, 0 },
        0xff52 => .{ 0, -step },
        0xff53 => .{ step, 0 },
        0xff54 => .{ 0, step },
        else => null,
    };
    var next = em.shell.config.current;
    if (delta) |dd| {
        nudge(em, &next, dd);
        em.applyMut(next, true);
        return true;
    }
    if (sym == 0xffff or sym == 0xff08) {
        if (removeSel(em, &next)) em.applyMut(next, true);
        return true;
    }
    return false;
}

// --- actions on the selection --------------------------------------------------

const Member = struct { kind: enum { widget, island, plugin }, idx: u8, r: Rect };

fn members(em: *const EditMode, cfg: *const Config, size: [2]f32, buf: *[32]Member) []Member {
    var n: usize = 0;
    const wm = wMask(em);
    for (0..cfg.widgetList().n) |i| {
        if (wm & bit(i) == 0) continue;
        buf[n] = .{ .kind = .widget, .idx = @intCast(i), .r = widgetRect(cfg, i, size) };
        n += 1;
    }
    const im = iMask(em);
    for (0..cfg.bar.island_count) |i| {
        if (im & bit(i) == 0 or !cfg.bar.islands_def[i].floating()) continue;
        buf[n] = .{ .kind = .island, .idx = @intCast(i), .r = islandRect(em, cfg, i) };
        n += 1;
    }
    for (0..em.shell.plugins.n) |i| {
        if (!pluginPicked(em, i)) continue;
        buf[n] = .{ .kind = .plugin, .idx = @intCast(i), .r = plugRect(em, i, size) };
        n += 1;
    }
    return buf[0..n];
}

fn placeMember(em: *const EditMode, next: *Config, m: Member, size: [2]f32) void {
    switch (m.kind) {
        .widget => placeWidget(next, m.idx, m.r, size),
        .island => placeIsland(next, m.idx, m.r, size),
        .plugin => placePlugin(em, m.idx, m.r, size),
    }
}

pub fn nudge(em: *const EditMode, next: *Config, delta: [2]f32) void {
    const size = outSize(em);
    var buf: [32]Member = undefined;
    for (members(em, next, size, &buf)) |m| {
        var moved = m;
        moved.r.x += delta[0];
        moved.r.y += delta[1];
        placeMember(em, next, moved, size);
    }
    savePlugins(em);
}

fn lessX(_: void, a: Member, b: Member) bool {
    return a.r.x < b.r.x;
}

fn lessY(_: void, a: Member, b: Member) bool {
    return a.r.y < b.r.y;
}

/// Aligns the selection. One item: to the work area. More items: to their
/// bounds. Modes: 0 left, 1 center, 2 right, 3 top, 4 middle, 5 bottom,
/// 6 and 7 give equal gaps on the x and the y axis.
pub fn alignSel(em: *const EditMode, next: *Config, mode: u32) bool {
    const size = outSize(em);
    var buf: [32]Member = undefined;
    const ms = members(em, next, size, &buf);
    if (ms.len == 0) return false;
    var b: Rect = ed_mod.snapFrame(size[0], size[1], next.bar).area;
    if (ms.len > 1) {
        var x0 = ms[0].r.x;
        var y0 = ms[0].r.y;
        var x1 = x0 + ms[0].r.w;
        var y1 = y0 + ms[0].r.h;
        for (ms[1..]) |m| {
            x0 = @min(x0, m.r.x);
            y0 = @min(y0, m.r.y);
            x1 = @max(x1, m.r.x + m.r.w);
            y1 = @max(y1, m.r.y + m.r.h);
        }
        b = .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
    }
    if (mode >= 6) {
        if (ms.len < 3) return false;
        const horizontal = mode == 6;
        if (horizontal) {
            std.mem.sort(Member, ms, {}, lessX);
        } else std.mem.sort(Member, ms, {}, lessY);
        var total: f32 = 0;
        for (ms) |m| total += if (horizontal) m.r.w else m.r.h;
        const room = if (horizontal) b.w else b.h;
        const gap = (room - total) / @as(f32, @floatFromInt(ms.len - 1));
        var pos = if (horizontal) b.x else b.y;
        for (ms) |*m| {
            if (horizontal) m.r.x = pos else m.r.y = pos;
            pos += (if (horizontal) m.r.w else m.r.h) + gap;
            placeMember(em, next, m.*, size);
        }
        savePlugins(em);
        return true;
    }
    for (ms) |*m| {
        switch (mode) {
            0 => m.r.x = b.x,
            1 => m.r.x = b.x + (b.w - m.r.w) / 2,
            2 => m.r.x = b.x + b.w - m.r.w,
            3 => m.r.y = b.y,
            4 => m.r.y = b.y + (b.h - m.r.h) / 2,
            else => m.r.y = b.y + b.h - m.r.h,
        }
        placeMember(em, next, m.*, size);
    }
    savePlugins(em);
    return true;
}

pub fn removeSel(em: *EditMode, next: *Config) bool {
    var any = false;
    const wm = wMask(em);
    var i: usize = config.max_widgets;
    while (i > 0) {
        i -= 1;
        if (wm & bit(i) != 0 and wopt.remove(next, i)) any = true;
    }
    const im = iMask(em);
    i = max_isl;
    while (i > 0) {
        i -= 1;
        if (im & bit(i) == 0 or i >= next.bar.island_count) continue;
        next.bar.removeIsland(@intCast(i));
        any = true;
    }
    em.obj.clear();
    em.selected = null;
    em.popover = .none;
    return any;
}

fn floatCount(cfg: *const Config) usize {
    var n: usize = 0;
    for (0..cfg.bar.island_count) |i| {
        if (cfg.bar.islands_def[i].floating()) n += 1;
    }
    return n;
}

/// Adds a floating island with a clock. `at` null: a free place near the center.
pub fn addFloat(em: *EditMode, next: *Config, at: ?[2]i32) ?u8 {
    const size = outSize(em);
    const n: f32 = @floatFromInt(floatCount(next));
    const x: f32 = if (at) |p| @floatFromInt(p[0]) else @round(size[0] / 2 - 60 + n * 24);
    const y: f32 = if (at) |p| @floatFromInt(p[1]) else @round(size[1] * 0.3 + n * 48);
    const idx = next.bar.addFloat(0, 0) orelse return null;
    placeIsland(next, idx, .{ .x = x, .y = y }, size);
    _ = next.bar.addSlot(idx, .clock, "");
    em.obj.clear();
    em.selected = null;
    em.obj.main = .island;
    em.obj.island = idx;
    em.bar_target_isl = idx;
    em.popover = .inspect;
    return idx;
}

pub fn setZone(next: *Config, idx: u8, zone: config.BarZone) void {
    if (idx >= next.bar.island_count) return;
    // An island in the bar needs a layout of the user.
    if (zone != .off) next.bar.ensureCustom(next.barBeside());
    const isl = next.bar.islands_def[idx];
    const fresh = zone == .off and isl.x == 0 and isl.y == 0;
    next.bar.placeIsland(idx, zone, if (fresh) 120 else isl.x, if (fresh) 160 else isl.y, isl.h);
}

fn stepPx(em: *const EditMode) f32 {
    return if (em.obj.grid_on) @floatFromInt(em.obj.grid_step) else 8;
}

/// A click on a stepper of the inspector. `rel`: 2 * value + (1 for plus).
fn geoStep(em: *const EditMode, next: *Config, rel: u32) bool {
    const size = outSize(em);
    const d: f32 = if (rel % 2 == 1) stepPx(em) else -stepPx(em);
    if (singleWidget(em)) |wi| {
        const wl = wopt.list(next);
        if (wi >= wl.n) return false;
        const it = &wl.items[wi];
        var r = widgetRect(next, wi, size);
        const mins = widgets_desk.minSize(it.kind);
        switch (rel / 2) {
            0 => r.x += d,
            1 => r.y += d,
            2 => it.w = @intFromFloat(@max(mins[0], r.w + d)),
            else => it.h = @intFromFloat(@max(mins[1], r.h + d)),
        }
        if (rel / 2 < 2) placeWidget(next, wi, r, size);
        return true;
    }
    const ii = singleIsland(em) orelse return false;
    if (ii >= next.bar.island_count) return false;
    const isl = &next.bar.islands_def[ii];
    var r = islandRect(em, next, ii);
    switch (rel / 2) {
        0 => r.x += d,
        1 => r.y += d,
        3 => {
            const lo = theme.item_height + 4;
            isl.h = @intFromFloat(std.math.clamp(r.h + d, lo, @as(f32, config.max_island_h)));
        },
        else => return false,
    }
    if (rel / 2 < 2) placeIsland(next, ii, r, size);
    return true;
}

pub fn redraw(em: *EditMode) bool {
    if (em.surface) |s| s.invalidate();
    return false;
}

/// A click on a control of this file. True: `next` has a change to apply.
pub fn handleClick(em: *EditMode, id: u32, next: *Config) bool {
    const st = &em.obj;
    if (id == id_grid_on) {
        st.grid_on = !st.grid_on;
        return redraw(em);
    }
    if (id == id_grid_step or id == id_grid_step + 1) {
        var at: usize = 0;
        for (grid_steps, 0..) |s, i| {
            if (s <= st.grid_step) at = i;
        }
        if (id == id_grid_step) at -|= 1 else at = @min(at + 1, grid_steps.len - 1);
        st.grid_step = grid_steps[at];
        return redraw(em);
    }
    if (id >= id_sec and id < id_sec + schema.sections.len) {
        st.section = @intCast(id - id_sec);
        em.pop_vscroll.reset();
        return redraw(em);
    }
    if (id == id_add_float) return addFloat(em, next, null) != null;
    if (id == id_add_isl) {
        const idx = next.bar.addIsland(.center, false, "") orelse return false;
        _ = next.bar.addSlot(idx, .clock, "");
        em.bar_target_isl = idx;
        pickMain(em, .bar);
        return true;
    }
    if (id >= id_geo and id < id_geo + 8) return geoStep(em, next, id - id_geo);
    if (id == id_accent) {
        const ii = singleIsland(em) orelse return false;
        next.bar.islands_def[ii].accent = !next.bar.islands_def[ii].accent;
        return true;
    }
    if (id >= id_zone and id < id_zone + 4) {
        const ii = singleIsland(em) orelse return false;
        const zones = [_]config.BarZone{ .off, .left, .center, .right };
        setZone(next, ii, zones[id - id_zone]);
        return true;
    }
    if (id == id_remove) return removeSel(em, next);
    if (id == id_w_reset) {
        const wi = singleWidget(em) orelse return false;
        const wl = wopt.list(next);
        if (wi >= wl.n) return false;
        const def = ed_mod.defaultSize(wl.items[wi].kind);
        wl.items[wi].w = def[0];
        wl.items[wi].h = def[1];
        return true;
    }
    if (id >= id_align and id < id_align + 8) return alignSel(em, next, id - id_align);
    return false;
}

// --- pages of the popover ------------------------------------------------------

const dock_keys = schema.list(&.{
    "dock.enabled",          "dock.position",         "dock.style",
    "dock.icon_size",        "dock.radius",           "dock.margin",
    "dock.opacity",          "dock.autohide",         "dock.magnify",
    "dock.show_library",     "dock.previews",         "dock.collapse_apps",   "dock.labels",
    "hyprland.genie_effect", "hyprland.genie_target",
});
const bar_keys = schema.list(&.{
    "bar.height",    "bar.capsule_mode",  "bar.clock_seconds", "bar.clock_date",
    "bar.clock_24h", "bar.hover_hud",     "bar.hover_expand",  "bar.tray_mono",
    "bar.ime_icon",  "bar.icon_override",
});
const desk_keys = schema.list(&.{
    "desktop.icons", "desktop.icon_size", "desktop.sort", "desktop.dynamic_wallpaper",
});

fn rowsH(n: usize) f32 {
    return @as(f32, @floatFromInt(n)) * schema.row_h;
}

pub fn dockHeight() f32 {
    return 32 + rowsH(dock_keys.len);
}

pub fn drawDock(em: *EditMode, ui: *Ui, ix: f32, y: f32, iw: f32) void {
    _ = schema.rows(ui, &em.shell.config.current, &dock_keys, ix, y, iw, edit_field.view(em));
}

pub fn barExtraHeight() f32 {
    return rowsH(bar_keys.len);
}

pub fn drawBarExtra(em: *EditMode, ui: *Ui, ix: f32, y: f32, iw: f32) void {
    _ = schema.rows(ui, &em.shell.config.current, &bar_keys, ix, y, iw, edit_field.view(em));
}

pub fn deskHeight() f32 {
    return 32 + rowsH(desk_keys.len + 2) + 76 + 40;
}

/// The page "Desktop": icons, the place of the OSD, the grid and "Auto align".
pub fn drawDesk(em: *EditMode, ui: *Ui, ix: f32, y0: f32, iw: f32) void {
    const cfg = &em.shell.config.current;
    var y = schema.rows(ui, cfg, &desk_keys, ix, y0, iw, edit_field.view(em));
    ui.label(
        .{ .x = ix, .y = y + 18, .w = iw - 116, .h = 24 },
        i18n.t("surfaces.edit.osd_anchor"),
        theme.body,
        theme.text_primary,
        .medium,
        .start,
    );
    edit_app.drawOsdGrid(ui, ix + iw - 108, y, @backingInt(cfg.osd.anchor));
    y += 76;
    ed_mod.popToggle(ui, id_grid_on, ix, y, iw, i18n.t("surfaces.edit.snap_grid"), em.obj.grid_on);
    y += schema.row_h;
    const step_txt = ui.fmt("{d}", .{em.obj.grid_step});
    ed_mod.popStepper(ui, id_grid_step, ix, y, iw, i18n.t("surfaces.edit.grid_step"), step_txt);
    y += schema.row_h;
    ed_mod.studioBtn(
        ui,
        ed_mod.id_auto_align,
        .{ .x = ix, .y = y, .w = iw, .h = 30 },
        theme.controlRadius(30),
        theme.card_hover,
        theme.outline,
        i18n.t("surfaces.edit.auto_align"),
        theme.text_primary,
        false,
    );
}

const sec_cols = 5;

fn secRows() f32 {
    return @floatFromInt((schema.sections.len + sec_cols - 1) / sec_cols);
}

fn section(em: *const EditMode) schema.Section {
    return schema.sections[@min(em.obj.section, schema.sections.len - 1)];
}

pub fn allHeight(em: *const EditMode) f32 {
    const sec = section(em);
    return 32 + secRows() * 28 + 8 + rowsH(sec.end - sec.first);
}

/// The page "All": one chip for each section of shell.toml, then all its keys.
pub fn drawAll(em: *EditMode, ui: *Ui, ix: f32, y0: f32, iw: f32) void {
    const cw = (iw - 6 * (sec_cols - 1)) / sec_cols;
    const cur = @min(em.obj.section, schema.sections.len - 1);
    for (schema.sections, 0..) |sec, i| {
        const col: f32 = @floatFromInt(i % sec_cols);
        const row: f32 = @floatFromInt(i / sec_cols);
        const r: Rect = .{ .x = ix + col * (cw + 6), .y = y0 + row * 28, .w = cw, .h = 24 };
        _ = sec;
        edit_bar.chip(ui, id_sec + @as(u32, @intCast(i)), r, schema.sectionLabel(i), i == cur);
    }
    var y = y0 + secRows() * 28 + 8;
    const sec = schema.sections[cur];
    for (sec.first..sec.end) |i| {
        schema.row(ui, &em.shell.config.current, i, ix, y, iw, edit_field.view(em));
        y += schema.row_h;
    }
}

fn card(ui: *Ui, id: u32, r: Rect, title: []const u8, sub: []const u8) void {
    ui.boxEdge(0, r, theme.r_m, theme.card, theme.outline);
    _ = ui.button(id, r, theme.r_m);
    const tr: Rect = .{ .x = r.x + 12, .y = r.y + 10, .w = r.w - 24, .h = 20 };
    ui.label(tr, title, theme.body, theme.text_primary, .bold, .start);
    const sr: Rect = .{ .x = r.x + 12, .y = r.y + 32, .w = r.w - 24, .h = 18 };
    ui.fitted(sr, sub, theme.caption, theme.text_secondary, .regular, .start);
}

/// The cards "Floating island" and "Bar island" of the page "Add".
pub fn drawAddCards(ui: *Ui, ix: f32, y: f32, iw: f32) f32 {
    const cw = (iw - 10) / 2;
    const t = i18n.t;
    card(
        ui,
        id_add_float,
        .{ .x = ix, .y = y, .w = cw, .h = 62 },
        t("surfaces.edit.add_float"),
        t("surfaces.edit.add_float_sub"),
    );
    const r2: Rect = .{ .x = ix + cw + 10, .y = y, .w = cw, .h = 62 };
    card(
        ui,
        id_add_isl,
        r2,
        t("surfaces.edit.add_bar_island"),
        t("surfaces.edit.add_bar_island_sub"),
    );
    return y + add_cards_h;
}

// --- inspector -----------------------------------------------------------------

pub fn slotCount(cfg: *const Config, ii: usize) usize {
    var n: usize = 0;
    for (cfg.bar.slots[0..cfg.bar.slot_count]) |sl| {
        if (sl.island == ii) n += 1;
    }
    return n;
}

pub fn inspectHeight(em: *const EditMode, cfg: *const Config) f32 {
    const n = count(em);
    if (n == 0) return 32 + 40;
    if (n > 1) return 32 + 30 + 2 * 34 + 38;
    if (singleWidget(em) != null) return 32 + 30 + rowsH(4) + 34 + 38;
    if (singlePlugin(em) != null) return 32 + 30 + 34;
    const ii = singleIsland(em) orelse return 32 + 40;
    const float_h: f32 = if (cfg.bar.islands_def[ii].floating()) rowsH(3) + 34 else 0;
    const slots: f32 = @floatFromInt(@max(slotCount(cfg, ii), 1));
    const head: f32 = 32 + 30 + 38 + float_h + schema.row_h + 24;
    return head + slots * 30 + 6 + edit_bar.addHeight(em) + 44;
}

fn heading(ui: *Ui, txt: []const u8, ix: f32, y: f32, iw: f32) void {
    ui.label(
        .{ .x = ix, .y = y, .w = iw, .h = 22 },
        txt,
        theme.body,
        theme.text_primary,
        .bold,
        .start,
    );
}

/// The chips of "Align" (and "Distribute" for several items). One row of 34.
fn alignRow(ui: *Ui, ix: f32, y: f32, iw: f32, many: bool) void {
    const t = i18n.t;
    const names = [_][]const u8{
        t("surfaces.edit.left"),       t("settings.common.center"), t("surfaces.edit.right"),
        t("surfaces.edit.top"),        t("surfaces.edit.middle"),   t("surfaces.edit.bottom"),
        t("surfaces.edit.horizontal"), t("surfaces.edit.vertical"),
    };
    const n: usize = if (many) 8 else 6;
    const cw = (iw - 4 * @as(f32, @floatFromInt(n - 1))) / @as(f32, @floatFromInt(n));
    for (names[0..n], 0..) |name, i| {
        const col: f32 = @floatFromInt(i);
        const r: Rect = .{ .x = ix + col * (cw + 4), .y = y, .w = cw, .h = 26 };
        edit_bar.chip(ui, id_align + @as(u32, @intCast(i)), r, name, false);
    }
}

fn removeBtn(ui: *Ui, r: Rect) void {
    const txt = i18n.t("surfaces.edit.widget_remove");
    ed_mod.studioBtn(
        ui,
        id_remove,
        r,
        theme.controlRadius(r.h),
        theme.card,
        theme.outline,
        txt,
        theme.destructive,
        false,
    );
}

/// The inspector: the values of the selection.
pub fn drawInspect(em: *EditMode, ui: *Ui, ix: f32, y0: f32, iw: f32) void {
    const cfg = &em.shell.config.current;
    const size: [2]f32 = .{ ui.width, ui.height };
    const t = i18n.t;
    var y = y0;
    const n = count(em);
    if (n > 1) {
        heading(ui, i18n.fmt(ui, "surfaces.edit.selected_n", .{n}), ix, y, iw);
        y += 30;
        ui.label(.{ .x = ix, .y = y, .w = iw, .h = 26 }, ui.fmt("{s} · {s}", .{
            t("surfaces.edit.align"), t("surfaces.edit.distribute"),
        }), theme.caption, theme.text_secondary, .medium, .start);
        y += 34;
        alignRow(ui, ix, y, iw, true);
        y += 34;
        return removeBtn(ui, .{ .x = ix, .y = y, .w = iw, .h = 30 });
    }
    const geo = [_][]const u8{ "X", "Y", t("surfaces.edit.width"), t("settings.bar.height") };
    if (singleWidget(em)) |wi| {
        const wl = cfg.widgetList();
        const r = widgetRect(cfg, wi, size);
        heading(ui, wopt.kindTitle(wl.items[wi].kind), ix, y, iw);
        y += 30;
        const vals = [_]f32{ r.x, r.y, r.w, r.h };
        for (geo, vals, 0..) |name, v, i| {
            const base = id_geo + @as(u32, @intCast(i)) * 2;
            ed_mod.popStepper(ui, base, ix, y, iw, name, ui.fmt("{d:.0}", .{v}));
            y += schema.row_h;
        }
        alignRow(ui, ix, y, iw, false);
        y += 34;
        const bw = (iw - 8) / 2;
        const reset_r: Rect = .{ .x = ix, .y = y, .w = bw, .h = 30 };
        const reset_txt = t("surfaces.edit.widget_reset_size");
        ed_mod.studioBtn(
            ui,
            id_w_reset,
            reset_r,
            theme.controlRadius(30),
            theme.card,
            theme.outline,
            reset_txt,
            theme.text_primary,
            false,
        );
        return removeBtn(ui, .{ .x = ix + bw + 8, .y = y, .w = bw, .h = 30 });
    }
    if (singlePlugin(em)) |pi| {
        heading(ui, em.shell.plugins.items[pi].title(), ix, y, iw);
        return alignRow(ui, ix, y + 30, iw, false);
    }
    const ii = singleIsland(em) orelse {
        const hr: Rect = .{ .x = ix, .y = y, .w = iw, .h = 36 };
        return ui.fitted(
            hr,
            t("surfaces.edit.hint_select"),
            theme.caption,
            theme.text_tertiary,
            .medium,
            .start,
        );
    };
    const isl = &cfg.bar.islands_def[ii];
    heading(ui, i18n.fmt(ui, "surfaces.edit.island_n", .{@as(u32, ii) + 1}), ix, y, iw);
    y += 30;
    const zones = [_][]const u8{
        t("surfaces.edit.floating"), t("surfaces.edit.left"),
        t("settings.common.center"), t("surfaces.edit.right"),
    };
    const zi: usize = switch (isl.zone) {
        .off => 0,
        .left => 1,
        .center => 2,
        .right => 3,
    };
    ed_mod.drawSeg(ui, id_zone, .{ .x = ix, .y = y, .w = iw, .h = 28 }, &zones, zi);
    y += 38;
    if (isl.floating()) {
        const r = islandRect(em, cfg, ii);
        const vals = [_]f32{ r.x, r.y, r.w, r.h };
        for (geo, vals, 0..) |name, v, i| {
            if (i == 2) continue;
            const base = id_geo + @as(u32, @intCast(i)) * 2;
            ed_mod.popStepper(ui, base, ix, y, iw, name, ui.fmt("{d:.0}", .{v}));
            y += schema.row_h;
        }
        alignRow(ui, ix, y, iw, false);
        y += 34;
    }
    ed_mod.popToggle(ui, id_accent, ix, y, iw, t("settings.bar.accent_fill"), isl.accent);
    y += schema.row_h;
    const cr: Rect = .{ .x = ix, .y = y, .w = iw, .h = 18 };
    ui.label(cr, t("surfaces.edit.applets"), theme.caption, theme.text_secondary, .bold, .start);
    y += 24;
    const lay = cfg.bar.resolvedLayout(cfg.barBeside());
    y = edit_bar.drawSlots(ui, &lay, ii, ix, y, iw);
    y = edit_bar.drawAdd(em, ui, ii, ix, y + 6, iw);
    removeBtn(ui, .{ .x = ix, .y = y + 8, .w = iw, .h = 30 });
}

/// True when the inspector is at the left side: the selection is at the right.
pub fn inspectLeft(em: *const EditMode, w: f32) bool {
    const cfg = &em.shell.config.current;
    const size = outSize(em);
    var buf: [32]Member = undefined;
    const ms = members(em, cfg, size, &buf);
    if (ms.len == 0) return false;
    return ms[0].r.x + ms[0].r.w / 2 > w / 2;
}

// --- control socket ------------------------------------------------------------

/// The commands "calicoctl edit ..." and the "edit state" lines (edit_ctl.zig).
pub const Cmd = edit_ctl.Cmd;
pub const command = edit_ctl.command;
pub const writeState = edit_ctl.writeState;
