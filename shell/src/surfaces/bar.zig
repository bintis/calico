// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The bar: one layer surface per output (namespace "calico-bar", top layer,
//! anchored top or bottom, left and right, exclusive zone = bar height).
//! Supports configurable applet placement (launcher, workspaces, running apps
//! with right-click context menu & Genie targets, Smart/Combo center capsule
//! with music/window/weather/clock, media, tray, Dux-style resource monitor,
//! tiling, volume, network, notifications, power, and Win7 Show-Desktop strip).
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const zui = @import("zui");
const theme = @import("../theme.zig");
const clock = @import("../core/clock.zig");
const config = @import("../core/config.zig");
const files = @import("../core/files.zig");
const loop = @import("../core/loop.zig");
const memory = @import("../core/memory.zig");
const surface_mod = @import("../core/surface.zig");
const ui_mod = @import("../ui/ui.zig");
const comp_mod = @import("../compositor/api.zig");
const menu_mod = @import("menu.zig");
const ws_menu = @import("ws_menu.zig");
const bar_menu = @import("bar_menu.zig");
const Shell = @import("../shell.zig").Shell;
const Output = @import("../shell.zig").Output;
const Page = @import("popup.zig").Page;
const tray_mod = @import("../services/tray.zig");
const traybar = @import("traybar.zig");
const plugin_window = @import("plugin_window.zig");
const bar_pill = @import("bar_pill.zig");
const bar_dock = @import("bar_dock.zig");
const bar_beside = @import("bar_beside.zig");
const bar_slots = @import("bar_slots.zig");
const bar_capsule = @import("bar_capsule.zig");
const weather_mod = @import("bar_weather.zig");
const bar_battery = @import("bar_battery.zig");

const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const Id = enum(u32) {
    none = 0,
    launcher = 1,
    title,
    clock,
    tiling,
    volume,
    network,
    notifications,
    power,
    media,
    show_desktop,
    resources,
    ime,
    weather,
    battery,
    tray_more,
    power_more,
    workspace = 0x100,
    _,
};

pub const RunningApp = struct { class: []const u8, address: []const u8 };

const tag_indicator = ui_mod.tag("bar.indicator", 0);
pub const tag_active = ui_mod.tag("bar.active", 0);
pub const tag_badge = ui_mod.tag("bar.badge", 0);

var ws_menu_entries = [_]menu_mod.Entry{
    .{ .id = 101, .label = "" }, .{ .id = 102, .label = "" },
    .{ .id = 103, .label = "" }, .{ .id = 104, .label = "" },
    .{ .id = 105, .label = "" }, .{ .id = 106, .label = "" },
    .{ .id = 107, .label = "" }, .{ .id = 108, .label = "" },
};
/// Label storage of the workspace submenu.
var ws_menu_labels: [ws_menu_entries.len][48]u8 = undefined;

/// The workspace submenu with labels in the current language.
fn wsMenuEntries() []const menu_mod.Entry {
    for (
        &ws_menu_entries,
        0..,
    ) |*e, i| e.label = i18n.print(&ws_menu_labels[i], "surfaces.ws.name", .{i + 1});
    return &ws_menu_entries;
}

/// Where a popup sits next to the bar: layer-shell anchor bits and margins.
pub const Placement = struct { anchor: u32, margin: [4]i32 };

/// Place a popup of content size `size` next to the bar. The popup is
/// centered on the bar-local point `at` along the bar and kept 8 px from
/// the output edges. `sm` is the shadow margin around the content.
pub fn placeNear(b: *const Bar, at: [2]f32, size: [2]f32, sm: f32) Placement {
    const pos = bar_dock.edge(b.shell);
    const out = b.output.logicalSize(b.shell);
    const edge_m: i32 = @intFromFloat(@as(
        f32,
        @floatFromInt(bar_dock.thickness(b.shell)),
    ) + theme.popup_gap - sm);
    switch (pos) {
        .top, .bottom => {
            const left = std.math.clamp(at[0] - size[0] / 2, 8, @max(8, out[0] - size[0] - 8));
            const l: i32 = @intFromFloat(left - sm);
            return if (pos == .top)
                .{
                    .anchor = surface_mod.anchor_top | surface_mod.anchor_left,
                    .margin = .{ edge_m, 0, 0, l },
                }
            else
                .{
                    .anchor = surface_mod.anchor_bottom | surface_mod.anchor_left,
                    .margin = .{ 0, 0, edge_m, l },
                };
        },
        .left, .right => {
            const top = std.math.clamp(at[1] - size[1] / 2, 8, @max(8, out[1] - size[1] - 8));
            const t: i32 = @intFromFloat(top - sm);
            return if (pos == .left)
                .{
                    .anchor = surface_mod.anchor_left | surface_mod.anchor_top,
                    .margin = .{ t, 0, 0, edge_m },
                }
            else
                .{
                    .anchor = surface_mod.anchor_right | surface_mod.anchor_top,
                    .margin = .{ t, edge_m, 0, 0 },
                };
        },
    }
}

/// Offset of `amount` px toward the bar edge (for open and close slides).
pub fn slideToBar(pos: config.BarPosition, amount: f32) [2]f32 {
    return switch (pos) {
        .top => .{ 0, -amount },
        .bottom => .{ 0, amount },
        .left => .{ -amount, 0 },
        .right => .{ amount, 0 },
    };
}

