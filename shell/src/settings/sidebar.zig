// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Scrollable navigation sidebar of the settings window.
const std = @import("std");
const theme = @import("../theme.zig");
const i18n = @import("../core/i18n.zig");
const ui_mod = @import("../ui/ui.zig");
const vlist = @import("../ui/vlist.zig");
const model_mod = @import("model.zig");
const caps_gate = @import("caps_gate.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Page = model_mod.Page;

pub const width: f32 = 200;
pub const top: f32 = 58;
pub const id_nav: u32 = 0x100;
pub const id_scrollbar: u32 = 0x0F4;
pub const id_search_btn: u32 = 0x0F5;

const item_x: f32 = 12;
const item_h: f32 = 30;
const item_step: f32 = 32;
const pad_top: f32 = 4;
const pad_bottom: f32 = 8;

pub const State = struct {
    vscroll: vlist.SmoothScroll = .{},

    pub fn scrollBy(st: *State, dy: f32, win_h: u32) bool {
        const vh = @max(1.0, @as(f32, @floatFromInt(win_h)) - top);
        return st.vscroll.scrollBy(dy, vh);
    }

    pub fn drag(st: *State, start: bool, win_h: u32, y: f32) bool {
        const vh = @max(1, @as(f32, @floatFromInt(win_h)) - top);
        return st.vscroll.drag(start, top, vh, y);
    }

    pub fn ensureVisible(st: *State, page: Page, win_h: u32) void {
        var idx: f32 = 0;
        var total: f32 = 0;
        for (std.enums.values(Page)) |p| {
            if (!caps_gate.shows(p)) continue;
            if (p == page) idx = total;
            total += 1;
        }
        st.vscroll.extent = contentHeight(total);
        const vh = @max(1.0, @as(f32, @floatFromInt(win_h)) - top);
        const item_top = idx * item_step;
        const item_bot = item_top + pad_top + item_h + pad_bottom + 2;
        st.vscroll.ensureVisible(item_top, item_bot, vh);
    }
};

fn contentHeight(total: f32) f32 {
    return if (total > 0) pad_top + total * item_step + pad_bottom else 0;
}

pub fn draw(st: *State, ui: *Ui, active: Page, search_open: bool) void {
    const h = ui.height;
    if (theme.is_liquid) {
        // A floating glass pane, inset from the window edges.
        const side_r: Rect = .{ .x = 8, .y = 8, .w = width - 17, .h = @max(1, h - 16) };
        const light = ui_mod.tag("settings.side.light", 0);
        ui_mod.liquid.drawWindowPane(ui, side_r, theme.r_l, light, null);
    } else {
        ui.box(0, .{ .x = width - 1, .w = 1, .h = h }, 0, theme.separator);
    }
    const title_r: Rect = .{ .x = 20, .y = 20, .w = width - 66, .h = 28 };
    ui.label(
        title_r,
        i18n.t("settings.app.title"),
        theme.title2,
        theme.text_primary,
        .bold,
        .start,
    );
    const sr: Rect = .{ .x = width - 42, .y = 20, .w = 28, .h = 28 };
    const s_rad = theme.controlRadius(sr.h);
    const s_bg = if (search_open)
        theme.alpha(theme.accent, if (theme.is_light) 0.16 else 0.26)
    else if (theme.is_liquid)
        theme.alpha(theme.rim_top, if (theme.is_light) 0.36 else 0.12)
    else
        theme.card_hover;
    const s_ed = if (search_open) theme.alpha(theme.accent, 0.55) else theme.outline;
    ui.boxEdge(id_search_btn | 0x4000_0000, sr, s_rad, s_bg, s_ed);
    _ = ui.button(id_search_btn, sr, s_rad);
    const s_ic = if (search_open) theme.accent else theme.text_secondary;
    ui.icon(ui_mod.centered(sr, 14, 14), .search, s_ic);
    var shown: [std.enums.values(Page).len]Page = undefined;
    var total_n: usize = 0;
    for (std.enums.values(Page)) |page| {
        if (caps_gate.shows(page)) {
            shown[total_n] = page;
            total_n += 1;
        }
    }
    st.vscroll.extent = contentHeight(@floatFromInt(total_n));
    const area: Rect = .{ .x = 0, .y = top, .w = width - 1, .h = @max(1, h - top) };
    if (st.vscroll.step(ui.now_ns, area.h)) ui.retry = true;
    const sy = ui.snap(st.vscroll.pos);
    ui.push(ui_mod.tag("settings.side", 0), .{ .clip = .{ .rect = area } });
    ui.push(0, .{ .transform = .{ 1, 0, 0, 1, 0, -sy } });
    const nav_w: f32 = width - 24;
    const nav_r = theme.controlRadius(item_h);
    const g = vlist.geometry(.{ .total = @intCast(total_n) }, .{ .main = item_step });
    const span = vlist.visibleOverscan(g, sy - pad_top, sy - pad_top + area.h, 1);
    for (shown[span[0]..span[1]], span[0]..) |page, idx| {
        const y = top + pad_top + vlist.start(g, @intCast(idx));
        const r: Rect = .{ .x = item_x, .y = y, .w = nav_w, .h = item_h };
        const id = id_nav + @backingInt(page);
        const on = active == page;
        if (on) {
            // Liquid Glass: a neutral glass highlight (the accent stays on the icon).
            const sel_fill = if (theme.is_liquid)
                theme.rgb(0xFFFFFF, if (theme.is_light) 0.55 else 0.11)
            else
                theme.alpha(theme.accent, if (theme.is_light) 0.14 else 0.22);
            ui.glide(ui_mod.tag("settings.nav", 0), r, nav_r, sel_fill);
            if (theme.is_liquid) {
                ui.ring(r, nav_r, 1, &.{
                    .{ .color = theme.alpha(theme.rim_top, 0.50), .position = 0 },
                    .{ .color = theme.alpha(theme.rim_top, 0.08), .position = 1 },
                });
            }
        }
        _ = ui.button(id, r, nav_r);
        const ic_col = if (on) theme.accent else theme.text_secondary;
        const ic_x = r.x + 12;
        ui.icon(.{ .x = ic_x, .y = r.y + 7, .w = 16, .h = 16 }, pageIcon(page), ic_col);
        const lr: Rect = .{ .x = ic_x + 24, .y = r.y, .w = r.w - 42, .h = r.h };
        const t_col = if (on) theme.text_primary else theme.text_secondary;
        const weight: ui_mod.Weight = if (on) .bold else .medium;
        ui.fitted(lr, model_mod.title(page), theme.body, t_col, weight, .start);
    }
    ui.pop();
    ui.pop();
    const sb_r: Rect = .{
        // Liquid Glass: inside the floating pane, not in the gutter beside it.
        .x = 0, .y = top, .w = if (theme.is_liquid) width - 12 else width - 3,
        .h = @max(24, h - top - (if (theme.is_liquid) @as(f32, 10) else 0)),
    };
    ui.scrollbarWithId(id_scrollbar, sb_r, st.vscroll.extent, st.vscroll.pos);
}

pub fn pageIcon(page: Page) ui_mod.Icon {
    return switch (page) {
        .appearance => .sun,
        .bar => .window,
        .dock => .apps,
        .launcher => .search,
        .desktop => .image,
        .displays => .monitor,
        .center => .grid,
        .compositor => .tiling,
        .workspaces => .layout_float,
        .window_rules => .copy,
        .shortcuts => .list,
        .ime => .globe,
        .sound => .speaker,
        .network => .wifi,
        .notifications => .bell,
        .lock => .lock,
        .resources => .cpu,
        .plugins => .sparkle,
        .advanced => .settings,
        .about => .user,
    };
}

test "sidebar scroll clamps to overflow and keeps selected page visible" {
    var st: State = .{ .vscroll = .{ .extent = 620 } };
    try std.testing.expect(!st.scrollBy(-20, 480));
    try std.testing.expect(st.scrollBy(120, 480));
    try std.testing.expectApproxEqAbs(@as(f32, 120), st.vscroll.target, 1e-4);
    try std.testing.expect(st.scrollBy(500, 480));
    try std.testing.expectApproxEqAbs(@as(f32, 620 - (480 - top)), st.vscroll.target, 1e-4);
    // Tall enough window clamps scroll back to zero.
    try std.testing.expect(st.scrollBy(0, 700));
    try std.testing.expectApproxEqAbs(@as(f32, 0), st.vscroll.target, 1e-4);

    // Selecting the last page in a short window scrolls it into view; selecting appearance returns.
    st.ensureVisible(.about, 480);
    try std.testing.expect(st.vscroll.target > 0);
    st.ensureVisible(.appearance, 480);
    try std.testing.expectApproxEqAbs(@as(f32, 0), st.vscroll.target, 1e-4);
}
