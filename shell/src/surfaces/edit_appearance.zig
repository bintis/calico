// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Expanded Appearance controls inside Desktop Edit Mode (calico-edit).
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const config = @import("../core/config.zig");
const live_config = @import("../core/live_config.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const ed_mod = @import("editmode.zig");

const EditMode = ed_mod.EditMode;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const id_subtab: u32 = 0x400; // + 0..3
const id_preset: u32 = 0x410; // + 0..5
const id_auto_shade: u32 = 0x420;
const id_gtk_scheme: u32 = 0x422; // + 0..2
pub const id_slider_base: u32 = 0x430; // + SliderKind (0..7)
const id_blur_on: u32 = 0x450;
const id_blur_pass: u32 = 0x451; // - / +
const id_anim_on: u32 = 0x454;
const id_red_motion: u32 = 0x455;
const id_sw_style: u32 = 0x456; // + 0..4
const id_sw_refl: u32 = 0x45C;
const id_sw_lift: u32 = 0x45D;
const id_sw_morph: u32 = 0x45E;
const id_font_preset: u32 = 0x460; // + 0..3
const id_dock_mag: u32 = 0x466;
const id_osd_grid: u32 = 0x470; // + 0..8

pub const SliderKind = enum(u8) {
    glass_opacity,
    glass_rim,
    glass_tint,
    font_scale,
    bar_height,
    dock_size,
    dock_opacity,
    blur_size,
};

const shapes = [_]theme.ShapeStyle{ .rect, .rounded, .pill };
const accents = [_]theme.AccentPreset{ .sand, .blue, .indigo, .emerald, .amber, .rose };

const Preset = struct {
    key: []const u8,
    bg: u24,
    card: u24,
    text: u24,
    accent: u24,
};

const presets = [_]Preset{
    .{
        .key = "settings.appearance.preset_dracula",
        .bg = 0xBD93F9,
        .card = 0xDAC5FC,
        .text = 0x120D1D,
        .accent = 0x4C1D95,
    },
    .{
        .key = "settings.appearance.preset_night",
        .bg = 0x1E192B,
        .card = 0x2C2540,
        .text = 0xF5F2FF,
        .accent = 0xBD93F9,
    },
    .{
        .key = "settings.appearance.preset_space",
        .bg = 0x1B1B22,
        .card = 0x272732,
        .text = 0xF4F4F8,
        .accent = 0x63B3ED,
    },
    .{
        .key = "settings.appearance.preset_mocha",
        .bg = 0x1E1E2E,
        .card = 0x313244,
        .text = 0xCDD6F4,
        .accent = 0xCBA6F7,
    },
    .{
        .key = "settings.appearance.preset_aurora",
        .bg = 0x0E171E,
        .card = 0x182733,
        .text = 0xECF8FF,
        .accent = 0x38BDF8,
    },
    .{
        .key = "settings.appearance.preset_sand",
        .bg = 0xF6F2EB,
        .card = 0xFFFFFF,
        .text = 0x231F1A,
        .accent = 0xC87D4B,
    },
};

const font_presets = [_]struct { label: []const u8, family: []const u8 }{
    .{ .label = "Default", .family = "" },
    .{ .label = "Inter", .family = "Inter" },
    .{ .label = "Noto", .family = "Noto Sans CJK SC" },
    .{ .label = "Mono", .family = "JetBrains Mono" },
};

pub fn contentHeight(em: *const EditMode, cfg: config.Config) f32 {
    return switch (em.app_subtab) {
        0 => if (cfg.appearance.theme == .custom) @as(f32, 390) else @as(f32, 310),
        1 => 300,
        2 => 360,
        else => 320,
    };
}

const tag_app_sub = ui_mod.tag("edit.app_sub", 0);

pub fn draw(em: *EditMode, ui: *Ui, ix: f32, start_y: f32, iw: f32) void {
    const cfg = em.shell.config.current;
    const ap = cfg.appearance;
    var y = start_y;

    const tabs = [_][]const u8{
        i18n.t("surfaces.edit.sub_theme"),
        i18n.t("surfaces.edit.sub_glass"),
        i18n.t("surfaces.edit.sub_motion"),
        i18n.t("surfaces.edit.sub_dock"),
    };
    ed_mod.drawSeg(ui, id_subtab, .{ .x = ix, .y = y, .w = iw, .h = 30 }, &tabs, em.app_subtab);
    y += 40;

    ui.push(tag_app_sub, .{});
    defer ui.pop();
    switch (em.app_subtab) {
        0 => drawColorsTab(em, ui, cfg, ap, ix, y, iw),
        1 => drawGlassTab(em, ui, cfg, ap, ix, y, iw),
        2 => drawMotionTab(ui, cfg, ap, ix, y, iw),
        else => drawSizesTab(em, ui, cfg, ap, ix, y, iw),
    }
}

fn drawColorsTab(
    em: *EditMode,
    ui: *Ui,
    cfg: config.Config,
    ap: config.Config.Appearance,
    ix: f32,
    start_y: f32,
    iw: f32,
) void {
    _ = cfg;
    var y = start_y;
    const th_l = [_][]const u8{
        i18n.t("surfaces.edit.theme_auto"),
        i18n.t("surfaces.edit.theme_glass"),
        i18n.t("surfaces.edit.theme_liquid"),
        i18n.t("surfaces.edit.theme_black"),
        i18n.t("surfaces.edit.theme_light"),
        i18n.t("surfaces.edit.theme_custom"),
    };
    var t_idx: usize = 0;
    for (ed_mod.themes, 0..) |tm, i| if (tm == ap.theme) {
        t_idx = i;
    };
    ed_mod.drawSeg(ui, ed_mod.id_theme, .{ .x = ix, .y = y, .w = iw, .h = 30 }, &th_l, t_idx);
    y += 38;
    const sh_l = [_][]const u8{
        i18n.t("surfaces.edit.shape_rect"),
        i18n.t("surfaces.edit.shape_rounded"),
        i18n.t("surfaces.edit.shape_pill"),
    };
    ed_mod.drawSeg(
        ui,
        ed_mod.id_shape,
        .{ .x = ix, .y = y, .w = iw, .h = 30 },
        &sh_l,
        @intFromEnum(ap.shape),
    );
    y += 38;
    ed_mod.popToggle(
        ui,
        ed_mod.id_wall_col,
        ix,
        y,
        iw,
        i18n.t("surfaces.edit.wallpaper_colors"),
        ap.wallpaper_colors,
    );
    y += 34;
    const sw_r: f32 = if (theme.shape == .rect) 0 else 11;
    const in_r: f32 = if (sw_r > 0) sw_r - 3 else 0;
    for (accents, 0..) |ac, i| {
        const sr: Rect = .{ .x = ix + @as(f32, @floatFromInt(i)) * 30, .y = y, .w = 22, .h = 22 };
        if (ap.accent == ac and !ap.wallpaper_colors) {
            ui.boxEdge(0, sr, sw_r, theme.clear, theme.text_primary);
        }
        ui.box(0, ui_mod.inset(sr, 3), in_r, theme.rgb(theme.accentHex(ac), 1));
        ui.hit(sr, ed_mod.id_accent + @as(u32, @intCast(i)));
    }
    const set_r: Rect = .{ .x = ix + iw - 110, .y = y - 3, .w = 110, .h = 28 };
    ed_mod.studioBtn(
        ui,
        ed_mod.id_open_set,
        set_r,
        theme.controlRadius(28),
        theme.card_hover,
        theme.outline,
        i18n.t("surfaces.edit.open_settings"),
        theme.text_primary,
        false,
    );
    y += 34;
    const gtk_l = [_][]const u8{
        i18n.t("settings.common.follow_appearance"),
        i18n.t("surfaces.edit.theme_black"),
        i18n.t("surfaces.edit.theme_light"),
    };
    ed_mod.drawSeg(
        ui,
        id_gtk_scheme,
        .{ .x = ix, .y = y, .w = iw, .h = 28 },
        &gtk_l,
        @intFromEnum(ap.gtk_scheme),
    );
    y += 38;
    if (ap.theme == .custom) {
        ed_mod.popToggle(
            ui,
            id_auto_shade,
            ix,
            y,
            iw,
            i18n.t("settings.appearance.auto_shade"),
            ap.custom_auto_shade,
        );
        y += 32;
        const cw = (iw - 12) / 3;
        inline for (presets, 0..) |p, i| {
            const col: f32 = @floatFromInt(i % 3);
            const row: f32 = @floatFromInt(i / 3);
            const cr: Rect = .{
                .x = ix + col * (cw + 6),
                .y = y + row * 32,
                .w = cw,
                .h = 26,
            };
            const sel = ap.custom_bg == p.bg and ap.custom_accent == p.accent;
            const bg = if (sel) theme.alpha(theme.accent, 0.25) else theme.card_hover;
            const ed = if (sel) theme.accent else theme.outline;
            ui.boxEdge(0, cr, 6, bg, ed);
            _ = ui.button(id_preset + @as(u32, @intCast(i)), cr, 6);
            ui.fitted(
                ui_mod.insetXY(cr, 6, 0),
                i18n.t(p.key),
                theme.caption,
                theme.text_primary,
                .medium,
                .center,
            );
        }
    }
    _ = em;
}

fn drawGlassTab(
    em: *EditMode,
    ui: *Ui,
    cfg: config.Config,
    ap: config.Config.Appearance,
    ix: f32,
    start_y: f32,
    iw: f32,
) void {
    var y = start_y;
    const go = @as(f32, @floatFromInt(ap.glass_opacity -| 20)) / 80.0;
    y += drawSlider(
        em,
        ui,
        .glass_opacity,
        ix,
        y,
        iw,
        i18n.t("settings.appearance.opacity"),
        go,
        ui.fmt("{d}%", .{ap.glass_opacity}),
    );
    const gr = @as(f32, @floatFromInt(ap.glass_rim)) / 200.0;
    y += drawSlider(
        em,
        ui,
        .glass_rim,
        ix,
        y,
        iw,
        i18n.t("surfaces.edit.glass_rim"),
        gr,
        ui.fmt("{d}%", .{ap.glass_rim}),
    );
    const gt = @as(f32, @floatFromInt(ap.glass_tint)) / 200.0;
    y += drawSlider(
        em,
        ui,
        .glass_tint,
        ix,
        y,
        iw,
        i18n.t("settings.appearance.tint"),
        gt,
        ui.fmt("{d}%", .{ap.glass_tint}),
    );
    y += 4;
    ed_mod.popToggle(
        ui,
        id_blur_on,
        ix,
        y,
        iw,
        i18n.t("settings.appearance.blur"),
        cfg.hyprland.blur,
    );
    y += 34;
    const bs = @as(f32, @floatFromInt(cfg.hyprland.blur_size -| 2)) / 18.0;
    y += drawSlider(
        em,
        ui,
        .blur_size,
        ix,
        y,
        iw,
        i18n.t("settings.appearance.blur_size"),
        bs,
        ui.fmt("{d}", .{cfg.hyprland.blur_size}),
    );
    ed_mod.popStepper(
        ui,
        id_blur_pass,
        ix,
        y,
        iw,
        i18n.t("settings.appearance.blur_passes"),
        ui.fmt("{d}", .{cfg.hyprland.blur_passes}),
    );
}

fn drawMotionTab(
    ui: *Ui,
    cfg: config.Config,
    ap: config.Config.Appearance,
    ix: f32,
    start_y: f32,
    iw: f32,
) void {
    var y = start_y;
    const f_l = [_][]const u8{
        font_presets[0].label,
        font_presets[1].label,
        font_presets[2].label,
        font_presets[3].label,
    };
    var f_sel: ?usize = null;
    for (font_presets, 0..) |fp, i| {
        if (std.mem.eql(u8, ap.font_family.slice(), fp.family)) f_sel = i;
    }
    ed_mod.drawSeg(ui, id_font_preset, .{ .x = ix, .y = y, .w = iw, .h = 28 }, &f_l, f_sel);
    y += 36;
    ed_mod.popToggle(
        ui,
        id_anim_on,
        ix,
        y,
        iw,
        i18n.t("settings.appearance.animations"),
        ap.animations,
    );
    y += 34;
    ed_mod.popToggle(
        ui,
        id_red_motion,
        ix,
        y,
        iw,
        i18n.t("settings.appearance.reduce_motion"),
        ap.reduce_motion,
    );
    y += 36;
    const sw_l = [_][]const u8{
        i18n.t("settings.appearance.sw_waterfall"),
        i18n.t("settings.appearance.sw_coverflow"),
        i18n.t("settings.common.grid"),
        i18n.t("settings.appearance.sw_niri"),
        i18n.t("settings.appearance.sw_umbriel"),
    };
    ed_mod.drawSeg(
        ui,
        id_sw_style,
        .{ .x = ix, .y = y, .w = iw, .h = 30 },
        &sw_l,
        @intFromEnum(cfg.switcher.style),
    );
    y += 38;
    ed_mod.popToggle(
        ui,
        id_sw_refl,
        ix,
        y,
        iw,
        i18n.t("settings.appearance.reflections"),
        cfg.switcher.reflections,
    );
    y += 34;
    ed_mod.popToggle(
        ui,
        id_sw_lift,
        ix,
        y,
        iw,
        i18n.t("settings.appearance.hover_lift"),
        cfg.switcher.hover_lift,
    );
    y += 34;
    ed_mod.popToggle(
        ui,
        id_sw_morph,
        ix,
        y,
        iw,
        i18n.t("settings.appearance.morph"),
        cfg.switcher.morph,
    );
}

fn drawSizesTab(
    em: *EditMode,
    ui: *Ui,
    cfg: config.Config,
    ap: config.Config.Appearance,
    ix: f32,
    start_y: f32,
    iw: f32,
) void {
    var y = start_y;
    const fs = @as(f32, @floatCast((ap.font_scale - 0.85) / 0.55));
    y += drawSlider(
        em,
        ui,
        .font_scale,
        ix,
        y,
        iw,
        i18n.t("settings.appearance.font_scale"),
        fs,
        ui.fmt("{d:.2}x", .{ap.font_scale}),
    );
    const bh = @as(f32, @floatFromInt(cfg.bar.height -| 26)) / 22.0;
    y += drawSlider(
        em,
        ui,
        .bar_height,
        ix,
        y,
        iw,
        i18n.t("settings.bar.height"),
        bh,
        ui.fmt("{d} px", .{cfg.bar.height}),
    );
    const span: f32 = @floatFromInt(config.dock_icon_max - config.dock_icon_min);
    const ds = @as(f32, @floatFromInt(cfg.dock.icon_size -| config.dock_icon_min)) / span;
    y += drawSlider(
        em,
        ui,
        .dock_size,
        ix,
        y,
        iw,
        i18n.t("settings.common.icon_size"),
        ds,
        ui.fmt("{d} px", .{cfg.dock.icon_size}),
    );
    const dop = @as(f32, @floatFromInt(cfg.dock.opacity -| 20)) / 80.0;
    y += drawSlider(
        em,
        ui,
        .dock_opacity,
        ix,
        y,
        iw,
        i18n.t("settings.dock.show"),
        dop,
        ui.fmt("{d}%", .{cfg.dock.opacity}),
    );
    ed_mod.popToggle(
        ui,
        id_dock_mag,
        ix,
        y,
        iw,
        i18n.t("settings.dock.magnify"),
        cfg.dock.magnify,
    );
    y += 36;
    ui.label(
        .{ .x = ix, .y = y + 18, .w = iw - 116, .h = 24 },
        i18n.t("surfaces.edit.osd_anchor"),
        theme.body,
        theme.text_primary,
        .medium,
        .start,
    );
    drawOsdGrid(ui, ix + iw - 108, y, @intFromEnum(cfg.osd.anchor));
}

pub fn drawOsdGrid(ui: *Ui, gx: f32, gy: f32, cur: u8) void {
    const box: Rect = .{ .x = gx, .y = gy, .w = 108, .h = 64 };
    ui.boxEdge(0, box, 8, theme.inner_shadow, theme.outline);
    const cw: f32 = (box.w - 16) / 3.0;
    const ch: f32 = (box.h - 14) / 3.0;
    var i: u8 = 0;
    while (i < 9) : (i += 1) {
        const col: f32 = @floatFromInt(i % 3);
        const row: f32 = @floatFromInt(i / 3);
        const cell: Rect = .{
            .x = box.x + 6 + col * (cw + 2),
            .y = box.y + 5 + row * (ch + 2),
            .w = cw,
            .h = ch,
        };
        const id = id_osd_grid + i;
        const on = cur == i;
        const bg = if (on)
            theme.alpha(theme.accent, 0.34)
        else if (ui.hover == id)
            theme.hover
        else
            theme.card_hover;
        ui.boxEdge(id | 0x4000_0000, cell, 4, bg, if (on) theme.accent else theme.outline);
        ui.hit(cell, id);
        if (on) {
            const dot = ui_mod.centered(cell, 8, 4);
            ui.glide(ui_mod.tag("edit.osd_dot", 0), dot, 2, theme.accent);
        }
    }
}

fn drawSlider(
    em: *EditMode,
    ui: *Ui,
    kind: SliderKind,
    ix: f32,
    y: f32,
    iw: f32,
    label: []const u8,
    val: f32,
    val_txt: []const u8,
) f32 {
    const lr: Rect = .{ .x = ix, .y = y, .w = iw - 168, .h = 28 };
    ui.fitted(lr, label, theme.body, theme.text_primary, .medium, .start);
    const sr: Rect = .{ .x = ix + iw - 160, .y = y + 2, .w = 108, .h = 24 };
    em.slider_tracks[@intFromEnum(kind)] = sr;
    ui.slider(id_slider_base + @intFromEnum(kind), sr, std.math.clamp(val, 0, 1));
    const vr: Rect = .{ .x = sr.x + sr.w + 4, .y = y, .w = 48, .h = 28 };
    ui.label(vr, val_txt, theme.footnote, theme.text_secondary, .medium, .end);
    return 36;
}

pub fn applySlider(em: *EditMode, kind: SliderKind, frac: f32, push: bool) void {
    const t = std.math.clamp(frac, 0, 1);
    var next = em.shell.config.current;
    switch (kind) {
        .glass_opacity => {
            const g = 20 + @as(u8, @intFromFloat(@round(t * 80)));
            next.appearance.glass_opacity = g;
        },
        .glass_rim => next.appearance.glass_rim = @intFromFloat(@round(t * 200)),
        .glass_tint => next.appearance.glass_tint = @intFromFloat(@round(t * 200)),
        .font_scale => next.appearance.font_scale = @round((0.85 + t * 0.55) * 20.0) / 20.0,
        .bar_height => next.bar.height = 26 + @as(u16, @intFromFloat(@round(t * 22))),
        .dock_size => {
            const sp: f32 = @floatFromInt(config.dock_icon_max - config.dock_icon_min);
            const st = @as(u16, @intFromFloat(@round(t * sp / 4) * 4));
            next.dock.icon_size = config.dock_icon_min + st;
        },
        .dock_opacity => next.dock.opacity = 20 + @as(u16, @intFromFloat(@round(t * 80))),
        .blur_size => next.hyprland.blur_size = 2 + @as(u16, @intFromFloat(@round(t * 18))),
    }
    em.applyMut(next, push);
}

pub fn handleClick(em: *EditMode, id: u32, next: *config.Config) bool {
    if (id >= id_subtab and id < id_subtab + 4) {
        em.app_subtab = @intCast(id - id_subtab);
        em.pop_vscroll.reset();
        if (em.surface) |s| {
            ui_mod.motion.slideIn(s, tag_app_sub, 0, 8);
            s.invalidate();
        }
        return false; // handled locally, no config mutation
    }
    if (id >= id_preset and id < id_preset + presets.len) {
        const p = presets[id - id_preset];
        next.appearance.theme = .custom;
        next.appearance.custom_bg = p.bg;
        next.appearance.custom_card = p.card;
        next.appearance.custom_text = p.text;
        next.appearance.custom_accent = p.accent;
        next.appearance.wallpaper_colors = false;
        return true;
    }
    if (id == id_auto_shade) {
        next.appearance.custom_auto_shade = !next.appearance.custom_auto_shade;
        return true;
    }
    if (id >= id_gtk_scheme and id < id_gtk_scheme + 3) {
        next.appearance.gtk_scheme = @enumFromInt(@as(u8, @intCast(id - id_gtk_scheme)));
        return true;
    }
    if (id == id_blur_on) {
        next.hyprland.blur = !next.hyprland.blur;
        return true;
    }
    if (id == id_blur_pass or id == id_blur_pass + 1) {
        const cur = next.hyprland.blur_passes;
        if (id == id_blur_pass and cur > 1) next.hyprland.blur_passes = cur - 1;
        if (id == id_blur_pass + 1 and cur < 6) next.hyprland.blur_passes = cur + 1;
        return true;
    }
    if (id == id_anim_on) {
        next.appearance.animations = !next.appearance.animations;
        return true;
    }
    if (id == id_red_motion) {
        next.appearance.reduce_motion = !next.appearance.reduce_motion;
        return true;
    }
    if (id >= id_sw_style and id < id_sw_style + 5) {
        next.switcher.style = @enumFromInt(@as(u8, @intCast(id - id_sw_style)));
        return true;
    }
    if (id == id_sw_refl) {
        next.switcher.reflections = !next.switcher.reflections;
        return true;
    }
    if (id == id_sw_lift) {
        next.switcher.hover_lift = !next.switcher.hover_lift;
        return true;
    }
    if (id == id_sw_morph) {
        next.switcher.morph = !next.switcher.morph;
        return true;
    }
    if (id >= id_font_preset and id < id_font_preset + font_presets.len) {
        next.appearance.font_family.set(font_presets[id - id_font_preset].family);
        return true;
    }
    if (id == id_dock_mag) {
        next.dock.magnify = !next.dock.magnify;
        return true;
    }
    if (id >= id_osd_grid and id < id_osd_grid + 9) {
        next.osd.anchor = @enumFromInt(@as(u8, @intCast(id - id_osd_grid)));
        return true;
    }
    _ = live_config;
    return false;
}
