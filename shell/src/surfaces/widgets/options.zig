// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Widget options shared by the settings page and Edit Mode. Both views
//! build their controls from `all`, write the same [widgets] keys of
//! shell.toml and use the same list edits: add a widget, and remove a widget.
//! The settings page removes with a confirmation step (`Confirm`,
//! `drawRemove`). Edit Mode removes from the widget context menu.
//! This module has no shell state, so both programs can use it.
const std = @import("std");
const i18n = @import("../../core/i18n.zig");
const config = @import("../../core/config.zig");
const theme = @import("../../theme.zig");
const ui_mod = @import("../../ui/ui.zig");
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// The shell.toml section of all widget options.
pub const section = "widgets";

pub const Control = enum { toggle, stepper };

/// One option of the widget layer.
pub const Option = struct {
    /// Field of config.Config.Widgets and key in [widgets] of shell.toml.
    key: []const u8,
    /// i18n key of the label.
    label: []const u8,
    control: Control,
    /// Range and step of a stepper (the parser accepts the same range).
    min: u16 = 0,
    max: u16 = 0,
    step: u16 = 0,
};

/// Every widget option, in display order.
pub const all = [_]Option{
    .{ .key = "enabled", .label = "settings.desktop.widgets_show", .control = .toggle },
    .{ .key = "clock_seconds", .label = "settings.desktop.clock_seconds", .control = .toggle },
    .{
        .key = "opacity",
        .label = "settings.desktop.widgets_opacity",
        .control = .stepper,
        .min = 30,
        .max = 100,
        .step = 10,
    },
};

/// Each option uses two hit ids: base + 2 * index (toggle or minus) and
/// base + 2 * index + 1 (plus).
pub const id_span: u32 = 2 * all.len;

/// The label of option i in the current language.
pub fn label(i: usize) []const u8 {
    inline for (all, 0..) |o, k| if (k == i) return i18n.t(o.label);
    return "";
}

/// The state of toggle option i.
pub fn isOn(w: config.Config.Widgets, i: usize) bool {
    inline for (all, 0..) |o, k| {
        if (o.control == .toggle and k == i) return @field(w, o.key);
    }
    return false;
}

/// The value of stepper option i.
pub fn number(w: config.Config.Widgets, i: usize) u16 {
    inline for (all, 0..) |o, k| {
        if (o.control == .stepper and k == i) return @field(w, o.key);
    }
    return 0;
}

/// Change option i for a click on hit id (base + rel): flip a toggle, or
/// move a stepper one step down (even rel) or up (odd rel).
pub fn change(w: *config.Config.Widgets, rel: u32) void {
    const i = rel / 2;
    inline for (all, 0..) |o, k| if (k == i) switch (o.control) {
        .toggle => @field(w, o.key) = !@field(w, o.key),
        .stepper => {
            // Move to the next multiple of the step, so 86 goes to 90 or 80.
            const cur: i32 = @field(w, o.key);
            const s: i32 = o.step;
            const up = @divFloor(cur, s) * s + s;
            const down = @divFloor(cur + s - 1, s) * s - s;
            const next = if (rel % 2 == 1) up else down;
            @field(w, o.key) = @intCast(std.math.clamp(next, o.min, o.max));
        },
    };
}

/// The shell.toml literal of option i.
pub fn literal(buf: []u8, w: config.Config.Widgets, i: usize) []const u8 {
    return switch (all[i].control) {
        .toggle => if (isOn(w, i)) "true" else "false",
        .stepper => std.fmt.bufPrint(buf, "{d}", .{number(w, i)}) catch "",
    };
}

/// The value text of stepper option i.
pub fn valueText(buf: []u8, w: config.Config.Widgets, i: usize) []const u8 {
    return std.fmt.bufPrint(buf, "{d}%", .{number(w, i)}) catch "";
}

// --- widget list ------------------------------------------------------------

/// The widget kinds that a user can add.
pub const kinds = std.enums.values(config.WidgetKind);

pub fn kindTitle(kind: config.WidgetKind) []const u8 {
    return switch (kind) {
        inline else => |k| i18n.t("surfaces.widgets." ++ @tagName(k)),
    };
}

