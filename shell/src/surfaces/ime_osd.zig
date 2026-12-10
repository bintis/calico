// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The input method switch indicator: a glass card in the center of the
//! focused output. It shows the icon (without an icon file: the text badge)
//! and the name of the new input method, and one dot for each input method
//! of the fcitx5 group. It fades out 1 s after the last change. The surface
//! is destroyed 2 s after it is hidden. services/ime_switch.zig decides when
//! it shows.
const std = @import("std");
const config = @import("../core/config.zig");
const theme = @import("../theme.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const osd_mod = @import("osd.zig");
const kimpanel_mod = @import("../services/kimpanel.zig");
const Shell = @import("../shell.zig").Shell;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

const tag_root = ui_mod.tag("ime_osd.root", 0);
const w: f32 = 208;
const h: f32 = 148;
const tile: f32 = 60;
const icon_side: f32 = 40;
const max_dots = 8;
pub const visible_ms = 1000;

pub const ImeOsd = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    hide_timer: timer_mod.Timer = .{},
    drop_timer: timer_mod.Timer = .{},
    hidden: bool = true,
    shown: u32 = 0,
    last_anchor: ?config.GridAnchor = null,

    pub fn init(o: *ImeOsd, shell: *Shell) !void {
        o.* = .{ .shell = shell };
        try o.hide_timer.init(&shell.loop, o, onHide);
        try o.drop_timer.init(&shell.loop, o, onDrop);
    }

    pub fn deinit(o: *ImeOsd) void {
        if (o.surface) |s| s.destroy();
        o.surface = null;
        o.hide_timer.deinit(&o.shell.loop);
        o.drop_timer.deinit(&o.shell.loop);
    }

    pub fn visible(o: *const ImeOsd) bool {
        return !o.hidden and o.surface != null;
    }

    pub fn hideNow(o: *ImeOsd) void {
        o.hide_timer.cancel();
        o.drop_timer.cancel();
        o.hidden = true;
        if (o.surface) |s| s.destroy();
        o.surface = null;
    }

    /// Draw the visible card again. The hide time does not change.
    pub fn refresh(o: *ImeOsd) void {
        if (o.visible()) o.surface.?.invalidate();
    }

    pub fn show(o: *ImeOsd) void {
        o.drop_timer.cancel();
        o.hide_timer.after(visible_ms);
        o.shown +%= 1;
        const oc = o.shell.config.current.osd;
        if (o.surface != null and o.last_anchor != oc.anchor) {
            o.surface.?.destroy();
            o.surface = null;
        }
        if (o.surface == null) {
            const output = o.shell.focusedOutput() orelse return;
            const m = theme.shadow_margin;
            const pl = osd_mod.placementFor(
                oc.anchor,
                @floatFromInt(oc.margin_x),
                @floatFromInt(oc.margin_y),
                m,
                o.shell.config.current.bar,
            );
            o.surface = Surface.create(o.shell, output, .{
                .namespace = theme.osd_namespace,
                .layer = .overlay,
                .anchor = pl.anchor,
                .width = @intFromFloat(w + 2 * m),
                .height = @intFromFloat(h + 2 * m),
                .exclusive = -1,
                .margin = pl.margin,
            }, .{ .context = o, .build = build, .event = event }) catch null;
            const s = o.surface orelse return;
            s.setInput(&.{});
            o.hidden = true;
            o.last_anchor = oc.anchor;
        }
        const s = o.surface.?;
        if (o.hidden) {
            o.hidden = false;
            ui_mod.motion.popIn(s, tag_root, 0.9);
        }
        s.invalidate();
    }
};

/// The display name of the current input method: the fcitx5 name, else the id.
pub fn imName(kp: *const kimpanel_mod.Kimpanel) []const u8 {
    const cur = kp.current_im.slice();
    for (kp.ims[0..kp.im_n]) |*ent| {
        if (ent.id.eqlStr(cur) and ent.name.len > 0) return ent.name.slice();
    }
    return cur;
}

/// The index of the current input method in the group, or null.
pub fn imIndex(kp: *const kimpanel_mod.Kimpanel) ?usize {
    for (kp.ims[0..kp.im_n], 0..) |*ent, i| if (ent.id.eql(kp.current_im)) return i;
    return null;
}

fn osdOf(context: *anyopaque) *ImeOsd {
    return @ptrCast(@alignCast(context));
}

fn onHide(context: *anyopaque) void {
    const o = osdOf(context);
    const s = o.surface orelse return;
    o.hidden = true;
    if (!ui_mod.animOn()) {
        s.destroy();
        o.surface = null;
        return;
    }
    ui_mod.motion.fadeOut(s, tag_root);
    o.drop_timer.after(2000);
}

fn onDrop(context: *anyopaque) void {
    const o = osdOf(context);
    if (!o.hidden) return;
    if (o.surface) |s| s.destroy();
    o.surface = null;
}

fn build(context: *anyopaque, ui: *Ui) void {
    const o = osdOf(context);
    if (o.hidden) ui.blur_on = false;
    const kp = &o.shell.kimpanel;
    const m = theme.shadow_margin;
    const r: Rect = .{ .x = m, .y = m, .w = w, .h = h };
    ui.push(tag_root, .{});
    // A plain panel: no drop shadow, rim or bottom shade. Those showed as a line under the panel.
    if (theme.is_liquid) {
        ui.drawLiquidChrome(r, 28, theme.glass_l2, .l2, false);
    } else {
        ui.blur(r, 28);
        ui.boxEdge(0, r, 28, theme.glass_l2, theme.outline);
    }
    const t: Rect = .{ .x = r.x + (w - tile) / 2, .y = r.y + 20, .w = tile, .h = tile };
    ui.box(0, t, 18, theme.alpha(theme.accent, 0.22));
    const logo = o.shell.icons.drawImLogo(
        &o.shell.tray.overrides,
        o.shell.gpa,
        ui,
        kp.imIcon(),
        kp.current_im.slice(),
        ui_mod.centered(t, icon_side, icon_side),
        theme.text_primary,
    );
    // No icon file: the text badge.
    if (!logo) {
        ui.fitted(ui_mod.insetXY(t, 6, 0), kp.shortBadge(), 26, theme.text_primary, .bold, .center);
    }
    const name_r: Rect = .{ .x = r.x + 16, .y = t.y + tile + 10, .w = w - 32, .h = 22 };
    ui.fitted(name_r, imName(kp), theme.body, theme.text_primary, .medium, .center);
    const n = @min(kp.im_n, max_dots);
    if (n >= 2) {
        const cur = imIndex(kp);
        const nf: f32 = @floatFromInt(n);
        var x = r.x + (w - (nf - 1) * 12 - 14) / 2;
        const y = name_r.y + name_r.h + 12;
        for (0..n) |i| {
            const on = cur != null and cur.? == i;
            const dw: f32 = if (on) 14 else 6;
            const col = if (on) theme.accent else theme.text_tertiary;
            const dot: Rect = .{ .x = x, .y = y, .w = dw, .h = 6 };
            ui.glide(ui_mod.tag("ime_osd.dot", @intCast(i)), dot, 3, col);
            x += dw + 6;
        }
    }
    ui.pop();
}

fn event(context: *anyopaque, _: *Surface, ev: surface_mod.Event) void {
    const o = osdOf(context);
    if (ev == .closed) {
        o.hide_timer.cancel();
        o.drop_timer.cancel();
        if (o.surface) |s| s.destroy();
        o.surface = null;
    }
}
