// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Native Wayland IME candidate window surface ("calico-ime", Kimpanel backend):
//! - Lazy allocation: zero Wayland/GPU/SHM resources exist until Kimpanel reports
//!   visible lookup candidates, preedit, or aux text.
//! - Denial-matched critically damped springs (settle_factor = 8.5, 264 ms,
//!   start_kick = 0.518) drive both window position and card size at full
//!   display refresh rate with physical-pixel snapping (round(p * scale) / scale)
//!   and sub-logical canvas transforms paired atomically with setMargin().
//! - Bucketed layer-shell surface sizing eliminates Vulkan swapchain resizes
//!   during active typing; oversized buckets shrink cleanly only after collapse
//!   animation settles.
//! - Selection pill glides cleanly with zui spring easing across candidates/grid.
//! - Zero-growth hide teardown: 2000 ms after hiding, destroys Surface, canvas,
//!   glyphs, and Kimpanel buffers cleanly via memory.trimHeap().
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const theme = @import("../theme.zig");
const config_mod = @import("../core/config.zig");
const loop = @import("../core/loop.zig");
const proc = @import("../core/proc.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const kim_mod = @import("../services/kimpanel.zig");
const skin = @import("ime_skin.zig");
const comp_api = @import("../compositor/api.zig");
const ime_prereq = @import("../services/ime_prereq.zig");
const shell_mod = @import("../shell.zig");

const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Kimpanel = kim_mod.Kimpanel;

pub const namespace = theme.ime_namespace;

pub const collapsed_max: usize = 7;
pub const grid_max_cols: usize = 9;
pub const grid_max_rows: usize = 5;
pub const grid_page_cap: usize = grid_max_cols * grid_max_rows;

/// Motion parameters aligned with patches/hyprland/hyprland-ime-popup-motion.patch.
pub const remap_window_ns: u64 = 200 * std.time.ns_per_ms;
pub const settle_factor: f64 = 8.5;
pub const default_settle_ms: u32 = 180;
pub const start_kick: f64 = 0.518;
pub const drop_delay_ms: u64 = 2000;
/// Delay of the blur behind the panel after the open animation starts.
const blur_in_delay_ms: u64 = 80;

const margin: f32 = theme.shadow_margin;
const edge_pad: f32 = 8;
const caret_gap: f32 = 6;

fn sz(v: f32) f32 {
    return @round(v * theme.ime_scale);
}

fn headerH() f32 {
    return sz(26);
}

fn itemH() f32 {
    return sz(30);
}

fn cellH() f32 {
    return sz(34);
}

fn itemGap() f32 {
    return @max(@as(f32, 3), sz(4));
}

fn candFont() f32 {
    return 14 * theme.ime_scale;
}

fn badgeFont() f32 {
    return 11 * theme.ime_scale;
}

fn preeditFont() f32 {
    return 13 * theme.ime_scale;
}

fn auxFont() f32 {
    return 11.5 * theme.ime_scale;
}

const id_expand: u32 = 1;
const id_prev: u32 = 2;
const id_next: u32 = 3;
const id_cand_base: u32 = 0x100;

const tag_root = ui_mod.tag("ime.root", 0);
const tag_content = ui_mod.tag("ime.content", 0);
const tag_clip = ui_mod.tag("ime.clip", 0);
const tag_select = ui_mod.tag("ime.select", 0);

pub const SpringSample = struct {
    offset: [2]f64 = .{ 0, 0 },
    velocity: [2]f64 = .{ 0, 0 },
};

/// Analytical critically damped spring matching Hyprland IME popup motion:
/// preserves position and velocity across mid-flight retargets, adds
/// `start_kick * omega` initial impulse so motion starts immediately, and
/// settles with zero overshoot independently of frame rate.
pub const Spring2D = struct {
    target: [2]f64 = .{ 0, 0 },
    offset: [2]f64 = .{ 0, 0 },
    velocity: [2]f64 = .{ 0, 0 },
    visual: [2]f64 = .{ 0, 0 },
    t0_ns: u64 = 0,
    active: bool = false,

    pub fn omega(settle_ms: u32) f64 {
        if (!config_mod.animOn() or settle_ms == 0) return 0;
        return settle_factor / (@as(f64, @floatFromInt(settle_ms)) / 1000.0);
    }

    pub fn sample(m: *const Spring2D, now_ns: u64, w: f64) SpringSample {
        if (!m.active or w <= 0) return .{};
        const dt_ns = now_ns -| m.t0_ns;
        const t: f64 = @as(f64, @floatFromInt(dt_ns)) / @as(f64, std.time.ns_per_s);
        const decay = @exp(-w * t);
        const bx = m.velocity[0] + m.offset[0] * w;
        const by = m.velocity[1] + m.offset[1] * w;
        return .{
            .offset = .{ (m.offset[0] + bx * t) * decay, (m.offset[1] + by * t) * decay },
            .velocity = .{ (m.velocity[0] - bx * (w * t)) * decay, (m.velocity[1] - by * (w * t)) * decay },
        };
    }

    pub fn moveTo(m: *Spring2D, next_target: [2]f64, now_ns: u64, warp: bool, w: f64) void {
        m.moveToXY(next_target, now_ns, warp, warp, w);
    }

    pub fn moveToXY(m: *Spring2D, next_target: [2]f64, now_ns: u64, warp_x: bool, warp_y: bool, w: f64) void {
        if (!warp_x and !warp_y and next_target[0] == m.target[0] and next_target[1] == m.target[1]) return;
        const s = m.sample(now_ns, w);
        const cur = [2]f64{
            if (m.active) m.target[0] + s.offset[0] else m.visual[0],
            if (m.active) m.target[1] + s.offset[1] else m.visual[1],
        };
        const vel = [2]f64{
            if (m.active) s.velocity[0] else 0,
            if (m.active) s.velocity[1] else 0,
        };
        const warps = [2]bool{ warp_x, warp_y };
        const kick = start_kick * w;
        var any_active = false;

        inline for (0..2) |ax| {
            const old_t = m.target[ax];
            const nt = next_target[ax];
            const dx = cur[ax] - nt;
            m.target[ax] = nt;
            const settle_axis = warps[ax] or w <= 0 or (@abs(dx) < 0.5 and (!m.active or (@abs(vel[ax]) < 4.0 and @abs(nt - old_t) < 0.5)));
            if (settle_axis) {
                m.offset[ax] = 0;
                m.velocity[ax] = 0;
                m.visual[ax] = nt;
            } else {
                m.offset[ax] = dx;
                m.velocity[ax] = vel[ax] + (nt - old_t) * kick;
                m.visual[ax] = cur[ax];
                any_active = true;
            }
        }

        m.t0_ns = now_ns;
        m.active = any_active;
        if (!any_active) m.visual = m.target;
    }

    /// Update `visual` for `now_ns`; returns true while still animating.
    pub fn tick(m: *Spring2D, now_ns: u64, w: f64) bool {
        if (!m.active) {
            m.visual = m.target;
            return false;
        }
        const s = m.sample(now_ns, w);
        const o_mag = std.math.hypot(s.offset[0], s.offset[1]);
        const v_mag = std.math.hypot(s.velocity[0], s.velocity[1]);
        if (w <= 0 or (o_mag < 0.1 and v_mag < 4.0)) {
            m.active = false;
            m.offset = .{ 0, 0 };
            m.velocity = .{ 0, 0 };
            m.visual = m.target;
            return false;
        }
        m.visual = .{ m.target[0] + s.offset[0], m.target[1] + s.offset[1] };
        return true;
    }
};

pub fn snapToPhysical(v: f64, scale: f32) f64 {
    if (scale <= 0) return v;
    const sc: f64 = @floatCast(scale);
    return @round(v * sc) / sc;
}

pub const MarginSplit = struct {
    margin_left: i32,
    margin_top: i32,
    sub_x: f32,
    sub_y: f32,
};

pub fn splitMargin(visual_pos: [2]f64, pad: f32, scale: f32) MarginSplit {
    const px = snapToPhysical(visual_pos[0], scale);
    const py = snapToPhysical(visual_pos[1], scale);
    const fx = px - @as(f64, pad);
    const fy = py - @as(f64, pad);
    const ml: i32 = @intFromFloat(@floor(fx));
    const mt: i32 = @intFromFloat(@floor(fy));
    return .{
        .margin_left = ml,
        .margin_top = mt,
        .sub_x = @floatCast(fx - @as(f64, @floatFromInt(ml))),
        .sub_y = @floatCast(fy - @as(f64, @floatFromInt(mt))),
    };
}

/// Compute output-local snapped logical card rectangle `{ x, y, w, h }` from
/// anchor springs. When `placed_above` is true, `anchor_y` is the fixed bottom
/// edge (`caret_top - caret_gap`) and height grows upward cleanly.
pub fn cardRectFromSprings(
    anchor_x: f64,
    anchor_y: f64,
    vis_w: f64,
    vis_h: f64,
    placed_above: bool,
    scale: f32,
) [4]f32 {
    const cw: f32 = @max(@as(f32, 64), @as(f32, @floatCast(snapToPhysical(vis_w, scale))));
    const ch: f32 = @max(@as(f32, 32), @as(f32, @floatCast(snapToPhysical(vis_h, scale))));
    const cx: f32 = @floatCast(snapToPhysical(anchor_x, scale));
    const ay: f32 = @floatCast(snapToPhysical(anchor_y, scale));
    const cy: f32 = if (placed_above) ay - ch else ay;
    return .{ cx, cy, cw, ch };
}

/// Keep the current layer-shell surface margin stationary while `card` (+ shadow
/// margin `pad`) fits inside it; only shift minimally when `card` leaves bounds.
pub fn fitMarginForCard(
    card: [4]f32,
    cur_margin: [4]i32,
    surf_w: u32,
    surf_h: u32,
    pad: f32,
) [4]i32 {
    const sw: f32 = @floatFromInt(surf_w);
    const sh: f32 = @floatFromInt(surf_h);
    const sx: f32 = @floatFromInt(cur_margin[3]);
    const sy: f32 = @floatFromInt(cur_margin[0]);

    const need_l = card[0] - pad;
    const need_r = card[0] + card[2] + pad;
    const ml: i32 = if (need_l >= sx and need_r <= sx + sw)
        cur_margin[3]
    else if (need_l < sx)
        @intFromFloat(@floor(need_l))
    else
        @intFromFloat(@floor(need_r - sw));

    const need_t = card[1] - pad;
    const need_b = card[1] + card[3] + pad;
    const mt: i32 = if (need_t >= sy and need_b <= sy + sh)
        cur_margin[0]
    else if (need_t < sy)
        @intFromFloat(@floor(need_t))
    else
        @intFromFloat(@floor(need_b - sh));

    return .{ mt, 0, 0, ml };
}

/// Jump immediately on first show, after a hide longer than 300 ms, or when
/// the target output or active client changed. Otherwise animate smoothly.
pub fn shouldWarp(
    shown: bool,
    was_hidden: bool,
    now_ns: u64,
    hidden_since_ns: u64,
    same_output: bool,
    same_window: bool,
) bool {
    if (!shown or !same_output or !same_window) return true;
    if (was_hidden and (now_ns -| hidden_since_ns) > remap_window_ns) return true;
    return false;
}

pub const SurfaceBucket = struct {
    width: u32,
    height: u32,
};

fn alignUp(val: u32, step: u32) u32 {
    if (step == 0) return val;
    return ((val + step - 1) / step) * step;
}

/// Bucket layer-shell dimensions upward with headroom so small candidate width
/// changes never recreate the Vulkan swapchain. Only shrink once animations
/// settle and the surplus spans at least two buckets.
pub fn computeSurfaceBucket(
    need_w: u32,
    need_h: u32,
    cur_w: u32,
    cur_h: u32,
    animating: bool,
) SurfaceBucket {
    const min_w: u32 = 320;
    const min_h: u32 = 144;
    const step_w: u32 = 128;
    const step_h: u32 = 64;

    const ideal_w = @max(min_w, alignUp(need_w + 48, step_w));
    const ideal_h = @max(min_h, alignUp(need_h + 16, step_h));

    const next_w: u32 = if (cur_w == 0 or need_w > cur_w)
        ideal_w
    else if (!animating and cur_w >= ideal_w + step_w * 2)
        ideal_w
    else
        cur_w;

    const next_h: u32 = if (cur_h == 0 or need_h > cur_h)
        ideal_h
    else if (!animating and cur_h >= ideal_h + step_h * 2)
        ideal_h
    else
        cur_h;

    return .{ .width = next_w, .height = next_h };
}

pub const GridDims = struct {
    cols: usize = 1,
    rows: usize = 0,
    page_start: usize = 0,
    page_len: usize = 0,
};

pub const SliceWindow = struct {
    start: usize = 0,
    len: usize = 0,
};

pub const MoveDir = enum { left, right, up, down };

pub const MoveResult = union(enum) {
    moved: usize,
    page_prev,
    page_next,
    none,
};

pub fn computeCollapsedWindow(total: usize, cursor: usize) SliceWindow {
    if (total == 0) return .{};
    const safe = @min(cursor, total - 1);
    const start = (safe / collapsed_max) * collapsed_max;
    return .{
        .start = start,
        .len = @min(collapsed_max, total - start),
    };
}

pub fn computeGridDims(total: usize, cursor: usize) GridDims {
    if (total == 0) return .{ .cols = 1, .rows = 0 };
    if (total <= 9) {
        const cols: usize = if (total <= 3) total else 3;
        const rows = (total + cols - 1) / cols;
        return .{ .cols = cols, .rows = rows, .page_start = 0, .page_len = total };
    }
    const safe = @min(cursor, total - 1);
    const start = (safe / grid_page_cap) * grid_page_cap;
    const plen = @min(grid_page_cap, total - start);
    const cols = grid_max_cols;
    const rows = (plen + cols - 1) / cols;
    return .{ .cols = cols, .rows = rows, .page_start = start, .page_len = plen };
}

pub fn stepGridCursor(total: usize, cursor: usize, cols: usize, dir: MoveDir, has_prev: bool, has_next: bool) MoveResult {
    if (total == 0) return .none;
    const idx = @min(cursor, total - 1);
    const c = @max(@as(usize, 1), cols);
    return switch (dir) {
        .left => if (idx > 0) .{ .moved = idx - 1 } else if (has_prev) .page_prev else .none,
        .right => if (idx + 1 < total) .{ .moved = idx + 1 } else if (has_next) .page_next else .none,
        .up => if (idx >= c) .{ .moved = idx - c } else if (has_prev) .page_prev else .none,
        .down => if (idx + c < total)
            .{ .moved = idx + c }
        else if (idx / c < (total - 1) / c)
            .{ .moved = total - 1 }
        else if (has_next)
            .page_next
        else
            .none,
    };
}

pub fn digitCandidateIndex(total: usize, cursor: usize, digit: u8) ?usize {
    if (digit < 1 or digit > 9 or total == 0) return null;
    const d: usize = digit - 1;
    if (total <= 9) return if (d < total) d else null;
    const dims = computeGridDims(total, cursor);
    const safe = @min(cursor, total - 1);
    const rel = safe - dims.page_start;
    const row = rel / dims.cols;
    const target = dims.page_start + row * dims.cols + d;
    return if (target < total) target else null;
}

pub const PlacementResult = struct {
    x: f32,
    y: f32,
    anchor_x: f32,
    anchor_y: f32,
    placed_above: bool,
};

/// Place a panel of logical size `panel_size` inside `out_size`, below `caret_local`
/// when space permits, flipping above if near the bottom edge, and clamping on all 4 sides.
/// Returns both top-left `(x, y)` and the pinned caret-side anchor `(anchor_x, anchor_y)`.
pub fn placeOnOutput(caret_local: [4]f32, panel_size: [2]f32, out_size: [2]f32) PlacementResult {
    const ch = @max(@as(f32, 0), caret_local[3]);
    const max_x = @max(edge_pad, out_size[0] - panel_size[0] - edge_pad);
    const max_y = @max(edge_pad, out_size[1] - panel_size[1] - edge_pad);
    const vx = std.math.clamp(caret_local[0], edge_pad, max_x);

    const below_y = caret_local[1] + ch + caret_gap;
    const above_y = caret_local[1] - panel_size[1] - caret_gap;
    const placed_above = if (below_y + panel_size[1] <= out_size[1] - edge_pad)
        false
    else if (above_y >= edge_pad)
        true
    else
        (out_size[1] - (caret_local[1] + ch) < caret_local[1]);

    const raw_vy = if (placed_above) above_y else below_y;
    const vy = std.math.clamp(raw_vy, edge_pad, max_y);
    return .{
        .x = vx,
        .y = vy,
        .anchor_x = vx,
        .anchor_y = if (placed_above) vy + panel_size[1] else vy,
        .placed_above = placed_above,
    };
}

pub const Ime = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    output: ?*Output = null,
    drop_timer: timer_mod.Timer = .{},
    /// Turns the blur on a moment after the open animation starts.
    blur_timer: timer_mod.Timer = .{},

    shown: bool = false,
    hidden: bool = true,
    hidden_since_ns: u64 = 0,
    expanded: bool = false,
    placed_above: bool = false,
    grid_cursor: usize = 0,
    last_table_seq: u64 = 0,

    last_active: [32]u8 = @splat(0),
    last_active_len: u8 = 0,

    pos_spring: Spring2D = .{},
    size_spring: Spring2D = .{},
    glide_select: bool = false,
    last_expanded_drawn: bool = false,

    panel_size: [2]f32 = .{ 0, 0 },
    target_pos: [2]f32 = .{ 0, 0 },
    desired_margin: [4]i32 = .{ 0, 0, 0, 0 },
    has_desired_margin: bool = false,
    render_scale: f32 = 1.0,
    cell_w: f32 = 96,
    header_pill_w: f32 = 160,
    show_header: bool = false,
    last_input_i32: [4]i32 = .{ 0, 0, 0, 0 },
    last_input_pill: bool = false,

    last_state_visible: bool = false,
    last_state_expanded: bool = false,

    pub fn init(ime: *Ime, s: *Shell) !void {
        ime.* = .{ .shell = s };
        try ime.drop_timer.init(&s.loop, ime, onDrop);
        try ime.blur_timer.init(&s.loop, ime, onBlurIn);
        s.kimpanel.action_ctx = ime;
        s.kimpanel.action_cb = onAction;
    }

    pub fn deinit(ime: *Ime) void {
        ime.shell.kimpanel.action_ctx = null;
        ime.shell.kimpanel.action_cb = null;
        if (ime.surface) |sf| sf.destroy();
        ime.surface = null;
        ime.drop_timer.deinit(&ime.shell.loop);
        ime.blur_timer.deinit(&ime.shell.loop);
    }

    pub fn forgetOutput(ime: *Ime, o: *Output) void {
        if (ime.output != o) return;
        ime.drop_timer.cancel();
        if (ime.surface) |sf| sf.destroy();
        ime.surface = null;
        ime.output = null;
        ime.shown = false;
        ime.hidden = true;
        ime.expanded = false;
        ime.placed_above = false;
        ime.has_desired_margin = false;
        ime.last_expanded_drawn = false;
        ime.pos_spring = .{};
        ime.size_spring = .{};
        ime.syncGridState(false);
    }

    pub fn cursorMoved(ime: *Ime) void {
        if (ime.hidden or ime.surface == null) return;
        if (!ime.shell.kimpanel.hasVisibleContent()) return;
        ime.show(false);
    }

    pub fn scaleChanged(ime: *Ime) void {
        if (ime.hidden or ime.surface == null) return;
        if (!ime.shell.kimpanel.hasVisibleContent()) return;
        ime.show(false);
    }

    /// Shrink oversized bucketed canvas cleanly after expand->collapse animation finishes.
    pub fn afterFrame(ime: *Ime) void {
        if (ime.hidden) return;
        const s = ime.surface orelse return;
        if (ime.pos_spring.active or ime.size_spring.active or s.waiting or s.dirty) return;
        const need_w: u32 = @intFromFloat(@ceil(ime.panel_size[0] + 2 * margin + 2));
        const need_h: u32 = @intFromFloat(@ceil(ime.panel_size[1] + 2 * margin + 2));
        const bucket = computeSurfaceBucket(need_w, need_h, s.config.width, s.config.height, false);
        if (bucket.width != s.config.width or bucket.height != s.config.height) {
            const card = cardRectFromSprings(
                ime.pos_spring.visual[0],
                ime.pos_spring.visual[1],
                ime.size_spring.visual[0],
                ime.size_spring.visual[1],
                ime.placed_above,
                ime.render_scale,
            );
            const tight_margin = [4]i32{
                @intFromFloat(@floor(card[1] - margin)),
                0,
                0,
                @intFromFloat(@floor(card[0] - margin)),
            };
            // First commit tight margin + card at (margin, margin) inside the
            // large buffer so shrinking width/height on the next step never clips.
            if (!std.mem.eql(i32, &s.config.margin, &tight_margin)) {
                ime.desired_margin = tight_margin;
                ime.has_desired_margin = true;
                s.invalidate();
                return;
            }
            ime.desired_margin = tight_margin;
            ime.has_desired_margin = true;
            var cfg = s.config;
            cfg.width = bucket.width;
            cfg.height = bucket.height;
            s.reconfigure(cfg);
            ime.syncInputRegion(s, .{
                .x = card[0] - @as(f32, @floatFromInt(tight_margin[3])),
                .y = card[1] - @as(f32, @floatFromInt(tight_margin[0])),
                .w = card[2],
                .h = card[3],
            });
        }
    }

    pub fn sync(ime: *Ime) void {
        const k = &ime.shell.kimpanel;
        if (!k.overlay_enabled) {
            ime.hide();
            return;
        }
        const visible = k.hasVisibleContent();
        if (!visible) {
            ime.hide();
            return;
        }

        const was_hidden = ime.hidden;
        if (was_hidden and ime.shell.comp.available) {
            ime.shell.comp.call(.queryCaret, .{});
        }

        const count = k.candidateCount();
        const table_changed = k.table_seq != ime.last_table_seq;
        if (table_changed or k.cursor_changed) {
            ime.last_table_seq = k.table_seq;
            k.cursor_changed = false;
            ime.glide_select = !was_hidden and !table_changed;
            ime.syncGridCursorFromKimpanel();
        } else {
            ime.glide_select = false;
            if (count > 0 and ime.grid_cursor >= count) ime.grid_cursor = count - 1;
        }

        if (!k.hasVisibleLookup() and ime.expanded) {
            ime.expanded = false;
        }
        const mode_changed = !was_hidden and (ime.expanded != ime.last_expanded_drawn);

        ime.show(mode_changed);
        ime.syncGridState(true);
    }

    pub fn hide(ime: *Ime) void {
        const had_expanded = ime.expanded;
        ime.expanded = false;
        ime.syncGridState(false);

        if (ime.hidden) {
            if (had_expanded) ime.shell.kimpanel.releaseBuffers();
            return;
        }
        ime.hidden = true;
        ime.hidden_since_ns = loop.nowNs();
        ime.last_input_i32 = .{ 0, 0, 0, 0 };
        if (ime.surface) |s| {
            s.setInput(&.{});
            if (!ui_mod.animOn()) {
                ime.drop_timer.cancel();
                onDrop(ime);
            } else {
                if (s.canvas != null) ui_mod.motion.popOut(s, tag_root, 0.97);
                ime.drop_timer.after(drop_delay_ms);
            }
        } else {
            ime.shown = false;
            ime.pos_spring = .{};
            ime.size_spring = .{};
            ime.shell.kimpanel.releaseBuffers();
        }
    }

    pub fn describe(ime: *const Ime, w: anytype) void {
        const k = &ime.shell.kimpanel;
        const surf_w: u32 = if (ime.surface) |s| s.width else 0;
        const surf_h: u32 = if (ime.surface) |s| s.height else 0;
        const drv: comp_api.DriverId = @as(comp_api.DriverId, ime.shell.comp.driver);
        w.print(
            "ime overlay={} caret_ipc={} visible={} expanded={} surface={} surf={d}x{d} " ++
                "candidates={d} cursor={d} target={d:.1},{d:.1} size={d:.0}x{d:.0} " ++
                "anim_pos={} anim_size={} owned={} slimmed={}\n",
            .{
                k.overlay_enabled,                  comp_api.imeCaretIpc(drv),
                !ime.hidden,                        ime.expanded,
                ime.surface != null,                surf_w,
                surf_h,                             k.candidateCount(),
                ime.grid_cursor,                    ime.pos_spring.target[0],
                ime.pos_spring.target[1],           ime.panel_size[0],
                ime.panel_size[1],                  ime.pos_spring.active,
                ime.size_spring.active,             k.owned,
                kim_mod.isFcitxConfigSlimmed(null),
            },
        ) catch {};
    }

    pub fn command(ime: *Ime, rest: []const u8, w: anytype) void {
        const eql = std.mem.eql;
        var it = std.mem.tokenizeScalar(u8, rest, ' ');
        const sub = it.next() orelse "state";
        if (eql(u8, sub, "state")) {
            ime.describe(w);
        } else if (eql(u8, sub, "hide")) {
            ime.hide();
            w.writeAll("ok\n") catch {};
        } else if (eql(u8, sub, "toggle-grid") or eql(u8, sub, "toggle")) {
            _ = ime.handleAction("toggle");
            w.writeAll("ok\n") catch {};
        } else if (eql(u8, sub, "indicator")) {
            ime.shell.ime_switch.command(it.rest(), w);
        } else if (eql(u8, sub, "overlay")) {
            const mode = it.next() orelse "state";
            if (eql(u8, mode, "on")) {
                const rep = ime.shell.checkImeOverlayPrereqs();
                if (!rep.canEnableManually()) {
                    w.print("error: missing prerequisite ({s})\n", .{@tagName(rep.issue)}) catch {};
                    return;
                }
                ime.shell.config.setKey("ime", "overlay", "true");
                ime.shell.syncImeOverlay();
            } else if (eql(u8, mode, "off")) {
                ime.shell.config.setKey("ime", "overlay", "false");
                ime.shell.syncImeOverlay();
            } else if (eql(u8, mode, "auto")) {
                if (ime.shell.config.save("ime", "overlay", null)) ime.shell.config.reload();
                ime.shell.syncImeOverlay();
            } else if (!eql(u8, mode, "state")) {
                w.writeAll("error: usage: ime overlay [state|on|off|auto]\n") catch {};
                return;
            }
            const rep = ime.shell.checkImeOverlayPrereqs();
            w.print(
                "ok overlay={} compositor={s} supported={} caret_patch={} issue={s}\n",
                .{
                    ime.shell.kimpanel.overlay_enabled,
                    @tagName(rep.driver),
                    rep.compositor_supported,
                    rep.caret_patch_ready,
                    @tagName(rep.issue),
                },
            ) catch {};
        } else if (eql(u8, sub, "slim")) {
            const ok = kim_mod.writeSlimFcitxConfig(null);
            if (!ok) {
                w.writeAll("error: write fcitx5 config failed\n") catch {};
                return;
            }
            const restart = eql(u8, it.next() orelse "", "--restart");
            const no_rst = proc.env("CALICO_NO_FCITX_RESTART", "");
            if (restart and (no_rst.len == 0 or eql(u8, no_rst, "0"))) {
                const dis = "--disable=" ++ kim_mod.slim_disable_csv;
                _ = proc.launch(&.{ "fcitx5", "-r", "-d", dis });
            }
            w.print("ok slimmed={}\n", .{kim_mod.isFcitxConfigSlimmed(null)}) catch {};
        } else {
            const usage =
                "error: usage: ime [state|hide|toggle-grid|overlay|indicator|slim [--restart]]\n";
            w.writeAll(usage) catch {};
        }
    }

    fn syncGridCursorFromKimpanel(ime: *Ime) void {
        const count = ime.shell.kimpanel.candidateCount();
        if (count == 0) {
            ime.grid_cursor = 0;
            return;
        }
        const c = ime.shell.kimpanel.cursor;
        if (c < 0) {
            ime.grid_cursor = 0;
        } else {
            ime.grid_cursor = @min(@as(usize, @intCast(c)), count - 1);
        }
    }

    fn syncGridState(ime: *Ime, visible: bool) void {
        if (visible == ime.last_state_visible and ime.expanded == ime.last_state_expanded) return;
        ime.last_state_visible = visible;
        ime.last_state_expanded = ime.expanded;
        ime.shell.kimpanel.emitGridState(visible, ime.expanded);
    }

    fn isSameWindow(ime: *const Ime, active: []const u8) bool {
        return ime.last_active_len == active.len and
            std.mem.eql(u8, ime.last_active[0..ime.last_active_len], active);
    }

    fn recordWindow(ime: *Ime, active: []const u8) void {
        const n: u8 = @intCast(@min(active.len, ime.last_active.len));
        @memcpy(ime.last_active[0..n], active[0..n]);
        ime.last_active_len = n;
    }

    fn syncInputRegion(ime: *Ime, s: *Surface, r: Rect) void {
        const k = &ime.shell.kimpanel;
        const detached = theme.ime_shape == .pill and ime.show_header and k.hasVisibleLookup();
        const q = [4]i32{
            @intFromFloat(@floor(r.x)),
            @intFromFloat(@floor(r.y)),
            @intFromFloat(@ceil(r.w)),
            @intFromFloat(@ceil(r.h)),
        };
        if (ime.last_input_pill == detached and std.mem.eql(i32, &ime.last_input_i32, &q)) return;
        ime.last_input_i32 = q;
        ime.last_input_pill = detached;
        if (detached) {
            const lay = skin.computeLayout(r, true, true, headerH(), ime.header_pill_w);
            s.setInput(&.{ lay.hdr_box, lay.body_box });
        } else {
            s.setInput(&.{r});
        }
    }

    fn show(ime: *Ime, mode_toggled: bool) void {
        ime.drop_timer.cancel();
        const now_ns = loop.nowNs();
        const resolved = ime.resolveOutputAndCaret() orelse return;
        const output = resolved.output;
        const out_w = resolved.out_w;
        const out_h = resolved.out_h;
        const out_scale = resolved.scale;
        ime.render_scale = out_scale;

        ime.measure(out_w, out_scale);
        const placed = placeOnOutput(resolved.caret_local, ime.panel_size, .{ out_w, out_h });
        ime.target_pos = .{ placed.x, placed.y };

        const same_output = ime.output == output;
        const active = ime.shell.comp.snapshot.active;
        const same_window = ime.isSameWindow(active);
        const was_hidden = ime.hidden;

        const warp_pos = shouldWarp(
            ime.shown,
            was_hidden,
            now_ns,
            ime.hidden_since_ns,
            same_output,
            same_window,
        );
        // Flipping between below-caret and above-caret warps vertical anchor straight
        // to the caret side so an expanded panel grows away from the cursor rather
        // than dragging across the input line.
        const flipped_side = ime.shown and (ime.placed_above != placed.placed_above);
        const warp_x = warp_pos;
        const warp_y = warp_pos or flipped_side;
        ime.placed_above = placed.placed_above;

        const w = Spring2D.omega(default_settle_ms);
        ime.pos_spring.moveToXY(.{ placed.anchor_x, placed.anchor_y }, now_ns, warp_x, warp_y, w);
        ime.size_spring.moveToXY(.{ ime.panel_size[0], ime.panel_size[1] }, now_ns, warp_pos, warp_pos, w);
        _ = ime.pos_spring.tick(now_ns, w);
        _ = ime.size_spring.tick(now_ns, w);

        ime.shown = true;
        ime.recordWindow(active);

        const cur_card = cardRectFromSprings(
            ime.pos_spring.visual[0],
            ime.pos_spring.visual[1],
            ime.size_spring.visual[0],
            ime.size_spring.visual[1],
            ime.placed_above,
            out_scale,
        );
        const tgt_card = [4]f32{ placed.x, placed.y, ime.panel_size[0], ime.panel_size[1] };

        const env_min_x = @min(cur_card[0], tgt_card[0]) - margin;
        const env_min_y = @min(cur_card[1], tgt_card[1]) - margin;
        const env_max_x = @max(cur_card[0] + cur_card[2], tgt_card[0] + tgt_card[2]) + margin;
        const env_max_y = @max(cur_card[1] + cur_card[3], tgt_card[1] + tgt_card[3]) + margin;

        const need_w: u32 = @intFromFloat(@ceil(env_max_x - env_min_x) + 2);
        const need_h: u32 = @intFromFloat(@ceil(env_max_y - env_min_y) + 2);
        const cur_surf_w: u32 = if (ime.surface != null and same_output) ime.surface.?.config.width else 0;
        const cur_surf_h: u32 = if (ime.surface != null and same_output) ime.surface.?.config.height else 0;
        const bucket = computeSurfaceBucket(need_w, need_h, cur_surf_w, cur_surf_h, ime.size_spring.active or ime.pos_spring.active);

        const env_margin = [4]i32{
            @intFromFloat(@floor(env_min_y)),
            0,
            0,
            @intFromFloat(@floor(env_min_x)),
        };

        if (ime.surface == null or !same_output) {
            if (ime.surface) |old| old.destroy();
            ime.last_input_i32 = .{ 0, 0, 0, 0 };
            ime.desired_margin = env_margin;
            ime.has_desired_margin = true;
            ime.surface = Surface.create(ime.shell, output, .{
                .namespace = namespace,
                .layer = .overlay,
                .anchor = surface_mod.anchor_top | surface_mod.anchor_left,
                .width = bucket.width,
                .height = bucket.height,
                .exclusive = -1,
                .margin = env_margin,
                .keyboard = .none,
            }, .{
                .context = ime,
                .build = build,
                .event = event,
            }) catch null;
            ime.output = output;
            const s = ime.surface orelse return;
            ime.syncInputRegion(s, .{
                .x = cur_card[0] - @as(f32, @floatFromInt(env_margin[3])),
                .y = cur_card[1] - @as(f32, @floatFromInt(env_margin[0])),
                .w = cur_card[2],
                .h = cur_card[3],
            });
            ime.hidden = false;
            animateOpen(s, true);
            return;
        }

        const s = ime.surface.?;
        const sx: f32 = @floatFromInt(s.config.margin[3]);
        const sy: f32 = @floatFromInt(s.config.margin[0]);
        const sw: f32 = @floatFromInt(s.config.width);
        const sh_f: f32 = @floatFromInt(s.config.height);
        const env_fits_surface = env_min_x >= sx and env_min_y >= sy and env_max_x <= sx + sw and env_max_y <= sy + sh_f;

        if (!env_fits_surface or bucket.width != s.config.width or bucket.height != s.config.height) {
            ime.desired_margin = env_margin;
            ime.has_desired_margin = true;
        }

        const size_grew = bucket.width != s.config.width or bucket.height != s.config.height;
        if (size_grew) {
            // Keep existing surface margin while waiting for configure + new buffer
            // so Hyprland does not shift the old frame before the resized buffer draws.
            var cfg = s.config;
            cfg.width = bucket.width;
            cfg.height = bucket.height;
            s.reconfigure(cfg);
        }

        const ref_margin = if (ime.has_desired_margin) ime.desired_margin else s.config.margin;
        const cur_glass: Rect = .{
            .x = cur_card[0] - @as(f32, @floatFromInt(ref_margin[3])),
            .y = cur_card[1] - @as(f32, @floatFromInt(ref_margin[0])),
            .w = cur_card[2],
            .h = cur_card[3],
        };

        if (was_hidden) {
            ime.hidden = false;
            ime.syncInputRegion(s, cur_glass);
            animateOpen(s, warp_pos);
        } else if (mode_toggled) {
            ime.syncInputRegion(s, cur_glass);
            ui_mod.motion.fadeIn(s, tag_content, 0.45);
        }
        s.invalidate();
        // The blur region would show at full strength on the first frame,
        // while the panel is still transparent: a hard blurred box before the
        // fade. Hold the blur until the panel is mostly in.
        if (was_hidden and ui_mod.animOn()) {
            s.blur_muted = true;
            ime.blur_timer.after(blur_in_delay_ms);
        }
    }

    fn animateOpen(s: *Surface, with_scale: bool) void {
        if (with_scale) {
            ui_mod.motion.popIn(s, tag_root, 0.97);
        } else {
            ui_mod.motion.fadeIn(s, tag_root, 0);
        }
    }

    fn measure(ime: *Ime, out_w: f32, scale: f32) void {
        const sh = ime.shell;
        const k = &sh.kimpanel;
        const t = &sh.text;
        const sc = @max(@as(f32, 1.0), scale);
        const count = k.candidateCount();

        const preedit = if (k.show_preedit) k.preeditText() else "";
        const aux = if (k.show_aux) k.auxText() else "";
        const has_header = preedit.len > 0 or aux.len > 0 or ime.expanded;
        ime.show_header = has_header;

        var header_need_w: f32 = 0;
        if (preedit.len > 0) {
            header_need_w += @min(sz(420), t.width(preedit, preeditFont(), .medium, sc));
        }
        if (aux.len > 0) {
            if (preedit.len > 0) header_need_w += sz(10);
            header_need_w += @min(sz(220), t.width(aux, auxFont(), .regular, sc));
        }
        if (has_header) header_need_w += sz(100); // paging + Tab toggle pill

        const px = skin.padX();
        const py = skin.padY();
        const ig = itemGap();
        const detached_pill = theme.ime_shape == .pill and has_header and count > 0;
        const max_panel_w = @max(@as(f32, 320), out_w - 2 * edge_pad);
        ime.header_pill_w = @min(max_panel_w, @max(sz(144), header_need_w + sz(26)));

        if (ime.expanded and count > 0) {
            const dims = computeGridDims(count, ime.grid_cursor);
            var max_cw: f32 = sz(44);
            const end = dims.page_start + dims.page_len;
            for (dims.page_start..end) |i| {
                const w = t.width(k.candidateText(i), candFont(), .regular, sc);
                if (w > max_cw) max_cw = w;
            }
            const raw_cell_w = std.math.clamp(max_cw + sz(38), sz(86), sz(172));
            const cols_f: f32 = @floatFromInt(dims.cols);
            const gaps_w: f32 = @as(f32, @floatFromInt(dims.cols - 1)) * ig;
            const avail_cell = @max(@as(f32, 64), (max_panel_w - 2 * px - gaps_w) / cols_f);
            ime.cell_w = @min(raw_cell_w, avail_cell);

            const grid_w = cols_f * ime.cell_w + gaps_w;
            const rows_f: f32 = @floatFromInt(@max(@as(usize, 1), dims.rows));
            const row_gaps = @as(f32, @floatFromInt(@max(@as(usize, 1), dims.rows) - 1)) * ig;
            const grid_h = rows_f * cellH() + row_gaps;

            const min_w: f32 = if (dims.cols <= 3) sz(292) else sz(420);
            const need_w = @max(header_need_w, grid_w) + 2 * px;
            ime.panel_size[0] = @min(max_panel_w, @max(min_w, need_w));
            ime.panel_size[1] = if (detached_pill)
                skin.pillHdrH() + skin.pillGap() + 2 * py + grid_h
            else
                2 * py + headerH() + skin.headerGap(true) + grid_h;
            return;
        }

        // Collapsed single-row bar.
        const win = computeCollapsedWindow(count, ime.grid_cursor);
        var row_w: f32 = 0;
        if (win.len > 0) {
            for (0..win.len) |slot| {
                const idx = win.start + slot;
                const tw = std.math.clamp(
                    t.width(k.candidateText(idx), candFont(), .regular, sc),
                    sz(18),
                    sz(200),
                );
                const badge_w: f32 = if (idx >= 9) sz(24) else sz(18);
                const iw = badge_w + sz(5) + tw + sz(14);
                row_w += iw;
                if (slot + 1 < win.len) row_w += ig;
            }
            if (!has_header) {
                row_w += sz(94); // inline controls (< > Tab) when header omitted
            }
        }
        const need_w = @max(header_need_w, row_w) + 2 * px;
        ime.panel_size[0] = @min(max_panel_w, @max(sz(140), need_w));
        var h: f32 = 2 * py;
        if (detached_pill) {
            h = skin.pillHdrH() + skin.pillGap() + 2 * py + itemH();
        } else {
            if (has_header) h += headerH() + skin.headerGap(win.len > 0);
            if (win.len > 0) h += itemH();
        }
        ime.panel_size[1] = @max(sz(42), h);
    }

    const Placement = struct {
        output: *Output,
        out_w: f32,
        out_h: f32,
        scale: f32,
        caret_local: [4]f32,
    };

    fn resolveOutputAndCaret(ime: *Ime) ?Placement {
        const sh = ime.shell;
        const k = &sh.kimpanel;
        const pt = resolveCaretPoint(sh.comp.ime_cursor, k.spot, sh.comp.snapshot.activeClient());
        const o = (if (pt) |p| outputForPoint(sh, p[0], p[1]) else pickFallbackOutput(sh)) orelse
            return null;
        const box = outputLogicalBox(sh, o);
        return .{
            .output = o,
            .out_w = box.w,
            .out_h = box.h,
            .scale = box.scale,
            .caret_local = if (pt) |p|
                .{ p[0] - box.x, p[1] - box.y, p[2], p[3] }
            else
                .{ box.w * 0.4, box.h * 0.72, 0, 0 },
        };
    }

    /// Resolve the global logical caret or window-fallback anchor box.
    /// Zero-sized clients indicate drivers without window geometry and are ignored
    /// so placement falls back to the focused output rather than corner (0, 0).
    pub fn resolveCaretPoint(
        hc: comp_api.ImeCursor,
        spot: kim_mod.SpotRect,
        active: ?comp_api.Client,
    ) ?[4]f32 {
        const sized_client: ?comp_api.Client = if (active) |cl|
            if (cl.size[0] > 0 and cl.size[1] > 0) cl else null
        else
            null;
        if (hc.valid and hc.exact) return .{
            @floatFromInt(hc.x), @floatFromInt(hc.y), @floatFromInt(hc.w), @floatFromInt(hc.h),
        };
        if (spot.valid and !spot.relative) return .{
            @floatFromInt(spot.x), @floatFromInt(spot.y), @floatFromInt(spot.w), @floatFromInt(spot.h),
        };
        if (spot.valid and sized_client != null) {
            const cl = sized_client.?;
            return .{
                @floatFromInt(cl.at[0] + spot.x),
                @floatFromInt(cl.at[1] + spot.y),
                @floatFromInt(spot.w),
                @floatFromInt(spot.h),
            };
        }
        if (spot.valid and hc.valid) return .{
            @floatFromInt(hc.x + spot.x),
            @floatFromInt(hc.y + spot.y),
            @floatFromInt(spot.w),
            @floatFromInt(spot.h),
        };
        if (hc.valid) return .{
            @floatFromInt(hc.x + 24),
            @floatFromInt(hc.y + @max(@as(i32, 0), hc.h - 56)),
            0,
            0,
        };
        if (sized_client) |cl|
            return .{
                @floatFromInt(cl.at[0] + 24),
                @floatFromInt(cl.at[1] + @max(@as(i64, 0), cl.size[1] - 56)),
                0,
                0,
            };
        return null;
    }

    pub fn handleAction(ime: *Ime, action: []const u8) bool {
        const k = &ime.shell.kimpanel;
        const eql = std.mem.eql;
        const n = k.candidateCount();
        const visible_lookup = k.hasVisibleLookup();

        if (eql(u8, action, "collapse")) {
            if (!ime.expanded) return false;
            ime.expanded = false;
            ime.glide_select = false;
            ime.syncGridCursorFromKimpanel();
            ime.sync();
            return true;
        }

        if (!visible_lookup) return false;

        if (eql(u8, action, "toggle")) {
            ime.expanded = !ime.expanded;
            ime.glide_select = false;
            if (!ime.expanded) ime.syncGridCursorFromKimpanel();
            ime.sync();
            return true;
        } else if (eql(u8, action, "expand")) {
            if (!ime.expanded) {
                ime.expanded = true;
                ime.glide_select = false;
                ime.sync();
            }
            return true;
        }

        if (!ime.expanded) return false;

        if (std.meta.stringToEnum(MoveDir, action)) |dir| {
            const dims = computeGridDims(n, ime.grid_cursor);
            switch (stepGridCursor(n, ime.grid_cursor, dims.cols, dir, k.has_prev, k.has_next)) {
                .moved => |next_idx| {
                    const prev_page = dims.page_start;
                    const next_dims = computeGridDims(n, next_idx);
                    ime.grid_cursor = next_idx;
                    if (next_dims.page_start != prev_page) {
                        ime.glide_select = false;
                        ime.show(false);
                    } else if (ime.surface) |s| {
                        ime.glide_select = true;
                        s.invalidate();
                    }
                },
                .page_prev => k.pageUp(),
                .page_next => k.pageDown(),
                .none => {},
            }
            return true;
        } else if (eql(u8, action, "commit")) {
            const idx = @min(ime.grid_cursor, n - 1);
            ime.expanded = false;
            ime.syncGridState(!ime.hidden);
            k.selectCandidate(idx);
            return true;
        } else if (eql(u8, action, "page_up")) {
            if (k.has_prev) k.pageUp();
            return true;
        } else if (eql(u8, action, "page_down")) {
            if (k.has_next) k.pageDown();
            return true;
        } else if (std.mem.startsWith(u8, action, "digit:")) {
            const digit = std.fmt.parseInt(u8, action["digit:".len..], 10) catch return true;
            if (digitCandidateIndex(n, ime.grid_cursor, digit)) |target| {
                ime.expanded = false;
                ime.syncGridState(!ime.hidden);
                k.selectCandidate(target);
            }
            return true;
        }

        return false;
    }
};

