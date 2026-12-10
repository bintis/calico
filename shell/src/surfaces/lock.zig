// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The lock screen ("Quiet glass"). ext-session-lock-v1: one full-screen lock
//! surface per output.
//! This file has the state and the input. lock_view.zig draws the surface.
//!
//! Two stages. Idle: wallpaper, date and a large clock. Auth (after a key, a
//! click or a pointer movement): avatar, name and one password field. The
//! output with the pointer shows the full UI; each other output shows the
//! clock only.
//!
//! Triggers: the control command "lock" (Super+L), the power popup, the idle
//! timeout (ext-idle-notify-v1, services/idle.zig), --lock-on-start (D24),
//! and a restart after a crash while locked (marker file).
//! Safety:
//! - When the shell exits or crashes while locked, the compositor keeps the
//!   session locked (protocol). The marker $XDG_RUNTIME_DIR/calico-shell/locked
//!   makes the next shell process take the lock again
//!   (misc:allow_session_lock_restore in Hyprland).
//! - The password is never logged; the key trace is off while locked. The
//!   field buffer is set to zero after each submit, Esc and unlock.
//! - The shell does not lock when no password check can succeed
//!   (services/auth.zig available()), so the user cannot be locked out.
//! - The wait time after wrong passwords is a UI delay only. PAM is unchanged.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const calendar = @import("../core/calendar.zig");
const linux = std.os.linux;
const c = @import("c");
const zui = @import("zui");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const loop_mod = @import("../core/loop.zig");
const clock = @import("../core/clock.zig");
const files = @import("../core/files.zig");
const images = @import("../core/images.zig");
const memory = @import("../core/memory.zig");
const proc = @import("../core/proc.zig");
const control = @import("../core/control.zig");
const wallpaper = @import("../services/wallpaper.zig");
const ui_mod = @import("../ui/ui.zig");
const Auth = @import("../services/auth.zig").Auth;
const auth_mod = @import("../services/auth.zig");
const Idle = @import("../services/idle.zig").Idle;
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const battery_mod = @import("../services/battery.zig");
const view = @import("lock_view.zig");
const lock_login = @import("lock_login.zig");
const login_mod = @import("../services/login.zig");

pub const Options = struct {
    /// Lock after this idle time (0: no idle lock). --lock-after MIN
    lock_after_ms: u64 = 10 * std.time.ms_per_min,
    /// Turn the outputs off after this more idle time (0: never). --screen-off-after MIN
    screen_off_after_ms: u64 = 0,
    /// D24: lock at the first start in a session. --lock-on-start
    on_start: bool = false,
    /// The timeouts came from the command line: the settings file does not change them.
    lock_after_cli: bool = false,
    screen_off_cli: bool = false,
};

pub const State = enum { unlocked, locking, locked, unlocking };
pub const Message = enum { none, wrong, failed, starting, switch_failed };
pub const Stage = enum { idle, auth };
pub const PowerAsk = enum { none, restart, power_off };

/// Texture width of the heavy blur (password stage, busy wallpaper). zui
/// keeps pictures in texture arrays by size class (128, 256, 512, 1024 px).
/// The widths below keep the VRAM of the lock surface small: one 512 px
/// array (light blur) and one 128 px array (heavy blur, avatar).
const heavy_width: u32 = 128;
/// Texture width of the light blur (idle stage, default). The blur removes
/// the detail that a larger texture can hold. The sharp mode uses tiles.
const soft_width: u32 = 512;
const caret_blink_ms: u64 = 520;
const idle_return_ns: u64 = 30 * std.time.ns_per_s;
const wrong_show_ns: u64 = 3 * std.time.ns_per_s;
const confirm_ns: u64 = 3 * std.time.ns_per_s;
/// Pointer movement (logical px) that opens the password stage.
const wake_distance: f32 = 24;

pub const id_field: u32 = 0x7700;
pub const id_submit: u32 = 0x7701;
pub const id_switch_greeter: u32 = 0x7712;
pub const id_suspend: u32 = 0x7720;
pub const id_restart: u32 = 0x7721;
pub const id_power_off: u32 = 0x7722;
pub const id_media_prev: u32 = 0x7730;
pub const id_media_play: u32 = 0x7731;
pub const id_media_next: u32 = 0x7732;

pub const Screen = struct {
    lock: *Lock = undefined,
    slot: u32 = 0,
    surface: ?*Surface = null,
    pointer_pos: ?[2]f32 = null,
    veil_active: bool = false,
    /// Lightest and darkest wallpaper cells of the text regions (design
    /// section 4.2). Null: measure at the next build.
    cells: ?view.Cells = null,
    /// The hero region has a high cell contrast: heavy blur in the idle stage.
    busy: bool = false,
    /// Values of the last build (control command "lock status", tests).
    report: view.Report = .{},
    /// Sharp mode: the wallpaper tiles of this output (device resolution).
    tiles: view.TileSet = .{},
    /// Start point of the pointer movement that opens the password stage.
    pointer_origin: ?[2]f32 = null,
};

