// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The panels of the bar beside the Dock (bar_dock.zig). Two looks:
//! - [bar] island_look = nested (the default here): one panel for each side. The left
//!   panel is at the left end of the screen, the right panel at the right end. The tray
//!   items are behind a chevron, and go out to the left of it.
//! - separate: one panel for each group of applets, as the dock of the Deepin desktop.
//!   The tray items are always in view.
//! The application name and the song are in the Dock (dock_capsule.zig).
//! A panel has the height, the material and the corner radius of the Dock body. A cell
//! is as high as a Dock icon, and its content follows the icon size of the Dock. The
//! clock and the weather have two lines. The Show Desktop strip is at the outer end of
//! the last panel.
//! Motion: the content of the cell under the pointer grows, and a panel moves to a new
//! width in some frames. The panels follow the Dock body in each frame.
const std = @import("std");
const zui = @import("zui");
const theme = @import("../theme.zig");
const clock = @import("../core/clock.zig");
const config = @import("../core/config.zig");
const loop = @import("../core/loop.zig");
const ui_mod = @import("../ui/ui.zig");
const comp_mod = @import("../compositor/api.zig");
const popup_mod = @import("popup.zig");
const dock_mod = @import("dock.zig");
const bar_mod = @import("bar.zig");
const bar_slots = @import("bar_slots.zig");
const bar_dock = @import("bar_dock.zig");
const bar_pill = @import("bar_pill.zig");
const bar_sysmon = @import("bar_sysmon.zig");
const traybar = @import("traybar.zig");
const island_edge = @import("island_edge.zig");
const island_bridge = @import("island_bridge.zig");
const ws_menu = @import("ws_menu.zig");
const weather = @import("bar_weather.zig");
const battery = @import("bar_battery.zig");

const Bar = bar_mod.Bar;
const Applet = bar_mod.Applet;
const Id = bar_mod.Id;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Shell = @import("../shell.zig").Shell;
const Page = popup_mod.Page;

/// The smallest margin at the two ends of the screen. The Dock margin can be larger.
const edge_margin: f32 = 6;
/// The gap between two panels.
const panel_gap: f32 = 10;
/// The room at the two ends of a panel with straight or round ends.
const pad_x: f32 = dock_mod.pad;
/// The gap between two cells of one group.
const cell_gap: f32 = 2;
/// The gap between two groups in one panel.
const group_gap: f32 = 6;
const nub_w: f32 = 10;
/// How much the content of the cell under the pointer grows.
const zoom: f32 = 1.18;
/// The same for a cell with text. A wide cell must stay in its panel.
const zoom_wide: f32 = 1.06;
/// The gap that a full side leaves to the Dock body: the bodies flow together.
const fuse_gap: f32 = 0;
/// A side that is one island with the Dock stays one while its content is at
/// most this much narrower than its room (hysteresis, see fit).
const fuse_hold: f32 = 24;
const fuse_keep_ms: u64 = 500;
/// A side with less free room than this fuses with the Dock. Both sides use the same rule.
const fuse_near: f32 = 32;
/// The time of the merge of a side with the Dock, and of the split.
const fuse_ms: f32 = 420;
/// No limit for the width of the system monitor cell.
const no_cap: f32 = 1e6;
/// The time constant of the width of a panel.
const width_tau_ms: f32 = 55;
const applet_n = std.enums.values(Applet).len;
/// The applets that leave a side with too little room, the first one first. The plugins
/// leave before the applets.
const drop_order = [applet_n]Applet{
    .media,      .resources, .tray,   .ime,           .tiling,
    .battery,    .network,   .volume, .notifications, .apps,
    .workspaces, .weather,   .clock,  .launcher,      .power,
};

/// The text of the cell of workspace `id`: its name, else its number.
pub fn wsText(ui: *Ui, sh: *const Shell, id: i64) []const u8 {
    const name = ws_menu.nameOf(sh, id);
    return if (name.len > 0) name else ui.fmt("{d}", .{id});
}

/// The width of a workspace cell with the text `t` (the islands and the Dock).
pub fn wsCellWidth(ui: *Ui, m: Metrics, t: []const u8) f32 {
    return @max(@round(0.54 * m.icon), @ceil(ui.textWidth(t, m.t1, .bold)) + 14);
}

/// True: workspace `id` has windows.
pub fn wsOccupied(snap: comp_mod.Snapshot, id: i64) bool {
    return if (snap.workspace(id)) |ws| ws.windows > 0 else false;
}

/// Draw the marks of the workspace cell `r` (the islands and the Dock): the accent
/// pill of the active workspace, else the dot of a workspace with windows. The pill
/// moves with the tag `tag`. `o` is the top left corner of the first cell. Returns
/// the color of the text.
pub fn wsCellMarks(
    ui: *Ui,
    m: Metrics,
    r: Rect,
    o: [2]f32,
    tag: zui.Tag,
    on: bool,
    occupied: bool,
) zui.Color {
    if (on) {
        const ph = @round(0.6 * m.icon);
        const fill = theme.alpha(theme.accent, if (theme.is_light) 0.18 else 0.28);
        // The pill is in a group at the first cell. When the cells move (a panel
        // moves, the Dock zooms), the group moves the pill at once with the numbers.
        // The pill glides only from cell to cell. A glide in panel coordinates fell
        // behind the numbers.
        ui.push(0, .{ .transform = .{ 1, 0, 0, 1, o[0], o[1] } });
        const local: Rect = .{ .x = r.x - o[0], .y = r.y - o[1], .w = r.w, .h = r.h };
        ui.glide(tag, ui_mod.centered(local, r.w - 2, ph), theme.controlRadius(ph), fill);
        ui.pop();
        return theme.accent;
    }
    if (occupied) {
        const dot: Rect = .{ .x = r.x + (r.w - 4) / 2, .y = r.y + r.h - 6, .w = 4, .h = 2.5 };
        ui.box(0, dot, 1.25, theme.alpha(theme.accent, 0.72));
        return theme.text_secondary;
    }
    return theme.text_tertiary;
}

/// The sizes of the content. They follow the icon size of the Dock.
pub const Metrics = struct {
    /// The icon size of the Dock: the height of a cell.
    icon: f32,
    /// The height of the Dock body: the height of a panel.
    h: f32,
    /// A status icon.
    glyph: f32,
    /// The icon of the launcher.
    launcher: f32,
    /// The icon of a running application.
    app: f32,
    /// The icon of a tray item.
    tray: f32,
    /// The text of a cell.
    t1: f32,
    /// The small text: the date, a value.
    t2: f32,
    /// The time of the clock.
    tc: f32,

    pub fn of(cfg: *const config.Config.Dock) Metrics {
        const i: f32 = @floatFromInt(cfg.icon_size);
        const clamp = std.math.clamp;
        return .{
            .icon = i,
            .h = dock_mod.bodyHeight(cfg),
            .glyph = clamp(@round(0.42 * i), 16, 32),
            .launcher = @round(0.54 * i),
            .app = @round(0.62 * i),
            .tray = clamp(@round(0.38 * i), 16, 28),
            .t1 = clamp(@round(0.31 * i), 13, 22),
            .t2 = clamp(@round(0.23 * i), 11, 15),
            .tc = clamp(@round(0.35 * i), 14, 24),
        };
    }

    /// The height of the two lines of the clock.
    fn clockLines(m: Metrics, date: bool) [2]f32 {
        return .{ @round(m.tc * 1.2), if (date) @round(m.t2 * 1.3) else 0 };
    }
};

/// One applet or one plugin in a panel.
const Unit = struct {
    plugin: ?usize = null,
    applet: Applet = .launcher,
    kind: ?config.AppletKind = null,
    slot_idx: u8 = 0,
    arg: config.FixedText(32) = .{},
    /// Units that are neighbors and have the same group are one group.
    group: u8,
    /// The key of the width ease of a panel that starts with this unit.
    key: u5,
    w: f32,
};

const Panel = struct {
    first: usize,
    n: usize = 1,
    key: u5,
    w: f32,
};

