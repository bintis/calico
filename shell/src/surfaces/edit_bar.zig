// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Real-time Top Bar & Multi-Instance Island Editor inside Desktop Edit Mode.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const config = @import("../core/config.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const ed_mod = @import("editmode.zig");

const EditMode = ed_mod.EditMode;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const max_isl = config.max_islands;
const max_sl = config.max_slots;

const base: u32 = 0x500;
const id_mode_std: u32 = base + 0x00;
const id_mode_free: u32 = base + 0x01;
const id_isl_add_l: u32 = base + 0x02;
const id_isl_add_c: u32 = base + 0x03;
const id_isl_add_r: u32 = base + 0x04;
/// Adds a floating island.
const id_isl_add_f: u32 = base + 0x05;
const id_sd_off: u32 = base + 0x06; // + 0..2
const id_bar_st: u32 = base + 0x10; // + 0..8
const id_isl_del: u32 = base + 0x20;
const id_isl_zone: u32 = base + 0x40;
const id_isl_acc: u32 = base + 0x60;
const id_isl_up: u32 = base + 0x80;
const id_isl_dn: u32 = base + 0xA0;
const id_isl_pick: u32 = base + 0xC0;
const id_sl_del: u32 = base + 0x100;
const id_sl_up: u32 = base + 0x140;
const id_sl_dn: u32 = base + 0x180;
const id_add_kind: u32 = base + 0x1C0;
const id_add_plug: u32 = base + 0x1E0;

fn kindName(k: config.AppletKind) []const u8 {
    return switch (k) {
        .launcher => i18n.t("settings.bar.applet_launcher"),
        .workspaces => i18n.t("settings.bar.applet_workspaces"),
        .apps => i18n.t("settings.bar.applet_apps"),
        .clock => i18n.t("settings.bar.applet_clock"),
        .media => i18n.t("settings.bar.applet_media"),
        .tray => i18n.t("settings.bar.applet_tray"),
        .resources => i18n.t("settings.bar.applet_resources"),
        .ime => i18n.t("settings.bar.applet_ime"),
        .tiling => i18n.t("settings.bar.applet_tiling"),
        .volume => i18n.t("settings.bar.applet_volume"),
        .network => i18n.t("settings.bar.applet_network"),
        .notifications => i18n.t("settings.bar.applet_notifications"),
        .power => i18n.t("settings.bar.applet_power"),
        .weather => i18n.t("settings.bar.applet_weather"),
        .battery => i18n.t("settings.bar.applet_battery"),
        .show_desktop => i18n.t("settings.bar.applet_show_desktop"),
        .spacer => i18n.t("settings.bar.applet_spacer"),
        .separator => i18n.t("settings.bar.applet_separator"),
        .plugin => i18n.t("settings.bar.applet_plugin"),
    };
}

fn zoneTxt(z: config.BarZone) []const u8 {
    return switch (z) {
        .left => i18n.t("settings.common.left"),
        .center => i18n.t("settings.common.center"),
        .right => i18n.t("settings.common.right"),
        .off => i18n.t("surfaces.edit.floating"),
    };
}

pub fn contentHeight(em: *const EditMode, cfg: config.Config) f32 {
    const lay = cfg.bar.resolvedLayout(cfg.barBeside());
    var h: f32 = 250; // header, pos, sd, mode, look/beside, add-island
    for (0..lay.island_count) |ii| {
        h += 34;
        var cnt: usize = 0;
        for (0..lay.slot_count) |si| {
            if (lay.slots[si].island == ii) cnt += 1;
        }
        h += @as(f32, @floatFromInt(@max(@as(usize, 1), cnt))) * 30;
    }
    const pls: f32 = @floatFromInt(@min(em.shell.plugins.n, 12));
    h += 170 + @ceil(pls / 3.0) * 30;
    return h;
}