pub const Lock = struct {
    shell: *Shell,
    options: Options,
    manager: ?*c.struct_ext_session_lock_manager_v1 = null,
    session: ?*c.struct_ext_session_lock_v1 = null,
    state: State = .unlocked,
    unlock_pending: bool = false,
    screens: [8]Screen = @splat(.{}),
    card_slot: ?u32 = null,
    auth: Auth = undefined,
    idle: Idle = undefined,
    password: [auth_mod.max_secret]u8 = @splat(0),
    password_len: usize = 0,
    /// Dots shown while a check runs (the buffer is already zero then).
    checking_dots: usize = 0,
    message: Message = .none,
    caps: bool = false,
    wall: ?images.Image = null,
    avatar: ?images.Image = null,
    avatar_gen: u32 = 0,
    display: config.FixedText(128) = .{},
    waiters: [4]i32 = @splat(-1),
    wait_timer: timer_mod.Timer = .{},
    unlock_timer: timer_mod.Timer = .{},
    caret_timer: timer_mod.Timer = .{},
    caret_on: bool = true,
    field_focused: bool = true,
    has_dm_tool: bool = false,
    /// Idle: clock only. Auth: avatar, name and password field (design 7).
    stage: Stage = .idle,
    /// The parts of the previous stage stay in the scene for the fade-out.
    leaving: bool = false,
    leave_timer: timer_mod.Timer = .{},
    /// One tick each second in the auth stage: wait text, confirm label, the
    /// return to the idle stage.
    second_timer: timer_mod.Timer = .{},
    last_input_ns: u64 = 0,
    /// Wrong passwords in sequence (design 7.5).
    fails: u8 = 0,
    wait_until_ns: u64 = 0,
    waiting: bool = false,
    confirm: PowerAsk = .none,
    confirm_until_ns: u64 = 0,
    /// A click that opened the auth stage must not also press a control.
    swallow_release: bool = false,
    /// Light blur (or sharp) wallpaper of the idle stage. `wall` is the
    /// heavy blur. Both are freed after the upload and the measurement.
    soft: ?images.Image = null,
    sharp: bool = false,
    wall_sig: u64 = 0,
    battery: battery_mod.State = .{},
    layouts: config.FixedText(64) = .{},
    group: u32 = 0,

    wrong_ns: u64 = 0,
    wall_gen: u32 = 0,
    /// The fade-in of a new lock surface is active.
    intro_timer: timer_mod.Timer = .{},
    wall_path: [std.fs.max_path_bytes]u8 = undefined,
    wall_path_len: usize = 0,
    /// User and session choice of the login screen (design 15).
    login: login_mod.Login = .{},
    /// The login service accepted the choice: this session ends soon.
    handoff_sent: bool = false,
    /// Small photos of the user list (null: the initial).
    photos: [login_mod.max_users]?images.Image = @splat(null),
    photo_gen: u32 = 0,

    /// The lock must not move after init.
    pub fn init(l: *Lock, shell: *Shell, options: Options) !void {
        l.* = .{ .shell = shell, .options = options };
        for (&l.screens, 0..) |*sc, i| sc.* = .{ .lock = l, .slot = @intCast(i) };
        try l.auth.init(&shell.loop, l, authDone);
        l.idle = .{ .shell = shell, .context = l, .on_idle = idled };
        try l.wait_timer.init(&shell.loop, l, onWaitTimeout);
        try l.unlock_timer.init(&shell.loop, l, onUnlockFaded);
        try l.caret_timer.init(&shell.loop, l, onCaretTick);
        try l.leave_timer.init(&shell.loop, l, onLeaveDone);
        try l.second_timer.init(&shell.loop, l, onSecond);
        try l.intro_timer.init(&shell.loop, l, onIntroDone);
        l.has_dm_tool = dmToolPath() != null; l.readDisplayName();
    }

    pub fn deinit(l: *Lock) void {
        // The session lock object is left alone: a locked session stays
        // locked when the shell exits (the next shell takes it again).
        l.caret_timer.cancel(); l.destroyScreens(); l.replyWaiters("error: shell exits\n");
        l.idle.deinit(); l.auth.deinit();
        l.wait_timer.deinit(&l.shell.loop); l.unlock_timer.deinit(&l.shell.loop);
        l.caret_timer.deinit(&l.shell.loop); l.leave_timer.deinit(&l.shell.loop);
        l.second_timer.deinit(&l.shell.loop); l.intro_timer.deinit(&l.shell.loop);
        l.clearPassword(); l.dropImages();
    }

    pub fn bind(l: *Lock, registry: ?*c.struct_wl_registry, name: u32, id: []const u8) bool {
        if (std.mem.eql(u8, id, "ext_session_lock_manager_v1")) {
            l.manager = @ptrCast(c.wl_registry_bind(registry, name, &c.ext_session_lock_manager_v1_interface, 1));
            return true;
        }
        return l.idle.bind(registry, name, id);
    }

    pub fn start(l: *Lock) void {
        const lock_ms = l.options.lock_after_ms;
        const off_ms = if (l.options.screen_off_after_ms > 0) lock_ms + l.options.screen_off_after_ms else 0;
        l.idle.start(lock_ms, off_ms);
        var buffer: [256]u8 = undefined;
        const was_locked = markerExists(&buffer, "locked");
        const first = !markerExists(&buffer, "session-started");
        markerWrite(&buffer, "session-started");
        if (was_locked or (l.options.on_start and first)) {
            const why = if (was_locked) "restore after a restart while locked" else "first start in the session (D24)";
            l.shell.trace.event(loop_mod.nowNs(), "lock", why);
            _ = l.lockNow();
        }
    }

    pub fn setTimeouts(l: *Lock, lock_ms: u64, off_ms: u64) void {
        if (lock_ms == l.options.lock_after_ms and off_ms == l.options.screen_off_after_ms) return;
        l.options.lock_after_ms = lock_ms;
        l.options.screen_off_after_ms = off_ms;
        l.idle.restart(lock_ms, if (off_ms > 0) lock_ms + off_ms else 0);
    }

    pub fn active(l: *const Lock) bool {
        return l.state != .unlocked;
    }

    /// Lock the session. Returns false when locking is not possible.
    pub fn lockNow(l: *Lock) bool {
        if (l.state == .unlocking) {
            l.unlock_timer.cancel();
            l.finishUnlock();
        }
        if (l.state != .unlocked) return true;
        const sh = l.shell;
        const manager = l.manager orelse {
            std.debug.print("calico-shell: no ext_session_lock_manager_v1: cannot lock\n", .{});
            return false;
        };
        const test_pw = proc.env("CALICO_TEST_LOCK_PASSWORD", "").len > 0;
        if (!l.auth.available() and !test_pw) {
            std.debug.print("calico-shell: lock refused: no password check available\n", .{});
            sh.trace.event(loop_mod.nowNs(), "lock", "refused: no password check");
            return false;
        }
        const session = c.ext_session_lock_manager_v1_lock(manager) orelse return false;
        _ = c.ext_session_lock_v1_add_listener(session, &session_listener, l);
        l.session = session; l.state = .locking; l.unlock_pending = false;
        l.message = .none; l.field_focused = true; l.caret_on = true;
        l.has_dm_tool = dmToolPath() != null; l.stage = .idle; l.leaving = false;
        l.fails = 0; l.wait_until_ns = 0; l.waiting = false; l.confirm = .none;
        l.swallow_release = false; l.battery = battery_mod.read();
        sh.comp.call(.keyboardLayouts, .{&l.layouts});
        l.group = l.layoutGroup(); l.clearPassword(); l.caps = l.capsActive();
        var self_buf: [128]u8 = undefined;
        const self_user = auth_mod.currentProcessUser(&self_buf);
        if (self_user.len > 0) l.auth.setUser(self_user);
        l.readDisplayName(); lock_login.load(l, self_user);
        sh.popup.close(); sh.launcher.destroyNow(); sh.clipboard_ui.close();
        sh.context_menu.close(); sh.traymenu.close(); sh.ws_hover.close();
        sh.preview.destroyNow();
        sh.edit_mode.close(false);
        for (sh.surfaces.items) |sf| if (sf.lock_surface == null) sf.closeCanvas();
        sh.icons.dropCache(); sh.trimMemory(); l.loadImages(true);
        const foc = sh.focusedOutput();
        l.card_slot = if (foc) |o| (if (!sh.excluded(o)) slotOf(sh, o) else null) else null;
        for (&sh.outputs, 0..) |*o, i| if (o.used) l.createScreen(o, @intCast(i));
        if (l.card_slot == null) l.pickCard();
        var buffer: [256]u8 = undefined;
        markerWrite(&buffer, "locked");
        sh.trace.event(loop_mod.nowNs(), "lock", "locking");
        return true;
    }

    fn createScreen(l: *Lock, o: *Output, slot: u32) void {
        const session = l.session orelse return;
        const sc = &l.screens[slot];
        if (sc.surface != null) return;
        sc.pointer_pos = null;
        const view_cb: surface_mod.View = .{ .context = sc, .build = view.build, .event = event };
        sc.surface = Surface.createLock(l.shell, o, session, view_cb) catch |err| {
            std.debug.print(
                "calico-shell: no lock surface for {s}: {s}\n",
                .{ o.nameText(), @errorName(err) },
            );
            return;
        };
        const s = sc.surface.?;
        s.setInput(null);
        sc.veil_active = ui_mod.animOn();
        sc.cells = null;
        sc.busy = false;
        sc.pointer_origin = null;
        sc.tiles = .{};
        if (sc.veil_active) l.intro_timer.after(220);
        if (sc.veil_active) s.animateAfterBuild(view.tag_intro, .{
            .property = .opacity,
            .from = .{ 1, 1 },
            .to = .{ 0, 0 },
            .duration_ms = 200,
            .curve = theme.out,
        });
        // A new output while locked: the images were freed after the upload.
        const no_images = l.wall == null and l.soft == null;
        if (no_images and l.wall_sig != 0 and l.state == .locked) l.loadImages(false);
    }

    fn pickCard(l: *Lock) void {
        l.card_slot = null;
        for ([2]bool{ false, true }) |allow_ex| for (&l.screens) |*sc| if (sc.surface) |s| {
            if (!allow_ex and l.shell.excluded(&l.shell.outputs[sc.slot])) continue;
            l.card_slot = sc.slot;
            s.invalidate();
            return;
        };
    }

    fn cardSurface(l: *Lock) ?*Surface {
        const slot = l.card_slot orelse return null;
        return l.screens[slot].surface;
    }

    pub fn invalidateCard(l: *Lock) void {
        if (l.cardSurface()) |s| s.invalidate();
    }

    pub fn invalidateAll(l: *Lock) void {
        for (&l.screens) |*sc| if (sc.surface) |s| s.invalidate();
    }

    fn destroyScreens(l: *Lock) void {
        for (&l.screens) |*sc| {
            sc.pointer_pos = null;
            if (sc.surface) |s| {
                s.destroy();
                sc.surface = null;
            }
        }
    }

    /// Called for every wl_output.done: a new output while locked gets a
    /// lock surface.
    pub fn outputReady(l: *Lock, o: *Output) void {
        if (l.state != .locking and l.state != .locked) return;
        const slot = slotOf(l.shell, o);
        l.createScreen(o, slot);
        const ex = if (l.card_slot) |cs| l.shell.excluded(&l.shell.outputs[cs]) else true;
        if (!l.shell.excluded(o) and ex) l.moveCard(&l.screens[slot]);
    }

    /// Called before an output is removed.
    pub fn outputGone(l: *Lock, o: *Output) void {
        const slot = slotOf(l.shell, o);
        l.idle.forget(slot);
        const sc = &l.screens[slot];
        sc.pointer_pos = null;
        if (sc.surface) |s| s.destroy();
        sc.surface = null;
        if (l.card_slot == slot) l.pickCard();
    }

    /// The minute tick: clocks, battery, and a changed wallpaper.
    pub fn tick(l: *Lock) void {
        if (!l.active()) return;
        l.battery = battery_mod.read();
        l.checkWallpaper();
        l.invalidateAll();
    }

    /// The keyboard modifiers changed: Caps Lock hint and layout code.
    pub fn modifiers(l: *Lock) void {
        if (!l.active()) return;
        const caps = l.capsActive();
        const group = l.layoutGroup();
        if (caps == l.caps and group == l.group) return;
        l.caps = caps;
        l.group = group;
        l.invalidateCard();
    }

    fn capsActive(l: *Lock) bool {
        const st = l.shell.xkb_state orelse return false;
        return c.xkb_state_mod_name_is_active(st, c.XKB_MOD_NAME_CAPS, c.XKB_STATE_MODS_LOCKED) > 0;
    }

    fn layoutGroup(l: *Lock) u32 {
        const st = l.shell.xkb_state orelse return 0;
        return c.xkb_state_serialize_layout(st, c.XKB_STATE_LAYOUT_EFFECTIVE);
    }

    /// Short code of the active keyboard layout ("us,de" and group 1: "DE").
    /// Empty when Hyprland gave no layout list.
    pub fn layoutCode(l: *const Lock, buf: *[4]u8) []const u8 {
        var it = std.mem.splitScalar(u8, l.layouts.slice(), ',');
        var i: u32 = 0;
        var name: []const u8 = "";
        while (it.next()) |part| : (i += 1) {
            if (i == 0 or i == l.group) name = std.mem.trim(u8, part, " ");
        }
        const n = @min(name.len, 2);
        for (name[0..n], 0..) |ch, k| buf[k] = std.ascii.toUpper(ch);
        return buf[0..n];
    }

    /// Seconds until the field accepts a password again (design 7.5).
    pub fn waitSeconds(l: *const Lock) u32 {
        const now = loop_mod.nowNs();
        if (now >= l.wait_until_ns) return 0;
        return @intCast((l.wait_until_ns - now + std.time.ns_per_s - 1) / std.time.ns_per_s);
    }

    fn touch(l: *Lock) void {
        l.last_input_ns = loop_mod.nowNs();
    }

    /// Idle stage to password stage.
    fn wake(l: *Lock) void {
        if (l.stage == .auth) return;
        l.stage = .auth;
        l.touch();
        l.field_focused = true;
        l.caret_on = true;
        l.caret_timer.after(caret_blink_ms);
        l.second_timer.after(1000);
        l.transition();
    }

    /// Password stage back to the idle stage.
    fn toIdle(l: *Lock) void {
        if (l.stage == .idle) return;
        l.stage = .idle;
        l.clearPassword();
        l.message = .none;
        l.confirm = .none;
        l.login.menu_open = false;
        // A handoff that did not end this session: the password unlocks again.
        l.handoff_sent = false;
        l.caret_timer.cancel();
        l.second_timer.cancel();
        for (&l.screens) |*sc| sc.pointer_origin = null;
        l.transition();
    }

    /// Cross-fade of the two stages on the output with the full UI (7.2).
    fn transition(l: *Lock) void {
        l.leaving = false;
        l.leave_timer.cancel();
        const s = l.cardSurface() orelse return;
        if (ui_mod.animOn()) {
            const to_auth = l.stage == .auth;
            const in_tag = if (to_auth) view.tag_auth else view.tag_idle;
            const out_tag = if (to_auth) view.tag_idle else view.tag_auth;
            const in_from: [2]f32 = if (to_auth) .{ 0, 16 } else .{ 0, -24 };
            const out_to: [2]f32 = if (to_auth) .{ 0, -24 } else .{ 0, 16 };
            const veil_from: f32 = if (to_auth) 0 else 1;
            l.leaving = true;
            l.leave_timer.after(220);
            fade(s, in_tag, 0, 1, 200, theme.snappy);
            s.animateAfterBuild(in_tag, .{
                .property = .translation,
                .from = in_from,
                .to = .{ 0, 0 },
                .duration_ms = 200,
                .curve = theme.snappy,
            });
            fade(s, out_tag, 1, 0, 200, theme.in);
            s.animateAfterBuild(out_tag, .{
                .property = .translation,
                .from = .{ 0, 0 },
                .to = out_to,
                .duration_ms = 200,
                .curve = theme.in,
            });
            fade(s, view.tag_veil, veil_from, 1 - veil_from, 200, theme.out);
        }
        s.invalidate();
    }

    /// The pointer entered a different output: the full UI moves there.
    fn moveCard(l: *Lock, sc: *Screen) void {
        if (l.shell.excluded(&l.shell.outputs[sc.slot])) return;
        const old = l.cardSurface();
        l.card_slot = sc.slot;
        l.leaving = false;
        l.leave_timer.cancel();
        if (old) |s| s.invalidate();
        if (sc.surface) |s| s.invalidate();
    }

    pub fn focusField(l: *Lock) void {
        l.field_focused = true;
        l.caret_on = true;
        if (l.state == .locking or l.state == .locked) l.caret_timer.after(caret_blink_ms);
        l.invalidateCard();
    }

    fn key(l: *Lock, sym: u32, text: []const u8, ctrl: bool) void {
        if (l.state != .locking and l.state != .locked) return;
        l.touch();
        if (l.auth.busy() or l.handoff_sent) return;
        if (sym == c.XKB_KEY_Escape and lock_login.escape(l)) return;
        if (l.stage == .idle) {
            l.wake();
            const only_wake = sym == c.XKB_KEY_Escape or sym == c.XKB_KEY_Return;
            if (only_wake or sym == c.XKB_KEY_KP_Enter) return;
        }
        l.field_focused = true;
        l.caret_on = true;
        l.caret_timer.after(caret_blink_ms);
        const waiting = l.waitSeconds() > 0;
        switch (sym) {
            c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => l.submit(),
            c.XKB_KEY_Escape => {
                if (l.password_len == 0 and l.message == .none and !waiting) {
                    l.toIdle();
                    return;
                }
                l.clearPassword();
                l.message = .none;
            },
            c.XKB_KEY_BackSpace => {
                if (ctrl) l.clearPassword() else l.dropLast();
            },
            else => {
                if (ctrl) {
                    if (sym == c.XKB_KEY_u or sym == c.XKB_KEY_U) l.clearPassword();
                } else if (!waiting and l.accepts(text)) {
                    @memcpy(l.password[l.password_len..][0..text.len], text);
                    l.password_len += text.len;
                    if (l.message == .wrong) l.message = .none;
                }
            },
        }
        l.invalidateCard();
    }

    fn accepts(l: *const Lock, text: []const u8) bool {
        if (text.len == 0 or text[0] < 0x20 or text[0] == 0x7f) return false;
        return l.password_len + text.len <= l.password.len;
    }

    fn dropLast(l: *Lock) void {
        if (l.password_len == 0) return;
        var cut = l.password_len - 1;
        while (cut > 0 and l.password[cut] & 0xC0 == 0x80) cut -= 1;
        std.crypto.secureZero(u8, l.password[cut..l.password_len]);
        l.password_len = cut;
    }

    pub fn clearPassword(l: *Lock) void {
        std.crypto.secureZero(u8, &l.password);
        l.password_len = 0;
    }

    fn submit(l: *Lock) void {
        if (l.password_len == 0 or l.auth.busy() or l.waitSeconds() > 0) return;
        l.auth.setHandoff(lock_login.target(l));
        if (!l.auth.start(l.password[0..l.password_len])) {
            l.message = .failed;
            l.clearPassword();
            l.invalidateCard();
            return;
        }
        l.checking_dots = codepoints(l.password[0..l.password_len]);
        l.clearPassword();
        l.message = .none;
        l.invalidateCard();
    }

    fn authResult(l: *Lock, ok: bool) void {
        l.checking_dots = 0;
        const now = loop_mod.nowNs();
        l.shell.trace.event(now, "lock", if (ok) "auth ok" else "auth failed");
        if (lock_login.result(l, ok)) return;
        if (ok) {
            l.fails = 0;
            l.unlock();
            return;
        }
        l.fails +|= 1;
        l.message = .wrong;
        l.wrong_ns = now;
        l.last_input_ns = now;
        if (l.fails >= 3) {
            const secs: u64 = @min(60, @as(u64, 5) << @intCast(@min(l.fails - 3, 4)));
            l.wait_until_ns = now + secs * std.time.ns_per_s;
            l.waiting = true;
        }
        if (l.stage == .idle) l.wake();
        l.field_focused = true;
        l.caret_on = true;
        if (l.state == .locking or l.state == .locked) l.caret_timer.after(caret_blink_ms);
        l.second_timer.after(1000);
        l.invalidateCard();
        if (l.cardSurface()) |s| s.animate(view.tag_field, .{
            .property = .translation,
            .from = .{ 12, 0 },
            .to = .{ 0, 0 },
            .duration_ms = 420,
            .curve = theme.bounce,
        });
    }

    fn unlock(l: *Lock) void {
        l.caret_timer.cancel();
        l.second_timer.cancel();
        switch (l.state) {
            .locking => l.unlock_pending = true,
            .locked => {
                if (!ui_mod.animOn()) {
                    l.finishUnlock();
                    return;
                }
                l.state = .unlocking;
                if (l.cardSurface()) |s| {
                    const tag = if (l.stage == .auth) view.tag_auth else view.tag_idle;
                    const curve = theme.in;
                    // The view uses the tag only during a fade (no idle layer).
                    fade(s, tag, 1, 0, 200, curve);
                    s.animateAfterBuild(tag, .{
                        .property = .translation,
                        .from = .{ 0, 0 },
                        .to = .{ 0, -12 },
                        .duration_ms = 200,
                        .curve = curve,
                    });
                }
                l.invalidateCard();
                l.unlock_timer.after(210);
            },
            else => {},
        }
    }

    fn finishUnlock(l: *Lock) void {
        if (l.session) |s| {
            if (l.state == .locked or l.state == .unlocking)
                c.ext_session_lock_v1_unlock_and_destroy(s)
            else
                c.ext_session_lock_v1_destroy(s);
        }
        l.session = null;
        l.end("unlocked");
    }

    /// Back to the unlocked state (after unlock or a refused lock).
    fn end(l: *Lock, why: []const u8) void {
        l.caret_timer.cancel(); l.leave_timer.cancel(); l.second_timer.cancel();
        l.caret_on = false; l.stage = .idle; l.leaving = false; l.fails = 0;
        l.wait_until_ns = 0; l.confirm = .none; l.wall_sig = 0;
        const sh = l.shell;
        sh.setCursorShape(c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
        l.destroyScreens();
        l.state = .unlocked; l.replyWaiters("error: unlocked\n");
        l.unlock_pending = false; l.card_slot = null; l.message = .none;
        l.clearPassword(); l.dropImages();
        var buffer: [256]u8 = undefined;
        markerRemove(&buffer, "locked");
        sh.trace.event(loop_mod.nowNs(), "lock", why);
        for (&sh.outputs) |*o| if (o.used) {
            if (o.bar) |b| b.surface.invalidate();
            if (o.dock) |dk| if (!dk.hidden) dk.surface.invalidate();
            if (o.desktop) |ds| ds.surface.invalidate();
        };
        sh.trimMemory(); sh.post_unlock_trim = true;
        loop_mod.armAfter(sh.trim_fd, 300); sh.trim_armed = true;
        _ = c.wl_display_flush(sh.display);
    }

    fn replyWaiters(l: *Lock, text: []const u8) void {
        for (&l.waiters) |*w| if (w.* >= 0) {
            control.reply(w.*, text);
            w.* = -1;
        };
        l.wait_timer.cancel();
    }

    /// Suspend starts at once. Restart and power off need a second click in 3 s.
    fn powerClick(l: *Lock, id: u32) void {
        const sh = l.shell;
        const now = loop_mod.nowNs();
        if (id == id_suspend) {
            l.confirm = .none;
            sh.power.start(.sleep, false);
        } else {
            const ask: PowerAsk = if (id == id_restart) .restart else .power_off;
            if (l.confirm == ask and now < l.confirm_until_ns) {
                l.confirm = .none;
                sh.power.start(if (ask == .restart) .reboot else .poweroff, false);
            } else {
                l.confirm = ask;
                l.confirm_until_ns = now + confirm_ns;
            }
        }
        l.invalidateCard();
    }

    /// More fields of "lock status". No secret is printed.
    fn statusExtra(l: *const Lock, buf: []u8) []const u8 {
        var code: [4]u8 = undefined;
        const rep: view.Report = if (l.card_slot) |slot| l.screens[slot].report else .{};
        const busy = if (l.card_slot) |slot| l.screens[slot].busy else false;
        const bat: i16 = if (l.battery.present) l.battery.percent else -1;
        const tiles = if (l.card_slot) |slot| l.screens[slot].tiles.state else .none;
        const fmt = "stage={s} sharp={} busy={} fails={d} wait_s={d} scrim={d:.2} " ++
            "contrast={d:.1} light={} layout={s} battery={d} images={} tiles={s}";
        return std.fmt.bufPrint(buf, fmt, .{
            @tagName(l.stage), l.sharp,             busy,
            l.fails,           l.waitSeconds(),     rep.alpha,
            rep.contrast,      theme.is_light,      l.layoutCode(&code),
            bat,               l.wall != null or l.soft != null or l.avatar != null,
            @tagName(tiles),
        }) catch "";
    }

    /// The control command "lock [--wait|status]". Returns true when the
    /// connection is kept (lock --wait answers when locked).
    pub fn command(l: *Lock, rest: []const u8, conn: i32, w: *std.Io.Writer) bool {
        const eql = std.mem.eql;
        if (lock_login.command(l, rest, w)) return false;
        if (eql(u8, rest, "status")) {
            const card_output = if (l.card_slot) |slot| l.shell.outputs[slot].nameText() else "-";
            var screens: usize = 0;
            for (l.screens) |sc| screens += @intFromBool(sc.surface != null);
            var extra: [160]u8 = undefined;
            var login_text: [192]u8 = undefined;
            const fmt = "ok state={s} screens={d} card={s} field={s} checking={} message={s} " ++
                "caps={} auth={s} idle_lock_ms={d} idle_off_ms={d} outputs_off={} {s} {s}\n";
            w.print(fmt, .{
                @tagName(l.state),
                screens,
                card_output,
                if (l.password_len > 0) "filled" else "empty",
                l.auth.busy(),
                @tagName(l.message),
                l.caps,
                if (l.auth.available()) l.auth.service else "none",
                l.options.lock_after_ms,
                l.options.screen_off_after_ms,
                l.idle.off,
                l.statusExtra(&extra),
                lock_login.status(l, &login_text),
            }) catch {};
            return false;
        }
        if (std.mem.startsWith(u8, rest, "test-unlock")) {
            const expected = proc.env("CALICO_TEST_LOCK_PASSWORD", "");
            if (expected.len == 0) {
                w.writeAll("error: test-unlock disabled\n") catch {};
                return false;
            }
            const pw = std.mem.trim(u8, rest["test-unlock".len..], " \t");
            if (!l.active()) {
                w.writeAll("ok unlocked\n") catch {};
            } else if (eql(u8, pw, expected)) {
                l.finishUnlock();
                w.writeAll("ok unlocked\n") catch {};
            } else {
                l.authResult(false);
                w.writeAll("error: bad password\n") catch {};
            }
            return false;
        }
        const ok = l.lockNow();
        if (!ok) {
            w.writeAll("error: cannot lock (no lock manager or no password check)\n") catch {};
            return false;
        }
        if (!eql(u8, rest, "--wait") or l.state == .locked) {
            w.writeAll(if (l.state == .locked) "ok locked\n" else "ok\n") catch {};
            return false;
        }
        for (&l.waiters) |*slot| if (slot.* < 0) {
            slot.* = conn;
            l.wait_timer.after(2000);
            return true;
        };
        w.writeAll("error: too many waiters\n") catch {};
        return false;
    }

    // --- images ---------------------------------------------------------

    /// The name on the password stage: profile name, GECOS name or login.
    pub fn userLabel(l: *const Lock) []const u8 {
        if (lock_login.otherLabel(l)) |name| return name;
        if (l.display.len > 0) return l.display.slice();
        const u = l.auth.userName();
        return if (u.len > 0) u else i18n.t("surfaces.lock.user");
    }

    fn readDisplayName(l: *Lock) void {
        var name: []const u8 = l.shell.config.current.profile.display_name.slice();
        if (name.len == 0) {
            if (c.getpwuid(c.getuid())) |pw| {
                if (pw.*.pw_gecos != null) {
                    const gecos = std.mem.span(pw.*.pw_gecos);
                    name = gecos[0 .. std.mem.indexOfScalar(u8, gecos, ',') orelse gecos.len];
                }
                if (name.len == 0 and pw.*.pw_name != null) name = std.mem.span(pw.*.pw_name);
            }
        }
        l.display.set(name);
    }

    /// Decode the wallpaper once: the idle image (light blur; sharp mode: no
    /// blur, the view adds tiles at the output resolution) and the heavy
    /// blur. bump: new texture keys.
    fn loadImages(l: *Lock, bump: bool) void {
        l.dropImages();
        if (bump) {
            l.wall_gen +%= 1;
            l.avatar_gen +%= 1;
        }
        for (&l.screens) |*sc| {
            sc.cells = null;
            sc.tiles = .{};
        }
        const sh = l.shell;
        l.sharp = sh.config.current.lock.sharp_wallpaper;
        l.loadWall();
        l.avatar = lock_login.loadAvatar(l);
        lock_login.loadPhotos(l);
    }

    fn loadWall(l: *Lock) void {
        const gpa = l.shell.gpa;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var wp_buf: [std.fs.max_path_bytes]u8 = undefined;
        l.wall_sig = 1;
        l.wall_path_len = 0;
        const path = wallpaperPath(arena.allocator(), &wp_buf) orelse return;
        l.wall_sig = wallSig(path, l.sharp);
        for (path, 0..) |ch, i| l.wall_path[i] = ch;
        l.wall_path_len = path.len;
        const bytes = files.read(arena.allocator(), path, 64 << 20) orelse return;
        var soft = images.decode(gpa, bytes, soft_width) catch return;
        if (images.shrink(gpa, soft, heavy_width)) |small| {
            var heavy = small;
            // Two passes of radius 3 at 128 px: sigma 42 logical px at 1920.
            boxBlurRgba(gpa, &heavy, 3);
            boxBlurRgba(gpa, &heavy, 3);
            l.wall = heavy;
        } else |_| {}
        if (!l.sharp) {
            for (0..3) |_| boxBlurRgba(gpa, &soft, 1);
        }
        l.soft = soft;
    }

    /// The wallpaper file of this lock (sharp mode: source of the tiles).
    pub fn wallPath(l: *const Lock) []const u8 {
        return l.wall_path[0..l.wall_path_len];
    }

    /// The wallpaper or the sharp setting changed while locked (design 3.2).
    fn checkWallpaper(l: *Lock) void {
        if (l.state != .locked or l.wall_sig == 0) return;
        var arena: std.heap.ArenaAllocator = .init(l.shell.gpa);
        defer arena.deinit();
        var wp_buf: [std.fs.max_path_bytes]u8 = undefined;
        const sharp = l.shell.config.current.lock.sharp_wallpaper;
        const sig = if (wallpaperPath(arena.allocator(), &wp_buf)) |p| wallSig(p, sharp) else 1;
        if (sig == l.wall_sig) return;
        for (&l.screens) |*sc| {
            const s = sc.surface orelse continue;
            if (s.canvas != null) s.canvas.?.pictureTrim(0);
        }
        l.loadImages(true);
    }

    /// Free the decoded images when each lock surface has its textures and
    /// its contrast measurement.
    pub fn releaseImages(l: *Lock, keys: view.Keys) void {
        const soft_key = keys.soft;
        const heavy_key = keys.heavy;
        const av_key = keys.avatar;
        if (l.wall == null and l.soft == null and l.avatar == null) return;
        for (&l.screens) |*sc| {
            const s = sc.surface orelse continue;
            if (s.canvas == null or sc.cells == null) return;
            const tiled = sc.tiles.state == .ready;
            const atlas = s.canvas.?.atlas;
            if (l.soft != null and !tiled and atlas.pictureSize(soft_key) == null) return;
            if (l.wall != null and atlas.pictureSize(heavy_key) == null) return;
            if (l.avatar != null and atlas.pictureSize(av_key) == null) return;
            if (!lock_login.photosUploaded(l, atlas)) return;
        }
        l.dropImages();
        memory.trimHeap();
    }

    fn dropImages(l: *Lock) void {
        if (l.wall) |img| img.deinit(l.shell.gpa);
        if (l.soft) |img| img.deinit(l.shell.gpa);
        if (l.avatar) |img| img.deinit(l.shell.gpa);
        l.wall = null;
        l.soft = null;
        l.avatar = null;
        lock_login.dropPhotos(l);
    }
};

fn fade(s: *Surface, tag: zui.Tag, from: f32, to: f32, ms: f32, curve: zui.Curve) void {
    s.animateAfterBuild(tag, .{
        .property = .opacity,
        .from = .{ from, from },
        .to = .{ to, to },
        .duration_ms = ms,
        .curve = curve,
    });
}

fn wallSig(path: []const u8, sharp: bool) u64 {
    return (std.hash.Wyhash.hash(@intFromBool(sharp), path) | 2);
}

fn dmToolPath() ?[:0]const u8 {
    for ([_][:0]const u8{
        "/run/current-system/sw/bin/dm-tool",
        "/usr/bin/dm-tool",
        "/bin/dm-tool",
    }) |p| {
        if (c.access(p.ptr, c.X_OK) == 0) return p;
    }
    return null;
}

/// The wallpaper source (cosmic-bg or ~/.local/state/calico-shell/wallpaper).
fn wallpaperPath(a: std.mem.Allocator, buf: []u8) ?[:0]const u8 {
    return switch (wallpaper.readSource(a)) {
        .path => |p| std.fmt.bufPrintSentinel(buf, "{s}", .{p}, 0) catch null,
        else => null,
    };
}

pub fn codepoints(bytes: []const u8) usize {
    var n: usize = 0;
    for (bytes) |b| n += @intFromBool(b & 0xC0 != 0x80);
    return n;
}

fn slotOf(sh: *Shell, o: *const Output) u32 {
    return @intCast((@intFromPtr(o) - @intFromPtr(&sh.outputs[0])) / @sizeOf(Output));
}

// --- markers ($XDG_RUNTIME_DIR/calico-shell/NAME) ---------------------------

fn markerPath(buffer: []u8, name: []const u8) ?[:0]const u8 {
    const runtime = proc.env("XDG_RUNTIME_DIR", "");
    if (runtime.len == 0) return null;
    return std.fmt.bufPrintSentinel(
        buffer,
        "{s}/calico-shell/{s}",
        .{ runtime, name },
        0,
    ) catch null;
}

fn markerExists(buffer: []u8, name: []const u8) bool {
    const path = markerPath(buffer, name) orelse return false;
    return c.access(path.ptr, c.F_OK) == 0;
}

fn markerWrite(buffer: []u8, name: []const u8) void {
    const path = markerPath(buffer, name) orelse return;
    const dir_end = std.mem.lastIndexOfScalar(u8, path, '/') orelse return;
    buffer[dir_end] = 0;
    _ = linux.mkdir(@ptrCast(buffer.ptr), 0o700);
    buffer[dir_end] = '/';
    const rc = linux.open(path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .CLOEXEC = true }, 0o600);
    if (linux.errno(rc) == .SUCCESS) _ = linux.close(@intCast(rc));
}

