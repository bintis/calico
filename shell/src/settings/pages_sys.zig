// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Extended settings pages: Center, Hyprland, Sound, Network, Notifications,
//! Lock/Power, Resources, and About.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const files = @import("../core/files.zig");
const caps_gate = @import("caps_gate.zig");
const keyOn = caps_gate.applies;
const memory = @import("../core/memory.zig");
const proc = @import("../core/proc.zig");
const ui_mod = @import("../ui/ui.zig");
const center_settings = @import("../center/settings.zig");
const center_devices = @import("../center/devices.zig");
const center_layout = @import("../center/layout.zig");
const audio_mod = @import("../services/audio.zig");
const kimpanel_mod = @import("../services/kimpanel.zig");
const sysmon = @import("../services/sysmon.zig");
const model_mod = @import("model.zig");
const widgets = @import("widgets.zig");
const app_mod = @import("app.zig");

const App = app_mod.App;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Form = widgets.Form;
const cid = app_mod.controlId;
const chb = app_mod.choiceBase;

pub const max_streams = 12;
pub const max_cards = 6;
pub const max_profiles = 8;

pub const CenterState = struct {
    values: center_settings.Settings = center_settings.Settings.defaults(),
    path: config.FixedText(512) = .{},
    gpus: [8]center_devices.Gpu = undefined,
    gpu_count: usize = 0,

    pub fn load(cs: *CenterState, gpa: std.mem.Allocator, config_home: []const u8) void {
        cs.path.fmt("{s}/{s}", .{ config_home, center_settings.file_name });
        var tmp: std.heap.ArenaAllocator = .init(gpa);
        defer tmp.deinit();
        var pz_buf: [520]u8 = undefined;
        const pz = std.fmt.bufPrintSentinel(&pz_buf, "{s}", .{cs.path.slice()}, 0) catch return;
        cs.values = if (files.read(tmp.allocator(), pz, 1 << 20)) |text|
            center_settings.parse(text)
        else
            center_settings.Settings.defaults();
        cs.gpu_count = sysmon.discoverGpus(&cs.gpus);
    }

    pub fn save(cs: *CenterState) void {
        if (cs.path.len == 0) return;
        var path_z: [520]u8 = undefined;
        const p = std.fmt.bufPrintSentinel(&path_z, "{s}", .{cs.path.slice()}, 0) catch return;
        if (std.fs.path.dirname(p)) |dir| _ = files.makePath(dir);
        var buf: [8192]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        center_settings.write(&w, &cs.values) catch return;
        _ = files.writeAtomic(p, w.buffered());
    }

    pub fn gpuLabel(cs: *const CenterState, ui: *Ui) []const u8 {
        const cur = cs.values.gpu.slice();
        if (std.mem.eql(u8, cur, "off")) return i18n.t("system.center.gpu_off");
        if (std.mem.eql(u8, cur, "auto")) {
            for (cs.gpus[0..cs.gpu_count]) |*g| {
                const drv = g.driver[0..g.driver_len];
                if (@import("../center/stats.zig").isSupportedGpuDriver(drv)) {
                    var b: [64]u8 = undefined;
                    return i18n.fmt(ui, "system.center.gpu_auto_named", .{g.label(&b)});
                }
            }
            return i18n.t("system.center.gpu_auto");
        }
        for (cs.gpus[0..cs.gpu_count]) |*g| {
            if (std.mem.eql(u8, cur, g.name())) {
                var b: [64]u8 = undefined;
                return ui.fmt("{s}", .{g.label(&b)});
            }
        }
        return i18n.fmt(ui, "system.center.gpu_missing", .{cur});
    }

    pub fn stepGpu(cs: *CenterState, delta: i32) void {
        const n: i32 = @intCast(cs.gpu_count + 2);
        var cur: i32 = 0;
        const now = cs.values.gpu.slice();
        if (std.mem.eql(u8, now, "off")) cur = 1;
        for (cs.gpus[0..cs.gpu_count], 0..) |*g, k| {
            if (std.mem.eql(u8, now, g.name())) cur = @intCast(k + 2);
        }
        const next: usize = @intCast(@mod(cur + delta, n));
        cs.values.gpu.set(switch (next) {
            0 => "auto",
            1 => "off",
            else => cs.gpus[next - 2].name(),
        });
        cs.save();
    }
};

pub const Field = enum(u8) {
    font_family, custom_bg, custom_card, custom_text,
    custom_accent, desktop_solid_hex, profile_name, profile_avatar,
    profile_github, dynamic_path, icon_set_name, center_city,
    center_mpd_host, center_mpd_port, center_music_dir, center_new_dir,
    sysmon_cmd, wifi_password, launcher_page_name, launcher_app_query, script_terminal,
    keys_combo, keys_action, keys_search, ime_rule_app, plugin_url,
    cmd_label, cmd_command, cmd_icon,
    ws_name, rule_text,
};

pub const field_count = std.enums.values(Field).len;

pub const Slider = enum(u8) {
    glass_opacity, dock_size, bar_height, power_hold_ms,
    disp_sdr_bright, disp_sdr_sat, gaps_in, gaps_out,
    rounding, blur_size, shadow_range, inactive_opacity,
    sensitivity, audio_out, audio_in, glass_rim,
    glass_tint, blur_vibrancy, blur_noise,
};

pub const slider_count = std.enums.values(Slider).len;

fn sliderVal(a: *const App, s: Slider, current: f32) f32 {
    return if (a.drag_slider != null and a.drag_slider.? == s) a.drag_val else current;
}

pub const slider_ctrls = [_]app_mod.Control{
    .glass_opacity,   .dock_size,        .bar_height,       .power_hold_slider,
    .disp_sdr_bright, .disp_sdr_sat,     .slider_gaps_in,   .slider_gaps_out,
    .slider_rounding, .slider_blur_size, .slider_shadow_range, .slider_opacity,
    .slider_sens,     .audio_out_slider, .audio_in_slider, .slider_glass_rim,
    .slider_glass_tint, .slider_vibrancy, .slider_noise,
};

