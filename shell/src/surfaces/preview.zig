// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Window previews for the Dock and the bar ([dock] previews). A hover on an
//! application icon or on a workspace number opens a panel with one card for
//! each window: icon, title, live thumbnail (capture.zig) and a close button.
//! The surface is a strip along the whole screen edge, so the panel can move
//! from icon to icon without a new surface. The glyph pages and the surface
//! exist only while the panel is open. The capture starts on the hover, and
//! Capture keeps the last thumbnail of each window. Thus the panel shows
//! thumbnails when it opens.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const zui = @import("zui");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const memory = @import("../core/memory.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const comp_mod = @import("../compositor/api.zig");
const capture_mod = @import("../services/capture.zig");
const shell_mod = @import("../shell.zig");
const bar_mod = @import("bar.zig");
const bar_dock = @import("bar_dock.zig");
const dock_mod = @import("dock.zig");
const dock_row = @import("dock_row.zig");
const switcher_mod = @import("switcher.zig");
const ws_hover = @import("ws_hover.zig");
const dock_ws = @import("dock_ws.zig");
const ws_menu = @import("ws_menu.zig");

const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Bar = bar_mod.Bar;
const Dock = dock_mod.Dock;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Edge = config.BarPosition;

pub const max_cards = 32;
const open_ms: u64 = 250;
/// The panel is open and the pointer goes to a different icon.
const move_ms: u64 = 90;
/// The time to go from the icon to the panel.
const close_ms: u64 = 280;
const refresh_ms: u64 = 1000;
/// The largest number of captures in one refresh.
const refresh_batch = 6;

const pad: f32 = 10;
const gap: f32 = 6;
/// The space between the panel and the ends of the screen edge.
const side: f32 = 8;
const head_h: f32 = 26;
const card_pad: f32 = 8;
const title_h: f32 = 28;
/// The thumbnail box of a card at the full size.
const thumb_size = [2]f32{ 212, 132 };
const min_scale: f32 = 0.6;
const ms = theme.shadow_margin;

const tag_root = ui_mod.tag("preview.root", 0);
const id_panel: u32 = 0xff;
const id_card: u32 = 0x100;
const id_close: u32 = 0x200;

/// The size of a card with the thumbnail box scaled by k.
fn cardSize(k: f32) [2]f32 {
    return .{
        @round(thumb_size[0] * k) + 2 * card_pad,
        @round(thumb_size[1] * k) + title_h + 2 * card_pad,
    };
}

/// The cards in lines along the screen edge.
pub const Layout = struct {
    vertical: bool = false,
    /// Cards that have a place, and cards in one line.
    shown: usize = 0,
    per_line: usize = 1,
    card: [2]f32 = .{ 0, 0 },
    head: f32 = 0,
    /// Size of the panel.
    w: f32 = 0,
    h: f32 = 0,

    /// n cards in a panel of at most room. The cards become smaller first.
    /// Then they go to more lines. Cards with no place are not shown.
    pub fn of(n: usize, vertical: bool, room: [2]f32, head: f32) Layout {
        const free = [2]f32{ room[0] - 2 * pad, room[1] - 2 * pad - head };
        const m: usize = @intFromBool(vertical);
        var k: f32 = 1;
        while (k > min_scale and fits(free[m], cardSize(k)[m]) < n) k -= 0.1;
        k = @max(k, min_scale);
        // One line must also fit across the edge (a small screen).
        while (k > 0.3 and cardSize(k)[1 - m] > free[1 - m]) k -= 0.1;
        const card = cardSize(k);
        const most = fits(free[m], card[m]);
        const lines = @min(
            std.math.divCeil(usize, @max(1, n), most) catch 1,
            fits(free[1 - m], card[1 - m]),
        );
        const shown = @min(n, most * lines);
        // Equal lines look better than a full line and a short rest.
        const per = @max(1, std.math.divCeil(usize, @max(1, shown), lines) catch 1);
        const along = extent(per, card[m]);
        const across = extent(lines, card[1 - m]);
        return .{
            .vertical = vertical,
            .shown = shown,
            .per_line = per,
            .card = card,
            .head = head,
            .w = 2 * pad + if (vertical) across else along,
            .h = 2 * pad + head + if (vertical) along else across,
        };
    }

    /// Card i relative to the panel.
    pub fn cell(l: Layout, i: usize) Rect {
        const a: f32 = @floatFromInt(i % l.per_line);
        const b: f32 = @floatFromInt(i / l.per_line);
        const col = if (l.vertical) b else a;
        const row = if (l.vertical) a else b;
        return .{
            .x = pad + col * (l.card[0] + gap),
            .y = pad + l.head + row * (l.card[1] + gap),
            .w = l.card[0],
            .h = l.card[1],
        };
    }
};

/// The number of cards of this size in a length. At least 1.
fn fits(length: f32, card: f32) usize {
    return @intFromFloat(@max(1, @floor((length + gap) / (card + gap))));
}

fn extent(n: usize, card: f32) f32 {
    const f: f32 = @floatFromInt(@max(1, n));
    return f * card + (f - 1) * gap;
}

/// The start of a panel of this length, centered on center and on the screen.
pub fn panelStart(center: f32, length: f32, room: f32) f32 {
    return @round(std.math.clamp(center - length / 2, side, @max(side, room - length - side)));
}

