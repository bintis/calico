// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Primary shell settings pages: Appearance, Bar, Dock, and Desktop.
const std = @import("std");
const theme = @import("../theme.zig");
const clock = @import("../core/clock.zig");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const proc = @import("../core/proc.zig");
const ui_mod = @import("../ui/ui.zig");
const wallpaper_mod = @import("../services/wallpaper.zig");
const model_mod = @import("model.zig");
const desktop_icons = @import("../surfaces/desktop_icons.zig");
const bar_shape = @import("../surfaces/bar_shape.zig");
const shape_board = @import("shape_board.zig");
const plugins_mod = @import("../services/plugins.zig");
const wall_provider = @import("../services/wallpaper_provider.zig");
const tray_mod = @import("../services/tray.zig");
const widgets = @import("widgets.zig");
const color_picker = @import("color_picker.zig");
const pages_sys = @import("pages_sys.zig");
const pages_bar = @import("pages_bar.zig");
const caps_gate = @import("caps_gate.zig");
const keyOn = caps_gate.applies;
const pages_widgets = @import("pages_widgets.zig");
const pages_launcher = @import("pages_launcher.zig");
const app_mod = @import("app.zig");

const App = app_mod.App;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Form = widgets.Form;
const Field = pages_sys.Field;
const Slider = pages_sys.Slider;
const runner = @import("../services/runner.zig");

/// Chip ids of the script terminal: Auto, then one per known terminal.
pub const id_term_pick: u32 = 0x9C0;
/// Bit i: runner.terminals[i] is installed. Found once per process.
var term_mask: ?u16 = null;

/// The terminal for scripts ([desktop] terminal). The field takes "auto", a
/// terminal name, or a custom command. The chips set "auto" or a known name.
fn scriptTerminal(a: *App, f: *Form) void {
    const ui = f.ui;
    const cur = a.model.cfg.desktop.terminal.slice();
    const trimmed = std.mem.trim(u8, cur, " \t");
    const auto = trimmed.len == 0 or std.mem.eql(u8, trimmed, "auto");
    const mask = term_mask orelse blk: {
        var m: u16 = 0;
        for (runner.terminals, 0..) |t, i| {
            if (runner.installed(t.name)) m |= @as(u16, 1) << @intCast(i);
        }
        term_mask = m;
        break :blk m;
    };
    f.section(i18n.t("settings.desktop.script_terminal"));
    _ = f.card(2 * widgets.row_h);
    const r = f.rowR(i18n.t("settings.desktop.script_terminal_sub"), "", 260);
    const ph = i18n.t("settings.desktop.terminal_placeholder");
    pages_sys.fieldRow(a, ui, .script_terminal, r, 240, cur, ph);
    const cr = f.rowH("", "", widgets.row_h);
    var x = cr.x;
    for (0..runner.terminals.len + 1) |i| {
        if (i > 0 and mask & (@as(u16, 1) << @intCast(i - 1)) == 0) continue;
        const auto_label = i18n.t("settings.desktop.terminal_auto");
        const label = if (i == 0) auto_label else runner.terminals[i - 1].name;
        const on = if (i == 0) auto else std.mem.eql(u8, trimmed, label);
        const w = @max(64, ui.textWidth(label, theme.footnote, .medium) + 24);
        if (x + w > cr.x + cr.w) break;
        const b: Rect = .{ .x = x, .y = cr.y + (cr.h - 28) / 2, .w = w, .h = 28 };
        widgets.chip(ui, id_term_pick + @as(u32, @intCast(i)), b, label, on);
        x += w + 8;
    }
}

/// Handle a script terminal chip. Returns false for other ids.
pub fn clickTerminal(a: *App, id: u32) bool {
    if (id < id_term_pick or id > id_term_pick + runner.terminals.len) return false;
    const name = if (id == id_term_pick) "" else runner.terminals[id - id_term_pick - 1].name;
    a.model.setString("desktop", "terminal", name);
    return true;
}

/// The transparency card: shell glass (opacity, rim, wallpaper tint) and the
/// Hyprland background blur. The dark theme is opaque, so it has no opacity row.
fn glassSection(a: *App, f: *Form, show_opacity: bool) void {
    const ui = f.ui;
    const ap = a.model.cfg.appearance;
    const hc = a.model.cfg.hyprland;
    const cid = app_mod.controlId;
    const chb = app_mod.choiceBase;
    const native_row = keyOn(.blur) and hc.blur and caps_gate.caps.native_layer_blur;
    _ = caps_gate.card(f, i18n.t("settings.appearance.glass"), &.{
        .blur, .blur_size, .blur_passes, .blur_vibrancy, .blur_noise,
    }, @as(usize, if (show_opacity) 3 else 2) + @intFromBool(native_row));
    if (show_opacity) {
        const cur_v = @as(f32, @floatFromInt(ap.glass_opacity -| 20)) / 80.0;
        const v = if (a.drag_slider == .glass_opacity) a.drag_val else cur_v;
        const pct: u8 = 20 + @as(u8, @intFromFloat(@round(v * 80.0)));
        pages_sys.slRow(
            a,
            f,
            .glass_opacity,
            i18n.t("settings.appearance.opacity"),
            "",
            v,
            ui.fmt("{d}%", .{pct}),
        );
    }
    pctRow(a, f, .glass_rim, i18n.t("settings.appearance.rim"), ap.glass_rim);
    pctRow(a, f, .glass_tint, i18n.t("settings.appearance.tint"), ap.glass_tint);
    if (keyOn(.blur)) f.toggleRow(cid(.hypr_blur), i18n.t("settings.appearance.blur"), "", hc.blur);
    if (native_row) f.toggleRow(
        cid(.native_blur),
        i18n.t("settings.appearance.native_blur"),
        i18n.t("settings.appearance.native_blur_sub"),
        hc.native_blur,
    );
    if (keyOn(.blur_size)) pages_sys.slInt(
        a,
        f,
        .blur_size,
        i18n.t("settings.appearance.blur_size"),
        "",
        hc.blur_size,
        1,
        15,
        "{d}",
    );
    const bp = [_][]const u8{ "1", "2", "3", "4" };
    if (keyOn(.blur_passes)) f.segRow(
        chb(.blur_passes),
        i18n.t("settings.appearance.blur_passes"),
        "",
        &bp,
        @min(hc.blur_passes -| 1, 3),
    );
    const vib_cur: f32 = @floatCast(std.math.clamp(hc.blur_vibrancy, 0.0, 1.0));
    const vib = if (a.drag_slider == .blur_vibrancy) a.drag_val else vib_cur;
    if (keyOn(.blur_vibrancy)) pages_sys.slRow(
        a,
        f,
        .blur_vibrancy,
        i18n.t("settings.appearance.vibrancy"),
        "",
        vib,
        ui.fmt("{d}%", .{@as(u16, @intFromFloat(@round(vib * 100.0)))}),
    );
    const noise_cur: f32 = @floatCast(std.math.clamp(hc.blur_noise / 0.1, 0.0, 1.0));
    const noise = if (a.drag_slider == .blur_noise) a.drag_val else noise_cur;
    if (keyOn(.blur_noise)) pages_sys.slRow(
        a,
        f,
        .blur_noise,
        i18n.t("settings.appearance.noise"),
        "",
        noise,
        ui.fmt("{d:.1}%", .{noise * 10.0}),
    );
    f.space(24);
}

/// A 0-200 % slider row for a u8 appearance value.
fn pctRow(a: *App, f: *Form, s: Slider, label: []const u8, cur: u8) void {
    const cur_v = @as(f32, @floatFromInt(@min(cur, 200))) / 200.0;
    const v = if (a.drag_slider == s) a.drag_val else cur_v;
    const pct: u16 = @intFromFloat(@round(v * 200.0));
    pages_sys.slRow(a, f, s, label, "", v, f.ui.fmt("{d}%", .{pct}));
}