fn imeOf(context: *anyopaque) *Ime {
    return @ptrCast(@alignCast(context));
}

fn onAction(context: *anyopaque, action: []const u8) bool {
    return imeOf(context).handleAction(action);
}

fn onBlurIn(context: *anyopaque) void {
    const ime = imeOf(context);
    if (ime.hidden) return;
    const s = ime.surface orelse return;
    s.invalidate();
}

fn onDrop(context: *anyopaque) void {
    const ime = imeOf(context);
    if (!ime.hidden) return;
    if (ime.surface) |s| s.destroy();
    ime.surface = null;
    ime.output = null;
    ime.shown = false;
    ime.placed_above = false;
    ime.has_desired_margin = false;
    ime.last_expanded_drawn = false;
    ime.pos_spring = .{};
    ime.size_spring = .{};
    ime.last_active_len = 0;
    ime.shell.kimpanel.releaseBuffers();
}

fn outputLogicalBox(sh: *const Shell, o: *const Output) struct { x: f32, y: f32, w: f32, h: f32, scale: f32 } {
    if (sh.comp.snapshot.monitor(o.nameText())) |m| {
        const size = m.logicalSize();
        return .{
            .x = @floatFromInt(m.x),
            .y = @floatFromInt(m.y),
            .w = size[0],
            .h = size[1],
            .scale = m.scaleFactor(),
        };
    }
    return .{ .x = 0, .y = 0, .w = 1920, .h = 1080, .scale = @floatFromInt(@max(1, o.scale)) };
}