const Side = struct {
    units: [24]Unit = undefined,
    unit_n: usize = 0,
    panels: [24]Panel = undefined,
    panel_n: usize = 0,
    /// The largest width of the system monitor cell of this side (fit).
    sysmon_cap: f32 = no_cap,
    /// The side fills its room: its inner panel flows into the Dock body.
    full: bool = false,
    /// The open items. They leave the side last (dropOne).
    keep: [2]?Applet = .{ null, null },
    /// The room that the side needs beyond its room next to a full Dock (fit).
    need: f32 = 0,
    /// The room at the two ends of a panel.
    end: f32 = pad_x,

    fn add(s: *Side, u: Unit) void {
        if (u.w <= 0 or s.unit_n == s.units.len) return;
        s.units[s.unit_n] = u;
        s.unit_n += 1;
    }

    /// The width of the system monitor cell of the side, if it has one.
    fn sysmonWidth(s: *const Side) ?f32 {
        for (s.units[0..s.unit_n]) |u| {
            const k = u.kind orelse if (u.plugin == null and u.applet == .resources)
                config.AppletKind.resources
            else
                continue;
            if (k == .resources) return u.w;
        }
        return null;
    }

    fn has(s: *const Side, a: Applet) bool {
        for (s.units[0..s.unit_n]) |u| if (u.plugin == null and u.applet == a) return true;
        return false;
    }

    /// Remove one unit for a side with too little room: the last plugin, or else the
    /// first applet of `drop_order` that the side has. False: the side has no unit.
    fn dropOne(s: *Side) bool {
        // The last unit stays: a side never goes away. A panel with too little
        // room flows into the Dock body instead (drawSide, island_bridge.zig).
        if (s.unit_n <= 1) return false;
        var at: ?usize = null;
        for (s.units[0..s.unit_n], 0..) |u, i| if (u.plugin != null) {
            at = i;
        };
        // An open item (the tray, the power arrow) leaves last: the user opened it.
        if (at == null) find: for (drop_order) |a| {
            if (a == s.keep[0] or a == s.keep[1]) continue;
            for (s.units[0..s.unit_n], 0..) |u, i| if (u.applet == a and u.plugin == null) {
                at = i;
                break :find;
            };
        };
        const first = at orelse return false;
        for (first + 1..s.unit_n) |i| s.units[i - 1] = s.units[i];
        s.unit_n -= 1;
        return true;
    }

    /// Make the panels. Nested look: one panel for the side.
    fn group(s: *Side, nest: bool, right: bool) void {
        s.panel_n = 0;
        for (s.units[0..s.unit_n], 0..) |u, i| {
            const same = i > 0 and s.units[i - 1].group == u.group;
            if (s.panel_n > 0 and (nest or same)) {
                const p = &s.panels[s.panel_n - 1];
                p.w += (if (same) cell_gap else group_gap) + u.w;
                p.n += 1;
                continue;
            }
            const key: u5 = if (nest) (if (right) 31 else 30) else u.key;
            s.panels[s.panel_n] = .{ .first = i, .key = key, .w = 2 * s.end + u.w };
            s.panel_n += 1;
        }
    }

    /// The width of the panels with the gaps between them.
    fn width(s: *const Side) f32 {
        var w: f32 = 0;
        for (s.panels[0..s.panel_n], 0..) |p, i| w += p.w + (if (i > 0) panel_gap else 0);
        return w;
    }
};

fn cellTag(id: u32) zui.Tag {
    // The low bit of a tag is always 1, so the id moves up by one bit.
    return ui_mod.tag("bar.cell", id << 1);
}

/// True when the cell of this hit id is the system monitor.
fn isSysmon(b: *const Bar, id: u32) bool {
    if (id == @backingInt(Id.resources)) return true;
    const base = bar_mod.id_slot_base;
    if (id < base or id >= base + config.max_slots) return false;
    return b.slot_kinds[id - base] == .resources;
}

/// True when the cell of this hit id has text. Such a cell grows less.
fn wideCell(b: *const Bar, id: u32) bool {
    const base = bar_mod.id_plugin_base;
    const plugins = &b.shell.plugins;
    if (id >= base and id < base + plugins.n) return !plugins.items[id - base].icon_only;
    if (id >= bar_mod.id_slot_base and id < bar_mod.id_slot_base + config.max_slots) {
        return switch (b.slot_kinds[id - bar_mod.id_slot_base]) {
            .clock, .media, .resources, .weather => true,
            else => false,
        };
    }
    return switch (@as(Id, @fromBackingInt(@intCast(id)))) {
        .clock, .media, .resources, .weather => true,
        else => false,
    };
}

/// The pointer is on the cell with the hit id (0: on no cell). The content of this cell
/// grows, and the content of the cell before goes back.
pub fn hover(b: *Bar, id: u32) void {
    if (!bar_dock.active(b.shell)) return;
    unfold(b, id);
    // The system monitor cell counts the time of the pointer on it in its builds.
    if (isSysmon(b, id) or b.sysmon_cell.hold_ms > 0) b.surface.invalidate();
    // The system monitor cell grows in width instead (bar_sysmon.zig).
    const next: u32 = if (id == @backingInt(Id.show_desktop) or isSysmon(b, id)) 0 else id;
    if (next == b.zoom_id) return;
    if (b.zoom_id != 0) b.surface.animate(cellTag(b.zoom_id), .{
        .property = .scale,
        .to = .{ 1, 1 },
        .duration_ms = 160,
        .curve = theme.out,
    });
    b.zoom_id = next;
    if (next == 0) return;
    const k = if (wideCell(b, next)) zoom_wide else zoom;
    b.surface.animate(cellTag(next), .{
        .property = .scale,
        .to = .{ k, k },
        .duration_ms = 140,
        .curve = theme.out,
    });
}

