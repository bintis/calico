// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Three bespoke Fcitx5 Kimpanel candidate-window skins synchronized with
//! `theme.ime_shape`:
//! - `.rect`: sharp 0px architectural card with 2px top accent bar & left accent strip.
//! - `.rounded`: sculpted liquid-glass card with soft squircle highlights & badges.
//! - `.pill`: floating detached capsule islands (preedit pill + stadium candidate pill,
//!   circular index badges, and nested pill controls).
const std = @import("std");
const zui = @import("zui");
const theme = @import("../theme.zig");
const config_mod = @import("../core/config.zig");
const ui_mod = @import("../ui/ui.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const pill_island_gap: f32 = 6;
pub const pill_hdr_h: f32 = 32;

pub const Layout = struct {
    detached: bool = false,
    hdr_box: Rect = .{},
    hdr_inner: Rect = .{},
    body_box: Rect = .{},
    body_inner: Rect = .{},
    sep_y: f32 = -1,
};

pub fn pillGap() f32 {
    return @round(pill_island_gap * theme.ime_scale);
}

pub fn pillHdrH() f32 {
    return @round(pill_hdr_h * theme.ime_scale);
}

pub fn padX() f32 {
    return @round(switch (theme.ime_shape) {
        .rect => @as(f32, 9),
        .rounded => @as(f32, 10),
        .pill => @as(f32, 12),
    } * theme.ime_scale);
}

pub fn padY() f32 {
    return @round(switch (theme.ime_shape) {
        .rect => @as(f32, 7),
        .rounded => @as(f32, 8),
        .pill => @as(f32, 6),
    } * theme.ime_scale);
}

pub fn headerGap(has_lookup: bool) f32 {
    if (!has_lookup) return 0;
    return switch (theme.ime_shape) {
        .rect => @round(6 * theme.ime_scale),
        .rounded => @round(7 * theme.ime_scale),
        .pill => pillGap(),
    };
}

pub fn itemRadius(h: f32) f32 {
    return switch (theme.ime_shape) {
        .rect => 0,
        .rounded => @min(h * 0.45, 9 * theme.ime_scale),
        .pill => h * 0.5,
    };
}

pub fn badgeRadius() f32 {
    return switch (theme.ime_shape) {
        .rect => 0,
        .rounded => 5.5 * theme.ime_scale,
        .pill => 9.0 * theme.ime_scale,
    };
}

pub fn controlRadius(btn_h: f32) f32 {
    return switch (theme.ime_shape) {
        .rect => 0,
        .rounded => @min(btn_h * 0.45, 7 * theme.ime_scale),
        .pill => btn_h * 0.5,
    };
}

pub fn computeLayout(
    panel: Rect,
    show_header: bool,
    has_lookup: bool,
    header_h: f32,
    header_pill_w: f32,
) Layout {
    const px = padX();
    const py = padY();
    if (theme.ime_shape == .pill and show_header and has_lookup) {
        const hw = std.math.clamp(header_pill_w, @round(132 * theme.ime_scale), panel.w);
        const hh = @min(pillHdrH(), @max(26, panel.h * 0.45));
        const by = panel.y + hh + pillGap();
        const bh = @max(28, panel.y + panel.h - by);
        const hbox: Rect = .{ .x = panel.x, .y = panel.y, .w = hw, .h = hh };
        const bbox: Rect = .{ .x = panel.x, .y = by, .w = panel.w, .h = bh };
        const hi: Rect = .{
            .x = hbox.x + px,
            .y = hbox.y + @round(3 * theme.ime_scale),
            .w = @max(0, hbox.w - 2 * px),
            .h = @max(0, hh - @round(6 * theme.ime_scale)),
        };
        return .{
            .detached = true,
            .hdr_box = hbox,
            .hdr_inner = hi,
            .body_box = bbox,
            .body_inner = ui_mod.insetXY(bbox, px, py),
            .sep_y = -1,
        };
    }
    const inner = ui_mod.insetXY(panel, px, py);
    const hdr_inner: Rect = .{ .x = inner.x, .y = inner.y, .w = inner.w, .h = header_h };
    const sep_y: f32 = if (show_header and has_lookup) inner.y + header_h + 2 else -1;
    const body_y = if (show_header) inner.y + header_h + headerGap(has_lookup) else inner.y;
    const body_inner: Rect = .{
        .x = inner.x, .y = body_y, .w = inner.w, .h = @max(0, inner.y + inner.h - body_y),
    };
    return .{
        .detached = false,
        .hdr_box = panel,
        .hdr_inner = hdr_inner,
        .body_box = panel,
        .body_inner = body_inner,
        .sep_y = sep_y,
    };
}

fn drawCapsuleShell(ui: *Ui, r: Rect, radius: f32) void {
    var fill = theme.glass_l2;
    // Keep alpha opaque enough for crisp candidate legibility over busy code/webpages
    // and well above Hyprland's calico-ime ignore_alpha (0.25).
    const min_a: f32 = if (theme.is_light) 0.86 else 0.80;
    fill[3] = @max(fill[3], min_a);
    if (theme.is_liquid) {
        ui.drawLiquidChrome(r, radius, fill, .l2, true);
        return;
    }
    ui.blur(r, radius);
    ui.shadow(r, radius, theme.drop_shadow, 18, 6);
    ui.box(0, r, radius, fill);
    ui.ring(r, radius, 1, &.{
        .{ .color = theme.alpha(theme.rim_top, 0.16), .position = 0 },
        .{ .color = theme.alpha(theme.rim_bottom, 0.08), .position = 1 },
    });
}

pub fn drawChrome(ui: *Ui, panel: Rect, lay: Layout, expanded: bool) void {
    switch (theme.ime_shape) {
        .rect => {
            ui.glass(panel, .l2, 0);
            ui.boxEdge(0, panel, 0, theme.clear, theme.outline);
            ui.box(0, .{ .x = panel.x, .y = panel.y, .w = panel.w, .h = 2 }, 0, theme.accent);
        },
        .rounded => {
            const rad: f32 = if (expanded) 18 * theme.ime_scale else 14 * theme.ime_scale;
            drawCapsuleShell(ui, panel, rad);
        },
        .pill => {
            if (lay.detached) {
                drawCapsuleShell(ui, lay.hdr_box, lay.hdr_box.h * 0.5);
                const brad: f32 = if (expanded) 24 * theme.ime_scale else lay.body_box.h * 0.5;
                drawCapsuleShell(ui, lay.body_box, brad);
            } else {
                const rad: f32 = if (expanded) 24 * theme.ime_scale else panel.h * 0.5;
                drawCapsuleShell(ui, panel, rad);
            }
        },
    }
}

pub fn drawHeaderSep(ui: *Ui, panel: Rect, lay: Layout) void {
    if (lay.sep_y < 0) return;
    if (theme.ime_shape == .rect) {
        ui.separator(.{ .x = panel.x + 1, .y = lay.sep_y, .w = @max(0, panel.w - 2), .h = 1 });
    } else {
        ui.separator(.{ .x = lay.hdr_inner.x, .y = lay.sep_y, .w = lay.hdr_inner.w, .h = 1 });
    }
}

pub fn drawSelection(ui: *Ui, tag: u32, r: Rect, glide: bool) void {
    const ease: ?zui.Ease = if (glide and config_mod.animOn())
        .{ .duration_ms = theme.t_anim_ms, .curve = theme.snappy }
    else
        null;
    const rad = itemRadius(r.h);
    const edge_a: f32 = switch (theme.ime_shape) {
        .rect => 0.35,
        .rounded => 0.42,
        .pill => 0.45,
    };
    ui.scene.item(tag, .{ .box = .{
        .rect = r,
        .radii = @splat(rad),
        .fill = .{ .color = theme.selection },
        .edge = .{ .color = theme.alpha(theme.accent, edge_a), .width = 1 },
        .ease = ease,
    } });
    if (theme.ime_shape == .rect) {
        const bar: Rect = .{ .x = r.x, .y = r.y + 4, .w = 2.5, .h = @max(4, r.h - 8) };
        ui.box(0, bar, 0, theme.accent);
    }
}

pub fn drawBadge(ui: *Ui, badge_r: Rect, selected: bool, key_active: bool) void {
    const fill = if (selected)
        theme.accent
    else if (key_active)
        theme.card
    else
        theme.alpha(theme.card, 0.45);
    const rad = badgeRadius();
    if (theme.ime_shape == .rect and !selected) {
        ui.boxEdge(0, badge_r, 0, fill, theme.outline);
    } else {
        ui.box(0, badge_r, rad, fill);
    }
}

test "ime_skin computes distinct geometry independently from theme.shape" {
    const panel: Rect = .{ .x = 24, .y = 24, .w = 340, .h = 84 };
    theme.applyShape(.rounded);
    theme.applyImeShape(.rect);
    try std.testing.expectEqual(theme.ShapeStyle.rounded, theme.shape);
    const lr = computeLayout(panel, true, true, 26, 200);
    try std.testing.expect(!lr.detached);
    try std.testing.expectEqual(@as(f32, 0), itemRadius(30));
    try std.testing.expectEqual(@as(f32, 0), badgeRadius());

    theme.applyImeShape(.rounded);
    const lo = computeLayout(panel, true, true, 26, 200);
    try std.testing.expect(!lo.detached);
    try std.testing.expectEqual(@as(f32, 9), itemRadius(30));
    try std.testing.expectEqual(@as(f32, 5.5), badgeRadius());

    theme.applyImeShape(.pill);
    try std.testing.expectEqual(theme.ShapeStyle.rounded, theme.shape);
    const lp = computeLayout(panel, true, true, 26, 200);
    try std.testing.expect(lp.detached);
    try std.testing.expectEqual(@as(f32, 200), lp.hdr_box.w);
    try std.testing.expect(lp.body_box.y > lp.hdr_box.y + lp.hdr_box.h);
    try std.testing.expectEqual(@as(f32, 15), itemRadius(30));
    try std.testing.expectEqual(@as(f32, 9.0), badgeRadius());
}
