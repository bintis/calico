// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! macOS-style "Genie Effect" minimize and restore overlay ("calico-genie").
//! Captures the target window via hyprland-toplevel-export-v1, slices it into
//! 72 horizontal quad strips on a single GPU glyph page (up to 1022 x 1022 px),
//! and animates a silky S-curve funnel between the window's rectangle and its
//! Dock icon at full display refresh rate. The overlay surface, glyph page,
//! and capture buffers are destroyed immediately on finish (0 KiB idle RSS).
const std = @import("std");
const zui = @import("zui");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const loop = @import("../core/loop.zig");
const memory = @import("../core/memory.zig");
const timer_mod = @import("../core/timer.zig");
const surface_mod = @import("../core/surface.zig");
const ui_mod = @import("../ui/ui.zig");
const flip = @import("flip.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const namespace = "calico-genie";
pub const strip_count: usize = 72;
const max_tex: u32 = 1022;
const minimize_ms: f32 = 200;
const restore_ms: f32 = 180;
const capture_timeout_ms: u64 = 65;

pub const Row = struct { y: f32, left: f32, right: f32 };
pub const Col = struct { x: f32, top: f32, bot: f32 };

fn lerp(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

const smoothstep = flip.smoothstep;

/// Compute the horizontal strip edges of the macOS Genie funnel for progress in [0, 1]
/// (0 = full window at `win`, 1 = tucked inside `icon`). Automatically handles targets
/// both below (bottom Dock / bottom Bar) and above (top Bar) the window.
pub fn genieRows(win: Rect, icon: Rect, progress: f32, out: *[strip_count + 1]Row) void {
    const p = std.math.clamp(progress, 0, 1);
    const pinch = smoothstep(p / 0.52);
    const t_near = smoothstep(p / 0.45);
    const t_far = smoothstep((p - 0.16) / 0.84);
    const collapse = t_far * t_far;

    const icon_top = icon.y + icon.h * 0.15;
    const icon_bot = icon.y + icon.h * 0.85;
    const upward = (icon.y + icon.h * 0.5) < (win.y + win.h * 0.5);

    const y_top = lerp(win.y, icon_top, if (upward) t_near else t_far);
    const y_bot = @max(y_top + 1.0, lerp(win.y + win.h, icon_bot, if (upward) t_far else t_near));
    const win_bot = win.y + win.h;
    const denom = if (upward) @max(1.0, win_bot - icon_top) else @max(1.0, icon_bot - win.y);

    for (0..strip_count + 1) |i| {
        const s = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(strip_count));
        const y = lerp(y_top, y_bot, s);
        const yn = if (upward)
            std.math.clamp((win_bot - y) / denom, 0, 1)
        else
            std.math.clamp((y - win.y) / denom, 0, 1);
        const curve = smoothstep(yn);
        const k = std.math.clamp(pinch * curve + (1 - curve) * collapse, 0, 1);
        out[i] = .{
            .y = y,
            .left = lerp(win.x, icon.x, k),
            .right = lerp(win.x + win.w, icon.x + icon.w, k),
        };
    }
}

/// Compute the vertical strip edges of a horizontal Genie funnel for Left/Right Dock
/// targets (0 = full window at `win`, 1 = tucked inside `icon`).
pub fn genieCols(win: Rect, icon: Rect, progress: f32, out: *[strip_count + 1]Col) void {
    const p = std.math.clamp(progress, 0, 1);
    const pinch = smoothstep(p / 0.52);
    const t_near = smoothstep(p / 0.45);
    const t_far = smoothstep((p - 0.16) / 0.84);
    const collapse = t_far * t_far;

    const icon_left = icon.x + icon.w * 0.15;
    const icon_right = icon.x + icon.w * 0.85;
    const leftward = (icon.x + icon.w * 0.5) < (win.x + win.w * 0.5);

    const x_left = lerp(win.x, icon_left, if (leftward) t_near else t_far);
    const x_right = @max(x_left + 1.0, lerp(win.x + win.w, icon_right, if (leftward) t_far else t_near));
    const win_right = win.x + win.w;
    const denom = if (leftward) @max(1.0, win_right - icon_left) else @max(1.0, icon_right - win.x);

    for (0..strip_count + 1) |i| {
        const s = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(strip_count));
        const x = lerp(x_left, x_right, s);
        const xn = if (leftward)
            std.math.clamp((win_right - x) / denom, 0, 1)
        else
            std.math.clamp((x - win.x) / denom, 0, 1);
        const curve = smoothstep(xn);
        const k = std.math.clamp(pinch * curve + (1 - curve) * collapse, 0, 1);
        out[i] = .{
            .x = x,
            .top = lerp(win.y, icon.y, k),
            .bot = lerp(win.y + win.h, icon.y + icon.h, k),
        };
    }
}

