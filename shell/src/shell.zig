// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The shell process: the Wayland connection (outputs, seat, pointer,
//! keyboard), the surfaces (bar and dock per output, popup, OSD,
//! notification toasts), the data services (Hyprland, audio, network,
//! media, notifications, applications), and the epoll loop with its
//! sources (Wayland, minute timer, idle trim timer, signals, control
//! socket, child processes, timers).
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const loop_mod = @import("core/loop.zig");
const wire = @import("core/wire.zig");
const text_mod = @import("core/text.zig");
const trace_mod = @import("core/trace.zig");
const memory = @import("core/memory.zig");
const zui = @import("zui");
/// A newer zui shares one atlas between canvases and lets the shell pick FIFO.
/// The shell uses this API only when zui has it.
const Atlases = if (shared_atlas) std.ArrayList(*zui.Atlas) else void;
const GlyphSets = if (shared_atlas) std.ArrayList(*text_mod.Glyphs) else void;
/// The bound of a shared glyph cache: glyph pages and glyphs.
const max_glyph_pages = 6;
const max_glyphs = 2048;
/// The shortest time between two code trims (Shell.trimPages).
const code_trim_ns: u64 = 1 * std.time.ns_per_s;
pub const shared_atlas = @hasDecl(zui, "Atlas") and @hasDecl(zui.Canvas, "openShared");
/// DRM_FORMAT_ARGB8888, the format of the zui export buffers.
const argb8888: u32 = 0x34325241;
const control = @import("core/control.zig");
const ctl = @import("ctl/server.zig");
const proc = @import("core/proc.zig");
const timer_mod = @import("core/timer.zig");
const surface_mod = @import("core/surface.zig");
const Surface = surface_mod.Surface;
const Bar = @import("surfaces/bar.zig").Bar;
const bar_dock = @import("surfaces/bar_dock.zig");
const Dock = @import("surfaces/dock.zig").Dock;
const dock_mod = @import("surfaces/dock.zig");
const popup_mod = @import("surfaces/popup.zig");
const ws_hover_mod = @import("surfaces/ws_hover.zig");
const Preview = @import("surfaces/preview.zig").Preview;
const desktop_mod = @import("surfaces/desktop.zig");
const Osd = @import("surfaces/osd.zig").Osd;
const ImeSwitch = @import("services/ime_switch.zig").ImeSwitch;
const ime_prereq = @import("services/ime_prereq.zig");
const lock_mod = @import("surfaces/lock.zig");
const power_anim = @import("surfaces/power_anim.zig");
const Notices = @import("surfaces/notices.zig").Notices;
const comp_mod = @import("compositor/api.zig");
const Audio = @import("services/audio.zig").Audio;
const Net = @import("services/net.zig").Net;
const Media = @import("services/media.zig").Media;
const SysMon = @import("services/sysmon.zig").SysMon;
const Islands = @import("services/island_items.zig").Islands;
const Plugins = @import("services/plugins.zig").Manager;
const desktop_icons = @import("surfaces/desktop_icons.zig");
const Notes = @import("services/notes.zig").Notes;
const Apps = @import("services/apps.zig").Apps;
const Icons = @import("services/appicons.zig").Icons;
const dbus = @import("core/dbus.zig");
const NotifyBus = @import("services/notify_bus.zig").NotifyBus;
const Tray = @import("services/tray.zig").Tray;
const TrayMenu = @import("surfaces/traymenu.zig").TrayMenu;
const traybar = @import("surfaces/traybar.zig");
const Kimpanel = @import("services/kimpanel.zig").Kimpanel;
const Ime = @import("surfaces/ime.zig").Ime;
const gtk_themes = @import("services/gtk_themes.zig");
const Capture = @import("services/capture.zig").Capture;
const wallpaper = @import("services/wallpaper.zig");
const Switcher = @import("surfaces/switcher.zig").Switcher;
const Launcher = @import("surfaces/launcher.zig").Launcher;
const Clipboard = @import("services/clipboard.zig").Clipboard;
const portal_mod = @import("services/portal.zig");
const ClipboardUi = @import("surfaces/clipboard.zig").ClipboardUi;
const Genie = @import("surfaces/genie.zig").Genie;
const EditMode = @import("surfaces/editmode.zig").EditMode;
const Guide = @import("surfaces/guide.zig").Guide;
const menu_mod = @import("surfaces/menu.zig");
const palette = @import("core/palette.zig");
const theme = @import("theme.zig");
const live_config = @import("core/live_config.zig");
const log_mod = @import("core/log.zig");
const config = @import("core/config.zig");
const textinput = @import("core/textinput.zig");
const keyrepeat = @import("core/keyrepeat.zig");

/// Idle time after an interaction before the code pages and font pages are
/// returned (design 4.5 R1, R2).
pub const trim_after_ms: u64 = 30_000;

pub const Options = struct {
    socket_path: []const u8,
    trace_fd: i32 = -1,
    exit_after_ms: u64 = 0,
    /// Outputs whose description contains one of these comma-separated parts get no surfaces.
    exclude: []const u8 = "HDMI-SEPARATE",
    dock: bool = true,
    lock: lock_mod.Options = .{},
    /// The std.Io of main (files and threads of the center page).
    io: ?std.Io = null,
    /// Serve org.freedesktop.Notifications (--no-notifications: no).
    notifications: bool = true,
    /// Take the name from a running server (--replace-notifications).
    replace_notifications: bool = false,
    desktop: bool = true,
};

pub const Output = struct {
    shell: *Shell = undefined,
    proxy: *c.struct_wl_output = undefined,
    global: u32 = 0,
    used: bool = false,
    name: [64]u8 = undefined,
    name_len: usize = 0,
    description: [160]u8 = undefined,
    description_len: usize = 0,
    scale: i32 = 1,
    bar: ?*Bar = null,
    dock: ?*Dock = null,
    desktop: ?*desktop_mod.Desktop = null,

    pub fn nameText(o: *const Output) []const u8 {
        return o.name[0..o.name_len];
    }

    pub fn descriptionText(o: *const Output) []const u8 {
        return o.description[0..o.description_len];
    }

    pub fn logicalSize(o: *const Output, sh: *const Shell) [2]f32 {
        if (o.desktop) |d| {
            const ds = d.surface;
            if (ds.configured and ds.width > 0 and ds.height > 0) {
                return .{ @floatFromInt(ds.width), @floatFromInt(ds.height) };
            }
        }
        if (sh.comp.snapshot.monitor(o.nameText())) |mon| {
            const sz = mon.logicalSize();
            if (sz[0] > 0 and sz[1] > 0) return sz;
        }
        const w: f32 = if (o.bar) |b|
            (if (b.surface.width > 0) @floatFromInt(b.surface.width) else 1920)
        else
            1920;
        return .{ w, @max(@as(f32, 1080), w * 9 / 16) };
    }
};

