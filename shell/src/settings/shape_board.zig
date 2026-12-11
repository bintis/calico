// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The drawing board of the bar shape card (settings program).
//! The board edits the left end of the custom bar style: 2 to 8 points from
//! the top edge to the bottom edge (core/svg_path.zig). The segment between
//! two points is a line, an arc, a quadratic curve or a cubic curve.
//! - Drag a point to move it.
//! - Press the left end where no point is to add a point.
//! - Drag the square handle of a line or an arc to bend it. A line becomes an arc.
//! - Drag the square handles of a curve to move its control points.
//! - The "Segment" row sets the kind of the selected segment.
//! - "Remove point" removes the selected point (not the first, not the last).
//! - "Edit SVG file" writes the end to bar-shape.svg and opens the file.
//! A change writes [bar] custom_shape, custom_end and style = "custom".
//! With a polygon template selected, the board starts from that template.
const std = @import("std");
const theme = @import("../theme.zig");
const i18n = @import("../core/i18n.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const svg_path = @import("../core/svg_path.zig");
const ui_mod = @import("../ui/ui.zig");
const bar_shape = @import("../surfaces/bar_shape.zig");
const widgets = @import("widgets.zig");
const App = @import("app.zig").App;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Color = @TypeOf(theme.accent);

pub const height: f32 = 232;
pub const id_point: u32 = 0x9000;
pub const id_zone: u32 = 0x9010;
pub const id_end: u32 = 0x9020;
pub const id_remove: u32 = 0x9030;
/// + 2 * segment: the bend handle or the first control point.
/// + 2 * segment + 1: the second control point of a cubic curve.
pub const id_handle: u32 = 0x9040;
/// + svg_path.Kind.
pub const id_kind: u32 = 0x9060;
pub const id_svg: u32 = 0x9070;

/// Smallest vertical distance of two points (units of the shape height).
const gap: f32 = 0.08;
const island_h: f32 = 64;

/// The part of the end that a drag moves.
const Grip = struct {
    what: enum { point, bend, c1, c2 },
    i: u8,
};

pub const State = struct {
    draft: bar_shape.Profile = .{},
    drag: ?Grip = null,
    moved: bool = false,
    /// The selected point.
    sel: u8 = 0,
    /// The selected segment: from point seg to point seg + 1.
    seg: u8 = 0,
    /// The island of the board in window coordinates.
    island: Rect = .{},
};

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
        bar_shape.profile(.parallelogram).?.*;
    saved.end = cfg.bar.custom_end;
    bar_shape.custom = saved;
    st.draft = if (bar_shape.profile(cfg.barStyle())) |p| p.* else saved;
    st.sel = @min(st.sel, st.draft.n - 1);
    st.seg = @min(st.seg, st.draft.n - 2);
}