pub fn appearance(a: *App, f: *Form) void {
    const cfg = a.model.cfg;
    const ap = cfg.appearance;
    const ui = f.ui;
    const cid = app_mod.controlId;
    const chb = app_mod.choiceBase;

    f.section(i18n.t("settings.appearance.theme"));
    const show_opacity = ap.theme != .dark;
    _ = f.card(6 * widgets.row_h);
    const lang_l = model_mod.texts(&app_mod.language_keys);
    const lang_i = app_mod.languageIndex(ap.language);
    f.segRowR(chb(.language), i18n.t("settings.appearance.language"), "", 420, &lang_l, lang_i);
    const th_i = app_mod.themeModeIndex(ap.theme);
    f.segRowR(
        chb(.theme_mode),
        i18n.t("settings.appearance.theme"),
        "",
        340,
        &app_mod.theme_mode_labels,
        th_i,
    );
    const sh_i = @backingInt(ap.shape);
    f.segRowR(
        chb(.shape_style),
        i18n.t("settings.appearance.shape"),
        "",
        220,
        &app_mod.shape_style_labels,
        sh_i,
    );
    f.toggleRow(
        cid(.wallpaper_colors),
        i18n.t("settings.appearance.wallpaper_colors"),
        "",
        ap.wallpaper_colors,
    );
    const acc_r = f.rowR(i18n.t("settings.appearance.accent"), "", 260);
    color_picker.drawAccentRow(
        ui,
        acc_r,
        app_mod.id_swatch,
        @backingInt(ap.accent),
        ap.theme == .custom,
        ap.custom_accent,
    );
    const bg_r = f.rowR(i18n.t("settings.appearance.background"), "", 272);
    color_picker.drawQuickBgRow(
        ui,
        bg_r,
        color_picker.id_bg_quick,
        color_picker.id_bg_toggle,
        ap.custom_bg,
        ap.theme == .custom,
        a.color_picker.open_appearance,
    );
    f.space(24);

    if (a.color_picker.open_appearance) {
        f.section(i18n.t("settings.appearance.palette"));
        _ = f.card(3 * widgets.row_h + color_picker.picker_h);
        const r = f.rowR(i18n.t("settings.appearance.presets"), "", 420);
        var rx = r.x + r.w;
        var idx: usize = app_mod.custom_presets.len;
        while (idx > 0) {
            idx -= 1;
            const cp = app_mod.custom_presets[idx];
            const pw = ui.textWidth(cp.label, theme.footnote, .medium) + 18;
            rx -= pw;
            const b: Rect = .{ .x = rx, .y = r.y + (r.h - 28) / 2, .w = pw, .h = 28 };
            const on = ap.theme == .custom and ap.custom_bg == cp.bg and
                ap.custom_accent == cp.accent;
            widgets.chip(ui, app_mod.id_custom_preset + @as(u32, @intCast(idx)), b, cp.label, on);
            rx -= 5;
        }
        f.toggleRow(
            color_picker.id_auto_shade,
            i18n.t("settings.appearance.auto_shade"),
            i18n.t("settings.appearance.auto_shade_sub"),
            ap.custom_auto_shade,
        );
        const ds = theme.deriveCustomShades(ap.custom_bg);
        const eff_card = if (ap.custom_auto_shade) ds.card else ap.custom_card;
        const eff_text = if (ap.custom_auto_shade) ds.text else ap.custom_text;
        const tok_cols = [4]u24{ ap.custom_bg, ap.custom_accent, eff_card, eff_text };
        const tr = f.rowH("", "", widgets.row_h);
        if (widgets.visible(ui, tr.y, tr.h)) {
            color_picker.drawTargetTabs(ui, tr, a.color_picker.target, tok_cols);
        }
        const pr = f.rowH("", "", color_picker.picker_h);
        if (widgets.visible(ui, pr.y, pr.h)) {
            const cur_hex = tok_cols[@backingInt(a.color_picker.target)];
            const slot = color_picker.drawPicker(ui, &a.color_picker, pr, cur_hex);
            var hbuf: [7]u8 = undefined;
            const shown = a.color_picker.activeHex(cur_hex);
            const stored = config.formatHexColor(&hbuf, shown);
            const fld: Field = switch (a.color_picker.target) {
                .bg => .custom_bg,
                .accent => .custom_accent,
                .card => .custom_card,
                .text => .custom_text,
            };
            const fr: Rect = .{
                .x = pr.x,
                .y = slot.y,
                .w = (slot.x + slot.w) - pr.x,
                .h = slot.h,
            };
            pages_sys.fieldRow(a, ui, fld, fr, slot.w, stored, "#RRGGBB");
        }
        f.space(24);
    }

    glassSection(a, f, show_opacity);

    f.section(i18n.t("settings.appearance.icons"));
    const inner_w = f.w - 2 * widgets.pad;
    const no_change = i18n.t("settings.common.no_change");
    const icon_tc: ThemeChips = .{
        .title = i18n.t("settings.appearance.icon_theme"),
        .first = i18n.t("settings.common.auto"),
        .value = ap.icon_theme.slice(),
        .list = &a.icon_themes,
        .id = app_mod.id_icon_theme,
    };
    const cursor_tc: ThemeChips = .{
        .title = i18n.t("settings.appearance.cursor_theme"),
        .first = no_change,
        .value = ap.cursor_theme.slice(),
        .list = &a.cursor_themes,
        .id = app_mod.id_cursor_theme,
    };
    const icon_h = icon_tc.height(ui, inner_w);
    const cursor_h = cursor_tc.height(ui, inner_w);
    _ = f.card(icon_h + cursor_h + widgets.row_h);
    icon_tc.draw(ui, f.rowH("", "", icon_h), inner_w);
    cursor_tc.draw(ui, f.rowH("", "", cursor_h), inner_w);
    const sizes = &model_mod.cursor_sizes;
    var size_lbls: [sizes.len][]const u8 = undefined;
    for (sizes, &size_lbls) |n, *l| l.* = if (n == 0) no_change else ui.fmt("{d}", .{n});
    f.segRowR(
        chb(.cursor_size),
        i18n.t("settings.appearance.cursor_size"),
        "",
        300,
        &size_lbls,
        std.mem.indexOfScalar(u8, sizes, ap.cursor_size),
    );
    f.space(24);

    f.section(i18n.t("settings.appearance.gtk"));
    {
        const gtk_tc: ThemeChips = .{
            .title = i18n.t("settings.appearance.gtk_theme"),
            .first = no_change,
            .value = ap.gtk_theme.slice(),
            .list = &a.gtk_themes,
            .id = app_mod.id_gtk_theme,
        };
        const gtk_h = gtk_tc.height(ui, inner_w);
        _ = f.card(widgets.row_h + gtk_h);
        f.segRowR(
            chb(.gtk_scheme),
            i18n.t("settings.appearance.gtk_scheme"),
            "",
            360,
            &app_mod.gtk_scheme_labels,
            @backingInt(ap.gtk_scheme),
        );
        gtk_tc.draw(ui, f.rowH("", "", gtk_h), inner_w);
    }
    f.space(24);

    f.section(i18n.t("settings.appearance.profile"));
    {
        const prof = cfg.profile;
        const avatar_pick_h: f32 = if (a.avatar_choices.n > 0) 46 else 0;
        _ = f.card(3 * widgets.row_h + avatar_pick_h);
        const rn = f.rowR(i18n.t("settings.appearance.display_name"), "", 248);
        const usr = proc.env("USER", i18n.t("settings.appearance.user"));
        pages_sys.fieldRow(a, ui, .profile_name, rn, 230, prof.display_name.slice(), usr);
        const ra = f.rowR(i18n.t("settings.appearance.avatar"), "", 330);
        const pa_r = widgets.pill(
            ui,
            cid(.pick_avatar_file),
            ra,
            i18n.t("settings.common.browse"),
            false,
        );
        const af_r: Rect = .{ .x = ra.x, .y = ra.y, .w = ra.w - pa_r.w - 8, .h = ra.h };
        pages_sys.fieldRow(a, ui, .profile_avatar, af_r, 230, prof.avatar_path.slice(), "~/.face");
        if (a.avatar_choices.n > 0) {
            const r = f.rowH("", "", avatar_pick_h);
            if (widgets.visible(ui, r.y, r.h)) {
                const lr: Rect = .{ .x = r.x, .y = r.y, .w = 82, .h = r.h };
                ui.label(
                    lr,
                    i18n.t("settings.appearance.quick_pick"),
                    theme.footnote,
                    theme.text_secondary,
                    .medium,
                    .start,
                );
                var cx: f32 = r.x + 86;
                for (a.avatar_choices.slice(), 0..) |*p, i| {
                    const base = model_mod.fileBaseName(p.slice());
                    const tw = ui.textWidth(base, theme.footnote, .medium) + 20;
                    const pw = @min(@as(f32, 132), @max(@as(f32, 54), tw));
                    if (cx + pw > r.x + r.w) break;
                    const cr: Rect = .{ .x = cx, .y = r.y + (r.h - 26) / 2, .w = pw, .h = 26 };
                    const sel = std.mem.eql(u8, prof.avatar_path.slice(), p.slice());
                    const pid = app_mod.id_avatar_pick + @as(u32, @intCast(i));
                    widgets.chip(ui, pid, cr, base, sel);
                    cx += pw + 6;
                }
            }
        }
        var ubuf: [160]u8 = undefined;
        const gh_url = config.githubUrl(&ubuf, prof.github.slice());
        const r = f.rowR("GitHub", gh_url orelse "", 300);
        const ob = widgets.pill(
            ui,
            cid(.profile_open_github),
            r,
            i18n.t("settings.appearance.open"),
            gh_url != null,
        );
        const gr: Rect = .{ .x = r.x, .y = r.y, .w = r.w - ob.w - 8, .h = r.h };
        pages_sys.fieldRow(a, ui, .profile_github, gr, 190, prof.github.slice(), "username");
    }
    f.space(24);

    f.section(i18n.t("settings.appearance.font"));
    _ = f.card(4 * widgets.row_h);
    const rf = f.row(i18n.t("settings.appearance.font"), "");
    pages_sys.fieldRow(
        a,
        ui,
        .font_family,
        rf,
        230,
        ap.font_family.slice(),
        i18n.t("settings.common.default"),
    );
    {
        const r = f.row(i18n.t("settings.appearance.font_presets"), "");
        var rx = r.x + r.w;
        var idx: usize = app_mod.font_presets.len;
        while (idx > 0) {
            idx -= 1;
            const fp = app_mod.font_presets[idx];
            const on = std.mem.eql(u8, ap.font_family.slice(), fp.family);
            const pw = ui.textWidth(fp.label, theme.footnote, .medium) + 22;
            rx -= pw;
            const b: Rect = .{ .x = rx, .y = r.y + (r.h - 28) / 2, .w = pw, .h = 28 };
            widgets.chip(ui, app_mod.id_font_preset + @as(u32, @intCast(idx)), b, fp.label, on);
            rx -= 6;
        }
    }
    const fs_sel = pages_sys.findNearF64(&model_mod.font_scale_choices, ap.font_scale);
    f.segRow(
        chb(.font_scale),
        i18n.t("settings.appearance.font_scale"),
        "",
        &model_mod.font_scale_labels,
        fs_sel,
    );
    {
        const mon_sub = if (a.primary_mon) |m|
            ui.fmt("{s} · {d:.2}×", .{ m.name, m.scale })
        else
            "";
        const sel = pages_sys.findOptF64(&model_mod.mon_scale_choices, cfg.hyprland.monitor_scale);
        f.segRow(
            chb(.mon_scale),
            i18n.t("settings.appearance.mon_scale"),
            mon_sub,
            &model_mod.mon_scale_labels,
            sel,
        );
    }
    f.space(24);

    f.section(i18n.t("settings.appearance.motion"));
    _ = f.card(6 * widgets.row_h);
    f.toggleRow(cid(.animations), i18n.t("settings.appearance.animations"), "", ap.animations);
    f.toggleRow(
        cid(.reduce_motion),
        i18n.t("settings.appearance.reduce_motion"),
        "",
        ap.reduce_motion,
    );
    const sw_l = model_mod.texts(&.{
        "settings.appearance.sw_waterfall",
        "settings.appearance.sw_coverflow",
        "settings.common.grid",
        "settings.appearance.sw_niri",
        "settings.appearance.sw_umbriel",
    });
    const sw_s: usize = @backingInt(cfg.switcher.style);
    f.segRow(chb(.switcher_style), i18n.t("settings.appearance.switcher"), "", &sw_l, sw_s);
    f.toggleRow(
        cid(.switcher_reflections),
        i18n.t("settings.appearance.reflections"),
        "",
        cfg.switcher.reflections,
    );
    f.toggleRow(
        cid(.switcher_hover_lift),
        i18n.t("settings.appearance.hover_lift"),
        "",
        cfg.switcher.hover_lift,
    );
    f.toggleRow(cid(.switcher_morph), i18n.t("settings.appearance.morph"), "", cfg.switcher.morph);
}