pub const Shell = struct {
    gpa: std.mem.Allocator,
    options: Options,
    display: *c.struct_wl_display,
    registry: ?*c.struct_wl_registry = null,
    compositor: ?*c.struct_wl_compositor = null,
    layer_shell: ?*c.struct_zwlr_layer_shell_v1 = null,
    viewporter: ?*c.struct_wp_viewporter = null,
    /// linux-dmabuf: full-screen surfaces show zui export buffers (2 buffers, no canvas image).
    dmabuf: ?*c.struct_zwp_linux_dmabuf_v1 = null,
    /// The ARGB8888 modifiers that the compositor accepts.
    modifiers: [64]u64 = undefined,
    modifier_n: u8 = 0,
    fractions: ?*c.struct_wp_fractional_scale_manager_v1 = null,
    presentation: ?*c.struct_wp_presentation = null,
    presentation_clock: u32 = 0,
    cursor_shapes: ?*c.struct_wp_cursor_shape_manager_v1 = null,
    cursor_device: ?*c.struct_wp_cursor_shape_device_v1 = null,
    bg_effects: ?*c.struct_ext_background_effect_manager_v1 = null,
    focus_grab: ?*c.struct_hyprland_focus_grab_manager_v1 = null,
    /// The newest grab that waits for an outside press (no focus-grab protocol).
    grab_fallback: ?*surface_mod.FocusGrab = null,
    seat: ?*c.struct_wl_seat = null,
    pointer: ?*c.struct_wl_pointer = null,
    keyboard: ?*c.struct_wl_keyboard = null,
    xkb: ?*c.struct_xkb_context = null,
    keymap: ?*c.struct_xkb_keymap = null,
    xkb_state: ?*c.struct_xkb_state = null,
    pointer_surface: ?*Surface = null,
    pointer_wl: ?*c.struct_wl_surface = null,
    keyboard_surface: ?*Surface = null,
    pointer_enter_serial: u32 = 0,
    cursor_shape: u32 = 0,
    scroll_acc: f32 = 0,
    outputs: [8]Output = @splat(.{}),
    surfaces: std.ArrayList(*Surface) = .empty,
    /// Shared zui atlases. One atlas serves at most 8 canvases.
    atlases: Atlases = if (shared_atlas) .empty else {},
    /// The glyph cache of each shared atlas (same index as atlases). The surfaces
    /// on one atlas share it, so a new surface rasterizes no glyph that is known.
    glyph_sets: GlyphSets = if (shared_atlas) .empty else {},
    next_surface: u32 = 0,
    text: text_mod.Text,
    trace: trace_mod.Trace,
    loop: loop_mod.Loop,
    procs: proc.Pool = undefined,
    comp: comp_mod.Header = .{},
    audio: Audio = undefined,
    net: Net = undefined,
    media: Media = undefined,
    sysmon: SysMon = .{},
    /// The progress items of "calicoctl island" (Dock capsule).
    islands: Islands = .{},
    plugins: Plugins = .{},
    notes: Notes = undefined,
    apps: Apps = undefined,
    icons: Icons = undefined,
    bus: dbus.Bus = undefined,
    notify: NotifyBus = undefined,
    tray: Tray = undefined,
    traymenu: TrayMenu = undefined,
    kimpanel: Kimpanel = undefined,
    ime: Ime = undefined,
    /// Window thumbnails and the Alt+Tab switcher (surfaces/switcher.zig).
    capture: Capture = undefined,
    switcher: Switcher = undefined,
    /// The launcher (Win key, Super+R; surfaces/launcher.zig).
    launcher: Launcher = undefined,
    /// Native Wayland clipboard history (services/clipboard.zig, Win+V overlay).
    clipboard: Clipboard = undefined,
    clipboard_ui: ClipboardUi = undefined,
    /// macOS Genie Effect minimize/restore animation overlay (surfaces/genie.zig).
    genie: Genie = undefined,
    /// KDE/Glumi-style interactive desktop edit mode (surfaces/editmode.zig).
    edit_mode: EditMode = undefined,
    /// Floating islands of the bar (surfaces/island_float.zig).
    floats: @import("surfaces/island_float.zig").Store = .{},
    /// Interactive onboarding & compositor keybindings HUD (surfaces/guide.zig).
    guide: Guide = undefined,
    /// Shared context menu for Dock & Bar running-app right-click actions.
    context_menu: menu_mod.Menu = undefined,
    /// XDG Desktop Portal file picker (e.g. Launcher custom app icon).
    picker: portal_mod.Picker = .{},
    /// Input method text input (core/textinput.zig) and key repeat.
    textinput: textinput.TextInput = .{},
    repeat: keyrepeat.Repeat = .{},
    popup: popup_mod.Popup = undefined,
    ws_hover: ws_hover_mod.WsHover = .{},
    preview: Preview = .{},
    osd: Osd = undefined,
    ime_switch: ImeSwitch = undefined,
    notices: Notices = undefined,
    lock: lock_mod.Lock = undefined,
    power: power_anim.PowerAnim = .{},
    perf_us: [256]u32 = @splat(0),
    perf_pos: u8 = 0,
    perf_frames: u64 = 0,
    perf_last_us: u32 = 0,
    perf_max_us: u32 = 0,
    perf_over_4120: u64 = 0,
    post_unlock_trim: bool = false,
    last_trim_ns: u64 = 0,
    last_code_trim_ns: u64 = 0,
    trim_us_max: u64 = 0,
    /// The settings file shell.toml and its live reload (core/live_config.zig).
    config: live_config.Live = .{},
    /// Wallpaper-extracted dynamic palette (DMS / Noctalia style).
    dynamic_palette: palette.Palette = .{},
    /// Shared state of the desktop surfaces (surfaces/desktop.zig).
    desk: ?*desktop_mod.Shared = null,
    tiled: bool = true,
    layout_mode: config.LayoutMode = .tile,
    /// Per-workspace layout overrides (1..16; null inherits layout_mode).
    ws_modes: [16]?config.LayoutMode = @splat(null),
    wayland_handler: loop_mod.Handler = undefined,
    link: wire.Link = undefined,
    clock_handler: loop_mod.Handler = undefined,
    trim_handler: loop_mod.Handler = undefined,
    signal_handler: loop_mod.Handler = undefined,
    control_handler: loop_mod.Handler = undefined,
    exit_handler: loop_mod.Handler = undefined,
    /// Wakes the loop to retry a frame that was not presented.
    redraw_timer: timer_mod.Timer = .{},
    clock_fd: i32 = -1,
    trim_fd: i32 = -1,
    signal_fd: i32 = -1,
    control_fd: i32 = -1,
    exit_fd: i32 = -1,
    running: bool = true,
    seq: u32 = 0,
    clock_offset_s: i64 = 0,
    trim_armed: bool = false,
    last_interaction_ns: u64 = 0,
    /// True after a trim until the next drawn frame.
    cold: bool = false,

    /// The shell must not move after init (handlers point into it).
    pub fn init(s: *Shell, gpa: std.mem.Allocator, options: Options) !void {
        const display = wire.connect() orelse return error.NoDisplay;
        s.* = .{
            .gpa = gpa,
            .options = options,
            .display = display,
            .text = try text_mod.Text.init(gpa),
            .trace = .{ .fd = options.trace_fd },
            .loop = try loop_mod.Loop.init(),
        };
        proc.reapAutomatically();
        s.procs = .{ .gpa = gpa, .loop = &s.loop };
        s.notes = .{ .gpa = gpa };
        s.apps = Apps.init(gpa);
        s.icons = Icons.init(gpa);
        s.icons.attachLoop(&s.loop, s, onIconReady);
        s.capture = Capture.init(gpa);
        s.bus = dbus.Bus.init(gpa, &s.loop);
        s.tray = .{ .gpa = gpa, .bus = &s.bus };
        s.kimpanel = Kimpanel.init(gpa);
        s.audio = .{ .pool = &s.procs };
        s.net = .{ .pool = &s.procs };
        s.media = .{ .pool = &s.procs };
        s.xkb = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS);
        s.config.init(s);
        try s.popup.init(s);
        try s.ws_hover.init(s);
        try s.preview.init(s);
        try s.sysmon.init(s);
        try s.islands.init(s);
        try s.plugins.init(s);
        try s.osd.init(s);
        try s.ime_switch.init(s);
        try s.notices.init(s);
        try s.lock.init(s, s.options.lock);
        try s.power.init(s);
        try s.traymenu.init(s);
        try s.switcher.init(s);
        try s.launcher.init(s);
        s.clipboard.init(gpa, &s.loop, display);
        s.clipboard.dnd_ctx = s;
        s.clipboard.on_dnd_target = desktop_mod.onDndTarget;
        s.clipboard.on_dnd_drop = desktop_mod.onDndDrop;
        try s.clipboard_ui.init(s);
        try s.genie.init(s);
        s.edit_mode.init(s);
        s.floats.init(s);
        s.guide.init(s);
        try s.context_menu.init(s);
        s.picker.init(gpa, &s.loop, s, onPortalDone);
        try s.ime.init(s);
        s.capture.attachLoop(&s.loop, s, onCaptureReady);
        try s.redraw_timer.init(&s.loop, s, onRedraw);
        try s.repeat.init(&s.loop, s, onRepeat);

        comp_mod.host = .{ .display = display, .bus = &s.bus };
        @import("services/compositor_provider.zig").sync(s);

        s.registry = c.wl_display_get_registry(display);
        _ = c.wl_registry_add_listener(s.registry, &registry_listener, s);
        if (c.wl_display_roundtrip(display) < 0) return error.NoDisplay;
        _ = c.wl_display_roundtrip(display);
        if (s.layer_shell == null or s.compositor == null) return error.NoLayerShell;
        s.textinput.start(s.seat);
        s.clipboard.start(s.seat);

        s.wayland_handler = .{ .context = s, .ready = onWayland };
        s.link = .{ .display = display, .handler = &s.wayland_handler, .name = "calico-shell" };
        try s.loop.add(c.wl_display_get_fd(display), linux.EPOLL.IN, &s.wayland_handler);

        s.clock_fd = try loop_mod.timer(.REALTIME);
        loop_mod.armMinutes(s.clock_fd, loop_mod.realtimeS());
        s.clock_handler = .{ .context = s, .ready = onClock };
        try s.loop.add(s.clock_fd, linux.EPOLL.IN, &s.clock_handler);

        s.trim_fd = try loop_mod.timer(.MONOTONIC);
        s.trim_handler = .{ .context = s, .ready = onTrim };
        try s.loop.add(s.trim_fd, linux.EPOLL.IN, &s.trim_handler);

        var mask = linux.sigemptyset();
        for ([_]linux.SIG{ .TERM, .INT, .HUP }) |sig| linux.sigaddset(&mask, sig);
        _ = linux.sigprocmask(linux.SIG.BLOCK, &mask, null);
        const sfd = linux.signalfd(-1, &mask, linux.SFD.CLOEXEC | linux.SFD.NONBLOCK);
        if (linux.errno(sfd) == .SUCCESS) {
            s.signal_fd = @intCast(sfd);
            s.signal_handler = .{ .context = s, .ready = onSignal };
            try s.loop.add(s.signal_fd, linux.EPOLL.IN, &s.signal_handler);
        }

        s.control_fd = try control.listen(options.socket_path);
        s.control_handler = .{ .context = s, .ready = onControl };
        try s.loop.add(s.control_fd, linux.EPOLL.IN, &s.control_handler);

        if (options.exit_after_ms > 0) {
            s.exit_fd = try loop_mod.timer(.MONOTONIC);
            loop_mod.armAfter(s.exit_fd, options.exit_after_ms);
            s.exit_handler = .{ .context = s, .ready = onExit };
            try s.loop.add(s.exit_fd, linux.EPOLL.IN, &s.exit_handler);
        }

        s.audio.refresh();
        s.net.start();
        s.media.start();
        s.startBus();

        var buffer: [128]u8 = undefined;
        const note_args = .{ linux.getpid(), s.presentation_clock, s.comp.available };
        const note_fmt = "pid={d} presentation_clock={d} hyprland={}";
        const note = std.fmt.bufPrint(&buffer, note_fmt, note_args) catch "";
        s.trace.event(loop_mod.nowNs(), "start", note);
        s.lock.start();
    }

    /// Open the zui canvas of one surface.
    /// A newer zui puts the canvas on a shared atlas and uses FIFO with the
    /// minimum image count of the driver. An older zui keeps its own defaults.
    /// When `exported` is true and the compositor accepts dmabuf buffers, the canvas
    /// draws into 2 export buffers. The caller attaches them (Surface.handBuffer).
    pub fn openCanvas(
        s: *Shell,
        surface: zui.Surface,
        size: zui.Size,
        exported: bool,
    ) zui.Error!*zui.Canvas {
        if (!shared_atlas) return zui.Canvas.open(s.gpa, surface, size);
        const atlas = for (s.atlases.items) |atlas| {
            if (atlas.seats != 0xff) break atlas;
        } else new: {
            const atlas = try zui.Atlas.open(s.gpa, surface.display);
            errdefer atlas.close();
            const set = try s.gpa.create(text_mod.Glyphs);
            errdefer s.gpa.destroy(set);
            set.* = .{ .gpa = s.gpa };
            try s.glyph_sets.ensureUnusedCapacity(s.gpa, 1);
            try s.atlases.append(s.gpa, atlas);
            s.glyph_sets.appendAssumeCapacity(set);
            break :new atlas;
        };
        const options: zui.Options = .{ .present = .fifo };
        if (exported and s.dmabuf != null and s.modifier_n > 0) {
            const mods = s.modifiers[0..s.modifier_n];
            const display = surface.display;
            if (zui.Canvas.openExport(s.gpa, atlas, display, size, mods, options)) |canvas| {
                return canvas;
            } else |_| {}
        }
        return zui.Canvas.openShared(s.gpa, atlas, surface, size, options);
    }

    /// Close the zui canvas of one surface.
    /// A shared atlas keeps pictures and glyph pages after a canvas closes.
    /// The caller drops the glyph pages of the surface first.
    /// This function drops the pictures that no open canvas shows.
    pub fn closeCanvas(s: *Shell, canvas: *zui.Canvas) void {
        canvas.close();
        if (!shared_atlas) return;
        for (s.atlases.items) |atlas| atlas.pictureTrim(0);
    }

    /// The shared glyph cache of the atlas of a canvas (null with an older zui).
    pub fn glyphsFor(s: *Shell, canvas: *zui.Canvas) ?*text_mod.Glyphs {
        if (!shared_atlas) return null;
        for (s.atlases.items, s.glyph_sets.items) |atlas, set| {
            if (atlas == canvas.atlas) return set;
        }
        return null;
    }

    /// Drop the shared glyph caches (after a font change). The caller redraws.
    pub fn resetGlyphs(s: *Shell) void {
        if (!shared_atlas) return;
        for (s.atlases.items, s.glyph_sets.items) |atlas, set| {
            for (set.pages.items) |p| atlas.glyphDrop(p.id);
            set.reset();
        }
    }

    /// Bound the shared glyph caches. A full cache starts again, and its
    /// surfaces draw again. Small caches only free their scratch buffers.
    fn trimGlyphs(s: *Shell) void {
        if (!shared_atlas) return;
        for (s.atlases.items, s.glyph_sets.items) |atlas, set| {
            if (set.pages.items.len <= max_glyph_pages and set.cache.count() <= max_glyphs) {
                if (set.quads.capacity > 64) set.quads.clearAndFree(s.gpa);
                if (set.bitmap.capacity > 4096) set.bitmap.clearAndFree(s.gpa);
                continue;
            }
            for (set.pages.items) |p| atlas.glyphDrop(p.id);
            set.reset();
            for (s.surfaces.items) |sf| if (sf.shared_glyphs == set) sf.invalidate();
        }
    }

    pub fn deinit(s: *Shell) void {
        s.lock.deinit(); s.plugins.deinit(); s.sysmon.deinit(); s.popup.deinit();
        s.ws_hover.deinit(); s.osd.deinit(); s.ime_switch.deinit(); s.notices.deinit();
        s.preview.deinit();
        s.traymenu.deinit(); s.switcher.deinit(); s.launcher.deinit(); s.clipboard_ui.deinit();
        s.clipboard.deinit(); s.genie.deinit(); s.edit_mode.deinit(); s.guide.deinit();
        s.context_menu.deinit(); s.islands.deinit(); s.floats.deinit();
        s.picker.deinit(); s.ime.deinit(); s.power.deinit(); s.config.deinit();
        s.redraw_timer.deinit(&s.loop); s.repeat.deinit(&s.loop); s.textinput.deinit();
        desktop_mod.deinitAll(s);
        for (&s.outputs) |*o| if (o.used) {
            if (o.bar) |b| b.destroy();
            if (o.dock) |d| d.destroy();
            o.bar = null; o.dock = null;
        };
        _ = c.wl_display_flush(s.display);
        s.procs.deinit();
        for ([_]i32{ s.clock_fd, s.trim_fd, s.signal_fd, s.control_fd, s.exit_fd }) |fd| {
            if (fd >= 0) _ = linux.close(fd);
        }
        var z: [109]u8 = @splat(0);
        if (s.options.socket_path.len < z.len) {
            @memcpy(z[0..s.options.socket_path.len], s.options.socket_path);
            _ = linux.unlink(@ptrCast(&z));
        }
        s.comp.call(.deinit, .{}); s.tray.deinit(); s.kimpanel.deinit(); s.bus.deinit();
        s.notes.deinit(); s.apps.deinit(); s.icons.deinit(); s.capture.deinit();
        s.surfaces.deinit(s.gpa);
        if (shared_atlas) {
            for (s.glyph_sets.items) |set| { set.deinit(); s.gpa.destroy(set); }
            s.glyph_sets.deinit(s.gpa);
            for (s.atlases.items) |atlas| atlas.close();
            s.atlases.deinit(s.gpa);
        }
        if (s.xkb_state) |st| c.xkb_state_unref(st);
        if (s.keymap) |k| c.xkb_keymap_unref(k);
        if (s.xkb) |x| c.xkb_context_unref(x);
        if (s.bg_effects) |m| c.ext_background_effect_manager_v1_destroy(m);
        s.loop.deinit(); s.text.deinit();
        c.wl_display_disconnect(s.display);
    }

    pub fn run(s: *Shell) void {
        var events: [32]linux.epoll_event = undefined;
        while (s.running) {
            s.afterEvents();
            const ready = s.link.wait(&s.loop, &events) orelse {
                s.running = false;
                return;
            };
            for (ready) |ev| if (loop_mod.Loop.handlerOf(ev) != &s.wayland_handler) loop_mod.Loop.run(ev);
        }
    }

    /// After every batch: refresh stale data, redraw the users of changed
    /// data, open canvases and draw dirty surfaces.
    fn afterEvents(s: *Shell) void {
        if (s.plugins.driver_dirty) @import("services/compositor_provider.zig").sync(s);
        if (s.comp.stale and s.comp.available) s.comp.call(.refresh, .{});
        // A window opened. The driver applies the new-window policy. The launch
        // state is read only now: the first new window after a launch gets the focus.
        if (s.comp.opened_n > 0) {
            const launched = s.apps.takeLaunch(loop_mod.nowNs());
            s.comp.call(.onOpened, .{ s.layout_mode, &s.ws_modes, launched });
        }
        if (s.comp.changed) {
            s.comp.changed = false;
            s.comp.title_changed = false;
            s.invalidateBars();
            for (&s.outputs) |*o| if (o.used) if (o.dock) |d| d.compChanged();
            s.switcher.compChanged();
            s.ws_hover.compChanged();
            s.preview.compChanged();
            @import("services/ws_reserve.zig").enforce(s);
        } else if (s.comp.title_changed) {
            s.comp.title_changed = false;
            var it = s.bars();
            while (it.next()) |b| @import("surfaces/bar_capsule.zig").titleChanged(b);
            s.preview.compChanged();
            for (&s.outputs) |*o| if (o.used) if (o.dock) |d| {
                if (d.hovered != null) d.surface.invalidate();
                @import("surfaces/dock_capsule.zig").titleChanged(d);
            };
            s.switcher.compChanged();
        }
        if (s.comp.ime_cursor.changed) {
            s.comp.ime_cursor.changed = false;
            s.ime.cursorMoved();
        }
        if (s.media.changed or s.notes.changed) @import("surfaces/dock_peek.zig").check(s);
        if (s.audio.changed or s.net.changed or s.media.changed) {
            const relayout = s.audio.changed or s.net.changed;
            s.audio.changed = false;
            s.net.changed = false;
            s.media.changed = false;
            s.invalidateBars();
            if (s.osd.surface) |o| o.invalidate();
            if (relayout) s.popup.relayout() else if (s.popup.surface) |p| p.invalidate();
        }
        if (s.tray.changed) {
            s.tray.changed = false;
            s.invalidateBars();
            s.traymenu.itemsChanged();
        }
        if (s.notes.changed) {
            s.notes.changed = false;
            s.invalidateBars();
            s.notices.update();
            s.popup.relayout();
        }
        if (s.clipboard.changed or s.clipboard.cut_changed) {
            const cut_changed = s.clipboard.cut_changed;
            s.clipboard.changed = false;
            s.clipboard.cut_changed = false;
            s.clipboard_ui.dataChanged();
            if (cut_changed) for (&s.outputs) |*o| if (o.used) if (o.desktop) |d| d.surface.invalidate();
        }
        if (s.kimpanel.changed) {
            s.kimpanel.changed = false;
            s.ime.sync();
        }
        if (s.comp.focus_changed) {
            s.comp.focus_changed = false;
            s.ime_switch.focusChanged(s.comp.focus_class.slice());
        }
        if (s.kimpanel.im_changed) {
            s.kimpanel.im_changed = false;
            s.ime_switch.imChanged();
            s.invalidateBars();
            if (s.popup.openPage() == .ime) {
                if (s.popup.surface) |ps| ps.invalidate();
            }
        }
        var i: usize = 0;
        while (i < s.surfaces.items.len) : (i += 1) s.surfaces.items[i].afterEvents();
        s.ime.afterFrame();
        for (&s.outputs) |*o| if (o.used) if (o.dock) |d| dock_mod.syncInput(d);
    }

    /// The session bus: notification server and tray (services/notify_bus.zig,
    /// services/tray.zig). Without a bus the shell runs without them.
    fn startBus(s: *Shell) void {
        const address = proc.env("DBUS_SESSION_BUS_ADDRESS", "");
        s.bus.open(address) catch |err| {
            std.debug.print(
                "calico-shell: no session bus ({s}): no notification server, no tray\n",
                .{@errorName(err)},
            );
            return;
        };
        if (s.options.notifications) s.notify.start(&s.bus, &s.notes, s.options.replace_notifications);
        s.tray.start(s.gpa, &s.bus, &s.loop);
        s.traymenu.connect(&s.bus);
        _ = s.kimpanel.setOverlayEnabled(s.resolveOverlayEnabled());
        s.kimpanel.start(&s.bus);
    }

    pub fn checkImeOverlayPrereqs(s: *const Shell) ime_prereq.Report {
        const drv: comp_mod.DriverId = @as(comp_mod.DriverId, s.comp.driver);
        return ime_prereq.check(drv, "", s.kimpanel.fcitx_online, null);
    }

    pub fn resolveOverlayEnabled(s: *const Shell) bool {
        if (s.config.current.ime.overlay) |explicit| return explicit;
        return !ime_prereq.isKimpanelDisabled(null);
    }

    pub fn syncImeOverlay(s: *Shell) void {
        if (s.kimpanel.setOverlayEnabled(s.resolveOverlayEnabled())) {
            s.ime.sync();
        }
    }

    pub fn invalidateBars(s: *Shell) void {
        for (&s.outputs) |*o| if (o.used) {
            if (o.bar) |b| b.surface.invalidate();
            if (o.dock) |d| @import("surfaces/dock_capsule.zig").changed(d);
        };
    }

    pub fn invalidateDocks(s: *Shell) void {
        for (&s.outputs) |*o| if (o.used) if (o.dock) |d| d.surface.invalidate();
    }

    fn bars(s: *Shell) BarIterator {
        return .{ .shell = s };
    }

    pub fn focusedOutput(s: *Shell) ?*Output {
        for (s.comp.snapshot.monitors) |m| if (m.focused) {
            for (&s.outputs) |*o| if (o.used and o.bar != null and std.mem.eql(u8, o.nameText(), m.name)) return o;
        };
        for (&s.outputs) |*o| if (o.used and o.bar != null) return o;
        return null;
    }

    pub fn setTiling(s: *Shell, tiled: bool) void {
        s.setLayoutMode(if (tiled) .tile else .float, true);
    }

    pub fn setLayoutMode(s: *Shell, mode: config.LayoutMode, save_cfg: bool) void {
        s.layout_mode = mode;
        s.tiled = mode != .float;
        s.config.current.tiling.mode = mode;
        s.comp.call(.setLayoutMode, .{ mode, s.config.current.hyprland });
        if (save_cfg) {
            var lit: [24]u8 = undefined;
            const quoted = std.fmt.bufPrint(&lit, "\"{s}\"", .{@tagName(mode)}) catch "\"tile\"";
            _ = s.config.save("tiling", "mode", quoted);
            s.config.syncHyprLua();
        }
        s.invalidateBars();
        if (s.popup.openPage() == .tiling) if (s.popup.surface) |p| p.invalidate();
    }

    pub fn activePalette(s: *const Shell) ?palette.Palette {
        return if (s.dynamic_palette.valid) s.dynamic_palette else null;
    }

    pub fn dynamicAccent(s: *const Shell) ?u24 {
        return if (s.dynamic_palette.valid) s.dynamic_palette.accent else null;
    }

    pub fn dynamicTint(s: *const Shell) ?u24 {
        return if (s.dynamic_palette.valid) s.dynamic_palette.tint else null;
    }

    pub fn applyWallpaperPalette(s: *Shell, pal: palette.Palette) void {
        if (!pal.valid) return;
        s.dynamic_palette = pal;
        wallpaper.saveCachedPalette(s.gpa, pal);
        const ap = s.config.current.appearance;
        const dyn = ap.theme == .auto or ap.theme == .glass or ap.theme == .liquid;
        if (!dyn and !ap.wallpaper_colors) return;
        theme.applyAppearance(ap, s.activePalette());
        gtk_themes.sync(&ap);
        for (s.surfaces.items) |sf| sf.invalidate();
        if (s.config.current.hyprland.border_preset == .accent) s.config.syncHyprLua();
    }

    pub fn workspaceMode(s: *const Shell, ws_id: i64) config.LayoutMode {
        if (ws_id >= 1 and ws_id <= 16) {
            return s.ws_modes[@intCast(ws_id - 1)] orelse s.layout_mode;
        }
        return s.layout_mode;
    }

    pub fn setWorkspaceMode(s: *Shell, ws_id: i64, mode: ?config.LayoutMode, save_cfg: bool) void {
        if (ws_id < 1 or ws_id > 16) return;
        s.ws_modes[@intCast(ws_id - 1)] = mode;
        s.config.current.tiling.ws_modes[@intCast(ws_id - 1)] = mode;
        const cfg = s.config.current.hyprland;
        s.comp.call(.setWorkspaceLayout, .{ ws_id, mode orelse s.layout_mode, cfg });
        if (save_cfg) {
            var raw: [256]u8 = undefined;
            var lit: [272]u8 = undefined;
            const val = config.formatWsModes(&raw, s.ws_modes);
            const quoted = std.fmt.bufPrint(&lit, "\"{s}\"", .{val}) catch "\"\"";
            _ = s.config.save("tiling", "workspace_modes", quoted);
            s.config.syncHyprLua();
        }
        s.invalidateBars();
        if (s.popup.openPage() == .tiling) if (s.popup.surface) |p| p.invalidate();
    }

    pub fn toggleDockPin(s: *Shell, desktop_id: []const u8) void {
        if (desktop_id.len == 0) return;
        var pins = s.config.current.pins();
        var found: ?usize = null;
        for (0..pins.n) |i| if (std.mem.eql(u8, pins.get(i), desktop_id)) {
            found = i;
            break;
        };
        if (found) |idx| {
            pins.remove(idx);
        } else {
            _ = pins.add(desktop_id);
        }
        s.config.current.dock.pins = pins;
        var tmp: std.heap.ArenaAllocator = .init(s.gpa);
        defer tmp.deinit();
        if (config.stringArray(tmp.allocator(), &pins)) |lit| {
            _ = s.config.save("dock", "pins", lit);
        } else |_| {}
        s.invalidateDocks();
    }

    pub fn lockNow(s: *Shell) void {
        _ = s.lock.lockNow();
    }

    /// The launcher button of the bar and the library button of the dock.
    pub fn openLibrary(s: *Shell, output: *Output) void {
        s.launcher.toggle(output);
    }

    fn outputForClient(s: *Shell, mon_id: i64) ?*Output {
        for (s.comp.snapshot.monitors) |m| if (m.id == mon_id) {
            for (&s.outputs) |*o| if (o.used and std.mem.eql(u8, o.nameText(), m.name)) return o;
        };
        return s.focusedOutput();
    }

    fn windowLocalRect(
        s: *const Shell, o: *const Output, cl: comp_mod.Client,
    ) @import("ui/ui.zig").Rect {
        const sz = o.logicalSize(s);
        const mon = s.comp.snapshot.monitor(o.nameText());
        const mx: f32 = if (mon) |m| @floatFromInt(m.x) else 0;
        const my: f32 = if (mon) |m| @floatFromInt(m.y) else 0;
        const w: f32 = @floatFromInt(@max(64, cl.size[0]));
        const h: f32 = @floatFromInt(@max(64, cl.size[1]));
        const x = std.math.clamp(@as(f32, @floatFromInt(cl.at[0])) - mx, 0, @max(0, sz[0] - 64));
        const y = std.math.clamp(@as(f32, @floatFromInt(cl.at[1])) - my, 0, @max(0, sz[1] - 64));
        return .{ .x = x, .y = y, .w = @min(w, sz[0]), .h = @min(h, sz[1]) };
    }

    fn genieTargetRect(s: *Shell, o: *Output, cl: comp_mod.Client) @import("ui/ui.zig").Rect {
        if (s.config.current.hyprland.genie_target == .bar) {
            if (o.bar) |b| return b.iconRectForWindow(cl);
        }
        if (o.dock) |d| {
            d.revealForGenie(700);
            return d.iconRectForWindow(cl);
        }
        if (o.bar) |b| return b.iconRectForWindow(cl);
        const sz = o.logicalSize(s);
        return .{ .x = (sz[0] - 52) / 2, .y = sz[1] - 60, .w = 52, .h = 52 };
    }

    /// Minimize the given window (or active window if empty), playing the Genie
    /// funnel into the Dock or Bar when [hyprland] genie_effect is enabled.
    pub fn minimizeWindow(s: *Shell, address: []const u8) void {
        if (s.comp.available) s.comp.call(.refresh, .{});
        const snap = s.comp.snapshot;
        const target = if (address.len > 0) blk: {
            for (snap.clients) |cl| if (std.mem.eql(u8, cl.address, address)) break :blk cl;
            break :blk null;
        } else snap.activeClient();
        const cl = target orelse return;
        if (!cl.mapped or cl.minimized()) return;
        const o = s.outputForClient(cl.monitor) orelse {
            s.comp.call(.setMinimized, .{ cl.address, true, 0 });
            return;
        };
        const win = s.windowLocalRect(o, cl);
        const icon = s.genieTargetRect(o, cl);
        s.genie.start(.minimize, o, cl.address, 0, win, icon);
    }

    /// Restore a minimized window to the active workspace
    /// of `output`, playing the reverse Genie unfurl when enabled.
    pub fn restoreWindow(s: *Shell, address: []const u8, output: *Output) void {
        if (s.comp.available) s.comp.call(.refresh, .{});
        const snap = s.comp.snapshot;
        const ws_id: i64 = if (snap.monitor(output.nameText())) |m| m.activeWorkspace.id else 1;
        for (snap.clients) |cl| if (std.mem.eql(u8, cl.address, address)) {
            const win = s.windowLocalRect(output, cl);
            const icon = s.genieTargetRect(output, cl);
            s.genie.start(.restore, output, cl.address, ws_id, win, icon);
            return;
        };
        s.comp.call(.setMinimized, .{ address, false, ws_id });
    }

    /// Called after every drawn frame.
    pub fn frameDrawn(s: *Shell, case: trace_mod.Case) void {
        if (case == .start) memory.trimHeap();
        const now = loop_mod.nowNs();
        if (case != .tick) s.last_interaction_ns = now;
        s.trimPages(now);
    }

    /// Libraries that decode icons (SVG, PNG). Their pages go after a decode.
    const decoder_libs = [_][]const u8{
        "libplutovg", "libplutosvg", "libpng16", "libz.so", "libm.so",
    };

    /// Give pages back after a frame. Pages of new text (fonts, HarfBuzz,
    /// FreeType) go at once. Code and heap pages go at most once per
    /// code_trim_ns, so a long animation does not keep its first pages.
    fn trimPages(s: *Shell, now: u64) void {
        if (s.text.touched) {
            s.text.touched = false;
            s.text.releasePages();
            _ = memory.trimCodeOf(&.{ "libharfbuzz", "libfreetype" });
        }
        if (s.icons.decoded) {
            s.icons.decoded = false;
            _ = memory.trimCodeOf(&decoder_libs);
        }
        if (now -| s.last_code_trim_ns >= code_trim_ns) {
            s.last_code_trim_ns = now;
            _ = memory.trimCode();
            memory.trimHeap();
        }
        s.trim_us_max = @max(s.trim_us_max, (loop_mod.nowNs() -| now) / 1000);
    }

    pub fn surfaceShown(s: *Shell, sf: *Surface) void {
        s.context_menu.surfaceShown(sf);
        s.traymenu.surfaceShown(sf);
        if (s.desk) |sh| sh.menu.surfaceShown(sf);
        if (@hasDecl(ClipboardUi, "surfaceShown")) s.clipboard_ui.surfaceShown(sf);
        if (@hasDecl(Launcher, "surfaceShown")) s.launcher.surfaceShown(sf);
    }

    pub fn setCursorShape(s: *Shell, shape: u32) void {
        const d = s.cursor_device orelse return;
        if (s.pointer_enter_serial == 0 or s.cursor_shape == shape) return;
        s.cursor_shape = shape;
        c.wp_cursor_shape_device_v1_set_shape(d, s.pointer_enter_serial, shape);
    }

    /// A surface has more to draw but presented nothing: draw again soon
    /// (the loop wakes and afterEvents draws).
    pub fn redrawSoon(s: *Shell) void {
        if (!s.redraw_timer.armed) s.redraw_timer.after(8);
    }

    /// Called when a surface has no more frames to draw. The idle trim runs
    /// 30 s after the last interaction.
    pub fn frameSettled(s: *Shell) void {
        for (s.surfaces.items) |sf| if (sf.more or sf.waiting or sf.dirty) return;
        const now = loop_mod.nowNs();
        // After a burst of frames: give font pages back, then the pages
        // that trimPages gives back.
        s.text.releasePages();
        s.trimPages(now);
        const since_ms = (now -| s.last_interaction_ns) / std.time.ns_per_ms;
        if (!s.post_unlock_trim and s.last_interaction_ns != 0 and since_ms < trim_after_ms) {
            loop_mod.armAfter(s.trim_fd, trim_after_ms - since_ms);
            s.trim_armed = true;
            return;
        }
        if (!s.post_unlock_trim and s.last_trim_ns != 0) {
            const trim_ms = (now -| s.last_trim_ns) / std.time.ns_per_ms;
            if (trim_ms < trim_after_ms) {
                if (!s.trim_armed) {
                    loop_mod.armAfter(s.trim_fd, @max(1000, trim_after_ms - trim_ms));
                    s.trim_armed = true;
                }
                return;
            }
        }
        s.post_unlock_trim = false;
        loop_mod.disarm(s.trim_fd);
        s.trim_armed = false;
        s.trimNow("settled");
    }

    pub fn trimMemory(s: *Shell) void {
        s.trimNow("manual");
    }

    pub fn recordFrameNs(s: *Shell, ns: u64) void {
        const us: u32 = @intCast(@min(ns / 1000, std.math.maxInt(u32)));
        s.perf_us[s.perf_pos] = us;
        s.perf_pos +%= 1;
        s.perf_frames += 1;
        s.perf_last_us = us;
        if (us > s.perf_max_us) s.perf_max_us = us;
        if (us > 4120) s.perf_over_4120 += 1;
    }

    fn perfCommand(s: *Shell, rest: []const u8, w: *std.Io.Writer) void {
        if (std.mem.eql(u8, rest, "reset")) {
            s.perf_us = @splat(0);
            s.perf_pos = 0;
            s.perf_frames = 0;
            s.perf_last_us = 0;
            s.perf_max_us = 0;
            s.perf_over_4120 = 0;
            w.writeAll("ok\n") catch {};
            return;
        }
        const n: usize = @intCast(@min(s.perf_frames, s.perf_us.len));
        var tmp: [256]u32 = @splat(0);
        for (0..n) |i| tmp[i] = s.perf_us[i];
        std.mem.sort(u32, tmp[0..n], {}, std.sort.asc(u32));
        const p50: u32 = if (n > 0) tmp[(n - 1) * 50 / 100] else 0;
        const p95: u32 = if (n > 0) tmp[(n - 1) * 95 / 100] else 0;
        const p99: u32 = if (n > 0) tmp[(n - 1) * 99 / 100] else 0;
        w.print(
            "perf frames={d} last_us={d} p50_us={d} p95_us={d} p99_us={d} max_us={d} " ++
                "over_4120us={d} budget_us=4120 anim={s}\n",
            .{
                s.perf_frames, s.perf_last_us, p50, p95, p99, s.perf_max_us,
                s.perf_over_4120, if (config.animOn()) "on" else "off",
            },
        ) catch {};
    }

    fn trimNow(s: *Shell, why: []const u8) void {
        const before = memory.rssKib();
        s.text.trimIdle();
        for (s.surfaces.items) |sf| {
            if (sf.canvas) |cv| _ = sf.glyphs.trimExcess(cv);
        }
        s.trimGlyphs();
        // A newer zui keeps GPU blocks until the canvas trims them.
        if (shared_atlas) for (s.surfaces.items) |sf| if (sf.canvas) |cv| cv.trim();
        if (s.bus.in_pos == s.bus.in.items.len and s.bus.in.capacity > 8192) {
            s.bus.in.clearAndFree(s.gpa);
            s.bus.in_pos = 0;
        }
        if (s.bus.out_pos == s.bus.out.items.len and s.bus.out.capacity > 8192) {
            s.bus.out.clearAndFree(s.gpa);
            s.bus.out_pos = 0;
        }
        for (&s.procs.jobs) |*j| {
            if (!j.used and j.output.capacity > 0) j.output.clearAndFree(s.gpa);
        }
        const r = memory.trim();
        s.last_trim_ns = loop_mod.nowNs();
        s.cold = true;
        var buffer: [160]u8 = undefined;
        const note = std.fmt.bufPrint(&buffer, "after={s} mappings={d} released_kib={d} rss_before_kib={d} rss_after_kib={d}", .{
            why, r.mappings, r.released_kib, before, memory.rssKib(),
        }) catch "";
        s.trace.event(loop_mod.nowNs(), "trim", note);
    }

    /// A surface is being destroyed: drop the input references to it.
    pub fn forget(s: *Shell, sf: *Surface) void {
        if (s.pointer_surface == sf) s.pointer_surface = null;
        if (s.pointer_wl == sf.surface) s.pointer_wl = null;
        if (s.keyboard_surface == sf) {
            s.keyboard_surface = null;
            s.repeat.stop();
        }
    }

    pub fn barClosed(s: *Shell, b: *Bar) void {
        s.popup.forgetOutput(b.output);
        s.ws_hover.forgetOutput(b.output);
        s.preview.forgetOutput(b.output);
        s.traymenu.forgetOutput(b.output);
        for (&s.outputs) |*o| if (o.bar == b) {
            o.bar = null;
        };
        b.destroy();
    }

    pub fn dockClosed(s: *Shell, d: *Dock) void {
        for (&s.outputs) |*o| if (o.dock == d) {
            o.dock = null;
        };
        d.destroy();
    }

    pub fn excluded(s: *const Shell, o: *const Output) bool {
        var parts = std.mem.tokenizeScalar(u8, s.options.exclude, ',');
        while (parts.next()) |part| {
            if (std.mem.indexOf(u8, o.descriptionText(), part) != null) return true;
            if (std.mem.eql(u8, o.nameText(), part)) return true;
        }
        return false;
    }

    fn outputReady(s: *Shell, o: *Output) void {
        s.lock.outputReady(o);
        if (s.excluded(o)) return;
        if (o.bar == null and s.config.current.bar.enabled) {
            o.bar = Bar.create(s, o) catch |err| blk: {
                std.debug.print(
                    "calico-shell: no bar for {s}: {s}\n",
                    .{ o.nameText(), @errorName(err) },
                );
                break :blk null;
            };
        }
        if (o.dock == null and s.options.dock and s.config.current.dock.enabled) o.dock = Dock.create(s, o) catch null;
        if (o.desktop == null and s.options.desktop) o.desktop = desktop_mod.Desktop.create(s, o) catch |err| blk: {
            std.debug.print(
                "calico-shell: no desktop for {s}: {s}\n",
                .{ o.nameText(), @errorName(err) },
            );
            break :blk null;
        };
        if (s.config.current.advanced.guide_on_start and !s.guide.startup_shown) {
            s.guide.startup_shown = true;
            s.guide.open(o);
        }
    }

    fn command(s: *Shell, line: []const u8, conn: i32) void {
        const eql = std.mem.eql;
        var buffer: [control.max_reply_bytes]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buffer);
        const req = ctl.reply.parseRequest(line);
        const cmd = req.text;
        var words = std.mem.tokenizeScalar(u8, cmd, ' ');
        const verb = words.next() orelse "";
        const rest = std.mem.trim(u8, cmd[@min(cmd.len, verb.len)..], " ");
        const cfg = s.config.current;
        const ok = "ok\n";
        if (ctl.before(s, verb, rest, &w)) {
            // The command table rejected the command, or ctl served it.
        } else if (eql(u8, verb, "quit")) {
            s.running = false;
            w.writeAll(ok) catch {};
        } else if (eql(u8, verb, "anim")) {
            if (rest.len == 0 or eql(u8, rest, "test")) {
                s.trace.event(loop_mod.nowNs(), "anim", "");
                var it = s.bars();
                while (it.next()) |b| b.startAnimation();
                w.writeAll(ok) catch {};
            } else if (eql(u8, rest, "state")) {
                w.print("anim enabled={} reduce_motion={} active={}\n", .{
                    config.animations, config.reduce_motion, config.animOn(),
                }) catch {};
            } else if (eql(u8, rest, "on") or eql(u8, rest, "off") or eql(u8, rest, "toggle")) {
                const an = s.toggleKey("appearance", "animations", config.animations, rest);
                config.animations = an;
                w.writeAll(ok) catch {};
            } else errW(&w, "unknown anim command");
        } else if (eql(u8, verb, "tick")) {
            s.clock_offset_s += 60;
            s.trace.event(loop_mod.nowNs(), "tick", "forced");
            var it = s.bars();
            while (it.next()) |b| b.tick();
            w.writeAll(ok) catch {};
        } else if (eql(u8, verb, "trim")) {
            if (shared_atlas) for (s.surfaces.items) |sf| if (sf.canvas) |cv| cv.trim();
            const r = memory.trim();
            w.print("trim mappings={d} released_kib={d} rss_kib={d}\n", .{
                r.mappings, r.released_kib, memory.rssKib(),
            }) catch {};
        } else if (eql(u8, verb, "state") or eql(u8, verb, "status")) {
            w.print("trim max_us={d}\n", .{s.trim_us_max}) catch {};
            s.trim_us_max = 0;
            if (shared_atlas) for (s.surfaces.items) |sf| if (sf.canvas) |cv| {
                const m = cv.memory();
                w.print("zui {s} swapchain={d} images={d} canvas={d} pictures={d} glyphs={d} " ++
                    "paths={d} chunks={d} layers={d} records={d} staging={d} taps={d}\n", .{
                    sf.config.namespace, m.swapchain >> 10, m.images, m.canvas >> 10,
                    m.pictures >> 10, m.glyphs >> 10, m.paths >> 10, m.chunks,
                    m.layers >> 10, m.records >> 10, m.staging >> 10, m.taps >> 10,
                }) catch {};
            };
            var it = s.bars();
            while (it.next()) |b| {
                const sf = b.surface;
                w.print(
                    "bar {d} output={s} size={d}x{d} scale={d:.3} canvas={} " ++
                        "pill={d:.1},{d:.1},{d:.1},{d:.1} hover={}\n",
                    .{
                        sf.index, b.output.nameText(), sf.width, sf.height, sf.scale,
                        sf.canvas != null, b.pill.x, b.pill.y, b.pill.w, b.pill.h, b.hover,
                    },
                ) catch break;
                for (b.anchors, 0..) |a, i| if (a.w > 0)
                    w.print("item {d} {d:.1},{d:.1},{d:.1},{d:.1}\n", .{ i, a.x, a.y, a.w, a.h }) catch {};
            }
            for (&s.outputs) |*o| if (o.used) if (o.dock) |d| w.print(
                "dock output={s} rect={d:.1},{d:.1},{d:.1},{d:.1} items={d}\n",
                .{ o.nameText(), d.rect.x, d.rect.y, d.rect.w, d.rect.h, d.item_n },
            ) catch {};
            for (s.comp.snapshot.monitors) |m| w.print(
                "monitor {s} focused={} active={d}\n", .{ m.name, m.focused, m.activeWorkspace.id },
            ) catch {};
            w.print("popup page={s} rect={d:.1}x{d:.1}\n", .{
                @tagName(s.popup.openPage()), s.popup.size[0], s.popup.size[1],
            }) catch {};
            if (s.popup.openPage() == .center) s.popup.center.describe(&w);
            w.print(
                "surfaces={d} notes={d} toasts={d} apps={d} " ++
                    "hyprland={} workspaces={d} clients={d} driver={t} caps={any}\n",
                .{
                    s.surfaces.items.len, s.notes.items.items.len, s.notes.toasts(),
                    s.apps.list.items.len, s.comp.available, s.comp.snapshot.workspaces.len,
                    s.comp.snapshot.clients.len, s.comp.driver, comp_mod.caps(s.comp.driver),
                },
            ) catch {};
            for (&s.outputs) |*o| if (o.used and o.bar == null)
                w.print("output {s} no bar ({s})\n", .{ o.nameText(), o.descriptionText() }) catch {};
        } else if (eql(u8, verb, "bar")) {
            const sub = words.next() orelse "state";
            const arg = words.next() orelse "";
            if (eql(u8, sub, "state")) {
                w.print("bar enabled={} position={s} height={d}\n", .{
                    cfg.bar.enabled, @tagName(cfg.bar.position), cfg.bar.height,
                }) catch {};
            } else if (eql(u8, sub, "show") or eql(u8, sub, "hide") or eql(u8, sub, "toggle")) {
                _ = s.toggleKey("bar", "enabled", cfg.bar.enabled, sub);
                w.writeAll(ok) catch {};
            } else if (eql(u8, sub, "position") and
                std.meta.stringToEnum(config.BarPosition, arg) != null)
            {
                s.quoteKey("bar", "position", arg);
                w.writeAll(ok) catch {};
            } else if (eql(u8, sub, "height")) {
                const hv = std.fmt.parseInt(u16, arg, 10) catch 0;
                if (hv >= 24 and hv <= 64) {
                    s.config.setKey("bar", "height", arg);
                    w.writeAll(ok) catch {};
                } else errW(&w, "invalid bar height");
            } else errW(&w, "unknown bar command");
        } else if (eql(u8, verb, "dock")) {
            const sub = words.next() orelse "state";
            const arg = words.next() orelse "";
            if (eql(u8, sub, "state")) {
                w.print("dock enabled={} position={s} autohide={s} style={s} icon_size={d} " ++
                    "pins={d}\n", .{
                    cfg.dock.enabled, @tagName(cfg.dock.position),
                    @tagName(cfg.dock.hideMode(bar_dock.active(s))),
                    @tagName(cfg.dock.style), cfg.dock.icon_size, cfg.pins().n,
                }) catch {};
            } else if (eql(u8, sub, "show") or eql(u8, sub, "hide") or eql(u8, sub, "toggle")) {
                _ = s.toggleKey("dock", "enabled", cfg.dock.enabled, sub);
                w.writeAll(ok) catch {};
            } else if (eql(u8, sub, "autohide") and
                std.meta.stringToEnum(config.Autohide, arg) != null)
            {
                s.quoteKey("dock", "autohide", arg);
                w.writeAll(ok) catch {};
            } else if ((eql(u8, sub, "pin") or eql(u8, sub, "unpin")) and arg.len > 0) {
                var pins = cfg.pins();
                if (eql(u8, sub, "pin")) _ = pins.add(arg) else for (0..pins.n) |pi|
                    if (eql(u8, pins.get(pi), arg)) {
                        pins.remove(pi);
                        break;
                    };
                var tmp: std.heap.ArenaAllocator = .init(s.gpa);
                defer tmp.deinit();
                if (config.stringArray(tmp.allocator(), &pins)) |lit|
                    s.config.setKey("dock", "pins", lit)
                else |_| {}
                w.writeAll(ok) catch {};
            } else errW(&w, "unknown dock command");
        } else if (eql(u8, verb, "widgets")) {
            const sub = words.next() orelse "state";
            const arg = words.next() orelse "";
            var wl = cfg.widgetList();
            if (eql(u8, sub, "state")) {
                w.print("widgets enabled={} count={d}\n", .{ cfg.widgets.enabled, wl.n }) catch {};
                for (wl.slice(), 0..) |it, wi| w.print("{d} {s} {d},{d} {d}x{d}\n", .{
                    wi, @tagName(it.kind), it.x, it.y, it.w, it.h,
                }) catch {};
            } else if (eql(u8, sub, "toggle") or eql(u8, sub, "on") or eql(u8, sub, "off")) {
                _ = s.toggleKey("widgets", "enabled", cfg.widgets.enabled, sub);
                w.writeAll(ok) catch {};
            } else if (eql(u8, sub, "add") or eql(u8, sub, "remove") or eql(u8, sub, "move")) {
                var good = false;
                if (eql(u8, sub, "add")) {
                    if (std.meta.stringToEnum(config.WidgetKind, arg)) |k|
                        good = wl.add(.{ .kind = k });
                } else if (std.fmt.parseInt(usize, arg, 10) catch wl.n < wl.n) {
                    const idx = std.fmt.parseInt(usize, arg, 10) catch 0;
                    if (eql(u8, sub, "remove")) wl.remove(idx) else {
                        wl.items[idx].x = std.fmt.parseInt(
                            i16, words.next() orelse "", 10,
                        ) catch wl.items[idx].x;
                        wl.items[idx].y = std.fmt.parseInt(
                            i16, words.next() orelse "", 10,
                        ) catch wl.items[idx].y;
                    }
                    good = true;
                }
                if (!good) errW(&w, "invalid widgets args") else {
                    var tmp: std.heap.ArenaAllocator = .init(s.gpa);
                    defer tmp.deinit();
                    if (config.widgetArrayLiteral(tmp.allocator(), &wl)) |lit|
                        s.config.setKey("widgets", "items", lit)
                    else |_| {}
                    w.writeAll(ok) catch {};
                }
            } else errW(&w, "unknown widgets command");
        } else if (eql(u8, verb, "center")) {
            const sub = words.next() orelse "toggle";
            const arg = words.next() orelse "";
            const is_open = s.popup.openPage() == .center;
            if (eql(u8, sub, "state")) {
                w.print("center open={}\n", .{is_open}) catch {};
                if (is_open) s.popup.center.describe(&w);
            } else if (eql(u8, sub, "close") or (eql(u8, sub, "toggle") and is_open)) {
                if (is_open) s.popup.close();
                w.writeAll(ok) catch {};
            } else if (eql(u8, sub, "open") or eql(u8, sub, "toggle")) {
                if (s.focusedOutput()) |o| if (o.bar) |b| s.popup.open(.center, b);
                w.writeAll(ok) catch {};
            } else if (eql(u8, sub, "tab")) {
                const Tab = @TypeOf(s.popup.center.start_tab);
                if (std.meta.stringToEnum(Tab, arg)) |t| {
                    s.popup.center.start_tab = t;
                    if (s.popup.center.app) |ap| ap.tab = t;
                    if (!is_open) {
                        if (s.focusedOutput()) |o| if (o.bar) |b| s.popup.open(.center, b);
                    } else if (s.popup.surface) |sf| sf.invalidate();
                    w.writeAll(ok) catch {};
                } else errW(&w, "unknown center tab");
            } else errW(&w, "unknown center command");
        } else if (eql(u8, verb, "tray")) {
            s.tray.describe(&w);
            var it = s.bars();
            while (it.next()) |b| traybar.describe(b, &w);
        } else if (eql(u8, verb, "notify") or eql(u8, verb, "notifications")) {
            const sub = if (eql(u8, verb, "notify")) "send" else (words.next() orelse "state");
            if (eql(u8, sub, "state")) {
                w.print("notifications count={d} toasts={d} dnd={}\n", .{
                    s.notes.items.items.len, s.notes.toasts(), s.notes.dnd,
                }) catch {};
            } else if (eql(u8, sub, "list")) {
                for (s.notes.items.items) |n|
                    w.print("{d}\t{s}\t{s}\n", .{ n.id, n.app, n.summary }) catch {};
            } else if (eql(u8, sub, "send")) {
                const raw_pl = if (eql(u8, verb, "notify")) rest else words.rest();
                const pl = std.mem.trim(u8, raw_pl, " ");
                var parts = std.mem.splitScalar(u8, pl, '|');
                const sum = parts.next() orelse "";
                const body = parts.next() orelse "";
                const app = parts.next() orelse "calico-shell";
                const id = s.notes.add(.{ .app = app, .summary = sum, .body = body },
                    loop_mod.realtimeS(), loop_mod.nowNs()) catch 0;
                w.print("{d}\n", .{id}) catch {};
            } else if (eql(u8, sub, "dismiss") or eql(u8, sub, "clear") or eql(u8, sub, "dnd")) {
                if (eql(u8, sub, "clear")) {
                    s.notes.clear();
                } else if (eql(u8, sub, "dnd")) {
                    const da = words.next() orelse "toggle";
                    _ = s.toggleKey("notifications", "dnd", s.notes.dnd, da);
                } else if (std.fmt.parseInt(u32, words.next() orelse "", 10) catch 0 > 0) {
                    s.notes.remove(std.fmt.parseInt(u32, rest[8..], 10) catch 0, .dismissed);
                }
                w.writeAll(ok) catch {};
            } else errW(&w, "unknown notifications command");
        } else if (eql(u8, verb, "popup")) {
            const sub = words.next() orelse "state";
            const arg = words.next() orelse "";
            if (eql(u8, sub, "state")) {
                w.print("popup page={s} size={d:.0}x{d:.0}\n", .{
                    @tagName(s.popup.openPage()), s.popup.size[0], s.popup.size[1],
                }) catch {};
            } else if (eql(u8, sub, "close") or eql(u8, sub, "none")) {
                s.popup.close();
                w.writeAll(ok) catch {};
            } else if (eql(u8, sub, "launcher") or eql(u8, arg, "launcher")) {
                s.launcher.open(null);
                w.writeAll(ok) catch {};
            } else {
                const tog = eql(u8, sub, "toggle");
                const pn = if (tog or eql(u8, sub, "open")) arg else sub;
                if (std.meta.stringToEnum(popup_mod.Page, pn)) |page| {
                    if (page == .none) {
                        s.popup.close();
                    } else if (s.focusedOutput()) |o| if (o.bar) |b| {
                        if (tog) s.popup.toggle(page, b) else s.popup.open(page, b);
                    };
                    w.writeAll(ok) catch {};
                } else errW(&w, "unknown popup page");
            }
        } else if (eql(u8, verb, "osd")) {
            const sub = words.next() orelse "state";
            const v_opt = if (words.next()) |vs| std.fmt.parseFloat(f32, vs) catch null else null;
            if (eql(u8, sub, "state")) {
                w.print("osd visible={} kind={s} value={d:.2}\n", .{
                    !s.osd.hidden and s.osd.surface != null, @tagName(s.osd.kind), s.osd.value,
                }) catch {};
            } else if (eql(u8, sub, "hide") or eql(u8, sub, "volume") or
                eql(u8, sub, "brightness"))
            {
                if (eql(u8, sub, "hide")) s.osd.hideNow() else if (eql(u8, sub, "volume")) {
                    if (v_opt) |v| s.audio.set(std.math.clamp(v, 0, 1.5));
                    s.osd.showVolume();
                } else s.osd.showBrightness(std.math.clamp(v_opt orelse 0.5, 0, 1));
                w.writeAll(ok) catch {};
            } else errW(&w, "unknown osd command");
        } else if (eql(u8, verb, "volume") or eql(u8, verb, "audio")) {
            const sub = words.next() orelse "state";
            if (eql(u8, sub, "state")) {
                w.print("audio known={} volume={d:.2} muted={} mic={d:.2} mic_muted={} " ++
                    "sinks={d} sources={d}\n", .{
                    s.audio.known, s.audio.volume, s.audio.muted, s.audio.mic_volume,
                    s.audio.mic_muted, s.audio.sink_n, s.audio.source_n,
                }) catch {};
            } else if (eql(u8, sub, "up") or eql(u8, sub, "down") or eql(u8, sub, "mute")) {
                if (eql(u8, sub, "up")) s.audio.step(0.05) else if (eql(u8, sub, "down"))
                    s.audio.step(-0.05)
                else
                    s.audio.toggleMute();
                s.osd.showVolume();
                w.writeAll(ok) catch {};
            } else if (eql(u8, sub, "mic-mute")) {
                s.audio.toggleMicMute();
                w.writeAll(ok) catch {};
            } else if (eql(u8, sub, "volume")) {
                const raw = std.fmt.parseFloat(f32, words.next() orelse "") catch -1;
                if (raw >= 0) {
                    s.audio.set(if (raw > 1.5) raw / 100.0 else raw);
                    s.osd.showVolume();
                    w.writeAll(ok) catch {};
                } else errW(&w, "invalid volume");
            } else errW(&w, "unknown audio command");
        } else if (eql(u8, verb, "media")) {
            const sub = words.next() orelse "state";
            if (eql(u8, sub, "state")) {
                w.print("media present={} playing={} player={s} title={s}\n", .{
                    s.media.present(), s.media.playing(), s.media.playerText(), s.media.title(),
                }) catch {};
            } else if (eql(u8, sub, "play-pause") or eql(u8, sub, "next") or
                eql(u8, sub, "prev") or eql(u8, sub, "previous"))
            {
                s.media.control(if (eql(u8, sub, "prev")) "previous" else sub);
                w.writeAll(ok) catch {};
            } else errW(&w, "unknown media command");
        } else if (eql(u8, verb, "net")) {
            const sub = words.next() orelse "state";
            if (eql(u8, sub, "state")) {
                w.print("net wifi={} kind={s} connected={} connection={s} aps={d}\n", .{
                    s.net.wifi_enabled, @tagName(s.net.kind), s.net.kind != .none,
                    s.net.connection.slice(), s.net.ap_n,
                }) catch {};
            } else if (eql(u8, sub, "wifi")) {
                const a2 = words.next() orelse "toggle";
                const nx = if (eql(u8, a2, "on")) true else if (eql(u8, a2, "off"))
                    false
                else
                    !s.net.wifi_enabled;
                s.net.setWifi(nx);
                w.writeAll(ok) catch {};
            } else if (eql(u8, sub, "rescan") or eql(u8, sub, "disconnect")) {
                if (eql(u8, sub, "rescan")) s.net.rescan() else s.net.disconnect();
                w.writeAll(ok) catch {};
            } else errW(&w, "unknown net command");
        } else if (eql(u8, verb, "launcher") or eql(u8, verb, "library")) {
            s.launcher.command(rest, &w);
        } else if (eql(u8, verb, "lock")) {
            if (s.lock.command(rest, conn, &w)) return;
        } else if (eql(u8, verb, "wallpaper") or eql(u8, verb, "desktop")) {
            desktop_mod.command(s, verb, rest, &w);
        } else if (eql(u8, verb, "switcher")) {
            s.switcher.command(rest, &w);
        } else if (eql(u8, verb, "preview")) {
            s.preview.describe(&w);
        } else if (eql(u8, verb, "clipboard")) {
            s.clipboard_ui.command(rest, &w);
        } else if (eql(u8, verb, "edit")) {
            s.edit_mode.command(rest, &w);
        } else if (eql(u8, verb, "guide")) {
            s.guide.command(rest, &w);
        } else if (eql(u8, verb, "plugins")) {
            s.plugins.command(rest, &w);
        } else if (eql(u8, verb, "iconset")) {
            s.iconsetCommand(rest, &w);
        } else if (eql(u8, verb, "perf")) {
            s.perfCommand(rest, &w);
        } else if (eql(u8, verb, "power")) {
            s.power.command(rest, &w);
        } else if (eql(u8, verb, "ime")) {
            s.ime.command(rest, &w);
        } else if (eql(u8, verb, "minimize")) {
            if (eql(u8, rest, "state")) s.genie.describe(&w) else {
                s.minimizeWindow(rest);
                w.writeAll(ok) catch {};
            }
        } else if (eql(u8, verb, "restore")) {
            if (s.focusedOutput()) |o| s.restoreWindow(rest, o);
            w.writeAll(ok) catch {};
        } else if (eql(u8, verb, "config") or eql(u8, verb, "report")) {
            s.config.command(verb, rest, &w);
        } else if (eql(u8, verb, "log")) {
            log_mod.command(&s.config, rest, &w);
        } else if (eql(u8, verb, "focus")) {
            s.focusCommand(rest, &w);
        } else if (eql(u8, verb, "tiling")) {
            if (eql(u8, rest, "state")) {
                w.print("tiling mode={s} gaps_in={d}\n", .{
                    @tagName(s.layout_mode), cfg.hyprland.gaps_in,
                }) catch {};
            } else {
                const dm = if (s.layout_mode == .float) config.LayoutMode.tile else .float;
                s.setLayoutMode(std.meta.stringToEnum(config.LayoutMode, rest) orelse dm, true);
                w.writeAll(ok) catch {};
            }
        } else if (!ctl.after(s, verb, rest, &w)) {
            w.print("unknown command: {s}\n", .{cmd}) catch {};
        }
        ctl.send(conn, req, verb, w.buffered());
    }

    fn toggleKey(s: *Shell, sec: []const u8, k: []const u8, cur: bool, arg: []const u8) bool {
        const next = if (std.mem.eql(u8, arg, "on") or std.mem.eql(u8, arg, "show"))
            true
        else if (std.mem.eql(u8, arg, "off") or std.mem.eql(u8, arg, "hide"))
            false
        else
            !cur;
        s.config.setKey(sec, k, if (next) "true" else "false");
        return next;
    }

    /// The "focus" verb: read or set the focus switches of [hyprland].
    /// Hyprland has no focus delay option, so only "focus delay 0" is valid.
    fn focusCommand(s: *Shell, rest: []const u8, w: *std.Io.Writer) void {
        const eql = std.mem.eql;
        const h = s.config.current.hyprland;
        var it = std.mem.tokenizeScalar(u8, rest, ' ');
        const sub = it.next() orelse "state";
        const arg = it.next() orelse "toggle";
        if (eql(u8, sub, "state")) {
            w.print("focus cursor_follows={} follows_cursor={} follow_mouse={d} delay_ms=0\n", .{
                h.cursor_follows_focus, h.follow_mouse == 1, h.follow_mouse,
            }) catch {};
            return;
        }
        if (eql(u8, sub, "delay")) {
            if (eql(u8, arg, "0")) return w.writeAll("ok\n") catch {};
            return errW(w, "Hyprland has no focus delay; only 0 (instant) is valid");
        }
        if (!eql(u8, arg, "on") and !eql(u8, arg, "off") and !eql(u8, arg, "toggle"))
            return errW(w, "use on, off or toggle");
        if (eql(u8, sub, "cursor-follows")) {
            _ = s.toggleKey("hyprland", "cursor_follows_focus", h.cursor_follows_focus, arg);
        } else if (eql(u8, sub, "follows-cursor")) {
            const next = if (eql(u8, arg, "toggle")) h.follow_mouse != 1 else eql(u8, arg, "on");
            s.config.setKey("hyprland", "follow_mouse", if (next) "1" else "0");
        } else return w.print("unknown focus command: {s}\n", .{rest}) catch {};
        w.writeAll("ok\n") catch {};
    }

    fn quoteKey(s: *Shell, sec: []const u8, k: []const u8, val: []const u8) void {
        var qb: [96]u8 = undefined;
        const q = std.fmt.bufPrint(&qb, "\"{s}\"", .{val}) catch return;
        s.config.setKey(sec, k, q);
    }

    fn iconsetCommand(s: *Shell, rest: []const u8, w: *std.Io.Writer) void {
        const eql = std.mem.eql;
        var it = std.mem.tokenizeScalar(u8, rest, ' ');
        const sub = it.next() orelse "list";
        if (eql(u8, sub, "list")) {
            const cur = s.config.current.desktop.icon_set.slice();
            const sets = desktop_icons.listIconSets(null);
            w.print("active={s}\n", .{if (cur.len > 0) cur else "none"}) catch {};
            for (0..sets.n) |i| w.print("{s}\n", .{sets.nameAt(i)}) catch {};
            return;
        }
        if (eql(u8, sub, "add")) {
            const nm = it.next() orelse return errW(w, "missing name");
            const src = it.rest();
            const ok = desktop_icons.addIconSet(null, nm, if (src.len > 0) src else null);
            w.writeAll(if (ok) "ok\n" else "error: add iconset failed\n") catch {};
        } else if (eql(u8, sub, "remove")) {
            const nm = it.next() orelse return errW(w, "missing name");
            if (!desktop_icons.removeIconSet(null, nm))
                return errW(w, "remove iconset failed");
            if (eql(u8, s.config.current.desktop.icon_set.slice(), nm))
                s.config.setKey("desktop", "icon_set", "\"\"");
            w.writeAll("ok\n") catch {};
        } else if (eql(u8, sub, "use")) {
            const nm = it.next() orelse "none";
            if (eql(u8, nm, "none") or eql(u8, nm, "default")) {
                s.config.setKey("desktop", "icon_set", "\"\"");
            } else s.quoteKey("desktop", "icon_set", nm);
            w.writeAll("ok\n") catch {};
        } else w.print("unknown iconset command: {s}\n", .{rest}) catch {};
    }
};

