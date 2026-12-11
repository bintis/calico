// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Segmented Floating Capsule ("Island") Bar renderer for `[bar] islands = true`
//! (or the pill appearance shape when the key is missing). bar_shape.zig gives the outline.
//! inspired by classic Waybar `group/pill`, HyprPanel, and Noctalia island bars.
//! - Transparent background between islands (`alpha = 0` < `ignore_alpha = 0.12`
//!   so Hyprland blurs only inside each floating frosted capsule).
//! - Each functional region sits in its own stadium capsule separated by crisp
//!   8 px air gaps; consecutive system-status controls (`ime`, `tiling`, `volume`,
//!   `network`, `notifications`) group cleanly into one Control Capsule.
//! - Syncs Wayland input rectangles to the union of visible capsules so gaps
//!   between islands are genuine click-through space.
const std = @import("std");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const ui_mod = @import("../ui/ui.zig");
const popup_mod = @import("popup.zig");
const traybar = @import("traybar.zig");
const bar_mod = @import("bar.zig");
const bar_slots = @import("bar_slots.zig");
const bar_shape = @import("bar_shape.zig");

const Bar = bar_mod.Bar;
const Applet = bar_mod.Applet;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Page = popup_mod.Page;

/// The style of the islands. The custom style follows the configuration first.
fn islandStyle(b: *const Bar) bar_shape.Style {
    const cfg = &b.shell.config.current;
    bar_shape.useCustom(cfg.bar.custom_shape.slice(), cfg.bar.custom_end);
    return cfg.barStyle();
}

const edge_margin: f32 = 10;
const island_gap: f32 = 8;
const inner_gap: f32 = 2;

const SegKind = enum(u8) { applet_cluster, plugin };

const SlotItem = struct {
    slot_idx: u8 = 0,
    kind: config.AppletKind = .spacer,
    arg: config.FixedText(32) = .{},
};

pub const Segment = struct {
    kind: SegKind = .applet_cluster,
    slots: [16]SlotItem = @splat(.{}),
    slot_n: usize = 0,
    plugin_idx: usize = 0,
    pad_x: f32 = 6,
    content_w: f32 = 0,
    island_w: f32 = 0,
    accent: bool = false,
    custom_island: bool = false,
    /// The index of the island in the layout of the user.
    island: u8 = 0,
};

/// Grouping key: consecutive status-cluster items share one Control Capsule;
/// every other functional region forms its own distinct floating island.
pub fn islandGroup(a: Applet) u8 {
    return switch (a) {
        .launcher => 1,
        .workspaces => 2,
        .apps => 3,
        .clock => 4,
        .media => 5,
        .tray => 6,
        .resources => 7,
        .ime, .tiling, .volume, .network, .notifications => 8,
        .power => 9,
        .weather => 10,
        .battery => 8,
    };
}

fn measurePillApplet(ui: *Ui, b: *const Bar, a: Applet, clock_text: []const u8) f32 {
    if (a == .tray) return traybar.measureTight(b);
    return bar_mod.measureApplet(ui, b, a, clock_text);
}

