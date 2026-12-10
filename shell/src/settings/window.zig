// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! One xdg_toplevel window with a zui canvas, for programs of the shell
//! that are windows (the settings program, design 2.9). The window has its
//! own Wayland connection (it runs in its own process), the frame loop of
//! core/surface.zig (frame callbacks; an idle window draws nothing), the
//! hit regions of the last build, and pointer and key input for the view.
//! Hyprland draws the border and the blur; the window has square corners
//! (design 5.4) and no client-side frame.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const zui = @import("zui");
const text_mod = @import("../core/text.zig");
const loop_mod = @import("../core/loop.zig");
const wire = @import("../core/wire.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const config = @import("../core/config.zig");
const textinput = @import("../core/textinput.zig");
const keyrepeat = @import("../core/keyrepeat.zig");

pub const Ui = ui_mod.Ui;
pub const Button = enum(u32) { left = 0x110, right = 0x111, middle = 0x112, _ };

pub const Event = union(enum) {
    /// The hovered id changed (0: none). The window rebuilds by itself.
    hover: u32,
    motion: [2]f32,
    leave,
    press: struct { id: u32, button: Button, at: [2]f32 },
    release: struct { id: u32, button: Button, at: [2]f32 },
    /// finger: a touchpad; dy then follows the finger and needs no easing.
    scroll: struct { id: u32, dy: f32, at: [2]f32, finger: bool = false },
    key: struct {
        sym: u32,
        text: []const u8,
        ctrl: bool,
        shift: bool,
        alt: bool = false,
        logo: bool = false,
        /// false for the key-release event (default true: the presses of old
        /// clients stay unaffected).
        pressed: bool = true,
    },
    commit: []const u8,
    preedit: []const u8,
    resized,
};

pub const View = struct {
    context: *anyopaque,
    build: *const fn (context: *anyopaque, ui: *Ui) void,
    event: *const fn (context: *anyopaque, w: *Window, ev: Event) void,
    after_events: ?*const fn (context: *anyopaque, w: *Window) void = null,
};

pub const Options = struct {
    title: [:0]const u8,
    app_id: [:0]const u8,
    width: u32,
    height: u32,
    min_width: u32 = 0,
    min_height: u32 = 0,
    /// Fill color of the whole window (alpha: the compositor blurs below).
    background: zui.Color,
};

pub const Cursor = enum {
    default,
    col_resize,
    ew_resize,
    ns_resize,
    nwse_resize,
    nesw_resize,

    fn shape(cursor: Cursor) u32 {
        return switch (cursor) {
            .default => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT,
            .col_resize => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_COL_RESIZE,
            .ew_resize => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_EW_RESIZE,
            .ns_resize => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NS_RESIZE,
            .nwse_resize => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NWSE_RESIZE,
            .nesw_resize => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NESW_RESIZE,
        };
    }
};

pub const Window = struct {
    gpa: std.mem.Allocator,
    loop: *loop_mod.Loop,
    view: View,
    options: Options,
    display: *c.struct_wl_display,
    registry: ?*c.struct_wl_registry = null,
    compositor: ?*c.struct_wl_compositor = null,
    wm_base: ?*c.struct_xdg_wm_base = null,
    viewporter: ?*c.struct_wp_viewporter = null,
    fractions: ?*c.struct_wp_fractional_scale_manager_v1 = null,
    cursor_shapes: ?*c.struct_wp_cursor_shape_manager_v1 = null,
    cursor_device: ?*c.struct_wp_cursor_shape_device_v1 = null,
    seat: ?*c.struct_wl_seat = null,
    pointer: ?*c.struct_wl_pointer = null,
    keyboard: ?*c.struct_wl_keyboard = null,
    xkb: ?*c.struct_xkb_context = null,
    keymap: ?*c.struct_xkb_keymap = null,
    xkb_state: ?*c.struct_xkb_state = null,
    surface: ?*c.struct_wl_surface = null,
    xdg_surface: ?*c.struct_xdg_surface = null,
    toplevel: ?*c.struct_xdg_toplevel = null,
    viewport: ?*c.struct_wp_viewport = null,
    fraction: ?*c.struct_wp_fractional_scale_v1 = null,
    canvas: ?*zui.Canvas = null,
    text: text_mod.Text,
    glyphs: text_mod.Glyphs,
    arena: std.heap.ArenaAllocator,
    hits: std.ArrayList(ui_mod.Hit) = .empty,
    wayland_handler: loop_mod.Handler = undefined,
    link: wire.Link = undefined,
    redraw_timer: timer_mod.Timer = .{},
    textinput: textinput.TextInput = .{},
    repeat: keyrepeat.Repeat = .{},
    width: u32,
    height: u32,
    pending: [2]u32 = .{ 0, 0 },
    scale: f32 = 1,
    configured: bool = false,
    canvas_failed: bool = false,
    waiting: bool = false,
    wait_since_ns: u64 = 0,
    more: bool = false,
    dirty: bool = true,
    retry: bool = false,
    first_frame: bool = true,
    callback: ?*c.struct_wl_callback = null,
    hover: u32 = 0,
    pressed: u32 = 0,
    pointer_at: ?[2]f32 = null,
    scroll_acc: f32 = 0,
    scroll_until_ns: u64 = 0,
    scroll_full_damage: bool = false,
    /// False after the compositor asked to close the window.
    open: bool = true,
    maximized: bool = false,
    /// True while the compositor shows no part of the window.
    suspended: bool = false,
    button_serial: u32 = 0,
    enter_serial: u32 = 0,
    axis_finger: bool = false,
    cursor: Cursor = .default,
    /// Group motions to start right after the next rebuild (page changes).
    after_build: [4]zui.Motion = undefined,
    after_tags: [4]zui.Tag = undefined,
    after_n: usize = 0,
    build_ns: u64 = 0,
    last_frame_us: u32 = 0,
    max_frame_us: u32 = 0,
    over_4120: u32 = 0,

    /// The window must not move after create (listeners point into it).
    pub fn create(gpa: std.mem.Allocator, loop: *loop_mod.Loop, options: Options, view: View) !*Window {
        const display = wire.connect() orelse return error.NoDisplay;
        errdefer c.wl_display_disconnect(display);
        const w = try gpa.create(Window);
        errdefer gpa.destroy(w);
        w.* = .{
            .gpa = gpa,
            .loop = loop,
            .view = view,
            .options = options,
            .display = display,
            .text = try text_mod.Text.init(gpa),
            .glyphs = .{ .gpa = gpa },
            .arena = .init(gpa),
            .width = options.width,
            .height = options.height,
        };
        w.xkb = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS);
        w.registry = c.wl_display_get_registry(display);
        _ = c.wl_registry_add_listener(w.registry, &registry_listener, w);
        if (c.wl_display_roundtrip(display) < 0) return error.NoDisplay;
        const compositor = w.compositor orelse return error.NoCompositor;
        const wm_base = w.wm_base orelse return error.NoXdgShell;
        const surface = c.wl_compositor_create_surface(compositor) orelse return error.Surface;
        w.surface = surface;
        if (w.viewporter) |v| w.viewport = c.wp_viewporter_get_viewport(v, surface);
        if (w.fractions) |f| {
            w.fraction = c.wp_fractional_scale_manager_v1_get_fractional_scale(f, surface);
            _ = c.wp_fractional_scale_v1_add_listener(w.fraction, &fraction_listener, w);
        }
        w.xdg_surface = c.xdg_wm_base_get_xdg_surface(wm_base, surface);
        _ = c.xdg_surface_add_listener(w.xdg_surface, &xdg_surface_listener, w);
        w.toplevel = c.xdg_surface_get_toplevel(w.xdg_surface);
        _ = c.xdg_toplevel_add_listener(w.toplevel, &toplevel_listener, w);
        c.xdg_toplevel_set_title(w.toplevel, options.title.ptr);
        c.xdg_toplevel_set_app_id(w.toplevel, options.app_id.ptr);
        if (options.min_width > 0) c.xdg_toplevel_set_min_size(w.toplevel, @intCast(options.min_width), @intCast(options.min_height));
        c.wl_surface_commit(surface);
        try w.redraw_timer.init(loop, w, onRedraw);
        try w.repeat.init(loop, w, onRepeat);
        w.textinput.start(w.seat);
        w.wayland_handler = .{ .context = w, .ready = onWayland };
        w.link = .{ .display = display, .handler = &w.wayland_handler, .name = "calico-shell settings" };
        try loop.add(c.wl_display_get_fd(display), linux.EPOLL.IN, &w.wayland_handler);
        _ = c.wl_display_roundtrip(display);
        return w;
    }

    pub fn destroy(w: *Window) void {
        const gpa = w.gpa;
        w.loop.remove(c.wl_display_get_fd(w.display));
        w.redraw_timer.deinit(w.loop);
        w.repeat.deinit(w.loop);
        w.textinput.deinit();
        if (w.callback) |cb| c.wl_callback_destroy(cb);
        if (w.canvas) |canvas| canvas.close();
        w.glyphs.deinit();
        w.hits.deinit(gpa);
        w.arena.deinit();
        w.text.deinit();
        if (w.fraction) |f| c.wp_fractional_scale_v1_destroy(f);
        if (w.viewport) |v| c.wp_viewport_destroy(v);
        if (w.toplevel) |t| c.xdg_toplevel_destroy(t);
        if (w.xdg_surface) |x| c.xdg_surface_destroy(x);
        if (w.surface) |s| c.wl_surface_destroy(s);
        if (w.cursor_device) |d| c.wp_cursor_shape_device_v1_destroy(d);
        if (w.xkb_state) |st| c.xkb_state_unref(st);
        if (w.keymap) |k| c.xkb_keymap_unref(k);
        if (w.xkb) |x| c.xkb_context_unref(x);
        _ = c.wl_display_flush(w.display);
        c.wl_display_disconnect(w.display);
        gpa.destroy(w);
    }

    pub fn startMove(w: *Window) void {
        const t = w.toplevel orelse return;
        const seat = w.seat orelse return;
        w.pressed = 0;
        c.xdg_toplevel_move(t, seat, w.button_serial);
        _ = c.wl_display_flush(w.display);
    }

    /// Resize from a window edge. `edges` is an xdg_toplevel.resize_edge
    /// value: 1 top, 2 bottom, 4 left, 8 right, or a sum for a corner.
    pub fn startResize(w: *Window, edges: u32) void {
        const t = w.toplevel orelse return;
        const seat = w.seat orelse return;
        w.pressed = 0;
        c.xdg_toplevel_resize(t, seat, w.button_serial, edges);
        _ = c.wl_display_flush(w.display);
    }

    /// Set the pointer shape. The shape stays until the next call or until
    /// the pointer enters the window again.
    pub fn setCursor(w: *Window, cursor: Cursor) void {
        if (w.cursor == cursor or w.pointer_at == null) return;
        w.cursor = cursor;
        const d = w.cursor_device orelse return;
        c.wp_cursor_shape_device_v1_set_shape(d, w.enter_serial, cursor.shape());
    }

    pub fn toggleMaximize(w: *Window) void {
        const t = w.toplevel orelse return;
        if (w.maximized)
            c.xdg_toplevel_unset_maximized(t)
        else
            c.xdg_toplevel_set_maximized(t);
        _ = c.wl_display_flush(w.display);
    }

    pub fn minimize(w: *Window) void {
        const t = w.toplevel orelse return;
        c.xdg_toplevel_set_minimized(t);
        _ = c.wl_display_flush(w.display);
    }

    /// Run the loop until the window closes. other: more epoll sources are
    /// in the same loop (their handlers run after the Wayland events).
    pub fn run(w: *Window) void {
        var events: [16]linux.epoll_event = undefined;
        while (w.open) {
            if (w.view.after_events) |f| f(w.view.context, w);
            w.afterEvents();
            const ready = w.link.wait(w.loop, &events) orelse {
                w.open = false;
                return;
            };
            for (ready) |ev| if (loop_mod.Loop.handlerOf(ev) != &w.wayland_handler) loop_mod.Loop.run(ev);
        }
    }

    /// Sets the window title (for example after a language change).
    pub fn setTitle(w: *Window, title: [:0]const u8) void {
        const top = w.toplevel orelse return;
        c.xdg_toplevel_set_title(top, title.ptr);
    }

    /// Request a rebuild and a frame (after the current batch of events).
    pub fn invalidate(w: *Window) void {
        w.dirty = true;
    }

    pub fn setFont(w: *Window, family: config.SmallText, scale: f32) void {
        if (!w.text.setFont(family, scale)) return;
        if (w.canvas) |cv| for (w.glyphs.pages.items) |p| cv.atlas.glyphDrop(p.id);
        w.glyphs.reset();
        w.dirty = true;
    }

    pub fn wantTextInput(w: *Window, on: bool, cursor_rect: textinput.Rect) void {
        const sf = w.surface orelse return;
        if (on) {
            w.textinput.want(.{
                .context = w,
                .surface = sf,
                .commit = onTiCommit,
                .preedit = onTiPreedit,
            });
            w.textinput.setCursor(w, cursor_rect);
        } else {
            w.textinput.unwant(w);
        }
    }

    pub fn size(w: *const Window) zui.Size {
        return .{
            .width = @intFromFloat(@round(@as(f32, @floatFromInt(w.width)) * w.scale)),
            .height = @intFromFloat(@round(@as(f32, @floatFromInt(w.height)) * w.scale)),
            .scale = w.scale,
        };
    }

    pub fn animate(w: *Window, t: zui.Tag, m: zui.Motion) void {
        if (!config.animOn()) return;
        const canvas = w.canvas orelse return;
        canvas.scene(1).animate(t, config.calm(m), loop_mod.nowNs()) catch {};
        w.more = true;
    }

    /// Start a group motion after the next rebuild (the group exists then).
    pub fn animateAfterBuild(w: *Window, t: zui.Tag, m: zui.Motion) void {
        if (!config.animOn() or w.after_n == w.after_build.len) return;
        w.after_tags[w.after_n] = t;
        w.after_build[w.after_n] = config.calm(m);
        w.after_n += 1;
        w.dirty = true;
    }

    fn afterEvents(w: *Window) void {
        if (!w.configured or w.width == 0 or w.height == 0) return;
        if (w.canvas == null) {
            if (w.canvas_failed) return;
            w.canvas = zui.Canvas.open(w.gpa, .{ .display = w.display, .window = w.surface.? }, w.size()) catch {
                std.debug.print("calico-shell settings: zui canvas is not available\n", .{});
                w.canvas_failed = true;
                w.open = false;
                return;
            };
            w.dirty = true;
        }
        if ((w.dirty or w.more or w.retry) and w.waiting and w.wait_since_ns != 0) {
            if (loop_mod.nowNs() -| w.wait_since_ns >= 48 * std.time.ns_per_ms) w.dropCallback();
        }
        if ((w.dirty or w.more) and !w.waiting) w.draw();
    }

    fn rebuild(w: *Window) void {
        const canvas = w.canvas orelse return;
        _ = w.arena.reset(.{ .retain_with_limit = 8 << 10 });
        w.hits.clearRetainingCapacity();
        const t0 = loop_mod.nowNs();
        const scrolling = t0 < w.scroll_until_ns;
        const sc = canvas.scene(1);
        var u: Ui = .{
            .canvas = canvas,
            .scene = sc,
            .text = &w.text,
            .glyphs = &w.glyphs,
            .arena = w.arena.allocator(),
            .hits = &w.hits,
            .gpa = w.gpa,
            .scale = w.scale,
            .width = @floatFromInt(w.width),
            .height = @floatFromInt(w.height),
            .hover = if (scrolling) 0 else w.hover,
            .pressed = w.pressed,
            .scrolling = scrolling,
            .now_ns = t0,
        };
        sc.begin();
        w.view.build(w.view.context, &u);
        w.retry = u.retry;
        sc.end();
        for (0..w.after_n) |i| sc.animate(w.after_tags[i], w.after_build[i], u.now_ns) catch {};
        if (w.after_n > 0) w.more = true;
        w.after_n = 0;
        w.dirty = false;
        w.build_ns += loop_mod.nowNs() -| t0;
        // The hover target can move under a still pointer after a rebuild.
        if (!scrolling) w.updateHover();
    }

    fn draw(w: *Window) void {
        const canvas = w.canvas orelse return;
        if (w.waiting) {
            w.more = true;
            return;
        }
        if (w.dirty) w.rebuild();
        const start = loop_mod.nowNs();
        const callback = c.wl_surface_frame(w.surface);
        _ = c.wl_callback_add_listener(callback, &frame_listener, w);
        w.callback = callback;
        w.waiting = true;
        w.wait_since_ns = start;
        if (w.retry) canvas.damage(.{ .w = 1, .h = 1 });
        if (w.scroll_full_damage or start < w.scroll_until_ns) {
            const fw: f32 = @floatFromInt(w.width);
            const fh: f32 = @floatFromInt(w.height);
            canvas.damage(.{ .x = 0, .y = 0, .w = fw, .h = fh });
            w.scroll_full_damage = false;
        }
        const frame = canvas.frame(start, w.options.background);
        const end = loop_mod.nowNs();
        if (frame.drawn) {
            w.first_frame = false;
            const total_us = ((end -| start) + w.build_ns) / 1000;
            const us: u32 = @intCast(@min(total_us, std.math.maxInt(u32)));
            w.build_ns = 0;
            w.last_frame_us = us;
            w.max_frame_us = @max(w.max_frame_us, us);
            if (us > 4120) w.over_4120 += 1;
        }
        if (!frame.drawn and !frame.more and !w.retry and !w.first_frame) {
            w.dropCallback();
            w.more = false;
            return;
        }
        if (!frame.drawn) c.wl_surface_commit(w.surface);
        w.more = frame.more or !frame.drawn or w.retry;
        if (w.retry and frame.drawn) w.dirty = true;
        if (!frame.drawn) {
            w.dropCallback();
            if (w.more and !w.redraw_timer.armed) w.redraw_timer.after(8);
        }
    }

    fn dropCallback(w: *Window) void {
        if (w.callback) |cb| c.wl_callback_destroy(cb);
        w.callback = null;
        w.waiting = false;
        w.wait_since_ns = 0;
    }

    fn hitAt(w: *const Window, p: [2]f32) u32 {
        var i = w.hits.items.len;
        while (i > 0) {
            i -= 1;
            const h = w.hits.items[i];
            if (ui_mod.contains(h.rect, p)) return h.id;
        }
        return 0;
    }

    fn updateHover(w: *Window) void {
        const id = if (w.pointer_at) |p| w.hitAt(p) else 0;
        if (id == w.hover) return;
        w.hover = id;
        w.dirty = true;
        w.view.event(w.view.context, w, .{ .hover = id });
    }

    fn emit(w: *Window, ev: Event) void {
        w.view.event(w.view.context, w, ev);
    }
};

