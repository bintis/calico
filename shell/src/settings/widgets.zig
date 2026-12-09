// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Form parts of the settings program on the shell Ui (design 5.4–5.6):
//! page title, section captions, cards (r-m 12) with rows of a label, an
//! optional second line and a control at the right end; segmented choices,
//! pill buttons, switches and sliders.
const std = @import("std");
const zui = @import("zui");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const vlist = @import("../ui/vlist.zig");
const Ui = ui_mod.Ui;
pub const Rect = ui_mod.Rect;

pub const row_h: f32 = 56;
pub const pad: f32 = 16;

pub const VirtualRows = struct {
    x: f32,
    w: f32,
    base_y: f32,
    row_h: f32,
    total: usize,
    first: usize,
    end: usize,

    pub fn rowRect(vr: VirtualRows, ui: *Ui, idx: usize) Rect {
        const y = vr.base_y + @as(f32, @floatFromInt(idx)) * vr.row_h;
        if (idx > 0) ui.separator(.{ .x = vr.x + pad, .y = y, .w = vr.w - 2 * pad, .h = 1 });
        return .{ .x = vr.x + pad, .y = y, .w = vr.w - 2 * pad, .h = vr.row_h };
    }
};

pub const VirtualGrid = struct {
    geom: vlist.Geometry,
    origin_x: f32,
    origin_y: f32,
    first: usize,
    end: usize,

    pub fn itemRect(vg: VirtualGrid, idx: usize) Rect {
        return vg.geom.itemRect(vg.origin_x, vg.origin_y, @intCast(idx));
    }
};