pub fn slRow(
    a: *App, f: *Form, s: Slider, l: []const u8, sub: []const u8, v: f32, val: []const u8,
) void {
    const i = @intFromEnum(s);
    a.slider_tracks[i] = f.sliderRow(cid(slider_ctrls[i]), l, sub, v, val);
}

pub fn slInt(
    a: *App, f: *Form, s: Slider, l: []const u8, sub: []const u8,
    cur: u16, lo: f32, span: f32, comptime fmt: []const u8,
) void {
    const v = sliderVal(a, s, (@as(f32, @floatFromInt(cur)) - lo) / span);
    slRow(a, f, s, l, sub, v, f.ui.fmt(fmt, .{@as(u16, @intFromFloat(@round(lo + v * span)))}));
}

pub fn fieldRow(
    a: *App, ui: *Ui, fld: Field, r: Rect, w: f32, cur: []const u8, ph: []const u8,
) void {
    const ed = a.editing == fld;
    const val = if (ed) a.edit_buf[0..a.edit_len] else cur;
    const pre = a.preedit_buf[0..a.preedit_len];
    const id = app_mod.fieldId(fld);
    a.field_rects[@intFromEnum(fld)] = widgets.textField(ui, id, r, w, val, ph, ed, pre, false);
}

pub fn drawCenter(a: *App, f: *Form) void {
    const ui = f.ui;
    const cs = &a.center;
    const s = &cs.values;

    f.section(i18n.t("system.center.weather"));
    _ = f.card(2 * widgets.row_h);
    const city_sub = if (s.place.len > 0) s.place.slice() else "";
    fieldRow(
        a,
        ui,
        .center_city,
        f.row(i18n.t("system.center.city"), city_sub),
        240,
        s.city.slice(),
        "Tokyo",
    );
    const ul = [_][]const u8{ "°C", "°F" };
    f.segRow(chb(.center_unit), i18n.t("system.center.temp_unit"), "", &ul, @intFromEnum(s.unit));
    f.space(24);

    f.section(i18n.t("system.center.sysmon"));
    _ = f.card(widgets.row_h);
    f.stepperRow(
        i18n.t("system.center.gpu"),
        "",
        cid(.center_gpu_prev),
        cid(.center_gpu_next),
        cs.gpuLabel(ui),
    );
    f.space(24);

    f.section("MPD");
    _ = f.card(4 * widgets.row_h);
    f.toggleRow(cid(.center_mpd_toggle), i18n.t("system.center.mpd_enable"), "", s.mpd_enabled);
    const r_mh = f.row(i18n.t("system.center.mpd_host"), "");
    fieldRow(a, ui, .center_mpd_host, r_mh, 220, s.mpd_host.slice(), "127.0.0.1");
    const ptxt = ui.fmt("{d}", .{s.mpd_port});
    fieldRow(
        a,
        ui,
        .center_mpd_port,
        f.row(i18n.t("system.center.mpd_port"), ""),
        120,
        ptxt,
        "6600",
    );
    const r_md = f.row(i18n.t("system.center.music_dir"), "");
    fieldRow(a, ui, .center_music_dir, r_md, 260, s.music_dir.slice(), "/home/user/Music");
    f.space(24);

    f.section(i18n.t("system.center.wallpaper_dirs"));
    const dirs = s.dirSlice();
    _ = f.card(@as(f32, @floatFromInt(dirs.len + 1)) * widgets.row_h);
    for (dirs, 0..) |*d, i| {
        const r = f.rowR(d.slice(), "", 44);
        const x: Rect = .{ .x = r.x + r.w - 30, .y = r.y + (r.h - 28) / 2, .w = 28, .h = 28 };
        _ = ui.button(app_mod.id_center_rm_dir + @as(u32, @intCast(i)), x, theme.r_s);
        ui.icon(ui_mod.centered(x, 14, 14), .close, theme.text_secondary);
    }
    {
        const r = f.rowR(i18n.t("system.center.add_wallpaper_dir"), "", 360);
        const pick_r = widgets.pill(
            ui,
            cid(.pick_wall_dir),
            r,
            i18n.t("system.center.pick_dir"),
            true,
        );
        const r1: Rect = .{ .x = r.x, .y = r.y, .w = r.w - pick_r.w - 8, .h = r.h };
        const add_r = widgets.pill(
            ui,
            cid(.center_add_dir),
            r1,
            i18n.t("system.center.add"),
            false,
        );
        const fr: Rect = .{ .x = r1.x, .y = r1.y, .w = r1.w - add_r.w - 8, .h = r1.h };
        fieldRow(a, ui, .center_new_dir, fr, 200, "", "/home/user/Pictures");
    }
    f.space(24);

    f.section(i18n.t("system.center.tabs"));
    const tabs = [_]center_settings.Tab{ .media, .calendar, .wallpapers, .weather, .system };
    _ = f.card(@as(f32, @floatFromInt(tabs.len)) * widgets.row_h);
    for (tabs) |tab| {
        const idx = @intFromEnum(tab);
        const nm = center_layout.tabName(tab);
        f.toggleRow(app_mod.id_center_tab + idx, nm, "", s.shown(tab));
    }
}

/// The compositor page (plan 2.6). A group of rows is shown when the active
/// driver has the capability of the group. The rows that only one compositor
/// has are a contribution of its driver (`settings.drawExtra`). They are at
/// the end of the page.
pub fn drawCompositor(a: *App, f: *Form) void {
    const caps = caps_gate.caps;
    if (caps.layouts) layoutRows(a, f);
    if (caps.appearance) appearanceRows(a, f);
    caps_gate.call("drawExtra", .{ a, f });
}