pub fn draw(em: *EditMode, ui: *Ui, ix: f32, start_y: f32, iw: f32) void {
    const cfg = em.shell.config.current;
    const b = cfg.bar;
    var y = start_y;

    ed_mod.popToggle(ui, ed_mod.id_bar_en, ix, y, iw, i18n.t("surfaces.edit.show_bar"), b.enabled);
    y += 32;
    const bp_l = [_][]const u8{
        i18n.t("surfaces.edit.top"),
        i18n.t("surfaces.edit.bottom"),
        i18n.t("surfaces.edit.left"),
        i18n.t("surfaces.edit.right"),
    };
    const bp_r: Rect = .{ .x = ix, .y = y, .w = iw, .h = 28 };
    ed_mod.drawSeg(ui, ed_mod.id_bar_pos, bp_r, &bp_l, @backingInt(b.position));
    y += 34;
    const sd_l = [_][]const u8{
        i18n.t("settings.bar.minimize_off"),
        i18n.t("settings.bar.left_end"),
        i18n.t("settings.bar.right_end"),
    };
    const sd_r: Rect = .{ .x = ix, .y = y, .w = iw, .h = 28 };
    ed_mod.drawSeg(ui, id_sd_off, sd_r, &sd_l, @backingInt(b.show_desktop));
    y += 34;

    const islands = cfg.barIslands();
    const isl_lbl = i18n.t("settings.bar.islands");
    ed_mod.popToggle(ui, ed_mod.id_isl_en, ix, y, iw, isl_lbl, islands);
    y += 32;
    if (islands) {
        const il_l = [_][]const u8{
            i18n.t("settings.bar.look_separate"),
            i18n.t("settings.bar.look_nested"),
        };
        const il_r: Rect = .{ .x = ix, .y = y, .w = iw, .h = 28 };
        ed_mod.drawSeg(ui, ed_mod.id_isl_look, il_r, &il_l, @backingInt(b.look(cfg.barBeside())));
        y += 34;
        const bd_lbl = i18n.t("settings.bar.beside_dock");
        ed_mod.popToggle(ui, ed_mod.id_isl_dock, ix, y, iw, bd_lbl, cfg.besideWanted());
        y += 32;
        // The settings program has all styles. A style that has no item
        // here shows no selection.
        const st_l = [_][]const u8{
            i18n.t("settings.common.square"),
            i18n.t("settings.common.pill"),
            i18n.t("settings.bar.style_chamfer"),
        };
        const st_i: ?usize = switch (cfg.barStyle()) {
            .rect => 0,
            .pill => 1,
            .notch => 2,
            else => null,
        };
        ed_mod.drawSeg(ui, id_bar_st, .{ .x = ix, .y = y, .w = iw, .h = 28 }, &st_l, st_i);
        y += 34;
    }

    const mode_l = [_][]const u8{
        i18n.t("settings.bar.preset_zones"),
        i18n.t("settings.bar.free_islands"),
    };
    ed_mod.drawSeg(
        ui,
        id_mode_std,
        .{ .x = ix, .y = y, .w = iw, .h = 28 },
        &mode_l,
        if (b.custom_layout) 1 else 0,
    );
    y += 36;

    // Add-island row.
    const zs = [_]config.BarZone{ .left, .center, .right, .off };
    var ax = ix;
    for (zs, 0..) |z, k| {
        const txt = ui.fmt("+ {s}", .{zoneTxt(z)});
        const cw = (iw - 18) / 4;
        const cr: Rect = .{ .x = ax, .y = y, .w = cw, .h = 26 };
        chip(ui, id_isl_add_l + @as(u32, @intCast(k)), cr, txt, false);
        ax += cw + 6;
    }
    y += 34;

    const lay = b.resolvedLayout(cfg.barBeside());
    const tgt = if (lay.island_count > 0) @min(em.bar_target_isl, lay.island_count - 1) else 0;
    const target_isl = tgt;

    for (0..lay.island_count) |ii| {
        const isl = &lay.islands[ii];
        const is_tgt = target_isl == ii;
        const hdr: Rect = .{ .x = ix, .y = y, .w = iw, .h = 30 };
        const bg = if (is_tgt) theme.alpha(theme.accent, 0.16) else theme.card_hover;
        ui.boxEdge(0, hdr, 6, bg, if (is_tgt) theme.accent else theme.outline);
        const pick_r: Rect = .{ .x = hdr.x + 4, .y = hdr.y, .w = 104, .h = hdr.h };
        _ = ui.button(id_isl_pick + @as(u32, @intCast(ii)), pick_r, 6);
        ui.fitted(
            pick_r,
            i18n.fmt(ui, "settings.bar.island_n", .{ii + 1}),
            theme.caption,
            if (is_tgt) theme.accent else theme.text_primary,
            .bold,
            .start,
        );
        const del_r: Rect = .{ .x = hdr.x + hdr.w - 26, .y = hdr.y + 3, .w = 24, .h = 24 };
        iconBtn(ui, id_isl_del + @as(u32, @intCast(ii)), del_r, .close, true, theme.destructive);
        const dn_r: Rect = .{ .x = del_r.x - 26, .y = del_r.y, .w = 24, .h = 24 };
        const dn_en = ii + 1 < lay.island_count;
        iconBtn(
            ui,
            id_isl_dn + @as(u32, @intCast(ii)),
            dn_r,
            .chevron_down,
            dn_en,
            theme.text_primary,
        );
        const up_r: Rect = .{ .x = dn_r.x - 26, .y = del_r.y, .w = 24, .h = 24 };
        iconBtn(
            ui,
            id_isl_up + @as(u32, @intCast(ii)),
            up_r,
            .chevron_up,
            ii > 0,
            theme.text_primary,
        );
        const acc_r: Rect = .{ .x = up_r.x - 42, .y = hdr.y + 4, .w = 38, .h = 22 };
        chip(ui, id_isl_acc + @as(u32, @intCast(ii)), acc_r, "!", isl.accent);
        const zn_r: Rect = .{ .x = acc_r.x - 58, .y = hdr.y + 4, .w = 54, .h = 22 };
        chip(ui, id_isl_zone + @as(u32, @intCast(ii)), zn_r, zoneTxt(isl.zone), true);
        y += 34;

        y = drawSlots(ui, &lay, ii, ix, y, iw);
    }

    _ = drawAdd(em, ui, target_isl, ix, y + 6, iw);
}

