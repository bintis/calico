// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The dock (design 2.4, 5.4, 5.10): customizable glass/pill/full/minimal dock
//! at the bottom, left, or right of each output. Pinned applications, running
//! applications (grouped by window class), minimized windows,
//! and the app library button. Icons magnify under the pointer; clicks trigger
//! focus, Genie minimize/restore, or app launch with bounce animation.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const zui = @import("zui");
const theme = @import("../theme.zig");
const loop = @import("../core/loop.zig");
const surface_mod = @import("../core/surface.zig");
const ui_mod = @import("../ui/ui.zig");
const comp_mod = @import("../compositor/api.zig");
const apps_mod = @import("../services/apps.zig");
const timer_mod = @import("../core/timer.zig");
const config = @import("../core/config.zig");
const menu_mod = @import("menu.zig");
const bar_dock = @import("bar_dock.zig");
const bar_shape = @import("bar_shape.zig");
const dock_capsule = @import("dock_capsule.zig");
const dock_layout = @import("dock_layout.zig");
const dock_row = @import("dock_row.zig");
const dock_ws = @import("dock_ws.zig");
const bar_menu = @import("bar_menu.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// Pinned applications without a [dock] pins key in shell.toml.
pub const default_pins = config.default_pins;
const default_list = config.Pins.fromList(&default_pins);

pub const pad: f32 = 8;
const gap = dock_layout.gap;
pub const max_items = 64;
/// The names of the applications ([dock] labels): the size, the room at their ends,
/// and the largest width.
const label_size: f32 = 13;
const label_pad: f32 = 10;
const label_max: f32 = 140;
/// The largest part of the output that the Dock takes before it shows pages.
const page_share: f32 = 0.55;
/// Thickness of the edge strip that reveals a hidden dock again.
const handle: f32 = 4;
const grace_ms = 1000;
const dock_tag = ui_mod.tag("dock.glass", 0);

const act_launch: u32 = 1;
const act_pin: u32 = 2;
const act_maximize: u32 = 3;
const act_minimize: u32 = 4;
const act_restore: u32 = 5;
const act_close: u32 = 6;
const act_ws_base: u32 = 100;

var ws_submenu_entries = blk: {
    var e: [8]menu_mod.Entry = undefined;
    for (&e, act_ws_base..) |*x, id| x.* = .{ .id = @intCast(id), .label = "", .icon = .window };
    break :blk e;
};
/// Label storage of the workspace submenu.
var ws_submenu_labels: [ws_submenu_entries.len][48]u8 = undefined;

/// The workspace submenu with labels in the current language.
fn wsSubmenuEntries() []const menu_mod.Entry {
    for (
        &ws_submenu_entries,
        0..,
    ) |*e, i| e.label = i18n.print(&ws_submenu_labels[i], "surfaces.ws.name", .{i + 1});
    return &ws_submenu_entries;
}

const Geo = struct {
    icon: f32,
    icon_max: f32,
    height: f32,
    margin: f32,
    surface_h: f32,
    hide_dy: f32,

    fn of(size: u16, margin_px: u16) Geo {
        const icon: f32 = @floatFromInt(size);
        const icon_max = @round(icon * 76 / 52);
        const height = icon + 2 * pad;
        const m: f32 = @floatFromInt(margin_px);
        return .{
            .icon = icon,
            .icon_max = icon_max,
            .height = height,
            .margin = m,
            .surface_h = icon_max + 2 * pad + m + 36,
            .hide_dy = height + m + 24,
        };
    }
};

/// The space between the screen edge and the Dock body. A full-width Dock has no space.
fn edgeMargin(full: bool, g: Geo) f32 {
    return if (full) 0 else g.margin;
}

/// The height of the Dock body.
pub fn bodyHeight(cfg: *const config.Config.Dock) f32 {
    return Geo.of(cfg.icon_size, cfg.margin).height;
}

/// The distance from the screen edge to the far side of the Dock body.
pub fn reach(cfg: *const config.Config.Dock) u32 {
    const g = Geo.of(cfg.icon_size, cfg.margin);
    return @intFromFloat(@ceil(edgeMargin(cfg.style == .full, g) + g.height));
}

/// The thickness of a strip at the Dock edge that holds a body of the Dock height and
/// its shadow. The bar beside the Dock is this strip (bar_dock.zig).
pub fn bandThickness(cfg: *const config.Config.Dock) u32 {
    return reach(cfg) + @as(u32, @intFromFloat(theme.shadow_margin));
}

/// The outline that [bar] style gives to the Dock body and to the panels beside it.
/// Null: the Dock has its own look ([dock] style and radius, the appearance shape).
fn bodyStyle(cfg: *const config.Config) ?bar_shape.Style {
    if (!cfg.barBeside() or cfg.dock.style == .minimal) return null;
    const style = cfg.bar.style orelse return null;
    if (style == .custom) bar_shape.useCustom(cfg.bar.custom_shape.slice(), cfg.bar.custom_end);
    return style;
}

/// True when the body has a polygon outline ([bar] style).
pub fn hasPolygon(cfg: *const config.Config) bool {
    return polygon(cfg) != null;
}

fn polygon(cfg: *const config.Config) ?bar_shape.Style {
    const style = bodyStyle(cfg) orelse return null;
    return if (bar_shape.isPolygon(style)) style else null;
}

/// The room between the end of a body and its content. Slanted and pointed ends need more.
pub fn endPad(cfg: *const config.Config) f32 {
    const style = polygon(cfg) orelse return pad;
    return pad + bar_shape.inset(style, bodyHeight(&cfg.dock), pad);
}

/// The corner radius of a Dock body of height `h`.
pub fn bodyRadius(all: *const config.Config, h: f32) f32 {
    const cfg = &all.dock;
    if (bodyStyle(all)) |style| return switch (style) {
        .pill => h / 2,
        else => 0,
    };
    if (theme.shape == .rect) return 0;
    if (theme.shape == .pill) return h / 2;
    return switch (cfg.style) {
        .full => 0,
        .pill => h / 2,
        .glass, .minimal => @min(h / 2, @as(f32, @floatFromInt(cfg.radius))),
    };
}

/// The corner radius of a plate as high as an icon. The plate and the body have the
/// same center of the corner, so the room between the two outlines is constant.
pub fn plateRadius(cfg: *const config.Config) f32 {
    if (polygon(cfg) != null) return 8;
    const rad = bodyRadius(cfg, bodyHeight(&cfg.dock));
    return if (rad <= 0) 0 else @max(4, rad - pad);
}

/// The room between the end of such a plate and its text. Round ends need more.
pub fn plateInset(cfg: *const config.Config) f32 {
    return @max(10, @round(0.54 * plateRadius(cfg)));
}

fn bodyOpacity(cfg: *const config.Config.Dock) f32 {
    return std.math.clamp(@as(f32, @floatFromInt(cfg.opacity)) / 100.0, 0.3, 1.0);
}

/// The fill color of the Dock body.
pub fn bodyFill(cfg: *const config.Config.Dock) zui.Color {
    const op = bodyOpacity(cfg);
    if (cfg.style == .pill) {
        return theme.alpha(theme.glass_l3, std.math.clamp(theme.glass_l3[3] * op, 0.38, 0.98));
    }
    return theme.alpha(theme.glass_l2, std.math.clamp(theme.glass_l2[3] * op, 0.28, 0.96));
}

/// Draw a Dock body in `r`: the shadow, the fill, the outline and the rim. The panels of
/// the bar beside the Dock use the same body (bar_beside.zig). The minimal style has
/// no body.
pub fn drawBody(ui: *Ui, r: Rect, all: *const config.Config) void {
    drawBodyAt(ui, r, all, 0);
}

/// The fill of a body with the solid material mixed in by `solid` (0 to 1).
pub fn solidFill(cfg: *const config.Config.Dock, solid: f32) zui.Color {
    var fill = bodyFill(cfg);
    fill[3] += (@max(fill[3], 0.9) - fill[3]) * std.math.clamp(solid, 0, 1);
    return fill;
}

/// Draw a Dock body with fused ends (bar_beside.zig). `ext`: the body reaches
/// this far past its left and its right end, and the end cuts it there. So a
/// fused end is flat and the body runs on into the body next to it.
pub fn drawBodyFused(ui: *Ui, r: Rect, all: *const config.Config, solid: f32, ext: [2]f32) void {
    if (ext[0] <= 0 and ext[1] <= 0) return drawBodyAt(ui, r, all, solid);
    const far: f32 = 2 * theme.shadow_margin;
    const x0 = r.x - (if (ext[0] > 0) 0 else far);
    const x1 = r.x + r.w + (if (ext[1] > 0) 0 else far);
    const room: Rect = .{ .x = x0, .y = r.y - far, .w = x1 - x0, .h = r.h + 2 * far };
    ui.push(0, .{ .clip = .{ .rect = room } });
    defer ui.pop();
    const long: Rect = .{ .x = r.x - ext[0], .y = r.y, .w = r.w + ext[0] + ext[1], .h = r.h };
    drawBodyAt(ui, long, all, solid);
}

/// Draw a Dock body (see drawBody). `solid` (0 to 1): a window is under the
/// body, so the body is almost opaque and its shadow is darker. On glass the
/// window under the body makes the text hard to read.
pub fn drawBodyAt(ui: *Ui, r: Rect, all: *const config.Config, solid: f32) void {
    const cfg = &all.dock;
    const fill = solidFill(cfg, solid);
    if (polygon(all)) |style| return bar_shape.draw(ui, r, style, fill);
    const op = bodyOpacity(cfg) + (1 - bodyOpacity(cfg)) * std.math.clamp(solid, 0, 1);
    const rad = bodyRadius(all, @min(r.w, r.h));
    switch (cfg.style) {
        .glass, .pill => {
            if (theme.is_liquid) {
                ui.drawLiquidChrome(r, rad, fill, .l2, true);
                return;
            }
            ui.blur(r, rad);
            const blur: f32 = if (cfg.style == .pill) 22 else 20;
            const dark = theme.alpha(theme.drop_shadow, theme.drop_shadow[3] * op);
            ui.shadow(r, rad, dark, blur, 6);
            ui.boxEdge(0, r, rad, fill, theme.outline);
            const rim_hi = theme.alpha(theme.rim_top, theme.rim_top[3] * op);
            const rim_lo = theme.alpha(theme.rim_bottom, theme.rim_bottom[3] * op);
            ui.ring(r, rad, 1, &.{
                .{ .color = rim_hi, .position = 0 },
                .{ .color = rim_lo, .position = 1 },
            });
        },
        .full => {
            if (theme.is_liquid) {
                ui.drawLiquidChrome(r, 0, fill, .l1, false);
                return;
            }
            ui.blur(r, 0);
            ui.boxEdge(0, r, 0, fill, theme.outline);
        },
        .minimal => {},
    }
}

const Kind = dock_layout.Kind;

/// The motion to the shown place and to the hidden place. A spring keeps the
/// speed when the pointer comes back in the middle of a motion.
pub const Springs = struct { show: zui.Curve, hide: zui.Curve, delay_ms: f32 = 0 };

fn spring(stiffness: f32, damping: f32) zui.Curve {
    return .{ .spring = .{ .stiffness = stiffness, .damping = damping, .mass = 1 } };
}

/// The Dock comes first and settles softly. The islands follow it. They leave
/// first, and the Dock follows them. No hide motion goes past its end.
/// The time of the show motion of the Dock (dock_springs.show).
const reveal_ms: u64 = 320;
const dock_springs: Springs = .{ .show = spring(320, 29), .hide = spring(170, 26.2) };
pub const island_springs: Springs = .{ .show = spring(210, 24), .hide = spring(230, 30.4) };

const Item = struct {
    kind: Kind,
    app: ?*const apps_mod.App = null,
    class: []const u8 = "",
    title: []const u8 = "",
    address: []const u8 = "",
    windows: u8 = 0,
    focused: bool = false,
    pinned: bool = false,
    /// The width of the name (labels), measured in collect.
    label_w: f32 = 0,
};

pub const Dock = struct {
    shell: *Shell,
    output: *Output,
    surface: *Surface,
    position: config.DockPosition = .bottom,
    items: [max_items]Item = undefined,
    item_rects: [max_items]Rect = @splat(.{}),
    item_n: usize = 0,
    /// The items before `body_n` are in the body. The other items are in the second row.
    body_n: usize = 0,
    pointer_axis: ?f32 = null,
    /// How much the icons under the pointer are large: 0 (not) to 1. The value moves in
    /// some frames when the pointer comes and goes.
    mag: f32 = 0,
    /// The last place of the pointer. The large icons go back at this place.
    mag_axis: f32 = 0,
    /// The length of the body in the last build. 0: no build yet. A new number of items
    /// gives a new length, and the body moves to it in some frames.
    len_shown: f32 = 0,
    /// The time of the last build, for `mag` and `len_shown`.
    ease_ns: u64 = 0,
    rect: Rect = .{},
    hovered: ?usize = null,
    hidden: bool = false,
    /// The islands of the bar beside the Dock hold the Dock shown (`hold`).
    held: bool = false,
    inside: bool = false,
    grace: timer_mod.Timer = .{},
    hide_timer: timer_mod.Timer = .{},
    genie_reveal_timer: timer_mod.Timer = .{},
    genie_hold: bool = false,
    /// A window is under the strip of the Dock (coveredNow). The bodies then
    /// change to the solid material.
    covered: bool = false,
    /// The solid material of the Dock body in this build: 0 (glass) to 1.
    solid: f32 = 0,
    /// The room that an island beside the Dock asks for (askRoom). 0: none.
    ask: f32 = 0,
    /// The length that the capsule lends to the islands now (collect).
    lent: f32 = 0,
    /// The page of the applications that the Dock shows, and the number of pages (paginate).
    page: usize = 0,
    page_n: usize = 1,
    /// The glass of the last build that a fused bar keeps (Bar.fuse_lock): its start
    /// from the center of the surface, and its length.
    lock_dx: f32 = 0,
    lock_w: f32 = 0,
    /// The scale of the last build, for the width of the names (labels).
    scale: f32 = 1,
    /// The time when the Dock started to show. The islands fuse after the show (revealing).
    shown_ns: u64 = 0,
    last_canvas: ?*zui.Canvas = null,
    surface_span: u32 = 0,
    /// The main capsule, when the islands of the bar are beside the Dock.
    capsule: dock_capsule.State = .{},
    /// The workspace indicator, when the islands of the bar are beside the Dock.
    ws: dock_ws.State = .{},
    /// The second row that holds the applications ([dock] collapse_apps).
    row: dock_row.State = .{},
    g: Geo = Geo.of(52, 8),
    menu_entries: [12]menu_mod.Entry = undefined,
    menu_entry_n: usize = 0,
    menu_desktop_id: config.FixedText(128) = .{},
    menu_addr: config.FixedText(48) = .{},
    menu_min_addr: config.FixedText(48) = .{},

    pub fn create(shell: *Shell, output: *Output) !*Dock {
        const d = try shell.gpa.create(Dock);
        errdefer shell.gpa.destroy(d);
        const cfg = shell.config.current.dock;
        d.* = .{
            .shell = shell,
            .output = output,
            .surface = undefined,
            .position = cfg.position,
            .g = Geo.of(cfg.icon_size, cfg.margin),
        };
        d.surface_span = if (cfg.style == .full) 0 else d.desiredSpan();
        d.row.room = dock_row.room(d);
        d.surface = try Surface.create(shell, output, d.surfaceConfig(), .{ .context = d, .build = build, .event = event });
        d.surface.setInput(&.{});
        d.grace.init(&shell.loop, d, onGrace) catch {};
        d.hide_timer.init(&shell.loop, d, onHideTimer) catch {};
        d.genie_reveal_timer.init(&shell.loop, d, onGenieReveal) catch {};
        return d;
    }

    pub fn destroy(d: *Dock) void {
        if (d.shell.context_menu.isOpen() and d.shell.context_menu.context == @as(*anyopaque, @ptrCast(d))) {
            d.shell.context_menu.close();
        }
        d.grace.deinit(&d.shell.loop);
        d.hide_timer.deinit(&d.shell.loop);
        d.genie_reveal_timer.deinit(&d.shell.loop);
        d.surface.destroy();
        d.shell.gpa.destroy(d);
    }

    /// The length of the body with no large icon. Before the first build: an estimate.
    fn baseLength(d: *const Dock) f32 {
        if (d.item_n > 0) return d.itemsLength();
        const dock_cfg = &d.shell.config.current.dock;
        const pins = if (dock_cfg.pins) |*p| p else &default_list;
        const count = pins.n + @intFromBool(dock_cfg.show_library);
        const n: f32 = @floatFromInt(@max(1, count));
        const seps: f32 = if (pins.n > 0 and dock_cfg.show_library) 1 else 0;
        return n * d.g.icon + (n - 1) * gap + seps * (2 * gap + 1) + 2 * d.endRoom();
    }

    pub fn endRoom(d: *const Dock) f32 {
        return endPad(&d.shell.config.current);
    }

    /// The thickness of the surface. The second row needs room beyond the body.
    fn surfaceH(d: *const Dock) f32 {
        return d.g.surface_h + d.row.room;
    }

    /// The length of the body for the items of `collect`. A Dock with no items (no pins,
    /// no windows, no launcher button) is one icon long.
    fn itemsLength(d: *const Dock) f32 {
        return d.groupLength(0, d.body_n);
    }

    /// The length of the group of the items `lo` to `hi` (the body or the second row).
    /// A group with no items is one icon long.
    pub fn groupLength(d: *const Dock, lo: usize, hi: usize) f32 {
        if (hi <= lo) return d.g.icon + 2 * d.endRoom();
        return d.itemStart(hi - 1) + d.itemLen(hi - 1) + d.endRoom();
    }

    /// The length of an item with no magnification.
    fn itemLen(d: *const Dock, i: usize) f32 {
        return switch (d.items[i].kind) {
            .capsule => d.capsule.len,
            .workspaces => d.ws.len,
            .prev, .next => d.g.icon / 2,
            .app, .minimized => switch (d.labelMode()) {
                .icon => d.g.icon,
                .icon_name => d.g.icon + 2 * label_pad + d.items[i].label_w,
                .name => @max(d.g.icon, 2 * label_pad + d.items[i].label_w),
            },
            else => d.g.icon,
        };
    }

    /// The room of the separator before an item. The first item of a group has none.
    pub fn sepBefore(d: *const Dock, i: usize) f32 {
        const prev: ?Kind = if (i > 0 and i != d.body_n) d.items[i - 1].kind else null;
        return dock_layout.sepRoom(prev, d.items[i].kind);
    }

    /// The distance from the start of the group of an item to the item, with no
    /// magnification. The body holds the items before `body_n`, the second row the rest.
    fn itemStart(d: *const Dock, i: usize) f32 {
        const lo = if (i >= d.body_n) d.body_n else 0;
        var pos: f32 = d.endRoom() + d.sepBefore(lo);
        for (lo..i) |k| pos += d.itemLen(k) + gap + d.sepBefore(k + 1);
        return pos;
    }

    /// Fill `sizes` for the items `lo` to `hi` of a group at `start`. The icons grow
    /// only when `grows`. The main capsule and the workspace indicator do not grow.
    /// Returns the extra length.
    pub fn growSizes(
        d: *const Dock,
        sizes: *[max_items]f32,
        lo: usize,
        hi: usize,
        start: f32,
        grows: bool,
    ) f32 {
        var extra: f32 = 0;
        var cur = start + d.endRoom();
        for (lo..hi) |i| {
            cur += d.sepBefore(i);
            const len = d.itemLen(i);
            const kind = d.items[i].kind;
            const app = kind == .app or kind == .minimized;
            const big = grows and (kind == .library or (app and d.labelMode() == .icon));
            sizes[i] = if (big) d.sizeAt(cur + d.g.icon / 2) else len;
            extra += sizes[i] - len;
            cur += len + gap;
        }
        return extra;
    }

    /// The labels of the applications. A Dock at the left or the right shows icons only.
    fn labelMode(d: *const Dock) config.DockLabels {
        const along = d.position == .bottom or d.position == .top;
        return if (along) d.shell.config.current.dock.labels else .icon;
    }

    /// The name that an item of an application shows (labels and the tip).
    fn labelOf(it: *const Item) []const u8 {
        if (it.kind == .minimized) return it.title;
        return if (it.app) |a| a.name else it.class;
    }

    /// The largest extra length of the magnified icons.
    fn magExtra(d: *const Dock) f32 {
        return if (d.shell.config.current.dock.magnify) 3.2 * (d.g.icon_max - d.g.icon) else 0;
    }

    fn desiredSpan(d: *const Dock) u32 {
        const len = @max(d.baseLength(), dock_row.length(d));
        const raw: f32 = len + d.magExtra() + 120;
        const raw_u: u32 = @intFromFloat(@ceil(raw));
        const quantized: u32 = @max(@as(u32, 448), ((raw_u + 127) / 128) * 128);
        const out = d.output.logicalSize(d.shell);
        const axis_max: u32 = @max(
            1,
            @as(u32, @intFromFloat(@floor(
                if (d.position == .bottom or d.position == .top) out[0] else out[1],
            ))),
        );
        return @min(quantized, axis_max);
    }

    fn expectedAnchor(d: *const Dock, full: bool) u32 {
        const sm = surface_mod;
        const tb = sm.anchor_top | sm.anchor_bottom;
        const lr = sm.anchor_left | sm.anchor_right;
        return switch (d.position) {
            .bottom => if (full) sm.anchor_bottom | lr else sm.anchor_bottom,
            .top => if (full) sm.anchor_top | lr else sm.anchor_top,
            .left => if (full) sm.anchor_left | tb else sm.anchor_left,
            .right => if (full) sm.anchor_right | tb else sm.anchor_right,
        };
    }

    fn surfaceConfig(d: *const Dock) surface_mod.Config {
        const full = d.shell.config.current.dock.style == .full;
        const span = if (d.surface_span > 0) d.surface_span else d.desiredSpan();
        const thickness: u32 = @intFromFloat(d.surfaceH());
        return switch (d.position) {
            .bottom, .top => .{
                .namespace = theme.dock_namespace,
                .layer = .top,
                .anchor = d.expectedAnchor(full),
                .width = if (full) 0 else span,
                .height = thickness,
                .exclusive = d.exclusive(),
            },
            .left => .{
                .namespace = theme.dock_namespace,
                .layer = .top,
                .anchor = d.expectedAnchor(full),
                .width = thickness,
                .height = if (full) 0 else span,
                .exclusive = 0,
            },
            .right => .{
                .namespace = theme.dock_namespace,
                .layer = .top,
                .anchor = d.expectedAnchor(full),
                .width = thickness,
                .height = if (full) 0 else span,
                .exclusive = 0,
            },
        };
    }

    fn hiddenOffset(d: *const Dock) [2]f32 {
        return switch (d.position) {
            .bottom => .{ 0, d.g.hide_dy },
            .top => .{ 0, -d.g.hide_dy },
            .left => .{ -d.g.hide_dy, 0 },
            .right => .{ d.g.hide_dy, 0 },
        };
    }

    /// Dock glass rectangle in output-local logical coordinates.
    pub fn screenRect(d: *const Dock, out_w: f32, out_h: f32) Rect {
        const surface_w: f32 = if (d.surface.width > 0) @floatFromInt(d.surface.width) else out_w;
        const surface_h: f32 = if (d.surface.height > 0) @floatFromInt(d.surface.height) else out_h;
        const off_x: f32 = (out_w - surface_w) / 2;
        const off_y: f32 = (out_h - surface_h) / 2;
        return switch (d.position) {
            .bottom => .{
                .x = off_x + d.rect.x,
                .y = out_h - d.surfaceH() + d.rect.y,
                .w = d.rect.w,
                .h = d.rect.h,
            },
            .top => .{ .x = off_x + d.rect.x, .y = d.rect.y, .w = d.rect.w, .h = d.rect.h },
            .left => .{ .x = d.rect.x, .y = off_y + d.rect.y, .w = d.rect.w, .h = d.rect.h },
            .right => .{
                .x = out_w - d.surfaceH() + d.rect.x,
                .y = off_y + d.rect.y,
                .w = d.rect.w,
                .h = d.rect.h,
            },
        };
    }

    fn hideMode(d: *const Dock) config.Autohide {
        const sh = d.shell;
        return sh.config.current.dock.hideMode(bar_dock.active(sh));
    }

    /// The bar beside the Dock holds the exclusive zone of both (bar_dock.zig). The Dock
    /// must not move away from that zone.
    fn exclusive(d: *const Dock) i32 {
        return if (bar_dock.reserves(d.shell)) -1 else 0;
    }

    pub fn shouldHide(d: *const Dock, base_glass: Rect, surface_w: f32, surface_h: f32) bool {
        if (d.genie_hold or d.inside or d.held or d.grace.armed) return false;
        if (d.shell.preview.holdsDock(d.output)) return false;
        return switch (d.hideMode()) {
            .overlap => d.overlapped(base_glass, surface_w, surface_h),
            .always => true,
            .never => false,
        };
    }

    /// Move the group `tag` of the surface `s` to the hidden place or to the
    /// shown place, and fade it. `was`: the group is at the hidden place now.
    /// The Dock uses this motion, and the islands of the bar beside the Dock use
    /// it too (bar_dock.zig) with their own `springs`.
    pub fn slide(
        d: *const Dock,
        s: *Surface,
        tag: zui.Tag,
        was: bool,
        hide: bool,
        reopened: bool,
        springs: Springs,
    ) void {
        const off = d.hiddenOffset();
        if (hide != was) {
            const first = !hide and reopened;
            s.animateAfterBuild(tag, .{
                .property = .translation,
                .from = if (first) off else null,
                .to = if (hide) off else .{ 0, 0 },
                .duration_ms = 0,
                .delay_ms = springs.delay_ms,
                .curve = if (hide) springs.hide else springs.show,
            });
            s.animateAfterBuild(tag, .{
                .property = .opacity,
                .from = if (first) .{ 0, 0 } else null,
                .to = if (hide) .{ 0, 0 } else .{ 1, 1 },
                .duration_ms = if (hide) 260 else 160,
                .delay_ms = springs.delay_ms,
                .curve = if (hide) theme.exit else theme.out,
            });
        } else if (hide and reopened) {
            for ([_]zui.Property{ .translation, .opacity }) |property| {
                const at: [2]f32 = if (property == .translation) off else .{ 0, 0 };
                s.animateAfterBuild(tag, .{
                    .property = property,
                    .from = at,
                    .to = at,
                    .duration_ms = 1,
                    .curve = theme.out,
                });
            }
        }
    }

    /// The islands of the bar beside the Dock hold the Dock shown, as the pointer on the
    /// Dock does. The end of the hold starts the usual grace time.
    pub fn hold(d: *Dock, on: bool) void {
        if (d.held == on) return;
        d.held = on;
        if (on) {
            d.grace.cancel();
            d.hide_timer.cancel();
        } else {
            d.grace.after(grace_ms);
        }
        d.surface.invalidate();
    }

    /// The window preview no longer holds the Dock shown.
    pub fn previewClosed(d: *Dock) void {
        if (!d.inside and !d.grace.armed) d.grace.after(grace_ms);
    }

    fn setHidden(d: *Dock, hide: bool, reopened: bool) void {
        const was = d.hidden;
        if (was and !hide) d.shown_ns = loop.nowNs();
        d.hidden = hide;
        d.slide(d.surface, dock_tag, was, hide, reopened, dock_springs);
        if (d.hidden) {
            if (!d.hide_timer.armed) d.hide_timer.after(200);
        } else {
            d.hide_timer.cancel();
        }
    }

    /// The Dock plays its show motion now. The islands of the bar fuse only after it.
    pub fn revealing(d: *const Dock) bool {
        return loop.nowNs() -| d.shown_ns < reveal_ms * std.time.ns_per_ms;
    }

    /// Temporarily reveal an auto-hidden Dock so Genie minimize/restore funnels
    /// land on a visible Dock icon, then re-evaluate autohide after `hold_ms`.
    pub fn revealForGenie(d: *Dock, hold_ms: u64) void {
        d.genie_hold = true;
        d.genie_reveal_timer.after(hold_ms);
        d.hide_timer.cancel();
        const was_suspended = d.surface.canvas == null;
        if (d.hidden) {
            d.setHidden(false, was_suspended);
        } else if (was_suspended) {
            d.surface.invalidate();
        }
    }

    /// Keep a dormant hidden dock at 0 MiB VRAM when Hyprland updates do not reveal it.
    pub fn compChanged(d: *Dock) void {
        const covered = d.coveredNow();
        if (covered != d.covered) {
            d.covered = covered;
            d.surface.invalidate();
            if (d.output.bar) |b| b.surface.invalidate();
        }
        const idle = !d.inside and !d.held and !d.grace.armed and !d.genie_hold;
        if (d.surface.canvas == null and d.hidden and idle) {
            const autohide = d.hideMode();
            if (autohide == .always) return;
            if (autohide == .overlap) {
                d.collect();
                const surface_w: f32 = @floatFromInt(d.surface.width);
                const surface_h: f32 = @floatFromInt(d.surface.height);
                if (surface_w > 0 and surface_h > 0) {
                    const edge_m = edgeMargin(d.shell.config.current.dock.style == .full, d.g);
                    const vertical = (d.position == .left or d.position == .right);
                    const axis_total = if (vertical) surface_h else surface_w;
                    const base_len = d.baseLength();
                    const axis0 = (axis_total - base_len) / 2;
                    const base_glass: Rect = switch (d.position) {
                        .bottom => .{ .x = axis0, .y = surface_h - edge_m - d.g.height, .w = base_len, .h = d.g.height },
                        .top => .{ .x = axis0, .y = edge_m, .w = base_len, .h = d.g.height },
                        .left => .{ .x = edge_m, .y = axis0, .w = d.g.height, .h = base_len },
                        .right => .{ .x = surface_w - edge_m - d.g.height, .y = axis0, .w = d.g.height, .h = base_len },
                    };
                    if (d.overlapped(base_glass, surface_w, surface_h)) return;
                }
            }
        }
        d.surface.invalidate();
    }

    fn collect(d: *Dock) void {
        const sh = d.shell;
        const snap = sh.comp.snapshot;
        d.item_n = 0;
        const dock_cfg = &sh.config.current.dock;
        const beside = bar_dock.active(sh);
        const capsule = beside and d.capsule.want > 0;
        // With the islands of the bar beside the Dock, the workspace indicator and the
        // main capsule start the Dock.
        if (beside and d.ws.len > 0) d.add(.{ .kind = .workspaces });
        if (capsule) d.add(.{ .kind = .capsule });
        const body_end = d.item_n;
        const pins = if (dock_cfg.pins) |*p| p else &default_list;
        for (0..pins.n) |k| {
            const app = sh.apps.byId(pins.get(k)) orelse continue;
            d.add(.{ .kind = .app, .app = app, .pinned = true, .class = "" });
        }
        for (snap.clients) |cl| {
            if (!cl.mapped or cl.workspace.id == 0) continue;
            if (cl.special()) continue;
            const class = if (cl.class.len > 0) cl.class else cl.initialClass;
            const app = sh.apps.forClass(class);
            const focused = std.mem.eql(u8, cl.address, snap.active);
            var merged = false;
            for (d.items[0..d.item_n]) |*it| {
                if (it.kind != .app) continue;
                const same = if (app != null and it.app != null) it.app.? == app.? else std.ascii.eqlIgnoreCase(it.class, class);
                if (!same) continue;
                it.windows +|= 1;
                it.focused = it.focused or focused;
                if (it.class.len == 0) it.class = class;
                if (it.address.len == 0 or focused) it.address = cl.address;
                merged = true;
                break;
            }
            if (!merged) d.add(.{ .kind = .app, .app = app, .class = class, .title = cl.title, .address = cl.address, .windows = 1, .focused = focused });
        }
        for (snap.clients) |cl| {
            if (!cl.minimized()) continue;
            const class = if (cl.class.len > 0) cl.class else cl.initialClass;
            d.add(.{ .kind = .minimized, .app = sh.apps.forClass(class), .class = class, .title = cl.title, .address = cl.address });
        }
        // The launcher button is optional ([dock] show_library). It is the last item.
        if (dock_cfg.show_library) d.add(.{ .kind = .library });
        // In the second row mode, the body holds only the items before the applications.
        d.row.on = dock_row.on(d);
        d.body_n = if (d.row.on) body_end else d.item_n;
        d.capsule.len = 0;
        if (capsule) {
            const rest = d.itemsLength();
            const axis = d.output.logicalSize(sh)[0];
            const natural = dock_layout.capsuleLen(d.capsule.want, d.g.icon, rest, axis);
            // An island beside the Dock needs more room: the capsule lends its
            // text width first (bar_beside.lendRoom). The islands hide parts only
            // after that.
            d.capsule.len = if (d.ask > 0) @min(natural, d.g.icon) else natural;
            d.lent = natural - d.capsule.len;
        }
        if (d.labelMode() != .icon) for (d.items[0..d.item_n]) |*it| {
            if (it.kind != .app and it.kind != .minimized) continue;
            const w = sh.text.width(labelOf(it), label_size, .medium, d.scale);
            it.label_w = @min(label_max, @ceil(w));
        };
        d.paginate(body_end);
    }

    /// Too many applications for the room: the Dock grows to `page_share` of the
    /// output, then shows the applications in pages, with an arrow at each end.
    fn paginate(d: *Dock, lo: usize) void {
        d.page_n = 1;
        if (d.row.on or d.item_n <= lo) return;
        const max_len = d.output.logicalSize(d.shell)[0] * page_share;
        const len = d.itemsLength();
        if (len <= max_len) return;
        const lib = @intFromBool(d.items[d.item_n - 1].kind == .library);
        const hi = d.item_n - lib;
        const all = hi - lo;
        // The mean length of an application (with labels the lengths are not the same).
        var apps_len: f32 = 0;
        for (lo..hi) |k| apps_len += d.itemLen(k) + gap;
        const step = apps_len / @as(f32, @floatFromInt(all));
        const rest = len - apps_len + 2 * (d.g.icon / 2 + gap);
        const per: usize = @max(1, @as(usize, @intFromFloat(@max(0, (max_len - rest) / step))));
        if (per >= all) return;
        d.page_n = (all + per - 1) / per;
        d.page = @min(d.page, d.page_n - 1);
        const first = lo + d.page * per;
        const n = @min(per, hi - first);
        var keep: [max_items]Item = undefined;
        for (0..n) |k| keep[k] = d.items[first + k];
        const library = d.items[d.item_n - 1];
        d.item_n = lo;
        d.add(.{ .kind = .prev });
        for (keep[0..n]) |it| d.add(it);
        d.add(.{ .kind = .next });
        if (lib == 1) d.add(library);
        d.body_n = d.item_n;
    }

    /// An arrow of the pages: the next or the previous page, round.
    fn turnPage(d: *Dock, forward: bool) void {
        if (d.page_n < 2) return;
        d.page = if (forward) (d.page + 1) % d.page_n else (d.page + d.page_n - 1) % d.page_n;
        d.collect();
        d.surface.invalidate();
    }

    /// An island beside the Dock needs `ask` more units of room on one side.
    /// The Dock is in the middle, so a shorter body gives each side half.
    pub fn askRoom(d: *Dock, ask: f32) void {
        const on = ask > 0.5;
        if (on == (d.ask > 0)) return;
        d.ask = if (on) ask else 0;
        d.collect();
        d.surface.invalidate();
    }

    fn add(d: *Dock, item: Item) void {
        if (d.item_n == max_items) return;
        d.items[d.item_n] = item;
        d.item_n += 1;
    }

    /// True when a window of the shown workspaces overlaps the glass
    /// (layout coordinates from Hyprland).
    fn overlapped(d: *const Dock, glass: Rect, surface_w: f32, surface_h: f32) bool {
        const snap = d.shell.comp.snapshot;
        const mon = snap.monitor(d.output.nameText()) orelse return false;
        const sz = mon.logicalSize();
        const out_w = sz[0];
        const out_h = sz[1];
        const off_x: f32 = (out_w - surface_w) / 2;
        const off_y: f32 = (out_h - surface_h) / 2;
        const gx: f32 = @as(f32, @floatFromInt(mon.x)) + switch (d.position) {
            .bottom, .top => off_x + glass.x,
            .left => glass.x,
            .right => out_w - surface_w + glass.x,
        };
        const gy: f32 = @as(f32, @floatFromInt(mon.y)) + switch (d.position) {
            .bottom => out_h - surface_h + glass.y,
            .top => glass.y,
            .left, .right => off_y + glass.y,
        };
        return windowIn(snap, mon, .{ .x = gx, .y = gy, .w = glass.w, .h = glass.h });
    }

    /// True when a window of the shown workspaces of `mon` overlaps `r`
    /// (layout coordinates).
    fn windowIn(snap: comp_mod.Snapshot, mon: comp_mod.MonitorRow, r: Rect) bool {
        for (snap.clients) |cl| {
            if (!cl.mapped or cl.hidden) continue;
            const ws = cl.workspace.id;
            if (ws == 0 or (ws != mon.activeWorkspace.id and ws != mon.specialWorkspace.id)) continue;
            const x: f32 = @floatFromInt(cl.at[0]);
            const y: f32 = @floatFromInt(cl.at[1]);
            const w: f32 = @floatFromInt(cl.size[0]);
            const h: f32 = @floatFromInt(cl.size[1]);
            if (x < r.x + r.w and x + w > r.x and y < r.y + r.h and y + h > r.y) return true;
        }
        return false;
    }

    /// True when a window is under the strip of the Dock and the islands: the
    /// full width (or height) of the output at the Dock edge, as thick as the
    /// Dock surface.
    fn coveredNow(d: *const Dock) bool {
        const snap = d.shell.comp.snapshot;
        const mon = snap.monitor(d.output.nameText()) orelse return false;
        const sz = mon.logicalSize();
        const t: f32 = @floatFromInt(reach(&d.shell.config.current.dock));
        const mx: f32 = @floatFromInt(mon.x);
        const my: f32 = @floatFromInt(mon.y);
        const r: Rect = switch (d.position) {
            .bottom => .{ .x = mx, .y = my + sz[1] - t, .w = sz[0], .h = t },
            .top => .{ .x = mx, .y = my, .w = sz[0], .h = t },
            .left => .{ .x = mx, .y = my, .w = t, .h = sz[1] },
            .right => .{ .x = mx + sz[0] - t, .y = my, .w = t, .h = sz[1] },
        };
        return windowIn(snap, mon, r);
    }

    /// Output-local logical screen rectangle of the Dock icon corresponding to a window
    /// (used as the Genie minimize/restore target in bottom, left, and right orientations).
    pub fn iconRectForWindow(d: *Dock, cl: comp_mod.Client) Rect {
        const sh = d.shell;
        const out = d.output.logicalSize(sh);
        const out_w = out[0];
        const out_h = out[1];
        const icon = d.g.icon;
        if (d.item_n == 0) d.collect();

        const class = if (cl.class.len > 0) cl.class else cl.initialClass;
        const app = sh.apps.forClass(class);
        var match_i: ?usize = null;
        var lib_i: ?usize = null;
        for (d.items[0..d.item_n], 0..) |it, i| {
            if (it.kind == .library) lib_i = i;
            if (it.kind == .minimized and std.mem.eql(u8, it.address, cl.address)) {
                match_i = i;
                break;
            }
            if (it.kind == .app) {
                const same = if (app != null and it.app != null) it.app.? == app.? else std.ascii.eqlIgnoreCase(it.class, class);
                if (same) match_i = i;
            }
        }
        const target_i = match_i orelse lib_i orelse (d.item_n -| 1);

        const vertical = (d.position == .left or d.position == .right);
        const axis_len = if (vertical) out_h else out_w;
        // An icon of the second row is one row farther from the screen edge.
        const lo = if (target_i >= d.body_n) d.body_n else 0;
        const hi = if (lo > 0) d.item_n else d.body_n;
        const pos = (axis_len - d.groupLength(lo, hi)) / 2 + d.itemStart(target_i);
        const m: f32 = if (sh.config.current.dock.style == .full) 0 else d.g.margin;
        const lift: f32 = if (lo > 0) dock_row.lift(d.g.height) else 0;
        const y = out_h - m - d.g.height + pad - lift;
        return switch (d.position) {
            .bottom => .{ .x = pos, .y = y, .w = icon, .h = icon },
            .top => .{ .x = pos, .y = m + pad + lift, .w = icon, .h = icon },
            .left => .{ .x = m + pad, .y = pos, .w = icon, .h = icon },
            .right => .{ .x = out_w - m - d.g.height + pad, .y = pos, .w = icon, .h = icon },
        };
    }

    /// Icon size at main-axis position `center` (logical) for the pointer (magnification).
    fn sizeAt(d: *const Dock, center: f32) f32 {
        const icon = d.g.icon;
        if (d.mag <= 0 or !d.shell.config.current.dock.magnify) return icon;
        const dist = @abs(d.mag_axis - center) / (icon * 1.6);
        const k = @exp(-dist * dist) * d.mag;
        return icon + (d.g.icon_max - icon) * k;
    }

    /// Move `mag` and `len_shown` for one build. `snap`: the values change at once.
    /// Returns the length of the body in this build minus `base_len`.
    fn ease(d: *Dock, ui: *Ui, base_len: f32, snap: bool) f32 {
        const dt = ui_mod.frameMs(ui.now_ns, &d.ease_ns);
        const still = snap or !ui_mod.animOn();
        const want: f32 = if (d.pointer_axis != null) 1 else 0;
        if (d.pointer_axis) |pa| d.mag_axis = pa;
        // `approach` stops 0.5 before the target, so the value is in 0 to 100 for the step.
        d.mag = if (still) want else ui_mod.approach(d.mag * 100, want * 100, dt, 45) / 100;
        const solid: f32 = if (d.covered) 1 else 0;
        d.solid = if (still) solid else ui_mod.approach(d.solid * 100, solid * 100, dt, 90) / 100;
        if (d.solid != solid) ui.retry = true;
        const len = d.len_shown;
        d.len_shown = if (still or len <= 0) base_len else ui_mod.approach(len, base_len, dt, 60);
        if (d.mag != want or d.len_shown != base_len) ui.retry = true;
        return d.len_shown - base_len;
    }

    fn openContextMenu(d: *Dock, item_index: usize) void {
        if (item_index >= d.item_n) return;
        const it = d.items[item_index];
        if (it.kind != .app and it.kind != .minimized) return;
        const sh = d.shell;

        d.menu_desktop_id.len = 0;
        if (it.app) |app| d.menu_desktop_id.set(app.id);
        d.menu_addr.len = 0;
        if (it.kind == .app and it.windows > 0 and it.address.len > 0) d.menu_addr.set(it.address);
        d.menu_min_addr.len = 0;
        if (it.kind == .minimized and it.address.len > 0) {
            d.menu_min_addr.set(it.address);
        } else if (it.kind == .app) {
            for (sh.comp.snapshot.clients) |cl| {
                if (!cl.minimized()) continue;
                const cls = if (cl.class.len > 0) cl.class else cl.initialClass;
                const cl_app = sh.apps.forClass(cls);
                const same = if (cl_app != null and it.app != null)
                    cl_app.? == it.app.?
                else
                    (it.class.len > 0 and std.ascii.eqlIgnoreCase(it.class, cls));
                if (!same) continue;
                d.menu_min_addr.set(cl.address);
                break;
            }
        }

        var n: usize = 0;
        if (d.menu_desktop_id.len > 0) {
            const did = d.menu_desktop_id.slice();
            const is_pinned = it.pinned or sh.config.current.pins().contains(did);
            d.menu_entries[n] = .{
                .id = act_launch,
                .label = i18n.t("surfaces.window.launch"),
                .icon = .plus,
            };
            n += 1;
            const pin_lbl = if (is_pinned)
                i18n.t("surfaces.window.unpin")
            else
                i18n.t("surfaces.window.pin");
            d.menu_entries[n] = .{ .id = act_pin, .label = pin_lbl, .icon = .pin };
            n += 1;
        }
        const has_win = d.menu_addr.len > 0;
        const has_min = d.menu_min_addr.len > 0;
        if (has_win or has_min) {
            if (n > 0) {
                d.menu_entries[n] = .{ .kind = .separator };
                n += 1;
            }
            if (has_win) {
                d.menu_entries[n] = .{
                    .id = act_maximize,
                    .label = i18n.t("surfaces.window.maximize_toggle"),
                    .icon = .window,
                };
                n += 1;
                d.menu_entries[n] = .{
                    .id = act_minimize,
                    .label = i18n.t("surfaces.window.minimize"),
                    .icon = .minus,
                };
                n += 1;
            }
            if (has_min) {
                d.menu_entries[n] = .{
                    .id = act_restore,
                    .label = i18n.t("surfaces.window.restore"),
                    .icon = .window,
                };
                n += 1;
            }
            d.menu_entries[n] = .{
                .id = act_ws_base,
                .label = i18n.t("surfaces.window.move_to_ws"),
                .icon = .grid,
                .kind = .submenu,
                .children = wsSubmenuEntries(),
            };
            n += 1;
            d.menu_entries[n] = .{ .kind = .separator };
            n += 1;
            d.menu_entries[n] = .{
                .id = act_close,
                .label = i18n.t("surfaces.window.close"),
                .icon = .close,
                .danger = true,
            };
            n += 1;
        }
        if (n == 0) return;
        d.menu_entry_n = n;

        const out = d.output.logicalSize(d.shell);
        const surface_w: f32 = if (d.surface.width > 0) @floatFromInt(d.surface.width) else out[0];
        const surface_h: f32 = if (d.surface.height > 0) @floatFromInt(d.surface.height) else out[1];
        const off_x: f32 = (out[0] - surface_w) / 2;
        const off_y: f32 = (out[1] - surface_h) / 2;
        const ir = d.item_rects[item_index];
        const s_glass = d.screenRect(out[0], out[1]);
        const s_item: Rect = switch (d.position) {
            .bottom => .{ .x = off_x + ir.x, .y = out[1] - surface_h + ir.y, .w = ir.w, .h = ir.h },
            .top => .{ .x = off_x + ir.x, .y = ir.y, .w = ir.w, .h = ir.h },
            .left => .{ .x = ir.x, .y = off_y + ir.y, .w = ir.w, .h = ir.h },
            .right => .{ .x = out[0] - surface_w + ir.x, .y = off_y + ir.y, .w = ir.w, .h = ir.h },
        };
        var mh: f32 = 10;
        for (d.menu_entries[0..n]) |e| mh += if (e.kind == .separator) 9 else 30;
        const menu_w: f32 = 240;
        const at: [2]f32 = switch (d.position) {
            .bottom => .{
                std.math.clamp(
                    s_item.x + s_item.w / 2 - menu_w / 2,
                    8,
                    @max(8, out[0] - menu_w - 8),
                ),
                @max(8, s_glass.y - mh - 8),
            },
            .top => .{
                std.math.clamp(
                    s_item.x + s_item.w / 2 - menu_w / 2,
                    8,
                    @max(8, out[0] - menu_w - 8),
                ),
                @min(@max(8, out[1] - mh - 8), s_glass.y + s_glass.h + 8),
            },
            .left => .{
                @min(@max(8, out[0] - menu_w - 8), s_glass.x + s_glass.w + 8),
                std.math.clamp(s_item.y, 8, @max(8, out[1] - mh - 8)),
            },
            .right => .{
                @max(8, s_glass.x - menu_w - 8),
                std.math.clamp(s_item.y, 8, @max(8, out[1] - mh - 8)),
            },
        };
        sh.context_menu.open(d.output, at, out, d.menu_entries[0..n], d, onMenuSelect);
    }
};

fn dockOf(context: *anyopaque) *Dock {
    return @ptrCast(@alignCast(context));
}

fn dockRect(pos: config.DockPosition, s: f32, l: f32, em: f32, h: f32, uw: f32, uh: f32) Rect {
    return switch (pos) {
        .bottom => .{ .x = s, .y = uh - em - h, .w = l, .h = h },
        .top => .{ .x = s, .y = em, .w = l, .h = h },
        .left => .{ .x = em, .y = s, .w = h, .h = l },
        .right => .{ .x = uw - em - h, .y = s, .w = h, .h = l },
    };
}

fn build(context: *anyopaque, ui: *Ui) void {
    const d = dockOf(context);
    const sh = d.shell;
    const dock_cfg = sh.config.current.dock;
    const vertical = (d.position == .left or d.position == .right);
    const height = d.g.height;
    const edge_m = edgeMargin(dock_cfg.style == .full, d.g);
    sh.apps.load();
    d.scale = ui.scale;
    const capsule = dock_capsule.collect(ui, d);
    dock_ws.measure(ui, d);
    d.collect();

    const reopened = d.last_canvas != null and d.last_canvas != ui.canvas;
    d.last_canvas = ui.canvas;

    const want_full = dock_cfg.style == .full;
    const want_span: u32 = if (want_full) 0 else d.desiredSpan();
    const same_place = d.surface.config.anchor == d.expectedAnchor(want_full) and
        d.surface.config.exclusive == d.exclusive();
    const want_room = dock_row.room(d);
    if (want_span != d.surface_span or !same_place or want_room != d.row.room) {
        d.surface_span = want_span;
        d.row.room = want_room;
        d.surface.reconfigure(d.surfaceConfig());
    }

    const base_len = d.itemsLength();
    const axis_total = if (vertical) ui.height else ui.width;
    const axis0 = (axis_total - base_len) / 2;

    // A full-width Dock has no length to change.
    const grow = d.ease(ui, base_len, reopened or want_full);

    // Positions with magnification: first pass sizes, then center the row/column.
    // The body has no large icons when the second row holds the applications.
    var sizes: [max_items]f32 = undefined;
    const extra = d.growSizes(&sizes, 0, d.body_n, axis0, !d.row.on);
    const content_len = base_len + extra;
    // A Dock fused with an island of the bar keeps its length while the icons grow:
    // the panels follow its ends one frame later, so a change of length opens a gap.
    const hold = if (d.output.bar) |b| @max(b.fuse[0], b.fuse[1]) * d.magExtra() else 0;
    const span_x = @max(extra, hold);
    var glass_len = if (dock_cfg.style == .full) axis_total else base_len + span_x + grow;
    var glass_start = if (dock_cfg.style == .full) 0 else axis0 - span_x / 2 - grow / 2;
    // A side of the bar is one island with the Dock (Bar.fuse_lock): the glass keeps
    // its place and length, and only the icons move in it.
    const locked = if (d.output.bar) |b| b.fuse_lock[0] or b.fuse_lock[1] else false;
    if (locked and d.lock_w > 0 and !d.hidden) {
        glass_start = axis_total / 2 + d.lock_dx;
        glass_len = d.lock_w;
    } else {
        d.lock_dx = glass_start - axis_total / 2;
        d.lock_w = glass_len;
    }
    const glass = dockRect(d.position, glass_start, glass_len, edge_m, height, ui.width, ui.height);
    const base_glass = dockRect(d.position, axis0, base_len, edge_m, height, ui.width, ui.height);
    const old_x = d.rect.x;
    const old_w = d.rect.w;
    const was_hidden = d.hidden;
    d.rect = glass;

    d.setHidden(d.shouldHide(base_glass, ui.width, ui.height), reopened);
    dock_row.update(d, ui, &sizes);
    // The commit of this frame applies the region. A still Dock has no later commit.
    syncInput(d);
    if (d.hidden) ui.blur_on = false;
    // The panels of the bar beside the Dock follow the body.
    if (was_hidden != d.hidden or old_x != glass.x or old_w != glass.w) {
        bar_dock.dockMoved(sh, d.output);
    }

    ui.push(dock_tag, .{});
    defer ui.pop();

    // A full side of the islands is one island with the Dock (bar_beside.zig):
    // the end of the body next to it gets flat and runs on into the panel.
    const fuse: [2]f32 = if (d.output.bar) |b| b.fuse else .{ 0, 0 };
    const along = d.position == .bottom or d.position == .top;
    const frad = if (along) bodyRadius(&sh.config.current, @min(glass.w, glass.h)) else 0;
    drawBodyFused(ui, glass, &sh.config.current, d.solid, .{ fuse[0] * frad, fuse[1] * frad });
    ui.hit(glass, 0xff);

    // The length changes: the items are at their last places, and the body cuts them.
    // The cut has room across the body for the large icons.
    const cut = grow != 0 or locked;
    if (cut) ui.push(0, .{ .clip = .{ .rect = if (vertical)
        .{ .x = glass.x - 200, .y = glass.y, .w = glass.w + 400, .h = glass.h }
    else
        .{ .x = glass.x, .y = glass.y - 200, .w = glass.w, .h = glass.h + 400 } } });
    d.hovered = null;
    var item_centers: [max_items]f32 = undefined;
    const run: Run = .{
        .glass = glass,
        .lo = 0,
        .hi = d.body_n,
        .start = (axis_total - content_len) / 2 + d.endRoom(),
        .sizes = &sizes,
        .centers = &item_centers,
        .capsule = &capsule,
    };
    drawItems(d, ui, run);
    if (cut) ui.pop();

    // A vertical Dock has no room for the tip. The second row covers the place of the tip.
    if (d.hovered) |i| if (!vertical and i < d.body_n and d.row.t == 0) drawTip(d, ui, run, i);
    dock_row.draw(d, ui, &sizes, &capsule);
}

/// The items `lo` to `hi` of one build in one glass: the body or the second row.
pub const Run = struct {
    glass: Rect,
    lo: usize,
    hi: usize,
    /// The place of the first item on the main axis.
    start: f32,
    sizes: *const [max_items]f32,
    centers: *[max_items]f32,
    capsule: *const dock_capsule.Content,
};

/// Draw the items of `run`, with their separators, hit areas and window dots.
pub fn drawItems(d: *Dock, ui: *Ui, run: Run) void {
    const sh = d.shell;
    const dock_cfg = sh.config.current.dock;
    const vertical = (d.position == .left or d.position == .right);
    const icon = d.g.icon;
    const height = d.g.height;
    const glass = run.glass;
    var cur = run.start;
    for (run.lo..run.hi) |i| {
        const it = d.items[i];
        if (d.sepBefore(i) > 0) {
            if (vertical) {
                ui.box(0, .{ .x = glass.x + 14, .y = cur + gap - 1, .w = height - 28, .h = 1 }, 0, theme.separator);
            } else {
                ui.box(0, .{ .x = cur + gap - 1, .y = glass.y + 14, .w = 1, .h = height - 28 }, 0, theme.separator);
            }
            cur += 2 * gap + 1;
        }
        const s = run.sizes[i];
        run.centers[i] = cur + s / 2;
        // The main capsule and the workspace indicator are only in a horizontal Dock.
        const app = it.kind == .app or it.kind == .minimized;
        // With labels an application is a long item, as the capsule.
        const wide = app and d.labelMode() != .icon;
        const r: Rect = if (wide or (!app and it.kind != .library)) .{
            .x = cur,
            .y = glass.y + pad,
            .w = s,
            .h = icon,
        } else switch (d.position) {
            .bottom => .{ .x = cur, .y = glass.y + height - pad - s, .w = s, .h = s },
            .top => .{ .x = cur, .y = glass.y + pad, .w = s, .h = s },
            .left => .{ .x = glass.x + pad, .y = cur, .w = s, .h = s },
            .right => .{ .x = glass.x + height - pad - s, .y = cur, .w = s, .h = s },
        };
        d.item_rects[i] = r;
        const id: u32 = 0x100 + @as(u32, @intCast(i));
        const hit_r: Rect = switch (d.position) {
            .bottom => blk: {
                const hy = @min(glass.y, r.y);
                break :blk .{ .x = cur - gap / 2, .y = hy, .w = s + gap, .h = glass.y + height - hy };
            },
            .top => .{
                .x = cur - gap / 2,
                .y = glass.y,
                .w = s + gap,
                .h = @max(height, r.y + s - glass.y),
            },
            .left => .{ .x = glass.x, .y = cur - gap / 2, .w = @max(height, r.x + s - glass.x), .h = s + gap },
            .right => blk: {
                const hx = @min(glass.x, r.x);
                break :blk .{ .x = hx, .y = cur - gap / 2, .w = glass.x + height - hx, .h = s + gap };
            },
        };
        ui.hit(hit_r, id);
        if (ui.hover == id) d.hovered = i;

        const t = ui_mod.tag("dock.item", @intCast(i));
        ui.push(t, .{});
        switch (it.kind) {
            .capsule => dock_capsule.draw(ui, d, run.capsule, r, id),
            .workspaces => dock_ws.draw(ui, d, r),
            .prev, .next => {
                const icon_k: ui_mod.Icon = if (it.kind == .prev) .chevron_left else .chevron_right;
                const col = if (ui.hover == id) theme.text_primary else theme.text_secondary;
                ui.icon(ui_mod.centered(r, 16, 16), icon_k, col);
            },
            .library => {
                // Nine round boxes: a path icon needs a new atlas raster at each magnify size.
                const g = s * 0.14;
                const dot = g * @as(f32, if (ui.hover == id) 0.66 else 0.6);
                for ([3]f32{ -1, 0, 1 }) |a| for ([3]f32{ -1, 0, 1 }) |b| {
                    const c: Rect = .{ .x = r.x + a * g, .y = r.y + b * g, .w = s, .h = s };
                    ui.box(0, ui_mod.centered(c, dot, dot), dot / 2, theme.text_primary);
                };
            },
            else => {
                const name = if (it.app) |a|
                    sh.launcher.store.effectiveIcon(a.id, a.icon)
                else
                    it.class;
                const label = Dock.labelOf(&it);
                const mode = d.labelMode();
                if (wide) drawLabel(ui, r, label, mode, ui.hover == id or it.focused);
                // With the icon and the name, the icon is at the start of the item.
                const k = icon * 0.8;
                const at: Rect = .{ .x = r.x + label_pad / 2, .y = r.y, .w = k, .h = r.h };
                const ir: Rect = if (wide) ui_mod.centered(at, k, k) else r;
                const is = ir.w;
                const max_logical = @floor(128.0 / @max(1.0, ui.scale));
                const raster_w: f32 = @min(if (dock_cfg.magnify) d.g.icon_max else icon, max_logical);
                if (mode != .name or !wide) sh.icons.drawAt(ui, name, ir, raster_w, label);
                const badge: Rect = .{ .x = ir.x + is - 14, .y = ir.y + is - 14, .w = 12, .h = 12 };
                if (it.kind == .minimized) ui.boxEdge(0, badge, 6, theme.glass_l3, theme.outline);
            },
        }
        ui.pop();

        if (it.windows > 0) {
            const dl: f32 = if (it.focused) 12 else 5;
            const key = if (it.app) |a| a.id else it.class;
            const dot_tag = ui_mod.tag("dock.dot", @truncate(std.hash.Wyhash.hash(0, key)));
            const col = if (it.focused) theme.accent else theme.text_secondary;
            const tx: f32 = switch (d.position) {
                .bottom, .top => r.x + s / 2,
                .left => glass.x + 2.5,
                .right => glass.x + height - 5.5,
            };
            const ty: f32 = if (vertical)
                r.y + s / 2
            else if (d.position == .top)
                glass.y + 2
            else
                glass.y + height - 5;
            const dr: Rect = if (vertical)
                .{ .x = 0, .y = -dl / 2, .w = 3, .h = dl }
            else
                .{ .x = -dl / 2, .y = 0, .w = dl, .h = 3 };
            ui.push(0, .{ .transform = .{ 1, 0, 0, 1, tx, ty } });
            ui.glide(dot_tag, dr, 1.5, col);
            ui.pop();
        }
        cur += s + gap;
    }
}

/// The plate and the name of a long item of an application ([dock] labels).
fn drawLabel(ui: *Ui, r: Rect, label: []const u8, mode: config.DockLabels, hot: bool) void {
    if (hot) ui.box(0, r, @min(12, r.h / 2), theme.hover);
    const x = r.x + if (mode == .icon_name) label_pad + r.h * 0.8 else label_pad;
    const t: Rect = .{ .x = x, .y = r.y, .w = @max(0, r.x + r.w - label_pad / 2 - x), .h = r.h };
    const al: ui_mod.Align = if (mode == .name) .center else .start;
    ui.fitted(t, label, label_size, theme.text_primary, .medium, al);
}

/// The tip with the name of the hovered item `i` of `run`. The capsule has no tip, and
/// a window preview shows the name itself.
pub fn drawTip(d: *Dock, ui: *Ui, run: Run, i: usize) void {
    const sh = d.shell;
    const height = d.g.height;
    const glass = run.glass;
    const kind = d.items[i].kind;
    if (kind == .capsule or kind == .workspaces or kind == .prev or kind == .next) return;
    // A name on the item needs no tip.
    if ((kind == .app or kind == .minimized) and d.labelMode() != .icon) return;
    if (sh.preview.covers(d, i)) return;
    const it = d.items[i];
    const label = switch (it.kind) {
        .library, .capsule, .workspaces, .prev, .next => i18n.t("surfaces.dock.library"),
        .app, .minimized => Dock.labelOf(&it),
    };
    const tw = @min(ui.textWidth(label, theme.footnote, .medium), 320) + 20;
    const cx = run.centers[i];
    const tip: Rect = .{
        .x = std.math.clamp(cx - tw / 2, 6, @max(6, ui.width - tw - 6)),
        .y = if (d.position == .top)
            glass.y + pad + run.sizes[i] + 8
        else
            glass.y + height - pad - run.sizes[i] - 34,
        .w = tw,
        .h = 26,
    };
    const tr = theme.controlRadius(tip.h);
    if (theme.is_liquid) {
        ui.drawLiquidGlass(tip, .l3, tr);
    } else {
        ui.blur(tip, tr);
        ui.shadow(tip, tr, theme.drop_shadow, 10, 3);
        ui.boxEdge(0, tip, tr, theme.glass_l3, theme.outline);
    }
    const tip_in = ui_mod.insetXY(tip, 10, 0);
    ui.fitted(tip_in, label, theme.footnote, theme.text_primary, .medium, .center);
}

fn event(context: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const d = dockOf(context);
    const sh = d.shell;
    switch (ev) {
        .motion => |p| {
            const was_inside = d.inside;
            d.pointer_axis = if (d.position == .bottom or d.position == .top) p[0] else p[1];
            // The body of a Dock with a second row has no large icons.
            if (d.row.on and !dock_row.onRow(d, p)) d.pointer_axis = null;
            d.inside = true;
            d.grace.cancel();
            d.hide_timer.cancel();
            var next_hov: ?usize = null;
            for (d.item_rects[0..d.item_n], 0..) |ir, i| {
                if (ui_mod.contains(ir, p)) {
                    next_hov = i;
                    break;
                }
            }
            const need = sh.config.current.dock.magnify or !was_inside or d.hidden or
                next_hov != d.hovered;
            if (need) s.invalidate();
        },
        .leave => {
            d.pointer_axis = null;
            d.inside = false;
            d.grace.after(grace_ms);
            if (d.output.bar) |b| b.surface.invalidate();
            s.invalidate();
        },
        .hover => |hid| sh.preview.dockHover(d, hid),
        .press => dock_capsule.press(d),
        .release => |r| {
            sh.preview.close();
            if (r.id < 0x100) {
                // The input region is larger than the body.
                const empty = s.hitAt(r.at) < 0x100 and ui_mod.contains(d.rect, r.at);
                if (r.button == .right and empty and !d.hidden) bar_menu.openDock(d, r.at);
                return;
            }
            if (dock_ws.workspaceOf(r.id)) |ws| {
                if (r.button == .right)
                    bar_menu.openDock(d, r.at)
                else
                    sh.comp.call(.focusWorkspace, .{ws});
                return;
            }
            const i = r.id - 0x100;
            if (i >= d.item_n) return;
            const it = d.items[i];
            if (r.button == .right) {
                switch (it.kind) {
                    .app, .minimized => d.openContextMenu(i),
                    .library, .capsule, .workspaces, .prev, .next => bar_menu.openDock(d, r.at),
                }
                return;
            }
            switch (it.kind) {
                .library => sh.openLibrary(d.output),
                .prev, .next => d.turnPage(it.kind == .next),
                .capsule => dock_capsule.click(d, d.item_rects[i], r.at[0]),
                // The gap between two workspace cells.
                .workspaces => {},
                .minimized => sh.restoreWindow(it.address, d.output),
                .app => {
                    if (it.windows > 0 and r.button != .middle) {
                        if (it.focused and it.windows == 1) {
                            sh.minimizeWindow(it.address);
                        } else sh.comp.call(.focusWindow, .{it.address});
                    } else if (it.app) |app| {
                        sh.apps.launch(app.*);
                        const bounce_to: [2]f32 = switch (d.position) {
                            .bottom => .{ 0, -14 },
                            .top => .{ 0, 14 },
                            .left => .{ 14, 0 },
                            .right => .{ -14, 0 },
                        };
                        s.animate(ui_mod.tag("dock.item", @intCast(i)), .{
                            .property = .translation,
                            .from = .{ 0, 0 },
                            .to = bounce_to,
                            .duration_ms = 95,
                            .curve = theme.out,
                            .repeat = 2,
                            .alternate = true,
                        });
                    }
                },
            }
        },
        .closed => sh.dockClosed(d),
        else => {},
    }
}

/// The input region follows the glass (called after a build).
pub fn syncInput(d: *Dock) void {
    const r = d.rect;
    if (r.w == 0 or r.h == 0) return;
    if (d.hidden) {
        const strip: Rect = switch (d.position) {
            .bottom => .{ .x = r.x, .y = d.surfaceH() - handle, .w = r.w, .h = handle },
            .top => .{ .x = r.x, .y = 0, .w = r.w, .h = handle },
            .left => .{ .x = 0, .y = r.y, .w = handle, .h = r.h },
            .right => .{ .x = d.surfaceH() - handle, .y = r.y, .w = handle, .h = r.h },
        };
        d.surface.setInput(&.{strip});
        return;
    }
    const region: Rect = switch (d.position) {
        .bottom => .{ .x = r.x, .y = @max(0, r.y - 40), .w = r.w, .h = r.h + 40 },
        .top => .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h + 40 },
        .left => .{ .x = r.x, .y = r.y, .w = r.w + 36, .h = r.h },
        .right => .{ .x = @max(0, r.x - 36), .y = r.y, .w = r.w + 36, .h = r.h },
    };
    if (dock_row.input(d)) |row| {
        d.surface.setInput(&.{ region, row });
    } else {
        d.surface.setInput(&.{region});
    }
}

