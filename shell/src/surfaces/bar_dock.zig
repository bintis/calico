// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The bar beside the Dock (`[bar] beside_dock`). The applets of the bar sit in panels at
//! the two sides of the Dock body: the left zone at the left, the other zones at the
//! right. A panel has the height and the look of the Dock body (bar_beside.zig). The bar
//! surface is a strip at the edge of the Dock with no exclusive zone. The panels hide
//! and show with the Dock.
const std = @import("std");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const ui_mod = @import("../ui/ui.zig");
const shell_mod = @import("../shell.zig");
const dock_mod = @import("dock.zig");
const bar_mod = @import("bar.zig");
const Shell = shell_mod.Shell;
const Bar = bar_mod.Bar;
const Ui = ui_mod.Ui;
const Config = config.Config;

/// Space between the Dock body and the nearest panel.
pub const dock_gap: f32 = 10;

/// The group of the islands. The group moves when the Dock hides.
const tag_row = ui_mod.tag("bar.beside", 0);

/// True when this configuration puts the islands beside the Dock. `docks`: the shell
/// makes Docks (a command-line option can stop them). A full-width Dock has no free
/// side, so the bar stays at its own edge.
pub fn on(cfg: *const Config, docks: bool) bool {
    if (!docks or !cfg.bar.beside_dock or !cfg.barIslands()) return false;
    if (!cfg.dock.enabled or cfg.dock.style == .full) return false;
    return cfg.dock.position == .bottom or cfg.dock.position == .top;
}

pub fn active(sh: *const Shell) bool {
    return on(&sh.config.current, sh.options.dock);
}

/// The place of the bar surface. A change of the place needs a new surface.
pub const Place = struct {
    edge: config.BarPosition,
    /// The thickness of the strip beside the Dock. 0: the bar has its own strip.
    band: u32 = 0,
    /// The distance from the screen edge to the far side of the panels. The strip is
    /// thicker than this distance: it has room for the shadow of the panels.
    reach: u32 = 0,
};

pub fn place(cfg: *const Config, docks: bool) Place {
    if (!on(cfg, docks)) return .{ .edge = cfg.bar.position };
    return .{
        .edge = if (cfg.dock.position == .top) .top else .bottom,
        .band = dock_mod.bandThickness(&cfg.dock),
        .reach = dock_mod.reach(&cfg.dock),
    };
}

/// The screen edge of the bar. Beside the Dock: the edge of the Dock.
pub fn edge(sh: *const Shell) config.BarPosition {
    return place(&sh.config.current, sh.options.dock).edge;
}

/// The distance from the screen edge to the far side of the bar. Popups open at this
/// distance. Beside the Dock: the far side of the panels.
pub fn thickness(sh: *const Shell) u32 {
    const p = place(&sh.config.current, sh.options.dock);
    return if (p.band > 0) p.reach else theme.bar_height;
}

/// The distance from the screen edge to the far side of the bar `b`, for the menus and
/// the previews of a bar at the top or the bottom. Beside the Dock the surface is
/// thicker than the panels, so the surface height is not this distance.
pub fn farSide(b: *const Bar) u32 {
    const p = place(&b.shell.config.current, b.shell.options.dock);
    if (p.band > 0) return p.reach;
    return if (b.surface.height > 0) b.surface.height else theme.bar_height;
}

/// The Dock body in the coordinates of the bar surface.
pub const Slot = struct {
    x: f32 = 0,
    w: f32 = 0,
    state: enum { shown, hidden, wait } = .shown,
};

/// `w`, `h`: the size of the bar surface. The bar surface and the Dock surface are at
/// the same edge, so the Dock gives its body for a surface of this size.
pub fn slot(b: *const Bar, w: f32, h: f32) Slot {
    // No Dock on this output: the two sides meet at the center.
    const d = b.output.dock orelse return .{ .x = w / 2 };
    // The Dock has no body before its first build.
    if (d.rect.w <= 0) return .{ .x = w / 2, .state = .wait };
    const r = d.screenRect(w, h);
    return .{ .x = r.x, .w = r.w, .state = if (d.hidden) .hidden else .shown };
}