fn markerRemove(buffer: []u8, name: []const u8) void {
    const path = markerPath(buffer, name) orelse return;
    _ = linux.unlink(path.ptr);
}

// --- protocol events ----------------------------------------------------------

fn lockOf(data: ?*anyopaque) *Lock {
    return @ptrCast(@alignCast(data.?));
}

fn locked(data: ?*anyopaque, _: ?*c.struct_ext_session_lock_v1) callconv(.c) void {
    const l = lockOf(data);
    if (l.state != .locking) return;
    l.state = .locked;
    l.shell.trace.event(loop_mod.nowNs(), "lock", "locked");
    l.replyWaiters("ok locked\n");
    l.shell.post_unlock_trim = true;
    loop_mod.armAfter(l.shell.trim_fd, 500);
    l.shell.trim_armed = true;
    if (l.unlock_pending) {
        l.unlock_pending = false;
        l.unlock();
    }
}

fn finished(data: ?*anyopaque, session: ?*c.struct_ext_session_lock_v1) callconv(.c) void {
    const l = lockOf(data);
    if (l.state == .locked or l.state == .unlocking) c.ext_session_lock_v1_unlock_and_destroy(session) else c.ext_session_lock_v1_destroy(session);
    l.session = null;
    l.unlock_timer.cancel();
    l.replyWaiters("error: the compositor refused the lock\n");
    std.debug.print("calico-shell: the compositor ended the session lock\n", .{});
    l.end("finished by the compositor");
}

