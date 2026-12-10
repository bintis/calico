// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The settings page (the update speed and the keyboard shortcuts) and the
//! "Create new task" dialog with its session history.
const std = @import("std");
const shell = @import("shell");
const theme = shell.theme;
const i18n = shell.i18n;
const ui_mod = shell.ui;
const app_mod = @import("app.zig");
const fmt = @import("fmt.zig");
const view = @import("view.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const App = app_mod.App;

pub const id_speed: u32 = 0x0C00;
pub const id_run_input: u32 = 0x0192;
pub const id_run_ok: u32 = 0x0193;
pub const id_run_cancel: u32 = 0x0194;
/// The window behind the dialog. A click closes the dialog.
pub const id_run_dismiss: u32 = 0x0195;
pub const id_run_hist: u32 = 0x01A0;
pub const run_hist_shown = 4;

pub fn drawSettings(a: *App, ui: *Ui, area: Rect) void {
    const x = area.x + 24;
    const w = @min(area.w - 48, 720);
    const tr: Rect = .{ .x = x, .y = area.y, .w = w, .h = view.command_h };
    ui.label(tr, i18n.t("taskmgr.settings.title"), theme.title2, theme.text_primary, .bold, .start);
    var y = area.y + view.command_h + 2;

    // The update speed: one row with four segments.
    const speed: Rect = .{ .x = x, .y = y, .w = w, .h = 64 };
    ui.settingsCard(speed, @min(theme.r_m, 14), 0);
    const labels = [4][]const u8{
        i18n.t("taskmgr.settings.speed.high"),
        i18n.t("taskmgr.settings.speed.normal"),
        i18n.t("taskmgr.settings.speed.low"),
        i18n.t("taskmgr.settings.speed.paused"),
    };
    const seg_w: f32 = @min(96, (w - 190) / 4);
    const bar: Rect = .{ .x = x + w - 16 - 4 * seg_w, .y = y + 16, .w = 4 * seg_w, .h = 32 };
    const lr: Rect = .{ .x = x + 18, .y = y, .w = bar.x - x - 30, .h = speed.h };
    ui.fitted(
        lr,
        i18n.t("taskmgr.settings.speed"),
        theme.body,
        theme.text_primary,
        .medium,
        .start,
    );
    const rad = theme.controlRadius(bar.h);
    ui.boxEdge(0, bar, rad, theme.card, theme.outline);
    for (labels, 0..) |label, i| {
        const sr: Rect = .{
            .x = bar.x + seg_w * @as(f32, @floatFromInt(i)),
            .y = bar.y,
            .w = seg_w,
            .h = bar.h,
        };
        const on = @backingInt(a.update_speed) == i;
        const inner = ui_mod.inset(sr, 2);
        if (on) ui.glide(
            ui_mod.tag("taskmgr.speed", 0),
            inner,
            theme.controlRadius(inner.h),
            theme.accent,
        );
        _ = ui.button(id_speed + @as(u32, @intCast(i)), inner, theme.controlRadius(inner.h));
        const ink = if (on) theme.on_accent else theme.text_secondary;
        ui.fitted(
            ui_mod.insetXY(sr, 6, 0),
            label,
            theme.footnote,
            ink,
            if (on) .medium else .regular,
            .center,
        );
    }
    y += speed.h + 14;

    const keys = [_]struct { key: []const u8, text: []const u8 }{
        .{ .key = "Ctrl + F", .text = i18n.t("taskmgr.settings.key.search") },
        .{ .key = "↑  ↓", .text = i18n.t("taskmgr.settings.key.move") },
        .{ .key = "←  →", .text = i18n.t("taskmgr.settings.key.fold") },
        .{ .key = "Enter", .text = i18n.t("taskmgr.settings.key.inspect") },
        .{ .key = "Delete", .text = i18n.t("taskmgr.settings.key.end") },
        .{ .key = "Ctrl", .text = i18n.t("taskmgr.settings.key.hold") },
        .{ .key = "Space", .text = i18n.t("taskmgr.settings.key.pause") },
        .{ .key = "F5", .text = i18n.t("taskmgr.settings.key.refresh") },
        .{ .key = "Alt + N", .text = i18n.t("taskmgr.settings.key.run") },
    };
    const card: Rect = .{ .x = x, .y = y, .w = w, .h = 50 + 32 * @as(f32, keys.len) };
    ui.settingsCard(card, @min(theme.r_m, 14), 1);
    const hr: Rect = .{ .x = x + 18, .y = y + 8, .w = w - 36, .h = 32 };
    ui.fitted(hr, i18n.t("taskmgr.settings.keys"), theme.body, theme.text_primary, .medium, .start);
    var ky = y + 42;
    for (keys) |k| {
        const kw = @max(44, ui.textWidth(k.key, theme.caption, .medium) + 18);
        const cap: Rect = .{ .x = x + 18, .y = ky + 4, .w = kw, .h = 24 };
        ui.boxEdge(0, cap, @min(6, theme.controlRadius(24)), theme.card_hover, theme.outline);
        ui.label(cap, k.key, theme.caption, theme.text_primary, .medium, .center);
        const dr: Rect = .{ .x = x + 116, .y = ky, .w = w - 134, .h = 32 };
        ui.fitted(dr, k.text, theme.body, theme.text_secondary, .regular, .start);
        ky += 32;
    }
    const nr: Rect = .{ .x = x + 4, .y = y + card.h + 8, .w = w - 8, .h = 20 };
    if (nr.y + nr.h > area.y + area.h) return;
    ui.fitted(
        nr,
        i18n.t("taskmgr.settings.theme_note"),
        theme.footnote,
        theme.text_tertiary,
        .regular,
        .start,
    );
}

pub fn runDialogRect(a: *const App, ui: *const Ui) Rect {
    const rows: f32 = @floatFromInt(@min(a.run_hist_n, run_hist_shown));
    const h: f32 = 168 + (if (rows > 0) rows * 30 + 10 else 0);
    const w: f32 = @min(440, ui.width - 40);
    return .{
        .x = @round((ui.width - w) / 2),
        .y = @round(@max(20, (ui.height - h) * 0.42)),
        .w = w,
        .h = h,
    };
}

fn dialogButton(ui: *Ui, id: u32, r: Rect, label: []const u8, main: bool) void {
    const rad = theme.controlRadius(r.h);
    ui.boxEdge(
        0,
        r,
        rad,
        if (main) theme.accent else theme.card,
        if (main) theme.accent else theme.outline,
    );
    _ = ui.button(id, r, rad);
    const ink = if (main) theme.on_accent else theme.text_primary;
    ui.label(r, label, theme.body, ink, .medium, .center);
}

pub fn drawRunDialog(a: *App, ui: *Ui, now_ns: u64) void {
    if (!a.run_open) return;
    ui.box(0, ui.bounds(), 0, theme.scrim);
    ui.hit(ui.bounds(), id_run_dismiss);
    const r = runDialogRect(a, ui);
    const rad = @min(theme.r_l, 16);
    ui.shadow(r, rad, theme.rgb(0x000000, 0.35), 36, 12);
    const hex = theme.mixHex(theme.base_bg_hex, 0xFFFFFF, if (theme.is_light) 0.5 else 0.06);
    ui.boxEdge(0, r, rad, theme.rgb(hex, 1), theme.alpha(theme.text_primary, 0.14));
    ui.hit(r, id_run_input);
    const in = ui_mod.insetXY(r, 20, 16);
    ui.label(
        ui_mod.row(in, 0, 26),
        i18n.t("taskmgr.run.title"),
        theme.title3,
        theme.text_primary,
        .bold,
        .start,
    );
    const failed = now_ns < a.run_failed_until_ns;
    const hint = if (failed) i18n.t("taskmgr.run.failed") else i18n.t("taskmgr.run.hint");
    const hint_ink = if (failed) fmt.danger() else theme.text_secondary;
    ui.fitted(ui_mod.row(in, 28, 20), hint, theme.footnote, hint_ink, .regular, .start);
    const br = ui_mod.row(in, 56, 34);
    view.inputBox(ui, id_run_input, br, a.editing_run);
    const value = a.run_buf[0..a.run_len];
    const pre = if (a.editing_run) a.preedit[0..a.preedit_len] else "";
    const tr = ui_mod.insetXY(br, 12, 0);
    view.input(
        ui,
        id_run_input,
        tr,
        value,
        pre,
        i18n.t("taskmgr.misc.run_task_hint"),
        a.editing_run,
    );
    var y = br.y + br.h + 8;
    for (0..@min(a.run_hist_n, run_hist_shown)) |i| {
        const hr: Rect = .{ .x = in.x, .y = y, .w = in.w, .h = 30 };
        _ = ui.button(id_run_hist + @as(u32, @intCast(i)), hr, @min(theme.r_xs, 7));
        ui.icon(.{ .x = hr.x + 11, .y = y + 8, .w = 14, .h = 14 }, .repeat, theme.text_tertiary);
        const lr: Rect = .{ .x = hr.x + 34, .y = y, .w = hr.w - 44, .h = 30 };
        ui.fitted(lr, a.runHistAt(i), theme.body, theme.text_secondary, .regular, .start);
        y += 30;
    }
    const bw: f32 = 92;
    const by = r.y + r.h - 16 - 32;
    const right = in.x + in.w;
    dialogButton(
        ui,
        id_run_ok,
        .{ .x = right - bw, .y = by, .w = bw, .h = 32 },
        i18n.t("taskmgr.run.ok"),
        true,
    );
    const cr: Rect = .{ .x = right - 2 * bw - 8, .y = by, .w = bw, .h = 32 };
    dialogButton(ui, id_run_cancel, cr, i18n.t("taskmgr.run.cancel"), false);
}
