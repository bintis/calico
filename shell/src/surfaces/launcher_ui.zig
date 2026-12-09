// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Modern UI overlays and widgets for the App Launcher (`surfaces/launcher.zig`):
//! filter/tag pill bar, open-folder header, 2x2 folder tile preview, drag-drop
//! drop indicators, inline right-click context menu, and inline IME text prompt.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const live_config = @import("../core/live_config.zig");
const ui_mod = @import("../ui/ui.zig");
const apps_mod = @import("../services/apps.zig");
const store_mod = @import("../services/launcher_store.zig");
const launcher_mod = @import("launcher.zig");
const Page = config.launcher_pages.Page;

const Launcher = launcher_mod.Launcher;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const filter_h: f32 = 30;
pub const max_tags = 14;
pub const preset_tags = [_][]const u8{
    "开发", "网络", "影音", "社交", "游戏", "系统", "办公", "工具", // i18n: data
};

//// The shown name of a tag in the current language.
/// A built-in tag id (a Chinese category name) gets the label of
/// config.categoryLabel. A custom tag shows as it is.
pub fn tagLabel(tag: []const u8) []const u8 {
    return config.categoryLabel(tag);
}

pub const id_panel_bg: u32 = 0x05;
pub const id_clear_query: u32 = 0x14;
pub const id_folder_back: u32 = 0x20;
pub const id_folder_rename: u32 = 0x21;
pub const id_folder_dissolve: u32 = 0x22;
pub const id_filter_all: u32 = 0x30;
pub const id_filter_freq: u32 = 0x31;
pub const id_filter_hidden: u32 = 0x32;
pub const id_manage: u32 = 0x33;
pub const id_filter_tag: u32 = 0x40; // + 0..max_tags
pub const id_menu_bg: u32 = 0x80;
pub const id_menu_item: u32 = 0x100; // + 0..31
pub const id_prompt_ok: u32 = 0x200;
pub const id_prompt_cancel: u32 = 0x201;
pub const id_prompt_clear: u32 = 0x202;
pub const id_prompt_chip: u32 = 0x210; // + 0..max_tags

pub const MenuKind = enum(u8) { none, app, folder, bg, manage };
pub const PromptKind = enum(u8) { none, new_folder, rename_folder, edit_tag };

pub const MenuRow = struct {
    action: u16 = 0,
    label: []const u8 = "",
    icon: ?ui_mod.Icon = null,
    sep: bool = false,
    danger: bool = false,
    enabled: bool = true,
    sub_chevron: bool = false,
    folder_idx: u8 = 0,
};

pub const act_open: u16 = 1;
pub const act_pin: u16 = 2;
pub const act_move_prev: u16 = 3;
pub const act_move_next: u16 = 4;
pub const act_folder_sub: u16 = 5;
pub const act_edit_tag: u16 = 6;
pub const act_pick_icon: u16 = 7;
pub const act_reset_icon: u16 = 8;
pub const act_toggle_hide: u16 = 9;
pub const act_delete_app: u16 = 10;
pub const act_folder_open: u16 = 20;
pub const act_folder_rename: u16 = 21;
pub const act_folder_dissolve: u16 = 22;
pub const act_bg_new_folder: u16 = 30;
pub const act_bg_toggle_hidden: u16 = 31;
pub const act_bg_reset_order: u16 = 32;
pub const act_mg_toggle_view: u16 = 33;
pub const act_mg_clear_freq: u16 = 34;
pub const act_mg_open_settings: u16 = 35;
pub const act_mg_reload_apps: u16 = 36;
pub const act_sub_back: u16 = 40;
pub const act_sub_new_folder: u16 = 41;
pub const act_sub_remove_folder: u16 = 42;
pub const act_sub_pick_folder: u16 = 43;
pub const act_page_sub: u16 = 11;
pub const act_page_remove: u16 = 12;
pub const act_sub_pick_page: u16 = 44;

/// Manage button in the header row. A click opens the manage menu.
pub fn drawManage(l: *Launcher, ui: *Ui, r: Rect) void {
    l.manage_rect = r;
    // An icon button as high as the search field, in the shape style
    // (round for Pill, square for Rect).
    const rad = theme.controlRadius(r.h);
    const on = l.menu_kind == .manage;
    if (on) {
        const mf = theme.alpha(theme.accent, if (theme.is_light) 0.16 else 0.24);
        ui.boxEdge(0, r, rad, mf, theme.alpha(theme.accent, 0.55));
        ui.hit(r, id_manage);
    } else {
        _ = ui.button(id_manage, r, rad);
        ui.boxEdge(0, r, rad, theme.card, theme.outline);
    }
    // An icon button without text. The tooltip under the pointer names it.
    const col = if (on) theme.accent else theme.text_primary;
    ui.icon(ui_mod.centered(r, 20, 20), .sliders, col);
}

