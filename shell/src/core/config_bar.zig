// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Bar configuration schema, legacy zone migration, and multi-instance /
//! custom-island layout DSL ("L:launcher,workspaces | L!:ime,volume | C:clock").
const std = @import("std");
const extra = @import("config_extra.zig");
const svg_path = @import("svg_path.zig");
const FixedText = extra.FixedText;
const FixedPath = extra.FixedPath;

pub const bar_height_min: u16 = 26;
pub const bar_height_max: u16 = 48;

pub const CapsuleMode = enum(u8) { smart, combo };
pub const IslandLook = enum(u8) { separate, nested };
/// The outline of the bar islands. Each style gives a different shape.
/// The old value "rounded" loads as pill: at bar height the two were the same.
pub const BarStyle = enum(u8) {
    rect,
    pill,
    parallelogram,
    diamond,
    chevron,
    notch,
    custom,
};
pub const ShapeEnd = enum(u8) { mirror, rotate, shift };
pub const CapsuleItem = enum(u8) { music, window, weather, clock };
pub const BarPosition = enum(u8) { top, bottom, left, right };
pub const EdgeSide = enum(u8) { off, left, right };
pub const BarZone = enum(u8) { off, left, center, right };

pub const BarApplet = enum(u8) {
    launcher,
    workspaces,
    apps,
    clock,
    media,
    tray,
    resources,
    ime,
    tiling,
    volume,
    network,
    notifications,
    power,
    weather,
    battery,
};
pub const AppletOrder = [std.enums.values(BarApplet).len]BarApplet;
pub const default_applet_order: AppletOrder = .{
    .launcher, .workspaces, .apps,   .clock,   .media,         .tray,  .resources,
    .ime,      .tiling,     .volume, .network, .notifications, .power, .weather,
    .battery,
};
/// The order of the applets beside the Dock when item_order has its default:
/// the tray, the input method, the network, the sound, the battery, the notifications.
/// The clock is in the center zone, and that zone is after the right zone there.
pub const beside_applet_order: AppletOrder = .{
    .weather,   .launcher, .workspaces,    .apps,  .media,
    .resources, .tiling,   .tray,          .ime,   .network,
    .volume,    .battery,  .notifications, .clock, .power,
};

/// The zone of an applet with no item key. `beside`: the islands are beside
/// the Dock. The Dock then has the launcher and the applications.
pub fn defaultZone(a: BarApplet, beside: bool) BarZone {
    if (beside) return switch (a) {
        .weather, .media => .left,
        .tray, .ime, .network, .volume, .battery, .notifications => .right,
        .clock => .center,
        else => .off,
    };
    return switch (a) {
        .launcher, .workspaces, .apps => .left,
        .clock => .center,
        .weather, .battery => .off,
        else => .right,
    };
}

/// The zone of an applet that the user shows again. It is never `off`.
pub fn homeZone(a: BarApplet, beside: bool) BarZone {
    const zone = defaultZone(a, beside);
    if (zone != .off) return zone;
    return switch (a) {
        .launcher, .workspaces, .apps, .weather => .left,
        else => .right,
    };
}

pub const AppletKind = enum(u8) {
    launcher,
    workspaces,
    apps,
    clock,
    media,
    tray,
    resources,
    ime,
    tiling,
    volume,
    network,
    notifications,
    power,
    weather,
    battery,
    show_desktop,
    spacer,
    separator,
    plugin,
};

pub const max_islands: usize = 16;
pub const max_slots: usize = 28;

/// Largest height of a floating island, in logical pixels.
pub const max_island_h: u16 = 400;