fn onMenuSelect(context: *anyopaque, id: u32) void {
    const d = dockOf(context);
    const sh = d.shell;
    const any_addr = if (d.menu_addr.len > 0) d.menu_addr.slice() else d.menu_min_addr.slice();
    if (id >= act_ws_base and id < act_ws_base + 8) {
        if (any_addr.len == 0) return;
        var ws_buf: [8]u8 = undefined;
        const ws = std.fmt.bufPrint(&ws_buf, "{d}", .{id - act_ws_base + 1}) catch return;
        return sh.comp.call(.moveWindow, .{ any_addr, ws });
    }
    const did = d.menu_desktop_id.slice();
    switch (id) {
        act_launch => if (did.len > 0) if (sh.apps.byId(did)) |app| sh.apps.launch(app.*),
        act_pin => if (did.len > 0) sh.toggleDockPin(did),
        act_maximize => if (d.menu_addr.len > 0)
            sh.comp.call(.toggleMaximize, .{d.menu_addr.slice()}),
        act_minimize => if (d.menu_addr.len > 0) sh.minimizeWindow(d.menu_addr.slice()),
        act_restore => if (d.menu_min_addr.len > 0) {
            sh.restoreWindow(d.menu_min_addr.slice(), d.output);
        },
        act_close => if (any_addr.len > 0) sh.comp.call(.closeWindow, .{any_addr}),
        else => {},
    }
}

fn onGrace(context: *anyopaque) void {
    const d = dockOf(context);
    if (d.shell.context_menu.isOpen() and d.shell.context_menu.output == d.output) {
        d.grace.after(400);
        return;
    }
    d.surface.invalidate();
}

fn onGenieReveal(context: *anyopaque) void {
    const d = dockOf(context);
    d.genie_hold = false;
    d.compChanged();
}

fn onHideTimer(context: *anyopaque) void {
    const d = dockOf(context);
    const busy = d.inside or d.held or d.grace.armed or d.genie_hold;
    if (!d.hidden or busy or d.surface.canvas == null) return;
    if (d.surface.dirty or d.surface.more or d.surface.waiting) {
        d.hide_timer.after(100);
        return;
    }
    d.surface.suspendHidden();
}
