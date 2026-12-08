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

    f.section(i18n.t("system.ws.names"));
    _ = f.card(count * widgets.row_h);
    for (0..count) |wi| {
        const title = i18n.fmt(ui, "system.hypr.ws_n", .{wi + 1});
        const r = f.rowR(title, "", 240);
        const ed = a.editing == fld and a.ws_edit == wi;
        const val = if (ed) a.edit_buf[0..a.edit_len] else ws_names.get(names, @intCast(wi + 1));
        const pre = if (ed) a.preedit_buf[0..a.preedit_len] else "";
        const id = app_mod.id_ws_name + @as(u32, @intCast(wi));
        // An empty field shows the number: the bar shows it too.
        const ph = ui.fmt("{d}", .{wi + 1});
        const box = widgets.textField(ui, id, r, 240, val, ph, ed, pre, false);
        if (ed) a.field_rects[@intFromEnum(fld)] = box;
    }
    f.space(24);

    if (!caps_gate.caps.layouts) return;
    f.section(i18n.t("system.hypr.ws_layouts"));
    _ = f.card(9 * widgets.row_h);
    const ws_l = [_][]const u8{
        i18n.t("system.hypr.ws_default"),
        i18n.t("system.hypr.mode_tile"),
        i18n.t("system.hypr.mode_scroll"),
        i18n.t("system.hypr.mode_float"),
    };
    for (0..9) |wi| {
        const w_title = i18n.fmt(ui, "system.hypr.ws_n", .{wi + 1});
        const sel: usize = if (cfg.tiling.ws_modes[wi]) |wm|
            1 + @intFromEnum(wm)
        else
            0;
        const base = app_mod.id_ws_mode + @as(u32, @intCast(wi * 4));
        f.segRowR(base, w_title, "", 300, &ws_l, sel);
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
