// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The right-click menu of the empty part of the bar and of the Dock: task
//! manager, Show Desktop, window layout, islands, edit and settings.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const config = @import("../core/config.zig");
const live_config = @import("../core/live_config.zig");
const comp_mod = @import("../compositor/api.zig");
const taskmgr = @import("../services/taskmgr.zig");
const menu_mod = @import("menu.zig");
const bar_mod = @import("bar.zig");
const bar_dock = @import("bar_dock.zig");
const dock_mod = @import("dock.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Entry = menu_mod.Entry;

const id_taskmgr: u32 = 1;
const id_desktop: u32 = 2;
const id_islands: u32 = 3;
const id_edit: u32 = 4;
const id_bar: u32 = 5;
const id_dock: u32 = 6;
const id_settings: u32 = 7;
/// + the index in `modes`.
const id_mode: u32 = 10;
const modes = [_]config.LayoutMode{ .tile, .float, .scroll };
/// The space between the bar and the menu.
const gap: f32 = 4;

/// What the menu shows. A missing feature has no entry.
const Features = struct {
    taskmgr: bool = false,
    show_desktop: bool = false,
    layouts: bool = false,
    scroll: bool = false,
    mode: config.LayoutMode = .tile,
    islands: bool = false,
    dock: bool = false,
};

/// The menu keeps the submenu by reference, so its storage is here.
var mode_entries: [modes.len]Entry = undefined;
var owner: *Shell = undefined;
/// True when the open menu is the menu of the Dock.
var dock_menu = false;

const List = struct {
    items: [12]Entry = undefined,
    n: usize = 0,

    fn add(l: *List, e: Entry) void {
        l.items[l.n] = e;
        l.n += 1;
    }
};

fn fill(f: Features) List {
    var l: List = .{};
    if (f.taskmgr) l.add(.{
        .id = id_taskmgr,
        .label = i18n.t("surfaces.common.task_manager"),
        .icon = .cpu,
    });
    if (f.show_desktop) l.add(.{
        .id = id_desktop,
        .label = i18n.t("surfaces.bar_menu.show_desktop"),
        .icon = .monitor,
    });
    if (f.layouts) {
        const labels = [modes.len][]const u8{
            i18n.t("surfaces.layout.tiling"),
            i18n.t("surfaces.layout.floating"),
            i18n.t("surfaces.layout.scrolling"),
        };
        const icons = [modes.len]@import("../ui/ui.zig").Icon{
            .tiling, .layout_float, .layout_scroll,
        };
        for (&mode_entries, modes, labels, icons, 0..) |*e, m, label, icon, i| e.* = .{
            .id = id_mode + @as(u32, @intCast(i)),
            .label = label,
            .icon = icon,
            .checked = f.mode == m,
        };
        l.add(.{
            .label = i18n.t("surfaces.layout.title"),
            .icon = .tiling,
            .kind = .submenu,
            // The scrolling layout is the last one.
            .children = mode_entries[0 .. modes.len - @intFromBool(!f.scroll)],
        });
    }
    if (l.n > 0) l.add(.{ .kind = .separator });
    if (!f.dock) l.add(.{
        .id = id_islands,
        .label = i18n.t("surfaces.bar_menu.islands"),
        .icon = .grid,
        .checked = f.islands,
    });
    l.add(.{
        .id = id_edit,
        .label = if (f.dock)
            i18n.t("surfaces.desktop.edit")
        else
            i18n.t("surfaces.bar_menu.edit"),
        .icon = .sparkle,
    });
    l.add(.{ .kind = .separator });
    l.add(.{
        .id = if (f.dock) id_dock else id_bar,
        .label = if (f.dock)
            i18n.t("surfaces.bar_menu.dock_settings")
        else
            i18n.t("surfaces.bar_menu.bar_settings"),
        .icon = .sliders,
    });
    l.add(.{
        .id = id_settings,
        .label = i18n.t("surfaces.common.calico_settings"),
        .icon = .settings,
    });
    return l;
}

/// The top left corner of a menu of height `h`: at the pointer along the
/// edge, and beside the bar so that the menu does not cover it. `reach` is
/// the distance from the screen edge to the far side of the bar. The menu
/// itself keeps the corner on the screen.
fn corner(edge: config.BarPosition, at: [2]f32, reach: f32, h: f32, out: [2]f32) [2]f32 {
    return switch (edge) {
        .top => .{ at[0], reach + gap },
        .bottom => .{ at[0], out[1] - reach - gap - h },
        .left => .{ reach + gap, at[1] },
        .right => .{ out[0] - reach - gap - menu_mod.width, at[1] },
    };
}

/// True when the driver of the session can show the desktop.
fn canShowDesktop(sh: *const Shell) bool {
    switch (sh.comp.driver) {
        inline else => |*d| {
            const D = @TypeOf(d.*);
            return D != void and @hasDecl(D, "showDesktop");
        },
    }
}

fn show(sh: *Shell, o: *Output, edge: config.BarPosition, at: [2]f32, reach: f32, dock: bool) void {
    sh.popup.close();
    sh.traymenu.close();
    sh.ws_hover.close();
    owner = sh;
    dock_menu = dock;
    const caps = comp_mod.caps(sh.comp.driver);
    const list = fill(.{
        .taskmgr = taskmgr.available(),
        .show_desktop = o.bar != null and canShowDesktop(sh),
        .layouts = caps.layouts,
        .scroll = caps.layout_scroll,
        .mode = sh.layout_mode,
        .islands = sh.config.current.barIslands(),
        .dock = dock,
    });
    const entries = list.items[0..list.n];
    const out = o.logicalSize(sh);
    const pos = corner(edge, at, reach, menu_mod.panelHeight(entries), out);
    // The output is the context: a change of the settings can make a new bar
    // while the menu is open.
    sh.context_menu.open(o, pos, out, entries, o, onSelect);
}

/// True for an item with no right-click action of its own. A right click on it
/// opens the menu of the bar: full islands have almost no empty part.
pub fn opensOn(item: anytype) bool {
    return switch (item) {
        .launcher, .clock, .weather, .battery, .resources => true,
        .network, .power, .media, .show_desktop => true,
        else => false,
    };
}

/// Open the menu of the bar. `at` is the pointer in the bar surface.
pub fn openBar(b: *bar_mod.Bar, at: [2]f32) void {
    const edge = bar_dock.edge(b.shell);
    const reach = if (bar_mod.isVertical(edge)) b.surface.width else bar_dock.farSide(b);
    show(b.shell, b.output, edge, at, @floatFromInt(reach), false);
}

/// Open the menu of the Dock. `at` is the pointer in the Dock surface.
pub fn openDock(d: *dock_mod.Dock, at: [2]f32) void {
    const out = d.output.logicalSize(d.shell);
    const r = d.screenRect(out[0], out[1]);
    // The Dock surface is in the middle of its edge.
    const p: [2]f32 = .{ r.x + at[0] - d.rect.x, r.y + at[1] - d.rect.y };
    const edge: config.BarPosition, const reach: f32 = switch (d.position) {
        .top => .{ .top, r.y + r.h },
        .bottom => .{ .bottom, out[1] - r.y },
        .left => .{ .left, r.x + r.w },
        .right => .{ .right, out[0] - r.x },
    };
    show(d.shell, d.output, edge, p, reach, true);
}

fn onSelect(context: *anyopaque, id: u32) void {
    const o: *Output = @ptrCast(@alignCast(context));
    const sh = owner;
    switch (id) {
        id_taskmgr => _ = taskmgr.open(sh, o),
        id_desktop => if (o.bar) |b| bar_mod.toggleShowDesktop(b),
        id_islands => {
            const on = sh.config.current.barIslands();
            sh.config.setKey("bar", "islands", if (on) "false" else "true");
        },
        id_edit => {
            sh.edit_mode.open(o);
            if (dock_menu or !sh.edit_mode.isOpen()) return;
            sh.edit_mode.popover = .bar;
        },
        id_bar => _ = live_config.openSettingsPage("bar"),
        id_dock => _ = live_config.openSettingsPage("dock"),
        id_settings => _ = live_config.openSettings(),
        id_mode...id_mode + modes.len - 1 => sh.setLayoutMode(modes[id - id_mode], true),
        else => {},
    }
}

fn has(l: *const List, id: u32) bool {
    for (l.items[0..l.n]) |e| if (e.kind == .item and e.id == id) return true;
    return false;
}

test "a missing feature has no entry" {
    const expect = std.testing.expect;
    const none = fill(.{});
    try expect(!has(&none, id_taskmgr) and !has(&none, id_desktop));
    // No separator at the start.
    try expect(none.items[0].kind == .item);
    try expect(has(&none, id_islands) and has(&none, id_bar) and has(&none, id_settings));

    const all = fill(.{ .taskmgr = true, .show_desktop = true, .layouts = true, .mode = .float });
    try expect(all.items[0].id == id_taskmgr and has(&all, id_desktop));
    try expect(all.items[2].kind == .submenu and all.items[2].children.len == 2);
    try expect(all.items[2].children[1].checked and !all.items[2].children[0].checked);
    const scroll = fill(.{ .layouts = true, .scroll = true });
    try expect(scroll.items[0].children.len == 3);

    const dock = fill(.{ .taskmgr = true, .dock = true });
    try expect(has(&dock, id_dock) and !has(&dock, id_bar) and !has(&dock, id_islands));
}

test "items with a right-click action keep it" {
    const expect = std.testing.expect;
    try expect(opensOn(bar_mod.Id.weather) and opensOn(config.AppletKind.clock));
    try expect(!opensOn(bar_mod.Id.volume) and !opensOn(config.AppletKind.tiling));
    try expect(!opensOn(config.AppletKind.plugin));
}

test "the menu opens beside the bar at each edge" {
    const eq = std.testing.expectEqual;
    const out: [2]f32 = .{ 1920, 1080 };
    const at: [2]f32 = .{ 300, 200 };
    try eq([2]f32{ 300, 44 }, corner(.top, at, 40, 250, out));
    try eq([2]f32{ 300, 1080 - 44 - 250 }, corner(.bottom, at, 40, 250, out));
    try eq([2]f32{ 44, 200 }, corner(.left, at, 40, 250, out));
    try eq([2]f32{ 1920 - 44 - menu_mod.width, 200 }, corner(.right, at, 40, 250, out));
}
