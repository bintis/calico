// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The "Workspaces" page of the settings program: the names and the
//! window layouts of the workspaces 1 to 9.
//! A name is in [tiling] workspace_names (core/ws_names.zig). The bar
//! shows the name in place of the number.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const ws_names = @import("../core/ws_names.zig");
const widgets = @import("widgets.zig");
const app_mod = @import("app.zig");
const pages_sys = @import("pages_sys.zig");
const caps_gate = @import("caps_gate.zig");
const App = app_mod.App;
const Form = widgets.Form;

/// The page shows the workspaces 1 to count.
pub const count = 9;

pub fn draw(a: *App, f: *Form) void {
    if (!caps_gate.caps.ws_fixed) return;
    const ui = f.ui;
    const cfg = a.model.cfg;
    const names = cfg.tiling.workspace_names.slice();
    const fld: pages_sys.Field = .ws_name;
    const has_layouts = caps_gate.caps.layouts;

    f.section(if (has_layouts) i18n.t("system.ws.combined") else i18n.t("system.ws.names"));
    _ = f.card(count * widgets.row_h);
    const ws_l = [_][]const u8{
        i18n.t("system.hypr.ws_default"),
        i18n.t("system.hypr.mode_tile"),
        i18n.t("system.hypr.mode_scroll"),
        i18n.t("system.hypr.mode_float"),
    };
    const vr = f.virtualRows(count, widgets.row_h, 1);
    if (a.editing == fld and (a.ws_edit < vr.first or a.ws_edit >= vr.end)) {
        a.field_rects[@intFromEnum(fld)] = .{};
    }
    for (vr.first..vr.end) |wi| {
        const title = i18n.fmt(ui, "system.hypr.ws_n", .{wi + 1});
        const r = vr.rowRect(ui, wi);
        const ed = a.editing == fld and a.ws_edit == wi;
        const val = if (ed) a.edit_buf[0..a.edit_len] else ws_names.get(names, @intCast(wi + 1));
        const pre = if (ed) a.preedit_buf[0..a.preedit_len] else "";
        const id = app_mod.id_ws_name + @as(u32, @intCast(wi));
        // An empty field shows the number: the bar shows it too.
        const ph = ui.fmt("{d}", .{wi + 1});
        if (has_layouts) {
            const seg_w = std.math.clamp(r.w * 0.46, 224, 304);
            const name_w = std.math.clamp(r.w - seg_w - 116, 84, 184);
            const reserve = seg_w + name_w + 12;
            widgets.drawRowText(ui, r, title, "", 0, reserve);
            const seg_box: widgets.Rect = .{
                .x = r.x + r.w - seg_w, .y = r.y + (r.h - 32) / 2, .w = seg_w, .h = 32,
            };
            const sel: usize = if (cfg.tiling.ws_modes[wi]) |wm|
                1 + @intFromEnum(wm)
            else
                0;
            const base = app_mod.id_ws_mode + @as(u32, @intCast(wi * 4));
            widgets.segmentedFill(ui, base, seg_box, &ws_l, &.{}, sel);
            const name_box: widgets.Rect = .{
                .x = seg_box.x - 12 - name_w,
                .y = r.y + (r.h - 32) / 2,
                .w = name_w,
                .h = 32,
            };
            const box = widgets.textFieldIn(ui, id, name_box, val, ph, ed, pre, false);
            if (ed) a.field_rects[@intFromEnum(fld)] = box;
        } else {
            widgets.drawRowText(ui, r, title, "", 0, 240);
            const box = widgets.textField(ui, id, r, 240, val, ph, ed, pre, false);
            if (ed) a.field_rects[@intFromEnum(fld)] = box;
        }
    }
    f.space(24);
}

/// The text of the name field when the edit starts.
pub fn initial(a: *const App) []const u8 {
    return ws_names.get(a.model.cfg.tiling.workspace_names.slice(), @intCast(a.ws_edit + 1));
}

/// Saves the name of the workspace of the name field. An empty name
/// removes the name.
pub fn commit(a: *App, val: []const u8) void {
    const m = &a.model;
    const old = m.cfg.tiling.workspace_names.slice();
    var buf: [ws_names.max_text]u8 = undefined;
    const next = ws_names.set(&buf, old, @intCast(a.ws_edit + 1), val);
    if (std.mem.eql(u8, next, old)) return;
    if (next.len == 0) {
        m.set("tiling", "workspace_names", null);
    } else m.setString("tiling", "workspace_names", next);
}