/// Thumbnails share glyph pages. A page is a grid of cells of one size.
pub const Cells = struct {
    /// Cell size in device pixels, without the 2 px between cells.
    w: u32,
    h: u32,
    cols: u32,
    rows: u32,

    pub fn of(scale: f32) Cells {
        const most: f32 = @floatFromInt(zui.glyph_side - 2);
        const w: u32 = @intFromFloat(@round(std.math.clamp(thumb_size[0] * scale, 16, most)));
        const h: u32 = @intFromFloat(@round(std.math.clamp(thumb_size[1] * scale, 16, most)));
        const side_px = zui.glyph_side;
        return .{ .w = w, .h = h, .cols = side_px / (w + 2), .rows = side_px / (h + 2) };
    }

    pub const Spot = struct { page: usize, x: u32, y: u32 };

    pub fn spot(cl: Cells, slot: usize) Spot {
        const in_page = slot % (cl.cols * cl.rows);
        return .{
            .page = slot / (cl.cols * cl.rows),
            .x = @as(u32, @intCast(in_page % cl.cols)) * (cl.w + 2),
            .y = @as(u32, @intCast(in_page / cl.cols)) * (cl.h + 2),
        };
    }
};

const Card = struct {
    address: capture_mod.Address = .{},
    /// The cell of the thumbnail.
    slot: u8 = 0,
    /// Size of the uploaded thumbnail. 0: no thumbnail.
    size: [2]u32 = .{ 0, 0 },
};

/// What the pointer is on.
pub const Target = struct {
    kind: enum { none, app, window, workspace } = .none,
    from: enum { dock, bar } = .dock,
    output: ?*Output = null,
    /// The item of the Dock or the bar in its last build.
    index: usize = 0,
    /// Application id of the Dock item. The bar has only a class.
    app_id: config.FixedText(128) = .{},
    class: config.FixedText(128) = .{},
    address: capture_mod.Address = .{},
    ws: i64 = 0,
    /// Center of the item along the screen edge, in the Dock or the bar.
    center: f32 = 0,

    fn same(a: *const Target, b: *const Target) bool {
        return a.kind == b.kind and a.from == b.from and a.output == b.output and
            a.ws == b.ws and a.app_id.eql(b.app_id) and a.class.eql(b.class) and
            a.address.eql(b.address.slice());
    }

    fn has(t: *const Target, sh: *Shell, cl: comp_mod.Client) bool {
        if (!switcher_mod.listed(cl)) return false;
        switch (t.kind) {
            .none => return false,
            .window => return t.address.eql(cl.address),
            .workspace => return cl.mapped and !cl.minimized() and cl.workspace.id == t.ws,
            .app => {},
        }
        const class = if (cl.class.len > 0) cl.class else cl.initialClass;
        if (t.app_id.len > 0) {
            const app = sh.apps.forClass(class) orelse return false;
            return t.app_id.eqlStr(app.id);
        }
        return t.class.len > 0 and std.ascii.eqlIgnoreCase(t.class.slice(), class);
    }

    fn any(t: *const Target, sh: *Shell) bool {
        for (sh.comp.snapshot.clients) |cl| if (t.has(sh, cl)) return true;
        return false;
    }
};

