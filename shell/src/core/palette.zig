// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Zero-allocation wallpaper palette extractor (DMS / Noctalia style):
//! stride-samples an RGBA8 image into 24 HSV hue buckets, picks the most
//! vibrant well-represented accent color, and derives a subtle surface tint.
const std = @import("std");

pub const Palette = struct {
    /// Luminous accent tuned for dark glass surfaces.
    accent: u24 = 0x6CB4EE,
    /// Deep rich accent tuned for light frosted surfaces.
    accent_light: u24 = 0x2563EB,
    /// Deep hue-tinted base for dark surfaces.
    tint: u24 = 0x1C1C1E,
    /// Subtle hue-tinted porcelain base for light surfaces.
    tint_light: u24 = 0xF5F6FA,
    /// Overall linearized relative luminance (0..1).
    avg_luma: f32 = 0.22,
    /// Top-strip luminance (top 12.5% behind the top bar).
    top_luma: f32 = 0.22,
    /// 85th-percentile bright-region luminance (catches sunlit patches).
    p85_luma: f32 = 0.35,
    is_light: bool = false,
    valid: bool = false,
};

const Bin = struct {
    score: f32 = 0,
    r: f32 = 0,
    g: f32 = 0,
    b: f32 = 0,
    weight: f32 = 0,
};

fn linearize(v: f32) f32 {
    const c = std.math.clamp(v, 0, 1);
    return if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
}

pub fn relLumaRgb(r: f32, g: f32, b: f32) f32 {
    return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b);
}

pub fn extract(pixels: []const u8, w: u32, h: u32) Palette {
    const need: usize = @as(usize, w) * h * 4;
    if (w == 0 or h == 0 or pixels.len < need) return .{};

    var bins: [24]Bin = @splat(.{});
    var luma_hist: [16]u32 = @splat(0);
    const total_px: f32 = @floatFromInt(@as(u64, w) * h);
    const step: u32 = @max(1, @as(u32, @intFromFloat(@sqrt(total_px / 1024.0))));
    const top_band_h: u32 = @max(1, h / 8);

    var sum_r: f32 = 0;
    var sum_g: f32 = 0;
    var sum_b: f32 = 0;
    var sum_luma: f32 = 0;
    var top_luma_sum: f32 = 0;
    var top_samples: f32 = 0;
    var samples: f32 = 0;
    var sample_count: u32 = 0;

    var y: u32 = 0;
    while (y < h) : (y += step) {
        var x: u32 = 0;
        while (x < w) : (x += step) {
            const at = (@as(usize, y) * w + x) * 4;
            const r = @as(f32, @floatFromInt(pixels[at])) / 255.0;
            const g = @as(f32, @floatFromInt(pixels[at + 1])) / 255.0;
            const b = @as(f32, @floatFromInt(pixels[at + 2])) / 255.0;
            const a = @as(f32, @floatFromInt(pixels[at + 3])) / 255.0;
            if (a < 0.25) continue;

            const luma_px = relLumaRgb(r, g, b);
            sum_r += r;
            sum_g += g;
            sum_b += b;
            sum_luma += luma_px;
            samples += 1;
            sample_count += 1;
            const clamped = std.math.clamp(luma_px, 0, 0.9999);
            const lbin: usize = @min(15, @as(usize, @intFromFloat(@floor(clamped * 16.0))));
            luma_hist[lbin] += 1;
            if (y < top_band_h) {
                top_luma_sum += luma_px;
                top_samples += 1;
            }

            const hsv = rgbToHsv(r, g, b);
            if (hsv[1] < 0.18 or hsv[2] < 0.16 or hsv[2] > 0.98) continue;
            const idx: usize = @min(23, @as(usize, @intFromFloat(@floor(hsv[0] * 24.0))));
            const sat_w = 0.25 + hsv[1] * hsv[1];
            const val_w = 1.0 - @abs(hsv[2] - 0.62) * 0.85;
            const wt = @max(0.05, sat_w * val_w);
            bins[idx].score += wt;
            bins[idx].r += r * wt;
            bins[idx].g += g * wt;
            bins[idx].b += b * wt;
            bins[idx].weight += wt;
        }
    }
    if (samples == 0) return .{};

    var best_i: ?usize = null;
    var best_score: f32 = 0;
    for (bins, 0..) |bin, i| {
        if (bin.score > best_score and bin.weight > 0) {
            best_score = bin.score;
            best_i = i;
        }
    }

    const avg_r = sum_r / samples;
    const avg_g = sum_g / samples;
    const avg_b = sum_b / samples;
    const avg_luma = sum_luma / samples;
    const top_luma = if (top_samples > 0) top_luma_sum / top_samples else avg_luma;

    const p85_target: u32 = @max(1, (sample_count * 85 + 99) / 100);
    var accum: u32 = 0;
    var p85_luma: f32 = avg_luma;
    for (luma_hist, 0..) |cnt, bi| {
        accum += cnt;
        if (accum >= p85_target) {
            p85_luma = (@as(f32, @floatFromInt(bi)) + 0.5) / 16.0;
            break;
        }
    }

    var acc_r = avg_r;
    var acc_g = avg_g;
    var acc_b = avg_b;
    if (best_i) |bi| {
        const bin = bins[bi];
        acc_r = bin.r / bin.weight;
        acc_g = bin.g / bin.weight;
        acc_b = bin.b / bin.weight;
    }

    const thsv = rgbToHsv(avg_r, avg_g, avg_b);
    const raw_ahsv = rgbToHsv(acc_r, acc_g, acc_b);
    const dom_hue = if (best_i != null) raw_ahsv[0] else thsv[0];

    // Luminous accent for dark glass surfaces.
    const dark_acc_rgb = hsvToRgb(
        dom_hue,
        std.math.clamp(raw_ahsv[1], 0.42, 0.78),
        std.math.clamp(raw_ahsv[2], 0.72, 0.92),
    );

    // Rich deep accent for light frosted surfaces: nudge pure yellow/chartreuse
    // slightly toward warm amber so darkening keeps vibrancy instead of muddy olive.
    const light_hue: f32 = if (dom_hue >= 0.11 and dom_hue <= 0.20) 0.095 else dom_hue;
    const light_acc_rgb = hsvToRgb(
        light_hue,
        std.math.clamp(@max(raw_ahsv[1], 0.62), 0.58, 0.88),
        0.44,
    );

    // Harmonized dark & light surface tints from dominant hue.
    const tint_dark_rgb = hsvToRgb(
        dom_hue,
        std.math.clamp(thsv[1] * 0.48, 0.06, 0.26),
        0.11,
    );
    const tint_light_rgb = hsvToRgb(
        dom_hue,
        std.math.clamp(thsv[1] * 0.16, 0.02, 0.07),
        0.965,
    );

    const is_light = avg_luma > 0.46 or (avg_luma > 0.34 and (top_luma > 0.55 or p85_luma > 0.76));

    return .{
        .accent = packHex(dark_acc_rgb[0], dark_acc_rgb[1], dark_acc_rgb[2]),
        .accent_light = packHex(light_acc_rgb[0], light_acc_rgb[1], light_acc_rgb[2]),
        .tint = packHex(tint_dark_rgb[0], tint_dark_rgb[1], tint_dark_rgb[2]),
        .tint_light = packHex(tint_light_rgb[0], tint_light_rgb[1], tint_light_rgb[2]),
        .avg_luma = avg_luma,
        .top_luma = top_luma,
        .p85_luma = p85_luma,
        .is_light = is_light,
        .valid = true,
    };
}

