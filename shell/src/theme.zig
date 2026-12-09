// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Visual tokens of the design doc section 5 (dark palette): glass levels,
//! colors, geometry, type sizes and motion.
const std = @import("std");
const zui = @import("zui");
const palette = @import("core/palette.zig");

pub fn rgb(hex: u24, a: f32) zui.Color {
    return .{
        @as(f32, @floatFromInt((hex >> 16) & 0xff)) / 255,
        @as(f32, @floatFromInt((hex >> 8) & 0xff)) / 255,
        @as(f32, @floatFromInt(hex & 0xff)) / 255,
        a,
    };
}

pub fn alpha(color: zui.Color, a: f32) zui.Color {
    return .{ color[0], color[1], color[2], a };
}

pub fn mixHex(a: u24, b: u24, t: f32) u24 {
    const k = @max(@as(f32, 0), @min(@as(f32, 1), t));
    const ar: f32 = @floatFromInt((a >> 16) & 0xff);
    const ag: f32 = @floatFromInt((a >> 8) & 0xff);
    const ab: f32 = @floatFromInt(a & 0xff);
    const br: f32 = @floatFromInt((b >> 16) & 0xff);
    const bg: f32 = @floatFromInt((b >> 8) & 0xff);
    const bb: f32 = @floatFromInt(b & 0xff);
    const rr: u24 = @intFromFloat(@round(ar + (br - ar) * k));
    const rg: u24 = @intFromFloat(@round(ag + (bg - ag) * k));
    const rb: u24 = @intFromFloat(@round(ab + (bb - ab) * k));
    return (rr << 16) | (rg << 8) | rb;
}