/// Rows of a chip list: the first chip (label `first`) and then one chip per item.
fn measureChipRows(
    ui: *Ui,
    first: []const u8,
    list: *const model_mod.IconThemeList,
    inner_w: f32,
) usize {
    var rows: usize = 1;
    var x: f32 = ui.textWidth(first, theme.footnote, .medium) + 28;
    for (list.slice()) |*it| {
        const tw = ui.textWidth(it.slice(), theme.footnote, .medium) + 22;
        const pw = @min(inner_w, @max(@as(f32, 56), tw));
        if (x > 0 and x + pw > inner_w) {
            rows += 1;
            x = pw + 6;
        } else {
            x += pw + 6;
        }
    }
    return rows;
}

/// A theme chooser: a title, the current value and a chip for each theme.
/// The first chip (id) sets an empty value. Theme chip i has the id id + 1 + i.
const ThemeChips = struct {
    title: []const u8,
    first: []const u8,
    value: []const u8,
    list: *const model_mod.IconThemeList,
    id: u32,

    fn height(tc: ThemeChips, ui: *Ui, inner_w: f32) f32 {
        const rows = measureChipRows(ui, tc.first, tc.list, inner_w);
        return 48 + @as(f32, @floatFromInt(rows)) * 34;
    }

    fn draw(tc: ThemeChips, ui: *Ui, r: Rect, inner_w: f32) void {
        if (!widgets.visible(ui, r.y, r.h)) return;
        const cur_t = if (tc.value.len > 0) tc.value else tc.first;
        const t1: Rect = .{ .x = r.x, .y = r.y + 10, .w = r.w * 0.60, .h = 18 };
        const t2: Rect = .{ .x = r.x + r.w * 0.60, .y = r.y + 10, .w = r.w * 0.40, .h = 18 };
        ui.fitted(t1, tc.title, theme.body, theme.text_primary, .medium, .start);
        const cur_s = i18n.fmt(ui, "settings.common.current", .{cur_t});
        ui.fitted(t2, cur_s, theme.footnote, theme.text_secondary, .medium, .end);
        var cx = r.x;
        var cy = r.y + 38;
        const fw = ui.textWidth(tc.first, theme.footnote, .medium) + 22;
        const fr: Rect = .{ .x = cx, .y = cy, .w = fw, .h = 28 };
        widgets.chip(ui, tc.id, fr, tc.first, tc.value.len == 0);
        cx += fw + 6;
        for (tc.list.slice(), 0..) |*it, i| {
            const name = it.slice();
            const tw = ui.textWidth(name, theme.footnote, .medium) + 22;
            const pw = @min(inner_w, @max(@as(f32, 56), tw));
            if (cx > r.x and cx + pw > r.x + r.w) {
                cx = r.x;
                cy += 34;
            }
            const cr: Rect = .{ .x = cx, .y = cy, .w = pw, .h = 28 };
            const sel = std.mem.eql(u8, tc.value, name);
            widgets.chip(ui, tc.id + 1 + @as(u32, @intCast(i)), cr, name, sel);
            cx += pw + 6;
        }
    }
};

fn capsuleItemMeta(item: config.CapsuleItem) struct { label: []const u8, icon: ui_mod.Icon } {
    return switch (item) {
        .music => .{ .label = i18n.t("settings.bar.music"), .icon = .music },
        .window => .{ .label = i18n.t("settings.common.window"), .icon = .window },
        .weather => .{ .label = i18n.t("settings.common.weather"), .icon = .partly_cloudy },
        .clock => .{ .label = i18n.t("settings.bar.date_time"), .icon = .calendar },
    };
}

fn capsuleItemEnabled(b: config.Config.Bar, item: config.CapsuleItem) bool {
    return switch (item) {
        .music => b.capsule_music,
        .window => b.capsule_window,
        .weather => b.capsule_weather,
        .clock => b.capsule_clock,
    };
}