pub fn draw(a: *App, ui: *Ui, r: Rect) void {
    const st = &a.shape_board;
    const top: Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = 28 };
    const title: Rect = .{ .x = r.x, .y = r.y, .w = r.w * 0.3, .h = 28 };
    const title_text = i18n.t("settings.bar.board");
    ui.label(title, title_text, theme.body, theme.text_primary, .medium, .start);
    const svg_btn = widgets.pill(ui, id_svg, top, i18n.t("settings.bar.edit_svg"), false);
    const hint_x = r.x + r.w * 0.3;
    const hint: Rect = .{ .x = hint_x, .y = r.y + 5, .w = svg_btn.x - 12 - hint_x, .h = 18 };
    const hint_text = i18n.t("settings.bar.board_hint");
    ui.fitted(hint, hint_text, theme.footnote, theme.text_tertiary, .regular, .end);
    const canvas: Rect = .{ .x = r.x, .y = r.y + 34, .w = r.w, .h = 116 };
    ui.boxEdge(0, canvas, theme.r_s, theme.card_hover, theme.outline);
    const iw = @max(4 * island_h, @min(canvas.w - 120, 420));
    const isl: Rect = .{
        .x = @round(canvas.x + (canvas.w - iw) / 2),
        .y = canvas.y + 26,
        .w = iw,
        .h = island_h,
    };
    st.island = ui.toWindow(isl);
    island(ui, isl, st.draft);
    // The area of the left end: a press adds a point.
    const zone: Rect = .{
        .x = isl.x - 12,
        .y = isl.y - 12,
        .w = bar_shape.max_depth * island_h + 24,
        .h = island_h + 24,
    };
    ui.box(0, zone, 8, theme.alpha(theme.text_primary, 0.05));
    ui.hit(zone, id_zone);
    handles(ui, isl, st);
    for (st.draft.slice(), 0..) |pt, i| {
        const c = toBoard(isl, pt);
        const on = i == st.sel;
        const id = id_point + @as(u32, @intCast(i));
        _ = ui.button(id, .{ .x = c[0] - 11, .y = c[1] - 11, .w = 22, .h = 22 }, 11);
        const rad: f32 = if (on) 6 else 5;
        const dot: Rect = .{ .x = c[0] - rad, .y = c[1] - rad, .w = 2 * rad, .h = 2 * rad };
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
    const seg_row: Rect = .{ .x = r.x, .y = canvas.y + canvas.h + 8, .w = r.w, .h = 34 };
    const seg_text = i18n.t("settings.bar.segment");
    ui.label(seg_row, seg_text, theme.body, theme.text_primary, .medium, .start);
    const kinds = [_][]const u8{
        i18n.t("settings.bar.seg_line"),
        i18n.t("settings.bar.seg_arc"),
        i18n.t("settings.bar.seg_quad"),
        i18n.t("settings.bar.seg_cubic"),
    };
    const kind = st.draft.segs[st.seg].kind;
    widgets.segmented(ui, id_kind, seg_row, &kinds, @intFromEnum(kind));
    const row: Rect = .{ .x = r.x, .y = seg_row.y + 34, .w = r.w, .h = 34 };
    const end_text = i18n.t("settings.bar.end");
    ui.label(row, end_text, theme.body, theme.text_primary, .medium, .start);
    const labels = [_][]const u8{
        i18n.t("settings.bar.end_mirror"),
        i18n.t("settings.bar.end_rotate"),
        i18n.t("settings.bar.end_shift"),
    };
    widgets.segmented(ui, id_end, row, &labels, @intFromEnum(st.draft.end));
}

/// The board position of a profile point (units of the shape height).
fn toBoard(isl: Rect, pt: [2]f32) [2]f32 {
    return .{ isl.x + pt[0] * island_h, isl.y + pt[1] * island_h };
}

/// The shape of the profile p in isl: rows of boxes and an outline of
/// turned boxes. Boxes use no space in the path atlas, so a long drag does
/// not fill the atlas with one path for each position.
fn island(ui: *Ui, isl: Rect, p: bar_shape.Profile) void {
    const saved = bar_shape.custom;
    bar_shape.custom = p;
    defer bar_shape.custom = saved;
    const fill = theme.alpha(theme.accent, 0.16);
    var y: f32 = 0;
    while (y < isl.h) : (y += 1) {
        const l = bar_shape.edgeX(.custom, .left, isl.h, y + 0.5);
        const rt = bar_shape.edgeX(.custom, .right, isl.h, y + 0.5);
        ui.box(0, .{ .x = isl.x + l, .y = isl.y + y, .w = isl.w - rt - l, .h = 1 }, 0, fill);
    }
    var buf: [bar_shape.max_poly][2]f32 = undefined;
    const pts = bar_shape.corners(&buf, .custom, isl);
    for (pts, 0..) |from, i| line(ui, from, pts[(i + 1) % pts.len], theme.accent);
}

