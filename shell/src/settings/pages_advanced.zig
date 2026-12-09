// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Settings -> Advanced page: runtime debug logging, onboarding guide, and diagnostics.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const config = @import("../core/config.zig");
const log_mod = @import("../core/log.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const model_mod = @import("model.zig");
const widgets = @import("widgets.zig");
const app_mod = @import("app.zig");

const App = app_mod.App;
const Rect = ui_mod.Rect;
const Form = widgets.Form;

pub fn draw(a: *App, f: *Form) void {
    const ui = f.ui;
    const cid = app_mod.controlId;
    const chb = app_mod.choiceBase;
    const adv = a.model.cfg.advanced;

    f.section(i18n.t("settings.advanced.log_section"));
    _ = f.card(4 * widgets.row_h);
    f.toggleRow(
        cid(.adv_log_enabled),
        i18n.t("settings.advanced.log_enabled"),
        i18n.t("settings.advanced.log_enabled_sub"),
        adv.log_enabled,
    );
    const lvl_labels = model_mod.texts(&.{
        "settings.advanced.lvl_err",
        "settings.advanced.lvl_warn",
        "settings.advanced.lvl_info",
        "settings.advanced.lvl_debug",
    });
    f.segRow(
        chb(.adv_log_level),
        i18n.t("settings.advanced.log_level"),
        "",
        &lvl_labels,
        @intFromEnum(adv.log_level),
    );
    f.toggleRow(
        cid(.adv_log_trace),
        i18n.t("settings.advanced.log_trace"),
        i18n.t("settings.advanced.log_trace_sub"),
        adv.log_trace,
    );
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const lpath = log_mod.logPath(&pbuf);
    const r = f.rowR(i18n.t("settings.advanced.log_path"), lpath, 220);
    if (widgets.visible(ui, r.y, r.h)) {
        const clr = widgets.pill(
            ui,
            cid(.adv_log_clear),
            r,
            i18n.t("settings.advanced.clear_log"),
            false,
        );
        const rest: Rect = .{ .x = r.x, .y = r.y, .w = r.w - clr.w - 8, .h = r.h };
        _ = widgets.pill(
            ui,
            cid(.adv_log_open),
            rest,
            i18n.t("settings.advanced.open_log"),
            true,
        );
    }
    f.space(24);

    f.section(i18n.t("settings.advanced.onboarding_section"));
    _ = f.card(2 * widgets.row_h);
    f.toggleRow(
        cid(.adv_guide_on_start),
        i18n.t("settings.advanced.guide_on_start"),
        i18n.t("settings.advanced.guide_on_start_sub"),
        adv.guide_on_start,
    );
    const gr = f.rowR(
        i18n.t("settings.advanced.guide_open"),
        i18n.t("settings.advanced.guide_open_sub"),
        120,
    );
    if (widgets.visible(ui, gr.y, gr.h)) {
        _ = widgets.pill(
            ui,
            cid(.adv_guide_open),
            gr,
            i18n.t("settings.advanced.guide_open_btn"),
            true,
        );
    }
    f.space(24);

    f.section(i18n.t("settings.advanced.tools_section"));
    _ = f.card(2 * widgets.row_h);
    const rr = f.rowR(
        i18n.t("settings.advanced.cfg_reload"),
        i18n.t("settings.advanced.cfg_reload_sub"),
        120,
    );
    if (widgets.visible(ui, rr.y, rr.h)) {
        _ = widgets.pill(ui, cid(.adv_cfg_reload), rr, i18n.t("system.common.refresh"), false);
    }
    const tr = f.rowR(
        i18n.t("system.res.trim"),
        "",
        120,
    );
    if (widgets.visible(ui, tr.y, tr.h)) {
        _ = widgets.pill(ui, cid(.trim), tr, i18n.t("system.res.trim_button"), false);
    }
    _ = theme;
    _ = config;
}