pub const Bar = struct {
    shell: *Shell,
    output: *Output,
    surface: *Surface,
    /// Item rectangles of the last build (popup anchors).
    anchors: [@backingInt(Id.power_more) + 1]Rect = @splat(.{}),
    /// The clock/capsule rectangle (state command, measure script).
    pill: Rect = .{},
    indicator: bool = false,
    hover: bool = false,
    apps: [16]RunningApp = undefined,
    app_rects: [16]Rect = @splat(.{}),
    ws_rects: [16]Rect = @splat(.{}),
    app_n: usize = 0,
    menu_addr: config.FixedText(32) = .{},
    menu_desktop: config.FixedText(128) = .{},
    menu_minimized: bool = false,
    menu_plugin_idx: ?usize = null,
    plugin_menu_entries: [12]menu_mod.Entry = undefined,
    saved_addrs: [32]config.FixedText(24) = @splat(.{}),
    saved_n: usize = 0,
    saved_ws: i64 = 0,
    /// Uploaded tray pixmap tracking per slot (replaces canvas key in place).
    tray_uid: [tray_mod.max_items]u32 = @splat(0),
    tray_gen: [tray_mod.max_items]u32 = @splat(0),
    tray_att: [tray_mod.max_items]bool = @splat(false),
    tray_light: [tray_mod.max_items]bool = @splat(false),
    /// Dynamic width budget available for the centered capsule on this bar.
    center_avail: f32 = 420,
    /// The items of the center capsule in the last build.
    capsule: bar_capsule.State = .{},
    /// Floating capsule island rects used for click-through input in pill mode.
    islands: [24]Rect = @splat(.{}),
    island_n: usize = 0,
    last_islands: [24]Rect = @splat(.{}),
    last_island_n: usize = 0,
    pill_input_active: bool = false,
    /// Beside the Dock (bar_dock.zig): the group of the islands is at the hidden place.
    beside_off: bool = false,
    /// Beside the Dock: the slide of the panels in this build (bar_dock.slidePanel).
    beside_motion: bar_dock.Motion = .{},
    /// Beside the Dock: how much each side (left, right) is one island with the
    /// Dock, 0 to 1. The Dock reads it for its own ends (dock.zig).
    fuse: [2]f32 = .{ 0, 0 },
    /// The last time the pointer was on the bar or the Dock (bar_beside.zig fuse_keep_ms).
    fuse_seen_ns: u64 = 0,
    /// A side (left, right) is one object with the Dock: its joint stays (lockFuse).
    fuse_lock: [2]bool = .{ false, false },
    /// The linear progress of `fuse` in time, 0 to 1 (bar_beside.zig fuse_ms).
    fuse_t: [2]f32 = .{ 0, 0 },
    /// The canvas of the last build beside the Dock. A new canvas has a new scene.
    last_canvas: ?*zui.Canvas = null,
    /// The pointer is on the bar surface.
    pointer_in: bool = false,
    /// Beside the Dock (bar_beside.zig): the hit id of the cell with the large content.
    zoom_id: u32 = 0,
    /// Beside the Dock: the width of each panel in the last build. 0: not drawn.
    panel_w: [32]f32 = @splat(0),
    /// Beside the Dock: the tray items are in view (the chevron opens them).
    tray_open: bool = false,
    /// Beside the Dock: the power item is in view (the arrow opens it).
    power_open: bool = false,
    /// Beside the Dock: the motion of the system monitor cell (bar_sysmon.zig).
    sysmon_cell: @import("bar_sysmon.zig").Anim = .{},
    /// Per-slot anchors & metadata for custom multi-instance bar layouts.
    slot_rects: [config.max_slots]Rect = @splat(.{}),
    slot_kinds: [config.max_slots]config.AppletKind = @splat(.spacer),
    slot_args: [config.max_slots]config.FixedText(32) = @splat(.{}),
    cur_slot_idx: ?u8 = null,
    active_slot: ?u8 = null,
    /// Beside the Dock: the time of the last build, for the width of the panels.
    ease_ns: u64 = 0,

    pub fn create(shell: *Shell, output: *Output) !*Bar {
        const b = try shell.gpa.create(Bar);
        errdefer shell.gpa.destroy(b);
        b.* = .{ .shell = shell, .output = output, .surface = undefined };
        const bar_cfg = shell.config.current.bar;
        const h: u32 = theme.effectiveBarHeight(bar_cfg.height, shell.config.current.barFloats());
        theme.bar_height = h;
        const sm = surface_mod;
        const at = bar_dock.place(&shell.config.current, shell.options.dock);
        // Beside the Dock: a strip at the edge of the Dock, with no exclusive zone.
        const thick: u32 = if (at.band > 0) at.band else h;
        const vert = isVertical(at.edge);
        const edge: u32 = switch (at.edge) {
            .top => sm.anchor_top | sm.anchor_left | sm.anchor_right,
            .bottom => sm.anchor_bottom | sm.anchor_left | sm.anchor_right,
            .left => sm.anchor_left | sm.anchor_top | sm.anchor_bottom,
            .right => sm.anchor_right | sm.anchor_top | sm.anchor_bottom,
        };
        b.surface = try Surface.create(shell, output, .{
            .namespace = theme.bar_namespace,
            .layer = .top,
            .anchor = edge,
            .width = if (vert) thick else 0,
            .height = if (vert) 0 else thick,
            .exclusive = @intCast(if (at.band > 0) at.reserve else h),
        }, .{ .context = b, .build = build, .event = event });
        const slide = slideToBar(at.edge, 8);
        ui_mod.motion.slideIn(b.surface, tag_bar_root, slide[0], slide[1]);
        readValues(shell);
        return b;
    }

    pub fn destroy(b: *Bar) void {
        bar_dock.release(b);
        b.shell.floats.forget(b.output);
        if (weather_mod.state.shell == b.shell) weather_mod.state.shell = null;
        b.surface.destroy();
        b.shell.gpa.destroy(b);
    }

    pub fn anchor(b: *const Bar, id: Id) Rect {
        const i = @backingInt(id);
        return if (i < b.anchors.len) b.anchors[i] else .{};
    }

    pub fn hitId(b: *const Bar, id: Id) u32 {
        return if (b.cur_slot_idx) |si| id_slot_base + si else @backingInt(id);
    }

    pub fn recordSlot(b: *Bar, id: Id, r: Rect) void {
        b.anchors[@backingInt(id)] = r;
        if (b.cur_slot_idx) |si| {
            if (si < b.slot_rects.len) b.slot_rects[si] = r;
        }
    }

    /// Output-local screen rectangle of the bar running-app slot for `cl`
    /// (used as Genie minimize/restore target when genie_target == .bar).
    pub fn iconRectForWindow(b: *const Bar, cl: comp_mod.Client) Rect {
        const out_sz = b.output.logicalSize(b.shell);
        const bar_h: f32 = @floatFromInt(if (b.surface.height > 0) b.surface.height else theme.bar_height);
        const pos = bar_dock.edge(b.shell);
        const bar_w: f32 = @floatFromInt(
            if (b.surface.width > 0) b.surface.width else theme.bar_height,
        );
        const bar_x: f32 = if (pos == .right) out_sz[0] - bar_w else 0;
        const bar_y: f32 = if (pos == .bottom) out_sz[1] - bar_h else 0;
        const class = if (cl.class.len > 0) cl.class else cl.initialClass;
        const target_app = b.shell.apps.forClass(class);

        var fallback: ?Rect = null;
        for (b.apps[0..b.app_n], 0..) |a, i| {
            const r = b.app_rects[i];
            if (r.w <= 0) continue;
            const sr: Rect = .{ .x = bar_x + r.x, .y = bar_y + r.y, .w = r.w, .h = r.h };
            if (cl.address.len > 0 and std.mem.eql(u8, a.address, cl.address)) return sr;
            if (fallback == null) {
                const item_app = b.shell.apps.forClass(a.class);
                const same = if (target_app != null and item_app != null)
                    target_app.? == item_app.?
                else
                    std.ascii.eqlIgnoreCase(a.class, class);
                if (same) fallback = sr;
            }
        }
        if (fallback) |sr| return sr;
        if (cl.workspace.id >= 1 and cl.workspace.id <= 16) {
            const wr = b.ws_rects[@intCast(cl.workspace.id - 1)];
            if (wr.w > 0) return .{ .x = bar_x + wr.x, .y = bar_y + wr.y, .w = wr.w, .h = wr.h };
        }
        return .{
            .x = @round((out_sz[0] - 28) / 2),
            .y = bar_y + (bar_h - theme.item_height) / 2,
            .w = 28,
            .h = theme.item_height,
        };
    }

    pub fn startAnimation(b: *Bar) void {
        b.indicator = true;
        b.surface.case = .anim;
        const travel = @min(600, @as(f32, @floatFromInt(b.surface.width)) - 2 * theme.bar_padding - 24);
        b.surface.animateAfterBuild(tag_indicator, .{
            .property = .translation,
            .from = .{ 0, 0 },
            .to = .{ travel, 0 },
            .duration_ms = 180,
            .curve = theme.inout,
            .repeat = 12,
            .alternate = true,
        });
    }

    pub fn tick(b: *Bar) void {
        readValues(b.shell);
        if (b.surface.case == .none) b.surface.case = .tick;
        b.surface.invalidate();
    }

    pub fn syncPillInput(b: *Bar, enabled: bool) void {
        if (!enabled) {
            if (!b.pill_input_active) return;
            b.pill_input_active = false;
            b.last_island_n = 0;
            b.surface.setInput(null);
            return;
        }
        var same = b.pill_input_active and b.island_n == b.last_island_n;
        if (same) {
            for (0..b.island_n) |i| {
                const a = b.islands[i];
                const c = b.last_islands[i];
                if (a.x != c.x or a.y != c.y or a.w != c.w or a.h != c.h) {
                    same = false;
                    break;
                }
            }
        }
        if (same) return;
        for (0..b.island_n) |i| b.last_islands[i] = b.islands[i];
        b.last_island_n = b.island_n;
        b.pill_input_active = true;
        b.surface.setInput(b.islands[0..b.island_n]);
    }
};

fn barOf(context: *anyopaque) *Bar {
    return @ptrCast(@alignCast(context));
}

pub const Applet = config.BarApplet;

/// Read the weather and the battery for the applets that need them: for a new bar, for a
/// new configuration, and each minute.
pub fn readValues(sh: *Shell) void {
    weather_mod.update(sh);
    bar_battery.update(sh);
}

/// The zone in the usual bar. Beside the Dock see Bar.sideApplets.
pub fn zoneOf(cfg: config.Config.Bar, a: Applet) config.BarZone {
    return cfg.zoneOf(a, false);
}

pub const SysStats = struct { cpu_pct: f32 = 0, mem_pct: f32 = 0, gpu_pct: ?f32 = null };

pub fn readSysStats(sh: *const Shell) SysStats {
    const m = &sh.sysmon;
    return .{ .cpu_pct = m.cpu_pct, .mem_pct = m.mem_pct, .gpu_pct = m.gpu_pct };
}

fn mediaTextW(ui: *Ui, title: []const u8) f32 {
    return @min(@as(f32, 360), @ceil(ui.textWidth(title, theme.body, .regular)) + 2);
}

fn collectApps(b: *Bar) void {
    const snap = b.shell.comp.snapshot;
    b.app_n = 0;
    var has_normal_on_saved = false;
    for (snap.clients) |cl| {
        if (b.saved_n > 0 and cl.mapped and !cl.hidden and cl.workspace.id == b.saved_ws and
            !cl.special())
        {
            has_normal_on_saved = true;
        }
        if (!cl.mapped or cl.workspace.id <= 0) continue;
        const class = if (cl.class.len > 0) cl.class else cl.initialClass;
        var found = false;
        for (b.apps[0..b.app_n]) |*a| if (std.mem.eql(u8, a.class, class)) {
            found = true;
            if (std.mem.eql(u8, cl.address, snap.active)) a.address = cl.address;
        };
        if (found or b.app_n == b.apps.len) continue;
        b.apps[b.app_n] = .{ .class = class, .address = cl.address };
        b.app_n += 1;
    }
    if (has_normal_on_saved) b.saved_n = 0;
}

/// The workspaces with a cell in the bar, the islands and the Dock (dock_ws.zig), in
/// ascending order: the workspaces of the monitor of the bar that exist, and the active
/// workspace. The compositor keeps a workspace while it has windows, is active, or is
/// persistent. Ids above 16 have no cell.
pub fn workspaceIds(b: *const Bar, buf: *[16]i64) []const i64 {
    const snap = b.shell.comp.snapshot;
    const mon = snap.monitor(b.output.nameText());
    const active: i64 = if (mon) |m| m.activeWorkspace.id else 1;
    var n: usize = 0;
    for (buf, 1..) |_, i| {
        const id: i64 = @intCast(i);
        const here = for (snap.workspaces) |w| {
            if (w.id == id and (mon == null or std.mem.eql(u8, w.monitor, mon.?.name))) break true;
        } else false;
        if (!here and id != active) continue;
        buf[n] = id;
        n += 1;
    }
    return buf[0..n];
}

const res_seg_gap: f32 = 8;
const res_pad_x: f32 = 7;