/// Affine transform mapping a horizontal source strip (local 0..sw x 0..sh)
/// onto top and bot rows: Y is exact on every seam, X centers shear smoothly.
pub fn rowTransform(top: Row, bot: Row, sw: f32, sh: f32) [6]f32 {
    const mt = (top.left + top.right) * 0.5;
    const mb = (bot.left + bot.right) * 0.5;
    const wm = @max(0.5, ((top.right - top.left) + (bot.right - bot.left)) * 0.5);
    const dy = @max(0.1, bot.y - top.y);
    return .{ wm / sw, 0, (mb - mt) / sh, dy / sh, mt - wm * 0.5, top.y };
}

/// Affine transform mapping a vertical source strip (local 0..sw x 0..sh)
/// onto left_c and right_c columns: X is exact on every seam, Y centers shear smoothly.
pub fn colTransform(left_c: Col, right_c: Col, sw: f32, sh: f32) [6]f32 {
    const ml = (left_c.top + left_c.bot) * 0.5;
    const mr = (right_c.top + right_c.bot) * 0.5;
    const hm = @max(0.5, ((left_c.bot - left_c.top) + (right_c.bot - right_c.top)) * 0.5);
    const dx = @max(0.1, right_c.x - left_c.x);
    return .{ dx / sw, (mr - ml) / sw, 0, hm / sh, left_c.x, ml - hm * 0.5 };
}

pub const Direction = enum { minimize, restore };

const Phase = enum { idle, capturing, animating };