pub const BarIsland = struct {
    /// `.off`: the island floats. It is not in a zone of the bar.
    zone: BarZone = .left,
    accent: bool = false,
    label: FixedText(24) = .{},
    /// The top left corner of a floating island on the output, in logical pixels.
    x: i16 = 0,
    y: i16 = 0,
    /// The height of a floating island. 0: the height of the islands in the bar.
    h: u16 = 0,

    pub fn eql(a: *const BarIsland, b: *const BarIsland) bool {
        return a.zone == b.zone and a.accent == b.accent and a.label.eql(b.label) and
            a.x == b.x and a.y == b.y and a.h == b.h;
    }

    pub fn floating(a: *const BarIsland) bool {
        return a.zone == .off;
    }
};

pub const BarSlot = struct {
    kind: AppletKind = .spacer,
    island: u8 = 0,
    arg: FixedText(32) = .{},

    pub fn eql(a: *const BarSlot, b: *const BarSlot) bool {
        return a.kind == b.kind and a.island == b.island and a.arg.eql(b.arg);
    }
};

pub const LayoutSpec = struct {
    islands: [max_islands]BarIsland = @splat(.{}),
    island_count: u8 = 0,
    slots: [max_slots]BarSlot = @splat(.{}),
    slot_count: u8 = 0,
};

