// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! A one-shot monotonic timer in the shell loop with a callback.
const std = @import("std");
const linux = std.os.linux;
const loop_mod = @import("loop.zig");

pub const Timer = struct {
    fd: i32 = -1,
    handler: loop_mod.Handler = undefined,
    context: *anyopaque = undefined,
    fire: *const fn (context: *anyopaque) void = undefined,
    armed: bool = false,

    /// The timer must not move after init.
    pub fn init(t: *Timer, loop: *loop_mod.Loop, context: *anyopaque, fire: *const fn (context: *anyopaque) void) !void {
        t.* = .{ .fd = try loop_mod.timer(.MONOTONIC), .context = context, .fire = fire };
        t.handler = .{ .context = t, .ready = onReady };
        try loop.add(t.fd, linux.EPOLL.IN, &t.handler);
    }

    pub fn deinit(t: *Timer, loop: *loop_mod.Loop) void {
        if (t.fd < 0) return;
        loop.remove(t.fd);
        _ = linux.close(t.fd);
        t.fd = -1;
    }

    pub fn after(t: *Timer, ms: u64) void {
        if (t.fd < 0) return;
        loop_mod.armAfter(t.fd, ms);
        t.armed = true;
    }

    pub fn cancel(t: *Timer) void {
        if (t.fd < 0) return;
        loop_mod.disarm(t.fd);
        t.armed = false;
    }
};

fn onReady(context: *anyopaque, _: u32) void {
    const t: *Timer = @ptrCast(@alignCast(context));
    _ = loop_mod.drain(t.fd);
    t.armed = false;
    t.fire(t.context);
}