/// Tooltip with the name of the manage button r, below the button.
/// The launcher draws it last, so the tooltip is above the body.
pub fn drawManageTip(ui: *Ui, r: Rect) void {
    const txt = i18n.t("surfaces.launcher.manage");
    const w = @ceil(ui.textWidth(txt, theme.footnote, .medium)) + 20;
    const tip: Rect = .{ .x = @round(r.x + r.w - w), .y = r.y + r.h + 6, .w = w, .h = 26 };
    const rad = theme.controlRadius(tip.h);
    ui.shadow(tip, rad, theme.rgb(0, 0.28), 14, 4);
    ui.boxEdge(0, tip, rad, theme.rgb(theme.base_bg_hex, 0.98), theme.outline);
    ui.label(tip, txt, theme.footnote, theme.text_primary, .medium, .center);
}

pub fn drawFilterBar(l: *Launcher, ui: *Ui, r: Rect) void {
    if (l.open_folder) |fi| {
        drawFolderHeader(l, ui, r, fi);
        return;
    }
    const y = r.y + (r.h - 26) / 2;
    const h: f32 = 26;
    const rad = theme.controlRadius(h);
    var rx = r.x + r.w;

    // Right side: the active hidden-filter indicator.

    if (l.filter == .hidden) {
        const hid_n = l.store.hiddenCount(l.shell.apps.list.items);
        const htxt = if (hid_n > 0) i18n.fmt(
            ui,
            "surfaces.launcher.hidden_n",
            .{hid_n},
        ) else i18n.t("surfaces.launcher.hidden");
        const hw = @ceil(ui.textWidth(htxt, theme.caption, .medium)) + 22;
        rx -= hw;
        drawPill(ui, id_filter_hidden, .{ .x = rx, .y = y, .w = hw, .h = h }, rad, htxt, true);
        rx -= 6;
    }
    rx -= 2;

    // Left side: the visible pages (All, Frequent, user pages) in the configured order.
    var x = r.x;
    for (0..l.tab_n) |ti| {
        const p = &l.pages.items[l.tabs[ti]];
        const label = pageLabel(p);
        const ic = pageIcon(p);
        const iw: f32 = if (ic != null) 18 else 0;
        const tw = @ceil(ui.textWidth(label, theme.caption, .medium)) + 20 + iw;
        if (x + tw > rx) break;
        const on = switch (p.kind) {
            .all => l.filter == .all,
            .frequent => l.filter == .frequent,
            .page => l.filter == .tag and l.active_tag.eqlStr(p.name.slice()),
        };
        const tr: Rect = .{ .x = x, .y = y, .w = tw, .h = h };
        const tid = id_filter_tag + @as(u32, @intCast(ti));
        drawPill(ui, tid, tr, rad, if (ic == null) label else "", on);
        if (ic) |icon| {
            const fg = if (on) theme.accent else theme.text_secondary;
            ui.icon(.{ .x = x + 10, .y = y + (h - 14) / 2, .w = 14, .h = 14 }, icon, fg);
            const lr: Rect = .{ .x = x + 28, .y = y, .w = tw - 36, .h = h };
            ui.label(lr, label, theme.caption, fg, if (on) .bold else .medium, .center);
        }
        x += tw + 6;
    }
}

/// The tab label of a page in the UI language.
pub fn pageLabel(p: *const Page) []const u8 {
    return switch (p.kind) {
        .all => i18n.t("surfaces.launcher.all"),
        .frequent => i18n.t("surfaces.launcher.frequent"),
        .page => tagLabel(p.name.slice()),
    };
}

/// The icon of a page, or null when the page has no known icon.
pub fn pageIcon(p: *const Page) ?ui_mod.Icon {
    if (p.icon.len == 0) return null;
    return std.meta.stringToEnum(ui_mod.Icon, p.icon.slice());
}

fn drawFolderHeader(l: *Launcher, ui: *Ui, r: Rect, fi: usize) void {
    if (fi >= l.store.folder_n) return;
    const y = r.y + (r.h - 26) / 2;
    const h: f32 = 26;
    const rad = theme.controlRadius(h);
    const back_r: Rect = .{ .x = r.x, .y = y, .w = 64, .h = h };
    _ = ui.button(id_folder_back, back_r, rad);
    ui.boxEdge(0, back_r, rad, theme.card, theme.outline);
    ui.icon(.{ .x = back_r.x + 8, .y = back_r.y + 6, .w = 14, .h = 14 }, .chevron_left,
        theme.text_primary);
    const bl: Rect = .{ .x = back_r.x + 24, .y = back_r.y, .w = 36, .h = back_r.h };
    ui.label(
        bl,
        i18n.t("surfaces.common.back"),
        theme.caption,
        theme.text_primary,
        .medium,
        .start,
    );

    const dis_r: Rect = .{ .x = r.x + r.w - 78, .y = y, .w = 78, .h = h };
    _ = ui.button(id_folder_dissolve, dis_r, rad);
    ui.boxEdge(0, dis_r, rad, theme.clear, theme.alpha(theme.destructive, 0.40));
    ui.label(
        dis_r,
        i18n.t("surfaces.launcher.dissolve"),
        theme.caption,
        theme.destructive,
        .medium,
        .center,
    );

    const ren_r: Rect = .{ .x = dis_r.x - 66, .y = y, .w = 60, .h = h };
    _ = ui.button(id_folder_rename, ren_r, rad);
    ui.boxEdge(0, ren_r, rad, theme.card, theme.outline);
    ui.label(
        ren_r,
        i18n.t("surfaces.common.rename"),
        theme.caption,
        theme.text_primary,
        .medium,
        .center,
    );

    const title_r: Rect = .{
        .x = back_r.x + back_r.w + 12, .y = y,
        .w = @max(40, ren_r.x - back_r.x - back_r.w - 20), .h = h,
    };
    const fname = l.store.folders[fi].name.slice();
    ui.fitted(title_r, fname, theme.body, theme.text_primary, .bold, .start);
}

