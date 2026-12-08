// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Idle handling (design 2.13, 2.16, M3): ext-idle-notify-v1 timeouts lock
//! the session and turn the outputs off (wlr-output-power-management).
//! Idle inhibitors of applications (video players) hold both timeouts: the
//! notifications are created with get_idle_notification, which respects
//! them. Input turns the outputs on again; the lock stays.
const std = @import("std");
const c = @import("c");
const loop_mod = @import("../core/loop.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;

pub const Idle = struct {
    shell: *Shell,
    /// Called when the session is idle for lock_ms.
    context: *anyopaque,
    on_idle: *const fn (context: *anyopaque) void,
    notifier: ?*c.struct_ext_idle_notifier_v1 = null,
    power_manager: ?*c.struct_zwlr_output_power_manager_v1 = null,
    lock_note: ?*c.struct_ext_idle_notification_v1 = null,
    off_note: ?*c.struct_ext_idle_notification_v1 = null,
    /// One power object per output slot while the outputs are off.
    powers: [8]?*c.struct_zwlr_output_power_v1 = @splat(null),
    off: bool = false,

    /// Bind the globals of this module. Returns true for one of them.
    pub fn bind(i: *Idle, registry: ?*c.struct_wl_registry, name: u32, id: []const u8) bool {
        const eql = std.mem.eql;
        if (eql(u8, id, "ext_idle_notifier_v1")) {
            i.notifier = @ptrCast(c.wl_registry_bind(registry, name, &c.ext_idle_notifier_v1_interface, 1));
        } else if (eql(u8, id, "zwlr_output_power_manager_v1")) {
            i.power_manager = @ptrCast(c.wl_registry_bind(registry, name, &c.zwlr_output_power_manager_v1_interface, 1));
        } else return false;
        return true;
    }

    /// Start the timeouts (0: off). Needs the seat.
    pub fn start(i: *Idle, lock_ms: u64, off_ms: u64) void {
        const notifier = i.notifier orelse return;
        const seat = i.shell.seat orelse return;
        if (lock_ms > 0) {
            i.lock_note = c.ext_idle_notifier_v1_get_idle_notification(notifier, clampMs(lock_ms), seat);
            _ = c.ext_idle_notification_v1_add_listener(i.lock_note, &lock_listener, i);
        }
        if (off_ms > 0 and i.power_manager != null) {
            i.off_note = c.ext_idle_notifier_v1_get_idle_notification(notifier, clampMs(off_ms), seat);
            _ = c.ext_idle_notification_v1_add_listener(i.off_note, &off_listener, i);
        }
    }

    /// New timeouts: drop the old notifications and start again.
    pub fn restart(i: *Idle, lock_ms: u64, off_ms: u64) void {
        if (i.lock_note) |n| c.ext_idle_notification_v1_destroy(n);
        if (i.off_note) |n| c.ext_idle_notification_v1_destroy(n);
        i.lock_note = null;
        i.off_note = null;
        i.start(lock_ms, off_ms);
    }

    pub fn deinit(i: *Idle) void {
        if (i.off) i.screensOn();
        if (i.lock_note) |n| c.ext_idle_notification_v1_destroy(n);
        if (i.off_note) |n| c.ext_idle_notification_v1_destroy(n);
        if (i.notifier) |n| c.ext_idle_notifier_v1_destroy(n);
        if (i.power_manager) |m| c.zwlr_output_power_manager_v1_destroy(m);
        i.lock_note = null;
        i.off_note = null;
        i.notifier = null;
        i.power_manager = null;
    }

    /// An output is removed: drop its power object.
    pub fn forget(i: *Idle, slot: usize) void {
        if (i.powers[slot]) |p| c.zwlr_output_power_v1_destroy(p);
        i.powers[slot] = null;
    }

    fn screensOff(i: *Idle) void {
        const m = i.power_manager orelse return;
        i.off = true;
        for (&i.shell.outputs, 0..) |*o, slot| if (o.used and i.powers[slot] == null) {
            const p = c.zwlr_output_power_manager_v1_get_output_power(m, o.proxy) orelse continue;
            c.zwlr_output_power_v1_set_mode(p, c.ZWLR_OUTPUT_POWER_V1_MODE_OFF);
            i.powers[slot] = p;
        };
        i.shell.trace.event(loop_mod.nowNs(), "idle", "outputs off");
    }

    fn screensOn(i: *Idle) void {
        i.off = false;
        for (&i.powers) |*slot| if (slot.*) |p| {
            c.zwlr_output_power_v1_set_mode(p, c.ZWLR_OUTPUT_POWER_V1_MODE_ON);
            c.zwlr_output_power_v1_destroy(p);
            slot.* = null;
        };
        i.shell.trace.event(loop_mod.nowNs(), "idle", "outputs on");
    }
};

fn clampMs(ms: u64) u32 {
    return @intCast(@min(ms, std.math.maxInt(u32)));
}

fn idleOf(data: ?*anyopaque) *Idle {
    return @ptrCast(@alignCast(data.?));
}
fn lockIdled(data: ?*anyopaque, _: ?*c.struct_ext_idle_notification_v1) callconv(.c) void {
    const i = idleOf(data);
    i.on_idle(i.context);
}
fn lockResumed(_: ?*anyopaque, _: ?*c.struct_ext_idle_notification_v1) callconv(.c) void {}
const lock_listener: c.struct_ext_idle_notification_v1_listener = .{ .idled = lockIdled, .resumed = lockResumed };

fn offIdled(data: ?*anyopaque, _: ?*c.struct_ext_idle_notification_v1) callconv(.c) void {
    idleOf(data).screensOff();
}
fn offResumed(data: ?*anyopaque, _: ?*c.struct_ext_idle_notification_v1) callconv(.c) void {
    const i = idleOf(data);
    if (i.off) i.screensOn();
}
const off_listener: c.struct_ext_idle_notification_v1_listener = .{ .idled = offIdled, .resumed = offResumed };