pub const Preview = struct {
    shell: *Shell = undefined,
    surface: ?*Surface = null,
    closing: bool = false,
    /// The pointer is on the panel.
    inside: bool = false,
    target: Target = .{},
    /// The next target. It opens when the delay ends.
    next: Target = .{},
    delay: timer_mod.Timer = .{},
    /// Open: the next refresh. Closing: the end of the close motion.
    tick: timer_mod.Timer = .{},
    cards: [max_cards]Card = @splat(.{}),
    n: usize = 0,
    /// The first card of the next refresh.
    turn: usize = 0,
    scale: f32 = 1,
    pages: [max_cards]?u32 = @splat(null),
    edge: Edge = .bottom,
    /// From the edge of the usable area to the panel.
    dist: f32 = 0,
    layout: Layout = .{},
    /// Start, length and depth of the drawn panel. They move to the goal.
    drawn: [3]f32 = .{ 0, 0, 0 },
    /// The place of the panel in the surface. It is also the input region.
    goal: Rect = .{},
    /// The next build puts the panel at its place with no motion.
    snap: bool = true,
    ease_ns: u64 = 0,

    pub fn init(p: *Preview, shell: *Shell) !void {
        p.* = .{ .shell = shell };
        try p.delay.init(&shell.loop, p, onDelay);
        try p.tick.init(&shell.loop, p, onTick);
    }

    pub fn deinit(p: *Preview) void {
        p.destroyNow();
        p.delay.deinit(&p.shell.loop);
        p.tick.deinit(&p.shell.loop);
    }

    pub fn isOpen(p: *const Preview) bool {
        return p.surface != null and !p.closing;
    }

    pub fn enabled(p: *const Preview) bool {
        return p.shell.config.current.dock.previews;
    }

    /// A menu, a popup or a full view is open: no preview.
    fn blocked(p: *const Preview) bool {
        const sh = p.shell;
        return sh.popup.openPage() != .none or sh.context_menu.isOpen() or
            sh.launcher.isOpen() or sh.switcher.isOpen() or sh.lock.active();
    }

    /// An automatically hidden Dock stays on the screen below its preview.
    pub fn holdsDock(p: *const Preview, o: *const Output) bool {
        if (!p.isOpen() or p.target.output != o) return false;
        return p.target.from == .dock or bar_dock.active(p.shell);
    }

    fn dockTarget(d: *const Dock, i: usize) Target {
        const it = &d.items[i];
        const r = d.item_rects[i];
        const vert = d.position == .left or d.position == .right;
        var t: Target = .{
            .from = .dock,
            .output = d.output,
            .index = i,
            .center = if (vert) r.y + r.h / 2 else r.x + r.w / 2,
        };
        switch (it.kind) {
            else => {},
            .minimized => {
                t.kind = .window;
                t.address = .from(it.address);
            },
            .app => {
                t.kind = .app;
                if (it.app) |app| t.app_id.set(app.id) else t.class.set(it.class);
            },
        }
        return t;
    }

    /// The preview shows the name of this Dock item, so the Dock draws no tip.
    pub fn covers(p: *const Preview, d: *const Dock, i: usize) bool {
        if (!p.enabled() or p.blocked()) return false;
        const t = dockTarget(d, i);
        return t.any(p.shell);
    }

    /// The hovered hit id of the Dock changed.
    pub fn dockHover(p: *Preview, d: *const Dock, hid: u32) void {
        if (!p.enabled()) return;
        if (dock_ws.workspaceOf(hid)) |ws| return p.dockWsHover(d, ws);
        if (hid < 0x100 or hid - 0x100 >= d.item_n) return p.leave();
        const t = dockTarget(d, hid - 0x100);
        if (t.any(p.shell)) p.hover(t) else p.leave();
    }

    /// The pointer is on the cell of workspace `ws` of the Dock (dock_ws.zig). The
    /// preview shows the windows of the workspace, as for a workspace of the bar.
    fn dockWsHover(p: *Preview, d: *const Dock, ws: u32) void {
        const r = d.ws.cells[ws - 1];
        const vert = d.position == .left or d.position == .right;
        // The index is past the items: show() keeps this target.
        const t: Target = .{
            .kind = .workspace,
            .from = .dock,
            .output = d.output,
            .index = d.item_n,
            .ws = ws,
            .center = if (vert) r.y + r.h / 2 else r.x + r.w / 2,
        };
        if (r.w <= 0 or p.blocked() or !t.any(p.shell)) return p.leave();
        p.hover(t);
    }

    /// The hovered hit id of the bar changed. True: the preview shows this
    /// item. The workspace panel is a part of the hover tips ([bar] hover_hud).
    pub fn barHover(p: *Preview, b: *Bar, hid: u32) bool {
        if (!p.enabled()) return false;
        var t: Target = .{ .from = .bar, .output = b.output };
        var r: Rect = .{};
        if (hid >= 0x200 and hid < 0x210 and hid - 0x200 < b.app_n) {
            t.kind = .app;
            t.index = hid - 0x200;
            t.class.set(b.apps[t.index].class);
            r = b.app_rects[t.index];
        } else if (hid > 0x100 and hid <= 0x110 and p.shell.config.current.bar.hover_hud) {
            t.kind = .workspace;
            t.index = hid - 0x101;
            t.ws = hid - 0x100;
            r = b.ws_rects[t.index];
        }
        if (t.kind == .none) {
            p.leave();
            return false;
        }
        if (r.w <= 0 or p.blocked() or !t.any(p.shell)) {
            p.close();
            return false;
        }
        const vert = bar_mod.isVertical(bar_dock.edge(p.shell));
        t.center = if (vert) r.y + r.h / 2 else r.x + r.w / 2;
        p.hover(t);
        return true;
    }

    fn hover(p: *Preview, t: Target) void {
        if (p.blocked()) return p.close();
        if (p.isOpen() and p.target.same(&t)) {
            p.next = .{};
            p.delay.cancel();
            return;
        }
        if (!p.next.same(&t)) p.prefetch(t);
        p.next = t;
        p.delay.after(if (p.isOpen()) move_ms else open_ms);
    }

    /// Start the captures of the windows of t before the panel opens. A
    /// minimized window with a cached thumbnail does not change.
    fn prefetch(p: *Preview, t: Target) void {
        const sh = p.shell;
        const o = t.output orelse return;
        if (!sh.capture.available() or sh.genie.active() or sh.switcher.isOpen()) return;
        // Stop the captures of the last icon. The open panel still needs its captures.
        if (!p.isOpen()) sh.capture.clear();
        const cells = Cells.of(scaleOf(sh, o));
        var n: usize = 0;
        for (sh.comp.snapshot.clients) |cl| {
            if (n == max_cards) break;
            if (!t.has(sh, cl)) continue;
            if (cl.minimized() and sh.capture.cached(cl.address) != null) continue;
            sh.capture.request(cl.address, cells.w, cells.h);
            n += 1;
        }
    }

    /// The pointer left the item. The panel stays a short time.
    fn leave(p: *Preview) void {
        p.next = .{};
        if (p.inside) return;
        if (p.isOpen()) return p.delay.after(close_ms);
        p.delay.cancel();
        p.stopCaptures();
    }

    fn show(p: *Preview, next: Target) void {
        const sh = p.shell;
        const o = next.output orelse return;
        if (p.blocked() or !p.enabled()) return p.close();
        var t = next;
        // The magnified icon moved after the hover.
        if (t.from == .dock) if (o.dock) |d| if (t.index < d.item_n) {
            const now = dockTarget(d, t.index);
            if (now.same(&t)) t = now;
        };
        const was_open = p.isOpen();
        const keep = p.surface != null and p.target.output == o and p.target.from == t.from;
        if (!keep) p.destroyNow();
        p.tick.cancel();
        p.closing = false;
        p.target = t;
        if (!was_open or !keep) {
            p.n = 0;
            p.snap = true;
        }
        p.scale = scaleOf(sh, o);
        p.place(o);
        p.collect();
        if (p.n == 0) return p.close();
        const cfg = p.surfaceConfig(o.logicalSize(sh));
        if (p.surface) |s| {
            if (cfg.height > s.config.height or cfg.width > s.config.width) s.reconfigure(cfg);
            s.invalidate();
        } else {
            const v: surface_mod.View = .{ .context = p, .build = build, .event = event };
            p.surface = Surface.create(sh, o, cfg, v) catch return;
            p.surface.?.setInput(&.{});
        }
        if (!was_open or !keep) {
            const d = bar_mod.slideToBar(p.edge, 8);
            ui_mod.motion.slideIn(p.surface.?, tag_root, d[0], d[1]);
        }
        p.refresh();
    }

    /// The screen edge of the panel and its distance from this edge.
    fn place(p: *Preview, o: *Output) void {
        const sh = p.shell;
        switch (p.target.from) {
            .bar => {
                p.edge = bar_dock.edge(sh);
                p.dist = theme.popup_gap + if (bar_mod.isVertical(p.edge))
                    @as(f32, @floatFromInt(bar_dock.thickness(sh)))
                else if (o.bar) |b|
                    @as(f32, @floatFromInt(bar_dock.farSide(b)))
                else
                    0;
            },
            .dock => {
                const cfg = &sh.config.current.dock;
                p.edge = switch (cfg.position) {
                    inline else => |x| @field(Edge, @tagName(x)),
                };
                p.dist = @as(f32, @floatFromInt(dock_mod.reach(cfg))) + theme.popup_gap;
                // The large icons come out of the Dock body.
                if (cfg.magnify) p.dist += if (o.dock) |d| d.g.icon_max - d.g.icon else 0;
                // The second row of the Dock is farther from the screen edge.
                if (o.dock) |d| p.dist += dock_row.reach(d);
            },
        }
    }

    fn vertical(p: *const Preview) bool {
        return bar_mod.isVertical(p.edge);
    }

    /// The bar covers its whole edge of the output. The Dock is centered in the
    /// area that the other panels leave free, so its preview uses this area. A
    /// Dock beside the bar also uses the whole output (Dock.exclusive).
    fn wholeOutput(p: *const Preview) bool {
        if (p.target.from == .bar) return true;
        const o = p.target.output orelse return false;
        return if (o.dock) |d| d.surface.config.exclusive < 0 else false;
    }

    fn surfaceConfig(p: *const Preview, area: [2]f32) surface_mod.Config {
        const l = p.layoutIn(area);
        const across: u32 = @intFromFloat(@ceil((if (p.vertical()) l.w else l.h) + 2 * ms));
        const m: i32 = @intFromFloat(@max(0, @round(p.dist - ms)));
        const sm = surface_mod;
        const ends: u32 = if (p.vertical())
            sm.anchor_top | sm.anchor_bottom
        else
            sm.anchor_left | sm.anchor_right;
        return .{
            .namespace = theme.popup_namespace,
            .layer = .top,
            .anchor = ends | switch (p.edge) {
                .top => sm.anchor_top,
                .bottom => sm.anchor_bottom,
                .left => sm.anchor_left,
                .right => sm.anchor_right,
            },
            .width = if (p.vertical()) across else 0,
            .height = if (p.vertical()) 0 else across,
            .exclusive = if (p.wholeOutput()) -1 else 0,
            .margin = switch (p.edge) {
                .top => .{ m, 0, 0, 0 },
                .right => .{ 0, m, 0, 0 },
                .bottom => .{ 0, 0, m, 0 },
                .left => .{ 0, 0, 0, m },
            },
            .keyboard = .none,
        };
    }

    fn layoutIn(p: *const Preview, area: [2]f32) Layout {
        var across = p.dist + side;
        // The bar takes space from the area of the Dock.
        if (!p.wholeOutput()) if (p.target.output) |o| if (o.bar) |b| {
            across += @floatFromInt(@max(0, b.surface.config.exclusive));
        };
        const room: [2]f32 = if (p.vertical())
            .{ area[0] - across, area[1] - 2 * side }
        else
            .{ area[0] - 2 * side, area[1] - across };
        return .of(p.n, p.vertical(), room, if (p.hasHead()) head_h else 0);
    }

    /// The text of the hover tip is the header of the panel.
    fn hasHead(p: *const Preview) bool {
        const named = p.target.from == .bar or p.target.kind == .workspace;
        return named and p.shell.config.current.bar.hover_hud;
    }

    /// Copy the windows of the target. A window that stays keeps its place
    /// and its thumbnail. New windows go in the order of the workspaces.
    fn collect(p: *Preview) void {
        const sh = p.shell;
        var old: [max_cards]Card = undefined;
        const old_n = p.n;
        for (p.cards[0..old_n], old[0..old_n]) |c, *to| to.* = c;
        const clients = sh.comp.snapshot.clients;
        var n: usize = 0;
        for (old[0..old_n]) |c| {
            const cl = clientOf(clients, c.address.slice()) orelse continue;
            if (!p.target.has(sh, cl)) continue;
            p.cards[n] = c;
            n += 1;
        }
        const first_new = n;
        for (clients) |cl| {
            if (n == max_cards) break;
            if (!p.target.has(sh, cl)) continue;
            const known = for (p.cards[0..first_new]) |*c| {
                if (c.address.eql(cl.address)) break true;
            } else false;
            if (known) continue;
            const slot = freeSlot(p.cards[0..n]);
            var k = n;
            while (k > first_new) : (k -= 1) {
                const before = clientOf(clients, p.cards[k - 1].address.slice()) orelse break;
                if (rank(before) <= rank(cl)) break;
                p.cards[k] = p.cards[k - 1];
            }
            p.cards[k] = .{ .address = .from(cl.address), .slot = slot };
            n += 1;
        }
        p.n = n;
    }

    /// Capture the next cards. A card with no thumbnail goes first. A
    /// minimized window does not change, so it needs only one capture.
    fn refresh(p: *Preview) void {
        const cap = &p.shell.capture;
        if (!p.isOpen() or p.n == 0 or !cap.available()) return;
        const cells = Cells.of(p.scale);
        var left: usize = refresh_batch;
        const clients = p.shell.comp.snapshot.clients;
        // The hover started the captures of the cached cards.
        for (p.cards[0..p.n]) |*c| {
            if (c.size[0] != 0 or p.cached(c.address.slice(), cells)) continue;
            cap.request(c.address.slice(), cells.w, cells.h);
        }
        for (0..p.n) |step| {
            if (left == 0) break;
            const i = (p.turn + step) % p.n;
            const c = &p.cards[i];
            if (c.size[0] == 0 or cap.busy(c.address.slice())) continue;
            const cl = clientOf(clients, c.address.slice()) orelse continue;
            if (cl.minimized()) continue;
            cap.request(c.address.slice(), cells.w, cells.h);
            left -= 1;
            if (left == 0) p.turn = i + 1;
        }
        p.tick.after(refresh_ms);
    }

    pub fn notifyCaptured(p: *Preview) void {
        if (p.isOpen()) return p.surface.?.invalidate();
        // Keep the captures of the hover for the next open.
        const sh = p.shell;
        if (sh.genie.active() or sh.switcher.isOpen()) return;
        for (sh.comp.snapshot.clients) |cl| {
            const t = sh.capture.take(cl.address) orelse continue;
            sh.capture.done(t);
        }
    }

    /// The cache has a thumbnail of the window that fits the cells.
    fn cached(p: *Preview, address: []const u8, cells: Cells) bool {
        const e = p.shell.capture.cached(address) orelse return false;
        return e.width <= cells.w and e.height <= cells.h;
    }

    /// The windows or their titles changed.
    pub fn compChanged(p: *Preview) void {
        p.shell.capture.prune(p.shell.comp.snapshot.clients);
        if (!p.isOpen()) return;
        const before = p.n;
        p.collect();
        if (p.n == 0) return p.close();
        p.surface.?.invalidate();
        if (p.n > before) p.refresh();
    }

    pub fn forgetOutput(p: *Preview, o: *Output) void {
        if (p.next.output == o) {
            p.next = .{};
            p.delay.cancel();
        }
        if (p.target.output == o) p.destroyNow();
    }

    /// Close the panel and stop an open delay.
    pub fn close(p: *Preview) void {
        p.next = .{};
        p.delay.cancel();
        const s = p.surface orelse return;
        if (p.closing) return;
        p.release();
        p.closing = true;
        p.inside = false;
        if (!ui_mod.animOn()) return p.destroyNow();
        const d = bar_mod.slideToBar(p.edge, 6);
        ui_mod.motion.slideOut(s, tag_root, d[0], d[1]);
        s.setInput(&.{});
        p.tick.after(ui_mod.motion.close_delay_ms);
    }

    /// No more captures, and the Dock can hide again. The switcher and the
    /// Genie use the same capture queue. They clear it.
    fn release(p: *Preview) void {
        p.tick.cancel();
        const sh = p.shell;
        // A panel of a separate bar does not hold the Dock.
        if (p.target.from == .dock or bar_dock.active(sh)) {
            if (p.target.output) |o| if (o.dock) |d| d.previewClosed();
        }
        p.stopCaptures();
    }

    /// Stop the captures. The switcher and the Genie use the same queue.
    fn stopCaptures(p: *Preview) void {
        const sh = p.shell;
        if (!sh.switcher.isOpen() and !sh.genie.active()) sh.capture.clear();
    }

    /// Remove the surface, the thumbnails and the pages at once. A view that
    /// takes the keyboard uses this: the compositor gives a new focus when a
    /// layer surface goes, and a late change closed the launcher.
    pub fn destroyNow(p: *Preview) void {
        p.next = .{};
        p.delay.cancel();
        const s = p.surface orelse return;
        if (!p.closing) p.release();
        p.tick.cancel();
        p.surface = null;
        p.dropPages(s.canvas);
        s.destroy();
        p.closing = false;
        p.inside = false;
        p.target = .{};
        p.n = 0;
        p.turn = 0;
        p.snap = true;
        memory.trimHeap();
    }

    fn dropPages(p: *Preview, canvas: ?*zui.Canvas) void {
        for (&p.pages) |*page| {
            if (page.*) |pg| if (canvas) |cv| cv.atlas.glyphDrop(pg);
            page.* = null;
        }
    }

    pub fn describe(p: *const Preview, w: *std.Io.Writer) void {
        var pages: usize = 0;
        for (p.pages) |pg| pages += @intFromBool(pg != null);
        var thumbs: usize = 0;
        for (p.cards[0..p.n]) |c| thumbs += @intFromBool(c.size[0] > 0);
        const g = p.goal;
        const l = p.layout;
        w.print("preview enabled={} open={} kind={s} cards={d} shown={d} thumbs={d} pages={d} " ++
            "panel={d},{d},{d},{d} card={d},{d} per_line={d}\n", .{
            p.enabled(), p.isOpen(), @tagName(p.target.kind), p.n, l.shown,   thumbs,    pages,
            g.x,         g.y,        g.w,                     g.h, l.card[0], l.card[1], l.per_line,
        }) catch {};
    }

    /// The panel rectangle for start, length and depth along the edge.
    fn rectOf(p: *const Preview, ui: *const Ui, v: [3]f32) Rect {
        const near = p.dist - @max(0, @round(p.dist - ms));
        return switch (p.edge) {
            .top => .{ .x = v[0], .y = near, .w = v[1], .h = v[2] },
            .bottom => .{ .x = v[0], .y = ui.height - near - v[2], .w = v[1], .h = v[2] },
            .left => .{ .x = near, .y = v[0], .w = v[2], .h = v[1] },
            .right => .{ .x = ui.width - near - v[2], .y = v[0], .w = v[2], .h = v[1] },
        };
    }

    /// Lay out the cards and move the panel one step to its place.
    fn settle(p: *Preview, ui: *Ui, s: *Surface, o: *Output) void {
        const out = o.logicalSize(p.shell);
        const vert = p.vertical();
        const area: [2]f32 = if (vert) .{ out[0], ui.height } else .{ ui.width, out[1] };
        const span = if (vert) area[1] else area[0];
        const l = p.layoutIn(area);
        p.layout = l;
        const cfg = p.surfaceConfig(area);
        if (cfg.height > s.config.height or cfg.width > s.config.width) s.reconfigure(cfg);
        var center = p.target.center;
        // The surface of the Dock is centered in the same area.
        if (p.target.from == .dock) if (o.dock) |d| {
            const ds: f32 = @floatFromInt(if (vert) d.surface.height else d.surface.width);
            center += (span - ds) / 2;
        };
        const length = if (vert) l.h else l.w;
        const to = [3]f32{ panelStart(center, length, span), length, if (vert) l.w else l.h };
        const dt = ui_mod.frameMs(ui.now_ns, &p.ease_ns);
        const still = p.snap or !ui_mod.animOn();
        p.snap = false;
        for (&p.drawn, to) |*v, want| {
            v.* = if (still) want else ui_mod.approach(v.*, want, dt, 45);
            if (v.* != want) ui.retry = true;
        }
        const goal = p.rectOf(ui, to);
        if (!std.meta.eql(goal, p.goal) or still) s.setInput(&.{goal});
        p.goal = goal;
    }

    /// Upload a fresh capture. A card with no thumbnail uses the cached one
    /// while the fresh capture loads.
    fn syncThumb(p: *Preview, ui: *Ui, c: *Card) void {
        const sh = p.shell;
        if (p.closing or sh.genie.active() or sh.switcher.isOpen()) return;
        const t = sh.capture.take(c.address.slice()) orelse {
            if (c.size[0] != 0) return;
            const e = sh.capture.cached(c.address.slice()) orelse return;
            _ = p.upload(ui, c, e.pixels.?, e.width, e.height);
            return;
        };
        if (t.pixels) |px| _ = p.upload(ui, c, px, t.width, t.height);
        sh.capture.done(t);
    }

    /// Copy the pixels into the glyph page of the card. False: no upload.
    fn upload(p: *Preview, ui: *Ui, c: *Card, px: []u8, w: u32, h: u32) bool {
        const cells = Cells.of(p.scale);
        if (w == 0 or h == 0 or w > cells.w or h > cells.h) return false;
        const at = cells.spot(c.slot);
        const atlas = ui.canvas.atlas;
        if (p.pages[at.page] == null) p.pages[at.page] = atlas.glyphPage(true);
        const page = p.pages[at.page] orelse return false;
        atlas.glyphUpdate(page, at.x, at.y, w, h, px, w * 4);
        c.size = .{ w, h };
        return true;
    }

    fn activate(p: *Preview, i: usize) void {
        const sh = p.shell;
        const o = p.target.output orelse return;
        const address = p.cards[i].address;
        const cl = clientOf(sh.comp.snapshot.clients, address.slice()) orelse return;
        const minimized = cl.minimized();
        // The Genie uses the capture queue after this.
        p.close();
        if (minimized) {
            sh.restoreWindow(address.slice(), o);
        } else sh.comp.call(.focusWindow, .{address.slice()});
    }
};