fn windowOf(data: ?*anyopaque) *Window {
    return @ptrCast(@alignCast(data.?));
}

fn onWayland(_: *anyopaque, _: u32) void {}
fn onRedraw(ctx: *anyopaque) void {
    const w = windowOf(ctx);
    if (w.scroll_until_ns != 0 and loop_mod.nowNs() >= w.scroll_until_ns) {
        w.scroll_until_ns = 0;
        w.updateHover();
    }
}

fn global(data: ?*anyopaque, registry: ?*c.struct_wl_registry, name: u32, interface: [*c]const u8, version: u32) callconv(.c) void {
    const w = windowOf(data);
    const id = std.mem.span(interface);
    const eql = std.mem.eql;
    if (eql(u8, id, "wl_compositor")) {
        w.compositor = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_compositor_interface, @min(version, 4)));
    } else if (eql(u8, id, "xdg_wm_base")) {
        const iface = &c.xdg_wm_base_interface;
        w.wm_base = @ptrCast(c.wl_registry_bind(registry, name, iface, @min(version, 6)));
        _ = c.xdg_wm_base_add_listener(w.wm_base, &wm_base_listener, w);
    } else if (eql(u8, id, "wp_viewporter")) {
        w.viewporter = @ptrCast(c.wl_registry_bind(registry, name, &c.wp_viewporter_interface, 1));
    } else if (eql(u8, id, "wp_fractional_scale_manager_v1")) {
        w.fractions = @ptrCast(c.wl_registry_bind(registry, name, &c.wp_fractional_scale_manager_v1_interface, 1));
    } else if (eql(u8, id, "wp_cursor_shape_manager_v1")) {
        w.cursor_shapes = @ptrCast(c.wl_registry_bind(registry, name, &c.wp_cursor_shape_manager_v1_interface, 1));
    } else if (eql(u8, id, "wl_seat") and w.seat == null) {
        w.seat = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_seat_interface, @min(version, 5)));
        _ = c.wl_seat_add_listener(w.seat, &seat_listener, w);
    } else _ = w.textinput.bind(registry, name, id);
}
fn globalRemove(_: ?*anyopaque, _: ?*c.struct_wl_registry, _: u32) callconv(.c) void {}
const registry_listener: c.struct_wl_registry_listener = .{ .global = global, .global_remove = globalRemove };