/// The handles of the segments. A line or an arc has one handle at its
/// middle. A quadratic curve has one control point, a cubic curve has two.
/// Thin lines join a control point to its end of the segment.
fn handles(ui: *Ui, isl: Rect, st: *const State) void {
    const d = &st.draft;
    const guide = theme.alpha(theme.accent, 0.45);
    for (0..d.n - 1) |i| {
        const s = d.segs[i];
        const on = i == st.seg;
        const id = id_handle + 2 * @as(u32, @intCast(i));
        const a = toBoard(isl, d.pts[i]);
        const b = toBoard(isl, d.pts[i + 1]);
        switch (s.kind) {
            .line, .arc => handle(ui, id, toBoard(isl, d.point(i, 0.5)), on),
            .quad => {
                const c = toBoard(isl, s.c1);
                line(ui, a, c, guide);
                line(ui, c, b, guide);
                handle(ui, id, c, on);
            },
            .cubic => {
                const c1 = toBoard(isl, s.c1);
                const c2 = toBoard(isl, s.c2);
                line(ui, a, c1, guide);
                line(ui, c2, b, guide);
                handle(ui, id, c1, on);
                handle(ui, id + 1, c2, on);
            },
        }
    }
}

/// A small square handle at c. The points are round, so the two differ.
fn handle(ui: *Ui, id: u32, c: [2]f32, on: bool) void {
    _ = ui.button(id, .{ .x = c[0] - 9, .y = c[1] - 9, .w = 18, .h = 18 }, 3);
    const box: Rect = .{ .x = c[0] - 4, .y = c[1] - 4, .w = 8, .h = 8 };
    ui.boxEdge(0, box, 1.5, if (on) theme.accent else theme.card, theme.accent);
}

fn line(ui: *Ui, from: [2]f32, to: [2]f32, color: Color) void {
    const dx = to[0] - from[0];
    const dy = to[1] - from[1];
    const len = @sqrt(dx * dx + dy * dy);
    if (len < 0.5) return;
    // Local x runs along the segment.
    const turn = [6]f32{ dx / len, dy / len, -dy / len, dx / len, from[0], from[1] };
    ui.push(0, .{ .transform = turn });
    ui.box(0, .{ .x = 0, .y = -0.75, .w = len, .h = 1.5 }, 0, color);
    ui.pop();
}

fn snap(v: f32) f32 {
    return @round(v * 50) / 50;
}

/// The profile point at the window position at.
fn pointAt(st: *const State, at: [2]f32) [2]f32 {
    const x = (at[0] - st.island.x) / st.island.h;
    const y = (at[1] - st.island.y) / st.island.h;
    return .{
        snap(std.math.clamp(x, 0, bar_shape.max_depth)),
        snap(std.math.clamp(y, 0, 1)),
    };
}