/// The scale of the output: the monitor scale of the compositor, else the
/// integer scale of the output.
fn scaleOf(sh: *Shell, o: *Output) f32 {
    if (sh.comp.snapshot.monitor(o.nameText())) |m| return m.scaleFactor();
    return @floatFromInt(@max(1, o.scale));
}

fn clientOf(clients: []const comp_mod.Client, address: []const u8) ?comp_mod.Client {
    for (clients) |cl| if (std.mem.eql(u8, cl.address, address)) return cl;
    return null;
}

/// The order of new cards: the workspaces, then the minimized windows.
fn rank(cl: comp_mod.Client) i64 {
    return if (cl.minimized()) std.math.maxInt(i64) else cl.workspace.id;
}

fn freeSlot(cards: []const Card) u8 {
    var slot: u8 = 0;
    while (true) : (slot += 1) {
        for (cards) |c| {
            if (c.slot == slot) break;
        } else return slot;
    }
}

fn previewOf(context: *anyopaque) *Preview {
    return @ptrCast(@alignCast(context));
}

fn onDelay(context: *anyopaque) void {
    const p = previewOf(context);
    const next = p.next;
    p.next = .{};
    if (next.kind == .none) p.close() else p.show(next);
}

fn onTick(context: *anyopaque) void {
    const p = previewOf(context);
    if (p.closing) p.destroyNow() else p.refresh();
}