fn ping(_: ?*anyopaque, base: ?*c.struct_xdg_wm_base, serial: u32) callconv(.c) void {
    c.xdg_wm_base_pong(base, serial);
}
const wm_base_listener: c.struct_xdg_wm_base_listener = .{ .ping = ping };

fn surfaceConfigure(data: ?*anyopaque, xdg_surface: ?*c.struct_xdg_surface, serial: u32) callconv(.c) void {
    const w = windowOf(data);
    c.xdg_surface_ack_configure(xdg_surface, serial);
    const width = if (w.pending[0] != 0) w.pending[0] else w.width;
    const height = if (w.pending[1] != 0) w.pending[1] else w.height;
    const changed = width != w.width or height != w.height;
    w.width = width;
    w.height = height;
    w.configured = true;
    if (w.viewport) |v| c.wp_viewport_set_destination(v, @intCast(width), @intCast(height));
    if (w.canvas) |canvas| {
        if (changed) {
            canvas.resize(w.size());
            w.dirty = true;
            w.emit(.resized);
            if (!w.waiting) w.draw();
        } else c.wl_surface_commit(w.surface);
    }
}
const xdg_surface_listener: c.struct_xdg_surface_listener = .{ .configure = surfaceConfigure };

fn toplevelConfigure(
    data: ?*anyopaque,
    _: ?*c.struct_xdg_toplevel,
    width: i32,
    height: i32,
    states: ?*c.struct_wl_array,
) callconv(.c) void {
    const w = windowOf(data);
    w.pending = .{ @intCast(@max(0, width)), @intCast(@max(0, height)) };
    var is_max = false;
    var is_hidden = false;
    if (states) |arr| if (arr.data != null and arr.size >= @sizeOf(u32)) {
        const ptr: [*]const u32 = @ptrCast(@alignCast(arr.data));
        for (ptr[0 .. arr.size / @sizeOf(u32)]) |st| {
            if (st == c.XDG_TOPLEVEL_STATE_MAXIMIZED) is_max = true;
            if (st == c.XDG_TOPLEVEL_STATE_SUSPENDED) is_hidden = true;
        }
    };
    w.suspended = is_hidden;
    if (w.maximized != is_max) {
        w.maximized = is_max;
        w.dirty = true;
    }
}
fn toplevelClose(data: ?*anyopaque, _: ?*c.struct_xdg_toplevel) callconv(.c) void {
    windowOf(data).open = false;
}
fn configureBounds(_: ?*anyopaque, _: ?*c.struct_xdg_toplevel, _: i32, _: i32) callconv(.c) void {}
fn wmCapabilities(_: ?*anyopaque, _: ?*c.struct_xdg_toplevel, _: ?*c.struct_wl_array) callconv(.c) void {}
const toplevel_listener: c.struct_xdg_toplevel_listener = .{
    .configure = toplevelConfigure,
    .close = toplevelClose,
    .configure_bounds = configureBounds,
    .wm_capabilities = wmCapabilities,
};