fn outputForPoint(sh: *Shell, gx: f32, gy: f32) ?*Output {
    for (sh.comp.snapshot.monitors) |m| {
        const mx: f32 = @floatFromInt(m.x);
        const my: f32 = @floatFromInt(m.y);
        const mw, const mh = m.logicalSize();
        if (gx >= mx and gx < mx + mw and gy >= my and gy < my + mh) {
            for (&sh.outputs) |*o| if (o.used and !sh.excluded(o) and std.mem.eql(u8, o.nameText(), m.name)) return o;
        }
    }
    return pickFallbackOutput(sh);
}

fn pickFallbackOutput(sh: *Shell) ?*Output {
    if (sh.focusedOutput()) |o| return o;
    for (&sh.outputs) |*o| if (o.used and !sh.excluded(o)) return o;
    return null;
}

fn build(context: *anyopaque, ui: *Ui) void {
    const ime = imeOf(context);
    const k = &ime.shell.kimpanel;
    const scale = if (ui.scale > 0) ui.scale else ime.render_scale;
    const w = Spring2D.omega(default_settle_ms);
    const pos_anim = ime.pos_spring.tick(ui.now_ns, w);
    const size_anim = ime.size_spring.tick(ui.now_ns, w);
    const moving = pos_anim or size_anim;

    const card = cardRectFromSprings(
        ime.pos_spring.visual[0],
        ime.pos_spring.visual[1],
        ime.size_spring.visual[0],
        ime.size_spring.visual[1],
        ime.placed_above,
        scale,
    );

    var surf_x: f32 = 0;
    var surf_y: f32 = 0;
    if (ime.surface) |s| {
        const base_margin = if (ime.has_desired_margin) ime.desired_margin else s.config.margin;
        const next_margin = fitMarginForCard(card, base_margin, s.config.width, s.config.height, margin);
        ime.desired_margin = next_margin;
        ime.has_desired_margin = true;
        if (!std.mem.eql(i32, &s.config.margin, &next_margin)) {
            // Defer wl_surface_commit so margin latches atomically with Surface.draw().
            s.setMargin(next_margin, false);
        }
        surf_x = @floatFromInt(next_margin[3]);
        surf_y = @floatFromInt(next_margin[0]);
    }

    const panel: Rect = .{
        .x = card[0] - surf_x,
        .y = card[1] - surf_y,
        .w = card[2],
        .h = card[3],
    };

    if (ime.surface) |s| {
        if (!ime.hidden) ime.syncInputRegion(s, panel);
    }

    const has_lookup = k.hasVisibleLookup();
    const lay = skin.computeLayout(
        panel,
        ime.show_header,
        has_lookup,
        headerH(),
        ime.header_pill_w,
    );
    ui.push(tag_root, .{});
    skin.drawChrome(ui, panel, lay, ime.expanded);

    const clip_r = ui_mod.insetXY(panel, 1, 1);
    ui.push(tag_clip, .{ .clip = .{ .rect = clip_r } });
    ui.push(tag_content, .{});

    if (ime.show_header) {
        buildHeader(ime, ui, lay.hdr_inner);
        skin.drawHeaderSep(ui, panel, lay);
    }

    if (has_lookup) {
        const glide_sel = ime.glide_select and !moving and (ime.last_expanded_drawn == ime.expanded);
        if (ime.expanded) {
            buildGrid(ime, ui, lay.body_inner, glide_sel);
        } else {
            const row_r: Rect = .{
                .x = lay.body_inner.x,
                .y = lay.body_inner.y,
                .w = lay.body_inner.w,
                .h = itemH(),
            };
            buildCollapsedRow(ime, ui, row_r, !ime.show_header, glide_sel);
        }
    }

    ime.last_expanded_drawn = ime.expanded;
    ime.glide_select = false;
    if (moving) ui.retry = true;

    ui.pop(); // tag_content
    ui.pop(); // tag_clip
    ui.pop(); // tag_root
}

