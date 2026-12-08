// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Display configuration through wlr-output-management-unstable-v1
//! (docs/compositors.md, "Display configuration"). The settings program uses
//! this client when the active driver has `outputs_config` and no own
//! `monitors` contribution. Each call opens a short Wayland connection,
//! reads the heads and modes, and closes the connection before it returns.
const std = @import("std");
const c = @import("c");
const api = @import("../compositor/api.zig");

const max_heads = 16;
const max_modes = 256;

const Mode = struct {
    proxy: *c.struct_zwlr_output_mode_v1,
    head: usize,
    w: i32 = 0,
    h: i32 = 0,
    mhz: i32 = 0,
    preferred: bool = false,

    fn hz(m: Mode) f64 {
        return @as(f64, @floatFromInt(m.mhz)) / 1000.0;
    }
};

const Head = struct {
    proxy: *c.struct_zwlr_output_head_v1,
    s: *Session,
    name: []const u8 = "",
    desc: []const u8 = "",
    make: []const u8 = "",
    model: []const u8 = "",
    serial: []const u8 = "",
    phys: [2]i32 = .{ 0, 0 },
    enabled: bool = false,
    current: ?*c.struct_zwlr_output_mode_v1 = null,
    x: i32 = 0,
    y: i32 = 0,
    transform: i32 = 0,
    scale: f64 = 1,
};

/// The state that the page wants for one head (matched by name).
pub const Want = struct {
    name: []const u8,
    enabled: bool,
    w: i32,
    h: i32,
    hz: f64,
    x: i32,
    y: i32,
    scale: f64,
    /// 0 to 3: normal, 90, 180, 270 degrees.
    transform: u8,
};

pub const Result = enum { unchanged, applied, failed, cancelled, unavailable };

