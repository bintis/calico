// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The main capsule in the Dock, when the islands of the bar are beside the
//! Dock (bar_dock.zig). It comes after the launcher button.
//! - It shows the live items of [bar] capsule_*: the application with the
//!   focus, the music and the weather. The clock is in the panel at the right.
//! - Each item has two lines: the application name above the window title, the
//!   song above the artist. An item with a title has a fixed width, so the
//!   Dock icons keep their places when the title changes.
//! - A click opens the center popup at the page of the item.
const std = @import("std");
const config = @import("../core/config.zig");
const zui = @import("zui");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const bar_beside = @import("bar_beside.zig");
const bar_capsule = @import("bar_capsule.zig");
const bar_dock = @import("bar_dock.zig");
const dock_mod = @import("dock.zig");
const weather = @import("bar_weather.zig");

const Dock = dock_mod.Dock;
const Item = config.CapsuleItem;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// The gap between two items, and between the icon and the text.
const item_gap: f32 = 14;
const icon_gap: f32 = 10;
/// More room than all the items need: each item keeps its place.
const room: f32 = 2000;

const Cell = struct {
    kind: Item,
    icon: ?ui_mod.Icon,
    icon_col: zui.Color,
    /// The icon of the application. It replaces `icon`.
    app_icon: []const u8,
    head: []const u8,
    note: []const u8,
    /// The width of the text.
    w: f32,
};

/// The items of one build. The texts are valid in that build only.
pub const Content = struct { cells: [4]Cell = undefined, n: usize = 0 };

pub const State = struct {
    /// The length with all the text. 0: no live item.
    want: f32 = 0,
    /// The length in this build (dock_layout.capsuleLen).
    len: f32 = 0,
    parts: [4]Part = undefined,
    part_n: usize = 0,
    /// The hash of the window title that the last build showed. 0: no window.
    title: u64 = 0,
    /// The press closed the center popup. Its release must not open it again.
    closed: bool = false,

    const Part = struct { kind: Item, x1: f32 };

    fn add(st: *State, kind: Item, x1: f32) void {
        st.parts[st.part_n] = .{ .kind = kind, .x1 = x1 };
        st.part_n += 1;
    }

    /// The item at `x` (Dock coordinates).
    fn at(st: *const State, x: f32) Item {
        for (st.parts[0..st.part_n]) |p| if (x < p.x1) return p.kind;
        return if (st.part_n > 0) st.parts[st.part_n - 1].kind else .clock;
    }
};

/// Read the live items and their length.
pub fn collect(ui: *Ui, d: *Dock) Content {
    var out: Content = .{};
    const st = &d.capsule;
    const before = st.want;
    st.want = 0;
    st.title = 0;
    const sh = d.shell;
    if (!bar_dock.active(sh)) return out;
    const b = d.output.bar orelse return out;
    const cfg = &sh.config.current;
    const m: bar_beside.Metrics = .of(&cfg.dock);
    var slots: [4]bar_capsule.CapsuleSlot = undefined;
    const n = bar_capsule.buildCapsuleSlots(ui, b, "", room, &slots);
    for (slots[0..n]) |s| {
        var cell: Cell = .{
            .kind = s.kind,
            .icon = s.icon,
            .icon_col = s.icon_col,
            .app_icon = s.app_icon,
            .head = s.text,
            .note = "",
            .w = 3 * m.icon,
        };
        switch (s.kind) {
            .clock => continue,
            .music => cell.note = sh.media.artistText(),
            .window => {
                const cl = bar_capsule.windowOn(sh.comp.snapshot, b.output.nameText()) orelse continue;
                st.title = bar_capsule.hashOf(cl.title);
                const name = bar_capsule.appName(sh, cl);
                if (name.len > 0) {
                    cell.head = name;
                    cell.note = s.text;
                }
            },
            .weather => {
                cell.note = weather.note();
                const tw = @max(ui.textWidth(cell.head, m.t1, .bold), ui.textWidth(cell.note, m.t2, .medium));
                cell.w = std.math.clamp(@ceil(tw) + 2, 48, 3 * m.icon);
            },
        }
        if (std.mem.eql(u8, cell.head, cell.note)) cell.note = "";
        if (out.n > 0) st.want += item_gap;
        st.want += iconSize(m.icon) + icon_gap + cell.w;
        out.cells[out.n] = cell;
        out.n += 1;
    }
    if (out.n > 0) {
        st.want += 2 * dock_mod.plateInset(cfg);
    } else if (d.genie_hold) {
        // The genie effect goes to an icon: the icons keep their places until it ends.
        st.want = before;
    }
    return out;
}