fn drawPill(ui: *Ui, id: u32, r: Rect, rad: f32, label: []const u8, active: bool) void {
    if (active) {
        ui.boxEdge(0, r, rad, theme.alpha(theme.accent, if (theme.is_light) 0.16 else 0.24),
            theme.alpha(theme.accent, 0.55));
        ui.hit(r, id);
    } else {
        _ = ui.button(id, r, rad);
        ui.boxEdge(0, r, rad, theme.card, theme.outline);
    }
    const fg = if (active) theme.accent else theme.text_secondary;
    ui.label(r, label, theme.caption, fg, if (active) .bold else .medium, .center);
}

/// 2x2 mini-icon folder tile in grid view (zero-flash preloaded).
pub fn drawFolderCell(l: *Launcher, ui: *Ui, fi: usize, r: Rect) void {
    if (fi >= l.store.folder_n) return;
    const f = &l.store.folders[fi];
    const box_sz: f32 = 64;
    const box: Rect = .{
        .x = r.x + (r.w - box_sz) / 2, .y = r.y + 10, .w = box_sz, .h = box_sz,
    };
    ui.boxEdge(0, box, 15, theme.card, theme.outline);
    const list = l.shell.apps.list.items;
    var drawn: usize = 0;
    const mini: f32 = 22;
    const pad_in: f32 = 7;
    const gap: f32 = 6;
    for (list) |app| {
        if (drawn >= 4) break;
        if (l.store.isDeleted(app.id) or l.store.isHidden(app.id)) continue;
        if (l.store.folderOfApp(app.id) != fi) continue;
        const col: f32 = @floatFromInt(drawn % 2);
        const row: f32 = @floatFromInt(drawn / 2);
        const mr: Rect = .{
            .x = box.x + pad_in + col * (mini + gap),
            .y = box.y + pad_in + row * (mini + gap),
            .w = mini, .h = mini,
        };
        const ic = l.store.effectiveIcon(app.id, app.icon);
        l.shell.icons.draw(ui, ic, mr, app.name);
        drawn += 1;
    }
    if (drawn == 0) {
        ui.icon(ui_mod.centered(box, 26, 26), .folder, theme.text_tertiary);
    }
    const lr: Rect = .{ .x = r.x + 5, .y = box.y + box_sz + 7, .w = r.w - 10, .h = 18 };
    ui.fitted(lr, f.name.slice(), 12, theme.text_primary, .medium, .center);
}

pub fn drawFolderRow(l: *Launcher, ui: *Ui, fi: usize, r: Rect) void {
    if (fi >= l.store.folder_n) return;
    const f = &l.store.folders[fi];
    const ir: Rect = .{ .x = r.x + 10, .y = r.y + (r.h - 32) / 2, .w = 32, .h = 32 };
    ui.boxEdge(0, ir, 8, theme.card, theme.outline);
    ui.icon(ui_mod.centered(ir, 18, 18), .folder, theme.accent);
    var cnt: usize = 0;
    for (l.shell.apps.list.items) |app| {
        if (!l.store.isDeleted(app.id) and !l.store.isHidden(app.id) and
            l.store.folderOfApp(app.id) == fi) cnt += 1;
    }
    const tx = r.x + 54;
    const tw = r.w - 92;
    ui.fitted(.{ .x = tx, .y = r.y + 5, .w = tw, .h = 20 }, f.name.slice(),
        theme.body, theme.text_primary, .medium, .start);
    const sub = i18n.fmt(ui, "surfaces.launcher.apps_n", .{cnt});
    ui.fitted(.{ .x = tx, .y = r.y + 25, .w = tw, .h = 16 }, sub,
        theme.caption, theme.text_tertiary, .regular, .start);
    ui.icon(.{ .x = r.x + r.w - 24, .y = r.y + (r.h - 14) / 2, .w = 14, .h = 14 },
        .chevron_right, theme.text_tertiary);
}

