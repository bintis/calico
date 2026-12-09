// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The panels of the bar beside the Dock ([bar] beside_dock, bar_dock.zig). The look
//! follows the dock of the Deepin desktop (DDE):
//! - A panel has the height, the material and the corner radius of the Dock body.
//! - The applets are cells in a panel. A cell is as high as a Dock icon. Its content
//!   is at the center of the cell and its size follows the Dock icon size.
//! - The clock has two lines: the time above, the date below.
//! - At the left of the Dock: the left zone. At the right: the right zone, then the
//!   center zone (the clock), then the power item, then the Show Desktop nub.
//! - [bar] island_look = separate: one panel for each group of applets.
//!   nested: one panel for each side, with separators between the groups.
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
const traybar = @import("traybar.zig");
const ws_menu = @import("ws_menu.zig");

const Bar = bar_mod.Bar;
const Applet = bar_mod.Applet;
const Id = bar_mod.Id;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Page = popup_mod.Page;

/// The margin at the two ends of the screen.
const edge_margin: f32 = 10;
/// The gap between two panels.
const panel_gap: f32 = 10;
/// The room at the two ends of a panel.
const pad_x: f32 = 8;
/// The gap between two cells of one group.
const cell_gap: f32 = 2;
/// The room of the separator between two groups in one panel.
const sep_w: f32 = 13;
const nub_w: f32 = 10;
/// How much the content of the cell under the pointer grows.
const zoom: f32 = 1.18;
/// The same for a cell with text. A wide cell must stay in its panel.
const zoom_wide: f32 = 1.06;
/// The time constant of the width of a panel.
const width_tau_ms: f32 = 55;
/// The largest width of one more item of the clock cell (music, window, weather).
const extra_max: f32 = 220;
const extra_gap: f32 = 14;
const applet_n = std.enums.values(Applet).len;
/// The applets that leave a side with too little room, the first one first. The plugins
/// leave before the applets.
const drop_order = [applet_n]Applet{
    .media,         .resources, .tray,       .ime,   .tiling,   .network, .volume,
    .notifications, .apps,      .workspaces, .clock, .launcher, .power,
};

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