/// The fixed sizes of a row of panels.
pub const Room = struct {
    /// The width of the bar surface.
    width: f32,
    /// The margin at the two ends of the screen.
    edge: f32,
    /// The gap between two panels.
    gap: f32,
    /// The Show Desktop nub. 0: no nub.
    nub_w: f32 = 0,
    nub: config.EdgeSide = .off,

    fn nubRoom(r: Room, side: config.EdgeSide) f32 {
        return if (r.nub == side and r.nub_w > 0) r.nub_w + r.gap else 0;
    }
};

/// The room at the two sides of the Dock. The panels of a side start at the Dock:
/// `left_hi` and `right_lo`. They must not pass `left_lo` and `right_hi`.
pub const Sides = struct {
    left_lo: f32,
    left_hi: f32,
    right_lo: f32,
    right_hi: f32,

    pub fn span(s: Sides, right: bool) f32 {
        return @max(0, if (right) s.right_hi - s.right_lo else s.left_hi - s.left_lo);
    }
};

pub fn sides(room: Room, s: Slot) Sides {
    return .{
        .left_lo = room.edge + room.nubRoom(.left),
        .left_hi = @round(s.x - dock_gap),
        .right_lo = @round(s.x + s.w + dock_gap),
        .right_hi = room.width - room.edge - room.nubRoom(.right),
    };
}

/// The x of the Show Desktop nub. The nub is at the outer end of the row at its side.
/// `left_end`: the left edge of the last panel at the left. `right_end`: the right edge
/// of the last panel at the right. A side with no panel gives the edge of the Dock gap.
pub fn nubX(room: Room, left_end: f32, right_end: f32) f32 {
    return switch (room.nub) {
        .left => @max(room.edge, left_end - room.gap - room.nub_w),
        .right => @min(right_end + room.gap, room.width - room.edge - room.nub_w),
        .off => 0,
    };
}

/// How one build draws the panels.
pub const Draw = enum { none, plain, group };

/// Start the islands of one build. `.group`: the islands are in a group that moves with
/// the Dock, and `end` closes the group. `.none`: the build draws no island.
pub fn begin(ui: *Ui, b: *Bar, s: Slot) Draw {
    const reopened = b.last_canvas != null and b.last_canvas != ui.canvas;
    b.last_canvas = ui.canvas;
    syncHold(b);
    if (s.state == .wait) return .none;
    const hide = s.state == .hidden;
    // Without animations a group cannot move. The islands are drawn or not drawn.
    if (!ui_mod.animOn()) return if (hide) .none else .plain;
    if (b.output.dock) |d| d.slide(b.surface, tag_row, b.beside_off, hide, reopened);
    b.beside_off = hide;
    ui.push(tag_row, .{});
    return .group;
}

pub fn end(ui: *Ui, how: Draw) void {
    if (how == .group) ui.pop();
}

/// The Dock stays shown while the pointer is on an island, and while a popup of this
/// bar is open.
pub fn syncHold(b: *Bar) void {
    const d = b.output.dock orelse return;
    const sh = b.shell;
    const popup = sh.popup.openPage() != .none and sh.popup.output == b.output;
    d.hold(active(sh) and (b.pointer_in or popup));
}

/// The pointer came to the bar surface or left it.
pub fn pointer(b: *Bar, in: bool) void {
    if (b.pointer_in == in) return;
    b.pointer_in = in;
    syncHold(b);
}

/// The bar goes away. The Dock is free again.
pub fn release(b: *Bar) void {
    if (b.output.dock) |d| d.hold(false);
}