pub const Bar = struct {
    pub const ResolvedLayout = LayoutSpec;
    pub fn appletToKind(a: BarApplet) AppletKind {
        return appletToKindFn(a);
    }
    enabled: bool = true,
    position: BarPosition = .top,
    height: u16 = 32,
    clock_seconds: bool = false,
    clock_date: bool = true,
    clock_24h: bool = true,
    /// null: no key. The zone is then `defaultZone`.
    item_launcher: ?BarZone = null,
    item_workspaces: ?BarZone = null,
    item_apps: ?BarZone = null,
    item_clock: ?BarZone = null,
    item_media: ?BarZone = null,
    item_tray: ?BarZone = null,
    item_ime: ?BarZone = null,
    item_tiling: ?BarZone = null,
    item_volume: ?BarZone = null,
    item_network: ?BarZone = null,
    item_notifications: ?BarZone = null,
    item_power: ?BarZone = null,
    item_weather: ?BarZone = null,
    item_battery: ?BarZone = null,
    item_resources: ?BarZone = null,
    item_order: AppletOrder = default_applet_order,
    show_desktop: EdgeSide = .right,
    capsule_mode: CapsuleMode = .smart,
    capsule_order: [4]CapsuleItem = .{ .music, .window, .weather, .clock },
    capsule_music: bool = true,
    capsule_window: bool = true,
    capsule_weather: bool = false,
    capsule_clock: bool = true,
    islands: ?bool = null,
    /// null: nested beside the Dock, else separate.
    island_look: ?IslandLook = null,
    /// null: the islands are beside the Dock, unless the bar has its own
    /// layout or a vertical position (Config.barBeside).
    beside_dock: ?bool = null,
    /// The hover tips of the workspace and application applets (ws_hover.zig).
    hover_hud: bool = true,
    /// Tray icons in the style of the line icons (surfaces/traybar.zig).
    tray_mono: bool = true,
    /// Beside the Dock: the tray and the power arrow open while the pointer is
    /// on them, and close when it goes away. False: a click opens them.
    hover_expand: bool = true,
    /// The input method applet shows the icon of the current input method.
    /// False, or no icon: the applet shows the short text badge.
    ime_icon: bool = false,
    style: ?BarStyle = null,
    /// SVG path data of the custom left end (svg_path.zig).
    custom_shape: FixedText(svg_path.max_text) = .{},
    custom_end: ShapeEnd = .mirror,
    icon_override: bool = true,
    icon_override_dir: FixedPath = .{},
    /// False: the bar shows the preset layout. The islands of `islands_def` are then
    /// all floating.
    custom_layout: bool = false,
    islands_def: [max_islands]BarIsland = @splat(.{}),
    island_count: u8 = 0,
    slots: [max_slots]BarSlot = @splat(.{}),
    slot_count: u8 = 0,

    pub fn zoneOf(b: *const Bar, a: BarApplet, beside: bool) BarZone {
        const own = switch (a) {
            inline else => |tag| @field(b, "item_" ++ @tagName(tag)),
        };
        return own orelse defaultZone(a, beside);
    }

    /// The order of the applets. Beside the Dock the default order differs.
    pub fn order(b: *const Bar, beside: bool) *const AppletOrder {
        const own = !std.mem.eql(BarApplet, &b.item_order, &default_applet_order);
        return if (beside and !own) &beside_applet_order else &b.item_order;
    }

    pub fn look(b: *const Bar, beside: bool) IslandLook {
        return b.island_look orelse if (beside) .nested else .separate;
    }

    /// The applets of one side of the Dock. Left: the left zone. Right: the
    /// right zone, then the center zone, then the power item.
    pub fn sideApplets(b: *const Bar, right: bool, out: *AppletOrder) []const BarApplet {
        const all = b.order(true);
        var n: usize = 0;
        if (!right) {
            for (all) |a| if (b.zoneOf(a, true) == .left) {
                out[n] = a;
                n += 1;
            };
            return out[0..n];
        }
        for ([_]BarZone{ .right, .center }) |zone| {
            for (all) |a| if (a != .power and b.zoneOf(a, true) == zone) {
                out[n] = a;
                n += 1;
            };
        }
        const power = b.zoneOf(.power, true);
        if (power == .right or power == .center) {
            out[n] = .power;
            n += 1;
        }
        return out[0..n];
    }

    pub fn resolvedLayout(b: *const Bar, beside: bool) LayoutSpec {
        var out: LayoutSpec = .{};
        // The layout of the user. A preset has its floating islands first: the
        // index of an island stays when the user starts a layout.
        out.island_count = @min(b.island_count, max_islands);
        out.slot_count = @min(b.slot_count, max_slots);
        for (0..out.island_count) |i| out.islands[i] = b.islands_def[i];
        for (0..out.slot_count) |i| out.slots[i] = b.slots[i];
        if (b.custom_layout) return out;
        if (beside) buildBesideLayout(b, &out) else buildLegacyLayout(b, &out);
        return out;
    }

    /// Start a layout of the user from the current one. `beside`: the islands
    /// are beside the Dock now. They stay there (a key says so from now on).
    pub fn ensureCustom(b: *Bar, beside: bool) void {
        if (b.custom_layout) return;
        const r = b.resolvedLayout(beside);
        if (beside) b.beside_dock = true;
        b.custom_layout = true;
        b.island_count = r.island_count;
        b.slot_count = r.slot_count;
        for (0..r.island_count) |i| b.islands_def[i] = r.islands[i];
        for (0..r.slot_count) |i| b.slots[i] = r.slots[i];
    }

    pub fn resetLayout(b: *Bar) void {
        // The floating islands are not part of the bar: they stay.
        var keep: LayoutSpec = .{};
        for (b.islands_def[0..b.island_count], 0..) |isl, i| {
            if (!isl.floating()) continue;
            for (b.slots[0..b.slot_count]) |sl| {
                if (sl.island != i) continue;
                keep.slots[keep.slot_count] = sl;
                keep.slots[keep.slot_count].island = keep.island_count;
                keep.slot_count += 1;
            }
            keep.islands[keep.island_count] = isl;
            keep.island_count += 1;
        }
        b.custom_layout = false;
        b.island_count = keep.island_count;
        b.slot_count = keep.slot_count;
        b.islands_def = keep.islands;
        b.slots = keep.slots;
        inline for (comptime std.enums.values(BarApplet)) |a| {
            @field(b, "item_" ++ @tagName(a)) = null;
        }
        b.item_order = default_applet_order;
        b.show_desktop = .right;
    }

    pub fn addIsland(b: *Bar, zone: BarZone, accent: bool, label: []const u8) ?u8 {
        b.ensureCustom(false);
        if (b.island_count >= max_islands or zone == .off) return null;
        const idx = b.island_count;
        b.islands_def[idx] = .{ .zone = zone, .accent = accent };
        if (label.len > 0) b.islands_def[idx].label.set(label);
        b.island_count += 1;
        return idx;
    }

    /// A preset holds only floating islands. An edit past them starts a layout of the user.
    fn ownFor(b: *Bar, idx: usize, count: usize) void {
        if (idx >= count) b.ensureCustom(false);
    }

    /// Adds a floating island at (x, y) of the output. A preset layout stays a preset.
    pub fn addFloat(b: *Bar, x: i16, y: i16) ?u8 {
        if (b.island_count >= max_islands) return null;
        const idx = b.island_count;
        b.islands_def[idx] = .{ .zone = .off, .x = x, .y = y };
        b.island_count += 1;
        return idx;
    }

    /// Puts an island at (x, y) of the output. `zone` `.off`: the island floats.
    /// Another zone: the island goes back into the bar.
    pub fn placeIsland(b: *Bar, idx: u8, zone: BarZone, x: i16, y: i16, h: u16) void {
        if (idx >= b.island_count) return;
        if (zone != .off) b.ensureCustom(false);
        const isl = &b.islands_def[idx];
        isl.zone = zone;
        isl.x = x;
        isl.y = y;
        isl.h = @min(h, max_island_h);
    }

    pub fn removeIsland(b: *Bar, idx: u8) void {
        b.ownFor(idx, b.island_count);
        if (idx >= b.island_count) return;
        var dst: u8 = 0;
        for (0..b.slot_count) |si| {
            const sl = &b.slots[si];
            if (sl.island == idx) continue;
            if (dst != si) {
                b.slots[dst].island = sl.island;
                b.slots[dst].kind = sl.kind;
                b.slots[dst].arg.set(sl.arg.slice());
            }
            if (b.slots[dst].island > idx) b.slots[dst].island -= 1;
            dst += 1;
        }
        b.slot_count = dst;
        var i: usize = idx;
        while (i + 1 < b.island_count) : (i += 1) {
            b.islands_def[i] = b.islands_def[i + 1];
        }
        b.island_count -= 1;
    }

    pub fn moveIsland(b: *Bar, from: u8, to: u8) void {
        b.ownFor(@max(from, to), b.island_count);
        if (from >= b.island_count or to >= b.island_count or from == to) return;
        const moved = b.islands_def[from];
        if (from < to) {
            var i: usize = from;
            while (i < to) : (i += 1) b.islands_def[i] = b.islands_def[i + 1];
        } else {
            var i: usize = from;
            while (i > to) : (i -= 1) b.islands_def[i] = b.islands_def[i - 1];
        }
        b.islands_def[to] = moved;
        for (0..b.slot_count) |si| {
            const isl = b.slots[si].island;
            if (isl == from) {
                b.slots[si].island = to;
            } else if (from < to and isl > from and isl <= to) {
                b.slots[si].island = isl - 1;
            } else if (from > to and isl >= to and isl < from) {
                b.slots[si].island = isl + 1;
            }
        }
    }

    pub fn addSlot(b: *Bar, island: u8, kind: AppletKind, arg: []const u8) ?u8 {
        b.ownFor(island, b.island_count);
        if (island >= b.island_count or b.slot_count >= max_slots) return null;
        const idx = b.slot_count;
        b.slots[idx] = .{ .kind = kind, .island = island };
        if (arg.len > 0) b.slots[idx].arg.set(arg);
        b.slot_count += 1;
        return idx;
    }

    pub fn removeSlot(b: *Bar, slot_idx: u8) void {
        b.ownFor(slot_idx, b.slot_count);
        if (slot_idx >= b.slot_count) return;
        var i: usize = slot_idx;
        while (i + 1 < b.slot_count) : (i += 1) b.slots[i] = b.slots[i + 1];
        b.slot_count -= 1;
    }

    pub fn moveSlotInIsland(b: *Bar, slot_idx: u8, delta: i8) void {
        b.ownFor(slot_idx, b.slot_count);
        if (slot_idx >= b.slot_count or delta == 0) return;
        const isl = b.slots[slot_idx].island;
        var peer: ?u8 = null;
        if (delta < 0) {
            var j: usize = slot_idx;
            while (j > 0) {
                j -= 1;
                if (b.slots[j].island == isl) {
                    peer = @intCast(j);
                    break;
                }
            }
        } else {
            for (slot_idx + 1..b.slot_count) |j| {
                if (b.slots[j].island == isl) {
                    peer = @intCast(j);
                    break;
                }
            }
        }
        const p = peer orelse return;
        const tmp = b.slots[slot_idx];
        b.slots[slot_idx] = b.slots[p];
        b.slots[p] = tmp;
    }

    pub fn layoutEql(a: *const Bar, b: *const Bar) bool {
        if (a.custom_layout != b.custom_layout) return false;
        if (a.island_count != b.island_count or a.slot_count != b.slot_count) return false;
        for (0..a.island_count) |i| if (!a.islands_def[i].eql(&b.islands_def[i])) return false;
        for (0..a.slot_count) |i| if (!a.slots[i].eql(&b.slots[i])) return false;
        return true;
    }

    pub fn formatLayout(b: *const Bar, buf: []u8) []const u8 {
        return formatLayoutImpl(b, buf);
    }

    /// True when the key `layout` has a text: a layout of the user, or the floating
    /// islands of a preset.
    pub fn hasLayout(b: *const Bar) bool {
        return b.custom_layout or b.island_count > 0;
    }

    pub fn hasSlotKind(b: *const Bar, kind: AppletKind, beside: bool) bool {
        const lay = b.resolvedLayout(beside);
        for (0..lay.slot_count) |si| {
            if (lay.slots[si].kind == kind) return true;
        }
        return false;
    }
};

