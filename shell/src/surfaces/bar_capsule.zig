// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The center capsule of the bar: the music, the focused window, the weather
//! and the clock ([bar] capsule_*).
//! - An item is live when its switch is on and it has data now: music that
//!   plays, a window with the focus on this output, a weather value. The
//!   clock is always live.
//! - smart: the first live item of capsule_order, and the clock. The clock
//!   does not go away when a window has the focus.
//! - combo: all live items.
//! - Both modes show the items in the order of capsule_order, with a dot
//!   between them. With no live item, the capsule shows the clock.
//! - With too little room, the titles become shorter. Then items go away, the
//!   last one first. The clock stays and keeps its full width.
//! - A click opens the center popup at the page of the item.
const std = @import("std");
const zui = @import("zui");
const config = @import("../core/config.zig");
const font_fallback = @import("../core/font_fallback.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const comp_mod = @import("../compositor/api.zig");
const settings = @import("../center/settings.zig");
const bar_mod = @import("bar.zig");
const bar_weather = @import("bar_weather.zig");
const bar_dock = @import("bar_dock.zig");
const Shell = @import("../shell.zig").Shell;

const Bar = bar_mod.Bar;
const Item = config.CapsuleItem;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// The icon square, and its room with the gap to the text.
const icon_size: f32 = 16;
const icon_room: f32 = icon_size + 6;
/// The room of the dot between two items.
const dot_w: f32 = 16;
/// A title with less room than this is not useful.
const title_min: f32 = icon_room + 48;
/// A title that gets shorter by this or less keeps its width. Thus a spinner
/// in the title does not move the bar.
const hold_w: f32 = 8;

pub const CapsuleSlot = struct {
    kind: Item,
    icon: ?ui_mod.Icon = null,
    icon_col: zui.Color = theme.clear,
    /// The icon of the application. It replaces `icon`.
    app_icon: []const u8 = "",
    text: []const u8 = "",
    text_col: zui.Color = theme.clear,
    weight: ui_mod.Weight = .medium,
    max_w: f32 = 220,
    w: f32 = 0,
};

/// What the last build of a bar showed. A bar can have more than one capsule.
pub const State = struct {
    parts: [8]Part = undefined,
    part_n: usize = 0,
    shown: Window = .{},
    /// The window item of the build before this one.
    last: Window = .{},

    const Part = struct { kind: Item, x0: f32, x1: f32 };
    /// The hashes of the address and the title, and the width of the item.
    /// id 0: no window item.
    const Window = struct { id: u64 = 0, title: u64 = 0, w: f32 = 0 };

    /// A new build of the bar starts.
    pub fn begin(st: *State) void {
        st.part_n = 0;
        st.last = st.shown;
        st.shown = .{};
    }

    /// The item `s` is at `x` (bar coordinates).
    pub fn add(st: *State, sh: *const Shell, s: CapsuleSlot, x: f32) void {
        if (st.part_n < st.parts.len) {
            st.parts[st.part_n] = .{ .kind = s.kind, .x0 = x, .x1 = x + s.w };
            st.part_n += 1;
        }
        if (s.kind != .window) return;
        const cl = sh.comp.snapshot.activeClient() orelse return;
        st.shown = .{ .id = hashOf(cl.address), .title = hashOf(cl.title), .w = s.w };
    }

    /// The item at `x`. The space around the items belongs to the clock.
    fn at(st: *const State, x: f32) Item {
        for (st.parts[0..st.part_n]) |p| if (x >= p.x0 and x < p.x1) return p.kind;
        return .clock;
    }
};

pub fn hashOf(text: []const u8) u64 {
    return std.hash.Wyhash.hash(1, text) | 1;
}

/// The items of the capsule, in the order of the config.
fn choose(
    mode: config.CapsuleMode,
    order: [4]Item,
    live: std.EnumSet(Item),
    out: *[4]Item,
) []const Item {
    var n: usize = 0;
    var taken = false;
    for (order) |item| {
        if (!live.contains(item)) continue;
        if (item != .clock and mode == .smart) {
            if (taken) continue;
            taken = true;
        }
        out[n] = item;
        n += 1;
    }
    if (n == 0) {
        out[0] = .clock;
        n = 1;
    }
    return out[0..n];
}

/// The window of the capsule on the output `name`: the window with the focus,
/// when the user can see it on this output.
pub fn windowOn(snap: comp_mod.Snapshot, name: []const u8) ?comp_mod.Client {
    const cl = snap.activeClient() orelse return null;
    if (!cl.mapped or cl.hidden or cl.minimized()) return null;
    const mon = snap.monitor(name) orelse return cl;
    if (cl.monitor != mon.id) return null;
    if (cl.special() and !std.mem.eql(u8, cl.workspace.name, mon.specialWorkspace.name))
        return null;
    return cl;
}

/// The first text that shows something.
fn firstLabel(names: []const []const u8) []const u8 {
    for (names) |n| if (!font_fallback.isBlank(n)) return std.mem.trim(u8, n, " \t\r\n");
    return "";
}

/// The name of the application of a window, or else its class.
pub fn appName(sh: *Shell, cl: comp_mod.Client) []const u8 {
    const class = if (cl.class.len > 0) cl.class else cl.initialClass;
    return firstLabel(&.{ if (sh.apps.forClass(class)) |a| a.name else "", class });
}

fn windowSlot(ui: *Ui, sh: *Shell, cl: comp_mod.Client) ?CapsuleSlot {
    const class = if (cl.class.len > 0) cl.class else cl.initialClass;
    const app = sh.apps.forClass(class);
    const name = if (app) |a| a.name else "";
    var text = firstLabel(&.{ cl.title, name, class });
    // No font has a character of the title.
    if (text.len > 0 and ui.textWidth(text, theme.body, .regular) == 0)
        text = firstLabel(&.{ name, class });
    if (text.len == 0) return null;
    const icon = if (app) |a| a.icon else class;
    return .{
        .kind = .window,
        .icon = .window,
        .icon_col = theme.text_secondary,
        .app_icon = if (icon.len > 0 and sh.icons.exists(icon)) icon else "",
        .text = text,
        .text_col = theme.text_primary,
        .weight = .regular,
    };
}

/// The items with their widths, for a capsule of `avail_max` or less.
pub fn buildCapsuleSlots(
    ui: *Ui,
    b: *const Bar,
    clock_text: []const u8,
    avail_max: f32,
    out: *[4]CapsuleSlot,
) usize {
    const sh = b.shell;
    const cfg = &sh.config.current.bar;
    const combo = cfg.capsule_mode == .combo;

    var slots: std.enums.EnumMap(Item, CapsuleSlot) = .{};
    if (cfg.capsule_clock) slots.put(.clock, .{ .kind = .clock });
    // Beside the Dock the media applet can have its own island. Then the
    // capsule does not show the song again.
    const music_island = bar_dock.active(sh) and cfg.zoneOf(.media, true) != .off;
    if (cfg.capsule_music and !music_island and sh.media.playing()) {
        const title = firstLabel(&.{sh.media.title()});
        if (title.len > 0) slots.put(.music, .{
            .kind = .music,
            .icon = .music,
            .icon_col = theme.accent,
            .text = title,
            .text_col = theme.text_primary,
            .weight = .regular,
            .max_w = if (combo) @max(260, avail_max * 0.40) else @max(340, avail_max - 40),
        });
    }
    if (cfg.capsule_window) if (windowOn(sh.comp.snapshot, b.output.nameText())) |cl| {
        if (windowSlot(ui, sh, cl)) |found| {
            var s = found;
            s.max_w = if (combo) @max(280, avail_max * 0.44) else @max(360, avail_max - 40);
            slots.put(.window, s);
        }
    };
    if (cfg.capsule_weather and bar_weather.state.valid) {
        const icon, const color = bar_weather.nowIcon();
        slots.put(.weather, .{
            .kind = .weather,
            .icon = icon,
            .icon_col = color,
            .text = bar_weather.tempText(ui),
            .text_col = theme.text_primary,
            .max_w = 96,
        });
    }

    var live: std.EnumSet(Item) = .empty;
    for (std.enums.values(Item)) |item| if (slots.contains(item)) live.insert(item);
    var items: [4]Item = undefined;
    const chosen = choose(cfg.capsule_mode, cfg.capsule_order, live, &items);
    for (chosen, out[0..chosen.len]) |item, *s| {
        s.* = slots.get(item) orelse .{ .kind = .clock };
        if (item == .clock) {
            s.text = clock_text;
            s.text_col = theme.text_primary;
            s.max_w = 320;
        }
        s.w = slotWidth(ui.textWidth(s.text, theme.body, s.weight), s.icon != null, s.max_w);
        if (item == .window) s.w = steadyWidth(b.capsule.last, sh.comp.snapshot.active, s.w);
    }
    return fitSlots(out[0..chosen.len], avail_max);
}

/// The width of the window item: the last width when the same window has a
/// title that is only a little shorter.
fn steadyWidth(last: State.Window, address: []const u8, w: f32) f32 {
    if (last.id != hashOf(address)) return w;
    return if (w < last.w and last.w - w <= hold_w) last.w else w;
}

pub fn slotWidth(raw_text_w: f32, has_icon: bool, max_w: f32) f32 {
    const tw = @min(max_w, @ceil(raw_text_w) + 2);
    return (if (has_icon) icon_room else 0) + tw;
}

fn isTitle(kind: Item) bool {
    return kind == .music or kind == .window;
}

/// Make the items fit in `avail`: the titles share the room that the other
/// items leave. An item with too little room goes away, the last one first.
/// Returns the new number of items.
fn fitSlots(slots: []CapsuleSlot, avail: f32) usize {
    var n = slots.len;
    while (n > 1) : (n -= 1) {
        const gaps = 2 * theme.item_padding + dot_w * @as(f32, @floatFromInt(n - 1));
        var room = @floor(avail) - gaps;
        var titles: f32 = 0;
        var least: f32 = std.math.inf(f32);
        for (slots[0..n]) |s| {
            if (isTitle(s.kind)) {
                titles += 1;
                least = @min(least, s.w);
            } else room -= s.w;
        }
        if (titles == 0) {
            if (room >= 0) return n;
        } else {
            // With two titles, a short one leaves its room to the other.
            const even = room / titles;
            const cap = if (titles > 1) @max(even, room - least) else even;
            var fits = true;
            for (slots[0..n]) |s| {
                if (isTitle(s.kind) and @min(s.w, cap) < @min(s.w, title_min)) fits = false;
            }
            if (fits) {
                for (slots[0..n]) |*s| if (isTitle(s.kind)) {
                    s.w = @min(s.w, cap);
                };
                return n;
            }
        }
        // Remove the last item that is not the clock.
        var i = n - 1;
        if (slots[i].kind == .clock) i -= 1;
        for (i..n - 1) |k| slots[k] = slots[k + 1];
    }
    return n;
}

pub fn capsuleWidthFromSlots(avail_max: f32, slots: []const CapsuleSlot) f32 {
    var total: f32 = 2 * theme.item_padding;
    for (slots, 0..) |s, i| {
        if (i > 0) total += dot_w;
        total += s.w;
    }
    return @min(@max(@as(f32, 64), @floor(avail_max)), @ceil(total));
}

pub fn measure(ui: *Ui, b: *const Bar, clock_text: []const u8) f32 {
    var slots: [4]CapsuleSlot = undefined;
    const n = buildCapsuleSlots(ui, b, clock_text, b.center_avail, &slots);
    return capsuleWidthFromSlots(b.center_avail, slots[0..n]);
}

/// Draw the icon and the text of one item in `r`.
pub fn drawSlot(ui: *Ui, sh: *Shell, s: CapsuleSlot, r: Rect, al: ui_mod.Align) void {
    var tr = r;
    if (s.icon) |ic| {
        const box: Rect = .{
            .x = r.x,
            .y = r.y + @round((r.h - icon_size) / 2),
            .w = icon_size,
            .h = icon_size,
        };
        if (s.app_icon.len > 0)
            sh.icons.draw(ui, s.app_icon, box, s.text)
        else
            ui.icon(ui_mod.centered(box, 14, 14), ic, s.icon_col);
        tr.x += icon_room;
        tr.w = @max(0, r.w - icon_room);
    }
    ui.fitted(tr, s.text, theme.body, s.text_col, s.weight, al);
}

/// Draw the capsule at `x`. Returns its width.
pub fn draw(ui: *Ui, b: *Bar, clock_text: []const u8, x: f32, y: f32) f32 {
    const sh = b.shell;
    var buf: [4]CapsuleSlot = undefined;
    const n = buildCapsuleSlots(ui, b, clock_text, b.center_avail, &buf);
    const slots = buf[0..n];
    const w = capsuleWidthFromSlots(b.center_avail, slots);
    const pill: Rect = .{ .x = @round(x), .y = y, .w = w, .h = theme.item_height };
    const radius = theme.controlRadius(pill.h);
    b.pill = pill;
    b.recordSlot(.clock, pill);
    b.hover = ui.button(b.hitId(.clock), pill, radius);
    if (sh.popup.openPage() == .center) ui.box(0, pill, radius, theme.hover);
    var sx = pill.x + theme.item_padding;
    for (slots, 0..) |s, i| {
        if (i > 0) {
            const dot: Rect = .{ .x = sx, .y = pill.y, .w = dot_w, .h = pill.h };
            ui.label(dot, "\u{b7}", theme.body, theme.text_tertiary, .bold, .center);
            sx += dot_w;
        }
        // One item in a small room: the capsule is narrower than the item.
        const sw = @min(s.w, pill.x + pill.w - theme.item_padding - sx);
        const al: ui_mod.Align = if (n == 1 and s.icon == null) .center else .start;
        drawSlot(ui, sh, s, .{ .x = sx, .y = pill.y, .w = sw, .h = pill.h }, al);
        b.capsule.add(sh, s, sx);
        sx += s.w;
    }
    return w;
}

/// The page of the center popup for an item.
pub fn pageOf(item: Item) settings.Tab {
    return switch (item) {
        .music => .media,
        .weather => .weather,
        .window, .clock => .overview,
    };
}

/// A click on the capsule at `x` (bar coordinates). The second click closes
/// the popup.
pub fn click(b: *Bar, x: f32) void {
    // Beside the Dock the clock cell opens the calendar page alone.
    if (bar_dock.active(b.shell)) return open(b, .calendar, b.anchor(.clock), true);
    open(b, pageOf(b.capsule.at(x)), null, false);
}

/// Open the center popup at `tab`, or close it. `anchor`: the place of the
/// item when it is not in the bar (dock_capsule.zig). `bare`: the page shows
/// without the tab bar (an island beside the Dock). Then a click on a different
/// page changes the page.
pub fn open(b: *Bar, tab: settings.Tab, anchor: ?Rect, bare: bool) void {
    const p = &b.shell.popup;
    if (p.openPage() == .center and p.bar == b) {
        const same = if (p.center.app) |app| app.tab == tab and app.bare else false;
        if (!bare or same) {
            p.anchor_override = null;
            return p.close();
        }
    }
    p.center.aim(tab, bare);
    if (anchor) |r| p.anchor_override = r;
    p.open(.center, b);
}

/// A window has a new title. Draw the bar again only when it shows the title.
pub fn titleChanged(b: *Bar) void {
    const cl = b.shell.comp.snapshot.activeClient() orelse return;
    // A window with no class gets its item with its first title.
    if (b.capsule.shown.id == 0 and cl.class.len > 0) return;
    if (hashOf(cl.title) != b.capsule.shown.title) b.surface.invalidate();
}

const testing = std.testing;

test "smart shows one live item and the clock" {
    const order = [4]Item{ .music, .window, .weather, .clock };
    var buf: [4]Item = undefined;
    const Case = struct { []const Item, []const Item };
    for ([_]Case{
        .{ &.{ .window, .clock }, &.{ .window, .clock } },
        .{ &.{ .music, .window, .weather, .clock }, &.{ .music, .clock } },
        .{ &.{ .weather, .clock }, &.{ .weather, .clock } },
        .{ &.{.clock}, &.{.clock} },
        // The clock is off: it comes back when nothing else is live.
        .{ &.{.window}, &.{.window} },
        .{ &.{}, &.{.clock} },
    }) |case| {
        const live: std.EnumSet(Item) = .initMany(case[0]);
        try testing.expectEqualSlices(Item, case[1], choose(.smart, order, live, &buf));
    }
}

test "combo shows all live items in the order of the config" {
    var buf: [4]Item = undefined;
    const order = [4]Item{ .clock, .weather, .window, .music };
    try testing.expectEqualSlices(Item, &order, choose(.combo, order, .full, &buf));
    const some: std.EnumSet(Item) = .initMany(&.{ .music, .clock });
    try testing.expectEqualSlices(Item, &.{ .clock, .music }, choose(.combo, order, some, &buf));
    // Smart keeps the order too.
    try testing.expectEqualSlices(Item, &.{ .clock, .weather }, choose(.smart, order, .full, &buf));
}

test "the window item is the visible focused window of the output" {
    var clients = [_]comp_mod.Client{
        .{ .address = "0x1", .title = "a", .monitor = 0, .workspace = .{ .id = 1, .name = "1" } },
        .{ .address = "0x2", .title = "b", .monitor = 1, .workspace = .{ .id = 5, .name = "5" } },
        .{ .address = "0x3", .workspace = .{ .id = -98, .name = comp_mod.minimized_ws } },
        .{ .address = "0x4", .workspace = .{ .id = -97, .name = "special:term" } },
        .{ .address = "0x5", .hidden = true, .workspace = .{ .id = 1, .name = "1" } },
    };
    var mons = [_]comp_mod.MonitorRow{ .{ .id = 0, .name = "A" }, .{ .id = 1, .name = "B" } };
    var snap: comp_mod.Snapshot = .{ .clients = &clients, .monitors = &mons, .active = "0x1" };
    try testing.expectEqualStrings("a", windowOn(snap, "A").?.title);
    try testing.expectEqual(null, windowOn(snap, "B"));
    snap.active = "0x2";
    try testing.expectEqual(null, windowOn(snap, "A"));
    try testing.expectEqualStrings("b", windowOn(snap, "B").?.title);
    // Minimized, on a closed scratchpad, hidden, closed, no focus.
    for ([_][]const u8{ "0x3", "0x4", "0x5", "0x9", "" }) |addr| {
        snap.active = addr;
        try testing.expectEqual(null, windowOn(snap, "A"));
    }
    snap.active = "0x4";
    mons[0].specialWorkspace = .{ .id = -97, .name = "special:term" };
    try testing.expectEqualStrings("0x4", windowOn(snap, "A").?.address);
}

test "a blank title gives the name of the application" {
    try testing.expectEqualStrings("vim", firstLabel(&.{ " vim\n", "Kitty" }));
    for ([_][]const u8{ "", "  \t", "\u{200b}", "\u{3000}", "\x07" }) |blank| {
        try testing.expectEqualStrings("Kitty", firstLabel(&.{ blank, "Kitty", "kitty" }));
    }
    try testing.expectEqualStrings("", firstLabel(&.{ "", " " }));
}

test "capsule slot width never rounds below fractional text width" {
    // "Default" (44.25 px) must not get 44 px and an ellipsis.
    const sw = slotWidth(44.25, true, 360);
    try testing.expect(sw - icon_room >= 44.25);
    const slots = [_]CapsuleSlot{.{ .kind = .window, .icon = .window, .w = sw }};
    const total = capsuleWidthFromSlots(600, &slots);
    try testing.expect(total - 2 * theme.item_padding - icon_room >= 44.25);
}

test "a small room makes the titles shorter and keeps the clock" {
    const all = [4]CapsuleSlot{
        .{ .kind = .music, .w = 300 },
        .{ .kind = .window, .w = 100 },
        .{ .kind = .weather, .w = 50 },
        .{ .kind = .clock, .w = 120 },
    };
    var avail: f32 = 900;
    while (avail >= 160) : (avail -= 10) {
        var s = all;
        const n = fitSlots(&s, avail);
        try testing.expectEqual(Item.clock, s[n - 1].kind);
        try testing.expectEqual(@as(f32, 120), s[n - 1].w);
        var total: f32 = 2 * theme.item_padding + dot_w * @as(f32, @floatFromInt(n - 1));
        for (s[0..n]) |x| total += x.w;
        try testing.expect(total <= avail);
    }
    // Enough room: no change. Less: the long title gives its room first.
    var s = all;
    try testing.expectEqual(@as(usize, 4), fitSlots(&s, 900));
    try testing.expectEqual(@as(f32, 300), s[0].w);
    try testing.expectEqual(@as(usize, 4), fitSlots(&s, 500));
    try testing.expectEqual(@as(f32, 100), s[1].w);
    try testing.expect(s[0].w < 300 and s[0].w > 100);
    // No room for the others: the clock alone.
    s = all;
    try testing.expectEqual(@as(usize, 1), fitSlots(&s, 160));
}

test "a spinner in the title does not change the width" {
    const last: State.Window = .{ .id = hashOf("0x1"), .w = 120 };
    try testing.expectEqual(@as(f32, 120), steadyWidth(last, "0x1", 117));
    try testing.expectEqual(@as(f32, 124), steadyWidth(last, "0x1", 124));
    try testing.expectEqual(@as(f32, 80), steadyWidth(last, "0x1", 80));
    try testing.expectEqual(@as(f32, 117), steadyWidth(last, "0x2", 117));
}

test "a click opens the page of the item under the pointer" {
    var st: State = .{};
    st.parts[0] = .{ .kind = .music, .x0 = 10, .x1 = 100 };
    st.parts[1] = .{ .kind = .weather, .x0 = 116, .x1 = 160 };
    st.parts[2] = .{ .kind = .clock, .x0 = 176, .x1 = 250 };
    st.part_n = 3;
    try testing.expectEqual(settings.Tab.media, pageOf(st.at(50)));
    try testing.expectEqual(settings.Tab.weather, pageOf(st.at(116)));
    for ([_]f32{ 4, 108, 200, 255 }) |x| {
        try testing.expectEqual(settings.Tab.overview, pageOf(st.at(x)));
    }
}
