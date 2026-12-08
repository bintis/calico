// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The glass card under each desktop widget, shared by the clock and the
//! calendar so that both have the same frame, depth and rim.
const std = @import("std");
const zui = @import("zui");
const theme = @import("../../theme.zig");
const ui_mod = @import("../../ui/ui.zig");
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// Inner padding of a widget card in logical pixels.
pub const pad: f32 = 16;

/// Multiply the alpha of a color by the widget opacity.
pub fn scaleAlpha(col: zui.Color, k: f32) zui.Color {
    return theme.alpha(col, std.math.clamp(col[3] * k, 0, 1));
}

/// Draw the card: soft drop shadow, level-2 glass body and a light rim.
pub fn draw(ui: *Ui, r: Rect, op: f32) void {
    ui.shadow(r, theme.r_l, scaleAlpha(theme.drop_shadow, op), 22, 6);
    ui.boxEdge(0, r, theme.r_l, scaleAlpha(theme.glass_l2, op), scaleAlpha(theme.separator, op));
    ui.ring(r, theme.r_l, 1, &.{
        .{ .color = scaleAlpha(theme.rim_top, op), .position = 0 },
        .{ .color = scaleAlpha(theme.rim_bottom, op), .position = 1 },
    });
}
