// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The drawing kit of every shell surface. A view builds its whole scene in
//! one call with a Ui: glass panels (design 5.2), text, icons, pictures and
//! hit regions. The surface keeps the hit regions for pointer routing and
//! gives the view the hovered and pressed ids for the next build.
const std = @import("std");
const zui = @import("zui");
const theme = @import("../theme.zig");
const text_mod = @import("../core/text.zig");
const font_fallback = @import("../core/font_fallback.zig");
const config = @import("../core/config.zig");
pub const icons = @import("icons.zig");
pub const liquid = @import("liquid.zig");
pub const motion = @import("motion.zig");
pub const Icon = icons.Icon;
pub const Weight = text_mod.Weight;
pub const Align = text_mod.Align;
pub const Rect = zui.Rect;

pub fn inset(r: Rect, d: f32) Rect {
    return .{ .x = r.x + d, .y = r.y + d, .w = @max(0, r.w - 2 * d), .h = @max(0, r.h - 2 * d) };
}

pub fn insetXY(r: Rect, dx: f32, dy: f32) Rect {
    return .{ .x = r.x + dx, .y = r.y + dy, .w = @max(0, r.w - 2 * dx), .h = @max(0, r.h - 2 * dy) };
}

pub fn row(r: Rect, y: f32, h: f32) Rect {
    return .{ .x = r.x, .y = r.y + y, .w = r.w, .h = h };
}

pub fn col(r: Rect, x: f32, w: f32) Rect {
    return .{ .x = r.x + x, .y = r.y, .w = w, .h = r.h };
}

pub fn centered(r: Rect, w: f32, h: f32) Rect {
    return .{ .x = r.x + (r.w - w) / 2, .y = r.y + (r.h - h) / 2, .w = w, .h = h };
}

pub fn contains(r: Rect, p: [2]f32) bool {
    return p[0] >= r.x and p[0] < r.x + r.w and p[1] >= r.y and p[1] < r.y + r.h;
}

pub const Hit = struct { rect: Rect, id: u32 };
pub const Blur = extern struct { x: i16, y: i16, w: u16, h: u16, r: u16 };

fn blurCornerInset(r: i32, dy: i32) i32 {
    const d = r - dy;
    const sq: u32 = @intCast(@max(0, r * r - d * d));
    return r - @as(i32, @intCast(std.math.sqrt(sq)));
}

/// Emit axis-aligned horizontal strips inscribed in the rounded blur box `b`,
/// stepping one logical scanline at a time (and merging identical rows) so
/// large-radius Dock and capsule corners have smooth blur without staircases.
pub fn emitBlurRects(
    b: Blur,
    ctx: anytype,
    comptime add: fn (@TypeOf(ctx), i32, i32, i32, i32) void,
) void {
    const x: i32 = b.x;
    const y: i32 = b.y;
    const w: i32 = b.w;
    const h: i32 = b.h;
    if (w <= 0 or h <= 0) return;
    const r: i32 = @min(@as(i32, b.r), @divTrunc(@min(w, h), 2));
    if (r <= 2) {
        add(ctx, x, y, w, h);
        return;
    }
    if (h > 2 * r) add(ctx, x, y + r, w, h - 2 * r);
    var dy: i32 = 0;
    while (dy < r) {
        const ins = blurCornerInset(r, dy);
        var run: i32 = 1;
        while (dy + run < r and blurCornerInset(r, dy + run) == ins) : (run += 1) {}
        if (w > 2 * ins) {
            add(ctx, x + ins, y + dy, w - 2 * ins, run);
            add(ctx, x + ins, y + h - dy - run, w - 2 * ins, run);
        }
        dy += run;
    }
}

/// Move `v` toward `target` for one frame of `dt_ms`. The step is exponential with the
/// time constant `tau_ms`. Less than 0.5 from the target: the result is the target.
pub fn approach(v: f32, target: f32, dt_ms: f32, tau_ms: f32) f32 {
    if (tau_ms <= 0 or @abs(target - v) < 0.5) return target;
    const next = v + (target - v) * (1 - @exp(-@max(0, dt_ms) / tau_ms));
    return if (@abs(target - next) < 0.5) target else next;
}

/// The time step for `approach` in a build at `now_ns`. `last_ns` holds the time of the
/// build before. A long time since that build: a motion starts, and the step is one frame.
pub fn frameMs(now_ns: u64, last_ns: *u64) f32 {
    const dt = now_ns -| last_ns.*;
    last_ns.* = now_ns;
    if (dt > 100 * std.time.ns_per_ms) return 16;
    return @as(f32, @floatFromInt(dt)) / std.time.ns_per_ms;
}

pub fn animOn() bool {
    return config.animOn();
}

pub fn glide() ?zui.Ease {
    return if (animOn()) theme.glide else null;
}

pub const Level = enum { l1, l2, l3 };

/// A stable tag from a name and an index (items with ease, animated groups).
pub fn tag(comptime name: []const u8, index: u32) zui.Tag {
    const base: u32 = comptime @truncate(std.hash.Wyhash.hash(0, name));
    return (base & 0xffff0000) | (index & 0xffff) | 1;
}

pub const Scope = struct {
    world: [6]f32 = .{ 1, 0, 0, 1, 0, 0 },
    clip: ?Rect = null,

    pub fn enter(sc: Scope, group: zui.Group) Scope {
        const world = mulAffine(sc.world, group.transform);
        const clip = if (group.clip) |c| blk: {
            const box = transformRect(world, c.rect);
            break :blk if (sc.clip) |old| old.overlap(box) else box;
        } else sc.clip;
        return .{ .world = world, .clip = clip };
    }
};

fn mulAffine(a: [6]f32, b: [6]f32) [6]f32 {
    return .{
        a[0] * b[0] + a[2] * b[1],
        a[1] * b[0] + a[3] * b[1],
        a[0] * b[2] + a[2] * b[3],
        a[1] * b[2] + a[3] * b[3],
        a[0] * b[4] + a[2] * b[5] + a[4],
        a[1] * b[4] + a[3] * b[5] + a[5],
    };
}

fn applyAffine(m: [6]f32, p: [2]f32) [2]f32 {
    return .{ m[0] * p[0] + m[2] * p[1] + m[4], m[1] * p[0] + m[3] * p[1] + m[5] };
}

