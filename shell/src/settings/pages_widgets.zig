// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The "Desktop widgets" card of the settings Desktop page. It builds its
//! rows from the shared widget options (surfaces/widgets/options.zig), the
//! same definition that Edit Mode uses. So both views offer the same options,
//! write the same [widgets] keys and use the same remove control.
const std = @import("std");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const ui_mod = @import("../ui/ui.zig");
const wopt = @import("../surfaces/widgets/options.zig");
const widgets = @import("widgets.zig");
const app_mod = @import("app.zig");

const App = app_mod.App;
const Form = widgets.Form;

/// Hit ids of this card (the range 0x7000..0x70FF is free in app.zig).
/// Option i uses id_opt + 2 * i and id_opt + 2 * i + 1.
pub const id_opt: u32 = 0x7000;
pub const id_add: u32 = 0x7040; // + kind index
pub const id_del: u32 = 0x7080; // + widget index
pub const id_keep: u32 = 0x70C0; // "Cancel" of the armed remove control

comptime {
    std.debug.assert(id_opt + wopt.id_span <= id_add);
    std.debug.assert(id_add + wopt.kinds.len <= id_del);
    std.debug.assert(id_del + config.max_widgets <= id_keep);
}

/// The widget options that this view shows, in display order.
pub fn widgetOptions() []const wopt.Option {
    return &wopt.all;
}

/// Draw the card: one row per option, one row per widget with its remove
/// control, a row to add a widget and a row to restore the defaults.
pub fn section(a: *App, f: *Form) void {
    const ui = f.ui;
    const cfg = a.model.cfg;
    const wc = cfg.widgets;
    const wl = cfg.widgetList();
    const opts = widgetOptions();
    f.section(i18n.t("settings.desktop.widgets"));
    _ = f.card(@as(f32, @floatFromInt(opts.len)) * widgets.row_h);
    var vbuf: [16]u8 = undefined;
    for (opts, 0..) |o, i| {
        const base = id_opt + 2 * @as(u32, @intCast(i));
        switch (o.control) {
            .toggle => f.toggleRow(base, wopt.label(i), "", wopt.isOn(wc, i)),
            .stepper => f.stepperRow(
                wopt.label(i),
                "",
                base,
                base + 1,
                wopt.valueText(&vbuf, wc, i),
            ),
        }
    }
    f.space(12);

    // The widget list: kind, place and size, and the remove control.
    const list_rows: usize = wl.n + 2;
    _ = f.card(@as(f32, @floatFromInt(list_rows)) * widgets.row_h);
    for (wl.slice(), 0..) |spec, i| {
        const armed = a.widget_remove.isArmed(i);
        const sub = ui.fmt("{d}, {d} · {d}×{d}", .{ spec.x, spec.y, spec.w, spec.h });
        const r = f.rowR(wopt.kindTitle(spec.kind), sub, wopt.removeWidth(ui, armed) + 8);
        if (!widgets.visible(ui, r.y, r.h)) continue;
        const idx: u32 = @intCast(i);
        _ = wopt.drawRemove(ui, r, id_del + idx, id_keep, armed);
    }
    {
        // Add: one pill per kind, from the right end to the left.
        const full = f.rowR(i18n.t("settings.desktop.widgets_add"), "", 220);
        var r = full;
        const room = wl.n < config.max_widgets;
        var k_i: usize = wopt.kinds.len;
        while (k_i > 0) {
            k_i -= 1;
            if (!room) break;
            const k = wopt.kinds[k_i];
            const b = widgets.pill(
                ui,
                id_add + @as(u32, @intCast(k_i)),
                r,
                wopt.kindTitle(k),
                false,
            );
            r.w = @max(0, b.x - r.x - 8);
        }
    }
    {
        const sub = i18n.fmt(ui, "settings.desktop.widget_count", .{wl.n});
        _ = widgets.pill(
            ui,
            app_mod.controlId(.widgets_reset),
            f.rowR(i18n.t("settings.desktop.widgets_added"), sub, 100),
            i18n.t("settings.common.reset_default"),
            false,
        );
    }
}

/// Handle a click on this card. Returns true when the id belongs to it.
pub fn click(a: *App, id: u32) bool {
    const m = &a.model;
    if (id >= id_opt and id < id_opt + wopt.id_span) {
        a.widget_remove.reset();
        const rel = id - id_opt;
        const i = rel / 2;
        var w = m.cfg.widgets;
        wopt.change(&w, rel);
        var buf: [16]u8 = undefined;
        m.set(wopt.section, widgetOptions()[i].key, wopt.literal(&buf, w, i));
        return true;
    }
    if (id == id_keep) {
        a.widget_remove.reset();
        return true;
    }
    if (id >= id_del and id < id_del + config.max_widgets) {
        const idx = id - id_del;
        // First press arms, second press removes (see wopt.Confirm).
        if (!a.widget_remove.press(idx)) return true;
        var next = m.cfg;
        if (wopt.remove(&next, idx)) writeList(a, &next);
        return true;
    }
    if (id >= id_add and id < id_add + wopt.kinds.len) {
        a.widget_remove.reset();
        var next = m.cfg;
        if (wopt.add(&next, wopt.kinds[id - id_add])) writeList(a, &next);
        return true;
    }
    return false;
}

/// Write the widget list of cfg to shell.toml. The shell reloads it.
fn writeList(a: *App, cfg: *config.Config) void {
    var tmp: std.heap.ArenaAllocator = .init(a.gpa);
    defer tmp.deinit();
    const lit = config.widgetArrayLiteral(tmp.allocator(), wopt.list(cfg)) catch return;
    a.model.set(wopt.section, "items", lit);
}

test "settings and Edit Mode list the same widget options" {
    const editmode = @import("../surfaces/editmode.zig");
    const here = widgetOptions();
    const there = editmode.widgetOptions();
    try std.testing.expectEqual(here.len, there.len);
    try std.testing.expect(here.len > 0);
    for (here, there) |a, b| {
        try std.testing.expectEqualStrings(a.key, b.key);
        try std.testing.expectEqualStrings(a.label, b.label);
        try std.testing.expectEqual(a.control, b.control);
        try std.testing.expectEqual(a.min, b.min);
        try std.testing.expectEqual(a.max, b.max);
        try std.testing.expectEqual(a.step, b.step);
    }
    // Every option is a field of config.Config.Widgets.
    inline for (wopt.all) |o| try std.testing.expect(@hasField(config.Config.Widgets, o.key));
}