pub fn buildMenuRows(l: *Launcher, out: *[20]MenuRow) usize {
    var n: usize = 0;
    if (l.menu_kind == .app and l.menu_sub_pages) return pageMenuRows(l, out);
    if (l.menu_kind == .app and l.menu_sub_folders) {
        out[n] = .{
            .action = act_sub_back,
            .label = i18n.t("surfaces.common.back"),
            .icon = .chevron_left,
        };
        n += 1;
        out[n] = .{ .sep = true };
        n += 1;
        out[n] = .{
            .action = act_sub_new_folder,
            .label = i18n.t("surfaces.launcher.new_folder_menu"),
            .icon = .plus,
        };
        n += 1;
        if (l.store.folderOfApp(l.menu_app_id.slice()) != null) {
            out[n] = .{
                .action = act_sub_remove_folder,
                .label = i18n.t("surfaces.launcher.move_out"),
                .icon = .close,
            };
            n += 1;
        }
        if (l.store.folder_n > 0) {
            out[n] = .{ .sep = true };
            n += 1;
            for (0..l.store.folder_n) |fi| {
                if (n >= out.len) break;
                out[n] = .{
                    .action = act_sub_pick_folder,
                    .label = l.store.folders[fi].name.slice(),
                    .icon = .folder,
                    .folder_idx = @intCast(fi),
                };
                n += 1;
            }
        }
        return n;
    }
    switch (l.menu_kind) {
        .none => return 0,
        .app => {
            const aid = l.menu_app_id.slice();
            const pinned = l.shell.config.current.pins().contains(aid);
            const hid = l.store.isHidden(aid);
            const can_ord = l.query_len == 0 and l.filter == .all and l.open_folder == null;
            out[n] = .{
                .action = act_open,
                .label = i18n.t("surfaces.common.open"),
                .icon = .play,
            };
            n += 1;
            out[n] = .{
                .action = act_pin,
                .label = if (pinned)
                    i18n.t("surfaces.launcher.unpin")
                else
                    i18n.t("surfaces.window.pin"),
                .icon = .pin,
            };
            n += 1;
            if (can_ord) {
                out[n] = .{ .sep = true };
                n += 1;
                out[n] = .{
                    .action = act_move_prev,
                    .label = i18n.t("surfaces.launcher.move_prev"),
                    .icon = .chevron_left,
                };
                n += 1;
                out[n] = .{
                    .action = act_move_next,
                    .label = i18n.t("surfaces.launcher.move_next"),
                    .icon = .chevron_right,
                };
                n += 1;
            }
            out[n] = .{ .sep = true };
            n += 1;
            out[n] = .{
                .action = act_folder_sub, .label = i18n.t("surfaces.launcher.move_into"),
                .icon = .folder, .sub_chevron = true,
            };
            n += 1;
            out[n] = .{
                .action = act_page_sub, .label = i18n.t("surfaces.launcher.add_to_page"),
                .icon = .grid, .sub_chevron = true,
            };
            n += 1;
            if (l.filter == .tag and l.pages.find(l.active_tag.slice()) != null) {
                out[n] = .{
                    .action = act_page_remove,
                    .label = i18n.t("surfaces.launcher.remove_from_page"),
                    .icon = .minus,
                };
                n += 1;
            }
            out[n] = .{
                .action = act_edit_tag,
                .label = i18n.t("surfaces.launcher.set_tag_menu"),
                .icon = .sparkle,
            };
            n += 1;
            out[n] = .{
                .action = act_pick_icon,
                .label = i18n.t("surfaces.launcher.change_icon"),
                .icon = .image,
            };
            n += 1;
            if (l.store.hasCustomIcon(aid)) {
                out[n] = .{
                    .action = act_reset_icon,
                    .label = i18n.t("surfaces.launcher.reset_icon"),
                    .icon = .restart,
                };
                n += 1;
            }
            out[n] = .{ .sep = true };
            n += 1;
            out[n] = .{
                .action = act_toggle_hide,
                .label = if (hid)
                    i18n.t("surfaces.launcher.unhide")
                else
                    i18n.t("surfaces.launcher.hide"),
                .icon = if (hid) .eye else .eye_off,
            };
            n += 1;
            if (!std.mem.eql(u8, aid, apps_mod.settings_id)) {
                out[n] = .{
                    .action = act_delete_app,
                    .label = if (l.menu_confirm_del)
                        i18n.t("surfaces.launcher.delete_confirm")
                    else
                        i18n.t("surfaces.launcher.delete"),
                    .icon = .trash,
                    .danger = true,
                };
                n += 1;
            }
        },
        .folder => {
            const can_ord = l.query_len == 0 and l.filter == .all and l.open_folder == null;
            out[n] = .{
                .action = act_folder_open,
                .label = i18n.t("surfaces.launcher.open_folder"),
                .icon = .folder,
            };
            n += 1;
            out[n] = .{
                .action = act_folder_rename,
                .label = i18n.t("surfaces.launcher.rename_menu"),
                .icon = .sliders,
            };
            n += 1;
            if (can_ord) {
                out[n] = .{ .sep = true };
                n += 1;
                out[n] = .{
                    .action = act_move_prev,
                    .label = i18n.t("surfaces.launcher.move_prev"),
                    .icon = .chevron_left,
                };
                n += 1;
                out[n] = .{
                    .action = act_move_next,
                    .label = i18n.t("surfaces.launcher.move_next"),
                    .icon = .chevron_right,
                };
                n += 1;
            }
            out[n] = .{ .sep = true };
            n += 1;
            out[n] = .{
                .action = act_folder_dissolve, .label = i18n.t("surfaces.launcher.dissolve"),
                .icon = .trash, .danger = true,
            };
            n += 1;
        },
        .bg => {
            out[n] = .{
                .action = act_bg_new_folder,
                .label = i18n.t("surfaces.launcher.new_folder_menu"),
                .icon = .plus,
            };
            n += 1;
            out[n] = .{
                .action = act_bg_toggle_hidden,
                .label = if (l.filter == .hidden)
                    i18n.t("surfaces.launcher.back_all")
                else
                    i18n.t("surfaces.launcher.show_hidden"),
                .icon = .eye,
            };
            n += 1;
            if (l.store.hasCustomOrder()) {
                out[n] = .{ .sep = true };
                n += 1;
                out[n] = .{
                    .action = act_bg_reset_order,
                    .label = i18n.t("surfaces.launcher.reset_order"),
                    .icon = .restart,
                };
                n += 1;
            }
            out[n] = .{ .sep = true };
            n += 1;
            out[n] = .{
                .action = act_mg_open_settings,
                .label = i18n.t("surfaces.launcher.categories"),
                .icon = .sliders,
            };
            n += 1;
        },
        .manage => {
            const hid_n = l.store.hiddenCount(l.shell.apps.list.items);
            if (hid_n > 0) {
                var hb: [96]u8 = undefined;
                l.menu_hid_lbl.set(i18n.print(&hb, "surfaces.launcher.show_hidden_n", .{hid_n}));
            } else {
                l.menu_hid_lbl.set(i18n.t("surfaces.launcher.show_hidden"));
            }
            out[n] = .{
                .action = act_bg_new_folder,
                .label = i18n.t("surfaces.launcher.new_folder_menu"),
                .icon = .plus,
            };
            n += 1;
            out[n] = .{
                .action = act_mg_toggle_view,
                .label = if (l.view == .grid)
                    i18n.t("surfaces.launcher.list_view")
                else
                    i18n.t("surfaces.launcher.grid_view"),
                .icon = if (l.view == .grid) .list else .grid,
            };
            n += 1;
            out[n] = .{ .sep = true };
            n += 1;
            out[n] = .{
                .action = act_bg_toggle_hidden,
                .label = if (l.filter == .hidden)
                    i18n.t("surfaces.launcher.back_all")
                else
                    l.menu_hid_lbl.slice(),
                .icon = .eye,
                .enabled = hid_n > 0 or l.filter == .hidden,
            };
            n += 1;
            out[n] = .{
                .action = act_bg_reset_order, .label = i18n.t("surfaces.launcher.reset_order"),
                .icon = .restart, .enabled = l.store.hasCustomOrder(),
            };
            n += 1;
            out[n] = .{
                .action = act_mg_clear_freq, .label = i18n.t("surfaces.launcher.clear_frequent"),
                .icon = .trash, .enabled = l.usage.counts.count() > 0,
            };
            n += 1;
            out[n] = .{ .sep = true };
            n += 1;
            out[n] = .{
                .action = act_mg_open_settings,
                .label = i18n.t("surfaces.launcher.categories"),
                .icon = .sliders,
            };
            n += 1;
            out[n] = .{
                .action = act_mg_reload_apps,
                .label = i18n.t("surfaces.launcher.refresh_apps"),
                .icon = .repeat,
            };
            n += 1;
        },
    }
    return n;
}