/// The applets of island `ii`: one row for each applet. Returns the y after the rows.
pub fn drawSlots(
    ui: *Ui,
    lay: *const config.Config.Bar.ResolvedLayout,
    ii: usize,
    ix: f32,
    y0: f32,
    iw: f32,
) f32 {
    var y = y0;
    var cnt: usize = 0;
    var pos: usize = 0;
    for (0..lay.slot_count) |si| if (lay.slots[si].island == ii) {
        cnt += 1;
    };
    if (cnt == 0) {
        ui.label(
            .{ .x = ix + 12, .y = y, .w = iw - 24, .h = 26 },
            i18n.t("settings.bar.drop_here"),
            theme.caption,
            theme.text_tertiary,
            .regular,
            .start,
        );
        return y + 30;
    }
    for (0..lay.slot_count) |si| {
        const sl = &lay.slots[si];
        if (sl.island != ii) continue;
        const sr: Rect = .{ .x = ix + 10, .y = y, .w = iw - 10, .h = 26 };
        ui.fitted(
            .{ .x = sr.x, .y = sr.y, .w = sr.w - 88, .h = sr.h },
            kindName(sl.kind),
            theme.footnote,
            theme.text_primary,
            .regular,
            .start,
        );
        const sdel: Rect = .{ .x = sr.x + sr.w - 26, .y = sr.y + 1, .w = 24, .h = 24 };
        iconBtn(ui, id_sl_del + @as(u32, @intCast(si)), sdel, .close, true, theme.destructive);
        const sdn: Rect = .{ .x = sdel.x - 26, .y = sdel.y, .w = 24, .h = 24 };
        iconBtn(
            ui,
            id_sl_dn + @as(u32, @intCast(si)),
            sdn,
            .chevron_down,
            pos + 1 < cnt,
            theme.text_primary,
        );
        const sup: Rect = .{ .x = sdn.x - 26, .y = sdel.y, .w = 24, .h = 24 };
        iconBtn(
            ui,
            id_sl_up + @as(u32, @intCast(si)),
            sup,
            .chevron_up,
            pos > 0,
            theme.text_primary,
        );
        y += 30;
        pos += 1;
    }
    return y;
}