/// The width of one value segment. An amount ("12.3G") is wider than a percent.
fn resSegW(sh: *const Shell) f32 {
    return if (sh.sysmon.absolute) 52 else 46;
}

fn measureResources(sh: *const Shell) f32 {
    const st = readSysStats(sh);
    const segs: f32 = if (st.gpu_pct != null) 3 else 2;
    return res_pad_x * 2 + segs * resSegW(sh) + (segs - 1) * res_seg_gap;
}

pub fn measureApplet(ui: *Ui, b: *const Bar, a: Applet, clock_text: []const u8) f32 {
    const sh = b.shell;
    return switch (a) {
        .launcher, .tiling, .volume, .network, .notifications, .power => 32,
        .workspaces => workspacesW(ui, b),
        .apps => blk: {
            const cap: usize = @intFromFloat(@floor((@max(0, ui.width / 2 - 220) + 2) / 30));
            const fit = @min(b.app_n, cap);
            break :blk if (fit == 0) 0 else @as(f32, @floatFromInt(fit)) * 30 - 2;
        },
        .clock => bar_capsule.measure(ui, b, clock_text),
        .media => if (sh.media.present()) mediaTextW(ui, sh.media.title()) + 36 else 0,
        .tray => traybar.measure(b),
        .resources => measureResources(sh),
        .weather => weather_mod.measure(ui),
        .battery => if (bar_battery.present()) 32 else 0,
        .ime => @max(
            @as(f32, 30),
            @ceil(ui.textWidth(sh.kimpanel.shortBadge(), theme.caption, .bold)) + 14,
        ),
    };
}

/// The bar option ime_icon: the icon of the current input method in `r`.
/// The text badge keeps the width of the cell, so the cell width stays stable.
/// Returns false when the option is off or the method has no icon file.
pub fn imeLogo(ui: *Ui, sh: *Shell, r: Rect) bool {
    if (!sh.config.current.bar.ime_icon) return false;
    const kp = &sh.kimpanel;
    const im = kp.current_im.slice();
    const ink = theme.text_primary;
    return sh.icons.drawImLogo(&sh.tray.overrides, sh.gpa, ui, kp.imIcon(), im, r, ink);
}

fn iconSlot(ui: *Ui, b: *Bar, id: Id, x: f32, y: f32, icon: ui_mod.Icon, col: zui.Color) f32 {
    const r: Rect = .{ .x = x, .y = y, .w = 32, .h = theme.item_height };
    const rad = theme.controlRadius(r.h);
    _ = ui.button(b.hitId(id), r, rad);
    ui.icon(ui_mod.centered(r, 18, 18), icon, col);
    b.recordSlot(id, r);
    return 32;
}

/// Without bars, the icon and the value move down to the vertical center of the item.
/// One value segment: the icon, the text `text`, and a usage bar for `pct`.
fn drawResourceSeg(
    ui: *Ui,
    x: f32,
    y0: f32,
    seg_w: f32,
    icon: ui_mod.Icon,
    pct: f32,
    text: []const u8,
    bars: bool,
) void {
    const y = if (bars) y0 else y0 + theme.item_height / 2 - 9.5;
    const clamped = std.math.clamp(pct, 0, 100);
    const bar_col = theme.usageColor(clamped);
    const icon_col = if (clamped >= 70) bar_col else theme.text_primary;
    const txt_col = if (clamped >= 85) theme.destructive else theme.text_primary;
    ui.icon(.{ .x = x, .y = y + 2, .w = 15, .h = 15 }, icon, icon_col);
    ui.label(
        .{ .x = x + 16, .y = y + 1, .w = seg_w - 16, .h = 17 },
        text,
        theme.caption,
        txt_col,
        .medium,
        .end,
    );
    if (!bars) return;
    const ty = y + theme.item_height - 3.5;
    ui.box(0, .{ .x = x, .y = ty, .w = seg_w, .h = 2 }, 1, theme.track);
    const fw = @max(2, seg_w * (clamped / 100.0));
    ui.box(0, .{ .x = x, .y = ty, .w = fw, .h = 2 }, 1, bar_col);
}

pub fn drawApplet(
    ui: *Ui,
    b: *Bar,
    a: Applet,
    x: f32,
    item_y: f32,
    clock_text: []const u8,
    max_x: f32,
) f32 {
    const sh = b.shell;
    switch (a) {
        .launcher => return iconSlot(ui, b, .launcher, x, item_y, .apps, theme.text_primary),
        .workspaces => {
            const end_x = workspaces(ui, b, x, item_y);
            return @max(0, end_x - x - 2);
        },
        .apps => {
            const end_x = appList(ui, b, x, item_y, max_x);
            return @max(0, end_x - x - 2);
        },
        .clock => return bar_capsule.draw(ui, b, clock_text, x, item_y),
        .media => {
            if (!sh.media.present()) return 0;
            const title = sh.media.title();
            const mw = mediaTextW(ui, title) + 36;
            const r: Rect = .{ .x = x, .y = item_y, .w = mw, .h = theme.item_height };
            _ = ui.button(b.hitId(.media), r, theme.r_s);
            const ir: Rect = .{ .x = r.x + 7, .y = r.y + (r.h - 18) / 2, .w = 18, .h = 18 };
            const ic: ui_mod.Icon = if (sh.media.playing()) .music else .pause;
            ui.icon(ir, ic, theme.text_primary);
            const mr: Rect = .{ .x = r.x + 30, .y = r.y, .w = mw - 36, .h = r.h };
            ui.fitted(mr, title, theme.body, theme.text_secondary, .regular, .start);
            b.recordSlot(.media, r);
            return mw;
        },
        .tray => {
            var tx = x;
            traybar.drawLeft(ui, b, &tx);
            return @max(0, tx - x);
        },
        .resources => {
            const st = readSysStats(sh);
            const rw = measureResources(sh);
            const r: Rect = .{ .x = x, .y = item_y, .w = rw, .h = theme.item_height };
            _ = ui.button(b.hitId(.resources), r, theme.r_s);
            var sx = r.x + res_pad_x;
            const bars = sh.config.current.resources.usage_bars;
            const m = &sh.sysmon;
            const sw = resSegW(sh);
            drawResourceSeg(ui, sx, r.y, sw, .cpu, st.cpu_pct, m.valueText(ui, .cpu), bars);
            sx += sw + res_seg_gap;
            const mem_text = m.valueText(ui, .memory);
            drawResourceSeg(ui, sx, r.y, sw, .memory, st.mem_pct, mem_text, bars);
            if (st.gpu_pct) |gp| {
                sx += sw + res_seg_gap;
                drawResourceSeg(ui, sx, r.y, sw, .monitor, gp, m.valueText(ui, .gpu), bars);
            }
            b.recordSlot(.resources, r);
            return rw;
        },
        .ime => {
            const badge = sh.kimpanel.shortBadge();
            const tw = @ceil(ui.textWidth(badge, theme.caption, .bold));
            const iw = @max(@as(f32, 30), tw + 14);
            const r: Rect = .{ .x = x, .y = item_y, .w = iw, .h = theme.item_height };
            const rad = theme.controlRadius(r.h);
            _ = ui.button(b.hitId(.ime), r, rad);
            if (!imeLogo(ui, sh, ui_mod.centered(r, 18, 18)))
                ui.label(r, badge, theme.caption, theme.text_primary, .bold, .center);
            b.recordSlot(.ime, r);
            return iw;
        },
        .tiling => {
            const mon = sh.comp.snapshot.monitor(b.output.nameText());
            const ws_id: i64 = if (mon) |m| m.activeWorkspace.id else 1;
            const eff_mode = sh.workspaceMode(ws_id);
            const has_scroll = comp_mod.caps(sh.comp.driver).layout_scroll;
            const t_icon: ui_mod.Icon = switch (eff_mode) {
                .tile => .tiling,
                .scroll => if (has_scroll) .layout_scroll else .tiling,
                .float => .layout_float,
            };
            return iconSlot(ui, b, .tiling, x, item_y, t_icon, theme.text_primary);
        },
        .volume => {
            const audio = &sh.audio;
            const vol_icon: ui_mod.Icon = if (!audio.known or audio.muted) .volume_mute else if (audio.volume < 0.34) .volume_low else .speaker;
            return iconSlot(ui, b, .volume, x, item_y, vol_icon, if (audio.known) theme.text_primary else theme.text_tertiary);
        },
        .network => {
            const net = &sh.net;
            const net_icon: ui_mod.Icon = if (!net.known) .wifi_off else switch (net.kind) {
                .ethernet => .ethernet,
                .wifi => .wifi,
                .none => .wifi_off,
            };
            return iconSlot(ui, b, .network, x, item_y, net_icon, if (net.known and net.kind == .none) theme.text_tertiary else theme.text_primary);
        },
        .notifications => {
            const w = iconSlot(ui, b, .notifications, x, item_y, .bell, if (sh.notes.dnd) theme.text_tertiary else theme.text_primary);
            const unread = sh.notes.unread();
            if (unread > 0) {
                const r = b.anchor(.notifications);
                const label = if (unread > 9) "9+" else ui.fmt("{d}", .{unread});
                const bw = @max(14, ui.textWidth(label, 9, .bold) + 8);
                const badge: Rect = .{ .x = r.x + r.w - bw + 1, .y = r.y - 1, .w = bw, .h = 14 };
                ui.push(tag_badge, .{});
                ui.box(0, badge, 7, theme.accent);
                ui.label(badge, label, 9, theme.on_accent, .bold, .center);
                ui.pop();
            }
            return w;
        },
        .power => return iconSlot(ui, b, .power, x, item_y, .power, theme.text_primary),
        .weather => return weather_mod.draw(ui, b, x, item_y),
        .battery => return bar_battery.draw(ui, b, x, item_y),
    }
}

