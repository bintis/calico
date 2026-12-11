// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The click handlers of the settings controls (buttons, toggles and color palette).
//! It was moved out of app.zig to keep that file under the line limit.
const std = @import("std");
const config = @import("../core/config.zig");
const widgets = @import("widgets.zig");
const proc = @import("../core/proc.zig");
const control = @import("../core/control.zig");
const i18n = @import("../core/i18n.zig");
const files = @import("../core/files.zig");
const log_mod = @import("../core/log.zig");
const pages_ime = @import("pages_ime.zig");
const pages_plugins = @import("pages_plugins.zig");
const caps_gate = @import("caps_gate.zig");
const plugins_mod = @import("../services/plugins.zig");
const kimpanel_mod = @import("../services/kimpanel.zig");
const tray_mod = @import("../services/tray.zig");
const theme = @import("../theme.zig");
const wallpaper_mod = @import("../services/wallpaper.zig");
const desktop_icons = @import("../surfaces/desktop_icons.zig");
const cp = @import("color_picker.zig");
const app = @import("app.zig");
const App = app.App;
const Control = app.Control;
const version = app.version;
const hyprBool = app.hyprBool;
const printStatus = app.printStatus;

pub fn clickControl(a: *App, ctrl: Control, cfg: config.Config) void {
    const m = &a.model;
    const bool_map = .{
        .{ Control.switcher_reflections, "switcher", "reflections", false },
        .{ Control.switcher_hover_lift, "switcher", "hover_lift", false },
        .{ Control.switcher_morph, "switcher", "morph", false },
        .{ Control.bar_enabled, "bar", "enabled", false },
        .{ Control.capsule_music, "bar", "capsule_music", false },
        .{ Control.capsule_window, "bar", "capsule_window", false },
        .{ Control.capsule_weather, "bar", "capsule_weather", false },
        .{ Control.capsule_clock, "bar", "capsule_clock", false },
        .{ Control.bar_icon_override, "bar", "icon_override", false },
        .{ Control.bar_tray_mono, "bar", "tray_mono", false },
        .{ Control.clock_seconds, "bar", "clock_seconds", false },
        .{ Control.clock_date, "bar", "clock_date", false },
        .{ Control.clock_24h, "bar", "clock_24h", false },
        .{ Control.dock_enabled, "dock", "enabled", false },
        .{ Control.dock_magnify, "dock", "magnify", false },
        .{ Control.dock_library, "dock", "show_library", false },
        .{ Control.dock_previews, "dock", "previews", false },
        .{ Control.dock_collapse_apps, "dock", "collapse_apps", false },
        .{ Control.bar_hover_hud, "bar", "hover_hud", false },
        .{ Control.bar_hover_expand, "bar", "hover_expand", false },
        .{ Control.bar_ime_icon, "bar", "ime_icon", false },
        .{ Control.launcher_show_freq, "launcher", "show_frequent", false },
        .{ Control.desktop_icons, "desktop", "icons", false },
        .{ Control.desktop_dynamic, "desktop", "dynamic_wallpaper", false },
        .{ Control.dnd, "notifications", "dnd", false },
        .{ Control.lock_sharp, "lock", "sharp_wallpaper", false },
        .{ Control.adv_log_enabled, "advanced", "log_enabled", false },
        .{ Control.adv_log_trace, "advanced", "log_trace", false },
        .{ Control.adv_guide_on_start, "advanced", "guide_on_start", false },
        .{ Control.audio_osd, "sound", "osd_enabled", false },
        .{ Control.ime_osd, "ime", "osd_enabled", false },
        .{ Control.sysmon_usage_bars, "resources", "usage_bars", false },
        .{ Control.res_show_gpu, "resources", "show_gpu", false },
        .{ Control.res_show_vram, "resources", "show_vram", false },
        .{ Control.res_absolute, "resources", "absolute_values", false },
        .{ Control.hypr_preserve_split, "hyprland", "preserve_split", true },
        .{ Control.hypr_scroll_single, "hyprland", "scroll_single_full", true },
        .{ Control.hypr_snap, "hyprland", "snap", true },
        .{ Control.hypr_blur, "hyprland", "blur", true },
        .{ Control.hypr_shadow, "hyprland", "shadow", true },
        .{ Control.hypr_anim, "hyprland", "animations", true },
        .{ Control.hypr_genie, "hyprland", "genie_effect", true },
        .{ Control.hypr_hymission, "hyprland", "hymission_enabled", true },
        .{ Control.hypr_mouse_nat, "hyprland", "mouse_natural_scroll", true },
        .{ Control.hypr_tp_nat, "hyprland", "touchpad_natural_scroll", true },
        .{ Control.hypr_cursor_follows, "hyprland", "cursor_follows_focus", true },
        .{ Control.native_blur, "hyprland", "native_blur", true },
    };
    inline for (bool_map) |row| if (ctrl == row[0]) {
        const next = !@field(@field(cfg, row[1]), row[2]);
        if (row[3]) hyprBool(a, row[2], next) else m.setBool(row[1], row[2], next);
        return;
    };
    switch (ctrl) {
        .wallpaper_colors => {
            m.setBool("appearance", "wallpaper_colors", !cfg.appearance.wallpaper_colors);
            a.applyThemeAndFont();
            if (m.cfg.hyprland.border_preset == .accent) a.applyCompositor();
        },
        .profile_open_github => {
            var ubuf: [160]u8 = undefined;
            if (config.githubUrl(&ubuf, m.cfg.profile.github.slice())) |url| {
                _ = proc.launch(&.{ "xdg-open", url });
            }
        },
        .animations => {
            m.setBool("appearance", "animations", !cfg.appearance.animations);
            config.animations = m.cfg.appearance.animations;
        },
        .reduce_motion => {
            m.setBool("appearance", "reduce_motion", !cfg.appearance.reduce_motion);
            config.reduce_motion = m.cfg.appearance.reduce_motion;
        },
        .bar_reset_items => {
            const keys = [_][]const u8{
                "item_launcher",  "item_workspaces", "item_apps",    "item_clock",
                "item_media",     "item_tray",       "item_ime",     "item_tiling",
                "item_resources", "item_volume",     "item_network", "item_notifications",
                "item_power",     "item_weather",    "item_battery",
            };
            for (keys) |k| m.set("bar", k, null);
            m.set("bar", "show_desktop", null);
            m.set("bar", "item_order", null);
            m.clearBarLayout();
        },
        .pins_add => {
            a.picker = !a.picker;
            if (a.picker) a.apps.load();
        },
        .pins_reset => m.resetPins(),
        .launcher_cats_reset => {
            m.setBool("launcher", "show_frequent", true);
            m.set("launcher", "categories", null);
            m.set("launcher", "pages", null);
        },
        .widgets_reset => {
            m.setBool("widgets", "enabled", true);
            m.set("widgets", "items", null);
        },
        .enter_edit_mode => {
            var buf: [128]u8 = undefined;
            _ = control.send(a.socket_path, "edit open", &buf) catch {};
            a.window.open = false;
        },
        .disp_rescan => {
            a.display.load(a.gpa, a.comp_sock.slice(), &m.cfg.hyprland.monitors, true);
            printStatus(&a.display.status, "settings.app.display_rescanned", .{a.display.count});
        },
        .disp_enable => if (a.display.selectedEntry()) |e| {
            e.disabled = !e.disabled;
            a.display.dirty = true;
        },
        .disp_mirror_prev, .disp_mirror_next => {
            _ = a.display.stepMirror(if (ctrl == .disp_mirror_prev) -1 else 1);
        },
        .disp_res_prev, .disp_res_next => if (a.display.selectedEntry()) |e| {
            const d: i32 = if (ctrl == .disp_res_prev) -1 else 1;
            a.display.dirty = a.display.dirty or e.stepResolution(d);
        },
        .disp_rate_prev, .disp_rate_next => if (a.display.selectedEntry()) |e| {
            a.display.dirty = a.display.dirty or e.stepRate(if (ctrl == .disp_rate_prev) -1 else 1);
        },
        .disp_apply => {
            a.display.normalizePositions();
            const list = a.display.toMonitorList();
            m.setMonitors(&list);
            a.applyCompositor();
            a.display.dirty = false;
            printStatus(&a.display.status, "settings.app.display_saved", .{list.n});
        },
        .disp_reset => {
            a.display.load(a.gpa, a.comp_sock.slice(), &m.cfg.hyprland.monitors, false);
            a.display.status.set(i18n.t("settings.app.display_reset"));
        },
        .trim => {
            var buffer: [256]u8 = undefined;
            const answer = control.send(a.socket_path, "trim", &buffer) catch "";
            var released: u64 = 0;
            if (std.mem.indexOf(u8, answer, "released_kib=")) |at| {
                var words = std.mem.tokenizeAny(u8, answer[at + 13 ..], " \n");
                released = std.fmt.parseInt(u64, words.next() orelse "0", 10) catch 0;
            }
            if (answer.len == 0) {
                a.status.set(i18n.t("settings.app.shell_no_answer"));
            } else {
                printStatus(
                    &a.status,
                    "settings.app.shell_released",
                    .{@as(f64, @floatFromInt(released)) / 1024},
                );
            }
            a.fetchReport();
        },
        .open_file => {
            if (!files.exists(m.path)) m.set("", "version", "1");
            _ = proc.launch(&.{ "xdg-open", m.path });
        },
        .center_gpu_prev => a.center.stepGpu(-1),
        .center_gpu_next => a.center.stepGpu(1),
        .center_mpd_toggle => {
            a.center.values.mpd_enabled = !a.center.values.mpd_enabled;
            a.center.save();
        },
        .center_add_dir => {
            const val = std.mem.trim(u8, a.edit_buf[0..a.edit_len], " \t");
            if (val.len > 0 and a.center.values.addDir(val)) {
                a.center.save();
                a.edit_len = 0;
            }
        },
        .pick_wall_dir => _ = a.portal.open(
            .wallpaper_dir,
            i18n.t("settings.app.pick_wall_dir"),
            true,
        ),
        .pick_video_file => _ = a.portal.open(
            .dynamic_video,
            i18n.t("settings.app.pick_video"),
            false,
        ),
        .pick_avatar_file => _ = a.portal.open(
            .avatar_image,
            i18n.t("settings.app.pick_avatar"),
            false,
        ),
        .pick_tray_icon_dir => {
            // Open the chooser at the effective folder. Make the folder first,
            // so that the portal can open it.
            var buf: [512]u8 = undefined;
            const custom = m.cfg.bar.icon_override_dir.slice();
            const dir = tray_mod.effectiveOverrideDir(&buf, custom) orelse "";
            if (dir.len > 0) _ = files.makePath(dir);
            _ = a.portal.openAt(
                .tray_icon_dir,
                i18n.t("settings.app.pick_tray_icon_dir"),
                true,
                dir,
            );
        },
        // An empty folder key selects the default search order.
        .tray_icon_dir_reset => m.set("bar", "icon_override_dir", null),
        .ime_toggle, .ime_reload, .ime_restart, .ime_configtool => {
            _ = pages_ime.handleControl(a, ctrl);
        },
        .sysmon_open_now => {
            const cmd = std.mem.trim(u8, m.cfg.resources.command.slice(), " \t");
            if (cmd.len > 0) _ = proc.launchShell(cmd);
        },
        .hypr_open_displays => a.showPage(.displays),
        .hypr_apply => a.applyCompositor(),
        .hypr_hook, .hypr_open => caps_gate.call("control", .{ a, ctrl }),
        .audio_out_mute => a.audio.toggleMute(),
        .audio_in_mute => a.audio.toggleMicMute(),
        .audio_refresh => {
            a.audio.refresh();
            a.audio.refreshMic();
            a.audio.refreshSinks();
        },
        .net_wifi => a.net.setWifi(!a.net.wifi_enabled),
        .net_scan => a.net.rescan(),
        .net_disconnect => a.net.disconnect(),
        .net_pw_connect => {
            const pw = a.edit_buf[0..a.edit_len];
            if (a.pw_ssid.len > 0 and pw.len > 0) {
                a.net.connectPassword(a.pw_ssid.slice(), pw);
                a.pw_ssid.len = 0;
                a.edit_len = 0;
            }
        },
        .net_pw_cancel => {
            a.pw_ssid.len = 0;
            a.edit_len = 0;
        },
        .net_pw_eye => a.pw_show = !a.pw_show,
        .icon_set_add => addIconSetFromInput(a, std.mem.trim(u8, a.edit_buf[0..a.edit_len], " \t")),
        .plugins_reload, .plugins_scaffold => {
            if (ctrl == .plugins_scaffold) {
                var ib: [32]u8 = undefined;
                const pid = std.fmt.bufPrint(&ib, "sample-{d}", .{a.plugins_n + 1}) catch "sample";
                _ = plugins_mod.scaffoldPlugin(null, pid, .both);
            }
            a.plugins_n = plugins_mod.scanInto(a.gpa, &a.plugins_list);
            a.notifyPlugins();
        },
        .plugins_open_dir => {
            var db: [512]u8 = undefined;
            if (files.configSubdir(&db, "calico-shell/plugins")) |dir| {
                _ = files.makePath(dir);
                _ = proc.launch(&.{ "xdg-open", dir });
            }
        },
        .plugins_install => pages_plugins.installFromInput(
            a,
            std.mem.trim(u8, a.edit_buf[0..a.edit_len], " \t"),
        ),
        .ime_slim => {
            const was_slim = kimpanel_mod.isFcitxConfigSlimmed(null);
            const ok = if (was_slim)
                kimpanel_mod.clearSlimFcitxConfig(null)
            else
                kimpanel_mod.writeSlimFcitxConfig(null);
            if (ok) {
                if (!was_slim) {
                    var buf: [128]u8 = undefined;
                    _ = control.send(a.socket_path, "ime slim", &buf) catch {};
                }
                pages_ime.refreshPrereq(a);
                a.status.set(i18n.t("settings.app.fcitx_written"));
            } else a.status.set(i18n.t("settings.app.fcitx_failed"));
        },
        .adv_log_open => {
            var pbuf: [std.fs.max_path_bytes]u8 = undefined;
            const lp = log_mod.logPath(&pbuf);
            if (lp.len > 0) _ = proc.launch(&.{ "xdg-open", lp });
        },
        .adv_log_clear => {
            a.sendShell("log clear");
            log_mod.clear();
        },
        .adv_guide_open => a.sendShell("guide open"),
        .adv_cfg_reload => a.sendShell("config reload"),
        else => {},
    }
}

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

pub fn currentPickerHex(a: *const App) u24 {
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

pub fn previewCustomColor(a: *App, hex: u24) void {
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

pub fn applyCustomColor(a: *App, tgt: cp.ColorTarget, hex: u24) void {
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

pub fn applyDesktopSolidColor(a: *App, hex: u24) void {
    a.color_picker.desktop_hex = hex;
    a.color_picker.desktop_is_solid = true;
    if (a.model.cfg.desktop.dynamic_wallpaper) {
        a.model.setBool("desktop", "dynamic_wallpaper", false);
    }
    var tmp: std.heap.ArenaAllocator = .init(a.gpa);
    defer tmp.deinit();
    _ = wallpaper_mod.storeColor(tmp.allocator(), hex);
}

pub fn handlePaletteClick(a: *App, id: u32) bool {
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
