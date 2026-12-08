// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Drawing of the lock screen.
//! - Colors: only the tokens of the generated theme (theme.zig). Each text
//!   and icon color goes through ensureContrast against the real color
//!   behind it: the worst wallpaper cell after the scrim (design section 4).
//! - Layout: formulas of the logical output size (design section 5). All
//!   shapes are vectors. Only the wallpaper and the user photo are images.
const std = @import("std");
const zui = @import("zui");
const i18n = @import("../core/i18n.zig");
const calendar = @import("../core/calendar.zig");
const clock = @import("../core/clock.zig");
const images = @import("../core/images.zig");
const memory = @import("../core/memory.zig");
const wallpaper = @import("../services/wallpaper.zig");
const loop_mod = @import("../core/loop.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const lock = @import("lock.zig");
const lock_login = @import("lock_login.zig");
const Lock = lock.Lock;
const Screen = lock.Screen;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const tag_idle = ui_mod.tag("lock.idle", 0);
pub const tag_auth = ui_mod.tag("lock.auth", 0);
pub const tag_veil = ui_mod.tag("lock.veil", 0);
pub const tag_field = ui_mod.tag("lock.field", 0);
pub const tag_intro = ui_mod.tag("lock.intro", 0);

/// Sharp mode: the grid of the uploaded wallpaper tiles (device pixels).
pub const TileSet = struct {
    state: enum { none, ready, failed } = .none,
    width: u32 = 0,
    height: u32 = 0,
    cols: u32 = 0,
    rows: u32 = 0,
    tile_w: u32 = 0,
    tile_h: u32 = 0,
};

pub const Keys = struct { soft: []const u8, heavy: []const u8, avatar: []const u8 };

/// Lightest and darkest cell (mean color) of a wallpaper region.
pub const Pair = struct {
    light: u24,
    dark: u24,

    fn worst(p: Pair, ink: u24) u24 {
        return if (theme.relLuma(ink) > 0.5) p.light else p.dark;
    }
};

pub const Cells = struct {
    w: f32 = 0,
    h: f32 = 0,
    hero: Pair,
    bottom: Pair,
    auth: Pair,

    fn flat(hex: u24, w: f32, h: f32) Cells {
        const p: Pair = .{ .light = hex, .dark = hex };
        return .{ .w = w, .h = h, .hero = p, .bottom = p, .auth = p };
    }
};

/// Values of the last build of one screen.
pub const Report = struct {
    /// Scrim alpha behind the clock (idle) or veil alpha (password stage).
    alpha: f32 = 0,
    /// Smallest contrast ratio of the main text against its background.
    contrast: f32 = 0,
};

/// Design section 5: each size is a function of the logical output size.
pub const Metrics = struct {
    w: f32,
    h: f32,
    u: f32,
    cx: f32,
    /// Idle hero: clock size, date size, top of the date, top of the chip.
    c: f32,
    d: f32,
    y_date: f32,
    y_chip: f32,
    hero_bottom: f32,
    /// Compact clock of the password stage.
    c2: f32,
    d2: f32,
    y_date2: f32,
    /// Password block: avatar diameter and top, field size and top.
    a: f32,
    y_avatar: f32,
    fw: f32,
    fh: f32,
    y_field: f32,
    /// Bottom row: side margin and bottom edge.
    m: f32,
    yb: f32,

    pub fn of(w: f32, h: f32) Metrics {
        const clamp = std.math.clamp;
        const s = @min(w, h);
        const u = clamp(s / 1080.0, 0.8, 1.5);
        const c = @min(clamp(0.17 * s, 120, 260), 0.36 * w);
        const d = clamp(0.12 * c, 16, 30);
        const y_d = 0.13 * h + d;
        const y_c = y_d + 0.87 * c;
        const y_chip = y_c + 0.15 * c;
        const c2 = clamp(0.06 * s, 48, 88);
        const d2 = clamp(0.23 * c2, 13, 18);
        const y_t = 0.46 * h - 118 * u;
        return .{
            .w = w,
            .h = h,
            .u = u,
            .cx = w / 2,
            .c = c,
            .d = d,
            .y_date = 0.13 * h,
            .y_chip = y_chip,
            .hero_bottom = y_chip + 42 * u,
            .c2 = c2,
            .d2 = d2,
            .y_date2 = 0.055 * h,
            .a = 96 * u,
            .y_avatar = y_t,
            .fw = @min(320 * u, w - 64 * u),
            .fh = 46 * u,
            .y_field = y_t + 160 * u,
            .m = 32 * u,
            .yb = h - 28 * u,
        };
    }

    fn full(m: Metrics) Rect {
        return .{ .x = 0, .y = 0, .w = m.w, .h = m.h };
    }

    fn heroRect(m: Metrics) Rect {
        const y = m.y_date - 0.3 * m.d;
        return .{ .x = m.cx - 1.3 * m.c, .y = y, .w = 2.6 * m.c, .h = m.hero_bottom - y };
    }

    fn bottomRect(m: Metrics) Rect {
        const y = m.yb - 64 * m.u;
        return .{ .x = 0, .y = y, .w = m.w, .h = m.h - y };
    }
};

/// The theme roles that the lock screen reads, as opaque RGB values.
pub const Tokens = struct {
    base: u24,
    ink: u24,
    accent: u24,
    destructive: u24,
    warning: u24,
    btn: u24,
    on_btn: u24,
    on_accent: u24,
    glass_a: f32,

    fn read() Tokens {
        return .{
            .base = theme.base_bg_hex,
            .ink = theme.text_hex,
            .accent = theme.accent_hex,
            .destructive = hexOf(theme.destructive),
            .warning = hexOf(theme.warning),
            .btn = hexOf(theme.primary_btn),
            .on_btn = hexOf(theme.on_primary_btn),
            .on_accent = hexOf(theme.on_accent),
            .glass_a = theme.glass_l2[3],
        };
    }
};

fn hexOf(col: zui.Color) u24 {
    const r: u24 = @intFromFloat(@round(std.math.clamp(col[0], 0, 1) * 255));
    const g: u24 = @intFromFloat(@round(std.math.clamp(col[1], 0, 1) * 255));
    const b: u24 = @intFromFloat(@round(std.math.clamp(col[2], 0, 1) * 255));
    return (r << 16) | (g << 8) | b;
}

/// Scrim of the idle stage: alpha at the hero, in the middle and at the
/// bottom row, with the resulting inks.
const IdleTone = struct {
    a_top: f32,
    a_mid: f32,
    a_bot: f32,
    ink: u24,
    bg_top: u24,
    under_bot: u24,

    fn of(tk: Tokens, cells: Cells, secondary: bool) IdleTone {
        const a_mid: f32 = if (secondary) 0.22 else 0.08;
        const w_top = cells.hero.worst(tk.ink);
        const w_bot = cells.bottom.worst(tk.ink);
        const a_top = theme.scrimAlpha(tk.ink, w_top, tk.base, 4.5, a_mid, 0.82);
        const a_bot_raw = theme.scrimAlpha(tk.ink, w_bot, tk.base, 4.5, a_mid, 0.82);
        const a_bot = if (secondary) a_mid else a_bot_raw;
        const bg_top = theme.mixHex(w_top, tk.base, a_top);
        return .{
            .a_top = a_top,
            .a_mid = a_mid,
            .a_bot = a_bot,
            .ink = theme.ensureContrast(tk.ink, bg_top, 4.5),
            .bg_top = bg_top,
            .under_bot = theme.mixHex(w_bot, tk.base, a_bot),
        };
    }
};

/// Veil of the password stage. The target is 7:1 for the primary ink, so
/// the error and warning colors also reach 4.5:1 (design 4.2).
const AuthTone = struct {
    a: f32,
    under: u24,

    fn of(tk: Tokens, cells: Cells) AuthTone {
        const worst = cells.auth.worst(tk.ink);
        const a = theme.scrimAlpha(tk.ink, worst, tk.base, 7.0, 0.30, 0.90);
        return .{ .a = a, .under = theme.mixHex(worst, tk.base, a) };
    }
};

pub fn build(context: *anyopaque, ui: *Ui) void {
    const sc = lock.screenOf(context);
    const l = sc.lock;
    const full = ui.bounds();
    const m = Metrics.of(full.w, full.h);
    const is_card = if (l.card_slot) |slot| slot == sc.slot else false;
    const keys: Keys = .{
        .soft = ui.fmt("lock:soft:{d}", .{l.wall_gen}),
        .heavy = ui.fmt("lock:heavy:{d}", .{l.wall_gen}),
        .avatar = ui.fmt("lock:avatar:{d}", .{l.avatar_gen}),
    };
    measure(l, sc, m);
    const cells = sc.cells orelse Cells.flat(theme.base_bg_hex, m.w, m.h);
    // Sharp mode: tiles at the output resolution replace the idle picture.
    if (l.sharp) loadTiles(ui, l, sc, m);
    const tiled = sc.tiles.state == .ready;
    const has_soft = if (tiled) false else picture(ui, keys.soft, l.soft);
    const has_heavy = picture(ui, keys.heavy, l.wall);
    const has_avatar = picture(ui, keys.avatar, l.avatar);
    l.releaseImages(keys);

    const tk = Tokens.read();
    ui.box(0, full, 0, theme.rgb(tk.base, 1));
    const idle_key = if (sc.busy or !has_soft) keys.heavy else keys.soft;
    if (has_soft or has_heavy) cover(ui, idle_key, full);
    drawTiles(ui, l, sc.tiles);

    const auth = is_card and l.stage == .auth;
    const both = is_card and l.leaving;
    // A group with a fade is an offscreen layer in zui. The tags are in the
    // scene only during a fade, so a still lock screen has no layer.
    const fading = is_card and (l.leaving or l.state == .unlocking);
    const idle_tone = IdleTone.of(tk, cells, !is_card);
    const auth_tone = AuthTone.of(tk, cells);
    if (!auth or both) {
        idleScrim(ui, m, tk, idle_tone);
        ui.push(if (fading) tag_idle else 0, .{});
        idleHero(ui, l, m, tk, idle_tone, !is_card);
        ui.pop();
    }
    if (auth or both) {
        ui.push(if (fading) tag_veil else 0, .{});
        if (has_heavy) cover(ui, keys.heavy, full);
        ui.box(0, full, 0, theme.rgb(tk.base, auth_tone.a));
        ui.pop();
        ui.push(if (fading) tag_auth else 0, .{});
        authBlock(ui, l, m, tk, auth_tone.under, if (has_avatar) keys.avatar else null);
        ui.pop();
    }
    if (auth) {
        // Outside the fade group: the layer of the group stays small.
        if (l.has_dm_tool and !l.login.can_switch) {
            const soft = theme.mixHex(tk.ink, auth_tone.under, 0.24);
            const ink2 = theme.rgb(theme.ensureContrast(soft, auth_tone.under, 4.5), 1);
            const text = i18n.t("surfaces.lock.switch_user");
            centerLine(ui, m, m.yb - 18 * m.u, .user, text, ink2, lock.id_switch_greeter);
        }
        powerGroup(ui, l, m, tk, auth_tone.under);
    }
    if (is_card) {
        const under = if (auth) auth_tone.under else idle_tone.under_bot;
        bottomRow(ui, l, m, tk, under, auth);
    }
    if (auth) lock_login.drawSessions(ui, l, m, tk, auth_tone.under);
    if (auth) {
        const ink = theme.ensureContrast(tk.ink, auth_tone.under, 4.5);
        const ratio = theme.contrastRatio(ink, auth_tone.under);
        sc.report = .{ .alpha = auth_tone.a, .contrast = ratio };
    } else {
        const ratio = theme.contrastRatio(idle_tone.ink, idle_tone.bg_top);
        sc.report = .{ .alpha = idle_tone.a_top, .contrast = ratio };
    }
    if (sc.veil_active) {
        ui.push(tag_intro, .{});
        ui.box(0, full, 0, theme.rgb(tk.base, 0.72));
        ui.pop();
    }
    if (l.shell.cursor_device == null) if (sc.pointer_pos) |pos| drawSoftwareCursor(ui, pos);
}

// --- contrast measurement (design 4.2, 4.3) ---------------------------------

fn measure(l: *Lock, sc: *Screen, m: Metrics) void {
    if (sc.cells) |cl| {
        const same = cl.w == m.w and cl.h == m.h;
        if (same or (l.wall == null and l.soft == null)) return;
    }
    const heavy = l.wall orelse l.soft orelse {
        sc.busy = false;
        sc.cells = Cells.flat(theme.base_bg_hex, m.w, m.h);
        return;
    };
    const soft = l.soft orelse heavy;
    var busy = false;
    if (!l.sharp) {
        // Busy wallpaper: the heavy blur also in the idle stage.
        const p = cellRange(soft, m.w, m.h, m.heroRect());
        busy = theme.contrastRatio(p.light, p.dark) >= 4.0;
    }
    const idle_img = if (busy) heavy else soft;
    sc.busy = busy;
    sc.cells = .{
        .w = m.w,
        .h = m.h,
        .hero = cellRange(idle_img, m.w, m.h, m.heroRect()),
        .bottom = cellRange(idle_img, m.w, m.h, m.bottomRect()),
        .auth = cellRange(heavy, m.w, m.h, m.full()),
    };
}

/// Divide the region r (logical px of a w x h output, image with cover fit)
/// into cells of w/160 and give the lightest and the darkest mean color.
pub fn cellRange(img: images.Image, w: f32, h: f32, r: Rect) Pair {
    const iw: f32 = @floatFromInt(img.width);
    const ih: f32 = @floatFromInt(img.height);
    const scale = @max(w / iw, h / ih);
    const ox = (w - iw * scale) / 2;
    const oy = (h - ih * scale) / 2;
    const cell = @max(w / 160.0, 2);
    var out: Pair = .{ .light = 0x808080, .dark = 0x808080 };
    var lo: f32 = 2;
    var hi: f32 = -1;
    var y = @max(0, r.y);
    while (y < @min(h, r.y + r.h)) : (y += cell) {
        var x = @max(0, r.x);
        while (x < @min(w, r.x + r.w)) : (x += cell) {
            const hex = cellMean(img, (x - ox) / scale, (y - oy) / scale, cell / scale);
            const luma = theme.relLuma(hex);
            if (luma < lo) {
                lo = luma;
                out.dark = hex;
            }
            if (luma > hi) {
                hi = luma;
                out.light = hex;
            }
        }
    }
    return out;
}

fn cellMean(img: images.Image, fx: f32, fy: f32, side: f32) u24 {
    const max_x: f32 = @floatFromInt(img.width - 1);
    const max_y: f32 = @floatFromInt(img.height - 1);
    const x0: u32 = @intFromFloat(std.math.clamp(fx, 0, max_x));
    const y0: u32 = @intFromFloat(std.math.clamp(fy, 0, max_y));
    const x1: u32 = @intFromFloat(std.math.clamp(fx + side, 0, max_x));
    const y1: u32 = @intFromFloat(std.math.clamp(fy + side, 0, max_y));
    const step: u32 = @max(1, (@max(x1 - x0, y1 - y0) + 1) / 6);
    var sum = [3]u32{ 0, 0, 0 };
    var n: u32 = 0;
    var y = y0;
    while (y <= y1) : (y += step) {
        var x = x0;
        while (x <= x1) : (x += step) {
            const at = (@as(usize, y) * img.width + x) * 4;
            for (0..3) |ch| sum[ch] += img.pixels[at + ch];
            n += 1;
        }
    }
    const r: u24 = @intCast(sum[0] / n);
    const g: u24 = @intCast(sum[1] / n);
    const b: u24 = @intCast(sum[2] / n);
    return (r << 16) | (g << 8) | b;
}

// --- idle stage -----------------------------------------------------------------

fn idleScrim(ui: *Ui, m: Metrics, tk: Tokens, t: IdleTone) void {
    const y1 = std.math.clamp(m.hero_bottom / m.h, 0, 1);
    const y2 = std.math.clamp((m.yb - 64 * m.u) / m.h, y1, 1);
    const p2 = @max(y1, @min(y1 + 0.16, 0.5));
    const p3 = @max(p2, @min(y2, @max(y2 - 0.16, 0.5)));
    ui.gradient(m.full(), 0, 180, &.{
        .{ .color = theme.rgb(tk.base, t.a_top), .position = 0 },
        .{ .color = theme.rgb(tk.base, t.a_top), .position = y1 },
        .{ .color = theme.rgb(tk.base, t.a_mid), .position = p2 },
        .{ .color = theme.rgb(tk.base, t.a_mid), .position = p3 },
        .{ .color = theme.rgb(tk.base, t.a_bot), .position = y2 },
        .{ .color = theme.rgb(tk.base, t.a_bot), .position = 1 },
    });
}

fn idleHero(ui: *Ui, l: *Lock, m: Metrics, tk: Tokens, t: IdleTone, secondary: bool) void {
    const u = m.u;
    const now = clock.local(loop_mod.realtimeS() + l.shell.clock_offset_s);
    const ink = theme.rgb(t.ink, 1);
    const date_s = i18n.fmt(ui, "surfaces.lock.date", .{
        calendar.monthShort(now.month), now.day, calendar.weekdayLong((now.weekday + 6) % 7),
    });
    const hw = @min(m.w, 2.6 * m.c);
    const date_r: Rect = .{ .x = m.cx - hw / 2, .y = m.y_date, .w = hw, .h = m.d * 1.4 };
    ui.label(date_r, date_s, m.d, ink, .medium, .center);
    const time_s = ui.fmt("{d:0>2}:{d:0>2}", .{ now.hour, now.minute });
    const time_r: Rect = .{ .x = m.cx - hw / 2, .y = m.y_date + m.d * 1.1, .w = hw, .h = m.c };
    ui.label(time_r, time_s, m.c, ink, .light, .center);
    if (secondary) return;

    const unread = l.shell.notes.unread();
    if (unread > 0) {
        const text = if (unread == 1)
            i18n.t("surfaces.lock.notifications_one")
        else
            i18n.fmt(ui, "surfaces.lock.notifications", .{unread});
        const chip_bg = theme.mixHex(t.bg_top, tk.base, tk.glass_a);
        const chip_ink = theme.rgb(theme.ensureContrast(tk.ink, chip_bg, 4.5), 1);
        const cw = ui.textWidth(text, 12 * u, .medium) + 48 * u;
        const r: Rect = .{ .x = m.cx - cw / 2, .y = m.y_chip, .w = cw, .h = 30 * u };
        pill(ui, r, tk);
        const ir: Rect = .{ .x = r.x + 12 * u, .y = r.y + 8 * u, .w = 14 * u, .h = 14 * u };
        ui.icon(ir, .bell, chip_ink);
        const tr: Rect = .{ .x = r.x + 32 * u, .y = r.y, .w = cw - 44 * u, .h = r.h };
        ui.label(tr, text, 12 * u, chip_ink, .medium, .start);
    }
    const hint = i18n.t("surfaces.lock.hint_unlock");
    const hint_ink = theme.rgb(theme.ensureContrast(tk.ink, t.under_bot, 4.5), 1);
    centerLine(ui, m, m.yb - 18 * u, .lock, hint, hint_ink, 0);
}

/// An icon and a text, centered on the output at the center line cy.
fn centerLine(
    ui: *Ui,
    m: Metrics,
    cy: f32,
    ic: ui_mod.Icon,
    text: []const u8,
    ink: zui.Color,
    id: u32,
) void {
    const u = m.u;
    const tw = ui.textWidth(text, 13 * u, .medium);
    const total = tw + 22 * u;
    const x = m.cx - total / 2;
    const row: Rect = .{ .x = x - 10 * u, .y = cy - 15 * u, .w = total + 20 * u, .h = 30 * u };
    if (id != 0) _ = ui.button(id, row, row.h / 2);
    ui.icon(.{ .x = x, .y = cy - 7 * u, .w = 14 * u, .h = 14 * u }, ic, ink);
    const tr: Rect = .{ .x = x + 22 * u, .y = cy - 12 * u, .w = tw + 4 * u, .h = 24 * u };
    ui.label(tr, text, 13 * u, ink, .medium, .start);
}

pub fn pill(ui: *Ui, r: Rect, tk: Tokens) void {
    ui.boxEdge(0, r, r.h / 2, theme.rgb(tk.base, tk.glass_a), theme.outline);
}

// --- password stage -----------------------------------------------------------------

fn authBlock(ui: *Ui, l: *Lock, m: Metrics, tk: Tokens, under: u24, av_key: ?[]const u8) void {
    const u = m.u;
    const ensure = theme.ensureContrast;
    const ink_hex = ensure(tk.ink, under, 4.5);
    const ink = theme.rgb(ink_hex, 1);
    const ink2 = theme.rgb(ensure(theme.mixHex(tk.ink, under, 0.24), under, 4.5), 1);
    const acc = ensure(tk.accent, under, 3.0);

    // Compact clock.
    const now = clock.local(loop_mod.realtimeS() + l.shell.clock_offset_s);
    const date_s = i18n.fmt(ui, "surfaces.lock.date", .{
        calendar.monthShort(now.month), now.day, calendar.weekdayLong((now.weekday + 6) % 7),
    });
    const cw = @min(m.w - 64 * u, 480 * u);
    const date_r: Rect = .{ .x = m.cx - cw / 2, .y = m.y_date2, .w = cw, .h = m.d2 * 1.4 };
    ui.label(date_r, date_s, m.d2, ink2, .medium, .center);
    const time_s = ui.fmt("{d:0>2}:{d:0>2}", .{ now.hour, now.minute });
    const time_r: Rect = .{ .x = m.cx - cw / 2, .y = m.y_date2 + m.d2 * 1.3, .w = cw, .h = m.c2 };
    ui.label(time_r, time_s, m.c2, ink, .light, .center);

    // Avatar: the user photo with a circle mask, or the initial on the accent.
    const av: Rect = .{ .x = m.cx - m.a / 2, .y = m.y_avatar, .w = m.a, .h = m.a };
    const name = l.userLabel();
    if (av_key) |key| {
        ui.scene.item(0, .{ .picture = .{
            .key = key,
            .rect = av,
            .fit = .cover,
            .radii = @splat(m.a / 2),
        } });
    } else {
        ui.box(0, av, m.a / 2, theme.rgb(acc, 1));
        const letter = theme.rgb(ensure(tk.on_accent, acc, 4.5), 1);
        ui.label(av, initial(name), 40 * u, letter, .bold, .center);
    }
    const ring_col = theme.rgb(ink_hex, 0.28);
    ui.ring(av, m.a / 2, 2 * u, &.{
        .{ .color = ring_col, .position = 0 },
        .{ .color = ring_col, .position = 1 },
    });
    const name_w = cw;
    const name_y = m.y_avatar + m.a + 16 * u;
    const name_r: Rect = .{ .x = m.cx - name_w / 2, .y = name_y, .w = name_w, .h = 32 * u };
    ui.fitted(name_r, name, 22 * u, ink, .bold, .center);

    ui.push(tag_field, .{});
    field(ui, l, m, tk, under);
    ui.pop();
    message(ui, l, m, tk, under);
    lock_login.drawUsers(ui, l, m, tk, under);
}

pub fn initial(name: []const u8) []const u8 {
    if (name.len == 0) return "";
    const n = std.unicode.utf8ByteSequenceLength(name[0]) catch 1;
    return name[0..@min(n, name.len)];
}

fn field(ui: *Ui, l: *Lock, m: Metrics, tk: Tokens, under: u24) void {
    const u = m.u;
    const ensure = theme.ensureContrast;
    const wrong = l.message == .wrong;
    const busy = l.auth.busy();
    const wait_s = l.waitSeconds();
    const r: Rect = .{ .x = m.cx - m.fw / 2, .y = m.y_field, .w = m.fw, .h = m.fh };
    const radius = r.h / 2;
    var bg = theme.mixHex(under, tk.base, tk.glass_a);
    if (wrong) bg = theme.mixHex(bg, tk.destructive, 0.14);
    const text = ensure(tk.ink, bg, 4.5);
    const dim = theme.rgb(ensure(theme.mixHex(tk.ink, bg, 0.35), bg, 4.5), 1);
    const ring_hex = ensure(if (wrong) tk.destructive else tk.accent, under, 3.0);
    const active = (l.field_focused or wrong) and wait_s == 0;
    if (active) ui.box(0, ui_mod.inset(r, -3 * u), radius + 3 * u, theme.rgb(ring_hex, 0.22));
    ui.scene.item(0, .{ .box = .{
        .rect = r,
        .radii = @splat(radius),
        .fill = .{ .color = theme.rgb(bg, 1) },
        .edge = .{
            .color = if (active) theme.rgb(ring_hex, 1) else theme.outline,
            .width = if (active) 1.5 * u else 1,
        },
    } });
    ui.hit(r, lock.id_field);

    const btn_d = 34 * u;
    const btn_x = r.x + r.w - btn_d - 6 * u;
    const btn: Rect = .{ .x = btn_x, .y = r.y + (r.h - btn_d) / 2, .w = btn_d, .h = btn_d };
    const caret = theme.rgb(ensure(tk.accent, bg, 3.0), 1);
    const caret_y = r.y + (r.h - 20 * u) / 2;
    const dots = if (busy) l.checking_dots else lock.codepoints(l.password[0..l.password_len]);
    const text_r: Rect = .{ .x = r.x + 26 * u, .y = r.y, .w = btn.x - (r.x + 32 * u), .h = r.h };
    if (wait_s > 0) {
        const s = i18n.fmt(ui, "surfaces.lock.wait", .{wait_s});
        ui.label(text_r, s, 14 * u, dim, .regular, .start);
    } else if (dots == 0 and !busy) {
        if (l.caret_on and l.field_focused) {
            ui.box(0, .{ .x = r.x + 18 * u, .y = caret_y, .w = 2 * u, .h = 20 * u }, u, caret);
        }
        ui.label(text_r, i18n.t("surfaces.lock.password"), 14 * u, dim, .regular, .start);
    } else {
        const d = 8 * u;
        const pitch = 15 * u;
        const first = r.x + 24 * u;
        const room = @max(1, (btn.x - 10 * u - first) / pitch);
        const shown: u32 = @intCast(@min(dots, @as(usize, @intFromFloat(room))));
        const color = if (busy) dim else theme.rgb(text, 1);
        var i: u32 = 0;
        while (i < shown) : (i += 1) {
            const cx = first + @as(f32, @floatFromInt(i)) * pitch;
            const dr: Rect = .{ .x = cx - d / 2, .y = r.y + (r.h - d) / 2, .w = d, .h = d };
            ui.box(ui_mod.tag("lock.dot", i), dr, d / 2, color);
        }
        if (l.caret_on and l.field_focused and !busy) {
            const cx = first + @as(f32, @floatFromInt(shown)) * pitch - 4 * u;
            ui.box(0, .{ .x = cx, .y = caret_y, .w = 2 * u, .h = 20 * u }, u, caret);
        }
    }
    const filled = l.password_len > 0 and !busy and wait_s == 0;
    const btn_fill = if (filled) theme.rgb(tk.btn, 1) else theme.rgb(text, 0.10);
    ui.box(0, btn, btn_d / 2, btn_fill);
    _ = ui.button(lock.id_submit, btn, btn_d / 2);
    const arrow = if (filled) tk.on_btn else ensure(theme.mixHex(tk.ink, bg, 0.4), bg, 3.0);
    ui.icon(ui_mod.centered(btn, 16 * u, 16 * u), .chevron_right, theme.rgb(arrow, 1));
}

/// One message line below the field. Priority: confirm, verifying, wait,
/// wrong password, cannot verify, Caps Lock.
fn message(ui: *Ui, l: *Lock, m: Metrics, tk: Tokens, under: u24) void {
    const u = m.u;
    const ensure = theme.ensureContrast;
    const destructive = ensure(tk.destructive, under, 4.5);
    const warning = ensure(tk.warning, under, 4.5);
    const soft = ensure(theme.mixHex(tk.ink, under, 0.24), under, 4.5);
    var text: []const u8 = "";
    var hex: u24 = soft;
    if (l.confirm != .none) {
        const restart = l.confirm == .restart;
        const again_restart = i18n.t("surfaces.lock.confirm_restart");
        text = if (restart) again_restart else i18n.t("surfaces.lock.confirm_power_off");
        hex = warning;
    } else if (l.auth.busy()) {
        text = i18n.t("surfaces.lock.verifying");
    } else if (l.waitSeconds() > 0) {
        text = i18n.t("surfaces.lock.too_many");
        hex = destructive;
    } else if (l.message == .wrong) {
        text = i18n.t("surfaces.lock.wrong");
        hex = destructive;
    } else if (l.message == .failed) {
        text = i18n.t("surfaces.lock.failed");
        hex = destructive;
    } else if (l.message == .starting) {
        text = i18n.t("surfaces.lock.starting");
    } else if (l.message == .switch_failed) {
        text = i18n.t("surfaces.lock.switch_failed");
        hex = destructive;
    } else if (l.caps) {
        text = i18n.t("surfaces.lock.caps");
        hex = warning;
    } else if (lock_login.endsSession(l)) {
        text = i18n.t("surfaces.lock.session_ends");
        hex = warning;
    }
    if (text.len == 0) return;
    const w = @min(m.w - 32 * u, 560 * u);
    const r: Rect = .{ .x = m.cx - w / 2, .y = m.y_field + m.fh + 12 * u, .w = w, .h = 22 * u };
    ui.fitted(r, text, 12 * u, theme.rgb(hex, 1), .medium, .center);
}

fn powerGroup(ui: *Ui, l: *Lock, m: Metrics, tk: Tokens, under: u24) void {
    const u = m.u;
    const bg = theme.mixHex(under, tk.base, tk.glass_a);
    const ink = theme.rgb(theme.ensureContrast(tk.ink, bg, 4.5), 1);
    const warn = theme.rgb(theme.ensureContrast(tk.warning, under, 3.0), 1);
    const side = 36 * u;
    const items = [_]struct { id: u32, icon: ui_mod.Icon, ask: lock.PowerAsk }{
        .{ .id = lock.id_suspend, .icon = .moon, .ask = .none },
        .{ .id = lock.id_restart, .icon = .restart, .ask = .restart },
        .{ .id = lock.id_power_off, .icon = .power, .ask = .power_off },
    };
    for (items, 0..) |it, i| {
        const k: f32 = @floatFromInt(items.len - i);
        const x = m.w - m.m - k * side - (k - 1) * 8 * u;
        const r: Rect = .{ .x = x, .y = m.yb - side, .w = side, .h = side };
        const asked = it.ask != .none and l.confirm == it.ask;
        const edge = if (asked) warn else theme.outline;
        ui.boxEdge(0, r, side / 2, theme.rgb(tk.base, tk.glass_a), edge);
        _ = ui.button(it.id, r, side / 2);
        ui.icon(ui_mod.centered(r, 16 * u, 16 * u), it.icon, ink);
    }
}

// --- bottom row (both stages) ------------------------------------------------------

fn bottomRow(ui: *Ui, l: *Lock, m: Metrics, tk: Tokens, under: u24, auth: bool) void {
    const u = m.u;
    const ensure = theme.ensureContrast;
    const bg = theme.mixHex(under, tk.base, tk.glass_a);
    const ink_hex = ensure(tk.ink, bg, 4.5);
    const ink = theme.rgb(ink_hex, 1);
    const ink2 = theme.rgb(ensure(theme.mixHex(tk.ink, bg, 0.3), bg, 4.5), 1);
    const sh = l.shell;

    // Status pill: keyboard layout, network, battery. A missing source hides
    // its item. No item: no pill.
    var code_buf: [4]u8 = undefined;
    const code = l.layoutCode(&code_buf);
    const net_icon: ?ui_mod.Icon = if (!sh.net.known) null else switch (sh.net.kind) {
        .wifi => .wifi,
        .ethernet => .ethernet,
        .none => .wifi_off,
    };
    const bat = l.battery;
    const bat_s = if (bat.present) ui.fmt("{d}%", .{bat.percent}) else "";
    const gap = 12 * u;
    const code_w = if (code.len > 0) ui.textWidth(code, 13 * u, .bold) else 0;
    const bat_w = if (bat.present) 22 * u + ui.textWidth(bat_s, 13 * u, .medium) else 0;
    var inner: f32 = 0;
    for ([_]f32{ code_w, if (net_icon != null) 16 * u else 0, bat_w }) |w| {
        if (w > 0) inner += w + (if (inner > 0) gap else 0);
    }
    const power_w: f32 = if (auth) 3 * 36 * u + 2 * 8 * u + 12 * u else 0;
    if (inner > 0) {
        const w = inner + 32 * u;
        const r: Rect = .{ .x = m.w - m.m - power_w - w, .y = m.yb - 36 * u, .w = w, .h = 36 * u };
        pill(ui, r, tk);
        var x = r.x + 16 * u;
        if (code.len > 0) {
            const cr: Rect = .{ .x = x, .y = r.y, .w = code_w + 2, .h = r.h };
            ui.label(cr, code, 13 * u, ink, .bold, .start);
            x += code_w + gap;
        }
        if (net_icon) |ic| {
            ui.icon(.{ .x = x, .y = r.y + 10 * u, .w = 16 * u, .h = 16 * u }, ic, ink);
            x += 16 * u + gap;
        }
        if (bat.present) {
            ui.icon(.{ .x = x, .y = r.y + 10 * u, .w = 16 * u, .h = 16 * u }, .battery, ink);
            const tr: Rect = .{ .x = x + 22 * u, .y = r.y, .w = bat_w, .h = r.h };
            ui.label(tr, bat_s, 13 * u, ink, .medium, .start);
        }
    }

    // Media mini control.
    if (!sh.media.present()) return;
    const mw = @min(312 * u, m.w - 2 * m.m);
    const narrow = m.w < 960 * u;
    const mx = if (narrow) m.cx - mw / 2 else m.m;
    const my = if (narrow) m.yb - 52 * u - 56 * u else m.yb - 56 * u;
    const r: Rect = .{ .x = mx, .y = my, .w = mw, .h = 56 * u };
    pill(ui, r, tk);
    const acc = ensure(tk.accent, bg, 3.0);
    const disc: Rect = .{ .x = r.x + 8 * u, .y = r.y + 8 * u, .w = 40 * u, .h = 40 * u };
    ui.box(0, disc, 20 * u, theme.rgb(acc, 1));
    const on_acc = theme.rgb(ensure(tk.on_accent, acc, 3.0), 1);
    ui.icon(ui_mod.centered(disc, 16 * u, 16 * u), .music, on_acc);
    const text_w = mw - 60 * u - 104 * u;
    const title_r: Rect = .{ .x = r.x + 60 * u, .y = r.y + 10 * u, .w = text_w, .h = 18 * u };
    ui.fitted(title_r, sh.media.title(), 13 * u, ink, .bold, .start);
    const artist_r: Rect = .{ .x = r.x + 60 * u, .y = r.y + 29 * u, .w = text_w, .h = 17 * u };
    ui.fitted(artist_r, sh.media.artistText(), 12 * u, ink2, .regular, .start);
    const play: ui_mod.Icon = if (sh.media.playing()) .pause else .play;
    const ctl = [_]struct { id: u32, icon: ui_mod.Icon }{
        .{ .id = lock.id_media_prev, .icon = .previous },
        .{ .id = lock.id_media_play, .icon = play },
        .{ .id = lock.id_media_next, .icon = .next },
    };
    for (ctl, 0..) |it, i| {
        const k: f32 = @floatFromInt(i);
        const bx = r.x + mw - 102 * u + k * 32 * u;
        const br: Rect = .{ .x = bx, .y = r.y + 14 * u, .w = 28 * u, .h = 28 * u };
        if (auth) _ = ui.button(it.id, br, 14 * u);
        ui.icon(ui_mod.centered(br, 16 * u, 16 * u), it.icon, ink);
    }
}

// --- pictures ---------------------------------------------------------------------

/// Upload a decoded picture into this canvas once. True when it can be drawn.
pub fn picture(ui: *Ui, key: []const u8, image: ?images.Image) bool {
    if (ui.canvas.atlas.pictureSize(key) == null) {
        const img = image orelse return false;
        ui.canvas.atlas.picture(key, .{
            .format = .rgba8,
            .width = img.width,
            .height = img.height,
            .bytes = img.pixels,
        }) catch return false;
    }
    if (ui.canvas.pictureUse(key) != null) return true;
    ui.retry = true;
    return false;
}

/// Sharp mode: the wallpaper at the device resolution of this output, cut
/// into tiles (the BC7 cache of the desktop wallpaper, else RGBA).
fn loadTiles(ui: *Ui, l: *Lock, sc: *Screen, m: Metrics) void {
    if (sc.tiles.state != .none) return;
    sc.tiles.state = .failed;
    const path = l.wallPath();
    if (path.len == 0) return;
    const gpa = l.shell.gpa;
    const dw: u32 = @intFromFloat(@round(m.w * ui.scale));
    const dh: u32 = @intFromFloat(@round(m.h * ui.scale));
    defer memory.trimHeap();
    if (wallpaper.loadCached(gpa, path, dw, dh)) |cached| {
        var t = cached;
        defer t.deinit(gpa);
        if (uploadTiles(ui, l, sc, &t)) return;
    }
    var t = wallpaper.decodeFileRgba(gpa, path, dw, dh) catch return;
    defer t.deinit(gpa);
    _ = uploadTiles(ui, l, sc, &t);
}

fn uploadTiles(ui: *Ui, l: *Lock, sc: *Screen, t: *const wallpaper.Tiles) bool {
    if (t.list.len == 0) return false;
    const fmt: zui.Format = if (t.bc7) .bc7 else .rgba8;
    for (t.list, 0..) |img, i| {
        ui.canvas.atlas.picture(tileKey(ui, l, i), .{
            .format = fmt,
            .width = img.width,
            .height = img.height,
            .levels = 1,
            .bytes = img.pixels,
        }) catch return false;
    }
    if (ui.canvas.atlas.pictureSize(tileKey(ui, l, t.list.len - 1)) == null) return false;
    sc.tiles = .{
        .state = .ready,
        .width = t.width,
        .height = t.height,
        .cols = t.cols,
        .rows = t.rows,
        .tile_w = t.tile_w,
        .tile_h = t.tile_h,
    };
    return true;
}

fn tileKey(ui: *Ui, l: *const Lock, i: usize) []const u8 {
    return ui.fmt("lock:tile:{d}:{d}", .{ l.wall_gen, i });
}

fn drawTiles(ui: *Ui, l: *Lock, ts: TileSet) void {
    if (ts.state != .ready) return;
    const n = ts.cols * ts.rows;
    // Draw the tiles when each tile is on the GPU. Until then the scene
    // shows the picture below.
    for (0..n) |i| {
        if (ui.canvas.pictureUse(tileKey(ui, l, i)) == null) {
            ui.retry = true;
            return;
        }
    }
    const s = ui.scale;
    for (0..n) |i| {
        const side = [2]u32{ ts.tile_w, ts.tile_h };
        const r = wallpaper.tileRect(ts.width, ts.height, ts.cols, ts.rows, side[0], side[1], i);
        const rect: Rect = .{
            .x = @as(f32, @floatFromInt(r[0])) / s,
            .y = @as(f32, @floatFromInt(r[1])) / s,
            .w = @as(f32, @floatFromInt(r[2])) / s,
            .h = @as(f32, @floatFromInt(r[3])) / s,
        };
        ui.scene.item(0, .{ .picture = .{ .key = tileKey(ui, l, i), .rect = rect, .fit = .fill } });
    }
}

fn cover(ui: *Ui, key: []const u8, r: Rect) void {
    ui.scene.item(0, .{ .picture = .{ .key = key, .rect = r, .fit = .cover } });
}

fn drawSoftwareCursor(ui: *Ui, pos: [2]f32) void {
    const cmds = [_]zui.Command{
        .{ .move = .{ 0, 0 } },
        .{ .line = .{ 0, 17 } },
        .{ .line = .{ 4.2, 13.2 } },
        .{ .line = .{ 7.2, 19.5 } },
        .{ .line = .{ 9.6, 18.3 } },
        .{ .line = .{ 6.6, 12.1 } },
        .{ .line = .{ 12.2, 12.1 } },
        .close,
    };
    ui.push(0, .{ .transform = .{ 1, 0, 0, 1, @round(pos[0]), @round(pos[1]) } });
    ui.scene.item(0, .{ .path = .{
        .commands = &cmds,
        .fill = .{ .color = theme.rgb(0x111216, 0.96) },
        .stroke = .{
            .width = 1.5,
            .color = theme.rgb(0xFFFFFF, 0.98),
            .join = .round,
            .cap = .round,
        },
    } });
    ui.pop();
}

test "metrics follow the design table" {
    const near = std.testing.expectApproxEqAbs;
    const a = Metrics.of(1920, 1080);
    try near(@as(f32, 1.0), a.u, 0.001);
    try near(@as(f32, 183.6), a.c, 0.1);
    try near(@as(f32, 320), a.fw, 0.1);
    const b = Metrics.of(1707, 960);
    try near(@as(f32, 0.889), b.u, 0.001);
    try near(@as(f32, 163.2), b.c, 0.1);
    const p = Metrics.of(1080, 1920);
    try near(@as(f32, 1.0), p.u, 0.001);
    try near(@as(f32, 183.6), p.c, 0.1);
    const wide = Metrics.of(3440, 1440);
    try near(@as(f32, 1.333), wide.u, 0.001);
    try near(@as(f32, 244.8), wide.c, 0.1);
    // A narrow output: the clock and the field stay inside the output.
    const n = Metrics.of(360, 800);
    try std.testing.expect(n.c <= 0.36 * 360 + 0.01);
    try std.testing.expect(n.fw <= 360 - 64 * n.u + 0.01);
    try std.testing.expect(n.hero_bottom < n.y_avatar + n.h);
}

test "cellRange finds the lightest and the darkest cell" {
    // 320 x 180 image: black, with a white block at the top left.
    var px: [320 * 180 * 4]u8 = @splat(0);
    for (0..40) |y| for (0..40) |x| {
        const at = (y * 320 + x) * 4;
        px[at] = 255;
        px[at + 1] = 255;
        px[at + 2] = 255;
    };
    const img: images.Image = .{ .width = 320, .height = 180, .pixels = &px };
    const all = cellRange(img, 1920, 1080, .{ .x = 0, .y = 0, .w = 1920, .h = 1080 });
    try std.testing.expectEqual(@as(u24, 0xFFFFFF), all.light);
    try std.testing.expectEqual(@as(u24, 0x000000), all.dark);
    const right = cellRange(img, 1920, 1080, .{ .x = 960, .y = 0, .w = 960, .h = 1080 });
    try std.testing.expectEqual(@as(u24, 0x000000), right.light);
    try std.testing.expectEqual(@as(u24, 0xFFFFFF), all.worst(0xF5F7FA));
    try std.testing.expectEqual(@as(u24, 0x000000), all.worst(0x18171A));
}