fn appletToKindFn(a: BarApplet) AppletKind {
    return switch (a) {
        .launcher => .launcher,
        .workspaces => .workspaces,
        .apps => .apps,
        .clock => .clock,
        .media => .media,
        .tray => .tray,
        .resources => .resources,
        .ime => .ime,
        .tiling => .tiling,
        .volume => .volume,
        .network => .network,
        .notifications => .notifications,
        .power => .power,
        .weather => .weather,
        .battery => .battery,
    };
}

pub fn legacyGroup(a: BarApplet) u8 {
    return switch (a) {
        .launcher => 0,
        .workspaces => 1,
        .apps => 2,
        .clock => 3,
        .media => 4,
        .tray => 5,
        .resources => 6,
        .ime, .tiling, .volume, .network, .notifications => 8,
        .power => 10,
        .weather => 11,
        .battery => 12,
    };
}

fn buildLegacyLayout(b: *const Bar, out: *LayoutSpec) void {
    const zones = [_]BarZone{ .left, .center, .right };
    for (zones) |z| {
        var cur_grp: ?u8 = null;
        var cur_isl: u8 = 0;
        for (b.item_order) |ap| {
            if (b.zoneOf(ap, false) != z) continue;
            if (out.slot_count >= max_slots) break;
            const grp = legacyGroup(ap);
            if (cur_grp == null or cur_grp.? != grp) {
                if (out.island_count >= max_islands) break;
                cur_isl = out.island_count;
                out.islands[cur_isl] = .{ .zone = z, .accent = grp == 8 };
                out.island_count += 1;
                cur_grp = grp;
            }
            out.slots[out.slot_count] = .{ .kind = appletToKindFn(ap), .island = cur_isl };
            out.slot_count += 1;
        }
    }
}

