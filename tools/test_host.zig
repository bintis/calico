// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//
// calico-test-host: a minimal parent Wayland compositor for tests.
//
// Purpose: nested Hyprland (Aquamarine Wayland backend) needs a parent
// compositor that offers wl_compositor 6, xdg_wm_base 6 or later and
// zwp_linux_dmabuf_v1 4 or later with a default feedback. The feedback names
// the GPU render node. Aquamarine opens that node and allocates its buffers
// on it. This host shows nothing and reads no buffer. It only:
//   - accepts every request (one generic dispatcher creates the objects of
//     every new_id argument and closes every received fd),
//   - sends xdg configure events, releases buffers and answers frame
//     callbacks with a 60 Hz timer,
//   - sends the dmabuf feedback for one render node.
// It never opens a DRM device. It never does mode setting.
//
// Usage: calico-test-host <socket name> [render node]   (socket in XDG_RUNTIME_DIR)
const std = @import("std");
const c = @import("c");

extern const xdg_wm_base_interface: c.struct_wl_interface;
extern const zwp_linux_dmabuf_v1_interface: c.struct_wl_interface;

const Surface = struct {
    resource: *c.struct_wl_resource,
    buffer: ?*c.struct_wl_resource = null,
    attached: bool = false,
    xdg: ?*c.struct_wl_resource = null,
    toplevel: ?*c.struct_wl_resource = null,
    configured: bool = false,
};

const Callback = struct { resource: ?*c.struct_wl_resource = null, surface: ?*Surface = null, ready: bool = false };

var callbacks: [4096]Callback = @splat(.{});
var render_dev: u64 = 0;
var table_fd: i32 = -1;
var table_size: u32 = 0;
var table_count: u16 = 0;
var serial: u32 = 1;
var verbose = false;
const gpa = std.heap.c_allocator;

fn log(comptime fmt: []const u8, args: anytype) void {
    if (verbose) std.debug.print("calico-test-host: " ++ fmt ++ "\n", args);
}

fn eventOpcode(resource: *c.struct_wl_resource, name: []const u8) ?u32 {
    const iface: *const c.struct_wl_interface = @ptrCast(c.wl_resource_get_interface(resource) orelse return null);
    const n: usize = @intCast(iface.event_count);
    for (0..n) |i| {
        if (std.mem.eql(u8, std.mem.span(iface.events[i].name), name)) return @intCast(i);
    }
    return null;
}

fn post(resource: *c.struct_wl_resource, name: []const u8, args: []c.union_wl_argument) void {
    const op = eventOpcode(resource, name) orelse return;
    c.wl_resource_post_event_array(resource, op, if (args.len > 0) args.ptr else null);
}

fn nextSerial() u32 {
    serial +%= 1;
    return serial;
}

fn surfaceOf(resource: ?*c.struct_wl_resource) ?*Surface {
    const r = resource orelse return null;
    return @ptrCast(@alignCast(c.wl_resource_get_user_data(r) orelse return null));
}

// Request handling ------------------------------------------------------------

const Arg = struct { kind: u8, index: usize };

/// The argument types of a message signature, without version digits and "?".
fn argKinds(signature: [*c]const u8, out: *[20]u8) []u8 {
    var n: usize = 0;
    var p = signature;
    while (p.* != 0) : (p += 1) {
        const ch = p.*;
        if (ch == '?' or (ch >= '0' and ch <= '9')) continue;
        if (n < out.len) {
            out[n] = ch;
            n += 1;
        }
    }
    return out[0..n];
}