pub fn kindSub(kind: config.WidgetKind) []const u8 {
    return switch (kind) {
        inline else => |k| i18n.t("surfaces.widgets." ++ @tagName(k) ++ "_sub"),
    };
}

/// The spec of a new widget of this kind: the place of the kind in
/// config.defaultWidgets(), moved down 24 px for each widget in the list so
/// that a new widget does not cover an old one exactly.
pub fn defaultSpec(kind: config.WidgetKind, n: usize) config.WidgetSpec {
    const defs = config.defaultWidgets();
    var spec: config.WidgetSpec = .{ .kind = kind };
    for (defs.slice()) |d| if (d.kind == kind) {
        spec = d;
        break;
    };
    const shift: i16 = @as(i16, @intCast(@min(n, 8))) * 24;
    spec.y +|= shift;
    return spec;
}

/// The explicit widget list of cfg (the defaults become explicit).
pub fn list(cfg: *config.Config) *config.WidgetList {
    if (cfg.widgets.items == null) cfg.widgets.items = config.defaultWidgets();
    return &cfg.widgets.items.?;
}

/// Add a widget of this kind. False when the list is full.
pub fn add(cfg: *config.Config, kind: config.WidgetKind) bool {
    const wl = list(cfg);
    return wl.add(defaultSpec(kind, wl.n));
}

/// Remove widget idx. False when idx is not in the list.
pub fn remove(cfg: *config.Config, idx: usize) bool {
    const wl = list(cfg);
    if (idx >= wl.n) return false;
    wl.remove(idx);
    return true;
}

/// Two-step remove. The first press arms the remove button of one widget.
/// A second press on the same button removes the widget. A press on
/// "Cancel" or on another widget disarms it.
pub const Confirm = struct {
    armed: ?usize = null,

    /// True when this press confirms the remove of widget idx.
    pub fn press(c: *Confirm, idx: usize) bool {
        if (c.isArmed(idx)) {
            c.armed = null;
            return true;
        }
        c.armed = idx;
        return false;
    }

    pub fn isArmed(c: Confirm, idx: usize) bool {
        return c.armed != null and c.armed.? == idx;
    }

    pub fn reset(c: *Confirm) void {
        c.armed = null;
    }
};

// --- remove control ---------------------------------------------------------

/// Height of the remove control.
pub const remove_h: f32 = 28;
const gap: f32 = 6;
const icon_room: f32 = 20;

fn removeText(armed: bool) []const u8 {
    if (armed) return i18n.t("surfaces.edit.widget_remove_confirm");
    return i18n.t("surfaces.edit.widget_remove");
}

fn buttonW(ui: *Ui, text: []const u8, with_icon: bool) f32 {
    const icon_w: f32 = if (with_icon) icon_room else 0;
    return @ceil(ui.textWidth(text, theme.caption, .medium)) + 24 + icon_w;
}

/// Width of the remove control in this state.
pub fn removeWidth(ui: *Ui, armed: bool) f32 {
    const rw = buttonW(ui, removeText(armed), true);
    if (!armed) return rw;
    return rw + gap + buttonW(ui, i18n.t("surfaces.common.cancel"), false);
}