fn errW(w: *std.Io.Writer, msg: []const u8) void {
    w.print("error: {s}\n", .{msg}) catch {};
}

const BarIterator = struct {
    shell: *Shell,
    i: usize = 0,
    fn next(it: *BarIterator) ?*Bar {
        while (it.i < it.shell.outputs.len) {
            const o = &it.shell.outputs[it.i];
            it.i += 1;
            if (o.used) if (o.bar) |b| return b;
        }
        return null;
    }
};

fn shellOf(context: ?*anyopaque) *Shell {
    return @ptrCast(@alignCast(context.?));
}

fn onWayland(_: *anyopaque, _: u32) void {}

fn onCaptureReady(context: *anyopaque) void {
    const s = shellOf(context);
    s.switcher.notifyCaptured();
    s.genie.notifyCaptured();
    s.preview.notifyCaptured();
}

fn onPortalDone(ctx: *anyopaque, kind: portal_mod.Kind, path: ?[]const u8) void {
    const s = shellOf(ctx);
    const picked = path orelse return;
    if (kind == .app_icon and picked.len > 0) s.launcher.applyPickedIcon(picked);
}

fn onRedraw(_: *anyopaque) void {}

fn onClock(context: *anyopaque, _: u32) void {
    const s = shellOf(context);
    if (loop_mod.drain(s.clock_fd) == null) loop_mod.armMinutes(s.clock_fd, loop_mod.realtimeS());
    s.trace.event(loop_mod.nowNs(), "tick", "minute");
    var it = s.bars();
    while (it.next()) |b| b.tick();
    s.lock.tick();
    if (s.config.current.widgets.enabled and !s.config.current.widgets.clock_seconds) {
        if (s.desk) |sh| if (sh.primary) |d| d.tick();
    }
    if (s.popup.openPage() == .center) if (s.popup.surface) |p| p.invalidate();
}