fn dispatch(_: ?*const anyopaque, target: ?*anyopaque, _: u32, msg: [*c]const c.struct_wl_message, args: [*c]c.union_wl_argument) callconv(.c) c_int {
    const resource: *c.struct_wl_resource = @ptrCast(@alignCast(target.?));
    const client = c.wl_resource_get_client(resource);
    const class = std.mem.span(c.wl_resource_get_class(resource));
    const name = std.mem.span(msg.*.name);
    const version = c.wl_resource_get_version(resource);
    var kinds_buffer: [20]u8 = undefined;
    const kinds = argKinds(msg.*.signature, &kinds_buffer);
    var created: ?*c.struct_wl_resource = null;
    for (kinds, 0..) |k, i| switch (k) {
        'n' => {
            const iface = msg.*.types[i] orelse continue;
            const child = c.wl_resource_create(client, iface, version, args[i].n) orelse {
                c.wl_client_post_no_memory(client);
                return 0;
            };
            c.wl_resource_set_dispatcher(child, dispatch, null, null, null);
            created = child;
        },
        'h' => _ = std.os.linux.close(args[i].h),
        else => {},
    };
    const eql = std.mem.eql;
    if (eql(u8, class, "wl_compositor") and eql(u8, name, "create_surface")) {
        const s = gpa.create(Surface) catch return 0;
        s.* = .{ .resource = created.? };
        c.wl_resource_set_user_data(created.?, s);
        c.wl_resource_set_destructor(created.?, surfaceGone);
    } else if (eql(u8, class, "wl_surface")) {
        const s = surfaceOf(resource) orelse return 0;
        if (eql(u8, name, "attach")) {
            s.buffer = @ptrCast(args[0].o);
            s.attached = true;
        } else if (eql(u8, name, "frame")) {
            addCallback(created.?, s);
        } else if (eql(u8, name, "commit")) {
            commit(s);
        }
    } else if (eql(u8, class, "xdg_wm_base") and eql(u8, name, "get_xdg_surface")) {
        const s = surfaceOf(@ptrCast(args[1].o)) orelse return 0;
        s.xdg = created.?;
        c.wl_resource_set_user_data(created.?, s);
        c.wl_resource_set_destructor(created.?, xdgGone);
    } else if (eql(u8, class, "xdg_surface") and eql(u8, name, "get_toplevel")) {
        const s = surfaceOf(resource) orelse return 0;
        s.toplevel = created.?;
        c.wl_resource_set_user_data(created.?, s);
        c.wl_resource_set_destructor(created.?, toplevelGone);
    } else if (eql(u8, class, "zwp_linux_dmabuf_v1") and (eql(u8, name, "get_default_feedback") or eql(u8, name, "get_surface_feedback"))) {
        sendFeedback(created.?);
    } else if (eql(u8, class, "zwp_linux_buffer_params_v1") and eql(u8, name, "create")) {
        // Answer with a new server-side wl_buffer.
        const buffer = c.wl_resource_create(client, &c.wl_buffer_interface, 1, 0) orelse return 0;
        c.wl_resource_set_dispatcher(buffer, dispatch, null, null, null);
        var a = [_]c.union_wl_argument{.{ .o = @ptrCast(buffer) }};
        post(resource, "created", &a);
    }
    if (eql(u8, name, "destroy") or eql(u8, name, "release")) c.wl_resource_destroy(resource);
    return 0;
}

fn commit(s: *Surface) void {
    if (s.attached) {
        // This host never reads the buffer: release it at once.
        if (s.buffer) |b| post(b, "release", &.{});
        s.attached = false;
        s.buffer = null;
    }
    for (&callbacks) |*cb| if (cb.resource != null and cb.surface == s) {
        cb.ready = true;
    };
    if (s.xdg != null and !s.configured) {
        s.configured = true;
        if (s.toplevel) |t| {
            var states: c.struct_wl_array = .{ .size = 0, .alloc = 0, .data = null };
            var a = [_]c.union_wl_argument{ .{ .i = 1280 }, .{ .i = 720 }, .{ .a = &states } };
            post(t, "configure", &a);
        }
        var a = [_]c.union_wl_argument{.{ .u = nextSerial() }};
        post(s.xdg.?, "configure", &a);
    }
}

fn surfaceGone(resource: ?*c.struct_wl_resource) callconv(.c) void {
    const s = surfaceOf(resource) orelse return;
    if (s.xdg) |x| c.wl_resource_set_user_data(x, null);
    if (s.toplevel) |t| c.wl_resource_set_user_data(t, null);
    for (&callbacks) |*cb| if (cb.surface == s) {
        cb.surface = null;
        cb.ready = true;
    };
    gpa.destroy(s);
}

fn xdgGone(resource: ?*c.struct_wl_resource) callconv(.c) void {
    if (surfaceOf(resource)) |s| {
        s.xdg = null;
        s.configured = false;
    }
}