pub const Genie = struct {
    shell: *Shell,
    phase: Phase = .idle,
    dir: Direction = .minimize,
    output: ?*Output = null,
    surface: ?*Surface = null,
    page: ?u32 = null,
    tex_size: [2]u32 = .{ 0, 0 },
    /// Temporary CPU pixel buffer held between capture ready and first canvas upload.
    pending_px: ?[]u8 = null,
    pending_size: [2]u32 = .{ 0, 0 },
    address: config.FixedText(32) = .{},
    /// The workspace of a restore. A minimize does not use it.
    target_ws: i64 = 0,
    win: Rect = .{},
    icon: Rect = .{},
    horizontal_funnel: bool = false,
    start_ns: u64 = 0,
    duration_ms: f32 = minimize_ms,
    window_moved: bool = false,
    timeout: timer_mod.Timer = .{},
    /// Statistics for state inspection / tests.
    runs: u32 = 0,

    pub fn init(g: *Genie, shell: *Shell) !void {
        g.* = .{ .shell = shell };
        try g.timeout.init(&shell.loop, g, onTimeout);
    }

    pub fn deinit(g: *Genie) void {
        g.finishNow(false);
        g.timeout.deinit(&g.shell.loop);
    }

    pub fn active(g: *const Genie) bool {
        return g.phase != .idle;
    }

    pub fn forgetOutput(g: *Genie, o: *Output) void {
        if (g.output == o) g.finishNow(true);
    }

    pub fn start(
        g: *Genie,
        dir: Direction,
        output: *Output,
        address: []const u8,
        target_ws: i64,
        win: Rect,
        icon: Rect,
    ) void {
        const sh = g.shell;
        if (g.phase != .idle) g.finishNow(true);
        // The preview uses the same capture queue, with small thumbnails.
        sh.preview.close();
        if (address.len == 0 or !sh.capture.available() or sh.switcher.isOpen() or
            !sh.config.current.hyprland.genie_effect or !config.animOn())
        {
            applyMove(sh, dir, address, target_ws, false);
            return;
        }
        g.dir = dir;
        g.output = output;
        g.address.set(address);
        g.target_ws = target_ws;
        g.win = win;
        g.icon = icon;
        const bar_target = sh.config.current.hyprland.genie_target == .bar and output.bar != null;
        g.horizontal_funnel = !bar_target and output.dock != null and output.dock.?.position != .bottom;
        g.duration_ms = if (dir == .minimize) minimize_ms else restore_ms;
        g.window_moved = false;
        g.phase = .capturing;
        g.runs += 1;

        const mon = sh.comp.snapshot.monitor(output.nameText());
        const scale: f32 = if (mon) |m| m.scaleFactor() else 1;
        const cap_w: u32 = @min(max_tex, @max(64, @as(u32, @intFromFloat(@round(win.w * scale)))));
        const cap_h: u32 = @min(max_tex, @max(64, @as(u32, @intFromFloat(@round(win.h * scale)))));
        sh.capture.request(g.address.slice(), cap_w, cap_h);
        g.timeout.after(capture_timeout_ms);
    }

    pub fn notifyCaptured(g: *Genie) void {
        if (g.phase != .capturing) return;
        const sh = g.shell;
        const addr = g.address.slice();
        // No fresh capture: the cached thumbnail of the window is the next choice.
        const thumb = sh.capture.take(addr) orelse blk: {
            if (sh.capture.busy(addr)) return;
            break :blk sh.capture.cached(addr) orelse return g.fallbackImmediate();
        };
        const px = thumb.pixels orelse {
            sh.capture.done(thumb);
            g.fallbackImmediate();
            return;
        };
        // Take ownership of a copy (or transfer) into pending_px and free capture store.
        const dup = sh.gpa.dupe(u8, px) catch {
            sh.capture.done(thumb);
            g.fallbackImmediate();
            return;
        };
        g.dropPending();
        g.pending_px = dup;
        g.pending_size = .{ thumb.width, thumb.height };
        sh.capture.done(thumb);
        sh.capture.clear();
        g.timeout.cancel();
        g.beginAnimate();
    }

    pub fn describe(g: *const Genie, w: *std.Io.Writer) void {
        w.print("genie enabled={} phase={s} dir={s} runs={d} active={}\n", .{
            g.shell.config.current.hyprland.genie_effect,
            @tagName(g.phase),
            @tagName(g.dir),
            g.runs,
            g.active(),
        }) catch {};
    }

    fn dropPending(g: *Genie) void {
        if (g.pending_px) |px| g.shell.gpa.free(px);
        g.pending_px = null;
        g.pending_size = .{ 0, 0 };
    }

    fn beginAnimate(g: *Genie) void {
        const o = g.output orelse {
            g.fallbackImmediate();
            return;
        };
        const s = Surface.create(g.shell, o, .{
            .namespace = namespace,
            .layer = .overlay,
            .anchor = surface_mod.anchor_all,
            .exclusive = -1,
            .keyboard = .none,
        }, .{ .context = g, .build = build, .event = event }) catch {
            g.fallbackImmediate();
            return;
        };
        s.setInput(&.{});
        g.surface = s;
        g.phase = .animating;
        g.start_ns = loop.nowNs();
        // Safety cap so the overlay always terminates even if a compositor stops presenting.
        g.timeout.after(@as(u64, @intFromFloat(g.duration_ms)) + 160);
        s.invalidate();
    }

    fn fallbackImmediate(g: *Genie) void {
        const dir = g.dir;
        const addr = g.address;
        const ws = g.target_ws;
        const moved = g.window_moved;
        g.finishNow(false);
        if (!moved) applyMove(g.shell, dir, addr.slice(), ws, false);
    }

    fn finishNow(g: *Genie, commit_pending_move: bool) void {
        g.timeout.cancel();
        const should_move = commit_pending_move and !g.window_moved and g.address.len > 0;
        const dir = g.dir;
        const addr = g.address;
        const ws = g.target_ws;

        if (g.surface) |s| {
            if (g.page) |pg| if (s.canvas) |cv| cv.atlas.glyphDrop(pg);
            s.destroy();
        }
        g.surface = null;
        g.page = null;
        g.tex_size = .{ 0, 0 };
        g.dropPending();
        g.phase = .idle;
        g.output = null;
        g.address = .{};
        g.target_ws = 0;
        g.window_moved = false;
        if (!g.shell.switcher.isOpen()) g.shell.capture.clear();
        memory.trimHeap();
        if (should_move) applyMove(g.shell, dir, addr.slice(), ws, true);
    }
};

fn applyMove(sh: *Shell, dir: Direction, address: []const u8, ws: i64, instant: bool) void {
    if (address.len == 0) return;
    const anim: ?bool = if (instant) sh.config.current.hyprland.animations else null;
    sh.comp.call(.moveInstant, .{ address, dir == .minimize, ws, anim });
}

fn genieOf(ctx: *anyopaque) *Genie {
    return @ptrCast(@alignCast(ctx));
}

fn onTimeout(ctx: *anyopaque) void {
    const g = genieOf(ctx);
    switch (g.phase) {
        .idle => {},
        .capturing => g.fallbackImmediate(),
        .animating => g.finishNow(true),
    }
}