fn layoutRows(a: *App, f: *Form) void {
    const cfg = a.model.cfg;
    const hc = cfg.hyprland;
    const has_scroll = caps_gate.caps.layout_scroll;

    _ = caps_gate.card(f, i18n.t("system.hypr.layout"), &.{
        .scroll_follow_focus, .scroll_single_full,
    }, if (has_scroll) 2 else 1);
    const lm3 = [_][]const u8{
        i18n.t("system.hypr.mode_tile"),
        i18n.t("system.hypr.mode_scroll"),
        i18n.t("system.hypr.mode_float"),
    };
    const lm2 = [_][]const u8{
        i18n.t("system.hypr.mode_tile"),
        i18n.t("system.hypr.mode_float"),
    };
    const lm: []const []const u8 = if (has_scroll) &lm3 else &lm2;
    const lm_i: usize = if (has_scroll)
        @intFromEnum(cfg.tiling.mode)
    else if (cfg.tiling.mode == .float) 1 else 0;
    f.segRow(chb(.layout_mode), i18n.t("system.hypr.default_layout"), "", lm, lm_i);
    if (has_scroll) {
        const sc = findNearF64(&model_mod.scroll_col_choices, hc.scroll_column_width);
        f.segRow(
            chb(.scroll_col),
            i18n.t("system.hypr.scroll_col_width"),
            "",
            &model_mod.scroll_col_labels,
            sc,
        );
    }
    const sf = [_][]const u8{
        i18n.t("system.common.off"),
        i18n.t("system.hypr.on_click"),
        i18n.t("system.hypr.always"),
    };
    if (keyOn(.scroll_follow_focus)) f.segRow(
        chb(.scroll_follow),
        i18n.t("system.hypr.scroll_follow"),
        "",
        &sf,
        @min(hc.scroll_follow_focus, 2),
    );
    if (keyOn(.scroll_single_full)) f.toggleRow(
        cid(.hypr_scroll_single),
        i18n.t("system.hypr.scroll_single"),
        "",
        hc.scroll_single_full,
    );
    f.space(24);
}

fn appearanceRows(a: *App, f: *Form) void {
    const ui = f.ui;
    const hc = a.model.cfg.hyprland;
    const gb = caps_gate.card(f, i18n.t("system.hypr.gaps_border"), &.{
        .gaps_in, .gaps_out, .border_size, .border_color, .rounding, .snap,
    }, 0);
    if (keyOn(.gaps_in))
        slInt(a, f, .gaps_in, i18n.t("system.hypr.gaps_in"), "", hc.gaps_in, 0, 24, "{d} px");
    if (keyOn(.gaps_out))
        slInt(a, f, .gaps_out, i18n.t("system.hypr.gaps_out"), "", hc.gaps_out, 0, 36, "{d} px");
    const bs_l = [_][]const u8{ "0", "1", "2", "3", "4" };
    if (keyOn(.border_size)) f.segRow(
        chb(.border_size),
        i18n.t("system.hypr.border_size"),
        "",
        &bs_l,
        @min(hc.border_size, 4),
    );
    const bp_l = [_][]const u8{
        i18n.t("system.hypr.color_gray"),
        i18n.t("system.hypr.color_accent"),
        i18n.t("system.hypr.color_blue"),
        i18n.t("system.hypr.color_green"),
        i18n.t("system.hypr.color_amber"),
    };
    if (keyOn(.border_color)) f.segRow(
        chb(.border_preset),
        i18n.t("system.hypr.border_color"),
        "",
        &bp_l,
        @intFromEnum(hc.border_preset),
    );
    const eff_r = a.model.cfg.effectiveRounding();
    if (keyOn(.rounding))
        slInt(a, f, .rounding, i18n.t("system.hypr.rounding"), "", eff_r, 0, 20, "{d} px");
    if (keyOn(.snap)) f.toggleRow(cid(.hypr_snap), i18n.t("system.hypr.snap"), "", hc.snap);
    if (gb) f.space(24);

    const bs = caps_gate.card(f, i18n.t("system.hypr.blur_shadow"), &.{
        .blur, .blur_size, .blur_passes, .shadow, .shadow_range, .inactive_opacity,
    }, 0);
    if (keyOn(.blur)) f.toggleRow(cid(.hypr_blur), i18n.t("system.hypr.blur"), "", hc.blur);
    if (keyOn(.blur_size))
        slInt(a, f, .blur_size, i18n.t("system.hypr.blur_size"), "", hc.blur_size, 1, 15, "{d}");
    const bp = [_][]const u8{ "1", "2", "3", "4" };
    if (keyOn(.blur_passes)) f.segRow(
        chb(.blur_passes),
        i18n.t("system.hypr.blur_passes"),
        "",
        &bp,
        @min(hc.blur_passes -| 1, 3),
    );
    if (keyOn(.shadow)) f.toggleRow(cid(.hypr_shadow), i18n.t("system.hypr.shadow"), "", hc.shadow);
    if (keyOn(.shadow_range)) slInt(
        a,
        f,
        .shadow_range,
        i18n.t("system.hypr.shadow_range"),
        "",
        hc.shadow_range,
        8,
        52,
        "{d} px",
    );
    const op = sliderVal(a, .inactive_opacity, @floatCast((hc.inactive_opacity - 0.70) / 0.30));
    const op_v = ui.fmt("{d}%", .{@as(u16, @intFromFloat(@round(70.0 + op * 30.0)))});
    if (keyOn(.inactive_opacity))
        slRow(a, f, .inactive_opacity, i18n.t("system.hypr.inactive_opacity"), "", op, op_v);
    if (bs) f.space(24);

    const ai = caps_gate.card(f, i18n.t("system.hypr.anim_input"), &.{
        .animations,           .anim_speed,              .follow_mouse, .cursor_follows_focus,
        .mouse_natural_scroll, .touchpad_natural_scroll, .sensitivity,  .kb_repeat,
    }, 0);
    if (keyOn(.animations))
        f.toggleRow(cid(.hypr_anim), i18n.t("system.hypr.animations"), "", hc.animations);
    const as_l = [_][]const u8{
        i18n.t("system.hypr.speed_fast"),
        i18n.t("system.hypr.speed_normal"),
        i18n.t("system.hypr.speed_slow"),
    };
    if (keyOn(.anim_speed)) f.segRow(
        chb(.anim_speed),
        i18n.t("system.hypr.anim_speed"),
        "",
        &as_l,
        @intFromEnum(hc.anim_speed),
    );
    const fm = [_][]const u8{
        i18n.t("system.common.off"),
        i18n.t("system.hypr.on_hover"),
        i18n.t("system.hypr.on_click"),
    };
    const fm_sub = i18n.t("system.hypr.follow_mouse_sub");
    const fm_n: usize = if (keyOn(.focus_on_click)) 3 else 2;
    if (keyOn(.follow_mouse)) f.segRow(
        chb(.follow_mouse),
        i18n.t("system.hypr.follow_mouse"),
        fm_sub,
        fm[0..fm_n],
        if (hc.follow_mouse < fm_n) hc.follow_mouse else 0,
    );
    const cf_sub = i18n.t("system.hypr.cursor_follows_sub");
    if (keyOn(.cursor_follows_focus)) f.toggleRow(
        cid(.hypr_cursor_follows),
        i18n.t("system.hypr.cursor_follows"),
        cf_sub,
        hc.cursor_follows_focus,
    );
    if (keyOn(.mouse_natural_scroll)) f.toggleRow(
        cid(.hypr_mouse_nat),
        i18n.t("system.hypr.mouse_natural"),
        "",
        hc.mouse_natural_scroll,
    );
    if (keyOn(.touchpad_natural_scroll)) f.toggleRow(
        cid(.hypr_tp_nat),
        i18n.t("system.hypr.touchpad_natural"),
        "",
        hc.touchpad_natural_scroll,
    );
    const sn = sliderVal(a, .sensitivity, @floatCast((hc.sensitivity + 0.8) / 1.6));
    if (keyOn(.sensitivity)) slRow(
        a,
        f,
        .sensitivity,
        i18n.t("system.hypr.sensitivity"),
        "",
        sn,
        ui.fmt("{d:.2}", .{-0.8 + sn * 1.6}),
    );
    const rep = model_mod.indexOf(u16, &model_mod.repeat_rates, hc.kb_repeat_rate);
    const rl = &model_mod.repeat_labels;
    if (keyOn(.kb_repeat))
        f.segRow(chb(.kb_repeat), i18n.t("system.hypr.repeat_rate"), "", rl, rep);
    if (ai) f.space(24);
}

