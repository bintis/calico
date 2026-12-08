// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The right-click menu of a workspace item in the bar: rename, layout
//! and close. Also the access to the workspace names of the shell.
const std = @import("std");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const ws_names = @import("../core/ws_names.zig");
const comp_mod = @import("../compositor/api.zig");
const ws_reserve = @import("../services/ws_reserve.zig");
const menu_mod = @import("menu.zig");
const ws_page = @import("ws_page.zig");
const bar_mod = @import("bar.zig");
const bar_dock = @import("bar_dock.zig");
const Shell = @import("../shell.zig").Shell;
const Bar = bar_mod.Bar;

const id_rename: u32 = 1;
const id_close: u32 = 2;
/// + 0: follow the default, + 1: tile, + 2: scroll, + 3: float.
const id_mode: u32 = 10;
const modes = [_]?config.LayoutMode{ null, .tile, .scroll, .float };

/// The workspace of the open menu. The menu keeps the entries by
/// reference, so their storage is here.
var target: i64 = 0;
var mode_entries: [4]menu_mod.Entry = undefined;
var entries: [4]menu_mod.Entry = undefined;

/// The name of the workspace id: the name from the user, else the name
/// from the plugin that reserves the workspace. Empty when it has no name.
pub fn nameOf(sh: *const Shell, id: i64) []const u8 {
    const own = ws_names.get(sh.config.current.tiling.workspace_names.slice(), id);
    if (own.len > 0) return own;
    return if (ws_reserve.of(sh, id)) |r| r.name else "";
}

/// Gives the workspace id a name and saves it. An empty name removes it.
pub fn setName(sh: *Shell, id: i64, raw: []const u8) void {
    const names = &sh.config.current.tiling.workspace_names;
    var text: [ws_names.max_text]u8 = undefined;
    const next = ws_names.set(&text, names.slice(), id, raw);
    if (std.mem.eql(u8, next, names.slice())) return;
    var lit: [ws_names.max_text + 2]u8 = undefined;
    const quoted = std.fmt.bufPrint(&lit, "\"{s}\"", .{next}) catch return;
    names.set(next);
    _ = sh.config.save("tiling", "workspace_names", quoted);
    sh.invalidateBars();
}

/// Opens the menu of the workspace ws_id. at is the pointer position in
/// the bar surface.
pub fn open(b: *Bar, ws_id: i64, at: [2]f32) void {
    if (ws_id < 1 or ws_id > ws_names.max_ws) return;
    const sh = b.shell;
    sh.popup.close();
    sh.traymenu.close();
    sh.ws_hover.close();
    target = ws_id;

    const own = sh.ws_modes[@intCast(ws_id - 1)];
    const mode_keys = [_][]const u8{
        i18n.t("surfaces.ws.follow_default"),
        i18n.t("surfaces.layout.tiling"),
        i18n.t("surfaces.layout.scrolling"),
        i18n.t("surfaces.layout.floating"),
    };
    for (&mode_entries, modes, mode_keys, 0..) |*e, m, label, i| {
        e.* = .{ .id = id_mode + @as(u32, @intCast(i)), .label = label, .checked = own == m };
    }
    const windows = if (sh.comp.snapshot.workspace(ws_id)) |w| w.windows else 0;
    entries = .{
        .{ .id = id_rename, .label = i18n.t("surfaces.ws.rename"), .icon = .sliders },
        .{
            .label = i18n.t("surfaces.ws.layout"),
            .icon = .tiling,
            .kind = .submenu,
            .children = &mode_entries,
        },
        .{ .kind = .separator },
        .{
            .id = id_close,
            .label = i18n.t("surfaces.ws.close"),
            .icon = .close,
            .danger = true,
            // The windows of a reserved workspace cannot leave it.
            .enabled = windows > 0 and ws_reserve.of(sh, ws_id) == null,
        },
    };

    const out_sz = b.output.logicalSize(sh);
    const bar_h: f32 = @floatFromInt(bar_dock.farSide(b));
    const menu_at: [2]f32 = if (bar_dock.edge(sh) == .bottom)
        .{ at[0], @max(4, out_sz[1] - bar_h - 170) }
    else
        .{ at[0], bar_h + 4 };
    sh.context_menu.open(b.output, menu_at, out_sz, &entries, b, onSelect);
}

fn onSelect(context: *anyopaque, id: u32) void {
    const b: *Bar = @ptrCast(@alignCast(context));
    const sh = b.shell;
    switch (id) {
        id_rename => ws_page.open(sh, b, target),
        id_close => sh.comp.call(
            .closeWorkspace,
            .{ target, closeTarget(sh.comp.snapshot, target) },
        ),
        id_mode...id_mode + 3 => sh.setWorkspaceMode(target, modes[id - id_mode], true),
        else => {},
    }
}

/// The workspace that gets the windows of the closed workspace id: the
/// nearest workspace on the same monitor (the lower number when two are
/// equally near). Without another workspace: the number before id.
pub fn closeTarget(snap: comp_mod.Snapshot, id: i64) i64 {
    const mon = if (snap.workspace(id)) |w| w.monitor else "";
    var best: i64 = 0;
    for (snap.workspaces) |w| {
        if (w.id < 1 or w.id > ws_names.max_ws or w.id == id) continue;
        if (mon.len > 0 and !std.mem.eql(u8, w.monitor, mon)) continue;
        const d = @abs(w.id - id);
        const best_d = @abs(best - id);
        if (best == 0 or d < best_d or (d == best_d and w.id < best)) best = w.id;
    }
    if (best != 0) return best;
    return if (id > 1) id - 1 else 2;
}

test "closeTarget takes the nearest workspace of the same monitor" {
    const ws = [_]comp_mod.Workspace{
        .{ .id = 1, .monitor = "A" },
        .{ .id = 3, .monitor = "A" },
        .{ .id = 4, .monitor = "B" },
        .{ .id = 5, .monitor = "A" },
        .{ .id = -99, .monitor = "A" },
    };
    const snap: comp_mod.Snapshot = .{ .workspaces = &ws };
    // 1 and 5 are equally near to 3: the lower number.
    try std.testing.expectEqual(@as(i64, 1), closeTarget(snap, 3));
    try std.testing.expectEqual(@as(i64, 3), closeTarget(snap, 5));
    // 4 is the only workspace of its monitor.
    try std.testing.expectEqual(@as(i64, 3), closeTarget(snap, 4));
    const none: comp_mod.Snapshot = .{};
    try std.testing.expectEqual(@as(i64, 2), closeTarget(none, 1));
    try std.testing.expectEqual(@as(i64, 6), closeTarget(none, 7));
}
