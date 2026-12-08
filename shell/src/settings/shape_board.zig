// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The drawing board of the bar shape card (settings program).
//! The board edits the left end of the custom bar style: a line of 2 to 8
//! points from the top edge to the bottom edge (surfaces/bar_shape.zig).
//! - Drag a point to move it.
//! - Press the left end where no point is to add a point.
//! - "Remove point" removes the selected point (not the first, not the last).
//! A change writes [bar] custom_shape, custom_end and style = "custom".
//! With a polygon template selected, the board starts from that template.
const std = @import("std");
const theme = @import("../theme.zig");
const i18n = @import("../core/i18n.zig");
const ui_mod = @import("../ui/ui.zig");
const bar_shape = @import("../surfaces/bar_shape.zig");
const widgets = @import("widgets.zig");
const App = @import("app.zig").App;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const height: f32 = 206;
pub const id_point: u32 = 0x9000;
pub const id_zone: u32 = 0x9010;
pub const id_end: u32 = 0x9020;
pub const id_remove: u32 = 0x9030;

/// Smallest vertical distance of two points (units of the shape height).
const gap: f32 = 0.08;
const island_h: f32 = 64;

pub const State = struct {
    draft: bar_shape.Profile = .{},
    drag: ?u8 = null,
    moved: bool = false,
    sel: u8 = 0,
    /// The island of the board in window coordinates.
    island: Rect = .{},
};

/// A new profile with the points and the right end of p.
fn copyOf(p: *const bar_shape.Profile) bar_shape.Profile {
    return bar_shape.Profile.of(p.end, p.slice());
}

/// Loads the draft from the configuration (not during a drag). Gives the
/// custom style its profile, so the "Custom" tile shows it.
pub fn sync(a: *App) void {
    const st = &a.shape_board;
    if (st.drag != null) {
        bar_shape.custom = st.draft;
        return;
    }
    const cfg = &a.model.cfg;
    var saved = bar_shape.parseProfile(cfg.bar.custom_shape.slice()) orelse
        copyOf(bar_shape.profile(.parallelogram).?);
    saved.end = cfg.bar.custom_end;
    bar_shape.custom = saved;
    st.draft = if (bar_shape.profile(cfg.barStyle())) |p| copyOf(p) else saved;
    st.sel = @min(st.sel, st.draft.n -| 1);
}

pub fn draw(a: *App, ui: *Ui, r: Rect) void {
    const st = &a.shape_board;
    const title: Rect = .{ .x = r.x, .y = r.y + 4, .w = r.w * 0.35, .h = 18 };
    ui.label(title, i18n.t("settings.bar.board"), theme.body, theme.text_primary, .medium, .start);
    const hint: Rect = .{ .x = r.x + r.w * 0.35, .y = r.y + 4, .w = r.w * 0.65, .h = 18 };
    const hint_text = i18n.t("settings.bar.board_hint");
    ui.fitted(hint, hint_text, theme.footnote, theme.text_tertiary, .regular, .end);

    const canvas: Rect = .{ .x = r.x, .y = r.y + 30, .w = r.w, .h = 116 };
    ui.boxEdge(0, canvas, theme.r_s, theme.card_hover, theme.outline);
    const iw = @max(4 * island_h, @min(canvas.w - 120, 420));
    const isl: Rect = .{
        .x = @round(canvas.x + (canvas.w - iw) / 2),
        .y = canvas.y + 26,
        .w = iw,
        .h = island_h,
    };
    st.island = ui.toWindow(isl);
    island(ui, isl, &st.draft);

    // The area of the left end: a press adds a point.
    const zone: Rect = .{
        .x = isl.x - 12,
        .y = isl.y - 12,
        .w = bar_shape.max_depth * island_h + 24,
        .h = island_h + 24,
    };
    ui.box(0, zone, 8, theme.alpha(theme.text_primary, 0.05));
    ui.hit(zone, id_zone);
    for (st.draft.slice(), 0..) |pt, i| {
        const cx = isl.x + pt[0] * island_h;
        const cy = isl.y + pt[1] * island_h;
        const on = i == st.sel;
        const id = id_point + @as(u32, @intCast(i));
        _ = ui.button(id, .{ .x = cx - 11, .y = cy - 11, .w = 22, .h = 22 }, 11);
        const rad: f32 = if (on) 6 else 5;
        const dot: Rect = .{ .x = cx - rad, .y = cy - rad, .w = 2 * rad, .h = 2 * rad };
        ui.boxEdge(0, dot, rad, if (on) theme.accent else theme.card, theme.accent);
    }
    if (st.sel > 0 and st.sel + 1 < st.draft.n) {
        const pr: Rect = .{
            .x = canvas.x,
            .y = canvas.y + canvas.h - 36,
            .w = canvas.w - 8,
            .h = 28,
        };
        _ = widgets.pill(ui, id_remove, pr, i18n.t("settings.bar.point_remove"), false);
    }

    const row: Rect = .{ .x = r.x, .y = canvas.y + canvas.h + 12, .w = r.w, .h = 34 };
    const end_text = i18n.t("settings.bar.end");
    ui.label(row, end_text, theme.body, theme.text_primary, .medium, .start);
    const labels = [_][]const u8{
        i18n.t("settings.bar.end_mirror"),
        i18n.t("settings.bar.end_rotate"),
        i18n.t("settings.bar.end_shift"),
    };
    widgets.segmented(ui, id_end, row, &labels, @intFromEnum(st.draft.end));
}