fn drawAudioDevs(
    ui: *Ui, f: *Form, items: []const audio_mod.Sink, base: u32,
    on_ico: ui_mod.Icon, off_ico: ui_mod.Icon, empty_lbl: []const u8,
) void {
    _ = f.card(@as(f32, @floatFromInt(@max(items.len, 1))) * widgets.row_h);
    if (items.len == 0) {
        _ = f.row(empty_lbl, i18n.t("system.sound.check_service"));
        return;
    }
    for (items, 0..) |*s, i| {
        const r = f.rowH("", "", widgets.row_h);
        if (!widgets.visible(ui, r.y, r.h)) continue;
        const hit: Rect = .{ .x = r.x - 8, .y = r.y + 4, .w = r.w + 16, .h = r.h - 8 };
        _ = ui.button(base + @as(u32, @intCast(i)), hit, theme.r_s);
        const ic = if (s.default) on_ico else off_ico;
        const icol = if (s.default) theme.accent else theme.text_secondary;
        ui.icon(.{ .x = r.x, .y = r.y + 19, .w = 18, .h = 18 }, ic, icol);
        const lr: Rect = .{ .x = r.x + 28, .y = r.y + 9, .w = r.w - 64, .h = 18 };
        const sr: Rect = .{ .x = r.x + 28, .y = r.y + 29, .w = r.w - 64, .h = 16 };
        const tc = if (s.default) theme.text_primary else theme.text_secondary;
        const dn = s.displayName();
        ui.fitted(lr, dn, theme.body, tc, if (s.default) .medium else .regular, .start);
        ui.fitted(sr, s.name.slice(), theme.caption, theme.text_tertiary, .regular, .start);
        if (s.default) {
            const cr: Rect = .{ .x = r.x + r.w - 20, .y = r.y + 20, .w = 16, .h = 16 };
            ui.icon(cr, .check, theme.accent);
        }
    }
}

fn drawOsdGridRow(a: *App, f: *Form) void {
    const r = f.rowFull(
        i18n.t("system.sound.osd_pos"),
        i18n.t("system.sound.osd_pos_sub"),
        84,
        0,
        120,
    );
    if (!widgets.visible(f.ui, r.y, r.h)) return;
    const ui = f.ui;
    const cur: u8 = @intFromEnum(a.model.cfg.osd.anchor);
    const box: Rect = .{ .x = r.x + r.w - 108, .y = r.y + 8, .w = 108, .h = 68 };
    ui.boxEdge(0, box, 8, theme.inner_shadow, theme.outline);
    const cw: f32 = (box.w - 16) / 3.0;
    const ch: f32 = (box.h - 14) / 3.0;
    var i: u8 = 0;
    while (i < 9) : (i += 1) {
        const col: f32 = @floatFromInt(i % 3);
        const row: f32 = @floatFromInt(i / 3);
        const cell: Rect = .{
            .x = box.x + 6 + col * (cw + 2),
            .y = box.y + 5 + row * (ch + 2),
            .w = cw,
            .h = ch,
        };
        const id = app_mod.id_osd_anchor + i;
        const on = cur == i;
        const bg = if (on)
            theme.alpha(theme.accent, 0.34)
        else if (ui.hover == id)
            theme.hover
        else
            theme.card_hover;
        const ed = if (on) theme.accent else theme.outline;
        ui.boxEdge(0, cell, 4, bg, ed);
        ui.hit(cell, id);
        if (on) ui.box(0, ui_mod.centered(cell, 8, 4), 2, theme.accent);
    }
}