pub fn barPage(a: *App, f: *Form) void {
    const cfg = a.model.cfg;
    const b = cfg.bar;
    const ui = f.ui;
    const cid = app_mod.controlId;
    const chb = app_mod.choiceBase;
    f.section(i18n.t("settings.bar.layout"));
    _ = f.card(5 * widgets.row_h);
    f.toggleRow(cid(.bar_enabled), i18n.t("settings.bar.show"), "", b.enabled);
    const bp_l = model_mod.texts(&.{
        "settings.common.top",
        "settings.common.bottom",
        "settings.common.left",
        "settings.common.right",
    });
    f.segRow(
        chb(.bar_position),
        i18n.t("settings.common.position"),
        "",
        &bp_l,
        @backingInt(b.position),
    );
    {
        const span: f32 = @floatFromInt(config.bar_height_max - config.bar_height_min);
        const cur_v = @as(f32, @floatFromInt(b.height - config.bar_height_min)) / span;
        const v = if (a.drag_slider == .bar_height) a.drag_val else cur_v;
        const px: u16 = config.bar_height_min + @as(u16, @intFromFloat(@round(v * span)));
        pages_sys.slRow(
            a,
            f,
            .bar_height,
            i18n.t("settings.bar.height"),
            "",
            v,
            ui.fmt("{d} px", .{px}),
        );
    }
    f.toggleRow(
        cid(.bar_hover_hud),
        i18n.t("settings.bar.hover_hud"),
        i18n.t("settings.bar.hover_hud_sub"),
        b.hover_hud,
    );
    f.toggleRow(
        cid(.bar_hover_expand),
        i18n.t("settings.bar.hover_expand"),
        i18n.t("settings.bar.hover_expand_sub"),
        b.hover_expand,
    );
    f.toggleRow(
        cid(.bar_ime_icon),
        i18n.t("settings.bar.ime_icon"),
        i18n.t("settings.bar.ime_icon_sub"),
        b.ime_icon,
    );
    f.space(24);

    barShapeSection(a, f);
    f.space(24);

    f.section(i18n.t("settings.bar.capsule"));
    _ = f.card(5 * widgets.row_h);
    const cm_l = model_mod.texts(&.{ "settings.bar.capsule_smart", "settings.bar.capsule_side" });
    f.segRowR(
        chb(.capsule_mode),
        i18n.t("settings.bar.capsule_mode"),
        "",
        200,
        &cm_l,
        @backingInt(b.capsule_mode),
    );
    f.toggleRow(cid(.capsule_music), i18n.t("settings.common.media"), "", b.capsule_music);
    f.toggleRow(cid(.capsule_window), i18n.t("settings.common.window"), "", b.capsule_window);
    f.toggleRow(cid(.capsule_weather), i18n.t("settings.common.weather"), "", b.capsule_weather);
    f.toggleRow(cid(.capsule_clock), i18n.t("settings.bar.clock"), "", b.capsule_clock);
    f.space(16);

    f.section(i18n.t("settings.bar.capsule_order"));
    const cap_row_h: f32 = 48;
    _ = f.card(4 * cap_row_h);
    for (b.capsule_order, 0..) |item, i| {
        const r = f.rowH("", "", cap_row_h);
        a.capsule_row_rects[i] = ui.toWindow(r);
        if (!widgets.visible(ui, r.y, r.h)) continue;
        const meta = capsuleItemMeta(item);
        const on = capsuleItemEnabled(b, item);
        // An applet drag uses the same fields; this list ignores it.
        const cap_drag = !a.drag_applets and a.drag_capsule != null;
        const is_drag = cap_drag and a.drag_capsule.? == i;
        const is_over = cap_drag and a.drag_capsule_over != null and
            a.drag_capsule_over.? == i and !is_drag;
        const row_hit: Rect = .{ .x = r.x - 8, .y = r.y + 4, .w = r.w - 64, .h = r.h - 8 };
        const rid = app_mod.id_capsule_row + @as(u32, @intCast(i));
        if (is_drag) {
            ui.boxEdge(0, row_hit, theme.r_s, theme.selection, theme.accent);
            ui.hit(row_hit, rid);
        } else {
            _ = ui.button(rid, row_hit, theme.r_s);
        }
        if (is_over) {
            const bar_y = if (a.drag_capsule.? < i) r.y + r.h - 2 else r.y + 1;
            ui.box(0, .{ .x = r.x, .y = bar_y, .w = r.w, .h = 2 }, 1, theme.accent);
        }

        for ([_]f32{ -4, 0, 4 }) |dy| {
            const gr: Rect = .{ .x = r.x + 2, .y = r.y + r.h / 2 + dy - 0.75, .w = 12, .h = 1.5 };
            ui.box(0, gr, 0.75, theme.text_tertiary);
        }
        const rank_r: Rect = .{ .x = r.x + 22, .y = r.y + (r.h - 22) / 2, .w = 24, .h = 22 };
        ui.box(0, rank_r, 6, if (on) theme.alpha(theme.accent, 0.22) else theme.track);
        const r_col = if (on) theme.accent else theme.text_tertiary;
        ui.label(rank_r, ui.fmt("{d}", .{i + 1}), theme.caption, r_col, .bold, .center);

        const ic_r: Rect = .{ .x = r.x + 56, .y = r.y + (r.h - 16) / 2, .w = 16, .h = 16 };
        const txt_col = if (on) theme.text_primary else theme.text_tertiary;
        ui.icon(ic_r, meta.icon, txt_col);
        const nm_r: Rect = .{ .x = r.x + 80, .y = r.y, .w = r.w - 220, .h = r.h };
        ui.fitted(nm_r, meta.label, theme.body, txt_col, .medium, .start);
        const st_r: Rect = .{ .x = r.x + r.w - 134, .y = r.y, .w = 56, .h = r.h };
        const st_col = if (on) theme.text_secondary else theme.text_tertiary;
        ui.label(
            st_r,
            if (on) i18n.t("settings.bar.enabled") else i18n.t("settings.common.off"),
            theme.caption,
            st_col,
            .regular,
            .end,
        );

        const up_r: Rect = .{ .x = r.x + r.w - 64, .y = r.y + (r.h - 28) / 2, .w = 28, .h = 28 };
        const dn_r: Rect = .{ .x = r.x + r.w - 30, .y = r.y + (r.h - 28) / 2, .w = 28, .h = 28 };
        ui.boxEdge(0, up_r, theme.r_s, theme.card_hover, theme.outline);
        if (i > 0) _ = ui.button(app_mod.id_capsule_up + @as(u32, @intCast(i)), up_r, theme.r_s);
        const up_col = if (i > 0) theme.text_primary else theme.text_tertiary;
        ui.icon(ui_mod.centered(up_r, 14, 14), .chevron_up, up_col);

        ui.boxEdge(0, dn_r, theme.r_s, theme.card_hover, theme.outline);
        if (i + 1 < 4) {
            _ = ui.button(app_mod.id_capsule_down + @as(u32, @intCast(i)), dn_r, theme.r_s);
        }
        const dn_col = if (i + 1 < 4) theme.text_primary else theme.text_tertiary;
        ui.icon(ui_mod.centered(dn_r, 14, 14), .chevron_down, dn_col);
    }
    f.space(24);

    f.sectionButton(
        i18n.t("settings.bar.items"),
        cid(.bar_reset_items),
        i18n.t("settings.common.reset_default"),
    );
    pages_bar.drawModeCard(a, f);
    if (b.custom_layout) pages_bar.drawBuilder(a, f) else appletList(a, f);
    f.space(16);
    // The minimize nub (show desktop) is an applet too. It sits at one end
    // of the bar: off, the left end or the right end.
    _ = f.card(widgets.row_h);
    {
        const r = f.row(i18n.t("settings.bar.minimize"), "");
        const sd_labels = model_mod.texts(&.{
            "settings.bar.minimize_off",
            "settings.bar.left_end",
            "settings.bar.right_end",
        });
        const sd_sel: usize = @backingInt(b.show_desktop);
        if (widgets.visible(ui, r.y, r.h))
            widgets.segmented(ui, chb(.bar_item_show_desktop), r, &sd_labels, sd_sel);
    }
    f.space(24);
    trayIconSection(a, f);
}

/// The tray icon card: the monochrome switch, the override switch and the
/// override folder.
/// The subtitle shows the effective folder. An empty folder setting shows
/// the default label and the user override folder.
fn trayIconSection(a: *App, f: *Form) void {
    const b = &a.model.cfg.bar;
    const ui = f.ui;
    const cid = app_mod.controlId;
    f.section(i18n.t("settings.bar.icons"));
    _ = f.card(3 * widgets.row_h);
    f.toggleRow(
        cid(.bar_tray_mono),
        i18n.t("settings.bar.tray_mono"),
        i18n.t("settings.bar.tray_mono_sub"),
        b.tray_mono,
    );
    f.toggleRow(
        cid(.bar_icon_override),
        i18n.t("settings.bar.icon_override"),
        i18n.t("settings.bar.icon_override_sub"),
        b.icon_override,
    );
    const dir = b.icon_override_dir.slice();
    var dir_buf: [512]u8 = undefined;
    const eff = tray_mod.effectiveOverrideDir(&dir_buf, dir) orelse dir;
    const shown = homeTilde(ui, eff);
    const default_label = i18n.t("settings.bar.icon_override_default");
    const sub = if (dir.len > 0)
        shown
    else if (shown.len > 0)
        ui.fmt("{s} · {s}", .{ default_label, shown })
    else
        default_label;
    const r = f.rowR(i18n.t("settings.bar.icon_override_dir"), sub, 300);
    if (!widgets.visible(ui, r.y, r.h)) return;
    const pick_r = widgets.pill(
        ui,
        cid(.pick_tray_icon_dir),
        r,
        i18n.t("settings.common.browse"),
        false,
    );
    const rest: Rect = .{ .x = r.x, .y = r.y, .w = r.w - pick_r.w - 8, .h = r.h };
    _ = widgets.pill(
        ui,
        cid(.tray_icon_dir_reset),
        rest,
        i18n.t("settings.common.reset_default"),
        false,
    );
}

/// The path with a leading home folder written as "~".
fn homeTilde(ui: *Ui, path: []const u8) []const u8 {
    const home = std.mem.trimEnd(u8, proc.env("HOME", ""), "/");
    if (home.len == 0 or !std.mem.startsWith(u8, path, home)) return path;
    const rest = path[home.len..];
    if (rest.len > 0 and rest[0] != '/') return path;
    return ui.fmt("~{s}", .{rest});
}

/// Hit ids of the bar shape card (0x5100..0x5120).
const id_bar_islands = app_mod.id_applet_row + 0x100;
const id_bar_style = app_mod.id_applet_row + 0x110;
/// + 0: separate, + 1: nested.
const id_island_look: u32 = app_mod.id_applet_row + 0x130;
const id_beside_dock: u32 = app_mod.id_applet_row + 0x138;
comptime {
    std.debug.assert(bar_style_keys.len == std.enums.values(config.BarStyle).len);
}
/// One tile for each config.BarStyle, in the order of the enum. No tile
/// follows the appearance: that tile was always the same as Square or Capsule.
const bar_style_keys = [_][]const u8{
    "settings.common.square",
    "settings.common.pill",
    "settings.bar.style_parallelogram",
    "settings.bar.style_diamond",
    "settings.bar.style_arrow",
    "settings.bar.style_chamfer",
    "settings.bar.style_custom",
};