fn transformRect(m: [6]f32, r: Rect) Rect {
    if (m[1] == 0 and m[2] == 0) {
        const a = applyAffine(m, .{ r.x, r.y });
        const b = applyAffine(m, .{ r.x + r.w, r.y + r.h });
        return .{ .x = @min(a[0], b[0]), .y = @min(a[1], b[1]), .w = @abs(b[0] - a[0]), .h = @abs(b[1] - a[1]) };
    }
    var low = [2]f32{ std.math.inf(f32), std.math.inf(f32) };
    var high = [2]f32{ -std.math.inf(f32), -std.math.inf(f32) };
    for ([4][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |c| {
        const p = applyAffine(m, .{ r.x + c[0] * r.w, r.y + c[1] * r.h });
        low[0] = @min(low[0], p[0]);
        low[1] = @min(low[1], p[1]);
        high[0] = @max(high[0], p[0]);
        high[1] = @max(high[1], p[1]);
    }
    return .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
}

pub const Ui = struct {
    canvas: *zui.Canvas,
    scene: *zui.Scene,
    text: *text_mod.Text,
    glyphs: *text_mod.Glyphs,
    arena: std.mem.Allocator,
    hits: *std.ArrayList(Hit),
    gpa: std.mem.Allocator,
    scale: f32,
    width: f32,
    height: f32,
    hover: u32 = 0,
    pressed: u32 = 0,
    scrolling: bool = false,
    now_ns: u64 = 0,
    /// Set when a picture is not uploaded yet: the surface rebuilds next frame.
    retry: bool = false,
    scope: Scope = .{},
    scopes: [16]Scope = undefined,
    scope_depth: usize = 0,
    blurs: *[32]Blur = undefined,
    blur_n: *usize = undefined,
    blur_on: bool = false,
    /// True when the surface already rendered an opaque backdrop (wallpaper
    /// or window gradient) beneath glass panels, enabling full Snell-lens
    /// refraction in zui's GPU glass shader.
    has_backdrop: bool = false,
    /// The backdrop is the surface's own translucent window fill (Settings),
    /// not an opaque wallpaper: glass keeps its tone and stays translucent.
    self_backdrop: bool = false,
    /// Pointer position in window coordinates, for glass that reacts to it.
    pointer: ?[2]f32 = null,

    pub fn bounds(ui: *const Ui) Rect {
        return .{ .w = ui.width, .h = ui.height };
    }

    pub fn snap(ui: *const Ui, v: f32) f32 {
        if (ui.scale <= 0) return v;
        return @round(v * ui.scale) / ui.scale;
    }

    pub fn toWindow(ui: *const Ui, r: Rect) Rect {
        return transformRect(ui.scope.world, r);
    }

    pub fn fmt(ui: *Ui, comptime format: []const u8, args: anytype) []const u8 {
        return std.fmt.allocPrint(ui.arena, format, args) catch "";
    }

    pub fn hit(ui: *Ui, r: Rect, id: u32) void {
        var wr = transformRect(ui.scope.world, r);
        if (ui.scope.clip) |c| wr = wr.overlap(c);
        if (wr.w <= 0 or wr.h <= 0) return;
        ui.hits.append(ui.gpa, .{ .rect = wr, .id = id }) catch {};
    }

    pub fn blur(ui: *Ui, r: Rect, radius: f32) void {
        if (!ui.blur_on or ui.blur_n.* >= ui.blurs.len) return;
        var wr = transformRect(ui.scope.world, r);
        if (ui.scope.clip) |clp| wr = wr.overlap(clp);
        const pad_in: f32 = if (radius > 2 and wr.w > 4 and wr.h > 4) 1 else 0;
        const br = inset(wr, pad_in);
        const x0: i32 = @intFromFloat(@round(br.x));
        const y0: i32 = @intFromFloat(@round(br.y));
        const w: i32 = @as(i32, @intFromFloat(@round(br.x + br.w))) - x0;
        const h: i32 = @as(i32, @intFromFloat(@round(br.y + br.h))) - y0;
        if (w <= 0 or h <= 0) return;
        const r_eff = @max(@as(f32, 0), radius - pad_in);
        const rad: u16 = @intFromFloat(@round(std.math.clamp(r_eff, 0, @min(br.w, br.h) * 0.5)));
        ui.blurs[ui.blur_n.*] = .{
            .x = @intCast(std.math.clamp(x0, -32768, 32767)),
            .y = @intCast(std.math.clamp(y0, -32768, 32767)),
            .w = @intCast(@min(w, 65535)), .h = @intCast(@min(h, 65535)), .r = rad,
        };
        ui.blur_n.* += 1;
    }

    pub fn push(ui: *Ui, t: zui.Tag, group: zui.Group) void {
        if (ui.scope_depth < ui.scopes.len) ui.scopes[ui.scope_depth] = ui.scope;
        ui.scope_depth += 1;
        ui.scope = ui.scope.enter(group);
        ui.scene.push(t, group);
    }

    pub fn pop(ui: *Ui) void {
        if (ui.scope_depth > 0) {
            ui.scope_depth -= 1;
            if (ui.scope_depth < ui.scopes.len) ui.scope = ui.scopes[ui.scope_depth];
        }
        ui.scene.pop();
    }

    pub fn canEase(ui: *const Ui, t: zui.Tag) bool {
        return t != 0 and animOn() and !ui.scrolling;
    }

    pub fn box(ui: *Ui, t: zui.Tag, r: Rect, radius: f32, fill: zui.Color) void {
        ui.scene.item(t, .{ .box = .{
            .rect = r,
            .radii = @splat(radius),
            .fill = .{ .color = fill },
            .ease = if (ui.canEase(t)) theme.fast else null,
        } });
    }

    pub fn boxEdge(
        ui: *Ui, t: zui.Tag, r: Rect, radius: f32, fill: zui.Color, edge: zui.Color,
    ) void {
        ui.scene.item(t, .{ .box = .{
            .rect = r,
            .radii = @splat(radius),
            .fill = .{ .color = fill },
            .edge = .{ .color = edge, .width = 1 },
            .ease = if (ui.canEase(t)) theme.fast else null,
        } });
    }

    /// A box that glides (spring) to a new rectangle: indicators, sliders.
    pub fn glide(ui: *Ui, t: zui.Tag, r: Rect, radius: f32, fill: zui.Color) void {
        ui.scene.item(t, .{ .box = .{
            .rect = r,
            .radii = @splat(radius),
            .fill = .{ .color = fill },
            .ease = if (ui.canEase(t)) theme.glide else null,
        } });
    }

    pub fn gradient(ui: *Ui, r: Rect, radius: f32, angle: f32, stops: []const zui.Stop) void {
        ui.scene.item(0, .{ .box = .{ .rect = r, .radii = @splat(radius), .fill = .{ .gradient = .{ .linear = .{ .angle_degrees = angle, .stops = stops } } } } });
    }

    pub fn shadow(ui: *Ui, r: Rect, radius: f32, color: zui.Color, soft: f32, dy: f32) void {
        const sh: zui.Shadow = .{ .color = color, .offset = .{ 0, dy }, .blur = soft, .spread = 0 };
        ui.scene.item(0, .{ .shadow = .{ .rect = r, .radii = @splat(radius), .shadow = sh } });
    }

    pub fn glideShadow(
        ui: *Ui, t: zui.Tag, r: Rect, radius: f32, color: zui.Color, soft: f32, dy: f32,
    ) void {
        ui.scene.item(t, .{ .shadow = .{
            .rect = r,
            .radii = @splat(radius),
            .shadow = .{ .color = color, .offset = .{ 0, dy }, .blur = soft, .spread = 0 },
            .ease = if (ui.canEase(t)) theme.glide else null,
        } });
    }

    /// Glass panel (design 5.2): drop shadow, tint, outer stroke, top-lit
    /// rim (ring path with a vertical gradient), bottom inner shadow, and a
    /// sheen on L3. In Liquid Glass theme, invokes zui's GPU Snell-lens shader.
    pub fn glass(ui: *Ui, r: Rect, level: Level, radius: f32) void {
        ui.blur(r, radius);
        if (theme.is_liquid) {
            ui.drawLiquidGlass(r, level, radius);
            return;
        }
        // A transparent layer: the compositor blurs every pixel above its
        // ignore_alpha (0.12), so a stronger shadow became a blurred dirty halo.
        const sh_cap: f32 = if (ui.has_backdrop) 1.0 else 0.10;
        switch (level) {
            .l1 => {
                ui.box(0, r, radius, theme.glass_l1);
                return;
            },
            .l2 => ui.shadow(r, radius, theme.alpha(
                theme.drop_shadow,
                @min(theme.drop_shadow[3], sh_cap),
            ), 24, 8),
            .l3 => ui.shadow(r, radius, theme.rgb(0, @min(0.22, sh_cap)), 40, 12),
        }
        // No box edge under the ring: the two strokes did not meet on the curve
        // and drew a doubled, uneven corner.
        ui.box(0, r, radius, if (level == .l3) theme.glass_l3 else theme.glass_l2);
        const rk = theme.rim_k;
        const top: f32 = (if (level == .l3) @as(f32, 0.32) else 0.28) * rk;
        if (rk > 0.004) ui.ring(r, radius, 1, &.{
            .{ .color = theme.rgb(0xFFFFFF, @min(1, top)), .position = 0 },
            .{ .color = theme.rgb(0xFFFFFF, 0.10 * rk), .position = 0.35 },
            .{ .color = theme.rgb(0xFFFFFF, 0.05 * rk), .position = 1 },
        });
        // The inner shadow covers the lowest (radius + 2) * 0.18 px. The band
        // is 2 * radius high: a lower band gets a smaller corner radius than
        // the glass, and its corners then show outside the glass corners.
        const band_h = @min(r.h, @max(radius + 2, radius * 2));
        const shade_at = if (band_h > 0) 1 - @min(1, (radius + 2) * 0.18 / band_h) else 0;
        // On dark glass the black shade only muddies the lower corners.
        const band: Rect = .{ .x = r.x, .y = r.y + r.h - band_h, .w = r.w, .h = band_h };
        if (theme.is_light) ui.gradient(band, radius, 180, &.{
            .{ .color = theme.rgb(0, 0), .position = 0 },
            .{ .color = theme.rgb(0, 0), .position = shade_at },
            .{ .color = theme.inner_shadow, .position = 1 },
        });
        if (level == .l3) ui.gradient(row(r, 0, r.h * 0.45), radius, 180, &.{
            .{ .color = theme.sheen, .position = 0 },
            .{ .color = theme.rgb(0xFFFFFF, 0), .position = 1 },
        });
    }

    /// Shared Liquid Glass surface renderer:
    /// - With opaque backdrop (`ui.has_backdrop`): GPU Snell-lens refraction & blur.
    /// - On transparent Wayland layers (`!ui.has_backdrop`): compositor blur + crystal
    ///   translucent tint + diagonal specular sheen + multi-stop bevel rim.
    pub fn drawLiquidChrome(
        ui: *Ui,
        r: Rect,
        radius: f32,
        fill: zui.Color,
        level: Level,
        with_shadow: bool,
    ) void {
        // On a transparent layer the compositor blurs every pixel above its
        // ignore_alpha (0.12): a stronger shadow got blurred into a dirty halo
        // around the corners. Keep the shadow under that threshold there.
        const sh_cap: f32 = if (ui.has_backdrop) 1.0 else 0.10;
        if (with_shadow) switch (level) {
            .l1 => {},
            .l2 => {
                const sa = @min(theme.drop_shadow[3], sh_cap);
                ui.shadow(r, radius, theme.alpha(theme.drop_shadow, sa), 24, 7);
            },
            .l3 => {
                const sa: f32 = @min(if (theme.is_light) @as(f32, 0.16) else 0.26, sh_cap);
                ui.shadow(r, radius, theme.rgb(0, sa), 38, 10);
            },
        };
        if (ui.has_backdrop and ui.self_backdrop) {
            // Over the window's own translucent fill: thin glass, the wallpaper shows through.
            liquid.drawWindowPane(ui, r, radius, 0, fill);
            return;
        }
        if (ui.has_backdrop) {
            const tint_a: f32 = if (theme.is_light) 0.24 else 0.34;
            liquid.drawPane(ui, r, .{
                .style = if (level == .l1) .clear else .regular,
                .clarity = if (level == .l3) 0.25 else 0.42,
                .radius = radius,
                .tint = theme.alpha(fill, tint_a),
                .light_angle = std.math.pi * 0.38,
            }, .{}, 1.0);
        } else {
            ui.blur(r, radius);
            // No box edge: the lens ring below is the edge. Both together drew a
            // doubled, uneven line on the corners.
            ui.box(0, r, radius, fill);
            // A specular wash from the top left; no accent tint (it showed as a
            // colored smudge in the corners).
            const hi_a: f32 = if (theme.is_light) 0.30 else 0.10;
            ui.gradient(r, radius, 150, &.{
                .{ .color = theme.rgb(0xFFFFFF, hi_a), .position = 0 },
                .{ .color = theme.rgb(0xFFFFFF, 0), .position = 0.55 },
                .{ .color = theme.rgb(0xFFFFFF, hi_a * 0.25), .position = 1 },
            });
        }
        const rk = theme.rim_k;
        const rim_hi = if (level == .l3) theme.rim_top[3] else theme.rim_top[3] * 0.85;
        const mid_a: f32 = (if (theme.is_light) @as(f32, 0.18) else 0.06) * rk;
        if (rim_hi > 0.004) ui.ring(r, radius, 1, &.{
            .{ .color = theme.rgb(0xFFFFFF, @min(1.0, rim_hi)), .position = 0 },
            .{ .color = theme.rgb(0xFFFFFF, @min(1.0, rim_hi * 0.35)), .position = 0.3 },
            .{ .color = theme.rgb(0xFFFFFF, mid_a), .position = 0.7 },
            .{ .color = theme.rgb(0xFFFFFF, @min(0.55, rim_hi * 0.22)), .position = 1 },
        });
        const sheen_h = @min(r.h, @max(radius * 2, r.h * 0.42));
        if (sheen_h > 4) ui.gradient(row(r, 0, sheen_h), radius, 180, &.{
            .{ .color = theme.sheen, .position = 0 },
            .{ .color = theme.rgb(0xFFFFFF, 0), .position = 1 },
        });
    }

    pub fn drawLiquidGlass(ui: *Ui, r: Rect, level: Level, radius: f32) void {
        const base = switch (level) {
            .l1 => theme.glass_l1,
            .l2 => theme.glass_l2,
            .l3 => theme.glass_l3,
        };
        ui.drawLiquidChrome(r, radius, base, level, true);
    }

    /// Settings form card container: uses zui GPU Liquid Glass refraction in
    /// Liquid Glass theme, and crisp standard card fill otherwise.
    pub fn settingsCard(ui: *Ui, r: Rect, radius: f32, index: u32) void {
        if (!theme.is_liquid) {
            ui.boxEdge(0, r, radius, theme.card, theme.outline);
            return;
        }
        if (ui.has_backdrop and ui.self_backdrop) {
            liquid.drawWindowPane(ui, r, radius, tag("settings.card.light", index), null);
            return;
        }
        const tint_c = if (theme.is_light)
            theme.rgb(0xFFFFFF, 0.34)
        else
            theme.alpha(theme.glass_l2, 0.38);
        ui.drawLiquidChrome(r, radius, tint_c, .l2, true);
    }

    /// A line chart of values (0..1, oldest first) in r, made of boxes.
    /// Boxes use no atlas space. A path chart gets a new shape with each
    /// sample, and these shapes fill the shared path atlas. Then zui skips
    /// icons that are not in the atlas yet.
    pub fn sparkline(
        ui: *Ui,
        r: Rect,
        values: []const f32,
        color: zui.Color,
        width: f32,
        fill_alpha: f32,
    ) void {
        if (values.len < 2 or r.w <= 0 or r.h <= 0) return;
        const n = @min(values.len, 121);
        const tail = values[values.len - n ..];
        const step = r.w / @as(f32, @floatFromInt(n - 1));
        const fill = theme.alpha(color, fill_alpha);
        var from = [2]f32{ r.x, r.y + r.h * (1 - std.math.clamp(tail[0], 0, 1)) };
        for (tail[1..], 1..) |value, i| {
            const x = r.x + step * @as(f32, @floatFromInt(i));
            const to = [2]f32{ x, r.y + r.h * (1 - std.math.clamp(value, 0, 1)) };
            const dx = to[0] - from[0];
            const dy = to[1] - from[1];
            const len = @sqrt(dx * dx + dy * dy);
            // Local x runs along the segment, local y points below it.
            const turn = [6]f32{ dx / len, dy / len, -dy / len, dx / len, from[0], from[1] };
            const reach = r.h + len;
            // The area below the segment: a large turned box, cut to the column of the segment.
            ui.push(0, .{ .clip = .{ .rect = .{ .x = from[0], .y = r.y, .w = dx, .h = r.h } } });
            ui.push(0, .{ .transform = turn });
            const area = Rect{ .x = -reach, .y = 0, .w = len + 2 * reach, .h = reach };
            ui.scene.item(0, .{ .box = .{ .rect = area, .fill = .{ .color = fill } } });
            ui.pop();
            ui.pop();
            ui.push(0, .{ .transform = turn });
            ui.scene.item(0, .{ .box = .{
                .rect = .{ .x = -width / 2, .y = -width / 2, .w = len + width, .h = width },
                .radii = @splat(width / 2),
                .fill = .{ .color = color },
            } });
            ui.pop();
            from = to;
        }
    }

    /// A ring of width w inside the rounded rectangle r, filled with a
    /// vertical gradient. The straight sides are boxes. Only the ends that
    /// have the corners are paths. Each end is drawn in local coordinates
    /// under a translation to a device pixel, so its path depends only on
    /// the radius, the width and the scale. zui rasterizes it once and keeps
    /// it in the path atlas. A ring made of one path needs a mask as large
    /// as r for each size and each position of r. Such masks fill the path
    /// atlas, and zui then draws no new path (new icons do not show).
    pub fn ring(ui: *Ui, r: Rect, radius: f32, w: f32, stops: []const zui.Stop) void {
        if (r.w <= 0 or r.h <= 0 or w <= 0 or stops.len == 0) return;
        const s: f32 = if (ui.scale > 0) ui.scale else 1;
        const k = @max(0, @min(radius, @min(r.w, r.h) / 2));
        const xs = RingSpan.of(r.x, r.x + r.w, @max(k, w), s);
        const ys = RingSpan.of(r.y, r.y + r.h, @max(k, w), s);
        if (@max(xs.longest(), ys.longest()) >= @as(f32, @floatFromInt(zui.glyph_side)) - 2) {
            // An end that is too large for the path atlas: a box edge with one color.
            ui.scene.item(0, .{ .box = .{
                .rect = inset(r, w * 0.5), .radii = @splat(@max(0, radius - w * 0.5)),
                .fill = .{ .color = theme.clear }, .edge = .{ .color = stops[0].color, .width = w },
            } });
            return;
        }
        // The edges of the ring, in steps of 1/4 device pixel.
        const left = (xs.lo + xs.e0) / s;
        const right = (xs.hi - xs.e1) / s;
        const top = (ys.lo + ys.e0) / s;
        const bottom = (ys.hi - ys.e1) / s;
        const high = @max(bottom - top, 0.001);
        var buf: [8]zui.Stop = undefined;
        for (xs.ends()) |xe| for (ys.ends()) |ye| {
            var commands: [20]zui.Command = undefined;
            const part = ringPart(&commands, xs, ys, xe, ye, k, w, s);
            const t0 = (part.y + part.top - top) / high;
            const t1 = (part.y + part.bottom - top) / high;
            ui.push(0, .{ .transform = .{ 1, 0, 0, 1, part.x, part.y } });
            ui.scene.item(0, .{ .path = .{
                .commands = part.commands,
                .rule = .even_odd,
                .fill = ringFill(&buf, stops, t0, t1),
            } });
            ui.pop();
        };
        // The straight sides between the ends. Their ends are on device pixels.
        const x0 = (xs.lo + xs.c0) / s;
        const x1 = (xs.hi - xs.c1) / s;
        if (!xs.merged and x1 > x0) {
            const t = w / high;
            ui.scene.item(0, .{ .box = .{
                .rect = .{ .x = x0, .y = top, .w = x1 - x0, .h = w },
                .fill = ringFill(&buf, stops, 0, t),
            } });
            ui.scene.item(0, .{ .box = .{
                .rect = .{ .x = x0, .y = bottom - w, .w = x1 - x0, .h = w },
                .fill = ringFill(&buf, stops, 1 - t, 1),
            } });
        }
        const y0 = (ys.lo + ys.c0) / s;
        const y1 = (ys.hi - ys.c1) / s;
        if (!ys.merged and y1 > y0) {
            const fill = ringFill(&buf, stops, (y0 - top) / high, (y1 - top) / high);
            ui.scene.item(0, .{ .box = .{
                .rect = .{ .x = left, .y = y0, .w = w, .h = y1 - y0 }, .fill = fill,
            } });
            ui.scene.item(0, .{ .box = .{
                .rect = .{ .x = right - w, .y = y0, .w = w, .h = y1 - y0 }, .fill = fill,
            } });
        }
    }

    pub fn label(ui: *Ui, r: Rect, value: []const u8, size: f32, color: zui.Color, weight: Weight, alignment: Align) void {
        ui.text.draw(ui.glyphs, ui.canvas, ui.scene, .{
            .rect = .{ r.x, r.y, r.w, r.h },
            .value = value,
            .size = size,
            .weight = weight,
            .alignment = alignment,
            .color = color,
        }, ui.scale);
    }

    /// Text cut with an ellipsis so it fits the width.
    pub fn fitted(ui: *Ui, r: Rect, value: []const u8, size: f32, color: zui.Color, weight: Weight, alignment: Align) void {
        ui.label(r, ui.fit(value, r.w, size, weight), size, color, weight, alignment);
    }

    pub fn fit(ui: *Ui, value: []const u8, w: f32, size: f32, weight: Weight) []const u8 {
        if (value.len == 0 or w <= 0) return "";
        if (ui.textWidth(value, size, weight) <= w) return value;
        // O(log L) binary search over UTF-8 codepoint boundaries using a stack buffer.
        var stack: [512]u8 = undefined;
        var lo: usize = 0;
        var hi: usize = @min(value.len - 1, stack.len - 4);
        while (hi > 0 and (value[hi] & 0xC0) == 0x80) hi -= 1;
        var best: usize = 0;
        while (lo <= hi) {
            var mid = lo + (hi - lo) / 2;
            while (mid > lo and (value[mid] & 0xC0) == 0x80) mid -= 1;
            const cut = std.fmt.bufPrint(&stack, "{s}…", .{value[0..mid]}) catch break;
            if (ui.textWidth(cut, size, weight) <= w) {
                best = mid;
                var next = mid + 1;
                while (next <= hi and next < value.len and (value[next] & 0xC0) == 0x80) next += 1;
                if (next > hi) break;
                lo = next;
            } else {
                if (mid == 0) break;
                var prev = mid - 1;
                while (prev > 0 and (value[prev] & 0xC0) == 0x80) prev -= 1;
                if (prev < lo) break;
                hi = prev;
            }
        }
        best = font_fallback.cutPoint(value, best);
        return if (best > 0) ui.fmt("{s}…", .{value[0..best]}) else "";
    }

    pub fn scrollbar(ui: *Ui, view: Rect, content_h: f32, scroll_y: f32) void {
        ui.scrollbarWithId(id_scrollbar, view, content_h, scroll_y);
    }

    pub fn scrollbarWithId(ui: *Ui, id: u32, view: Rect, content_h: f32, scroll_y: f32) void {
        if (content_h <= view.h + 1) return;
        const thumb_h = @max(24, view.h * (view.h / content_h));
        const frac = std.math.clamp(scroll_y / (content_h - view.h), 0, 1);
        const ty = view.y + frac * (view.h - thumb_h);
        const act = ui.pressed == id;
        const hot = act or ui.hover == id;
        // Liquid Glass (the view passes the pointer): the bar shows only while the
        // pointer is over the scrolled view or it scrolls, like overlay scrollbars.
        if (ui.pointer) |p| {
            if (!hot and !ui.scrolling and !contains(view, p)) {
                ui.hit(.{ .x = view.x + view.w - 11, .y = view.y, .w = 13, .h = view.h }, id);
                return;
            }
        }
        const bw: f32 = if (hot) 5 else 3.5;
        const bx = view.x + view.w - (if (hot) @as(f32, 5.5) else 4);
        const dim = theme.alpha(theme.text_tertiary, if (ui.pointer != null) 0.40 else 0.55);
        const fg = if (act) theme.accent else if (hot) theme.text_secondary else dim;
        const tr: Rect = .{ .x = bx, .y = view.y, .w = bw, .h = view.h };
        const tr_bg = if (hot) theme.alpha(theme.track, 0.45) else theme.clear;
        ui.box(id | 0x4000_0000, tr, bw * 0.5, tr_bg);
        ui.box(id | 0x2000_0000, .{ .x = bx, .y = ty, .w = bw, .h = thumb_h }, bw * 0.5, fg);
        ui.hit(.{ .x = view.x + view.w - 11, .y = view.y, .w = 13, .h = view.h }, id);
    }

    pub fn textWidth(ui: *Ui, value: []const u8, size: f32, weight: Weight) f32 {
        return ui.text.width(value, size, weight, ui.scale);
    }

    pub fn icon(ui: *Ui, r: Rect, i: Icon, color: zui.Color) void {
        icons.draw(ui.scene, i, r, color);
    }

    pub fn picture(ui: *Ui, key: []const u8, r: Rect, radius: f32, alpha: f32) void {
        const size = ui.canvas.atlas.pictureSize(key);
        const rect = if (size) |sz| ui.pixelRect(containRect(r, sz)) else r;
        ui.scene.item(
            0,
            .{ .picture = .{
                .key = key,
                .rect = rect,
                .fit = if (size != null) .fill else .contain,
                .radii = @splat(radius),
                .alpha = alpha,
            } },
        );
    }

    /// Move and size `r` so that its edges fall on device pixels of the
    /// window. A picture is sampled with a linear filter, so an edge between
    /// two device pixels blurs the whole image. This keeps pictures sharp at
    /// any output scale, also at fractional scales.
    pub fn pixelRect(ui: *const Ui, r: Rect) Rect {
        if (ui.scale <= 0 or r.w <= 0 or r.h <= 0) return r;
        const wr = ui.toWindow(r);
        if (wr.w <= 0 or wr.h <= 0) return r;
        const kx = r.w / wr.w;
        const ky = r.h / wr.h;
        const s = ui.scale;
        const x0 = @round(wr.x * s) / s;
        const y0 = @round(wr.y * s) / s;
        const x1 = @max(x0 + 1 / s, @round((wr.x + wr.w) * s) / s);
        const y1 = @max(y0 + 1 / s, @round((wr.y + wr.h) * s) / s);
        return .{
            .x = r.x + (x0 - wr.x) * kx,
            .y = r.y + (y0 - wr.y) * ky,
            .w = (x1 - x0) * kx,
            .h = (y1 - y0) * ky,
        };
    }

    /// Hover and press overlay plus a hit region. Returns true when hovered.
    pub fn button(ui: *Ui, id: u32, r: Rect, radius: f32) bool {
        const hovered = ui.hover == id;
        const fill = if (ui.pressed == id) theme.pressed else if (hovered) theme.hover else theme.hover_off;
        ui.box(id | 0x8000_0000, r, radius, fill);
        ui.hit(r, id);
        return hovered;
    }

    /// A card that brightens on hover.
    pub fn card(ui: *Ui, id: u32, r: Rect, radius: f32) void {
        const fill = if (id != 0 and ui.pressed == id) theme.card_hover else if (id != 0 and ui.hover == id) theme.card_hover else theme.card;
        ui.box(if (id != 0) id | 0x8000_0000 else 0, r, radius, fill);
        if (id != 0) ui.hit(r, id);
    }

    /// Horizontal slider: track, fill and knob; value in 0..1.
    /// Insets the track ends by half the knob width so the knob stays inside `r`.
    pub fn slider(ui: *Ui, id: u32, r: Rect, value: f32) void {
        const v = std.math.clamp(value, 0, 1);
        const cute = theme.isCute();
        const th: f32 = if (cute) 7 else 5;
        const tr: f32 = if (cute) th * 0.5 else 0;
        const ks: f32 = if (cute) 18 else 14;
        const pad_x = sliderPad(r.w, ks);
        const track_w = @max(th, r.w - 2 * pad_x);
        const track = centered(.{
            .x = r.x + pad_x, .y = r.y, .w = track_w, .h = r.h,
        }, track_w, th);
        ui.push(0, .{ .transform = .{ 1, 0, 0, 1, ui.snap(track.x), ui.snap(track.y) } });
        ui.box(0, .{ .w = track.w, .h = th }, tr, theme.track);
        const fill: Rect = .{ .w = @max(th, track.w * v), .h = th };
        ui.glide(id | 0x4000_0000, fill, tr, theme.accent);
        const kr: f32 = if (cute) ks * 0.5 else 0;
        const knob: Rect = .{ .x = track.w * v - ks * 0.5, .y = (th - ks) * 0.5, .w = ks, .h = ks };
        ui.glideShadow(id | 0x1000_0000, knob, kr, theme.rgb(0, 0.30), 6, 1);
        const kfill = if (theme.is_light) theme.rgb(0xFFFFFF, 1) else theme.text_primary;
        ui.glide(id | 0x2000_0000, knob, kr, kfill);
        if (cute) {
            const dot: Rect = .{ .x = knob.x + 5, .y = knob.y + 5, .w = ks - 10, .h = ks - 10 };
            ui.glide(id | 0x3000_0000, dot, (ks - 10) * 0.5, theme.alpha(theme.accent, 0.85));
        }
        ui.pop();
        ui.hit(r, id);
    }

    /// On/off switch.
    pub fn toggle(ui: *Ui, id: u32, r: Rect, on: bool) void {
        const cute = theme.isCute();
        const pw: f32 = if (cute) 40 else 36;
        const ph: f32 = if (cute) 22 else 20;
        const pr: f32 = if (cute) ph * 0.5 else 0;
        const pill = centered(r, pw, ph);
        ui.push(0, .{ .transform = .{ 1, 0, 0, 1, ui.snap(pill.x), ui.snap(pill.y) } });
        ui.box(id | 0x4000_0000, .{ .w = pw, .h = ph }, pr, if (on) theme.accent else theme.track);
        const ks: f32 = ph - 4;
        const kr: f32 = if (cute) ks * 0.5 else 0;
        const kx: f32 = if (on) pw - ks - 2 else 2;
        const kfill = if (theme.is_light) theme.rgb(0xFFFFFF, 1) else theme.text_primary;
        ui.glide(id | 0x2000_0000, .{ .x = kx, .y = 2, .w = ks, .h = ks }, kr, kfill);
        ui.pop();
        ui.hit(r, id);
    }

    pub fn separator(ui: *Ui, r: Rect) void {
        ui.box(0, .{ .x = r.x, .y = r.y, .w = r.w, .h = 1 }, 0, theme.separator);
    }
};

/// Horizontal track inset for a slider of width `w` and knob width `ks`.
fn sliderPad(w: f32, ks: f32) f32 {
    return @min(ks * 0.5, @max(0, w * 0.25));
}

/// Map pointer x inside slider rect `r` to a clamped [0, 1] value matching `Ui.slider`.
pub fn sliderValue(r: Rect, x: f32) f32 {
    const ks: f32 = if (theme.isCute()) 18 else 14;
    const pad_x = sliderPad(r.w, ks);
    return std.math.clamp((x - (r.x + pad_x)) / @max(1, r.w - 2 * pad_x), 0, 1);
}

pub const id_scrollbar: u32 = 0x00FF_F000;

pub const ScrollDrag = struct {
    active: bool = false,
    grab: f32 = 0,

    pub fn drag(sd: *ScrollDrag, start: bool, vy: f32, vh: f32, ch: f32, cur: f32, y: f32) f32 {
        if (ch <= vh + 1 or (!start and !sd.active)) return cur;
        const max_s = ch - vh;
        const th = @max(24, vh * (vh / ch));
        const tr = @max(1, vh - th);
        if (start) {
            const ty = vy + std.math.clamp(cur / max_s, 0, 1) * tr;
            sd.active = true;
            sd.grab = if (y >= ty - 4 and y <= ty + th + 4) y - ty else th * 0.5;
        }
        return std.math.clamp(((y - vy - sd.grab) / tr) * max_s, 0, max_s);
    }
};

/// One end of an axis of a ring: the low end, the high end, or the full axis
/// when the two ends meet.
const RingEnd = enum { low, high, full };
const ring_two_ends = [_]RingEnd{ .low, .high };
const ring_one_end = [_]RingEnd{.full};

/// The block of one ring end on one axis, in device pixels. `a` and `b` are
/// the limits of the ring in the block, measured from `from`. `low` and
/// `high`: the block has that edge of the ring (the other side is a cut).
const RingBlock = struct { from: f32, a: f32, b: f32, low: bool, high: bool };

/// One axis of a ring in device pixels (see Ui.ring). The axis has a low end
/// of c0 pixels from lo and a high end of c1 pixels to hi. An end holds the
/// corner radius, thus the part between the ends is straight. The ring edges
/// are e0 after lo and e1 before hi, in steps of 1/4 pixel: a ring that moves
/// uses a small, fixed set of end paths.
pub const RingSpan = struct {
    lo: f32,
    hi: f32,
    e0: f32,
    e1: f32,
    c0: f32,
    c1: f32,
    /// The two ends meet: the axis is one block.
    merged: bool,

    /// The axis from a to b (logical). reach: the length that an end must hold
    /// (the larger of the corner radius and the ring width). s: the scale.
    pub fn of(a: f32, b: f32, reach: f32, s: f32) RingSpan {
        const lo = @floor(a * s);
        const hi = @ceil(b * s);
        const e0 = @round((a * s - lo) * 4) / 4;
        const e1 = @round((hi - b * s) * 4) / 4;
        const c0 = @ceil(e0 + reach * s - 0.01);
        const c1 = @ceil(e1 + reach * s - 0.01);
        return .{
            .lo = lo, .hi = hi, .e0 = e0, .e1 = e1, .c0 = c0, .c1 = c1,
            .merged = lo + c0 > hi - c1,
        };
    }

    fn ends(sp: RingSpan) []const RingEnd {
        return if (sp.merged) &ring_one_end else &ring_two_ends;
    }

    /// The length of the longest block, in device pixels.
    fn longest(sp: RingSpan) f32 {
        return if (sp.merged) sp.hi - sp.lo else @max(sp.c0, sp.c1);
    }

    fn block(sp: RingSpan, end: RingEnd) RingBlock {
        return switch (end) {
            .low => .{ .from = sp.lo, .a = sp.e0, .b = sp.c0, .low = true, .high = false },
            .high => .{
                .from = sp.hi - sp.c1, .a = 0, .b = sp.c1 - sp.e1, .low = false, .high = true,
            },
            .full => .{
                .from = sp.lo, .a = sp.e0, .b = sp.hi - sp.lo - sp.e1, .low = true, .high = true,
            },
        };
    }
};

/// The path of one ring end. x and y: the origin of the path (logical, on a
/// device pixel). top and bottom: the vertical limits of the path, from y.
pub const RingPart = struct {
    x: f32,
    y: f32,
    top: f32,
    bottom: f32,
    commands: []const zui.Command,
};

/// The part of a ring (corner radius k, width w) in the block xe, ye, in local
/// coordinates: an outer loop and an inner loop for the even-odd rule. A side
/// of the block that cuts the ring has square corners.
pub fn ringPart(
    out: *[20]zui.Command, xs: RingSpan, ys: RingSpan, xe: RingEnd, ye: RingEnd,
    k: f32, w: f32, s: f32,
) RingPart {
    const bx = xs.block(xe);
    const by = ys.block(ye);
    const outer: Rect = .{
        .x = bx.a / s, .y = by.a / s, .w = (bx.b - bx.a) / s, .h = (by.b - by.a) / s,
    };
    const room_x = if (bx.low and bx.high) outer.w / 2 else outer.w;
    const room_y = if (by.low and by.high) outer.h / 2 else outer.h;
    const ko = @max(0, @min(k, @min(room_x, room_y)));
    var n: usize = 0;
    roundedEach(out, &n, outer, ringRadii(bx, by, ko));
    const x0 = outer.x + if (bx.low) w else 0;
    const x1 = outer.x + outer.w - if (bx.high) w else 0;
    const y0 = outer.y + if (by.low) w else 0;
    const y1 = outer.y + outer.h - if (by.high) w else 0;
    if (x1 > x0 and y1 > y0) {
        const inner: Rect = .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
        roundedEach(out, &n, inner, ringRadii(bx, by, @max(0, ko - w)));
    }
    return .{
        .x = bx.from / s, .y = by.from / s,
        .top = outer.y, .bottom = outer.y + outer.h, .commands = out[0..n],
    };
}

/// The corner radii of a ring part: k at a corner of the ring, 0 at a cut.
/// Order: top left, top right, bottom right, bottom left.
fn ringRadii(bx: RingBlock, by: RingBlock, k: f32) [4]f32 {
    return .{
        if (bx.low and by.low) k else 0, if (bx.high and by.low) k else 0,
        if (bx.high and by.high) k else 0, if (bx.low and by.high) k else 0,
    };
}

/// The color of a gradient at the position t.
fn stopColor(stops: []const zui.Stop, t: f32) zui.Color {
    if (t <= stops[0].position) return stops[0].color;
    for (stops[1..], stops[0 .. stops.len - 1]) |b, a| {
        if (t > b.position) continue;
        const d = b.position - a.position;
        const f = if (d > 0) (t - a.position) / d else 1;
        var c: zui.Color = undefined;
        for (&c, a.color, b.color) |*o, ca, cb| o.* = ca + (cb - ca) * f;
        return c;
    }
    return stops[stops.len - 1].color;
}

/// The fill of a part of a vertical gradient: the part from the position
/// `from` to the position `to`. A short part is one color. The stops of a
/// longer part are in buf, so the fill is valid while buf is not changed.
fn ringFill(buf: *[8]zui.Stop, stops: []const zui.Stop, from: f32, to: f32) zui.Fill {
    const t0 = std.math.clamp(from, 0, 1);
    const t1 = std.math.clamp(to, t0, 1);
    if (stops.len == 1 or t1 - t0 < 0.02) return .{ .color = stopColor(stops, (t0 + t1) / 2) };
    buf[0] = .{ .color = stopColor(stops, t0), .position = 0 };
    var n: usize = 1;
    for (stops) |stop| {
        if (stop.position <= t0 or stop.position >= t1 or n == buf.len - 1) continue;
        buf[n] = .{ .color = stop.color, .position = (stop.position - t0) / (t1 - t0) };
        n += 1;
    }
    buf[n] = .{ .color = stopColor(stops, t1), .position = 1 };
    return .{ .gradient = .{ .linear = .{ .angle_degrees = 180, .stops = buf[0 .. n + 1] } } };
}

/// A closed rounded rectangle with one radius for each corner (top left, top
/// right, bottom right, bottom left). A corner with the radius 0 has no arc.
pub fn roundedEach(commands: []zui.Command, n: *usize, r: Rect, k: [4]f32) void {
    const pi = std.math.pi;
    const x1 = r.x + r.w;
    const y1 = r.y + r.h;
    var arcs: usize = 0;
    for (k) |radius| {
        if (radius > 0) arcs += 1;
    }
    if (n.* + 6 + arcs > commands.len) return;
    const list = commands[n.*..];
    var m: usize = 0;
    list[m] = .{ .move = .{ r.x + k[0], r.y } };
    list[m + 1] = .{ .line = .{ x1 - k[1], r.y } };
    m += 2;
    if (k[1] > 0) {
        list[m] = .{ .arc = .{
            .center = .{ x1 - k[1], r.y + k[1] }, .radius = k[1],
            .from = -pi / 2.0, .to = 0, .clockwise = true,
        } };
        m += 1;
    }
    list[m] = .{ .line = .{ x1, y1 - k[2] } };
    m += 1;
    if (k[2] > 0) {
        list[m] = .{ .arc = .{
            .center = .{ x1 - k[2], y1 - k[2] }, .radius = k[2],
            .from = 0, .to = pi / 2.0, .clockwise = true,
        } };
        m += 1;
    }
    list[m] = .{ .line = .{ r.x + k[3], y1 } };
    m += 1;
    if (k[3] > 0) {
        list[m] = .{ .arc = .{
            .center = .{ r.x + k[3], y1 - k[3] }, .radius = k[3],
            .from = pi / 2.0, .to = pi, .clockwise = true,
        } };
        m += 1;
    }
    list[m] = .{ .line = .{ r.x, r.y + k[0] } };
    m += 1;
    if (k[0] > 0) {
        list[m] = .{ .arc = .{
            .center = .{ r.x + k[0], r.y + k[0] }, .radius = k[0],
            .from = pi, .to = pi * 1.5, .clockwise = true,
        } };
        m += 1;
    }
    list[m] = .close;
    n.* += m + 1;
}

test "ring ends are the same paths when the rectangle moves or changes size" {
    const k: f32 = 16;
    const rects = [_]Rect{
        .{ .x = 14, .y = 14, .w = 380, .h = 282 },
        .{ .x = 14, .y = 14, .w = 380, .h = 396 },
        .{ .x = 906, .y = 8, .w = 288, .h = 283 },
    };
    var first: [4][20]zui.Command = undefined;
    var first_n: [4]usize = undefined;
    for (rects, 0..) |r, at| {
        const xs = RingSpan.of(r.x, r.x + r.w, k, 2);
        const ys = RingSpan.of(r.y, r.y + r.h, k, 2);
        try std.testing.expect(!xs.merged and !ys.merged);
        // The straight sides have a length, and each end is 16 logical px.
        try std.testing.expect(xs.lo + xs.c0 < xs.hi - xs.c1);
        try std.testing.expectEqual(@as(f32, 32), xs.c0);
        try std.testing.expectEqual(@as(f32, 32), ys.c1);
        var i: usize = 0;
        for (xs.ends()) |xe| for (ys.ends()) |ye| {
            var cmds: [20]zui.Command = undefined;
            const part = ringPart(&cmds, xs, ys, xe, ye, k, 1, 2);
            // Each of the two loops: the move, 4 lines, 1 arc and the close.
            try std.testing.expectEqual(@as(usize, 14), part.commands.len);
            if (at == 0) {
                first[i] = cmds;
                first_n[i] = part.commands.len;
            } else {
                try std.testing.expectEqual(first_n[i], part.commands.len);
                for (part.commands, first[i][0..first_n[i]]) |a, b| {
                    try std.testing.expect(std.meta.eql(a, b));
                }
            }
            i += 1;
        };
        try std.testing.expectEqual(@as(usize, 4), i);
    }
}

test "ring ends of a pill meet, and a ring at a part of a pixel keeps its edges" {
    // A pill 24 px high with the radius 12 at the scale 2: the ends touch, no cap.
    const even = RingSpan.of(8, 32, 12, 2);
    try std.testing.expect(!even.merged);
    try std.testing.expectEqual(even.lo + even.c0, even.hi - even.c1);
    // The same pill half a device pixel lower: the two ends are one block.
    const odd = RingSpan.of(8.25, 32.25, 12, 2);
    try std.testing.expect(odd.merged);
    try std.testing.expectEqual(@as(f32, 0.5), odd.e0);
    try std.testing.expectEqual(@as(f32, 0.5), odd.e1);
    const xs = RingSpan.of(100, 208, 12, 2);
    var cmds: [20]zui.Command = undefined;
    const cap = ringPart(&cmds, xs, odd, .low, .full, 12, 1, 2);
    // The left cap: two arcs in each loop, and its limits are the ring edges.
    try std.testing.expectEqual(@as(usize, 16), cap.commands.len);
    try std.testing.expectApproxEqAbs(@as(f32, 8.25), cap.y + cap.top, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 32.25), cap.y + cap.bottom, 0.001);
    // A ring with square corners: an end holds the ring width.
    const square = RingSpan.of(0, 100, 1, 2);
    try std.testing.expectEqual(@as(f32, 2), square.c0);
}

test "ringFill gives the colors of a part of the gradient" {
    const stops = [_]zui.Stop{
        .{ .color = .{ 1, 1, 1, 0.3 }, .position = 0 },
        .{ .color = .{ 1, 1, 1, 0.1 }, .position = 0.5 },
        .{ .color = .{ 1, 1, 1, 0 }, .position = 1 },
    };
    var buf: [8]zui.Stop = undefined;
    // A short part is one color: the color at its middle.
    const flat = ringFill(&buf, &stops, 0.245, 0.255);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), flat.color[3], 0.001);
    // A long part keeps the stop inside it.
    const part = ringFill(&buf, &stops, 0.25, 0.75).gradient.linear.stops;
    try std.testing.expectEqual(@as(usize, 3), part.len);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), part[0].color[3], 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), part[1].position, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.05), part[2].color[3], 0.001);
}