/// The state of one build.
const Ctx = struct {
    ui: *Ui,
    b: *Bar,
    m: Metrics,
    cfg: *const config.Config,
    /// The room at the two ends of a panel.
    end: f32,
    /// The top edge of the panels.
    y: f32,
    /// The Dock is at the top edge of the screen.
    top: bool,
    now: clock.Local,
    /// true: the applets give their width and draw nothing.
    dry: bool = true,
    /// The largest number of running applications that the apps applet shows.
    apps_max: usize,
    /// One panel for each side: the tray items are behind a chevron.
    nest: bool,
    /// The time since the last build, for the width of the panels.
    dt_ms: f32,
    /// true: the panels get their width at once.
    snap: bool,
    /// The keys of the panels of this build.
    seen: u32 = 0,
    /// The panels slide on their own (bar_dock.slidePanel).
    slides: bool = false,
    /// The left edge and the width of the Dock body. Null: no Dock body.
    dock: ?f32 = null,
    /// The length that the Dock lends to the islands now (Dock.lent).
    lent: f32 = 0,
    /// The solid material of the Dock body (Dock.solid), 0 (glass) to 1.
    solid: f32 = 0,
    /// The fused ends of the panel that draws now: left, right (body).
    ext: [2]f32 = .{ 0, 0 },
    dock_w: f32 = 0,
    /// The largest width of the system monitor cell in this side (fit).
    sysmon_cap: f32 = no_cap,
    /// The offset from the corner of the current cell to the origin of its group.
    ox: f32 = 0,
    oy: f32 = 0,
    /// The size of the current cell.
    cw: f32 = 0,

    fn radius(c: *const Ctx) f32 {
        return dock_mod.plateRadius(c.cfg);
    }

    /// The plate of the cell `r`. Round ends need a wide cell: a narrow cell gets a
    /// circle, not a high pill.
    fn plateShape(c: *const Ctx, r: Rect) Rect {
        return if (r.w >= 2 * c.radius()) r else ui_mod.centered(r, r.w, r.w);
    }

    /// The plate of a cell with an open popup or menu.
    fn openPlate(c: *const Ctx, r: Rect) void {
        const s = c.plateShape(r);
        c.ui.box(0, s, @min(c.radius(), s.h / 2), theme.hover);
    }

    fn plateRect(c: *const Ctx, x: f32, w: f32) Rect {
        return .{ .x = x, .y = c.y + dock_mod.pad, .w = w, .h = c.m.icon };
    }

    /// The hover plate and the hit region of a cell.
    fn plate(c: *Ctx, id: u32, x: f32, w: f32) Rect {
        const r = c.plateRect(x, w);
        const s = c.plateShape(r);
        _ = c.ui.button(id, s, @min(c.radius(), s.h / 2));
        c.ui.hit(r, id);
        return r;
    }

    /// Start the content of the cell `r`. The content is in a group with its origin near
    /// the center of the cell, so a scale motion of the group grows the content from the
    /// center. `at` and `mid` give rectangles in this group. `ui.pop` ends the content.
    fn enter(c: *Ctx, id: u32, r: Rect) void {
        c.ox = @floor(r.w / 2);
        c.oy = @floor(r.h / 2);
        c.cw = r.w;
        const tx = c.ui.snap(r.x + c.ox);
        const ty = c.ui.snap(r.y + c.oy);
        c.ui.push(cellTag(id), .{ .transform = .{ 1, 0, 0, 1, tx, ty } });
    }

    /// A rectangle of the content. `x`, `y`: from the top left corner of the cell.
    fn at(c: *const Ctx, x: f32, y: f32, w: f32, h: f32) Rect {
        return .{ .x = x - c.ox, .y = y - c.oy, .w = w, .h = h };
    }

    /// A rectangle at the center of the cell.
    fn mid(c: *const Ctx, w: f32, h: f32) Rect {
        return c.at(@round((c.cw - w) / 2), @round((c.m.icon - h) / 2), w, h);
    }

    /// A cell with one icon.
    fn glyph(c: *Ctx, id: Id, x: f32, icon: ui_mod.Icon, color: zui.Color) f32 {
        const big = id == .launcher;
        const w = if (big) c.m.icon else c.m.glyph + 14;
        if (c.dry) return w;
        const g = if (big) c.m.launcher else c.m.glyph;
        const hid = c.b.hitId(id);
        const r = c.plate(hid, x, w);
        c.b.recordSlot(id, r);
        c.enter(hid, r);
        c.ui.icon(c.mid(g, g), icon, color);
        c.ui.pop();
        return w;
    }

    fn applet(c: *Ctx, a: Applet, x: f32) f32 {
        const sh = c.b.shell;
        const ink = theme.text_primary;
        const dim = theme.text_tertiary;
        switch (a) {
            .launcher => return c.glyph(.launcher, x, .apps, ink),
            .workspaces => return c.workspaces(x),
            .apps => return c.apps(x),
            .clock => return c.clockCell(x),
            .media => return c.media(x),
            .tray => return c.tray(x),
            .resources => return c.resources(x),
            .ime => return c.ime(x),
            .tiling => {
                const mon = sh.comp.snapshot.monitor(c.b.output.nameText());
                const ws_id: i64 = if (mon) |v| v.activeWorkspace.id else 1;
                const has_scroll = comp_mod.caps(sh.comp.driver).layout_scroll;
                const icon: ui_mod.Icon = switch (sh.workspaceMode(ws_id)) {
                    .tile => .tiling,
                    .scroll => if (has_scroll) .layout_scroll else .tiling,
                    .float => .layout_float,
                };
                return c.glyph(.tiling, x, icon, ink);
            },
            .volume => {
                const audio = &sh.audio;
                const icon: ui_mod.Icon = if (!audio.known or audio.muted)
                    .volume_mute
                else if (audio.volume < 0.34)
                    .volume_low
                else
                    .speaker;
                return c.glyph(.volume, x, icon, if (audio.known) ink else dim);
            },
            .network => {
                const net = &sh.net;
                const icon: ui_mod.Icon = if (!net.known) .wifi_off else switch (net.kind) {
                    .ethernet => .ethernet,
                    .wifi => .wifi,
                    .none => .wifi_off,
                };
                const off = net.known and net.kind == .none;
                return c.glyph(.network, x, icon, if (off) dim else ink);
            },
            .notifications => {
                const w = c.glyph(.notifications, x, .bell, if (sh.notes.dnd) dim else ink);
                if (!c.dry) c.noteBadge();
                return w;
            },
            .power => return if (c.foldPower())
                c.powerFold(x)
            else
                c.glyph(.power, x, .power, ink),
            .weather => return c.weatherCell(x),
            .battery => return c.batteryCell(x),
        }
    }

    /// The number of unread notifications, at the top right of the bell.
    fn noteBadge(c: *Ctx) void {
        const ui = c.ui;
        const unread = c.b.shell.notes.unread();
        if (unread == 0) return;
        const r = c.b.anchor(.notifications);
        const label = if (unread > 9) "9+" else ui.fmt("{d}", .{unread});
        const bw = @max(14, @ceil(ui.textWidth(label, 9, .bold)) + 8);
        const g = c.m.glyph;
        const badge: Rect = .{
            .x = @round(r.x + (r.w + g) / 2) + 5 - bw,
            .y = @round(r.y + (r.h - g) / 2) - 5,
            .w = bw,
            .h = 14,
        };
        ui.push(bar_mod.tag_badge, .{});
        ui.box(0, badge, 7, theme.accent);
        ui.label(badge, label, 9, theme.on_accent, .bold, .center);
        ui.pop();
    }

    fn workspaces(c: *Ctx, x0: f32) f32 {
        const ui = c.ui;
        const b = c.b;
        const snap = b.shell.comp.snapshot;
        const mon = snap.monitor(b.output.nameText());
        const active: i64 = if (mon) |v| v.activeWorkspace.id else 1;
        var x = x0;
        var o: [2]f32 = .{ x0, 0 };
        var buf: [16]i64 = undefined;
        for (bar_mod.workspaceIds(b, &buf), 0..) |id, k| {
            const text = wsText(ui, b.shell, id);
            const w = wsCellWidth(ui, c.m, text);
            if (k > 0) x += cell_gap;
            defer x += w;
            if (c.dry) continue;
            const hid: u32 = 0x100 + @as(u32, @intCast(id));
            const r = c.plate(hid, x, w);
            b.ws_rects[@intCast(id - 1)] = r;
            o[1] = r.y;
            const on = id == active;
            const color = wsCellMarks(ui, c.m, r, o, bar_mod.tag_active, on, wsOccupied(snap, id));
            c.enter(hid, r);
            ui.label(c.at(0, 0, w, r.h), text, c.m.t1, color, if (on) .bold else .medium, .center);
            ui.pop();
        }
        return x - x0;
    }

    /// The running applications: one icon for each application, as in the Dock.
    fn apps(c: *Ctx, x0: f32) f32 {
        const ui = c.ui;
        const b = c.b;
        const sh = b.shell;
        const n = @min(b.app_n, c.apps_max);
        if (n == 0) return 0;
        const cw = c.m.app + 8;
        const count: f32 = @floatFromInt(n);
        const total = count * cw + (count - 1) * cell_gap;
        if (c.dry) return total;
        var x = x0;
        for (b.apps[0..n], 0..) |a, i| {
            const app = sh.apps.forClass(a.class);
            const id: u32 = 0x200 + @as(u32, @intCast(i));
            const r = c.plate(id, x, cw);
            b.app_rects[i] = r;
            c.enter(id, r);
            const icon = if (app) |v| v.icon else a.class;
            sh.icons.draw(ui, icon, c.mid(c.m.app, c.m.app), if (app) |v| v.name else a.class);
            ui.pop();
            if (std.mem.eql(u8, a.address, sh.comp.snapshot.active)) {
                const dy: f32 = if (c.top) 2 else c.m.h - 5;
                const dot: Rect = .{ .x = x + (cw - 12) / 2, .y = c.y + dy, .w = 12, .h = 3 };
                ui.glide(ui_mod.tag("bar.appdot", 0), dot, 1.5, theme.accent);
            }
            x += cw + cell_gap;
        }
        return total;
    }

    /// The clock: the time above, the date below.
    fn clockCell(c: *Ctx, x0: f32) f32 {
        const ui = c.ui;
        const b = c.b;
        const cfg = &b.shell.config.current.bar;
        var time_buf: [48]u8 = undefined;
        var date_buf: [64]u8 = undefined;
        const time = clock.formatOptions(&time_buf, c.now, false, cfg.clock_24h, cfg.clock_seconds);
        const date = if (cfg.clock_date) clock.formatDate(&date_buf, c.now) else "";
        // The width is for the widest digits, so the panel keeps its width for each time.
        var wide: [48]u8 = undefined;
        for (time, wide[0..time.len]) |ch, *o| o.* = if (std.ascii.isDigit(ch)) '0' else ch;
        const tw = @max(
            ui.textWidth(wide[0..time.len], c.m.tc, .bold),
            ui.textWidth(time, c.m.tc, .bold),
        );
        const dw = if (date.len > 0) ui.textWidth(date, c.m.t2, .medium) else 0;
        const block = @ceil(@max(tw, dw));
        // The clock is at the end of the status panel: its lines end there too.
        const al: ui_mod.Align = if (c.nest) .end else .center;
        const x = dock_mod.plateInset(c.cfg);
        const w = block + 2 * x;
        if (c.dry) return w;

        const id = c.b.hitId(.clock);
        const r = c.plate(id, x0, w);
        b.pill = r;
        c.b.recordSlot(.clock, r);
        b.hover = ui.hover == id;
        c.enter(id, r);
        defer ui.pop();
        const lines = c.m.clockLines(date.len > 0);
        const y0 = @round((r.h - lines[0] - lines[1]) / 2);
        ui.label(c.at(x, y0, block, lines[0]), time, c.m.tc, theme.text_primary, .bold, al);
        if (date.len > 0) {
            const dr = c.at(x, y0 + lines[0], block, lines[1]);
            ui.label(dr, date, c.m.t2, theme.text_secondary, .medium, al);
        }
        return w;
    }

    fn media(c: *Ctx, x0: f32) f32 {
        const ui = c.ui;
        const sh = c.b.shell;
        if (!sh.media.present()) return 0;
        const title = sh.media.title();
        const g = c.m.glyph;
        const tw = @min(@as(f32, 240), @ceil(ui.textWidth(title, theme.body, .regular)) + 2);
        const w = 8 + g + (if (title.len > 0) 6 + tw else 0) + 8;
        if (c.dry) return w;
        const id = c.b.hitId(.media);
        const r = c.plate(id, x0, w);
        c.b.recordSlot(.media, r);
        c.enter(id, r);
        const icon: ui_mod.Icon = if (sh.media.playing()) .music else .pause;
        ui.icon(c.at(8, @round((r.h - g) / 2), g, g), icon, theme.text_primary);
        const tr = c.at(8 + g + 6, 0, tw, r.h);
        if (title.len > 0) ui.fitted(tr, title, theme.body, theme.text_secondary, .regular, .start);
        ui.pop();
        return w;
    }

    /// The weather: the icon of the condition, then the temperature above the condition.
    fn weatherCell(c: *Ctx, x0: f32) f32 {
        const ui = c.ui;
        const g = @round(0.58 * c.m.icon);
        const temp = weather.headline(ui);
        const note = weather.note();
        const tw = @max(ui.textWidth(temp, c.m.t1, .bold), ui.textWidth(note, c.m.t2, .medium));
        const block = std.math.clamp(@ceil(tw) + 2, 48, 160);
        const inset = dock_mod.plateInset(c.cfg);
        const w = inset + g + 10 + block + inset;
        if (c.dry) return w;
        const id = c.b.hitId(.weather);
        const r = c.plate(id, x0, w);
        c.b.recordSlot(.weather, r);
        c.enter(id, r);
        defer ui.pop();
        const ic = weather.nowIcon();
        ui.icon(c.at(inset, @round((r.h - g) / 2), g, g), ic[0], ic[1]);
        const l1 = @round(c.m.t1 * 1.25);
        const l2 = @round(c.m.t2 * 1.3);
        const y = @round((r.h - l1 - l2) / 2);
        const x = inset + g + 10;
        ui.fitted(c.at(x, y, block, l1), temp, c.m.t1, theme.text_primary, .bold, .start);
        const nr = c.at(x, y + l1, block, l2);
        ui.fitted(nr, note, c.m.t2, theme.text_secondary, .medium, .start);
        return w;
    }

    fn batteryCell(c: *Ctx, x0: f32) f32 {
        if (!battery.present()) return 0;
        const w = c.m.glyph + 14;
        if (c.dry) return w;
        const id = c.b.hitId(.battery);
        const r = c.plate(id, x0, w);
        c.b.recordSlot(.battery, r);
        c.enter(id, r);
        battery.glyph(c.ui, c.mid(c.m.glyph, c.m.glyph));
        c.ui.pop();
        return w;
    }

    /// The tray. Nested look: a chevron shows and hides the items. An item that asks for
    /// attention is always in view.
    fn tray(c: *Ctx, x0: f32) f32 {
        const all = !c.nest or c.b.tray_open;
        const w = c.trayItems(x0, all);
        if (!c.hasMore()) return w;
        const x = x0 + (if (w > 0) w + cell_gap else 0);
        // The items go out to the left of the chevron, and back to the right.
        const icon: ui_mod.Icon = if (all) .chevron_right else .chevron_left;
        const cw = c.m.glyph + 10;
        if (!c.dry) {
            const id = @backingInt(Id.tray_more);
            const r = c.plate(id, x, cw);
            c.b.anchors[id] = r;
            c.enter(id, r);
            // The full glyph size: the same size and stroke as the applet icons.
            const g = c.m.glyph;
            c.ui.icon(c.mid(g, g), icon, theme.text_primary);
            c.ui.pop();
        }
        return x + cw - x0;
    }

    fn trayItems(c: *Ctx, x0: f32, all: bool) f32 {
        const ui = c.ui;
        const b = c.b;
        const sh = b.shell;
        const cw = c.m.tray + 14;
        var x = x0;
        var count: usize = 0;
        for (sh.tray.items.items, 0..) |it, i| {
            if (!it.known or it.status == .passive) continue;
            if (!all and it.status != .attention) continue;
            if (count > 0) x += cell_gap;
            count += 1;
            defer x += cw;
            if (c.dry) continue;
            const id = traybar.id_base + @as(u32, @intCast(i));
            if (sh.traymenu.isOpenFor(it)) c.openPlate(c.plateRect(x, cw));
            const r = c.plate(id, x, cw);
            c.enter(id, r);
            traybar.icon(ui, b, i, it, c.mid(c.m.tray, c.m.tray));
            ui.pop();
            if (it.status == .attention) {
                ui.box(0, .{ .x = r.x + r.w - 8, .y = r.y + 4, .w = 6, .h = 6 }, 3, theme.warning);
            }
        }
        return x - x0;
    }

    /// The system monitor cell (bar_sysmon.zig): live charts that grow into a
    /// larger view while the pointer stays on the cell.
    fn resources(c: *Ctx, x0: f32) f32 {
        const ui = c.ui;
        const sh = c.b.shell;
        const a = &c.b.sysmon_cell;
        const m = c.m;
        const s: bar_sysmon.Sizes = .{
            .icon = m.icon,
            .glyph = m.glyph,
            .t1 = m.t1,
            .t2 = m.t2,
            .abs = sh.sysmon.absolute,
            .hw = bar_sysmon.headWidth(ui, m.t2),
        };
        if (c.dry) return bar_sysmon.width(a, ui, s, c.sysmon_cap);
        const id = c.b.hitId(.resources);
        if (bar_sysmon.step(a, &sh.sysmon, ui.hover == id, c.dt_ms, c.snap)) ui.retry = true;
        const w = bar_sysmon.width(a, ui, s, c.sysmon_cap);
        // No button plate: the cell draws its own plate, which fades out when it opens.
        const r = c.plateRect(x0, w);
        ui.hit(r, id);
        c.b.recordSlot(.resources, r);
        c.enter(id, r);
        const local = c.at(0, 0, r.w, r.h);
        const rad = @min(c.radius(), r.h / 2);
        const hot = ui.hover == id;
        const cap = c.sysmon_cap;
        const place: bar_sysmon.Place = .{ .r = local, .rad = rad, .hot = hot, .cap = cap };
        bar_sysmon.draw(a, ui, &sh.sysmon, s, place);
        ui.pop();
        return w;
    }

    fn ime(c: *Ctx, x0: f32) f32 {
        const ui = c.ui;
        const badge = c.b.shell.kimpanel.shortBadge();
        const w = @max(c.m.glyph + 16, @ceil(ui.textWidth(badge, c.m.t1, .bold)) + 14);
        if (c.dry) return w;
        const id = c.b.hitId(.ime);
        const r = c.plate(id, x0, w);
        c.b.recordSlot(.ime, r);
        c.enter(id, r);
        const g = c.m.glyph;
        if (!bar_mod.imeLogo(ui, c.b.shell, c.mid(g, g)))
            ui.label(c.at(0, 0, w, r.h), badge, c.m.t1, theme.text_primary, .bold, .center);
        ui.pop();
        return w;
    }

    /// The applet of a plugin. Icon only: one icon. Else: the icon, the text, the badge.
    fn plugin(c: *Ctx, idx: usize, x0: f32) f32 {
        const ui = c.ui;
        const sh = c.b.shell;
        if (idx >= sh.plugins.n) return 0;
        const p = &sh.plugins.items[idx];
        const id = bar_mod.id_plugin_base + @as(u32, @intCast(idx));
        const g = c.m.glyph;
        const bg_hex: u24 = if (theme.is_light) 0xF5F2EB else 0x161820;
        const acc = if (p.accent_hex) |hx|
            theme.rgb(theme.ensureContrast(hx, bg_hex, 3.5), 1)
        else
            theme.accent;
        if (p.icon_only) {
            const w = g + 16;
            if (c.dry) return w;
            const r = c.plate(id, x0, w);
            c.enter(id, r);
            bar_mod.pluginGlyph(ui, sh, p, c.mid(g, g), acc);
            ui.pop();
            bar_mod.pluginDot(ui, p, ui_mod.centered(r, g + 8, g + 8));
            return w;
        }
        const gs = @round(0.8 * g);
        const txt = if (p.text.len > 0) p.text.slice() else p.title();
        const tw = @min(@as(f32, 200), @ceil(ui.textWidth(txt, c.m.t2, .medium)) + 2);
        const bw: f32 = if (p.badge.len > 0)
            @ceil(ui.textWidth(p.badge.slice(), 9, .bold)) + 12
        else
            0;
        const w = 8 + gs + 5 + tw + (if (bw > 0) 4 + bw else 0) + 8;
        if (c.dry) return w;
        const r = c.plate(id, x0, w);
        c.enter(id, r);
        defer ui.pop();
        bar_mod.pluginGlyph(ui, sh, p, c.at(8, @round((r.h - gs) / 2), gs, gs), acc);
        ui.fitted(c.at(8 + gs + 5, 0, tw, r.h), txt, c.m.t2, theme.text_primary, .medium, .start);
        if (bw > 0) {
            const br = c.at(w - 8 - bw, @round((r.h - 14) / 2), bw, 14);
            ui.box(0, br, theme.controlRadius(14), acc);
            ui.label(br, p.badge.slice(), 9, theme.on_accent, .bold, .center);
        }
        return w;
    }

    fn unit(c: *Ctx, u: Unit, x: f32) f32 {
        if (u.kind) |k| return c.customUnit(k, u.slot_idx, u.arg.slice(), x);
        return if (u.plugin) |idx| c.plugin(idx, x) else c.applet(u.applet, x);
    }

    fn customUnit(c: *Ctx, k: config.AppletKind, si: u8, arg: []const u8, x: f32) f32 {
        const b = c.b;
        if (!c.dry and si < b.slot_kinds.len) {
            b.slot_kinds[si] = k;
            b.slot_args[si].set(arg);
        }
        b.cur_slot_idx = si;
        defer b.cur_slot_idx = null;
        if (bar_slots.kindToApplet(k)) |ap| return c.applet(ap, x);
        return switch (k) {
            .spacer => bar_slots.spacerWidth(arg),
            .separator => blk: {
                if (!c.dry) {
                    const line: Rect = .{ .x = x + 5, .y = c.y + 14, .w = 1, .h = c.m.h - 28 };
                    c.ui.box(0, line, 0, theme.separator);
                }
                break :blk 11;
            },
            .show_desktop => c.glyph(.show_desktop, x, .monitor, theme.text_secondary),
            .plugin => if (bar_slots.findPlugin(b.shell, arg)) |pi| c.plugin(pi, x) else 0,
            else => 0,
        };
    }

    /// True for a plugin that the chevron of the tray shows and hides: a button at the
    /// right side with no text and no badge. A plugin with a value stays in view.
    fn inTray(c: *const Ctx, p: *const bar_mod.Plugin) bool {
        const bar = &c.b.shell.config.current.bar;
        if (!c.nest or bar.custom_layout or bar.zoneOf(.tray, true) == .off) return false;
        return p.isApplet() and p.icon_only and p.badge.len == 0 and
            (p.zone == .right or p.zone == .center);
    }

    /// True when the power item has no key: it is behind an arrow at the outer
    /// end of the right side, after the clock.
    fn foldPower(c: *const Ctx) bool {
        return c.b.shell.config.current.bar.item_power == null;
    }

    /// The arrow of the power item. The arrow points right and shows the power
    /// button. Then it points left and hides the power button again.
    fn powerFold(c: *Ctx, x0: f32) f32 {
        const cw = c.m.glyph + 10;
        if (!c.dry) {
            const id = @backingInt(Id.power_more);
            const r = c.plate(id, x0, cw);
            c.b.anchors[id] = r;
            c.enter(id, r);
            const g = @round(0.75 * c.m.glyph);
            const icon: ui_mod.Icon = if (c.b.power_open) .chevron_left else .chevron_right;
            c.ui.icon(c.mid(g, g), icon, theme.text_primary);
            c.ui.pop();
        }
        if (!c.b.power_open) return cw;
        const x = x0 + cw + cell_gap;
        return x + c.glyph(.power, x, .power, theme.text_primary) - x0;
    }

    /// The chevron has something to show or to hide.
    fn hasMore(c: *const Ctx) bool {
        if (!c.nest) return false;
        if (traybar.visibleCount(c.b.shell) > 0) return true;
        for (c.b.shell.plugins.slice()) |*p| if (c.inTray(p)) return true;
        return false;
    }

    fn addPlugins(c: *Ctx, s: *Side, zone: config.BarZone) void {
        for (c.b.shell.plugins.slice(), 0..) |*p, i| {
            if (!p.isApplet() or p.zone != zone) continue;
            if (!c.b.tray_open and c.inTray(p)) continue;
            const k: u8 = @intCast(@min(i, 16));
            const key: u5 = @intCast(applet_n + k);
            s.add(.{ .plugin = i, .group = 100 + k, .key = key, .w = c.plugin(i, 0) });
        }
    }

    /// The units and the panels of one side, with their widths.
    fn collect(c: *Ctx, right: bool, nest: bool) Side {
        var s: Side = .{ .end = c.end };
        if (right) s.keep = .{
            if (c.b.tray_open) .tray else null,
            if (c.b.power_open) .power else null,
        };
        c.dry = true;
        const bar_cfg = &c.b.shell.config.current.bar;
        if (bar_cfg.custom_layout) {
            const lay = bar_cfg.resolvedLayout(true);
            const zones: []const config.BarZone = if (!right) &.{.left} else &.{ .right, .center };
            var has_power = false;
            for (zones) |z| {
                for (0..lay.island_count) |ii| {
                    if (lay.islands[ii].zone != z) continue;
                    const grp: u8 = @intCast(ii + 1);
                    const key: u5 = @intCast(@min(ii, 29));
                    for (0..lay.slot_count) |si| {
                        const sl = &lay.slots[si];
                        if (sl.island != ii) continue;
                        const w = c.customUnit(sl.kind, @intCast(si), sl.arg.slice(), 0);
                        var u: Unit = .{
                            // The applet gives the drop order (dropOne).
                            .applet = bar_slots.kindToApplet(sl.kind) orelse .launcher,
                            .kind = sl.kind,
                            .slot_idx = @intCast(si),
                            .group = grp,
                            .key = key,
                            .w = w,
                        };
                        u.arg.set(sl.arg.slice());
                        s.add(u);
                        if (sl.kind == .power) has_power = true;
                    }
                }
            }
            // A layout with no power slot: the power item goes behind the
            // arrow at the outer end, as in the default layout.
            if (right and !has_power and c.foldPower()) s.add(.{
                .applet = .power,
                .group = 200,
                .key = 29,
                .w = c.applet(.power, 0),
            });
            s.group(nest, right);
            return s;
        }
        var buf: config.AppletOrder = undefined;
        if (right) c.addPlugins(&s, .right);
        // The plugins of the center zone are before the power item.
        var center = !right;
        for (bar_cfg.sideApplets(right, &buf)) |a| {
            if (a == .power and !center) {
                c.addPlugins(&s, .center);
                center = true;
            }
            s.add(.{
                .applet = a,
                .group = bar_pill.islandGroup(a),
                .key = @intCast(@backingInt(a)),
                .w = c.applet(a, 0),
            });
        }
        if (!center) c.addPlugins(&s, .center);
        // The power item with no key goes behind an arrow at the outer end.
        if (right and c.foldPower()) s.add(.{
            .applet = .power,
            .group = bar_pill.islandGroup(.power),
            .key = @intCast(@backingInt(Applet.power)),
            .w = c.applet(.power, 0),
        });
        if (!right) c.addPlugins(&s, .left);
        s.group(nest, right);
        return s;
    }

    /// The panels of one side for a room of `span`. Too little room: the apps applet
    /// shows less applications first, then
    /// units leave the side (`drop_order`).
    fn fit(c: *Ctx, right: bool, nest: bool, room: f32) Side {
        const nub = c.hasNub(right);
        const span = if (nub) @max(0, room - nub_w) else room;
        c.sysmon_cap = no_cap;
        var s = c.collect(right, nest);
        // The room that this side needs beyond the room of a Dock with its full
        // length. The Dock lends it first (lendRoom).
        // A fused side has the gap too, so it asks the Dock only for the rest.
        s.need = @max(0, s.width() - (span + bar_dock.dock_gap - fuse_gap - c.lent / 2));
        // Too little room: the side first becomes one island with the Dock and
        // takes the gap to the Dock body. Only then units leave it. A side that is
        // one island already stays one while it is almost as wide (fuse_hold), so
        // a text that changes its width does not open and close the joint.
        const was = c.b.fuse[@intFromBool(right)] > 0.5;
        // A side that is one island with the Dock stays one (Bar.fuse_lock).
        const crowded = c.dock != null and (c.b.fuse_lock[@intFromBool(right)] or
            s.width() > span - fuse_near or (was and s.width() > span - fuse_near - fuse_hold));
        const fit_w = if (crowded) span + bar_dock.dock_gap - fuse_gap else span;
        // An open system monitor cell takes only the free room of the side, so a
        // long Dock never pushes the panel out (bar_sysmon.width).
        if (s.width() > fit_w) if (s.sysmonWidth()) |sw| {
            c.sysmon_cap = @max(0, sw - (s.width() - fit_w));
            s = c.collect(right, nest);
        };
        const over = s.width() - fit_w;
        if (over > 0 and s.has(.apps)) {
            const drop: usize = @intFromFloat(@ceil(over / (c.m.app + 8 + cell_gap)));
            c.apps_max = @min(c.b.app_n, c.apps_max) -| drop;
            s = c.collect(right, nest);
        }
        while (s.width() > fit_w and s.dropOne()) s.group(nest, right);
        // The strip is in the panel at the outer end.
        if (nub and s.panel_n > 0) s.panels[if (right) s.panel_n - 1 else 0].w += nub_w;
        s.sysmon_cap = c.sysmon_cap;
        s.full = crowded;
        return s;
    }

    /// The end of the Dock body on the side `right`, in bar coordinates. Null: no Dock.
    fn dockEnd(c: *const Ctx, right: bool) ?f32 {
        const dx = c.dock orelse return null;
        return if (right) dx + c.dock_w else dx;
    }

    fn hasNub(c: *const Ctx, right: bool) bool {
        return c.b.shell.config.current.bar.show_desktop == @as(config.EdgeSide, if (right)
            .right
        else
            .left);
    }

    /// The Show Desktop strip at the outer end of the panel `glass`: a thin line. Its
    /// hit region goes to the edge of the panel.
    fn nubStrip(c: *Ctx, glass: Rect, right: bool) void {
        const ui = c.ui;
        const id = @backingInt(Id.show_desktop);
        const room = nub_w + c.end;
        const x = if (right) glass.x + glass.w - room else glass.x;
        const r: Rect = .{ .x = x, .y = glass.y, .w = room, .h = glass.h };
        c.b.anchors[id] = r;
        ui.hit(r, id);
        const hot = ui.hover == id or ui.pressed == id;
        const h = @round(glass.h * @as(f32, if (hot) 0.5 else 0.32));
        const line: Rect = .{
            .x = @round(x + room / 2) + @as(f32, if (right) -2 else 1),
            .y = glass.y + @round((glass.h - h) / 2),
            .w = if (hot) 2 else 1,
            .h = h,
        };
        ui.box(0, line, 1, if (hot) theme.text_primary else theme.text_tertiary);
    }

    /// The width of a panel in this frame. A new width comes in some frames.
    fn shown(c: *Ctx, key: u5, w: f32) f32 {
        const v = &c.b.panel_w[key];
        c.seen |= @as(u32, 1) << key;
        if (c.snap or v.* <= 0) {
            v.* = w;
            return w;
        }
        v.* = ui_mod.approach(v.*, w, c.dt_ms, width_tau_ms);
        if (v.* != w) c.ui.retry = true;
        return v.*;
    }

    /// A panel that is not in this build gets its full width at once when it comes back.
    fn forget(c: *Ctx) void {
        for (&c.b.panel_w, 0..) |*v, i| {
            if (c.seen & (@as(u32, 1) << @intCast(i)) == 0) v.* = 0;
        }
    }

    /// Draw the body of a panel. `near`: a side of the body (left, right) has a panel
    /// next to it. The shadow stops in the middle of the gap at such a side. Two shadows
    /// that overlap in the gap are dark enough for the blur of the compositor, and the
    /// gap then shows a dark bridge between the two panels.
    /// A fused end (c.ext): the body reaches past the end and the end cuts it,
    /// so the end is flat and the body runs on into the Dock body.
    fn body(c: *Ctx, glass: Rect, near: [2]bool) void {
        const ui = c.ui;
        const e = c.ext;
        const far: f32 = 2 * theme.shadow_margin;
        const x0 = glass.x - (if (near[0]) panel_gap / 2 else far);
        const x1 = glass.x + glass.w + (if (near[1]) panel_gap / 2 else far);
        const room: Rect = .{ .x = x0, .y = glass.y - far, .w = x1 - x0, .h = glass.h + 2 * far };
        const cut = near[0] or near[1];
        if (cut) ui.push(0, .{ .clip = .{ .rect = room } });
        dock_mod.drawBodyFused(ui, glass, c.cfg, c.solid, e);
        if (cut) ui.pop();
    }

    /// The liquid bridge from the panel `glass` to the Dock body (island_bridge.zig).
    fn bridge(c: *Ctx, glass: Rect) void {
        const dx = c.dock orelse return;
        const all = c.cfg;
        if (theme.is_liquid or all.dock.style == .minimal or all.dock.style == .full) return;
        if (dock_mod.hasPolygon(all)) return;
        const dock_body: Rect = .{ .x = dx, .y = glass.y, .w = c.dock_w, .h = glass.h };
        const rad = dock_mod.bodyRadius(all, @min(glass.w, glass.h));
        const fill = dock_mod.solidFill(&all.dock, c.solid);
        const ext = @max(c.ext[0], c.ext[1]);
        island_bridge.draw(c.ui, glass, dock_body, rad, ext, fill, c.ui.scale);
    }

    /// The panel takes input.
    fn addIsland(c: *Ctx, glass: Rect) void {
        const b = c.b;
        if (b.island_n == b.islands.len) return;
        b.islands[b.island_n] = glass;
        b.island_n += 1;
    }

    /// Draw one panel. `glass`: the body, with the width of this frame. `x0`: the left
    /// edge of the content at its full width. `near`: see `body`.
    fn panel(c: *Ctx, s: *const Side, p: Panel, glass: Rect, x0: f32, near: [2]bool) void {
        const ui = c.ui;
        c.body(glass, near);
        c.addIsland(glass);
        // The width changes: the content is at its last place, and the body cuts it.
        const cut = glass.w != p.w;
        const rad = dock_mod.bodyRadius(c.cfg, @min(glass.w, glass.h));
        if (cut) ui.push(0, .{ .clip = .{ .rect = glass, .radius = rad } });
        defer if (cut) ui.pop();
        var x = x0 + c.end;
        const units = s.units[p.first..][0..p.n];
        for (units, 0..) |u, i| {
            if (i > 0) x += if (units[i - 1].group == u.group) cell_gap else group_gap;
            _ = c.unit(u, x);
            x += u.w;
        }
        // The value of a plugin goes around the edge of its panel.
        const plugins = c.b.shell.plugins.items;
        for (units) |u| if (u.plugin) |pi| if (pi < plugins.len) if (plugins[pi].progress) |pv| {
            return island_edge.draw(ui, glass, rad, pv);
        };
    }

    /// Draw the panels of one side from the end of the screen to the Dock. A panel that
    /// has no room is not drawn.
    fn drawSide(c: *Ctx, s: *const Side, right: bool, lo: f32, hi: f32) void {
        c.dry = false;
        c.sysmon_cap = s.sysmon_cap;
        // A side with no panel: the strip has its own small panel.
        if (s.panel_n == 0 and c.hasNub(right) and hi - lo >= 2 * c.end + nub_w) {
            const w = 2 * c.end + nub_w;
            const x = if (right) hi - w else lo;
            const glass: Rect = .{ .x = x, .y = c.y, .w = w, .h = c.m.h };
            c.body(glass, .{ false, false });
            c.addIsland(glass);
            c.nubStrip(glass, right);
        }
        var edge: f32 = if (right) hi else lo;
        for (0..s.panel_n) |i| {
            const p = s.panels[if (right) s.panel_n - 1 - i else i];
            // A panel with too little room is cut, not left out. The panel next
            // to the Dock can also fill the gap: it then flows into the Dock body.
            const inner = i + 1 == s.panel_n;
            // The exact end of the Dock body, so the two bodies meet with no seam.
            const gap = bar_dock.dock_gap;
            const lo_x = if (right and inner) c.dockEnd(true) orelse lo - gap else lo;
            const hi_x = if (!right and inner) c.dockEnd(false) orelse hi + gap else hi;
            const room = if (right) edge - lo_x else hi_x - edge;
            // A full side: the inner panel fills all the room up to the Dock body
            // and flows into it, also when units left the side.
            const want = if (inner and s.full) room - fuse_gap else p.w;
            // A side that is one island already follows the Dock at once: a width
            // that moves in some frames opens a gap to the Dock.
            if (inner and s.full and c.b.fuse[@intFromBool(right)] >= 1) c.b.panel_w[p.key] = want;
            const w = @min(c.shown(p.key, want), room);
            if (w < 2 * c.end) continue;
            const x = if (right) edge - w else edge;
            // Each panel slides on its own: from the Dock to the screen end.
            const slot: u6 = @as(u6, @intFromBool(right)) * 32 + p.key;
            if (c.slides) bar_dock.slidePanel(c.ui, c.b, slot, s.panel_n - 1 - i, s.panel_n);
            defer if (c.slides) c.ui.pop();
            const glass: Rect = .{ .x = x, .y = c.y, .w = w, .h = c.m.h };
            // The panel before is nearer to the screen end.
            const before = i > 0;
            const after = i + 1 < s.panel_n;
            const near: [2]bool = if (right) .{ after, before } else .{ before, after };
            const nub = i == 0 and c.hasNub(right);
            // The outer end of the panel keeps its place.
            const x0 = if (right) x + w - p.w else x + if (nub) nub_w else 0;
            // The panel next to the Dock flows into the Dock body: a full side
            // becomes one island with the Dock (Bar.fuse).
            const f = c.b.fuse[@intFromBool(right)] * dock_mod.bodyRadius(c.cfg, c.m.h);
            if (inner) c.ext = if (right) .{ f, 0 } else .{ 0, f };
            c.panel(s, p, glass, x0, near);
            if (inner) c.bridge(glass);
            c.ext = .{ 0, 0 };
            if (nub) c.nubStrip(glass, right);
            edge = if (right) x - panel_gap else x + w + panel_gap;
        }
    }
};

