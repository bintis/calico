// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! User and session choice of the lock screen. At boot the lock screen is
//! also the login screen.
//! - The choice shows only when the seat launcher can start another user or
//!   another session (services/login.zig, Login.can_switch). Without the
//!   launcher the lock screen works as before: it unlocks this session.
//! - The same user and the same session: the password unlocks this session.
//! - Another user or another session: the root login service checks the
//!   password of the chosen user and starts the chosen session. This session
//!   stays locked until it ends.
//! State helpers for lock.zig and the drawing for lock_view.zig.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const images = @import("../core/images.zig");
const proc = @import("../core/proc.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const login_mod = @import("../services/login.zig");
const auth_mod = @import("../services/auth.zig");
const lock = @import("lock.zig");
const view = @import("lock_view.zig");
const Lock = lock.Lock;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// Hit ids. A user chip and a menu row add their index.
pub const id_user: u32 = 0x7740;
pub const id_session: u32 = 0x7750;
pub const id_session_item: u32 = 0x7760;

/// Texture key of the small photo of user {index} (generation {photo_gen}).
pub const photo_fmt = "lock:user:{d}:{d}";
const photo_side: u32 = 96;

pub fn isControl(id: u32) bool {
    return (id >= id_user and id < id_user + login_mod.max_users) or id == id_session or
        (id >= id_session_item and id < id_session_item + login_mod.max_sessions);
}

/// Read the users, the sessions and the launcher state. Called at each lock
/// after the auth user is set to the process user.
pub fn load(l: *Lock, self_user: []const u8) void {
    l.login.load(l.shell.gpa, self_user);
    l.auth.setHandoff("");
    l.handoff_sent = false;
}

/// Pick user i. The password field then checks this user.
pub fn selectUser(l: *Lock, i: usize) bool {
    const lg = &l.login;
    if (!lg.showUsers() or i >= lg.user_count) return false;
    if (l.auth.busy() or l.handoff_sent) return false;
    lg.menu_open = false;
    if (i != lg.user) {
        lg.user = @intCast(i);
        l.auth.setUser(lg.selectedUser().name.slice());
        l.clearPassword();
        l.message = .none;
        const gpa = l.shell.gpa;
        if (l.avatar) |img| img.deinit(gpa);
        l.avatar = loadAvatar(l);
        l.avatar_gen +%= 1;
    }
    l.invalidateCard();
    return true;
}

/// Pick session i of the session list.
pub fn selectSession(l: *Lock, i: usize) bool {
    const lg = &l.login;
    if (!lg.showSessions() or i >= lg.session_count) return false;
    if (l.auth.busy() or l.handoff_sent) return false;
    lg.session = @intCast(i);
    lg.menu_open = false;
    if (l.message == .switch_failed) l.message = .none;
    l.invalidateCard();
    return true;
}

/// A left-button release in the password stage. True: the login choice
/// used the click (an open menu closes at any click).
pub fn release(l: *Lock, id: u32) bool {
    const lg = &l.login;
    if (l.handoff_sent) return true;
    if (id == id_session) {
        if (lg.showSessions() and !l.auth.busy()) lg.menu_open = !lg.menu_open;
        l.invalidateCard();
        return true;
    }
    if (lg.menu_open) {
        lg.menu_open = false;
        if (id >= id_session_item) _ = selectSession(l, id - id_session_item);
        l.invalidateCard();
        return true;
    }
    if (id >= id_user and id < id_user + login_mod.max_users) {
        _ = selectUser(l, id - id_user);
        l.focusField();
        return true;
    }
    return false;
}

/// Esc closes the session menu first. True when it did.
pub fn escape(l: *Lock) bool {
    if (!l.login.menu_open) return false;
    l.login.menu_open = false;
    l.invalidateCard();
    return true;
}

/// The session id to start for the submit, or "" to unlock this session.
pub fn target(l: *const Lock) []const u8 {
    if (!l.login.can_switch or !l.login.differs()) return "";
    const s = l.login.selectedSession() orelse return "";
    return s.id.slice();
}

/// The result of a handoff check. True when handled here: this session
/// stays locked (it ends soon) or the login service is missing.
pub fn result(l: *Lock, ok: bool) bool {
    if (!l.auth.handoff()) return false;
    const outcome = l.auth.outcome;
    l.auth.setHandoff("");
    if (ok) {
        l.handoff_sent = true;
        l.fails = 0;
        l.message = .starting;
        l.login.menu_open = false;
        l.invalidateCard();
        return true;
    }
    if (outcome != .unavailable) return false;
    l.message = .switch_failed;
    l.invalidateCard();
    return true;
}

/// The name on the password stage when another user is chosen.
pub fn otherLabel(l: *const Lock) ?[]const u8 {
    const lg = &l.login;
    if (lg.user_count == 0 or lg.user == lg.self_user) return null;
    const u = lg.selectedUser();
    return if (u.label.len > 0) u.label.slice() else u.name.slice();
}

/// The hint line: signing in ends this session.
pub fn endsSession(l: *const Lock) bool {
    return l.login.can_switch and l.login.differs() and !l.handoff_sent;
}

/// The photo of the chosen user: the profile photo setting (own user only),
/// ~/.face, ~/.face.icon or the AccountsService icon.
pub fn loadAvatar(l: *Lock) ?images.Image {
    const lg = &l.login;
    if (lg.user_count == 0 or lg.user == lg.self_user) return selfPhoto(l, 128);
    const u = lg.selectedUser();
    return images.loadUserAvatar(l.shell.gpa, "", u.name.slice(), u.home.slice(), 128);
}

fn selfPhoto(l: *Lock, side: u32) ?images.Image {
    var buf: [128]u8 = undefined;
    const user = auth_mod.currentProcessUser(&buf);
    const custom = l.shell.config.current.profile.avatar_path.slice();
    return images.loadUserAvatar(l.shell.gpa, custom, user, proc.env("HOME", ""), side);
}

/// Decode the small photos of the user list (only when the list shows).
pub fn loadPhotos(l: *Lock) void {
    dropPhotos(l);
    l.photo_gen +%= 1;
    const lg = &l.login;
    if (!lg.showUsers()) return;
    for (lg.userList(), 0..) |u, i| {
        l.photos[i] = if (i == lg.self_user)
            selfPhoto(l, photo_side)
        else
            images.loadUserAvatar(l.shell.gpa, "", u.name.slice(), u.home.slice(), photo_side);
    }
}

pub fn dropPhotos(l: *Lock) void {
    for (&l.photos) |*p| {
        if (p.*) |img| img.deinit(l.shell.gpa);
        p.* = null;
    }
}

/// True when each decoded photo is in the atlas of this canvas.
pub fn photosUploaded(l: *const Lock, atlas: anytype) bool {
    var buf: [64]u8 = undefined;
    for (l.photos, 0..) |p, i| {
        if (p == null) continue;
        const key = std.fmt.bufPrint(&buf, photo_fmt, .{ i, l.photo_gen }) catch continue;
        if (atlas.pictureSize(key) == null) return false;
    }
    return true;
}

/// Part of "lock status".
pub fn status(l: *const Lock, buf: []u8) []const u8 {
    const lg = &l.login;
    const user = if (lg.user_count > 0) lg.selectedUser().name.slice() else "-";
    const session = if (lg.selectedSession()) |s| s.id.slice() else "-";
    const fmt = "switch={} users={d} sessions={d} user={s} session={s} menu={} handoff={}";
    return std.fmt.bufPrint(buf, fmt, .{
        lg.can_switch, lg.user_count, lg.session_count, user, session, lg.menu_open, l.handoff_sent,
    }) catch "";
}

/// Control commands "lock user NAME" and "lock session ID". True when the
/// command is one of them (the answer is written).
pub fn command(l: *Lock, rest: []const u8, w: *std.Io.Writer) bool {
    const is_user = std.mem.startsWith(u8, rest, "user ");
    const is_session = std.mem.startsWith(u8, rest, "session ");
    if (!is_user and !is_session) return false;
    const arg = std.mem.trim(u8, rest[if (is_user) 5 else 8 ..], " \t\r\n");
    const lg = &l.login;
    const ok = l.active() and if (is_user)
        (if (lg.findUser(arg)) |i| selectUser(l, i) else false)
    else
        (if (lg.findSession(arg)) |i| selectSession(l, i) else false);
    w.writeAll(if (ok) "ok\n" else "error: not a choice of the login screen\n") catch {};
    return true;
}

// --- drawing ------------------------------------------------------------------------

/// The user list below the password field: one chip per user. The chosen
/// user has an accent ring.
pub fn drawUsers(ui: *Ui, l: *const Lock, m: view.Metrics, tk: view.Tokens, under: u24) void {
    const lg = &l.login;
    if (!lg.showUsers()) return;
    const u = m.u;
    const ensure = theme.ensureContrast;
    const ink = theme.rgb(ensure(tk.ink, under, 4.5), 1);
    const ink2 = theme.rgb(ensure(theme.mixHex(tk.ink, under, 0.24), under, 4.5), 1);
    const acc = ensure(tk.accent, under, 3.0);
    const letter = theme.rgb(ensure(tk.on_accent, acc, 4.5), 1);
    const n: f32 = @floatFromInt(lg.user_count);
    const d = 44 * u;
    const pitch = @min(84 * u, (m.w - 32 * u) / n);
    const top = m.y_field + m.fh + 64 * u;
    const x0 = m.cx - pitch * n / 2;
    for (lg.userList(), 0..) |usr, i| {
        const cell_x = x0 + pitch * @as(f32, @floatFromInt(i));
        const av: Rect = .{ .x = cell_x + (pitch - d) / 2, .y = top, .w = d, .h = d };
        const chosen = i == lg.user;
        const hit: Rect = .{
            .x = cell_x + 2 * u,
            .y = top - 6 * u,
            .w = pitch - 4 * u,
            .h = d + 32 * u,
        };
        _ = ui.button(id_user + @as(u32, @intCast(i)), hit, 14 * u);
        const key = ui.fmt(photo_fmt, .{ i, l.photo_gen });
        const label = if (usr.label.len > 0) usr.label.slice() else usr.name.slice();
        if (view.picture(ui, key, l.photos[i])) {
            ui.scene.item(0, .{ .picture = .{
                .key = key,
                .rect = av,
                .fit = .cover,
                .radii = @splat(d / 2),
            } });
        } else {
            ui.box(0, av, d / 2, theme.rgb(acc, 1));
            ui.label(av, view.initial(label), 18 * u, letter, .bold, .center);
        }
        const ring = if (chosen) theme.rgb(acc, 1) else theme.rgb(ensure(tk.ink, under, 4.5), 0.28);
        const ring_r = ui_mod.inset(av, -3 * u);
        ui.ring(ring_r, ring_r.w / 2, if (chosen) 2 * u else 1 * u, &.{
            .{ .color = ring, .position = 0 },
            .{ .color = ring, .position = 1 },
        });
        const name_y = top + d + 6 * u;
        const name_r: Rect = .{ .x = cell_x + 4 * u, .y = name_y, .w = pitch - 8 * u, .h = 18 * u };
        const weight: ui_mod.Weight = if (chosen) .bold else .medium;
        ui.fitted(name_r, label, 12 * u, if (chosen) ink else ink2, weight, .center);
    }
}

/// The session pill in the bottom row and, when open, its menu above it.
pub fn drawSessions(ui: *Ui, l: *const Lock, m: view.Metrics, tk: view.Tokens, under: u24) void {
    const lg = &l.login;
    if (!lg.showSessions()) return;
    const s = lg.selectedSession() orelse return;
    const u = m.u;
    const ensure = theme.ensureContrast;
    const bg = theme.mixHex(under, tk.base, tk.glass_a);
    const ink = theme.rgb(ensure(tk.ink, bg, 4.5), 1);
    const ink2 = theme.rgb(ensure(theme.mixHex(tk.ink, bg, 0.3), bg, 4.5), 1);
    const acc = theme.rgb(ensure(tk.accent, bg, 3.0), 1);
    const tw = @min(ui.textWidth(s.name.slice(), 13 * u, .medium), 160 * u);
    const w = tw + 16 * u + 16 * u + 4 * 10 * u;
    // Narrow outputs: one row above the bottom row (and above the media pill).
    const narrow = m.w < 960 * u;
    const lift: f32 = if (!narrow) 0 else if (l.shell.media.present()) 116 * u else 52 * u;
    const r: Rect = .{ .x = m.cx - w / 2, .y = m.yb - 36 * u - lift, .w = w, .h = 36 * u };
    view.pill(ui, r, tk);
    _ = ui.button(id_session, r, r.h / 2);
    ui.icon(.{ .x = r.x + 14 * u, .y = r.y + 10 * u, .w = 16 * u, .h = 16 * u }, .monitor, ink2);
    const tr: Rect = .{ .x = r.x + 38 * u, .y = r.y, .w = tw + 2 * u, .h = r.h };
    ui.fitted(tr, s.name.slice(), 13 * u, ink, .medium, .start);
    const chev: ui_mod.Icon = if (lg.menu_open) .chevron_down else .chevron_up;
    ui.icon(.{ .x = r.x + r.w - 30 * u, .y = r.y + 10 * u, .w = 16 * u, .h = 16 * u }, chev, ink2);
    if (!lg.menu_open) return;

    // The menu: a glass panel with one row per session.
    var widest: f32 = 0;
    for (lg.sessionList()) |x| widest = @max(widest, ui.textWidth(x.name.slice(), 13 * u, .medium));
    const row = 36 * u;
    const mw = @max(w, @min(widest, 260 * u) + 72 * u);
    const mh = row * @as(f32, @floatFromInt(lg.session_count)) + 12 * u;
    const mr: Rect = .{ .x = m.cx - mw / 2, .y = r.y - 8 * u - mh, .w = mw, .h = mh };
    ui.boxEdge(0, mr, 18 * u, theme.rgb(tk.base, @max(tk.glass_a, 0.86)), theme.outline);
    const title_r: Rect = .{ .x = mr.x, .y = mr.y - 26 * u, .w = mr.w, .h = 20 * u };
    const t_ink = theme.rgb(ensure(tk.ink, under, 4.5), 1);
    ui.fitted(title_r, i18n.t("surfaces.lock.session"), 12 * u, t_ink, .medium, .center);
    for (lg.sessionList(), 0..) |x, i| {
        const y = mr.y + 6 * u + row * @as(f32, @floatFromInt(i));
        const rr: Rect = .{ .x = mr.x + 6 * u, .y = y, .w = mr.w - 12 * u, .h = row };
        _ = ui.button(id_session_item + @as(u32, @intCast(i)), rr, 12 * u);
        const chosen = i == lg.session;
        const lr: Rect = .{ .x = rr.x + 12 * u, .y = rr.y, .w = rr.w - 48 * u, .h = rr.h };
        ui.fitted(lr, x.name.slice(), 13 * u, ink, if (chosen) .bold else .medium, .start);
        const check_x = rr.x + rr.w - 28 * u;
        const check_r: Rect = .{ .x = check_x, .y = rr.y + 10 * u, .w = 16 * u, .h = 16 * u };
        if (chosen) ui.icon(check_r, .check, acc);
    }
}
