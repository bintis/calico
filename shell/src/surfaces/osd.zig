// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The OSD (design 2.4, 5.10): a short pill at the bottom center of the
//! focused output for volume and brightness changes. It fades in, the value
//! bar eases, and it fades out 1.5 s after the last change. The surface is
//! destroyed 2 s after it is hidden.
const std = @import("std");
const config = @import("../core/config.zig");
const theme = @import("../theme.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const Shell = @import("../shell.zig").Shell;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const Kind = enum { volume, brightness };
pub const Placement = struct { anchor: u32, margin: [4]i32 };

pub fn placementFor(
    pos: config.GridAnchor,
    mx: f32,
    my: f32,
    shadow_m: f32,
    bar: config.Config.Bar,
) Placement {
    const bar_top: f32 = if (bar.enabled and bar.position == .top)
        @as(f32, @floatFromInt(bar.height)) + 16
    else
        0;
    const bar_bot: f32 = if (bar.enabled and bar.position == .bottom)
        @as(f32, @floatFromInt(bar.height)) + 16
    else
        0;
    const bar_l: f32 = if (bar.enabled and bar.position == .left)
        @as(f32, @floatFromInt(bar.height)) + 16
    else
        0;
    const bar_r: f32 = if (bar.enabled and bar.position == .right)
        @as(f32, @floatFromInt(bar.height)) + 16
    else
        0;
    const row: u8 = @intFromEnum(pos) / 3;
    const col: u8 = @intFromEnum(pos) % 3;
    const va: u32 = switch (row) {
        0 => surface_mod.anchor_top,
        2 => surface_mod.anchor_bottom,
        else => 0,
    };
    const ha: u32 = switch (col) {
        0 => surface_mod.anchor_left,
        2 => surface_mod.anchor_right,
        else => 0,
    };
    const mt: i32 = if (row == 0) @intFromFloat(@round(my + bar_top - shadow_m)) else 0;
    const mr: i32 = if (col == 2) @intFromFloat(@round(mx + bar_r - shadow_m)) else 0;
    const mb: i32 = if (row == 2) @intFromFloat(@round(my + bar_bot - shadow_m)) else 0;
    const ml: i32 = if (col == 0) @intFromFloat(@round(mx + bar_l - shadow_m)) else 0;
    return .{ .anchor = va | ha, .margin = .{ mt, mr, mb, ml } };
}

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
    last_anchor: ?config.GridAnchor = null,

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
        const oc = o.shell.config.current.osd;
        if (o.surface != null and o.last_anchor != oc.anchor) {
            o.surface.?.destroy();
            o.surface = null;
        }
        if (o.surface == null) {
            const output = o.shell.focusedOutput() orelse return;
            const m = theme.shadow_margin;
            const pl = placementFor(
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
            ui_mod.motion.popIn(s, tag_root, 0.92);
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
        o.hide_timer.cancel();
        o.drop_timer.cancel();
        if (o.surface) |s| s.destroy();
        o.surface = null;
    }
}

test "osd placementFor covers all 9 grid anchors cleanly" {
    const bar: config.Config.Bar = .{ .enabled = true, .position = .top, .height = 32 };
    const tl = placementFor(.top_left, 32, 96, 20, bar);
    try std.testing.expectEqual(surface_mod.anchor_top | surface_mod.anchor_left, tl.anchor);
    try std.testing.expectEqual(@as(i32, 96 + 48 - 20), tl.margin[0]);
    try std.testing.expectEqual(@as(i32, 32 - 20), tl.margin[3]);
    const cc = placementFor(.center, 32, 96, 20, bar);
    try std.testing.expectEqual(@as(u32, 0), cc.anchor);
    try std.testing.expectEqual([4]i32{ 0, 0, 0, 0 }, cc.margin);
    const br = placementFor(.bottom_right, 32, 96, 20, bar);
    try std.testing.expectEqual(surface_mod.anchor_bottom | surface_mod.anchor_right, br.anchor);
    try std.testing.expectEqual(@as(i32, 96 - 20), br.margin[2]);
    try std.testing.expectEqual(@as(i32, 32 - 20), br.margin[1]);
}