fn build(ctx: *anyopaque, ui: *Ui) void {
    const g = genieOf(ctx);
    if (g.phase != .animating) return;

    // Upload the captured window frame on the first build and instantly move
    // the real window to the minimized state (for minimize) with zero flicker.
    if (g.page == null) {
        const px = g.pending_px orelse {
            g.timeout.after(1);
            return;
        };
        const pg = ui.canvas.atlas.glyphPage(true) orelse {
            g.timeout.after(1);
            return;
        };
        const tw = @min(g.pending_size[0], max_tex);
        const th = @min(g.pending_size[1], max_tex);
        ui.canvas.atlas.glyphUpdate(pg, 0, 0, tw, th, px, g.pending_size[0] * 4);
        g.page = pg;
        g.tex_size = .{ tw, th };
        g.dropPending();
        g.start_ns = ui.now_ns;
        if (g.dir == .minimize and !g.window_moved) {
            g.window_moved = true;
            applyMove(g.shell, .minimize, g.address.slice(), g.target_ws, true);
        }
    }

    const pg = g.page orelse return;
    const elapsed_ms = @as(f32, @floatFromInt(ui.now_ns -| g.start_ns)) / std.time.ns_per_ms;
    const t = std.math.clamp(elapsed_ms / g.duration_ms, 0, 1);
    const progress: f32 = if (g.dir == .minimize) t else 1.0 - t;

    const tex_w: f32 = @floatFromInt(@max(1, g.tex_size[0]));
    const tex_h: f32 = @floatFromInt(@max(1, g.tex_size[1]));
    const fade_tail = smoothstep((progress - 0.80) / 0.20);
    const alpha: f32 = std.math.clamp(1.0 - fade_tail * 0.85, 0.08, 1.0);

    if (g.horizontal_funnel) {
        var cols: [strip_count + 1]Col = undefined;
        genieCols(g.win, g.icon, progress, &cols);
        const sw: f32 = tex_w / @as(f32, @floatFromInt(strip_count));
        for (0..strip_count) |i| {
            const m = colTransform(cols[i], cols[i + 1], sw, tex_h);
            const quad = [1]zui.Quad{.{
                .dest = .{ .x = 0, .y = 0, .w = sw, .h = tex_h },
                .source = .{ .x = sw * @as(f32, @floatFromInt(i)), .y = 0, .w = sw, .h = tex_h },
            }};
            ui.push(0, .{ .transform = m, .alpha = alpha });
            ui.scene.item(0, .{ .glyphs = .{ .page = pg, .quads = &quad, .color = .{ 1, 1, 1, 1 } } });
            ui.pop();
        }
    } else {
        var rows: [strip_count + 1]Row = undefined;
        genieRows(g.win, g.icon, progress, &rows);
        const sh: f32 = tex_h / @as(f32, @floatFromInt(strip_count));
        for (0..strip_count) |i| {
            const m = rowTransform(rows[i], rows[i + 1], tex_w, sh);
            const quad = [1]zui.Quad{.{
                .dest = .{ .x = 0, .y = 0, .w = tex_w, .h = sh },
                .source = .{ .x = 0, .y = sh * @as(f32, @floatFromInt(i)), .w = tex_w, .h = sh },
            }};
            ui.push(0, .{ .transform = m, .alpha = alpha });
            ui.scene.item(0, .{ .glyphs = .{ .page = pg, .quads = &quad, .color = .{ 1, 1, 1, 1 } } });
            ui.pop();
        }
    }

    if (t < 1.0) {
        ui.retry = true;
    } else {
        // Restore reveals the real window on completion, then destroys the overlay on next tick.
        if (g.dir == .restore and !g.window_moved) {
            g.window_moved = true;
            applyMove(g.shell, .restore, g.address.slice(), g.target_ws, true);
        }
        g.timeout.after(16);
    }
}

fn event(ctx: *anyopaque, _: *Surface, ev: surface_mod.Event) void {
    const g = genieOf(ctx);
    if (ev == .closed) g.finishNow(true);
}

// --- tests -------------------------------------------------------------------