/// A side that is one island with the Dock is one object: the joint does not open
/// while the pointer is on the bar or the Dock, and for fuse_keep_ms after it left.
/// Only the content moves inside. Then the side measures its room again.
fn lockFuse(ui: *Ui, b: *Bar, shown: bool) void {
    const on = b.pointer_in or if (b.output.dock) |d| d.inside else false;
    if (on) b.fuse_seen_ns = ui.now_ns;
    const busy = on or ui.now_ns -| b.fuse_seen_ns < fuse_keep_ms * std.time.ns_per_ms;
    for (&b.fuse_lock, b.fuse_t) |*lock, t| lock.* = shown and busy and (lock.* or t >= 1);
    // The count down ends in a build.
    if ((b.fuse_lock[0] or b.fuse_lock[1]) and !on) ui.retry = true;
}

pub fn build(ui: *Ui, b: *Bar) void {
    const sh = b.shell;
    const cfg = &sh.config.current;
    const m = Metrics.of(&cfg.dock);
    const top = cfg.dock.position == .top;
    const margin: f32 = @floatFromInt(cfg.dock.margin);
    // A new canvas has a new scene: no cell is large, and no panel moves.
    const fresh = b.last_canvas != ui.canvas;
    if (fresh) b.zoom_id = 0;
    b.island_n = 0;
    const slot = bar_dock.slot(b, ui.width, ui.height);
    const how = bar_dock.begin(ui, b, slot);
    if (how == .none) return syncInput(ui, b, slot);
    defer bar_dock.end(ui, how);

    const z = bar_dock.sides(ui.width, @max(edge_margin, margin), slot);
    const nest = cfg.bar.look(true) == .nested;
    var c: Ctx = .{
        .ui = ui,
        .b = b,
        .m = m,
        .cfg = cfg,
        .end = dock_mod.endPad(cfg),
        .y = if (top) margin else ui.height - margin - m.h,
        .top = top,
        .now = clock.local(loop.realtimeS() + sh.clock_offset_s),
        .apps_max = b.app_n,
        .nest = nest,
        .dt_ms = ui_mod.frameMs(ui.now_ns, &b.ease_ns),
        .snap = fresh or !ui_mod.animOn(),
        .slides = how == .group,
        .dock = if (slot.state == .shown) slot.x else null,
        .dock_w = slot.w,
        .lent = if (b.output.dock) |d| d.lent else 0,
        .solid = if (b.output.dock) |d| d.solid else 0,
    };
    // The Dock moves the solid material. Build again while it moves.
    if (b.output.dock) |d| {
        if (d.solid != @as(f32, if (d.covered) 1 else 0)) ui.retry = true;
    }
    const left = c.fit(false, nest, z.span(false));
    const right = c.fit(true, nest, z.span(true));
    // A full side fuses with the Dock (body). The Dock draws its fused ends
    // from Bar.fuse too, so it builds again while the value moves.
    const fuse_old = b.fuse;
    // A Dock that comes back plays its show motion first. Then the sides fuse.
    const shows = if (b.output.dock) |d| d.revealing() else false;
    if (shows) ui.retry = true;
    for ([2]bool{ left.full, right.full }, 0..) |full, i| {
        // The merge takes fuse_ms; smoothstep eases both ends.
        const want: f32 = if (full and c.dock != null and !shows) 1 else 0;
        const step: f32 = if (c.snap) 1 else c.dt_ms / fuse_ms;
        const t = &b.fuse_t[i];
        t.* = if (want > t.*) @min(want, t.* + step) else @max(want, t.* - step);
        b.fuse[i] = t.* * t.* * (3 - 2 * t.*);
        if (t.* != want) ui.retry = true;
    }
    if (!std.meta.eql(fuse_old, b.fuse)) if (b.output.dock) |d| d.surface.invalidate();
    lockFuse(ui, b, c.dock != null);
    // Borrow room from the Dock first: its capsule gets short (Dock.askRoom). A locked
    // joint keeps the Dock as it is.
    const locked = b.fuse_lock[0] or b.fuse_lock[1];
    if (b.output.dock) |d| if (!locked) d.askRoom(@max(left.need, right.need));
    c.drawSide(&left, false, z.left_lo, z.left_hi);
    c.drawSide(&right, true, z.right_lo, z.right_hi);
    c.forget();

    const open = sh.popup.openPage();
    if (open != .none) if (Page.barItem(open)) |id| {
        var r = b.anchor(@fromBackingInt(@intCast(id)));
        // The weather cell and the main capsule in the Dock open the center popup too.
        if (open == .center) {
            const ax = sh.popup.anchor_x;
            const wr = b.anchor(.weather);
            if (ax >= wr.x and ax < wr.x + wr.w) r = wr;
            if (ax < r.x or ax >= r.x + r.w) r = .{};
        }
        if (r.w > 0 and sh.popup.output == b.output) c.openPlate(r);
    };

    syncInput(ui, b, slot);
}