pub fn drawSound(a: *App, f: *Form) void {
    const ui = f.ui;
    const au = &a.audio;
    f.sectionButton(
        i18n.t("system.sound.output"),
        cid(.audio_refresh),
        i18n.t("system.common.refresh"),
    );
    _ = f.card(3 * widgets.row_h + 84);
    const v = sliderVal(a, .audio_out, std.math.clamp(au.volume / 1.5, 0, 1));
    const sub = if (au.known) "" else i18n.t("system.sound.no_pipewire");
    const ov = ui.fmt("{d}%", .{@as(u16, @intFromFloat(@round(v * 150.0)))});
    slRow(a, f, .audio_out, i18n.t("system.sound.out_volume"), sub, v, ov);
    f.toggleRow(cid(.audio_out_mute), i18n.t("system.sound.out_mute"), "", au.muted);
    f.toggleRow(cid(.audio_osd), i18n.t("system.sound.osd"), "", a.model.cfg.sound.osd_enabled);
    drawOsdGridRow(a, f);
    f.space(24);

    f.section(i18n.t("system.sound.out_devices"));
    drawAudioDevs(
        ui,
        f,
        au.sinks[0..au.sink_n],
        app_mod.id_sink,
        .speaker,
        .volume_low,
        i18n.t("system.sound.no_out_devices"),
    );
    f.space(24);

    f.section(i18n.t("system.sound.app_volume"));
    _ = f.card(@as(f32, @floatFromInt(@max(au.stream_n, 1))) * widgets.row_h);
    if (au.stream_n == 0) {
        _ = f.row(i18n.t("system.sound.no_streams"), i18n.t("system.sound.no_streams_sub"));
    } else {
        for (au.streams[0..au.stream_n], 0..) |*st, i| {
            const st_sub = if (st.media.len > 0)
                st.media.slice()
            else
                i18n.fmt(ui, "system.sound.node", .{st.id});
            const title = if (st.app.len > 0) st.app.slice() else i18n.t("system.sound.app_audio");
            const r = f.rowR(title, st_sub, 308);
            if (!widgets.visible(ui, r.y, r.h)) continue;
            const norm = if (a.drag_stream != null and a.drag_stream.? == i)
                a.drag_stream_val
            else
                std.math.clamp(st.volume / 1.5, 0, 1);
            const pct: u16 = @intFromFloat(@round(norm * 150.0));
            const sl_r: Rect = .{ .x = r.x, .y = r.y, .w = r.w - 36, .h = r.h };
            const sid = app_mod.id_stream_slider + @as(u32, @intCast(i));
            a.stream_tracks[i] = widgets.slider(ui, sid, sl_r, norm, ui.fmt("{d}%", .{pct}));
            const mr: Rect = .{ .x = r.x + r.w - 30, .y = r.y + (r.h - 30) / 2, .w = 30, .h = 30 };
            const bg = if (st.muted) theme.alpha(theme.destructive, 0.22) else theme.card_hover;
            const edge = if (st.muted) theme.alpha(theme.destructive, 0.50) else theme.outline;
            ui.boxEdge(0, mr, theme.r_s, bg, edge);
            _ = ui.button(app_mod.id_stream_mute + @as(u32, @intCast(i)), mr, theme.r_s);
            const mic: ui_mod.Icon = if (st.muted) .volume_mute else .speaker;
            const mcol = if (st.muted) theme.destructive else theme.text_primary;
            ui.icon(ui_mod.centered(mr, 18, 18), mic, mcol);
        }
    }
    f.space(24);

    f.section(i18n.t("system.sound.input"));
    _ = f.card(2 * widgets.row_h);
    const mv = sliderVal(a, .audio_in, std.math.clamp(au.mic_volume / 1.5, 0, 1));
    const msub = if (au.mic_known) "" else i18n.t("system.sound.no_input");
    const iv = ui.fmt("{d}%", .{@as(u16, @intFromFloat(@round(mv * 150.0)))});
    slRow(a, f, .audio_in, i18n.t("system.sound.mic_volume"), msub, mv, iv);
    f.toggleRow(cid(.audio_in_mute), i18n.t("system.sound.mic_mute"), "", au.mic_muted);
    f.space(24);

    f.section(i18n.t("system.sound.in_devices"));
    drawAudioDevs(
        ui,
        f,
        au.sources[0..au.source_n],
        app_mod.id_source,
        .mic,
        .mic_off,
        i18n.t("system.sound.no_in_devices"),
    );
    f.space(24);

    f.section(i18n.t("system.sound.cards"));
    if (au.card_n == 0) {
        _ = f.card(widgets.row_h);
        _ = f.row(i18n.t("system.sound.no_cards"), i18n.t("system.sound.no_cards_sub"));
    } else {
        const inner_w = f.w - 2 * widgets.pad;
        for (au.cards[0..au.card_n], 0..) |*card, ci| {
            const profs = card.profiles[0..card.profile_n];
            const rows = measureChipRows(ui, profs, inner_w);
            const card_h: f32 = 58 + @as(f32, @floatFromInt(rows)) * 34;
            const cr = f.card(card_h);
            f.y += card_h;
            if (widgets.visible(ui, cr.y, cr.h)) {
                const lx = cr.x + widgets.pad;
                const tr: Rect = .{ .x = lx, .y = cr.y + 12, .w = inner_w * 0.52, .h = 18 };
                const ar: Rect = .{ .x = tr.x + tr.w, .y = tr.y, .w = inner_w * 0.48, .h = 18 };
                const cn = if (card.desc.len > 0)
                    card.displayName()
                else
                    i18n.t("system.sound.card_fallback");
                ui.fitted(tr, cn, theme.body, theme.text_primary, .bold, .start);
                const al = i18n.fmt(ui, "system.sound.card_active", .{card.activeProfileDesc()});
                ui.fitted(ar, al, theme.footnote, theme.accent, .medium, .end);
                var cx: f32 = lx;
                var cy: f32 = cr.y + 42;
                const max_x = cr.x + cr.w - widgets.pad;
                for (profs, 0..) |*p, pi| {
                    const plbl = p.displayName();
                    const tw = ui.textWidth(plbl, theme.footnote, .medium) + 22;
                    const pw = @min(inner_w, @max(@as(f32, 64), tw));
                    if (cx > lx and cx + pw > max_x) {
                        cx = lx;
                        cy += 34;
                    }
                    const off: u32 = @intCast(ci * max_profiles + pi);
                    const cb: Rect = .{ .x = cx, .y = cy, .w = pw, .h = 28 };
                    const act = p.index == card.active_index;
                    widgets.chip(ui, app_mod.id_card_profile + off, cb, plbl, act);
                    cx += pw + 6;
                }
            }
            if (ci + 1 < au.card_n) f.space(12);
        }
    }
}