pub fn rounded(commands: []zui.Command, n: *usize, r: Rect, radius: f32) void {
    const pi = std.math.pi;
    const k = @min(radius, @min(r.w, r.h) / 2);
    const list = [_]zui.Command{
        .{ .move = .{ r.x + k, r.y } },
        .{ .line = .{ r.x + r.w - k, r.y } },
        .{ .arc = .{ .center = .{ r.x + r.w - k, r.y + k }, .radius = k, .from = -pi / 2.0, .to = 0, .clockwise = true } },
        .{ .line = .{ r.x + r.w, r.y + r.h - k } },
        .{ .arc = .{ .center = .{ r.x + r.w - k, r.y + r.h - k }, .radius = k, .from = 0, .to = pi / 2.0, .clockwise = true } },
        .{ .line = .{ r.x + k, r.y + r.h } },
        .{ .arc = .{ .center = .{ r.x + k, r.y + r.h - k }, .radius = k, .from = pi / 2.0, .to = pi, .clockwise = true } },
        .{ .line = .{ r.x, r.y + k } },
        .{ .arc = .{ .center = .{ r.x + k, r.y + k }, .radius = k, .from = pi, .to = pi * 1.5, .clockwise = true } },
        .close,
    };
    if (n.* + list.len > commands.len) return;
    @memcpy(commands[n.*..][0..list.len], &list);
    n.* += list.len;
}

