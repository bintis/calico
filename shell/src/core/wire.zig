// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The compositor connection. It opens with room for bursts, waits for write
//! space when a flush blocks, and logs why the connection failed.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const loop_mod = @import("loop.zig");

/// libwayland keeps 4 KiB per direction by default. When the compositor reads
/// slowly (for example under heavy GPU load), a burst of requests then fails
/// the connection and every surface of the shell is gone. The buffers grow
/// up to this size instead.
pub const buffer_bytes: usize = 1 << 20;

pub fn connect() ?*c.wl_display {
    const display = c.wl_display_connect(null) orelse return null;
    c.wl_display_set_max_buffer_size(display, buffer_bytes);
    return display;
}

pub const Link = struct {
    display: *c.wl_display,
    handler: *const loop_mod.Handler,
    /// Bytes wait in the outgoing buffer, so the loop also waits for EPOLLOUT.
    writing: bool = false,
    name: []const u8,

    /// One loop turn: dispatch queued events, flush, wait for sources and
    /// read the socket when it has data. Returns the ready sources, or null
    /// when the connection failed (after it logs the reason).
    pub fn wait(l: *Link, loop: *loop_mod.Loop, events: []linux.epoll_event) ?[]linux.epoll_event {
        while (c.wl_display_prepare_read(l.display) != 0) _ = c.wl_display_dispatch_pending(l.display);
        l.flush(loop);
        const ready = loop.poll(events, -1);
        const in = linux.EPOLL.IN | linux.EPOLL.ERR | linux.EPOLL.HUP;
        var readable = false;
        for (ready) |ev| {
            if (loop_mod.Loop.handlerOf(ev) == l.handler and ev.events & in != 0) readable = true;
        }
        if (readable) _ = c.wl_display_read_events(l.display) else c.wl_display_cancel_read(l.display);
        _ = c.wl_display_dispatch_pending(l.display);
        if (c.wl_display_get_error(l.display) != 0) {
            l.report();
            return null;
        }
        return ready;
    }

    fn flush(l: *Link, loop: *loop_mod.Loop) void {
        const rc = c.wl_display_flush(l.display);
        const blocked = rc < 0 and std.c._errno().* == @intFromEnum(linux.E.AGAIN);
        if (blocked == l.writing) return;
        const events: u32 = if (blocked) linux.EPOLL.IN | linux.EPOLL.OUT else linux.EPOLL.IN;
        loop.modify(c.wl_display_get_fd(l.display), events, l.handler) catch return;
        l.writing = blocked;
    }

    fn report(l: *const Link) void {
        const code = c.wl_display_get_error(l.display);
        if (code != @intFromEnum(linux.E.PROTO)) {
            std.debug.print("{s}: the compositor connection failed (errno {d})\n", .{ l.name, code });
            return;
        }
        var interface: [*c]const c.wl_interface = null;
        var id: u32 = 0;
        const error_code = c.wl_display_get_protocol_error(l.display, &interface, &id);
        const kind: [*:0]const u8 = if (interface != null) interface.*.name else "unknown";
        std.debug.print("{s}: compositor protocol error on {s}@{d}, code {d}\n", .{ l.name, kind, id, error_code });
    }
};