pub const id_plugin_base: u32 = 0x500;
pub const id_slot_base: u32 = 0x1000;

pub fn pluginIcon(name: []const u8) ui_mod.Icon {
    return std.meta.stringToEnum(ui_mod.Icon, name) orelse .sparkle;
}

pub const Plugin = @import("../services/plugins.zig").Plugin;
pub const PluginWidth = struct { w: f32, bw: f32 };

/// Draw the icon of plugin `p` in `r`. An icon name that ends with ".svg"
/// is a file in the plugin directory: it is drawn in the text color, like
/// the other bar icons. Other names are built-in icons in `color`.
pub fn pluginGlyph(ui: *Ui, sh: *Shell, p: *const Plugin, r: Rect, color: zui.Color) void {
    const name = if (p.out_icon.len > 0) p.out_icon.slice() else p.icon.slice();
    if (!std.mem.endsWith(u8, name, ".svg")) return ui.icon(r, pluginIcon(name), color);
    const ink = theme.text_primary;
    const px: u32 = @intFromFloat(@max(1, @round(r.w * ui.scale)));
    const rgb: u32 = @as(u32, @intFromFloat(ink[0] * 255)) << 16 |
        @as(u32, @intFromFloat(ink[1] * 255)) << 8 | @as(u32, @intFromFloat(ink[2] * 255));
    const key = ui.fmt("plugin:{s}:{s}:{d}:{x}", .{ p.id.slice(), name, px, rgb });
    if (ui.canvas.atlas.pictureSize(key) == null) {
        const gpa = sh.gpa;
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        const path = std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ p.dir.slice(), name }) catch return;
        const bytes = files.readPath(gpa, path, 256 << 10) orelse return;
        defer gpa.free(bytes);
        const images = @import("../core/images.zig");
        const img = images.decode(gpa, bytes, px) catch return;
        defer img.deinit(gpa);
        const ink_img = images.recolorTray(gpa, img, ink) catch return;
        defer ink_img.deinit(gpa);
        ui.canvas.atlas.picture(key, .{
            .format = .rgba8,
            .width = ink_img.width,
            .height = ink_img.height,
            .bytes = ink_img.pixels,
        }) catch return;
    }
    if (ui.canvas.pictureUse(key) != null) ui.picture(key, r, 0, 1) else ui.retry = true;
}

/// Badge of an icon-only plugin: a small dot with the badge text.
pub fn pluginDot(ui: *Ui, p: *const Plugin, r: Rect) void {
    if (p.badge.len == 0) return;
    const bw = @max(14, ui.textWidth(p.badge.slice(), 9, .bold) + 8);
    const br: Rect = .{ .x = r.x + r.w - bw + 1, .y = r.y - 1, .w = bw, .h = 14 };
    ui.box(0, br, 7, theme.accent);
    ui.label(br, p.badge.slice(), 9, theme.on_accent, .bold, .center);
}

pub fn pluginItemW(ui: *Ui, p: *const Plugin) PluginWidth {
    if (p.icon_only) return .{ .w = 32, .bw = 0 };
    const txt = if (p.text.len > 0) p.text.slice() else p.title();
    const bw: f32 = if (p.badge.len > 0)
        @ceil(ui.textWidth(p.badge.slice(), 9, .bold)) + 12
    else
        0;
    const tw = @ceil(ui.textWidth(txt, theme.caption, .medium)) + 2;
    return .{ .w = @min(@as(f32, 260), tw + 28 + bw), .bw = bw };
}

fn measurePluginZone(ui: *Ui, sh: *Shell, zone: config.BarZone) f32 {
    var total: f32 = 0;
    for (sh.plugins.slice()) |*p| {
        if (!p.isApplet() or p.zone != zone) continue;
        total += pluginItemW(ui, p).w + 6;
    }
    return total;
}

fn drawPluginZone(
    ui: *Ui,
    sh: *Shell,
    zone: config.BarZone,
    start_x: f32,
    y: f32,
    max_x: f32,
) f32 {
    var x = start_x;
    for (sh.plugins.slice(), 0..) |*p, i| {
        if (!p.isApplet() or p.zone != zone) continue;
        const txt = if (p.text.len > 0) p.text.slice() else p.title();
        const pw = pluginItemW(ui, p);
        const w = pw.w;
        const bw = pw.bw;
        if (x + w > max_x) break;
        const r: Rect = .{ .x = x, .y = y, .w = w, .h = theme.item_height };
        const rad = theme.controlRadius(r.h);
        const bg_hex: u24 = if (theme.is_light) 0xF5F2EB else 0x161820;
        const acc = if (p.accent_hex) |hx|
            theme.rgb(theme.ensureContrast(hx, bg_hex, 3.5), 1)
        else
            theme.accent;
        _ = ui.button(id_plugin_base + @as(u32, @intCast(i)), r, rad);
        const ic_nm = if (p.out_icon.len > 0) p.out_icon.slice() else p.icon.slice();
        if (p.icon_only) {
            pluginGlyph(ui, sh, p, ui_mod.centered(r, 16, 16), acc);
            pluginDot(ui, p, r);
            x += w + 6;
            continue;
        }
        _ = ic_nm;
        const ic_r: Rect = .{ .x = r.x + 7, .y = r.y + (r.h - 13) / 2, .w = 13, .h = 13 };
        pluginGlyph(ui, sh, p, ic_r, acc);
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
        x += w + 6;
    }
    return x;
}

const tag_bar_root = ui_mod.tag("bar.root", 0);

