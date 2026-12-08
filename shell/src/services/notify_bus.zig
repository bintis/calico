// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The notification server (design R6, M3): org.freedesktop.Notifications
//! (specification 1.2) at /org/freedesktop/Notifications on the session
//! bus. Notifications go into the store (services/notes.zig); the store
//! hooks send NotificationClosed and ActionInvoked. The shell asks for the
//! name with DO_NOT_QUEUE: when another server (cosmic-notifications) owns
//! it, the shell only writes a log line. With --replace-notifications it
//! asks with REPLACE_EXISTING | ALLOW_REPLACEMENT. Both allow replacement,
//! so a later shell started with --replace-notifications takes the name.
const std = @import("std");
const dbus = @import("../core/dbus.zig");
const images = @import("../core/images.zig");
const loop = @import("../core/loop.zig");
const notes_mod = @import("notes.zig");
const Notes = notes_mod.Notes;

pub const name = "org.freedesktop.Notifications";
pub const path = "/org/freedesktop/Notifications";
const iface = "org.freedesktop.Notifications";

/// Largest side of a stored image-data picture (pixels).
const image_px: u32 = 96;

const xml =
    \\<interface name="org.freedesktop.Notifications">
    \\<method name="Notify"><arg name="app_name" type="s" direction="in"/><arg name="replaces_id" type="u" direction="in"/><arg name="app_icon" type="s" direction="in"/><arg name="summary" type="s" direction="in"/><arg name="body" type="s" direction="in"/><arg name="actions" type="as" direction="in"/><arg name="hints" type="a{sv}" direction="in"/><arg name="expire_timeout" type="i" direction="in"/><arg name="id" type="u" direction="out"/></method>
    \\<method name="CloseNotification"><arg name="id" type="u" direction="in"/></method>
    \\<method name="GetCapabilities"><arg name="capabilities" type="as" direction="out"/></method>
    \\<method name="GetServerInformation"><arg name="name" type="s" direction="out"/><arg name="vendor" type="s" direction="out"/><arg name="version" type="s" direction="out"/><arg name="spec_version" type="s" direction="out"/></method>
    \\<signal name="NotificationClosed"><arg name="id" type="u"/><arg name="reason" type="u"/></signal>
    \\<signal name="ActionInvoked"><arg name="id" type="u"/><arg name="action_key" type="s"/></signal>
    \\<signal name="ActivationToken"><arg name="id" type="u"/><arg name="activation_token" type="s"/></signal>
    \\</interface>
    \\
;

pub const NotifyBus = struct {
    bus: *dbus.Bus,
    notes: *Notes,
    owned: bool = false,
    replace: bool = false,

    /// Export the object, hook the store and ask for the name. Call when
    /// the bus is connected. The server must not move after start.
    pub fn start(nb: *NotifyBus, bus: *dbus.Bus, notes: *Notes, replace: bool) void {
        nb.* = .{ .bus = bus, .notes = notes, .replace = replace };
        bus.exportObject(.{ .path = path, .context = nb, .xml = xml, .method = onMethod }) catch return;
        bus.watch(.{ .sender = "org.freedesktop.DBus", .interface = "org.freedesktop.DBus" }, nb, onDaemonSignal) catch {};
        notes.closed_hook = onClosed;
        notes.action_hook = onAction;
        notes.hook_context = nb;
        const flags: u32 = if (replace) dbus.name_replace_existing | dbus.name_allow_replacement else dbus.name_do_not_queue | dbus.name_allow_replacement;
        bus.requestName(name, flags, nb, onRequestName) catch {};
    }
};

fn of(context: *anyopaque) *NotifyBus {
    return @ptrCast(@alignCast(context));
}

fn onRequestName(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const nb = of(context);
    if (m.kind != .ret) {
        std.debug.print(
            "calico-shell: notifications: RequestName failed: {s} {s}\n",
            .{ m.error_name, m.errorText() },
        );
        return;
    }
    const code: u64 = @bitCast(m.arg(0).number() orelse 0);
    switch (code) {
        dbus.name_primary_owner, dbus.name_already_owner => {
            nb.owned = true;
            std.debug.print("calico-shell: notifications: serving {s}\n", .{name});
        },
        dbus.name_in_queue => std.debug.print(
            "calico-shell: notifications: {s} is owned by another server; queued for it\n",
            .{name},
        ),
        else => std.debug.print(
            "calico-shell: notifications: {s} is owned by another server (start with " ++
                "--replace-notifications to take it)\n",
            .{name},
        ),
    }
}