/// The applets of one side of the Dock, in the order of the DDE dock. Left: the left
/// zone. Right: the right zone, then the center zone, then the power item.
pub fn order(cfg: *const config.Config.Bar, right: bool, out: *[applet_n]Applet) usize {
    var n: usize = 0;
    if (!right) {
        for (cfg.item_order) |a| if (cfg.zoneOf(a) == .left) {
            out[n] = a;
            n += 1;
        };
        return n;
    }
    for ([_]config.BarZone{ .right, .center }) |zone| {
        for (cfg.item_order) |a| if (a != .power and cfg.zoneOf(a) == zone) {
            out[n] = a;
            n += 1;
        };
    }
    const power = cfg.zoneOf(.power);
    if (power == .right or power == .center) {
        out[n] = .power;
        n += 1;
    }
    return n;
}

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

    fn add(s: *Side, u: Unit) void {
        if (u.w <= 0 or s.unit_n == s.units.len) return;
        s.units[s.unit_n] = u;
        s.unit_n += 1;
    }

    fn has(s: *const Side, a: Applet) bool {
        for (s.units[0..s.unit_n]) |u| if (u.plugin == null and u.applet == a) return true;
        return false;
    }

    /// Remove one unit for a side with too little room: the last plugin, or else the
    /// first applet of `drop_order` that the side has. False: the side has no unit.
    fn dropOne(s: *Side) bool {
        var at: ?usize = null;
        for (s.units[0..s.unit_n], 0..) |u, i| if (u.plugin != null) {
            at = i;
        };
        if (at == null) find: for (drop_order) |a| {
            for (s.units[0..s.unit_n], 0..) |u, i| if (u.applet == a) {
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
                p.w += (if (same) cell_gap else sep_w) + u.w;
                p.n += 1;
                continue;
            }
            const key: u5 = if (nest) (if (right) 31 else 30) else u.key;
            s.panels[s.panel_n] = .{ .first = i, .key = key, .w = 2 * pad_x + u.w };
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

/// True when the cell of this hit id has text. Such a cell grows less.
fn wideCell(b: *const Bar, id: u32) bool {
    const base = bar_mod.id_plugin_base;
    const plugins = &b.shell.plugins;
    if (id >= base and id < base + plugins.n) return !plugins.items[id - base].icon_only;
    if (id >= bar_mod.id_slot_base and id < bar_mod.id_slot_base + config.max_slots) {
        return switch (b.slot_kinds[id - bar_mod.id_slot_base]) {
            .clock, .media, .resources => true,
            else => false,
        };
    }
    return switch (@as(Id, @fromBackingInt(@intCast(id)))) {
        .clock, .media, .resources => true,
        else => false,
    };
}

/// The pointer is on the cell with the hit id (0: on no cell). The content of this cell
/// grows, and the content of the cell before goes back.
pub fn hover(b: *Bar, id: u32) void {
    if (!bar_dock.active(b.shell)) return;
    const next: u32 = if (id == @intFromEnum(Id.show_desktop)) 0 else id;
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
    dock: *const config.Config.Dock,
    /// The top edge of the panels.
    y: f32,
    /// The Dock is at the top edge of the screen.
    top: bool,
    now: clock.Local,
    /// true: the applets give their width and draw nothing.
    dry: bool = true,
    /// The largest number of running applications that the apps applet shows.
    apps_max: usize,
    /// The clock cell shows the other items of the capsule (music, window, weather).
    extras: bool = true,
    /// The time since the last build, for the width of the panels.
    dt_ms: f32,
    /// true: the panels get their width at once.
    snap: bool,
    /// The keys of the panels of this build.
    seen: u32 = 0,
    /// The offset from the corner of the current cell to the origin of its group.
    ox: f32 = 0,
    oy: f32 = 0,
    /// The size of the current cell.
    cw: f32 = 0,

    fn radius(c: *const Ctx) f32 {
        return if (theme.shape == .rect) 0 else c.m.icon * 0.24;
    }

    fn plateRect(c: *const Ctx, x: f32, w: f32) Rect {
        return .{ .x = x, .y = c.y + dock_mod.pad, .w = w, .h = c.m.icon };
    }

    /// The hover plate and the hit region of a cell.
    fn plate(c: *Ctx, id: u32, x: f32, w: f32) Rect {
        const r = c.plateRect(x, w);
        _ = c.ui.button(id, r, c.radius());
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
        const w = if (big) c.m.icon else c.m.glyph + 16;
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
            .power => return c.glyph(.power, x, .power, ink),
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
        const base_w = @round(0.54 * c.m.icon);
        var x = x0;
        for (1..bar_mod.workspaceCount(b) + 1) |i| {
            const id: i64 = @intCast(i);
            const name = ws_menu.nameOf(b.shell, id);
            const text = if (name.len > 0) name else ui.fmt("{d}", .{id});
            const w = @max(base_w, @ceil(ui.textWidth(text, c.m.t1, .bold)) + 14);
            if (i > 1) x += cell_gap;
            defer x += w;
            if (c.dry) continue;
            const hid: u32 = 0x100 + @as(u32, @intCast(i));
            const r = c.plate(hid, x, w);
            b.ws_rects[i - 1] = r;
            const occupied = if (snap.workspace(id)) |ws| ws.windows > 0 else false;
            const on = id == active;
            if (on) {
                const ph = @round(0.6 * c.m.icon);
                const fill = theme.alpha(theme.accent, if (theme.is_light) 0.18 else 0.28);
                const pr = ui_mod.centered(r, w - 2, ph);
                ui.glide(bar_mod.tag_active, pr, theme.controlRadius(ph), fill);
            } else if (occupied) {
                const dot: Rect = .{ .x = r.x + (w - 4) / 2, .y = r.y + r.h - 6, .w = 4, .h = 2.5 };
                ui.box(0, dot, 1.25, theme.alpha(theme.accent, 0.72));
            }
            const color = if (on)
                theme.accent
            else if (occupied)
                theme.text_secondary
            else
                theme.text_tertiary;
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

    /// The clock: the time above, the date below. The other items of the capsule
    /// (music, window, weather) are before the clock, one line each.
    fn clockCell(c: *Ctx, x0: f32) f32 {
        const ui = c.ui;
        const b = c.b;
        const cfg = &b.shell.config.current.bar;
        var slots: [4]bar_mod.CapsuleSlot = undefined;
        var extra_n: usize = 0;
        var extra_w: f32 = 0;
        if (c.extras) {
            const n = bar_mod.buildCapsuleSlots(ui, b, "", 2 * extra_max, &slots);
            for (slots[0..n]) |s| {
                if (s.kind == .clock) continue;
                slots[extra_n] = s;
                slots[extra_n].w = @min(s.w, extra_max);
                extra_w += slots[extra_n].w + extra_gap;
                extra_n += 1;
            }
        }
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
        const w = extra_w + block + 20;
        if (c.dry) return w;

        const id = c.b.hitId(.clock);
        const r = c.plateRect(x0, w);
        b.pill = r;
        c.b.recordSlot(.clock, r);
        b.hover = ui.button(id, r, c.radius());
        c.enter(id, r);
        defer ui.pop();
        var x: f32 = 10;
        for (slots[0..extra_n]) |s| {
            var tx = x;
            if (s.icon) |ic| {
                ui.icon(c.at(x, @round((r.h - 14) / 2), 14, 14), ic, s.icon_col);
                tx += 18;
            }
            const tr = c.at(tx, 0, @max(0, x + s.w - tx), r.h);
            ui.fitted(tr, s.text, theme.body, s.text_col, s.weight, .start);
            x += s.w + extra_gap;
        }
        const lines = c.m.clockLines(date.len > 0);
        const y0 = @round((r.h - lines[0] - lines[1]) / 2);
        ui.label(c.at(x, y0, block, lines[0]), time, c.m.tc, theme.text_primary, .bold, .center);
        if (date.len > 0) {
            const dr = c.at(x, y0 + lines[0], block, lines[1]);
            ui.label(dr, date, c.m.t2, theme.text_secondary, .medium, .center);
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

    fn tray(c: *Ctx, x0: f32) f32 {
        const ui = c.ui;
        const b = c.b;
        const sh = b.shell;
        const cw = c.m.tray + 14;
        var x = x0;
        var count: usize = 0;
        for (sh.tray.items.items, 0..) |it, i| {
            if (!it.known or it.status == .passive) continue;
            if (count > 0) x += cell_gap;
            count += 1;
            defer x += cw;
            if (c.dry) continue;
            const id = traybar.id_base + @as(u32, @intCast(i));
            if (sh.traymenu.isOpenFor(it)) ui.box(0, c.plateRect(x, cw), c.radius(), theme.hover);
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

    /// One column of the resources: the icon above, the value below, then the usage bar.
    fn resource(c: *Ctx, x: f32, w: f32, icon: ui_mod.Icon, pct: f32, bars: bool) void {
        const ui = c.ui;
        const v = std.math.clamp(pct, 0, 100);
        const bar_col = theme.usageColor(v);
        const g = @round(0.8 * c.m.glyph);
        const th = @round(c.m.t2 * 1.3);
        const bar_h: f32 = if (bars) 4 else 0;
        var y = @round((c.m.icon - (g + 1 + th + bar_h)) / 2);
        const icon_col = if (v >= 70) bar_col else theme.text_primary;
        ui.icon(c.at(x + @round((w - g) / 2), y, g, g), icon, icon_col);
        y += g + 1;
        const txt_col = if (v >= 85) theme.destructive else theme.text_primary;
        ui.label(c.at(x, y, w, th), ui.fmt("{d:.0}%", .{v}), c.m.t2, txt_col, .medium, .center);
        if (!bars) return;
        y += th + 2;
        const track = c.at(x + 4, y, w - 8, 2);
        ui.box(0, track, 1, theme.track);
        const fill: Rect = .{ .x = track.x, .y = track.y, .w = @max(2, track.w * v / 100), .h = 2 };
        ui.box(0, fill, 1, bar_col);
    }

    fn resources(c: *Ctx, x0: f32) f32 {
        const ui = c.ui;
        const sh = c.b.shell;
        const st = bar_mod.readSysStats(sh);
        const cols: f32 = if (st.gpu_pct != null) 3 else 2;
        const cw = @max(c.m.glyph + 12, @ceil(ui.textWidth("100%", c.m.t2, .medium)) + 8);
        const w = cols * cw + 8;
        if (c.dry) return w;
        const id = c.b.hitId(.resources);
        const r = c.plate(id, x0, w);
        c.b.recordSlot(.resources, r);
        const bars = sh.config.current.resources.usage_bars;
        c.enter(id, r);
        c.resource(4, cw, .cpu, st.cpu_pct, bars);
        c.resource(4 + cw, cw, .memory, st.mem_pct, bars);
        if (st.gpu_pct) |gp| c.resource(4 + 2 * cw, cw, .monitor, gp, bars);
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
        const txt = if (p.text.len > 0) p.text.slice() else p.name.slice();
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

    fn addPlugins(c: *Ctx, s: *Side, zone: config.BarZone) void {
        for (c.b.shell.plugins.slice(), 0..) |*p, i| {
            if (!p.isApplet() or p.zone != zone) continue;
            const k: u8 = @intCast(@min(i, 16));
            const key: u5 = @intCast(applet_n + k);
            s.add(.{ .plugin = i, .group = 100 + k, .key = key, .w = c.plugin(i, 0) });
        }
    }

    /// The units and the panels of one side, with their widths.
    fn collect(c: *Ctx, right: bool, nest: bool) Side {
        var s: Side = .{};
        c.dry = true;
        const bar_cfg = &c.b.shell.config.current.bar;
        if (bar_cfg.custom_layout) {
            const lay = bar_cfg.resolvedLayout();
            const zones: []const config.BarZone = if (!right) &.{.left} else &.{ .right, .center };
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
                            .kind = sl.kind,
                            .slot_idx = @intCast(si),
                            .group = grp,
                            .key = key,
                            .w = w,
                        };
                        u.arg.set(sl.arg.slice());
                        s.add(u);
                    }
                }
            }
            s.group(nest, right);
            return s;
        }
        var list: [applet_n]Applet = undefined;
        const n = order(bar_cfg, right, &list);
        if (right) c.addPlugins(&s, .right);
        // The plugins of the center zone are before the power item.
        var center = !right;
        for (list[0..n]) |a| {
            if (a == .power and !center) {
                c.addPlugins(&s, .center);
                center = true;
            }
            s.add(.{
                .applet = a,
                .group = bar_pill.islandGroup(a),
                .key = @intCast(@intFromEnum(a)),
                .w = c.applet(a, 0),
            });
        }
        if (!center) c.addPlugins(&s, .center);
        if (!right) c.addPlugins(&s, .left);
        s.group(nest, right);
        return s;
    }

    /// The panels of one side for a room of `span`. Too little room: the clock cell
    /// loses its other items first, then the apps applet shows less applications, then
    /// units leave the side (`drop_order`).
    fn fit(c: *Ctx, right: bool, nest: bool, span: f32) Side {
        var s = c.collect(right, nest);
        if (s.width() > span and c.extras and s.has(.clock)) {
            c.extras = false;
            s = c.collect(right, nest);
        }
        const over = s.width() - span;
        if (over > 0 and s.has(.apps)) {
            const drop: usize = @intFromFloat(@ceil(over / (c.m.app + 8 + cell_gap)));
            c.apps_max = @min(c.b.app_n, c.apps_max) -| drop;
            s = c.collect(right, nest);
        }
        while (s.width() > span and s.dropOne()) s.group(nest, right);
        return s;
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
    fn body(c: *Ctx, glass: Rect, near: [2]bool) void {
        const ui = c.ui;
        const far: f32 = 2 * theme.shadow_margin;
        const x0 = glass.x - (if (near[0]) panel_gap / 2 else far);
        const x1 = glass.x + glass.w + (if (near[1]) panel_gap / 2 else far);
        const room: Rect = .{ .x = x0, .y = glass.y - far, .w = x1 - x0, .h = glass.h + 2 * far };
        const cut = near[0] or near[1];
        if (cut) ui.push(0, .{ .clip = .{ .rect = room } });
        dock_mod.drawBody(ui, glass, c.dock);
        if (cut) ui.pop();
    }

    /// Draw one panel. `glass`: the body, with the width of this frame. `x0`: the left
    /// edge of the content at its full width. `near`: see `body`.
    fn panel(c: *Ctx, s: *const Side, p: Panel, glass: Rect, x0: f32, near: [2]bool) void {
        const ui = c.ui;
        const b = c.b;
        c.body(glass, near);
        if (b.island_n < b.islands.len) {
            b.islands[b.island_n] = glass;
            b.island_n += 1;
        }
        // The width changes: the content is at its last place, and the body cuts it.
        const cut = glass.w != p.w;
        const rad = dock_mod.bodyRadius(c.dock, @min(glass.w, glass.h));
        if (cut) ui.push(0, .{ .clip = .{ .rect = glass, .radius = rad } });
        defer if (cut) ui.pop();
        var x = x0 + pad_x;
        const units = s.units[p.first..][0..p.n];
        for (units, 0..) |u, i| {
            if (i > 0 and units[i - 1].group == u.group) {
                x += cell_gap;
            } else if (i > 0) {
                const line: Rect = .{ .x = x + 6, .y = glass.y + 14, .w = 1, .h = glass.h - 28 };
                ui.box(0, line, 0, theme.separator);
                x += sep_w;
            }
            _ = c.unit(u, x);
            x += u.w;
        }
    }

    /// Draw the panels of one side from the Dock to the end of the screen. A panel that
    /// has no room is not drawn. Returns the outer edge of the last panel.
    fn drawSide(c: *Ctx, s: *const Side, right: bool, lo: f32, hi: f32) f32 {
        c.dry = false;
        var edge: f32 = if (right) lo else hi;
        var end: f32 = if (right) lo - panel_gap else hi + panel_gap;
        var drawn: usize = 0;
        for (0..s.panel_n) |i| {
            const p = s.panels[if (right) i else s.panel_n - 1 - i];
            const w = c.shown(p.key, p.w);
            const x = if (right) edge else edge - w;
            if (x < lo - 1 or x + w > hi + 1) continue;
            const glass: Rect = .{ .x = x, .y = c.y, .w = w, .h = c.m.h };
            // The panel before is at the side of the Dock. The next panel is at the other side.
            const before = drawn > 0;
            const after = i + 1 < s.panel_n;
            const near: [2]bool = if (right) .{ before, after } else .{ after, before };
            // The side of the panel that is nearer to the Dock keeps its place.
            c.panel(s, p, glass, if (right) x else x + w - p.w, near);
            drawn += 1;
            end = if (right) x + w else x;
            edge = if (right) x + w + panel_gap else x - panel_gap;
        }
        return end;
    }
};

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
    if (how == .none) return b.syncPillInput(true);
    defer bar_dock.end(ui, how);

    const sd = cfg.bar.show_desktop;
    const room: bar_dock.Room = .{
        .width = ui.width,
        .edge = edge_margin,
        .gap = panel_gap,
        .nub_w = if (sd != .off) nub_w else 0,
        .nub = sd,
    };
    const z = bar_dock.sides(room, slot);
    var c: Ctx = .{
        .ui = ui,
        .b = b,
        .m = m,
        .dock = &cfg.dock,
        .y = if (top) margin else ui.height - margin - m.h,
        .top = top,
        .now = clock.local(loop.realtimeS() + sh.clock_offset_s),
        .apps_max = b.app_n,
        .dt_ms = ui_mod.frameMs(ui.now_ns, &b.ease_ns),
        .snap = fresh or !ui_mod.animOn(),
    };
    const nest = cfg.bar.island_look == .nested;
    const left = c.fit(false, nest, z.span(false));
    const right = c.fit(true, nest, z.span(true));
    const left_end = c.drawSide(&left, false, z.left_lo, z.left_hi);
    const right_end = c.drawSide(&right, true, z.right_lo, z.right_hi);
    c.forget();

    // The Show Desktop nub at the outer end of its side.
    if (sd != .off) {
        const nub: Rect = .{
            .x = bar_dock.nubX(room, left_end, right_end),
            .y = c.y + dock_mod.pad,
            .w = nub_w,
            .h = m.icon,
        };
        const sd_id = @intFromEnum(Id.show_desktop);
        b.anchors[sd_id] = nub;
        const fill = if (ui.pressed == sd_id)
            theme.pressed
        else if (ui.hover == sd_id)
            theme.hover
        else
            dock_mod.bodyFill(&cfg.dock);
        ui.boxEdge(0, nub, if (theme.shape == .rect) 0 else nub_w / 2, fill, theme.outline);
        ui.hit(nub, sd_id);
        if (b.island_n < b.islands.len) {
            b.islands[b.island_n] = nub;
            b.island_n += 1;
        }
    }

    const open = sh.popup.openPage();
    if (open != .none) if (Page.barItem(open)) |id| {
        const r = b.anchor(@fromBackingInt(@intCast(id)));
        if (r.w > 0 and sh.popup.output == b.output) ui.box(0, r, c.radius(), theme.hover);
    };

    // Hidden with the Dock: the panels take no input.
    if (slot.state == .hidden) b.island_n = 0;
    b.syncPillInput(true);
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

test "the clock is before the power item, and the power item is last" {
    const eq = std.testing.expectEqual;
    var bar: config.Config.Bar = .{};
    var list: [applet_n]Applet = undefined;
    const ln = order(&bar, false, &list);
    try eq(@as(usize, 3), ln);
    try eq(Applet.launcher, list[0]);
    const rn = order(&bar, true, &list);
    try eq(@as(usize, applet_n - 3), rn);
    try eq(Applet.power, list[rn - 1]);
    try eq(Applet.clock, list[rn - 2]);

    // An applet in the "off" zone is at no side. The power item in the left zone is
    // in the order of the left zone.
    bar.item_clock = .off;
    bar.item_power = .left;
    const rn2 = order(&bar, true, &list);
    try eq(@as(usize, applet_n - 5), rn2);
    for (list[0..rn2]) |a| try std.testing.expect(a != .clock and a != .power);
    const ln2 = order(&bar, false, &list);
    try eq(Applet.power, list[ln2 - 1]);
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
    try eq(@as(f32, 180 + sep_w + cell_gap + 2 * pad_x), s.panels[0].w);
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
    try std.testing.expect(s.dropOne() and !s.dropOne());
}

test "a panel has the corner radius of the Dock body" {
    const eq = std.testing.expectEqual;
    const shape = theme.shape;
    defer theme.shape = shape;
    var cfg: config.Config.Dock = .{};
    cfg.radius = 22;
    theme.shape = .rounded;
    cfg.style = .glass;
    try eq(@as(f32, 22), dock_mod.bodyRadius(&cfg, 68));
    try eq(@as(f32, 20), dock_mod.bodyRadius(&cfg, 40));
    cfg.style = .minimal;
    try eq(@as(f32, 22), dock_mod.bodyRadius(&cfg, 68));
    cfg.style = .pill;
    try eq(@as(f32, 34), dock_mod.bodyRadius(&cfg, 68));
    cfg.style = .full;
    try eq(@as(f32, 0), dock_mod.bodyRadius(&cfg, 68));
    cfg.style = .glass;
    theme.shape = .pill;
    try eq(@as(f32, 34), dock_mod.bodyRadius(&cfg, 68));
    theme.shape = .rect;
    try eq(@as(f32, 0), dock_mod.bodyRadius(&cfg, 68));
}