fn collectZoneSegments(
    ui: *Ui,
    b: *const Bar,
    zone: config.BarZone,
    clock_text: []const u8,
    island_h: f32,
    plugins_first: bool,
    out: *[16]Segment,
) usize {
    const sh = b.shell;
    const bar_cfg = sh.config.current.bar;
    if (bar_cfg.custom_layout) {
        return collectCustomZoneSegments(ui, b, zone, clock_text, island_h, out);
    }
    var n: usize = 0;

    if (plugins_first) n = appendPluginSegs(ui, b, zone, out, n);

    const all = &bar_cfg.item_order;
    var last_group: u8 = 0;
    for (all) |a| {
        if (bar_mod.zoneOf(bar_cfg, a) != zone) continue;
        const aw = measurePillApplet(ui, b, a, clock_text);
        if (aw <= 0) continue;
        const grp = islandGroup(a);
        const merge = grp == 8 and last_group == 8 and n > 0 and
            out[n - 1].kind == .applet_cluster and out[n - 1].slot_n < out[n - 1].slots.len;
        if (merge) {
            const seg = &out[n - 1];
            seg.slots[seg.slot_n] = .{ .kind = config.Config.Bar.appletToKind(a) };
            seg.slot_n += 1;
            seg.content_w += inner_gap + aw;
            seg.island_w = seg.content_w + 2 * seg.pad_x;
        } else if (n < out.len) {
            const is_icon_only = a == .launcher or a == .power;
            const px: f32 = if (a == .clock)
                0
            else if (is_icon_only)
                2
            else
                7;
            const iw = if (is_icon_only)
                @max(island_h, aw + 2 * px)
            else
                aw + 2 * px;
            var seg: Segment = .{
                .kind = .applet_cluster,
                .slot_n = 1,
                .pad_x = px,
                .content_w = aw,
                .island_w = @ceil(iw),
            };
            seg.slots[0] = .{ .kind = config.Config.Bar.appletToKind(a) };
            out[n] = seg;
            n += 1;
        }
        last_group = grp;
    }

    if (!plugins_first) n = appendPluginSegs(ui, b, zone, out, n);
    // Slanted or pointed ends take room. Make each island wider by that room on each side.
    const style = islandStyle(b);
    const extra = 2 * bar_shape.inset(style, island_h, (island_h - theme.item_height) / 2);
    for (out[0..n]) |*seg| seg.island_w += extra;
    return n;
}

fn collectCustomZoneSegments(
    ui: *Ui,
    b: *const Bar,
    zone: config.BarZone,
    clock_text: []const u8,
    island_h: f32,
    out: *[16]Segment,
) usize {
    const bar_cfg = b.shell.config.current.bar;
    const lay = bar_cfg.resolvedLayout(false);
    var n: usize = 0;
    for (0..lay.island_count) |ii| {
        const isl = &lay.islands[ii];
        if (isl.zone != zone or n >= out.len) continue;
        var seg: Segment = .{
            .kind = .applet_cluster,
            .custom_island = true,
            .accent = isl.accent,
            .island = @intCast(ii),
        };
        for (0..lay.slot_count) |si| {
            const sl = &lay.slots[si];
            if (sl.island != ii or seg.slot_n >= seg.slots.len) continue;
            const aw = if (sl.kind == .tray)
                traybar.measureTight(b)
            else
                bar_slots.measureKind(ui, b, sl.kind, sl.arg.slice(), clock_text);
            if (aw <= 0) continue;
            if (seg.slot_n > 0) seg.content_w += inner_gap;
            seg.content_w += aw;
            seg.slots[seg.slot_n] = .{ .slot_idx = @intCast(si), .kind = sl.kind };
            seg.slots[seg.slot_n].arg.set(sl.arg.slice());
            seg.slot_n += 1;
        }
        if (seg.slot_n == 0) continue;
        const first_k = seg.slots[0].kind;
        const one_icon = seg.slot_n == 1 and (first_k == .launcher or first_k == .power);
        seg.pad_x = if (seg.slot_n == 1 and first_k == .clock)
            0
        else if (one_icon)
            2
        else
            7;
        const base_w = if (one_icon)
            @max(island_h, seg.content_w + 4)
        else
            seg.content_w + 2 * seg.pad_x;
        seg.island_w = @ceil(base_w);
        out[n] = seg;
        n += 1;
    }
    const style = islandStyle(b);
    const extra = 2 * bar_shape.inset(style, island_h, (island_h - theme.item_height) / 2);
    for (out[0..n]) |*seg| seg.island_w += extra;
    return n;
}