fn build(context: *anyopaque, ui: *Ui) void {
    const b = barOf(context);
    const sh = b.shell;
    ui.push(tag_bar_root, .{});
    defer ui.pop();
    const bar_cfg = sh.config.current.bar;
    const h = ui.height;
    const bounds = ui.bounds();
    b.anchors = @splat(.{});
    b.slot_rects = @splat(.{});
    b.app_rects = @splat(.{});
    b.ws_rects = @splat(.{});
    b.pill = .{};
    b.hover = false;
    b.capsule.begin();
    if (sh.popup.openPage() == .none or sh.popup.output != b.output) b.active_slot = null;
    collectApps(b);

    var clock_buf: [64]u8 = undefined;
    const now = clock.local(loop.realtimeS() + sh.clock_offset_s);
    const clock_text = clock.formatOptions(
        &clock_buf,
        now,
        bar_cfg.clock_date,
        bar_cfg.clock_24h,
        bar_cfg.clock_seconds,
    );
    sh.floats.measure(ui, b, clock_text);

    if (isVertical(bar_dock.edge(sh))) return buildVertical(ui, b, clock_text);
    if (sh.config.current.barIslands()) {
        // Beside the Dock: panels with the look of the Dock body.
        if (bar_dock.active(sh)) bar_beside.build(ui, b) else bar_pill.build(ui, b, clock_text);
        if (b.indicator) {
            ui.push(tag_indicator, .{});
            const ind: Rect = .{ .x = theme.bar_padding, .y = (h - 6) / 2, .w = 24, .h = 6 };
            ui.box(0, ind, 3, theme.accent);
            ui.pop();
        }
        return;
    }
    b.syncPillInput(false);

    // The continuous bar is flush. The style ([bar] style) is for the islands only.
    if (theme.is_liquid) {
        ui.drawLiquidGlass(bounds, .l1, 0);
    } else {
        ui.blur(bounds, 0);
        ui.box(0, bounds, 0, theme.glass_l1);
    }
    const rim_y: f32 = if (bar_cfg.position == .bottom) 0 else h - 1;
    ui.box(0, .{ .y = rim_y, .w = ui.width, .h = 1 }, 0, theme.rim_l1);
    const item_y = (h - theme.item_height) / 2;
    const open = sh.popup.openPage();

    const all = &bar_cfg.item_order;
    b.center_avail = @max(@as(f32, 240), ui.width * 0.44);

    const lay = bar_cfg.resolvedLayout(false);
    const use_lay = bar_cfg.custom_layout;
    // Measure left and right zones first to give the center capsule maximum room.
    var left_w: f32 = if (use_lay)
        bar_slots.measureZoneLayout(ui, b, &lay, .left, clock_text)
    else blk: {
        var lw: f32 = measurePluginZone(ui, sh, .left);
        for (all) |a| if (zoneOf(bar_cfg, a) == .left) {
            const w = measureApplet(ui, b, a, clock_text);
            if (w > 0) lw += w + (if (a == .workspaces) @as(f32, 10) else @as(f32, 6));
        };
        break :blk lw;
    };
    _ = &left_w;
    const right_w: f32 = if (use_lay)
        bar_slots.measureZoneLayout(ui, b, &lay, .right, clock_text)
    else blk: {
        var rw: f32 = measurePluginZone(ui, sh, .right);
        var rn: usize = if (rw > 0) 1 else 0;
        for (all) |a| if (zoneOf(bar_cfg, a) == .right) {
            const w = measureApplet(ui, b, a, clock_text);
            if (w > 0) {
                if (rn > 0) rw += theme.item_gap;
                rw += w;
                rn += 1;
            }
        };
        break :blk rw;
    };
    const sd_side = bar_cfg.show_desktop;
    const strip_w: f32 = if (sd_side != .off) 12 else 0;
    const right_edge: f32 = if (sd_side == .right)
        ui.width - strip_w - 8
    else
        ui.width - theme.bar_padding + 4;
    const left_start: f32 = if (sd_side == .left) strip_w + 8 else theme.bar_padding - 4;
    const right_pad = ui.width - right_edge + right_w;
    const side_need = @max(left_start + left_w, right_pad);
    b.center_avail = @max(
        @as(f32, 160),
        @min(ui.width * 0.56, ui.width - 2 * side_need - 24),
    );

    // Center group width (for left clipping and exact centering).
    var center_w: f32 = 0;
    var center_n: usize = 0;
    if (use_lay) {
        center_w = bar_slots.measureZoneLayout(ui, b, &lay, .center, clock_text);
        if (center_w > 0) center_n = 1;
    } else {
        for (all) |a| if (zoneOf(bar_cfg, a) == .center) {
            const w = measureApplet(ui, b, a, clock_text);
            if (w > 0) {
                if (center_n > 0) center_w += theme.item_gap + 2;
                center_w += w;
                center_n += 1;
            }
        };
        const c_plug_w = measurePluginZone(ui, sh, .center);
        if (c_plug_w > 0) {
            if (center_n > 0) center_w += 6;
            center_w += c_plug_w;
            center_n += 1;
        }
    }
    const center_x0 = @round((ui.width - center_w) / 2);

    // Left zone (left to right).
    var lx: f32 = left_start;
    const left_limit = if (center_n > 0) @max(lx + 64, center_x0 - 16) else ui.width * 0.6;
    if (use_lay) {
        _ = bar_slots.drawZoneLayout(ui, b, &lay, .left, lx, item_y, clock_text, left_limit);
    } else {
        for (all) |a| if (zoneOf(bar_cfg, a) == .left) {
            const w = drawApplet(ui, b, a, lx, item_y, clock_text, left_limit);
            if (w > 0) lx += w + (if (a == .workspaces) @as(f32, 10) else @as(f32, 6));
        };
        lx = drawPluginZone(ui, sh, .left, lx, item_y, left_limit);
    }

    // Center zone.
    var cx = center_x0;
    const c_lim = ui.width - theme.bar_padding;
    if (use_lay) {
        _ = bar_slots.drawZoneLayout(ui, b, &lay, .center, cx, item_y, clock_text, c_lim);
    } else {
        for (all) |a| if (zoneOf(bar_cfg, a) == .center) {
            const w = drawApplet(ui, b, a, cx, item_y, clock_text, c_lim);
            if (w > 0) cx += w + theme.item_gap + 2;
        };
        _ = drawPluginZone(ui, sh, .center, cx, item_y, c_lim);
    }

    // Right zone (draw left to right so default order matches).
    var rx: f32 = right_edge - right_w;
    if (use_lay) {
        _ = bar_slots.drawZoneLayout(ui, b, &lay, .right, rx, item_y, clock_text, right_edge);
    } else {
        rx = drawPluginZone(ui, sh, .right, rx, item_y, right_edge);
        for (all) |a| if (zoneOf(bar_cfg, a) == .right) {
            const w = drawApplet(ui, b, a, rx, item_y, clock_text, right_edge);
            if (w > 0) rx += w + theme.item_gap;
        };
    }

    // Windows 7 style "Show Desktop" corner strip at one end of the bar.
    // Unpressed color matches the bar seamlessly; only highlight while pressed.
    if (sd_side != .off) {
        const strip_x: f32 = if (sd_side == .left) 0 else ui.width - strip_w;
        const strip: Rect = .{ .x = strip_x, .y = 0, .w = strip_w, .h = h };
        const sd_id = @backingInt(Id.show_desktop);
        b.anchors[sd_id] = strip;
        const pressed = ui.pressed == sd_id;
        const hovered = ui.hover == sd_id;
        if (pressed) ui.box(0, strip, 0, theme.pressed);
        const sep_col = if (pressed or hovered) theme.text_tertiary else theme.separator;
        const sep_x = if (sd_side == .left) strip.x + strip.w - 1 else strip.x;
        ui.box(0, .{ .x = sep_x, .y = 5, .w = 1, .h = @max(1, h - 10) }, 0, sep_col);
        ui.hit(strip, sd_id);
    }

    if (open != .none) if (Page.barItem(open)) |id| {
        const own = b.anchor(@fromBackingInt(@intCast(id)));
        const r = if (b.active_slot) |as| b.slot_rects[as] else own;
        if (r.w > 0 and b.shell.popup.output == b.output) ui.box(0, r, theme.r_s, theme.hover);
    };

    if (b.indicator) {
        ui.push(tag_indicator, .{});
        ui.box(0, .{ .x = theme.bar_padding, .y = (h - 6) / 2, .w = 24, .h = 6 }, 3, theme.accent);
        ui.pop();
    }
}

pub fn isVertical(pos: config.BarPosition) bool {
    return pos == .left or pos == .right;
}

/// Height of one applet in the vertical bar (left or right screen edge).
fn appletHeightV(b: *Bar, a: Applet) f32 {
    const sh = b.shell;
    const ih = theme.item_height;
    return switch (a) {
        .workspaces => blk: {
            var buf: [16]i64 = undefined;
            break :blk @as(f32, @floatFromInt(workspaceIds(b, &buf).len)) * (ih + 2) - 2;
        },
        .apps => if (b.app_n == 0) 0 else @as(f32, @floatFromInt(b.app_n)) * (ih + 2) - 2,
        .clock => 40,
        .media => if (sh.media.present()) ih else 0,
        .tray => blk: {
            const n: f32 = @floatFromInt(traybar.visibleCount(sh));
            break :blk if (n == 0) 0 else n * (ih + 2) - 2;
        },
        .resources => if (readSysStats(sh).gpu_pct != null) 90 else 60,
        .battery => if (bar_battery.present()) ih else 0,
        .weather => 2 * ih,
        else => ih,
    };
}

fn resSegV(ui: *Ui, y: f32, icon: ui_mod.Icon, pct: f32) void {
    const clamped = std.math.clamp(pct, 0, 100);
    const bar_col = theme.usageColor(clamped);
    const icon_col = if (clamped >= 70) bar_col else theme.text_primary;
    ui.icon(.{ .x = @round((ui.width - 13) / 2), .y = y + 2, .w = 13, .h = 13 }, icon, icon_col);
    const tr: Rect = .{ .x = 0, .y = y + 15, .w = ui.width, .h = 13 };
    ui.label(tr, ui.fmt("{d:.0}", .{clamped}), theme.caption, theme.text_primary, .medium, .center);
}

/// Draw one applet of the vertical bar at y. Returns the height it used.
fn drawAppletV(ui: *Ui, b: *Bar, a: Applet, y: f32, clock_text: []const u8) f32 {
    const sh = b.shell;
    const w = ui.width;
    const ih = theme.item_height;
    switch (a) {
        .workspaces => return @max(0, workspacesDir(ui, b, @round((w - 24) / 2), y, true) - y - 2),
        .apps => return @max(
            0,
            appListDir(ui, b, @round((w - 28) / 2), y, ui.height, true) - y - 2,
        ),
        .tray => {
            var ty = y;
            traybar.drawDown(ui, b, @round((w - 28) / 2), &ty);
            return @max(0, ty - y - 2);
        },
        .clock => {
            const now = clock.local(loop.realtimeS() + sh.clock_offset_s);
            const h24 = sh.config.current.bar.clock_24h;
            const hour: u32 = if (h24) now.hour else if (now.hour % 12 == 0) 12 else now.hour % 12;
            const r: Rect = .{ .x = 3, .y = y, .w = w - 6, .h = 40 };
            b.pill = r;
            b.anchors[@backingInt(Id.clock)] = r;
            b.hover = ui.button(@backingInt(Id.clock), r, theme.r_s);
            const top: Rect = .{ .x = r.x, .y = r.y + 2, .w = r.w, .h = 18 };
            const bot: Rect = .{ .x = r.x, .y = r.y + 20, .w = r.w, .h = 18 };
            ui.label(
                top,
                ui.fmt("{d:0>2}", .{hour}),
                theme.body,
                theme.text_primary,
                .bold,
                .center,
            );
            ui.label(
                bot,
                ui.fmt("{d:0>2}", .{now.minute}),
                theme.body,
                theme.text_primary,
                .medium,
                .center,
            );
            return r.h;
        },
        .media => {
            if (!sh.media.present()) return 0;
            const r: Rect = .{ .x = @round((w - 32) / 2), .y = y, .w = 32, .h = ih };
            _ = ui.button(@backingInt(Id.media), r, theme.r_s);
            const ic: ui_mod.Icon = if (sh.media.playing()) .music else .pause;
            ui.icon(ui_mod.centered(r, 16, 16), ic, theme.text_primary);
            b.anchors[@backingInt(Id.media)] = r;
            return ih;
        },
        .resources => {
            const st = readSysStats(sh);
            const n: f32 = if (st.gpu_pct != null) 3 else 2;
            const r: Rect = .{ .x = 2, .y = y, .w = w - 4, .h = n * 30 };
            _ = ui.button(@backingInt(Id.resources), r, theme.r_s);
            resSegV(ui, r.y, .cpu, st.cpu_pct);
            resSegV(ui, r.y + 30, .memory, st.mem_pct);
            if (st.gpu_pct) |gp| resSegV(ui, r.y + 60, .monitor, gp);
            b.anchors[@backingInt(Id.resources)] = r;
            return r.h;
        },
        .ime => {
            const badge = sh.kimpanel.shortBadge();
            const r: Rect = .{ .x = 3, .y = y, .w = w - 6, .h = ih };
            const rad = theme.controlRadius(r.h);
            _ = ui.button(@backingInt(Id.ime), r, rad);
            if (!imeLogo(ui, sh, ui_mod.centered(r, 18, 18)))
                ui.fitted(r, badge, theme.caption, theme.text_primary, .bold, .center);
            b.anchors[@backingInt(Id.ime)] = r;
            return ih;
        },
        .weather => {
            const r: Rect = .{ .x = 2, .y = y, .w = w - 4, .h = 2 * ih };
            _ = ui.button(b.hitId(.weather), r, theme.r_s);
            b.recordSlot(.weather, r);
            const ic = weather_mod.nowIcon();
            ui.icon(.{ .x = @round((w - 18) / 2), .y = y + 5, .w = 18, .h = 18 }, ic[0], ic[1]);
            const tr: Rect = .{ .x = r.x, .y = y + 26, .w = r.w, .h = 16 };
            const temp = weather_mod.tempText(ui);
            ui.fitted(tr, temp, theme.caption, theme.text_primary, .medium, .center);
            return r.h;
        },
        else => {
            const used = drawApplet(ui, b, a, @round((w - 32) / 2), y, clock_text, w);
            return if (used > 0) ih else 0;
        },
    }
}