test "tags are stable and not zero" {
    try std.testing.expectEqual(tag("bar", 3), tag("bar", 3));
    try std.testing.expect(tag("bar", 3) != tag("bar", 4));
    try std.testing.expect(tag("x", 0) != 0);
}

test "scope transforms and clips hits for scrolled groups" {
    var hits: std.ArrayList(Hit) = .empty;
    defer hits.deinit(std.testing.allocator);
    var ui: Ui = .{
        .canvas = undefined,
        .scene = undefined,
        .text = undefined,
        .glyphs = undefined,
        .arena = std.testing.allocator,
        .hits = &hits,
        .gpa = std.testing.allocator,
        .scale = 2,
        .width = 920,
        .height = 640,
    };
    const viewport: Rect = .{ .x = 220, .y = 0, .w = 700, .h = 640 };
    const clipped = (Scope{}).enter(.{ .clip = .{ .rect = viewport } });
    ui.scope = clipped.enter(.{ .transform = .{ 1, 0, 0, 1, 0, -150 } });

    try std.testing.expectEqual(@as(f32, 12.5), ui.snap(12.4));
    const wr = ui.toWindow(.{ .x = 256, .y = 300, .w = 100, .h = 40 });
    try std.testing.expectEqual(Rect{ .x = 256, .y = 150, .w = 100, .h = 40 }, wr);

    // Fully above viewport after scroll -> dropped.
    ui.hit(.{ .x = 256, .y = 80, .w = 100, .h = 40 }, 1);
    try std.testing.expectEqual(@as(usize, 0), hits.items.len);

    // Partially clipped at top edge -> clamped to viewport.
    ui.hit(.{ .x = 256, .y = 130, .w = 100, .h = 40 }, 2);
    try std.testing.expectEqual(@as(usize, 1), hits.items.len);
    try std.testing.expectEqual(@as(u32, 2), hits.items[0].id);
    try std.testing.expectEqual(Rect{ .x = 256, .y = 0, .w = 100, .h = 20 }, hits.items[0].rect);

    // Fully inside viewport -> translated by -150.
    ui.hit(.{ .x = 256, .y = 300, .w = 100, .h = 40 }, 3);
    try std.testing.expectEqual(@as(usize, 2), hits.items.len);
    try std.testing.expectEqual(Rect{ .x = 256, .y = 150, .w = 100, .h = 40 }, hits.items[1].rect);
}