fn appendPluginSegs(
    ui: *Ui,
    b: *const Bar,
    zone: config.BarZone,
    out: *[16]Segment,
    start_n: usize,
) usize {
    const sh = b.shell;
    var n = start_n;
    for (sh.plugins.slice(), 0..) |*p, i| {
        if (!p.isApplet() or p.zone != zone) continue;
        if (n >= out.len) break;
        const pw = bar_mod.pluginItemW(ui, p);
        out[n] = .{
            .kind = .plugin,
            .plugin_idx = i,
            .pad_x = 4,
            .content_w = pw.w,
            .island_w = @ceil(pw.w + 8),
        };
        n += 1;
    }
    return n;
}

/// Nested look: gap between two capsules of a tray, the room at the two
/// ends of the tray, and the room above and below a capsule.
const tray_gap: f32 = 3;
const tray_pad: f32 = 4;
const tray_inset: f32 = 3;

fn nested(b: *const Bar) bool {
    return b.shell.config.current.bar.look(false) == .nested;
}

/// Width of the islands of one zone with their gaps. The nested look adds
/// the two ends of the tray.
fn totalZoneWidth(segs: []const Segment, nest: bool) f32 {
    if (segs.len == 0) return 0;
    const gap: f32 = if (nest) tray_gap else island_gap;
    var total: f32 = if (nest) 2 * tray_pad else 0;
    for (segs, 0..) |s, i| {
        if (i > 0) total += gap;
        total += s.island_w;
    }
    return total;
}

/// One capsule in a tray (nested look). A capsule with accent has the
/// accent color as its fill.
fn drawInner(ui: *Ui, b: *Bar, r: Rect, accent: bool) void {
    const in: Rect = .{ .x = r.x, .y = r.y + tray_inset, .w = r.w, .h = r.h - 2 * tray_inset };
    const tint: f32 = if (theme.is_light) 0.07 else 0.10;
    const fill = if (accent) theme.accent else theme.alpha(theme.text_primary, tint);
    bar_shape.flat(ui, in, islandStyle(b), fill);
}

const Color = @TypeOf(theme.text_primary);

/// The text colors of the theme, saved while a capsule with the accent
/// fill draws its content. The applets read the colors from the theme, so
/// the capsule changes them for the time of that draw.
const Ink = struct {
    primary: Color,
    secondary: Color,
    tertiary: Color,
    accent: Color,

    fn onAccent() Ink {
        const saved: Ink = .{
            .primary = theme.text_primary,
            .secondary = theme.text_secondary,
            .tertiary = theme.text_tertiary,
            .accent = theme.accent,
        };
        theme.text_primary = theme.on_accent;
        theme.text_secondary = theme.alpha(theme.on_accent, 0.86);
        theme.text_tertiary = theme.alpha(theme.on_accent, 0.66);
        theme.accent = theme.on_accent;
        return saved;
    }

    fn restore(i: Ink) void {
        theme.text_primary = i.primary;
        theme.text_secondary = i.secondary;
        theme.text_tertiary = i.tertiary;
        theme.accent = i.accent;
    }
};

/// The geometry of the row of islands, the same for each zone.
const Row = struct {
    island_y: f32,
    island_h: f32,
    item_y: f32,
    clock_text: []const u8,
    nest: bool,
};

/// Draws the islands of one zone from x to the right. An island that ends
/// after max_x is not drawn. The nested look draws one tray for the zone
/// and the islands as capsules in it.
fn drawZone(ui: *Ui, b: *Bar, segs: []const Segment, x: f32, max_x: f32, row: Row) void {
    const gap: f32 = if (row.nest) tray_gap else island_gap;
    const pad: f32 = if (row.nest) tray_pad else 0;
    const lim = max_x - pad;
    if (row.nest) {
        // The tray is as wide as the capsules that fit.
        var end = x + pad;
        var n: usize = 0;
        for (segs) |seg| {
            const at = if (n > 0) end + gap else end;
            if (at + seg.island_w > lim + 1) continue;
            end = at + seg.island_w;
            n += 1;
        }
        if (n == 0) return;
        const tw = end + pad - x;
        const tray: Rect = .{ .x = @round(x), .y = row.island_y, .w = tw, .h = row.island_h };
        drawIsland(ui, b, tray);
    }
    var cx = x + pad;
    for (segs) |seg| {
        const w = drawSegment(ui, b, seg, cx, lim, row);
        if (w > 0) cx += w + gap;
    }
}

