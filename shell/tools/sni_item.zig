// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! calico-sni-test: a StatusNotifierItem with a dbusmenu for the tray tests
//! (shell/tools/dbus.sh). It prints one line per call it gets.
//! Usage: calico-sni-test [--id ID] [--title T] [--icon-name N]
//!   [--theme-path DIR] [--pixmap] [--by-path] [--twice] [--status S]
//!   [--change-after MS] [--exit-after MS]
//!   --by-path   register with the object path (libappindicator style)
//!   --twice     register again with the unique name (duplicate test)
const std = @import("std");
const linux = std.os.linux;
const dbus = @import("dbus");
const loop_mod = dbus.event_loop;

const item_iface = "org.kde.StatusNotifierItem";
const menu_iface = "com.canonical.dbusmenu";

var opts: struct {
    id: []const u8 = "calico-sni-test",
    title: []const u8 = "SNI test",
    icon_name: []const u8 = "",
    theme_path: []const u8 = "",
    pixmap: bool = false,
    by_path: bool = false,
    twice: bool = false,
    status: []const u8 = "Active",
    change_after: u64 = 0,
    exit_after: u64 = 30_000,
} = .{};

var name_buf: [96]u8 = undefined;
var service: []const u8 = "";
var muted = false;
var changed = false;
var running = true;
var pixels: [32 * 32 * 4]u8 = undefined;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    _ = linux.write(1, line.ptr, line.len);
}

fn fillPixmap(hue: u8) void {
    for (0..32) |y| for (0..32) |x| {
        const p = pixels[(y * 32 + x) * 4 ..][0..4];
        const dx = @as(i32, @intCast(x)) - 16;
        const dy = @as(i32, @intCast(y)) - 16;
        const inside = dx * dx + dy * dy < 15 * 15;
        // ARGB32, network byte order.
        p.* = if (inside) .{ 255, hue, @intCast(x * 8), @intCast(255 - y * 6) } else .{ 0, 0, 0, 0 };
    };
}

fn itemProp(_: *anyopaque, a: std.mem.Allocator, iface: []const u8, name: []const u8) ?dbus.Prop {
    const prop_name = name;
    const eql = std.mem.eql;
    if (!eql(u8, iface, item_iface)) return null;
    if (eql(u8, prop_name, "Category")) return .{ .signature = "s", .value = .{ .string = "ApplicationStatus" } };
    if (eql(u8, prop_name, "Id")) return .{ .signature = "s", .value = .{ .string = opts.id } };
    if (eql(u8, prop_name, "Title")) return .{ .signature = "s", .value = .{ .string = opts.title } };
    if (eql(u8, prop_name, "Status")) return .{ .signature = "s", .value = .{ .string = opts.status } };
    if (eql(u8, prop_name, "IconName")) return .{ .signature = "s", .value = .{ .string = opts.icon_name } };
    if (eql(u8, prop_name, "IconThemePath")) return .{ .signature = "s", .value = .{ .string = opts.theme_path } };
    if (eql(u8, prop_name, "Menu")) return .{ .signature = "o", .value = .{ .string = "/MenuBar" } };
    if (eql(u8, prop_name, "ItemIsMenu")) return .{ .signature = "b", .value = .{ .boolean = false } };
    if (eql(u8, prop_name, "IconPixmap")) {
        if (!opts.pixmap) return .{ .signature = "a(iiay)", .value = .{ .array = &.{} } };
        const list = a.alloc(dbus.Value, 1) catch return null;
        list[0] = .{ .tuple = a.dupe(dbus.Value, &.{ .{ .int = 32 }, .{ .int = 32 }, .{ .bytes = &pixels } }) catch return null };
        return .{ .signature = "a(iiay)", .value = .{ .array = list } };
    }
    if (eql(u8, prop_name, "ToolTip")) return .{ .signature = "(sa(iiay)ss)", .value = .{ .tuple = a.dupe(dbus.Value, &.{
        .{ .string = "" }, .{ .array = &.{} }, .{ .string = opts.title }, .{ .string = "test item" },
    }) catch return null } };
    return null;
}