/// Plugin applets of one zone in the vertical bar: icon only, one per row.
fn pluginZoneV(ui: *Ui, sh: *Shell, zone: config.BarZone, y: f32, dry: bool) f32 {
    var cy = y;
    for (sh.plugins.slice(), 0..) |*p, i| {
        if (!p.isApplet() or p.zone != zone) continue;
        if (!dry) {
            const r: Rect = .{
                .x = @round((ui.width - 32) / 2),
                .y = cy,
                .w = 32,
                .h = theme.item_height,
            };
            _ = ui.button(id_plugin_base + @as(u32, @intCast(i)), r, theme.controlRadius(r.h));
            const bg_hex: u24 = if (theme.is_light) 0xF5F2EB else 0x161820;
            const acc = if (p.accent_hex) |hx|
                theme.rgb(theme.ensureContrast(hx, bg_hex, 3.5), 1)
            else
                theme.accent;
            const ic_nm = if (p.out_icon.len > 0) p.out_icon.slice() else p.icon.slice();
            _ = ic_nm;
            pluginGlyph(ui, sh, p, ui_mod.centered(r, 16, 16), acc);
            pluginDot(ui, p, r);
        }
        cy += theme.item_height + 2;
    }
    return cy - y;
}

fn zoneHeightV(ui: *Ui, b: *Bar, zone: config.BarZone) f32 {
    var total: f32 = pluginZoneV(ui, b.shell, zone, 0, true);
    const bar_cfg = b.shell.config.current.bar;
    for (bar_cfg.item_order) |a| if (zoneOf(bar_cfg, a) == zone) {
        const hgt = appletHeightV(b, a);
        if (hgt > 0) total += hgt + theme.item_gap;
    };
    return total;
}

fn zoneV(ui: *Ui, b: *Bar, zone: config.BarZone, start: f32, clock_text: []const u8) void {
    var y = start;
    const bar_cfg = b.shell.config.current.bar;
    for (bar_cfg.item_order) |a| if (zoneOf(bar_cfg, a) == zone) {
        const hgt = drawAppletV(ui, b, a, y, clock_text);
        if (hgt > 0) y += hgt + theme.item_gap;
    };
    _ = pluginZoneV(ui, b.shell, zone, y, false);
}

/// The bar on the left or right screen edge: the same applets, one column.
/// The left zone is at the top, the center zone in the middle and the right
/// zone at the bottom. The minimize nub is a strip at the top or bottom end.
fn buildVertical(ui: *Ui, b: *Bar, clock_text: []const u8) void {
    const bar_cfg = b.shell.config.current.bar;
    const w = ui.width;
    b.syncPillInput(false);
    if (theme.is_liquid) {
        ui.drawLiquidGlass(ui.bounds(), .l1, 0);
    } else {
        ui.blur(ui.bounds(), 0);
        ui.box(0, ui.bounds(), 0, theme.glass_l1);
    }
    const rim_x: f32 = if (bar_cfg.position == .left) w - 1 else 0;
    ui.box(0, .{ .x = rim_x, .w = 1, .h = ui.height }, 0, theme.rim_l1);
    if (b.indicator) {
        ui.push(tag_indicator, .{});
        ui.box(0, .{ .x = (w - 6) / 2, .y = theme.bar_padding, .w = 6, .h = 24 }, 3, theme.accent);
        ui.pop();
        return;
    }
    const sd_side = bar_cfg.show_desktop;
    const nub: f32 = 12;
    const top0 = theme.bar_padding + (if (sd_side == .left) nub + 4 else 0);
    const bot0 = ui.height - theme.bar_padding - (if (sd_side == .right) nub + 4 else 0);
    zoneV(ui, b, .left, top0, clock_text);
    const top_h = zoneHeightV(ui, b, .left);
    const bot_h = zoneHeightV(ui, b, .right);
    const mid_h = zoneHeightV(ui, b, .center);
    const mid_y = std.math.clamp(
        @round((ui.height - mid_h) / 2),
        top0 + top_h,
        @max(top0 + top_h, bot0 - bot_h - mid_h),
    );
    zoneV(ui, b, .center, mid_y, clock_text);
    zoneV(ui, b, .right, bot0 - bot_h + theme.item_gap, clock_text);

    if (sd_side != .off) {
        const strip: Rect = .{
            .x = 0,
            .y = if (sd_side == .left) 0 else ui.height - nub,
            .w = w,
            .h = nub,
        };
        const sd_id = @backingInt(Id.show_desktop);
        b.anchors[sd_id] = strip;
        const pressed = ui.pressed == sd_id;
        const hovered = ui.hover == sd_id;
        if (pressed) ui.box(0, strip, 0, theme.pressed);
        const sep_col = if (pressed or hovered) theme.text_tertiary else theme.separator;
        const sep_y = if (sd_side == .left) strip.y + strip.h - 1 else strip.y;
        ui.box(0, .{ .x = 5, .y = sep_y, .w = @max(1, w - 10), .h = 1 }, 0, sep_col);
        ui.hit(strip, sd_id);
    }
    const open = b.shell.popup.openPage();
    if (open != .none) if (Page.barItem(open)) |id| {
        const r = b.anchor(@fromBackingInt(@intCast(id)));
        if (r.w > 0 and b.shell.popup.output == b.output) ui.box(0, r, theme.r_s, theme.hover);
    };
}

/// Running applications (COSMIC app list): one icon per application. Left-click
/// focuses or cycles windows; right-click opens the shared window context menu.
fn appList(ui: *Ui, b: *Bar, start: f32, y: f32, max_x: f32) f32 {
    return appListDir(ui, b, start, y, max_x, false);
}

fn appListDir(ui: *Ui, b: *Bar, start: f32, y0: f32, max: f32, vert: bool) f32 {
    const sh = b.shell;
    const snap = sh.comp.snapshot;
    var x = start;
    var y = y0;
    for (b.apps[0..b.app_n], 0..) |a, i| {
        const app = sh.apps.forClass(a.class);
        const name = if (app) |v| v.name else a.class;
        const focused = std.mem.eql(u8, a.address, snap.active);
        const w: f32 = 28;
        if ((if (vert) y + theme.item_height else x + w) > max) break;
        const r: Rect = .{ .x = x, .y = y, .w = w, .h = theme.item_height };
        b.app_rects[i] = r;
        const id: u32 = 0x200 + @as(u32, @intCast(i));
        _ = ui.button(id, r, theme.controlRadius(r.h));
        sh.icons.draw(ui, if (app) |v| v.icon else a.class, .{ .x = x + 5, .y = y + 3, .w = 18, .h = 18 }, name);
        if (focused) ui.glide(ui_mod.tag("bar.appdot", 0), .{ .x = x + 9, .y = y + theme.item_height - 3, .w = 10, .h = 2 }, 1, theme.accent);
        if (vert) y += theme.item_height + 2 else x += w + 2;
    }
    return if (vert) y else x;
}

/// Width of one workspace item. A named workspace is as wide as its name.
fn wsSlotW(ui: *Ui, name: []const u8) f32 {
    if (name.len == 0) return 24;
    return @max(24, @ceil(ui.textWidth(name, theme.body, .bold)) + 14);
}