/// The shape card: the islands switch and the style tiles of the islands.
/// The style tiles show only when the islands are on: the style is for the islands.
/// Each tile shows a small preview of two islands in that style.
fn barShapeSection(a: *App, f: *Form) void {
    const ui = f.ui;
    shape_board.sync(a);
    const cfg = a.model.cfg;
    const islands = cfg.barIslands();
    const tiles_h: f32 = 116 + shape_board.height;
    f.section(i18n.t("settings.bar.shape"));
    _ = f.card(widgets.row_h + (if (islands) tiles_h + 2 * widgets.row_h else 0));
    f.toggleRow(
        id_bar_islands,
        i18n.t("settings.bar.islands"),
        i18n.t("settings.bar.islands_sub"),
        islands,
    );
    if (!islands) return;
    const look_labels = [_][]const u8{
        i18n.t("settings.bar.look_separate"),
        i18n.t("settings.bar.look_nested"),
    };
    const beside = cfg.barBeside();
    const look_i: usize = @backingInt(cfg.bar.look(beside));
    f.segRow(id_island_look, i18n.t("settings.bar.island_look"), "", &look_labels, look_i);
    f.toggleRow(
        id_beside_dock,
        i18n.t("settings.bar.beside_dock"),
        i18n.t("settings.bar.beside_dock_sub"),
        cfg.besideWanted(),
    );
    const r = f.rowH("", "", tiles_h);
    if (!widgets.visible(ui, r.y, r.h)) return;
    ui.label(
        .{ .x = r.x, .y = r.y + 10, .w = r.w, .h = 18 },
        i18n.t("settings.common.style"),
        theme.body,
        theme.text_primary,
        .medium,
        .start,
    );
    const bar_style_labels = model_mod.texts(&bar_style_keys);
    const n: f32 = @floatFromInt(bar_style_labels.len);
    const gap: f32 = 8;
    const tw = @floor((r.w - gap * (n - 1)) / n);
    // With no style key the tile of the style from the appearance shape is on.
    const sel: usize = @backingInt(cfg.barStyle());
    for (bar_style_labels, 0..) |label, i| {
        const fi: f32 = @floatFromInt(i);
        const tile: Rect = .{ .x = r.x + fi * (tw + gap), .y = r.y + 36, .w = tw, .h = 66 };
        const on = i == sel;
        const edge = if (on) theme.accent else theme.outline;
        ui.boxEdge(
            0,
            tile,
            theme.r_s,
            if (on) theme.alpha(theme.accent, 0.14) else theme.card_hover,
            edge,
        );
        _ = ui.button(id_bar_style + @as(u32, @intCast(i)), tile, theme.r_s);
        const style: config.BarStyle = @fromBackingInt(@intCast(@as(u8, @intCast(i))));
        const col = if (on) theme.accent else theme.alpha(theme.text_secondary, 0.7);
        const pv: Rect = .{ .x = tile.x + 8, .y = tile.y + 12, .w = tile.w - 16, .h = 16 };
        const ins = bar_shape.endDepth(style, pv.h);
        const w = @floor((pv.w - 4 - ins) / 2);
        bar_shape.flat(ui, .{ .x = pv.x, .y = pv.y, .w = w, .h = pv.h }, style, col);
        bar_shape.flat(ui, .{ .x = pv.x + pv.w - w, .y = pv.y, .w = w, .h = pv.h }, style, col);
        const txt = if (on) theme.text_primary else theme.text_secondary;
        const lr: Rect = .{ .x = tile.x + 2, .y = tile.y + 36, .w = tile.w - 4, .h = 22 };
        ui.fitted(lr, label, theme.footnote, txt, if (on) .medium else .regular, .center);
    }
    const board: Rect = .{ .x = r.x, .y = r.y + 116, .w = r.w, .h = shape_board.height };
    shape_board.draw(a, ui, board);
}

/// Handles the bar shape card. Returns true when id is one of its controls.
fn clickBarShape(a: *App, id: u32) bool {
    const m = &a.model;
    if (id == id_bar_islands) {
        m.setBool("bar", "islands", !m.cfg.barIslands());
        return true;
    }
    if (id == id_island_look or id == id_island_look + 1) {
        m.setChoice("bar", "island_look", if (id == id_island_look) "separate" else "nested");
        return true;
    }
    if (id == id_beside_dock) {
        m.setBool("bar", "beside_dock", !m.cfg.besideWanted());
        return true;
    }
    if (id < id_bar_style or id >= id_bar_style + bar_style_keys.len) return false;
    const s: config.BarStyle = @fromBackingInt(@intCast(@as(u8, @intCast(id - id_bar_style))));
    m.setChoice("bar", "style", @tagName(s));
    return true;
}

const id_applet_up = app_mod.id_applet_row + 0x20;
const id_applet_down = app_mod.id_applet_row + 0x40;
const id_applet_gear = app_mod.id_applet_row + 0x60;
const id_applet_hide = app_mod.id_applet_row + 0x80;

/// Moves a row of the applet list (model.appletList) by drag or arrow button.
pub fn reorderApplet(a: *App, from: usize, to: usize) void {
    const list = model_mod.appletList(&a.model.cfg.bar, a.model.cfg.barBeside());
    if (model_mod.moveAppletRow(list, from, to)) |mv| a.model.setAppletMove(mv);
}

/// The hide button of an applet row. It moves a shown applet to the off zone.
/// It moves a hidden applet back to its last zone, or to its default zone.
fn toggleApplet(a: *App, ap: config.BarApplet) void {
    const last = &a.applet_last_zone[@backingInt(ap)];
    const beside = a.model.cfg.barBeside();
    const zone = a.model.cfg.bar.zoneOf(ap, beside);
    if (zone != .off) {
        last.* = zone;
        a.model.setAppletZone(ap, .off);
    } else {
        a.model.setAppletZone(ap, last.* orelse config.homeZone(ap, beside));
    }
}

/// Handles the arrow, settings and hide buttons of the applet list.
/// Returns true when id is one of these buttons.
pub fn clickApplet(a: *App, id: u32) bool {
    if (clickBarShape(a, id)) return true;
    if (pages_bar.handleClick(a, id)) return true;
    const rows = model_mod.applet_row_count;
    if (id >= id_applet_up and id < id_applet_up + rows) {
        reorderApplet(a, id - id_applet_up, id - id_applet_up -| 1);
    } else if (id >= id_applet_down and id < id_applet_down + rows) {
        reorderApplet(a, id - id_applet_down, id - id_applet_down + 1);
    } else if (id >= id_applet_gear and id < id_applet_gear + config.default_applet_order.len) {
        const ap: config.BarApplet = @fromBackingInt(@intCast(@as(u8, @intCast(id - id_applet_gear))));
        // The input method applet has a full settings page: the gear opens it.
        if (ap == .ime) {
            a.applet_open = null;
            a.showPage(.ime);
        } else a.applet_open = if (a.applet_open == ap) null else ap;
    } else if (id >= id_applet_hide and id < id_applet_hide + config.default_applet_order.len) {
        toggleApplet(a, @fromBackingInt(@intCast(@as(u8, @intCast(id - id_applet_hide)))));
    } else return false;
    return true;
}

const applet_hdr_h: f32 = 40;
const applet_row_h: f32 = 48;
const clock_panel_h: f32 = 4 * widgets.row_h;
const resources_panel_h: f32 = 4 * widgets.row_h;

/// Height of the settings panel of an applet. Zero: the applet has no panel.
fn appletPanelH(ap: config.BarApplet) f32 {
    return switch (ap) {
        .clock => clock_panel_h,
        .resources => resources_panel_h,
        else => 0,
    };
}

/// `beside`: the center zone is at the right end of the right panel (Bar.sideApplets).
fn zoneLabel(z: config.BarZone, beside: bool) []const u8 {
    if (beside and z == .center) return i18n.t("settings.bar.right_end");
    return switch (z) {
        inline else => |tag| i18n.t("settings.common." ++ @tagName(tag)),
    };
}

fn appletLabel(ap: config.BarApplet) []const u8 {
    return switch (ap) {
        inline else => |tag| i18n.t("settings.bar.applet_" ++ @tagName(tag)),
    };
}

/// The applet list: a header for each zone (left, center, right, off).
/// The applets of a zone follow its header in draw order.
/// Drag a row by its grip, or use the arrow buttons, to move it.
/// The hide button of a row moves the applet to the off zone. The bar does not
/// draw the applets of the off zone. There the same button shows the applet again.
fn appletList(a: *App, f: *Form) void {
    const b = &a.model.cfg.bar;
    const list = model_mod.appletList(b, a.model.cfg.barBeside());
    var h: f32 = 0;
    for (list) |row| h += if (row == .zone) applet_hdr_h else applet_row_h;
    if (a.applet_open) |ap| h += appletPanelH(ap);
    _ = f.card(h);
    for (list, 0..) |row, i| switch (row) {
        .zone => |z| {
            var count: usize = 0;
            for (list[i + 1 ..]) |next| {
                if (next == .zone) break;
                count += 1;
            }
            zoneHeader(a, f, z, i, count);
        },
        .applet => |ap| {
            appletRow(a, f, ap, i, list.len);
            if (a.applet_open == ap) switch (ap) {
                .clock => clockPanel(a, f),
                .resources => resourcesPanel(a, f),
                else => {},
            };
        },
    };
}

/// Draws the drop line on row i when a dragged applet row is over it.
fn appletDropLine(a: *App, ui: *Ui, r: Rect, i: usize) void {
    if (!a.drag_applets) return;
    const from = a.drag_capsule orelse return;
    const over = a.drag_capsule_over orelse return;
    if (over != i or from == i) return;
    const bar_y = if (from < i) r.y + r.h - 2 else r.y + 1;
    ui.box(0, .{ .x = r.x, .y = bar_y, .w = r.w, .h = 2 }, 1, theme.accent);
}

fn zoneIcon(z: config.BarZone) ui_mod.Icon {
    return switch (z) {
        .left => .chevron_left,
        .center => .grid,
        .right => .chevron_right,
        .off => .eye_off,
    };
}

