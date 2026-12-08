// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! One epoll instance for the whole shell. Every source registers a file
//! descriptor with a handler. The loop sleeps in epoll_wait until a source is
//! ready; there is no timer tick of its own.
const std = @import("std");
const linux = std.os.linux;

pub const Handler = struct {
    context: *anyopaque,
    ready: *const fn (context: *anyopaque, events: u32) void,
};

pub const Loop = struct {
    fd: i32,

    pub fn init() !Loop {
        const rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return error.Epoll;
        return .{ .fd = @intCast(rc) };
    }

    pub fn deinit(l: *Loop) void {
        _ = linux.close(l.fd);
    }

    /// The handler must stay at the same address until remove().
    pub fn add(l: *Loop, fd: i32, events: u32, handler: *const Handler) !void {
        var ev: linux.epoll_event = .{ .events = events, .data = .{ .ptr = @intFromPtr(handler) } };
        if (linux.errno(linux.epoll_ctl(l.fd, linux.EPOLL.CTL_ADD, fd, &ev)) != .SUCCESS) return error.Epoll;
    }

    pub fn modify(l: *Loop, fd: i32, events: u32, handler: *const Handler) !void {
        var ev: linux.epoll_event = .{ .events = events, .data = .{ .ptr = @intFromPtr(handler) } };
        if (linux.errno(linux.epoll_ctl(l.fd, linux.EPOLL.CTL_MOD, fd, &ev)) != .SUCCESS) return error.Epoll;
    }

    pub fn remove(l: *Loop, fd: i32) void {
        _ = linux.epoll_ctl(l.fd, linux.EPOLL.CTL_DEL, fd, null);
    }

    /// Wait for ready sources (timeout_ms -1: no limit). The caller runs them
    /// with run(), so it can finish a Wayland read before other handlers draw.
    pub fn poll(l: *Loop, events: []linux.epoll_event, timeout_ms: i32) []linux.epoll_event {
        const rc = linux.epoll_wait(l.fd, events.ptr, @intCast(events.len), timeout_ms);
        if (linux.errno(rc) != .SUCCESS) return events[0..0];
        return events[0..rc];
    }

    pub fn handlerOf(ev: linux.epoll_event) *const Handler {
        return @ptrFromInt(ev.data.ptr);
    }

    pub fn run(ev: linux.epoll_event) void {
        const h = handlerOf(ev);
        h.ready(h.context, ev.events);
    }
};

/// A one-shot or periodic timerfd.
pub fn timer(clock: linux.timerfd_clockid_t) !i32 {
    const rc = linux.timerfd_create(clock, .{ .CLOEXEC = true, .NONBLOCK = true });
    if (linux.errno(rc) != .SUCCESS) return error.Timer;
    return @intCast(rc);
}

pub fn armAfter(fd: i32, ms: u64) void {
    const spec: linux.itimerspec = .{
        .it_interval = .{ .sec = 0, .nsec = 0 },
        .it_value = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * std.time.ns_per_ms + 1) },
    };
    _ = linux.timerfd_settime(fd, .{}, &spec, null);
}

pub fn disarm(fd: i32) void {
    const spec: linux.itimerspec = .{ .it_interval = .{ .sec = 0, .nsec = 0 }, .it_value = .{ .sec = 0, .nsec = 0 } };
    _ = linux.timerfd_settime(fd, .{}, &spec, null);
}

/// Arm a CLOCK_REALTIME timer at the next whole minute, then every 60 s.
/// CANCEL_ON_SET: a clock change wakes the timer with ECANCELED.
pub fn armMinutes(fd: i32, realtime_s: i64) void {
    const spec: linux.itimerspec = .{
        .it_interval = .{ .sec = 60, .nsec = 0 },
        .it_value = .{ .sec = nextMinute(realtime_s), .nsec = 0 },
    };
    _ = linux.timerfd_settime(fd, .{ .ABSTIME = true, .CANCEL_ON_SET = true }, &spec, null);
}

pub fn nextMinute(realtime_s: i64) i64 {
    return @divFloor(realtime_s, 60) * 60 + 60;
}

/// Read a timerfd. Returns the expiration count, or null when the clock was set.
pub fn drain(fd: i32) ?u64 {
    var count: u64 = 0;
    const rc = linux.read(fd, std.mem.asBytes(&count), 8);
    if (linux.errno(rc) == .CANCELED) return null;
    return count;
}

pub fn nowNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

pub fn realtimeS() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.REALTIME, &ts);
    return @intCast(ts.sec);
}

test "next minute boundary" {
    try std.testing.expectEqual(@as(i64, 120), nextMinute(60));
    try std.testing.expectEqual(@as(i64, 120), nextMinute(119));
    try std.testing.expectEqual(@as(i64, 60), nextMinute(0));
}