const session_listener: c.struct_ext_session_lock_v1_listener = .{ .locked = locked, .finished = finished };

fn authDone(context: *anyopaque, ok: bool) void {
    lockOf(context).authResult(ok);
}

fn idled(context: *anyopaque) void {
    const l = lockOf(context);
    l.shell.trace.event(loop_mod.nowNs(), "idle", "lock timeout");
    _ = l.lockNow();
}

fn onWaitTimeout(context: *anyopaque) void {
    lockOf(context).replyWaiters("error: timeout: not locked after 2 s\n");
}

fn onUnlockFaded(context: *anyopaque) void {
    const l = lockOf(context);
    if (l.state == .unlocking) l.finishUnlock();
}

fn onCaretTick(context: *anyopaque) void {
    const l = lockOf(context);
    if ((l.state != .locking and l.state != .locked) or l.password_len == 0) return;
    l.caret_on = !l.caret_on;
    l.caret_timer.after(caret_blink_ms);
    if (l.field_focused and !l.auth.busy()) l.invalidateCard();
}

fn onIntroDone(context: *anyopaque) void {
    const l = lockOf(context);
    for (&l.screens) |*sc| {
        if (!sc.veil_active) continue;
        sc.veil_active = false;
        if (sc.surface) |s| s.invalidate();
    }
}