/// The input region: the panels, and the line at the screen edge when the Dock can
/// hide. The pointer on this line shows the Dock and the panels, also where there is
/// no panel (bar_dock.pointer). Hidden with the Dock: the panels take no input.
fn syncInput(ui: *const Ui, b: *Bar, slot: bar_dock.Slot) void {
    const sh = b.shell;
    if (slot.state == .hidden) b.island_n = 0;
    if (!bar_dock.reserves(sh) and b.island_n < b.islands.len) {
        const top = sh.config.current.dock.position == .top;
        b.islands[b.island_n] = edgeLine(ui.width, ui.height, top);
        b.island_n += 1;
    }
    b.syncPillInput(true);
}

fn edgeLine(w: f32, h: f32, top: bool) Rect {
    return .{ .x = 0, .y = if (top) 0 else h - 1, .w = w, .h = 1 };
}

/// The bar option hover_expand: the tray and the power arrow open while the
/// pointer is on them. They close when the pointer goes to another cell. A gap
/// between two cells (id 0) changes nothing.
fn unfold(b: *Bar, id: u32) void {
    const sh = b.shell;
    if (!sh.config.current.bar.hover_expand or id == 0) return;
    const tray = id == @backingInt(Id.tray_more) or traybar.isTray(id);
    const power = id == @backingInt(Id.power_more) or id == @backingInt(Id.power);
    setOpen(b, tray or sh.traymenu.isOpen(), power or sh.popup.openPage() == .power);
}

