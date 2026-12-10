// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Custom Island & Multi-Instance Bar Builder for Settings -> Bar.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const config = @import("../core/config.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const model_mod = @import("model.zig");
const widgets = @import("widgets.zig");
const app_mod = @import("app.zig");

const App = app_mod.App;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Form = widgets.Form;
const max_isl = config.max_islands;
const max_sl = config.max_slots;

const base: u32 = app_mod.id_bar_builder;
const id_mode_std: u32 = base + 0x00;
const id_mode_free: u32 = base + 0x01;
const id_isl_add_l: u32 = base + 0x02;
const id_isl_add_c: u32 = base + 0x03;
const id_isl_add_r: u32 = base + 0x04;
const id_isl_del: u32 = base + 0x20;
const id_isl_zone: u32 = base + 0x40;
const id_isl_accent: u32 = base + 0x60;
const id_isl_up: u32 = base + 0x80;
const id_isl_dn: u32 = base + 0xA0;
const id_isl_pick: u32 = base + 0xC0;
const id_sl_del: u32 = base + 0x100;
const id_sl_up: u32 = base + 0x140;
const id_sl_dn: u32 = base + 0x180;
const id_add_kind: u32 = base + 0x1C0;
const id_add_plug: u32 = base + 0x1E0;

pub fn kindLabel(k: config.AppletKind) []const u8 {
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

/// `beside`: the center zone is at the right end of the right side (bar_beside.zig).
fn zoneLabel(z: config.BarZone, beside: bool) []const u8 {
    if (beside and z == .center) return i18n.t("settings.bar.right_end");
    return switch (z) {
        .left => i18n.t("settings.common.left"),
        .center => i18n.t("settings.common.center"),
        .right => i18n.t("settings.common.right"),
        .off => i18n.t("settings.common.off"),
    };
}

pub fn drawModeCard(a: *App, f: *Form) void {
    const b = &a.model.cfg.bar;
    _ = f.card(widgets.row_h);
    const labels = [_][]const u8{
        i18n.t("settings.bar.preset_zones"),
        i18n.t("settings.bar.free_islands"),
    };
    const sel: usize = if (b.custom_layout) 1 else 0;
    f.segRow(id_mode_std, i18n.t("settings.bar.custom_mode"), "", &labels, sel);
    f.space(12);
}

pub fn drawBuilder(a: *App, f: *Form) void {
    const ui = f.ui;
    const b = &a.model.cfg.bar;
    const lay = b.resolvedLayout(a.model.cfg.barBeside());
    const hdr_h: f32 = 44;
    const row_h: f32 = 40;

    if (a.bar_target_island >= lay.island_count and lay.island_count > 0) {
        a.bar_target_island = lay.island_count - 1;
    }

    var total_h: f32 = hdr_h + 64; // add-island bar + palette header
    for (0..lay.island_count) |ii| {
        total_h += hdr_h;
        var cnt: usize = 0;
        for (0..lay.slot_count) |si| {
            if (lay.slots[si].island == ii) cnt += 1;
        }
        total_h += @as(f32, @floatFromInt(@max(@as(usize, 1), cnt))) * row_h;
    }
    // Palette chip rows height estimate.
    const pal_rows: f32 = 4;
    total_h += pal_rows * 34 + 16;

    _ = f.card(total_h);
    // Add-island toolbar row.
    {
        const r = f.rowH(i18n.t("settings.bar.add_island"), "", hdr_h);
        if (widgets.visible(ui, r.y, r.h)) {
            const zones = [_]config.BarZone{ .left, .center, .right };
            var bx = r.x + r.w;
            var k: usize = 3;
            while (k > 0) {
                k -= 1;
                const z = zones[k];
                const txt = ui.fmt("+ {s}", .{zoneLabel(z, a.model.cfg.barBeside())});
                const bw = ui.textWidth(txt, theme.footnote, .medium) + 22;
                bx -= bw;
                const cr: Rect = .{ .x = bx, .y = r.y + (r.h - 28) / 2, .w = bw, .h = 28 };
                widgets.chip(ui, id_isl_add_l + @as(u32, @intCast(k)), cr, txt, false);
                bx -= 6;
            }
        }
    }

    for (0..lay.island_count) |ii| {
        const isl = &lay.islands[ii];
        const target = a.bar_target_island == ii;
        const ir = f.rowH("", "", hdr_h);
        if (widgets.visible(ui, ir.y, ir.h)) {
            const bg = if (target) theme.alpha(theme.accent, 0.14) else theme.card_hover;
            ui.box(0, .{ .x = ir.x - 6, .y = ir.y + 3, .w = ir.w + 12, .h = ir.h - 6 }, 8, bg);
            const title = if (isl.label.len > 0)
                ui.fmt("{s} ({s})", .{
                    i18n.fmt(ui, "settings.bar.island_n", .{ii + 1}),
                    isl.label.slice(),
                })
            else
                i18n.fmt(ui, "settings.bar.island_n", .{ii + 1});
            const pick_r: Rect = .{ .x = ir.x + 2, .y = ir.y + 6, .w = 140, .h = ir.h - 12 };
            _ = ui.button(id_isl_pick + @as(u32, @intCast(ii)), pick_r, 6);
            ui.fitted(
                pick_r,
                title,
                theme.footnote,
                if (target) theme.accent else theme.text_primary,
                .bold,
                .start,
            );
            // Zone chip, accent chip, up/dn/del
            const del_r = btnRect(ir.x + ir.w - 28, ir.y, hdr_h);
            iconBtn(
                ui,
                id_isl_del + @as(u32, @intCast(ii)),
                del_r,
                .close,
                true,
                theme.destructive,
            );
            const dn_r = btnRect(del_r.x - 32, ir.y, hdr_h);
            const dn_en = ii + 1 < lay.island_count;
            iconBtn(
                ui,
                id_isl_dn + @as(u32, @intCast(ii)),
                dn_r,
                .chevron_down,
                dn_en,
                theme.text_primary,
            );
            const up_r = btnRect(dn_r.x - 32, ir.y, hdr_h);
            iconBtn(
                ui,
                id_isl_up + @as(u32, @intCast(ii)),
                up_r,
                .chevron_up,
                ii > 0,
                theme.text_primary,
            );
            const acc_txt = i18n.t("settings.bar.accent_fill");
            const acc_w = ui.textWidth(acc_txt, theme.footnote, .medium) + 18;
            const acc_r: Rect = .{
                .x = up_r.x - acc_w - 6,
                .y = ir.y + (hdr_h - 26) / 2,
                .w = acc_w,
                .h = 26,
            };
            widgets.chip(ui, id_isl_accent + @as(u32, @intCast(ii)), acc_r, acc_txt, isl.accent);
            const z_txt = zoneLabel(isl.zone, a.model.cfg.barBeside());
            const z_w = ui.textWidth(z_txt, theme.footnote, .medium) + 18;
            const z_r: Rect = .{
                .x = acc_r.x - z_w - 6,
                .y = ir.y + (hdr_h - 26) / 2,
                .w = z_w,
                .h = 26,
            };
            widgets.chip(ui, id_isl_zone + @as(u32, @intCast(ii)), z_r, z_txt, true);
        }

        var count: usize = 0;
        var pos_in: usize = 0;
        for (0..lay.slot_count) |si| {
            if (lay.slots[si].island == ii) count += 1;
        }
        if (count == 0) {
            const er = f.rowH("", "", row_h);
            if (widgets.visible(ui, er.y, er.h)) {
                ui.fitted(
                    .{ .x = er.x + 18, .y = er.y, .w = er.w - 36, .h = er.h },
                    i18n.t("settings.bar.drop_here"),
                    theme.footnote,
                    theme.text_tertiary,
                    .regular,
                    .start,
                );
            }
            continue;
        }
        for (0..lay.slot_count) |si| {
            const sl = &lay.slots[si];
            if (sl.island != ii) continue;
            const sr = f.rowH("", "", row_h);
            if (widgets.visible(ui, sr.y, sr.h)) {
                const nm = if (sl.arg.len > 0)
                    ui.fmt("{s} ({s})", .{ kindLabel(sl.kind), sl.arg.slice() })
                else
                    kindLabel(sl.kind);
                ui.fitted(
                    .{ .x = sr.x + 18, .y = sr.y, .w = sr.w - 130, .h = sr.h },
                    nm,
                    theme.body,
                    theme.text_primary,
                    .regular,
                    .start,
                );
                const sdel = btnRect(sr.x + sr.w - 28, sr.y, row_h);
                iconBtn(
                    ui,
                    id_sl_del + @as(u32, @intCast(si)),
                    sdel,
                    .close,
                    true,
                    theme.destructive,
                );
                const sdn = btnRect(sdel.x - 32, sr.y, row_h);
                iconBtn(
                    ui,
                    id_sl_dn + @as(u32, @intCast(si)),
                    sdn,
                    .chevron_down,
                    pos_in + 1 < count,
                    theme.text_primary,
                );
                const sup = btnRect(sdn.x - 32, sr.y, row_h);
                iconBtn(
                    ui,
                    id_sl_up + @as(u32, @intCast(si)),
                    sup,
                    .chevron_up,
                    pos_in > 0,
                    theme.text_primary,
                );
            }
            pos_in += 1;
        }
    }

    // Add component palette for target island.
    const pal_hdr = i18n.fmt(ui, "settings.bar.target_island", .{a.bar_target_island + 1});
    const pr = f.rowH(pal_hdr, "", hdr_h + pal_rows * 34);
    if (widgets.visible(ui, pr.y, pr.h)) {
        var cx = pr.x;
        var cy = pr.y + 38;
        const kinds = std.enums.values(config.AppletKind);
        for (kinds) |k| {
            if (k == .plugin) continue;
            const txt = ui.fmt("+ {s}", .{kindLabel(k)});
            const cw = @min(pr.w, ui.textWidth(txt, theme.footnote, .medium) + 20);
            if (cx > pr.x and cx + cw > pr.x + pr.w) {
                cx = pr.x;
                cy += 32;
            }
            const cr: Rect = .{ .x = cx, .y = cy, .w = cw, .h = 26 };
            widgets.chip(ui, id_add_kind + @as(u32, @intFromEnum(k)), cr, txt, false);
            cx += cw + 6;
        }
        for (a.plugins_list[0..a.plugins_n], 0..) |*pl, pi| {
            if (!pl.hasSlot() or pi >= 28) continue;
            const ptxt = ui.fmt("+ {s}", .{pl.name.slice()});
            const pw = @min(pr.w, ui.textWidth(ptxt, theme.footnote, .medium) + 20);
            if (cx > pr.x and cx + pw > pr.x + pr.w) {
                cx = pr.x;
                cy += 32;
            }
            const cr: Rect = .{ .x = cx, .y = cy, .w = pw, .h = 26 };
            widgets.chip(ui, id_add_plug + @as(u32, @intCast(pi)), cr, ptxt, false);
            cx += pw + 6;
        }
    }
}

fn btnRect(x: f32, y: f32, row_h: f32) Rect {
    return .{ .x = x, .y = y + (row_h - 26) / 2, .w = 26, .h = 26 };
}

fn iconBtn(ui: *Ui, id: u32, r: Rect, icon: ui_mod.Icon, enabled: bool, col: anytype) void {
    ui.boxEdge(0, r, theme.r_s, theme.card_hover, theme.outline);
    if (enabled) _ = ui.button(id, r, theme.r_s);
    ui.icon(ui_mod.centered(r, 13, 13), icon, if (enabled) col else theme.text_tertiary);
}

pub fn handleClick(a: *App, id: u32) bool {
    const m = &a.model;
    if (id < base or id >= id_add_plug + 32) return false;
    var bar_mut = m.cfg.bar;
    if (id == id_mode_std) {
        bar_mut.resetLayout();
        m.setBarLayout(&bar_mut);
        return true;
    }
    // Each other control edits a layout of the user.
    bar_mut.ensureCustom(m.cfg.barBeside());
    if (id == id_mode_free) {
        m.setBarLayout(&bar_mut);
        return true;
    }
    if (id >= id_isl_add_l and id <= id_isl_add_r) {
        const zs = [_]config.BarZone{ .left, .center, .right };
        if (bar_mut.addIsland(zs[id - id_isl_add_l], false, "")) |ni| {
            a.bar_target_island = ni;
            m.setBarLayout(&bar_mut);
        }
        return true;
    }
    if (id >= id_isl_del and id < id_isl_del + max_isl) {
        bar_mut.removeIsland(@intCast(id - id_isl_del));
        if (a.bar_target_island >= bar_mut.island_count and bar_mut.island_count > 0) {
            a.bar_target_island = bar_mut.island_count - 1;
        }
        m.setBarLayout(&bar_mut);
        return true;
    }
    if (id >= id_isl_zone and id < id_isl_zone + max_isl) {
        const ii = id - id_isl_zone;
        if (ii < bar_mut.island_count) {
            const z = &bar_mut.islands_def[ii].zone;
            z.* = switch (z.*) {
                .left => .center,
                .center => .right,
                else => .left,
            };
            m.setBarLayout(&bar_mut);
        }
        return true;
    }
    if (id >= id_isl_accent and id < id_isl_accent + max_isl) {
        const ii = id - id_isl_accent;
        if (ii < bar_mut.island_count) {
            bar_mut.islands_def[ii].accent = !bar_mut.islands_def[ii].accent;
            m.setBarLayout(&bar_mut);
        }
        return true;
    }
    if (id >= id_isl_up and id < id_isl_up + max_isl) {
        const ii: u8 = @intCast(id - id_isl_up);
        if (ii > 0) bar_mut.moveIsland(ii, ii - 1);
        m.setBarLayout(&bar_mut);
        return true;
    }
    if (id >= id_isl_dn and id < id_isl_dn + max_isl) {
        const ii: u8 = @intCast(id - id_isl_dn);
        if (ii + 1 < bar_mut.island_count) bar_mut.moveIsland(ii, ii + 1);
        m.setBarLayout(&bar_mut);
        return true;
    }
    if (id >= id_isl_pick and id < id_isl_pick + max_isl) {
        a.bar_target_island = @intCast(id - id_isl_pick);
        return true;
    }
    if (id >= id_sl_del and id < id_sl_del + max_sl) {
        bar_mut.removeSlot(@intCast(id - id_sl_del));
        m.setBarLayout(&bar_mut);
        return true;
    }
    if (id >= id_sl_up and id < id_sl_up + max_sl) {
        bar_mut.moveSlotInIsland(@intCast(id - id_sl_up), -1);
        m.setBarLayout(&bar_mut);
        return true;
    }
    if (id >= id_sl_dn and id < id_sl_dn + max_sl) {
        bar_mut.moveSlotInIsland(@intCast(id - id_sl_dn), 1);
        m.setBarLayout(&bar_mut);
        return true;
    }
    if (id >= id_add_kind and id < id_add_kind + 32) {
        const kinds = std.enums.values(config.AppletKind);
        const ki = id - id_add_kind;
        if (ki < kinds.len) {
            const isl = @min(a.bar_target_island, bar_mut.island_count -| 1);
            if (bar_mut.addSlot(isl, kinds[ki], "") != null) m.setBarLayout(&bar_mut);
        }
        return true;
    }
    if (id >= id_add_plug and id < id_add_plug + 32) {
        const pi = id - id_add_plug;
        if (pi < a.plugins_n) {
            const isl = @min(a.bar_target_island, bar_mut.island_count -| 1);
            const nm = a.plugins_list[pi].name.slice();
            if (bar_mut.addSlot(isl, .plugin, nm) != null) m.setBarLayout(&bar_mut);
        }
        return true;
    }
    return false;
}