fn event(context: *anyopaque, _: *Surface, ev: surface_mod.Event) void {
    const p = previewOf(context);
    switch (ev) {
        .motion => {
            if (p.closing) return;
            p.inside = true;
            p.next = .{};
            p.delay.cancel();
        },
        .leave => {
            p.inside = false;
            if (p.isOpen()) p.delay.after(close_ms);
        },
        .release => |r| {
            if (p.closing) return;
            const on_close = r.id >= id_close and r.id < id_close + p.n;
            const on_card = r.id >= id_card and r.id < id_card + p.n;
            if (!on_close and !on_card) return;
            const i = r.id - if (on_close) id_close else id_card;
            if (r.button == .middle or (on_close and r.button == .left)) {
                p.shell.comp.call(.closeWindow, .{p.cards[i].address.slice()});
            } else if (r.button == .left) p.activate(i);
        },
        .closed => p.destroyNow(),
        else => {},
    }
}

fn build(context: *anyopaque, ui: *Ui) void {
    const p = previewOf(context);
    const s = p.surface orelse return;
    const o = p.target.output orelse return;
    if (!p.closing) p.settle(ui, s, o);
    const r = p.rectOf(ui, p.drawn);
    ui.push(tag_root, .{});
    defer ui.pop();
    const rad = theme.r_m;
    var fill = theme.glass_l3;
    fill[3] = @max(fill[3], 0.78);
    if (theme.is_liquid) {
        ui.drawLiquidChrome(r, rad, fill, .l3, true);
    } else {
        ui.blur(r, rad);
        ui.shadow(r, rad, theme.rgb(0, 0.20), 10, 3);
        ui.boxEdge(0, r, rad, fill, theme.outline);
    }
    ui.hit(r, id_panel);
    ui.push(0, .{ .clip = .{ .rect = r, .radius = rad } });
    defer ui.pop();
    if (p.layout.head > 0) drawHead(p, ui, r);
    for (p.cards[0..p.layout.shown], 0..) |*c, i| {
        p.syncThumb(ui, c);
        var cr = p.layout.cell(i);
        cr.x += r.x;
        cr.y += r.y;
        drawCard(p, ui, c, i, cr);
    }
}