fn onTrim(context: *anyopaque, _: u32) void {
    const s = shellOf(context);
    _ = loop_mod.drain(s.trim_fd);
    s.trim_armed = false;
    if (s.post_unlock_trim) {
        s.post_unlock_trim = false;
        s.trimNow("post-unlock");
        return;
    }
    for (s.surfaces.items) |sf| if (sf.more or sf.waiting) return;
    const since_ms = (loop_mod.nowNs() - s.last_interaction_ns) / std.time.ns_per_ms;
    if (since_ms < trim_after_ms) {
        loop_mod.armAfter(s.trim_fd, trim_after_ms - since_ms);
        s.trim_armed = true;
        return;
    }
    s.trimNow("timer");
}

fn onIconReady(context: *anyopaque) void {
    const s = shellOf(context);
    const cv = s.icons.job_canvas orelse {
        s.icons.resetJob(false);
        return;
    };
    var found = false;
    for (s.surfaces.items) |sf| {
        if (sf.canvas == cv) {
            sf.invalidate();
            found = true;
        } else if (sf.retry) {
            sf.invalidate();
        }
    }
    if (!found) s.icons.resetJob(false);
}

fn onSignal(context: *anyopaque, _: u32) void {
    const s = shellOf(context);
    var info: linux.signalfd_siginfo = undefined;
    _ = linux.read(s.signal_fd, std.mem.asBytes(&info), @sizeOf(linux.signalfd_siginfo));
    s.running = false;
}

