// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The context menu of the desktop: the entries on an icon and on the empty desktop.
//! It was moved out of desktop.zig to keep that file under the line limit.
const i18n = @import("../core/i18n.zig");
const menu_mod = @import("menu.zig");
const desktop = @import("desktop.zig");
const Desktop = desktop.Desktop;
const live_config = @import("../core/live_config.zig");
const runner = @import("../services/runner.zig");
const proc = @import("../core/proc.zig");
const user_cmds = @import("../core/user_cmds.zig");
const Icon = @import("../ui/ui.zig").Icon;
const std = @import("std");
const plugins_mod = @import("../services/plugins.zig");
const taskmgr = @import("../services/taskmgr.zig");

/// Menu ids of the user commands: id_user + index in the list.
pub const id_user: u32 = 60;

/// The user commands of the open menu. The menu labels point into this
/// copy, so a config reload while the menu is open changes nothing.
var shown_cmds: user_cmds.List = .{};
/// True when the open menu is the file icon menu.
var shown_on_files = false;

/// The entry that opens the task manager.
pub const id_taskmgr: u32 = 16;

/// Open the menu with the user commands for this menu as a group before
/// the last group of base.
fn openWith(
    d: *Desktop,
    at: [2]f32,
    out: [2]f32,
    base: []const menu_mod.Entry,
    on_files: bool,
) void {
    shown_cmds = d.shell.config.current.desktop.commands;
    shown_on_files = on_files;
    var idx: [user_cmds.max]u8 = undefined;
    const picks = shown_cmds.forMenu(on_files, &idx);
    if (picks.len == 0) return d.shared.menu.open(d.output, besideCursor(at), out, base, d, onMenu);
    var split = base.len;
    for (base, 0..) |e, i| if (e.kind == .separator) {
        split = i;
    };
    var buf: [32]menu_mod.Entry = undefined;
    var n: usize = 0;
    for (base[0..split]) |e| {
        buf[n] = e;
        n += 1;
    }
    buf[n] = .{ .kind = .separator };
    n += 1;
    for (picks) |i| {
        const c = &shown_cmds.items[i];
        const icon = std.meta.stringToEnum(Icon, c.icon.slice());
        buf[n] = .{ .id = id_user + i, .label = c.label.slice(), .icon = icon };
        n += 1;
    }
    for (base[split..]) |e| {
        buf[n] = e;
        n += 1;
    }
    d.shared.menu.open(d.output, besideCursor(at), out, buf[0..n], d, onMenu);
}

/// Menu ids of the plugin widget menu. The shell owns this menu: a plugin
/// does not implement it.
pub const id_widget_disable: u32 = 90;
pub const id_widget_edit: u32 = 91;
pub const id_widget_settings: u32 = 92;
pub const id_widget_remove: u32 = 93;

/// The children of "Remove plugin": the second step that confirms the delete.
var widget_remove_items: [1]menu_mod.Entry = undefined;

/// Open the menu of plugin widget idx at `at`.
/// The space between the pointer and the corner of a menu, so the menu does
/// not touch the pointer.
const cursor_gap: f32 = 6;

fn besideCursor(at: [2]f32) [2]f32 {
    return .{ at[0] + cursor_gap, at[1] + cursor_gap };
}