/// The layout beside the Dock: one island for each side (the nested look), or
/// one for each group of applets. The center zone is at the right side there.
fn buildBesideLayout(b: *const Bar, out: *LayoutSpec) void {
    const one = b.look(true) == .nested;
    for ([_]bool{ false, true }) |right| {
        var buf: AppletOrder = undefined;
        var last: ?u8 = null;
        for (b.sideApplets(right, &buf)) |ap| {
            const grp: u8 = if (one) 0 else legacyGroup(ap);
            if (last == null or last.? != grp) {
                if (out.island_count >= max_islands) return;
                out.islands[out.island_count] = .{ .zone = if (right) .right else .left };
                out.island_count += 1;
                last = grp;
            }
            out.slots[out.slot_count] = .{
                .kind = appletToKindFn(ap),
                .island = out.island_count - 1,
            };
            out.slot_count += 1;
        }
    }
}

fn zoneChar(z: BarZone) u8 {
    return switch (z) {
        .left => 'L',
        .center => 'C',
        .right => 'R',
        .off => 'F',
    };
}

fn parseZoneChar(ch: u8) ?BarZone {
    return switch (ch) {
        'L', 'l' => .left,
        'C', 'c' => .center,
        'R', 'r' => .right,
        'F', 'f' => .off,
        else => null,
    };
}

