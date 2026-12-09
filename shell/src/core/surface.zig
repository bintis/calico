// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! One layer-shell surface with a zui canvas. Every shell surface (bar,
//! popup, dock, notifications, OSD, launcher, desktop) is a Surface with a
//! View. The surface owns the Wayland objects, the canvas and its glyph
//! cache, the frame loop (frame callbacks; idle surfaces draw nothing), the
//! hit regions of the last build, and routes pointer and key input to the
//! view.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const zui = @import("zui");
const text_mod = @import("text.zig");
const trace_mod = @import("trace.zig");
const memory = @import("memory.zig");
const loop = @import("loop.zig");
const ui_mod = @import("../ui/ui.zig");
const config_mod = @import("config.zig");
const shell_mod = @import("../shell.zig");
const hyprland_built = @import("build_options").hyprland;
const comp_api = @import("../compositor/api.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;

pub const Ui = ui_mod.Ui;
pub const Layer = enum(u32) { background = 0, bottom = 1, top = 2, overlay = 3 };
pub const Keyboard = enum(u32) { none = 0, exclusive = 1, on_demand = 2 };
pub const anchor_top: u32 = 1;
pub const anchor_bottom: u32 = 2;
pub const anchor_left: u32 = 4;
pub const anchor_right: u32 = 8;
pub const anchor_all: u32 = 15;

pub const Config = struct {
    namespace: [:0]const u8,
    layer: Layer = .top,
    anchor: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    exclusive: i32 = 0,
    /// top, right, bottom, left
    margin: [4]i32 = @splat(0),
    keyboard: Keyboard = .none,
};

pub const Button = enum(u32) { left = 0x110, right = 0x111, middle = 0x112, _ };

pub const Event = union(enum) {
    /// The hovered id changed (0: none). The surface rebuilds by itself.
    hover: u32,
    motion: [2]f32,
    leave,
    press: struct { id: u32, button: Button, at: [2]f32 },
    release: struct { id: u32, button: Button, at: [2]f32 },
    scroll: struct { id: u32, dy: f32, at: [2]f32 },
    key: struct { sym: u32, text: []const u8, ctrl: bool, shift: bool },
    focus: bool,
    closed,
};

pub const View = struct {
    context: *anyopaque,
    build: *const fn (context: *anyopaque, ui: *Ui) void,
    event: *const fn (context: *anyopaque, s: *Surface, ev: Event) void,
};

/// One outstanding wp_presentation_feedback (trace mode only).
const Feedback = struct { surface: *Surface = undefined, used: bool = false, seq: u32 = 0, proxy: ?*c.struct_wp_presentation_feedback = null };

pub const Surface = struct {
    shell: *Shell,
    output: ?*Output,
    view: View,
    config: Config,
    index: u32,
    surface: *c.struct_wl_surface,
    /// The role: a layer surface, or a session lock surface (createLock).
    layer: ?*c.struct_zwlr_layer_surface_v1 = null,
    lock_surface: ?*c.struct_ext_session_lock_surface_v1 = null,
    viewport: ?*c.struct_wp_viewport = null,
    fraction: ?*c.struct_wp_fractional_scale_v1 = null,
    effect: ?*c.struct_ext_background_effect_surface_v1 = null,
    canvas: ?*zui.Canvas = null,
    shm_buffer: ?*c.struct_wl_buffer = null,
    /// The wl_buffers of a zui export canvas (full-screen surfaces only).
    buffers: [2]?*c.struct_wl_buffer = .{ null, null },
    hidden_shm: bool = false,
    glyphs: text_mod.Glyphs,
    /// The glyph cache of the shared atlas. With an older zui it is null, and
    /// the surface uses its own cache (glyphs).
    shared_glyphs: ?*text_mod.Glyphs = null,
    arena: std.heap.ArenaAllocator,
    hits: std.ArrayList(ui_mod.Hit) = .empty,
    width: u32 = 0,
    height: u32 = 0,
    scale: f32 = 1,
    scale_known: bool = false,
    configured: bool = false,
    waiting: bool = false,
    wait_since_ns: u64 = 0,
    more: bool = false,
    dirty: bool = true,
    margin_pending: bool = false,
    hover: u32 = 0,
    pressed: u32 = 0,
    pointer: ?[2]f32 = null,
    case: trace_mod.Case = .none,
    input_ns: u64 = 0,
    build_ns: u64 = 0,
    feedbacks: [8]Feedback = @splat(.{}),
    feedback_pending: ?*Feedback = null,
    last_present_ns: u64 = 0,
    refresh_ns: u32 = 0,
    /// Called once after the first drawn frame (open animations).
    first_frame: bool = true,
    canvas_failed: bool = false,
    retry: bool = false,
    callback: ?*c.struct_wl_callback = null,
    /// Group motions to start right after the next rebuild (open animations).
    after_build: [8]zui.Motion = undefined,
    after_tags: [8]zui.Tag = undefined,
    after_n: usize = 0,
    blurs: [32]ui_mod.Blur = undefined,
    sent_blurs: [32]ui_mod.Blur = undefined,
    blur_n: usize = 0, sent_blur_n: usize = 0, blur_muted: bool = false,

    pub fn create(shell: *Shell, output: ?*Output, config: Config, view: View) !*Surface {
        const compositor = shell.compositor orelse return error.NoCompositor;
        const layer_shell = shell.layer_shell orelse return error.NoLayerShell;
        const surface = c.wl_compositor_create_surface(compositor) orelse return error.Surface;
        const proxy = if (output) |o| o.proxy else null;
        const layer = c.zwlr_layer_shell_v1_get_layer_surface(layer_shell, surface, proxy, @intFromEnum(config.layer), config.namespace) orelse return error.Layer;
        const s = try attach(shell, output, config, view, surface);
        s.layer = layer;
        _ = c.zwlr_layer_surface_v1_add_listener(layer, &layer_listener, s);
        s.apply();
        c.wl_surface_commit(surface);
        return s;
    }

    /// A full-screen session lock surface on one output (design 2.13). The
    /// compositor sends the size in the first configure.
    pub fn createLock(shell: *Shell, output: *Output, lock: *c.struct_ext_session_lock_v1, view: View) !*Surface {
        const compositor = shell.compositor orelse return error.NoCompositor;
        const surface = c.wl_compositor_create_surface(compositor) orelse return error.Surface;
        const s = try attach(shell, output, .{ .namespace = "calico-lock" }, view, surface);
        s.lock_surface = c.ext_session_lock_v1_get_lock_surface(lock, surface, output.proxy);
        _ = c.ext_session_lock_surface_v1_add_listener(s.lock_surface, &lock_listener, s);
        return s;
    }

    fn attach(shell: *Shell, output: ?*Output, config: Config, view: View, surface: *c.struct_wl_surface) !*Surface {
        const s = try shell.gpa.create(Surface);
        s.* = .{
            .shell = shell,
            .output = output,
            .view = view,
            .config = config,
            .index = shell.next_surface,
            .surface = surface,
            .glyphs = .{ .gpa = shell.gpa },
            .arena = .init(shell.gpa),
            .width = config.width,
            .height = config.height,
        };
        shell.next_surface += 1;
        if (shell.viewporter) |v| s.viewport = c.wp_viewporter_get_viewport(v, surface);
        if (shell.fractions) |f| {
            s.fraction = c.wp_fractional_scale_manager_v1_get_fractional_scale(f, surface);
            _ = c.wp_fractional_scale_v1_add_listener(s.fraction, &fraction_listener, s);
        }
        try shell.surfaces.append(shell.gpa, s);
        return s;
    }

    fn apply(s: *Surface) void {
        const cfg = s.config;
        const layer = s.layer orelse return;
        c.zwlr_layer_surface_v1_set_anchor(layer, cfg.anchor);
        c.zwlr_layer_surface_v1_set_size(layer, cfg.width, cfg.height);
        c.zwlr_layer_surface_v1_set_exclusive_zone(layer, cfg.exclusive);
        c.zwlr_layer_surface_v1_set_margin(layer, cfg.margin[0], cfg.margin[1], cfg.margin[2], cfg.margin[3]);
        c.zwlr_layer_surface_v1_set_keyboard_interactivity(layer, @intFromEnum(cfg.keyboard));
    }

    pub fn destroy(s: *Surface) void {
        const shell = s.shell;
        const had_canvas = s.canvas != null;
        for (shell.surfaces.items, 0..) |item, i| if (item == s) {
            _ = shell.surfaces.swapRemove(i);
            break;
        };
        shell.forget(s);
        s.closeCanvasOnly();
        if (s.shm_buffer) |old| c.wl_buffer_destroy(old);
        s.shm_buffer = null;
        s.glyphs.deinit();
        s.hits.deinit(shell.gpa);
        s.arena.deinit();
        if (s.fraction) |f| c.wp_fractional_scale_v1_destroy(f);
        if (s.effect) |e| c.ext_background_effect_surface_v1_destroy(e);
        if (s.viewport) |v| c.wp_viewport_destroy(v);
        if (s.layer) |l| c.zwlr_layer_surface_v1_destroy(l);
        if (s.lock_surface) |l| c.ext_session_lock_surface_v1_destroy(l);
        c.wl_surface_destroy(s.surface);
        shell.gpa.destroy(s);
        if (had_canvas) memory.trimHeap();
    }

    /// Change size, margins, anchor or keyboard mode (one configure round trip).
    pub fn reconfigure(s: *Surface, config: Config) void {
        if ((config.width != 0 and config.width != s.width) or (config.height != 0 and config.height != s.height)) {
            s.configured = false;
        }
        s.config = config;
        s.margin_pending = false;
        s.apply();
        c.wl_surface_commit(s.surface);
    }

    /// Update layer-shell margin without changing size or resetting `configured`
    /// (zero swapchain rebuild). When `commit_now` is false, the pending margin
    /// latches atomically with the next commit (such as `canvas.frame()`).
    pub fn setMargin(s: *Surface, margin: [4]i32, commit_now: bool) void {
        if (std.mem.eql(i32, &s.config.margin, &margin)) return;
        s.config.margin = margin;
        const layer = s.layer orelse return;
        c.zwlr_layer_surface_v1_set_margin(layer, margin[0], margin[1], margin[2], margin[3]);
        if (commit_now) {
            s.margin_pending = false;
            c.wl_surface_commit(s.surface);
        } else {
            s.margin_pending = true;
        }
    }

    /// Move this layer-shell surface between layers (e.g. background <-> bottom).
    pub fn setLayer(s: *Surface, next: Layer) void {
        if (s.config.layer == next) return;
        s.config.layer = next;
        const layer = s.layer orelse return;
        c.zwlr_layer_surface_v1_set_layer(layer, @intFromEnum(next));
        c.wl_surface_commit(s.surface);
    }

    /// Re-stack this surface above sibling surfaces in `target` (e.g. placing
    /// calico-desktop icons/widgets above a wallpaper provider in Layer.bottom while keeping
    /// both underneath normal windows).
    pub fn raiseAboveSiblings(s: *Surface, target: Layer) void {
        const layer = s.layer orelse return;
        const alt: Layer = if (target == .background) .bottom else .background;
        c.zwlr_layer_surface_v1_set_layer(layer, @intFromEnum(alt));
        c.wl_surface_commit(s.surface);
        s.config.layer = target;
        c.zwlr_layer_surface_v1_set_layer(layer, @intFromEnum(target));
        c.wl_surface_commit(s.surface);
    }

    /// Accept pointer input only inside these rectangles (null: everywhere).
    pub fn setInput(s: *Surface, rects: ?[]const ui_mod.Rect) void {
        const compositor = s.shell.compositor orelse return;
        if (rects) |list| {
            const region = c.wl_compositor_create_region(compositor) orelse return;
            for (list) |r| c.wl_region_add(region, @intFromFloat(r.x), @intFromFloat(r.y), @intFromFloat(@ceil(r.w)), @intFromFloat(@ceil(r.h)));
            c.wl_surface_set_input_region(s.surface, region);
            c.wl_region_destroy(region);
        } else c.wl_surface_set_input_region(s.surface, null);
    }

    pub fn syncBlur(s: *Surface, clear: bool) void {
        // With [hyprland] native_blur and a driver that supports it, the
        // compositor blurs these layers itself by the alpha of each device
        // pixel (smooth round corners). The shell's blur region steps by whole
        // logical pixels.
        const by_rule = s.shell.config.current.hyprland.native_blur and nativeBlurLayer(s) and
            comp_api.caps(@as(comp_api.DriverId, s.shell.comp.driver)).native_layer_blur;
        const on = !clear and !s.blur_muted and s.shell.config.current.hyprland.blur and !by_rule;
        const want = if (on) s.blurs[0..s.blur_n] else s.blurs[0..0];
        const prev = std.mem.sliceAsBytes(s.sent_blurs[0..s.sent_blur_n]);
        if (std.mem.eql(u8, std.mem.sliceAsBytes(want), prev)) return;
        if (s.effect == null) {
            if (want.len == 0) return;
            const mgr = s.shell.bg_effects orelse return;
            s.effect = c.ext_background_effect_manager_v1_get_background_effect(mgr, s.surface);
            if (s.effect == null) return;
        }
        for (want, 0..) |b, i| s.sent_blurs[i] = b;
        s.sent_blur_n = want.len;
        if (want.len == 0) {
            return c.ext_background_effect_surface_v1_set_blur_region(s.effect, null);
        }
        const reg = c.wl_compositor_create_region(s.shell.compositor orelse return) orelse return;
        defer c.wl_region_destroy(reg);
        for (want) |b| ui_mod.emitBlurRects(b, reg, addBlurRegion);
        c.ext_background_effect_surface_v1_set_blur_region(s.effect, reg);
    }

    fn addBlurRegion(reg: ?*c.struct_wl_region, x: i32, y: i32, w: i32, h: i32) void {
        c.wl_region_add(reg, x, y, w, h);
    }

    pub fn size(s: *const Surface) zui.Size {
        return .{
            .width = @intFromFloat(@round(@as(f32, @floatFromInt(s.width)) * s.scale)),
            .height = @intFromFloat(@round(@as(f32, @floatFromInt(s.height)) * s.scale)),
            .scale = s.scale,
        };
    }

    /// Request a rebuild and a frame (after the current batch of events).
    pub fn invalidate(s: *Surface) void {
        s.dirty = true;
        s.hidden_shm = false;
        s.blur_muted = false;
    }

    pub fn closeCanvas(s: *Surface) void {
        s.closeCanvasOnly();
        s.dirty = false;
    }

    pub fn unstickIfStale(s: *Surface, now_ns: u64, max_wait_ns: u64) bool {
        if (!s.waiting or s.wait_since_ns == 0) return false;
        if (now_ns -| s.wait_since_ns < max_wait_ns) return false;
        if (s.callback) |cb| c.wl_callback_destroy(cb);
        s.callback = null;
        s.waiting = false;
        s.wait_since_ns = 0;
        if (s.feedback_pending) |f| {
            if (f.proxy) |fp| c.wp_presentation_feedback_destroy(fp);
            f.used = false;
            s.feedback_pending = null;
        }
        return true;
    }

    pub fn scene(s: *Surface) ?*zui.Scene {
        const canvas = s.canvas orelse return null;
        return canvas.scene(1);
    }

    pub fn animate(s: *Surface, t: zui.Tag, motion: zui.Motion) void {
        if (motion.property == .opacity and motion.to[0] == 0) {
            s.blur_muted = true;
            s.syncBlur(true);
        }
        if (!config_mod.animOn()) return;
        const sc = s.scene() orelse return;
        sc.animate(t, config_mod.calm(motion), loop.nowNs()) catch {};
        s.more = true;
    }

    /// Start a group motion after the next rebuild (the group exists then).
    pub fn animateAfterBuild(s: *Surface, t: zui.Tag, motion: zui.Motion) void {
        if (!config_mod.animOn() or s.after_n == s.after_build.len) return;
        s.after_tags[s.after_n] = t;
        s.after_build[s.after_n] = config_mod.calm(motion);
        s.after_n += 1;
        s.invalidate();
    }

    /// Called after each batch of Wayland events and handler runs.
    pub fn afterEvents(s: *Surface) void {
        if (s.lock_surface == null and s.shell.lock.active()) {
            if (s.canvas != null) s.closeCanvasOnly();
            return;
        }
        if (!s.configured or s.width == 0 or s.height == 0) return;
        if (s.canvas == null) {
            if (!s.dirty) return;
            if (s.canvas_failed) return;
            if (!s.scale_known) s.scale = if (s.output) |o| @floatFromInt(@max(1, o.scale)) else 1;
            s.openCanvas();
            return;
        }
        if (s.retry) s.dirty = true;
        if (s.dirty or s.more) {
            if (s.unstickIfStale(loop.nowNs(), 48 * std.time.ns_per_ms)) s.shell.redrawSoon();
        }
        if ((s.dirty or s.more) and !s.waiting) s.draw();
    }

    /// Make one wl_buffer for each zui export buffer.
    fn exportBuffers(s: *Surface, canvas: *zui.Canvas) void {
        const dmabuf = s.shell.dmabuf orelse return;
        for (canvas.buffers(), 0..) |b, i| {
            const params = c.zwp_linux_dmabuf_v1_create_params(dmabuf) orelse return;
            defer c.zwp_linux_buffer_params_v1_destroy(params);
            const high: u32 = @truncate(b.modifier >> 32);
            const low: u32 = @truncate(b.modifier);
            c.zwp_linux_buffer_params_v1_add(params, b.fd, 0, b.offset, b.stride, high, low);
            const w: i32 = @intCast(b.width);
            const h: i32 = @intCast(b.height);
            const made = c.zwp_linux_buffer_params_v1_create_immed(params, w, h, b.format, 0);
            const buffer = made orelse return;
            _ = c.wl_buffer_add_listener(buffer, &buffer_listener, s);
            s.buffers[i] = buffer;
        }
    }

    fn dropBuffers(s: *Surface) void {
        for (&s.buffers) |*slot| if (slot.*) |buffer| {
            c.wl_buffer_destroy(buffer);
            slot.* = null;
        };
    }

    /// Show the export buffer of a drawn frame: wait for the GPU, attach, commit.
    fn handBuffer(s: *Surface, frame: zui.Frame) void {
        const index = frame.buffer orelse return;
        const canvas = s.canvas orelse return;
        const buffer = s.buffers[index] orelse return;
        guardBuffer(canvas.buffers()[index].fd, frame.fence);
        c.wl_surface_attach(s.surface, buffer, 0, 0);
        const all = std.math.maxInt(i32);
        c.wl_surface_damage_buffer(s.surface, 0, 0, all, all);
        c.wl_surface_commit(s.surface);
    }

    fn closeCanvasOnly(s: *Surface) void {
        if (s.callback) |cb| c.wl_callback_destroy(cb);
        s.callback = null;
        s.waiting = false;
        s.wait_since_ns = 0;
        s.more = false;
        s.retry = false;
        for (&s.feedbacks) |*f| if (f.used) {
            if (f.proxy) |p| c.wp_presentation_feedback_destroy(p);
            f.proxy = null;
            f.used = false;
        };
        s.feedback_pending = null;
        s.dropBuffers();
        s.syncBlur(true);
        if (s.canvas) |cv| {
            for (s.glyphs.pages.items) |p| cv.atlas.glyphDrop(p.id);
            s.shell.closeCanvas(cv);
        }
        s.canvas = null;
        s.shared_glyphs = null;
        s.hits.clearAndFree(s.shell.gpa);
        s.glyphs.reset();
        _ = s.arena.reset(.free_all);
        memory.trimHeap();
    }

    pub fn suspendHidden(s: *Surface) void {
        if (s.canvas == null or s.dirty or s.more or s.waiting) return;
        const shm = s.shell.capture.shm orelse return;
        const fd_rc = linux.memfd_create("calico-shm", linux.MFD.CLOEXEC);
        if (linux.errno(fd_rc) != .SUCCESS) return;
        const fd: i32 = @intCast(fd_rc);
        defer _ = linux.close(fd);
        if (linux.errno(linux.ftruncate(fd, 4)) != .SUCCESS) return;
        const pool = c.wl_shm_create_pool(shm, fd, 4) orelse return;
        defer c.wl_shm_pool_destroy(pool);
        const buf = c.wl_shm_pool_create_buffer(pool, 0, 1, 1, 4, c.WL_SHM_FORMAT_ARGB8888) orelse
            return;
        s.closeCanvasOnly();
        if (s.shm_buffer) |old| c.wl_buffer_destroy(old);
        s.shm_buffer = buf; s.hidden_shm = true; s.dirty = false;
        s.syncBlur(true);
        c.wl_surface_attach(s.surface, buf, 0, 0);
        if (s.viewport) |v| if (s.width > 0 and s.height > 0)
            c.wp_viewport_set_destination(v, @intCast(s.width), @intCast(s.height));
        c.wl_surface_damage_buffer(s.surface, 0, 0, 1, 1);
        c.wl_surface_commit(s.surface);
        memory.trimHeap(); s.shell.frameSettled();
    }

    fn openCanvas(s: *Surface) void {
        const start = loop.nowNs();
        const window: zui.Surface = .{ .display = s.shell.display, .window = s.surface };
        const full = s.config.anchor == anchor_all or s.lock_surface != null;
        s.canvas = s.shell.openCanvas(window, s.size(), full) catch {
            std.debug.print(
                "calico-shell: zui canvas is not available for {s}\n",
                .{s.config.namespace},
            );
            s.canvas_failed = true;
            return;
        };
        if (comptime shell_mod.shared_atlas) s.exportBuffers(s.canvas.?);
        s.shared_glyphs = s.shell.glyphsFor(s.canvas.?);
        if (s.width > 0 and s.height > 0) {
            const w: f32 = @floatFromInt(s.width);
            const h: f32 = @floatFromInt(s.height);
            s.canvas.?.damage(.{ .x = 0, .y = 0, .w = w, .h = h });
        }
        var buffer: [96]u8 = undefined;
        const note = std.fmt.bufPrint(&buffer, "surface={d} ns={s} open_ms={d}", .{
            s.index, s.config.namespace, (loop.nowNs() - start) / std.time.ns_per_ms,
        }) catch "";
        s.shell.trace.event(loop.nowNs(), "canvas", note);
        s.case = .start;
        s.dirty = true;
        s.draw();
    }

    pub fn rebuild(s: *Surface) void {
        const canvas = s.canvas orelse return;
        const start = loop.nowNs();
        _ = s.arena.reset(.{ .retain_with_limit = 8 << 10 });
        s.hits.clearRetainingCapacity();
        s.blur_n = 0;
        const sc = canvas.scene(1);
        const ly = s.config.layer;
        const can_blur = s.shell.bg_effects != null and s.lock_surface == null and !s.blur_muted and
            ly != .background and ly != .bottom and s.shell.config.current.hyprland.blur;
        var u: Ui = .{
            .canvas = canvas, .scene = sc, .text = &s.shell.text,
            .glyphs = s.shared_glyphs orelse &s.glyphs, .arena = s.arena.allocator(),
            .hits = &s.hits, .gpa = s.shell.gpa, .scale = s.scale,
            .width = @floatFromInt(s.width), .height = @floatFromInt(s.height),
            .hover = s.hover, .pressed = s.pressed, .now_ns = start,
            .blurs = &s.blurs, .blur_n = &s.blur_n, .blur_on = can_blur,
        };
        sc.begin();
        s.view.build(s.view.context, &u);
        s.retry = u.retry;
        sc.end();
        for (0..s.after_n) |i| sc.animate(s.after_tags[i], s.after_build[i], start) catch {};
        if (s.after_n > 0) s.more = true;
        s.after_n = 0;
        s.dirty = false;
        s.build_ns += loop.nowNs() - start;
    }

    fn predict(s: *const Surface, now: u64) u64 {
        if (s.last_present_ns == 0 or s.refresh_ns == 0) return now;
        const ahead = s.last_present_ns + s.refresh_ns;
        return if (ahead > now and ahead - now < 4 * @as(u64, s.refresh_ns)) ahead else now;
    }

    pub fn draw(s: *Surface) void {
        const canvas = s.canvas orelse return;
        if (s.waiting) {
            s.more = true;
            return;
        }
        if (s.dirty) s.rebuild();
        const sh = s.shell;
        const start = loop.nowNs();
        const callback = c.wl_surface_frame(s.surface);
        _ = c.wl_callback_add_listener(callback, &frame_listener, s);
        s.callback = callback;
        s.waiting = true;
        s.wait_since_ns = start;
        if (sh.trace.on()) if (sh.presentation) |p| {
            for (&s.feedbacks) |*f| if (!f.used) {
                f.* = .{ .surface = s, .used = true };
                const feedback = c.wp_presentation_feedback(p, s.surface);
                _ = c.wp_presentation_feedback_add_listener(feedback, &feedback_listener, f);
                f.proxy = feedback;
                s.feedback_pending = f;
                break;
            };
        };
        // A picture waits for its upload (retry), or a stale frozen/hidden
        // shm_buffer must be replaced (even when the new scene is transparent):
        // damage the surface so zui always presents and commits.
        if (s.shm_buffer != null or s.first_frame) {
            const w: f32 = @floatFromInt(@max(1, s.width));
            const h: f32 = @floatFromInt(@max(1, s.height));
            canvas.damage(.{ .x = 0, .y = 0, .w = w, .h = h });
        } else if (s.retry) {
            canvas.damage(.{ .w = 1, .h = 1 });
        }
        s.syncBlur(false);
        const frame = canvas.frame(s.predict(start), .{ 0, 0, 0, 0 });
        if (comptime shell_mod.shared_atlas) s.handBuffer(frame);
        const end = loop.nowNs();
        if (frame.drawn) {
            s.margin_pending = false;
            if (s.shm_buffer) |old| {
                c.wl_buffer_destroy(old);
                s.shm_buffer = null;
            }
            s.hidden_shm = false;
            sh.seq += 1;
            if (s.feedback_pending) |f| f.seq = sh.seq;
            s.feedback_pending = null;
            if (sh.trace.on()) {
                const full: u64 = @as(u64, s.size().width) * s.size().height;
                var damage: u64 = 0;
                for (frame.rects) |r| damage += @as(u64, r.w) * r.h;
                if (frame.rects.len == 0) damage = full;
                sh.trace.frame(.{
                    .t = start,
                    .seq = sh.seq,
                    .bar = s.index,
                    .cpu_ns = end - start + s.build_ns,
                    .gpu_ns = canvas.gpuTime(),
                    .damage_px = damage,
                    .full_px = full,
                    .instances = frame.instances,
                    .draws = frame.draws,
                    .input_ns = s.input_ns,
                    .case = if (sh.cold and (s.case == .hover or s.case == .anim)) .cold else s.case,
                });
            }
            sh.cold = false;
            const total_ns = (end - start) + s.build_ns;
            sh.recordFrameNs(total_ns);
            s.build_ns = 0;
            s.input_ns = 0;
            sh.frameDrawn(s.case);
            if (s.first_frame) {
                s.first_frame = false;
                sh.surfaceShown(s);
            }
        }
        if (!frame.drawn and !frame.more and !s.retry) {
            // Nothing changed on screen (for example a press without a
            // pressed look): zui did not commit, so the frame callback would
            // wait for a commit that does not come and the surface would
            // stop drawing. Drop the callback; the next change draws again.
            if (s.first_frame) s.first_frame = false;
            if (s.margin_pending) {
                s.margin_pending = false;
                c.wl_surface_commit(s.surface);
            }
            if (s.callback) |cb| c.wl_callback_destroy(cb);
            s.callback = null;
            s.waiting = false;
            s.wait_since_ns = 0;
            if (s.feedback_pending) |f| {
                if (f.proxy) |fp| c.wp_presentation_feedback_destroy(fp);
                f.used = false;
                s.feedback_pending = null;
            }
            s.more = false;
            s.case = .none;
            sh.frameSettled();
            return;
        }
        if (!frame.drawn) {
            s.margin_pending = false;
            c.wl_surface_commit(s.surface);
        }
        s.more = frame.more or !frame.drawn or s.retry;
        if (s.retry) s.dirty = true;
        if (frame.drawn and !frame.more) s.case = .none;
        if (!frame.drawn) {
            // Nothing was presented (no change, or the swap chain is not
            // ready): no commit carries the frame callback, so drop it,
            // else the surface waits for it forever and never draws again.
            if (s.callback) |cb| c.wl_callback_destroy(cb);
            s.callback = null;
            s.waiting = false;
            s.wait_since_ns = 0;
            if (s.more) sh.redrawSoon() else sh.frameSettled();
        }
    }

    // --- input ---------------------------------------------------------

    pub fn hitAt(s: *const Surface, p: [2]f32) u32 {
        var i = s.hits.items.len;
        while (i > 0) {
            i -= 1;
            const h = s.hits.items[i];
            if (ui_mod.contains(h.rect, p)) return h.id;
        }
        return 0;
    }

    pub fn pointerMotion(s: *Surface, p: [2]f32, input_ns: u64) void {
        s.pointer = p;
        s.view.event(s.view.context, s, .{ .motion = p });
        s.updateHover(input_ns);
    }

    pub fn updateHover(s: *Surface, input_ns: u64) void {
        const id = if (s.pointer) |p| s.hitAt(p) else 0;
        if (id == s.hover) return;
        s.hover = id;
        if (s.case == .none) s.case = .hover;
        if (s.input_ns == 0) s.input_ns = input_ns;
        s.invalidate();
        s.view.event(s.view.context, s, .{ .hover = id });
    }

    pub fn pointerLeave(s: *Surface) void {
        s.pointer = null;
        s.pressed = 0;
        s.view.event(s.view.context, s, .leave);
        s.updateHover(loop.nowNs());
    }

    pub fn pointerButton(s: *Surface, b: u32, down: bool) void {
        _ = s.unstickIfStale(loop.nowNs(), 16 * std.time.ns_per_ms);
        const p = s.pointer orelse {
            std.debug.print(
                "calico-shell: button on {s} without a pointer position\n",
                .{s.config.namespace},
            );
            return;
        };
        const id = s.hitAt(p);
        const button: Button = @enumFromInt(b);
        if (down) {
            if (s.pressed != id) { s.pressed = id; s.invalidate(); }
            s.view.event(s.view.context, s, .{
                .press = .{ .id = id, .button = button, .at = p },
            });
        } else {
            const was = s.pressed;
            s.pressed = 0;
            if (was != 0) s.invalidate();
            s.view.event(s.view.context, s, .{
                .release = .{ .id = if (was == id) id else 0, .button = button, .at = p },
            });
        }
    }

    pub fn pointerScroll(s: *Surface, dy: f32) void {
        const p = s.pointer orelse return;
        s.view.event(s.view.context, s, .{ .scroll = .{ .id = s.hitAt(p), .dy = dy, .at = p } });
    }

    pub fn key(s: *Surface, sym: u32, text: []const u8, ctrl: bool, shift: bool) void {
        _ = s.unstickIfStale(loop.nowNs(), 16 * std.time.ns_per_ms);
        s.view.event(s.view.context, s, .{
            .key = .{ .sym = sym, .text = text, .ctrl = ctrl, .shift = shift },
        });
    }
};

fn self(data: ?*anyopaque) *Surface {
    return @ptrCast(@alignCast(data.?));
}

fn configure(data: ?*anyopaque, layer: ?*c.struct_zwlr_layer_surface_v1, serial: u32, width: u32, height: u32) callconv(.c) void {
    c.zwlr_layer_surface_v1_ack_configure(layer, serial);
    configured(self(data), width, height);
}

fn lockConfigure(data: ?*anyopaque, lock: ?*c.struct_ext_session_lock_surface_v1, serial: u32, width: u32, height: u32) callconv(.c) void {
    c.ext_session_lock_surface_v1_ack_configure(lock, serial);
    configured(self(data), width, height);
}
const lock_listener: c.struct_ext_session_lock_surface_v1_listener = .{ .configure = lockConfigure };

fn configured(s: *Surface, width: u32, height: u32) void {
    const w = if (width != 0) width else s.config.width;
    const h = if (height != 0) height else s.config.height;
    const changed = w != s.width or h != s.height;
    s.width = w;
    s.height = h;
    s.configured = true;
    if (s.viewport) |v| if (w > 0 and h > 0) c.wp_viewport_set_destination(v, @intCast(w), @intCast(h));
    // Export buffers have a fixed size: a new size opens a new canvas.
    if (changed and s.buffers[0] != null) {
        s.closeCanvasOnly();
        s.dirty = true;
    }
    if (s.canvas) |canvas| {
        if (changed) {
            canvas.resize(s.size());
            s.case = .resize;
            s.invalidate();
            if (!s.waiting) s.draw();
        } else c.wl_surface_commit(s.surface);
    } else if (s.hidden_shm) {
        if (changed) {
            s.dirty = true;
            s.hidden_shm = false;
        } else c.wl_surface_commit(s.surface);
    }
}
fn closed(data: ?*anyopaque, _: ?*c.struct_zwlr_layer_surface_v1) callconv(.c) void {
    const s = self(data);
    s.view.event(s.view.context, s, .closed);
}
const layer_listener: c.struct_zwlr_layer_surface_v1_listener = .{ .configure = configure, .closed = closed };

fn preferredScale(data: ?*anyopaque, _: ?*c.struct_wp_fractional_scale_v1, value: u32) callconv(.c) void {
    const s = self(data);
    const next = @as(f32, @floatFromInt(value)) / 120;
    const first = !s.scale_known;
    s.scale_known = true;
    if (next == s.scale and !first) return;
    s.scale = next;
    if (s.buffers[0] != null) {
        s.closeCanvasOnly();
        s.dirty = true;
    }
    if (s.canvas) |canvas| {
        canvas.resize(s.size());
        for (s.glyphs.pages.items) |p| canvas.atlas.glyphDrop(p.id);
        s.glyphs.reset();
        s.case = .resize;
        s.invalidate();
        if (!s.waiting) s.draw();
    } else if (s.hidden_shm) {
        s.dirty = true;
        s.hidden_shm = false;
    }
}
const fraction_listener: c.struct_wp_fractional_scale_v1_listener = .{ .preferred_scale = preferredScale };

fn frameDone(data: ?*anyopaque, callback: ?*c.struct_wl_callback, _: u32) callconv(.c) void {
    const s = self(data);
    c.wl_callback_destroy(callback);
    s.callback = null;
    s.waiting = false;
    s.wait_since_ns = 0;
    if (s.more or s.dirty) s.draw() else s.shell.frameSettled();
}
const frame_listener: c.struct_wl_callback_listener = .{ .done = frameDone };

pub fn hasNativeFocusGrab(sh: *const Shell) bool {
    return if (hyprland_built) sh.focus_grab != null else false;
}

/// Layers that the compositor blurs with [hyprland] native_blur (the driver
/// writes the matching rules, e.g. plugins/hyprland/lua.zig). The IME keeps
/// its blur region: it drops the region when it fades out, so no blur pops at
/// the end of the fade.
const native_blur_namespaces = [_][]const u8{
    "calico-bar",   "calico-dock",          "calico-popup",    "calico-menu",
    "calico-osd",   "calico-notifications", "calico-launcher", "calico-clipboard",
    "calico-guide", "calico-switcher",
};

fn nativeBlurLayer(s: *const Surface) bool {
    if (s.lock_surface != null) return false;
    for (native_blur_namespaces) |ns| {
        if (std.mem.eql(u8, ns, s.config.namespace)) return true;
    }
    return false;
}

const Catcher = struct {
    grab: *FocusGrab = undefined,
    output: ?*Output = null,
    surface: ?*c.struct_wl_surface = null,
    layer: ?*c.struct_zwlr_layer_surface_v1 = null,
    viewport: ?*c.struct_wp_viewport = null,
    buffer: ?*c.struct_wl_buffer = null,
    w: u32 = 1,
    h: u32 = 1,
};

/// Shared Hyprland focus-grab helper for modal surfaces (popup, launcher,
/// clipboard, menu, traymenu). Without hyprland-focus-grab-v1 the shell
/// spawns transparent click-catchers and watches `primary`: see `outside`.
pub const FocusGrab = struct {
    handle: ?*c.struct_hyprland_focus_grab_v1 = null,
    primary: ?*c.struct_wl_surface = null,
    bars: bool = false,
    shell: *Shell = undefined,
    context: *anyopaque = undefined,
    on_cleared: *const fn (*anyopaque) void = undefined,
    catchers: [8]Catcher = @splat(.{}),

    pub fn engage(
        g: *FocusGrab,
        sh: *Shell,
        primary: ?*c.struct_wl_surface,
        include_bars: bool,
        context: *anyopaque,
        on_cleared: *const fn (*anyopaque) void,
    ) void {
        g.release();
        g.context = context;
        g.on_cleared = on_cleared;
        const manager = (if (hyprland_built) sh.focus_grab else null) orelse {
            g.primary = primary orelse return;
            if (sh.grab_fallback) |prev| prev.release();
            g.bars = include_bars;
            g.shell = sh;
            sh.grab_fallback = g;
            g.spawnCatchers();
            return;
        };
        const grab = c.hyprland_focus_grab_manager_v1_create_grab(manager) orelse return;
        g.handle = grab;
        _ = c.hyprland_focus_grab_v1_add_listener(grab, &focus_grab_listener, g);
        if (primary) |s| c.hyprland_focus_grab_v1_add_surface(grab, s);
        if (include_bars) {
            for (&sh.outputs) |*o| if (o.used) if (o.bar) |b| {
                c.hyprland_focus_grab_v1_add_surface(grab, b.surface.surface);
            };
        }
        c.hyprland_focus_grab_v1_commit(grab);
    }

    pub fn active(g: *const FocusGrab) bool {
        return g.handle != null or g.primary != null;
    }

    pub fn release(g: *FocusGrab) void {
        if (hyprland_built) if (g.handle) |h| c.hyprland_focus_grab_v1_destroy(h);
        g.handle = null;
        for (&g.catchers) |*ct| {
            if (ct.surface != null or ct.layer != null or ct.buffer != null) {
                g.destroyCatcher(ct);
            }
        }
        if (g.primary != null and g.shell.grab_fallback == g) g.shell.grab_fallback = null;
        g.primary = null;
    }

    /// Fallback when the compositor has no focus grab. A pointer press on
    /// another shell surface (`press`) or a keyboard leave from the primary
    /// surface ends the newest grab. A press on a bar is allowed when
    /// `engage` included the bars.
    pub fn outside(sh: *Shell, wl: ?*c.struct_wl_surface, press: bool) void {
        const g = sh.grab_fallback orelse return;
        if (press == (wl == g.primary)) return;
        if (press and g.bars) for (&sh.outputs) |*o| if (o.used) if (o.bar) |b| {
            if (b.surface.surface == wl) return;
        };
        g.release();
        g.on_cleared(g.context);
    }

    pub fn forgetOutput(sh: *Shell, o: *Output) void {
        const g = sh.grab_fallback orelse return;
        for (&g.catchers) |*ct| {
            if (ct.output == o) g.destroyCatcher(ct);
        }
    }

    fn spawnCatchers(g: *FocusGrab) void {
        const sh = g.shell;
        const comp = sh.compositor orelse return;
        const ls = sh.layer_shell orelse return;
        if (sh.capture.shm == null) return;
        for (&sh.outputs, 0..) |*o, i| {
            if (!o.used or i >= g.catchers.len) continue;
            const wl = c.wl_compositor_create_surface(comp) orelse continue;
            const ly = c.zwlr_layer_shell_v1_get_layer_surface(
                ls, wl, o.proxy, @intFromEnum(Layer.top), "calico-grab",
            ) orelse {
                c.wl_surface_destroy(wl);
                continue;
            };
            c.zwlr_layer_surface_v1_set_anchor(ly, anchor_all);
            c.zwlr_layer_surface_v1_set_size(ly, 0, 0);
            c.zwlr_layer_surface_v1_set_exclusive_zone(ly, -1);
            c.zwlr_layer_surface_v1_set_keyboard_interactivity(ly, @intFromEnum(Keyboard.none));
            const out_sz = o.logicalSize(sh);
            const ow: i32 = @max(1, @as(i32, @intFromFloat(@ceil(out_sz[0]))));
            const oh: i32 = @max(1, @as(i32, @intFromFloat(@ceil(out_sz[1]))));
            g.setCatcherInput(o, wl, ow, oh);
            const vp: ?*c.struct_wp_viewport = if (sh.viewporter) |v|
                c.wp_viewporter_get_viewport(v, wl)
            else
                null;
            const ct = &g.catchers[i];
            ct.* = .{
                .grab = g,
                .output = o,
                .surface = wl,
                .layer = ly,
                .viewport = vp,
                .w = @intCast(ow),
                .h = @intCast(oh),
            };
            _ = c.zwlr_layer_surface_v1_add_listener(ly, &catcher_layer_listener, ct);
            c.wl_surface_commit(wl);
        }
    }

    fn setCatcherInput(
        g: *const FocusGrab,
        o: *Output,
        wl: *c.struct_wl_surface,
        ow: i32,
        oh: i32,
    ) void {
        const comp = g.shell.compositor orelse return;
        const reg = c.wl_compositor_create_region(comp) orelse return;
        c.wl_region_add(reg, 0, 0, ow, oh);
        if (g.bars) if (o.bar) |b| {
            const bw: i32 = if (b.surface.width > 0) @intCast(b.surface.width) else ow;
            const bh: i32 = if (b.surface.height > 0) @intCast(b.surface.height) else oh;
            const anc = b.surface.config.anchor;
            const bx: i32 = if ((anc & anchor_right) != 0 and (anc & anchor_left) == 0)
                ow - bw
            else
                0;
            const by: i32 = if ((anc & anchor_bottom) != 0 and (anc & anchor_top) == 0)
                oh - bh
            else
                0;
            if (b.pill_input_active) {
                for (b.islands[0..b.island_n]) |isl| {
                    const iw: i32 = @intFromFloat(@ceil(isl.w));
                    const ih: i32 = @intFromFloat(@ceil(isl.h));
                    if (iw > 0 and ih > 0) {
                        const ix: i32 = bx + @as(i32, @intFromFloat(@floor(isl.x)));
                        const iy: i32 = by + @as(i32, @intFromFloat(@floor(isl.y)));
                        c.wl_region_subtract(reg, ix, iy, iw, ih);
                    }
                }
            } else {
                c.wl_region_subtract(reg, bx, by, bw, bh);
            }
        };
        c.wl_surface_set_input_region(wl, reg);
        c.wl_region_destroy(reg);
    }

    fn destroyCatcher(g: *FocusGrab, ct: *Catcher) void {
        if (ct.surface != null and g.shell.pointer_wl == ct.surface) {
            g.shell.pointer_wl = null;
        }
        if (ct.viewport) |v| c.wp_viewport_destroy(v);
        if (ct.layer) |l| c.zwlr_layer_surface_v1_destroy(l);
        if (ct.surface) |wl| c.wl_surface_destroy(wl);
        if (ct.buffer) |b| c.wl_buffer_destroy(b);
        ct.* = .{};
    }

    fn cleared(data: ?*anyopaque, grab: ?*c.struct_hyprland_focus_grab_v1) callconv(.c) void {
        const g: *FocusGrab = @ptrCast(@alignCast(data.?));
        if (g.handle != grab) return;
        g.release();
        g.on_cleared(g.context);
    }
};

fn makeTransparentBuffer(shm: *c.struct_wl_shm) ?*c.struct_wl_buffer {
    const fd_rc = linux.memfd_create("calico-grab", linux.MFD.CLOEXEC);
    if (linux.errno(fd_rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(fd_rc);
    defer _ = linux.close(fd);
    if (linux.errno(linux.ftruncate(fd, 4)) != .SUCCESS) return null;
    const pool = c.wl_shm_create_pool(shm, fd, 4) orelse return null;
    defer c.wl_shm_pool_destroy(pool);
    return c.wl_shm_pool_create_buffer(pool, 0, 1, 1, 4, c.WL_SHM_FORMAT_ARGB8888);
}

fn catcherConfigure(
    data: ?*anyopaque,
    layer: ?*c.struct_zwlr_layer_surface_v1,
    serial: u32,
    width: u32,
    height: u32,
) callconv(.c) void {
    const ct: *Catcher = @ptrCast(@alignCast(data.?));
    c.zwlr_layer_surface_v1_ack_configure(layer, serial);
    const wl = ct.surface orelse return;
    const w = if (width != 0) width else ct.w;
    const h = if (height != 0) height else ct.h;
    if (w != ct.w or h != ct.h) {
        ct.w = w;
        ct.h = h;
        if (ct.output) |o| if (o.used) {
            ct.grab.setCatcherInput(o, wl, @intCast(w), @intCast(h));
        };
    }
    if (ct.buffer == null) {
        const shm = ct.grab.shell.capture.shm orelse return;
        ct.buffer = makeTransparentBuffer(shm) orelse return;
    }
    c.wl_surface_attach(wl, ct.buffer, 0, 0);
    if (ct.viewport) |v| c.wp_viewport_set_destination(v, @intCast(ct.w), @intCast(ct.h));
    c.wl_surface_damage_buffer(wl, 0, 0, 1, 1);
    c.wl_surface_commit(wl);
}

fn catcherClosed(data: ?*anyopaque, _: ?*c.struct_zwlr_layer_surface_v1) callconv(.c) void {
    const ct: *Catcher = @ptrCast(@alignCast(data.?));
    if (ct.surface == null and ct.layer == null) return;
    ct.grab.destroyCatcher(ct);
}

const catcher_layer_listener: c.struct_zwlr_layer_surface_v1_listener = .{
    .configure = catcherConfigure,
    .closed = catcherClosed,
};

const focus_grab_listener: c.struct_hyprland_focus_grab_v1_listener = .{
    .cleared = FocusGrab.cleared,
};

fn syncOutput(_: ?*anyopaque, _: ?*c.struct_wp_presentation_feedback, _: ?*c.struct_wl_output) callconv(.c) void {}
fn feedbackOf(data: ?*anyopaque) *Feedback {
    return @ptrCast(@alignCast(data.?));
}
fn presented(data: ?*anyopaque, feedback: ?*c.struct_wp_presentation_feedback, sec_hi: u32, sec_lo: u32, nsec: u32, refresh: u32, _: u32, _: u32, flags: u32) callconv(.c) void {
    const f = feedbackOf(data);
    defer c.wp_presentation_feedback_destroy(feedback);
    if (!f.used) return;
    const s = f.surface;
    f.used = false;
    const sec = (@as(u64, sec_hi) << 32) | sec_lo;
    const ns = sec * std.time.ns_per_s + nsec;
    if (f.seq != 0) s.shell.trace.present(f.seq, s.index, ns, refresh, flags);
    s.last_present_ns = ns;
    s.refresh_ns = refresh;
    if (s.feedback_pending == f) s.feedback_pending = null;
}
fn discarded(data: ?*anyopaque, feedback: ?*c.struct_wp_presentation_feedback) callconv(.c) void {
    const f = feedbackOf(data);
    defer c.wp_presentation_feedback_destroy(feedback);
    if (!f.used) return;
    const s = f.surface;
    f.used = false;
    if (f.seq != 0) s.shell.trace.discard(f.seq, s.index);
    if (s.feedback_pending == f) s.feedback_pending = null;
}
const feedback_listener: c.struct_wp_presentation_feedback_listener = .{
    .sync_output = syncOutput,
    .presented = presented,
    .discarded = discarded,
};

/// Put the render fence into the dmabuf (implicit sync), so the compositor reads
/// the buffer after the GPU wrote it. Without kernel support, wait up to 100 ms.
fn guardBuffer(dmabuf: i32, fence: i32) void {
    if (fence < 0) return;
    defer _ = linux.close(fence);
    const Import = extern struct { flags: u32, fd: i32 };
    var arg: Import = .{ .flags = 3, .fd = fence };
    const import_sync_file = 0x40086203;
    const rc = linux.ioctl(dmabuf, import_sync_file, @intFromPtr(&arg));
    if (linux.errno(rc) == .SUCCESS) return;
    var wait = [_]linux.pollfd{.{ .fd = fence, .events = linux.POLL.IN, .revents = 0 }};
    _ = linux.poll(&wait, 1, 100);
}

fn bufferRelease(data: ?*anyopaque, buffer: ?*c.struct_wl_buffer) callconv(.c) void {
    const s = self(data);
    const canvas = s.canvas orelse return;
    for (s.buffers, 0..) |b, i| if (b == buffer) canvas.released(@intCast(i));
    if (s.more or s.dirty) s.shell.redrawSoon();
}

const buffer_listener: c.struct_wl_buffer_listener = .{ .release = bufferRelease };
