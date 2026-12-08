// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Key repeat of the shell (the compositor sends only press and release):
//! wl_keyboard.repeat_info gives the rate (keys per second, 0: off) and
//! the delay (ms). A pressed key that repeats (xkb_keymap_key_repeats)
//! fires again after the delay and then at the rate, until it is released,
//! another key is pressed, or the keyboard focus changes.
const std = @import("std");
const loop_mod = @import("loop.zig");
const timer_mod = @import("timer.zig");

pub const Fire = *const fn (context: *anyopaque, code: u32) void;

pub const Repeat = struct {
    rate: i32 = 25,
    delay_ms: i32 = 600,
    code: u32 = 0,
    active: bool = false,
    /// Repeated keys sent (tests).
    count: u32 = 0,
    timer: timer_mod.Timer = .{},
    context: *anyopaque = undefined,
    fire: Fire = undefined,

    /// The repeat must not move after init.
    pub fn init(r: *Repeat, loop: *loop_mod.Loop, context: *anyopaque, fire: Fire) !void {
        r.* = .{ .context = context, .fire = fire };
        try r.timer.init(loop, r, onTimer);
    }

    pub fn deinit(r: *Repeat, loop: *loop_mod.Loop) void {
        r.timer.deinit(loop);
    }

    pub fn info(r: *Repeat, rate: i32, delay_ms: i32) void {
        r.rate = @max(0, rate);
        r.delay_ms = @max(0, delay_ms);
        if (r.rate == 0) r.stop();
    }

    /// A key was pressed (and sent once).
    pub fn press(r: *Repeat, code: u32, repeats: bool) void {
        if (!repeats or r.rate <= 0) return r.stop();
        r.code = code;
        r.active = true;
        r.timer.after(@max(1, @as(u64, @intCast(r.delay_ms))));
    }

    pub fn release(r: *Repeat, code: u32) void {
        if (r.active and r.code == code) r.stop();
    }

    pub fn stop(r: *Repeat) void {
        r.active = false;
        r.timer.cancel();
    }
};

/// Milliseconds between two repeated keys at this rate (keys per second).
pub fn interval(rate: i32) u64 {
    if (rate <= 0) return 0;
    return @max(1, 1000 / @as(u64, @intCast(rate)));
}

fn onTimer(context: *anyopaque) void {
    const r: *Repeat = @ptrCast(@alignCast(context));
    if (!r.active) return;
    r.timer.after(interval(r.rate));
    r.count +%= 1;
    r.fire(r.context, r.code);
}

test "repeat interval" {
    try std.testing.expectEqual(@as(u64, 40), interval(25));
    try std.testing.expectEqual(@as(u64, 1), interval(5000));
    try std.testing.expectEqual(@as(u64, 0), interval(0));
}

test "press, release and info without a loop" {
    var r: Repeat = .{};
    r.press(30, true);
    try std.testing.expect(r.active and r.code == 30);
    r.release(31);
    try std.testing.expect(r.active);
    r.release(30);
    try std.testing.expect(!r.active);
    r.press(30, false);
    try std.testing.expect(!r.active);
    r.press(30, true);
    r.info(0, 300);
    try std.testing.expect(!r.active);
    r.press(30, true);
    try std.testing.expect(!r.active);
}