fn onLeaveDone(context: *anyopaque) void {
    const l = lockOf(context);
    if (!l.leaving) return;
    l.leaving = false;
    l.invalidateCard();
}

/// One tick each second in the password stage.
fn onSecond(context: *anyopaque) void {
    const l = lockOf(context);
    if (l.state != .locked and l.state != .locking) return;
    if (l.stage != .auth) return;
    const now = loop_mod.nowNs();
    var dirty = false;
    if (l.confirm != .none and now >= l.confirm_until_ns) {
        l.confirm = .none;
        dirty = true;
    }
    if (l.message == .wrong and now -| l.wrong_ns >= wrong_show_ns) {
        l.message = .none;
        dirty = true;
    }
    const waiting = l.waitSeconds() > 0;
    if (waiting or l.waiting) dirty = true;
    l.waiting = waiting;
    const quiet = !waiting and !l.auth.busy() and l.password_len == 0 and l.confirm == .none;
    if (quiet and now -| l.last_input_ns >= idle_return_ns) {
        l.toIdle();
        return;
    }
    if (dirty) l.invalidateCard();
    l.second_timer.after(1000);
}

// --- input ------------------------------------------------------------------

pub fn screenOf(context: *anyopaque) *Screen {
    return @ptrCast(@alignCast(context));
}