/// The pointer left the bar. With hover_expand the tray and the power arrow
/// close. An open tray menu or power popup keeps its item open.
pub fn leave(b: *Bar) void {
    const sh = b.shell;
    if (!sh.config.current.bar.hover_expand or !bar_dock.active(sh)) return;
    setOpen(b, sh.traymenu.isOpen(), sh.popup.openPage() == .power);
}

fn setOpen(b: *Bar, tray: bool, power: bool) void {
    if (b.tray_open == tray and b.power_open == power) return;
    b.tray_open = tray;
    b.power_open = power;
    b.surface.invalidate();
}

test "the line at the screen edge has the width of the screen" {
    const eq = std.testing.expectEqual;
    try eq(Rect{ .x = 0, .y = 99, .w = 1920, .h = 1 }, edgeLine(1920, 100, false));
    try eq(Rect{ .x = 0, .y = 0, .w = 1920, .h = 1 }, edgeLine(1920, 100, true));
}

test "the content sizes follow the icon size of the Dock" {
    const eq = std.testing.expectEqual;
    var cfg: config.Config.Dock = .{};
    cfg.icon_size = 52;
    const m = Metrics.of(&cfg);
    try eq(@as(f32, 68), m.h);
    try eq(@as(f32, 22), m.glyph);
    try eq(@as(f32, 28), m.launcher);
    try eq(@as(f32, 32), m.app);
    try eq(@as(f32, 20), m.tray);
    try eq(@as(f32, 16), m.t1);
    try eq(@as(f32, 12), m.t2);
    try eq(@as(f32, 18), m.tc);
}