pub const Form = struct {
    ui: *Ui,
    x: f32,
    w: f32,
    y: f32,
    /// Virtual viewport bounds in form coordinates (default covers all rows).
    view_top: f32 = -1e9,
    view_bot: f32 = 1e9,
    /// Optional variable-height Fenwick cache owned by the host window.
    vheights: ?*vlist.HeightCache = null,
    /// Rows drawn in the open card (a separator goes above every row but the first).
    row_i: usize = 0,
    /// Cards opened so far (a stable tag for the glass light of each card).
    card_i: u32 = 0,

    pub fn inView(f: *const Form, y: f32, h: f32) bool {
        return y + h > f.view_top and y < f.view_bot;
    }

    pub fn virtualRows(f: *Form, total: usize, rh: f32, overscan: u64) VirtualRows {
        const base_y = f.y;
        const g = vlist.geometry(.{ .total = @intCast(total) }, .{ .main = rh });
        const span = vlist.visibleOverscan(g, f.view_top - base_y, f.view_bot - base_y, overscan);
        f.y += @as(f32, @floatFromInt(total)) * rh;
        f.row_i += total;
        return .{
            .x = f.x,
            .w = f.w,
            .base_y = base_y,
            .row_h = rh,
            .total = total,
            .first = span[0],
            .end = span[1],
        };
    }

    pub fn virtualGrid(
        f: *const Form,
        origin_x: f32,
        origin_y: f32,
        room_w: f32,
        total: usize,
        cell_w: f32,
        cell_h: f32,
        gap: f32,
        per_row: u32,
    ) VirtualGrid {
        const g = vlist.geometry(
            .{ .total = @intCast(total), .per_row = per_row },
            .{
                .gap = .{ gap, gap },
                .main = cell_h,
                .cross = cell_w,
                .room = room_w,
                .wrap = true,
                .grow = true,
            },
        );
        const span = vlist.visibleOverscan(g, f.view_top - origin_y, f.view_bot - origin_y, 1);
        return .{
            .geom = g,
            .origin_x = origin_x,
            .origin_y = origin_y,
            .first = span[0],
            .end = span[1],
        };
    }

    pub fn heading(f: *Form, value: []const u8) void {
        if (f.inView(f.y, 28)) {
            const r: Rect = .{ .x = f.x, .y = f.y, .w = f.w, .h = 28 };
            f.ui.label(r, value, theme.title1, theme.text_primary, .bold, .start);
        }
        f.y += 28 + 20;
    }

    pub fn section(f: *Form, value: []const u8) void {
        if (f.inView(f.y, 24)) {
            const cute = theme.isCute();
            if (cute) {
                const bar: Rect = .{ .x = f.x + 4, .y = f.y + 2, .w = 4, .h = 12 };
                f.ui.box(0, bar, 2, theme.accent);
            }
            const dx: f32 = if (cute) 13 else 4;
            const lr: Rect = .{ .x = f.x + dx, .y = f.y, .w = f.w - dx - 4, .h = 16 };
            f.ui.label(lr, value, theme.footnote, theme.text_secondary, .medium, .start);
        }
        f.y += 24;
    }

    /// A section caption with a pill button at the right end.
    pub fn sectionButton(f: *Form, value: []const u8, id: u32, button_label: []const u8) void {
        if (f.inView(f.y, 28)) {
            const lr: Rect = .{ .x = f.x + 4, .y = f.y + 6, .w = f.w - 8, .h = 16 };
            f.ui.label(lr, value, theme.footnote, theme.text_secondary, .medium, .start);
            _ = pill(f.ui, id, .{ .x = f.x, .y = f.y, .w = f.w, .h = 28 }, button_label, false);
        }
        f.y += 28 + 8;
    }

    /// Open a card of rows (heights in logical pixels).
    pub fn card(f: *Form, height: f32) Rect {
        const r: Rect = .{ .x = f.x, .y = f.y, .w = f.w, .h = height };
        if (f.inView(r.y, r.h)) f.ui.settingsCard(r, theme.r_m, f.card_i);
        f.card_i += 1;
        f.row_i = 0;
        return r;
    }

    /// One row of the open card. Returns the rectangle for the control
    /// (right part of the row).
    pub fn row(f: *Form, label: []const u8, sub: []const u8) Rect {
        return f.rowH(label, sub, row_h);
    }

    pub fn rowH(f: *Form, label: []const u8, sub: []const u8, h: f32) Rect {
        return f.rowFull(label, sub, h, 0, 0);
    }

    /// A row whose labels keep reserve pixels free at the right end
    /// (for a button, stepper, or wide control).
    pub fn rowR(f: *Form, label: []const u8, sub: []const u8, reserve: f32) Rect {
        return f.rowFull(label, sub, row_h, 0, reserve);
    }

    pub fn rowInsetR(
        f: *Form, left_inset: f32, label: []const u8, sub: []const u8, reserve: f32,
    ) Rect {
        return f.rowFull(label, sub, row_h, left_inset, reserve);
    }

    /// Convenience row with a dynamically sized right-aligned stepper that never
    /// collides with the title or subtitle.
    pub fn stepperRow(f: *Form, label: []const u8, sub: []const u8, minus_id: u32, plus_id: u32, value: []const u8) void {
        const reserve = stepperTotalWidth(f.ui, value, f.w - 2 * pad);
        const r = f.rowR(label, sub, reserve);
        if (visible(f.ui, r.y, r.h)) stepper(f.ui, minus_id, plus_id, r, value);
    }

    pub fn rowFull(
        f: *Form, label: []const u8, sub: []const u8, h: f32, left_inset: f32, reserve: f32,
    ) Rect {
        const ui = f.ui;
        const y = f.y;
        const show = f.inView(y, h) and visible(ui, y, h);
        if (f.row_i > 0 and show) {
            ui.separator(.{ .x = f.x + pad, .y = y, .w = f.w - 2 * pad, .h = 1 });
        }
        f.row_i += 1;
        f.y += h;
        if (show) {
            drawRowText(
                ui,
                .{ .x = f.x + pad, .y = y, .w = f.w - 2 * pad, .h = h },
                label,
                sub,
                left_inset,
                reserve,
            );
        }
        return .{ .x = f.x + pad, .y = y, .w = f.w - 2 * pad, .h = h };
    }

    pub fn space(f: *Form, h: f32) void {
        f.y += h;
    }

    pub fn toggleRow(f: *Form, id: u32, label: []const u8, sub: []const u8, on: bool) void {
        const r = f.row(label, sub);
        if (f.inView(r.y, r.h)) toggle(f.ui, id, r, on);
    }

    pub fn segRow(f: *Form, b: u32, l: []const u8, s: []const u8, ls: []const []const u8,
        i: ?usize) void {
        const r = f.row(l, s);
        if (f.inView(r.y, r.h)) segmented(f.ui, b, r, ls, i);
    }

    pub fn segRowR(
        f: *Form,
        b: u32,
        l: []const u8,
        s: []const u8,
        res: f32,
        ls: []const []const u8,
        i: ?usize,
    ) void {
        const r = f.rowR(l, s, res);
        if (f.inView(r.y, r.h)) segmented(f.ui, b, r, ls, i);
    }

    pub fn sliderRow(f: *Form, id: u32, l: []const u8, s: []const u8, v: f32, t: []const u8) Rect {
        const r = f.row(l, s);
        return if (f.inView(r.y, r.h)) slider(f.ui, id, r, v, t) else .{};
    }
};