fn buildControls(ime: *Ime, ui: *Ui, right_edge: f32, y: f32, h: f32) f32 {
    const k = &ime.shell.kimpanel;
    const count = k.candidateCount();
    const btn_h: f32 = sz(22);
    const btn_y = y + (h - btn_h) / 2;
    var rx = right_edge;
    const ico = sz(12);

    if (count > 0) {
        const pill_w: f32 = if (ime.expanded) sz(40) else sz(44);
        rx -= pill_w;
        const pill_r: Rect = .{ .x = rx, .y = btn_y, .w = pill_w, .h = btn_h };
        const hovered = ui.hover == id_expand;
        const fill = if (ime.expanded)
            theme.alpha(theme.accent, if (hovered) 0.34 else 0.24)
        else if (hovered)
            theme.hover
        else
            theme.card;
        const ctl_r = skin.controlRadius(btn_h);
        const edge = if (ime.expanded) theme.alpha(theme.accent, 0.55) else theme.outline;
        ui.boxEdge(id_expand | 0x8000_0000, pill_r, ctl_r, fill, edge);
        const icon_col = if (ime.expanded) theme.accent else theme.text_secondary;
        ui.icon(.{
            .x = pill_r.x + sz(6),
            .y = pill_r.y + (btn_h - ico) / 2,
            .w = ico,
            .h = ico,
        }, .grid, icon_col);
        if (ime.expanded) {
            const chev = sz(11);
            ui.icon(.{
                .x = pill_r.x + sz(22),
                .y = pill_r.y + (btn_h - chev) / 2,
                .w = chev,
                .h = chev,
            }, .chevron_up, theme.accent);
        } else {
            const label = if (count > collapsed_max)
                ui.fmt("+{d}", .{count - collapsed_max})
            else
                "Tab";
            ui.label(
                .{ .x = pill_r.x + sz(20), .y = pill_r.y, .w = pill_w - sz(23), .h = btn_h },
                label,
                10.5 * theme.ime_scale,
                theme.text_secondary,
                .medium,
                .center,
            );
        }
        ui.hit(pill_r, id_expand);
        rx -= sz(4);
    }

    const ctl_r = skin.controlRadius(btn_h);
    const ch_w: f32 = sz(18);
    rx -= ch_w;
    const next_r: Rect = .{ .x = rx, .y = btn_y, .w = ch_w, .h = btn_h };
    if (k.has_next) {
        _ = ui.button(id_next, next_r, ctl_r);
    }
    const next_col = if (k.has_next)
        theme.text_primary
    else
        theme.alpha(theme.text_tertiary, 0.45);
    ui.icon(ui_mod.centered(next_r, ico, ico), .chevron_right, next_col);

    rx -= ch_w + sz(2);
    const prev_r: Rect = .{ .x = rx, .y = btn_y, .w = ch_w, .h = btn_h };
    if (k.has_prev) {
        _ = ui.button(id_prev, prev_r, ctl_r);
    }
    const prev_col = if (k.has_prev)
        theme.text_primary
    else
        theme.alpha(theme.text_tertiary, 0.45);
    ui.icon(ui_mod.centered(prev_r, ico, ico), .chevron_left, prev_col);

    return rx - sz(6);
}