fn onExit(context: *anyopaque, _: u32) void {
    shellOf(context).running = false;
}

fn onControl(context: *anyopaque, _: u32) void {
    const s = shellOf(context);
    var buffer: [control.max_cmd_bytes]u8 = undefined;
    const got = control.accept(s.control_fd, &buffer) orelse return;
    s.command(got.command, got.conn);
}

fn global(data: ?*anyopaque, registry: ?*c.struct_wl_registry, name: u32, interface: [*c]const u8, version: u32) callconv(.c) void {
    const s: *Shell = @ptrCast(@alignCast(data.?));
    const id = std.mem.span(interface);
    const eql = std.mem.eql;
    if (eql(u8, id, "wl_compositor")) {
        s.compositor = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_compositor_interface, @min(version, 4)));
    } else if (eql(u8, id, "zwlr_layer_shell_v1")) {
        s.layer_shell = @ptrCast(c.wl_registry_bind(registry, name, &c.zwlr_layer_shell_v1_interface, @min(version, 4)));
    } else if (eql(u8, id, "zwp_linux_dmabuf_v1") and shared_atlas and version >= 3) {
        const iface = &c.zwp_linux_dmabuf_v1_interface;
        s.dmabuf = @ptrCast(c.wl_registry_bind(registry, name, iface, 3));
        _ = c.zwp_linux_dmabuf_v1_add_listener(s.dmabuf, &dmabuf_listener, s);
    } else if (eql(u8, id, "wp_viewporter")) {
        s.viewporter = @ptrCast(c.wl_registry_bind(registry, name, &c.wp_viewporter_interface, 1));
    } else if (eql(u8, id, "wp_fractional_scale_manager_v1")) {
        s.fractions = @ptrCast(c.wl_registry_bind(registry, name, &c.wp_fractional_scale_manager_v1_interface, 1));
    } else if (eql(u8, id, "wp_cursor_shape_manager_v1")) {
        s.cursor_shapes = @ptrCast(c.wl_registry_bind(registry, name, &c.wp_cursor_shape_manager_v1_interface, 1));
    } else if (eql(u8, id, "ext_background_effect_manager_v1")) {
        const iface = &c.ext_background_effect_manager_v1_interface;
        s.bg_effects = @ptrCast(c.wl_registry_bind(registry, name, iface, 1));
        _ = c.ext_background_effect_manager_v1_add_listener(s.bg_effects, &bg_listener, null);
    } else if (comp_mod.built.hyprland and eql(u8, id, "hyprland_focus_grab_manager_v1")) {
        s.focus_grab = @ptrCast(c.wl_registry_bind(registry, name, &c.hyprland_focus_grab_manager_v1_interface, 1));
    } else if (eql(u8, id, "wp_presentation")) {
        s.presentation = @ptrCast(c.wl_registry_bind(registry, name, &c.wp_presentation_interface, 1));
        _ = c.wp_presentation_add_listener(s.presentation, &presentation_listener, s);
    } else if (eql(u8, id, "wl_seat") and s.seat == null) {
        s.seat = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_seat_interface, @min(version, 5)));
        _ = c.wl_seat_add_listener(s.seat, &seat_listener, s);
    } else if (s.capture.bind(registry, name, id)) {
        // wl_shm, hyprland_toplevel_export_manager_v1 (window thumbnails)
    } else if (s.textinput.bind(registry, name, id)) {
        // zwp_text_input_manager_v3 (input method in text fields)
    } else if (s.clipboard.bind(registry, name, id, version)) {
        // zwlr_data_control_manager_v1 (clipboard history and file copy/paste)
    } else if (s.lock.bind(registry, name, id)) {
        // ext_session_lock_manager_v1, ext_idle_notifier_v1, zwlr_output_power_manager_v1
    } else if (eql(u8, id, "wl_output") and version >= 4) {
        for (&s.outputs) |*o| if (!o.used) {
            o.* = .{ .shell = s, .global = name, .used = true };
            o.proxy = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_output_interface, 4));
            _ = c.wl_output_add_listener(o.proxy, &output_listener, o);
            break;
        };
    }
}