fn measureChipRows(ui: *Ui, profiles: []const audio_mod.Profile, inner_w: f32) usize {
    if (profiles.len == 0) return 1;
    var rows: usize = 1;
    var x: f32 = 0;
    for (profiles) |*p| {
        const tw = ui.textWidth(p.displayName(), theme.footnote, .medium) + 22;
        const pw = @min(inner_w, @max(@as(f32, 64), tw));
        if (x > 0 and x + pw > inner_w) {
            rows += 1;
            x = pw + 6;
        } else x += pw + 6;
    }
    return rows;
}

pub fn drawNetwork(a: *App, f: *Form) void {
    const ui = f.ui;
    const n = &a.net;
    const pw_ssid = a.pw_ssid.slice();
    f.section(i18n.t("system.net.status"));
    _ = f.card(2 * widgets.row_h);
    const title = if (!n.known)
        i18n.t("system.net.no_nm")
    else if (n.kind == .none)
        i18n.t("system.common.not_connected")
    else
        n.connection.slice();
    const detail = switch (n.kind) {
        .ethernet => if (n.ip.len > 0)
            i18n.fmt(ui, "system.net.wired_ip", .{ n.device.slice(), n.ip.slice() })
        else
            i18n.fmt(ui, "system.net.wired", .{n.device.slice()}),
        .wifi => if (n.ip.len > 0)
            ui.fmt("Wi-Fi · {d}% · {s}", .{ n.signal, n.ip.slice() })
        else
            ui.fmt("Wi-Fi · {d}%", .{n.signal}),
        .none => if (n.status.len > 0) n.status.slice() else i18n.t("system.net.none_sub"),
    };
    const r0 = f.rowR(title, detail, 100);
    if (n.kind != .none) _ = widgets.pill(
        ui,
        cid(.net_disconnect),
        r0,
        i18n.t("system.net.disconnect"),
        false,
    );
    f.toggleRow(cid(.net_wifi), "Wi-Fi", "", n.wifi_enabled);
    f.space(24);

    if (pw_ssid.len > 0) {
        f.section(i18n.fmt(ui, "system.net.connect_to", .{pw_ssid}));
        _ = f.card(2 * widgets.row_h);
        const pr = f.row(i18n.t("system.net.password"), i18n.t("system.net.password_sub"));
        const ey = pr.y + (pr.h - 28) / 2;
        const eye_r: Rect = .{ .x = pr.x + pr.w - 30, .y = ey, .w = 28, .h = 28 };
        _ = ui.button(cid(.net_pw_eye), eye_r, theme.r_s);
        const eic: ui_mod.Icon = if (a.pw_show) .eye else .eye_off;
        const ecol = if (a.pw_show) theme.accent else theme.text_secondary;
        ui.icon(ui_mod.centered(eye_r, 16, 16), eic, ecol);
        const frow: Rect = .{ .x = pr.x, .y = pr.y, .w = pr.w - 38, .h = pr.h };
        const val = if (a.editing == .wifi_password) a.edit_buf[0..a.edit_len] else "";
        a.field_rects[@intFromEnum(Field.wifi_password)] = widgets.textField(
            ui,
            app_mod.fieldId(.wifi_password),
            frow,
            260,
            val,
            i18n.t("system.net.password_hint"),
            a.editing == .wifi_password,
            a.preedit_buf[0..a.preedit_len],
            !a.pw_show,
        );
        const net_sub = if (n.status.len > 0)
            n.status.slice()
        else
            i18n.t("system.net.saved_by_nm");
        const orow = f.row(i18n.t("system.net.actions"), net_sub);
        const cb = widgets.pill(ui, cid(.net_pw_connect), orow, i18n.t("system.net.connect"), true);
        const cr: Rect = .{ .x = orow.x, .y = orow.y, .w = orow.w - cb.w - 8, .h = orow.h };
        _ = widgets.pill(ui, cid(.net_pw_cancel), cr, i18n.t("system.common.cancel"), false);
        f.space(24);
    }

    const shdr = if (n.scanning)
        i18n.t("system.net.nearby_scanning")
    else
        i18n.t("system.net.nearby");
    f.sectionButton(shdr, cid(.net_scan), i18n.t("system.net.rescan"));
    const row_h: f32 = 48;
    const count = if (!n.wifi_enabled) 1 else @max(n.ap_n, 1);
    _ = f.card(@as(f32, @floatFromInt(count)) * row_h);
    if (!n.wifi_enabled) {
        _ = f.rowH(i18n.t("system.net.wifi_off"), i18n.t("system.net.wifi_off_sub"), row_h);
        return;
    }
    if (n.ap_n == 0) {
        _ = f.rowH(
            if (n.scanning) i18n.t("system.net.scanning") else i18n.t("system.net.no_networks"),
            i18n.t("system.net.no_networks_sub"),
            row_h,
        );
        return;
    }
    for (n.aps[0..n.ap_n], 0..) |*ap, i| {
        const r = f.rowH("", "", row_h);
        if (!widgets.visible(ui, r.y, r.h)) continue;
        const hit: Rect = .{ .x = r.x - 8, .y = r.y + 4, .w = r.w + 16, .h = r.h - 8 };
        _ = ui.button(app_mod.id_ap + @as(u32, @intCast(i)), hit, theme.r_s);
        const str: f32 = @as(f32, @floatFromInt(ap.signal)) / 100.0;
        const bc = if (ap.active) theme.accent else theme.text_primary;
        const wc = theme.alpha(bc, 0.35 + 0.65 * str);
        ui.icon(.{ .x = r.x, .y = r.y + 15, .w = 18, .h = 18 }, .wifi, wc);
        const nr: Rect = .{ .x = r.x + 28, .y = r.y, .w = r.w - 150, .h = r.h };
        ui.fitted(nr, ap.name(), theme.body, bc, if (ap.active) .bold else .regular, .start);
        const rt = if (ap.active)
            i18n.fmt(ui, "system.net.connected_signal", .{ap.signal})
        else
            ui.fmt("{d}%", .{ap.signal});
        const rr: Rect = .{ .x = r.x + r.w - 118, .y = r.y, .w = 90, .h = r.h };
        const rc = if (ap.active) theme.accent else theme.text_secondary;
        ui.label(rr, rt, theme.footnote, rc, .medium, .end);
        if (ap.secure) {
            const lr: Rect = .{ .x = r.x + r.w - 20, .y = r.y + 16, .w = 15, .h = 15 };
            ui.icon(lr, .lock, theme.text_tertiary);
        }
    }
}