test "ScrollDrag preserves thumb offset and clamps track drag" {
    var sd: ScrollDrag = .{};
    // view [0..200], content 400 -> thumb_h=100, travel=100, max_s=200.
    const s0 = sd.drag(true, 0, 200, 400, 0, 30);
    try std.testing.expect(sd.active);
    try std.testing.expectApproxEqAbs(@as(f32, 0), s0, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 100), sd.drag(false, 0, 200, 400, s0, 80), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 200), sd.drag(false, 0, 200, 400, s0, 500), 1e-4);
    // Click on lower track jumps thumb center to pointer.
    const s1 = sd.drag(true, 0, 200, 400, 0, 150);
    try std.testing.expectApproxEqAbs(@as(f32, 200), s1, 1e-4);
}

/// The largest rectangle with the aspect of `size` centered inside `r`.
pub fn containRect(r: Rect, size: [2]u32) Rect {
    if (size[0] == 0 or size[1] == 0) return r;
    const iw: f32 = @floatFromInt(size[0]);
    const ih: f32 = @floatFromInt(size[1]);
    const k = @min(r.w / iw, r.h / ih);
    const w = iw * k;
    const h = ih * k;
    return .{ .x = r.x + (r.w - w) / 2, .y = r.y + (r.h - h) / 2, .w = w, .h = h };
}