/// Width of the workspace applet in a horizontal bar.
fn workspacesW(ui: *Ui, b: *const Bar) f32 {
    var w: f32 = -2;
    var buf: [16]i64 = undefined;
    for (workspaceIds(b, &buf)) |id| w += wsSlotW(ui, ws_menu.nameOf(b.shell, id)) + 2;
    return w;
}

fn workspaces(ui: *Ui, b: *Bar, start: f32, y: f32) f32 {
    return workspacesDir(ui, b, start, y, false);
}

fn workspacesDir(ui: *Ui, b: *Bar, start: f32, y0: f32, vert: bool) f32 {
    const snap = b.shell.comp.snapshot;
    const mon = snap.monitor(b.output.nameText());
    const active: i64 = if (mon) |m| m.activeWorkspace.id else 1;
    var buf: [16]i64 = undefined;
    var x = start;
    var y = y0;
    for (workspaceIds(b, &buf)) |id| {
        const name = if (vert) "" else ws_menu.nameOf(b.shell, id);
        const w = wsSlotW(ui, name);
        const r: Rect = .{ .x = x, .y = y, .w = w, .h = theme.item_height };
        if (id >= 1 and id <= 16) b.ws_rects[@intCast(id - 1)] = r;
        const hid: u32 = 0x100 + @as(u32, @intCast(id));
        const rad = theme.controlRadius(r.h);
        _ = ui.button(hid, r, rad);
        const occupied = if (snap.workspace(id)) |ws| ws.windows > 0 else false;
        const is_pill = theme.shape == .pill;
        if (id == active and is_pill) {
            const ph = theme.item_height - 4;
            const pr: Rect = .{ .x = x + 1, .y = y + 2, .w = w - 2, .h = ph };
            const fill = theme.alpha(theme.accent, if (theme.is_light) 0.18 else 0.28);
            ui.glide(tag_active, pr, ph * 0.5, fill);
        }
        const color = if (id == active)
            (if (is_pill) theme.accent else theme.text_primary)
        else if (occupied)
            theme.text_secondary
        else
            theme.text_tertiary;
        const wt: ui_mod.Weight = if (id == active) .bold else .medium;
        const text = if (name.len > 0) name else ui.fmt("{d}", .{id});
        ui.label(r, text, theme.body, color, wt, .center);
        if (id == active and !is_pill) {
            const ul: Rect = .{
                .x = x + 6,
                .y = y + theme.item_height - 3,
                .w = w - 12,
                .h = 2,
            };
            ui.glide(tag_active, ul, 1, theme.accent);
        } else if (occupied and id != active) {
            const dot: Rect = .{
                .x = x + (w - 4) * 0.5,
                .y = y + theme.item_height - 4,
                .w = 4,
                .h = 2.5,
            };
            ui.box(0, dot, 1.25, theme.alpha(theme.accent, 0.72));
        }
        if (vert) y += theme.item_height + 2 else x += w + 2;
    }
    return if (vert) y else x;
}

fn focusApp(b: *Bar, a: RunningApp) void {
    const snap = b.shell.comp.snapshot;
    if (!std.mem.eql(u8, a.address, snap.active)) {
        b.shell.comp.call(.focusWindow, .{a.address});
        return;
    }
    // Focused already: the next window of the same class.
    var seen = false;
    var first: ?[]const u8 = null;
    for (snap.clients) |cl| {
        const class = if (cl.class.len > 0) cl.class else cl.initialClass;
        if (!std.mem.eql(u8, class, a.class) or cl.workspace.id <= 0) continue;
        if (first == null) first = cl.address;
        if (seen) {
            b.shell.comp.call(.focusWindow, .{cl.address});
            return;
        }
        if (std.mem.eql(u8, cl.address, a.address)) seen = true;
    }
    if (first) |f| if (!std.mem.eql(u8, f, a.address)) b.shell.comp.call(.focusWindow, .{f});
}

fn openAppMenu(b: *Bar, a: RunningApp, at: [2]f32) void {
    openWindowMenu(b, a.class, a.address, at[0]);
}

pub fn openWindowMenu(b: *Bar, class: []const u8, address: []const u8, at_x: f32) void {
    const sh = b.shell;
    sh.popup.close();
    sh.ws_hover.close();
    const app = sh.apps.forClass(class);
    var maximized = false;
    var minimized = false;
    for (sh.comp.snapshot.clients) |cl| {
        if (std.mem.eql(u8, cl.address, address)) {
            maximized = cl.fullscreen != 0;
            minimized = cl.minimized();
            break;
        }
    }
    b.menu_addr.set(address);
    b.menu_desktop.set(if (app) |ap| ap.id else "");
    b.menu_minimized = minimized;

    const cur_pins = sh.config.current.pins();
    const pinned = if (app) |ap| cur_pins.contains(ap.id) else false;
    const pin_lbl = if (pinned) i18n.t("surfaces.window.unpin") else i18n.t("surfaces.window.pin");
    const entries = [_]menu_mod.Entry{
        .{ .id = 1, .label = i18n.t("surfaces.window.new"), .icon = .plus, .enabled = app != null },
        .{ .id = 2, .label = pin_lbl, .icon = .pin, .enabled = app != null },
        .{ .kind = .separator },
        .{
            .id = 3,
            .label = if (maximized)
                i18n.t("surfaces.window.unmaximize")
            else
                i18n.t("surfaces.window.maximize"),
            .icon = .window,
        },
        .{
            .id = 4,
            .label = if (minimized)
                i18n.t("surfaces.window.restore")
            else
                i18n.t("surfaces.window.minimize_window"),
            .icon = .minus,
        },
        .{
            .id = 0,
            .label = i18n.t("surfaces.window.move_to_ws"),
            .icon = .grid,
            .kind = .submenu,
            .children = wsMenuEntries(),
        },
        .{ .kind = .separator },
        .{ .id = 5, .label = i18n.t("surfaces.window.close"), .icon = .close, .danger = true },
    };

    const out_sz = b.output.logicalSize(b.shell);
    const bar_h: f32 = @floatFromInt(bar_dock.farSide(b));
    const menu_at: [2]f32 = if (bar_dock.edge(sh) == .bottom)
        .{ at_x, @max(4, out_sz[1] - bar_h - 240) }
    else
        .{ at_x, bar_h + 4 };
    sh.context_menu.open(b.output, menu_at, out_sz, &entries, b, onAppMenuSelect);
}

fn onAppMenuSelect(context: *anyopaque, id: u32) void {
    const b = barOf(context);
    const sh = b.shell;
    const addr = b.menu_addr.slice();
    const desktop_id = b.menu_desktop.slice();
    switch (id) {
        1 => if (desktop_id.len > 0) if (sh.apps.byId(desktop_id)) |ap| sh.apps.launch(ap.*),
        2 => if (desktop_id.len > 0) sh.toggleDockPin(desktop_id),
        3 => if (addr.len > 0) sh.comp.call(.toggleMaximize, .{addr}),
        4 => if (addr.len > 0) {
            if (b.menu_minimized) sh.restoreWindow(addr, b.output) else sh.minimizeWindow(addr);
        },
        5 => if (addr.len > 0) sh.comp.call(.closeWindow, .{addr}),
        101...108 => if (addr.len > 0) {
            var ws_buf: [8]u8 = undefined;
            const ws = std.fmt.bufPrint(&ws_buf, "{d}", .{id - 100}) catch return;
            sh.comp.call(.moveWindow, .{ addr, ws });
        },
        else => {},
    }
}

fn openPluginMenu(b: *Bar, idx: usize, at: [2]f32) void {
    const sh = b.shell;
    if (idx >= sh.plugins.n) return;
    sh.popup.close();
    sh.traymenu.close();
    const p = &sh.plugins.items[idx];
    var n: usize = 0;
    for (0..p.menu_n) |mi| {
        if (n >= b.plugin_menu_entries.len - 2) break;
        b.plugin_menu_entries[n] = .{
            .id = 200 + @as(u32, @intCast(mi)),
            .label = p.menu_lbl[mi].slice(),
        };
        n += 1;
    }
    if (p.act1_lbl.len > 0 and n < b.plugin_menu_entries.len - 2) {
        b.plugin_menu_entries[n] = .{ .id = 1, .label = p.act1_lbl.slice() };
        n += 1;
    }
    if (p.act2_lbl.len > 0 and n < b.plugin_menu_entries.len - 2) {
        b.plugin_menu_entries[n] = .{ .id = 2, .label = p.act2_lbl.slice() };
        n += 1;
    }
    if (n == 0) return;
    b.plugin_menu_entries[n] = .{ .kind = .separator };
    n += 1;
    b.plugin_menu_entries[n] = .{
        .id = 99,
        .label = i18n.t("surfaces.common.refresh"),
        .icon = .restart,
    };
    n += 1;
    b.menu_plugin_idx = idx;
    const out_sz = b.output.logicalSize(sh);
    const bar_h: f32 = @floatFromInt(bar_dock.farSide(b));
    const est_h = @as(f32, @floatFromInt(n)) * 30 + 16;
    const menu_at: [2]f32 = if (bar_dock.edge(sh) == .bottom)
        .{ at[0], @max(4, out_sz[1] - bar_h - est_h) }
    else
        .{ at[0], bar_h + 4 };
    const entries = b.plugin_menu_entries[0..n];
    sh.context_menu.open(b.output, menu_at, out_sz, entries, b, onPluginMenuSelect);
}