/// The first category or tag of a user page: a tag suggestion in the tag prompt.
fn pageTag(p: *const Page) []const u8 {
    if (p.kind != .page) return "";
    var it = std.mem.tokenizeScalar(u8, p.cats.slice(), ',');
    return std.mem.trim(u8, it.next() orelse "", " \t");
}

pub fn promptTagCount(l: *const Launcher) usize {
    var n: usize = 0;
    for (l.pages.slice()) |*p| if (pageTag(p).len > 0) {
        n += 1;
    };
    return if (n > 0) @min(n, 12) else preset_tags.len;
}

pub fn promptTagAt(l: *const Launcher, i: usize) []const u8 {
    var k: usize = 0;
    for (l.pages.slice()) |*p| {
        const t = pageTag(p);
        if (t.len == 0) continue;
        if (k == i) return t;
        k += 1;
    }
    return if (k == 0 and i < preset_tags.len) preset_tags[i] else "";
}

/// The pages submenu of an app: one row for each user page. A check marks
/// the pages that show the app.
fn pageMenuRows(l: *Launcher, out: *[20]MenuRow) usize {
    const back = i18n.t("surfaces.common.back");
    out[0] = .{ .action = act_sub_back, .label = back, .icon = .chevron_left };
    out[1] = .{ .sep = true };
    var n: usize = 2;
    const aid = l.menu_app_id.slice();
    const tag = menuAppTag(l);
    for (l.pages.slice(), 0..) |*p, pi| {
        if (p.kind != .page) continue;
        if (n >= out.len) break;
        out[n] = .{
            .action = act_sub_pick_page,
            .label = pageLabel(p),
            .icon = if (p.shows(aid, tag)) .check else null,
            .folder_idx = @intCast(pi),
        };
        n += 1;
    }
    if (n == 2) {
        out[n] = .{ .label = i18n.t("surfaces.launcher.no_pages"), .enabled = false };
        n += 1;
    }
    return n;
}