/// A visually distinct zone banner with accent bar, icon, count pill and empty drop hint.
fn zoneHeader(a: *App, f: *Form, z: config.BarZone, i: usize, count: usize) void {
    const ui = f.ui;
    const r = f.rowH("", "", applet_hdr_h);
    a.applet_row_rects[i] = ui.toWindow(r);
    if (!widgets.visible(ui, r.y, r.h)) return;
    const is_off = z == .off;
    const tone = if (is_off) theme.warning else theme.accent;
    const bg_a: f32 = if (theme.is_light)
        (if (is_off) 0.11 else 0.09)
    else
        (if (is_off) 0.15 else 0.13);
    const ed_a: f32 = if (is_off) 0.34 else 0.28;
    const band: Rect = .{ .x = r.x - 6, .y = r.y + 5, .w = r.w + 12, .h = r.h - 10 };
    const rad = theme.controlRadius(band.h);
    ui.boxEdge(0, band, rad, theme.alpha(tone, bg_a), theme.alpha(tone, ed_a));
    const bar: Rect = .{ .x = band.x + 6, .y = band.y + 6, .w = 3, .h = band.h - 12 };
    ui.box(0, bar, 1.5, tone);
    const ic: Rect = .{ .x = bar.x + 9, .y = band.y + (band.h - 14) / 2, .w = 14, .h = 14 };
    ui.icon(ic, zoneIcon(z), tone);
    const title = zoneLabel(z, a.model.cfg.barBeside());
    const tw = ui.textWidth(title, theme.footnote, .bold);
    const tr: Rect = .{ .x = ic.x + 20, .y = band.y, .w = tw + 4, .h = band.h };
    ui.label(tr, title, theme.footnote, theme.text_primary, .bold, .start);
    const cnt_txt = ui.fmt("{d}", .{count});
    const cw = @max(@as(f32, 22), ui.textWidth(cnt_txt, theme.caption, .bold) + 12);
    const cr: Rect = .{ .x = tr.x + tr.w + 6, .y = band.y + (band.h - 18) / 2, .w = cw, .h = 18 };
    ui.box(0, cr, theme.controlRadius(cr.h), theme.alpha(tone, if (theme.is_light) 0.18 else 0.24));
    ui.label(cr, cnt_txt, theme.caption, tone, .bold, .center);
    if (count == 0) {
        const hint = i18n.t("settings.bar.drop_here");
        const hw = ui.textWidth(hint, theme.caption, .medium) + 16;
        const hr: Rect = .{
            .x = band.x + band.w - hw - 8,
            .y = band.y + (band.h - 20) / 2,
            .w = hw,
            .h = 20,
        };
        const h_bg = theme.alpha(theme.window_bg, if (theme.is_light) 0.50 else 0.36);
        ui.boxEdge(0, hr, theme.controlRadius(hr.h), h_bg, theme.alpha(tone, 0.30));
        ui.label(hr, hint, theme.caption, theme.text_secondary, .medium, .center);
    }
    appletDropLine(a, ui, r, i);
}

fn appletRow(a: *App, f: *Form, ap: config.BarApplet, i: usize, n: usize) void {
    const ui = f.ui;
    const r = f.rowH("", "", applet_row_h);
    a.applet_row_rects[i] = ui.toWindow(r);
    if (!widgets.visible(ui, r.y, r.h)) return;
    const on = a.model.cfg.bar.zoneOf(ap, a.model.cfg.barBeside()) != .off;
    const is_drag = a.drag_applets and a.drag_capsule != null and a.drag_capsule.? == i;
    const row_hit: Rect = .{ .x = r.x - 8, .y = r.y + 4, .w = r.w - 134, .h = r.h - 8 };
    const rid = app_mod.id_applet_row + @as(u32, @intCast(i));
    if (is_drag) {
        ui.boxEdge(0, row_hit, theme.r_s, theme.selection, theme.accent);
        ui.hit(row_hit, rid);
    } else {
        _ = ui.button(rid, row_hit, theme.r_s);
    }
    appletDropLine(a, ui, r, i);

    for ([_]f32{ -4, 0, 4 }) |dy| {
        const gr: Rect = .{ .x = r.x + 2, .y = r.y + r.h / 2 + dy - 0.75, .w = 12, .h = 1.5 };
        ui.box(0, gr, 0.75, theme.text_tertiary);
    }
    const txt_col = if (on) theme.text_primary else theme.text_tertiary;
    const nm_r: Rect = .{ .x = r.x + 26, .y = r.y, .w = r.w - 174, .h = r.h };
    ui.fitted(nm_r, appletLabel(ap), theme.body, txt_col, .medium, .start);

    const bt_y = r.y + (r.h - 28) / 2;
    if (appletPanelH(ap) > 0 or ap == .ime) {
        const gr_r: Rect = .{ .x = r.x + r.w - 132, .y = bt_y, .w = 28, .h = 28 };
        const open = a.applet_open == ap;
        const g_fill = if (open) theme.alpha(theme.accent, 0.22) else theme.card_hover;
        ui.boxEdge(0, gr_r, theme.r_s, g_fill, theme.outline);
        const gid = id_applet_gear + @as(u32, @backingInt(ap));
        _ = ui.button(gid, gr_r, theme.r_s);
        const g_col = if (open) theme.accent else theme.text_primary;
        ui.icon(ui_mod.centered(gr_r, 14, 14), .settings, g_col);
    }
    // The hide button. On a row of the off zone it is the show button.
    const hd_r: Rect = .{ .x = r.x + r.w - 98, .y = bt_y, .w = 28, .h = 28 };
    ui.boxEdge(0, hd_r, theme.r_s, theme.card_hover, theme.outline);
    _ = ui.button(id_applet_hide + @as(u32, @backingInt(ap)), hd_r, theme.r_s);
    ui.icon(ui_mod.centered(hd_r, 14, 14), if (on) .close else .plus, theme.text_primary);
    const ix = @as(u32, @intCast(i));
    const up_r: Rect = .{ .x = r.x + r.w - 64, .y = bt_y, .w = 28, .h = 28 };
    ui.boxEdge(0, up_r, theme.r_s, theme.card_hover, theme.outline);
    if (i > 1) _ = ui.button(id_applet_up + ix, up_r, theme.r_s);
    const up_col = if (i > 1) theme.text_primary else theme.text_tertiary;
    ui.icon(ui_mod.centered(up_r, 14, 14), .chevron_up, up_col);

    const dn_r: Rect = .{ .x = r.x + r.w - 30, .y = bt_y, .w = 28, .h = 28 };
    ui.boxEdge(0, dn_r, theme.r_s, theme.card_hover, theme.outline);
    if (i + 1 < n) _ = ui.button(id_applet_down + ix, dn_r, theme.r_s);
    const dn_col = if (i + 1 < n) theme.text_primary else theme.text_tertiary;
    ui.icon(ui_mod.centered(dn_r, 14, 14), .chevron_down, dn_col);
}

/// The settings panel of the clock applet, under its row.
fn clockPanel(a: *App, f: *Form) void {
    const ui = f.ui;
    const b = a.model.cfg.bar;
    const cid = app_mod.controlId;
    const bg: Rect = .{ .x = f.x + 1, .y = f.y, .w = f.w - 2, .h = clock_panel_h };
    if (widgets.visible(ui, bg.y, bg.h)) ui.box(0, bg, 0, theme.card_hover);
    f.toggleRow(cid(.clock_seconds), i18n.t("settings.bar.clock_seconds"), "", b.clock_seconds);
    f.toggleRow(cid(.clock_date), i18n.t("settings.bar.clock_date"), "", b.clock_date);
    f.toggleRow(cid(.clock_24h), i18n.t("settings.bar.clock_24h"), "", b.clock_24h);
    var cbuf: [64]u8 = undefined;
    const sm: clock.Local = .{
        .month = 12,
        .day = 2,
        .weekday = 3,
        .hour = 14,
        .minute = 20,
        .second = 5,
    };
    const pv = clock.formatOptions(&cbuf, sm, b.clock_date, b.clock_24h, b.clock_seconds);
    widgets.valueText(ui, f.row(i18n.t("settings.bar.preview"), ""), pv);
}

/// The settings panel of the resources applet, under its row.
/// The usage bars option also hides the bars of the resources popup.
fn resourcesPanel(a: *App, f: *Form) void {
    const ui = f.ui;
    const rc = a.model.cfg.resources;
    const bg: Rect = .{ .x = f.x + 1, .y = f.y, .w = f.w - 2, .h = resources_panel_h };
    if (widgets.visible(ui, bg.y, bg.h)) ui.box(0, bg, 0, theme.card_hover);
    const cid = app_mod.controlId;
    f.toggleRow(cid(.sysmon_usage_bars), i18n.t("system.res.usage_bars"), "", rc.usage_bars);
    f.toggleRow(cid(.res_show_gpu), i18n.t("system.res.show_gpu"), "", rc.show_gpu);
    f.toggleRow(cid(.res_show_vram), i18n.t("system.res.show_vram"), "", rc.show_vram);
    f.toggleRow(cid(.res_absolute), i18n.t("system.res.absolute"), "", rc.absolute_values);
}