pub fn parseLayout(b: *Bar, raw: []const u8) bool {
    var islands: [max_islands]BarIsland = @splat(.{});
    var island_n: u8 = 0;
    var slots: [max_slots]BarSlot = @splat(.{});
    var slot_n: u8 = 0;
    var preset = false;
    const text = std.mem.trim(u8, raw, " \t\r\n");
    if (text.len == 0) {
        b.custom_layout = true;
        b.island_count = 0;
        b.slot_count = 0;
        return true;
    }
    var segs = std.mem.splitScalar(u8, text, '|');
    while (segs.next()) |seg_raw| {
        const seg = std.mem.trim(u8, seg_raw, " \t");
        if (seg.len == 0) continue;
        // "*": the bar shows the preset. The islands of the text float.
        if (std.mem.eql(u8, seg, "*")) {
            preset = true;
            continue;
        }
        if (island_n >= max_islands) return false;
        const colon = std.mem.indexOfScalar(u8, seg, ':') orelse return false;
        const head = std.mem.trim(u8, seg[0..colon], " \t");
        if (head.len == 0) return false;
        const zone = parseZoneChar(head[0]) orelse return false;
        var accent = false;
        var label_slice: []const u8 = "";
        var pos: usize = 1;
        if (pos < head.len and head[pos] == '!') {
            accent = true;
            pos += 1;
        }
        // "@x,y,h": the place of a floating island.
        var geom: [3]i32 = .{ 0, 0, 0 };
        if (pos < head.len and head[pos] == '@') {
            const end = std.mem.indexOfScalarPos(u8, head, pos, '(') orelse head.len;
            var nums = std.mem.splitScalar(u8, head[pos + 1 .. end], ',');
            for (&geom) |*g| {
                const t = std.mem.trim(u8, nums.next() orelse break, " \t");
                g.* = std.fmt.parseInt(i32, t, 10) catch return false;
            }
            pos = end;
        }
        if (pos < head.len and head[pos] == '(' and head[head.len - 1] == ')') {
            label_slice = head[pos + 1 .. head.len - 1];
        } else if (pos < head.len) return false;
        islands[island_n] = .{
            .zone = zone,
            .accent = accent,
            .x = @intCast(std.math.clamp(geom[0], 0, std.math.maxInt(i16))),
            .y = @intCast(std.math.clamp(geom[1], 0, std.math.maxInt(i16))),
            .h = @intCast(std.math.clamp(geom[2], 0, max_island_h)),
        };
        if (label_slice.len > 0) islands[island_n].label.set(label_slice);
        const body = std.mem.trim(u8, seg[colon + 1 ..], " \t");
        if (body.len > 0) {
            var items = std.mem.splitScalar(u8, body, ',');
            while (items.next()) |it_raw| {
                const it = std.mem.trim(u8, it_raw, " \t");
                if (it.len == 0) continue;
                if (slot_n >= max_slots) return false;
                const at = std.mem.indexOfScalar(u8, it, '@');
                const name = if (at) |k| it[0..k] else it;
                const kind = std.meta.stringToEnum(AppletKind, name) orelse return false;
                slots[slot_n] = .{ .kind = kind, .island = island_n };
                if (at) |k| slots[slot_n].arg.set(it[k + 1 ..]);
                slot_n += 1;
            }
        }
        island_n += 1;
    }
    for (islands[0..island_n]) |isl| {
        if (preset and !isl.floating()) return false;
    }
    b.custom_layout = !preset;
    b.island_count = island_n;
    b.slot_count = slot_n;
    b.islands_def = islands;
    b.slots = slots;
    return true;
}

