// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The second row of the Dock ([dock] collapse_apps). The row works only when the
//! islands of the bar are beside the Dock (bar_dock.zig).
//! - The body holds only the launcher button and the main capsule. The body then has a
//!   fixed length, so the capsule stays near the screen center and the islands stay.
//! - A pointer on the Dock moves the row out of the body. The row holds the
//!   applications, one separator, and the minimized windows.
//! - The row goes back into the body when the pointer leaves the body and the row.
//! The row has the look of the body. It does not change the length of the body.
const std = @import("std");
const ui_mod = @import("../ui/ui.zig");
const bar_dock = @import("bar_dock.zig");
const dock_mod = @import("dock.zig");
const dock_capsule = @import("dock_capsule.zig");

const Dock = dock_mod.Dock;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Sizes = [dock_mod.max_items]f32;

/// The space between the body and the row.
pub const space: f32 = 8;
/// The time constant of the motion of the row, in ms.
const tau_ms: f32 = 50;
/// The part of the distance to the body that the row moves. The row also fades.
const travel: f32 = 0.6;
const row_tag = ui_mod.tag("dock.row", 0);

pub const State = struct {
    /// The applications are in the row in this build.
    on: bool = false,
    /// The extra thickness of the surface for the row.
    room: f32 = 0,
    /// How far the row is out: 0 (in the body) to 100 (at its place).
    t: f32 = 0,
    ease_ns: u64 = 0,
    /// The row glass at its place, in surface coordinates. Zero width: no row.
    rect: Rect = .{},
};

/// True when the configuration puts the applications in the row.
pub fn on(d: *const Dock) bool {
    const sh = d.shell;
    const horizontal = d.position == .bottom or d.position == .top;
    return sh.config.current.dock.collapse_apps and horizontal and bar_dock.active(sh);
}

/// The extra thickness of the surface: the row and the space before it.
pub fn room(d: *const Dock) f32 {
    return if (on(d)) lift(d.g.height) else 0;
}

/// The distance from the body to the row across the screen edge.
pub fn lift(height: f32) f32 {
    return height + space;
}

/// The extra distance of a popup from the screen edge while the row is out.
pub fn reach(d: *const Dock) f32 {
    return if (d.row.t > 0) lift(d.g.height) else 0;
}

/// The length of the row with no large icon. 0: no row.
pub fn length(d: *const Dock) f32 {
    if (!d.row.on or d.item_n <= d.body_n) return 0;
    return d.groupLength(d.body_n, d.item_n);
}

/// The row is out while the pointer is on the Dock. It also stays out while a menu,
/// a window preview or the Genie effect uses one of its icons.
fn wanted(d: *const Dock) bool {
    if (length(d) == 0 or d.hidden) return false;
    const sh = d.shell;
    const menu = sh.context_menu.isOpen() and sh.context_menu.output == d.output;
    const preview = sh.preview.holdsDock(d.output) and sh.preview.target.from == .dock;
    return d.inside or d.genie_hold or menu or preview;
}

/// Place the row for this build and move it one step. Fill `sizes` for its items.
pub fn update(d: *Dock, ui: *Ui, sizes: *Sizes) void {
    const len = length(d);
    if (len == 0) {
        d.row.t = 0;
        d.row.rect = .{};
        return;
    }
    const axis0 = (ui.width - len) / 2;
    const extra = d.growSizes(sizes, d.body_n, d.item_n, axis0, true);
    d.row.rect = place(d.rect, axis0 - extra / 2, len + extra, d.position == .top);
    const want: f32 = if (wanted(d)) 100 else 0;
    if (!ui_mod.animOn()) {
        d.row.t = want;
        return;
    }
    const dt = ui_mod.frameMs(ui.now_ns, &d.row.ease_ns);
    d.row.t = ui_mod.approach(d.row.t, want, dt, tau_ms);
    if (d.row.t != want) ui.retry = true;
}

/// The row glass for the body glass `body`. The row starts at `start` and is `len`
/// long. It has the height of the body, on the side away from the screen edge.
pub fn place(body: Rect, start: f32, len: f32, top: bool) Rect {
    const y = if (top) body.y + body.h + space else body.y - space - body.h;
    return .{ .x = start, .y = y, .w = len, .h = body.h };
}