fn onDaemonSignal(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const nb = of(context);
    const arg = m.arg(0).str() orelse return;
    if (!std.mem.eql(u8, arg, name)) return;
    if (std.mem.eql(u8, m.member, "NameAcquired")) {
        if (!nb.owned) std.debug.print("calico-shell: notifications: acquired {s}\n", .{name});
        nb.owned = true;
    } else if (std.mem.eql(u8, m.member, "NameLost")) {
        std.debug.print("calico-shell: notifications: lost {s} to another server\n", .{name});
        nb.owned = false;
    }
}

fn onClosed(context: *anyopaque, id: u32, reason: notes_mod.Reason) void {
    const nb = of(context);
    nb.bus.signal(path, iface, "NotificationClosed", "uu", &.{ .{ .uint = id }, .{ .uint = @intFromEnum(reason) } }) catch {};
}

fn onAction(context: *anyopaque, id: u32, key: []const u8) void {
    const nb = of(context);
    nb.bus.signal(path, iface, "ActionInvoked", "us", &.{ .{ .uint = id }, .{ .string = key } }) catch {};
}

fn onMethod(context: *anyopaque, bus: *dbus.Bus, m: *const dbus.Message) bool {
    const nb = of(context);
    if (!std.mem.eql(u8, m.interface, iface) and m.interface.len != 0) return false;
    const member = m.member;
    const eql = std.mem.eql;
    if (eql(u8, member, "Notify")) {
        if (!eql(u8, m.signature, "susssasa{sv}i")) {
            bus.replyError(m, "org.freedesktop.DBus.Error.InvalidArgs", "signature susssasa{sv}i expected");
            return true;
        }
        const id = notify(nb, m) catch |err| {
            bus.replyError(m, "org.freedesktop.DBus.Error.Failed", @errorName(err));
            return true;
        };
        bus.reply(m, "u", &.{.{ .uint = id }});
    } else if (eql(u8, member, "CloseNotification")) {
        const id: u32 = @intCast(@as(u64, @bitCast(m.arg(0).number() orelse 0)) & 0xffff_ffff);
        nb.notes.remove(id, .closed);
        bus.reply(m, "", &.{});
    } else if (eql(u8, member, "GetCapabilities")) {
        bus.reply(m, "as", &.{.{ .array = &.{
            .{ .string = "body" },
            .{ .string = "actions" },
            .{ .string = "icon-static" },
            .{ .string = "persistence" },
        } }});
    } else if (eql(u8, member, "GetServerInformation")) {
        bus.reply(
            m,
            "ssss",
            &.{
                .{ .string = "calico-shell" },
                .{ .string = "Calico" },
                .{ .string = "0.1.0" },
                .{ .string = "1.2" },
            },
        );
    } else return false;
    return true;
}

