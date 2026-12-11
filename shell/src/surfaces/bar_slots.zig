// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Custom Bar slot measurement, drawing, and click dispatch for all AppletKind items.
const std = @import("std");
const config = @import("../core/config.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const comp_mod = @import("../compositor/api.zig");
const surface_mod = @import("../core/surface.zig");
const bar_mod = @import("bar.zig");
const weather_mod = @import("bar_weather.zig");
const bar_dock = @import("bar_dock.zig");
const bar_capsule = @import("bar_capsule.zig");
const Shell = @import("../shell.zig").Shell;

const Bar = bar_mod.Bar;
const Applet = bar_mod.Applet;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub fn kindToApplet(k: config.AppletKind) ?Applet {
    return switch (k) {
        .launcher => .launcher,
        .workspaces => .workspaces,
        .apps => .apps,
        .clock => .clock,
        .media => .media,
        .tray => .tray,
        .resources => .resources,
        .ime => .ime,
        .tiling => .tiling,
        .volume => .volume,
        .network => .network,
        .notifications => .notifications,
        .power => .power,
        .weather => .weather,
        .battery => .battery,
        .show_desktop, .spacer, .separator, .plugin => null,
    };
}

pub fn findPlugin(sh: *const Shell, name: []const u8) ?usize {
    if (name.len == 0) return null;
    for (sh.plugins.slice(), 0..) |*p, i| {
        if (!p.hasSlot()) continue;
        if (std.mem.eql(u8, p.name.slice(), name) or
            std.mem.eql(u8, p.name_zh.slice(), name) or
            std.mem.eql(u8, p.id.slice(), name)) return i;
    }
    return null;
}

pub fn spacerWidth(arg: []const u8) f32 {
    if (arg.len == 0) return 12;
    const v = std.fmt.parseFloat(f32, arg) catch 12;
    return std.math.clamp(v, 4, 240);
}

pub fn measureKind(
    ui: *Ui,
    b: *const Bar,
    kind: config.AppletKind,
    arg: []const u8,
    clock_text: []const u8,
) f32 {
    if (kindToApplet(kind)) |a| return bar_mod.measureApplet(ui, b, a, clock_text);
    return switch (kind) {
        .show_desktop => 22,
        .spacer => spacerWidth(arg),
        .separator => 11,
        .plugin => if (findPlugin(b.shell, arg)) |pi|
            bar_mod.pluginItemW(ui, &b.shell.plugins.items[pi]).w
        else
            0,
        else => 0,
    };
}

pub fn drawPluginSlot(ui: *Ui, sh: *Shell, idx: usize, x: f32, y: f32) f32 {
    if (idx >= sh.plugins.n) return 0;
    const p = &sh.plugins.items[idx];
    const txt = if (p.text.len > 0) p.text.slice() else p.title();
    const pw = bar_mod.pluginItemW(ui, p);
    const w = pw.w;
    const bw = pw.bw;
    const r: Rect = .{ .x = x, .y = y, .w = w, .h = theme.item_height };
    const rad = theme.controlRadius(r.h);
    const bg_hex: u24 = if (theme.is_light) 0xF5F2EB else 0x161820;
    const acc = if (p.accent_hex) |hx|
        theme.rgb(theme.ensureContrast(hx, bg_hex, 3.5), 1)
    else
        theme.accent;
    _ = ui.button(bar_mod.id_plugin_base + @as(u32, @intCast(idx)), r, rad);
    if (p.icon_only) {
        bar_mod.pluginGlyph(ui, sh, p, ui_mod.centered(r, 16, 16), acc);
        bar_mod.pluginDot(ui, p, r);
        return w;
    }
    const ic_r: Rect = .{ .x = r.x + 7, .y = r.y + (r.h - 13) / 2, .w = 13, .h = 13 };
    bar_mod.pluginGlyph(ui, sh, p, ic_r, acc);
    const tr: Rect = .{ .x = r.x + 23, .y = r.y, .w = @max(0, w - 28 - bw), .h = r.h };
    ui.fitted(tr, txt, theme.caption, theme.text_primary, .medium, .start);
    if (p.badge.len > 0) {
        const br: Rect = .{
            .x = r.x + w - bw - 4,
            .y = r.y + (r.h - 14) / 2,
            .w = bw,
            .h = 14,
        };
        ui.box(0, br, theme.controlRadius(14), acc);
        ui.label(br, p.badge.slice(), 9, theme.on_accent, .bold, .center);
    }
    return w;
}

pub fn drawKind(
    ui: *Ui,
    b: *Bar,
    slot_idx: u8,
    kind: config.AppletKind,
    arg: []const u8,
    x: f32,
    item_y: f32,
    clock_text: []const u8,
    max_x: f32,
) f32 {
    if (slot_idx < b.slot_kinds.len) {
        b.slot_kinds[slot_idx] = kind;
        b.slot_args[slot_idx].set(arg);
    }
    b.cur_slot_idx = slot_idx;
    defer b.cur_slot_idx = null;
    if (kindToApplet(kind)) |a| {
        return bar_mod.drawApplet(ui, b, a, x, item_y, clock_text, max_x);
    }
    switch (kind) {
        .spacer => return spacerWidth(arg),
        .separator => {
            const sep_r: Rect = .{
                .x = x + 5,
                .y = item_y + 4,
                .w = 1,
                .h = theme.item_height - 8,
            };
            ui.box(0, sep_r, 0, theme.separator);
            return 11;
        },
        .show_desktop => {
            const r: Rect = .{ .x = x, .y = item_y, .w = 22, .h = theme.item_height };
            const rad = theme.controlRadius(r.h);
            _ = ui.button(b.hitId(.show_desktop), r, rad);
            ui.icon(ui_mod.centered(r, 15, 15), .monitor, theme.text_secondary);
            b.recordSlot(.show_desktop, r);
            return 22;
        },
        .plugin => if (findPlugin(b.shell, arg)) |pi| {
            return drawPluginSlot(ui, b.shell, pi, x, item_y);
        },
        else => {},
    }
    return 0;
}

pub fn measureZoneLayout(
    ui: *Ui,
    b: *const Bar,
    lay: *const config.Config.Bar.ResolvedLayout,
    zone: config.BarZone,
    clock_text: []const u8,
) f32 {
    var total: f32 = 0;
    var first = true;
    for (0..lay.slot_count) |si| {
        const sl = &lay.slots[si];
        if (lay.islands[sl.island].zone != zone) continue;
        const w = measureKind(ui, b, sl.kind, sl.arg.slice(), clock_text);
        if (w <= 0) continue;
        if (!first) total += theme.item_gap;
        total += w;
        first = false;
    }
    return total;
}

pub fn drawZoneLayout(
    ui: *Ui,
    b: *Bar,
    lay: *const config.Config.Bar.ResolvedLayout,
    zone: config.BarZone,
    start_x: f32,
    item_y: f32,
    clock_text: []const u8,
    max_x: f32,
) f32 {
    var x = start_x;
    for (0..lay.slot_count) |si| {
        const sl = &lay.slots[si];
        if (lay.islands[sl.island].zone != zone) continue;
        if (x >= max_x) break;
        const w = drawKind(
            ui,
            b,
            @intCast(si),
            sl.kind,
            sl.arg.slice(),
            x,
            item_y,
            clock_text,
            max_x,
        );
        if (w > 0) x += w + theme.item_gap;
    }
    return x;
}

pub fn triggerKind(
    b: *Bar,
    kind: config.AppletKind,
    btn: surface_mod.Button,
    arg: []const u8,
) bool {
    const sh = b.shell;
    switch (kind) {
        .launcher => sh.launcher.toggle(b.output),
        .clock => sh.popup.toggle(.center, b),
        .resources => sh.popup.toggle(.resources, b),
        .weather => weather_mod.open(b, sh.popup.anchor_override orelse b.anchor(.weather)),
        .battery => sh.popup.toggle(.power, b),
        .ime => if (btn == .right) sh.kimpanel.toggle() else sh.popup.toggle(.ime, b),
        .volume => if (btn == .right) sh.audio.toggleMute() else sh.popup.toggle(.volume, b),
        .network => sh.popup.toggle(.network, b),
        .notifications => if (btn == .right)
            sh.notes.toggleDnd()
        else
            sh.popup.toggle(.notifications, b),
        .power => sh.popup.toggle(.power, b),
        .media => bar_capsule.open(b, .media, null, bar_dock.active(sh)),
        .tiling => if (btn == .right) {
            const has_scroll = comp_mod.caps(sh.comp.driver).layout_scroll;
            const next: config.LayoutMode = if (!has_scroll)
                (if (sh.layout_mode == .float) .tile else .float)
            else switch (sh.layout_mode) {
                .tile => .scroll,
                .scroll => .float,
                .float => .tile,
            };
            sh.setLayoutMode(next, true);
        } else sh.popup.toggle(.tiling, b),
        .show_desktop => bar_mod.toggleShowDesktop(b),
        .plugin => if (findPlugin(sh, arg)) |pi| {
            const act = if (btn == .right) "right" else "click";
            _ = sh.plugins.trigger(pi, act);
        },
        else => return false,
    }
    return true;
}