fn drawHead(p: *Preview, ui: *Ui, panel: Rect) void {
    const sh = p.shell;
    const r: Rect = .{
        .x = panel.x + pad + card_pad,
        .y = panel.y + pad - 2,
        .w = panel.w - 2 * (pad + card_pad),
        .h = head_h - 2,
    };
    if (p.target.kind == .workspace) {
        const name = ws_menu.nameOf(sh, p.target.ws);
        const text = if (name.len > 0) name else i18n.fmt(ui, "surfaces.ws.name", .{p.target.ws});
        ui.fitted(r, text, theme.footnote, theme.text_primary, .bold, .start);
    } else {
        const class = p.target.class.slice();
        var ids: [16]i64 = undefined;
        const n = ws_hover.collectClassWorkspaces(sh.comp.snapshot, class, &ids);
        const name = if (sh.apps.forClass(class)) |app| app.name else class;
        var buf: [160]u8 = undefined;
        const text = if (n > 0) ws_hover.formatTipLabel(&buf, name, ids[0..n]) else name;
        ui.fitted(r, text, theme.footnote, theme.text_primary, .bold, .start);
    }
    if (p.n > 1) {
        ui.label(r, ui.fmt("{d}", .{p.n}), theme.caption, theme.text_tertiary, .medium, .end);
    }
}