pub fn formatLayout(b: *const Bar, buf: []u8) []const u8 {
    return formatLayoutImpl(b, buf);
}

fn formatLayoutImpl(b: *const Bar, buf: []u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    const n_isl = @min(b.island_count, max_islands);
    const preset = !b.custom_layout and n_isl > 0;
    if (preset) w.writeByte('*') catch {};
    for (0..n_isl) |ii| {
        if (ii > 0 or preset) w.writeAll(" | ") catch break;
        const isl = &b.islands_def[ii];
        w.writeByte(zoneChar(isl.zone)) catch break;
        if (isl.accent) w.writeByte('!') catch break;
        if (isl.floating()) w.print("@{d},{d},{d}", .{ isl.x, isl.y, isl.h }) catch break;
        if (isl.label.len > 0) w.print("({s})", .{isl.label.slice()}) catch break;
        w.writeByte(':') catch break;
        var first = true;
        for (b.slots[0..@min(b.slot_count, max_slots)]) |*sl| {
            if (sl.island != ii) continue;
            if (!first) w.writeByte(',') catch break;
            first = false;
            w.writeAll(@tagName(sl.kind)) catch break;
            if (sl.arg.len > 0) w.print("@{s}", .{sl.arg.slice()}) catch break;
        }
    }
    return w.buffered();
}

test "bar layout DSL parses and round-trips multi-instance islands" {
    var b: Bar = .{};
    const src =
        "L:launcher,workspaces | L!:ime,volume,network | C(Main):clock,spacer@16,clock | R:power";
    try std.testing.expect(parseLayout(&b, src));
    try std.testing.expect(b.custom_layout);
    try std.testing.expectEqual(@as(u8, 4), b.island_count);
    try std.testing.expectEqual(@as(u8, 9), b.slot_count);
    try std.testing.expect(b.islands_def[1].accent);
    try std.testing.expectEqualStrings("Main", b.islands_def[2].label.slice());
    try std.testing.expectEqual(AppletKind.clock, b.slots[5].kind);
    try std.testing.expectEqualStrings("16", b.slots[6].arg.slice());
    try std.testing.expectEqual(AppletKind.clock, b.slots[7].kind);
    var buf: [1024]u8 = undefined;
    try std.testing.expectEqualStrings(src, formatLayout(&b, &buf));
}

test "bar layout mutators add, reorder, and delete islands and slots" {
    var b: Bar = .{};
    const isl = b.addIsland(.center, false, "Extra").?;
    try std.testing.expect(b.custom_layout);
    const s = b.addSlot(isl, .clock, "sec").?;
    try std.testing.expectEqual(isl, b.slots[s].island);
    const before = b.island_count;
    b.removeIsland(isl);
    try std.testing.expectEqual(before - 1, b.island_count);
}