pub fn openWidgetMenu(d: *Desktop, at: [2]f32, idx: usize) void {
    const plugs = d.shell.plugins.slice();
    if (idx >= plugs.len) return;
    const p = &plugs[idx];
    d.menu_at = at;
    d.menu_plugin.set(p.id.slice());
    widget_remove_items = .{.{
        .id = id_widget_remove,
        .label = i18n.t("surfaces.desktop.widget_remove_confirm"),
        .icon = .trash,
        .danger = true,
    }};
    const list = [_]menu_mod.Entry{
        .{ .id = id_widget_disable, .label = i18n.t("surfaces.desktop.widget_disable"), .icon = .eye_off },
        .{ .id = id_widget_edit, .label = i18n.t("surfaces.desktop.edit"), .icon = .sparkle },
        .{ .id = id_widget_settings, .label = i18n.t("surfaces.desktop.widget_settings"), .icon = .settings },
        .{ .kind = .separator },
        .{
            .label = i18n.t("surfaces.desktop.widget_remove"),
            .icon = .trash,
            .kind = .submenu,
            .children = &widget_remove_items,
        },
    };
    // A plugin from a package (read-only) cannot be removed.
    const n = if (plugins_mod.isUserPlugin(p)) list.len else list.len - 2;
    const out: [2]f32 = .{ @floatFromInt(d.surface.width), @floatFromInt(d.surface.height) };
    d.shared.menu.open(d.output, besideCursor(at), out, list[0..n], d, onMenu);
}

/// Disable or remove the plugin of the open widget menu (by id, so a plugin
/// reload while the menu is open does not hit another plugin).
pub fn runWidget(d: *Desktop, id: u32) void {
    const verb = if (id == id_widget_remove) "remove" else "disable";
    var cb: [96]u8 = undefined;
    const cmd = std.fmt.bufPrint(&cb, "{s} {s}", .{ verb, d.menu_plugin.slice() }) catch return;
    var ob: [256]u8 = undefined;
    var w = std.Io.Writer.fixed(&ob);
    d.shell.plugins.command(cmd, &w);
    const res = w.buffered();
    if (!std.mem.startsWith(u8, res, "ok")) std.debug.print("calico-shell: plugins {s}: {s}", .{ cmd, res });
}

/// Run the user command with this menu id. File commands get the selected
/// paths. The child runs in the desktop directory and is detached.
pub fn runUser(d: *Desktop, id: u32) void {
    if (id < id_user or id - id_user >= shown_cmds.n) return;
    const c = &shown_cmds.items[id - id_user];
    const dir = d.shared.dir orelse return;
    var paths: [runner.max_argv][]const u8 = undefined;
    var n: usize = 0;
    if (shown_on_files) for (d.placed.items) |p| {
        const e = d.entryOf(p);
        if (!d.isSelected(e.name) or n == paths.len) continue;
        paths[n] = e.path;
        n += 1;
    };
    var argv: runner.Argv = .{};
    const setting = d.shell.config.current.desktop.terminal.slice();
    const preferred = proc.env("TERMINAL", "");
    if (!user_cmds.build(&argv, c, dir, paths[0..n], setting, preferred, runner.installed)) {
        const why = "no terminal or too many files";
        std.debug.print("calico-shell: cannot run {s} ({s})\n", .{ c.label.slice(), why });
        return;
    }
    _ = proc.launch(argv.slice());
}

/// The selected entry when exactly one plain file is selected, or null.
fn selectedFile(d: *Desktop) ?*const desktop.Entry {
    if (d.selected.count() != 1) return null;
    for (d.placed.items) |p| {
        const e = d.entryOf(p);
        if (d.isSelected(e.name)) return if (e.kind == .file) e else null;
    }
    return null;
}

/// Run the selected file: a binary starts directly, a script starts in the
/// terminal of [desktop] terminal. The child is detached, so the shell does not wait.
pub fn runSelected(d: *Desktop) void {
    const e = selectedFile(d) orelse return;
    const setting = d.shell.config.current.desktop.terminal.slice();
    var argv: runner.Argv = .{};
    const kind = runner.detect(e.path);
    if (!runner.build(&argv, kind, e.path, setting, proc.env("TERMINAL", ""), runner.installed)) {
        std.debug.print("calico-shell: cannot run {s} (no terminal found)\n", .{e.path});
        return;
    }
    _ = proc.launch(argv.slice());
}

