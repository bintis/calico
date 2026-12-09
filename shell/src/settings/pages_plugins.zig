// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The plugin page of the settings program. Every plugin has one card:
//! the switch, the bar position of its applet, its dropdown window and the
//! options that the plugin declares in plugin.toml (plugin_opts.zig).
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const plugins_mod = @import("../services/plugins.zig");
const widgets = @import("widgets.zig");
const app_mod = @import("app.zig");
const pages_sys = @import("pages_sys.zig");
const App = app_mod.App;
const Rect = ui_mod.Rect;
const Form = widgets.Form;

/// The labels of the bar zones, in the order of the zone enum.
fn zoneLabels() [4][]const u8 {
    return .{
        i18n.t("system.zone.off"),
        i18n.t("system.zone.left"),
        i18n.t("system.zone.center"),
        i18n.t("system.zone.right"),
    };
}

/// Click ids of option `o` of plugin `i` (+ segment for a choice).
pub fn optionId(i: usize, o: usize) u32 {
    return app_mod.id_plugin_opt + @as(u32, @intCast(i)) * 0x40 + @as(u32, @intCast(o)) * 8;
}

fn rowCount(p: *const plugins_mod.Plugin) usize {
    var n: usize = 1;
    if (p.kind != .widget) n += 1;
    if (p.hasWindow()) n += 1;
    if (plugins_mod.isUserPlugin(p)) n += 1;
    return n + p.options.n;
}