fn toplevelGone(resource: ?*c.struct_wl_resource) callconv(.c) void {
    if (surfaceOf(resource)) |s| s.toplevel = null;
}

fn addCallback(resource: *c.struct_wl_resource, s: *Surface) void {
    for (&callbacks, 0..) |*cb, i| if (cb.resource == null) {
        cb.* = .{ .resource = resource, .surface = s };
        c.wl_resource_set_user_data(resource, @ptrFromInt(i + 1));
        c.wl_resource_set_destructor(resource, callbackGone);
        return;
    };
    // The table is full: answer at once.
    var a = [_]c.union_wl_argument{.{ .u = 0 }};
    post(resource, "done", &a);
    c.wl_resource_destroy(resource);
}

fn callbackGone(resource: ?*c.struct_wl_resource) callconv(.c) void {
    const i = @intFromPtr(c.wl_resource_get_user_data(resource)) - 1;
    if (i < callbacks.len) callbacks[i] = .{};
}

fn tick(_: ?*anyopaque) callconv(.c) c_int {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
    const ms: u32 = @truncate(@as(u64, @intCast(ts.sec)) * 1000 + @as(u64, @intCast(ts.nsec)) / 1_000_000);
    for (&callbacks) |*cb| if (cb.resource != null and cb.ready) {
        const r = cb.resource.?;
        var a = [_]c.union_wl_argument{.{ .u = ms }};
        post(r, "done", &a);
        c.wl_resource_destroy(r);
    };
    _ = c.wl_event_source_timer_update(timer_source, 16);
    return 0;
}

var timer_source: ?*c.struct_wl_event_source = null;

// dmabuf feedback ---------------------------------------------------------------

const fourcc = struct {
    fn f(s: *const [4]u8) u32 {
        return std.mem.readInt(u32, s, .little);
    }
}.f;

fn makeTable() !void {
    const formats = [_]u32{ fourcc("XR24"), fourcc("AR24"), fourcc("XB24"), fourcc("AB24"), fourcc("XR30"), fourcc("AR30") };
    const modifiers = [_]u64{ 0, 0x00ffffffffffffff }; // LINEAR, INVALID (implicit)
    const rc = std.os.linux.memfd_create("calico-test-host-formats", std.os.linux.MFD.CLOEXEC);
    if (std.os.linux.errno(rc) != .SUCCESS) return error.Memfd;
    table_fd = @intCast(rc);
    var entries: [formats.len * modifiers.len][16]u8 = undefined;
    var n: usize = 0;
    for (formats) |f| for (modifiers) |m| {
        std.mem.writeInt(u32, entries[n][0..4], f, .little);
        std.mem.writeInt(u32, entries[n][4..8], 0, .little);
        std.mem.writeInt(u64, entries[n][8..16], m, .little);
        n += 1;
    };
    const bytes = std.mem.sliceAsBytes(entries[0..n]);
    if (std.os.linux.write(table_fd, bytes.ptr, bytes.len) != bytes.len) return error.Write;
    table_size = @intCast(bytes.len);
    table_count = @intCast(n);
}

fn sendFeedback(r: *c.struct_wl_resource) void {
    var a1 = [_]c.union_wl_argument{ .{ .h = table_fd }, .{ .u = table_size } };
    post(r, "format_table", &a1);
    var dev = render_dev;
    var dev_array: c.struct_wl_array = .{ .size = 8, .alloc = 8, .data = &dev };
    var a2 = [_]c.union_wl_argument{.{ .a = &dev_array }};
    post(r, "main_device", &a2);
    post(r, "tranche_target_device", &a2);
    var indices: [64]u16 = undefined;
    for (0..table_count) |i| indices[i] = @intCast(i);
    var idx_array: c.struct_wl_array = .{ .size = @as(usize, table_count) * 2, .alloc = @as(usize, table_count) * 2, .data = &indices };
    var a3 = [_]c.union_wl_argument{.{ .a = &idx_array }};
    post(r, "tranche_formats", &a3);
    var a4 = [_]c.union_wl_argument{.{ .u = 0 }};
    post(r, "tranche_flags", &a4);
    post(r, "tranche_done", &.{});
    post(r, "done", &.{});
}

// Globals ---------------------------------------------------------------------