test "genie funnel geometry: exact endpoints, monotonic y, narrowing neck" {
    const win: Rect = .{ .x = 200, .y = 100, .w = 1200, .h = 720 };
    const icon: Rect = .{ .x = 920, .y = 1010, .w = 52, .h = 52 };
    var rows: [strip_count + 1]Row = undefined;

    // Progress = 0: matches original window rectangle exactly.
    genieRows(win, icon, 0, &rows);
    try std.testing.expectApproxEqAbs(win.y, rows[0].y, 0.01);
    try std.testing.expectApproxEqAbs(win.y + win.h, rows[strip_count].y, 0.01);
    try std.testing.expectApproxEqAbs(win.x, rows[0].left, 0.01);
    try std.testing.expectApproxEqAbs(win.x + win.w, rows[strip_count].right, 0.01);

    // Progress = 0.5: funnel narrows toward the dock icon (top wider than bottom) and stays monotonic.
    genieRows(win, icon, 0.5, &rows);
    const top_w = rows[0].right - rows[0].left;
    const bot_w = rows[strip_count].right - rows[strip_count].left;
    try std.testing.expect(top_w > bot_w * 2.0);
    for (0..strip_count) |i| {
        try std.testing.expect(rows[i].y <= rows[i + 1].y + 1e-4);
    }

    // Strip transforms meet seamlessly along Y.
    for (0..strip_count - 1) |i| {
        const m0 = rowTransform(rows[i], rows[i + 1], 100, 10);
        const m1 = rowTransform(rows[i + 1], rows[i + 2], 100, 10);
        const end_y = m0[3] * 10 + m0[5];
        try std.testing.expectApproxEqAbs(m1[5], end_y, 1e-3);
    }

    // Progress = 1.0: collapsed cleanly inside icon width and y band.
    genieRows(win, icon, 1.0, &rows);
    try std.testing.expectApproxEqAbs(icon.x, rows[0].left, 0.5);
    try std.testing.expectApproxEqAbs(icon.x + icon.w, rows[strip_count].right, 0.5);
    try std.testing.expect(rows[0].y >= icon.y and rows[strip_count].y <= icon.y + icon.h);
}

test "genie funnel geometry: upward top-bar target and left/right side-dock targets" {
    const win: Rect = .{ .x = 200, .y = 100, .w = 1200, .h = 720 };

    // Top Bar target (above window): narrows toward top edge, monotonic y.
    const top_icon: Rect = .{ .x = 320, .y = 4, .w = 32, .h = 24 };
    var rows: [strip_count + 1]Row = undefined;
    genieRows(win, top_icon, 0.5, &rows);
    const top_w = rows[0].right - rows[0].left;
    const bot_w = rows[strip_count].right - rows[strip_count].left;
    try std.testing.expect(bot_w > top_w * 2.0);
    for (0..strip_count) |i| try std.testing.expect(rows[i].y <= rows[i + 1].y + 1e-4);
    genieRows(win, top_icon, 1.0, &rows);
    try std.testing.expectApproxEqAbs(top_icon.x, rows[0].left, 0.5);
    try std.testing.expect(rows[0].y >= top_icon.y and rows[strip_count].y <= top_icon.y + top_icon.h);

    // Left Dock target: narrows toward left edge, monotonic x, seamless seams.
    const left_icon: Rect = .{ .x = 16, .y = 480, .w = 52, .h = 52 };
    var cols: [strip_count + 1]Col = undefined;
    genieCols(win, left_icon, 0.5, &cols);
    const left_h = cols[0].bot - cols[0].top;
    const right_h = cols[strip_count].bot - cols[strip_count].top;
    try std.testing.expect(right_h > left_h * 2.0);
    for (0..strip_count) |i| try std.testing.expect(cols[i].x <= cols[i + 1].x + 1e-4);
    for (0..strip_count - 1) |i| {
        const m0 = colTransform(cols[i], cols[i + 1], 10, 100);
        const m1 = colTransform(cols[i + 1], cols[i + 2], 10, 100);
        const end_x = m0[0] * 10 + m0[4];
        try std.testing.expectApproxEqAbs(m1[4], end_x, 1e-3);
    }

    // Right Dock target: narrows toward right edge, ends inside icon.
    const right_icon: Rect = .{ .x = 1852, .y = 480, .w = 52, .h = 52 };
    genieCols(win, right_icon, 0.5, &cols);
    try std.testing.expect((cols[0].bot - cols[0].top) > (cols[strip_count].bot - cols[strip_count].top) * 2.0);
    genieCols(win, right_icon, 1.0, &cols);
    try std.testing.expectApproxEqAbs(right_icon.y, cols[0].top, 0.5);
    try std.testing.expect(cols[0].x >= right_icon.x and cols[strip_count].x <= right_icon.x + right_icon.w);
}