fn packHex(r: f32, g: f32, b: f32) u24 {
    const ru: u24 = @intFromFloat(@round(std.math.clamp(r, 0, 1) * 255.0));
    const gu: u24 = @intFromFloat(@round(std.math.clamp(g, 0, 1) * 255.0));
    const bu: u24 = @intFromFloat(@round(std.math.clamp(b, 0, 1) * 255.0));
    return (ru << 16) | (gu << 8) | bu;
}

fn rgbToHsv(r: f32, g: f32, b: f32) [3]f32 {
    const max_c = @max(r, @max(g, b));
    const min_c = @min(r, @min(g, b));
    const d = max_c - min_c;
    const s: f32 = if (max_c > 0.0001) d / max_c else 0;
    var h: f32 = 0;
    if (d > 0.0001) {
        if (max_c == r) {
            h = @mod((g - b) / d, 6.0);
        } else if (max_c == g) {
            h = (b - r) / d + 2.0;
        } else {
            h = (r - g) / d + 4.0;
        }
        h /= 6.0;
        if (h < 0) h += 1.0;
    }
    return .{ h, s, max_c };
}

fn hsvToRgb(h: f32, s: f32, v: f32) [3]f32 {
    const h6 = @mod(h, 1.0) * 6.0;
    const sector: u32 = @min(5, @as(u32, @intFromFloat(@floor(h6))));
    const f = h6 - @floor(h6);
    const p = v * (1.0 - s);
    const q = v * (1.0 - f * s);
    const t = v * (1.0 - (1.0 - f) * s);
    return switch (sector) {
        0 => .{ v, t, p },
        1 => .{ q, v, p },
        2 => .{ p, v, t },
        3 => .{ p, q, v },
        4 => .{ t, p, v },
        else => .{ v, p, q },
    };
}

test "palette extracts vibrant hue and handles grayscale" {
    var blue_px: [16 * 16 * 4]u8 = undefined;
    for (0..16 * 16) |i| {
        blue_px[i * 4 + 0] = 0x20;
        blue_px[i * 4 + 1] = 0x80;
        blue_px[i * 4 + 2] = 0xE8;
        blue_px[i * 4 + 3] = 0xFF;
    }
    const p = extract(&blue_px, 16, 16);
    try std.testing.expect(p.valid);
    const b_ch = p.accent & 0xFF;
    const r_ch = (p.accent >> 16) & 0xFF;
    try std.testing.expect(b_ch > r_ch);
    try std.testing.expect(!p.is_light);

    var light_px: [8 * 8 * 4]u8 = undefined;
    @memset(&light_px, 0xEE);
    const lp = extract(&light_px, 8, 8);
    try std.testing.expect(lp.valid and lp.is_light and lp.avg_luma > 0.80);

    // Bright yellow + sunlit white frame (like bright anime wallpapers).
    var lemon_px: [16 * 16 * 4]u8 = undefined;
    for (0..16 * 16) |i| {
        if (i % 3 == 0) {
            lemon_px[i * 4 ..][0..4].* = .{ 0xF8, 0xD2, 0x26, 0xFF };
        } else if (i % 3 == 1) {
            lemon_px[i * 4 ..][0..4].* = .{ 0xFA, 0xFC, 0xF2, 0xFF };
        } else {
            lemon_px[i * 4 ..][0..4].* = .{ 0x3D, 0x6E, 0x45, 0xFF };
        }
    }
    const ylp = extract(&lemon_px, 16, 16);
    try std.testing.expect(ylp.valid and ylp.is_light);
    try std.testing.expect(ylp.p85_luma > 0.70);
}