/// Shared row title + optional subtitle text drawer reused by Form rows
/// and virtualized list rows.
pub fn drawRowText(
    ui: *Ui,
    r: Rect,
    label: []const u8,
    sub: []const u8,
    left_inset: f32,
    reserve: f32,
) void {
    const avail = r.w - left_inset;
    const title_w = if (reserve > 0) @max(@as(f32, 72), avail - reserve - 8) else avail * 0.52;
    const sub_w = if (reserve > 0) @max(@as(f32, 72), avail - reserve - 8) else avail;
    const tx = r.x + left_inset;
    if (sub.len > 0) {
        ui.fitted(.{
            .x = tx, .y = r.y + r.h / 2 - 19, .w = title_w, .h = 18,
        }, label, theme.body, theme.text_primary, .medium, .start);
        ui.fitted(.{
            .x = tx, .y = r.y + r.h / 2 + 2, .w = sub_w, .h = 16,
        }, sub, theme.footnote, theme.text_secondary, .regular, .start);
    } else {
        ui.fitted(.{
            .x = tx, .y = r.y, .w = title_w, .h = r.h,
        }, label, theme.body, theme.text_primary, .medium, .start);
    }
}

/// True when a band of the content is inside the window (rows outside are
/// not drawn).
pub fn visible(ui: *const Ui, y: f32, h: f32) bool {
    const wr = ui.toWindow(.{ .y = y, .h = h });
    return wr.y + wr.h > -8 and wr.y < ui.height + 8;
}

fn rightBox(r: Rect, w: f32, h: f32) Rect {
    return .{ .x = r.x + r.w - w, .y = r.y + (r.h - h) / 2, .w = w, .h = h };
}

pub fn toggle(ui: *Ui, id: u32, r: Rect, on: bool) void {
    ui.toggle(id, rightBox(r, 44, 28), on);
}

/// A pill button at the right end of r. Returns its rectangle.
pub fn pill(ui: *Ui, id: u32, r: Rect, label: []const u8, primary: bool) Rect {
    const b = rightBox(r, ui.textWidth(label, theme.body, .medium) + 28, 28);
    const rad = theme.controlRadius(b.h);
    const bg_tag = id | 0x4000_0000;
    if (primary) {
        ui.box(bg_tag, b, rad, theme.primary_btn);
    } else if (theme.is_liquid) {
        const lbg = theme.alpha(theme.rim_top, if (theme.is_light) 0.44 else 0.10);
        ui.boxEdge(bg_tag, b, rad, lbg, theme.outline);
        ui.ring(b, rad, 1, &.{
            .{ .color = theme.alpha(theme.rim_top, 0.55), .position = 0 },
            .{ .color = theme.alpha(theme.rim_bottom, 0.15), .position = 1 },
        });
    } else {
        ui.boxEdge(bg_tag, b, rad, theme.card_hover, theme.outline);
    }
    _ = ui.button(id, b, rad);
    const ink = if (primary) theme.on_primary_btn else theme.text_primary;
    ui.label(b, label, theme.body, ink, .medium, .center);
    return b;
}

/// Compact selectable chip drawn directly at rect b (theme-aware, soft accent tint + border).
pub fn chip(ui: *Ui, id: u32, b: Rect, label: []const u8, selected: bool) void {
    const rad = theme.controlRadius(b.h);
    const a_bg: f32 = if (theme.is_light) 0.16 else 0.24;
    const a_ed: f32 = if (theme.is_liquid) 0.55 else if (theme.is_light) 0.72 else 0.80;
    const sel_bg = if (theme.is_liquid)
        theme.rgb(0xFFFFFF, if (theme.is_light) 0.60 else 0.13)
    else
        theme.alpha(theme.accent, a_bg);
    const bg = if (selected) sel_bg else theme.card_hover;
    const edge = if (selected) theme.alpha(theme.accent, a_ed) else theme.outline;
    ui.boxEdge(id | 0x4000_0000, b, rad, bg, edge);
    _ = ui.button(id, b, rad);
    const ink = if (selected) theme.text_primary else theme.text_secondary;
    const tr = ui_mod.insetXY(b, 8, 0);
    ui.fitted(tr, label, theme.footnote, ink, if (selected) .medium else .regular, .center);
}