/// A picture of `size` device pixels in the box. A small window does not grow.
fn fitRect(box: Rect, size: [2]f32, scale: f32) Rect {
    const fit = @min(box.w / @max(1, size[0]), box.h / @max(1, size[1]));
    const k = @min(fit, 1 / @max(0.1, scale));
    return ui_mod.centered(box, @round(size[0] * k), @round(size[1] * k));
}

fn drawCard(p: *Preview, ui: *Ui, c: *const Card, i: usize, r: Rect) void {
    const sh = p.shell;
    const id = id_card + @as(u32, @intCast(i));
    const close_id = id_close + @as(u32, @intCast(i));
    const hot = ui.hover == id or ui.hover == close_id;
    const snap = sh.comp.snapshot;
    const cl = clientOf(snap.clients, c.address.slice()) orelse return;
    const pressed = ui.pressed == id;
    const bg = if (pressed) theme.pressed else if (hot) theme.hover else theme.hover_off;
    const rad = @min(theme.r_s, theme.r_m);
    ui.box(ui_mod.tag("preview.card", @intCast(i)), r, rad, bg);
    ui.hit(r, id);

    const class = if (cl.class.len > 0) cl.class else cl.initialClass;
    const app = sh.apps.forClass(class);
    const icon = if (app) |a| sh.launcher.store.effectiveIcon(a.id, a.icon) else class;
    const label = if (app) |a| a.name else class;
    const row: Rect = .{ .x = r.x + card_pad, .y = r.y + 4, .w = r.w - 2 * card_pad, .h = title_h };
    sh.icons.draw(ui, icon, .{ .x = row.x, .y = row.y + 5, .w = 18, .h = 18 }, label);
    const active = std.mem.eql(u8, cl.address, snap.active);
    const text = if (cl.title.len > 0) cl.title else label;
    const tr: Rect = .{
        .x = row.x + 25,
        .y = row.y,
        .w = row.w - 25 - @as(f32, if (hot) 24 else 0),
        .h = row.h,
    };
    const color = if (active or hot) theme.text_primary else theme.text_secondary;
    ui.fitted(tr, text, theme.footnote, color, if (active) .bold else .medium, .start);

    const box: Rect = .{
        .x = r.x + card_pad,
        .y = r.y + card_pad + title_h,
        .w = r.w - 2 * card_pad,
        .h = r.h - 2 * card_pad - title_h,
    };
    const alpha: f32 = if (cl.minimized()) 0.6 else 1;
    const pr = @min(theme.r_xs, 8);
    if (c.size[0] > 0) {
        drawThumb(p, ui, c, box, pr, alpha);
    } else {
        ui.boxEdge(0, box, pr, theme.card, theme.outline);
        const side_px = @min(48, box.h * 0.5);
        sh.icons.draw(ui, icon, ui_mod.centered(box, side_px, side_px), label);
    }
    if (cl.minimized()) {
        const mt = i18n.t("surfaces.switcher.minimized");
        const mw = @ceil(ui.textWidth(mt, theme.caption, .medium)) + 14;
        const mr: Rect = .{
            .x = box.x + (box.w - mw) / 2,
            .y = box.y + box.h - 24,
            .w = mw,
            .h = 18,
        };
        ui.box(0, mr, theme.controlRadius(mr.h), theme.rgb(0, 0.62));
        ui.label(mr, mt, theme.caption, theme.rgb(0xFFFFFF, 0.92), .medium, .center);
    }
    if (hot) {
        const xr: Rect = .{ .x = r.x + r.w - 28, .y = r.y + 6, .w = 22, .h = 22 };
        const on = ui.hover == close_id;
        if (on) ui.box(0, xr, theme.controlRadius(xr.h), theme.destructive);
        const xc = if (on) theme.rgb(0xFFFFFF, 1) else theme.text_secondary;
        ui.icon(ui_mod.centered(xr, 12, 12), .close, xc);
        ui.hit(xr, close_id);
    }
}