pub fn openMenu(d: *Desktop, at: [2]f32, on_icon: bool) void {
    d.menu_at = at;
    d.view_items = .{
        .{
            .id = 21,
            .label = i18n.t("surfaces.desktop.icons_large"),
            .checked = d.size_mode == .large,
        },
        .{
            .id = 22,
            .label = i18n.t("surfaces.desktop.icons_medium"),
            .checked = d.size_mode == .medium,
        },
        .{
            .id = 23,
            .label = i18n.t("surfaces.desktop.icons_small"),
            .checked = d.size_mode == .small,
        },
        .{ .kind = .separator },
        .{ .id = 24, .label = i18n.t("surfaces.desktop.show_icons"), .checked = d.icons_on },
        .{ .id = 25, .label = i18n.t("surfaces.desktop.auto_arrange"), .icon = .grid },
    };
    const sort_labels = [_][]const u8{
        i18n.t("surfaces.desktop.sort_name"),
        i18n.t("surfaces.desktop.sort_mtime"),
        i18n.t("surfaces.desktop.sort_size"),
    };
    for (&d.sort_items, 0..) |*it, i| it.* = .{
        .id = 11 + @as(u32, @intCast(i)),
        .label = sort_labels[i],
        .checked = @backingInt(d.sort) == i,
    };
    d.new_items = .{
        .{ .id = 1, .label = i18n.t("surfaces.desktop.new_folder"), .icon = .folder },
        .{ .id = 51, .label = i18n.t("surfaces.desktop.new_text"), .icon = .file },
        .{ .id = 52, .label = i18n.t("surfaces.desktop.new_note"), .icon = .file },
    };
    const out: [2]f32 = .{ @floatFromInt(d.surface.width), @floatFromInt(d.surface.height) };
    if (on_icon) {
        const single = d.selected.count() == 1;
        const list = [_]menu_mod.Entry{
            .{ .id = 40, .label = i18n.t("surfaces.desktop.run"), .icon = .play },
            .{
                .id = 31,
                .label = i18n.t("surfaces.common.open"),
                .icon = .window,
                .hint = "Enter",
            },
            .{
                .id = 32,
                .label = i18n.t("surfaces.desktop.show_in_files"),
                .icon = .folder,
                .enabled = single,
            },
            .{
                .id = 39,
                .label = i18n.t("surfaces.desktop.open_terminal_here"),
                .icon = .terminal,
                .enabled = single,
            },
            .{ .kind = .separator },
            .{
                .id = 35,
                .label = i18n.t("surfaces.desktop.cut"),
                .icon = .cut,
                .hint = "Ctrl+X",
            },
            .{
                .id = 36,
                .label = i18n.t("surfaces.common.copy"),
                .icon = .copy,
                .hint = "Ctrl+C",
            },
            .{
                .id = 37,
                .label = i18n.t("surfaces.desktop.copy_path"),
                .icon = .file,
                .hint = "Shift+C",
            },
            .{ .id = 38, .label = i18n.t("surfaces.desktop.duplicate"), .icon = .plus },
            .{ .kind = .separator },
            .{
                .id = 33,
                .label = i18n.t("surfaces.common.rename"),
                .icon = .sliders,
                .hint = "F2",
                .enabled = single,
            },
            .{
                .id = 34,
                .label = i18n.t("surfaces.desktop.trash"),
                .icon = .trash,
                .hint = "Del",
                .danger = true,
            },
        };
        // "Run" is the first entry. It shows only for one runnable file.
        const runnable = if (selectedFile(d)) |e| runner.detect(e.path) != .none else false;
        const shown = if (runnable) list[0..] else list[1..];
        openWith(d, at, out, shown, true);
    } else {
        const can_paste = d.shared.dir != null and d.shell.clipboard.hasFiles();
        const list = [_]menu_mod.Entry{
            .{
                .id = 20,
                .label = i18n.t("surfaces.desktop.view"),
                .icon = .eye,
                .kind = .submenu,
                .children = &d.view_items,
            },
            .{
                .id = 10,
                .label = i18n.t("surfaces.desktop.sort_by"),
                .icon = .sliders,
                .kind = .submenu,
                .children = &d.sort_items,
            },
            .{
                .id = 4,
                .label = i18n.t("surfaces.common.refresh"),
                .icon = .restart,
                .hint = "F5",
            },
            .{ .kind = .separator },
            .{
                .id = 5,
                .label = i18n.t("surfaces.desktop.paste"),
                .icon = .paste,
                .hint = "Ctrl+V",
                .enabled = can_paste,
            },
            .{
                .id = 6,
                .label = i18n.t("surfaces.clipboard.title"),
                .icon = .list,
                .hint = "Win+V",
            },
            .{ .kind = .separator },
            .{
                .id = 50,
                .label = i18n.t("surfaces.desktop.new"),
                .icon = .plus,
                .kind = .submenu,
                .children = &d.new_items,
                .enabled = d.shared.dir != null,
            },
            .{
                .id = 2,
                .label = i18n.t("surfaces.desktop.open_in_terminal"),
                .icon = .terminal,
            },
            .{
                .id = 7,
                .label = i18n.t("surfaces.desktop.open_folder"),
                .icon = .folder,
                .enabled = d.shared.dir != null,
            },
            .{
                .id = id_taskmgr,
                .label = i18n.t("surfaces.common.task_manager"),
                .icon = .cpu,
                .enabled = taskmgr.available(),
            },
            .{ .kind = .separator },
            .{ .id = 15, .label = i18n.t("surfaces.desktop.edit"), .icon = .sparkle },
            .{ .id = 8, .label = i18n.t("surfaces.desktop.display"), .icon = .monitor },
            .{ .id = 9, .label = i18n.t("surfaces.desktop.personalize"), .icon = .sun },
            .{
                .id = 14,
                .label = i18n.t("surfaces.desktop.settings"),
                .icon = .settings,
            },
        };
        openWith(d, at, out, &list, false);
    }
}