/// A press on a point or a handle starts a drag. A press on the left end adds
/// a point and drags it. Returns true when the board used the press.
pub fn press(a: *App, id: u32, at: [2]f32) bool {
    const st = &a.shape_board;
    const d = &st.draft;
    if (id >= id_point and id < id_point + bar_shape.max_profile) {
        const i: u8 = @intCast(id - id_point);
        if (i >= d.n) return false;
        st.sel = i;
        st.seg = @min(i, d.n - 2);
        st.drag = .{ .what = .point, .i = i };
        st.moved = false;
        return true;
    }
    if (id >= id_handle and id < id_handle + 2 * bar_shape.max_profile) {
        const i: u8 = @intCast((id - id_handle) / 2);
        if (i + 1 >= d.n) return false;
        const second = (id - id_handle) % 2 == 1;
        st.seg = i;
        st.drag = .{ .i = i, .what = switch (d.segs[i].kind) {
            .line, .arc => .bend,
            .quad => .c1,
            .cubic => if (second) .c2 else .c1,
        } };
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
    d.insert(j, pt);
    st.sel = j;
    st.seg = @min(j, d.n - 2);
    st.drag = .{ .what = .point, .i = j };
    st.moved = true;
    return true;
}

/// Moves the dragged point or handle. The first and the last point stay on
/// their edge.
pub fn move(a: *App, at: [2]f32) bool {
    const st = &a.shape_board;
    const g = st.drag orelse return false;
    const d = &st.draft;
    const pt = pointAt(st, at);
    const old_pt = d.pts[g.i];
    const old_seg = d.segs[g.i];
    switch (g.what) {
        .point => movePoint(d, g.i, pt),
        .bend => d.bendTo(g.i, pt),
        .c1 => d.segs[g.i].c1 = pt,
        .c2 => d.segs[g.i].c2 = pt,
    }
    const same = std.meta.eql(old_pt, d.pts[g.i]) and std.meta.eql(old_seg, d.segs[g.i]);
    if (!same) st.moved = true;
    return true;
}

fn movePoint(d: *bar_shape.Profile, i: u8, at: [2]f32) void {
    var pt = at;
    if (i == 0) {
        pt[1] = 0;
    } else if (i + 1 == d.n) {
        pt[1] = 1;
    } else {
        const lo = d.pts[i - 1][1] + gap;
        const hi = d.pts[i + 1][1] - gap;
        pt[1] = if (lo <= hi) std.math.clamp(pt[1], lo, hi) else d.pts[i][1];
    }
    d.pts[i] = pt;
    if (i > 0) fitArc(d, i - 1);
    if (i + 1 < d.n) fitArc(d, i);
}

/// Keeps the bulge of an arc at most half the chord (a half circle).
fn fitArc(d: *bar_shape.Profile, s: usize) void {
    const a = d.pts[s];
    const b = d.pts[s + 1];
    const half = 0.5 * std.math.hypot(b[0] - a[0], b[1] - a[1]);
    d.segs[s].bulge = std.math.clamp(d.segs[s].bulge, -half, half);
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

/// Handles the right end choice, the segment kind, "Remove point" and
/// "Edit SVG file".
pub fn click(a: *App, id: u32) bool {
    const st = &a.shape_board;
    const d = &st.draft;
    if (id >= id_end and id < id_end + 3) {
        d.end = @enumFromInt(@as(u8, @intCast(id - id_end)));
        commit(a);
        return true;
    }
    if (id >= id_kind and id < id_kind + std.enums.values(svg_path.Kind).len) {
        if (st.seg + 1 >= d.n) return true;
        d.setKind(st.seg, @enumFromInt(@as(u8, @intCast(id - id_kind))));
        commit(a);
        return true;
    }
    if (id == id_svg) {
        openFile(a);
        return true;
    }
    if (id != id_remove) return false;
    if (st.sel == 0 or st.sel + 1 >= d.n) return true;
    d.remove(st.sel);
    st.sel = 0;
    st.seg = @min(st.seg, d.n - 2);
    commit(a);
    return true;
}

/// Writes the draft to bar-shape.svg beside shell.toml and opens the file
/// with xdg-open. The shell reads the file again when it changes.
fn openFile(a: *App) void {
    const dir = std.fs.path.dirname(a.model.path) orelse return;
    if (!files.makePath(dir)) return;
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ dir, svg_path.file_name }) catch
        return;
    var buf: [4096]u8 = undefined;
    const doc = svg_path.document(&buf, &a.shape_board.draft);
    if (doc.len == 0 or !files.writeAtomic(path, doc)) return;
    _ = proc.launch(&.{ "xdg-open", path });
}

/// Writes the draft to the configuration and selects the custom style.
fn commit(a: *App) void {
    const d = &a.shape_board.draft;
    // The bounding box starts at the outermost point.
    var min_x: f32 = bar_shape.max_depth;
    var flat_buf: [svg_path.max_flat][2]f32 = undefined;
    for (d.flat(&flat_buf)) |pt| min_x = @min(min_x, pt[0]);
    for (d.pts[0..d.n]) |*pt| pt[0] -= min_x;
    for (d.segs[0 .. d.n - 1]) |*s| {
        s.c1[0] = @max(0, s.c1[0] - min_x);
        s.c2[0] = @max(0, s.c2[0] - min_x);
    }
    var buf: [svg_path.max_text]u8 = undefined;
    const text = bar_shape.formatProfile(&buf, d);
    const m = &a.model;
    if (!std.mem.eql(u8, text, m.cfg.bar.custom_shape.slice())) {
        m.setString("bar", "custom_shape", text);
    }
    if (m.cfg.bar.custom_end != d.end) m.setChoice("bar", "custom_end", @tagName(d.end));
    if (m.cfg.barStyle() != .custom) m.setChoice("bar", "style", "custom");
}