pub fn draw(a: *App, f: *Form) void {
    const ui = f.ui;
    const cid = app_mod.controlId;
    f.sectionButton(
        i18n.t("system.plugins.title"),
        cid(.plugins_scaffold),
        i18n.t("system.plugins.scaffold"),
    );
    _ = f.card(2 * widgets.row_h);
    {
        const r = f.rowR(i18n.t("system.plugins.dir"), "~/.config/calico-shell/plugins", 200);
        const rb = widgets.pill(ui, cid(.plugins_reload), r, i18n.t("system.common.refresh"), false);
        const or_: Rect = .{ .x = r.x, .y = r.y, .w = r.w - rb.w - 8, .h = r.h };
        _ = widgets.pill(ui, cid(.plugins_open_dir), or_, i18n.t("system.common.open"), false);
    }
    {
        const sub = if (a.plugin_busy)
            i18n.t("system.plugins.installing")
        else if (a.plugin_status.len > 0)
            a.plugin_status.slice()
        else
            i18n.t("system.plugins.install_sub");
        const r = f.row(i18n.t("system.plugins.install"), sub);
        const ab = widgets.pill(ui, cid(.plugins_install), r, i18n.t("system.plugins.install_btn"), true);
        const fr: Rect = .{ .x = r.x, .y = r.y, .w = r.w - ab.w - 8, .h = r.h };
        pages_sys.fieldRow(a, ui, .plugin_url, fr, 300, "", "https://github.com/owner/repo");
    }
    f.space(24);
    if (a.plugins_n == 0) {
        _ = f.card(widgets.row_h);
        _ = f.row(i18n.t("system.plugins.none"), "");
        return;
    }
    const base_y = f.y;
    const n_plug = a.plugins_n;
    var first: usize = 0;
    var end: usize = n_plug;
    if (f.vheights) |hc| {
        hc.reset(a.gpa, n_plug, 24 + 3 * widgets.row_h, 24);
        for (a.plugins_list[0..n_plug], 0..) |*p, i| {
            hc.setHeight(i, 24 + @as(f32, @floatFromInt(rowCount(p))) * widgets.row_h);
        }
        const span = hc.visible(f.view_top - base_y, f.view_bot - base_y);
        first = @intCast(span[0]);
        end = @intCast(span[1]);
        f.y = base_y + hc.prefix(first);
    }
    for (first..end) |i| {
        const p = &a.plugins_list[i];
        f.section(p.name.slice());
        _ = f.card(@as(f32, @floatFromInt(rowCount(p))) * widgets.row_h);
        const sub = if (p.description.len > 0) p.description.slice() else p.id.slice();
        const hr = f.rowR(
            if (p.enabled) i18n.t("system.common.enabled") else i18n.t("system.common.disabled"),
            sub,
            60,
        );
        if (f.inView(hr.y, hr.h)) {
            const tr: Rect = .{
                .x = hr.x + hr.w - 44, .y = hr.y + (hr.h - 28) / 2, .w = 44, .h = 28,
            };
            ui.toggle(app_mod.id_plugin_toggle + @as(u32, @intCast(i)), tr, p.enabled);
        }
        if (p.kind != .widget) {
            const zr = f.row(i18n.t("system.plugins.zone"), "");
            if (f.inView(zr.y, zr.h)) {
                const zb = app_mod.id_plugin_zone + @as(u32, @intCast(i)) * 4;
                const zone_lbl = zoneLabels();
                widgets.segmented(ui, zb, zr, &zone_lbl, @intFromEnum(p.zone));
            }
        }
        if (p.hasWindow()) {
            const wr = f.rowR(i18n.t("system.plugins.window"), p.window.slice(), 96);
            if (f.inView(wr.y, wr.h)) {
                const oid = app_mod.id_plugin_open + @as(u32, @intCast(i));
                _ = widgets.pill(ui, oid, wr, i18n.t("system.common.open"), false);
            }
        }
        for (p.options.constSlice(), 0..) |*o, oi| {
            const label = if (o.label.len > 0) o.label.slice() else o.key.slice();
            switch (o.kind) {
                .toggle => {
                    const r = f.rowR(label, "", 60);
                    if (f.inView(r.y, r.h)) {
                        const t: Rect = .{
                            .x = r.x + r.w - 44,
                            .y = r.y + (r.h - 28) / 2,
                            .w = 44,
                            .h = 28,
                        };
                        ui.toggle(optionId(i, oi), t, o.isOn());
                    }
                },
                .choice => {
                    const r = f.row(label, "");
                    if (f.inView(r.y, r.h)) {
                        var labels: [plugins_mod.opts_mod.max_choices][]const u8 = undefined;
                        const n = o.choiceCount();
                        for (0..n) |ci| labels[ci] = if (o.choiceAt(ci)) |c| c.label else "";
                        widgets.segmented(ui, optionId(i, oi), r, labels[0..n], o.selected());
                    }
                },
            }
        }
        if (plugins_mod.isUserPlugin(p)) {
            const armed = a.plugin_del_armed == i;
            const r = f.rowR(i18n.t("system.plugins.remove"), p.dir.slice(), 140);
            if (f.inView(r.y, r.h)) {
                const lbl = if (armed)
                    i18n.t("system.plugins.remove_confirm")
                else
                    i18n.t("system.plugins.remove_btn");
                _ = widgets.pill(ui, app_mod.id_plugin_del + @as(u32, @intCast(i)), r, lbl, armed);
            }
        }
        f.space(24);
    }
    if (f.vheights) |hc| f.y = base_y + hc.totalExtent() + 24;
}

/// Start the install of the plugin at the URL or OWNER/REPO in raw.
/// The result shows in the install row (onInstallDone).
pub fn installFromInput(a: *App, raw: []const u8) void {
    if (raw.len == 0 or a.plugin_busy) return;
    var ub: [256]u8 = undefined;
    const url = plugins_mod.installUrl(&ub, raw) orelse {
        a.plugin_status.set(i18n.t("system.plugins.bad_url"));
        return;
    };
    var db: [512]u8 = undefined;
    const argv = plugins_mod.installArgv(&db, url) orelse return;
    if (!a.procs.run(&argv, a, onInstallDone)) {
        a.plugin_status.set(i18n.t("system.plugins.install_failed"));
        return;
    }
    a.plugin_busy = true;
    a.edit_len = 0;
}