fn bind(client: ?*c.struct_wl_client, data: ?*anyopaque, version: u32, id: u32) callconv(.c) void {
    const iface: *const c.struct_wl_interface = @ptrCast(@alignCast(data.?));
    const r = c.wl_resource_create(client, iface, @intCast(version), id) orelse {
        c.wl_client_post_no_memory(client);
        return;
    };
    c.wl_resource_set_dispatcher(r, dispatch, null, null, null);
    const name = std.mem.span(iface.name);
    log("bind {s} v{d}", .{ name, version });
    if (std.mem.eql(u8, name, "wl_seat")) {
        var a = [_]c.union_wl_argument{.{ .u = 0 }};
        post(r, "capabilities", &a);
        if (version >= 2) {
            var b = [_]c.union_wl_argument{.{ .s = "seat0" }};
            post(r, "name", &b);
        }
    }
}

fn global(display: *c.struct_wl_display, iface: *const c.struct_wl_interface, version: c_int) !void {
    const v = @min(version, iface.version);
    if (c.wl_global_create(display, iface, v, @constCast(iface), bind) == null) return error.Global;
}

fn stop(_: c_int, data: ?*anyopaque) callconv(.c) c_int {
    c.wl_display_terminate(@ptrCast(data.?));
    return 0;
}

fn cString(buffer: []u8, s: []const u8) ![:0]u8 {
    if (s.len >= buffer.len) return error.TooLong;
    @memcpy(buffer[0..s.len], s);
    buffer[s.len] = 0;
    return buffer[0..s.len :0];
}

fn devMajor(dev: u64) u64 {
    return ((dev >> 8) & 0xfff) | ((dev >> 32) & ~@as(u64, 0xfff));
}

fn devMinor(dev: u64) u64 {
    return (dev & 0xff) | ((dev >> 12) & ~@as(u64, 0xff));
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        std.debug.print("usage: calico-test-host <socket name> [render node]\n", .{});
        return 2;
    }
    verbose = init.environ_map.get("CALICO_TEST_HOST_VERBOSE") != null;
    const node = if (args.len > 2) args[2] else "/dev/dri/renderD128";
    var path: [256]u8 = undefined;
    const z = try cString(&path, node);
    var st: c.struct_stat = undefined;
    if (c.stat(z.ptr, &st) != 0) {
        std.debug.print("calico-test-host: cannot stat {s}\n", .{node});
        return 1;
    }
    // Only a DRM render node (major 226, minor 128 or more). Never a KMS node.
    if (devMajor(st.st_rdev) != 226 or devMinor(st.st_rdev) < 128) {
        std.debug.print("calico-test-host: {s} is not a DRM render node\n", .{node});
        return 1;
    }
    render_dev = st.st_rdev;
    try makeTable();
    const display = c.wl_display_create() orelse return error.Display;
    defer c.wl_display_destroy(display);
    var name_buffer: [128]u8 = undefined;
    const socket_name = try cString(&name_buffer, args[1]);
    if (c.wl_display_add_socket(display, socket_name.ptr) != 0) {
        std.debug.print("calico-test-host: cannot create socket {s}\n", .{args[1]});
        return 1;
    }
    _ = c.wl_display_init_shm(display);
    try global(display, &c.wl_compositor_interface, 6);
    try global(display, &c.wl_subcompositor_interface, 1);
    try global(display, &xdg_wm_base_interface, 7);
    try global(display, &zwp_linux_dmabuf_v1_interface, 5);
    try global(display, &c.wl_seat_interface, 9);
    const loop = c.wl_display_get_event_loop(display);
    timer_source = c.wl_event_loop_add_timer(loop, tick, null);
    _ = c.wl_event_source_timer_update(timer_source, 16);
    _ = c.wl_event_loop_add_signal(loop, c.SIGTERM, stop, display);
    _ = c.wl_event_loop_add_signal(loop, c.SIGINT, stop, display);
    std.debug.print(
        "calico-test-host: listening on {s}, render node {s} ({d}:{d})\n",
        .{ args[1], node, devMajor(st.st_rdev), devMinor(st.st_rdev) },
    );
    c.wl_display_run(display);
    c.wl_display_destroy_clients(display);
    return 0;
}