fn notify(nb: *NotifyBus, m: *const dbus.Message) !u32 {
    const gpa = nb.notes.gpa;
    const hints = m.arg(6);
    // Actions: key, label pairs.
    var actions: [8]notes_mod.Action = undefined;
    var action_n: usize = 0;
    const list = m.arg(5).items();
    var i: usize = 0;
    while (i + 1 < list.len and action_n < actions.len) : (i += 2) {
        actions[action_n] = .{ .key = list[i].str() orelse "", .label = list[i + 1].str() orelse "" };
        action_n += 1;
    }
    const urgency: notes_mod.Urgency = if (hints.get("urgency")) |u| switch (u.number() orelse 1) {
        0 => .low,
        2 => .critical,
        else => .normal,
    } else .normal;
    // Icon order of the specification: image-data, image-path, app_icon,
    // icon_data.
    var icon: []const u8 = m.arg(2).str() orelse "";
    const no_icon = hints.get("image-path") == null and hints.get("image_path") == null and icon.len == 0;
    const image = imageData(gpa, hints.get("image-data") orelse hints.get("image_data")) orelse
        if (no_icon) imageData(gpa, hints.get("icon_data")) else null;
    if (hints.get("image-path") orelse hints.get("image_path")) |p| if (p.str()) |s| if (s.len > 0) {
        icon = s;
    };
    if (std.mem.startsWith(u8, icon, "file://")) icon = icon["file://".len..];
    const desktop = if (hints.get("desktop-entry")) |d| d.str() orelse "" else "";
    var app = m.arg(0).str() orelse "";
    if (app.len == 0) app = if (desktop.len > 0) desktop else "";
    const timeout = std.math.clamp(m.arg(7).number() orelse -1, -1, std.math.maxInt(i32));
    return nb.notes.add(.{
        .app = app,
        .summary = m.arg(3).str() orelse "",
        .body = m.arg(4).str() orelse "",
        .icon = icon,
        .urgency = urgency,
        .timeout_ms = @intCast(if (timeout == 0) -1 else timeout),
        .replaces = @intCast(@as(u64, @bitCast(m.arg(1).number() orelse 0)) & 0xffff_ffff),
        .actions = actions[0..action_n],
        .sender = m.sender,
        .image = image,
        .desktop_entry = desktop,
        .transient = if (hints.get("transient")) |t| t.flag() orelse false else false,
        .resident = if (hints.get("resident")) |r| r.flag() orelse false else false,
    }, loop.realtimeS(), loop.nowNs());
}

/// The image-data hint (iiibiiay): width, height, rowstride, has_alpha,
/// bits_per_sample, channels, data. Returns premultiplied RGBA, at most
/// image_px wide.
pub fn imageData(gpa: std.mem.Allocator, hint: ?dbus.Value) ?images.Image {
    const fields = (hint orelse return null).items();
    if (fields.len < 7) return null;
    const w = fields[0].number() orelse return null;
    const h = fields[1].number() orelse return null;
    const stride = fields[2].number() orelse return null;
    const alpha = fields[3].flag() orelse false;
    const bits = fields[4].number() orelse 8;
    const channels = fields[5].number() orelse return null;
    const data = fields[6].str() orelse return null;
    if (w <= 0 or h <= 0 or w > 4096 or h > 4096 or bits != 8) return null;
    if (channels != 3 and channels != 4) return null;
    if (alpha and channels != 4) return null;
    const uw: usize = @intCast(w);
    const uh: usize = @intCast(h);
    const ch: usize = @intCast(channels);
    if (stride < w * channels) return null;
    const us: usize = @intCast(stride);
    if (data.len < (uh - 1) * us + uw * ch) return null;
    const full = gpa.alloc(u8, uw * uh * 4) catch return null;
    defer gpa.free(full);
    for (0..uh) |y| for (0..uw) |x| {
        const s = data[y * us + x * ch ..];
        const o = full[(y * uw + x) * 4 ..][0..4];
        o.* = .{ s[0], s[1], s[2], if (ch == 4) s[3] else 255 };
    };
    const src: images.Image = .{ .width = @intCast(uw), .height = @intCast(uh), .pixels = full };
    const side = @max(src.width, src.height);
    const target_w: u32 = if (side > image_px) @max(1, src.width * image_px / side) else src.width;
    return images.shrink(gpa, src, target_w) catch null;
}

test "image-data becomes premultiplied RGBA" {
    const gpa = std.testing.allocator;
    const data = [_]u8{ 255, 0, 0, 255, 0, 0, 255, 0, 9, 9 };
    const fields = [_]dbus.Value{ .{ .int = 2 }, .{ .int = 1 }, .{ .int = 10 }, .{ .boolean = true }, .{ .int = 8 }, .{ .int = 4 }, .{ .bytes = &data } };
    const img = imageData(gpa, .{ .tuple = &fields }).?;
    defer img.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 2), img.width);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 0, 0, 0 }, img.pixels);
    try std.testing.expectEqual(@as(?images.Image, null), imageData(gpa, .{ .tuple = fields[0..3] }));
}