/// The shape of the profile p in isl: rows of boxes and an outline of
/// turned boxes. Boxes use no space in the path atlas, so a long drag does
/// not fill the atlas with one path for each position.
fn island(ui: *Ui, isl: Rect, p: *const bar_shape.Profile) void {
    const saved = bar_shape.custom;
    bar_shape.custom = copyOf(p);
    defer bar_shape.custom = saved;
    const fill = theme.alpha(theme.accent, 0.16);
    var y: f32 = 0;
    while (y < isl.h) : (y += 1) {
        const l = bar_shape.edgeX(.custom, .left, isl.h, y + 0.5);
        const rt = bar_shape.edgeX(.custom, .right, isl.h, y + 0.5);
        ui.box(0, .{ .x = isl.x + l, .y = isl.y + y, .w = isl.w - l - rt, .h = 1 }, 0, fill);
    }
    var buf: [bar_shape.max_poly][2]f32 = undefined;
    const pts = bar_shape.corners(&buf, .custom, isl);
    for (pts, 0..) |from, i| line(ui, from, pts[(i + 1) % pts.len]);
}

fn line(ui: *Ui, from: [2]f32, to: [2]f32) void {
    const dx = to[0] - from[0];
    const dy = to[1] - from[1];
    const len = @sqrt(dx * dx + dy * dy);
    if (len < 0.5) return;
    // Local x runs along the segment.
    const turn = [6]f32{ dx / len, dy / len, -dy / len, dx / len, from[0], from[1] };
    ui.push(0, .{ .transform = turn });
    ui.box(0, .{ .x = 0, .y = -0.75, .w = len, .h = 1.5 }, 0, theme.accent);
    ui.pop();
}

fn snap(v: f32) f32 {
    return @round(v * 50) / 50;
}

/// The profile point at the window position `at`.
fn pointAt(st: *const State, at: [2]f32) [2]f32 {
    const x = (at[0] - st.island.x) / st.island.h;
    const y = (at[1] - st.island.y) / st.island.h;
    return .{ snap(std.math.clamp(x, 0, bar_shape.max_depth)), snap(std.math.clamp(y, 0, 1)) };
}

/// A press on a point starts a drag. A press on the left end adds a point
/// and drags it. Returns true when the board used the press.
pub fn press(a: *App, id: u32, at: [2]f32) bool {
    const st = &a.shape_board;
    const d = &st.draft;
    if (id >= id_point and id < id_point + bar_shape.max_profile) {
        const i: u8 = @intCast(id - id_point);
        if (i >= d.n) return false;
        st.sel = i;
        st.drag = i;
        st.moved = false;
        return true;
    }
    if (id != id_zone or st.island.h <= 0 or d.n < 2) return false;
    const pt = pointAt(st, at);
    // The place of the new point in the line.
    var j: u8 = 1;
    while (j < d.n - 1 and d.pts[j][1] < pt[1]) j += 1;
    const room = pt[1] - d.pts[j - 1][1] >= gap and d.pts[j][1] - pt[1] >= gap;
    if (d.n >= bar_shape.max_profile or !room) return true;
    var k = d.n;
    while (k > j) : (k -= 1) d.pts[k] = d.pts[k - 1];
    d.pts[j] = pt;
    d.n += 1;
    st.sel = j;
    st.drag = j;
    st.moved = true;
    return true;
}

/// Moves the dragged point. The first and the last point stay on their edge.
pub fn move(a: *App, at: [2]f32) bool {
    const st = &a.shape_board;
    const i = st.drag orelse return false;
    const d = &st.draft;
    var pt = pointAt(st, at);
    if (i == 0) {
        pt[1] = 0;
    } else if (i + 1 >= d.n) {
        pt[1] = 1;
    } else {
        const lo = d.pts[i - 1][1] + gap;
        const hi = d.pts[i + 1][1] - gap;
        pt[1] = if (lo <= hi) std.math.clamp(pt[1], lo, hi) else d.pts[i][1];
    }
    if (pt[0] != d.pts[i][0] or pt[1] != d.pts[i][1]) st.moved = true;
    d.pts[i] = pt;
    return true;
}

/// Ends a drag and saves a changed draft.
pub fn release(a: *App) bool {
    const st = &a.shape_board;
    if (st.drag == null) return false;
    st.drag = null;
    if (st.moved) commit(a);
    st.moved = false;
    return true;
}

/// Handles the right end choice and the "Remove point" button.
pub fn click(a: *App, id: u32) bool {
    const st = &a.shape_board;
    const d = &st.draft;
    if (id >= id_end and id < id_end + 3) {
        d.end = @enumFromInt(@as(u8, @intCast(id - id_end)));
        commit(a);
        return true;
    }
    if (id != id_remove) return false;
    if (st.sel == 0 or st.sel + 1 >= d.n) return true;
    var k = st.sel;
    while (k + 1 < d.n) : (k += 1) d.pts[k] = d.pts[k + 1];
    d.n -= 1;
    st.sel = 0;
    commit(a);
    return true;
}

/// Writes the draft to the configuration and selects the custom style.
fn commit(a: *App) void {
    const d = &a.shape_board.draft;
    // The bounding box starts at the outermost point.
    var min_x: f32 = bar_shape.max_depth;
    for (d.slice()) |pt| min_x = @min(min_x, pt[0]);
    for (d.pts[0..d.n]) |*pt| pt[0] -= min_x;
    var buf: [96]u8 = undefined;
    const text = bar_shape.formatProfile(&buf, d);
    const m = &a.model;
    if (!std.mem.eql(u8, text, m.cfg.bar.custom_shape.slice())) {
        m.setString("bar", "custom_shape", text);
    }
    if (m.cfg.bar.custom_end != d.end) m.setChoice("bar", "custom_end", @tagName(d.end));
    if (m.cfg.barStyle() != .custom) m.setChoice("bar", "style", "custom");
}
