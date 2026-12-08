// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The notification store: history (at most 100, D13), unread count, do
//! not disturb, and the toasts that show now. The D-Bus server
//! (org.freedesktop.Notifications, services/notify_bus.zig) and the
//! "notify" control command add notifications here.
const std = @import("std");
const images = @import("../core/images.zig");

pub const Urgency = enum(u8) { low = 0, normal = 1, critical = 2 };

pub const Action = struct { key: []const u8, label: []const u8 };

pub const Note = struct {
    id: u32,
    app: []const u8,
    summary: []const u8,
    body: []const u8,
    icon: []const u8 = "",
    urgency: Urgency = .normal,
    time_s: i64,
    timeout_ms: i32 = -1,
    read: bool = false,
    /// Shown as a toast until this monotonic time (0: not a toast).
    toast_until_ns: u64 = 0,
    actions: []const Action = &.{},
    sender: []const u8 = "",
    /// Pixels of the image-data hint (premultiplied RGBA), owned.
    image: ?images.Image = null,
    /// Changes with every new image (picture key).
    image_gen: u32 = 0,
    desktop_entry: []const u8 = "",
    /// Not kept in the history after the toast.
    transient: bool = false,
    /// Not removed when an action is invoked.
    resident: bool = false,

    pub fn hasAction(note: *const Note, key: []const u8) bool {
        for (note.actions) |a| if (std.mem.eql(u8, a.key, key)) return true;
        return false;
    }
};

/// Notes that keep their image-data pixels (older ones drop them).
const images_kept = 20;

pub const Reason = enum(u32) { expired = 1, dismissed = 2, closed = 3, undefined = 4 };

pub const Notes = struct {
    gpa: std.mem.Allocator,
    items: std.ArrayList(Note) = .empty,
    next_id: u32 = 1,
    image_gen: u32 = 0,
    dnd: bool = false,
    /// Toast time of a notification without its own timeout (settings file).
    default_timeout_ms: u64 = 5000,
    changed: bool = false,
    /// Called when a notification closes (D-Bus NotificationClosed).
    closed_hook: ?*const fn (context: *anyopaque, id: u32, reason: Reason) void = null,
    action_hook: ?*const fn (context: *anyopaque, id: u32, key: []const u8) void = null,
    hook_context: *anyopaque = undefined,

    pub fn deinit(n: *Notes) void {
        for (n.items.items) |*note| n.free(note);
        n.items.deinit(n.gpa);
    }

    fn free(n: *Notes, note: *Note) void {
        for (note.actions) |a| {
            n.gpa.free(a.key);
            n.gpa.free(a.label);
        }
        n.gpa.free(note.actions);
        inline for (.{ "app", "summary", "body", "icon", "sender", "desktop_entry" }) |f| n.gpa.free(@field(note, f));
        if (note.image) |i| i.deinit(n.gpa);
        note.image = null;
    }

    pub const New = struct {
        app: []const u8,
        summary: []const u8,
        body: []const u8 = "",
        icon: []const u8 = "",
        urgency: Urgency = .normal,
        timeout_ms: i32 = -1,
        replaces: u32 = 0,
        actions: []const Action = &.{},
        sender: []const u8 = "",
        /// Owned by the store after add() (also when add fails).
        image: ?images.Image = null,
        desktop_entry: []const u8 = "",
        transient: bool = false,
        resident: bool = false,
    };

    /// Add or replace a notification. Returns its id.
    pub fn add(n: *Notes, new: New, now_s: i64, now_ns: u64) !u32 {
        errdefer if (new.image) |i| i.deinit(n.gpa);
        const id = if (new.replaces != 0 and n.find(new.replaces) != null) new.replaces else blk: {
            const v = n.next_id;
            n.next_id +%= 1;
            if (n.next_id == 0) n.next_id = 1;
            break :blk v;
        };
        const actions = try n.gpa.alloc(Action, new.actions.len);
        for (new.actions, 0..) |a, i| actions[i] = .{ .key = try n.gpa.dupe(u8, a.key), .label = try n.gpa.dupe(u8, a.label) };
        const shown_ms: u64 = if (new.urgency == .critical) 0 else if (new.timeout_ms > 0) @intCast(new.timeout_ms) else n.default_timeout_ms;
        const note: Note = .{
            .id = id,
            .app = try n.gpa.dupe(u8, clip(new.app, 64)),
            .summary = try n.gpa.dupe(u8, clip(new.summary, 256)),
            .body = try n.gpa.dupe(u8, clip(new.body, 2048)),
            .icon = try n.gpa.dupe(u8, clip(new.icon, 512)),
            .sender = try n.gpa.dupe(u8, clip(new.sender, 64)),
            .desktop_entry = try n.gpa.dupe(u8, clip(new.desktop_entry, 128)),
            .image = new.image,
            .image_gen = if (new.image != null) blk: {
                n.image_gen +%= 1;
                break :blk n.image_gen;
            } else 0,
            .transient = new.transient,
            .resident = new.resident,
            .urgency = new.urgency,
            .time_s = now_s,
            .timeout_ms = new.timeout_ms,
            .actions = actions,
            .toast_until_ns = if (n.dnd and new.urgency != .critical) 0 else if (shown_ms == 0) std.math.maxInt(u64) else now_ns + shown_ms * std.time.ns_per_ms,
        };
        if (n.find(id)) |i| {
            n.free(&n.items.items[i]);
            n.items.items[i] = note;
        } else {
            try n.items.insert(n.gpa, 0, note);
            while (n.items.items.len > 100) {
                var last = n.items.pop().?;
                n.free(&last);
            }
            if (n.items.items.len > images_kept) {
                const old = &n.items.items[images_kept];
                if (old.image) |i| i.deinit(n.gpa);
                old.image = null;
            }
        }
        n.changed = true;
        return id;
    }

    pub fn find(n: *const Notes, id: u32) ?usize {
        for (n.items.items, 0..) |note, i| if (note.id == id) return i;
        return null;
    }

    pub fn remove(n: *Notes, id: u32, reason: Reason) void {
        const i = n.find(id) orelse return;
        var note = n.items.orderedRemove(i);
        n.free(&note);
        n.changed = true;
        if (n.closed_hook) |hook| hook(n.hook_context, id, reason);
    }

    pub fn clear(n: *Notes) void {
        while (n.items.items.len > 0) n.remove(n.items.items[0].id, .dismissed);
    }

    /// The user chose an action ("default": a click on the notification).
    /// Actions the sender did not offer are not sent. A resident
    /// notification stays (its toast ends).
    pub fn invoke(n: *Notes, id: u32, key: []const u8) void {
        const i = n.find(id) orelse return;
        const note = &n.items.items[i];
        const offered = note.hasAction(key);
        if (offered) if (n.action_hook) |hook| hook(n.hook_context, id, key);
        if (offered and note.resident) {
            n.endToast(id);
            return;
        }
        n.remove(id, .dismissed);
    }

    /// The toast of a notification ended (timeout or click on close).
    pub fn endToast(n: *Notes, id: u32) void {
        const i = n.find(id) orelse return;
        n.items.items[i].toast_until_ns = 0;
        n.changed = true;
    }

    /// End the toasts whose time is over. Returns the next end time (0: none).
    pub fn expire(n: *Notes, now_ns: u64) u64 {
        var next: u64 = 0;
        var gone: [8]u32 = undefined;
        var gone_n: usize = 0;
        for (n.items.items) |*note| {
            if (note.toast_until_ns == 0) continue;
            if (note.toast_until_ns <= now_ns) {
                note.toast_until_ns = 0;
                n.changed = true;
                if (note.transient and gone_n < gone.len) {
                    gone[gone_n] = note.id;
                    gone_n += 1;
                }
            } else if (note.toast_until_ns != std.math.maxInt(u64)) {
                next = if (next == 0) note.toast_until_ns else @min(next, note.toast_until_ns);
            }
        }
        for (gone[0..gone_n]) |id| n.remove(id, .expired);
        return next;
    }

    pub fn toasts(n: *const Notes) usize {
        var count: usize = 0;
        for (n.items.items) |note| if (note.toast_until_ns != 0) {
            count += 1;
        };
        return count;
    }

    pub fn unread(n: *const Notes) usize {
        var count: usize = 0;
        for (n.items.items) |note| if (!note.read) {
            count += 1;
        };
        return count;
    }

    pub fn markRead(n: *Notes) void {
        for (n.items.items) |*note| note.read = true;
        n.changed = true;
    }

    pub fn toggleDnd(n: *Notes) void {
        n.dnd = !n.dnd;
        if (n.dnd) for (n.items.items) |*note| {
            if (note.urgency != .critical) note.toast_until_ns = 0;
        };
        n.changed = true;
    }
};