pub fn luma(hex: u24) f32 {
    const r: f32 = @as(f32, @floatFromInt((hex >> 16) & 0xff)) / 255.0;
    const g: f32 = @as(f32, @floatFromInt((hex >> 8) & 0xff)) / 255.0;
    const b: f32 = @as(f32, @floatFromInt(hex & 0xff)) / 255.0;
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

/// IEC 61966-2-1 linearized relative luminance (WCAG 2.1).
pub fn relLuma(hex: u24) f32 {
    const r: f32 = @as(f32, @floatFromInt((hex >> 16) & 0xff)) / 255.0;
    const g: f32 = @as(f32, @floatFromInt((hex >> 8) & 0xff)) / 255.0;
    const b: f32 = @as(f32, @floatFromInt(hex & 0xff)) / 255.0;
    return palette.relLumaRgb(r, g, b);
}

/// WCAG 2.1 contrast ratio between two opaque RGB colors (1.0 .. 21.0).
pub fn contrastRatio(a: u24, b: u24) f32 {
    const la = relLuma(a);
    const lb = relLuma(b);
    const hi = @max(la, lb);
    const lo = @min(la, lb);
    return (hi + 0.05) / (lo + 0.05);
}

/// Adjust `fg` toward dark ink (on light `bg`) or luminous white (on dark `bg`)
/// until WCAG contrast against `bg` is at least `min_ratio`.
pub fn ensureContrast(fg: u24, bg: u24, min_ratio: f32) u24 {
    if (contrastRatio(fg, bg) >= min_ratio) return fg;
    const target: u24 = if (relLuma(bg) > 0.35) 0x0B0D12 else 0xF8FAFC;
    var lo: f32 = 0.0;
    var hi: f32 = 1.0;
    var best: u24 = target;
    for (0..10) |_| {
        const mid = (lo + hi) * 0.5;
        const cand = mixHex(fg, target, mid);
        if (contrastRatio(cand, bg) >= min_ratio) {
            best = cand;
            hi = mid;
        } else {
            lo = mid;
        }
    }
    return best;
}

/// Smallest scrim alpha in [a_min, a_max] so that `ink` on `worst` mixed with
/// `base` reaches `min_ratio` (lock screen design, section 4.2).
pub fn scrimAlpha(ink: u24, worst: u24, base: u24, min_ratio: f32, a_min: f32, a_max: f32) f32 {
    if (contrastRatio(ink, mixHex(worst, base, a_min)) >= min_ratio) return a_min;
    var lo: f32 = a_min;
    var hi: f32 = a_max;
    for (0..10) |_| {
        const mid = (lo + hi) * 0.5;
        if (contrastRatio(ink, mixHex(worst, base, mid)) >= min_ratio) {
            hi = mid;
        } else {
            lo = mid;
        }
    }
    return hi;
}

test "scrimAlpha gives the smallest alpha that reaches the ratio" {
    // Light ink on a dark cell: the minimum is enough.
    const low = scrimAlpha(0xF5F7FA, 0x101018, 0x17171C, 4.5, 0.08, 0.82);
    try std.testing.expectEqual(@as(f32, 0.08), low);
    // Light ink on a white cell: a strong dark scrim is necessary.
    const a = scrimAlpha(0xF5F7FA, 0xFFFFFF, 0x17171C, 4.5, 0.08, 0.82);
    try std.testing.expect(a > 0.4 and a <= 0.82);
    try std.testing.expect(contrastRatio(0xF5F7FA, mixHex(0xFFFFFF, 0x17171C, a)) >= 4.5);
    try std.testing.expect(contrastRatio(0xF5F7FA, mixHex(0xFFFFFF, 0x17171C, a - 0.02)) < 4.5);
    // Dark ink on a black cell with a light base.
    const b = scrimAlpha(0x18171A, 0x000000, 0xF6F3F1, 7.0, 0.30, 0.90);
    try std.testing.expect(contrastRatio(0x18171A, mixHex(0x000000, 0xF6F3F1, b)) >= 7.0);
}

pub const ThemeMode = enum(u8) { dark, light, auto, glass, liquid, custom };
pub const ShapeStyle = enum(u8) { rect, rounded, pill };
pub const mascot_svg = @embedFile("assets/calico-shell.svg");

/// 5.2 glass tints (runtime-switched across Glass / Liquid / Dark / Light / Custom).
pub var is_light: bool = false;
pub var is_liquid: bool = false;
pub var glass_l1 = rgb(0x1C1C1E, 0.48);
pub var glass_l2 = rgb(0x1C1C1E, 0.62);
pub var glass_l3 = rgb(0x1C1C1E, 0.70);
pub var window_bg = rgb(0x1C1C1E, 0.80);
/// The opacity slider of the appearance settings (glass_opacity), 0.20 to 1.00.
pub var glass_raw: f32 = 0.72;
/// The edge rim slider (glass_rim / 100). Liquid Glass rings and the shader rim scale with it.
pub var rim_k: f32 = 1.0;
/// Second ambient hue for Liquid Glass backdrops: the wallpaper accent when a
/// palette exists, else the theme accent.
pub var ambient_hex: u24 = 0x6CB4EE;
pub var rim_l1 = rgb(0xFFFFFF, 0.10);
pub var rim_top = rgb(0xFFFFFF, 0.28);
pub var rim_bottom = rgb(0xFFFFFF, 0.06);
pub var outline = rgb(0xFFFFFF, 0.07);
pub var inner_shadow = rgb(0x000000, 0.18);
pub var drop_shadow = rgb(0x000000, 0.20);
pub var sheen = rgb(0xFFFFFF, 0.06);

/// 5.5 color tokens (runtime-switched).
pub var text_primary = rgb(0xF2F2F4, 1);
/// The ink of `text_primary` as a hex value (input of the contrast functions).
pub var text_hex: u24 = 0xF2F2F4;
pub var text_secondary = rgb(0xF2F2F4, 0.64);
pub var text_tertiary = rgb(0xF2F2F4, 0.40);
pub var card = rgb(0xFFFFFF, 0.055);
pub var card_hover = rgb(0xFFFFFF, 0.085);
pub var separator = rgb(0xFFFFFF, 0.10);
pub var hover = rgb(0xFFFFFF, 0.08);
pub var hover_off = rgb(0xFFFFFF, 0);
pub var pressed = rgb(0xFFFFFF, 0.14);
pub const AccentPreset = enum(u8) { sand, blue, indigo, purple, cyan, emerald, amber, rose };

pub fn accentHex(preset: AccentPreset) u24 {
    // Clear, saturated system-like hues that hold up on dark and light glass
    // (the old pastels went gray and dull over translucent surfaces).
    return switch (preset) {
        .sand => 0xE2C394,
        .blue => 0x4DA3FF,
        .indigo => 0x7D7AFF,
        .purple => 0xBF7AF0,
        .cyan => 0x5AC8FA,
        .emerald => 0x34C77B,
        .amber => 0xFFB340,
        .rose => 0xFF5C7A,
    };
}

pub var accent_hex: u24 = 0xCABAB4;
pub var base_bg_hex: u24 = 0x1C1C1E;

pub const DerivedShades = struct {
    card: u24,
    text: u24,
    accent: u24,
};

/// COSMIC-inspired theme builder: derive elevated container, readable ink, and
/// contrast-safe accent automatically from any chosen background color.
pub fn deriveCustomShades(bg: u24) DerivedShades {
    if (relLuma(bg) > 0.35) {
        const card_h = mixHex(bg, 0xFFFFFF, 0.44);
        const ink = ensureContrast(mixHex(0x110D1C, bg, 0.08), bg, 8.2);
        const acc = ensureContrast(mixHex(bg, 0x2E1065, 0.68), bg, 4.8);
        return .{ .card = card_h, .text = ink, .accent = acc };
    }
    const card_h = mixHex(bg, 0xFFFFFF, 0.11);
    const ink = ensureContrast(mixHex(0xF5F6FA, bg, 0.08), bg, 10.5);
    const acc = ensureContrast(mixHex(bg, 0xBD93F9, 0.72), bg, 4.8);
    return .{ .card = card_h, .text = ink, .accent = acc };
}

pub fn usageColor(pct: f32) zui.Color {
    if (pct >= 85) return destructive;
    if (pct >= 70) return warning;
    return accent;
}

pub fn applyAccent(preset: AccentPreset) void {
    applyAccentHex(accentHex(preset));
}

pub fn applyAccentHex(h: u24) void {
    accent_hex = h;
    accent = rgb(h, 1);
    selection = rgb(h, if (is_light) 0.16 else 0.24);
    const on_dark = contrastRatio(0x111318, h);
    const on_light = contrastRatio(0xF8FAFC, h);
    on_accent = if (on_dark >= on_light) rgb(0x111318, 1) else rgb(0xF8FAFC, 1);
    // Rich contrast-safe primary CTA button fill guaranteed >= 4.8:1 against white ink.
    var btn_hex = h;
    if (contrastRatio(0xF8FAFC, btn_hex) < 4.8) {
        var lo: f32 = 0.0;
        var hi: f32 = 1.0;
        var best: u24 = 0x1D4ED8;
        for (0..10) |_| {
            const mid = (lo + hi) * 0.5;
            const cand = mixHex(h, 0x0F172A, mid);
            if (contrastRatio(0xF8FAFC, cand) >= 4.8) {
                best = cand;
                hi = mid;
            } else {
                lo = mid;
            }
        }
        btn_hex = best;
    }
    primary_btn = rgb(btn_hex, 1);
    on_primary_btn = rgb(0xF8FAFC, 1);
}

pub fn applyShape(s: ShapeStyle) void {
    shape = s;
    switch (s) {
        .rect => {
            r_xs = 0;
            r_s = 0;
            r_m = 0;
            r_l = 0;
            r_xl = 0;
            r_xxl = 0;
        },
        .rounded => {
            r_xs = 8;
            r_s = 11;
            r_m = 16;
            r_l = 22;
            r_xl = 26;
            r_xxl = 32;
        },
        .pill => {
            r_xs = 12;
            r_s = 16;
            r_m = 24;
            r_l = 30;
            r_xl = 36;
            r_xxl = 44;
        },
    }
}

pub fn applyImeShape(s: ShapeStyle) void {
    ime_shape = s;
}

pub fn applyImeScale(scale: f32) void {
    ime_scale = std.math.clamp(scale, 0.85, 1.60);
}

pub fn isCute() bool {
    return shape != .rect;
}

pub fn controlRadius(h: f32) f32 {
    return switch (shape) {
        .rect => 0,
        .rounded => @min(r_s, h * 0.42),
        .pill => h * 0.5,
    };
}

pub fn trackRadius(h: f32) f32 {
    return switch (shape) {
        .rect => 0,
        .rounded => @min(11, h * 0.36),
        .pill => h * 0.5,
    };
}

/// Effective bar surface height. A floating bar (islands or a shaped body) adds 8 px.
/// The 8 px give crisp top and bottom margins from the screen edge.
pub fn effectiveBarHeight(cfg_h: u16, floats: bool) u32 {
    return if (floats) @as(u32, cfg_h) + 8 else cfg_h;
}

pub fn applyAppearance(ap: anytype, pal: ?palette.Palette) void {
    const op_raw: f32 = @as(f32, @floatFromInt(ap.glass_opacity)) / 100.0;
    glass_raw = op_raw;
    const op: f32 = @max(@as(f32, 0.20), @min(@as(f32, 1.0), op_raw));
    const k = op / 0.72;
    const tint_k: f32 = if (@hasField(@TypeOf(ap), "glass_tint"))
        @as(f32, @floatFromInt(ap.glass_tint)) / 100.0
    else
        1.0;
    const has_pal = pal != null and pal.?.valid;
    const use_dyn = has_pal and ap.theme != .custom and
        (ap.theme == .auto or ap.theme == .liquid or ap.wallpaper_colors);
    // Liquid Glass always picks up the wallpaper tint, but its accent follows
    // the wallpaper only when the wallpaper colors switch is on.
    const dyn_accent = use_dyn and (ap.theme != .liquid or ap.wallpaper_colors);
    is_liquid = ap.theme == .liquid;

    var base_hex: u24 = 0x1C1C1E;
    switch (ap.theme) {
        .auto => {
            const want_light = if (has_pal) pal.?.is_light else false;
            if (want_light) {
                is_light = true;
                const p = pal.?;
                base_hex = p.tint_light;
                // High-legibility frosted porcelain glass over bright/busy wallpapers.
                const bright = p.p85_luma > 0.75 or p.top_luma > 0.65;
                const bright_floor: f32 = if (bright) 0.84 else 0.80;
                glass_l1 = rgb(base_hex, @max(bright_floor, @min(0.95, 0.80 * k + 0.08)));
                glass_l2 = rgb(base_hex, @max(bright_floor + 0.05, @min(0.97, 0.86 * k + 0.07)));
                glass_l3 = rgb(base_hex, @max(0.92, @min(0.98, 0.90 * k + 0.05)));
                window_bg = rgb(base_hex, @max(0.93, @min(0.98, op + 0.20)));
                const ink = ensureContrast(mixHex(0x101318, p.accent_light, 0.08), base_hex, 11.0);
                applyLightChrome(ink, 0x000000, 0.058);
            } else {
                is_light = false;
                base_hex = if (has_pal) mixHex(
                    0x14161B,
                    pal.?.tint,
                    tintW(0.55, tint_k),
                ) else 0x181A20;
                const bright = has_pal and (pal.?.p85_luma > 0.65 or pal.?.top_luma > 0.45);
                const bright_boost: f32 = if (bright) 0.14 else 0.0;
                const l1_a = @max(0.58 + bright_boost, @min(0.92, 0.54 * k + bright_boost));
                const l2_a = @max(
                    0.72 + bright_boost * 0.8,
                    @min(0.95, 0.68 * k + bright_boost * 0.8),
                );
                glass_l1 = rgb(base_hex, l1_a);
                glass_l2 = rgb(base_hex, l2_a);
                glass_l3 = rgb(base_hex, @max(0.82, @min(0.97, 0.78 * k + bright_boost * 0.5)));
                window_bg = rgb(base_hex, @max(0.84, @min(0.97, op + 0.12)));
                const ink = ensureContrast(0xF5F7FA, base_hex, 11.0);
                applyDarkChrome(ink, 0xFFFFFF, 0.065);
            }
        },
        .glass => {
            is_light = false;
            const bright_bg = has_pal and
                (pal.?.is_light or pal.?.top_luma > 0.50 or pal.?.p85_luma > 0.78);
            const fallback: u24 = if (bright_bg) 0x111318 else 0x1A1B20;
            base_hex = if (use_dyn) mixHex(fallback, pal.?.tint, tintW(0.35, tint_k)) else fallback;
            const l1_floor: f32 = if (bright_bg) 0.74 else 0.52;
            const l2_floor: f32 = if (bright_bg) 0.84 else 0.66;
            glass_l1 = rgb(base_hex, @max(l1_floor, @min(0.93, 0.52 * k)));
            glass_l2 = rgb(base_hex, @max(l2_floor, @min(0.96, 0.66 * k)));
            glass_l3 = rgb(base_hex, @max(0.86, @min(0.97, 0.76 * k)));
            window_bg = rgb(base_hex, @max(0.86, @min(0.97, op + 0.10)));
            applyDarkChrome(ensureContrast(0xF4F6FA, base_hex, 11.0), 0xFFFFFF, 0.060);
        },
        .liquid => {
            const want_light = if (has_pal) pal.?.is_light else false;
            is_light = want_light;
            if (want_light) {
                const hue_l = mutedTint(if (has_pal) pal.?.tint_light else 0xF6F8FC);
                base_hex = mixHex(0xF6F8FC, hue_l, tintW(0.30, tint_k));
                glass_l1 = rgb(base_hex, @max(0.46, @min(0.84, 0.52 * k + 0.08)));
                glass_l2 = rgb(base_hex, @max(0.56, @min(0.88, 0.62 * k + 0.08)));
                glass_l3 = rgb(base_hex, @max(0.66, @min(0.92, 0.72 * k + 0.08)));
                // Clear glass: the wallpaper shows through, only as much cover as dark ink
                // over the darkest wallpaper parts needs.
                const worst = grayHex(if (has_pal) @max(0.04, pal.?.avg_luma * 0.5) else 0.25);
                const floor_a = scrimAlpha(0x0E1117, worst, base_hex, 3.4, 0.32, 0.92);
                window_bg = rgb(base_hex, std.math.clamp(@max(floor_a, op * 0.66), 0.32, 0.96));
                applyLightChrome(ensureContrast(0x0E1117, base_hex, 11.0), 0xFFFFFF, 0.24);
                rim_top = rgb(0xFFFFFF, 0.92);
                rim_l1 = rgb(0x000000, 0.11);
                sheen = rgb(0xFFFFFF, 0.48);
                outline = rgb(0x000000, 0.14);
            } else {
                // A cool graphite, only lightly hued by the wallpaper: a strong wallpaper
                // tint under dark glass turns muddy (olive, brown).
                const hue_d = mutedTint(if (has_pal) pal.?.tint else 0x171A21);
                base_hex = mixHex(0x171A21, hue_d, tintW(0.30, tint_k));
                glass_l1 = rgb(base_hex, @max(0.28, @min(0.76, 0.36 * k)));
                glass_l2 = rgb(base_hex, @max(0.38, @min(0.84, 0.48 * k)));
                glass_l3 = rgb(base_hex, @max(0.48, @min(0.90, 0.58 * k)));
                // Clear glass: the wallpaper shows through, only as much cover as light ink
                // over the brightest wallpaper parts needs.
                const worst = grayHex(if (has_pal) pal.?.p85_luma else 0.80);
                const floor_a = scrimAlpha(0xF5F7FA, worst, base_hex, 3.4, 0.28, 0.92);
                window_bg = rgb(base_hex, std.math.clamp(@max(floor_a, op * 0.62), 0.28, 0.94));
                applyDarkChrome(ensureContrast(0xF8FAFC, base_hex, 11.0), 0xFFFFFF, 0.09);
                rim_top = rgb(0xFFFFFF, 0.52);
                rim_l1 = rgb(0xFFFFFF, 0.20);
                // A low sheen: a strong white wash turns tinted dark glass gray.
                sheen = rgb(0xFFFFFF, 0.07);
                outline = rgb(0xFFFFFF, 0.14);
                // Hairline separators and a lighter bottom rim: gray lines read as dirt.
                separator = rgb(0xFFFFFF, 0.08);
                rim_bottom = rgb(0xFFFFFF, 0.04);
            }
        },
        .dark => {
            is_light = false;
            base_hex = if (use_dyn) mixHex(0x101116, pal.?.tint, tintW(0.22, tint_k)) else 0x101116;
            glass_l1 = rgb(base_hex, 0.90);
            glass_l2 = rgb(base_hex, 0.95);
            glass_l3 = rgb(base_hex, 0.97);
            window_bg = rgb(base_hex, 0.98);
            applyDarkChrome(ensureContrast(0xF5F7FA, base_hex, 12.0), 0xFFFFFF, 0.068);
        },
        .light => {
            is_light = true;
            base_hex = if (use_dyn) pal.?.tint_light else 0xF3F5FA;
            glass_l1 = rgb(base_hex, @max(0.80, @min(0.95, 0.76 * k + 0.08)));
            glass_l2 = rgb(base_hex, @max(0.86, @min(0.97, 0.84 * k + 0.06)));
            glass_l3 = rgb(base_hex, @max(0.91, @min(0.98, 0.90 * k + 0.04)));
            window_bg = rgb(base_hex, @max(0.96, @min(0.99, op + 0.22)));
            applyLightChrome(ensureContrast(0x12151B, base_hex, 11.0), 0x000000, 0.055);
        },
        .custom => {
            base_hex = ap.custom_bg;
            is_light = relLuma(base_hex) > 0.35;
            glass_l1 = rgb(base_hex, @max(0.48, @min(0.98, op)));
            glass_l2 = rgb(base_hex, @max(0.64, @min(0.99, op + 0.08)));
            glass_l3 = rgb(base_hex, @max(0.76, @min(0.99, op + 0.14)));
            window_bg = rgb(base_hex, @max(0.84, @min(0.99, op + 0.16)));
            const auto_sh = if (@hasField(@TypeOf(ap), "custom_auto_shade"))
                ap.custom_auto_shade
            else
                false;
            const ds = deriveCustomShades(base_hex);
            const eff_card = if (auto_sh) ds.card else ap.custom_card;
            const raw_text = if (auto_sh) ds.text else ap.custom_text;
            const card_blend = mixHex(base_hex, eff_card, 0.56);
            const ink1 = ensureContrast(raw_text, base_hex, 7.2);
            const safe_text = ensureContrast(ink1, card_blend, 6.5);
            if (is_light) {
                applyLightChrome(safe_text, eff_card, 0.16);
                card = rgb(eff_card, 0.56);
                card_hover = rgb(eff_card, 0.74);
            } else {
                applyDarkChrome(safe_text, eff_card, 0.16);
                card = rgb(eff_card, 0.52);
                card_hover = rgb(eff_card, 0.70);
            }
        },
    }

    // Glass edge rim strength (glass_rim, percent of the theme default).
    rim_k = if (@hasField(@TypeOf(ap), "glass_rim"))
        std.math.clamp(@as(f32, @floatFromInt(ap.glass_rim)) / 100.0, 0.0, 2.0)
    else
        1.0;
    inline for (.{ &rim_l1, &rim_top, &rim_bottom }) |c| c[3] = @min(1.0, c[3] * rim_k);
    // Liquid Glass draws its edge with the outline too: 0 % means no edge at all.
    if (is_liquid) outline[3] = @min(1.0, outline[3] * rim_k);

    base_bg_hex = base_hex;
    const raw_accent: u24 = if (dyn_accent)
        (if (is_light) pal.?.accent_light else pal.?.accent)
    else if (ap.theme == .custom)
        ap.custom_accent
    else
        accentHex(ap.accent);
    applyAccentHex(ensureContrast(raw_accent, base_hex, 4.6));
    ambient_hex = if (has_pal)
        (if (is_light) pal.?.accent_light else pal.?.accent)
    else
        accent_hex;
    if (@hasField(@TypeOf(ap), "shape")) applyShape(ap.shape);
    if (@hasField(@TypeOf(ap), "ime_skin")) applyImeShape(ap.ime_skin);
}

/// A wallpaper tint with half of its chroma: hue without mud.
fn mutedTint(h: u24) u24 {
    return mixHex(h, grayHex(luma(h)), 0.5);
}

/// The sRGB gray of a luma value (0..1).
fn grayHex(l: f32) u24 {
    const v: u24 = @intFromFloat(@round(std.math.clamp(l, 0, 1) * 255));
    return (v << 16) | (v << 8) | v;
}

/// Scale a wallpaper tint weight by the tint strength (glass_tint / 100).
fn tintW(w: f32, k: f32) f32 {
    return std.math.clamp(w * k, 0.0, 1.0);
}

fn applyDarkChrome(ink: u24, card_hex: u24, card_a: f32) void {
    text_primary = rgb(ink, 0.99);
    text_hex = ink;
    text_secondary = rgb(ink, 0.76);
    text_tertiary = rgb(ink, 0.54);
    card = rgb(card_hex, card_a);
    card_hover = rgb(card_hex, @min(1, card_a + 0.04));
    separator = rgb(0xFFFFFF, 0.12);
    hover = rgb(0xFFFFFF, 0.09);
    hover_off = rgb(0xFFFFFF, 0);
    pressed = rgb(0xFFFFFF, 0.16);
    outline = rgb(0xFFFFFF, 0.10);
    rim_l1 = rgb(0xFFFFFF, 0.12);
    rim_top = rgb(0xFFFFFF, 0.30);
    rim_bottom = rgb(0xFFFFFF, 0.07);
    inner_shadow = rgb(0x000000, 0.20);
    drop_shadow = rgb(0x000000, 0.22);
    sheen = rgb(0xFFFFFF, 0.07);
    track = rgb(0xFFFFFF, 0.15);
    scrim = rgb(0x000000, 0.44);
}

fn applyLightChrome(ink: u24, card_hex: u24, card_a: f32) void {
    text_primary = rgb(ink, 0.98);
    text_hex = ink;
    text_secondary = rgb(ink, 0.76);
    text_tertiary = rgb(ink, 0.56);
    card = rgb(card_hex, card_a);
    card_hover = rgb(card_hex, @min(1, card_a + 0.045));
    separator = rgb(0x000000, 0.12);
    hover = rgb(0x000000, 0.08);
    hover_off = rgb(0x000000, 0);
    pressed = rgb(0x000000, 0.14);
    outline = rgb(0x000000, 0.13);
    rim_l1 = rgb(0x000000, 0.12);
    rim_top = rgb(0xFFFFFF, 0.80);
    rim_bottom = rgb(0x000000, 0.10);
    inner_shadow = rgb(0x000000, 0.07);
    drop_shadow = rgb(0x000000, 0.18);
    sheen = rgb(0xFFFFFF, 0.38);
    track = rgb(0x000000, 0.16);
    scrim = rgb(0x000000, 0.34);
}

pub var accent = rgb(0xCABAB4, 1);
pub var on_accent = rgb(0x1B1B1B, 1);
pub var primary_btn = rgb(0x2F6FE4, 1);
pub var on_primary_btn = rgb(0xF8FAFC, 1);
pub var selection = rgb(0xCABAB4, 0.24);
pub var destructive = rgb(0xE5636E, 1);
pub var success = rgb(0x7CC48A, 1);
pub var warning = rgb(0xE8B65A, 1);
pub var scrim = rgb(0x000000, 0.35);
pub var track = rgb(0xFFFFFF, 0.12);
pub const clear: zui.Color = .{ 0, 0, 0, 0 };

/// 5.4 geometry.
pub var bar_height: u32 = 32;
pub const item_height: f32 = 24;
pub const bar_padding: f32 = 12;
pub const item_padding: f32 = 10;
pub const item_gap: f32 = 4;
pub var shape: ShapeStyle = .rounded;
pub var ime_shape: ShapeStyle = .rounded;
pub var ime_scale: f32 = 1.0;
pub var r_xs: f32 = 8;
pub var r_s: f32 = 11;
pub var r_m: f32 = 16;
pub var r_l: f32 = 22;
pub var r_xl: f32 = 26;
pub var r_xxl: f32 = 32;
/// Space around L2 glass for the drop shadow (5.2).
pub const shadow_margin: f32 = 24;
pub const popup_width: f32 = 360;
pub const popup_gap: f32 = 6;

/// 5.6 type sizes.
pub const caption: f32 = 11;
pub const footnote: f32 = 12;
pub const body: f32 = 13;
pub const body_size: f32 = 13;
pub const title3: f32 = 15;
pub const title2: f32 = 17;
pub const title1: f32 = 22;
pub const display: f32 = 32;

/// 5.8 motion tokens (unified 200 ms animations across surfaces and controls).
pub const t_anim_ms: f32 = 200;
pub const t_fast_ms: f32 = 120;
pub const t_base_ms: f32 = 200;
pub const t_slow_ms: f32 = 200;
pub const out: zui.Curve = .{ .cubic = .{ 0.22, 1, 0.36, 1 } };
pub const in: zui.Curve = .{ .cubic = .{ 0.4, 0, 1, 1 } };
/// Exits: soft at both ends. An ease-in exit stayed opaque, then snapped away.
pub const exit: zui.Curve = .{ .cubic = .{ 0.3, 0, 0.3, 1 } };
pub const inout: zui.Curve = .{ .cubic = .{ 0.65, 0, 0.35, 1 } };
pub const window: zui.Curve = .{ .cubic = .{ 0.16, 1, 0.3, 1 } };
pub const snappy: zui.Curve = .{ .cubic = .{ 0.16, 1, 0.3, 1 } };
pub const smooth: zui.Curve = .{ .cubic = .{ 0.22, 1, 0.36, 1 } };
pub const bounce: zui.Curve = .{ .cubic = .{ 0.34, 1.45, 0.64, 1 } };
pub const fast: zui.Ease = .{ .duration_ms = t_anim_ms, .curve = out };
pub const glide: zui.Ease = .{ .duration_ms = t_anim_ms, .curve = smooth };

/// Layer namespaces. Hyprland: blur, ignore_alpha, no_anim; plain blur
/// (skip_layers "^calico-", D27).
pub const bar_namespace = "calico-bar";
pub const popup_namespace = "calico-popup";
pub const dock_namespace = "calico-dock";
pub const desktop_namespace = "calico-desktop";

test "auto theme guarantees WCAG readability on bright and dark wallpapers" {
    const MockAp = struct {
        theme: ThemeMode = .auto,
        accent: AccentPreset = .blue,
        wallpaper_colors: bool = true,
        glass_opacity: u8 = 72,
        custom_bg: u24 = 0x1C1C1E,
        custom_card: u24 = 0x28282C,
        custom_text: u24 = 0xF2F2F4,
        custom_accent: u24 = 0x6CB4EE,
    };
    const ap: MockAp = .{};

    // Bright yellow/white wallpaper -> switches to high-legibility light frosted theme.
    const bright_pal: palette.Palette = .{
        .accent = 0xFFF266,
        .accent_light = 0xD8A21A,
        .tint = 0x201D12,
        .tint_light = 0xFAF9F2,
        .avg_luma = 0.72,
        .top_luma = 0.85,
        .p85_luma = 0.94,
        .is_light = true,
        .valid = true,
    };
    applyAppearance(ap, bright_pal);
    try std.testing.expect(is_light);
    try std.testing.expect(glass_l1[3] >= 0.82);
    try std.testing.expect(contrastRatio(accent_hex, bright_pal.tint_light) >= 4.5);
    const pr_l: u24 = (@as(u24, @intFromFloat(@round(text_primary[0] * 255))) << 16) |
        (@as(u24, @intFromFloat(@round(text_primary[1] * 255))) << 8) |
        @as(u24, @intFromFloat(@round(text_primary[2] * 255)));
    try std.testing.expect(contrastRatio(pr_l, bright_pal.tint_light) >= 10.0);

    // Dark cosmic wallpaper -> stays dark glass with bright readable accent.
    const dark_pal: palette.Palette = .{
        .accent = 0x3A58A8,
        .accent_light = 0x254080,
        .tint = 0x121624,
        .tint_light = 0xF2F4FA,
        .avg_luma = 0.14,
        .top_luma = 0.12,
        .p85_luma = 0.30,
        .is_light = false,
        .valid = true,
    };
    applyAppearance(ap, dark_pal);
    try std.testing.expect(!is_light);
    try std.testing.expect(contrastRatio(accent_hex, mixHex(0x14161B, dark_pal.tint, 0.55)) >= 4.5);
}

test "custom #BD93F9 theme derives high-contrast COSMIC shades" {
    const MockAp = struct {
        theme: ThemeMode = .custom,
        accent: AccentPreset = .purple,
        wallpaper_colors: bool = true,
        glass_opacity: u8 = 90,
        custom_bg: u24 = 0xBD93F9,
        custom_card: u24 = 0x242832,
        custom_text: u24 = 0xF2F2F4,
        custom_accent: u24 = 0x4C1D95,
        custom_auto_shade: bool = true,
    };
    applyAppearance(MockAp{}, null);
    try std.testing.expectEqual(@as(u24, 0xBD93F9), base_bg_hex);
    try std.testing.expect(is_light);
    const pr: u24 = (@as(u24, @intFromFloat(@round(text_primary[0] * 255))) << 16) |
        (@as(u24, @intFromFloat(@round(text_primary[1] * 255))) << 8) |
        @as(u24, @intFromFloat(@round(text_primary[2] * 255)));
    try std.testing.expect(contrastRatio(pr, 0xBD93F9) >= 7.0);
    const cd: u24 = (@as(u24, @intFromFloat(@round(card[0] * 255))) << 16) |
        (@as(u24, @intFromFloat(@round(card[1] * 255))) << 8) |
        @as(u24, @intFromFloat(@round(card[2] * 255)));
    try std.testing.expect(contrastRatio(pr, mixHex(0xBD93F9, cd, 0.56)) >= 7.0);
    try std.testing.expect(contrastRatio(accent_hex, 0xBD93F9) >= 4.5);
}

test "liquid theme sets is_liquid and guarantees WCAG readability" {
    const MockAp = struct {
        theme: ThemeMode = .liquid,
        accent: AccentPreset = .blue,
        wallpaper_colors: bool = true,
        glass_opacity: u8 = 55,
        custom_bg: u24 = 0x1C1C1E,
        custom_card: u24 = 0x28282C,
        custom_text: u24 = 0xF2F2F4,
        custom_accent: u24 = 0x6CB4EE,
    };
    applyAppearance(MockAp{}, null);
    try std.testing.expect(is_liquid);
    try std.testing.expect(!is_light);
    try std.testing.expect(rim_top[3] >= 0.45);
    try std.testing.expect(contrastRatio(accent_hex, base_bg_hex) >= 4.5);
}

test "liquid theme keeps the chosen accent unless wallpaper colors are on" {
    const MockAp = struct {
        theme: ThemeMode = .liquid,
        accent: AccentPreset = .purple,
        wallpaper_colors: bool = false,
        glass_opacity: u8 = 21,
        glass_rim: u8 = 0,
        custom_bg: u24 = 0x1C1C1E,
        custom_card: u24 = 0x28282C,
        custom_text: u24 = 0xF2F2F4,
        custom_accent: u24 = 0x6CB4EE,
    };
    const pal: palette.Palette = .{
        .accent = 0x5B7BEA,
        .accent_light = 0x2F4FB0,
        .tint = 0x121830,
        .tint_light = 0xF0F3FA,
        .avg_luma = 0.12,
        .top_luma = 0.10,
        .p85_luma = 0.28,
        .is_light = false,
        .valid = true,
    };
    applyAppearance(MockAp{}, pal);
    try std.testing.expectEqual(accentHex(.purple), accent_hex);
    // The glass still takes the wallpaper hue, and the backdrop gets the wallpaper accent.
    try std.testing.expect(base_bg_hex != 0x141822);
    try std.testing.expectEqual(@as(u24, 0x5B7BEA), ambient_hex);
    // Rim 0 %: no rim and no outline.
    try std.testing.expectEqual(@as(f32, 0), rim_top[3]);
    try std.testing.expectEqual(@as(f32, 0), outline[3]);
    try std.testing.expectEqual(@as(f32, 0), rim_k);
    // Clear glass: a dark wallpaper needs little cover, so the window stays see-through.
    try std.testing.expect(window_bg[3] >= 0.28 and window_bg[3] < 0.6);
    applyAppearance(MockAp{ .wallpaper_colors = true, .glass_rim = 100 }, pal);
    try std.testing.expect(accent_hex != accentHex(.purple));
    try std.testing.expect(contrastRatio(accent_hex, base_bg_hex) >= 4.5);
}
pub const notice_namespace = "calico-notifications";
pub const osd_namespace = "calico-osd";
pub const launcher_namespace = "calico-launcher";
pub const ime_namespace = "calico-ime";
