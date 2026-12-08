// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Directory change notices (inotify) in the shell loop. A batch of events
//! arms a short timer; the callback runs once when the timer fires, so a
//! burst of changes (copying many files) gives one rescan.
const std = @import("std");
const linux = std.os.linux;
const loop_mod = @import("loop.zig");
const timer_mod = @import("timer.zig");

pub const dir_changes: u32 = linux.IN.CREATE | linux.IN.DELETE | linux.IN.MOVED_FROM | linux.IN.MOVED_TO |
    linux.IN.CLOSE_WRITE | linux.IN.ATTRIB | linux.IN.DELETE_SELF | linux.IN.MOVE_SELF;

pub const Watch = struct {
    fd: i32 = -1,
    handler: loop_mod.Handler = undefined,
    timer: timer_mod.Timer = .{},
    context: *anyopaque = undefined,
    fire: *const fn (context: *anyopaque) void = undefined,
    delay_ms: u64 = 150,
    loop: *loop_mod.Loop = undefined,

    /// The watch must not move after init.
    pub fn init(w: *Watch, loop: *loop_mod.Loop, context: *anyopaque, fire: *const fn (context: *anyopaque) void) !void {
        const rc = linux.inotify_init1(linux.IN.CLOEXEC | linux.IN.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) return error.Inotify;
        w.* = .{ .fd = @intCast(rc), .context = context, .fire = fire, .loop = loop };
        w.handler = .{ .context = w, .ready = onReady };
        try loop.add(w.fd, linux.EPOLL.IN, &w.handler);
        try w.timer.init(loop, w, onTimer);
    }

    pub fn deinit(w: *Watch) void {
        if (w.fd < 0) return;
        w.loop.remove(w.fd);
        _ = linux.close(w.fd);
        w.fd = -1;
        w.timer.deinit(w.loop);
    }

    pub fn add(w: *Watch, path: [:0]const u8, mask: u32) bool {
        if (w.fd < 0) return false;
        return linux.errno(linux.inotify_add_watch(w.fd, path.ptr, mask)) == .SUCCESS;
    }
};

fn onReady(context: *anyopaque, _: u32) void {
    const w: *Watch = @ptrCast(@alignCast(context));
    var buffer: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
    var any = false;
    while (true) {
        const n = linux.read(w.fd, &buffer, buffer.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        any = true;
    }
    if (any) w.timer.after(w.delay_ms);
}

fn onTimer(context: *anyopaque) void {
    const w: *Watch = @ptrCast(@alignCast(context));
    w.fire(w.context);
}