fn onInstallDone(ctx: *anyopaque, output: []const u8) void {
    const a: *App = @ptrCast(@alignCast(ctx));
    a.plugin_busy = false;
    var buf: [160]u8 = undefined;
    switch (plugins_mod.installResult(output)) {
        .ok => |id| {
            a.plugin_status.set(i18n.fmtBuf(&buf, "system.plugins.installed", .{id}));
            a.plugins_n = plugins_mod.scanInto(a.gpa, &a.plugins_list);
            a.notifyPlugins();
        },
        .err => |msg| a.plugin_status.set(i18n.fmtBuf(&buf, "system.plugins.install_error", .{msg})),
    }
    a.window.invalidate();
}

/// Delete button of plugin i: the first click arms it, the second click deletes.
fn clickDelete(a: *App, i: usize) void {
    if (i >= a.plugins_n) return;
    if (a.plugin_del_armed != i) {
        a.plugin_del_armed = i;
        return;
    }
    a.plugin_del_armed = null;
    const p = &a.plugins_list[i];
    var nb: [64]u8 = undefined;
    const name = std.fmt.bufPrint(&nb, "{s}", .{p.name.slice()}) catch "";
    var buf: [160]u8 = undefined;
    if (plugins_mod.removeUserPlugin(null, p.id.slice())) {
        a.plugin_status.set(i18n.fmtBuf(&buf, "system.plugins.removed", .{name}));
    } else {
        a.plugin_status.set(i18n.fmtBuf(&buf, "system.plugins.remove_failed", .{name}));
    }
    a.plugins_n = plugins_mod.scanInto(a.gpa, &a.plugins_list);
    a.notifyPlugins();
}

/// Handle a click on a plugin option or the "open" button. Returns true
/// when `id` belongs to this page.
pub fn click(a: *App, id: u32) bool {
    if (id >= app_mod.id_plugin_del and id < app_mod.id_plugin_del + a.plugins_n) {
        clickDelete(a, id - app_mod.id_plugin_del);
        return true;
    }
    // Any other click disarms the delete button.
    a.plugin_del_armed = null;
    if (id >= app_mod.id_plugin_open and id < app_mod.id_plugin_open + a.plugins_n) {
        const p = &a.plugins_list[id - app_mod.id_plugin_open];
        var buf: [96]u8 = undefined;
        const cmd = std.fmt.bufPrint(&buf, "plugins trigger {s} window", .{p.id.slice()}) catch
            return true;
        a.sendShell(cmd);
        return true;
    }
    const end = app_mod.id_plugin_opt + @as(u32, @intCast(a.plugins_n)) * 0x40;
    if (id < app_mod.id_plugin_opt or id >= end) return false;
    const rel = id - app_mod.id_plugin_opt;
    const p = &a.plugins_list[rel / 0x40];
    const oi = (rel % 0x40) / 8;
    if (oi >= p.options.n) return true;
    const o = &p.options.items[oi];
    switch (o.kind) {
        .toggle => o.value.set(if (o.isOn()) "false" else "true"),
        .choice => if (o.choiceAt(rel % 8)) |c| o.value.set(c.value),
    }
    _ = plugins_mod.saveManifest(p);
    if (p.on_settings.len > 0) {
        var cmd_buf: [2048]u8 = undefined;
        if (plugins_mod.buildShellCmd(&cmd_buf, p, p.on_settings.slice())) |cmd| {
            _ = @import("../core/proc.zig").launch(&.{ "/bin/sh", "-c", cmd });
        }
    }
    a.notifyPlugins();
    return true;
}

test "plugin option ids do not overlap" {
    try std.testing.expect(optionId(0, 7) + 7 < optionId(1, 0));
    try std.testing.expect(optionId(11, 7) + 7 < app_mod.id_plugin_open);
    _ = theme;
}