/// Segmented choice at the right end of r: one hit id per segment
/// (base + index). selected null: no segment is marked.
pub fn segmented(ui: *Ui, base: u32, r: Rect, labels: []const []const u8, selected: ?usize) void {
    var widths: [8]f32 = undefined;
    const n = @min(labels.len, widths.len);
    var total: f32 = 6;
    for (labels[0..n], 0..) |l, i| {
        widths[i] = @max(48, ui.textWidth(l, theme.body, .medium) + 24);
        total += widths[i];
    }
    const max_total = @max(@as(f32, 160), r.w * 0.70);
    if (total > max_total and total > 6) {
        const scale = (max_total - 6) / (total - 6);
        total = 6;
        for (0..n) |i| {
            widths[i] = @max(@as(f32, 32), widths[i] * scale);
            total += widths[i];
        }
    }
    segmentTrack(ui, base, rightBox(r, total, 32), widths[0..n], labels[0..n], &.{}, selected);
}

/// Segmented choice that fills r: equal segments, one hit id per segment
/// (base + index). icons: empty, or one icon before each label.
pub fn segmentedFill(
    ui: *Ui,
    base: u32,
    r: Rect,
    labels: []const []const u8,
    icons: []const ui_mod.Icon,
    selected: ?usize,
) void {
    var widths: [8]f32 = undefined;
    const n = @min(labels.len, widths.len);
    if (n == 0) return;
    const each = @floor((r.w - 6) / @as(f32, @floatFromInt(n)));
    for (widths[0..n]) |*w| w.* = each;
    // The rest of the floor division goes to the last segment.
    widths[n - 1] = r.w - 6 - each * @as(f32, @floatFromInt(n - 1));
    segmentTrack(ui, base, r, widths[0..n], labels[0..n], icons, selected);
}

/// The track, the sliding thumb and the labels of a segmented choice in the
/// rectangle track. Segment i is widths[i] wide (3 px inset at each end).
/// A label that does not fit uses the footnote size, then an ellipsis.
/// An icon shows only when the icon and the label fit together.
fn segmentTrack(
    ui: *Ui,
    base: u32,
    track: Rect,
    widths: []const f32,
    labels: []const []const u8,
    icons: []const ui_mod.Icon,
    selected: ?usize,
) void {
    const tx = ui.snap(track.x);
    const ty = ui.snap(track.y);
    const tr = theme.trackRadius(track.h);
    const th_r = theme.controlRadius(track.h - 6);
    const track_fill = if (theme.is_liquid)
        theme.alpha(if (theme.is_light) theme.rgb(0xFFFFFF, 1) else theme.rgb(0, 1), 0.22)
    else if (theme.is_light)
        theme.track
    else
        theme.inner_shadow;
    const thumb_fill = if (theme.is_liquid)
        (if (theme.is_light) theme.rgb(0xFFFFFF, 0.92) else theme.alpha(theme.rim_top, 0.28))
    else if (theme.is_light)
        theme.rgb(0xFFFFFF, 0.94)
    else
        theme.alpha(theme.rim_top, 0.24);
    ui.boxEdge(0, .{ .x = tx, .y = ty, .w = track.w, .h = track.h }, tr, track_fill, theme.outline);
    var rel_x: f32 = 3;
    for (labels, widths, 0..) |l, sw, i| {
        const seg: Rect = .{ .x = tx + rel_x, .y = ty + 3, .w = sw, .h = track.h - 6 };
        const id = base + @as(u32, @intCast(i));
        const on = selected != null and selected.? == i;
        if (on) {
            const local: Rect = .{ .x = rel_x, .y = 3, .w = sw, .h = track.h - 6 };
            ui.push(0, .{ .transform = .{ 1, 0, 0, 1, tx, ty } });
            ui.glideShadow(base | 0x0200_0000, local, th_r, theme.inner_shadow, 4, 1);
            ui.glide(base | 0x0100_0000, local, th_r, thumb_fill);
            if (theme.is_liquid) ui.ring(local, th_r, 1, &.{
                .{ .color = theme.alpha(theme.rim_top, 0.65), .position = 0 },
                .{ .color = theme.alpha(theme.rim_top, 0.10), .position = 1 },
            });
            ui.pop();
        } else {
            ui.box(id | 0x4000_0000, seg, th_r, if (ui.hover == id) theme.hover else theme.clear);
        }
        ui.hit(seg, id);
        const col = if (on) theme.text_primary else theme.text_secondary;
        const weight: ui_mod.Weight = if (on) .bold else .medium;
        const room = seg.w - 8;
        const fits = ui.textWidth(l, theme.body, weight) <= room;
        const size = if (fits) theme.body else theme.footnote;
        const text_w = @min(room, ui.textWidth(l, size, weight));
        const icon_w: f32 = 14 + 6;
        const with_icon = i < icons.len and text_w + icon_w <= room;
        const content_w = text_w + if (with_icon) icon_w else 0;
        const cx = ui.snap(seg.x + (seg.w - content_w) / 2);
        if (with_icon) {
            const ic: Rect = .{ .x = cx, .y = seg.y + (seg.h - 14) / 2, .w = 14, .h = 14 };
            ui.icon(ic, icons[i], if (on) theme.accent else theme.text_secondary);
        }
        const lx = cx + if (with_icon) icon_w else 0;
        const lr: Rect = .{ .x = lx, .y = seg.y, .w = text_w + 1, .h = seg.h };
        ui.fitted(lr, l, size, col, weight, .start);
        rel_x += sw;
    }
}