/// The chips that add an applet to island `target_isl`. Returns the y after the chips.
pub fn drawAdd(em: *const EditMode, ui: *Ui, target_isl: usize, ix: f32, y0: f32, iw: f32) f32 {
    var y = y0;
    ui.label(
        .{ .x = ix, .y = y, .w = iw, .h = 18 },
        i18n.fmt(ui, "settings.bar.target_island", .{target_isl + 1}),
        theme.caption,
        theme.text_secondary,
        .bold,
        .start,
    );
    y += 22;
    var cx = ix;
    for (std.enums.values(config.AppletKind)) |k| {
        if (k == .plugin) continue;
        const txt = ui.fmt("+ {s}", .{kindName(k)});
        const cw = @min(iw, ui.textWidth(txt, theme.caption, .medium) + 16);
        if (cx > ix and cx + cw > ix + iw) {
            cx = ix;
            y += 28;
        }
        const kr: Rect = .{ .x = cx, .y = y, .w = cw, .h = 24 };
        chip(ui, id_add_kind + @as(u32, @backingInt(k)), kr, txt, false);
        cx += cw + 5;
    }
    for (em.shell.plugins.slice(), 0..) |*pl, pi| {
        if (!pl.hasSlot() or pi >= 28) continue;
        const txt = ui.fmt("+ {s}", .{pl.title()});
        const cw = @min(iw, ui.textWidth(txt, theme.caption, .medium) + 16);
        if (cx > ix and cx + cw > ix + iw) {
            cx = ix;
            y += 28;
        }
        const pr: Rect = .{ .x = cx, .y = y, .w = cw, .h = 24 };
        chip(ui, id_add_plug + @as(u32, @intCast(pi)), pr, txt, false);
        cx += cw + 5;
    }
    return y + 28;
}

/// Height of `drawAdd`.
pub fn addHeight(em: *const EditMode) f32 {
    const pls: f32 = @floatFromInt(@min(em.shell.plugins.n, 12));
    return 22 + 5 * 28 + @ceil(pls / 3.0) * 28;
}

pub fn chip(ui: *Ui, id: u32, r: Rect, txt: []const u8, on: bool) void {
    const rad = theme.controlRadius(r.h);
    const bg = if (on) theme.alpha(theme.accent, 0.24) else theme.card_hover;
    const ed = if (on) theme.accent else theme.outline;
    ui.boxEdge(0, r, rad, bg, ed);
    _ = ui.button(id, r, rad);
    const col = if (on) theme.text_primary else theme.text_secondary;
    ui.fitted(ui_mod.insetXY(r, 4, 0), txt, theme.caption, col, .medium, .center);
}

fn iconBtn(ui: *Ui, id: u32, r: Rect, icon: ui_mod.Icon, on: bool, col: anytype) void {
    ui.boxEdge(0, r, 4, theme.card_hover, theme.outline);
    if (on) _ = ui.button(id, r, 4);
    ui.icon(ui_mod.centered(r, 12, 12), icon, if (on) col else theme.text_tertiary);
}

/// True when the control edits only a floating island. A preset layout holds only
/// floating islands, and stays a preset.
fn keepsPreset(em: *const EditMode, bm: *const config.Config.Bar, id: u32) bool {
    if (id == id_isl_add_f) return true;
    for ([_]u32{ id_isl_del, id_isl_acc }) |first| {
        if (id >= first and id < first + bm.island_count) return true;
    }
    for ([_]u32{ id_sl_del, id_sl_up, id_sl_dn }) |first| {
        if (id >= first and id < first + bm.slot_count) return true;
    }
    const add = id >= id_add_kind and id < id_add_plug + 32;
    return add and em.bar_target_isl < bm.island_count;
}