const Session = struct {
    a: std.mem.Allocator,
    display: ?*c.struct_wl_display = null,
    manager: ?*c.struct_zwlr_output_manager_v1 = null,
    version: u32 = 0,
    serial: u32 = 0,
    done: bool = false,
    result: ?Result = null,
    heads: [max_heads]Head = undefined,
    head_n: usize = 0,
    modes: [max_modes]Mode = undefined,
    mode_n: usize = 0,

    /// Connect, bind the manager and read all heads up to the first `done`.
    fn open(s: *Session) bool {
        const d = c.wl_display_connect(null) orelse return false;
        s.display = d;
        const reg = c.wl_display_get_registry(d) orelse return false;
        defer c.wl_registry_destroy(reg);
        _ = c.wl_registry_add_listener(reg, &registry_listener, s);
        for (0..4) |_| {
            if (s.done) break;
            if (c.wl_display_roundtrip(d) < 0) return false;
        }
        return s.done;
    }

    fn close(s: *Session) void {
        const d = s.display orelse return;
        for (s.modes[0..s.mode_n]) |m| c.wl_proxy_destroy(@ptrCast(m.proxy));
        for (s.heads[0..s.head_n]) |h| c.wl_proxy_destroy(@ptrCast(h.proxy));
        if (s.manager) |m| c.wl_proxy_destroy(@ptrCast(m));
        c.wl_display_disconnect(d);
    }

    fn modeOf(s: *const Session, proxy: ?*c.struct_zwlr_output_mode_v1) ?*const Mode {
        const p = proxy orelse return null;
        for (s.modes[0..s.mode_n]) |*m| if (m.proxy == p) return m;
        return null;
    }

    /// The current mode, else the preferred mode, else the first mode.
    fn shownMode(s: *const Session, hi: usize) ?*const Mode {
        if (s.modeOf(s.heads[hi].current)) |m| return m;
        var first: ?*const Mode = null;
        for (s.modes[0..s.mode_n]) |*m| if (m.head == hi) {
            if (m.preferred) return m;
            if (first == null) first = m;
        };
        return first;
    }

    /// The mode of head `hi` with the size `w`x`h` and the nearest refresh.
    fn findMode(s: *const Session, hi: usize, w: i32, h: i32, hz: f64) ?*const Mode {
        var best: ?*const Mode = null;
        var best_d: f64 = 0.5;
        for (s.modes[0..s.mode_n]) |*m| if (m.head == hi and m.w == w and m.h == h) {
            // umbriel 0.1.0 sends no refresh (0): any refresh agrees.
            const d = if (m.mhz == 0) 0 else @abs(m.hz() - hz);
            if (d < best_d) {
                best = m;
                best_d = d;
            }
        };
        return best;
    }

    fn monitor(s: *const Session, hi: usize) api.Monitor {
        const h = &s.heads[hi];
        var list: std.ArrayList([]const u8) = .empty;
        for (s.modes[0..s.mode_n]) |m| if (m.head == hi) {
            const t = std.fmt.allocPrint(s.a, "{d}x{d}@{d:.3}Hz", .{ m.w, m.h, m.hz() }) catch
                break;
            list.append(s.a, t) catch break;
        };
        const m = s.shownMode(hi);
        return .{
            .id = @intCast(hi),
            .name = h.name,
            .description = h.desc,
            .make = h.make,
            .model = h.model,
            .serial = h.serial,
            .x = h.x,
            .y = h.y,
            .width = if (m) |v| v.w else 0,
            .height = if (m) |v| v.h else 0,
            .physicalWidth = h.phys[0],
            .physicalHeight = h.phys[1],
            .refreshRate = if (m) |v| v.hz() else 60,
            .scale = h.scale,
            .transform = h.transform,
            .disabled = !h.enabled,
            .availableModes = list.items,
        };
    }

    fn wantOf(s: *const Session, hi: usize, wants: []const Want) ?Want {
        for (wants) |w| if (std.mem.eql(u8, w.name, s.heads[hi].name)) return w;
        return null;
    }

    /// The state of head `hi` in the compositor, as a `Want`.
    fn current(s: *const Session, hi: usize) Want {
        const h = s.heads[hi];
        const m = s.modeOf(h.current);
        return .{
            .name = h.name,
            .enabled = h.enabled,
            .w = if (m) |v| v.w else 0,
            .h = if (m) |v| v.h else 0,
            .hz = if (m) |v| v.hz() else 0,
            .x = h.x,
            .y = h.y,
            .scale = h.scale,
            .transform = @intCast(@mod(h.transform, 4)),
        };
    }

    /// True when a head in `wants` differs from the state of the compositor.
    fn differs(s: *const Session, wants: []const Want) bool {
        for (0..s.head_n) |hi| {
            const w = s.wantOf(hi, wants) orelse continue;
            const cur = s.current(hi);
            if (w.enabled != cur.enabled) return true;
            if (!w.enabled) continue;
            if (cur.w != w.w or cur.h != w.h) return true;
            if (cur.hz > 0 and @abs(cur.hz - w.hz) >= 0.05) return true;
            if (cur.x != w.x or cur.y != w.y or cur.transform != w.transform) return true;
            if (@abs(cur.scale - w.scale) >= 0.001) return true;
        }
        return false;
    }

    /// Set mode, position, transform and scale of head `hi` in a configuration.
    fn configure(s: *const Session, ch: CfgHead, hi: usize, v: Want) void {
        if (s.findMode(hi, v.w, v.h, v.hz)) |m| {
            c.zwlr_output_configuration_head_v1_set_mode(ch, m.proxy);
        } else if (v.w > 0 and v.h > 0) {
            const mhz: i32 = @intFromFloat(@round(v.hz * 1000.0));
            c.zwlr_output_configuration_head_v1_set_custom_mode(ch, v.w, v.h, mhz);
        }
        c.zwlr_output_configuration_head_v1_set_position(ch, v.x, v.y);
        // A flipped transform stays flipped when the page keeps its rotation.
        const t = s.heads[hi].transform;
        const keep = @mod(t, 4) == v.transform;
        c.zwlr_output_configuration_head_v1_set_transform(ch, if (keep) t else v.transform);
        c.zwlr_output_configuration_head_v1_set_scale(ch, @intFromFloat(@round(v.scale * 256.0)));
    }

    /// Send one configuration with all heads, then test or apply it. A head
    /// that is not in `wants` keeps its current state.
    fn run(s: *Session, wants: []const Want, apply_it: bool) Result {
        const cfg = c.zwlr_output_manager_v1_create_configuration(s.manager, s.serial) orelse
            return .failed;
        defer c.zwlr_output_configuration_v1_destroy(cfg);
        _ = c.zwlr_output_configuration_v1_add_listener(cfg, &config_listener, s);
        var heads: [max_heads]CfgHead = @splat(null);
        defer for (heads) |ch| if (ch) |p| c.wl_proxy_destroy(@ptrCast(p));
        for (0..s.head_n) |hi| {
            const v = s.wantOf(hi, wants) orelse s.current(hi);
            const head = s.heads[hi].proxy;
            if (!v.enabled) {
                c.zwlr_output_configuration_v1_disable_head(cfg, head);
                continue;
            }
            heads[hi] = c.zwlr_output_configuration_v1_enable_head(cfg, head) orelse return .failed;
            s.configure(heads[hi], hi, v);
        }
        s.result = null;
        if (apply_it) {
            c.zwlr_output_configuration_v1_apply(cfg);
        } else c.zwlr_output_configuration_v1_test(cfg);
        while (s.result == null) if (c.wl_display_dispatch(s.display) < 0) return .failed;
        return s.result.?;
    }
};

