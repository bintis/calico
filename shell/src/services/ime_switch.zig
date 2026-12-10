// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Per-app input methods and the input method switch indicator.
//! - Focus: on each Hyprland "activewindow" event the rule of the focused
//!   window class ([ime] app_rules, core/ime_rules.zig) selects a fcitx5
//!   input method. The switch waits rule_delay_ms, so that fcitx5 first
//!   moves its input context to the new window. Without a rule nothing
//!   changes. When the input method already matches, no D-Bus call is sent.
//! - Indicator: when the current input method changes (hotkey, Bar popup or
//!   rule), surfaces/ime_osd.zig shows it ([ime] osd_enabled). The first
//!   input method after start is not shown. fcitx5 keeps one input method
//!   for each window, so a focus change can change it too; such changes
//!   within focus_quiet_ms of a focus change are not shown.
const std = @import("std");
const config = @import("../core/config.zig");
const loop_mod = @import("../core/loop.zig");
const timer_mod = @import("../core/timer.zig");
const kimpanel_mod = @import("kimpanel.zig");
const ImeOsd = @import("../surfaces/ime_osd.zig").ImeOsd;
const Shell = @import("../shell.zig").Shell;

pub const rule_delay_ms = 150;
pub const focus_quiet_ms = 500;

/// True when the shell must ask fcitx5 for target. An empty group list
/// means that the group is not known yet; then the call goes out.
pub fn needsSwitch(
    current: []const u8,
    target: []const u8,
    group: []const kimpanel_mod.ImEntry,
) bool {
    if (target.len == 0 or std.mem.eql(u8, current, target)) return false;
    if (group.len == 0) return true;
    for (group) |*ent| if (ent.id.eqlStr(target)) return true;
    return false;
}

/// True when a change from last to cur shows the indicator.
pub fn shouldShow(last: []const u8, cur: []const u8, by_rule: bool, after_focus: bool) bool {
    if (last.len == 0 or cur.len == 0 or std.mem.eql(u8, last, cur)) return false;
    return by_rule or !after_focus;
}

pub const ImeSwitch = struct {
    shell: *Shell,
    timer: timer_mod.Timer = .{},
    osd: ImeOsd = undefined,
    /// The class of the focused window that waits for its rule.
    pending: config.FixedText(128) = .{},
    /// The last input method that the shell saw ("" before the first one).
    last_im: config.FixedText(64) = .{},
    focus_ns: u64 = 0,
    /// Set when a rule asked for a switch; the next change shows the indicator.
    by_rule: bool = false,
    /// Counts the D-Bus switch calls (calicoctl state, tests).
    switches: u32 = 0,

    /// The switch must not move after init.
    pub fn init(sw: *ImeSwitch, shell: *Shell) !void {
        sw.* = .{ .shell = shell };
        try sw.timer.init(&shell.loop, sw, onTimer);
        try sw.osd.init(shell);
    }

    pub fn deinit(sw: *ImeSwitch) void {
        sw.timer.deinit(&sw.shell.loop);
        sw.osd.deinit();
    }

    /// The focused window changed (class "" for no window).
    pub fn focusChanged(sw: *ImeSwitch, class: []const u8) void {
        sw.focus_ns = loop_mod.nowNs();
        sw.by_rule = false;
        sw.pending.set(class);
        if (sw.shell.config.current.ime.app_rules.match(class) == null) {
            sw.timer.cancel();
            return;
        }
        sw.timer.after(rule_delay_ms);
    }

    /// Apply the rule of the pending class now.
    pub fn applyRule(sw: *ImeSwitch) void {
        const rules = &sw.shell.config.current.ime.app_rules;
        const im = rules.match(sw.pending.slice()) orelse return;
        const kp = &sw.shell.kimpanel;
        if (!kp.fcitx_online) return;
        if (!needsSwitch(kp.current_im.slice(), im, kp.ims[0..kp.im_n])) return;
        sw.by_rule = true;
        sw.switches +%= 1;
        kp.activateIm(im);
    }

    /// Kimpanel reported an input method update.
    pub fn imChanged(sw: *ImeSwitch) void {
        const cur = sw.shell.kimpanel.current_im.slice();
        if (cur.len == 0 or sw.last_im.eqlStr(cur)) {
            // The label or the group list can arrive after the switch.
            sw.osd.refresh();
            return;
        }
        const quiet_ns = focus_quiet_ms * std.time.ns_per_ms;
        const after_focus = loop_mod.nowNs() -| sw.focus_ns < quiet_ns;
        const show = shouldShow(sw.last_im.slice(), cur, sw.by_rule, after_focus);
        sw.last_im.set(cur);
        sw.by_rule = false;
        if (show and sw.shell.config.current.ime.osd_enabled) sw.osd.show();
    }

    /// calicoctl "ime indicator [state|show|hide|apply]".
    pub fn command(sw: *ImeSwitch, rest: []const u8, w: anytype) void {
        const eql = std.mem.eql;
        const sub = std.mem.trim(u8, rest, " ");
        if (sub.len == 0 or eql(u8, sub, "state")) {
            const cfg = &sw.shell.config.current.ime;
            w.print("indicator visible={} enabled={} rules={d} focus={s} im={s} switches={d}\n", .{
                sw.osd.visible(), cfg.osd_enabled, cfg.app_rules.n, sw.pending.slice(),
                sw.last_im.slice(), sw.switches,
            }) catch {};
        } else if (eql(u8, sub, "show")) {
            sw.osd.show();
            w.writeAll("ok\n") catch {};
        } else if (eql(u8, sub, "hide")) {
            sw.osd.hideNow();
            w.writeAll("ok\n") catch {};
        } else if (eql(u8, sub, "apply")) {
            sw.applyRule();
            w.writeAll("ok\n") catch {};
        } else w.writeAll("error: usage: ime indicator [state|show|hide|apply]\n") catch {};
    }
};

fn onTimer(context: *anyopaque) void {
    const sw: *ImeSwitch = @ptrCast(@alignCast(context));
    sw.applyRule();
}

fn entry(id: []const u8) kimpanel_mod.ImEntry {
    var e: kimpanel_mod.ImEntry = .{};
    e.id.set(id);
    return e;
}

test "needsSwitch skips a matching or unknown input method" {
    const group = [_]kimpanel_mod.ImEntry{ entry("keyboard-us"), entry("rime") };
    try std.testing.expect(!needsSwitch("rime", "rime", &group));
    try std.testing.expect(needsSwitch("rime", "keyboard-us", &group));
    try std.testing.expect(!needsSwitch("rime", "mozc", &group));
    try std.testing.expect(needsSwitch("rime", "mozc", &.{}));
    try std.testing.expect(!needsSwitch("rime", "", &group));
}

test "shouldShow hides start-up, equal and focus-only changes" {
    try std.testing.expect(!shouldShow("", "rime", false, false));
    try std.testing.expect(!shouldShow("rime", "rime", true, false));
    try std.testing.expect(shouldShow("keyboard-us", "rime", false, false));
    try std.testing.expect(!shouldShow("keyboard-us", "rime", false, true));
    try std.testing.expect(shouldShow("keyboard-us", "rime", true, true));
    try std.testing.expect(!shouldShow("rime", "", true, false));
}