fn drawIslandFill(ui: *Ui, b: *Bar, r: Rect, fill: Color) void {
    const style = islandStyle(b);
    bar_shape.draw(ui, r, style, fill);
    if (b.island_n < b.islands.len) {
        b.islands[b.island_n] = bar_shape.hitRect(style, r);
        b.island_n += 1;
    }
}

fn drawIsland(ui: *Ui, b: *Bar, r: Rect) void {
    var fill = theme.glass_l2;
    fill[3] = @max(fill[3], 0.56);
    drawIslandFill(ui, b, r, fill);
}

fn drawOnePlugin(ui: *Ui, b: *Bar, idx: usize, x: f32, item_y: f32) void {
    const sh = b.shell;
    if (idx >= sh.plugins.n) return;
    const p = &sh.plugins.items[idx];
    const txt = if (p.text.len > 0) p.text.slice() else p.title();
    const pw = bar_mod.pluginItemW(ui, p);
    const w = pw.w;
    const bw = pw.bw;
    const r: Rect = .{ .x = x, .y = item_y, .w = w, .h = theme.item_height };
    const rad = theme.controlRadius(r.h);
    const bg_hex: u24 = if (theme.is_light) 0xF5F2EB else 0x161820;
    const acc = if (p.accent_hex) |hx|
        theme.rgb(theme.ensureContrast(hx, bg_hex, 3.5), 1)
    else
        theme.accent;
    _ = ui.button(bar_mod.id_plugin_base + @as(u32, @intCast(idx)), r, rad);
    const ic_nm = if (p.out_icon.len > 0) p.out_icon.slice() else p.icon.slice();
    _ = ic_nm;
    if (p.icon_only) {
        bar_mod.pluginGlyph(ui, sh, p, ui_mod.centered(r, 16, 16), acc);
        bar_mod.pluginDot(ui, p, r);
        return;
    }
    const ic_r: Rect = .{ .x = r.x + 7, .y = r.y + (r.h - 13) / 2, .w = 13, .h = 13 };
    bar_mod.pluginGlyph(ui, sh, p, ic_r, acc);
    const tr: Rect = .{ .x = r.x + 23, .y = r.y, .w = @max(0, w - 28 - bw), .h = r.h };
    ui.fitted(tr, txt, theme.caption, theme.text_primary, .medium, .start);
    if (p.badge.len > 0) {
        const br: Rect = .{
            .x = r.x + w - bw - 4,
            .y = r.y + (r.h - 14) / 2,
            .w = bw,
            .h = 14,
        };
        ui.box(0, br, theme.controlRadius(14), acc);
        ui.label(br, p.badge.slice(), 9, theme.on_accent, .bold, .center);
    }
}