/// All heads of the compositor (also the disabled ones), in the arena `a`.
/// Empty when the compositor has no zwlr_output_manager_v1.
pub fn monitors(a: std.mem.Allocator) []const api.Monitor {
    var s: Session = .{ .a = a };
    defer s.close();
    if (!s.open()) return &.{};
    const out = a.alloc(api.Monitor, s.head_n) catch return &.{};
    for (out, 0..) |*m, hi| m.* = s.monitor(hi);
    return out;
}

/// Apply `wants` when it differs from the compositor state. The client tests
/// the configuration first and applies it only when the test succeeds.
/// A head that is not in `wants` keeps its state.
pub fn apply(gpa: std.mem.Allocator, wants: []const Want) Result {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var s: Session = .{ .a = arena.allocator() };
    defer s.close();
    if (!s.open()) return .unavailable;
    if (!s.differs(wants)) return .unchanged;
    const tested = s.run(wants, false);
    if (tested != .applied) return tested;
    return s.run(wants, true);
}

// --- Wayland listeners -------------------------------------------------------

fn ptr(comptime T: type, data: ?*anyopaque) *T {
    return @ptrCast(@alignCast(data.?));
}
const Reg = ?*c.struct_wl_registry;
fn global(data: ?*anyopaque, reg: Reg, name: u32, iface: [*c]const u8, ver: u32) callconv(.c) void {
    const s = ptr(Session, data);
    if (s.manager != null) return;
    if (!std.mem.eql(u8, std.mem.span(iface), "zwlr_output_manager_v1")) return;
    s.version = @min(ver, 4);
    const raw = c.wl_registry_bind(reg, name, &c.zwlr_output_manager_v1_interface, s.version);
    s.manager = @ptrCast(raw orelse return);
    _ = c.zwlr_output_manager_v1_add_listener(s.manager, &manager_listener, s);
}
fn globalRemove(_: ?*anyopaque, _: Reg, _: u32) callconv(.c) void {}
const registry_listener: c.struct_wl_registry_listener = .{
    .global = global,
    .global_remove = globalRemove,
};

const Mgr = ?*c.struct_zwlr_output_manager_v1;
fn onHead(data: ?*anyopaque, _: Mgr, head: HeadP) callconv(.c) void {
    const s = ptr(Session, data);
    const p = head orelse return;
    if (s.head_n == max_heads) return c.wl_proxy_destroy(@ptrCast(p));
    s.heads[s.head_n] = .{ .proxy = p, .s = s };
    _ = c.zwlr_output_head_v1_add_listener(p, &head_listener, &s.heads[s.head_n]);
    s.head_n += 1;
}
fn onDone(data: ?*anyopaque, _: Mgr, serial: u32) callconv(.c) void {
    ptr(Session, data).serial = serial;
    ptr(Session, data).done = true;
}
fn onManagerFinished(data: ?*anyopaque, _: Mgr) callconv(.c) void {
    ptr(Session, data).done = true;
}
const manager_listener: c.struct_zwlr_output_manager_v1_listener = .{
    .head = onHead,
    .done = onDone,
    .finished = onManagerFinished,
};