pub fn dock(a: *App, f: *Form) void {
    const cfg = a.model.cfg;
    const ui = f.ui;
    const cid = app_mod.controlId;
    const chb = app_mod.choiceBase;
    f.sectionButton(
        i18n.t("settings.page.dock"),
        cid(.enter_edit_mode),
        i18n.t("settings.common.edit_desktop"),
    );
    _ = f.card(10 * widgets.row_h);
    f.toggleRow(cid(.dock_enabled), i18n.t("settings.dock.show"), "", cfg.dock.enabled);
    const pos_l = model_mod.texts(&.{
        "settings.common.bottom",
        "settings.common.left",
        "settings.common.right",
        "settings.common.top",
    });
    f.segRow(
        chb(.dock_position),
        i18n.t("settings.common.position"),
        "",
        &pos_l,
        @backingInt(cfg.dock.position),
    );
    const st_l = model_mod.texts(&.{
        "settings.dock.style_glass",
        "settings.common.pill",
        "settings.dock.style_bar",
        "settings.dock.style_none",
    });
    f.segRow(
        chb(.dock_style),
        i18n.t("settings.common.style"),
        "",
        &st_l,
        @backingInt(cfg.dock.style),
    );
    const lb_l = model_mod.texts(&.{
        "settings.dock.labels_icon",
        "settings.dock.labels_both",
        "settings.dock.labels_name",
    });
    f.segRow(
        chb(.dock_labels),
        i18n.t("settings.dock.labels"),
        i18n.t("settings.dock.labels_sub"),
        &lb_l,
        @intFromEnum(cfg.dock.labels),
    );
    const ah_l = model_mod.texts(&.{
        "settings.dock.autohide_overlap",
        "settings.common.always",
        "settings.common.never",
    });
    f.segRow(
        chb(.autohide),
        i18n.t("settings.dock.autohide"),
        "",
        &ah_l,
        @backingInt(cfg.dock.hideMode(cfg.barBeside())),
    );
    f.toggleRow(cid(.dock_magnify), i18n.t("settings.dock.magnify"), "", cfg.dock.magnify);
    f.toggleRow(cid(.hypr_genie), i18n.t("settings.dock.genie"), "", cfg.hyprland.genie_effect);
    f.toggleRow(cid(.dock_library), i18n.t("settings.dock.library"), "", cfg.dock.show_library);
    f.toggleRow(
        cid(.dock_previews),
        i18n.t("settings.dock.previews"),
        i18n.t("settings.dock.previews_sub"),
        cfg.dock.previews,
    );
    f.toggleRow(
        cid(.dock_collapse_apps),
        i18n.t("settings.dock.collapse_apps"),
        i18n.t("settings.dock.collapse_apps_sub"),
        cfg.dock.collapse_apps,
    );
    const span: f32 = @floatFromInt(config.dock_icon_max - config.dock_icon_min);
    const cur_v = @as(f32, @floatFromInt(cfg.dock.icon_size - config.dock_icon_min)) / span;
    const v = if (a.drag_slider == .dock_size) a.drag_val else cur_v;
    const size = config.dock_icon_min + @as(u16, @intFromFloat(@round(v * span / 4) * 4));
    pages_sys.slRow(
        a,
        f,
        .dock_size,
        i18n.t("settings.common.icon_size"),
        "",
        v,
        ui.fmt("{d} px", .{size}),
    );
    f.space(28);

    const pins = cfg.pins();
    const pin_hdr = if (cfg.dock.pins == null)
        i18n.t("settings.dock.pins_default")
    else
        i18n.t("settings.dock.pins");
    const pick_btn = if (a.picker)
        i18n.t("settings.dock.done")
    else
        i18n.t("settings.dock.add_app");
    f.sectionButton(pin_hdr, app_mod.controlId(.pins_add), pick_btn);
    const pin_h: f32 = 52;
    _ = f.card(@as(f32, @floatFromInt(@max(pins.n, 1))) * pin_h);
    if (pins.n == 0) {
        _ = f.rowH(i18n.t("settings.dock.no_pins"), "", pin_h);
    } else {
        const vr = f.virtualRows(pins.n, pin_h, 1);
        for (vr.first..vr.end) |i| {
            const id = pins.get(i);
            const app = a.apps.byId(id);
            const name = if (app) |p| p.name else id;
            const r = vr.rowRect(ui, i);
            const icon_r: Rect = .{ .x = r.x, .y = r.y + 10, .w = 32, .h = 32 };
            const ico = if (app) |p| p.icon else "application-x-executable";
            a.icons.draw(ui, ico, icon_r, name);
            const nm_r: Rect = .{ .x = r.x + 44, .y = r.y + 8, .w = r.w - 100, .h = 18 };
            const sub_r: Rect = .{ .x = r.x + 44, .y = r.y + 27, .w = r.w - 100, .h = 16 };
            ui.fitted(nm_r, name, theme.body, theme.text_primary, .medium, .start);
            const sub = if (app == null) i18n.fmt(ui, "settings.dock.not_installed", .{id}) else id;
            ui.fitted(sub_r, sub, theme.footnote, theme.text_secondary, .regular, .start);
            const x: Rect = .{ .x = r.x + r.w - 30, .y = r.y + 12, .w = 28, .h = 28 };
            _ = ui.button(app_mod.id_pin + @as(u32, @intCast(i)), x, theme.r_s);
            ui.icon(ui_mod.centered(x, 14, 14), .close, theme.text_secondary);
        }
    }
    f.space(12);
    if (cfg.dock.pins != null) {
        const rr: Rect = .{ .x = f.x, .y = f.y, .w = f.w, .h = 28 };
        _ = widgets.pill(
            ui,
            app_mod.controlId(.pins_reset),
            rr,
            i18n.t("settings.common.reset_default"),
            false,
        );
        f.space(28);
    }
    if (!a.picker) return;
    f.space(20);
    f.section(i18n.t("settings.dock.pick"));
    const row_h: f32 = 44;
    var avail_idx: [1024]u16 = undefined;
    var n: usize = 0;
    for (a.apps.list.items, 0..) |app, i| {
        if (!pins.contains(app.id) and n < avail_idx.len and i <= std.math.maxInt(u16)) {
            avail_idx[n] = @intCast(i);
            n += 1;
        }
    }
    _ = f.card(@as(f32, @floatFromInt(@max(n, 1))) * row_h);
    if (n == 0) {
        _ = f.rowH(i18n.t("settings.dock.no_more"), "", row_h);
    } else {
        const vr = f.virtualRows(n, row_h, 1);
        for (vr.first..vr.end) |row_i| {
            const i = avail_idx[row_i];
            const app = a.apps.list.items[i];
            const r = vr.rowRect(ui, row_i);
            const hit: Rect = .{ .x = r.x - 8, .y = r.y + 4, .w = r.w + 16, .h = r.h - 8 };
            _ = ui.button(app_mod.id_pick + @as(u32, i), hit, theme.r_s);
            a.icons.draw(ui, app.icon, .{ .x = r.x, .y = r.y + 10, .w = 24, .h = 24 }, app.name);
            const lr: Rect = .{ .x = r.x + 36, .y = r.y, .w = r.w - 80, .h = r.h };
            ui.fitted(lr, app.name, theme.body, theme.text_primary, .regular, .start);
            const pr: Rect = .{ .x = r.x + r.w - 20, .y = r.y + 14, .w = 16, .h = 16 };
            ui.icon(pr, .plus, theme.text_secondary);
        }
    }
}

pub fn launcherPage(a: *App, f: *Form) void {
    const lc = a.model.cfg.launcher;
    const cid = app_mod.controlId;
    const chb = app_mod.choiceBase;

    f.section(i18n.t("settings.launcher.view"));
    _ = f.card(2 * widgets.row_h);
    const lv_l = model_mod.texts(&.{ "settings.common.grid", "settings.common.list" });
    f.segRow(
        chb(.launcher_view),
        i18n.t("settings.launcher.default_view"),
        "",
        &lv_l,
        @backingInt(lc.view),
    );
    f.toggleRow(
        cid(.launcher_show_freq),
        i18n.t("settings.launcher.show_frequent"),
        "",
        lc.show_frequent,
    );
    f.space(24);

    pages_launcher.draw(a, f);
}