fn menuAppTag(l: *const Launcher) []const u8 {
    for (l.shell.apps.list.items, 0..) |app, i| {
        if (std.mem.eql(u8, app.id, l.menu_app_id.slice())) return l.appTag(i);
    }
    return "";
}

/// Add the menu app to page pi or remove it (want null: toggle). The launcher
/// writes the pages key of shell.toml, the same key as the settings app.
fn setPageApp(l: *Launcher, pi: usize, want: ?bool) void {
    if (pi >= l.pages.n) return;
    const aid = l.menu_app_id.slice();
    const tag = menuAppTag(l);
    var list = l.pages;
    const p = &list.items[pi];
    if (!p.setApp(aid, tag, want orelse !p.shows(aid, tag))) return;
    var buf: [config.launcher_pages.literal_cap]u8 = undefined;
    const lit = list.literal(&buf) orelse return;
    if (!l.shell.config.save("launcher", "pages", lit)) return;
    l.shell.config.current.launcher.pages = list;
    l.closeOverlays();
    l.search();
}

pub fn handleMenuClick(l: *Launcher, item_idx: usize) void {
    var rows: [20]MenuRow = undefined;
    const n = buildMenuRows(l, &rows);
    if (item_idx >= n) return;
    const row = rows[item_idx];
    if (!row.enabled or row.sep) return;
    const sh = l.shell;
    switch (row.action) {
        act_open => {
            const aid = l.menu_app_id.slice();
            l.closeOverlays();
            for (sh.apps.list.items) |item| if (std.mem.eql(u8, item.id, aid)) {
                l.usage.bump(item.id);
                sh.apps.launch(item);
                l.close();
                break;
            };
        },
        act_pin => {
            sh.toggleDockPin(l.menu_app_id.slice());
            l.closeOverlays();
        },
        act_move_prev, act_move_next => {
            const delta: i32 = if (row.action == act_move_prev) -1 else 1;
            var keys: [store_mod.max_order]store_mod.OrderKey = @splat(.{});
            const kn = l.collectOrderKeys(&keys);
            var kb: [104]u8 = undefined;
            const key_s = if (l.menu_kind == .folder and l.menu_folder_idx < l.store.folder_n)
                store_mod.folderKey(&kb, l.store.folders[l.menu_folder_idx].id.slice())
            else
                store_mod.appKey(&kb, l.menu_app_id.slice());
            l.store.moveOrder(keys[0..kn], key_s, delta);
            l.closeOverlays();
            l.search();
        },
        act_folder_sub => {
            l.menu_sub_folders = true;
            l.menu_confirm_del = false;
        },
        act_sub_back => {
            l.menu_sub_folders = false;
            l.menu_sub_pages = false;
        },
        act_page_sub => {
            l.menu_sub_pages = true;
            l.menu_confirm_del = false;
        },
        act_sub_pick_page => setPageApp(l, row.folder_idx, null),
        act_page_remove => if (l.pages.find(l.active_tag.slice())) |pi| setPageApp(l, pi, false),
        act_sub_new_folder => {
            l.prompt_app_id = l.menu_app_id;
            l.openPrompt(.new_folder, "");
        },
        act_sub_remove_folder => {
            l.store.moveAppToFolder(l.menu_app_id.slice(), "");
            l.closeOverlays();
            l.search();
        },
        act_sub_pick_folder => {
            if (row.folder_idx < l.store.folder_n) {
                const fid = l.store.folders[row.folder_idx].id.slice();
                l.store.moveAppToFolder(l.menu_app_id.slice(), fid);
            }
            l.closeOverlays();
            l.search();
        },
        act_edit_tag => {
            l.prompt_app_id = l.menu_app_id;
            const cur = if (l.store.ruleOf(l.menu_app_id.slice())) |r| r.tag.slice() else "";
            l.openPrompt(.edit_tag, cur);
        },
        act_pick_icon => {
            l.pending_icon_app = l.menu_app_id;
            l.close();
            _ = sh.picker.open(.app_icon, i18n.t("surfaces.launcher.choose_icon"), false);
        },
        act_reset_icon => {
            l.store.setCustomIcon(l.menu_app_id.slice(), "");
            sh.icons.dropCache();
            if (l.surface) |s| if (s.canvas) |cv| cv.pictureTrim(0);
            l.closeOverlays();
        },
        act_toggle_hide => {
            const aid = l.menu_app_id.slice();
            l.store.setHidden(aid, !l.store.isHidden(aid));
            l.closeOverlays();
            l.search();
        },
        act_delete_app => {
            if (!l.menu_confirm_del) {
                l.menu_confirm_del = true;
                return;
            }
            _ = l.store.deleteShortcut(l.menu_app_id.slice());
            sh.apps.reload();
            l.meta.clearRetainingCapacity();
            l.closeOverlays();
            l.search();
        },
        act_folder_open => {
            l.open_folder = l.menu_folder_idx;
            l.closeOverlays();
            l.search();
        },
        act_folder_rename => {
            l.prompt_folder_idx = l.menu_folder_idx;
            const cur = if (l.menu_folder_idx < l.store.folder_n)
                l.store.folders[l.menu_folder_idx].name.slice()
            else
                "";
            l.openPrompt(.rename_folder, cur);
        },
        act_folder_dissolve => {
            if (l.open_folder == l.menu_folder_idx) l.open_folder = null;
            l.store.dissolveFolder(l.menu_folder_idx);
            l.closeOverlays();
            l.search();
        },
        act_bg_new_folder => {
            l.prompt_app_id.len = 0;
            l.openPrompt(.new_folder, "");
        },
        act_bg_toggle_hidden => {
            l.filter = if (l.filter == .hidden) .all else .hidden;
            l.open_folder = null;
            l.closeOverlays();
            l.search();
        },
        act_bg_reset_order => {
            l.store.resetOrder();
            l.closeOverlays();
            l.search();
        },
        act_mg_toggle_view => {
            l.closeOverlays();
            l.setView(if (l.view == .grid) .list else .grid, true);
        },
        act_mg_clear_freq => {
            l.usage.clear();
            if (l.filter == .frequent) l.filter = .all;
            l.closeOverlays();
            l.search();
        },
        act_mg_open_settings => {
            l.close();
            _ = live_config.openSettingsPage("launcher");
        },
        act_mg_reload_apps => {
            sh.apps.reload();
            sh.icons.scan();
            l.store.reload();
            l.meta.clearRetainingCapacity();
            l.closeOverlays();
            l.search();
        },
        else => {},
    }
}