fn cursorShapeFor(id: u32) u32 {
    if (id == id_field) return c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_TEXT;
    if (id == id_submit or id == id_switch_greeter or (id >= id_suspend and id <= id_power_off) or
        (id >= id_media_prev and id <= id_media_next) or lock_login.isControl(id))
    {
        return c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_POINTER;
    }
    return c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT;
}

fn event(context: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const sc = screenOf(context);
    const l = sc.lock;
    switch (ev) {
        .key => |k| l.key(k.sym, k.text, k.ctrl),
        .motion => |at| {
            sc.pointer_pos = at;
            if (l.card_slot != sc.slot) l.moveCard(sc);
            if (l.stage == .idle) {
                if (sc.pointer_origin) |from| {
                    const far = @abs(at[0] - from[0]) + @abs(at[1] - from[1]) >= wake_distance;
                    if (far and l.state == .locked) l.wake();
                } else sc.pointer_origin = at;
            } else l.touch();
            l.shell.setCursorShape(cursorShapeFor(s.hitAt(at)));
            if (l.shell.cursor_device == null) s.invalidate();
        },
        .hover => |id| l.shell.setCursorShape(cursorShapeFor(id)),
        .leave => {
            sc.pointer_pos = null;
            sc.pointer_origin = null;
            l.shell.setCursorShape(c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
            if (l.shell.cursor_device == null) s.invalidate();
        },
        .press => |p| {
            sc.pointer_pos = p.at;
            if (p.button != .left) return;
            l.touch();
            if (l.card_slot != sc.slot) l.moveCard(sc);
            if (l.stage == .idle) {
                l.swallow_release = true;
                l.wake();
            } else if (p.id == id_field) l.focusField();
        },
        .release => |r| {
            sc.pointer_pos = r.at;
            if (r.button != .left) return;
            if (l.swallow_release) { l.swallow_release = false; return; }
            if (l.stage != .auth or l.card_slot != sc.slot) return;
            l.touch();
            if (lock_login.release(l, r.id)) return;
            if (r.id == id_field) { l.focusField(); } else if (r.id == id_submit) {
                l.submit();
            } else if (r.id == id_switch_greeter) {
                if (dmToolPath()) |p| _ = proc.launch(&.{ p, "switch-to-greeter" });
            } else if (r.id >= id_suspend and r.id <= id_power_off) { l.powerClick(r.id);
            } else if (r.id >= id_media_prev and r.id <= id_media_next) {
                const verb = switch (r.id) {
                    id_media_prev => "previous", id_media_next => "next", else => "play-pause",
                };
                l.shell.media.control(verb); l.invalidateCard();
            }
        },
        else => {},
    }
}

fn boxBlurRgba(gpa: std.mem.Allocator, img: *images.Image, radius: u32) void {
    const w = img.width;
    const h = img.height;
    if (w < 2 or h < 2 or radius == 0) return;
    const r = @min(radius, @min(w, h) - 1);
    const tmp = gpa.alloc(u8, img.pixels.len) catch return;
    defer gpa.free(tmp);
    const px = img.pixels;
    const span: u32 = 2 * r + 1;
    for (0..h) |y| {
        const row = y * w * 4;
        var sum = [4]u32{ 0, 0, 0, 0 };
        for (0..span) |k| {
            const sx = if (k < r) 0 else @min(k - r, w - 1);
            for (0..4) |ch| sum[ch] += px[row + sx * 4 + ch];
        }
        for (0..w) |x| {
            for (0..4) |ch| tmp[row + x * 4 + ch] = @intCast(sum[ch] / span);
            const rem = (if (x > r) x - r else 0) * 4;
            const add = @min(x + r + 1, w - 1) * 4;
            for (0..4) |ch| sum[ch] = sum[ch] - px[row + rem + ch] + px[row + add + ch];
        }
    }
    for (0..w) |x| {
        var sum = [4]u32{ 0, 0, 0, 0 };
        for (0..span) |k| {
            const sy = if (k < r) 0 else @min(k - r, h - 1);
            for (0..4) |ch| sum[ch] += tmp[(sy * w + x) * 4 + ch];
        }
        for (0..h) |y| {
            for (0..4) |ch| px[(y * w + x) * 4 + ch] = @intCast(sum[ch] / span);
            const ri = ((if (y > r) y - r else 0) * w + x) * 4;
            const ai = (@min(y + r + 1, h - 1) * w + x) * 4;
            for (0..4) |ch| sum[ch] = sum[ch] - tmp[ri + ch] + tmp[ai + ch];
        }
    }
}

test "cosmic wallpaper source" {
    const text =
        \\(
        \\    output: "all",
        \\    source: Path("/a/b c.jpg"),
        \\)
    ;
    try std.testing.expectEqualStrings("/a/b c.jpg", wallpaper.sourcePath(text).?);
    try std.testing.expect(wallpaper.sourcePath("(source: Color)") == null);
    try std.testing.expectEqual(@as(usize, 3), codepoints("a中b"));
}

test "layoutCode takes the active group" {
    var l: Lock = undefined;
    l.layouts = .{};
    l.layouts.set("us, de");
    var buf: [4]u8 = undefined;
    l.group = 0;
    try std.testing.expectEqualStrings("US", l.layoutCode(&buf));
    l.group = 1;
    try std.testing.expectEqualStrings("DE", l.layoutCode(&buf));
    l.group = 5;
    try std.testing.expectEqualStrings("US", l.layoutCode(&buf));
    l.layouts.set("");
    try std.testing.expectEqualStrings("", l.layoutCode(&buf));
}