fn itemMethod(_: *anyopaque, bus: *dbus.Bus, m: *const dbus.Message) bool {
    if (!std.mem.eql(u8, m.interface, item_iface)) return false;
    say("call {s} {d} {d}", .{ m.member, m.arg(0).number() orelse 0, m.arg(1).number() orelse 0 });
    bus.reply(m, "", &.{});
    return true;
}

fn entry(a: std.mem.Allocator, id: i32, props: []const dbus.Entry, children: []const dbus.Value) !dbus.Value {
    return .{ .tuple = try a.dupe(dbus.Value, &.{ .{ .int = id }, .{ .dict = try a.dupe(dbus.Entry, props) }, .{ .array = try a.dupe(dbus.Value, children) } }) };
}

fn prop(a: std.mem.Allocator, key: []const u8, sig: []const u8, v: dbus.Value) !dbus.Entry {
    return .{ .key = .{ .string = key }, .value = try dbus.variant(a, sig, v) };
}

fn layout(a: std.mem.Allocator, parent: i64) !dbus.Value {
    const sub = [_]dbus.Value{
        try dbus.variant(a, "(ia{sv}av)", try entry(a, 5, &.{try prop(a, "label", "s", .{ .string = "Sub item" })}, &.{})),
    };
    if (parent == 4) return entry(a, 4, &.{}, &sub);
    const rows = [_]dbus.Value{
        try dbus.variant(a, "(ia{sv}av)", try entry(a, 1, &.{try prop(a, "label", "s", .{ .string = "_Open window" })}, &.{})),
        try dbus.variant(a, "(ia{sv}av)", try entry(a, 2, &.{try prop(a, "type", "s", .{ .string = "separator" })}, &.{})),
        try dbus.variant(a, "(ia{sv}av)", try entry(a, 3, &.{
            try prop(a, "label", "s", .{ .string = "Mute" }),
            try prop(a, "toggle-type", "s", .{ .string = "checkmark" }),
            try prop(a, "toggle-state", "i", .{ .int = @intFromBool(muted) }),
        }, &.{})),
        try dbus.variant(a, "(ia{sv}av)", try entry(a, 4, &.{
            try prop(a, "label", "s", .{ .string = "More" }),
            try prop(a, "children-display", "s", .{ .string = "submenu" }),
        }, &sub)),
        try dbus.variant(a, "(ia{sv}av)", try entry(a, 6, &.{
            try prop(a, "label", "s", .{ .string = "Disabled" }),
            try prop(a, "enabled", "b", .{ .boolean = false }),
        }, &.{})),
        try dbus.variant(a, "(ia{sv}av)", try entry(a, 7, &.{try prop(a, "label", "s", .{ .string = "Quit" })}, &.{})),
    };
    return entry(a, 0, &.{try prop(a, "children-display", "s", .{ .string = "submenu" })}, &rows);
}

fn menuMethod(_: *anyopaque, bus: *dbus.Bus, m: *const dbus.Message) bool {
    if (!std.mem.eql(u8, m.interface, menu_iface)) return false;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    if (std.mem.eql(u8, m.member, "GetLayout")) {
        const parent = m.arg(0).number() orelse 0;
        say("menu GetLayout {d}", .{parent});
        const l = layout(a, parent) catch return false;
        bus.reply(m, "u(ia{sv}av)", &.{ .{ .uint = 1 }, l });
    } else if (std.mem.eql(u8, m.member, "AboutToShow")) {
        say("menu AboutToShow {d}", .{m.arg(0).number() orelse 0});
        bus.reply(m, "b", &.{.{ .boolean = false }});
    } else if (std.mem.eql(u8, m.member, "Event")) {
        const id = m.arg(0).number() orelse 0;
        say("menu Event {d} {s}", .{ id, m.arg(1).str() orelse "" });
        if (id == 3) muted = !muted;
        if (id == 7) running = false;
        bus.reply(m, "", &.{});
    } else return false;
    return true;
}

fn onName(_: *anyopaque, bus: *dbus.Bus, m: *const dbus.Message) void {
    say("name {s} -> {d}", .{ service, m.arg(0).number() orelse -1 });
    const text = if (opts.by_path) "/StatusNotifierItem" else service;
    bus.call(.{
        .destination = "org.kde.StatusNotifierWatcher",
        .path = "/StatusNotifierWatcher",
        .interface = "org.kde.StatusNotifierWatcher",
        .member = "RegisterStatusNotifierItem",
        .signature = "s",
        .args = &.{.{ .string = text }},
    }, bus, onRegistered) catch {};
    if (opts.twice) bus.call(.{
        .destination = "org.kde.StatusNotifierWatcher",
        .path = "/StatusNotifierWatcher",
        .interface = "org.kde.StatusNotifierWatcher",
        .member = "RegisterStatusNotifierItem",
        .signature = "s",
        .args = &.{.{ .string = bus.uniqueName() }},
    }, bus, onRegistered) catch {};
}