fn onMenu(context: *anyopaque, id: u32) void {
    const d = desktop.desktopOf(context);
    switch (id) {
        1 => d.createNewItem(i18n.t("surfaces.common.new_folder"), "", true),
        51 => d.createNewItem(i18n.t("surfaces.desktop.default_text"), ".txt", false),
        52 => d.createNewItem(i18n.t("surfaces.desktop.default_note"), ".md", false),
        2 => d.openTerminal(false),
        4 => {
            d.shared.scan();
            d.shared.readSource();
            d.shared.invalidateAll();
        },
        5 => d.pasteClipboard(),
        6 => d.shell.clipboard_ui.open(d.output),
        7 => d.openDesktopFolder(),
        8 => _ = live_config.openSettingsPage("displays"),
        9 => _ = live_config.openSettingsPage("appearance"),
        14 => _ = live_config.openSettings(),
        id_taskmgr => _ = taskmgr.open(d.shell, d.output),
        15, id_widget_edit => d.shell.edit_mode.open(d.output),
        id_widget_settings => _ = live_config.openSettingsPage("plugins"),
        id_widget_disable, id_widget_remove => runWidget(d, id),
        11...13 => {
            d.sort = @fromBackingInt(@intCast(id - 11));
            d.autoArrange();
        },
        21...23 => {
            d.size_mode = @fromBackingInt(@intCast(id - 21));
            d.autoArrange();
        },
        24 => d.toggleShowIcons(),
        25 => d.autoArrange(),
        31 => d.openSelected(),
        32, 33 => for (d.placed.items) |p| {
            const e = d.entryOf(p);
            if (!d.isSelected(e.name)) continue;
            if (id == 32) d.showInFiles(e) else d.startEdit(e.name);
            break;
        },
        34 => d.trashSelected(),
        35 => d.copySelection(.cut),
        36 => d.copySelection(.copy),
        37 => d.copySelection(.paths),
        38 => d.duplicateSelected(),
        39 => d.openTerminal(true),
        40 => runSelected(d),
        id_user...id_user + 9 => runUser(d, id),
        else => {},
    }
    d.surface.invalidate();
    d.armFreezeIfIdle();
}