fn clip(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    var end = max;
    while (end > 0 and s[end] & 0xC0 == 0x80) end -= 1;
    return s[0..end];
}

test "add, replace, remove and expire" {
    var n: Notes = .{ .gpa = std.testing.allocator };
    defer n.deinit();
    const a = try n.add(.{ .app = "x", .summary = "one" }, 0, 0);
    const b = try n.add(.{ .app = "x", .summary = "two", .timeout_ms = 1000 }, 0, 0);
    try std.testing.expectEqual(@as(usize, 2), n.unread());
    _ = try n.add(.{ .app = "x", .summary = "two again", .replaces = b }, 0, 0);
    try std.testing.expectEqual(@as(usize, 2), n.items.items.len);
    try std.testing.expectEqualStrings("two again", n.items.items[0].summary);
    _ = n.expire(6000 * std.time.ns_per_ms);
    try std.testing.expectEqual(@as(usize, 0), n.toasts());
    n.remove(a, .dismissed);
    try std.testing.expectEqual(@as(usize, 1), n.items.items.len);
}

test "transient, resident and offered actions" {
    var n: Notes = .{ .gpa = std.testing.allocator };
    defer n.deinit();
    const t = try n.add(.{ .app = "x", .summary = "t", .transient = true, .timeout_ms = 1000 }, 0, 0);
    _ = n.expire(2000 * std.time.ns_per_ms);
    try std.testing.expectEqual(@as(?usize, null), n.find(t));
    const r = try n.add(.{ .app = "x", .summary = "r", .resident = true, .actions = &.{.{ .key = "default", .label = "Open" }} }, 0, 0);
    n.invoke(r, "default");
    try std.testing.expect(n.find(r) != null);
    const p = try n.add(.{ .app = "x", .summary = "p", .image = .{ .width = 1, .height = 1, .pixels = try std.testing.allocator.dupe(u8, "abcd") } }, 0, 0);
    n.invoke(p, "default");
    try std.testing.expectEqual(@as(?usize, null), n.find(p));
}