fn buildHeader(ime: *Ime, ui: *Ui, r: Rect) void {
    const k = &ime.shell.kimpanel;
    const text_end_x = buildControls(ime, ui, r.x + r.w, r.y, r.h);
    const text_max_w = @max(@as(f32, 0), text_end_x - r.x);

    const preedit = if (k.show_preedit) k.preeditText() else "";
    const aux = if (k.show_aux) k.auxText() else "";
    const pf = preeditFont();
    const af = auxFont();

    var x = r.x + 2;
    if (preedit.len > 0 and text_max_w > 16) {
        const pw = @min(text_max_w, ui.textWidth(preedit, pf, .medium));
        ui.fitted(
            .{ .x = x, .y = r.y, .w = pw + 2, .h = r.h },
            preedit,
            pf,
            theme.text_primary,
            .medium,
            .start,
        );
        if (k.preedit_caret >= 0) {
            const caret_bytes: usize = @min(preedit.len, @as(usize, @intCast(k.preedit_caret)));
            const cx = x + @min(pw, ui.textWidth(preedit[0..caret_bytes], pf, .medium));
            const cr: Rect = .{
                .x = ui.snap(cx),
                .y = r.y + sz(5),
                .w = 1.5,
                .h = r.h - sz(10),
            };
            ui.box(0, cr, 0.75, theme.accent);
        }
        x += pw + sz(10);
    }

    const rem_w = @max(@as(f32, 0), text_end_x - x);
    if (aux.len > 0 and rem_w > 16) {
        ui.fitted(
            .{ .x = x, .y = r.y, .w = rem_w, .h = r.h },
            aux,
            af,
            theme.text_secondary,
            .regular,
            .start,
        );
    } else if (preedit.len == 0 and aux.len == 0 and ime.expanded and rem_w > 32) {
        const dims = computeGridDims(k.candidateCount(), ime.grid_cursor);
        ui.fitted(
            .{ .x = x, .y = r.y, .w = rem_w, .h = r.h },
            i18n.fmt(ui, "surfaces.ime.hint", .{dims.page_len}),
            af,
            theme.text_secondary,
            .regular,
            .start,
        );
    }
}