pub fn handleClick(em: *EditMode, id: u32, next: *config.Config) bool {
    const bm = &next.bar;
    if (id == id_mode_std) {
        bm.resetLayout();
        return true;
    }
    if (id >= id_sd_off and id < id_sd_off + 3) {
        bm.show_desktop = @fromBackingInt(@intCast(@as(u8, @intCast(id - id_sd_off))));
        return true;
    }
    if (id >= id_bar_st and id < id_bar_st + 3) {
        const s = id - id_bar_st;
        bm.style = switch (s) {
            0 => .rect,
            1 => .pill,
            else => .notch,
        };
        return true;
    }
    if (id >= id_isl_pick and id < id_isl_pick + max_isl) {
        em.bar_target_isl = @intCast(id - id_isl_pick);
        if (em.surface) |s| s.invalidate();
        return false;
    }
    // Each other control edits a layout of the user.
    if (id < base or id >= id_add_plug + 32) return false;
    if (!keepsPreset(em, bm, id)) bm.ensureCustom(next.barBeside());
    if (id == id_mode_free) return true;
    if (id >= id_isl_add_l and id <= id_isl_add_f) {
        const zs = [_]config.BarZone{ .left, .center, .right, .off };
        const z = zs[id - id_isl_add_l];
        const ni = if (z == .off)
            bm.addFloat(120, 160)
        else
            bm.addIsland(z, false, "");
        if (ni) |n| em.bar_target_isl = n;
        return true;
    }
    if (id >= id_isl_del and id < id_isl_del + max_isl) {
        bm.removeIsland(@intCast(id - id_isl_del));
        if (em.bar_target_isl >= bm.island_count and bm.island_count > 0) {
            em.bar_target_isl = bm.island_count - 1;
        }
        return true;
    }
    if (id >= id_isl_zone and id < id_isl_zone + max_isl) {
        const ii = id - id_isl_zone;
        if (ii < bm.island_count) {
            const z = &bm.islands_def[ii].zone;
            z.* = switch (z.*) {
                .left => .center,
                .center => .right,
                .right => .off,
                .off => .left,
            };
            // A new floating island starts at a place that the user can see.
            const isl = &bm.islands_def[ii];
            const fresh = isl.floating() and isl.x == 0 and isl.y == 0;
            if (fresh) bm.placeIsland(@intCast(ii), .off, 120, 160, isl.h);
        }
        return true;
    }
    if (id >= id_isl_acc and id < id_isl_acc + max_isl) {
        const ii = id - id_isl_acc;
        if (ii < bm.island_count) bm.islands_def[ii].accent = !bm.islands_def[ii].accent;
        return true;
    }
    if (id >= id_isl_up and id < id_isl_up + max_isl) {
        const ii: u8 = @intCast(id - id_isl_up);
        if (ii > 0) bm.moveIsland(ii, ii - 1);
        return true;
    }
    if (id >= id_isl_dn and id < id_isl_dn + max_isl) {
        const ii: u8 = @intCast(id - id_isl_dn);
        if (ii + 1 < bm.island_count) bm.moveIsland(ii, ii + 1);
        return true;
    }
    if (id >= id_sl_del and id < id_sl_del + max_sl) {
        bm.removeSlot(@intCast(id - id_sl_del));
        return true;
    }
    if (id >= id_sl_up and id < id_sl_up + max_sl) {
        bm.moveSlotInIsland(@intCast(id - id_sl_up), -1);
        return true;
    }
    if (id >= id_sl_dn and id < id_sl_dn + max_sl) {
        bm.moveSlotInIsland(@intCast(id - id_sl_dn), 1);
        return true;
    }
    if (id >= id_add_kind and id < id_add_kind + 32) {
        const ks = std.enums.values(config.AppletKind);
        const ki = id - id_add_kind;
        if (ki < ks.len) {
            const isl = @min(em.bar_target_isl, bm.island_count -| 1);
            _ = bm.addSlot(isl, ks[ki], "");
        }
        return true;
    }
    if (id >= id_add_plug and id < id_add_plug + 32) {
        const pi = id - id_add_plug;
        if (pi < em.shell.plugins.n) {
            const isl = @min(em.bar_target_isl, bm.island_count -| 1);
            _ = bm.addSlot(isl, .plugin, em.shell.plugins.items[pi].name.slice());
        }
        return true;
    }
    return false;
}