fn drawSegment(ui: *Ui, b: *Bar, seg: Segment, x: f32, max_x: f32, row: Row) f32 {
    if (x + seg.island_w > max_x + 1) return 0;
    const item_y = row.item_y;
    const clock_text = row.clock_text;
    const ir: Rect = .{ .x = @round(x), .y = row.island_y, .w = seg.island_w, .h = row.island_h };
    const hot = if (seg.custom_island)
        seg.accent
    else blk: {
        const leg = if (seg.slot_n > 0) bar_slots.kindToApplet(seg.slots[0].kind) else null;
        break :blk row.nest and seg.kind == .applet_cluster and
            leg != null and islandGroup(leg.?) == 8;
    };
    if (row.nest)
        drawInner(ui, b, ir, hot)
    else if (hot)
        drawIslandFill(ui, b, ir, theme.alpha(theme.accent, 0.90))
    else
        drawIsland(ui, b, ir);
    const ink: ?Ink = if (hot) Ink.onAccent() else null;
    defer if (ink) |i| i.restore();
    if (seg.kind == .plugin) {
        drawOnePlugin(ui, b, seg.plugin_idx, ir.x + seg.pad_x, item_y);
        return seg.island_w;
    }
    const start_x = ir.x + @round((ir.w - seg.content_w) * 0.5);
    var cur_x = start_x;
    for (seg.slots[0..seg.slot_n], 0..) |sl, i| {
        if (i > 0) cur_x += inner_gap;
        const w: f32 = if (sl.kind == .tray)
            traybar.drawTight(ui, b, cur_x)
        else if (seg.custom_island)
            bar_slots.drawKind(
                ui,
                b,
                sl.slot_idx,
                sl.kind,
                sl.arg.slice(),
                cur_x,
                item_y,
                clock_text,
                ir.x + ir.w,
            )
        else if (bar_slots.kindToApplet(sl.kind)) |ap|
            bar_mod.drawApplet(ui, b, ap, cur_x, item_y, clock_text, ir.x + ir.w)
        else
            0;
        cur_x += w;
    }
    return seg.island_w;
}

/// Height of a floating island with no height of its own.
pub fn floatHeight(isl: *const config.BarIsland) f32 {
    const min_h = theme.item_height + 4;
    return if (isl.h == 0) theme.item_height + 8 else @max(min_h, @as(f32, @floatFromInt(isl.h)));
}

/// The floating islands of the layout (zone `.off`) that have applets.
pub fn floatSegments(ui: *Ui, b: *const Bar, clock_text: []const u8, out: *[16]Segment) usize {
    return collectCustomZoneSegments(ui, b, .off, clock_text, theme.item_height + 8, out);
}

/// Draws one floating island at the origin of its own surface
/// (surfaces/island_float.zig). `seg` null: the island has no applet.
pub fn drawFloat(ui: *Ui, b: *Bar, seg: ?Segment, clock_text: []const u8) void {
    const keep = b.island_n;
    defer b.island_n = keep;
    const s = seg orelse return drawIsland(ui, b, ui.bounds());
    var fit = s;
    fit.island_w = ui.width;
    _ = drawSegment(ui, b, fit, 0, ui.width, .{
        .island_y = 0,
        .island_h = ui.height,
        .item_y = @round((ui.height - theme.item_height) / 2),
        .clock_text = clock_text,
        .nest = false,
    });
}

