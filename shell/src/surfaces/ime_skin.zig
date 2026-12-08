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

pub fn padX() f32 {
    return switch (theme.ime_shape) {
        .rect => 9,
        .rounded => 10,
        .pill => 12,
    };
}

pub fn padY() f32 {
    return switch (theme.ime_shape) {
        .rect => 7,
        .rounded => 8,
        .pill => 6,
    };
}

pub fn headerGap(has_lookup: bool) f32 {
    if (!has_lookup) return 0;
    return switch (theme.ime_shape) {
        .rect => 6,
        .rounded => 7,
        .pill => pill_island_gap,
    };
}

pub fn itemRadius(h: f32) f32 {
    return switch (theme.ime_shape) {
        .rect => 0,
        .rounded => 9,
        .pill => h * 0.5,
    };
}

pub fn badgeRadius() f32 {
    return switch (theme.ime_shape) {
        .rect => 0,
        .rounded => 5.5,
        .pill => 9.0,
    };
}

pub fn controlRadius(btn_h: f32) f32 {
    return switch (theme.ime_shape) {
        .rect => 0,
        .rounded => 7,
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
        const hw = std.math.clamp(header_pill_w, 132, panel.w);
        const hh = @min(pill_hdr_h, @max(26, panel.h * 0.45));
        const by = panel.y + hh + pill_island_gap;
        const bh = @max(28, panel.y + panel.h - by);
        const hbox: Rect = .{ .x = panel.x, .y = panel.y, .w = hw, .h = hh };
        const bbox: Rect = .{ .x = panel.x, .y = by, .w = panel.w, .h = bh };
        const hi: Rect = .{
            .x = hbox.x + 12, .y = hbox.y + 3, .w = @max(0, hbox.w - 24), .h = hh - 6,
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
    ui.blur(r, radius);
    var fill = theme.glass_l2;
    // Keep alpha well above Hyprland's calico-ime ignore_alpha (0.25).
    fill[3] = @max(fill[3], 0.56);
    ui.boxEdge(0, r, radius, fill, theme.rim_l1);
    ui.ring(r, radius, 1, &.{
        .{ .color = theme.rim_top, .position = 0 },
        .{ .color = theme.rim_bottom, .position = 1 },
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
            const rad: f32 = if (expanded) 18 else 14;
            ui.glass(panel, .l2, rad);
        },
        .pill => {
            if (lay.detached) {
                drawCapsuleShell(ui, lay.hdr_box, lay.hdr_box.h * 0.5);
                const brad: f32 = if (expanded) 24 else lay.body_box.h * 0.5;
                drawCapsuleShell(ui, lay.body_box, brad);
            } else {
                const rad: f32 = if (expanded) 24 else panel.h * 0.5;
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
    const ease: ?zui.Ease = if (glide and !config_mod.reduce_motion)
        .{ .duration_ms = 160, .curve = theme.snappy }
    else
        null;
    const rad = itemRadius(r.h);
    const edge_a: f32 = switch (theme.ime_shape) {
        .rect => 0.45,
        .rounded => 0.72,
        .pill => 0.80,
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
