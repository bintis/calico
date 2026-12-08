// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The OSD (design 2.4, 5.10): a short pill at the bottom center of the
//! focused output for volume and brightness changes. It fades in, the value
//! bar eases, and it fades out 1.5 s after the last change. The surface is
//! destroyed 2 s after it is hidden.
const std = @import("std");
const theme = @import("../theme.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const Shell = @import("../shell.zig").Shell;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const Kind = enum { volume, brightness };
const tag_root = ui_mod.tag("osd.root", 0);
const w: f32 = 280;
const h: f32 = 56;

pub const Osd = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    hide_timer: timer_mod.Timer = .{},
    drop_timer: timer_mod.Timer = .{},
    kind: Kind = .volume,
    value: f32 = 0,
    muted: bool = false,
    hidden: bool = true,

    pub fn init(o: *Osd, shell: *Shell) !void {
        o.* = .{ .shell = shell };
        try o.hide_timer.init(&shell.loop, o, onHide);
        try o.drop_timer.init(&shell.loop, o, onDrop);
    }

    pub fn deinit(o: *Osd) void {
        if (o.surface) |s| s.destroy();
        o.hide_timer.deinit(&o.shell.loop);
        o.drop_timer.deinit(&o.shell.loop);
    }

    pub fn showVolume(o: *Osd) void {
        if (!o.shell.config.current.sound.osd_enabled) return;
        o.kind = .volume;
        o.value = o.shell.audio.volume;
        o.muted = o.shell.audio.muted or !o.shell.audio.known;
        o.show();
    }

    pub fn showBrightness(o: *Osd, value: f32) void {
        o.kind = .brightness;
        o.value = value;
        o.muted = false;
        o.show();
    }

    pub fn hideNow(o: *Osd) void {
        o.hide_timer.cancel();
        o.drop_timer.cancel();
        o.hidden = true;
        if (o.surface) |s| s.destroy();
        o.surface = null;
    }

    fn show(o: *Osd) void {
        o.drop_timer.cancel();
        o.hide_timer.after(1500);
        if (o.surface == null) {
            const output = o.shell.focusedOutput() orelse return;
            const m = theme.shadow_margin;
            o.surface = Surface.create(o.shell, output, .{
                .namespace = theme.osd_namespace,
                .layer = .overlay,
                .anchor = surface_mod.anchor_bottom,
                .width = @intFromFloat(w + 2 * m),
                .height = @intFromFloat(h + 2 * m),
                .exclusive = -1,
                .margin = .{ 0, 0, @intFromFloat(96 - m), 0 },
            }, .{ .context = o, .build = build, .event = event }) catch null;
            const s = o.surface orelse return;
            s.setInput(&.{});
            o.hidden = true;
        }
        const s = o.surface.?;
        if (o.hidden) {
            o.hidden = false;
            s.animateAfterBuild(tag_root, .{ .property = .opacity, .from = .{ 0, 0 },
                .to = .{ 1, 1 }, .duration_ms = theme.t_fast_ms, .curve = theme.out });
            s.animateAfterBuild(tag_root, .{ .property = .scale, .from = .{ 0.92, 0.92 },
                .to = .{ 1, 1 }, .duration_ms = 180, .curve = theme.snappy });
        }
        s.invalidate();
    }
};

fn osdOf(context: *anyopaque) *Osd {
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
    s.animate(tag_root, .{ .property = .opacity, .to = .{ 0, 0 }, .duration_ms = theme.t_base_ms, .curve = theme.in });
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
    const m = theme.shadow_margin;
    const r: Rect = .{ .x = m, .y = m, .w = w, .h = h };
    ui.push(tag_root, .{});
    ui.glass(r, .l2, h / 2);
    const icon: ui_mod.Icon = switch (o.kind) {
        .volume => if (o.muted) .volume_mute else if (o.value < 0.34) .volume_low else .speaker,
        .brightness => .sun,
    };
    ui.icon(.{ .x = r.x + 18, .y = r.y + (h - 22) / 2, .w = 22, .h = 22 }, icon, theme.text_primary);
    const bar: Rect = .{ .x = r.x + 54, .y = r.y + h / 2 - 3, .w = w - 54 - 62, .h = 6 };
    ui.box(0, bar, 3, theme.track);
    var fill = bar;
    fill.w = @max(6, bar.w * std.math.clamp(o.value, 0, 1));
    ui.glide(ui_mod.tag("osd.fill", 0), fill, 3, if (o.muted) theme.text_tertiary else theme.accent);
    ui.label(.{ .x = r.x + w - 58, .y = r.y, .w = 40, .h = h }, ui.fmt("{d:.0}", .{o.value * 100}), theme.body, theme.text_primary, .medium, .end);
    ui.pop();
}

fn event(context: *anyopaque, _: *Surface, ev: surface_mod.Event) void {
    const o = osdOf(context);
    if (ev == .closed) {
        if (o.surface) |s| s.destroy();
        o.surface = null;
    }
}