fn iconSize(icon: f32) f32 {
    return @round(0.58 * icon);
}

fn drawIcon(ui: *Ui, d: *Dock, cell: Cell, r: Rect) void {
    if (cell.app_icon.len > 0)
        d.shell.icons.draw(ui, cell.app_icon, r, cell.head)
    else if (cell.icon) |ic|
        ui.icon(ui_mod.centered(r, @round(0.8 * r.w), @round(0.8 * r.h)), ic, cell.icon_col);
}

/// Draw the capsule in `r`, the cell of the Dock item with the hit id `id`.
pub fn draw(ui: *Ui, d: *Dock, content: *const Content, r: Rect, id: u32) void {
    const cfg = &d.shell.config.current;
    const m: bar_beside.Metrics = .of(&cfg.dock);
    const rad = dock_mod.plateRadius(cfg);
    const st = &d.capsule;
    st.part_n = 0;
    _ = ui.button(id, r, rad);
    if (popupHere(d, r)) ui.box(0, r, rad, theme.hover);
    if (content.n == 0) return;

    const g = iconSize(m.icon);
    // A long Dock: the icon of the first item only.
    if (r.w <= r.h) {
        st.add(content.cells[0].kind, r.x + r.w);
        return drawIcon(ui, d, content.cells[0], ui_mod.centered(r, g, g));
    }
    const l1 = @round(m.t1 * 1.25);
    const l2 = @round(m.t2 * 1.3);
    var x = r.x + dock_mod.plateInset(cfg);
    for (content.cells[0..content.n]) |cell| {
        drawIcon(ui, d, cell, .{ .x = x, .y = r.y + @round((r.h - g) / 2), .w = g, .h = g });
        x += g + icon_gap;
        const two = cell.note.len > 0;
        const y = r.y + @round((r.h - l1 - if (two) l2 else 0) / 2);
        const hr: Rect = .{ .x = x, .y = y, .w = cell.w, .h = l1 };
        ui.fitted(hr, cell.head, m.t1, theme.text_primary, .bold, .start);
        const nr: Rect = .{ .x = x, .y = y + l1, .w = cell.w, .h = l2 };
        if (two) ui.fitted(nr, cell.note, m.t2, theme.text_secondary, .medium, .start);
        x += cell.w;
        st.add(cell.kind, x + item_gap / 2);
        x += item_gap;
    }
}

/// `r` of the Dock surface in the coordinates of the output.
fn onOutput(d: *const Dock, r: Rect) Rect {
    const out = d.output.logicalSize(d.shell);
    const body = d.screenRect(out[0], out[1]);
    return .{ .x = body.x - d.rect.x + r.x, .y = body.y - d.rect.y + r.y, .w = r.w, .h = r.h };
}

/// The center popup is open at the capsule.
fn popupHere(d: *const Dock, r: Rect) bool {
    const p = &d.shell.popup;
    if (p.openPage() != .center or p.output != d.output) return false;
    const o = onOutput(d, r);
    return p.anchor_x >= o.x and p.anchor_x < o.x + o.w;
}

/// The compositor closes the popup at a press on the Dock, before the release.
pub fn press(d: *Dock) void {
    d.capsule.closed = d.shell.popup.justClosed(.center, d.output);
}

/// A click on the capsule in `r`, at `x`. The second click closes the popup.
pub fn click(d: *Dock, r: Rect, x: f32) void {
    const b = d.output.bar orelse return;
    if (d.capsule.closed) {
        d.capsule.closed = false;
        return;
    }
    bar_capsule.open(b, d.capsule.at(x), onOutput(d, r));
}

/// Music, the weather, a popup or the configuration changed. A hidden Dock
/// reads the values when it shows again.
pub fn changed(d: *Dock) void {
    if (!d.hidden and bar_dock.active(d.shell)) d.surface.invalidate();
}

/// A window has a new title. Draw the Dock again only when it shows the title.
pub fn titleChanged(d: *Dock) void {
    if (d.hidden or d.capsule.title == 0) return;
    const cl = d.shell.comp.snapshot.activeClient() orelse return;
    if (bar_capsule.hashOf(cl.title) != d.capsule.title) d.surface.invalidate();
}

test "a click finds the item under the pointer" {
    const eq = std.testing.expectEqual;
    var st: State = .{};
    try eq(Item.clock, st.at(10));
    st.add(.music, 100);
    st.add(.window, 200);
    try eq(Item.music, st.at(99));
    try eq(Item.window, st.at(100));
    try eq(Item.window, st.at(230));
}