fn drawSelectionPill(ui: *Ui, r: Rect, glide: bool) void {
    skin.drawSelection(ui, tag_select, r, glide);
}

fn buildCollapsedRow(
    ime: *Ime,
    ui: *Ui,
    r: Rect,
    inline_controls: bool,
    glide_sel: bool,
) void {
    const k = &ime.shell.kimpanel;
    const win = computeCollapsedWindow(k.candidateCount(), ime.grid_cursor);
    const limit_x = if (inline_controls)
        buildControls(ime, ui, r.x + r.w, r.y, r.h)
    else
        r.x + r.w;
    const ig = itemGap();
    const cf = candFont();

    var rects: [collapsed_max]Rect = undefined;
    var n_drawn: usize = 0;
    var x = r.x;
    for (0..win.len) |slot| {
        const idx = win.start + slot;
        const word = k.candidateText(idx);
        const tw = std.math.clamp(ui.textWidth(word, cf, .regular), sz(18), sz(200));
        const badge_w: f32 = if (idx >= 9) sz(24) else sz(18);
        const iw = badge_w + sz(5) + tw + sz(14);
        if (x + iw > limit_x + 1) break;
        rects[slot] = .{ .x = ui.snap(x), .y = r.y, .w = ui.snap(iw), .h = r.h };
        n_drawn += 1;
        x += iw + ig;
    }

    // Pass 1: sliding selection highlight under badges/labels.
    for (0..n_drawn) |slot| {
        const idx = win.start + slot;
        const ir = rects[slot];
        const id = id_cand_base + @as(u32, @intCast(idx));
        const selected = idx == ime.grid_cursor;
        if (selected) {
            drawSelectionPill(ui, ir, glide_sel);
        } else {
            const bg = if (ui.hover == id) theme.hover else theme.hover_off;
            ui.box(id | 0x8000_0000, ir, skin.itemRadius(ir.h), bg);
        }
    }

    // Pass 2: badges, text, and hit areas.
    for (0..n_drawn) |slot| {
        const idx = win.start + slot;
        const ir = rects[slot];
        const txt = k.candidateText(idx);
        drawCandidateContent(ui, ir, idx, idx + 1, txt, idx == ime.grid_cursor, true);
    }
}