pub fn build(ui: *Ui, b: *Bar, clock_text: []const u8) void {
    const sh = b.shell;
    const bar_cfg = sh.config.current.bar;
    const h = ui.height;
    const nest = nested(b);
    // The tray of the nested look is higher: the capsules in it need room.
    const island_h = if (nest)
        @min(h - 2, @max(theme.item_height + 8, h - 6))
    else
        @max(theme.item_height + 4, h - 10);
    const island_y = @round((ui.height - island_h) / 2);
    const item_y = @round((ui.height - theme.item_height) / 2);
    const open = sh.popup.openPage();
    b.island_n = 0;

    const sd_side = bar_cfg.show_desktop;
    const sd_w: f32 = if (sd_side != .off) 10 else 0;
    b.center_avail = @max(@as(f32, 240), ui.width * 0.44);

    var left_segs: [16]Segment = undefined;
    const left_n = collectZoneSegments(ui, b, .left, clock_text, island_h, false, &left_segs);
    const left_w = totalZoneWidth(left_segs[0..left_n], nest);

    var right_segs: [16]Segment = undefined;
    const right_n = collectZoneSegments(ui, b, .right, clock_text, island_h, true, &right_segs);
    const right_w = totalZoneWidth(right_segs[0..right_n], nest);

    const right_edge: f32 = if (sd_side == .right)
        ui.width - edge_margin - sd_w - island_gap
    else
        ui.width - edge_margin;
    const left_start: f32 = if (sd_side == .left) edge_margin + sd_w + island_gap else edge_margin;
    const side_need = @max(left_start + left_w, (ui.width - right_edge) + right_w);
    b.center_avail = @max(
        @as(f32, 160),
        @min(ui.width * 0.56, ui.width - 2 * side_need - 2 * island_gap),
    );

    var center_segs: [16]Segment = undefined;
    const center_n = collectZoneSegments(ui, b, .center, clock_text, island_h, false, &center_segs);
    const center_w = totalZoneWidth(center_segs[0..center_n], nest);
    const center_x0 = @round((ui.width - center_w) / 2);

    const row: Row = .{
        .island_y = island_y,
        .island_h = island_h,
        .item_y = item_y,
        .clock_text = clock_text,
        .nest = nest,
    };
    const left_lim = if (center_n > 0)
        @max(left_start + 40, center_x0 - island_gap)
    else
        ui.width - edge_margin;
    // Left floating capsule islands.
    drawZone(ui, b, left_segs[0..left_n], left_start, left_lim, row);
    // Center floating capsule island(s).
    drawZone(ui, b, center_segs[0..center_n], center_x0, ui.width - edge_margin, row);
    // Right floating capsule islands.
    drawZone(ui, b, right_segs[0..right_n], right_edge - right_w, right_edge, row);

    // Show Desktop floating vertical capsule nub at one end of the bar.
    if (sd_side != .off) {
        const nub: Rect = .{
            .x = if (sd_side == .left) edge_margin else ui.width - edge_margin - sd_w,
            .y = island_y + 2,
            .w = sd_w,
            .h = @max(14, island_h - 4),
        };
        const sd_id = @backingInt(bar_mod.Id.show_desktop);
        b.anchors[sd_id] = nub;
        const pressed = ui.pressed == sd_id;
        const hovered = ui.hover == sd_id;
        var fill = theme.glass_l2;
        fill[3] = @max(fill[3], 0.56);
        const col = if (pressed) theme.pressed else if (hovered) theme.hover else fill;
        const nub_style = islandStyle(b);
        const nub_rad = if (nub_style == .rect) 0 else nub.w * 0.5;
        if (theme.is_liquid) {
            ui.drawLiquidChrome(nub, nub_rad, col, .l1, false);
        } else {
            ui.blur(nub, nub_rad);
            ui.boxEdge(0, nub, nub_rad, col, theme.rim_l1);
        }
        ui.hit(nub, sd_id);
        if (b.island_n < b.islands.len) {
            b.islands[b.island_n] = nub;
            b.island_n += 1;
        }
    }

    if (open != .none) if (Page.barItem(open)) |id| {
        const r = if (b.active_slot) |as|
            b.slot_rects[as]
        else
            b.anchor(@fromBackingInt(@intCast(id)));
        if (r.w > 0 and b.shell.popup.output == b.output) {
            ui.box(0, r, theme.controlRadius(r.h), theme.hover);
        }
    };

    b.syncPillInput(true);
}

test "bar_pill separates regional islands and clusters system status icons" {
    try std.testing.expect(islandGroup(.launcher) != islandGroup(.workspaces));
    try std.testing.expect(islandGroup(.workspaces) != islandGroup(.apps));
    try std.testing.expect(islandGroup(.tray) != islandGroup(.resources));
    try std.testing.expect(islandGroup(.resources) != islandGroup(.volume));
    try std.testing.expect(islandGroup(.power) != islandGroup(.notifications));
    try std.testing.expectEqual(islandGroup(.ime), islandGroup(.tiling));
    try std.testing.expectEqual(islandGroup(.tiling), islandGroup(.volume));
    try std.testing.expectEqual(islandGroup(.volume), islandGroup(.network));
    try std.testing.expectEqual(islandGroup(.network), islandGroup(.notifications));
}
