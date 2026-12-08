// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! COSMIC DE-inspired Color Palette & interactive 2D HSV/RGB color picker
//! shared by Settings -> Appearance (theme builder) and Settings -> Desktop
//! (solid-color wallpaper). Uses zui native GPU linear gradients (0 CPU raster).
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const zui = @import("zui");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const ui_mod = @import("../ui/ui.zig");
const widgets = @import("widgets.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const id_bg_quick: u32 = 0x900;
pub const id_bg_toggle: u32 = 0x908;
pub const id_desk_quick: u32 = 0x910;
pub const id_desk_toggle: u32 = 0x918;
pub const id_swatch_grid: u32 = 0x920;
pub const id_target: u32 = 0x940;
pub const id_auto_shade: u32 = 0x948;
pub const id_sv_box: u32 = 0x950;
pub const id_hue_bar: u32 = 0x951;
pub const id_rgb_r: u32 = 0x952;
pub const id_rgb_g: u32 = 0x953;
pub const id_rgb_b: u32 = 0x954;
pub const id_accent_custom: u32 = 0x958;

pub const picker_h: f32 = 256;

pub const ColorTarget = enum(u8) { bg, accent, card, text };
/// The labels of the color targets, in the order of ColorTarget.
fn targetLabels() [4][]const u8 {
    return .{
        i18n.t("system.color.target_bg"),
        i18n.t("system.color.target_accent"),
        i18n.t("system.color.target_card"),
        i18n.t("system.color.target_text"),
    };
}

pub const DragMode = enum(u8) { none, sv, hue, r, g, b };

pub const Hsv = struct { h: f32, s: f32, v: f32 };

/// 16 curated COSMIC / Dracula / Catppuccin palette swatches (#BD93F9 first).
pub const cosmic_swatches = [_]u24{
    0xBD93F9, 0xCBA6F7, 0xFF79C6, 0xEA7A8A,
    0xFFB86C, 0xF1FA8C, 0x50FA7B, 0x8BE9FD,
    0x6CB4EE, 0x8B8DF8, 0x101116, 0x1B1B22,
    0x1E1E2E, 0x282A36, 0xE2E8F0, 0xF6F2EB,
};

/// 6 quick background swatches shown inline on the main Appearance & Desktop cards.
pub const bg_quick_swatches = [_]u24{
    0x101116, 0x1B1B22, 0x1E1E2E, 0x282A36, 0xBD93F9, 0xF6F2EB,
};

pub fn rgbToHsv(hex: u24) Hsv {
    const r: f32 = @as(f32, @floatFromInt((hex >> 16) & 0xff)) / 255.0;
    const g: f32 = @as(f32, @floatFromInt((hex >> 8) & 0xff)) / 255.0;
    const b: f32 = @as(f32, @floatFromInt(hex & 0xff)) / 255.0;
    const mx = @max(r, @max(g, b));
    const mn = @min(r, @min(g, b));
    const d = mx - mn;
    var h: f32 = 0;
    if (d > 1e-6) {
        if (mx == r) {
            h = 60.0 * @mod((g - b) / d, 6.0);
        } else if (mx == g) {
            h = 60.0 * (((b - r) / d) + 2.0);
        } else {
            h = 60.0 * (((r - g) / d) + 4.0);
        }
        if (h < 0) h += 360.0;
    }
    const s: f32 = if (mx > 1e-6) d / mx else 0;
    return .{ .h = h, .s = s, .v = mx };
}

pub fn hsvToRgb(h_in: f32, s_in: f32, v_in: f32) u24 {
    const h = @mod(h_in, 360.0);
    const s = std.math.clamp(s_in, 0.0, 1.0);
    const v = std.math.clamp(v_in, 0.0, 1.0);
    const c = v * s;
    const hp = h / 60.0;
    const x = c * (1.0 - @abs(@mod(hp, 2.0) - 1.0));
    const m = v - c;
    var r1: f32 = 0;
    var g1: f32 = 0;
    var b1: f32 = 0;
    if (hp < 1.0) {
        r1 = c;
        g1 = x;
    } else if (hp < 2.0) {
        r1 = x;
        g1 = c;
    } else if (hp < 3.0) {
        g1 = c;
        b1 = x;
    } else if (hp < 4.0) {
        g1 = x;
        b1 = c;
    } else if (hp < 5.0) {
        r1 = x;
        b1 = c;
    } else {
        r1 = c;
        b1 = x;
    }
    const rb: u24 = @intFromFloat(@round(std.math.clamp(r1 + m, 0, 1) * 255.0));
    const gb: u24 = @intFromFloat(@round(std.math.clamp(g1 + m, 0, 1) * 255.0));
    const bb: u24 = @intFromFloat(@round(std.math.clamp(b1 + m, 0, 1) * 255.0));
    return (rb << 16) | (gb << 8) | bb;
}

pub const PickerState = struct {
    open_appearance: bool = false,
    open_desktop: bool = false,
    target: ColorTarget = .bg,
    hsv: Hsv = .{ .h = 265.0, .s = 0.41, .v = 0.98 },
    synced_hex: u24 = 0xBD93F9,
    drag_mode: DragMode = .none,
    drag_for_desktop: bool = false,
    preview_hex: u24 = 0xBD93F9,
    desktop_hex: u24 = 0xBD93F9,
    desktop_is_solid: bool = false,
    sv_rect: Rect = .{},
    hue_rect: Rect = .{},
    rgb_rects: [3]Rect = @splat(.{}),

    pub fn syncHex(st: *PickerState, hex: u24) void {
        if (st.drag_mode != .none) return;
        if (hex == st.synced_hex) return;
        const cur = hsvToRgb(st.hsv.h, st.hsv.s, st.hsv.v);
        st.synced_hex = hex;
        st.preview_hex = hex;
        if (cur == hex) return;
        const next = rgbToHsv(hex);
        const keep_h = next.s < 0.01 or next.v < 0.01;
        st.hsv = .{
            .h = if (keep_h) st.hsv.h else next.h,
            .s = next.s,
            .v = next.v,
        };
    }

    pub fn activeHex(st: *const PickerState, fallback: u24) u24 {
        return if (st.drag_mode != .none) st.preview_hex else fallback;
    }

    pub fn beginDrag(
        st: *PickerState,
        id: u32,
        at: [2]f32,
        base_hex: u24,
        for_desktop: bool,
    ) bool {
        const mode: DragMode = switch (id) {
            id_sv_box => .sv,
            id_hue_bar => .hue,
            id_rgb_r => .r,
            id_rgb_g => .g,
            id_rgb_b => .b,
            else => return false,
        };
        st.syncHex(base_hex);
        st.drag_mode = mode;
        st.drag_for_desktop = for_desktop;
        st.preview_hex = base_hex;
        st.updateDrag(at);
        return true;
    }

    pub fn updateDrag(st: *PickerState, at: [2]f32) void {
        switch (st.drag_mode) {
            .none => return,
            .sv => {
                if (st.sv_rect.w <= 1 or st.sv_rect.h <= 1) return;
                const sx = (at[0] - st.sv_rect.x) / st.sv_rect.w;
                const sy = (at[1] - st.sv_rect.y) / st.sv_rect.h;
                st.hsv.s = std.math.clamp(sx, 0.0, 1.0);
                st.hsv.v = std.math.clamp(1.0 - sy, 0.0, 1.0);
                st.preview_hex = hsvToRgb(st.hsv.h, st.hsv.s, st.hsv.v);
            },
            .hue => {
                if (st.hue_rect.w <= 1) return;
                const t = std.math.clamp((at[0] - st.hue_rect.x) / st.hue_rect.w, 0.0, 0.999);
                st.hsv.h = t * 360.0;
                st.preview_hex = hsvToRgb(st.hsv.h, st.hsv.s, st.hsv.v);
            },
            .r, .g, .b => {
                const ch: usize = switch (st.drag_mode) {
                    .r => 0,
                    .g => 1,
                    .b => 2,
                    else => unreachable,
                };
                const tr = st.rgb_rects[ch];
                if (tr.w <= 1) return;
                const t = std.math.clamp((at[0] - tr.x) / tr.w, 0.0, 1.0);
                const val: u24 = @intFromFloat(@round(t * 255.0));
                const shift: u5 = switch (ch) {
                    0 => 16,
                    1 => 8,
                    else => 0,
                };
                const mask: u24 = ~(@as(u24, 0xff) << shift);
                st.preview_hex = (st.preview_hex & mask) | (val << shift);
                const next = rgbToHsv(st.preview_hex);
                st.hsv.s = next.s;
                st.hsv.v = next.v;
                if (next.s >= 0.01 and next.v >= 0.01) st.hsv.h = next.h;
            },
        }
        st.synced_hex = st.preview_hex;
    }

pub const DragResult = struct { hex: u24, for_desktop: bool };

    pub fn endDrag(st: *PickerState) ?DragResult {
        if (st.drag_mode == .none) return null;
        const res: DragResult = .{
            .hex = st.preview_hex,
            .for_desktop = st.drag_for_desktop,
        };
        st.drag_mode = .none;
        st.synced_hex = res.hex;
        return res;
    }
};

/// Draws 6 inline quick swatches + a "palette" chip right-aligned inside row `r`.
pub fn drawQuickBgRow(
    ui: *Ui,
    r: Rect,
    sw_base: u32,
    toggle_id: u32,
    active_hex: u24,
    active_on: bool,
    picker_open: bool,
) void {
    const btn_w: f32 = 76;
    const btn_r: Rect = .{
        .x = r.x + r.w - btn_w, .y = r.y + (r.h - 28) / 2, .w = btn_w, .h = 28,
    };
    widgets.chip(
        ui,
        toggle_id,
        btn_r,
        if (picker_open) i18n.t("system.color.collapse") else i18n.t("system.color.palette"),
        picker_open,
    );
    const step: f32 = 28;
    const total = @as(f32, @floatFromInt(bg_quick_swatches.len)) * step - 4;
    const start_x = btn_r.x - 10 - total;
    const cy = r.y + r.h / 2;
    const outer_r: f32 = if (theme.shape == .rect) 0 else 12;
    const dot_r: f32 = if (theme.shape == .rect) 0 else 9;
    for (bg_quick_swatches, 0..) |hex, i| {
        const id = sw_base + @as(u32, @intCast(i));
        const x = start_x + @as(f32, @floatFromInt(i)) * step;
        const outer: Rect = .{ .x = x, .y = cy - 12, .w = 24, .h = 24 };
        const sel = active_on and active_hex == hex;
        if (sel or ui.hover == id) {
            const ec = if (sel) theme.text_primary else theme.text_secondary;
            ui.boxEdge(0, outer, outer_r, theme.clear, ec);
        }
        const dot: Rect = .{ .x = x + 3, .y = cy - 9, .w = 18, .h = 18 };
        ui.boxEdge(0, dot, dot_r, theme.rgb(hex, 1), theme.outline);
        ui.hit(outer, id);
    }
}

/// Draws the 8 accent preset dots + a "+" custom-accent palette dot.
pub fn drawAccentRow(
    ui: *Ui,
    r: Rect,
    base_id: u32,
    selected: usize,
    is_custom_accent: bool,
    custom_hex: u24,
) void {
    const presets = std.enums.values(theme.AccentPreset);
    const step: f32 = 27;
    const count = presets.len + 1;
    const total = @as(f32, @floatFromInt(count)) * step - 4;
    const start_x = r.x + r.w - total;
    const cy = r.y + r.h / 2;
    const outer_r: f32 = if (theme.shape == .rect) 0 else 12;
    const dot_r: f32 = if (theme.shape == .rect) 0 else 9;
    for (presets, 0..) |preset, i| {
        const id = base_id + @as(u32, @intCast(i));
        const x = start_x + @as(f32, @floatFromInt(i)) * step;
        const outer: Rect = .{ .x = x, .y = cy - 12, .w = 24, .h = 24 };
        const sel = !is_custom_accent and i == selected;
        if (sel or ui.hover == id) {
            const ec = if (sel) theme.text_primary else theme.text_secondary;
            ui.boxEdge(0, outer, outer_r, theme.clear, ec);
        }
        const dot: Rect = .{ .x = x + 3, .y = cy - 9, .w = 18, .h = 18 };
        ui.boxEdge(0, dot, dot_r, theme.rgb(theme.accentHex(preset), 1), theme.outline);
        ui.hit(outer, id);
    }
    const cx = start_x + @as(f32, @floatFromInt(presets.len)) * step;
    const couter: Rect = .{ .x = cx, .y = cy - 12, .w = 24, .h = 24 };
    if (is_custom_accent or ui.hover == id_accent_custom) {
        const ec = if (is_custom_accent) theme.text_primary else theme.text_secondary;
        ui.boxEdge(0, couter, outer_r, theme.clear, ec);
    }
    const cdot: Rect = .{ .x = cx + 3, .y = cy - 9, .w = 18, .h = 18 };
    if (is_custom_accent) {
        ui.boxEdge(0, cdot, dot_r, theme.rgb(custom_hex, 1), theme.outline);
    } else {
        ui.boxEdge(0, cdot, dot_r, theme.card_hover, theme.outline);
    }
    const p_ink = if (is_custom_accent)
        theme.rgb(theme.ensureContrast(0xFFFFFF, custom_hex, 5.0), 1)
    else
        theme.text_primary;
    ui.icon(ui_mod.centered(cdot, 10, 10), .plus, p_ink);
    ui.hit(couter, id_accent_custom);
}

/// Draws the 4 token tabs (background / accent / card / text) with live dots.
pub fn drawTargetTabs(ui: *Ui, r: Rect, cur: ColorTarget, colors: [4]u24) void {
    const gap: f32 = 8;
    const n: f32 = 4;
    const tw = (r.w - gap * (n - 1)) / n;
    const rad = theme.controlRadius(32);
    const dot_r: f32 = if (theme.shape == .rect) 0 else 6;
    for (0..4) |i| {
        const b: Rect = .{
            .x = r.x + @as(f32, @floatFromInt(i)) * (tw + gap),
            .y = r.y + (r.h - 32) / 2,
            .w = tw,
            .h = 32,
        };
        const sel = @intFromEnum(cur) == i;
        const id = id_target + @as(u32, @intCast(i));
        const bg = if (sel)
            theme.alpha(theme.accent, if (theme.is_light) 0.18 else 0.26)
        else
            theme.card_hover;
        const edge = if (sel)
            theme.alpha(theme.accent, 0.80)
        else
            theme.outline;
        ui.boxEdge(0, b, rad, bg, edge);
        _ = ui.button(id, b, rad);
        const dot: Rect = .{ .x = b.x + 10, .y = b.y + 10, .w = 12, .h = 12 };
        ui.boxEdge(0, dot, dot_r, theme.rgb(colors[i], 1), theme.outline);
        const tr: Rect = .{ .x = b.x + 28, .y = b.y, .w = @max(16, b.w - 34), .h = b.h };
        const ink = if (sel) theme.text_primary else theme.text_secondary;
        ui.fitted(tr, targetLabels()[i], theme.footnote, ink, if (sel) .bold else .medium, .start);
    }
}

/// Draws the full COSMIC interactive color picker inside row rect `r` (height `picker_h`).
/// Returns the rectangle for the caller's `#RRGGBB` editable text field.
pub fn drawPicker(ui: *Ui, st: *PickerState, r: Rect, current_hex: u24) Rect {
    st.syncHex(current_hex);
    const hex = st.activeHex(current_hex);
    const pad_y: f32 = 12;
    const rad_s = theme.r_s;

    // 1) Top 16-color COSMIC swatch strip.
    const sw_y = r.y + pad_y;
    const sw_count: f32 = @floatFromInt(cosmic_swatches.len);
    const sw_gap: f32 = 6;
    const sw_w = @min(@as(f32, 32), (r.w - sw_gap * (sw_count - 1)) / sw_count);
    const sw_h: f32 = 24;
    const sw_rad: f32 = if (theme.shape == .rect) 0 else 6;
    for (cosmic_swatches, 0..) |sw_hex, i| {
        const sx = r.x + @as(f32, @floatFromInt(i)) * (sw_w + sw_gap);
        const sr: Rect = .{ .x = sx, .y = sw_y, .w = sw_w, .h = sw_h };
        const id = id_swatch_grid + @as(u32, @intCast(i));
        const sel = hex == sw_hex;
        ui.boxEdge(0, sr, sw_rad, theme.rgb(sw_hex, 1), theme.outline);
        if (sel or ui.hover == id) {
            const ec = if (sel) theme.text_primary else theme.text_secondary;
            ui.scene.item(0, .{ .box = .{
                .rect = ui_mod.inset(sr, -1.5),
                .radii = @splat(if (sw_rad > 0) sw_rad + 1.5 else 0),
                .fill = .{ .color = theme.clear },
                .edge = .{ .color = ec, .width = if (sel) 2 else 1 },
            } });
        }
        ui.hit(sr, id);
    }

    // 2) Left column: 2D Saturation-Value square + Hue rainbow bar.
    const body_y = sw_y + sw_h + 14;
    const left_w = @min(@as(f32, 236), r.w * 0.44);
    const sv_h: f32 = 154;
    const sv_r: Rect = .{ .x = r.x, .y = body_y, .w = left_w, .h = sv_h };
    st.sv_rect = ui.toWindow(sv_r);
    const pure_hue = hsvToRgb(st.hsv.h, 1.0, 1.0);
    const sv_stops_x = [_]zui.Stop{
        .{ .color = theme.rgb(0xFFFFFF, 1), .position = 0 },
        .{ .color = theme.rgb(pure_hue, 1), .position = 1 },
    };
    const sv_stops_y = [_]zui.Stop{
        .{ .color = theme.rgb(0x000000, 0), .position = 0 },
        .{ .color = theme.rgb(0x000000, 1), .position = 1 },
    };
    ui.gradient(sv_r, rad_s, 90, &sv_stops_x);
    ui.gradient(sv_r, rad_s, 180, &sv_stops_y);
    ui.boxEdge(0, sv_r, rad_s, theme.clear, theme.outline);
    ui.hit(sv_r, id_sv_box);
    const kx = sv_r.x + std.math.clamp(st.hsv.s, 0, 1) * sv_r.w;
    const ky = sv_r.y + std.math.clamp(1.0 - st.hsv.v, 0, 1) * sv_r.h;
    drawThumb(ui, kx, ky, hex, 7);

    // Hue rainbow bar (7 stops <= zui's 8-stop GradientRecord limit).
    const hue_r: Rect = .{ .x = r.x, .y = sv_r.y + sv_r.h + 12, .w = left_w, .h = 16 };
    st.hue_rect = ui.toWindow(hue_r);
    const hue_rad = theme.trackRadius(hue_r.h);
    const hue_stops = [_]zui.Stop{
        .{ .color = theme.rgb(0xFF0000, 1), .position = 0.0 / 6.0 },
        .{ .color = theme.rgb(0xFFFF00, 1), .position = 1.0 / 6.0 },
        .{ .color = theme.rgb(0x00FF00, 1), .position = 2.0 / 6.0 },
        .{ .color = theme.rgb(0x00FFFF, 1), .position = 3.0 / 6.0 },
        .{ .color = theme.rgb(0x0000FF, 1), .position = 4.0 / 6.0 },
        .{ .color = theme.rgb(0xFF00FF, 1), .position = 5.0 / 6.0 },
        .{ .color = theme.rgb(0xFF0000, 1), .position = 1.0 },
    };
    ui.gradient(hue_r, hue_rad, 90, &hue_stops);
    ui.boxEdge(0, hue_r, hue_rad, theme.clear, theme.outline);
    ui.hit(hue_r, id_hue_bar);
    const hx = hue_r.x + std.math.clamp(st.hsv.h / 360.0, 0, 1) * hue_r.w;
    drawThumb(ui, hx, hue_r.y + hue_r.h * 0.5, pure_hue, 7);

    // 3) Right column: Live preview swatch + Hex input slot + RGB channel bars.
    const rx = r.x + left_w + 18;
    const rw = @max(140, r.w - left_w - 18);
    const sw_big: Rect = .{ .x = rx, .y = body_y, .w = 48, .h = 48 };
    ui.boxEdge(0, sw_big, rad_s, theme.rgb(hex, 1), theme.outline);

    const r8: u8 = @intCast((hex >> 16) & 0xff);
    const g8: u8 = @intCast((hex >> 8) & 0xff);
    const b8: u8 = @intCast(hex & 0xff);
    const info_r: Rect = .{ .x = rx + 58, .y = body_y + 34, .w = rw - 58, .h = 16 };
    const rgb_txt = ui.fmt("RGB {d}, {d}, {d}", .{ r8, g8, b8 });
    ui.fitted(info_r, rgb_txt, theme.caption, theme.text_secondary, .regular, .start);

    const ch_vals = [3]u8{ r8, g8, b8 };
    const ch_lbls = [3][]const u8{ "R", "G", "B" };
    const ch_ids = [3]u32{ id_rgb_r, id_rgb_g, id_rgb_b };
    const ch_lo = [3]u24{
        hex & 0x00FFFF,
        hex & 0xFF00FF,
        hex & 0xFFFF00,
    };
    const ch_hi = [3]u24{
        hex | 0xFF0000,
        hex | 0x00FF00,
        hex | 0x0000FF,
    };
    for (0..3) |ci| {
        const cy = body_y + 68 + @as(f32, @floatFromInt(ci)) * 40;
        const lr: Rect = .{ .x = rx, .y = cy, .w = 18, .h = 22 };
        ui.label(lr, ch_lbls[ci], theme.footnote, theme.text_secondary, .bold, .start);
        const vr: Rect = .{ .x = rx + rw - 34, .y = cy, .w = 34, .h = 22 };
        const vtxt = ui.fmt("{d}", .{ch_vals[ci]});
        ui.label(vr, vtxt, theme.footnote, theme.text_secondary, .medium, .end);
        const tr: Rect = .{ .x = rx + 22, .y = cy + 5, .w = @max(60, rw - 62), .h = 12 };
        st.rgb_rects[ci] = ui.toWindow(tr);
        const ch_rad = theme.trackRadius(tr.h);
        const stops = [_]zui.Stop{
            .{ .color = theme.rgb(ch_lo[ci], 1), .position = 0 },
            .{ .color = theme.rgb(ch_hi[ci], 1), .position = 1 },
        };
        ui.gradient(tr, ch_rad, 90, &stops);
        ui.boxEdge(0, tr, ch_rad, theme.clear, theme.outline);
        ui.hit(.{ .x = tr.x - 4, .y = cy, .w = tr.w + 8, .h = 22 }, ch_ids[ci]);
        const frac = @as(f32, @floatFromInt(ch_vals[ci])) / 255.0;
        drawThumb(ui, tr.x + frac * tr.w, tr.y + tr.h * 0.5, hex, 6);
    }

    return .{ .x = rx + 58, .y = body_y, .w = rw - 58, .h = 32 };
}

fn drawThumb(ui: *Ui, cx: f32, cy: f32, fill_hex: u24, rad: f32) void {
    const outer: Rect = .{ .x = cx - rad, .y = cy - rad, .w = rad * 2, .h = rad * 2 };
    const inner: Rect = .{
        .x = cx - (rad - 2), .y = cy - (rad - 2), .w = (rad - 2) * 2, .h = (rad - 2) * 2,
    };
    ui.boxEdge(0, outer, rad, theme.rgb(0xFFFFFF, 0.96), theme.rgb(0x000000, 0.45));
    ui.box(0, inner, @max(0, rad - 2), theme.rgb(fill_hex, 1));
}

test "hsv <-> rgb round-trips accurately on COSMIC and Dracula colors" {
    const cases = [_]u24{
        0xBD93F9, 0x000000, 0xFFFFFF, 0xFF0000, 0x00FF00,
        0x0000FF, 0x50FA7B, 0x6CB4EE, 0x101116,
    };
    for (cases) |hex| {
        const hsv = rgbToHsv(hex);
        const back = hsvToRgb(hsv.h, hsv.s, hsv.v);
        const dr = @abs(@as(i32, (hex >> 16) & 0xff) - @as(i32, (back >> 16) & 0xff));
        const dg = @abs(@as(i32, (hex >> 8) & 0xff) - @as(i32, (back >> 8) & 0xff));
        const db = @abs(@as(i32, hex & 0xff) - @as(i32, back & 0xff));
        try std.testing.expect(dr <= 1 and dg <= 1 and db <= 1);
    }
    var st: PickerState = .{};
    st.sv_rect = .{ .x = 0, .y = 0, .w = 200, .h = 100 };
    try std.testing.expect(st.beginDrag(id_sv_box, .{ 200, 0 }, 0xFF0000, false));
    try std.testing.expectEqual(@as(u24, 0xFF0000), st.preview_hex);
    st.updateDrag(.{ 0, 100 });
    try std.testing.expectEqual(@as(u24, 0x000000), st.preview_hex);
    const done = st.endDrag().?;
    try std.testing.expectEqual(@as(u24, 0x000000), done.hex);
}