fn buildGrid(ime: *Ime, ui: *Ui, r: Rect, glide_sel: bool) void {
    const k = &ime.shell.kimpanel;
    const total = k.candidateCount();
    const dims = computeGridDims(total, ime.grid_cursor);
    const active_row = if (total > 9)
        (@min(ime.grid_cursor, total - 1) - dims.page_start) / dims.cols
    else
        0;
    const ig = itemGap();
    const ch = cellH();

    // Pass 1: backgrounds + gliding selection box.
    for (0..dims.page_len) |offset| {
        const idx = dims.page_start + offset;
        const row = offset / dims.cols;
        const col = offset % dims.cols;
        const cx = r.x + @as(f32, @floatFromInt(col)) * (ime.cell_w + ig);
        const cy = r.y + @as(f32, @floatFromInt(row)) * (ch + ig);
        const cell_r: Rect = .{
            .x = ui.snap(cx),
            .y = ui.snap(cy),
            .w = ui.snap(ime.cell_w),
            .h = ch,
        };
        const id = id_cand_base + @as(u32, @intCast(idx));
        if (idx == ime.grid_cursor) {
            drawSelectionPill(ui, cell_r, glide_sel);
        } else {
            const bg = if (ui.hover == id) theme.hover else theme.hover_off;
            ui.box(id | 0x8000_0000, cell_r, skin.itemRadius(cell_r.h), bg);
        }
    }

    // Pass 2: badges, candidate words, and hit regions.
    for (0..dims.page_len) |offset| {
        const idx = dims.page_start + offset;
        const row = offset / dims.cols;
        const col = offset % dims.cols;
        const cx = r.x + @as(f32, @floatFromInt(col)) * (ime.cell_w + ig);
        const cy = r.y + @as(f32, @floatFromInt(row)) * (ch + ig);
        const cell_r: Rect = .{
            .x = ui.snap(cx),
            .y = ui.snap(cy),
            .w = ui.snap(ime.cell_w),
            .h = ch,
        };
        const key_active = total <= 9 or row == active_row;
        const badge_num = if (total <= 9) idx + 1 else col + 1;
        const sel = idx == ime.grid_cursor;
        drawCandidateContent(ui, cell_r, idx, badge_num, k.candidateText(idx), sel, key_active);
    }
}

fn drawCandidateContent(
    ui: *Ui,
    r: Rect,
    idx: usize,
    badge_num: usize,
    word: []const u8,
    selected: bool,
    key_active: bool,
) void {
    const id = id_cand_base + @as(u32, @intCast(idx));
    const badge_h = sz(18);
    const badge_w: f32 = if (badge_num >= 10) sz(24) else badge_h;
    const badge_r: Rect = .{
        .x = r.x + sz(6),
        .y = r.y + (r.h - badge_h) / 2,
        .w = badge_w,
        .h = badge_h,
    };
    const badge_fg = if (selected)
        theme.on_accent
    else if (key_active)
        theme.text_secondary
    else
        theme.alpha(theme.text_tertiary, 0.65);

    skin.drawBadge(ui, badge_r, selected, key_active);
    const num_s = ui.fmt("{d}", .{badge_num});
    ui.label(badge_r, num_s, badgeFont(), badge_fg, if (selected) .bold else .medium, .center);

    const tx = badge_r.x + badge_r.w + sz(6);
    const tw = @max(@as(f32, 0), r.x + r.w - sz(6) - tx);
    ui.fitted(
        .{ .x = tx, .y = r.y, .w = tw, .h = r.h },
        word,
        candFont(),
        theme.text_primary,
        if (selected) .medium else .regular,
        .start,
    );
    ui.hit(r, id);
}

fn event(context: *anyopaque, _: *Surface, ev: surface_mod.Event) void {
    const ime = imeOf(context);
    const k = &ime.shell.kimpanel;
    switch (ev) {
        .release => |rel| {
            if (rel.button != .left) return;
            if (rel.id == id_expand) {
                _ = ime.handleAction("toggle");
            } else if (rel.id == id_prev) {
                if (k.has_prev) k.pageUp();
            } else if (rel.id == id_next) {
                if (k.has_next) k.pageDown();
            } else if (rel.id >= id_cand_base) {
                const idx: usize = rel.id - id_cand_base;
                if (idx < k.candidateCount()) {
                    ime.expanded = false;
                    ime.syncGridState(!ime.hidden);
                    k.selectCandidate(idx);
                }
            }
        },
        .scroll => |sc| {
            if (sc.dy < 0) {
                if (k.has_prev) k.pageUp();
            } else if (sc.dy > 0) {
                if (k.has_next) k.pageDown();
            }
        },
        .closed => {
            ime.drop_timer.cancel();
            if (ime.surface) |s| s.destroy();
            ime.surface = null;
            ime.output = null;
            ime.shown = false;
            ime.hidden = true;
            ime.expanded = false;
            ime.placed_above = false;
            ime.has_desired_margin = false;
            ime.last_expanded_drawn = false;
            ime.pos_spring = .{};
            ime.size_spring = .{};
            ime.syncGridState(false);
        },
        else => {},
    }
}

test "grid geometry covers 3x3 and 5x9 layouts" {
    const d1 = computeGridDims(1, 0);
    try std.testing.expectEqual(@as(usize, 1), d1.cols);
    try std.testing.expectEqual(@as(usize, 1), d1.rows);

    const d9 = computeGridDims(9, 4);
    try std.testing.expectEqual(@as(usize, 3), d9.cols);
    try std.testing.expectEqual(@as(usize, 3), d9.rows);
    try std.testing.expectEqual(@as(usize, 9), d9.page_len);

    const d45 = computeGridDims(45, 22);
    try std.testing.expectEqual(@as(usize, 9), d45.cols);
    try std.testing.expectEqual(@as(usize, 5), d45.rows);
    try std.testing.expectEqual(@as(usize, 0), d45.page_start);
    try std.testing.expectEqual(@as(usize, 45), d45.page_len);

    const w0 = computeCollapsedWindow(45, 0);
    try std.testing.expectEqual(@as(usize, 0), w0.start);
    try std.testing.expectEqual(@as(usize, 7), w0.len);

    const w1 = computeCollapsedWindow(45, 8);
    try std.testing.expectEqual(@as(usize, 7), w1.start);
    try std.testing.expectEqual(@as(usize, 7), w1.len);
}

test "grid 2D arrow navigation and digit selection" {
    try std.testing.expectEqual(MoveResult{ .moved = 3 }, stepGridCursor(7, 0, 3, .down, false, true));
    try std.testing.expectEqual(MoveResult{ .moved = 6 }, stepGridCursor(7, 4, 3, .down, false, true));
    try std.testing.expectEqual(MoveResult.page_next, stepGridCursor(7, 6, 3, .down, false, true));
    try std.testing.expectEqual(MoveResult.page_prev, stepGridCursor(7, 0, 3, .up, true, true));
    try std.testing.expectEqual(MoveResult{ .moved = 1 }, stepGridCursor(7, 4, 3, .up, true, true));

    try std.testing.expectEqual(@as(?usize, 6), digitCandidateIndex(7, 2, 7));
    try std.testing.expectEqual(@as(?usize, null), digitCandidateIndex(7, 2, 8));
    try std.testing.expectEqual(@as(?usize, 10), digitCandidateIndex(45, 13, 2));
    try std.testing.expectEqual(@as(?usize, 44), digitCandidateIndex(45, 38, 9));
}

test "screen-edge placement flips above caret and clamps all edges" {
    const p1 = placeOnOutput(.{ 300, 200, 2, 20 }, .{ 320, 44 }, .{ 1920, 1080 });
    try std.testing.expectEqual(@as(f32, 300), p1.x);
    try std.testing.expectEqual(@as(f32, 226), p1.y);
    try std.testing.expect(!p1.placed_above);
    try std.testing.expectEqual(@as(f32, 226), p1.anchor_y);

    const p2 = placeOnOutput(.{ 300, 1040, 2, 20 }, .{ 320, 44 }, .{ 1920, 1080 });
    try std.testing.expectEqual(@as(f32, 300), p2.x);
    try std.testing.expectEqual(@as(f32, 990), p2.y);
    try std.testing.expect(p2.placed_above);
    try std.testing.expectEqual(@as(f32, 1034), p2.anchor_y);

    const p3 = placeOnOutput(.{ 1820, 400, 2, 20 }, .{ 320, 220 }, .{ 1920, 1080 });
    try std.testing.expectEqual(@as(f32, 1592), p3.x);
    try std.testing.expectEqual(@as(f32, 426), p3.y);
    try std.testing.expect(!p3.placed_above);
}