pub const tag_menu = ui_mod.tag("launcher.menu", 0);
pub const tag_prompt = ui_mod.tag("launcher.prompt", 0);

pub fn drawContextMenu(l: *Launcher, ui: *Ui, panel: Rect) void {
    if (l.menu_kind == .none) return;
    var rows: [20]MenuRow = undefined;
    const n = buildMenuRows(l, &rows);
    if (n == 0) return;

    ui.hit(panel, id_menu_bg);
    const mw: f32 = 196;
    const pad_m: f32 = 6;
    const rh: f32 = 30;
    const sh: f32 = 9;
    var mh: f32 = 2 * pad_m;
    for (rows[0..n]) |row| mh += if (row.sep) sh else rh;
    const max_x = @max(panel.x + 8, panel.x + panel.w - mw - 8);
    const max_y = @max(panel.y + 8, panel.y + panel.h - mh - 8);
    const mx = std.math.clamp(l.menu_at[0], panel.x + 8, max_x);
    const my = std.math.clamp(l.menu_at[1], panel.y + 8, max_y);
    const mr: Rect = .{ .x = @round(mx), .y = @round(my), .w = mw, .h = mh };

    ui.push(tag_menu, .{});
    defer ui.pop();
    ui.shadow(mr, theme.r_m, theme.rgb(0, 0.28), 24, 8);
    ui.glass(mr, .l2, theme.r_m);
    ui.boxEdge(0, mr, theme.r_m, theme.clear, theme.outline);
    var y = mr.y + pad_m;
    for (rows[0..n], 0..) |row, i| {
        if (row.sep) {
            ui.separator(.{ .x = mr.x + 10, .y = y + 4, .w = mw - 20, .h = 1 });
            y += sh;
            continue;
        }
        const rr: Rect = .{ .x = mr.x + pad_m, .y = y, .w = mw - 2 * pad_m, .h = rh };
        const id = id_menu_item + @as(u32, @intCast(i));
        if (row.enabled) {
            const hv = if (ui.hover == id)
                (if (row.danger) theme.alpha(theme.destructive, 0.14) else theme.hover)
            else
                theme.clear;
            ui.box(id | 0x4000_0000, rr, theme.r_s, hv);
            ui.hit(rr, id);
        }
        const col = if (!row.enabled)
            theme.text_tertiary
        else if (row.danger)
            theme.destructive
        else
            theme.text_primary;
        if (row.icon) |ic| {
            const icol = if (row.danger) theme.destructive else theme.text_secondary;
            ui.icon(.{ .x = rr.x + 8, .y = rr.y + 8, .w = 14, .h = 14 }, ic, icol);
        }
        const tx = rr.x + 28;
        const tw = rr.w - (if (row.sub_chevron) @as(f32, 48) else 34);
        ui.fitted(.{ .x = tx, .y = rr.y, .w = tw, .h = rr.h }, row.label, theme.footnote, col,
            .medium, .start);
        if (row.sub_chevron) {
            ui.icon(.{ .x = rr.x + rr.w - 20, .y = rr.y + 8, .w = 14, .h = 14 },
                .chevron_right, theme.text_tertiary);
        }
        y += rh;
    }
}

