// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The "Right-click commands" section of the Desktop page: the user commands
//! of the desktop menus ([desktop] commands, see core/user_cmds.zig).
const std = @import("std");
const theme = @import("../theme.zig");
const i18n = @import("../core/i18n.zig");
const proc = @import("../core/proc.zig");
const files = @import("../core/files.zig");
const user_cmds = @import("../core/user_cmds.zig");
const runner = @import("../services/runner.zig");
const ui_mod = @import("../ui/ui.zig");
const model_mod = @import("model.zig");
const widgets = @import("widgets.zig");
const pages_sys = @import("pages_sys.zig");
const app_mod = @import("app.zig");

const App = app_mod.App;
const Form = widgets.Form;
const Field = pages_sys.Field;
const Rect = ui_mod.Rect;

/// Hit ids. Each row button kind has 16 slots (one per command index).
const id_base: u32 = 0x7C00;
const id_up = id_base;
const id_edit = id_base + 0x10;
const id_test = id_base + 0x20;
const id_del = id_base + 0x30;
const id_mode = id_base + 0x40;
const id_target = id_base + 0x48;
const id_add = id_base + 0x50;

/// The command in the editor card, or null when the editor is closed.
var sel: ?usize = null;

fn list(a: *App) *user_cmds.List {
    return &a.model.cfg.desktop.commands;
}

/// Write the list to shell.toml. The shell reloads it.
fn save(a: *App, l: *const user_cmds.List) void {
    var buf: [4096]u8 = undefined;
    const lit = user_cmds.literal(l, &buf) orelse return;
    a.model.set("desktop", "commands", lit);
}

/// Draw one row button with an icon at rect b.
fn iconButton(ui: *ui_mod.Ui, id: u32, b: Rect, icon: ui_mod.Icon) void {
    _ = ui.button(id, b, theme.r_s);
    ui.icon(ui_mod.centered(b, 13, 13), icon, theme.text_secondary);
}

pub fn draw(a: *App, f: *Form) void {
    const ui = f.ui;
    const l = list(a);
    if (sel) |s| if (s >= l.n) {
        sel = null;
    };
    const add_l = i18n.t("settings.desktop.cmd_add");
    f.sectionButton(i18n.t("settings.desktop.cmd_section"), id_add, add_l);
    _ = f.card(@as(f32, @floatFromInt(@max(1, l.n))) * widgets.row_h);
    const empty_sub = i18n.t("settings.desktop.cmd_empty_sub");
    if (l.n == 0) _ = f.row(i18n.t("settings.desktop.cmd_empty"), empty_sub);
    for (l.slice(), 0..) |*c, i| {
        const r = f.rowR(c.label.slice(), c.command.slice(), 4 * 34);
        const idx: u32 = @intCast(i);
        const icons = [_]ui_mod.Icon{ .chevron_up, .sliders, .play, .trash };
        const ids = [_]u32{ id_up, id_edit, id_test, id_del };
        var x = r.x + r.w - 4 * 34 + 6;
        for (icons, ids) |icon, id| {
            const b: Rect = .{ .x = x, .y = r.y + (r.h - 28) / 2, .w = 28, .h = 28 };
            if (id != id_up or i > 0) iconButton(ui, id + idx, b, icon);
            x += 34;
        }
    }
    const s = sel orelse return;
    const c = &l.items[s];
    f.space(16);
    _ = f.card(5 * widgets.row_h);
    var r = f.rowR(i18n.t("settings.desktop.cmd_label"), "", 260);
    pages_sys.fieldRow(a, ui, .cmd_label, r, 240, c.label.slice(), "");
    const cmd_sub = i18n.t("settings.desktop.cmd_command_sub");
    r = f.rowR(i18n.t("settings.desktop.cmd_command"), cmd_sub, 260);
    pages_sys.fieldRow(a, ui, .cmd_command, r, 240, c.command.slice(), "");
    r = f.rowR(i18n.t("settings.desktop.cmd_icon"), i18n.t("settings.desktop.cmd_icon_sub"), 260);
    pages_sys.fieldRow(a, ui, .cmd_icon, r, 240, c.icon.slice(), "terminal");
    const mode_l = model_mod.texts(&.{
        "settings.desktop.cmd_background",
        "settings.desktop.cmd_terminal",
    });
    f.segRow(id_mode, i18n.t("settings.desktop.cmd_mode"), "", &mode_l, @backingInt(c.mode));
    const target_l = model_mod.texts(&.{
        "settings.desktop.cmd_on_desktop",
        "settings.desktop.cmd_on_files",
        "settings.desktop.cmd_on_both",
    });
    const target_t = i18n.t("settings.desktop.cmd_target");
    f.segRow(id_target, target_t, "", &target_l, @backingInt(c.target));
}

/// The start text of a command field.
pub fn initial(a: *App, f: Field) []const u8 {
    const c = &list(a).items[sel orelse return ""];
    return switch (f) {
        .cmd_label => c.label.slice(),
        .cmd_command => c.command.slice(),
        else => c.icon.slice(),
    };
}

/// Save a command field. An empty label or command keeps the old value,
/// because an entry without them is not valid.
pub fn commit(a: *App, f: Field, val: []const u8) void {
    const s = sel orelse return;
    const l = list(a);
    if (s >= l.n) return;
    const c = &l.items[s];
    switch (f) {
        .cmd_label => if (val.len > 0) c.label.set(val),
        .cmd_command => if (val.len > 0) c.command.set(val),
        else => c.icon.set(if (std.meta.stringToEnum(ui_mod.Icon, val) != null) val else ""),
    }
    save(a, l);
}

/// Run the command once, in the desktop directory and without files.
fn runTest(a: *App, c: *const user_cmds.Command) void {
    const gpa = a.model.gpa;
    const dir = files.desktopDir(gpa) orelse return;
    defer gpa.free(dir);
    var argv: runner.Argv = .{};
    const setting = a.model.cfg.desktop.terminal.slice();
    const preferred = proc.env("TERMINAL", "");
    if (!user_cmds.build(&argv, c, dir, &.{}, setting, preferred, runner.installed)) return;
    _ = proc.launch(argv.slice());
}

/// Handle a click in the section. Returns false for other ids.
pub fn click(a: *App, id: u32) bool {
    if (id < id_base or id > id_add) return false;
    // Edit the model list in place. Saving parses the file again.
    const l = list(a);
    if (id == id_add) {
        var c: user_cmds.Command = .{};
        c.label.set(i18n.t("settings.desktop.cmd_new"));
        c.command.set("notify-send Calico \"$@\"");
        if (l.add(c)) {
            save(a, l);
            sel = l.n - 1;
        }
        return true;
    }
    if (id >= id_mode and id < id_mode + 2) {
        const s = sel orelse return true;
        l.items[s].mode = @fromBackingInt(@intCast(id - id_mode));
    } else if (id >= id_target and id < id_target + 3) {
        const s = sel orelse return true;
        l.items[s].target = @fromBackingInt(@intCast(id - id_target));
    } else {
        const i: usize = (id - id_base) & 0xF;
        if (i >= l.n) return true;
        switch ((id - id_base) & 0xF0) {
            0x00 => {
                l.moveUp(i);
                if (sel) |s| sel = if (s == i) i - 1 else if (s + 1 == i) i else s;
            },
            0x10 => {
                sel = if (sel == i) null else i;
                return true;
            },
            0x20 => {
                runTest(a, &l.items[i]);
                return true;
            },
            0x30 => {
                l.remove(i);
                if (sel) |s| sel = if (s == i) null else if (s > i) s - 1 else s;
            },
            else => return true,
        }
    }
    save(a, l);
    return true;
}
