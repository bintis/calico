// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The workspace indicator at the start of the Dock body, when the islands of the
//! bar are beside the Dock (bar_dock.zig). It shows the same workspaces as the bar
//! (bar.workspaceIds) with the cells of the islands (bar_beside.wsCellMarks).
//! - Each workspace has a numbered cell. A cell is as high as a Dock icon.
//! - The active workspace of the monitor of the Dock has an accent pill.
//! - A workspace with windows has a dot.
//! - A click on a cell shows its workspace.
//! - A hover on a cell opens the workspace preview of the bar (preview.zig).
const std = @import("std");
const ui_mod = @import("../ui/ui.zig");
const bar_mod = @import("bar.zig");
const bar_beside = @import("bar_beside.zig");
const bar_dock = @import("bar_dock.zig");
const dock_mod = @import("dock.zig");

const Dock = dock_mod.Dock;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// The gap between two cells, as in the islands.
const cell_gap: f32 = 2;
/// The hit id of a cell is this value plus the workspace id. The hit ids of the Dock
/// items are lower.
const hit_base: u32 = 0x200;
/// The largest workspace id with a cell (bar.workspaceIds).
const max_ws: u32 = 16;
const tag_active = ui_mod.tag("dock.ws.active", 0);

pub const State = struct {
    /// The length of the indicator in this build. 0: no indicator.
    len: f32 = 0,
    /// The cell of each workspace in the last build, in Dock coordinates. Width 0: no
    /// cell.
    cells: [max_ws]Rect = @splat(.{}),
};

/// The workspaces with a cell. Empty: no indicator.
fn ids(d: *const Dock, buf: *[max_ws]i64) []const i64 {
    if (!bar_dock.active(d.shell)) return buf[0..0];
    const b = d.output.bar orelse return buf[0..0];
    return bar_mod.workspaceIds(b, buf);
}

/// Measure the indicator. Call this before the Dock collects its items.
pub fn measure(ui: *Ui, d: *Dock) void {
    const m: bar_beside.Metrics = .of(&d.shell.config.current.dock);
    var buf: [max_ws]i64 = undefined;
    var len: f32 = 0;
    for (ids(d, &buf), 0..) |id, k| {
        if (k > 0) len += cell_gap;
        len += bar_beside.wsCellWidth(ui, m, bar_beside.wsText(ui, d.shell, id));
    }
    d.ws.len = len;
}

/// Draw the indicator in `r`, the rectangle of its Dock item.
pub fn draw(ui: *Ui, d: *Dock, r: Rect) void {
    const sh = d.shell;
    const cfg = &sh.config.current;
    const m: bar_beside.Metrics = .of(&cfg.dock);
    const rad = dock_mod.plateRadius(cfg);
    const snap = sh.comp.snapshot;
    const mon = snap.monitor(d.output.nameText());
    const active: i64 = if (mon) |v| v.activeWorkspace.id else 1;
    d.ws.cells = @splat(.{});
    var buf: [max_ws]i64 = undefined;
    var x = r.x;
    for (ids(d, &buf)) |id| {
        const t = bar_beside.wsText(ui, sh, id);
        const w = bar_beside.wsCellWidth(ui, m, t);
        defer x += w + cell_gap;
        const cell: Rect = .{ .x = x, .y = r.y, .w = w, .h = r.h };
        d.ws.cells[@intCast(id - 1)] = cell;
        const hid = hit_base + @as(u32, @intCast(id));
        // A narrow cell gets a circle, not a high pill.
        const plate = if (w >= 2 * rad) cell else ui_mod.centered(cell, w, w);
        _ = ui.button(hid, plate, @min(rad, plate.h / 2));
        ui.hit(cell, hid);
        const on = id == active;
        const occupied = bar_beside.wsOccupied(snap, id);
        const color = bar_beside.wsCellMarks(ui, m, cell, .{ r.x, r.y }, tag_active, on, occupied);
        ui.label(cell, t, m.t1, color, if (on) .bold else .medium, .center);
    }
}

/// The workspace of the cell with the hit id `id`. Null: the id is not a cell.
pub fn workspaceOf(id: u32) ?u32 {
    if (id <= hit_base or id > hit_base + max_ws) return null;
    return id - hit_base;
}

test "the hit id of a cell gives its workspace" {
    const eq = std.testing.expectEqual;
    try eq(@as(?u32, null), workspaceOf(hit_base));
    try eq(@as(?u32, 1), workspaceOf(hit_base + 1));
    try eq(@as(?u32, 16), workspaceOf(hit_base + 16));
    try eq(@as(?u32, null), workspaceOf(hit_base + 17));
    // The hit ids of the Dock items are not cells.
    try eq(@as(?u32, null), workspaceOf(0x100 + dock_mod.max_items - 1));
}