test "pixelRect puts picture edges on device pixels" {
    const r = containRect(.{ .x = 10.3, .y = 4.2, .w = 16, .h = 16 }, .{ 32, 32 });
    try std.testing.expectApproxEqAbs(@as(f32, 10.3), r.x, 0.001);
    const wide = containRect(.{ .x = 0, .y = 0, .w = 20, .h = 10 }, .{ 10, 10 });
    try std.testing.expectApproxEqAbs(@as(f32, 5), wide.x, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 10), wide.w, 0.001);
}

test "approach moves to the target and stops there" {
    var v: f32 = 0;
    var steps: usize = 0;
    while (v != 100 and steps < 200) : (steps += 1) {
        const next = approach(v, 100, 16, 50);
        try std.testing.expect(next > v and next <= 100);
        v = next;
    }
    try std.testing.expectEqual(@as(f32, 100), v);
    try std.testing.expect(steps > 3 and steps < 40);
    // Near the target, and with no time constant: the result is the target.
    try std.testing.expectEqual(@as(f32, 100), approach(99.7, 100, 16, 50));
    try std.testing.expectEqual(@as(f32, 7), approach(100, 7, 16, 0));
    // No time passed: no step.
    try std.testing.expectEqual(@as(f32, 20), approach(20, 100, 0, 50));
}