/// Draw the remove control at the right end of r (centered in its height).
/// Not armed: an outlined "Remove" button with a trash icon. It turns red on
/// hover. Armed: "Cancel" and a filled red "Remove widget" button.
/// del_id arms or confirms, keep_id disarms. Returns the drawn rectangle.
pub fn drawRemove(ui: *Ui, r: Rect, del_id: u32, keep_id: u32, armed: bool) Rect {
    const w = removeWidth(ui, armed);
    const y = ui.snap(r.y + (r.h - remove_h) / 2);
    var x = ui.snap(r.x + r.w - w);
    const out: Rect = .{ .x = x, .y = y, .w = w, .h = remove_h };
    const rad = theme.controlRadius(remove_h);
    if (armed) {
        const ct = i18n.t("surfaces.common.cancel");
        const cr: Rect = .{ .x = x, .y = y, .w = buttonW(ui, ct, false), .h = remove_h };
        ui.boxEdge(0, cr, rad, theme.card_hover, theme.outline);
        _ = ui.button(keep_id, cr, rad);
        ui.label(cr, ct, theme.caption, theme.text_primary, .medium, .center);
        x += cr.w + gap;
    }
    const t = removeText(armed);
    const rr: Rect = .{ .x = x, .y = y, .w = buttonW(ui, t, true), .h = remove_h };
    const hot = ui.hover == del_id;
    const idle_ink = if (hot) theme.destructive else theme.text_secondary;
    const ink = if (armed) theme.rgb(0xFFFFFF, 1) else idle_ink;
    if (armed) {
        ui.box(0, rr, rad, theme.destructive);
    } else {
        const fill = if (hot) theme.alpha(theme.destructive, 0.14) else theme.card;
        const edge = if (hot) theme.alpha(theme.destructive, 0.6) else theme.outline;
        ui.boxEdge(0, rr, rad, fill, edge);
    }
    _ = ui.button(del_id, rr, rad);
    const tw = @ceil(ui.textWidth(t, theme.caption, .medium));
    const cx = ui.snap(rr.x + (rr.w - tw - icon_room) / 2);
    ui.icon(.{ .x = cx, .y = rr.y + (rr.h - 14) / 2, .w = 14, .h = 14 }, .trash, ink);
    const lr: Rect = .{ .x = cx + icon_room, .y = rr.y, .w = tw + 1, .h = rr.h };
    ui.label(lr, t, theme.caption, ink, .medium, .start);
    return out;
}

// --- tests ------------------------------------------------------------------

test "options change, clamp and write the same literal that the parser reads" {
    var w: config.Config.Widgets = .{};
    for (all, 0..) |o, i| {
        const rel: u32 = @intCast(2 * i);
        var buf: [16]u8 = undefined;
        switch (o.control) {
            .toggle => {
                const before = isOn(w, i);
                change(&w, rel);
                try std.testing.expect(isOn(w, i) != before);
            },
            .stepper => {
                for (0..20) |_| change(&w, rel + 1);
                try std.testing.expectEqual(o.max, number(w, i));
                for (0..20) |_| change(&w, rel);
                try std.testing.expectEqual(o.min, number(w, i));
            },
        }
        // The literal round-trips through the shell.toml parser.
        var text_buf: [128]u8 = undefined;
        const text = try std.fmt.bufPrint(
            &text_buf,
            "[widgets]\n{s} = {s}\n",
            .{ o.key, literal(&buf, w, i) },
        );
        var err: config.Error = .{};
        const cfg = try config.parse(text, &err);
        try std.testing.expectEqualStrings(literal(&buf, w, i), literal(&buf, cfg.widgets, i));
    }
}

test "remove needs a confirmation and removes only the armed widget" {
    var cfg: config.Config = .{};
    var c: Confirm = .{};
    const n = list(&cfg).n;
    try std.testing.expect(n >= 2);
    // First press arms, second press confirms.
    try std.testing.expect(!c.press(0));
    try std.testing.expect(c.isArmed(0));
    // A press on another widget moves the arm and does not remove.
    try std.testing.expect(!c.press(1));
    try std.testing.expect(!c.isArmed(0));
    try std.testing.expect(c.press(1));
    try std.testing.expect(remove(&cfg, 1));
    try std.testing.expectEqual(n - 1, cfg.widgetList().n);
    try std.testing.expect(!remove(&cfg, 99));
    // An empty list stays empty after a write and a parse.
    while (cfg.widgetList().n > 0) _ = remove(&cfg, 0);
    const wl = cfg.widgetList();
    const lit = try config.widgetArrayLiteral(std.testing.allocator, &wl);
    defer std.testing.allocator.free(lit);
    var text_buf: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&text_buf, "[widgets]\nitems = {s}\n", .{lit});
    var err: config.Error = .{};
    const back = try config.parse(text, &err);
    try std.testing.expectEqual(@as(usize, 0), back.widgetList().n);
}

test "add uses the default place of the kind and stops when the list is full" {
    var cfg: config.Config = .{};
    cfg.widgets.items = .{};
    try std.testing.expect(add(&cfg, .calendar));
    try std.testing.expectEqual(config.WidgetKind.calendar, cfg.widgetList().items[0].kind);
    while (add(&cfg, .clock)) {}
    try std.testing.expectEqual(config.max_widgets, cfg.widgetList().n);
}