fn globalRemove(data: ?*anyopaque, _: ?*c.struct_wl_registry, name: u32) callconv(.c) void {
    const s: *Shell = @ptrCast(@alignCast(data.?));
    for (&s.outputs) |*o| if (o.used and o.global == name) {
        surface_mod.FocusGrab.forgetOutput(s, o);
        s.popup.forgetOutput(o); s.ws_hover.forgetOutput(o); s.switcher.forgetOutput(o);
        s.preview.forgetOutput(o);
        s.launcher.forgetOutput(o); s.clipboard_ui.forgetOutput(o); s.genie.forgetOutput(o);
        s.edit_mode.forgetOutput(o); s.guide.forgetOutput(o); s.context_menu.forgetOutput(o);
        s.floats.forget(o);
        s.ime.forgetOutput(o); s.power.forgetOutput(o);
        if (o.bar) |b| s.barClosed(b);
        if (o.dock) |d| s.dockClosed(d);
        s.lock.outputGone(o);
        if (o.desktop) |d| d.destroy();
        c.wl_output_release(o.proxy);
        o.* = .{};
    };
}
const registry_listener: c.struct_wl_registry_listener = .{ .global = global, .global_remove = globalRemove };

fn clockId(data: ?*anyopaque, _: ?*c.struct_wp_presentation, id: u32) callconv(.c) void {
    const s: *Shell = @ptrCast(@alignCast(data.?));
    s.presentation_clock = id;
}
const presentation_listener: c.struct_wp_presentation_listener = .{ .clock_id = clockId };
fn bgCaps(
    _: ?*anyopaque,
    _: ?*c.struct_ext_background_effect_manager_v1,
    _: u32,
) callconv(.c) void {}
const bg_listener: c.struct_ext_background_effect_manager_v1_listener = .{
    .capabilities = bgCaps,
};