/// The Dock body moved, or the Dock hid or showed. The islands follow.
pub fn dockMoved(sh: *Shell, o: *shell_mod.Output) void {
    if (!active(sh)) return;
    const b = o.bar orelse return;
    b.surface.invalidate();
    sh.redrawSoon();
}

test "beside the Dock needs islands and a Dock at the bottom or the top" {
    const expect = std.testing.expect;
    var cfg: Config = .{};
    cfg.bar.beside_dock = true;
    cfg.bar.islands = true;
    try expect(on(&cfg, true));
    try expect(!on(&cfg, false));
    try expect(place(&cfg, true).edge == .bottom);
    try expect(place(&cfg, true).band > 0);
    cfg.dock.position = .top;
    try expect(place(&cfg, true).edge == .top);

    cfg.dock.position = .left;
    try expect(!on(&cfg, true));
    try expect(place(&cfg, true).edge == cfg.bar.position);
    try expect(place(&cfg, true).band == 0);
    cfg.dock.position = .bottom;

    cfg.dock.style = .full;
    try expect(!on(&cfg, true));
    cfg.dock.style = .glass;
    cfg.dock.enabled = false;
    try expect(!on(&cfg, true));
    cfg.dock.enabled = true;
    cfg.bar.islands = false;
    try expect(!on(&cfg, true));
    cfg.bar.islands = true;
    cfg.bar.beside_dock = false;
    try expect(!on(&cfg, true));
}

test "the strip has room for the shadow, and popups open at the panels" {
    const eq = std.testing.expectEqual;
    var cfg: Config = .{};
    cfg.bar.beside_dock = true;
    cfg.bar.islands = true;
    cfg.dock.icon_size = 52;
    cfg.dock.margin = 8;
    const p = place(&cfg, true);
    // The body is 52 + 16 high, 8 from the edge. The shadow needs 24 more.
    try eq(@as(u32, 8 + 68), p.reach);
    try eq(@as(u32, 8 + 68 + 24), p.band);
}

test "the panels start at the two sides of the Dock" {
    const eq = std.testing.expectEqual;
    const room: Room = .{ .width = 1920, .edge = 10, .gap = 10 };
    const s: Slot = .{ .x = 700, .w = 520 };
    const z = sides(room, s);
    try eq(@as(f32, 700 - dock_gap), z.left_hi);
    try eq(@as(f32, 10), z.left_lo);
    try eq(@as(f32, 1220 + dock_gap), z.right_lo);
    try eq(@as(f32, 1910), z.right_hi);
    try eq(z.left_hi - z.left_lo, z.span(false));
    try eq(z.right_hi - z.right_lo, z.span(true));
}

test "a side with no room has a span of 0" {
    const room: Room = .{ .width = 600, .edge = 10, .gap = 10 };
    const z = sides(room, .{ .x = 5, .w = 590 });
    try std.testing.expectEqual(@as(f32, 0), z.span(false));
    try std.testing.expectEqual(@as(f32, 0), z.span(true));
}

test "the Show Desktop nub is at the outer end of its side" {
    const eq = std.testing.expectEqual;
    const s: Slot = .{ .x = 700, .w = 520 };
    const right: Room = .{ .width = 1920, .edge = 10, .gap = 10, .nub_w = 10, .nub = .right };
    const zr = sides(right, s);
    try eq(@as(f32, 1920 - 10 - 10 - 10), zr.right_hi);
    try eq(@as(f32, 1640), nubX(right, 300, 1630));
    // A row that ends at the limit: the nub stays on the screen.
    try eq(@as(f32, 1900), nubX(right, 300, zr.right_hi));
    const left: Room = .{ .width = 1920, .edge = 10, .gap = 10, .nub_w = 10, .nub = .left };
    const zl = sides(left, s);
    try eq(@as(f32, 30), zl.left_lo);
    try eq(@as(f32, 280), nubX(left, 300, 1630));
    try eq(@as(f32, 10), nubX(left, zl.left_lo, 1630));
}