test "bar layout DSL keeps the place of a floating island" {
    var b: Bar = .{};
    try std.testing.expect(parseLayout(&b, "L:clock | F!@120,300,48(Pad):media,volume"));
    try std.testing.expect(b.islands_def[1].floating() and b.islands_def[1].accent);
    try std.testing.expectEqual(@as(i16, 300), b.islands_def[1].y);
    const f = b.addFloat(40, 80).?;
    b.placeIsland(f, .off, 44, 88, 900);
    try std.testing.expectEqual(max_island_h, b.islands_def[f].h);
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings(
        "L:clock | F!@120,300,48(Pad):media,volume | F@44,88,400:",
        formatLayout(&b, &buf),
    );
    var c: Bar = .{};
    try std.testing.expect(parseLayout(&c, formatLayout(&b, &buf)));
    try std.testing.expect(b.layoutEql(&c));
}

test "a floating island keeps the preset layout" {
    var b: Bar = .{};
    const f = b.addFloat(40, 80).?;
    _ = b.addSlot(f, .clock, "");
    try std.testing.expect(!b.custom_layout);
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("* | F@40,80,0:clock", formatLayout(&b, &buf));
    var c: Bar = .{};
    try std.testing.expect(parseLayout(&c, formatLayout(&b, &buf)));
    try std.testing.expect(!c.custom_layout and c.layoutEql(&b));
    try std.testing.expect(!parseLayout(&c, "* | L:clock"));
    // A layout of the user: the islands of the preset follow, the index stays.
    const n = b.resolvedLayout(false).island_count;
    b.ensureCustom(false);
    try std.testing.expect(b.custom_layout and b.island_count == n and n > 1);
    try std.testing.expect(b.islands_def[f].floating());
    b.resetLayout();
    try std.testing.expect(!b.custom_layout and b.island_count == 1 and b.slot_count == 1);
}

test "beside the Dock the default is weather at the left and status at the right" {
    var b: Bar = .{};
    var buf: AppletOrder = undefined;
    const music = [_]BarApplet{ .weather, .media };
    try std.testing.expectEqualSlices(BarApplet, &music, b.sideApplets(false, &buf));
    const status = [_]BarApplet{ .tray, .ime, .network, .volume, .battery, .notifications, .clock };
    try std.testing.expectEqualSlices(BarApplet, &status, b.sideApplets(true, &buf));

    // A key of the user stays: the zone, the order and the off zone.
    b.item_workspaces = .left;
    b.item_volume = .off;
    b.item_power = .right;
    const left = [_]BarApplet{ .weather, .workspaces, .media };
    try std.testing.expectEqualSlices(BarApplet, &left, b.sideApplets(false, &buf));
    const right = [_]BarApplet{ .tray, .ime, .network, .battery, .notifications, .clock, .power };
    try std.testing.expectEqualSlices(BarApplet, &right, b.sideApplets(true, &buf));

    // The usual bar has no weather and no battery.
    try std.testing.expectEqual(BarZone.left, b.zoneOf(.launcher, false));
    try std.testing.expectEqual(BarZone.off, b.zoneOf(.weather, false));
    try std.testing.expectEqual(BarZone.left, homeZone(.weather, false));
    for (std.enums.values(BarApplet)) |a| {
        try std.testing.expect(homeZone(a, true) != .off);
        try std.testing.expect(homeZone(a, false) != .off);
    }
}

test "a layout that starts beside the Dock stays beside the Dock" {
    var b: Bar = .{};
    b.ensureCustom(true);
    var buf: [1024]u8 = undefined;
    const want = "L:weather,media | R:tray,ime,network,volume,battery,notifications,clock";
    try std.testing.expectEqualStrings(want, formatLayout(&b, &buf));
    try std.testing.expectEqual(true, b.beside_dock.?);

    var usual: Bar = .{};
    usual.ensureCustom(false);
    try std.testing.expect(usual.beside_dock == null);
    usual.resetLayout();
    try std.testing.expect(std.meta.eql(Bar{}, usual));
}

test "beside the Dock the music has a place in the left island" {
    const eq = std.testing.expectEqual;
    try eq(BarZone.left, defaultZone(.media, true));
    try eq(BarZone.left, defaultZone(.weather, true));
    try eq(BarZone.right, defaultZone(.media, false));
}