test "the two lines of the clock fit in a cell at each Dock size" {
    for ([_]u16{ 32, 52, 96 }) |size| {
        var cfg: config.Config.Dock = .{};
        cfg.icon_size = size;
        const m = Metrics.of(&cfg);
        const lines = m.clockLines(true);
        try std.testing.expect(lines[0] + lines[1] <= m.icon);
        try std.testing.expect(m.glyph + 16 <= m.h);
        try std.testing.expect(m.app <= m.icon);
    }
}

test "the units of a side make panels" {
    const eq = std.testing.expectEqual;
    var s: Side = .{};
    s.add(.{ .applet = .tray, .group = 6, .key = 5, .w = 100 });
    s.add(.{ .applet = .media, .group = 5, .key = 4, .w = 0 });
    s.add(.{ .applet = .volume, .group = 8, .key = 9, .w = 40 });
    s.add(.{ .applet = .network, .group = 8, .key = 10, .w = 40 });
    try eq(@as(usize, 3), s.unit_n);
    s.group(false, true);
    try eq(@as(usize, 2), s.panel_n);
    try eq(@as(f32, 100 + 2 * pad_x), s.panels[0].w);
    try eq(@as(f32, 80 + cell_gap + 2 * pad_x), s.panels[1].w);
    try eq(s.panels[0].w + panel_gap + s.panels[1].w, s.width());
    s.group(true, true);
    try eq(@as(usize, 1), s.panel_n);
    try eq(@as(f32, 180 + group_gap + cell_gap + 2 * pad_x), s.panels[0].w);
    try eq(@as(u5, 31), s.panels[0].key);

    // Too little room: a plugin leaves first, then the applets in the drop order.
    s.add(.{ .plugin = 0, .group = 100, .key = 13, .w = 30 });
    s.add(.{ .applet = .power, .group = 9, .key = 12, .w = 40 });
    try std.testing.expect(s.dropOne());
    try eq(@as(usize, 4), s.unit_n);
    try eq(Applet.power, s.units[3].applet);
    try std.testing.expect(s.units[3].plugin == null);
    try std.testing.expect(s.dropOne());
    try eq(Applet.network, s.units[1].applet);
    try std.testing.expect(s.dropOne() and s.dropOne());
    try eq(@as(usize, 1), s.unit_n);
    try eq(Applet.power, s.units[0].applet);
    // The last unit stays: the side never goes away.
    try std.testing.expect(!s.dropOne());
    try eq(@as(usize, 1), s.unit_n);
}

