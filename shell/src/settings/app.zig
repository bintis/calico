// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The settings program (design 2.9, D8): "calico-shell settings [--page PAGE]"
//! opens one window (app_id com.calico.Settings, title "Calico Settings" in English, 960 × 700,
//! resizable) in its own process. Every shell.toml edit applies live through
//! inotify; Center edits write calico-center/config.toml (live inotify reload);
//! Hyprland & Display edits auto-generate ~/.config/calico-shell/hyprland.lua
//! and evaluate live via Hyprland's Lua socket (NEVER hyprctl reload).
const std = @import("std");
const linux = std.os.linux;
const zui = @import("zui");
const theme = @import("../theme.zig");
const clock = @import("../core/clock.zig");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const control = @import("../core/control.zig");
const files = @import("../core/files.zig");
const images = @import("../core/images.zig");
const comp_api = @import("../compositor/api.zig");
const loop_mod = @import("../core/loop.zig");
const timer_mod = @import("../core/timer.zig");
const watch_mod = @import("../core/watch.zig");
const memory = @import("../core/memory.zig");
const proc = @import("../core/proc.zig");
const report = @import("../core/report.zig");
const ui_mod = @import("../ui/ui.zig");
const vlist = @import("../ui/vlist.zig");
const apps_mod = @import("../services/apps.zig");
const Icons = @import("../services/appicons.zig").Icons;
const audio_mod = @import("../services/audio.zig");
const net_mod = @import("../services/net.zig");
const wallpaper_mod = @import("../services/wallpaper.zig");
const kimpanel_mod = @import("../services/kimpanel.zig");
const fcitx_themes = @import("../services/fcitx_themes.zig");
const portal_mod = @import("../services/portal.zig");
const plugins_mod = @import("../services/plugins.zig");
const pages_plugins = @import("pages_plugins.zig");
const pages_ws = @import("pages_ws.zig");
const shape_board = @import("shape_board.zig");
const pages_widgets = @import("pages_widgets.zig");
const wopt = @import("../surfaces/widgets/options.zig");
const desktop_icons = @import("../surfaces/desktop_icons.zig");
const center_settings = @import("../center/settings.zig");
const window_mod = @import("window.zig");
const model_mod = @import("model.zig");
const widgets = @import("widgets.zig");
const color_picker = @import("color_picker.zig");
const pages_sys = @import("pages_sys.zig");
const pages_ime = @import("pages_ime.zig");
const pages_display = @import("pages_display.zig");
const pages_shell = @import("pages_shell.zig");
const caps_gate = @import("caps_gate.zig");
const pages_keys = caps_gate.keys;
const pages_cmds = @import("pages_cmds.zig");
const pages_launcher = @import("pages_launcher.zig");
const pages_advanced = @import("pages_advanced.zig");
const sidebar_mod = @import("sidebar.zig");
const search_mod = @import("search.zig");
const app_controls = @import("app_controls.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Window = window_mod.Window;
const Model = model_mod.Model;
const Page = model_mod.Page;
const Form = widgets.Form;
const Field = pages_sys.Field;
const Slider = pages_sys.Slider;

pub const version = "0.1.0";
const side_w: f32 = sidebar_mod.width;
const header_h: f32 = 44;
const margin: f32 = 36;
const refresh_ms: u64 = 2000;

/// Controls with one hit id each (0x200 + value).
pub const Control = enum(u8) {
    glass_opacity,
    wallpaper_colors,
    profile_open_github,
    animations,
    reduce_motion,
    switcher_reflections,
    switcher_hover_lift,
    switcher_morph,
    bar_enabled,
    bar_height,
    bar_show_desktop,
    bar_reset_items,
    capsule_music,
    capsule_window,
    capsule_weather,
    capsule_clock,
    clock_seconds,
    clock_date,
    clock_24h,
    dock_enabled,
    dock_magnify,
    dock_size,
    pins_add,
    pins_reset,
    desktop_icons,
    desktop_dynamic,
    widgets_reset,
    enter_edit_mode,
    disp_rescan,
    disp_enable,
    disp_mirror_prev,
    disp_mirror_next,
    disp_res_prev,
    disp_res_next,
    disp_rate_prev,
    disp_rate_next,
    disp_sdr_bright,
    disp_sdr_sat,
    disp_apply,
    disp_reset,
    power_hold_slider,
    dnd,
    trim,
    open_file,
    center_gpu_prev,
    center_gpu_next,
    center_mpd_toggle,
    center_add_dir,
    hypr_preserve_split,
    hypr_scroll_single,
    hypr_snap,
    hypr_blur,
    hypr_shadow,
    hypr_anim,
    hypr_genie,
    hypr_hymission,
    hypr_open_displays,
    hypr_mouse_nat,
    hypr_tp_nat,
    hypr_apply,
    hypr_hook,
    hypr_open,
    hypr_cursor_follows,
    native_blur,
    slider_gaps_in,
    slider_gaps_out,
    slider_rounding,
    slider_blur_size,
    slider_glass_rim,
    slider_glass_tint,
    slider_vibrancy,
    slider_noise,
    slider_shadow_range,
    slider_opacity,
    slider_sens,
    audio_out_slider,
    audio_out_mute,
    audio_osd,
    audio_in_slider,
    audio_in_mute,
    audio_refresh,
    net_wifi,
    net_scan,
    net_disconnect,
    net_pw_connect,
    net_pw_cancel,
    net_pw_eye,
    icon_set_add,
    plugins_reload,
    plugins_scaffold,
    plugins_open_dir,
    plugins_install,
    ime_slim,
    pick_wall_dir,
    pick_video_file,
    pick_avatar_file,
    ime_toggle,
    ime_reload,
    ime_restart,
    ime_configtool,
    ime_overlay,
    ime_osd,
    sysmon_open_now,
    sysmon_usage_bars,
    res_show_gpu,
    res_show_vram,
    res_absolute,
    launcher_show_freq,
    launcher_cats_reset,
    bar_icon_override,
    pick_tray_icon_dir,
    tray_icon_dir_reset,
    bar_tray_mono,
    lock_sharp,
    dock_library,
    dock_previews,
    dock_collapse_apps,
    bar_hover_hud,
    bar_hover_expand,
    bar_ime_icon,
    adv_log_enabled,
    adv_log_trace,
    adv_log_open,
    adv_log_clear,
    adv_guide_on_start,
    adv_guide_open,
    adv_cfg_reload,
};

/// Segmented choices (hit ids 0x1000 + 16 * value + segment).
pub const Choice = enum(u8) {
    theme_mode,
    shape_style,
    ime_skin,
    ime_scale,
    cursor_size,
    font_scale,
    mon_scale,
    switcher_style,
    launcher_view,
    bar_position,
    capsule_mode,
    bar_item_launcher,
    bar_item_workspaces,
    bar_item_apps,
    bar_item_clock,
    bar_item_media,
    bar_item_tray,
    bar_item_ime,
    bar_item_tiling,
    bar_item_resources,
    bar_item_volume,
    bar_item_network,
    bar_item_notifications,
    bar_item_power,
    bar_item_show_desktop,
    dock_position,
    dock_style,
    autohide,
    desktop_size,
    desktop_sort,
    disp_transform,
    disp_bitdepth,
    disp_cm,
    disp_vrr,
    timeout,
    power_mode,
    lock_after,
    screen_off,
    center_unit,
    layout_mode,
    tile_kind,
    scroll_col,
    scroll_follow,
    border_size,
    border_preset,
    blur_variant,
    blur_passes,
    anim_speed,
    genie_target,
    follow_mouse,
    kb_repeat,
    mon_vrr,
    sysmon_opener,
    gtk_scheme,
    language,
    adv_log_level,
};

pub fn controlId(c: Control) u32 {
    return 0x200 + @as(u32, @backingInt(c));
}

pub fn fieldId(f: Field) u32 {
    return 0x300 + @as(u32, @backingInt(f));
}

pub fn choiceBase(c: Choice) u32 {
    return 0x1000 + 16 * @as(u32, @backingInt(c));
}

const id_win_drag: u32 = 0x0F0;
const id_win_min: u32 = 0x0F1;
const id_win_max: u32 = 0x0F2;
const id_win_close: u32 = 0x0F3;
const id_nav: u32 = sidebar_mod.id_nav;
pub const id_swatch: u32 = 0x400;
pub const id_custom_preset: u32 = 0x410;
pub const id_font_preset: u32 = 0x420;
pub const id_center_rm_dir: u32 = 0x440;
pub const id_center_tab: u32 = 0x460;
pub const id_icon_theme: u32 = 0x480;
/// Cursor theme chips: 0 = leave unchanged, 1.. = a.cursor_themes items.
pub const id_cursor_theme: u32 = 0xB40;
/// GTK theme chips: 0 = leave unchanged, 1.. = a.gtk_themes items.
pub const id_gtk_theme: u32 = 0xA00;
pub const id_avatar_pick: u32 = 0x4A0;
pub const id_video_pick: u32 = 0x4B0;
pub const id_capsule_row: u32 = 0x4C0;
pub const id_capsule_up: u32 = 0x4D0;
pub const id_capsule_down: u32 = 0x4E0;
/// Applet list hit ids (0x5000..0x50A0), see pages_shell.appletList.
pub const id_applet_row: u32 = 0x5000;
pub const id_sink: u32 = 0x500;
pub const id_source: u32 = 0x520;
pub const id_stream_mute: u32 = 0x540;
pub const id_stream_slider: u32 = 0x560;
pub const id_card_profile: u32 = 0x580;
pub const id_ap: u32 = 0x600;
pub const id_disp_tile: u32 = 0x700;
pub const id_disp_scale: u32 = 0x710;
pub const id_icon_set: u32 = 0x740;
pub const id_icon_set_del: u32 = 0x760;
pub const id_plugin_toggle: u32 = 0x780;
pub const id_plugin_zone: u32 = 0x7A0;
/// Plugin options: + plugin * 0x40 + option * 0x8 + segment.
pub const id_plugin_opt: u32 = 0x6000;
pub const id_plugin_open: u32 = 0x6400;
/// Delete buttons of user plugins (+ plugin index).
pub const id_plugin_del: u32 = 0x6420;
pub const id_ime_use: u32 = 0x800;
pub const id_ime_up: u32 = 0x820;
pub const id_ime_down: u32 = 0x840;
pub const id_ime_del: u32 = 0x860;
pub const id_ime_add: u32 = 0x880;
pub const id_sysmon_preset: u32 = 0x8C0;
pub const id_osd_anchor: u32 = 0x8E0;
pub const id_bar_builder: u32 = 0x5200;
pub const id_pin: u32 = 0x2000;
pub const id_ws_mode: u32 = 0x2600;
/// + index of the workspace: its name field (pages_ws.zig).
pub const id_ws_name: u32 = 0x2640;
pub const id_pick: u32 = 0x3000;

const theme_mode_choices = [_]config.ThemeMode{ .auto, .glass, .liquid, .dark, .light, .custom };
pub var gtk_scheme_labels = model_mod.textsIn(&gtk_scheme_keys, .en);
pub var theme_mode_labels = model_mod.textsIn(&theme_mode_keys, .en);
const shape_style_choices = [_]config.ShapeStyle{ .rect, .rounded, .pill };
pub var shape_style_labels = model_mod.textsIn(&shape_style_keys, .en);

const gtk_scheme_keys = [_][]const u8{
    "settings.common.no_change",
    "settings.common.follow_appearance",
    "settings.common.dark",
    "settings.common.light",
};
const theme_mode_keys = [_][]const u8{
    "settings.common.auto",
    "settings.appearance.theme_glass",
    "settings.appearance.theme_liquid",
    "settings.common.dark",
    "settings.common.light",
    "settings.appearance.theme_custom",
};
const shape_style_keys = [_][]const u8{
    "settings.common.square",
    "settings.common.rounded",
    "settings.common.pill",
};

/// The values of [appearance] language, in the order of the language row.
const language_choices = [_]config.Language{ .auto, .zh, .en };
pub const language_keys = [_][]const u8{
    "core.lang.auto",
    "core.lang.zh",
    "core.lang.en",
};

pub fn languageIndex(l: config.Language) usize {
    for (language_choices, 0..) |c, i| if (c == l) return i;
    return 0;
}

/// Writes the label variables of the settings program again after a
/// language change. Call it before each frame is drawn.
fn syncLabels() bool {
    if (!model_mod.syncLabels()) return false;
    gtk_scheme_labels = model_mod.texts(&gtk_scheme_keys);
    theme_mode_labels = model_mod.texts(&theme_mode_keys);
    shape_style_labels = model_mod.texts(&shape_style_keys);
    sysmon_presets[2].label = i18n.t("settings.app.sysmon");
    font_presets[0].label = i18n.t("settings.common.default");
    const preset_names = model_mod.texts(&custom_preset_keys);
    for (&custom_presets, preset_names) |*p, name| p.label = name;
    return true;
}

pub var sysmon_presets = [_]struct { label: []const u8, cmd: []const u8 }{
    .{ .label = "ghostty + htop", .cmd = "ghostty -e htop" },
    .{ .label = "ghostty + btop", .cmd = "ghostty -e btop" },
    .{ .label = "System Monitor", .cmd = "gnome-system-monitor" },
};

pub const CustomPreset = struct {
    label: []const u8,
    bg: u24,
    card: u24,
    text: u24,
    accent: u24,
};

const custom_preset_keys = [_][]const u8{
    "settings.appearance.preset_dracula", "settings.appearance.preset_night",
    "settings.appearance.preset_space",   "settings.appearance.preset_mocha",
    "settings.appearance.preset_aurora",  "settings.appearance.preset_sand",
};

/// The labels are in English until syncLabels() writes the current language.
pub var custom_presets = [_]CustomPreset{
    .{
        .label = "Dracula Purple",
        .bg = 0xBD93F9,
        .card = 0xDAC5FC,
        .text = 0x120D1D,
        .accent = 0x4C1D95,
    },
    .{
        .label = "Night Violet",
        .bg = 0x1E192B,
        .card = 0x2C2540,
        .text = 0xF5F2FF,
        .accent = 0xBD93F9,
    },
    .{
        .label = "Deep Space",
        .bg = 0x1B1B22,
        .card = 0x272732,
        .text = 0xF4F4F8,
        .accent = 0x63B3ED,
    },
    .{
        .label = "Mocha Night",
        .bg = 0x1E1E2E,
        .card = 0x313244,
        .text = 0xCDD6F4,
        .accent = 0xCBA6F7,
    },
    .{
        .label = "Aurora Cyan",
        .bg = 0x0E171E,
        .card = 0x182733,
        .text = 0xECF8FF,
        .accent = 0x38BDF8,
    },
    .{
        .label = "Warm Sand",
        .bg = 0xF6F2EB,
        .card = 0xFFFFFF,
        .text = 0x231F1A,
        .accent = 0xC87D4B,
    },
};

pub var font_presets = [_]struct { label: []const u8, family: []const u8 }{
    .{ .label = "Default", .family = "" },
    .{ .label = "Inter", .family = "Inter" },
    .{ .label = "Noto CJK", .family = "Noto Sans CJK SC" },
    .{ .label = "Mono", .family = "JetBrains Mono" },
};

/// Formats the catalog text of key into a fixed text (a status line).
pub fn printStatus(t: anytype, comptime key: []const u8, args: anytype) void {
    const s = i18n.print(&t.bytes, key, args);
    t.len = @intCast(s.len);
}

pub fn themeModeIndex(mode: config.ThemeMode) usize {
    for (theme_mode_choices, 0..) |m, i| if (m == mode) return i;
    return 0;
}

pub const App = struct {
    gpa: std.mem.Allocator,
    socket_path: []const u8,
    config_home: config.FixedText(256) = .{},
    /// The request address of the compositor. The driver contribution writes it.
    comp_sock: config.FixedText(128) = .{},
    loop: loop_mod.Loop,
    window: *Window = undefined,
    model: Model,
    center: pages_sys.CenterState = .{},
    ime: pages_ime.ImeState = .{},
    display: pages_display.DisplayState = .{},
    keys: pages_keys.State = .{},
    stream_tracks: [pages_sys.max_streams]Rect = @splat(.{}),
    icon_themes: model_mod.IconThemeList = .{},
    gtk_themes: model_mod.IconThemeList = .{},
    cursor_themes: model_mod.IconThemeList = .{},
    avatar_choices: model_mod.PathChoiceList = .{},
    video_choices: model_mod.PathChoiceList = .{},
    video_thumbs_tried: [12]bool = @splat(false),
    mascot_tried: bool = false,
    thumb_efd: i32 = -1,
    thumb_handler: loop_mod.Handler = undefined,
    thumb_thread: ?std.Thread = null,
    portal: portal_mod.Picker = .{},
    /// Two-step remove of a desktop widget (pages_widgets.zig).
    widget_remove: wopt.Confirm = .{},
    apps: apps_mod.Apps,
    icons: Icons,
    procs: proc.Pool = undefined,
    audio: audio_mod.Audio = undefined,
    net: net_mod.Net = undefined,
    watch: watch_mod.Watch = .{},
    refresh: timer_mod.Timer = .{},
    ipc_fd: i32 = -1,
    ipc_handler: loop_mod.Handler = undefined,
    vscroll: vlist.SmoothScroll = .{},
    vheights: vlist.HeightCache = .{},
    last_header_click_ns: u64 = 0,
    side: sidebar_mod.State = .{},
    search: search_mod.State = .{},
    picker: bool = false,
    color_picker: color_picker.PickerState = .{},
    // Sliders
    drag_slider: ?Slider = null,
    drag_val: f32 = 0,
    /// Pointer position of the last frame with the Liquid Glass light.
    light_at: ?[2]f32 = null,
    slider_tracks: [pages_sys.slider_count]Rect = @splat(.{}),
    // Per-app audio stream slider drag
    drag_stream: ?usize = null,
    drag_stream_val: f32 = 0,
    // Bar Smart Capsule drag-to-reorder
    shape_board: shape_board.State = .{},
    drag_capsule: ?usize = null,
    drag_capsule_over: ?usize = null,
    capsule_row_rects: [4]Rect = @splat(.{}),
    // The same drag moves rows of the bar applet list when drag_applets is true.
    drag_applets: bool = false,
    applet_row_rects: [model_mod.applet_row_count]Rect = @splat(.{}),
    applet_open: ?config.BarApplet = null, // applet with an open settings panel
    /// The zone of each applet before its hide button moved it to the off zone.
    applet_last_zone: [config.default_applet_order.len]?config.BarZone = @splat(null),
    // Text fields
    editing: ?Field = null,
    edit_buf: [256]u8 = @splat(0),
    edit_len: usize = 0,
    preedit_buf: [256]u8 = @splat(0),
    preedit_len: usize = 0,
    field_rects: [pages_sys.field_count]Rect = @splat(.{}),
    /// Index of the workspace of the name field in edit (pages_ws.zig).
    ws_edit: usize = 0,
    bar_target_island: u8 = 0,
    // Wi-Fi password prompt
    pw_ssid: config.FixedText(64) = .{},
    pw_show: bool = false,
    // Primary monitor snapshot & status of the compositor driver
    mon_arena: std.heap.ArenaAllocator,
    primary_mon: ?comp_api.Monitor = null,
    hypr_hooked: bool = false,
    hypr_status: config.FixedText(128) = .{},
    shell_report: ?report.Report = null,
    status: config.FixedText(128) = .{},
    icon_sets: desktop_icons.SetList = .{},
    plugins_list: [plugins_mod.max_plugins]plugins_mod.Plugin = @splat(.{}),
    plugins_n: usize = 0,
    /// A plugin install (git clone) runs.
    plugin_busy: bool = false,
    /// The result of the last plugin install or delete.
    plugin_status: config.FixedText(160) = .{},
    /// The plugin whose delete button waits for a second click.
    plugin_del_armed: ?usize = null,

    pub fn notifyPlugins(a: *App) void {
        var buf: [128]u8 = undefined;
        _ = control.send(a.socket_path, "plugins reload", &buf) catch {};
        caps_gate.update(a);
    }

    /// Send one control command to the shell and ignore the answer.
    pub fn sendShell(a: *App, cmd: []const u8) void {
        var buf: [256]u8 = undefined;
        _ = control.send(a.socket_path, cmd, &buf) catch {};
    }

    fn syncIcons(a: *App) void {
        const ap = a.model.cfg.appearance;
        a.icons.setTheme(ap.icon_theme.slice());
        if (a.window.canvas) |cv| cv.pictureTrim(0);
        a.window.invalidate();
    }

    pub fn applyThemeAndFont(a: *App) void {
        const ap = a.model.cfg.appearance;
        config.reduce_motion = ap.reduce_motion;
        config.animations = ap.animations;
        theme.applyAppearance(ap, wallpaper_mod.loadCachedPalette(a.gpa));
        theme.applyImeScale(@floatCast(a.model.cfg.ime.scale));
        a.window.options.background = theme.window_bg;
        a.window.setFont(ap.font_family, @floatCast(ap.font_scale));
        a.syncIcons();
    }

    fn refreshMonitors(a: *App) void {
        caps_gate.call("refresh", .{a});
    }

    /// Apply the configuration to the compositor now (driver contribution).
    pub fn applyCompositor(a: *App) void {
        caps_gate.call("apply", .{a});
    }

    pub fn showPage(a: *App, page: Page) void {
        if (a.editing != null) a.commitField();
        if (a.model.page == page or !caps_gate.shows(page)) return;
        a.model.page = page;
        a.vscroll.reset();
        a.side.ensureVisible(page, a.window.height);
        a.picker = false;
        a.color_picker.drag_mode = .none;
        a.drag_capsule = null;
        a.drag_capsule_over = null;
        a.drag_stream = null;
        a.display.dragging = null;
        a.status.len = 0;
        const t = pageTag(page);
        ui_mod.motion.slideIn(a.window, t, 0, 12);
        a.onPageEntered(page);
        a.window.invalidate();
    }

    fn onPageEntered(a: *App, page: Page) void {
        switch (page) {
            .appearance => {
                a.icon_themes = model_mod.scanIconThemes(a.gpa);
                a.gtk_themes = model_mod.scanGtkThemes(a.gpa);
                a.cursor_themes = model_mod.scanCursorThemes(a.gpa);
                a.avatar_choices = model_mod.scanAvatarFiles(a.gpa);
                if (a.model.cfg.appearance.theme == .custom) {
                    a.color_picker.open_appearance = true;
                }
                a.refreshMonitors();
            },
            .desktop => {
                var wtmp: std.heap.ArenaAllocator = .init(a.gpa);
                defer wtmp.deinit();
                switch (wallpaper_mod.readSource(wtmp.allocator())) {
                    .color => |rgb| {
                        a.color_picker.desktop_hex = wallpaper_mod.rgbFloatToHex(rgb);
                        a.color_picker.desktop_is_solid = true;
                    },
                    else => a.color_picker.desktop_is_solid = false,
                }
                a.video_choices = model_mod.scanVideoFiles(a.gpa);
                a.video_thumbs_tried = @splat(false);
                warmVideoThumbs(a);
                a.icon_sets = desktop_icons.listIconSets(null);
                a.plugins_n = plugins_mod.scanInto(a.gpa, &a.plugins_list);
            },
            .displays => a.display.load(
                a.gpa,
                a.comp_sock.slice(),
                &a.model.cfg.hyprland.monitors,
                true,
            ),
            .resources => a.fetchReport(),
            .plugins => a.plugins_n = plugins_mod.scanInto(a.gpa, &a.plugins_list),
            .dock, .window_rules => a.apps.load(),
            .center => a.center.load(a.gpa, a.config_home.slice()),
            .compositor => a.refreshMonitors(),
            .shortcuts => a.keys.load(a.gpa, a.config_home.slice()),
            .ime => pages_ime.open(a),
            .sound => {
                a.audio.refresh();
                a.audio.refreshMic();
                a.audio.refreshSinks();
                a.refresh.after(1200);
            },
            .network => {
                a.net.refresh();
                a.net.scan();
                a.refresh.after(1500);
            },
            else => {},
        }
    }

    pub fn fetchReport(a: *App) void {
        var buffer: [512]u8 = undefined;
        const answer = control.send(a.socket_path, "report", &buffer) catch "";
        a.shell_report = report.Report.parse(answer);
        a.refresh.after(refresh_ms);
    }

    fn scrollBy(a: *App, dy: f32) void {
        const vh = @max(1.0, @as(f32, @floatFromInt(a.window.height)) - header_h);
        if (a.vscroll.scrollBy(dy, vh)) a.window.invalidate();
    }

    pub fn startField(a: *App, f: Field) void {
        if (a.editing != null and a.editing.? != f) a.commitField();
        a.editing = f;
        a.preedit_len = 0;
        var buf: [24]u8 = undefined;
        var hbuf: [7]u8 = undefined;
        const cfg = a.model.cfg;
        const initial: []const u8 = switch (f) {
            .font_family => cfg.appearance.font_family.slice(),
            .custom_bg => config.formatHexColor(&hbuf, cfg.appearance.custom_bg),
            .custom_card => config.formatHexColor(&hbuf, cfg.appearance.custom_card),
            .custom_text => config.formatHexColor(&hbuf, cfg.appearance.custom_text),
            .custom_accent => config.formatHexColor(&hbuf, cfg.appearance.custom_accent),
            .desktop_solid_hex => config.formatHexColor(&hbuf, a.color_picker.desktop_hex),
            .profile_name => cfg.profile.display_name.slice(),
            .profile_avatar => cfg.profile.avatar_path.slice(),
            .profile_github => cfg.profile.github.slice(),
            .dynamic_path => cfg.desktop.dynamic_path.slice(),
            .script_terminal => cfg.desktop.terminal.slice(),
            .cmd_label, .cmd_command, .cmd_icon => pages_cmds.initial(a, f),
            .center_city => a.center.values.city.slice(),
            .center_mpd_host => a.center.values.mpd_host.slice(),
            .center_mpd_port => std.fmt.bufPrint(&buf, "{d}", .{a.center.values.mpd_port}) catch "6600",
            .center_music_dir => a.center.values.music_dir.slice(),
            .sysmon_cmd => cfg.resources.command.slice(),
            .launcher_page_name => pages_launcher.nameText(a),
            .launcher_app_query => pages_launcher.state.query.slice(),
            .keys_combo, .keys_action, .keys_search => pages_keys.fieldText(a, f),
            .wifi_password => a.edit_buf[0..a.edit_len],
            .ime_rule_app, .rule_text => caps_gate.rules.fieldText(a, f),
            .icon_set_name, .center_new_dir, .plugin_url => "",
            .ws_name => pages_ws.initial(a),
        };
        if (f != .wifi_password) {
            a.edit_len = @min(initial.len, a.edit_buf.len);
            @memcpy(a.edit_buf[0..a.edit_len], initial[0..a.edit_len]);
        }
        const r = a.field_rects[@backingInt(f)];
        a.window.wantTextInput(true, .{
            .x = @intFromFloat(@max(0, r.x)),
            .y = @intFromFloat(@max(0, r.y)),
            .w = @intFromFloat(@max(1, r.w)),
            .h = @intFromFloat(@max(1, r.h)),
        });
        a.window.invalidate();
    }

    fn cancelField(a: *App) void {
        a.editing = null;
        a.preedit_len = 0;
        a.window.wantTextInput(false, .{});
        a.window.invalidate();
    }

    pub fn commitField(a: *App) void {
        const f = a.editing orelse return;
        a.editing = null;
        a.preedit_len = 0;
        a.window.wantTextInput(false, .{});
        const raw = a.edit_buf[0..a.edit_len];
        const val = std.mem.trim(u8, raw, " \t");
        switch (f) {
            .font_family => {
                a.model.setString("appearance", "font_family", val);
                a.applyThemeAndFont();
            },
            .custom_bg, .custom_card, .custom_text, .custom_accent => {
                if (config.parseHexColor(val)) |hex| {
                    const tgt: color_picker.ColorTarget = switch (f) {
                        .custom_bg => .bg,
                        .custom_accent => .accent,
                        .custom_card => .card,
                        .custom_text => .text,
                        else => unreachable,
                    };
                    applyCustomColor(a, tgt, hex);
                }
            },
            .desktop_solid_hex => {
                if (config.parseHexColor(val)) |hex| applyDesktopSolidColor(a, hex);
            },
            .profile_name => a.model.setString("profile", "display_name", val),
            .profile_avatar => a.model.setString("profile", "avatar_path", val),
            .profile_github => a.model.setString("profile", "github", val),
            .dynamic_path => a.model.setString("desktop", "dynamic_path", val),
            .icon_set_name => addIconSetFromInput(a, val),
            .plugin_url => pages_plugins.installFromInput(a, val),
            .script_terminal => a.model.setString("desktop", "terminal", val),
            .ime_rule_app, .rule_text => caps_gate.rules.commitField(a, f, val),
            .cmd_label, .cmd_command, .cmd_icon => pages_cmds.commit(a, f, val),
            .center_city => {
                if (!std.mem.eql(u8, val, a.center.values.city.slice())) {
                    a.center.values.city.set(val);
                    a.center.values.place.set("");
                    a.center.values.latitude = null;
                    a.center.values.longitude = null;
                    a.center.save();
                }
            },
            .center_mpd_host, .center_mpd_port, .center_music_dir, .center_new_dir => {
                if (f == .center_mpd_host) {
                    a.center.values.mpd_host.set(if (val.len > 0) val else "127.0.0.1");
                } else if (f == .center_mpd_port) {
                    const dp = a.center.values.mpd_port;
                    a.center.values.mpd_port = std.fmt.parseInt(u16, val, 10) catch dp;
                } else if (f == .center_music_dir) {
                    a.center.values.music_dir.set(val);
                } else {
                    if (val.len > 0 and a.center.values.addDir(val)) a.center.save();
                    a.edit_len = 0;
                }
                if (f != .center_new_dir) a.center.save();
            },
            .sysmon_cmd => a.model.setString("resources", "command", val),
            .launcher_page_name => pages_launcher.rename(a, val),
            .launcher_app_query => pages_launcher.setQuery(val),
            .keys_combo, .keys_action, .keys_search => pages_keys.commitField(a, f, val),
            .ws_name => pages_ws.commit(a, val),
            .wifi_password => {
                if (a.pw_ssid.len > 0 and raw.len > 0) {
                    a.net.connectPassword(a.pw_ssid.slice(), raw);
                    a.pw_ssid.len = 0;
                    a.edit_len = 0;
                }
            },
        }
        a.window.invalidate();
    }

    fn appendEdit(a: *App, utf8: []const u8) void {
        if (utf8.len == 0) return;
        const room = a.edit_buf.len - a.edit_len;
        const n = @min(utf8.len, room);
        @memcpy(a.edit_buf[a.edit_len..][0..n], utf8[0..n]);
        a.edit_len += n;
        a.window.invalidate();
    }
};

fn pageTag(page: Page) zui.Tag {
    return ui_mod.tag("settings.page", @backingInt(page));
}

fn appOf(context: *anyopaque) *App {
    return @ptrCast(@alignCast(context));
}

/// Run the settings program until its window closes. Returns the exit code.
pub fn run(gpa: std.mem.Allocator, socket_path: []const u8, initial_page: ?[]const u8) u8 {
    const req_page = initial_page orelse blk: {
        const env_p = proc.env("CALICO_SETTINGS_PAGE", "");
        break :blk if (env_p.len > 0) env_p else null;
    };
    const guard = singleInstance(req_page) orelse {
        std.debug.print("calico-shell settings: a settings window is already open\n", .{});
        return 0;
    };
    defer _ = linux.close(guard);
    proc.reapAutomatically();
    const a = gpa.create(App) catch return 1;
    defer gpa.destroy(a);
    a.* = .{
        .gpa = gpa,
        .socket_path = socket_path,
        .loop = loop_mod.Loop.init() catch return 1,
        .model = .{ .gpa = gpa },
        .apps = apps_mod.Apps.init(gpa),
        .icons = Icons.init(gpa),
        .mon_arena = .init(gpa),
        .ipc_fd = guard,
    };
    a.procs = .{ .gpa = gpa, .loop = &a.loop };
    a.audio = .{ .pool = &a.procs };
    a.net = .{ .pool = &a.procs };
    const t_rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
    if (linux.errno(t_rc) == .SUCCESS) {
        a.thumb_efd = @intCast(t_rc);
        a.thumb_handler = .{ .context = a, .ready = onThumbWarmDone };
        a.loop.add(a.thumb_efd, linux.EPOLL.IN, &a.thumb_handler) catch {
            _ = linux.close(a.thumb_efd);
            a.thumb_efd = -1;
        };
    }
    a.portal.init(gpa, &a.loop, a, onPortalDone);
    defer {
        a.portal.deinit();
        if (a.thumb_thread) |t| t.join();
        if (a.thumb_efd >= 0) {
            a.loop.remove(a.thumb_efd);
            _ = linux.close(a.thumb_efd);
        }
        a.procs.deinit();
        a.model.deinit();
        a.apps.deinit();
        a.icons.deinit();
        a.mon_arena.deinit();
        a.vheights.deinit(gpa);
        a.keys.deinit();
        a.loop.deinit();
    }
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    const base = files.baseDir(tmp.allocator(), "XDG_CONFIG_HOME", ".config") orelse "/tmp";
    a.config_home.set(base);
    const dir = files.joinZ(tmp.allocator(), &.{ base, config.dir_name }) orelse return 1;
    a.model.path = files.joinZ(gpa, &.{ base, config.dir_name, config.file_name }) orelse return 1;
    a.model.load();

    a.plugins_n = plugins_mod.scanInto(a.gpa, &a.plugins_list);
    caps_gate.update(a);

    if (req_page) |rp| {
        a.model.page = caps_gate.page(rp) orelse .appearance;
    }
    // The window title needs a 0-terminated string. model.load() applied the language.
    const win_title: [:0]const u8 = i18n.tZ("settings.app.window_title");
    a.window = Window.create(gpa, &a.loop, .{
        .title = win_title,
        .app_id = "com.calico.Settings",
        .width = 960,
        .height = 700,
        .min_width = 760,
        .min_height = 480,
        .background = theme.window_bg,
    }, .{ .context = a, .build = build, .event = event, .after_events = afterEvents }) catch |err| {
        std.debug.print("calico-shell settings: no window: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer a.window.destroy();
    a.icons.attachLoop(&a.loop, a, onIconReady);
    a.applyThemeAndFont();
    _ = files.makePath(dir);
    a.watch.init(&a.loop, a, onFileChange) catch {};
    _ = a.watch.add(dir, linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.DELETE);
    a.watch.delay_ms = 100;
    defer a.watch.deinit();
    a.refresh.init(&a.loop, a, onRefresh) catch {};
    defer a.refresh.deinit(&a.loop);
    a.ipc_handler = .{ .context = a, .ready = onIpc };
    a.loop.add(guard, linux.EPOLL.IN, &a.ipc_handler) catch {};
    defer a.loop.remove(guard);
    a.side.ensureVisible(a.model.page, a.window.height);
    a.onPageEntered(a.model.page);
    ui_mod.motion.slideIn(a.window, pageTag(a.model.page), 0, 12);
    a.window.run();
    return 0;
}

fn settingsAddr(addr: *linux.sockaddr.un) ?u32 {
    addr.* = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    const rt = proc.env("XDG_RUNTIME_DIR", "/tmp");
    const pfx = "calico-shell-settings:";
    const name = std.fmt.bufPrint(addr.path[1..], "{s}{s}", .{ pfx, rt }) catch return null;
    return @intCast(@offsetOf(linux.sockaddr.un, "path") + 1 + name.len);
}

pub fn queryIpc(cmd: []const u8) u8 {
    var addr: linux.sockaddr.un = undefined;
    const len = settingsAddr(&addr) orelse return 1;
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return 1;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    if (linux.errno(linux.connect(fd, @ptrCast(&addr), len)) != .SUCCESS) {
        const msg = "error: settings not open\n";
        _ = linux.write(2, msg.ptr, msg.len);
        return 1;
    }
    _ = linux.write(fd, cmd.ptr, cmd.len);
    _ = linux.shutdown(fd, linux.SHUT.WR);
    var buf: [1024]u8 = undefined;
    var used: usize = 0;
    while (used < buf.len) {
        const n = linux.read(fd, buf[used..].ptr, buf.len - used);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        used += n;
    }
    const ans = buf[0..used];
    _ = linux.write(1, ans.ptr, ans.len);
    if (std.mem.startsWith(u8, ans, "ok") or std.mem.startsWith(u8, ans, "settings ")) return 0;
    return 1;
}

fn singleInstance(req_page: ?[]const u8) ?i32 {
    var addr: linux.sockaddr.un = undefined;
    const len = settingsAddr(&addr) orelse return null;
    const rc = linux.socket(
        linux.AF.UNIX,
        linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK,
        0,
    );
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    if (linux.errno(linux.bind(fd, @ptrCast(&addr), len)) != .SUCCESS) {
        if (req_page) |p| _ = queryIpc(p);
        _ = linux.close(fd);
        return null;
    }
    _ = linux.listen(fd, 4);
    return fd;
}

fn onIpc(context: *anyopaque, _: u32) void {
    const a = appOf(context);
    while (true) {
        const rc = linux.accept4(a.ipc_fd, null, null, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) break;
        const cfd: i32 = @intCast(rc);
        defer _ = linux.close(cfd);
        var buf: [128]u8 = undefined;
        const n = linux.read(cfd, &buf, buf.len);
        const cmd = if (linux.errno(n) == .SUCCESS and n > 0)
            std.mem.trim(u8, buf[0..n], " \r\n\t")
        else
            "";
        if (std.mem.eql(u8, cmd, "state")) {
            var out: [512]u8 = undefined;
            const s = std.fmt.bufPrint(
                &out,
                "settings open=true page={s} shape={s} cute={} sidebar_edit_btn=false " ++
                    "desktop_edit_btn=true icon_sets={d} plugins={d} last_frame_us={d} " ++
                    "max_frame_us={d} over_4120us={d} rss_kib={d}\n",
                .{
                    @tagName(a.model.page), @tagName(theme.shape), theme.isCute(),
                    a.icon_sets.n,          a.plugins_n,           a.window.last_frame_us,
                    a.window.max_frame_us,  a.window.over_4120,    memory.rssKib(),
                },
            ) catch "settings open=true\n";
            _ = linux.write(cfd, s.ptr, s.len);
            continue;
        }
        if (std.mem.eql(u8, cmd, "close")) {
            a.window.open = false;
            _ = linux.write(cfd, "ok\n", 3);
            continue;
        }
        const p_str = if (std.mem.startsWith(u8, cmd, "page "))
            std.mem.trim(u8, cmd[5..], " ")
        else
            cmd;
        if (p_str.len == 0) {
            _ = linux.write(cfd, "ok\n", 3);
        } else if (caps_gate.page(p_str)) |p| {
            a.showPage(p);
            _ = linux.write(cfd, "ok\n", 3);
        } else {
            const err_msg = "error: unknown page\n";
            _ = linux.write(cfd, err_msg.ptr, err_msg.len);
            continue;
        }
        caps_gate.call("focusSelf", .{a});
    }
}

fn onFileChange(context: *anyopaque) void {
    const a = appOf(context);
    a.model.load();
    a.applyThemeAndFont();
    a.window.invalidate();
}

fn afterEvents(context: *anyopaque, w: *Window) void {
    const a = appOf(context);
    if (a.audio.changed or a.net.changed) {
        a.audio.changed = false;
        a.net.changed = false;
        w.invalidate();
    }
}

fn onIconReady(context: *anyopaque) void {
    const a = appOf(context);
    if (a.window.canvas != null) a.window.invalidate() else a.icons.resetJob(false);
}

fn onRefresh(context: *anyopaque) void {
    const a = appOf(context);
    switch (a.model.page) {
        .resources => {
            const prev = a.shell_report;
            a.fetchReport();
            memory.trimHeap();
            if (!std.meta.eql(prev, a.shell_report)) a.window.invalidate();
        },
        .sound => {
            if (a.audio.changed) {
                a.audio.changed = false;
                a.window.invalidate();
            }
            a.audio.refresh();
            a.audio.refreshMic();
            a.audio.refreshSinks();
            a.refresh.after(1500);
        },
        .network => {
            if (a.net.changed) {
                a.net.changed = false;
                a.window.invalidate();
            }
            a.refresh.after(1500);
        },
        else => {},
    }
}

// --- drawing -------------------------------------------------------------------

/// True when the pointer moved far enough to move the Liquid Glass light
/// (a redraw per 3 px, not per motion event).
fn lightMoved(a: *App, at: [2]f32) bool {
    if (a.light_at) |l| {
        if (@abs(l[0] - at[0]) < 3 and @abs(l[1] - at[1]) < 3) return false;
    }
    a.light_at = at;
    return true;
}

fn build(context: *anyopaque, ui: *Ui) void {
    const a = appOf(context);
    if (syncLabels()) a.window.setTitle(i18n.tZ("settings.app.window_title"));
    if (a.audio.changed) a.audio.changed = false;
    if (a.net.changed) a.net.changed = false;
    ui.has_backdrop = theme.is_liquid;
    ui.self_backdrop = theme.is_liquid;
    ui.pointer = if (theme.is_liquid) a.window.pointer_at else null;
    if (theme.is_liquid) ui_mod.liquid.drawWindowBackdrop(ui, ui.bounds());
    ui.hit(.{ .x = 0, .y = 0, .w = ui.width, .h = header_h }, id_win_drag);
    sidebar_mod.draw(&a.side, ui, a.model.page, a.search.open);
    const area: Rect = .{
        .x = side_w,
        .y = header_h,
        .w = ui.width - side_w,
        .h = @max(1, ui.height - header_h),
    };
    const page = a.model.page;
    if (a.vscroll.step(ui.now_ns, area.h)) ui.retry = true;
    const sy = ui.snap(a.vscroll.pos);
    ui.push(0, .{ .clip = .{ .rect = area } });
    ui.push(pageTag(page), .{ .transform = .{ 1, 0, 0, 1, 0, -sy } });
    var f: Form = .{
        .ui = ui,
        .x = side_w + margin,
        .w = @max(320, ui.width - side_w - 2 * margin),
        .y = header_h + 4,
        .view_top = header_h + sy - widgets.row_h,
        .view_bot = header_h + sy + area.h + widgets.row_h,
        .vheights = &a.vheights,
    };
    f.heading(model_mod.title(page));
    if (a.model.err) |err| banner(
        &f,
        i18n.fmt(ui, "settings.app.banner_parse", .{ err.line, err.message }),
    );
    if (a.model.write_failed) banner(&f, i18n.t("settings.app.banner_write"));
    switch (page) {
        .appearance => pages_shell.appearance(a, &f),
        .bar => pages_shell.barPage(a, &f),
        .dock => pages_shell.dock(a, &f),
        .launcher => pages_shell.launcherPage(a, &f),
        .desktop => pages_shell.desktop(a, &f),
        .displays => pages_display.draw(a, &f),
        .center => pages_sys.drawCenter(a, &f),
        .compositor => pages_sys.drawCompositor(a, &f),
        .workspaces => pages_ws.draw(a, &f),
        .window_rules => caps_gate.rules.draw(a, &f),
        .shortcuts => caps_gate.call("drawShortcuts", .{ a, &f }),
        .ime => pages_ime.draw(a, &f),
        .sound => pages_sys.drawSound(a, &f),
        .network => pages_sys.drawNetwork(a, &f),
        .notifications => pages_sys.drawNotifications(a, &f),
        .lock => pages_sys.drawLockPage(a, &f),
        .resources => pages_sys.drawResources(a, &f),
        .plugins => pages_plugins.draw(a, &f),
        .advanced => pages_advanced.draw(a, &f),
        .about => pages_sys.drawAbout(a, &f),
    }
    ui.pop();
    ui.pop();
    a.vscroll.extent = @max(0, f.y - header_h + margin);
    if (a.vscroll.clamp(area.h)) ui.retry = true;
    // Liquid Glass: no scroll edge band. A tinted band read as a dark shadow on
    // translucent glass, and a progressive blur of the window's own (mostly
    // transparent) pixels came out as a milky strip. The content just clips.
    if (a.editing) |ef| {
        const er = a.field_rects[@backingInt(ef)];
        a.window.textinput.setCursor(a.window, .{
            .x = @intFromFloat(@max(0, er.x)),
            .y = @intFromFloat(@max(0, er.y)),
            .w = @intFromFloat(@max(1, er.w)),
            .h = @intFromFloat(@max(1, er.h)),
        });
    }
    windowControls(a, ui);
    const sb_r: Rect = .{
        .x = 0,
        .y = header_h,
        .w = ui.width - 3,
        .h = @max(24, ui.height - header_h),
    };
    ui.scrollbar(sb_r, a.vscroll.extent, a.vscroll.pos);
    search_mod.draw(a, ui);
}

fn windowControls(a: *const App, ui: *Ui) void {
    const s: f32 = 28;
    const gap: f32 = 6;
    const y: f32 = 8;
    const rad = theme.controlRadius(s);
    const close_r: Rect = .{ .x = ui.width - 12 - s, .y = y, .w = s, .h = s };
    const max_r: Rect = .{ .x = close_r.x - gap - s, .y = y, .w = s, .h = s };
    const min_r: Rect = .{ .x = max_r.x - gap - s, .y = y, .w = s, .h = s };

    // Minimize
    const min_hot = ui.button(id_win_min, min_r, rad) or ui.pressed == id_win_min;
    const min_col = if (min_hot) theme.text_primary else theme.text_secondary;
    ui.box(0, .{ .x = min_r.x + 9, .y = min_r.y + 13.5, .w = 10, .h = 1.5 }, 0.75, min_col);

    // Maximize / Restore
    const max_hot = ui.button(id_win_max, max_r, rad) or ui.pressed == id_win_max;
    const max_col = if (max_hot) theme.text_primary else theme.text_secondary;
    if (a.window.maximized) {
        const back: Rect = .{ .x = max_r.x + 11, .y = max_r.y + 8, .w = 8, .h = 8 };
        const front: Rect = .{ .x = max_r.x + 8.5, .y = max_r.y + 10.5, .w = 8, .h = 8 };
        ui.scene.item(0, .{ .box = .{
            .rect = back,
            .radii = @splat(1.6),
            .fill = .{ .color = theme.clear },
            .edge = .{ .color = max_col, .width = 1.4 },
        } });
        ui.scene.item(0, .{ .box = .{
            .rect = front,
            .radii = @splat(1.6),
            .fill = .{ .color = theme.window_bg },
            .edge = .{ .color = max_col, .width = 1.4 },
        } });
    } else {
        const sq: Rect = .{ .x = max_r.x + 9, .y = max_r.y + 9, .w = 10, .h = 10 };
        ui.scene.item(0, .{ .box = .{
            .rect = sq,
            .radii = @splat(1.8),
            .fill = .{ .color = theme.clear },
            .edge = .{ .color = max_col, .width = 1.5 },
        } });
    }

    // Close
    const cls_pr = ui.pressed == id_win_close;
    const cls_hov = ui.hover == id_win_close;
    const cls_bg = if (cls_pr)
        theme.alpha(theme.destructive, 0.92)
    else if (cls_hov)
        theme.destructive
    else
        theme.clear;
    ui.box(id_win_close | 0x4000_0000, close_r, rad, cls_bg);
    ui.hit(close_r, id_win_close);
    const cls_fg = if (cls_pr or cls_hov) theme.on_accent else theme.text_secondary;
    ui.icon(.{ .x = close_r.x + 8, .y = close_r.y + 8, .w = 12, .h = 12 }, .close, cls_fg);
}

pub fn drawMascot(a: *App, ui: *Ui, r: Rect) void {
    const key = "calico:mascot";
    if (!a.mascot_tried and ui.canvas.atlas.pictureSize(key) == null) {
        a.mascot_tried = true;
        if (images.decode(a.gpa, theme.mascot_svg, 128)) |img| {
            defer img.deinit(a.gpa);
            ui.canvas.atlas.picture(key, .{
                .format = .rgba8,
                .width = img.width,
                .height = img.height,
                .bytes = img.pixels,
            }) catch {};
        } else |_| {}
    }
    if (ui.canvas.pictureUse(key) != null) {
        const rad = if (theme.shape == .rect) @as(f32, 0) else r.w * 0.24;
        ui.picture(key, r, rad, 1);
    } else {
        ui.box(0, r, theme.controlRadius(r.h), theme.alpha(theme.accent, 0.22));
        ui.icon(ui_mod.centered(r, r.w * 0.52, r.h * 0.52), .sparkle, theme.accent);
    }
}

fn banner(f: *Form, text: []const u8) void {
    const ui = f.ui;
    const r: Rect = .{ .x = f.x, .y = f.y, .w = f.w, .h = 40 };
    ui.boxEdge(0, r, theme.r_m, theme.alpha(theme.warning, 0.14), theme.alpha(theme.warning, 0.30));
    ui.fitted(ui_mod.insetXY(r, 16, 0), text, theme.footnote, theme.warning, .medium, .start);
    f.y += 40 + 20;
}

fn warmVideoThumbs(a: *App) void {
    if (a.video_choices.n == 0 or a.thumb_efd < 0 or a.thumb_thread != null) return;
    a.thumb_thread = std.Thread.spawn(.{}, videoThumbWorker, .{a}) catch null;
}

fn videoThumbWorker(a: *App) void {
    for (a.video_choices.slice()) |*p| {
        if (wallpaper_mod.decodeThumbCached(a.gpa, p.slice(), 256)) |img| {
            img.deinit(a.gpa);
        }
    }
    const one: u64 = 1;
    _ = linux.write(a.thumb_efd, std.mem.asBytes(&one).ptr, 8);
}

fn onThumbWarmDone(context: *anyopaque, _: u32) void {
    const a = appOf(context);
    var cnt: u64 = 0;
    _ = linux.read(a.thumb_efd, std.mem.asBytes(&cnt).ptr, 8);
    if (a.thumb_thread) |t| t.join();
    a.thumb_thread = null;
    a.video_thumbs_tried = @splat(false);
    a.window.invalidate();
}

fn onPortalDone(ctx: *anyopaque, kind: portal_mod.Kind, path: ?[]const u8) void {
    const a = appOf(ctx);
    const picked = path orelse return;
    if (picked.len == 0) return;
    switch (kind) {
        .wallpaper_dir => if (a.center.values.addDir(picked)) a.center.save(),
        .dynamic_video => {
            a.model.setString("desktop", "dynamic_path", picked);
            a.model.setBool("desktop", "dynamic_wallpaper", true);
            a.video_choices = model_mod.scanVideoFiles(a.gpa);
        },
        .avatar_image => {
            a.model.setString("profile", "avatar_path", picked);
            a.avatar_choices = model_mod.scanAvatarFiles(a.gpa);
        },
        .tray_icon_dir => a.model.setString("bar", "icon_override_dir", picked),
        .app_icon, .none => {},
    }
    a.window.invalidate();
}

// --- input ---------------------------------------------------------------------

fn sliderForId(id: u32) ?Slider {
    for (pages_sys.slider_ctrls, 0..) |ctrl, i|
        if (id == controlId(ctrl)) return @fromBackingInt(@intCast(i));
    return null;
}

fn dragSlider(a: *App, s: Slider, x: f32) void {
    const t = a.slider_tracks[@backingInt(s)];
    if (t.w <= 0) return;
    a.drag_slider = s;
    a.drag_val = ui_mod.sliderValue(t, x);
    if (s == .audio_out) a.audio.set(a.drag_val * 1.5);
    if (s == .audio_in) a.audio.setMic(a.drag_val * 1.5);
    if (s == .glass_opacity or s == .glass_rim or s == .glass_tint) {
        var preview_ap = a.model.cfg.appearance;
        const pv = a.drag_val;
        switch (s) {
            .glass_opacity => preview_ap.glass_opacity = 20 + @as(
                u8,
                @intFromFloat(@round(pv * 80.0)),
            ),
            .glass_rim => preview_ap.glass_rim = @intFromFloat(@round(pv * 200.0)),
            .glass_tint => preview_ap.glass_tint = @intFromFloat(@round(pv * 200.0)),
            else => {},
        }
        theme.applyAppearance(preview_ap, wallpaper_mod.loadCachedPalette(a.gpa));
        a.window.options.background = theme.window_bg;
    }
    a.window.invalidate();
}

fn dragStreamSlider(a: *App, idx: usize, x: f32) void {
    if (idx >= a.audio.stream_n) return;
    const t = a.stream_tracks[idx];
    if (t.w <= 0) return;
    a.drag_stream = idx;
    a.drag_stream_val = ui_mod.sliderValue(t, x);
    a.audio.setStreamVolume(a.audio.streams[idx].id, a.drag_stream_val * 1.5);
    a.window.invalidate();
}

fn commitSlider(a: *App, s: Slider, v: f32) void {
    const m = &a.model;
    switch (s) {
        .glass_opacity => {
            const op: u8 = 20 + @as(u8, @intFromFloat(@round(v * 80.0)));
            m.setInt("appearance", "glass_opacity", op);
            a.applyThemeAndFont();
        },
        .glass_rim => {
            m.setInt("appearance", "glass_rim", @as(u8, @intFromFloat(@round(v * 200.0))));
            a.applyThemeAndFont();
        },
        .glass_tint => {
            m.setInt("appearance", "glass_tint", @as(u8, @intFromFloat(@round(v * 200.0))));
            a.applyThemeAndFont();
        },
        .blur_vibrancy => {
            m.setNumber("hyprland", "blur_vibrancy", @round(v * 100.0) / 100.0);
            a.applyCompositor();
        },
        .blur_noise => {
            m.setNumber("hyprland", "blur_noise", @round(v * 100.0) / 1000.0);
            a.applyCompositor();
        },
        .dock_size => {
            const span: f32 = @floatFromInt(config.dock_icon_max - config.dock_icon_min);
            const sz = config.dock_icon_min + @as(u16, @intFromFloat(@round(v * span / 4) * 4));
            if (sz != m.cfg.dock.icon_size) m.setInt("dock", "icon_size", sz);
        },
        .bar_height => {
            const span: f32 = @floatFromInt(config.bar_height_max - config.bar_height_min);
            const h = config.bar_height_min + @as(u16, @intFromFloat(@round(v * span)));
            if (h != m.cfg.bar.height) m.setInt("bar", "height", h);
        },
        .power_hold_ms => {
            const steps: u16 = @intFromFloat(@round(v * 9.0));
            const ms: u16 = 500 + steps * 500;
            if (ms != m.cfg.power.hold_ms) m.setInt("power", "hold_ms", ms);
        },
        .disp_sdr_bright => {
            if (a.display.selectedEntry()) |e| {
                e.sdr_brightness = @round((0.50 + v * 1.50) * 20.0) / 20.0;
                a.display.dirty = true;
            }
        },
        .disp_sdr_sat => {
            if (a.display.selectedEntry()) |e| {
                e.sdr_saturation = @round((0.50 + v * 1.00) * 20.0) / 20.0;
                a.display.dirty = true;
            }
        },
        .gaps_in => hyprInt(a, "gaps_in", @intFromFloat(@round(v * 24.0))),
        .gaps_out => hyprInt(a, "gaps_out", @intFromFloat(@round(v * 36.0))),
        .rounding => hyprInt(a, "rounding", @intFromFloat(@round(v * 20.0))),
        .blur_size => hyprInt(a, "blur_size", 1 + @as(u16, @intFromFloat(@round(v * 15.0)))),
        .shadow_range => hyprInt(a, "shadow_range", 8 + @as(u16, @intFromFloat(@round(v * 52.0)))),
        .inactive_opacity => {
            m.setNumber("hyprland", "inactive_opacity", @round((0.70 + v * 0.30) * 100.0) / 100.0);
            a.applyCompositor();
        },
        .sensitivity => {
            m.setNumber("hyprland", "sensitivity", @round((-0.8 + v * 1.6) * 20.0) / 20.0);
            a.applyCompositor();
        },
        .audio_out => a.audio.set(v * 1.5),
        .audio_in => a.audio.setMic(v * 1.5),
    }
}

/// The row under y for the drag list (bar capsules or bar applets).
fn dragSlotForY(a: *const App, y: f32) usize {
    const rects: []const Rect = if (a.drag_applets) &a.applet_row_rects else &a.capsule_row_rects;
    for (rects, 0..) |r, i| {
        if (r.h > 0 and y < r.y + r.h) return i;
    }
    return rects.len - 1;
}

fn reorderCapsule(a: *App, from: usize, to: usize) void {
    if (from >= 4 or to >= 4 or from == to) return;
    var order = a.model.cfg.bar.capsule_order;
    model_mod.moveItem(config.CapsuleItem, &order, from, to);
    a.model.setCapsuleOrder(order);
}

fn event(context: *anyopaque, w: *Window, ev: window_mod.Event) void {
    const a = appOf(context);
    switch (ev) {
        .press => |p| {
            if (p.button != .left) return;
            if (p.id == id_win_drag) {
                const now = loop_mod.nowNs();
                if (now -| a.last_header_click_ns < 350 * std.time.ns_per_ms) {
                    a.last_header_click_ns = 0;
                    w.toggleMaximize();
                    return;
                }
                a.last_header_click_ns = now;
                w.startMove();
                return;
            }
            if (shape_board.press(a, p.id, p.at)) return w.invalidate();
            if (p.id == ui_mod.id_scrollbar) {
                const vh = @max(1, @as(f32, @floatFromInt(w.height)) - header_h);
                if (a.vscroll.drag(true, header_h, vh, p.at[1])) w.invalidate();
                return;
            }
            if (p.id == sidebar_mod.id_scrollbar) {
                if (a.side.drag(true, w.height, p.at[1])) w.invalidate();
                return;
            }
            if (p.id >= id_disp_tile and p.id < id_disp_tile + a.display.count) {
                a.display.beginDrag(p.id - id_disp_tile, p.at);
                return w.invalidate();
            }
            const on_applet = p.id >= id_applet_row and
                p.id < id_applet_row + model_mod.applet_row_count;
            if (on_applet or (p.id >= id_capsule_row and p.id < id_capsule_row + 4)) {
                a.drag_applets = on_applet;
                a.drag_capsule = p.id - if (on_applet) id_applet_row else id_capsule_row;
                a.drag_capsule_over = a.drag_capsule;
                return w.invalidate();
            }
            if (p.id >= id_stream_slider and p.id < id_stream_slider + a.audio.stream_n)
                return dragStreamSlider(a, p.id - id_stream_slider, p.at[0]);
            const for_desk = a.model.page == .desktop;
            if (a.color_picker.beginDrag(p.id, p.at, currentPickerHex(a), for_desk)) {
                if (!for_desk) {
                    previewCustomColor(a, a.color_picker.preview_hex);
                } else w.invalidate();
                return;
            }
            if (sliderForId(p.id)) |s| dragSlider(a, s, p.at[0]);
        },
        .motion => |at| {
            if (theme.is_liquid and lightMoved(a, at)) w.invalidate();
            if (shape_board.move(a, at)) return w.invalidate();
            if (a.vscroll.sbar.active) {
                const vh = @max(1, @as(f32, @floatFromInt(w.height)) - header_h);
                if (a.vscroll.drag(false, header_h, vh, at[1])) w.invalidate();
            } else if (a.side.vscroll.sbar.active) {
                if (a.side.drag(false, w.height, at[1])) w.invalidate();
            } else if (a.color_picker.drag_mode != .none) {
                a.color_picker.updateDrag(at);
                if (!a.color_picker.drag_for_desktop) {
                    previewCustomColor(a, a.color_picker.preview_hex);
                } else w.invalidate();
            } else if (a.display.dragging != null) {
                if (a.display.moveDrag(at)) w.invalidate();
            } else if (a.drag_capsule != null) {
                const over = dragSlotForY(a, at[1]);
                if (a.drag_capsule_over != over) {
                    a.drag_capsule_over = over;
                    w.invalidate();
                }
            } else if (a.drag_stream) |idx| {
                dragStreamSlider(a, idx, at[0]);
            } else if (a.drag_slider) |s| dragSlider(a, s, at[0]);
        },
        .release => |r| {
            defer w.invalidate();
            if (shape_board.release(a)) return;
            if (a.vscroll.sbar.active) {
                a.vscroll.sbar.active = false;
            } else if (a.side.vscroll.sbar.active) {
                a.side.vscroll.sbar.active = false;
            } else if (a.color_picker.endDrag()) |res| {
                if (res.for_desktop) {
                    applyDesktopSolidColor(a, res.hex);
                } else applyCustomColor(a, a.color_picker.target, res.hex);
            } else if (a.display.dragging != null) {
                _ = a.display.endDrag();
            } else if (a.drag_capsule) |from| {
                const to = a.drag_capsule_over orelse from;
                a.drag_capsule = null;
                a.drag_capsule_over = null;
                if (a.drag_applets) pages_shell.reorderApplet(a, from, to) else reorderCapsule(a, from, to);
            } else if (a.drag_stream) |idx| {
                a.drag_stream = null;
                if (idx < a.audio.stream_n)
                    a.audio.setStreamVolume(a.audio.streams[idx].id, a.drag_stream_val * 1.5);
            } else if (a.drag_slider) |s| {
                a.drag_slider = null;
                commitSlider(a, s, a.drag_val);
            } else if (r.button == .left) click(a, r.id);
        },
        .leave => {
            a.vscroll.sbar.active = false;
            a.side.vscroll.sbar.active = false;
            if (theme.is_liquid and a.light_at != null) {
                a.light_at = null;
                w.invalidate();
            }
        },
        .scroll => |s| {
            if (search_mod.scroll(a, s.at, s.dy)) return;
            if (s.at[0] > side_w) {
                a.scrollBy(s.dy);
            } else if (a.side.scrollBy(s.dy, w.height)) {
                w.invalidate();
            }
        },
        .key => |k| {
            if (search_mod.handleKey(a, k.sym, k.text, k.ctrl)) return;
            const mods: pages_keys.Mods = .{
                .ctrl = k.ctrl,
                .shift = k.shift,
                .alt = k.alt,
                .logo = k.logo,
            };
            if (!pages_keys.capture(a, k.sym, mods)) handleKey(a, k.sym, k.text, k.ctrl);
        },
        .commit => |txt| {
            if (a.search.open) search_mod.appendText(a, txt) else if (a.editing != null) a.appendEdit(txt);
        },
        .preedit => |txt| {
            a.preedit_len = @min(txt.len, a.preedit_buf.len);
            @memcpy(a.preedit_buf[0..a.preedit_len], txt[0..a.preedit_len]);
            w.invalidate();
        },
        .resized => {
            a.scrollBy(0);
            if (a.side.scrollBy(0, w.height)) w.invalidate();
        },
        else => {},
    }
}

fn handleKey(a: *App, sym: u32, text: []const u8, ctrl: bool) void {
    if (a.editing != null) {
        switch (sym) {
            0xff1b => a.cancelField(), // Escape
            0xff0d, 0xff8d => a.commitField(), // Enter
            0xff08 => { // BackSpace
                a.edit_len = files.popUtf8(&a.edit_buf, a.edit_len);
                a.window.invalidate();
            },
            else => {
                if (!ctrl and text.len > 0 and text[0] >= 0x20 and text[0] != 0x7f) {
                    a.appendEdit(text);
                }
            },
        }
        return;
    }
    const pages = std.enums.values(Page);
    const i: usize = @backingInt(a.model.page);
    switch (sym) {
        'q', 'w' => if (ctrl) {
            a.window.open = false;
        },
        0xff52 => if (i > 0) a.showPage(pages[i - 1]), // Up
        0xff54 => if (i + 1 < pages.len) a.showPage(pages[i + 1]), // Down
        0xff55 => a.scrollBy(-300), // Page_Up
        0xff56 => a.scrollBy(300), // Page_Down
        else => {},
    }
}

fn click(a: *App, id: u32) void {
    const m = &a.model;
    const cfg = m.cfg;
    if (id == id_win_close) {
        a.window.open = false;
        return;
    }
    if (id == id_win_max) {
        a.window.toggleMaximize();
        return;
    }
    if (id == id_win_min) {
        var mbuf: [64]u8 = undefined;
        if (control.send(a.socket_path, "minimize", &mbuf)) |_| {} else |_| a.window.minimize();
        return;
    }
    if (id == sidebar_mod.id_search_btn) return search_mod.toggle(a);
    if (search_mod.click(a, id)) return;
    // Clicking a text field starts editing; clicking anything else commits open edit.
    if (id >= 0x300 and id < 0x300 + pages_sys.field_count)
        return a.startField(@fromBackingInt(@intCast(@as(u8, @intCast(id - 0x300)))));
    if (a.editing != null) a.commitField();
    if (pages_keys.click(a, id)) return;
    if (id >= id_nav and id < id_nav + std.enums.values(Page).len)
        return a.showPage(@fromBackingInt(@intCast(id - id_nav)));
    if (id >= id_swatch and id < id_swatch + std.enums.values(theme.AccentPreset).len) {
        const preset: theme.AccentPreset = @fromBackingInt(@intCast(@as(u8, @intCast(id - id_swatch))));
        m.setChoice("appearance", "accent", @tagName(preset));
        if (m.cfg.appearance.theme == .custom) {
            m.setHexColor("appearance", "custom_accent", theme.accentHex(preset));
        }
        a.applyThemeAndFont();
        if (m.cfg.hyprland.border_preset == .accent) a.applyCompositor();
        return;
    }
    if (handlePaletteClick(a, id)) return;
    if (id >= id_custom_preset and id < id_custom_preset + custom_presets.len) {
        const idx = id - id_custom_preset;
        const cp = custom_presets[idx];
        m.setChoice("appearance", "theme", "custom");
        m.setBool("appearance", "custom_auto_shade", idx == 0);
        m.setHexColor("appearance", "custom_bg", cp.bg);
        m.setHexColor("appearance", "custom_card", cp.card);
        m.setHexColor("appearance", "custom_text", cp.text);
        m.setHexColor("appearance", "custom_accent", cp.accent);
        a.color_picker.open_appearance = true;
        a.applyThemeAndFont();
        if (m.cfg.hyprland.border_preset == .accent) a.applyCompositor();
        return;
    }
    if (id >= id_font_preset and id < id_font_preset + font_presets.len) {
        m.setString("appearance", "font_family", font_presets[id - id_font_preset].family);
        return a.applyThemeAndFont();
    }
    if (id >= id_icon_theme and id <= id_icon_theme + a.icon_themes.n) {
        const idx = id - id_icon_theme;
        const t = if (idx == 0) "" else a.icon_themes.items[idx - 1].slice();
        m.setString("appearance", "icon_theme", t);
        a.syncIcons();
        return;
    }
    if (id >= id_gtk_theme and id <= id_gtk_theme + a.gtk_themes.n) {
        const idx = id - id_gtk_theme;
        const t = if (idx == 0) "" else a.gtk_themes.items[idx - 1].slice();
        m.setString("appearance", "gtk_theme", t);
        return;
    }
    if (id >= id_cursor_theme and id <= id_cursor_theme + a.cursor_themes.n) {
        const idx = id - id_cursor_theme;
        const t = if (idx == 0) "" else a.cursor_themes.items[idx - 1].slice();
        m.setString("appearance", "cursor_theme", t);
        return;
    }
    if (id >= id_avatar_pick and id < id_avatar_pick + a.avatar_choices.n) {
        const s = a.avatar_choices.items[id - id_avatar_pick].slice();
        return m.setString("profile", "avatar_path", s);
    }
    if (id >= id_video_pick and id < id_video_pick + a.video_choices.n) {
        const s = a.video_choices.items[id - id_video_pick].slice();
        return m.setString("desktop", "dynamic_path", s);
    }
    if (id >= id_capsule_up and id < id_capsule_up + 4) {
        if (id > id_capsule_up) reorderCapsule(a, id - id_capsule_up, id - id_capsule_up - 1);
        return;
    }
    if (id >= id_capsule_down and id < id_capsule_down + 4) {
        const idx = id - id_capsule_down;
        if (idx + 1 < 4) reorderCapsule(a, idx, idx + 1);
        return;
    }
    if (pages_shell.clickApplet(a, id)) return;
    if (pages_shell.clickTerminal(a, id)) return;
    if (pages_cmds.click(a, id)) return;
    if (id >= id_disp_scale and id < id_disp_scale + pages_display.scale_presets.len) {
        if (a.display.selectedEntry()) |e| {
            e.scale = pages_display.scale_presets[id - id_disp_scale];
            a.display.dirty = true;
        }
        return;
    }
    if (id >= id_icon_set and id <= id_icon_set + a.icon_sets.n) {
        const nm = if (id == id_icon_set) "" else a.icon_sets.nameAt(id - id_icon_set - 1);
        return m.setString("desktop", "icon_set", nm);
    }
    if (id >= id_icon_set_del and id < id_icon_set_del + a.icon_sets.n) {
        const nm = a.icon_sets.nameAt(id - id_icon_set_del);
        if (desktop_icons.removeIconSet(null, nm)) {
            if (m.cfg.desktop.icon_set.eqlStr(nm)) m.setString("desktop", "icon_set", "");
            a.icon_sets = desktop_icons.listIconSets(null);
        }
        return;
    }
    if (shape_board.click(a, id)) return;
    if (id >= id_ws_name and id < id_ws_name + pages_ws.count) {
        if (a.editing != null) a.commitField();
        a.ws_edit = id - id_ws_name;
        return a.startField(.ws_name);
    }
    if (pages_plugins.click(a, id)) return;
    if (pages_widgets.click(a, id)) return;
    if (id >= id_plugin_toggle and id < id_plugin_toggle + a.plugins_n) {
        const p = &a.plugins_list[id - id_plugin_toggle];
        p.enabled = !p.enabled;
        _ = plugins_mod.saveManifest(p);
        return a.notifyPlugins();
    }
    if (id >= id_plugin_zone and id < id_plugin_zone + a.plugins_n * 4) {
        const rel = id - id_plugin_zone;
        const p = &a.plugins_list[rel / 4];
        p.zone = @fromBackingInt(@intCast(@as(u8, @intCast(rel % 4))));
        _ = plugins_mod.saveManifest(p);
        return a.notifyPlugins();
    }
    if (id >= id_center_rm_dir and id < id_center_rm_dir + center_settings.max_dirs) {
        a.center.values.removeDir(id - id_center_rm_dir);
        return a.center.save();
    }
    if (id >= id_center_tab and id < id_center_tab + std.enums.values(center_settings.Tab).len) {
        const tab: center_settings.Tab = @fromBackingInt(@intCast(@as(u8, @intCast(id - id_center_tab))));
        if (tab != .overview) {
            if (a.center.values.hidden.contains(tab)) a.center.values.hidden.remove(tab) else a.center.values.hidden.insert(tab);
            a.center.save();
        }
        return;
    }
    if (id >= id_sink and id < id_sink + a.audio.sink_n)
        return a.audio.setDefault(a.audio.sinks[id - id_sink].id);
    if (id >= id_source and id < id_source + a.audio.source_n)
        return a.audio.setDefault(a.audio.sources[id - id_source].id);
    if (id >= id_stream_mute and id < id_stream_mute + a.audio.stream_n)
        return a.audio.toggleStreamMute(a.audio.streams[id - id_stream_mute].id);
    const max_card_ids = pages_sys.max_cards * pages_sys.max_profiles;
    if (id >= id_card_profile and id < id_card_profile + max_card_ids) {
        const rel = id - id_card_profile;
        const ci = rel / pages_sys.max_profiles;
        const pi = rel % pages_sys.max_profiles;
        if (ci < a.audio.card_n and pi < a.audio.cards[ci].profile_n) {
            a.audio.setCardProfile(a.audio.cards[ci].id, a.audio.cards[ci].profiles[pi].index);
        }
        return;
    }
    if (id >= id_ap and id < id_ap + a.net.ap_n) {
        const ap = a.net.aps[id - id_ap];
        if (!ap.active) {
            if (ap.secure) {
                a.pw_ssid.set(ap.name());
                a.edit_len = 0;
                a.pw_show = false;
                a.startField(.wifi_password);
            } else {
                a.net.connect(ap.name());
            }
        }
        return;
    }
    if (pages_ime.handleClick(a, id) or caps_gate.rules.click(a, id)) return;
    if (id >= id_sysmon_preset and id < id_sysmon_preset + sysmon_presets.len) {
        const sp = sysmon_presets[id - id_sysmon_preset];
        m.setChoice("resources", "opener", "command");
        m.setString("resources", "command", sp.cmd);
        return;
    }
    if (pages_launcher.handleClick(a, id)) return;
    if (id >= id_osd_anchor and id < id_osd_anchor + 9) {
        const idx: u8 = @intCast(id - id_osd_anchor);
        m.setChoice("osd", "anchor", @tagName(@as(config.GridAnchor, @fromBackingInt(@intCast(idx)))));
        return;
    }
    if (id >= id_pin and id < id_pin + config.max_pins) return m.removePin(id - id_pin);
    if (id >= id_ws_mode and id < id_ws_mode + 36) {
        const rel = id - id_ws_mode;
        const ws_idx = rel / 4;
        const mode: ?config.LayoutMode = switch (rel % 4) {
            1 => .tile,
            2 => .scroll,
            3 => .float,
            else => null,
        };
        m.setWorkspaceMode(ws_idx, mode);
        a.applyCompositor();
        return;
    }
    if (id >= id_pick and id < id_pick + 0x1000) {
        if (id - id_pick < a.apps.list.items.len) m.addPin(a.apps.list.items[id - id_pick].id);
        return;
    }
    if (id >= 0x1000 and id < 0x1000 + 16 * std.enums.values(Choice).len)
        return clickChoice(a, @fromBackingInt(@intCast((id - 0x1000) / 16)), (id - 0x1000) % 16);
    if (id >= 0x200 and id < 0x200 + std.enums.values(Control).len)
        clickControl(a, @fromBackingInt(@intCast(id - 0x200)), cfg);
}

fn enumTag(comptime E: type, seg: usize) []const u8 {
    const vals = std.enums.values(E);
    return @tagName(vals[@min(seg, vals.len - 1)]);
}

fn hyprChoice(a: *App, key: []const u8, val: []const u8) void {
    a.model.setChoice("hyprland", key, val);
    a.applyCompositor();
}

fn hyprInt(a: *App, key: []const u8, val: u16) void {
    a.model.setInt("hyprland", key, val);
    a.applyCompositor();
}

pub fn hyprBool(a: *App, key: []const u8, val: bool) void {
    a.model.setBool("hyprland", key, val);
    a.applyCompositor();
}

fn clickChoice(a: *App, choice: Choice, seg: usize) void {
    const m = &a.model;
    const choice_map = .{
        .{ Choice.switcher_style, "switcher", "style", config.SwitcherStyle, false },
        .{ Choice.launcher_view, "launcher", "view", config.LauncherView, false },
        .{ Choice.bar_position, "bar", "position", config.BarPosition, false },
        .{ Choice.capsule_mode, "bar", "capsule_mode", config.CapsuleMode, false },
        .{ Choice.dock_position, "dock", "position", config.DockPosition, false },
        .{ Choice.dock_style, "dock", "style", config.DockStyle, false },
        .{ Choice.autohide, "dock", "autohide", config.Autohide, false },
        .{ Choice.desktop_size, "desktop", "icon_size", config.DeskSize, false },
        .{ Choice.desktop_sort, "desktop", "sort", config.DeskSort, false },
        .{ Choice.power_mode, "power", "mode", config.PowerConfirmMode, false },
        .{ Choice.tile_kind, "hyprland", "tile_layout", config.TileKind, true },
        .{ Choice.border_preset, "hyprland", "border_preset", config.BorderPreset, true },
        .{ Choice.blur_variant, "hyprland", "blur_variant", config.BlurVariant, true },
        .{ Choice.anim_speed, "hyprland", "anim_speed", config.AnimSpeed, true },
        .{ Choice.genie_target, "hyprland", "genie_target", config.GenieTarget, true },
        .{ Choice.gtk_scheme, "appearance", "gtk_scheme", config.GtkScheme, false },
        .{ Choice.adv_log_level, "advanced", "log_level", config.LogLevel, false },
    };
    inline for (choice_map) |row| if (choice == row[0]) {
        const val = enumTag(row[3], seg);
        if (row[4]) hyprChoice(a, row[2], val) else m.setChoice(row[1], row[2], val);
        return;
    };
    switch (choice) {
        // model.setText() applies the new language. The next frame draws in it.
        .language => m.setChoice(
            "appearance",
            "language",
            @tagName(language_choices[@min(seg, language_choices.len - 1)]),
        ),
        .theme_mode => {
            const mode = theme_mode_choices[@min(seg, theme_mode_choices.len - 1)];
            m.setChoice("appearance", "theme", @tagName(mode));
            if (mode == .custom) a.color_picker.open_appearance = true;
            a.applyThemeAndFont();
            if (m.cfg.hyprland.border_preset == .accent) a.applyCompositor();
        },
        .shape_style => {
            const sh = shape_style_choices[@min(seg, shape_style_choices.len - 1)];
            m.setChoice("appearance", "shape", @tagName(sh));
            m.set("hyprland", "rounding", null);
            a.applyThemeAndFont();
            a.applyCompositor();
        },
        .ime_skin => {
            const sh = shape_style_choices[@min(seg, shape_style_choices.len - 1)];
            m.setChoice("appearance", "ime_skin", @tagName(sh));
            theme.applyImeShape(sh);
            _ = fcitx_themes.syncThemes(
                null,
                null,
                sh,
                theme.is_light,
                theme.accent_hex,
                true,
            );
        },
        .ime_scale => if (seg < model_mod.ime_scale_choices.len) {
            const sc = model_mod.ime_scale_choices[seg];
            m.setNumber("ime", "scale", sc);
            theme.applyImeScale(@floatCast(sc));
            _ = fcitx_themes.syncThemes(
                null,
                null,
                a.model.cfg.appearance.ime_skin,
                theme.is_light,
                theme.accent_hex,
                false,
            );
        },
        .cursor_size => if (seg < model_mod.cursor_sizes.len) {
            m.setInt("appearance", "cursor_size", model_mod.cursor_sizes[seg]);
        },
        .font_scale => if (seg < model_mod.font_scale_choices.len) {
            m.setNumber("appearance", "font_scale", model_mod.font_scale_choices[seg]);
            a.applyThemeAndFont();
        },
        .mon_scale => if (seg < model_mod.mon_scale_choices.len) {
            if (model_mod.mon_scale_choices[seg]) |sc| {
                m.setNumber("hyprland", "monitor_scale", sc);
            } else m.set("hyprland", "monitor_scale", null);
            a.applyCompositor();
        },
        .bar_item_launcher, .bar_item_workspaces, .bar_item_apps, .bar_item_clock, .bar_item_media, .bar_item_tray, .bar_item_ime, .bar_item_tiling, .bar_item_resources, .bar_item_volume, .bar_item_network, .bar_item_notifications, .bar_item_power => {
            m.setChoice("bar", @tagName(choice)[4..], enumTag(config.BarZone, seg));
        },
        .bar_item_show_desktop => m.setChoice("bar", "show_desktop", enumTag(config.EdgeSide, seg)),
        .sysmon_opener => {
            m.setChoice("resources", "opener", enumTag(config.SysMonOpener, seg));
        },
        .disp_transform, .disp_bitdepth, .disp_cm, .disp_vrr => if (a.display.selectedEntry()) |e| {
            switch (choice) {
                .disp_transform => e.transform = @intCast(@min(seg, 3)),
                .disp_bitdepth => e.bitdepth = if (seg == 1) 10 else 8,
                .disp_cm => e.cm = @fromBackingInt(@intCast(@as(u8, @intCast(@min(seg, 4))))),
                .disp_vrr => e.vrr = @intCast(@min(seg, 2)),
                else => unreachable,
            }
            a.display.dirty = true;
        },
        .timeout => if (seg < model_mod.timeout_choices.len)
            m.setInt("notifications", "timeout_ms", model_mod.timeout_choices[seg]),
        .lock_after => if (seg < model_mod.lock_choices.len)
            m.setNumber("lock", "lock_after_min", model_mod.lock_choices[seg]),
        .screen_off => if (seg < model_mod.off_choices.len)
            m.setNumber("lock", "screen_off_after_min", model_mod.off_choices[seg]),
        .center_unit => {
            a.center.values.unit = if (seg == 0) .celsius else .fahrenheit;
            a.center.save();
        },
        .layout_mode => {
            const val: []const u8 = if (caps_gate.caps.layout_scroll)
                enumTag(config.LayoutMode, seg)
            else if (seg == 0) "tile" else "float";
            m.setChoice("tiling", "mode", val);
            a.applyCompositor();
        },
        .scroll_col => if (seg < model_mod.scroll_col_choices.len) {
            m.setNumber("hyprland", "scroll_column_width", model_mod.scroll_col_choices[seg]);
            a.applyCompositor();
        },
        .scroll_follow => hyprInt(a, "scroll_follow_focus", @intCast(@min(seg, 2))),
        .border_size => hyprInt(a, "border_size", @intCast(@min(seg, 4))),
        .blur_passes => hyprInt(a, "blur_passes", @intCast(@min(seg + 1, 4))),
        .follow_mouse => hyprInt(a, "follow_mouse", @intCast(@min(seg, 2))),
        .kb_repeat => if (seg < model_mod.repeat_rates.len) {
            m.setInt("hyprland", "kb_repeat_rate", model_mod.repeat_rates[seg]);
            hyprInt(a, "kb_repeat_delay", model_mod.repeat_delays[seg]);
        },
        .mon_vrr => hyprInt(a, "monitor_vrr", @intCast(@min(seg, 2))),
        else => {},
    }
}

const clickControl = app_controls.clickControl;

pub fn addIconSetFromInput(a: *App, raw: []const u8) void {
    if (raw.len == 0) return;
    var nm = raw;
    var src: ?[]const u8 = null;
    if (std.mem.indexOfScalar(u8, raw, ':')) |sep| {
        nm = std.mem.trim(u8, raw[0..sep], " \t");
        src = std.mem.trim(u8, raw[sep + 1 ..], " \t");
    }
    if (desktop_icons.addIconSet(null, nm, src)) {
        a.icon_sets = desktop_icons.listIconSets(null);
        a.model.setString("desktop", "icon_set", nm);
        a.edit_len = 0;
    }
}

fn currentPickerHex(a: *const App) u24 {
    if (a.model.page == .desktop) return a.color_picker.desktop_hex;
    const ap = a.model.cfg.appearance;
    const ds = theme.deriveCustomShades(ap.custom_bg);
    return switch (a.color_picker.target) {
        .bg => ap.custom_bg,
        .accent => ap.custom_accent,
        .card => if (ap.custom_auto_shade) ds.card else ap.custom_card,
        .text => if (ap.custom_auto_shade) ds.text else ap.custom_text,
    };
}

fn previewCustomColor(a: *App, hex: u24) void {
    var ap = a.model.cfg.appearance;
    ap.theme = .custom;
    switch (a.color_picker.target) {
        .bg => ap.custom_bg = hex,
        .accent => ap.custom_accent = hex,
        .card => {
            ap.custom_card = hex;
            ap.custom_auto_shade = false;
        },
        .text => {
            ap.custom_text = hex;
            ap.custom_auto_shade = false;
        },
    }
    theme.applyAppearance(ap, wallpaper_mod.loadCachedPalette(a.gpa));
    a.window.options.background = theme.window_bg;
    a.window.invalidate();
}

fn applyCustomColor(a: *App, tgt: color_picker.ColorTarget, hex: u24) void {
    const m = &a.model;
    if (m.cfg.appearance.theme != .custom) m.setChoice("appearance", "theme", "custom");
    switch (tgt) {
        .bg => {
            m.setHexColor("appearance", "custom_bg", hex);
            if (m.cfg.appearance.custom_auto_shade) {
                const ds = theme.deriveCustomShades(hex);
                m.setHexColor("appearance", "custom_card", ds.card);
                m.setHexColor("appearance", "custom_text", ds.text);
            }
        },
        .accent => m.setHexColor("appearance", "custom_accent", hex),
        .card => {
            m.setBool("appearance", "custom_auto_shade", false);
            m.setHexColor("appearance", "custom_card", hex);
        },
        .text => {
            m.setBool("appearance", "custom_auto_shade", false);
            m.setHexColor("appearance", "custom_text", hex);
        },
    }
    a.applyThemeAndFont();
    if (tgt == .accent and m.cfg.hyprland.border_preset == .accent) a.applyCompositor();
}

fn applyDesktopSolidColor(a: *App, hex: u24) void {
    a.color_picker.desktop_hex = hex;
    a.color_picker.desktop_is_solid = true;
    if (a.model.cfg.desktop.dynamic_wallpaper) {
        a.model.setBool("desktop", "dynamic_wallpaper", false);
    }
    var tmp: std.heap.ArenaAllocator = .init(a.gpa);
    defer tmp.deinit();
    _ = wallpaper_mod.storeColor(tmp.allocator(), hex);
}

fn handlePaletteClick(a: *App, id: u32) bool {
    const cp = color_picker;
    if (id >= cp.id_bg_quick and id < cp.id_bg_quick + cp.bg_quick_swatches.len) {
        a.color_picker.target = .bg;
        applyCustomColor(a, .bg, cp.bg_quick_swatches[id - cp.id_bg_quick]);
        return true;
    }
    if (id == cp.id_bg_toggle) {
        a.color_picker.open_appearance = !a.color_picker.open_appearance;
        return true;
    }
    if (id == cp.id_accent_custom) {
        a.color_picker.target = .accent;
        a.color_picker.open_appearance = true;
        if (a.model.cfg.appearance.theme != .custom) {
            a.model.setChoice("appearance", "theme", "custom");
            a.applyThemeAndFont();
        }
        return true;
    }
    if (id >= cp.id_desk_quick and id < cp.id_desk_quick + cp.bg_quick_swatches.len) {
        applyDesktopSolidColor(a, cp.bg_quick_swatches[id - cp.id_desk_quick]);
        return true;
    }
    if (id == cp.id_desk_toggle) {
        a.color_picker.open_desktop = !a.color_picker.open_desktop;
        return true;
    }
    if (id >= cp.id_target and id < cp.id_target + 4) {
        a.color_picker.target = @fromBackingInt(@intCast(@as(u8, @intCast(id - cp.id_target))));
        return true;
    }
    if (id == cp.id_auto_shade) {
        const next = !a.model.cfg.appearance.custom_auto_shade;
        a.model.setBool("appearance", "custom_auto_shade", next);
        if (next) {
            const ds = theme.deriveCustomShades(a.model.cfg.appearance.custom_bg);
            a.model.setHexColor("appearance", "custom_card", ds.card);
            a.model.setHexColor("appearance", "custom_text", ds.text);
        }
        a.applyThemeAndFont();
        return true;
    }
    if (id >= cp.id_swatch_grid and id < cp.id_swatch_grid + cp.cosmic_swatches.len) {
        const hex = cp.cosmic_swatches[id - cp.id_swatch_grid];
        if (a.model.page == .desktop) {
            applyDesktopSolidColor(a, hex);
        } else {
            applyCustomColor(a, a.color_picker.target, hex);
        }
        return true;
    }
    return false;
}
