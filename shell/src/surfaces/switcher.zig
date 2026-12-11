// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The window switcher (Alt+Tab). Three styles:
//! - flip (default, 3D waterfall / cascade): full-screen translucent overlay
//!   with Hyprland layer blur, adaptive 3D stage, glass-floor reflections,
//!   hover lift, reversible entry/exit morph, right-drag scrub + inertial fling,
//!   type-to-filter search, and <= 32 MiB color_glyphs atlas budget (<= 7 pages).
//! - cover_flow: symmetric glass-floor fan with bottom-aligned cards and
//!   curved inward side perspective.
//! - grid (Aero Alt+Tab): centered L3 glass panel with live thumbnails.
//!
//! Control: "switcher next|prev [flip|cascade|cover_flow|coverflow|grid] [stay]",
//! "switcher commit|cancel|state|close-selected", "switcher filter <text>".
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const c = @import("c");
const zui = @import("zui");
const theme = @import("../theme.zig");
const config_mod = @import("../core/config.zig");
const surface_mod = @import("../core/surface.zig");
const loop = @import("../core/loop.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const comp_mod = @import("../compositor/api.zig");
const wallpaper = @import("../services/wallpaper.zig");
const appicons = @import("../services/appicons.zig");
const flip = @import("flip.zig");
const sw_draw = @import("switcher_draw.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const namespace = "calico-switcher";
pub const max_entries = 48;
pub const thumb_w: f32 = 200;
pub const thumb_h: f32 = 130;
pub const cell_pad: f32 = 10;
pub const cell_w: f32 = thumb_w + 2 * cell_pad;
pub const cell_h: f32 = thumb_h + 2 * cell_pad;
pub const gap: f32 = 8;
pub const pad: f32 = 18;
pub const title_h: f32 = 40;
pub const min_w: f32 = 340;
/// Space around the glass for the shadow and the glow.
const margin: f32 = 48;
const refresh_ms = 1000;
pub const id_card: u32 = 0x100;
pub const id_background: u32 = 0x50;

pub const Style = enum { flip, cover_flow, grid, niri, umbriel };
pub const default_style: Style = .flip;

pub fn is3D(st: Style) bool {
    return st == .flip or st == .cover_flow;
}

fn presetOf(st: Style) flip.Preset {
    return if (st == .cover_flow) .cover_flow else .cascade;
}

/// 3D stage timings in ms (strictly <= 200 ms).
const open_ms: f32 = ui_mod.motion.duration_ms;
const close_ms: f32 = ui_mod.motion.duration_ms;
const cancel_ms: f32 = ui_mod.motion.duration_ms;
const dying_ms: f32 = 180;

/// Tiered thumbnail limits inside zui's 1024x1024 color_glyphs pages.
/// 1 misc_page + max_pages (14) <= 15 pages across 4 chunks (all freed on close).
const flip_tile_max: u32 = 1020;
const front_max_w: f32 = 2040;
const front_max_h: f32 = 2040;
const near_max_w: f32 = 1560;
const near_max_h: f32 = 1020;
const mid_max_w: f32 = 1020;
const mid_max_h: f32 = 680;
const quad_max: u32 = 506;
const quad_stride: u32 = 512;
const max_pages: usize = 14;

/// Touchpad: logical px of scrolling per card; wheel without discrete steps.
const drag_px: f32 = 80;
const wheel_px: f32 = 15;
const dim_alpha_max: f32 = 0.36;

const tag_root = ui_mod.tag("switcher.root", 0);
const tag_dim = ui_mod.tag("switcher.dim", 0);
const tag_select = ui_mod.tag("switcher.select", 0);
const tag_glow = ui_mod.tag("switcher.glow", 0);

pub const Kind = enum { window, desktop };

pub const Entry = struct {
    kind: Kind = .window,
    address: []const u8 = "",
    title: []const u8 = "",
    class: []const u8 = "",
    workspace: []const u8 = "",
    minimized: bool = false,
    /// Grid: picture slot (0 or 1) of the shown thumbnail and of a newer
    /// one that is uploading; the key is "thumb:<address>#<slot>".
    shown: ?u1 = null,
    pending: ?u1 = null,
    size: [2]u32 = .{ 0, 0 },
    pending_size: [2]u32 = .{ 0, 0 },
    /// 3D modes: dedicated 1x1 / 2x1 glyph pages OR shared 2x2 quadrant slot.
    pages: [4]?u32 = @splat(null),
    page_cols: u8 = 0,
    page_rows: u8 = 0,
    page_tile: [2]u32 = .{ 0, 0 },
    page_size: [2]u32 = .{ 0, 0 },
    quad_page: ?u1 = null,
    quad_slot: u2 = 0,
    atlas_rect: Rect = .{},
    captured_for: u32 = 0,
    /// Window rectangle (logical, output coordinates) from Hyprland.
    win: Rect = .{ .w = 16, .h = 10 },
    /// Morph origin rectangle (win for active-workspace windows, Dock icon for minimized/other-ws).
    origin_rect: Rect = .{ .w = 16, .h = 10 },

    pub fn hasPages(e: *const Entry) bool {
        return e.pages[0] != null and e.page_size[0] > 0 and e.page_size[1] > 0;
    }
};

const Closing = struct { index: ?usize, start: u64, ms: f32, target: Rect };

const DyingCard = struct {
    quad: [4][2]f32,
    start_ns: u64,
};

/// What a commit does in Hyprland. 3D modes run it once the surface releases
/// exclusive keyboard focus (Hyprland will not move focus away otherwise).
const Action = struct { entry: Entry, ws_id: i64 };

/// True for the windows the switcher lists: mapped windows of normal
/// workspaces and minimized windows (no other special workspace).
pub fn listed(cl: comp_mod.Client) bool {
    if (!cl.mapped or cl.address.len == 0) return false;
    if (cl.minimized()) return true;
    if (cl.special()) return false;
    return cl.workspace.id != 0 or cl.workspace.name.len > 0;
}

/// The indices of the listed clients, most recently used first.
pub fn order(clients: []const comp_mod.Client, out: []usize) []usize {
    var n: usize = 0;
    for (clients, 0..) |cl, i| {
        if (n == out.len) break;
        if (!listed(cl)) continue;
        // Insertion by focusHistoryID (stable for equal ids).
        var k = n;
        while (k > 0 and clients[out[k - 1]].focusHistoryID > cl.focusHistoryID) : (k -= 1) out[k] = out[k - 1];
        out[k] = i;
        n += 1;
    }
    return out[0..n];
}

/// The first selection: the previous window (Alt+Tab), the only window, or
/// the last card (Alt+Shift+Tab).
pub fn initial(windows: usize, total: usize, backward: bool) usize {
    if (total == 0) return 0;
    if (backward) return total - 1;
    return if (windows >= 2) 1 else 0;
}

/// One step forward or back, around the ends.
pub fn step(selected: usize, total: usize, delta: i32) usize {
    if (total == 0) return 0;
    const n: i64 = @intCast(total);
    return @intCast(@mod(@as(i64, @intCast(selected)) + delta, n));
}

pub const Layout = struct {
    n: usize = 0,
    cols: usize = 1,
    rows: usize = 1,
    /// Most cards that fit the output.
    capacity: usize = 1,
    w: f32 = min_w,
    h: f32 = 0,

    /// Card i in panel coordinates (rows centered).
    pub fn cell(l: Layout, i: usize) Rect {
        const row_i = i / l.cols;
        const in_row = if (row_i == l.rows - 1) l.n - row_i * l.cols else l.cols;
        const x0 = (l.w - (@as(f32, @floatFromInt(in_row)) * (cell_w + gap) - gap)) / 2;
        return .{
            .x = x0 + @as(f32, @floatFromInt(i % l.cols)) * (cell_w + gap),
            .y = pad + title_h + @as(f32, @floatFromInt(row_i)) * (cell_h + gap),
            .w = cell_w,
            .h = cell_h,
        };
    }
};

/// Grid of n cards in at most max_w x max_h (the panel, without the margin).
pub fn layout(n: usize, max_w: f32, max_h: f32) Layout {
    const fw = @max(0, (max_w - 2 * pad + gap) / (cell_w + gap));
    const fh = @max(0, (max_h - 2 * pad - title_h + gap) / (cell_h + gap));
    const fc: usize = @max(1, @as(usize, @intFromFloat(fw)));
    const fr: usize = @max(1, @as(usize, @intFromFloat(fh)));
    const count = @min(@max(n, 1), fc * fr);
    const cols = @min(count, fc);
    const rows = (count + cols - 1) / cols;
    const cw = @as(f32, @floatFromInt(cols)) * (cell_w + gap) - gap;
    return .{
        .n = count,
        .cols = cols,
        .rows = rows,
        .capacity = fc * fr,
        .w = @max(min_w, cw + 2 * pad),
        .h = 2 * pad + title_h + @as(f32, @floatFromInt(rows)) * (cell_h + gap) - gap,
    };
}

fn fitCap(w: f32, h: f32, max_w: f32, max_h: f32) [2]f32 {
    const rw = @max(1.0, w);
    const rh = @max(1.0, h);
    const k = @min(1.0, @min(max_w / rw, max_h / rh));
    return .{ @max(32.0, rw * k), @max(32.0, rh * k) };
}

pub const Switcher = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    output: ?*Output = null,
    entries: [max_entries]Entry = undefined,
    n: usize = 0,
    windows: usize = 0,
    arenas: [2]std.heap.ArenaAllocator,
    current: u1 = 0,
    /// Canonical index into sw.entries[0..sw.n].
    selected: usize = 0,
    grid: Layout = .{},
    /// Output size in logical pixels and the scale (thumbnail pixels).
    out_size: [2]f32 = .{ 1920, 1080 },
    out_at: [2]f32 = .{ 0, 0 },
    scale: f32 = 1,
    focused: bool = false,
    /// Activate the selection when the modifiers are released.
    hold: bool = true,
    pointer_first: ?[2]f32 = null,
    pointer_armed: bool = false,
    refresh: timer_mod.Timer = .{},
    finish_timer: timer_mod.Timer = .{},
    style: Style = default_style,
    /// 3D stage stack position (in active_idx space) and spring.
    spring: flip.Spring = .{},
    fling: flip.Fling = .{},
    last_ns: u64 = 0,
    open_ns: u64 = 0,
    /// Reversible entry/exit morph (0 = desktop/origin, 1 = 3D stage).
    morph: f32 = 1.0,
    morph_dir: f32 = 0.0,
    morph_dur_ms: f32 = open_ms,
    closing: ?Closing = null,
    action: ?Action = null,
    /// Hover lift & click-to-spin-and-commit state.
    hover_state: flip.HoverState = .{},
    hover_target: ?usize = null,
    hover_animating: bool = false,
    spin_commit: bool = false,
    /// Gliding floating label plate state.
    label_glide: flip.LabelGlide = .{},
    label_animating: bool = false,
    /// Closing window drop-and-fade animations.
    dying: [4]DyingCard = undefined,
    dying_n: usize = 0,
    /// Bounding box of every card in the last build (w = 0: not drawn).
    rects: [max_entries]Rect = @splat(.{}),
    /// 3D modes: drawn quad, resting (un-lifted) quad, and stack offset per entry.
    quads: [max_entries]?[4][2]f32 = @splat(null),
    rest_quads: [max_entries]?[4][2]f32 = @splat(null),
    offsets: [max_entries]f32 = @splat(0),
    /// Atlas page accounting: pages (<= 6) + misc_page (<= 1) <= 7 total.
    pages: usize = 0,
    misc_page: ?u32 = null,
    quad_pages: [2]?u32 = @splat(null),
    quad_used: [2][4]bool = .{ @splat(false), @splat(false) },
    /// Desktop card fallback color & thumbnail state (lightweight, zero wall_job).
    wall_color: ?[3]f32 = null,
    desk_tex_size: [2]u32 = .{ 256, 144 },
    desk_pic_ready: bool = false,
    desk_pic_tried: bool = false,
    /// Type-to-filter search state.
    filter_buf: [64]u8 = undefined,
    filter_len: usize = 0,
    active_idx: [max_entries]usize = undefined,
    active_n: usize = 0,
    /// Pointer axis & right-button drag scrub state.
    axis_source: u32 = 0,
    frame_steps: i32 = 0,
    frame_value: f32 = 0,
    wheel_acc: f32 = 0,
    dragging: bool = false,
    drag_acc: f32 = 0,
    right_drag: bool = false,
    drag_last: [2]f32 = .{ 0, 0 },
    drag_last_ns: u64 = 0,
    drag_vel: f32 = 0,

    pub fn init(sw: *Switcher, shell: *Shell) !void {
        sw.* = .{ .shell = shell, .arenas = .{ .init(shell.gpa), .init(shell.gpa) } };
        try sw.refresh.init(&shell.loop, sw, onRefresh);
        try sw.finish_timer.init(&shell.loop, sw, onFinish);
    }

    pub fn deinit(sw: *Switcher) void {
        if (sw.surface) |s| s.destroy();
        sw.surface = null;
        sw.refresh.deinit(&sw.shell.loop);
        sw.finish_timer.deinit(&sw.shell.loop);
        sw.arenas[0].deinit();
        sw.arenas[1].deinit();
    }

    /// Open and taking input (not while the close motion runs).
    pub fn isOpen(sw: *const Switcher) bool {
        return sw.surface != null and sw.closing == null;
    }

    pub fn activePosOf(sw: *const Switcher, entry_i: usize) ?usize {
        for (sw.active_idx[0..sw.active_n], 0..) |idx, pos| {
            if (idx == entry_i) return pos;
        }
        return null;
    }

    pub fn offsetForActive(sw: *const Switcher, active_pos: usize, p: f32) f32 {
        return switch (sw.style) {
            .cover_flow => flip.offsetSigned(active_pos, p, sw.active_n),
            .flip, .grid, .niri, .umbriel => flip.offsetOf(active_pos, p, sw.active_n),
        };
    }

    fn targetDistOf(sw: *const Switcher, entry_i: usize) f32 {
        const pos = sw.activePosOf(entry_i) orelse return 999.0;
        return @abs(sw.offsetForActive(pos, sw.spring.target));
    }

    fn currentDistOf(sw: *const Switcher, entry_i: usize) f32 {
        const pos = sw.activePosOf(entry_i) orelse return 999.0;
        return @abs(sw.offsetForActive(pos, sw.spring.p));
    }

    fn depthOf(sw: *const Switcher, entry_i: usize) f32 {
        return if (sw.style == .cover_flow) @abs(sw.offsets[entry_i]) else sw.offsets[entry_i];
    }

    fn matchesFilter(sw: *Switcher, e: Entry) bool {
        if (sw.filter_len == 0) return true;
        if (e.kind != .window) return false;
        var tokens = std.mem.tokenizeScalar(u8, sw.filter_buf[0..sw.filter_len], ' ');
        const app_name = if (sw.shell.apps.forClass(e.class)) |a| a.name else "";
        while (tokens.next()) |tok| {
            if (!appicons.containsIgnoreCase(e.title, tok) and
                !appicons.containsIgnoreCase(e.class, tok) and
                !appicons.containsIgnoreCase(app_name, tok)) return false;
        }
        return true;
    }

    fn rebuildActiveList(sw: *Switcher) void {
        var count: usize = 0;
        for (sw.entries[0..sw.n], 0..) |e, i| if (sw.filter_len == 0 or sw.matchesFilter(e)) {
            sw.active_idx[count] = i;
            count += 1;
        };
        sw.active_n = count;
    }

    fn rebuildFilter(sw: *Switcher) void {
        const before_dim = sw.panelDims();
        const keep = sw.selected;
        sw.rebuildActiveList();
        sw.fling.cancel();
        sw.spin_commit = false;
        sw.hover_target = null;
        sw.hover_state.reset();
        if (sw.active_n > 0) {
            const pos = sw.activePosOf(keep) orelse 0;
            sw.selected = sw.active_idx[pos];
            const pf: f32 = @floatFromInt(pos);
            sw.spring = .{ .p = pf, .target = pf };
        }
        sw.grid = layout(
            @max(1, sw.active_n),
            sw.out_size[0] * 0.9 - 2 * margin,
            sw.out_size[1] * 0.9 - 2 * margin,
        );
        if (sw.surface) |s| {
            const now_dim = sw.panelDims();
            if (!is3D(sw.style) and (before_dim[0] != now_dim[0] or before_dim[1] != now_dim[1])) {
                s.reconfigure(sw.config());
                s.setInput(&.{sw.panelRect()});
            }
            if (is3D(sw.style)) {
                sw.captureVisible();
            } else {
                for (sw.active_idx[0..sw.active_n]) |i| {
                    if (sw.entries[i].shown == null and sw.entries[i].pending == null) sw.capture(i);
                }
            }
            s.invalidate();
        }
    }

    fn setFilter(sw: *Switcher, text: []const u8) void {
        const trimmed = std.mem.trim(u8, text, "\r\n");
        const n = @min(trimmed.len, sw.filter_buf.len);
        @memcpy(sw.filter_buf[0..n], trimmed[0..n]);
        sw.filter_len = n;
        sw.rebuildFilter();
    }

    fn appendFilter(sw: *Switcher, text: []const u8) void {
        if (sw.filter_len + text.len > sw.filter_buf.len) return;
        @memcpy(sw.filter_buf[sw.filter_len..][0..text.len], text);
        sw.filter_len += text.len;
        sw.rebuildFilter();
    }

    fn popFilterChar(sw: *Switcher) void {
        if (sw.filter_len == 0) return;
        sw.filter_len -= 1;
        while (sw.filter_len > 0 and (sw.filter_buf[sw.filter_len] & 0xC0) == 0x80) {
            sw.filter_len -= 1;
        }
        sw.rebuildFilter();
    }

    pub fn open(sw: *Switcher, backward: bool, hold: bool, style: Style) void {
        const sh = sw.shell;
        if (sh.lock.active()) return;
        if (sw.surface != null) sw.finish();
        if (sh.comp.stale and sh.comp.available) sh.comp.call(.refresh, .{});
        const o = sh.focusedOutput() orelse return;
        if (sh.popup.openPage() != .none) sh.popup.close();
        sh.preview.destroyNow();
        sw.output = o;
        sw.style = style;
        sw.measure(o);
        for (sw.entries[0..sw.n]) |*e| e.* = .{};
        sw.n = 0;
        sw.filter_len = 0;
        sw.collect();
        sw.rebuildActiveList();
        sw.selected = initial(sw.windows, sw.n, backward);
        const target: f32 = @floatFromInt(sw.selected);
        const anim_on = config_mod.animOn();
        const use_morph = sh.config.current.switcher.morph and anim_on;
        const lead: f32 = if (!anim_on) 0.0 else if (style == .cover_flow) 0.35 else 0.6;
        sw.spring = .{ .p = target - lead, .target = target };
        sw.fling.cancel();
        const now = loop.nowNs();
        sw.last_ns = now;
        sw.open_ns = now;
        sw.morph = if (use_morph and is3D(style)) 0.0 else 1.0;
        sw.morph_dir = if (use_morph and is3D(style)) 1.0 else 0.0;
        sw.morph_dur_ms = open_ms;
        sw.closing = null;
        sw.hover_state.reset();
        sw.hover_target = null;
        sw.hover_animating = false;
        sw.spin_commit = false;
        sw.label_glide.reset();
        sw.label_animating = false;
        sw.dying_n = 0;
        sw.rects = @splat(.{});
        sw.quads = @splat(null);
        sw.rest_quads = @splat(null);
        sw.pages = 0;
        sw.misc_page = null;
        sw.quad_pages = @splat(null);
        sw.quad_used = .{ @splat(false), @splat(false) };
        sw.wall_color = null;
        sw.desk_tex_size = .{ 256, 144 };
        sw.desk_pic_ready = false;
        sw.desk_pic_tried = false;
        {
            var tmp: std.heap.ArenaAllocator = .init(sh.gpa);
            defer tmp.deinit();
            switch (wallpaper.readSource(tmp.allocator())) {
                .color => |rgb| sw.wall_color = rgb,
                else => {},
            }
        }
        sw.dragging = false;
        sw.right_drag = false;
        sw.drag_vel = 0;
        sw.wheel_acc = 0;
        sw.hold = hold;
        sw.focused = false;
        sw.pointer_first = null;
        sw.pointer_armed = false;
        sh.apps.load();
        sw.surface = Surface.create(sh, o, sw.config(), .{ .context = sw, .build = build, .event = event }) catch null;
        const s = sw.surface orelse return;
        switch (style) {
            .grid, .niri, .umbriel => {
                s.setInput(&.{sw.panelRect()});
                ui_mod.motion.popIn(s, tag_root, 0.94);
                if (sw.selected < sw.n) sw.capture(sw.selected);
                for (0..sw.n) |i| sw.capture(i);
            },
            .flip, .cover_flow => {
                sw.captureVisible();
            },
        }
        sw.refresh.after(refresh_ms);
    }

    /// Close without an action (all modes glide/fade out in 200ms).
    pub fn close(sw: *Switcher) void {
        if (!sw.isOpen() or !config_mod.animOn()) return sw.finish();
        if (is3D(sw.style)) return sw.startClosing(null, .{}, cancel_ms);
        sw.startFlatClosing();
    }

    fn startFlatClosing(sw: *Switcher) void {
        const s = sw.surface orelse return sw.finish();
        sw.closing = .{
            .index = null,
            .start = loop.nowNs(),
            .ms = ui_mod.motion.duration_ms,
            .target = .{},
        };
        sw.focused = false;
        sw.refresh.cancel();
        sw.shell.capture.clear();
        ui_mod.motion.popOut(s, tag_root, 0.96);
        var cfg = s.config;
        cfg.keyboard = .none;
        s.reconfigure(cfg);
        s.setInput(&.{});
        sw.finish_timer.after(ui_mod.motion.close_delay_ms);
    }

    /// Remove the surface and the thumbnails at once.
    fn finish(sw: *Switcher) void {
        defer {
            _ = sw.arenas[0].reset(.free_all);
            _ = sw.arenas[1].reset(.free_all);
            sw.n = 0;
            sw.windows = 0;
            sw.active_n = 0;
            sw.filter_len = 0;
        }
        defer sw.runAction();
        const s = sw.surface orelse return;
        sw.surface = null;
        sw.output = null;
        sw.focused = false;
        sw.closing = null;
        sw.morph = 1.0;
        sw.morph_dir = 0.0;
        sw.fling.cancel();
        sw.hover_state.reset();
        sw.hover_target = null;
        sw.hover_animating = false;
        sw.spin_commit = false;
        sw.right_drag = false;
        sw.dragging = false;
        sw.drag_vel = 0;
        sw.label_glide.reset();
        sw.label_animating = false;
        sw.dying_n = 0;
        sw.refresh.cancel();
        sw.finish_timer.cancel();
        s.destroy();
        _ = c.wl_display_flush(sw.shell.display);
        sw.shell.capture.clear();
        for (sw.entries[0..sw.n]) |*e| {
            e.shown = null;
            e.pending = null;
            e.pages = @splat(null);
            e.page_cols = 0;
            e.page_rows = 0;
            e.page_tile = .{ 0, 0 };
            e.page_size = .{ 0, 0 };
            e.quad_page = null;
            e.quad_slot = 0;
            e.atlas_rect = .{};
            e.captured_for = 0;
        }
        sw.pages = 0;
        sw.misc_page = null;
        sw.quad_pages = @splat(null);
        sw.quad_used = .{ @splat(false), @splat(false) };
        sw.wall_color = null;
        sw.desk_pic_ready = false;
        sw.desk_pic_tried = false;
    }

    /// The close motion: no more input; the keyboard goes back at once.
    /// Reverses morph cleanly from current sw.morph without any jump.
    fn startClosing(sw: *Switcher, index: ?usize, target: Rect, ms: f32) void {
        const s = sw.surface orelse return;
        const now = loop.nowNs();
        _ = sw.advance(now);
        const start_m = std.math.clamp(sw.morph, 0.05, 1.0);
        const eff_ms: f32 = if (!config_mod.animOn()) 60.0 else @max(80.0, ms * start_m);
        sw.closing = .{ .index = index, .start = now, .ms = eff_ms, .target = target };
        sw.morph_dir = -1.0;
        sw.morph_dur_ms = eff_ms / start_m;
        sw.focused = false;
        sw.dragging = false;
        sw.right_drag = false;
        sw.fling.cancel();
        sw.spin_commit = false;
        sw.hover_target = null;
        sw.refresh.cancel();
        sw.shell.capture.clear();
        var cfg = s.config;
        cfg.keyboard = .none;
        s.reconfigure(cfg);
        s.setInput(&.{});
        s.syncBlur(true);
        s.invalidate();
        sw.finish_timer.after(@intFromFloat(eff_ms + 20));
    }

    /// Activate the selected card and close.
    pub fn commit(sw: *Switcher) void {
        if (!sw.isOpen()) return;
        // Refuse accidental commit when active filter has zero matches.
        if (sw.filter_len > 0 and sw.active_n == 0) return;
        const sh = sw.shell;
        const index = sw.selected;
        const e = if (index < sw.n) sw.entries[index] else Entry{ .kind = .desktop };
        if (sh.comp.stale and sh.comp.available) sh.comp.call(.refresh, .{});
        const mon = if (sw.output) |o| sh.comp.snapshot.monitor(o.nameText()) else null;
        sw.action = .{ .entry = e, .ws_id = if (mon) |m| m.activeWorkspace.id else 1 };
        if (config_mod.animOn()) {
            const had_keyboard = sw.focused;
            if (is3D(sw.style)) {
                const target: Rect = if (e.kind == .window)
                    e.origin_rect
                else
                    .{ .w = sw.out_size[0], .h = sw.out_size[1] };
                sw.startClosing(if (index < sw.n) index else null, target, close_ms);
            } else {
                sw.startFlatClosing();
            }
            // Without the keyboard there is no leave to wait for.
            if (!had_keyboard) sw.runAction();
        } else sw.finish();
    }

    /// Close a window card directly (Delete / middle-click / CLI close-selected).
    fn closeCard(sw: *Switcher, entry_i: usize) void {
        if (!sw.isOpen() or entry_i >= sw.n) return;
        const e = sw.entries[entry_i];
        if (e.kind != .window or e.address.len == 0) return;
        if (is3D(sw.style)) {
            if (sw.quads[entry_i]) |q| {
                if (sw.dying_n == sw.dying.len) {
                    for (0..sw.dying.len - 1) |k| sw.dying[k] = sw.dying[k + 1];
                    sw.dying_n -= 1;
                }
                sw.dying[sw.dying_n] = .{ .quad = q, .start_ns = loop.nowNs() };
                sw.dying_n += 1;
            }
        }
        sw.shell.comp.call(.closeWindow, .{e.address});
        if (sw.surface) |s| s.invalidate();
    }

    /// Run the pending commit action (once).
    fn runAction(sw: *Switcher) void {
        const act = sw.action orelse return;
        sw.action = null;
        const sh = sw.shell;
        const e = act.entry;
        const ws_id = act.ws_id;
        if (sh.comp.stale and sh.comp.available) sh.comp.call(.refresh, .{});
        const snap = sh.comp.snapshot;
        switch (e.kind) {
            .window => if (e.minimized) {
                sh.comp.call(.setMinimized, .{ e.address, false, ws_id });
            } else sh.comp.call(.focusWindow, .{e.address}),
            .desktop => for (snap.clients) |cl| {
                if (!cl.mapped or cl.workspace.id != ws_id) continue;
                sh.comp.call(.setMinimized, .{ cl.address, true, ws_id });
            },
        }
    }

    pub fn select(sw: *Switcher, i: usize) void {
        if (i >= sw.n or i == sw.selected) return;
        sw.selected = i;
        const pos = sw.activePosOf(i) orelse 0;
        sw.spring = .{ .p = @floatFromInt(pos), .target = @floatFromInt(pos) };
        if (!is3D(sw.style) and sw.entries[i].shown == null) sw.capture(i);
        if (sw.surface) |s| s.invalidate();
    }

    fn move(sw: *Switcher, delta: i32) void {
        if (sw.active_n == 0) return;
        if (!is3D(sw.style)) {
            const cur_pos = sw.activePosOf(sw.selected) orelse 0;
            const next_pos = step(cur_pos, sw.active_n, delta);
            return sw.select(sw.active_idx[next_pos]);
        }
        if (sw.dragging or sw.right_drag) return;
        sw.fling.cancel();
        sw.spin_commit = false;
        _ = sw.advance(loop.nowNs());
        sw.spring.target += @floatFromInt(delta);
        sw.retarget();
    }

    /// The target changed: the selection follows; capture what comes.
    fn retarget(sw: *Switcher) void {
        if (sw.active_n == 0) {
            if (sw.surface) |s| s.invalidate();
            return;
        }
        const n: i64 = @intCast(sw.active_n);
        const pos: usize = @intCast(@mod(@as(i64, @intFromFloat(@round(sw.spring.target))), n));
        if (!config_mod.animOn()) sw.spring.reset(sw.spring.target);
        sw.selected = sw.active_idx[pos];
        sw.captureVisible();
        if (sw.surface) |s| s.invalidate();
    }

    /// Advance morph, inertial fling, spring, and dying cards to `now`. Returns dt.
    pub fn advance(sw: *Switcher, now: u64) f32 {
        const dt = @min(@as(f32, @floatFromInt(now -| sw.last_ns)) / std.time.ns_per_s, 0.05);
        sw.last_ns = now;
        if (sw.morph_dir != 0) {
            const rate = 1000.0 / @max(1.0, sw.morph_dur_ms);
            sw.morph = std.math.clamp(sw.morph + sw.morph_dir * dt * rate, 0.0, 1.0);
            if ((sw.morph_dir > 0 and sw.morph >= 1.0) or (sw.morph_dir < 0 and sw.morph <= 0.0)) {
                sw.morph_dir = 0;
            }
        }
        if (!sw.dragging and !sw.right_drag) {
            if (sw.fling.active) {
                const still = sw.fling.advance(dt, sw.shell.config.current.switcher.window_snap, &sw.spring);
                if (sw.active_n > 0) {
                    const n: i64 = @intCast(sw.active_n);
                    const pos: usize = @intCast(@mod(@as(i64, @intFromFloat(@round(sw.spring.target))), n));
                    const next_sel = sw.active_idx[pos];
                    if (next_sel != sw.selected or !still) {
                        sw.selected = next_sel;
                        sw.captureVisible();
                    }
                }
            } else {
                sw.spring.advance(dt);
            }
        }
        // Prune completed DyingCard animations.
        var kept: usize = 0;
        for (sw.dying[0..sw.dying_n]) |dc| {
            if (sw_draw.toMs(now -| dc.start_ns) < dying_ms) {
                sw.dying[kept] = dc;
                kept += 1;
            }
        }
        sw.dying_n = kept;
        return dt;
    }

    pub fn moving(sw: *const Switcher, now: u64) bool {
        if (!config_mod.animOn() or !is3D(sw.style) or sw.surface == null) return false;
        const use_morph = sw.shell.config.current.switcher.morph and config_mod.animOn();
        const since_open = sw_draw.toMs(now -| sw.open_ns);
        return !sw.spring.settled() or
            sw.fling.active or
            sw.morph_dir != 0 or
            (!use_morph and since_open < open_ms) or
            sw.closing != null or
            sw.hover_animating or
            sw.label_animating or
            sw.dying_n > 0;
    }

    /// 3D modes: the front-most drawn card under the point (using hover union hitbox).
    fn pickFlip(sw: *const Switcher, p: [2]f32) ?usize {
        var best: ?usize = null;
        for (sw.active_idx[0..sw.active_n]) |i| {
            const rest_q = sw.rest_quads[i] orelse continue;
            const lift = sw.hover_state.liftFor(i);
            if (!flip.insideHoverUnion(rest_q, lift, p)) continue;
            if (best == null or sw.depthOf(i) < sw.depthOf(best.?)) best = i;
        }
        return best;
    }

    /// One scale for every card. The stage fits the common card box.
    pub fn stage(sw: *const Switcher) flip.Stage {
        return flip.Stage.initWithPreset(sw.out_size, sw.cardBox(), @max(1, sw.active_n), presetOf(sw.style));
    }

    /// The common card box: the largest window width and height, never
    /// larger than the output. With no windows it is the output.
    fn cardBox(sw: *const Switcher) [2]f32 {
        if (sw.windows == 0) return sw.out_size;
        var box: [2]f32 = .{ 1, 1 };
        for (sw.entries[0..sw.windows]) |w| {
            box[0] = @max(box[0], w.win.w);
            box[1] = @max(box[1], w.win.h);
        }
        return .{ @min(box[0], sw.out_size[0]), @min(box[1], sw.out_size[1]) };
    }

    /// The card shape: the window (the desktop: the output) aspect, fit
    /// into the common card box. All cards have the same size class, so a
    /// small window does not give a small card.
    pub fn shape(sw: *const Switcher, _: flip.Stage, e: Entry) [2]f32 {
        const src: [2]f32 = if (e.kind == .window) .{ e.win.w, e.win.h } else sw.out_size;
        const box = sw.cardBox();
        const k = @min(box[0] / @max(1.0, src[0]), box[1] / @max(1.0, src[1]));
        return .{ src[0] * k, src[1] * k };
    }

    /// 3D modes: capture visible cards in priority order using tiered limits.
    fn captureVisible(sw: *Switcher) void {
        if (sw.active_n == 0) return;
        const sel_pos = sw.activePosOf(sw.selected) orelse 0;
        const shown = @min(sw.active_n, flip.visible);
        if (sw.style == .cover_flow) {
            // Priority: center (0), then +1, -1, +2, -2, ..., +5.
            const offsets = [_]i32{ 0, 1, -1, 2, -2, 3, -3, 4, -4, 5 };
            var seen: [max_entries]bool = @splat(false);
            for (offsets) |d| {
                const pos = step(sel_pos, sw.active_n, d);
                if (seen[pos]) continue;
                seen[pos] = true;
                sw.maybeCapture3D(sw.active_idx[pos]);
            }
        } else {
            for (0..shown) |k| {
                const pos = (sel_pos + k) % sw.active_n;
                sw.maybeCapture3D(sw.active_idx[pos]);
            }
        }
    }

    fn maybeCapture3D(sw: *Switcher, i: usize) void {
        const e = sw.entries[i];
        if (e.kind != .window) return;
        const need = sw.needPx(i);
        const need_w_u: u32 = @intFromFloat(@round(need[0]));
        const have_w: f32 = @floatFromInt(e.page_size[0]);
        const have_h: f32 = @floatFromInt(e.page_size[1]);
        const want_upgrade = (have_w < need[0] * 0.85 or have_h < need[1] * 0.85) and
            e.captured_for + 24 < need_w_u;
        if (!e.hasPages() or want_upgrade) {
            sw.request(i, need);
        }
    }

    /// Tiered thumbnail size (device px) of card i at its target place.
    /// - Front (|offset| < 0.85): up to 2040x2040 (2x2 or 2x1 dedicated pages)
    /// - Near (0.85 <= |offset| < 2.6): up to 1560x1020 (2x1 or 1x1 dedicated pages)
    /// - Mid (2.6 <= |offset| < 4.5): up to 1020x680 (1x1 dedicated page)
    /// - Far (|offset| >= 4.5): up to 506x506 (2x2 quadrant packed)
    fn needPx(sw: *const Switcher, i: usize) [2]f32 {
        const st = sw.stage();
        const e = sw.entries[i];
        const pos = sw.activePosOf(i) orelse 0;
        const s = sw.offsetForActive(pos, sw.spring.target);
        const d = @abs(s);
        const cap: [2]f32 = if (d < 0.85)
            .{ front_max_w, front_max_h }
        else if (d < 2.6)
            .{ near_max_w, near_max_h }
        else if (d < 4.5)
            .{ mid_max_w, mid_max_h }
        else
            .{ @floatFromInt(quad_max), @floatFromInt(quad_max) };

        var buf: [flip.max_strips + 1]flip.Column = undefined;
        const cols = st.columnsFor(s, sw.shape(st, e), 0, &buf);
        const cos_est: f32 = if (sw.style == .cover_flow)
            @max(0.58, @cos(std.math.degreesToRadians(54.0) * flip.smoothstep(d)))
        else
            st.cos;
        const proj_w = @abs(cols[cols.len - 1].x - cols[0].x) / cos_est;
        var want_w = @max(64.0, proj_w * sw.scale);
        // The entry/exit morph draws the card at its origin rectangle
        // (the real window size). Ask for that size too, so the card is
        // not magnified (blurred) while it morphs.
        if (sw.shell.config.current.switcher.morph and config_mod.animOn())
            want_w = @max(want_w, e.origin_rect.w * sw.scale);
        const want_h = @max(36.0, want_w * e.win.h / @max(1.0, e.win.w));
        return fitCap(want_w, want_h, cap[0], cap[1]);
    }

    fn request(sw: *Switcher, i: usize, px: [2]f32) void {
        const rw: u32 = @max(32, @as(u32, @intFromFloat(@round(px[0]))));
        const rh: u32 = @max(32, @as(u32, @intFromFloat(@round(px[1]))));
        sw.entries[i].captured_for = rw;
        sw.shell.capture.request(sw.entries[i].address, rw, rh);
    }

    /// Release all glyph pages owned or referenced by `e`.
    fn releaseEntryPages(sw: *Switcher, ui: ?*Ui, e: *Entry) void {
        if (e.quad_page) |qp| {
            sw.quad_used[qp][e.quad_slot] = false;
            e.quad_page = null;
            e.quad_slot = 0;
            e.pages = @splat(null);
        } else {
            for (&e.pages) |*slot| {
                if (slot.*) |pg| {
                    if (ui) |u| {
                        u.canvas.atlas.glyphDrop(pg);
                    } else if (sw.surface) |s| {
                        if (s.canvas) |cv| cv.atlas.glyphDrop(pg);
                    }
                    sw.pages -|= 1;
                    slot.* = null;
                }
            }
        }
        e.page_cols = 0;
        e.page_rows = 0;
        e.page_tile = .{ 0, 0 };
        e.page_size = .{ 0, 0 };
        e.atlas_rect = .{};
    }

    /// The keyboard modifiers changed (shell.zig modifiers callback).
    pub fn modifiers(sw: *Switcher) void {
        if (!sw.isOpen() or !sw.focused or !sw.hold) return;
        if (!sw.held()) sw.commit();
    }

    fn held(sw: *const Switcher) bool {
        const st = sw.shell.xkb_state orelse return false;
        const depressed = c.XKB_STATE_MODS_DEPRESSED | c.XKB_STATE_MODS_LATCHED;
        for ([_][*c]const u8{ c.XKB_MOD_NAME_ALT, c.XKB_MOD_NAME_LOGO, c.XKB_MOD_NAME_CTRL }) |name| {
            if (c.xkb_state_mod_name_is_active(st, name, depressed) > 0) return true;
        }
        return false;
    }

    // --- pointer axis (shell.zig) ------------------------------------------

    fn owns(sw: *const Switcher, sf: ?*Surface) bool {
        return sw.isOpen() and sf != null and sf == sw.surface;
    }

    pub fn axisSource(sw: *Switcher, source: u32) void {
        sw.axis_source = source;
    }

    /// Wheel steps (discrete) of this frame. True when the switcher took them.
    pub fn axisDiscrete(sw: *Switcher, sf: ?*Surface, steps: i32) bool {
        if (!sw.owns(sf)) return false;
        sw.frame_steps += steps;
        return true;
    }

    /// End of a pointer frame: a wheel moves one card per step; a wheel
    /// without steps one card per wheel_px.
    pub fn axisFrame(sw: *Switcher) void {
        const steps = sw.frame_steps;
        const value = sw.frame_value;
        sw.frame_steps = 0;
        sw.frame_value = 0;
        if (!sw.isOpen()) return;
        if (steps != 0) {
            sw.wheel_acc = 0;
            var k: i32 = 0;
            while (k < @abs(steps)) : (k += 1) sw.move(if (steps > 0) 1 else -1);
            return;
        }
        if (value == 0) return;
        sw.wheel_acc += value;
        while (@abs(sw.wheel_acc) >= wheel_px) {
            const d: f32 = if (sw.wheel_acc > 0) 1 else -1;
            sw.wheel_acc -= d * wheel_px;
            sw.move(@intFromFloat(d));
        }
    }

    /// A vertical axis value. Touchpad: the stack follows the fingers with
    /// velocity tracking for inertial fling on lift; wheel: see axisFrame.
    pub fn axis(sw: *Switcher, sf: ?*Surface, value: f32) bool {
        if (!sw.owns(sf)) return false;
        const finger = sw.axis_source == c.WL_POINTER_AXIS_SOURCE_FINGER or sw.axis_source == c.WL_POINTER_AXIS_SOURCE_CONTINUOUS;
        if (finger and is3D(sw.style)) {
            const now = loop.nowNs();
            _ = sw.advance(now);
            if (!sw.dragging) {
                sw.dragging = true;
                sw.fling.cancel();
                sw.spin_commit = false;
                sw.drag_vel = 0;
                sw.drag_last_ns = now;
                sw.spring.target = sw.spring.p;
                sw.spring.v = 0;
            }
            const dt = @max(0.002, @min(0.05, @as(f32, @floatFromInt(now -| sw.drag_last_ns)) / std.time.ns_per_s));
            const dp = value / drag_px;
            sw.spring.p += dp;
            sw.spring.target = sw.spring.p;
            sw.drag_vel = sw.drag_vel * 0.65 + (dp / dt) * 0.35;
            sw.drag_last_ns = now;
            sw.retarget();
            return true;
        }
        if (finger) {
            sw.drag_acc += value;
            while (@abs(sw.drag_acc) >= drag_px) {
                const d: f32 = if (sw.drag_acc > 0) 1 else -1;
                sw.drag_acc -= d * drag_px;
                sw.move(@intFromFloat(d));
            }
            return true;
        }
        sw.frame_value += value;
        return true;
    }

    /// The fingers left the touchpad: launch inertial fling or snap to nearest card.
    pub fn axisStop(sw: *Switcher) void {
        sw.wheel_acc = 0;
        sw.drag_acc = 0;
        if (!sw.dragging) return;
        sw.dragging = false;
        sw.last_ns = loop.nowNs();
        if (@abs(sw.drag_vel) > 0.8) {
            sw.fling.launch(sw.spring.p, std.math.clamp(sw.drag_vel, -24.0, 24.0));
        } else if (sw.shell.config.current.switcher.window_snap) {
            sw.spring.target = @round(sw.spring.p);
        }
        sw.drag_vel = 0;
        sw.retarget();
    }

    /// The Hyprland snapshot changed: list again (keep the selection and
    /// the thumbnails by address).
    pub fn compChanged(sw: *Switcher) void {
        if (!sw.isOpen()) return;
        const keep = if (sw.selected < sw.n) sw.entries[sw.selected].address else "";
        const keep_desktop = sw.selected < sw.n and sw.entries[sw.selected].kind == .desktop;
        var addr: [32]u8 = undefined;
        const kept = addr[0..@min(keep.len, addr.len)];
        @memcpy(kept, keep[0..kept.len]);
        if (sw.output) |o| sw.measure(o);
        const before_dim = sw.panelDims();
        const before_active = sw.active_n;
        sw.collect();
        sw.rebuildActiveList();
        var sel: ?usize = null;
        for (sw.entries[0..sw.n], 0..) |e, i| {
            if (keep_desktop and e.kind == .desktop) sel = i;
            if (!keep_desktop and e.kind == .window and std.mem.eql(u8, e.address, kept)) sel = i;
        }
        const old = sw.selected;
        if (sw.active_n > 0) {
            const candidate = sel orelse @min(sw.selected, sw.n -| 1);
            const pos = sw.activePosOf(candidate) orelse 0;
            sw.selected = sw.active_idx[pos];
            if (before_active != sw.active_n or old != sw.selected) sw.spring.reset(@floatFromInt(pos));
        } else {
            sw.selected = 0;
        }
        sw.grid = layout(@max(1, sw.active_n), sw.out_size[0] * 0.9 - 2 * margin, sw.out_size[1] * 0.9 - 2 * margin);
        const s = sw.surface.?;
        const now_dim = sw.panelDims();
        if (!is3D(sw.style) and (before_dim[0] != now_dim[0] or before_dim[1] != now_dim[1])) {
            s.reconfigure(sw.config());
            s.setInput(&.{sw.panelRect()});
        }
        if (is3D(sw.style)) sw.captureVisible() else for (sw.active_idx[0..sw.active_n]) |i| {
            if (sw.entries[i].shown == null and sw.entries[i].pending == null) sw.capture(i);
        }
        s.invalidate();
    }

    pub fn notifyCaptured(sw: *Switcher) void {
        if (sw.isOpen() and is3D(sw.style)) sw.captureVisible();
        if (sw.surface) |s| s.invalidate();
    }

    pub fn forgetOutput(sw: *Switcher, o: *Output) void {
        if (sw.output == o) sw.finish();
    }

    fn measure(sw: *Switcher, o: *Output) void {
        sw.out_size = o.logicalSize(sw.shell);
        if (sw.shell.comp.snapshot.monitor(o.nameText())) |m| {
            sw.out_at = .{ @floatFromInt(m.x), @floatFromInt(m.y) };
            sw.scale = m.scaleFactor();
            return;
        }
        sw.out_at = .{ 0, 0 };
        sw.scale = @floatFromInt(@max(1, o.scale));
    }

    /// Copy the listed windows (and the desktop card) from the snapshot.
    fn collect(sw: *Switcher) void {
        const snap = sw.shell.comp.snapshot;
        const next: u1 = sw.current ^ 1;
        _ = sw.arenas[next].reset(.retain_capacity);
        const a = sw.arenas[next].allocator();
        sw.grid = layout(max_entries, sw.out_size[0] * 0.9 - 2 * margin, sw.out_size[1] * 0.9 - 2 * margin);
        const room = if (sw.style == .grid) @min(max_entries, sw.grid.capacity) else max_entries;
        var idx: [max_entries]usize = undefined;
        const list = order(snap.clients, idx[0 .. room - 1]);
        const active_ws_id: ?i64 = if (sw.output) |o|
            if (snap.monitor(o.nameText())) |m| m.activeWorkspace.id else null
        else
            null;
        const fallback_dock: Rect = .{
            .x = sw.out_size[0] * 0.5 - 28.0,
            .y = sw.out_size[1] - 64.0,
            .w = 56.0,
            .h = 56.0,
        };
        var fresh: [max_entries]Entry = undefined;
        var kept_old: [max_entries]bool = @splat(false);
        var n: usize = 0;
        for (list) |i| {
            const cl = snap.clients[i];
            const is_min = cl.minimized();
            const on_active_ws = !is_min and (active_ws_id == null or cl.workspace.id == active_ws_id.?);
            const win_r: Rect = .{
                .x = @as(f32, @floatFromInt(cl.at[0])) - sw.out_at[0],
                .y = @as(f32, @floatFromInt(cl.at[1])) - sw.out_at[1],
                .w = @floatFromInt(@max(1, cl.size[0])),
                .h = @floatFromInt(@max(1, cl.size[1])),
            };
            const origin_r: Rect = if (on_active_ws)
                win_r
            else if (sw.output) |o|
                if (o.dock) |d| d.iconRectForWindow(cl) else fallback_dock
            else
                fallback_dock;
            var e: Entry = .{
                .kind = .window,
                .address = a.dupe(u8, cl.address) catch "",
                .title = a.dupe(u8, cl.title) catch "",
                .class = a.dupe(u8, if (cl.class.len > 0) cl.class else cl.initialClass) catch "",
                .workspace = a.dupe(u8, cl.workspace.name) catch "",
                .minimized = is_min,
                .win = win_r,
                .origin_rect = origin_r,
            };
            for (sw.entries[0..sw.n], 0..) |old, oi| if (old.kind == .window and std.mem.eql(u8, old.address, cl.address)) {
                kept_old[oi] = true;
                e.shown = old.shown;
                e.pending = old.pending;
                e.size = old.size;
                e.pending_size = old.pending_size;
                e.pages = old.pages;
                e.page_cols = old.page_cols;
                e.page_rows = old.page_rows;
                e.page_tile = old.page_tile;
                e.page_size = old.page_size;
                e.quad_page = old.quad_page;
                e.quad_slot = old.quad_slot;
                e.atlas_rect = old.atlas_rect;
                e.captured_for = old.captured_for;
                break;
            };
            fresh[n] = e;
            n += 1;
        }
        sw.windows = n;
        fresh[n] = .{
            .kind = .desktop,
            .title = i18n.t("surfaces.switcher.desktop"),
            .origin_rect = .{ .x = 0, .y = 0, .w = sw.out_size[0], .h = sw.out_size[1] },
        };
        n += 1;
        // Release dedicated pages or quadrant slots of windows that went away.
        for (sw.entries[0..sw.n], 0..) |*old, oi| {
            if (!kept_old[oi] and old.kind == .window) sw.releaseEntryPages(null, old);
        }
        @memcpy(sw.entries[0..n], fresh[0..n]);
        sw.n = n;
        sw.current = next;
        sw.grid = layout(n, sw.out_size[0] * 0.9 - 2 * margin, sw.out_size[1] * 0.9 - 2 * margin);
    }

    /// Grid thumbnails (capped at 512 px); 3D modes: tiered target size.
    fn capture(sw: *Switcher, i: usize) void {
        const e = sw.entries[i];
        if (e.kind != .window) return;
        if (is3D(sw.style)) return sw.request(i, sw.needPx(i));
        const px_w: u32 = @min(512, @as(u32, @intFromFloat(@round(thumb_w * sw.scale * 1.5))));
        const px_h: u32 = @min(512, @as(u32, @intFromFloat(@round(thumb_h * sw.scale * 1.5))));
        sw.shell.capture.request(e.address, px_w, px_h);
    }

    pub fn panelDims(sw: *const Switcher) [2]f32 {
        return switch (sw.style) {
            .niri => blk: {
                const max_w = @max(min_w, sw.out_size[0] * 0.9 - 2 * margin);
                const fit = @as(usize, @intFromFloat(@floor((max_w - 2 * pad + 12) / 236)));
                const max_vis = @max(@as(usize, 1), fit);
                const vis = @min(@max(@as(usize, 1), sw.active_n), @min(max_vis, @as(usize, 5)));
                const fw: f32 = @floatFromInt(vis);
                const fg: f32 = @floatFromInt(vis - 1);
                const strip_w = fw * 224 + fg * 12;
                const pw = @max(min_w, @min(max_w, strip_w + 2 * pad));
                break :blk .{ pw, 2 * pad + title_h + 188 };
            },
            .umbriel => .{
                @max(min_w, @min(@as(f32, 740), sw.out_size[0] * 0.86 - 2 * margin)),
                @min(@as(f32, 410), sw.out_size[1] * 0.82 - 2 * margin),
            },
            else => .{ sw.grid.w, sw.grid.h },
        };
    }

    fn config(sw: *const Switcher) surface_mod.Config {
        if (is3D(sw.style)) return .{
            .namespace = namespace,
            .layer = .overlay,
            .anchor = surface_mod.anchor_all,
            .exclusive = -1,
            .keyboard = .exclusive,
        };
        const d = sw.panelDims();
        return .{
            .namespace = namespace,
            .layer = .overlay,
            .anchor = 0,
            .width = @intFromFloat(@ceil(d[0] + 2 * margin)),
            .height = @intFromFloat(@ceil(d[1] + 2 * margin)),
            .exclusive = -1,
            .keyboard = .exclusive,
        };
    }

    pub fn panelRect(sw: *const Switcher) Rect {
        const d = sw.panelDims();
        return .{ .x = margin, .y = margin, .w = d[0], .h = d[1] };
    }

    /// Card i in surface coordinates.
    pub fn cardRect(sw: *const Switcher, i: usize) Rect {
        var r = sw.grid.cell(i);
        r.x += margin;
        r.y += margin;
        return r;
    }

    pub fn command(sw: *Switcher, rest: []const u8, w: *std.Io.Writer) void {
        var words = std.mem.tokenizeScalar(u8, rest, ' ');
        const verb = words.next() orelse "state";
        const eql = std.mem.eql;
        if (eql(u8, verb, "filter")) {
            const query = std.mem.trim(u8, words.rest(), " \t\r\n");
            if (sw.isOpen()) sw.setFilter(query);
            w.writeAll("ok\n") catch {};
            return;
        }
        if (eql(u8, verb, "close-selected")) {
            if (sw.isOpen() and sw.active_n > 0) sw.closeCard(sw.selected);
            w.writeAll("ok\n") catch {};
            return;
        }
        var stay = false;
        var style: Style = switch (sw.shell.config.current.switcher.style) {
            .flip => .flip,
            .cover_flow => .cover_flow,
            .grid => .grid,
            .niri => .niri,
            .umbriel => .umbriel,
        };
        while (words.next()) |x| {
            if (eql(u8, x, "stay")) {
                stay = true;
            } else if (eql(u8, x, "flip") or eql(u8, x, "cascade")) {
                style = .flip;
            } else if (eql(u8, x, "cover_flow") or eql(u8, x, "coverflow")) {
                style = .cover_flow;
            } else if (eql(u8, x, "grid")) {
                style = .grid;
            } else if (eql(u8, x, "niri")) {
                style = .niri;
            } else if (eql(u8, x, "umbriel")) {
                style = .umbriel;
            }
        }
        if (eql(u8, verb, "next") or eql(u8, verb, "prev")) {
            const back = eql(u8, verb, "prev");
            if (sw.isOpen()) sw.move(if (back) -1 else 1) else sw.open(back, !stay, style);
        } else if (eql(u8, verb, "commit")) {
            sw.commit();
        } else if (eql(u8, verb, "cancel")) {
            sw.close();
        } else if (eql(u8, verb, "state")) {
            sw.describe(w);
            return;
        } else {
            w.print("unknown switcher command: {s}\n", .{verb}) catch {};
            return;
        }
        w.writeAll("ok\n") catch {};
    }

    pub fn describe(sw: *Switcher, w: *std.Io.Writer) void {
        const cap = &sw.shell.capture;
        const sz: [2]u32 = if (sw.surface) |s| .{ s.width, s.height } else .{ 0, 0 };
        const ox = (sw.out_size[0] - @as(f32, @floatFromInt(sz[0]))) / 2;
        const oy = (sw.out_size[1] - @as(f32, @floatFromInt(sz[1]))) / 2;
        w.print("switcher style={s} moving={} closing={} open={} output={s} focused={} hold={} selected={d} entries={d} windows={d} position={d:.3} target={d:.0} pages={d} surface={d}x{d} origin={d:.1},{d:.1} panel={d:.1},{d:.1},{d:.1},{d:.1} grid={d}x{d} capture={} captured={d} failed={d} filter={s} matches={d}\n", .{
            @tagName(sw.style), sw.moving(loop.nowNs()), sw.closing != null, sw.isOpen(),     if (sw.output) |o| o.nameText() else "-", sw.focused, sw.hold,                         sw.selected, sw.n,   sw.windows,
            sw.spring.p,        sw.spring.target,        sw.pages,           sz[0],           sz[1],                                    ox,         oy,                              margin,      margin, sw.grid.w,
            sw.grid.h,          sw.grid.cols,            sw.grid.rows,       cap.available(), cap.captured,                             cap.failed, sw.filter_buf[0..sw.filter_len], sw.active_n,
        }) catch {};
        if (!sw.isOpen()) return;
        const s = sw.surface.?;
        for (sw.entries[0..sw.n], 0..) |e, i| {
            const r = sw.rects[i];
            // A point where a click reaches this card (not covered).
            var pick = [2]f32{ -1, -1 };
            search: for (1..24) |gy| for (1..24) |gx| {
                const p = [2]f32{ r.x + r.w * @as(f32, @floatFromInt(gx)) / 24, r.y + r.h * @as(f32, @floatFromInt(gy)) / 24 };
                const hit = if (is3D(sw.style)) sw.pickFlip(p) == i else blk: {
                    const pos = sw.activePosOf(i) orelse break :blk false;
                    break :blk s.hitAt(p) == id_card + @as(u32, @intCast(pos));
                };
                if (r.w > 0 and hit) {
                    pick = p;
                    break :search;
                }
            };
            const thumb = if (is3D(sw.style)) e.hasPages() else e.shown != null;
            const tsz = if (is3D(sw.style)) e.page_size else e.size;
            w.print("entry {d} kind={s} address={s} workspace={s} minimized={} selected={} thumb={} thumb_size={d}x{d} offset={d:.2} rect={d:.1},{d:.1},{d:.1},{d:.1} pick={d:.0},{d:.0} class={s} title={s}\n", .{
                i, @tagName(e.kind), e.address, e.workspace, e.minimized, i == sw.selected, thumb, tsz[0], tsz[1], sw.offsets[i], r.x, r.y, r.w, r.h, pick[0], pick[1], e.class, e.title,
            }) catch {};
        }
    }
};

fn switcherOf(context: *anyopaque) *Switcher {
    return @ptrCast(@alignCast(context));
}

fn onRefresh(context: *anyopaque) void {
    const sw = switcherOf(context);
    if (!sw.isOpen()) return;
    if (sw.active_n > 0 and sw.selected < sw.n) sw.capture(sw.selected);
    sw.refresh.after(refresh_ms);
}

fn onFinish(context: *anyopaque) void {
    const sw = switcherOf(context);
    if (sw.closing != null) sw.finish();
}

fn build(context: *anyopaque, ui: *Ui) void {
    const sw = switcherOf(context);
    if (sw.closing != null) ui.blur_on = false;
    sw_draw.build(sw, ui);
}

const desktop_px = [2]f32{ 256, 144 };
pub const placeholder_y: f32 = 600;

/// The desktop card texture: at most this size in device px. The height
/// stays below placeholder_y, so the swatch has its own rows.
const desk_tex_max = [2]f32{ 1020, 590 };

/// Upload the wallpaper, cut to the output aspect, at (0,0) of page pg.
/// The 320x180 thumb is too small: the front card is about 1200 px wide
/// on a 4K output at scale 2. Returns false when no image is available.
fn uploadDesktop(sw: *Switcher, ui: *Ui, pg: u32) bool {
    const gpa = sw.shell.gpa;
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    const path = switch (wallpaper.readSource(tmp.allocator())) {
        .path => |p| p,
        else => return false,
    };
    const want_w: u32 = @intFromFloat(desk_tex_max[0]);
    // Only a cached frame for a video: a new frame needs ffmpeg.
    const img = (if (wallpaper.isVideoPath(path))
        wallpaper.readCachedThumb(gpa, path, want_w)
    else
        wallpaper.decodeThumbCached(gpa, path, want_w)) orelse return false;
    defer img.deinit(gpa);
    if (img.width < 2 or img.height < 2) return false;

    const iw: f32 = @floatFromInt(img.width);
    const ih: f32 = @floatFromInt(img.height);
    const aspect = sw.out_size[0] / @max(1.0, sw.out_size[1]);
    var tw = @min(desk_tex_max[0], iw);
    var th = tw / aspect;
    if (th > desk_tex_max[1]) {
        th = desk_tex_max[1];
        tw = th * aspect;
    }
    const w: u32 = @max(1, @as(u32, @intFromFloat(@round(tw))));
    const h: u32 = @max(1, @as(u32, @intFromFloat(@round(th))));
    // Cover crop: the largest centered source rect with the output aspect.
    const cw = @min(iw, ih * aspect);
    const ch = cw / aspect;
    const ox = (iw - cw) / 2;
    const oy = (ih - ch) / 2;
    const kx = cw / @as(f32, @floatFromInt(w));
    const ky = ch / @as(f32, @floatFromInt(h));
    const pixels = ui.arena.alloc(u8, @as(usize, w) * h * 4) catch return false;
    for (0..h) |y| {
        const sy = std.math.clamp(oy + (@as(f32, @floatFromInt(y)) + 0.5) * ky - 0.5, 0, ih - 1);
        const y0: usize = @intFromFloat(sy);
        const y1 = @min(y0 + 1, img.height - 1);
        const fy = sy - @as(f32, @floatFromInt(y0));
        for (0..w) |x| {
            const sx = std.math.clamp(ox + (@as(f32, @floatFromInt(x)) + 0.5) * kx - 0.5, 0, iw - 1);
            const x0: usize = @intFromFloat(sx);
            const x1 = @min(x0 + 1, img.width - 1);
            const fx = sx - @as(f32, @floatFromInt(x0));
            var px: [4]f32 = undefined;
            for (0..4) |ci| {
                const p00: f32 = @floatFromInt(img.pixels[(y0 * img.width + x0) * 4 + ci]);
                const p10: f32 = @floatFromInt(img.pixels[(y0 * img.width + x1) * 4 + ci]);
                const p01: f32 = @floatFromInt(img.pixels[(y1 * img.width + x0) * 4 + ci]);
                const p11: f32 = @floatFromInt(img.pixels[(y1 * img.width + x1) * 4 + ci]);
                const top = p00 + (p10 - p00) * fx;
                const bot = p01 + (p11 - p01) * fx;
                px[ci] = top + (bot - top) * fy;
            }
            // The atlas wants premultiplied alpha.
            const a = px[3] / 255.0;
            const o = pixels[(y * w + x) * 4 ..][0..4];
            for (0..3) |ci| o[ci] = @intFromFloat(std.math.clamp(@round(px[ci] * a), 0, 255));
            o[3] = @intFromFloat(std.math.clamp(@round(px[3]), 0, 255));
        }
    }
    ui.canvas.atlas.glyphUpdate(pg, 0, 0, w, h, pixels, w * 4);
    sw.desk_tex_size = .{ w, h };
    return true;
}

/// Single shared misc glyph page: the desktop card texture at (0,0) and a
/// dark placeholder swatch at y = placeholder_y.
pub fn miscPage(sw: *Switcher, ui: *Ui) ?u32 {
    if (sw.misc_page) |pg| return pg;
    const pg = ui.canvas.atlas.glyphPage(true) orelse return null;
    var loaded = uploadDesktop(sw, ui, pg);
    if (!loaded) if (wallpaper.readThumb(sw.shell.gpa)) |img| {
        defer img.deinit(sw.shell.gpa);
        const tw: u32 = @min(512, img.width);
        const th: u32 = @min(512, img.height);
        if (tw > 0 and th > 0) {
            ui.canvas.atlas.glyphUpdate(pg, 0, 0, tw, th, img.pixels, img.width * 4);
            sw.desk_tex_size = .{ tw, th };
            loaded = true;
        }
    };
    if (!loaded) {
        const w: u32 = @intFromFloat(desktop_px[0]);
        const h: u32 = @intFromFloat(desktop_px[1]);
        const pixels = ui.arena.alloc(u8, @as(usize, w) * h * 4) catch return null;
        if (sw.wall_color) |rgb| {
            const c4 = [4]u8{
                @intFromFloat(std.math.clamp(rgb[0] * 255, 0, 255)),
                @intFromFloat(std.math.clamp(rgb[1] * 255, 0, 255)),
                @intFromFloat(std.math.clamp(rgb[2] * 255, 0, 255)),
                255,
            };
            for (0..@as(usize, w) * h) |k| pixels[k * 4 ..][0..4].* = c4;
        } else {
            flip.desktopPixels(pixels, w, h);
        }
        ui.canvas.atlas.glyphUpdate(pg, 0, 0, w, h, pixels, w * 4);
        sw.desk_tex_size = .{ w, h };
    }
    var dark: [8 * 8 * 4]u8 = undefined;
    for (0..64) |k| dark[k * 4 ..][0..4].* = .{ 0x26, 0x26, 0x2A, 0xFF };
    ui.canvas.atlas.glyphUpdate(pg, 0, @intFromFloat(placeholder_y), 8, 8, &dark, 32);
    sw.misc_page = pg;
    return pg;
}

pub const SyncStatus = enum { none, uploaded, deferred };

/// Upload a capture into either a shared 2x2 quadrant slot (far cards <= 506x506)
/// or dedicated 1x1 / 2x1 / 1x2 / 2x2 glyph pages (up to 2040x1440).
pub fn syncPage(sw: *Switcher, ui: *Ui, e: *Entry, i: usize, allow_upload: bool) SyncStatus {
    const cap = &sw.shell.capture;
    // A card with no page uses the cached thumbnail while the fresh capture loads.
    const t = cap.take(e.address) orelse
        (if (e.hasPages()) null else cap.cached(e.address)) orelse return .none;
    if (!allow_upload) return .deferred;
    defer cap.done(t);
    const px = t.pixels orelse return .none;
    if (t.width == 0 or t.height == 0) return .none;
    const stride: u32 = t.width * 4;

    const d = sw.targetDistOf(i);
    const fits_quad = t.width <= quad_max and t.height <= quad_max;
    const use_quad = fits_quad and (d >= 4.5 or (e.quad_page != null and d >= 0.85));

    if (use_quad) {
        if (e.quad_page == null) {
            sw.releaseEntryPages(ui, e);
            const slot = allocQuadSlot(sw, ui, i) orelse return .uploaded;
            e.quad_page = slot.qp;
            e.quad_slot = slot.qs;
        }
        const qp = e.quad_page.?;
        const qs = e.quad_slot;
        const pg = sw.quad_pages[qp] orelse return .uploaded;
        const qx: u32 = @as(u32, qs & 1) * quad_stride;
        const qy: u32 = @as(u32, qs >> 1) * quad_stride;
        ui.canvas.atlas.glyphUpdate(pg, qx, qy, t.width, t.height, px, stride);
        e.pages = .{ pg, null, null, null };
        e.page_cols = 1;
        e.page_rows = 1;
        e.page_tile = .{ t.width, t.height };
        e.page_size = .{ t.width, t.height };
        e.atlas_rect = .{
            .x = @floatFromInt(qx),
            .y = @floatFromInt(qy),
            .w = @floatFromInt(t.width),
            .h = @floatFromInt(t.height),
        };
        return .uploaded;
    }

    // Dedicated 1x1, 2x1, 1x2, or 2x2 glyph pages for crisp 4K window text.
    if (e.quad_page != null) sw.releaseEntryPages(ui, e);
    const cols: u8 = if (t.width > flip_tile_max) 2 else 1;
    const rows: u8 = if (t.height > flip_tile_max) 2 else 1;
    const tw: u32 = @min(flip_tile_max, if (cols == 2) t.width / 2 else t.width);
    const th: u32 = @min(flip_tile_max, if (rows == 2) t.height / 2 else t.height);
    const draw_w: u32 = tw * cols;
    const draw_h: u32 = th * rows;

    var want_slot: [4]bool = .{ false, false, false, false };
    for (0..rows) |cy| for (0..cols) |cx| {
        want_slot[cy * 2 + cx] = true;
    };
    for (0..4) |slot| {
        if (!want_slot[slot]) if (e.pages[slot]) |old_pg| {
            ui.canvas.atlas.glyphDrop(old_pg);
            e.pages[slot] = null;
            sw.pages -|= 1;
        };
    }
    var fresh: [4]bool = .{ false, false, false, false };
    for (0..4) |slot| {
        if (!want_slot[slot] or e.pages[slot] != null) continue;
        e.pages[slot] = allocDedicatedPage(sw, ui, i);
        if (e.pages[slot] != null) {
            fresh[slot] = true;
        } else {
            for (0..4) |rb| if (fresh[rb]) if (e.pages[rb]) |pg| {
                ui.canvas.atlas.glyphDrop(pg);
                e.pages[rb] = null;
                sw.pages -|= 1;
            };
            return .uploaded;
        }
    }
    for (0..rows) |cy| for (0..cols) |cx| {
        const pg = e.pages[cy * 2 + cx].?;
        const x0: u32 = if (cx == 0) 0 else tw;
        const y0: u32 = if (cy == 0) 0 else th;
        const cw: u32 = if (cx == 0) tw else draw_w - tw;
        const ch: u32 = if (cy == 0) th else draw_h - th;
        const up_w: u32 = @min(zui.glyph_side, @min(t.width - x0, cw + 1));
        const up_h: u32 = @min(zui.glyph_side, @min(t.height - y0, ch + 1));
        const off: usize = (@as(usize, y0) * t.width + x0) * 4;
        ui.canvas.atlas.glyphUpdate(pg, 0, 0, up_w, up_h, px[off..], stride);
    };
    e.page_cols = cols;
    e.page_rows = rows;
    e.page_tile = .{ tw, th };
    e.page_size = .{ draw_w, draw_h };
    e.atlas_rect = .{ .x = 0, .y = 0, .w = @floatFromInt(draw_w), .h = @floatFromInt(draw_h) };
    return .uploaded;
}

const QuadSlot = struct { qp: u1, qs: u2 };

fn allocQuadSlot(sw: *Switcher, ui: *Ui, i: usize) ?QuadSlot {
    // 1. Free slot in an already-allocated quadrant page.
    for (0..2) |qp_i| {
        if (sw.quad_pages[qp_i] == null) continue;
        for (0..4) |qs_i| {
            if (!sw.quad_used[qp_i][qs_i]) {
                sw.quad_used[qp_i][qs_i] = true;
                return .{ .qp = @intCast(qp_i), .qs = @intCast(qs_i) };
            }
        }
    }
    // 2. Allocate a new shared quadrant page (within max_pages = 6 budget).
    for (0..2) |qp_i| {
        if (sw.quad_pages[qp_i] == null) {
            const pg = allocDedicatedPage(sw, ui, i) orelse break;
            sw.quad_pages[qp_i] = pg;
            sw.quad_used[qp_i] = .{ true, false, false, false };
            return .{ .qp = @intCast(qp_i), .qs = 0 };
        }
    }
    // 3. Steal quadrant slot from the farthest entry currently using one.
    var best: ?usize = null;
    var far: f32 = -1.0;
    for (sw.entries[0..sw.n], 0..) |e, j| {
        if (j == i or e.quad_page == null) continue;
        const d = sw.currentDistOf(j);
        if (d > far) {
            far = d;
            best = j;
        }
    }
    const j = best orelse return null;
    const qp = sw.entries[j].quad_page.?;
    const qs = sw.entries[j].quad_slot;
    sw.entries[j].quad_page = null;
    sw.entries[j].quad_slot = 0;
    sw.entries[j].pages = @splat(null);
    sw.entries[j].page_cols = 0;
    sw.entries[j].page_rows = 0;
    sw.entries[j].page_tile = .{ 0, 0 };
    sw.entries[j].page_size = .{ 0, 0 };
    sw.entries[j].atlas_rect = .{};
    sw.quad_used[qp][qs] = true;
    return .{ .qp = qp, .qs = qs };
}

fn allocDedicatedPage(sw: *Switcher, ui: *Ui, i: usize) ?u32 {
    if (sw.pages < max_pages) if (ui.canvas.atlas.glyphPage(true)) |pg| {
        sw.pages += 1;
        return pg;
    };
    // Reclaim an empty shared quadrant page before evicting a live card.
    for (0..2) |qp_i| {
        if (sw.quad_pages[qp_i]) |pg| {
            const used = sw.quad_used[qp_i][0] or sw.quad_used[qp_i][1] or sw.quad_used[qp_i][2] or sw.quad_used[qp_i][3];
            if (!used) {
                sw.quad_pages[qp_i] = null;
                return pg;
            }
        }
    }
    // Evict a dedicated page from the farthest card (preferring off-screen cards first).
    const my_d = sw.targetDistOf(i);
    var best_off: ?usize = null;
    var far_off: f32 = -1.0;
    var best_any: ?usize = null;
    var far_any: f32 = -1.0;
    for (sw.entries[0..sw.n], 0..) |e, j| {
        if (j == i or e.quad_page != null or !e.hasPages()) continue;
        const d = sw.targetDistOf(j);
        if (d >= flip.visible and d > far_off) {
            far_off = d;
            best_off = j;
        }
        if (d > my_d + 0.05 and d > far_any) {
            far_any = d;
            best_any = j;
        }
    }
    const j = best_off orelse best_any orelse return null;
    var taken: ?u32 = null;
    for (&sw.entries[j].pages) |*slot| {
        if (slot.*) |pg| {
            if (taken == null) {
                taken = pg;
            } else {
                ui.canvas.atlas.glyphDrop(pg);
                sw.pages -|= 1;
            }
            slot.* = null;
        }
    }
    sw.entries[j].page_cols = 0;
    sw.entries[j].page_rows = 0;
    sw.entries[j].page_tile = .{ 0, 0 };
    sw.entries[j].page_size = .{ 0, 0 };
    sw.entries[j].atlas_rect = .{};
    return taken;
}

fn event(context: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const sw = switcherOf(context);
    if (sw.closing != null) {
        // The keyboard went back to Hyprland: now the focus can move.
        if (ev == .focus and !ev.focus) sw.runAction();
        return;
    }
    switch (ev) {
        // Another surface took the keyboard (for example the lock screen).
        .focus => |f| if (f) {
            sw.focused = true;
        } else if (sw.focused) sw.finish(),
        .key => |k| switch (k.sym) {
            0xff09 => sw.move(if (k.shift) -1 else 1), // Tab
            0xfe20 => sw.move(-1), // ISO_Left_Tab (Shift+Tab)
            0xff51 => sw.move(-1), // Left
            0xff53 => sw.move(1), // Right
            0xff52 => sw.move(if (sw.style == .grid) -@as(i32, @intCast(sw.grid.cols)) else -1), // Up
            0xff54 => sw.move(if (sw.style == .grid) @as(i32, @intCast(sw.grid.cols)) else 1), // Down
            0xff0d, 0xff8d => sw.commit(), // Return, KP_Enter
            0xffff => if (sw.active_n > 0) sw.closeCard(sw.selected), // Delete
            0xff1b => { // Escape
                if (sw.filter_len > 0) {
                    sw.setFilter("");
                } else {
                    sw.close();
                }
            },
            0xff08 => { // BackSpace
                if (sw.shell.config.current.switcher.search and !k.ctrl and sw.filter_len > 0) {
                    sw.popFilterChar();
                }
            },
            else => {
                if (sw.shell.config.current.switcher.search and !k.ctrl and k.text.len > 0 and k.text[0] >= 0x20 and k.text[0] != 0x7f) {
                    sw.appendFilter(k.text);
                }
            },
        },
        .press => |pr| {
            if (is3D(sw.style) and pr.button == .right) {
                sw.right_drag = true;
                sw.drag_last = pr.at;
                sw.drag_last_ns = loop.nowNs();
                sw.drag_vel = 0;
                sw.fling.cancel();
                sw.spin_commit = false;
                sw.hover_target = null;
                sw.spring.target = sw.spring.p;
                sw.spring.v = 0;
                s.invalidate();
            }
        },
        .motion => |p| {
            if (sw.right_drag and is3D(sw.style)) {
                const now = loop.nowNs();
                const dt = @max(0.002, @min(0.05, @as(f32, @floatFromInt(now -| sw.drag_last_ns)) / std.time.ns_per_s));
                const dx = p[0] - sw.drag_last[0];
                const dy = p[1] - sw.drag_last[1];
                const dp: f32 = if (sw.style == .cover_flow)
                    dx / 110.0
                else
                    (-dx * 0.65 + dy * 0.65) / 90.0;
                sw.spring.p += dp;
                sw.spring.target = sw.spring.p;
                sw.spring.v = 0;
                sw.drag_vel = sw.drag_vel * 0.65 + (dp / dt) * 0.35;
                sw.drag_last = p;
                sw.drag_last_ns = now;
                sw.retarget();
                return;
            }
            if (sw.pointer_first) |first| {
                if (!sw.pointer_armed and @abs(p[0] - first[0]) + @abs(p[1] - first[1]) > 3) {
                    sw.pointer_armed = true;
                    if (!is3D(sw.style) and s.hover >= id_card) {
                        const pos = s.hover - id_card;
                        if (pos < sw.active_n) sw.select(sw.active_idx[pos]);
                    }
                }
            } else sw.pointer_first = p;
            if (is3D(sw.style) and sw.pointer_armed) {
                const picked = sw.pickFlip(p);
                if (picked != sw.hover_target) {
                    sw.hover_target = picked;
                    s.invalidate();
                }
            }
        },
        .leave => {
            if (sw.hover_target != null) {
                sw.hover_target = null;
                s.invalidate();
            }
        },
        .hover => |id| if (!is3D(sw.style) and sw.pointer_armed and id >= id_card) {
            const pos = id - id_card;
            if (pos < sw.active_n) sw.select(sw.active_idx[pos]);
        },
        // Only when shell.zig did not route the axis (see Switcher.axis).
        .scroll => |sc| sw.move(if (sc.dy > 0) 1 else -1),
        .release => |r| {
            if (is3D(sw.style) and r.button == .right and sw.right_drag) {
                sw.right_drag = false;
                sw.last_ns = loop.nowNs();
                if (@abs(sw.drag_vel) > 0.8) {
                    sw.fling.launch(sw.spring.p, std.math.clamp(sw.drag_vel, -24.0, 24.0));
                } else if (sw.shell.config.current.switcher.window_snap) {
                    sw.spring.target = @round(sw.spring.p);
                }
                sw.drag_vel = 0;
                sw.retarget();
            } else if (is3D(sw.style) and r.button == .middle) {
                if (sw.pickFlip(r.at)) |i| sw.closeCard(i);
            } else if (is3D(sw.style) and r.button == .left) {
                if (sw.pickFlip(r.at)) |i| {
                    if (i == sw.selected and @abs(sw.spring.p - sw.spring.target) < 0.15) {
                        sw.commit();
                    } else if (sw.activePosOf(i)) |pos| {
                        const nf: f32 = @floatFromInt(sw.active_n);
                        const base = @round(sw.spring.p);
                        var delta = @mod(@as(f32, @floatFromInt(pos)) - base, nf);
                        if (delta > nf * 0.5) delta -= nf;
                        sw.fling.cancel();
                        _ = sw.advance(loop.nowNs());
                        sw.spring.target = base + delta;
                        sw.spin_commit = true;
                        sw.retarget();
                    }
                } else if (r.id == id_background) sw.close();
            } else if (!is3D(sw.style) and r.button == .middle and r.id >= id_card) {
                const pos = r.id - id_card;
                if (pos < sw.active_n) sw.closeCard(sw.active_idx[pos]);
            } else if (!is3D(sw.style) and r.button == .left and r.id >= id_card) {
                const pos = r.id - id_card;
                if (pos < sw.active_n) {
                    sw.selected = sw.active_idx[pos];
                    sw.commit();
                }
            }
        },
        .closed => sw.finish(),
    }
}

test "most recently used order skips other special workspaces" {
    const C = comp_mod.Client;
    const clients = [_]C{
        .{ .address = "0xa", .focusHistoryID = 2, .workspace = .{ .id = 1, .name = "1" } },
        .{ .address = "0xb", .focusHistoryID = 0, .workspace = .{ .id = 2, .name = "2" } },
        .{ .address = "0xc", .focusHistoryID = 3, .workspace = .{ .id = -99, .name = "special:minimized" } },
        .{ .address = "0xd", .focusHistoryID = 1, .workspace = .{ .id = -98, .name = "special:scratch" } },
        .{ .address = "0xe", .focusHistoryID = 4, .workspace = .{ .id = 1, .name = "1" }, .mapped = false },
        .{ .address = "0xf", .focusHistoryID = 1, .workspace = .{ .id = 3, .name = "3" } },
    };
    var buf: [8]usize = undefined;
    const got = order(&clients, &buf);
    try std.testing.expectEqualSlices(usize, &.{ 1, 5, 0, 2 }, got);
    // A short buffer keeps the first listed clients only.
    var small: [2]usize = undefined;
    try std.testing.expectEqual(@as(usize, 2), order(&clients, &small).len);
}

test "first selection and steps" {
    try std.testing.expectEqual(@as(usize, 1), initial(3, 4, false));
    try std.testing.expectEqual(@as(usize, 0), initial(1, 2, false));
    try std.testing.expectEqual(@as(usize, 0), initial(0, 1, false));
    try std.testing.expectEqual(@as(usize, 3), initial(3, 4, true));
    try std.testing.expectEqual(@as(usize, 2), step(1, 4, 1));
    try std.testing.expectEqual(@as(usize, 0), step(3, 4, 1));
    try std.testing.expectEqual(@as(usize, 3), step(0, 4, -1));
    try std.testing.expectEqual(@as(usize, 1), step(3, 4, -6));
    try std.testing.expectEqual(@as(usize, 0), step(0, 0, 1));
}

test "grid wraps and stays inside the output (panel size)" {
    const one = layout(4, 1920 * 0.9, 1080 * 0.9);
    try std.testing.expectEqual(@as(usize, 4), one.cols);
    try std.testing.expectEqual(@as(usize, 1), one.rows);
    const many = layout(20, 1920 * 0.9, 1080 * 0.9);
    try std.testing.expect(many.w <= 1920 * 0.9);
    try std.testing.expect(many.rows >= 2);
    try std.testing.expectEqual(@as(usize, 20), many.n);
    // The last row is centered.
    const last = many.cell(19);
    const first = many.cell(many.cols * (many.rows - 1));
    try std.testing.expectApproxEqAbs(many.w - (last.x + last.w), first.x, 0.01);
    // A small output caps the number of cards.
    const tight = layout(40, 800, 500);
    try std.testing.expect(tight.n < 40);
    try std.testing.expect(tight.h <= 500);
    // One card: the panel keeps a minimum width.
    try std.testing.expectEqual(min_w, layout(1, 1920, 1080).w);
}
