// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Liquid Glass optical parameter solver and zui GPU glass helpers
//! (extracted from zui-kit's glass/glass.zig without importing zui-kit).
const std = @import("std");
const zui = @import("zui");
const config = @import("../core/config.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("ui.zig");
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const Style = enum(u8) { regular, clear };

pub const Access = struct {
    dark: bool = false,
    reduce_transparency: bool = false,
    high_contrast: bool = false,
    reduce_motion: bool = false,
    /// The edge rim slider (theme.rim_k): 0 removes the specular rim.
    rim_scale: f32 = 1,
};

pub const Interaction = struct {
    hover: f32 = 0,
    press: f32 = 0,
};

pub const Options = struct {
    style: Style = .regular,
    clarity: f32 = 0,
    tint: zui.Color = .{ 0, 0, 0, 0 },
    interactive: bool = false,
    radius: f32 = 16,
    corners: ?[4]f32 = null,
    light_angle: f32 = std.math.pi * 0.5,
    merge: f32 = 0,
    panes: []const zui.GlassPane = &.{},
    /// Keep the tone of the backdrop (no luminance remap). For surfaces whose
    /// backdrop is their own translucent window fill: the remap lifts that dark
    /// tinted fill to an opaque neutral gray.
    faithful: bool = false,
};

pub const ProgressiveOptions = struct {
    blur: f32 = 14,
    start: [2]f32 = .{ 0, 0 },
    end: [2]f32 = .{ 0, 1 },
    radius: f32 = 0,
    corners: ?[4]f32 = null,
    tint: zui.Color = .{ 0, 0, 0, 0 },
};

pub const ScrollEdgeStyle = enum(u8) { soft, hard };

pub const ScrollEdge = struct {
    style: ScrollEdgeStyle = .soft,
    background: zui.Color = .{ 1, 1, 1, 1 },
    dark: bool = false,

    pub fn gradientAlpha(self: ScrollEdge) f32 {
        return if (self.style == .soft) 0.85 else 0.8245;
    }

    pub fn blurRadius(self: ScrollEdge) f32 {
        return if (self.style == .hard) 6.4 else 0;
    }

    pub fn toProgressive(self: ScrollEdge, top_edge: bool) ProgressiveOptions {
        const tint: zui.Color = .{
            self.background[0],
            self.background[1],
            self.background[2],
            self.gradientAlpha(),
        };
        return .{
            .blur = self.blurRadius(),
            .start = if (top_edge) .{ 0, 1 } else .{ 0, 0 },
            .end = if (top_edge) .{ 0, 0 } else .{ 0, 1 },
            .tint = tint,
        };
    }
};

const Curve3 = [3]f32;
const pane_blur: Curve3 = .{ 10, 5, 2 };
const pane_light_low: Curve3 = .{ 0.541, 0.35, 0.2 };
const pane_dark_low: Curve3 = .{ 0.08, 0.08, 0.06 };
const pane_dark_high: Curve3 = .{ 0.51, 0.6, 0.85 };
const pane_rim: Curve3 = .{ 0.35, 0.5, 0.5 };
const pane_bezel: Curve3 = .{ 36, 48, 48 };

fn lerp(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

fn sample3(c: Curve3, t: f32) f32 {
    const x = std.math.clamp(t, 0, 1);
    if (x <= 0.5) return lerp(c[0], c[1], x * 2);
    return lerp(c[1], c[2], (x - 0.5) * 2);
}

pub fn smoothstep(edge0: f32, edge1: f32, x: f32) f32 {
    const t = std.math.clamp((x - edge0) / (edge1 - edge0), 0, 1);
    return t * t * (3 - 2 * t);
}

pub fn clarityFactor(clarity: f32, size: [2]f32) f32 {
    const min_dim = @min(size[0], size[1]);
    return std.math.clamp(clarity, 0, 1) * smoothstep(100, 200, min_dim);
}

pub fn interactiveRect(r: Rect, opt: Options, state: Interaction, acc: Access) Rect {
    if (!opt.interactive or acc.reduce_motion) return r;
    const p = std.math.clamp(state.press, 0, 1);
    const dx = 1.1 * p;
    const dy = 0.45 * p;
    return .{ .x = r.x - dx, .y = r.y - dy, .w = r.w + 2 * dx, .h = r.h + 2 * dy };
}

pub fn interactiveRadii(opt: Options, state: Interaction, acc: Access) [4]f32 {
    var r = opt.corners orelse [4]f32{ opt.radius, opt.radius, opt.radius, opt.radius };
    if (opt.interactive and !acc.reduce_motion) {
        const grow = 0.45 * std.math.clamp(state.press, 0, 1);
        for (&r) |*v| v.* += grow;
    }
    return r;
}

pub fn toZuiGlass(opt: Options, size: [2]f32, acc: Access, state: Interaction) zui.Glass {
    const radii = interactiveRadii(opt, state, acc);
    const hover = if (opt.interactive) std.math.clamp(state.hover, 0, 1) else 0;
    var out: zui.Glass = .{
        .tint = opt.tint,
        .radii = radii,
        .light_angle = opt.light_angle,
        .merge = opt.merge,
        .panes = opt.panes,
    };
    if (opt.style == .clear) {
        out.blur = 1;
        // A dark backdrop stays dark: a 0.125 floor turns it gray.
        out.low = if (acc.dark) 0.03 else 0.125;
        out.high = 1.082;
        out.curve = 1;
        out.saturation = if (acc.dark) 1.2 else 1;
        out.rim = 0.5;
        out.bezel = 48;
    } else {
        const c = clarityFactor(opt.clarity, size);
        out.blur = sample3(pane_blur, c);
        out.bezel = sample3(pane_bezel, c);
        out.rim = sample3(pane_rim, c);
        if (acc.dark) {
            out.low = sample3(pane_dark_low, c);
            out.high = sample3(pane_dark_high, c);
            out.curve = 2;
            out.saturation = 2.2;
        } else {
            out.low = sample3(pane_light_low, c);
            out.high = 1;
            out.curve = 1.2;
            out.saturation = 1;
        }
    }
    if (opt.faithful) {
        out.low = 0;
        out.high = 1;
        out.curve = 1;
        out.saturation = if (acc.dark) 1.3 else 1.1;
    }
    out.rim += 0.18 * hover;
    out.low = std.math.clamp(out.low + 0.02 * hover, 0, 1);
    out.high = std.math.clamp(out.high + 0.02 * hover, 0, 1.5);
    if (acc.high_contrast) {
        out.rim += 0.15;
        out.rim_width = @max(out.rim_width, 1.5);
    }
    out.rim *= std.math.clamp(acc.rim_scale, 0, 2);
    return out;
}

pub fn toZuiProgressive(opt: ProgressiveOptions) zui.ProgressiveBlur {
    return .{
        .blur = @max(0, opt.blur),
        .start = opt.start,
        .end = opt.end,
        .radii = opt.corners orelse [4]f32{ opt.radius, opt.radius, opt.radius, opt.radius },
        .tint = opt.tint,
    };
}

pub fn currentAccess() Access {
    return .{
        .dark = !theme.is_light,
        .reduce_motion = !config.animOn(),
        .rim_scale = theme.rim_k,
    };
}

/// Emit a zui GPU Liquid Glass refraction pass over `r` using the current
/// theme accessibility state. When `has_backdrop` is false (transparent
/// Wayland layer surface), `alpha` keeps the compositor blur visible while
/// preserving Snell-lens bevel & specular rim optics.
pub fn drawPane(ui: *Ui, r: Rect, opt: Options, state: Interaction, alpha: f32) void {
    if (r.w <= 0 or r.h <= 0 or alpha <= 0.001) return;
    const acc = currentAccess();
    const target = interactiveRect(r, opt, state, acc);
    const resolved = toZuiGlass(opt, .{ target.w, target.h }, acc, state);
    var clip_r: f32 = 0;
    for (resolved.radii) |rv| clip_r = @max(clip_r, rv);
    ui.push(0, .{
        .clip = .{ .rect = target, .radius = clip_r },
        .alpha = std.math.clamp(alpha, 0, 1),
        .glass = &resolved,
    });
    ui.pop();
}

/// Emit a zui GPU progressive edge blur (e.g. scroll top/bottom soft fade).
pub fn drawProgressive(ui: *Ui, r: Rect, opt: ProgressiveOptions, alpha: f32) void {
    if (r.w <= 0 or r.h <= 0 or alpha <= 0.001) return;
    const pb = toZuiProgressive(opt);
    var clip_r: f32 = 0;
    for (pb.radii) |rv| clip_r = @max(clip_r, rv);
    ui.push(0, .{
        .clip = .{ .rect = r, .radius = clip_r },
        .alpha = std.math.clamp(alpha, 0, 1),
        .progressive_blur = &pb,
    });
    ui.pop();
}

/// Diameter of the light that follows the pointer over window glass (logical px).
const light_d: f32 = 440;

/// Backdrop of Settings in Liquid Glass: the window fill is translucent and the
/// compositor shows the blurred wallpaper through it. On top only a faint top
/// light and a broad soft light that glides after the pointer.
pub fn drawWindowBackdrop(ui: *Ui, r: Rect) void {
    const dark = !theme.is_light;
    ui.gradient(.{ .x = r.x, .y = r.y, .w = r.w, .h = @min(r.h, 240) }, 0, 180, &.{
        .{ .color = theme.rgb(0xFFFFFF, if (dark) 0.05 else 0.22), .position = 0 },
        .{ .color = theme.rgb(0xFFFFFF, 0), .position = 1 },
    });
    pointerLight(ui, r, ui_mod.tag("liquid.window.light", 0), if (dark) 0.025 else 0.10);
}

/// A glass pane over the window's own translucent fill (Settings in Liquid
/// Glass). The wallpaper shows through, so the pane stays thin: a faint lift,
/// a bevel that catches light at the top and refracts it at the bottom, a lens
/// rim, and a soft light that follows the pointer. `fill` null: the default
/// card lift; else that tint (popovers that need more cover).
pub fn drawWindowPane(ui: *Ui, r: Rect, radius: f32, t: zui.Tag, fill: ?zui.Color) void {
    if (r.w <= 0 or r.h <= 0) return;
    const dark = !theme.is_light;
    const lift = fill orelse if (dark)
        theme.rgb(theme.mixHex(0xFFFFFF, theme.ambient_hex, 0.10), 0.06)
    else
        theme.rgb(0xFFFFFF, 0.34);
    ui.push(0, .{ .clip = .{ .rect = r, .radius = radius } });
    ui.box(0, r, 0, lift);
    const top_h = @min(r.h * 0.5, 26);
    ui.gradient(.{ .x = r.x, .y = r.y, .w = r.w, .h = top_h }, 0, 180, &.{
        .{ .color = theme.rgb(0xFFFFFF, if (dark) 0.08 else 0.36), .position = 0 },
        .{ .color = theme.rgb(0xFFFFFF, 0), .position = 1 },
    });
    const bot_h = @min(r.h * 0.4, 18);
    ui.gradient(.{ .x = r.x, .y = r.y + r.h - bot_h, .w = r.w, .h = bot_h }, 0, 180, &.{
        .{ .color = theme.rgb(0xFFFFFF, 0), .position = 0 },
        .{ .color = theme.rgb(0xFFFFFF, if (dark) 0.04 else 0.18), .position = 1 },
    });
    pointerLight(ui, r, t, if (dark) 0.06 else 0.22);
    ui.pop();
    lensRim(ui, r, radius);
}

/// Soft light under the pointer (ui.pointer, window coordinates). With a tag
/// it glides after the pointer, so the glass seems to flow with it.
fn pointerLight(ui: *Ui, r: Rect, t: zui.Tag, strength: f32) void {
    const p = ui.pointer orelse return;
    const o = ui.toWindow(.{});
    const lx = p[0] - o.x;
    const ly = p[1] - o.y;
    const half = light_d * 0.5;
    if (lx < r.x - half or lx > r.x + r.w + half) return;
    if (ly < r.y - half or ly > r.y + r.h + half) return;
    ui.scene.item(t, .{ .box = .{
        .rect = .{ .x = lx - half, .y = ly - half, .w = light_d, .h = light_d },
        .fill = .{ .gradient = .{ .radial = .{
            .center = .{ 0.5, 0.5 },
            .radius = .{ 0.5, 0.5 },
            .stops = &.{
                .{ .color = theme.rgb(0xFFFFFF, strength), .position = 0 },
                .{ .color = theme.rgb(0xFFFFFF, strength * 0.35), .position = 0.4 },
                .{ .color = theme.rgb(0xFFFFFF, 0), .position = 1 },
            },
        } } },
        .ease = if (t != 0 and ui.canEase(t)) theme.glide else null,
    } });
}

/// Lens rim of window glass: bright where the light enters (top), faint along
/// the sides, a refracted highlight at the bottom. Scales with the rim slider.
fn lensRim(ui: *Ui, r: Rect, radius: f32) void {
    const k = theme.rim_k;
    if (k <= 0.004) return;
    const dark = !theme.is_light;
    const hi = @min(1.0, (if (dark) @as(f32, 0.42) else 0.95) * k);
    const lo = @min(1.0, (if (dark) @as(f32, 0.12) else 0.50) * k);
    ui.ring(r, radius, 1, &.{
        .{ .color = theme.rgb(0xFFFFFF, hi), .position = 0 },
        .{ .color = theme.rgb(0xFFFFFF, hi * 0.30), .position = 0.22 },
        .{ .color = theme.rgb(0xFFFFFF, hi * 0.10), .position = 0.62 },
        .{ .color = theme.rgb(0xFFFFFF, lo), .position = 1 },
    });
}

test "liquid glass resolves light dark clear interactive and progressive parameters" {
    const light = toZuiGlass(.{}, .{ 240, 240 }, .{}, .{});
    try std.testing.expectApproxEqAbs(@as(f32, 10), light.blur, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.541), light.low, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 36), light.bezel, 0.001);

    const clear_g = toZuiGlass(.{ .style = .clear }, .{ 240, 240 }, .{}, .{});
    try std.testing.expectApproxEqAbs(@as(f32, 1), clear_g.blur, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.082), clear_g.high, 0.001);

    const dark_hc = toZuiGlass(
        .{ .interactive = true },
        .{ 240, 240 },
        .{ .dark = true, .high_contrast = true },
        .{ .hover = 1, .press = 1 },
    );
    try std.testing.expect(dark_hc.rim > 0.65);
    try std.testing.expect(dark_hc.rim_width >= 1.5);
    try std.testing.expectApproxEqAbs(@as(f32, 2.2), dark_hc.saturation, 0.001);

    // A faithful pane keeps the tone of its backdrop; rim 0 removes the rim.
    const own = toZuiGlass(.{ .faithful = true }, .{ 240, 240 }, .{ .dark = true }, .{});
    try std.testing.expectApproxEqAbs(@as(f32, 0), own.low, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1), own.high, 0.001);
    const no_rim = toZuiGlass(.{}, .{ 240, 240 }, .{ .dark = true, .rim_scale = 0 }, .{});
    try std.testing.expectApproxEqAbs(@as(f32, 0), no_rim.rim, 0.001);
    const clear_dark = toZuiGlass(.{ .style = .clear }, .{ 240, 240 }, .{ .dark = true }, .{});
    try std.testing.expect(clear_dark.low < 0.05);

    const expanded = interactiveRect(
        .{ .x = 10, .y = 20, .w = 100, .h = 40 },
        .{ .interactive = true },
        .{ .press = 1 },
        .{},
    );
    try std.testing.expectApproxEqAbs(@as(f32, 102.2), expanded.w, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 40.9), expanded.h, 0.001);

    const edge: ScrollEdge = .{
        .style = .hard,
        .background = .{ 0.1, 0.1, 0.12, 1 },
        .dark = true,
    };
    const pb = toZuiProgressive(edge.toProgressive(true));
    try std.testing.expectApproxEqAbs(@as(f32, 6.4), pb.blur, 0.001);
}