const HeadP = ?*c.struct_zwlr_output_head_v1;
const ModeP = ?*c.struct_zwlr_output_mode_v1;
/// A handler that copies the text of a head event into the field `field`.
fn onText(comptime field: []const u8) fn (?*anyopaque, HeadP, [*c]const u8) callconv(.c) void {
    return struct {
        fn f(data: ?*anyopaque, _: HeadP, t: [*c]const u8) callconv(.c) void {
            const h = ptr(Head, data);
            @field(h, field) = h.s.a.dupe(u8, std.mem.span(t)) catch "";
        }
    }.f;
}
fn onPhys(data: ?*anyopaque, _: HeadP, w: i32, h: i32) callconv(.c) void {
    ptr(Head, data).phys = .{ w, h };
}
fn onMode(data: ?*anyopaque, _: HeadP, mode: ModeP) callconv(.c) void {
    const h = ptr(Head, data);
    const s = h.s;
    const p = mode orelse return;
    if (s.mode_n == max_modes) return c.wl_proxy_destroy(@ptrCast(p));
    const hi = (@intFromPtr(h) - @intFromPtr(&s.heads)) / @sizeOf(Head);
    s.modes[s.mode_n] = .{ .proxy = p, .head = hi };
    _ = c.zwlr_output_mode_v1_add_listener(p, &mode_listener, &s.modes[s.mode_n]);
    s.mode_n += 1;
}
fn onEnabled(data: ?*anyopaque, _: HeadP, on: i32) callconv(.c) void {
    ptr(Head, data).enabled = on != 0;
}
fn onCurrent(data: ?*anyopaque, _: HeadP, mode: ModeP) callconv(.c) void {
    ptr(Head, data).current = mode;
}
fn onPosition(data: ?*anyopaque, _: HeadP, x: i32, y: i32) callconv(.c) void {
    ptr(Head, data).x = x;
    ptr(Head, data).y = y;
}
fn onTransform(data: ?*anyopaque, _: HeadP, t: i32) callconv(.c) void {
    ptr(Head, data).transform = t;
}
fn onScale(data: ?*anyopaque, _: HeadP, v: c.wl_fixed_t) callconv(.c) void {
    ptr(Head, data).scale = @as(f64, @floatFromInt(v)) / 256.0;
}
fn onHeadFinished(_: ?*anyopaque, _: HeadP) callconv(.c) void {}
fn onAdaptiveSync(_: ?*anyopaque, _: HeadP, _: u32) callconv(.c) void {}
const head_listener: c.struct_zwlr_output_head_v1_listener = .{
    .name = onText("name"),
    .description = onText("desc"),
    .physical_size = onPhys,
    .mode = onMode,
    .enabled = onEnabled,
    .current_mode = onCurrent,
    .position = onPosition,
    .transform = onTransform,
    .scale = onScale,
    .finished = onHeadFinished,
    .make = onText("make"),
    .model = onText("model"),
    .serial_number = onText("serial"),
    .adaptive_sync = onAdaptiveSync,
};

fn onSize(data: ?*anyopaque, _: ModeP, w: i32, h: i32) callconv(.c) void {
    ptr(Mode, data).w = w;
    ptr(Mode, data).h = h;
}
fn onRefresh(data: ?*anyopaque, _: ModeP, mhz: i32) callconv(.c) void {
    ptr(Mode, data).mhz = mhz;
}
fn onPreferred(data: ?*anyopaque, _: ModeP) callconv(.c) void {
    ptr(Mode, data).preferred = true;
}
fn onModeFinished(_: ?*anyopaque, _: ModeP) callconv(.c) void {}
const mode_listener: c.struct_zwlr_output_mode_v1_listener = .{
    .size = onSize,
    .refresh = onRefresh,
    .preferred = onPreferred,
    .finished = onModeFinished,
};

const Cfg = ?*c.struct_zwlr_output_configuration_v1;
const CfgHead = ?*c.struct_zwlr_output_configuration_head_v1;
/// A handler that stores the result `r` of a test or an apply. The first
/// result counts: niri can send `cancelled` after `succeeded`.
fn onResult(comptime r: Result) fn (?*anyopaque, Cfg) callconv(.c) void {
    return struct {
        fn f(data: ?*anyopaque, _: Cfg) callconv(.c) void {
            const s = ptr(Session, data);
            if (s.result == null) s.result = r;
        }
    }.f;
}
const config_listener: c.struct_zwlr_output_configuration_v1_listener = .{
    .succeeded = onResult(.applied),
    .failed = onResult(.failed),
    .cancelled = onResult(.cancelled),
};