fn preferredScale(data: ?*anyopaque, _: ?*c.struct_wp_fractional_scale_v1, value: u32) callconv(.c) void {
    const w = windowOf(data);
    const next = @as(f32, @floatFromInt(value)) / 120;
    if (next == w.scale) return;
    w.scale = next;
    if (w.canvas) |canvas| {
        canvas.resize(w.size());
        for (w.glyphs.pages.items) |p| canvas.atlas.glyphDrop(p.id);
        w.glyphs.reset();
        w.dirty = true;
        if (!w.waiting) w.draw();
    }
}
const fraction_listener: c.struct_wp_fractional_scale_v1_listener = .{ .preferred_scale = preferredScale };

fn frameDone(data: ?*anyopaque, callback: ?*c.struct_wl_callback, _: u32) callconv(.c) void {
    const w = windowOf(data);
    c.wl_callback_destroy(callback);
    w.callback = null;
    w.waiting = false;
    w.wait_since_ns = 0;
    if (w.more or w.dirty) w.draw();
}
const frame_listener: c.struct_wl_callback_listener = .{ .done = frameDone };

// --- input -------------------------------------------------------------------

fn capabilities(data: ?*anyopaque, seat: ?*c.struct_wl_seat, caps: u32) callconv(.c) void {
    const w = windowOf(data);
    const has_pointer = caps & @as(u32, @intCast(c.WL_SEAT_CAPABILITY_POINTER)) != 0;
    const has_keyboard = caps & @as(u32, @intCast(c.WL_SEAT_CAPABILITY_KEYBOARD)) != 0;
    if (has_pointer and w.pointer == null) {
        w.pointer = c.wl_seat_get_pointer(seat);
        _ = c.wl_pointer_add_listener(w.pointer, &pointer_listener, w);
        if (w.cursor_shapes) |m| w.cursor_device = c.wp_cursor_shape_manager_v1_get_pointer(m, w.pointer);
    }
    if (has_keyboard and w.keyboard == null) {
        w.keyboard = c.wl_seat_get_keyboard(seat);
        _ = c.wl_keyboard_add_listener(w.keyboard, &keyboard_listener, w);
    }
}
fn seatName(_: ?*anyopaque, _: ?*c.struct_wl_seat, _: [*c]const u8) callconv(.c) void {}
const seat_listener: c.struct_wl_seat_listener = .{ .capabilities = capabilities, .name = seatName };