fn outputOf(data: ?*anyopaque) *Output {
    return @ptrCast(@alignCast(data.?));
}
fn copyInto(dest: []u8, len: *usize, value: [*c]const u8) void {
    const v = std.mem.span(value);
    len.* = @min(v.len, dest.len);
    @memcpy(dest[0..len.*], v[0..len.*]);
}
fn outputName(data: ?*anyopaque, _: ?*c.struct_wl_output, name: [*c]const u8) callconv(.c) void {
    const o = outputOf(data);
    copyInto(&o.name, &o.name_len, name);
}
fn outputDescription(data: ?*anyopaque, _: ?*c.struct_wl_output, value: [*c]const u8) callconv(.c) void {
    const o = outputOf(data);
    copyInto(&o.description, &o.description_len, value);
}
fn outputScale(data: ?*anyopaque, _: ?*c.struct_wl_output, factor: i32) callconv(.c) void {
    outputOf(data).scale = factor;
}
fn outputDone(data: ?*anyopaque, _: ?*c.struct_wl_output) callconv(.c) void {
    const o = outputOf(data);
    o.shell.outputReady(o);
}
fn outputGeometry(_: ?*anyopaque, _: ?*c.struct_wl_output, _: i32, _: i32, _: i32, _: i32, _: i32, _: [*c]const u8, _: [*c]const u8, _: i32) callconv(.c) void {}
fn outputMode(_: ?*anyopaque, _: ?*c.struct_wl_output, _: u32, _: i32, _: i32, _: i32) callconv(.c) void {}
const output_listener: c.struct_wl_output_listener = .{
    .geometry = outputGeometry,
    .mode = outputMode,
    .done = outputDone,
    .scale = outputScale,
    .name = outputName,
    .description = outputDescription,
};