pub fn drawPrompt(l: *Launcher, ui: *Ui, panel: Rect) void {
    if (l.prompt == .none) return;
    ui.push(tag_prompt, .{});
    defer ui.pop();
    ui.box(0, panel, theme.r_xl, theme.rgb(0, if (theme.is_light) 0.16 else 0.42));
    ui.hit(panel, id_menu_bg);
    const is_tag = l.prompt == .edit_tag;
    const dw: f32 = 340;
    const dh: f32 = if (is_tag) 210 else 148;
    const dr = ui_mod.centered(panel, dw, dh);
    ui.shadow(dr, theme.r_l, theme.rgb(0, 0.30), 28, 10);
    ui.glass(dr, .l3, theme.r_l);
    ui.boxEdge(0, dr, theme.r_l, theme.clear, theme.outline);

    const title: []const u8 = switch (l.prompt) {
        .new_folder => i18n.t("surfaces.common.new_folder"),
        .rename_folder => i18n.t("surfaces.launcher.rename_folder"),
        .edit_tag => i18n.t("surfaces.launcher.set_tag"),
        .none => "",
    };
    const px = dr.x + 18;
    const pw = dr.w - 36;
    ui.label(.{ .x = px, .y = dr.y + 16, .w = pw, .h = 22 }, title,
        theme.body, theme.text_primary, .bold, .start);

    const field: Rect = .{ .x = px, .y = dr.y + 48, .w = pw, .h = 36 };
    ui.boxEdge(0, field, theme.r_s, theme.card, theme.alpha(theme.accent, 0.55));
    const txt = l.promptText();
    const pre = l.preeditText();
    const shown = if (pre.len > 0) ui.fmt("{s}{s}", .{ txt, pre }) else txt;
    const tx = field.x + 12;
    const tw = field.w - 24;
    if (shown.len == 0) {
        const ph: []const u8 = if (is_tag)
            i18n.t("surfaces.launcher.tag_hint")
        else
            i18n.t("surfaces.launcher.folder_name");
        ui.label(.{ .x = tx, .y = field.y, .w = tw, .h = field.h }, ph,
            theme.body, theme.text_tertiary, .regular, .start);
    } else {
        ui.fitted(.{ .x = tx, .y = field.y, .w = tw, .h = field.h }, shown,
            theme.body, theme.text_primary, .regular, .start);
    }
    const cx = tx + @min(tw - 2, ui.textWidth(shown, theme.body, .regular)) + 1;
    ui.box(0, .{ .x = cx, .y = field.y + 9, .w = 1.5, .h = 18 }, 0, theme.accent);
    l.shell.textinput.setCursor(l, .{
        .x = @intFromFloat(cx), .y = @intFromFloat(field.y + 9), .w = 2, .h = 18,
    });

    if (is_tag) {
        var cy = dr.y + 94;
        var chip_x = px;
        const n_pt = promptTagCount(l);
        for (0..n_pt) |i| {
            const pt = promptTagAt(l, i);
            const cw = @ceil(ui.textWidth(tagLabel(pt), theme.caption, .medium)) + 18;
            if (chip_x + cw > px + pw) {
                chip_x = px;
                cy += 28;
            }
            if (cy + 24 > dr.y + dr.h - 52) break;
            const cr: Rect = .{ .x = chip_x, .y = cy, .w = cw, .h = 24 };
            const on = std.mem.eql(u8, txt, pt);
            drawPill(ui, id_prompt_chip + @as(u32, @intCast(i)), cr, 12, tagLabel(pt), on);
            chip_x += cw + 6;
        }
    }

    const by = dr.y + dr.h - 46;
    const ok_r: Rect = .{ .x = px + pw - 74, .y = by, .w = 74, .h = 30 };
    ui.box(0, ok_r, theme.r_s, theme.accent);
    ui.hit(ok_r, id_prompt_ok);
    ui.label(ok_r, i18n.t("surfaces.common.ok"), theme.footnote, theme.on_accent, .bold, .center);

    const can_r: Rect = .{ .x = ok_r.x - 82, .y = by, .w = 74, .h = 30 };
    _ = ui.button(id_prompt_cancel, can_r, theme.r_s);
    ui.boxEdge(0, can_r, theme.r_s, theme.card, theme.outline);
    ui.label(
        can_r,
        i18n.t("surfaces.common.cancel"),
        theme.footnote,
        theme.text_primary,
        .medium,
        .center,
    );

    if (is_tag) {
        const clr_r: Rect = .{ .x = px, .y = by, .w = 76, .h = 30 };
        _ = ui.button(id_prompt_clear, clr_r, theme.r_s);
        ui.label(
            clr_r,
            i18n.t("surfaces.launcher.clear_tag"),
            theme.caption,
            theme.text_secondary,
            .medium,
            .start,
        );
    }
}