test "frameMs gives the time since the last build, or one frame after a long time" {
    var last: u64 = 1000 * std.time.ns_per_ms;
    try std.testing.expectEqual(@as(f32, 8), frameMs(1008 * std.time.ns_per_ms, &last));
    try std.testing.expectEqual(@as(u64, 1008 * std.time.ns_per_ms), last);
    try std.testing.expectEqual(@as(f32, 16), frameMs(5000 * std.time.ns_per_ms, &last));
    try std.testing.expectEqual(@as(f32, 0), frameMs(4000 * std.time.ns_per_ms, &last));
}

test "sliderValue maps the inset knob endpoints cleanly to 0 and 1" {
    const r: Rect = .{ .x = 20, .y = 10, .w = 200, .h = 24 };
    const pad_x = sliderPad(r.w, if (theme.isCute()) 18 else 14);
    try std.testing.expectApproxEqAbs(@as(f32, 0), sliderValue(r, r.x + pad_x), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), sliderValue(r, r.x + r.w * 0.5), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1), sliderValue(r, r.x + r.w - pad_x), 1e-5);
}

test "emitBlurRects inscribes pill corners without multi-row staircases" {
    const Box = struct { x: i32, y: i32, w: i32, h: i32 };
    const Acc = struct {
        items: [128]Box = undefined,
        n: usize = 0,
        fn push(self: *@This(), x: i32, y: i32, w: i32, h: i32) void {
            self.items[self.n] = .{ .x = x, .y = y, .w = w, .h = h };
            self.n += 1;
        }
    };
    var acc: Acc = .{};
    emitBlurRects(.{ .x = 10, .y = 20, .w = 200, .h = 68, .r = 34 }, &acc, Acc.push);
    try std.testing.expect(acc.n >= 24);
    // Every emitted rectangle must stay inside the rounded rectangle [10..210] x [20..88].
    for (acc.items[0..acc.n]) |bx| {
        try std.testing.expect(bx.x >= 10 and bx.x + bx.w <= 210);
        try std.testing.expect(bx.y >= 20 and bx.y + bx.h <= 88);
    }
    // Near the top curve (dy = 1), width must already expand close to the arc.
    try std.testing.expect(acc.items[2].w > 200 - 2 * 34);
}
