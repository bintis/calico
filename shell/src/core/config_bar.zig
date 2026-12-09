// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Bar configuration schema, legacy zone migration, and multi-instance /
//! custom-island layout DSL ("L:launcher,workspaces | L!:ime,volume | C:clock").
const std = @import("std");
const extra = @import("config_extra.zig");
const FixedText = extra.FixedText;
const FixedPath = extra.FixedPath;

pub const bar_height_min: u16 = 26;
pub const bar_height_max: u16 = 48;

pub const CapsuleMode = enum(u8) { smart, combo };
pub const IslandLook = enum(u8) { separate, nested };
pub const BarStyle = enum(u8) {
    rect,
    rounded,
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
    launcher, workspaces, apps, clock, media, tray, resources,
    ime, tiling, volume, network, notifications, power,
};
pub const AppletOrder = [std.enums.values(BarApplet).len]BarApplet;
pub const default_applet_order: AppletOrder = .{
    .launcher, .workspaces, .apps,   .clock,   .media,         .tray,  .resources,
    .ime,      .tiling,     .volume, .network, .notifications, .power,
};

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
    show_desktop,
    spacer,
    separator,
    plugin,
};

pub const max_islands: usize = 16;
pub const max_slots: usize = 28;

pub const BarIsland = struct {
    zone: BarZone = .left,
    accent: bool = false,
    label: FixedText(24) = .{},

    pub fn eql(a: *const BarIsland, b: *const BarIsland) bool {
        return a.zone == b.zone and a.accent == b.accent and a.label.eql(b.label);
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
    item_launcher: BarZone = .left,
    item_workspaces: BarZone = .left,
    item_apps: BarZone = .left,
    item_clock: BarZone = .center,
    item_media: BarZone = .right,
    item_tray: BarZone = .right,
    item_ime: BarZone = .right,
    item_tiling: BarZone = .right,
    item_volume: BarZone = .right,
    item_network: BarZone = .right,
    item_notifications: BarZone = .right,
    item_power: BarZone = .right,
    item_resources: BarZone = .right,
    item_order: AppletOrder = default_applet_order,
    show_desktop: EdgeSide = .right,
    capsule_mode: CapsuleMode = .smart,
    capsule_order: [4]CapsuleItem = .{ .music, .window, .weather, .clock },
    capsule_music: bool = true,
    capsule_window: bool = true,
    capsule_weather: bool = false,
    capsule_clock: bool = true,
    islands: ?bool = null,
    island_look: IslandLook = .separate,
    beside_dock: bool = false,
    style: ?BarStyle = null,
    custom_shape: FixedText(96) = .{},
    custom_end: ShapeEnd = .mirror,
    icon_override: bool = true,
    icon_override_dir: FixedPath = .{},
    custom_layout: bool = false,
    islands_def: [max_islands]BarIsland = @splat(.{}),
    island_count: u8 = 0,
    slots: [max_slots]BarSlot = @splat(.{}),
    slot_count: u8 = 0,

    pub fn zoneOf(b: Bar, a: BarApplet) BarZone {
        return switch (a) {
            inline else => |tag| @field(b, "item_" ++ @tagName(tag)),
        };
    }

    pub fn resolvedLayout(b: *const Bar) LayoutSpec {
        var out: LayoutSpec = .{};
        if (b.custom_layout) {
            out.island_count = @min(b.island_count, max_islands);
            out.slot_count = @min(b.slot_count, max_slots);
            for (0..out.island_count) |i| out.islands[i] = b.islands_def[i];
            for (0..out.slot_count) |i| out.slots[i] = b.slots[i];
            return out;
        }
        buildLegacyLayout(b, &out);
        return out;
    }

    pub fn ensureCustom(b: *Bar) void {
        if (b.custom_layout) return;
        const r = b.resolvedLayout();
        b.custom_layout = true;
        b.island_count = r.island_count;
        b.slot_count = r.slot_count;
        for (0..r.island_count) |i| b.islands_def[i] = r.islands[i];
        for (0..r.slot_count) |i| b.slots[i] = r.slots[i];
    }

    pub fn resetLayout(b: *Bar) void {
        b.custom_layout = false;
        b.island_count = 0;
        b.slot_count = 0;
        b.islands_def = @splat(.{});
        b.slots = @splat(.{});
        b.item_launcher = .left;
        b.item_workspaces = .left;
        b.item_apps = .left;
        b.item_clock = .center;
        b.item_media = .right;
        b.item_tray = .right;
        b.item_ime = .right;
        b.item_tiling = .right;
        b.item_volume = .right;
        b.item_network = .right;
        b.item_notifications = .right;
        b.item_power = .right;
        b.item_resources = .right;
        b.item_order = default_applet_order;
        b.show_desktop = .right;
    }

    pub fn addIsland(b: *Bar, zone: BarZone, accent: bool, label: []const u8) ?u8 {
        b.ensureCustom();
        if (b.island_count >= max_islands or zone == .off) return null;
        const idx = b.island_count;
        b.islands_def[idx] = .{ .zone = zone, .accent = accent };
        if (label.len > 0) b.islands_def[idx].label.set(label);
        b.island_count += 1;
        return idx;
    }

    pub fn removeIsland(b: *Bar, idx: u8) void {
        b.ensureCustom();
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
        b.ensureCustom();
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
        b.ensureCustom();
        if (island >= b.island_count or b.slot_count >= max_slots) return null;
        const idx = b.slot_count;
        b.slots[idx] = .{ .kind = kind, .island = island };
        if (arg.len > 0) b.slots[idx].arg.set(arg);
        b.slot_count += 1;
        return idx;
    }

    pub fn removeSlot(b: *Bar, slot_idx: u8) void {
        b.ensureCustom();
        if (slot_idx >= b.slot_count) return;
        var i: usize = slot_idx;
        while (i + 1 < b.slot_count) : (i += 1) b.slots[i] = b.slots[i + 1];
        b.slot_count -= 1;
    }

    pub fn moveSlotInIsland(b: *Bar, slot_idx: u8, delta: i8) void {
        b.ensureCustom();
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
        if (!a.custom_layout) return true;
        if (a.island_count != b.island_count or a.slot_count != b.slot_count) return false;
        for (0..a.island_count) |i| if (!a.islands_def[i].eql(&b.islands_def[i])) return false;
        for (0..a.slot_count) |i| if (!a.slots[i].eql(&b.slots[i])) return false;
        return true;
    }

    pub fn formatLayout(b: *const Bar, buf: []u8) []const u8 {
        return formatLayoutImpl(b, buf);
    }

    pub fn hasSlotKind(b: *const Bar, kind: AppletKind) bool {
        const lay = b.resolvedLayout();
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
    };
}

fn buildLegacyLayout(b: *const Bar, out: *LayoutSpec) void {
    const zones = [_]BarZone{ .left, .center, .right };
    for (zones) |z| {
        var cur_grp: ?u8 = null;
        var cur_isl: u8 = 0;
        for (b.item_order) |ap| {
            if (b.zoneOf(ap) != z) continue;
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

fn zoneChar(z: BarZone) u8 {
    return switch (z) {
        .left => 'L',
        .center => 'C',
        .right => 'R',
        .off => 'O',
    };
}

fn parseZoneChar(ch: u8) ?BarZone {
    return switch (ch) {
        'L', 'l' => .left,
        'C', 'c' => .center,
        'R', 'r' => .right,
        else => null,
    };
}

pub fn parseLayout(b: *Bar, raw: []const u8) bool {
    var islands: [max_islands]BarIsland = @splat(.{});
    var island_n: u8 = 0;
    var slots: [max_slots]BarSlot = @splat(.{});
    var slot_n: u8 = 0;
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
        if (pos < head.len and head[pos] == '(' and head[head.len - 1] == ')') {
            label_slice = head[pos + 1 .. head.len - 1];
        } else if (pos < head.len) return false;
        islands[island_n] = .{ .zone = zone, .accent = accent };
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
    b.custom_layout = true;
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
    for (0..n_isl) |ii| {
        if (ii > 0) w.writeAll(" | ") catch break;
        const isl = &b.islands_def[ii];
        w.writeByte(zoneChar(isl.zone)) catch break;
        if (isl.accent) w.writeByte('!') catch break;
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
