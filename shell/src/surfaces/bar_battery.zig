// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The battery applet of the bar. A computer with no battery has no applet.
const std = @import("std");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const battery = @import("../services/battery.zig");
const bar_dock = @import("bar_dock.zig");
const Bar = @import("bar.zig").Bar;
const Shell = @import("../shell.zig").Shell;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

var state: battery.State = .{};

/// Each minute, and for a new bar. Only a bar with the applet reads the state.
pub fn update(sh: *const Shell) void {
    const bar = &sh.config.current.bar;
    if (!bar.hasSlotKind(.battery, bar_dock.active(sh))) return;
    state = battery.read();
}

pub fn present() bool {
    return state.present;
}

const Level = enum { normal, low, charging };

fn level(s: battery.State) Level {
    if (s.charging) return .charging;
    return if (s.percent <= 20) .low else .normal;
}

/// The battery in `r`: a body with the charge in it, and the pole. The colors
/// are for a battery that charges and for a low battery.
pub fn glyph(ui: *Ui, r: Rect) void {
    const w = @round(r.w * 0.92);
    const h = @round(r.w * 0.52);
    const x = r.x + @floor((r.w - w) / 2);
    const y = r.y + @floor((r.h - h) / 2);
    const body: Rect = .{ .x = x, .y = y, .w = w - 2.5, .h = h };
    const rad = @round(h * 0.3);
    ui.boxEdge(0, body, rad, theme.clear, theme.text_primary);
    const pole: Rect = .{ .x = x + w - 1.5, .y = y + @round(h * 0.3), .w = 1.5, .h = h * 0.4 };
    ui.box(0, pole, 0.75, theme.text_primary);
    const part = @as(f32, @floatFromInt(state.percent)) / 100;
    const room = body.w - 4;
    const fill: Rect = .{ .x = x + 2, .y = y + 2, .w = @max(1.5, room * part), .h = h - 4 };
    const color = switch (level(state)) {
        .normal => theme.text_primary,
        .low => theme.destructive,
        .charging => theme.success,
    };
    ui.box(0, fill, @max(0, rad - 2), color);
}

/// The applet of the usual bar.
pub fn draw(ui: *Ui, b: *Bar, x: f32, y: f32) f32 {
    if (!state.present) return 0;
    const r: Rect = .{ .x = x, .y = y, .w = 32, .h = theme.item_height };
    _ = ui.button(b.hitId(.battery), r, theme.controlRadius(r.h));
    b.recordSlot(.battery, r);
    glyph(ui, ui_mod.centered(r, 20, 20));
    return r.w;
}

test "the charge gives the color of the battery" {
    const eq = std.testing.expectEqual;
    try eq(Level.low, level(.{ .present = true, .percent = 20 }));
    try eq(Level.normal, level(.{ .present = true, .percent = 21 }));
    try eq(Level.charging, level(.{ .present = true, .percent = 5, .charging = true }));
}