/// Slider with the value text at its right, at the right end of r.
/// Returns the track rectangle (for dragging).
pub fn slider(ui: *Ui, id: u32, r: Rect, value: f32, text: []const u8) Rect {
    const value_w: f32 = 64;
    const track_w = @min(@as(f32, 200), @max(@as(f32, 110), r.w * 0.36));
    const s = rightBox(.{ .x = r.x, .y = r.y, .w = r.w - value_w, .h = r.h }, track_w, 24);
    ui.slider(id, s, value);
    ui.label(.{ .x = r.x + r.w - value_w + 10, .y = r.y, .w = value_w - 10, .h = r.h }, text, theme.body, theme.text_secondary, .medium, .end);
    return ui.toWindow(s);
}

/// A text value at the right end of r.
pub fn valueText(ui: *Ui, r: Rect, text: []const u8) void {
    ui.fitted(.{ .x = r.x + r.w * 0.45, .y = r.y, .w = r.w * 0.55, .h = r.h }, text, theme.body, theme.text_secondary, .regular, .end);
}

/// Editable single-line text field at the right end of r. Returns its box rect.
pub fn textField(
    ui: *Ui,
    id: u32,
    r: Rect,
    w: f32,
    value: []const u8,
    placeholder: []const u8,
    focused: bool,
    preedit: []const u8,
    masked: bool,
) Rect {
    const box = rightBox(r, @min(w, r.w * 0.58), 32);
    return textFieldIn(ui, id, box, value, placeholder, focused, preedit, masked);
}

/// Editable single-line text field drawn directly inside `box`. Returns its window rect.
pub fn textFieldIn(
    ui: *Ui,
    id: u32,
    box: Rect,
    value: []const u8,
    placeholder: []const u8,
    focused: bool,
    preedit: []const u8,
    masked: bool,
) Rect {
    const rad = theme.controlRadius(box.h);
    const fill = if (theme.is_light) theme.rgb(0xFFFFFF, 0.88) else theme.inner_shadow;
    const hov_edge = theme.alpha(theme.text_primary, 0.28);
    const edge = if (focused) theme.accent else if (ui.hover == id) hov_edge else theme.outline;
    ui.boxEdge(id | 0x8000_0000, box, rad, fill, edge);
    ui.hit(box, id);
    const inner = ui_mod.insetXY(box, 10, 0);
    if (value.len == 0 and preedit.len == 0 and !focused) {
        ui.fitted(inner, placeholder, theme.body, theme.text_tertiary, .regular, .start);
        return ui.toWindow(box);
    }
    var mask_buf: [96]u8 = undefined;
    var shown: []const u8 = value;
    if (masked and value.len > 0) {
        var n: usize = 0;
        var it = (std.unicode.Utf8View.init(value) catch std.unicode.Utf8View.initUnchecked("")).iterator();
        while (it.nextCodepoint() != null and n + 3 <= mask_buf.len) {
            @memcpy(mask_buf[n..][0..3], "•");
            n += 3;
        }
        shown = mask_buf[0..n];
    }
    const full = if (focused and preedit.len > 0) ui.fmt("{s}{s}", .{ shown, preedit }) else shown;
    ui.fitted(inner, full, theme.body, theme.text_primary, .regular, .start);
    if (focused) {
        const tw = @min(inner.w - 2, ui.textWidth(full, theme.body, .regular));
        ui.box(0, .{ .x = inner.x + tw + 1, .y = inner.y + (inner.h - 16) / 2, .w = 1.5, .h = 16 }, 0.75, theme.accent);
    }
    return ui.toWindow(box);
}