const Pointer = ?*c.struct_wl_pointer;
fn fixed(v: c.wl_fixed_t) f32 {
    return @floatCast(c.wl_fixed_to_double(v));
}
fn enter(data: ?*anyopaque, _: Pointer, serial: u32, _: ?*c.struct_wl_surface, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    const w = windowOf(data);
    if (w.cursor_device) |d| c.wp_cursor_shape_device_v1_set_shape(d, serial, c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
    w.enter_serial = serial;
    w.cursor = .default;
    w.pointer_at = .{ fixed(x), fixed(y) };
    w.emit(.{ .motion = w.pointer_at.? });
    w.updateHover();
}
fn leave(data: ?*anyopaque, _: Pointer, _: u32, _: ?*c.struct_wl_surface) callconv(.c) void {
    const w = windowOf(data);
    w.pointer_at = null;
    w.pressed = 0;
    w.emit(.leave);
    w.updateHover();
}
fn motion(data: ?*anyopaque, _: Pointer, _: u32, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    const w = windowOf(data);
    w.pointer_at = .{ fixed(x), fixed(y) };
    w.emit(.{ .motion = w.pointer_at.? });
    if (loop_mod.nowNs() >= w.scroll_until_ns) w.updateHover();
}
fn button(
    data: ?*anyopaque,
    _: Pointer,
    serial: u32,
    _: u32,
    b: u32,
    state: u32,
) callconv(.c) void {
    const w = windowOf(data);
    const p = w.pointer_at orelse return;
    const id = w.hitAt(p);
    const which: Button = @fromBackingInt(@intCast(b));
    w.dirty = true;
    if (state == c.WL_POINTER_BUTTON_STATE_PRESSED) {
        w.button_serial = serial;
        w.pressed = id;
        w.emit(.{ .press = .{ .id = id, .button = which, .at = p } });
    } else {
        const was = w.pressed;
        w.pressed = 0;
        w.emit(.{ .release = .{ .id = if (was == id) id else 0, .button = which, .at = p } });
    }
}
fn axis(data: ?*anyopaque, _: Pointer, _: u32, which: u32, value: c.wl_fixed_t) callconv(.c) void {
    const w = windowOf(data);
    if (which != c.WL_POINTER_AXIS_VERTICAL_SCROLL) return;
    const p = w.pointer_at orelse return;
    w.scroll_until_ns = loop_mod.nowNs() + 260 * std.time.ns_per_ms;
    w.scroll_full_damage = true;
    w.hover = 0;
    w.redraw_timer.after(270);
    // Smooth scrolling: logical pixels (one wheel notch is 10 units: 40 px).
    w.emit(.{ .scroll = .{
        .id = w.hitAt(p),
        .dy = fixed(value) * 4,
        .at = p,
        .finger = w.axis_finger,
    } });
}
fn pointerFrame(data: ?*anyopaque, _: Pointer) callconv(.c) void {
    windowOf(data).axis_finger = false;
}
fn axisSource(data: ?*anyopaque, _: Pointer, source: u32) callconv(.c) void {
    windowOf(data).axis_finger = source == c.WL_POINTER_AXIS_SOURCE_FINGER;
}
fn axisStop(_: ?*anyopaque, _: Pointer, _: u32, _: u32) callconv(.c) void {}
fn axisDiscrete(_: ?*anyopaque, _: Pointer, _: u32, _: i32) callconv(.c) void {}
const pointer_listener: c.struct_wl_pointer_listener = .{
    .enter = enter,
    .leave = leave,
    .motion = motion,
    .button = button,
    .axis = axis,
    .frame = pointerFrame,
    .axis_source = axisSource,
    .axis_stop = axisStop,
    .axis_discrete = axisDiscrete,
};

const Keyboard = ?*c.struct_wl_keyboard;
fn keymap(data: ?*anyopaque, _: Keyboard, format: u32, fd: i32, size: u32) callconv(.c) void {
    const w = windowOf(data);
    defer _ = linux.close(fd);
    if (format != c.WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) return;
    const addr = linux.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
    if (linux.errno(addr) != .SUCCESS) return;
    defer _ = linux.munmap(@ptrFromInt(addr), size);
    const text: [*c]const u8 = @ptrFromInt(addr);
    const km = c.xkb_keymap_new_from_string(w.xkb, text, c.XKB_KEYMAP_FORMAT_TEXT_V1, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse return;
    if (w.xkb_state) |st| c.xkb_state_unref(st);
    if (w.keymap) |k| c.xkb_keymap_unref(k);
    w.keymap = km;
    w.xkb_state = c.xkb_state_new(km);
}
fn keyEnter(_: ?*anyopaque, _: Keyboard, _: u32, _: ?*c.struct_wl_surface, _: ?*c.struct_wl_array) callconv(.c) void {}
fn keyLeave(data: ?*anyopaque, _: Keyboard, _: u32, _: ?*c.struct_wl_surface) callconv(.c) void {
    windowOf(data).repeat.stop();
}
fn emitKeyCode(w: *Window, code: u32, pressed: bool) void {
    const st = w.xkb_state orelse return;
    const sym = c.xkb_state_key_get_one_sym(st, code + 8);
    var text: [16]u8 = undefined;
    const n = c.xkb_state_key_get_utf8(st, code + 8, &text, text.len);
    const len: usize = if (n > 0) @intCast(@min(n, 15)) else 0;
    const ctrl = c.xkb_state_mod_name_is_active(st, c.XKB_MOD_NAME_CTRL, c.XKB_STATE_MODS_EFFECTIVE) > 0;
    const shift = c.xkb_state_mod_name_is_active(st, c.XKB_MOD_NAME_SHIFT, c.XKB_STATE_MODS_EFFECTIVE) > 0;
    const effective = c.XKB_STATE_MODS_EFFECTIVE;
    const alt = c.xkb_state_mod_name_is_active(st, c.XKB_MOD_NAME_ALT, effective) > 0;
    const logo = c.xkb_state_mod_name_is_active(st, c.XKB_MOD_NAME_LOGO, effective) > 0;
    // The release of a key reports the state after the key is up; the xkb
    // state is updated by the compositor before the event arrives.
    w.emit(.{ .key = .{
        .sym = sym,
        .text = text[0..len],
        .ctrl = ctrl,
        .shift = shift,
        .alt = alt,
        .logo = logo,
        .pressed = pressed,
    } });
}
fn key(data: ?*anyopaque, _: Keyboard, _: u32, _: u32, code: u32, state: u32) callconv(.c) void {
    const w = windowOf(data);
    if (state == c.WL_KEYBOARD_KEY_STATE_RELEASED) {
        w.repeat.release(code);
        // Only the release of a modifier is reported: clients that never
        // checked the flag keep their behavior for the other keys, while
        // clients that track a hold (like the freeze of a sort) can react.
        const st = w.xkb_state;
        if (st) |s| {
            const sym = c.xkb_state_key_get_one_sym(s, code + 8);
            // XKB_KEY_Shift_L..XKB_KEY_Hyper_R are 0xffe1..0xffee (stable
            // X11 keysyms); the level-3 shift is 0xfe03.
            const modifier = (sym >= 0xffe1 and sym <= 0xffee) or sym == 0xfe03;
            if (modifier) emitKeyCode(w, code, false);
        }
        return;
    }
    if (state != c.WL_KEYBOARD_KEY_STATE_PRESSED) return;
    emitKeyCode(w, code, true);
    const repeats = if (w.keymap) |km| c.xkb_keymap_key_repeats(km, code + 8) != 0 else false;
    w.repeat.press(code, repeats);
}
fn modifiers(data: ?*anyopaque, _: Keyboard, _: u32, depressed: u32, latched: u32, locked: u32, group: u32) callconv(.c) void {
    const w = windowOf(data);
    if (w.xkb_state) |st| _ = c.xkb_state_update_mask(st, depressed, latched, locked, 0, 0, group);
}
fn repeatInfo(data: ?*anyopaque, _: Keyboard, rate: i32, delay: i32) callconv(.c) void {
    windowOf(data).repeat.info(rate, delay);
}
fn onRepeat(context: *anyopaque, code: u32) void {
    emitKeyCode(windowOf(context), code, true);
}
fn onTiCommit(context: *anyopaque, text: []const u8) void {
    const w = windowOf(context);
    w.emit(.{ .commit = text });
    w.invalidate();
}
fn onTiPreedit(context: *anyopaque, text: []const u8, _: i32, _: i32) void {
    const w = windowOf(context);
    w.emit(.{ .preedit = text });
    w.invalidate();
}
const keyboard_listener: c.struct_wl_keyboard_listener = .{
    .keymap = keymap,
    .enter = keyEnter,
    .leave = keyLeave,
    .key = key,
    .modifiers = modifiers,
    .repeat_info = repeatInfo,
};