test "an open tray leaves the side last" {
    var s: Side = .{ .keep = .{ .tray, null } };
    s.add(.{ .applet = .tray, .group = 6, .key = 5, .w = 100 });
    s.add(.{ .applet = .network, .group = 8, .key = 10, .w = 40 });
    s.add(.{ .applet = .clock, .group = 9, .key = 3, .w = 60 });
    try std.testing.expect(s.dropOne());
    try std.testing.expect(s.has(.tray));
    try std.testing.expect(s.dropOne());
    try std.testing.expect(s.has(.tray));
    try std.testing.expectEqual(@as(usize, 1), s.unit_n);
}

test "a panel has the corner radius of the Dock body" {
    const eq = std.testing.expectEqual;
    const shape = theme.shape;
    defer theme.shape = shape;
    var cfg: config.Config = .{};
    cfg.dock.radius = 22;
    theme.shape = .rounded;
    cfg.dock.style = .glass;
    try eq(@as(f32, 22), dock_mod.bodyRadius(&cfg, 68));
    try eq(@as(f32, 20), dock_mod.bodyRadius(&cfg, 40));
    cfg.dock.style = .minimal;
    try eq(@as(f32, 22), dock_mod.bodyRadius(&cfg, 68));
    cfg.dock.style = .pill;
    try eq(@as(f32, 34), dock_mod.bodyRadius(&cfg, 68));
    cfg.dock.style = .full;
    try eq(@as(f32, 0), dock_mod.bodyRadius(&cfg, 68));
    cfg.dock.style = .glass;
    theme.shape = .pill;
    try eq(@as(f32, 34), dock_mod.bodyRadius(&cfg, 68));
    theme.shape = .rect;
    try eq(@as(f32, 0), dock_mod.bodyRadius(&cfg, 68));

    // Beside the Dock, [bar] style gives the outline of the Dock and the panels.
    cfg.bar.islands = true;
    cfg.bar.style = .pill;
    try eq(@as(f32, 34), dock_mod.bodyRadius(&cfg, 68));
    try eq(dock_mod.pad, dock_mod.endPad(&cfg));
    cfg.bar.style = .parallelogram;
    try eq(@as(f32, 0), dock_mod.bodyRadius(&cfg, 68));
    try std.testing.expect(dock_mod.endPad(&cfg) > dock_mod.pad);
}