fn onRegistered(_: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    if (m.kind == .err) say("register failed: {s}", .{m.error_name}) else say("registered", .{});
}

fn onReady(_: *anyopaque, bus: *dbus.Bus) void {
    service = std.fmt.bufPrint(&name_buf, "org.kde.StatusNotifierItem-{d}-1", .{linux.getpid()}) catch "";
    bus.requestName(service, dbus.name_do_not_queue, bus, onName) catch {};
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        const next = if (i + 1 < args.len) args[i + 1] else "";
        const eql = std.mem.eql;
        if (eql(u8, a, "--id")) {
            opts.id = next;
            i += 1;
        } else if (eql(u8, a, "--title")) {
            opts.title = next;
            i += 1;
        } else if (eql(u8, a, "--icon-name")) {
            opts.icon_name = next;
            i += 1;
        } else if (eql(u8, a, "--theme-path")) {
            opts.theme_path = next;
            i += 1;
        } else if (eql(u8, a, "--status")) {
            opts.status = next;
            i += 1;
        } else if (eql(u8, a, "--change-after")) {
            opts.change_after = std.fmt.parseInt(u64, next, 10) catch 0;
            i += 1;
        } else if (eql(u8, a, "--exit-after")) {
            opts.exit_after = std.fmt.parseInt(u64, next, 10) catch 30_000;
            i += 1;
        } else if (eql(u8, a, "--pixmap")) {
            opts.pixmap = true;
        } else if (eql(u8, a, "--by-path")) {
            opts.by_path = true;
        } else if (eql(u8, a, "--twice")) {
            opts.twice = true;
        }
    }
    fillPixmap(220);
    const gpa = std.heap.page_allocator;
    var loop = try loop_mod.Loop.init();
    var bus = dbus.Bus.init(gpa, &loop);
    bus.ready_hook = onReady;
    bus.ready_context = &bus;
    const address = init.environ_map.get("DBUS_SESSION_BUS_ADDRESS") orelse return 1;
    try bus.open(address);
    var nothing: u8 = 0;
    try bus.exportObject(.{
        .path = "/StatusNotifierItem",
        .context = &nothing,
        .method = itemMethod,
        .get = itemProp,
        .props = &.{
            .{ .interface = item_iface, .name = "Category" },
            .{ .interface = item_iface, .name = "Id" },
            .{ .interface = item_iface, .name = "Title" },
            .{ .interface = item_iface, .name = "Status" },
            .{ .interface = item_iface, .name = "IconName" },
            .{ .interface = item_iface, .name = "IconThemePath" },
            .{ .interface = item_iface, .name = "IconPixmap" },
            .{ .interface = item_iface, .name = "Menu" },
            .{ .interface = item_iface, .name = "ItemIsMenu" },
            .{ .interface = item_iface, .name = "ToolTip" },
        },
    });
    try bus.exportObject(.{ .path = "/MenuBar", .context = &nothing, .method = menuMethod });
    const start = loop_mod.nowNs();
    var events: [8]linux.epoll_event = undefined;
    while (running and bus.connected()) {
        const ready = loop.poll(&events, 100);
        for (ready) |ev| loop_mod.Loop.run(ev);
        const ms = (loop_mod.nowNs() - start) / std.time.ns_per_ms;
        if (opts.change_after > 0 and !changed and ms >= opts.change_after) {
            changed = true;
            fillPixmap(40);
            opts.title = "SNI test (changed)";
            bus.signal("/StatusNotifierItem", item_iface, "NewIcon", "", &.{}) catch {};
            bus.signal("/StatusNotifierItem", item_iface, "NewTitle", "", &.{}) catch {};
            say("changed icon", .{});
        }
        if (ms >= opts.exit_after) break;
    }
    say("exit", .{});
    return 0;
}
