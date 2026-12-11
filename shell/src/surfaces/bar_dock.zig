// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The bar beside the Dock: the default of the islands (`[bar] beside_dock`). The
//! applets of the bar sit in panels at the two ends of the screen edge, and the Dock is
//! at the center between them: the left zone at the left, the other zones at the right.
//! A panel has the height and the look of the Dock body (bar_beside.zig). The bar surface
//! is a strip at the edge of the Dock. A Dock that never hides reserves this edge, as a
//! taskbar does. The panels hide and show with the Dock.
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
/// makes Docks (a command-line option can stop them). Without a Dock that has free
/// sides the bar stays at its own edge (Config.barBeside).
pub fn on(cfg: *const Config, docks: bool) bool {
    return docks and cfg.barBeside();
}

/// True when the Dock and the islands keep windows away from their screen edge.
pub fn reserves(sh: *const Shell) bool {
    return place(&sh.config.current, sh.options.dock).reserve > 0;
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
    /// The exclusive zone of the strip. 0: the Dock can hide.
    reserve: u32 = 0,
};

pub fn place(cfg: *const Config, docks: bool) Place {
    if (!on(cfg, docks)) return .{ .edge = cfg.bar.position };
    const reach = dock_mod.reach(&cfg.dock);
    return .{
        .edge = if (cfg.dock.position == .top) .top else .bottom,
        .band = dock_mod.bandThickness(&cfg.dock),
        .reach = reach,
        .reserve = if (cfg.dock.hideMode(true) == .never) reach else 0,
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

/// The room at the two sides of the Dock. The panels of a side start at the outer end:
/// `left_lo` and `right_hi`. They must not pass `left_hi` and `right_lo`.
pub const Sides = struct {
    left_lo: f32,
    left_hi: f32,
    right_lo: f32,
    right_hi: f32,

    pub fn span(s: Sides, right: bool) f32 {
        return @max(0, if (right) s.right_hi - s.right_lo else s.left_hi - s.left_lo);
    }
};

/// `width`: the width of the bar surface. `margin`: the space at the two screen ends.
pub fn sides(width: f32, margin: f32, s: Slot) Sides {
    return .{
        .left_lo = margin,
        .left_hi = @round(s.x - dock_gap),
        .right_lo = @round(s.x + s.w + dock_gap),
        .right_hi = width - margin,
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
    // The blur regions do not move with the group.
    if (hide) ui.blur_on = false;
    // Without animations a group cannot move. The islands are drawn or not drawn.
    if (!ui_mod.animOn()) return if (hide) .none else .plain;
    const was = b.beside_off;
    b.beside_motion = .{
        .was = was,
        .hide = hide,
        .reopened = reopened,
        // A new motion: each panel starts it again.
        .seen = if (hide != was or reopened) 0 else b.beside_motion.seen,
    };
    b.beside_off = hide;
    ui.push(tag_row, .{});
    return .group;
}

/// The slide of the panels in one build (begin).
pub const Motion = struct {
    was: bool = false,
    hide: bool = false,
    reopened: bool = false,
    /// A bit for each panel that has its motion: side * 32 + key.
    seen: u64 = 0,
};

/// The time between two panels when they come out or go in.
pub const stagger_ms: f32 = 25;
/// The islands come out this long after the Dock starts.
pub const lead_ms: f32 = 40;

/// The delay of the panel `rank` of `n` (0: next to the Dock). The panels come
/// out from the Dock to the screen ends, and go back in the other order.
pub fn panelDelay(hide: bool, rank: usize, n: usize) f32 {
    const r: f32 = @floatFromInt(if (hide) n -| 1 -| rank else rank);
    return (if (hide) 0 else lead_ms) + stagger_ms * r;
}

/// Start the group of one panel and its slide with the Dock. Pop the group
/// after the panel. `id`: side * 32 + key of the panel.
pub fn slidePanel(ui: *Ui, b: *Bar, id: u6, rank: usize, n: usize) void {
    const t = ui_mod.tag("bar.panel", id);
    ui.push(t, .{});
    const d = b.output.dock orelse return;
    const m = &b.beside_motion;
    const bit = @as(u64, 1) << id;
    if (m.seen & bit != 0) return;
    m.seen |= bit;
    var springs = dock_mod.island_springs;
    springs.delay_ms = panelDelay(m.hide, rank, n);
    // A panel that is new while the islands are hidden starts at the hidden place.
    const fresh = m.hide == m.was and !m.reopened;
    d.slide(b.surface, t, m.was, m.hide, m.reopened or (fresh and m.hide), springs);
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
    // The Desktop Studio keeps the Dock in view: the Dock is an object of the Studio.
    d.hold(sh.edit_mode.dock_hold or (active(sh) and (b.pointer_in or popup)));
}

/// The pointer came to the bar surface or left it.
pub fn pointer(b: *Bar, in: bool) void {
    if (b.pointer_in == in) return;
    b.pointer_in = in;
    syncHold(b);
    b.surface.invalidate();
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

test "the panels come out from the Dock and go back from the screen ends" {
    const eq = std.testing.expectEqual;
    try eq(lead_ms, panelDelay(false, 0, 3));
    try eq(lead_ms + 2 * stagger_ms, panelDelay(false, 2, 3));
    try eq(@as(f32, 0), panelDelay(true, 2, 3));
    try eq(2 * stagger_ms, panelDelay(true, 0, 3));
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

test "the panels are between the screen end and the Dock" {
    const eq = std.testing.expectEqual;
    const z = sides(1920, 8, .{ .x = 700, .w = 520 });
    try eq(@as(f32, 8), z.left_lo);
    try eq(@as(f32, 700 - dock_gap), z.left_hi);
    try eq(@as(f32, 1220 + dock_gap), z.right_lo);
    try eq(@as(f32, 1912), z.right_hi);
    try eq(z.left_hi - z.left_lo, z.span(false));
    try eq(z.right_hi - z.right_lo, z.span(true));
}

test "a side with no room has a span of 0" {
    const z = sides(600, 10, .{ .x = 5, .w = 590 });
    try std.testing.expectEqual(@as(f32, 0), z.span(false));
    try std.testing.expectEqual(@as(f32, 0), z.span(true));
}

test "a Dock that never hides reserves its edge" {
    const eq = std.testing.expectEqual;
    var cfg: Config = .{};
    cfg.bar.islands = true;
    try eq(place(&cfg, true).reach, place(&cfg, true).reserve);
    cfg.dock.autohide = .overlap;
    try eq(@as(u32, 0), place(&cfg, true).reserve);
    cfg.dock.autohide = null;
    cfg.bar.beside_dock = false;
    try eq(@as(u32, 0), place(&cfg, true).reserve);
}