pub fn drawNotifications(a: *App, f: *Form) void {
    const cfg = a.model.cfg.notifications;
    f.section(i18n.t("system.notify.title"));
    _ = f.card(2 * widgets.row_h);
    f.toggleRow(cid(.dnd), i18n.t("system.notify.dnd"), "", cfg.dnd);
    const ts = model_mod.indexOf(u32, &model_mod.timeout_choices, cfg.timeout_ms);
    f.segRow(chb(.timeout), i18n.t("system.notify.timeout"), "", &model_mod.timeout_labels, ts);
}

pub fn drawLockPage(a: *App, f: *Form) void {
    const cfg = a.model.cfg.lock;
    const pwr = a.model.cfg.power;
    const ui = f.ui;
    f.section(i18n.t("system.lock.power"));
    const show_hold = pwr.mode == .hold;
    _ = f.card((if (show_hold) @as(f32, 2) else 1) * widgets.row_h);
    const pm = [_][]const u8{
        i18n.t("system.lock.power_hold"),
        i18n.t("system.lock.power_confirm"),
        i18n.t("system.lock.power_now"),
    };
    f.segRowR(
        chb(.power_mode),
        i18n.t("system.lock.power_mode"),
        "",
        220,
        &pm,
        @intFromEnum(pwr.mode),
    );
    if (show_hold) {
        const hms = std.math.clamp(pwr.hold_ms, 500, 5000) - 500;
        const v = sliderVal(a, .power_hold_ms, @as(f32, @floatFromInt(hms)) / 4500.0);
        const sec = 0.5 + @as(f32, @floatFromInt(@as(u16, @intFromFloat(@round(v * 9.0))))) * 0.5;
        const sv = i18n.fmt(ui, "system.lock.seconds", .{sec});
        slRow(a, f, .power_hold_ms, i18n.t("system.lock.hold_time"), "", v, sv);
    }
    f.space(24);
    f.section(i18n.t("system.lock.idle"));
    _ = f.card(2 * widgets.row_h);
    const la = model_mod.indexOf(f64, &model_mod.lock_choices, cfg.lock_after_min);
    f.segRow(chb(.lock_after), i18n.t("system.lock.auto_lock"), "", &model_mod.lock_labels, la);
    const so = model_mod.indexOf(f64, &model_mod.off_choices, cfg.screen_off_after_min);
    f.segRow(chb(.screen_off), i18n.t("system.lock.screen_off"), "", &model_mod.off_labels, so);
    f.space(24);
    f.section(i18n.t("system.lock.screen"));
    _ = f.card(widgets.row_h);
    const sharp_sub = i18n.t("system.lock.sharp_wallpaper_sub");
    const sharp_label = i18n.t("system.lock.sharp_wallpaper");
    f.toggleRow(cid(.lock_sharp), sharp_label, sharp_sub, cfg.sharp_wallpaper);
    f.space(24);
    f.section(i18n.t("system.lock.session"));
    _ = f.card(widgets.row_h);
    const sk = if (files.exists("/run/seatd.sock")) "seatd" else if (files.exists(
        "/run/systemd/seats",
    )) "elogind" else i18n.t("system.lock.unknown");
    widgets.valueText(ui, f.row(i18n.t("system.lock.session_manager"), ""), sk);
    f.space(16);
}

fn megabytes(ui: *Ui, kib: u64) []const u8 {
    return ui.fmt("{d:.1} MB", .{@as(f64, @floatFromInt(kib)) / 1024});
}