/// The shift of the row toward the body when the row is the part `k` out.
pub fn offset(k: f32, height: f32, top: bool) f32 {
    const s = (1 - std.math.clamp(k, 0, 1)) * lift(height) * travel;
    return if (top) -s else s;
}

/// The input region of the row, of the space to the body, and of the large icons on
/// the far side. Null: the row is in the body.
pub fn input(d: *const Dock) ?Rect {
    if (d.row.t <= 0 or d.hidden) return null;
    return cover(d.row.rect, d.rect, d.g.icon_max - d.g.icon);
}

/// A rect from the far side of `row` (with `grow` more for the large icons) to `body`.
pub fn cover(row: Rect, body: Rect, grow: f32) ?Rect {
    if (row.w <= 0) return null;
    if (row.y < body.y) {
        const y = @max(0, row.y - grow);
        return .{ .x = row.x, .y = y, .w = row.w, .h = body.y - y };
    }
    const y = body.y + body.h;
    return .{ .x = row.x, .y = y, .w = row.w, .h = row.y + row.h + grow - y };
}

/// True when the pointer at `p` is on the row side of the body.
pub fn onRow(d: *const Dock, p: [2]f32) bool {
    return if (d.position == .top) p[1] > d.rect.y + d.rect.h else p[1] < d.rect.y;
}

/// Draw the row in the group of the Dock. The row moves out of the body and fades in.
pub fn draw(d: *Dock, ui: *Ui, sizes: *const Sizes, capsule: *const dock_capsule.Content) void {
    const r = d.row.rect;
    const k = d.row.t / 100;
    if (k <= 0 or r.w <= 0) return;
    const top = d.position == .top;
    ui.push(row_tag, .{ .transform = .{ 1, 0, 0, 1, 0, offset(k, r.h, top) }, .alpha = k });
    defer ui.pop();
    // The blur does not fade, so it comes only with the row at its place.
    const blur_on = ui.blur_on;
    defer ui.blur_on = blur_on;
    if (k < 1) ui.blur_on = false;
    dock_mod.drawBody(ui, r, &d.shell.config.current);
    ui.hit(r, 0xfe);
    var centers: Sizes = undefined;
    const run: dock_mod.Run = .{
        .glass = r,
        .lo = d.body_n,
        .hi = d.item_n,
        .start = r.x + d.endRoom(),
        .sizes = sizes,
        .centers = &centers,
        .capsule = capsule,
    };
    dock_mod.drawItems(d, ui, run);
    if (d.hovered) |i| if (i >= d.body_n and k == 1) dock_mod.drawTip(d, ui, run, i);
}

test "the row is beyond the body, on the side away from the screen edge" {
    const eq = std.testing.expectEqual;
    const body: Rect = .{ .x = 700, .y = 100, .w = 520, .h = 68 };
    const low = place(body, 600, 720, false);
    try eq(@as(f32, 100 - space - 68), low.y);
    try eq(@as(f32, 720), low.w);
    try eq(@as(f32, 68), low.h);
    const high = place(body, 600, 720, true);
    try eq(@as(f32, 100 + 68 + space), high.y);
}

test "the row moves toward its place and the input covers the space to the body" {
    const eq = std.testing.expectEqual;
    try eq(@as(f32, 0), offset(1, 68, false));
    try eq(lift(68) * travel, offset(0, 68, false));
    try eq(-lift(68) * travel, offset(0, 68, true));
    const body: Rect = .{ .x = 700, .y = 100, .w = 520, .h = 68 };
    const low = cover(place(body, 600, 720, false), body, 20).?;
    try eq(@as(f32, 100 - space - 68 - 20), low.y);
    try eq(body.y, low.y + low.h);
    const high = cover(place(body, 600, 720, true), body, 20).?;
    try eq(body.y + body.h, high.y);
    try eq(@as(f32, 68 + space + 20), high.h);
    try std.testing.expect(cover(.{}, body, 20) == null);
}