/// 6 circular accent-color swatches at the right end of r (ids base + 0..5).
pub fn swatches(ui: *Ui, base: u32, r: Rect, selected: usize) void {
    const presets = std.enums.values(theme.AccentPreset);
    const step: f32 = 30;
    const total = @as(f32, @floatFromInt(presets.len)) * step - 6;
    const start_x = r.x + r.w - total;
    const cy = r.y + r.h / 2;
    const outer_r: f32 = if (theme.shape == .rect) 0 else 12;
    const dot_r: f32 = if (theme.shape == .rect) 0 else 9;
    for (presets, 0..) |preset, i| {
        const id = base + @as(u32, @intCast(i));
        const x = start_x + @as(f32, @floatFromInt(i)) * step;
        const outer: Rect = .{ .x = x, .y = cy - 12, .w = 24, .h = 24 };
        if (i == selected) {
            ui.glide(base | 0x0100_0000, outer, outer_r, theme.alpha(theme.text_primary, 0.22));
            ui.boxEdge(base | 0x0200_0000, outer, outer_r, theme.clear, theme.text_primary);
        } else {
            const hov_e = if (ui.hover == id) theme.text_secondary else theme.clear;
            ui.boxEdge(id | 0x4000_0000, outer, outer_r, theme.clear, hov_e);
        }
        const dot: Rect = .{ .x = x + 3, .y = cy - 9, .w = 18, .h = 18 };
        ui.box(0, dot, dot_r, theme.rgb(theme.accentHex(preset), 1));
        ui.hit(outer, id);
    }
}

/// Dynamic value width for stepper controls so long labels (e.g. GPU PCI strings)
/// never overflow the -/+ buttons or right card border.
pub fn stepperValueWidth(ui: *Ui, text: []const u8, row_w: f32) f32 {
    const tw = ui.textWidth(text, theme.body, .medium);
    return std.math.clamp(tw + 20, 68, @min(@as(f32, 260), row_w * 0.52));
}

pub fn stepperTotalWidth(ui: *Ui, text: []const u8, row_w: f32) f32 {
    return stepperValueWidth(ui, text, row_w) + 56 + 12;
}

/// - / value / + stepper at the right end of r.
pub fn stepper(ui: *Ui, minus_id: u32, plus_id: u32, r: Rect, text: []const u8) void {
    const val_w = stepperValueWidth(ui, text, r.w);
    const plus_r = rightBox(r, 28, 28);
    const val_r: Rect = .{ .x = plus_r.x - val_w, .y = r.y, .w = val_w, .h = r.h };
    const minus_r: Rect = .{ .x = val_r.x - 28, .y = plus_r.y, .w = 28, .h = 28 };
    const rad = theme.controlRadius(28);
    ui.boxEdge(minus_id | 0x4000_0000, minus_r, rad, theme.card_hover, theme.outline);
    _ = ui.button(minus_id, minus_r, rad);
    ui.icon(ui_mod.centered(minus_r, 14, 14), .minus, theme.text_primary);
    const vr: Rect = .{ .x = val_r.x + 6, .y = r.y, .w = @max(12, val_w - 12), .h = r.h };
    ui.fitted(vr, text, theme.body, theme.text_secondary, .medium, .center);
    ui.boxEdge(plus_id | 0x4000_0000, plus_r, rad, theme.card_hover, theme.outline);
    _ = ui.button(plus_id, plus_r, rad);
    ui.icon(ui_mod.centered(plus_r, 14, 14), .plus, theme.text_primary);
}