test "upward growth pins bottom vertex and flip warps Y to caret top" {
    const caret = [4]f32{ 300, 960, 2, 20 };
    const out = [2]f32{ 1707, 1067 };
    const collapsed = placeOnOutput(caret, .{ 320, 46 }, out);
    try std.testing.expect(!collapsed.placed_above);
    try std.testing.expectEqual(@as(f32, 986), collapsed.anchor_y);

    // Expanding at bottom flips above caret and anchors bottom at caret_top - caret_gap = 954.
    const expanded = placeOnOutput(caret, .{ 750, 240 }, out);
    try std.testing.expect(expanded.placed_above);
    try std.testing.expectEqual(@as(f32, 300), expanded.anchor_x);
    try std.testing.expectEqual(@as(f32, 954), expanded.anchor_y);
    try std.testing.expectEqual(@as(f32, 714), expanded.y);

    const w = Spring2D.omega(default_settle_ms);
    var pos: Spring2D = .{};
    var size: Spring2D = .{};
    const t0: u64 = 1_000_000_000;
    pos.moveToXY(.{ collapsed.anchor_x, collapsed.anchor_y }, t0, true, true, w);
    size.moveToXY(.{ 320, 46 }, t0, true, true, w);

    // Flipping below->above warps Y to 954 while growing height 46->240 upward.
    pos.moveToXY(.{ expanded.anchor_x, expanded.anchor_y }, t0, false, true, w);
    size.moveToXY(.{ 750, 240 }, t0, false, false, w);
    try std.testing.expectEqual(@as(f64, 954), pos.visual[1]);

    for ([_]u64{ 0, 40, 100, 200, 350 }) |ms| {
        const t = t0 + ms * std.time.ns_per_ms;
        _ = pos.tick(t, w);
        _ = size.tick(t, w);
        const card = cardRectFromSprings(pos.visual[0], pos.visual[1], size.visual[0], size.visual[1], true, 1.5);
        // Bottom edge stays locked at 954 at every frame while top grows upward 908 -> 714.
        try std.testing.expectApproxEqAbs(@as(f32, 954), card[1] + card[3], 1e-4);
        try std.testing.expect(card[1] >= 713.9 and card[1] <= 908.1);
    }

    // Surface margin holds the full envelope stationary during upward growth.
    const env_m = [4]i32{ 690, 0, 0, 276 };
    const mid = fitMarginForCard(.{ 300, 820, 560, 134 }, env_m, 896, 320, 24);
    try std.testing.expectEqual(env_m, mid);
}

test "critically damped spring matches Denial curve with start kick and settles cleanly" {
    const w = Spring2D.omega(default_settle_ms);
    try std.testing.expectApproxEqAbs(@as(f64, 8.5 / 0.180), w, 1e-6);

    var m: Spring2D = .{};
    const t0: u64 = 1_000_000_000;
    // Initial warp jumps directly without animating.
    m.moveTo(.{ 100, 200 }, t0, true, w);
    try std.testing.expect(!m.active);
    try std.testing.expectEqual(@as(f64, 100), m.visual[0]);

    // Continuous jump from rest starts moving immediately at start_kick * w * jump and never overshoots.
    m.moveTo(.{ 200, 200 }, t0, false, w);
    try std.testing.expect(m.active);
    const s0 = m.sample(t0, w);
    try std.testing.expectApproxEqAbs(@as(f64, -100), s0.offset[0], 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 100.0 * start_kick * w), s0.velocity[0], 1e-6);

    // Mid-flight at 60 ms keeps moving forward cleanly without overshoot.
    const t_mid = t0 + 60 * std.time.ns_per_ms;
    try std.testing.expect(m.tick(t_mid, w));
    try std.testing.expect(m.visual[0] > 150.0 and m.visual[0] < 200.0);

    // Retarget mid-flight preserves visual continuity (zero teleport) and velocity.
    const visual_before = m.visual[0];
    m.moveTo(.{ 300, 250 }, t_mid, false, w);
    try std.testing.expect(m.active);
    const s_retarget = m.sample(t_mid, w);
    try std.testing.expectApproxEqAbs(visual_before, m.target[0] + s_retarget.offset[0], 1e-6);

    // Well past settle duration -> snaps cleanly to target and stops ticking.
    const t_end = t_mid + 400 * std.time.ns_per_ms;
    try std.testing.expect(!m.tick(t_end, w));
    try std.testing.expectEqual(@as(f64, 300), m.visual[0]);
    try std.testing.expectEqual(@as(f64, 250), m.visual[1]);
}

test "warp decision, physical pixel split, and bucketed surface sizing" {
    const base_ns: u64 = 10_000_000_000;
    // First show / output switch / window switch / >300ms hide -> warp.
    try std.testing.expect(shouldWarp(false, true, base_ns, base_ns, true, true));
    try std.testing.expect(shouldWarp(true, false, base_ns, base_ns, false, true));
    try std.testing.expect(shouldWarp(true, false, base_ns, base_ns, true, false));
    try std.testing.expect(shouldWarp(true, true, base_ns + 350 * std.time.ns_per_ms, base_ns, true, true));
    // Remap within <= 300 ms on same output & window -> smooth glide (no warp).
    try std.testing.expect(!shouldWarp(true, true, base_ns + 120 * std.time.ns_per_ms, base_ns, true, true));
    try std.testing.expect(!shouldWarp(true, false, base_ns + 120 * std.time.ns_per_ms, base_ns, true, true));

    // Scale 1.5 fractional physical pixel snapping splits cleanly into int margin + [0, 1) sub-offset.
    const sp = splitMargin(.{ 100.6, 200.0 }, 24.0, 1.5);
    const screen_x = @as(f32, @floatFromInt(sp.margin_left)) + 24.0 + sp.sub_x;
    try std.testing.expectApproxEqAbs(@as(f32, 151.0 / 1.5), screen_x, 1e-4);
    try std.testing.expect(sp.sub_x >= 0 and sp.sub_x < 1.0);

    // Bucketed surface stays stable during small typing width shifts and only shrinks when settled.
    const b1 = computeSurfaceBucket(290, 96, 0, 0, false);
    try std.testing.expectEqual(@as(u32, 384), b1.width);
    try std.testing.expectEqual(@as(u32, 144), b1.height);

    // Typing narrower/wider within [200..384] triggers zero resizes.
    const b2 = computeSurfaceBucket(360, 110, b1.width, b1.height, false);
    try std.testing.expectEqual(b1, b2);
    const b3 = computeSurfaceBucket(220, 96, b1.width, b1.height, false);
    try std.testing.expectEqual(b1, b3);

    // Expanding 5x9 grid grows once; collapsing while animating holds size, then shrinks once settled.
    const b4 = computeSurfaceBucket(760, 270, b1.width, b1.height, true);
    try std.testing.expect(b4.width >= 768 and b4.height >= 320);
    const b5 = computeSurfaceBucket(290, 96, b4.width, b4.height, true);
    try std.testing.expectEqual(b4, b5);
    const b6 = computeSurfaceBucket(290, 96, b4.width, b4.height, false);
    try std.testing.expectEqual(b1, b6);
}

test "resolveCaretPoint ignores zero-sized clients and honors sized window bounds" {
    const empty_cl: comp_api.Client = .{ .address = "1", .at = .{ 0, 0 }, .size = .{ 0, 0 } };
    const sized_cl: comp_api.Client = .{
        .address = "2",
        .at = .{ 120, 80 },
        .size = .{ 900, 600 },
    };
    const rel_spot: kim_mod.SpotRect = .{
        .x = 40,
        .y = 30,
        .w = 2,
        .h = 18,
        .valid = true,
        .relative = true,
    };

    try std.testing.expectEqual(
        @as(?[4]f32, null),
        Ime.resolveCaretPoint(.{}, .{}, empty_cl),
    );
    try std.testing.expectEqual(
        @as(?[4]f32, null),
        Ime.resolveCaretPoint(.{}, rel_spot, empty_cl),
    );

    try std.testing.expectEqual(
        @as(?[4]f32, .{ 160, 110, 2, 18 }),
        Ime.resolveCaretPoint(.{}, rel_spot, sized_cl),
    );
    const surf_hc: comp_api.ImeCursor = .{
        .valid = true,
        .exact = false,
        .x = 300,
        .y = 200,
        .w = 800,
        .h = 600,
    };
    try std.testing.expectEqual(
        @as(?[4]f32, .{ 340, 230, 2, 18 }),
        Ime.resolveCaretPoint(surf_hc, rel_spot, empty_cl),
    );
    try std.testing.expectEqual(
        @as(?[4]f32, .{ 144, 624, 0, 0 }),
        Ime.resolveCaretPoint(.{}, .{}, sized_cl),
    );
}

test "ime_scale scales geometry and typography proportionally" {
    const prev = theme.ime_scale;
    defer theme.applyImeScale(prev);
    theme.applyImeScale(1.0);
    const base_h = itemH();
    const base_font = candFont();
    theme.applyImeScale(1.5);
    try std.testing.expectApproxEqAbs(base_h * 1.5, itemH(), 1e-4);
    try std.testing.expectApproxEqAbs(base_font * 1.5, candFont(), 1e-4);
}