fn onPluginMenuSelect(context: *anyopaque, id: u32) void {
    const b = barOf(context);
    const idx = b.menu_plugin_idx orelse return;
    if (id == 1) {
        _ = b.shell.plugins.trigger(idx, "action1");
    } else if (id == 2) {
        _ = b.shell.plugins.trigger(idx, "action2");
    } else if (id == 99) {
        b.shell.plugins.runOne(idx);
    } else if (id >= 200 and id < 200 + 6) {
        _ = b.shell.plugins.triggerMenu(idx, id - 200);
    }
}

pub fn toggleShowDesktop(b: *Bar) void {
    const sh = b.shell;
    if (sh.comp.stale and sh.comp.available) sh.comp.call(.refresh, .{});
    const snap = sh.comp.snapshot;
    const mon = snap.monitor(b.output.nameText());
    const ws_id: i64 = if (mon) |m| m.activeWorkspace.id else 1;

    var addrs: [32][]const u8 = undefined;
    var open_n: usize = 0;
    for (snap.clients) |cl| {
        if (!cl.mapped or cl.hidden or cl.address.len == 0) continue;
        if (cl.workspace.id != ws_id or cl.special()) continue;
        if (open_n < addrs.len) {
            addrs[open_n] = cl.address;
            open_n += 1;
        }
    }

    if (open_n > 0) {
        b.saved_ws = ws_id;
        b.saved_n = open_n;
        // The genie effect shows the active window, else the first window.
        var genie_i: usize = 0;
        for (addrs[0..open_n], 0..) |addr, i| {
            b.saved_addrs[i].set(addr);
            if (std.mem.eql(u8, addr, snap.active)) genie_i = i;
        }
        const genie_addr = addrs[genie_i];
        var rest = open_n;
        if (sh.config.current.hyprland.genie_effect) {
            rest -= 1;
            for (genie_i..rest) |i| addrs[i] = addrs[i + 1];
        }
        sh.comp.call(.showDesktop, .{ ws_id, true, addrs[0..rest] });
        if (rest < open_n) sh.minimizeWindow(genie_addr);
        return;
    }

    for (0..b.saved_n) |i| addrs[i] = b.saved_addrs[i].slice();
    sh.comp.call(.showDesktop, .{ ws_id, false, addrs[0..b.saved_n] });
    b.saved_n = 0;
}

pub fn event(context: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const b = barOf(context);
    const sh = b.shell;
    switch (ev) {
        .hover => |hid| {
            bar_beside.hover(b, hid);
            if (sh.preview.barHover(b, hid)) {
                sh.ws_hover.close();
            } else if (hid >= 0x200 and hid < 0x210 and hid - 0x200 < b.app_n) {
                const idx = hid - 0x200;
                sh.ws_hover.onAppHover(b, b.apps[idx].class, b.app_rects[idx]);
            } else if (hid > 0x100 and hid <= 0x110) {
                sh.ws_hover.onWsHover(b, hid - 0x100, b.ws_rects[hid - 0x101]);
            } else {
                sh.ws_hover.onBarLeave();
            }
        },
        .motion => bar_dock.pointer(b, true),
        .leave => {
            bar_beside.hover(b, 0);
            bar_beside.leave(b);
            sh.ws_hover.onBarLeave();
            bar_dock.pointer(b, false);
        },
        .release => |r| {
            sh.ws_hover.close();
            sh.preview.close();
            if (traybar.release(b, r.id, r.button)) return;
            if (r.id >= id_plugin_base and r.id < id_plugin_base + sh.plugins.n) {
                const idx = r.id - id_plugin_base;
                const p = &sh.plugins.items[idx];
                if (r.button == .left and p.hasWindow() and p.on_click.len == 0) {
                    plugin_window.toggle(b, idx, r.at);
                    return;
                }
                const want_menu = p.hasMenu() and
                    ((r.button == .right and p.on_right_click.len == 0) or
                        (r.button == .left and p.on_click.len == 0));
                if (want_menu) {
                    openPluginMenu(b, idx, r.at);
                } else {
                    const act = if (r.button == .right) "right" else "click";
                    _ = sh.plugins.trigger(idx, act);
                }
                return;
            }
            if (r.button != .left and r.button != .right) return;
            if (r.id >= id_slot_base and r.id < id_slot_base + config.max_slots) {
                const sidx: u8 = @intCast(r.id - id_slot_base);
                if (r.button == .right and bar_menu.opensOn(b.slot_kinds[sidx]))
                    return bar_menu.openBar(b, r.at);
                b.active_slot = sidx;
                sh.popup.anchor_override = b.slot_rects[sidx];
                if (b.slot_kinds[sidx] == .clock) {
                    bar_capsule.click(b, r.at[0]);
                } else _ = bar_slots.triggerKind(
                    b,
                    b.slot_kinds[sidx],
                    r.button,
                    b.slot_args[sidx].slice(),
                );
                s.invalidate();
                return;
            }
            b.active_slot = null;
            const id: Id = @fromBackingInt(@intCast(r.id));
            if (r.button == .right and bar_menu.opensOn(id)) return bar_menu.openBar(b, r.at);
            switch (id) {
                // A press on an item that ends on a different item has no id.
                .none, .title => if (r.button == .right and s.hitAt(r.at) == r.id) {
                    bar_menu.openBar(b, r.at);
                } else if (id == .none) sh.popup.close(),
                .launcher => sh.launcher.toggle(b.output),
                .clock => bar_capsule.click(b, r.at[0]),
                .resources => sh.popup.toggle(.resources, b),
                .weather => weather_mod.open(b, b.anchor(.weather)),
                .battery => sh.popup.toggle(.power, b),
                // With hover_expand the pointer opened the item: the click keeps it open.
                .tray_more => b.tray_open = sh.config.current.bar.hover_expand or !b.tray_open,
                .power_more => b.power_open = sh.config.current.bar.hover_expand or !b.power_open,
                .ime => if (r.button == .right)
                    sh.kimpanel.toggle()
                else
                    sh.popup.toggle(.ime, b),
                .volume => if (r.button == .right) sh.audio.toggleMute() else sh.popup.toggle(.volume, b),
                .network => sh.popup.toggle(.network, b),
                .notifications => if (r.button == .right) sh.notes.toggleDnd() else sh.popup.toggle(.notifications, b),
                .power => sh.popup.toggle(.power, b),
                .media => bar_capsule.open(b, .media, b.anchor(.media), bar_dock.active(sh)),
                .tiling => if (r.button == .right) {
                    const has_scroll = comp_mod.caps(sh.comp.driver).layout_scroll;
                    const next: config.LayoutMode = if (!has_scroll)
                        (if (sh.layout_mode == .float) .tile else .float)
                    else switch (sh.layout_mode) {
                        .tile => .scroll,
                        .scroll => .float,
                        .float => .tile,
                    };
                    sh.setLayoutMode(next, true);
                } else sh.popup.toggle(.tiling, b),
                .show_desktop => toggleShowDesktop(b),
                else => if (r.id > 0x100 and r.id <= 0x110) {
                    if (r.button == .right) {
                        ws_menu.open(b, r.id - 0x100, r.at);
                    } else sh.comp.call(.focusWorkspace, .{r.id - 0x100});
                } else if (r.id >= 0x200 and r.id < 0x210 and r.id - 0x200 < b.app_n) {
                    if (r.button == .right) {
                        openAppMenu(b, b.apps[r.id - 0x200], r.at);
                    } else {
                        focusApp(b, b.apps[r.id - 0x200]);
                    }
                },
            }
            s.invalidate();
        },
        .scroll => |sc| {
            if (traybar.scroll(b, sc.id, sc.dy)) return;
            if (sc.id >= id_plugin_base and sc.id < id_plugin_base + sh.plugins.n) {
                _ = sh.plugins.trigger(sc.id - id_plugin_base, if (sc.dy < 0) "up" else "down");
                return;
            }
            if (sc.id >= id_slot_base and sc.id < id_slot_base + config.max_slots) {
                const sidx: u8 = @intCast(sc.id - id_slot_base);
                if (b.slot_kinds[sidx] == .volume) {
                    sh.audio.step(if (sc.dy < 0) 0.05 else -0.05);
                    sh.osd.showVolume();
                } else if (b.slot_kinds[sidx] == .plugin) {
                    if (bar_slots.findPlugin(sh, b.slot_args[sidx].slice())) |pi| {
                        _ = sh.plugins.trigger(pi, if (sc.dy < 0) "up" else "down");
                    }
                }
                return;
            }
            const id: Id = @fromBackingInt(@intCast(sc.id));
            if (id == .volume) {
                sh.audio.step(if (sc.dy < 0) 0.05 else -0.05);
                sh.osd.showVolume();
            } else if ((sc.id > 0x100 and sc.id <= 0x110) or sc.at[0] < @as(f32, @floatFromInt(s.width)) / 3) {
                const mon = sh.comp.snapshot.monitor(b.output.nameText());
                const active: i64 = if (mon) |m| m.activeWorkspace.id else 1;
                const next = std.math.clamp(active + @as(i64, if (sc.dy > 0) 1 else -1), 1, 16);
                if (next != active) sh.comp.call(.focusWorkspace, .{next});
            }
        },
        .closed => sh.barClosed(b),
        else => {},
    }
}