fn drawThumb(p: *Preview, ui: *Ui, c: *const Card, box: Rect, rad: f32, alpha: f32) void {
    const at = Cells.of(p.scale).spot(c.slot);
    const page = p.pages[at.page] orelse return;
    const w: f32 = @floatFromInt(c.size[0]);
    const h: f32 = @floatFromInt(c.size[1]);
    const r = fitRect(box, .{ w, h }, p.scale);
    ui.push(0, .{ .clip = .{ .rect = r, .radius = rad }, .alpha = alpha });
    // Half a pixel less at each side: no color of an older picture.
    const quad = [1]zui.Quad{.{ .dest = r, .source = .{
        .x = @as(f32, @floatFromInt(at.x)) + 0.5,
        .y = @as(f32, @floatFromInt(at.y)) + 0.5,
        .w = w - 1,
        .h = h - 1,
    } }};
    ui.scene.item(0, .{ .glyphs = .{ .page = page, .quads = &quad, .color = .{ 1, 1, 1, 1 } } });
    ui.pop();
    ui.boxEdge(0, r, rad, theme.rgb(0, 0), theme.outline);
}

// --- tests ------------------------------------------------------------------

test "a few windows make one line of full cards" {
    const l = Layout.of(3, false, .{ 1904, 900 }, 0);
    const full = cardSize(1);
    try std.testing.expectEqual(@as(usize, 3), l.per_line);
    try std.testing.expectEqual(full, l.card);
    try std.testing.expectEqual(3 * full[0] + 2 * gap + 2 * pad, l.w);
    try std.testing.expectEqual(full[1] + 2 * pad, l.h);
}

test "many windows shrink first, then go to more lines" {
    const room = [2]f32{ 1904, 900 };
    const shrunk = Layout.of(9, false, room, 0);
    try std.testing.expectEqual(@as(usize, 9), shrunk.per_line);
    try std.testing.expect(shrunk.card[0] < cardSize(1)[0]);
    const wrapped = Layout.of(20, false, room, head_h);
    try std.testing.expect(wrapped.per_line < 20);
    try std.testing.expectEqual(@as(usize, 20), wrapped.shown);
    try std.testing.expect(wrapped.h > 2 * wrapped.card[1]);
}

test "the panel stays in its room for each number of windows" {
    const rooms = [_][2]f32{ .{ 1904, 900 }, .{ 1264, 600 }, .{ 784, 480 }, .{ 900, 1900 } };
    for (rooms) |room| for ([_]bool{ false, true }) |vert| for (1..max_cards + 1) |n| {
        const l = Layout.of(n, vert, room, head_h);
        try std.testing.expect(l.w <= room[0] and l.h <= room[1]);
        try std.testing.expect(l.shown >= 1 and l.shown <= n);
        for (0..l.shown) |i| {
            const r = l.cell(i);
            try std.testing.expect(r.x + r.w <= l.w and r.y + r.h <= l.h);
        }
    };
}

test "a side panel puts the cards below each other" {
    const l = Layout.of(3, true, .{ 1700, 1000 }, 0);
    try std.testing.expectEqual(l.cell(0).x, l.cell(2).x);
    try std.testing.expect(l.cell(2).y > l.cell(1).y);
}

test "the panel is centered on the icon and stays on the screen" {
    try std.testing.expectEqual(@as(f32, 850), panelStart(960, 220, 1920));
    try std.testing.expectEqual(side, panelStart(20, 220, 1920));
    try std.testing.expectEqual(@as(f32, 1920 - 220 - side), panelStart(1910, 220, 1920));
}

test "the cells of the thumbnails do not overlap and stay in the page" {
    for ([_]f32{ 1, 1.25, 1.5, 2, 3 }) |scale| {
        const cells = Cells.of(scale);
        for (0..max_cards) |i| {
            const a = cells.spot(i);
            try std.testing.expect(a.page < max_cards);
            try std.testing.expect(a.x + cells.w <= zui.glyph_side);
            try std.testing.expect(a.y + cells.h <= zui.glyph_side);
            for (0..i) |k| {
                const b = cells.spot(k);
                const apart = a.page != b.page or a.x >= b.x + cells.w + 2 or
                    b.x >= a.x + cells.w + 2 or a.y >= b.y + cells.h + 2 or
                    b.y >= a.y + cells.h + 2;
                try std.testing.expect(apart);
            }
        }
    }
}

test "a thumbnail keeps its shape and does not grow" {
    const box: Rect = .{ .x = 0, .y = 0, .w = 212, .h = 132 };
    const wide = fitRect(box, .{ 424, 212 }, 2);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 13, .w = 212, .h = 106 }, wide);
    const small = fitRect(box, .{ 40, 20 }, 1);
    try std.testing.expectEqual(@as(f32, 40), small.w);
    const shrunk = fitRect(.{ .x = 0, .y = 0, .w = 106, .h = 66 }, .{ 212, 132 }, 1);
    try std.testing.expectEqual(@as(f32, 106), shrunk.w);
}

test "a new card takes the first free cell" {
    const cards = [_]Card{ .{ .slot = 0 }, .{ .slot = 2 }, .{ .slot = 1 } };
    try std.testing.expectEqual(@as(u8, 3), freeSlot(&cards));
    try std.testing.expectEqual(@as(u8, 1), freeSlot(cards[0..2]));
    try std.testing.expectEqual(@as(u8, 0), freeSlot(&.{}));
}

test "minimized windows come after the workspaces" {
    const min: comp_mod.Client = .{ .workspace = .{ .id = -99, .name = "special:minimized" } };
    const two: comp_mod.Client = .{ .workspace = .{ .id = 2, .name = "2" } };
    try std.testing.expect(rank(two) < rank(min));
}