pub fn desktop(a: *App, f: *Form) void {
    const cfg = a.model.cfg.desktop;
    const ui = f.ui;
    f.section(i18n.t("settings.desktop.edit"));
    _ = f.card(widgets.row_h);
    const r0 = f.rowR(i18n.t("settings.desktop.layout_widgets"), "", 120);
    _ = widgets.pill(
        ui,
        app_mod.controlId(.enter_edit_mode),
        r0,
        i18n.t("settings.common.edit_desktop"),
        true,
    );
    f.space(24);

    f.section(i18n.t("settings.desktop.solid"));
    {
        const open_d = a.color_picker.open_desktop;
        _ = f.card(widgets.row_h + (if (open_d) color_picker.picker_h else 0));
        const sr = f.rowR(
            i18n.t("settings.desktop.solid_row"),
            i18n.t("settings.desktop.solid_sub"),
            272,
        );
        color_picker.drawQuickBgRow(
            ui,
            sr,
            color_picker.id_desk_quick,
            color_picker.id_desk_toggle,
            a.color_picker.desktop_hex,
            a.color_picker.desktop_is_solid and !cfg.dynamic_wallpaper,
            open_d,
        );
        if (open_d) {
            const pr = f.rowH("", "", color_picker.picker_h);
            if (widgets.visible(ui, pr.y, pr.h)) {
                const cur_hex = a.color_picker.desktop_hex;
                const slot = color_picker.drawPicker(ui, &a.color_picker, pr, cur_hex);
                var hbuf: [7]u8 = undefined;
                const shown = a.color_picker.activeHex(cur_hex);
                const stored = config.formatHexColor(&hbuf, shown);
                const fr: Rect = .{
                    .x = pr.x,
                    .y = slot.y,
                    .w = (slot.x + slot.w) - pr.x,
                    .h = slot.h,
                };
                pages_sys.fieldRow(a, ui, .desktop_solid_hex, fr, slot.w, stored, "#RRGGBB");
            }
        }
    }
    f.space(24);

    // The video rows need an enabled wallpaper provider plugin (docs/plugins.md).
    if (wall_provider.find(a.plugins_list[0..a.plugins_n]) != null) {
        f.section(i18n.t("settings.desktop.video"));
        const inner_w = f.w - 2 * widgets.pad;
        const card_gap: f32 = 10;
        const cols: usize = @max(1, @as(usize, @intFromFloat(@floor((inner_w + card_gap) / 160))));
        const cf: f32 = @floatFromInt(cols);
        const card_w = (inner_w - card_gap * (cf - 1)) / cf;
        const card_h: f32 = @max(78, @min(104, card_w * 0.58));
        const vn = a.video_choices.n;
        const vid_rows: usize = if (vn > 0) (vn + cols - 1) / cols else 0;
        const pick_h: f32 = if (vid_rows > 0)
            40 + @as(f32, @floatFromInt(vid_rows)) * (card_h + card_gap)
        else
            widgets.row_h;
        _ = f.card(2 * widgets.row_h + pick_h);
        const dc = app_mod.controlId(.desktop_dynamic);
        f.toggleRow(dc, i18n.t("settings.desktop.video_enable"), "", cfg.dynamic_wallpaper);
        const r_vp = f.rowR(i18n.t("settings.desktop.video_path"), "", 340);
        const pv_r = widgets.pill(
            ui,
            app_mod.controlId(.pick_video_file),
            r_vp,
            i18n.t("settings.common.browse"),
            false,
        );
        const vf_r: Rect = .{ .x = r_vp.x, .y = r_vp.y, .w = r_vp.w - pv_r.w - 8, .h = r_vp.h };
        const dp = cfg.dynamic_path.slice();
        pages_sys.fieldRow(a, ui, .dynamic_path, vf_r, 240, dp, "~/Videos/bg.mp4");
        if (a.video_choices.n == 0) {
            _ = f.row(
                i18n.t("settings.desktop.local_videos"),
                i18n.t("settings.desktop.no_videos"),
            );
        } else {
            const r = f.rowH("", "", pick_h);
            if (widgets.visible(ui, r.y, r.h)) {
                const hr: Rect = .{ .x = r.x, .y = r.y + 10, .w = r.w, .h = 18 };
                const htxt = i18n.t("settings.desktop.quick_hint");
                ui.fitted(hr, htxt, theme.footnote, theme.text_secondary, .medium, .start);
                const grid_y = r.y + 34;
                const vg = f.virtualGrid(
                    r.x,
                    grid_y,
                    r.w,
                    a.video_choices.n,
                    card_w,
                    card_h,
                    card_gap,
                    @intCast(cols),
                );
                const vids = a.video_choices.slice();
                for (vg.first..vg.end) |i| {
                    const p = &vids[i];
                    const cr = vg.itemRect(i);
                    const active = std.mem.eql(u8, dp, p.slice());
                    const hit_id = app_mod.id_video_pick + @as(u32, @intCast(i));
                    const hov = ui.hover == hit_id;
                    var kbuf: [24]u8 = undefined;
                    const vk = std.fmt.bufPrint(&kbuf, "setvid:{d}", .{i}) catch "";
                    if (vk.len > 0 and i < a.video_thumbs_tried.len and
                        !a.video_thumbs_tried[i] and ui.canvas.atlas.pictureSize(vk) == null)
                    {
                        a.video_thumbs_tried[i] = true;
                        if (wallpaper_mod.readCachedThumb(a.gpa, p.slice(), 256)) |img| {
                            defer img.deinit(a.gpa);
                            ui.canvas.atlas.picture(vk, .{
                                .format = .rgba8,
                                .width = img.width,
                                .height = img.height,
                                .bytes = img.pixels,
                            }) catch {};
                        }
                    }
                    ui.box(0, cr, theme.r_s, if (hov) theme.card_hover else theme.card);
                    if (vk.len > 0 and ui.canvas.pictureUse(vk) != null) ui.scene.item(0, .{
                        .picture = .{
                            .key = vk,
                            .rect = cr,
                            .fit = .cover,
                            .radii = @splat(theme.r_s),
                            .alpha = 1,
                        },
                    });
                    const pr = ui_mod.centered(
                        .{ .x = cr.x, .y = cr.y - 6, .w = cr.w, .h = cr.h },
                        24,
                        24,
                    );
                    ui.boxEdge(0, pr, 12, theme.rgb(0x0A0C10, 0.56), theme.rgb(0xFFFFFF, 0.28));
                    const ir: Rect = .{ .x = pr.x + 7.5, .y = pr.y + 6.5, .w = 11, .h = 11 };
                    ui.icon(ir, .play, theme.rgb(0xF8FAFC, 0.98));
                    const tag_r: Rect = .{ .x = cr.x + cr.w - 38, .y = cr.y + 6, .w = 32, .h = 16 };
                    ui.boxEdge(0, tag_r, 8, theme.rgb(0x0A0C10, 0.72), theme.rgb(0xFFFFFF, 0.20));
                    ui.label(
                        tag_r,
                        i18n.t("settings.desktop.live"),
                        10,
                        theme.rgb(0xF8FAFC, 0.98),
                        .bold,
                        .center,
                    );
                    const cap: Rect = .{ .x = cr.x, .y = cr.y + cr.h - 22, .w = cr.w, .h = 22 };
                    ui.box(0, cap, theme.r_s, theme.rgb(0x0A0C10, 0.66));
                    const cl: Rect = .{
                        .x = cr.x + 6,
                        .y = cr.y + cr.h - 21,
                        .w = cr.w - 12,
                        .h = 18,
                    };
                    const bn = model_mod.fileBaseName(p.slice());
                    ui.fitted(cl, bn, theme.caption, theme.rgb(0xF8FAFC, 0.96), .medium, .center);
                    const hov_edge = theme.alpha(theme.text_primary, 0.28);
                    const ec = if (active) theme.accent else if (hov) hov_edge else theme.outline;
                    ui.scene.item(0, .{ .box = .{
                        .rect = cr,
                        .radii = @splat(theme.r_s),
                        .fill = .{ .color = if (hov) theme.hover else theme.clear },
                        .edge = .{ .color = ec, .width = if (active) 2 else 1 },
                    } });
                    ui.hit(cr, hit_id);
                }
            }
        }
    }
    f.space(24);

    pages_widgets.section(a, f);
    f.space(24);

    const cid = app_mod.controlId;

    f.section(i18n.t("settings.desktop.icons"));
    _ = f.card(3 * widgets.row_h);
    f.toggleRow(cid(.desktop_icons), i18n.t("settings.desktop.icons_show"), "", cfg.icons);
    const size: ?usize = if (cfg.icon_size) |v| @backingInt(v) else null;
    const size_l = model_mod.texts(&.{
        "settings.desktop.size_large",
        "settings.desktop.size_medium",
        "settings.desktop.size_small",
    });
    f.segRow(
        app_mod.choiceBase(.desktop_size),
        i18n.t("settings.common.icon_size"),
        "",
        &size_l,
        size,
    );
    const sort: ?usize = if (cfg.sort) |v| @backingInt(v) else null;
    const sort_l = model_mod.texts(&.{
        "settings.desktop.sort_name",
        "settings.desktop.sort_mtime",
        "settings.desktop.sort_size",
    });
    f.segRow(app_mod.choiceBase(.desktop_sort), i18n.t("settings.desktop.sort"), "", &sort_l, sort);
    f.space(24);
    scriptTerminal(a, f);
    f.space(24);
    @import("pages_cmds.zig").draw(a, f);
    f.space(24);

    f.section(i18n.t("settings.desktop.icon_sets"));
    {
        const cur_set = cfg.icon_set.slice();
        const set_rows: usize = 1 + a.icon_sets.n + 1;
        _ = f.card(@as(f32, @floatFromInt(set_rows)) * widgets.row_h);
        {
            const r = f.rowR(i18n.t("settings.desktop.default_set"), "", 92);
            widgets.chip(
                ui,
                app_mod.id_icon_set,
                .{ .x = r.x + r.w - 84, .y = r.y + (r.h - 28) / 2, .w = 84, .h = 28 },
                if (cur_set.len == 0)
                    i18n.t("settings.common.in_use")
                else
                    i18n.t("settings.common.use"),
                cur_set.len == 0,
            );
        }
        for (0..a.icon_sets.n) |i| {
            const nm = a.icon_sets.nameAt(i);
            const active = std.mem.eql(u8, cur_set, nm);
            const r = f.rowR(nm, "", 126);
            const del_r: Rect = .{
                .x = r.x + r.w - 28,
                .y = r.y + (r.h - 28) / 2,
                .w = 28,
                .h = 28,
            };
            const dr = theme.controlRadius(28);
            ui.boxEdge(0, del_r, dr, theme.card_hover, theme.outline);
            _ = ui.button(app_mod.id_icon_set_del + @as(u32, @intCast(i)), del_r, dr);
            ui.icon(ui_mod.centered(del_r, 13, 13), .close, theme.destructive);
            const use_r: Rect = .{ .x = del_r.x - 84, .y = del_r.y, .w = 78, .h = 28 };
            const uid = app_mod.id_icon_set + 1 + @as(u32, @intCast(i));
            widgets.chip(
                ui,
                uid,
                use_r,
                if (active) i18n.t("settings.common.in_use") else i18n.t("settings.common.use"),
                active,
            );
        }
        {
            const r = f.row(i18n.t("settings.desktop.add_set"), "");
            const ab = widgets.pill(
                ui,
                cid(.icon_set_add),
                r,
                i18n.t("settings.desktop.add"),
                true,
            );
            const fr: Rect = .{ .x = r.x, .y = r.y, .w = r.w - ab.w - 8, .h = r.h };
            pages_sys.fieldRow(
                a,
                ui,
                .icon_set_name,
                fr,
                210,
                "",
                i18n.t("settings.desktop.set_placeholder"),
            );
        }
    }
}