fn capabilities(data: ?*anyopaque, seat: ?*c.struct_wl_seat, caps: u32) callconv(.c) void {
    const s: *Shell = @ptrCast(@alignCast(data.?));
    const has_pointer = caps & @as(u32, @intCast(c.WL_SEAT_CAPABILITY_POINTER)) != 0;
    const has_keyboard = caps & @as(u32, @intCast(c.WL_SEAT_CAPABILITY_KEYBOARD)) != 0;
    if (has_pointer and s.pointer == null) {
        s.pointer = c.wl_seat_get_pointer(seat);
        _ = c.wl_pointer_add_listener(s.pointer, &pointer_listener, s);
        if (s.cursor_shapes) |m| s.cursor_device = c.wp_cursor_shape_manager_v1_get_pointer(m, s.pointer);
    } else if (!has_pointer and s.pointer != null) {
        if (s.cursor_device) |d| c.wp_cursor_shape_device_v1_destroy(d);
        s.cursor_device = null;
        if (c.wl_pointer_get_version(s.pointer) >= 3) c.wl_pointer_release(s.pointer) else c.wl_pointer_destroy(s.pointer);
        s.pointer = null;
        if (s.pointer_surface) |sf| sf.pointerLeave();
        s.pointer_surface = null;
        s.pointer_wl = null;
    }
    if (has_keyboard and s.keyboard == null) {
        s.keyboard = c.wl_seat_get_keyboard(seat);
        _ = c.wl_keyboard_add_listener(s.keyboard, &keyboard_listener, s);
    } else if (!has_keyboard and s.keyboard != null) {
        if (c.wl_keyboard_get_version(s.keyboard) >= 3) c.wl_keyboard_release(s.keyboard) else c.wl_keyboard_destroy(s.keyboard);
        s.keyboard = null;
        s.keyboard_surface = null;
    }
}
fn seatName(_: ?*anyopaque, _: ?*c.struct_wl_seat, _: [*c]const u8) callconv(.c) void {}
const seat_listener: c.struct_wl_seat_listener = .{ .capabilities = capabilities, .name = seatName };

fn findSurface(s: *Shell, wl: ?*c.struct_wl_surface) ?*Surface {
    for (s.surfaces.items) |sf| if (sf.surface == wl) return sf;
    return null;
}

const Pointer = ?*c.struct_wl_pointer;
fn fixed(v: c.wl_fixed_t) f32 {
    return @floatCast(c.wl_fixed_to_double(v));
}
fn enter(
    data: ?*anyopaque,
    _: Pointer,
    serial: u32,
    surface: ?*c.struct_wl_surface,
    x: c.wl_fixed_t,
    y: c.wl_fixed_t,
) callconv(.c) void {
    const s = shellOf(data);
    s.pointer_enter_serial = serial;
    s.cursor_shape = 0;
    s.setCursorShape(c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
    s.pointer_wl = surface;
    s.pointer_surface = findSurface(s, surface);
    if (s.pointer_surface) |sf| sf.pointerMotion(.{ fixed(x), fixed(y) }, loop_mod.nowNs());
}
fn leave(data: ?*anyopaque, _: Pointer, _: u32, _: ?*c.struct_wl_surface) callconv(.c) void {
    const s = shellOf(data);
    if (s.pointer_surface) |sf| sf.pointerLeave();
    s.pointer_surface = null;
    s.pointer_wl = null;
}
fn motion(data: ?*anyopaque, _: Pointer, _: u32, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    const s = shellOf(data);
    if (s.pointer_surface) |sf| sf.pointerMotion(.{ fixed(x), fixed(y) }, loop_mod.nowNs());
}
fn button(data: ?*anyopaque, _: Pointer, _: u32, _: u32, b: u32, state: u32) callconv(.c) void {
    const s = shellOf(data);
    const press = state == c.WL_POINTER_BUTTON_STATE_PRESSED;
    if (press) if (s.pointer_wl) |wl| surface_mod.FocusGrab.outside(s, wl, true);
    if (s.pointer_surface) |sf| sf.pointerButton(b, press);
}
fn axis(data: ?*anyopaque, _: Pointer, _: u32, which: u32, value: c.wl_fixed_t) callconv(.c) void {
    const s = shellOf(data);
    if (which != c.WL_POINTER_AXIS_VERTICAL_SCROLL) return;
    if (s.switcher.axis(s.pointer_surface, fixed(value))) return;
    if (s.popup.centerAxis(s.pointer_surface, fixed(value))) return;
    s.scroll_acc += fixed(value);
    const sf = s.pointer_surface orelse return;
    while (@abs(s.scroll_acc) >= 10) {
        const step: f32 = if (s.scroll_acc > 0) 1 else -1;
        s.scroll_acc -= step * 10;
        sf.pointerScroll(step);
    }
}
fn pointerFrame(data: ?*anyopaque, _: Pointer) callconv(.c) void {
    shellOf(data).switcher.axisFrame();
}
fn axisSource(data: ?*anyopaque, _: Pointer, source: u32) callconv(.c) void {
    shellOf(data).switcher.axisSource(source);
}
fn axisStop(data: ?*anyopaque, _: Pointer, _: u32, _: u32) callconv(.c) void {
    shellOf(data).scroll_acc = 0;
    shellOf(data).switcher.axisStop();
}
fn axisDiscrete(data: ?*anyopaque, _: Pointer, which: u32, steps: i32) callconv(.c) void {
    const s = shellOf(data);
    if (which == c.WL_POINTER_AXIS_VERTICAL_SCROLL)
        _ = s.switcher.axisDiscrete(s.pointer_surface, steps);
}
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
    const s = shellOf(data);
    defer _ = linux.close(fd);
    if (format != c.WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) return;
    const addr = linux.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
    if (linux.errno(addr) != .SUCCESS) return;
    defer _ = linux.munmap(@ptrFromInt(addr), size);
    const text: [*c]const u8 = @ptrFromInt(addr);
    const km = c.xkb_keymap_new_from_string(
        s.xkb, text, c.XKB_KEYMAP_FORMAT_TEXT_V1, c.XKB_KEYMAP_COMPILE_NO_FLAGS,
    ) orelse return;
    if (s.xkb_state) |st| c.xkb_state_unref(st);
    if (s.keymap) |k| c.xkb_keymap_unref(k);
    s.keymap = km;
    s.xkb_state = c.xkb_state_new(km);
}
fn keyEnter(
    data: ?*anyopaque,
    _: Keyboard,
    _: u32,
    surface: ?*c.struct_wl_surface,
    _: ?*c.struct_wl_array,
) callconv(.c) void {
    const s = shellOf(data);
    s.repeat.stop();
    s.keyboard_surface = findSurface(s, surface);
    if (s.keyboard_surface) |sf| sf.view.event(sf.view.context, sf, .{ .focus = true });
}
fn keyLeave(data: ?*anyopaque, _: Keyboard, _: u32, wl: ?*c.struct_wl_surface) callconv(.c) void {
    const s = shellOf(data);
    s.repeat.stop();
    if (s.keyboard_surface) |sf| sf.view.event(sf.view.context, sf, .{ .focus = false });
    s.keyboard_surface = null;
    surface_mod.FocusGrab.outside(s, wl, false);
}
fn key(data: ?*anyopaque, _: Keyboard, _: u32, _: u32, code: u32, state: u32) callconv(.c) void {
    const s = shellOf(data);
    if (state == c.WL_KEYBOARD_KEY_STATE_RELEASED) return s.repeat.release(code);
    if (state != c.WL_KEYBOARD_KEY_STATE_PRESSED) return;
    const repeats = if (s.keymap) |km| c.xkb_keymap_key_repeats(km, code + 8) != 0 else false;
    if (sendKey(s, code)) s.repeat.press(code, repeats) else s.repeat.stop();
}
/// Send one key (a press or a repeat) to the surface with the keyboard.
fn sendKey(s: *Shell, code: u32) bool {
    const st = s.xkb_state orelse return false;
    const sym = c.xkb_state_key_get_one_sym(st, code + 8);
    // During the popup focus grab Hyprland gives the keyboard to a bar
    // surface: keys go to the open popup (not while locked).
    const popup_sf = if (!s.lock.active() and s.popup.openPage() != .none) s.popup.surface else null;
    const sf = popup_sf orelse s.keyboard_surface orelse return false;
    var text: [16]u8 = undefined;
    const n = c.xkb_state_key_get_utf8(st, code + 8, &text, text.len);
    const len: usize = if (n > 0) @intCast(@min(n, 15)) else 0;
    const eff = c.XKB_STATE_MODS_EFFECTIVE;
    const ctrl = c.xkb_state_mod_name_is_active(st, c.XKB_MOD_NAME_CTRL, eff) > 0;
    const shift = c.xkb_state_mod_name_is_active(st, c.XKB_MOD_NAME_SHIFT, eff) > 0;
    sf.key(sym, text[0..len], ctrl, shift);
    return true;
}
fn onRepeat(context: *anyopaque, code: u32) void {
    const s = shellOf(context);
    if (!sendKey(s, code)) s.repeat.stop();
}
fn modifiers(
    data: ?*anyopaque,
    _: Keyboard,
    _: u32,
    depressed: u32,
    latched: u32,
    locked: u32,
    group: u32,
) callconv(.c) void {
    const s = shellOf(data);
    if (s.xkb_state) |st| _ = c.xkb_state_update_mask(st, depressed, latched, locked, 0, 0, group);
    s.lock.modifiers();
    s.switcher.modifiers();
}
fn repeatInfo(data: ?*anyopaque, _: Keyboard, rate: i32, delay: i32) callconv(.c) void {
    shellOf(data).repeat.info(rate, delay);
}
const keyboard_listener: c.struct_wl_keyboard_listener = .{
    .keymap = keymap,
    .enter = keyEnter,
    .leave = keyLeave,
    .key = key,
    .modifiers = modifiers,
    .repeat_info = repeatInfo,
};

fn dmabufFormat(_: ?*anyopaque, _: ?*c.struct_zwp_linux_dmabuf_v1, _: u32) callconv(.c) void {}

fn dmabufModifier(
    data: ?*anyopaque,
    _: ?*c.struct_zwp_linux_dmabuf_v1,
    format: u32,
    high: u32,
    low: u32,
) callconv(.c) void {
    const s: *Shell = @ptrCast(@alignCast(data.?));
    if (format != argb8888 or s.modifier_n == s.modifiers.len) return;
    const modifier = @as(u64, high) << 32 | low;
    if (std.mem.findScalar(u64, s.modifiers[0..s.modifier_n], modifier) != null) return;
    s.modifiers[s.modifier_n] = modifier;
    s.modifier_n += 1;
}

const dmabuf_listener: c.struct_zwp_linux_dmabuf_v1_listener = .{
    .format = dmabufFormat,
    .modifier = dmabufModifier,
};