pub fn drawResources(a: *App, f: *Form) void {
    const ui = f.ui;
    f.section(i18n.t("system.res.shell"));
    if (a.shell_report) |r| {
        const gap: f32 = 12;
        const tw = (f.w - 2 * gap) / 3;
        const psub = i18n.fmt(ui, "system.res.anon", .{megabytes(ui, r.pss_anon_kib)});
        const gsub = ui.fmt("GTT {s}", .{megabytes(ui, r.gtt_kib)});
        const tiles = [_]struct { name: []const u8, kib: u64, sub: []const u8 }{
            .{
                .name = "RSS",
                .kib = r.rss_kib,
                .sub = i18n.fmt(ui, "system.res.threads", .{r.threads}),
            },
            .{ .name = "PSS", .kib = r.pss_kib, .sub = psub },
            .{ .name = i18n.t("system.res.vram"), .kib = r.vram_kib, .sub = gsub },
        };
        for (tiles, 0..) |t, i| {
            const tx = f.x + @as(f32, @floatFromInt(i)) * (tw + gap);
            const tr: Rect = .{ .x = tx, .y = f.y, .w = tw, .h = 104 };
            ui.boxEdge(0, tr, theme.r_m, theme.card, theme.outline);
            const r1: Rect = .{ .x = tx + 16, .y = tr.y + 14, .w = tw - 32, .h = 16 };
            const r2: Rect = .{ .x = tx + 16, .y = tr.y + 34, .w = tw - 32, .h = 34 };
            const r3: Rect = .{ .x = tx + 16, .y = tr.y + 74, .w = tw - 32, .h = 16 };
            ui.label(r1, t.name, theme.footnote, theme.text_secondary, .medium, .start);
            ui.label(r2, megabytes(ui, t.kib), 26, theme.text_primary, .bold, .start);
            ui.fitted(r3, t.sub, theme.footnote, theme.text_tertiary, .regular, .start);
        }
        f.space(124);
    } else {
        _ = f.card(widgets.row_h);
        _ = f.row(i18n.t("system.res.no_answer"), i18n.t("system.res.no_answer_sub"));
        f.space(20);
    }
    _ = f.card(2 * widgets.row_h);
    const sub = if (a.status.len > 0) a.status.slice() else "";
    _ = widgets.pill(
        ui,
        cid(.trim),
        f.rowR(i18n.t("system.res.trim"), sub, 90),
        i18n.t("system.res.trim_button"),
        false,
    );
    const mr = f.rowR(i18n.t("system.res.settings"), "", 100);
    widgets.valueText(ui, mr, megabytes(ui, memory.rssKib()));
    f.space(24);

    const rc = a.model.cfg.resources;
    f.section(i18n.t("system.res.gpu_card"));
    _ = f.card(2 * widgets.row_h);
    f.toggleRow(cid(.res_show_gpu), i18n.t("system.res.show_gpu"), "", rc.show_gpu);
    f.toggleRow(cid(.res_show_vram), i18n.t("system.res.show_vram"), "", rc.show_vram);
    f.space(24);

    const is_cmd = rc.opener == .command;
    f.section(i18n.t("system.res.sysmon"));
    _ = f.card(@as(f32, @floatFromInt(if (is_cmd) @as(usize, 3) else 1)) * widgets.row_h);
    const ol = [_][]const u8{
        i18n.t("system.res.opener_command"),
        i18n.t("system.res.opener_dashboard"),
    };
    f.segRowR(
        chb(.sysmon_opener),
        i18n.t("system.res.opener"),
        "",
        200,
        &ol,
        @intFromEnum(rc.opener),
    );
    if (is_cmd) {
        const cr = f.rowR(i18n.t("system.res.command"), "", 330);
        const ob = widgets.pill(ui, cid(.sysmon_open_now), cr, i18n.t("system.res.run"), false);
        const fr: Rect = .{ .x = cr.x, .y = cr.y, .w = cr.w - ob.w - 8, .h = cr.h };
        fieldRow(a, ui, .sysmon_cmd, fr, 240, rc.command.slice(), "ghostty -e htop");
        const pr = f.row(i18n.t("system.res.presets"), "");
        var rx = pr.x + pr.w;
        var pi: usize = app_mod.sysmon_presets.len;
        while (pi > 0) {
            pi -= 1;
            const sp = app_mod.sysmon_presets[pi];
            const on = rc.command.eqlStr(sp.cmd);
            const pw = ui.textWidth(sp.label, theme.footnote, .medium) + 22;
            rx -= pw;
            const b: Rect = .{ .x = rx, .y = pr.y + (pr.h - 28) / 2, .w = pw, .h = 28 };
            widgets.chip(ui, app_mod.id_sysmon_preset + @as(u32, @intCast(pi)), b, sp.label, on);
            rx -= 6;
        }
    }
    f.space(16);
}

pub fn drawAbout(a: *App, f: *Form) void {
    const ui = f.ui;
    const prof = a.model.cfg.profile;
    const head: Rect = .{ .x = f.x, .y = f.y, .w = f.w, .h = 64 };
    app_mod.drawMascot(a, ui, .{ .x = head.x, .y = head.y, .w = 64, .h = 64 });
    const h1: Rect = .{ .x = head.x + 80, .y = head.y + 8, .w = head.w - 80, .h = 24 };
    const h2: Rect = .{ .x = head.x + 80, .y = head.y + 36, .w = head.w - 80, .h = 18 };
    ui.label(h1, i18n.t("system.about.name"), theme.title2, theme.text_primary, .bold, .start);
    const ver = i18n.fmt(ui, "system.about.version", .{app_mod.version});
    ui.label(h2, ver, theme.body, theme.text_secondary, .regular, .start);
    f.space(88);

    f.section(i18n.t("system.about.profile"));
    _ = f.card(widgets.row_h);
    const dname = if (prof.display_name.len > 0)
        prof.display_name.slice()
    else
        proc.env("USER", i18n.t("system.about.user"));
    var ubuf: [160]u8 = undefined;
    const gh = config.githubUrl(&ubuf, prof.github.slice());
    const psub = gh orelse (if (prof.avatar_path.len > 0)
        prof.avatar_path.slice()
    else
        i18n.t("system.about.profile_sub"));
    const pr = f.rowR(dname, psub, 128);
    if (gh != null) _ = widgets.pill(
        ui,
        cid(.profile_open_github),
        pr,
        i18n.t("system.about.open_github"),
        false,
    );
    f.space(24);

    f.section(i18n.t("system.about.licenses"));
    _ = f.card(4 * widgets.row_h);
    _ = f.row(i18n.t("system.about.name"), i18n.t("system.about.license_calico"));
    _ = f.row("zui", i18n.t("system.about.license_zui"));
    _ = f.row("FreeType", i18n.t("system.about.license_freetype"));
    _ = f.row(i18n.t("system.about.weather_data"), "Open-Meteo.com · CC BY 4.0");
    f.space(24);

    f.section(i18n.t("system.about.credits"));
    _ = f.card(3 * widgets.row_h);
    _ = f.row("Materia-dark-trans-compact-wal", i18n.t("system.about.gtk_theme"));
    _ = f.row(i18n.t("system.about.source"), "codeberg.org/Yulliil/Materia-dark-trans-compact-wal");
    _ = f.row(i18n.t("system.about.thanks"), i18n.t("system.about.materia_credit"));
    f.space(24);

    f.section(i18n.t("system.about.settings_file"));
    _ = f.card(widgets.row_h);
    const home = proc.env("HOME", "");
    const shown = if (home.len > 1 and std.mem.startsWith(u8, a.model.path, home))
        ui.fmt("~{s}", .{a.model.path[home.len..]})
    else
        a.model.path;
    _ = widgets.pill(
        ui,
        cid(.open_file),
        f.rowR("shell.toml", shown, 90),
        i18n.t("system.common.open"),
        false,
    );
}

pub fn findNearF64(choices: []const f64, val: f64) ?usize {
    for (choices, 0..) |v, i| if (@abs(v - val) < 0.02) return i;
    return null;
}

pub fn findOptF64(choices: []const ?f64, val: ?f64) ?usize {
    for (choices, 0..) |v, i| {
        if (v == null and val == null) return i;
        if (v != null and val != null and @abs(v.? - val.?) < 0.02) return i;
    }
    return null;
}
