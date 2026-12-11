// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Global Search popup overlay for Calico Settings (top-bar trigger & Ctrl+F / Ctrl+K).
//! Searches across all Settings pages, feature keywords (bilingual EN + ZH), and live shortcuts.
const std = @import("std");
const files = @import("../core/files.zig");
const i18n = @import("../core/i18n.zig");
const loop_mod = @import("../core/loop.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const vlist = @import("../ui/vlist.zig");
const model_mod = @import("model.zig");
const caps_gate = @import("caps_gate.zig");
const sidebar_mod = @import("sidebar.zig");
const app_mod = @import("app.zig");

const App = app_mod.App;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Page = model_mod.Page;

pub const id_base: u32 = 0x8200;
const id_backdrop: u32 = id_base;
const id_panel: u32 = id_base + 1;
const id_input: u32 = id_base + 2;
const id_clear: u32 = id_base + 3;
const id_item_base: u32 = id_base + 0x10;
const id_end: u32 = id_base + 0x100;

const max_hits: usize = 64;
const row_h: f32 = 46;
const tag_scrim = ui_mod.tag("settings.search.scrim", 0);
const tag_panel = ui_mod.tag("settings.search.panel", 0);
const tag_sel = ui_mod.tag("settings.search.sel", 0);

pub const State = struct {
    open: bool = false,
    closing: bool = false,
    close_start_ns: u64 = 0,
    query: [96]u8 = undefined,
    query_len: usize = 0,
    selected: usize = 0,
    vscroll: vlist.SmoothScroll = .{},
    panel_rect: Rect = .{},
    input_rect: Rect = .{},
};

const CatalogEntry = struct {
    page: Page,
    en: []const u8,
    zh: []const u8,
    aliases: []const u8,
};

fn item(page: Page, comptime key: []const u8, aliases: []const u8) CatalogEntry {
    return .{
        .page = page,
        .en = i18n.tIn(key, .en),
        .zh = i18n.tIn(key, .zh),
        .aliases = aliases,
    };
}

const catalog = [_]CatalogEntry{
    item(.appearance, "settings.appearance.theme", "theme dark light auto"),
    item(.appearance, "settings.appearance.theme_liquid", "liquid glass refraction"),
    item(.appearance, "settings.appearance.theme_glass", "frosted glass blur opacity"),
    item(.appearance, "settings.appearance.accent", "color accent palette"),
    item(.appearance, "settings.appearance.font", "font family scale size"),
    item(.appearance, "settings.appearance.animations", "animation motion 200ms reduce"),
    item(.appearance, "settings.appearance.icons", "icon theme gtk cursor"),
    item(.appearance, "settings.appearance.language", "language english chinese"),
    item(.bar, "settings.bar.custom_mode", "bar top bottom island free"),
    item(.bar, "settings.bar.free_islands", "bar applet island left center right off"),
    item(.bar, "settings.bar.hover_hud", "bar workspace applet hover tip hud tooltip"),
    item(.bar, "settings.bar.tray_mono", "tray icon monochrome symbolic color style"),
    item(.bar, "settings.bar.hover_expand", "bar tray power arrow hover open expand"),
    item(.bar, "settings.bar.ime_icon", "bar input method ime icon badge fcitx"),
    item(.bar, "settings.bar.beside_dock", "split taskbar island weather status"),
    item(.bar, "settings.bar.applet_weather", "bar applet weather battery"),
    item(.dock, "settings.page.dock", "dock pin magnify autohide"),
    item(.dock, "settings.dock.previews", "dock bar window preview thumbnail hover"),
    item(.dock, "settings.dock.collapse_apps", "dock collapse apps row center capsule island"),
    item(.dock, "settings.dock.labels", "dock labels names icon text taskbar"),
    item(.launcher, "settings.launcher.view", "launcher launchpad grid list"),
    item(.desktop, "settings.desktop.edit", "desktop wallpaper video edit icons"),
    item(.displays, "settings.page.displays", "display monitor resolution scale vrr hdr"),
    item(.center, "settings.page.center", "control center weather media calendar"),
    item(.compositor, "settings.page.hyprland", "hyprland niri umbriel wm layout blur"),
    item(.workspaces, "system.ws.combined", "workspace name tiling scroll float"),
    item(.window_rules, "system.rules.list", "window rules class title float pin"),
    item(.shortcuts, "shortcuts.title", "shortcut keybind hotkey bind"),
    item(.ime, "system.ime.scale", "ime fcitx5 input method emoji candidate"),
    item(.sound, "system.sound.osd_pos", "sound audio volume mic osd position"),
    item(.network, "settings.page.network", "network wifi ethernet"),
    item(.notifications, "settings.page.notifications", "notification dnd timeout"),
    item(.lock, "system.lock.screen", "lock screen power idle sleep"),
    item(.resources, "settings.page.resources", "resources cpu memory gpu monitor"),
    item(.plugins, "settings.page.plugins", "plugin install extension"),
    item(.advanced, "settings.advanced.log_enabled", "advanced debug log trace"),
    item(.advanced, "settings.advanced.guide_open", "onboarding guide hud keybindings"),
    item(.about, "settings.page.about", "about version license calico"),
};

pub const Hit = struct {
    page: Page,
    title: []const u8,
    sub: []const u8,
    shortcut_q: []const u8 = "",
    is_shortcut: bool = false,
};

fn containsText(hay: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    return std.ascii.findIgnoreCase(hay, needle) != null or
        std.mem.indexOf(u8, hay, needle) != null;
}

fn pageTitles(p: Page) [2][]const u8 {
    return switch (p) {
        .compositor => .{
            if (model_mod.compositor_name.len > 0)
                model_mod.compositor_name.slice()
            else
                i18n.tIn("settings.page.hyprland", .en),
            if (model_mod.compositor_name.len > 0)
                model_mod.compositor_name.slice()
            else
                i18n.tIn("settings.page.hyprland", .zh),
        },
        inline else => |tag| .{
            i18n.tIn("settings.page." ++ @tagName(tag), .en),
            i18n.tIn("settings.page." ++ @tagName(tag), .zh),
        },
    };
}

pub fn collectHits(a: *const App, raw_q: []const u8, out: *[max_hits]Hit) usize {
    const q = std.mem.trim(u8, raw_q, " \t");
    var n: usize = 0;
    // Empty query shows all visible pages cleanly as quick navigation.
    if (q.len == 0) {
        for (std.enums.values(Page)) |p| {
            if (n >= max_hits) break;
            if (!caps_gate.shows(p)) continue;
            out[n] = .{ .page = p, .title = model_mod.title(p), .sub = "" };
            n += 1;
        }
        return n;
    }
    // 1. Match visible pages directly.
    for (std.enums.values(Page)) |p| {
        if (n >= max_hits) break;
        if (!caps_gate.shows(p)) continue;
        const pt = pageTitles(p);
        if (containsText(pt[0], q) or containsText(pt[1], q) or containsText(@tagName(p), q)) {
            out[n] = .{ .page = p, .title = model_mod.title(p), .sub = "" };
            n += 1;
        }
    }
    // 2. Match bilingual settings catalog entries.
    for (catalog) |e| {
        if (n >= max_hits) break;
        if (!caps_gate.shows(e.page)) continue;
        if (!containsText(e.en, q) and !containsText(e.zh, q) and !containsText(e.aliases, q))
            continue;
        const lbl = if (i18n.lang == .zh) e.zh else e.en;
        const ptitle = model_mod.title(e.page);
        if (std.mem.eql(u8, lbl, ptitle)) continue;
        out[n] = .{ .page = e.page, .title = lbl, .sub = ptitle };
        n += 1;
    }
    // 3. Match live shortcuts (when Hyprland shortcuts contribution is compiled).
    if (comptime @hasField(@TypeOf(a.keys), "set")) {
        if (caps_gate.shows(.shortcuts) and a.keys.loaded) {
            for (a.keys.set.binds.items, 0..) |*b, idx| {
                if (n >= max_hits) break;
                const sub = if (idx < a.keys.subs.len) a.keys.subs[idx] else b.action;
                if (!containsText(b.combo, q) and !containsText(b.action, q) and
                    !containsText(sub, q)) continue;
                out[n] = .{
                    .page = .shortcuts,
                    .title = b.combo,
                    .sub = sub,
                    .shortcut_q = b.combo,
                    .is_shortcut = true,
                };
                n += 1;
            }
        }
    }
    return n;
}

pub fn toggle(a: *App) void {
    if (a.search.open) close(a) else open(a);
}

pub fn open(a: *App) void {
    if (a.editing != null) a.commitField();
    const s = &a.search;
    s.open = true;
    s.closing = false;
    s.query_len = 0;
    s.selected = 0;
    s.vscroll.reset();
    a.preedit_len = 0;
    if (comptime @hasField(@TypeOf(a.keys), "set")) {
        if (caps_gate.shows(.shortcuts) and !a.keys.loaded) {
            a.keys.load(a.gpa, a.config_home.slice());
        }
    }
    ui_mod.motion.fadeIn(a.window, tag_scrim, 0);
    ui_mod.motion.popIn(a.window, tag_panel, 0.94);
    a.window.wantTextInput(true, .{ .x = 240, .y = 80, .w = 400, .h = 36 });
    a.window.invalidate();
}

pub fn close(a: *App) void {
    const s = &a.search;
    if (!s.open) return;
    s.open = false;
    s.closing = true;
    s.close_start_ns = loop_mod.nowNs();
    a.preedit_len = 0;
    a.window.wantTextInput(false, .{});
    ui_mod.motion.fadeOut(a.window, tag_scrim);
    ui_mod.motion.popOut(a.window, tag_panel, 0.94);
    a.window.invalidate();
}

pub fn appendText(a: *App, utf8: []const u8) void {
    const s = &a.search;
    if (!s.open or utf8.len == 0) return;
    for (utf8) |ch| {
        if (s.query_len >= s.query.len) break;
        s.query[s.query_len] = ch;
        s.query_len += 1;
    }
    s.selected = 0;
    s.vscroll.reset();
    a.window.invalidate();
}

pub fn scroll(a: *App, at: [2]f32, dy: f32) bool {
    const s = &a.search;
    if (!s.open) return false;
    const pr = s.panel_rect;
    const in_panel = at[0] >= pr.x and at[0] <= pr.x + pr.w and
        at[1] >= pr.y and at[1] <= pr.y + pr.h;
    if (in_panel) {
        const list_h = @max(@as(f32, 1), pr.h - 60);
        if (s.vscroll.scrollBy(dy, list_h)) a.window.invalidate();
    }
    return true;
}

pub fn handleKey(a: *App, sym: u32, text: []const u8, ctrl: bool) bool {
    if (ctrl and (sym == 'f' or sym == 'F' or sym == 'k' or sym == 'K')) {
        toggle(a);
        return true;
    }
    const s = &a.search;
    if (!s.open) return false;
    var hits: [max_hits]Hit = undefined;
    const n = collectHits(a, s.query[0..s.query_len], &hits);
    switch (sym) {
        0xff1b => close(a), // Escape
        0xff52 => { // Up
            if (n > 0) {
                s.selected = if (s.selected > 0) s.selected - 1 else n - 1;
                ensureSelected(s);
                a.window.invalidate();
            }
        },
        0xff54 => { // Down
            if (n > 0) {
                s.selected = (s.selected + 1) % n;
                ensureSelected(s);
                a.window.invalidate();
            }
        },
        0xff0d, 0xff8d => { // Enter
            if (n > 0) activate(a, hits[@min(s.selected, n - 1)]);
        },
        0xff08 => { // BackSpace
            s.query_len = files.popUtf8(&s.query, s.query_len);
            s.selected = 0;
            s.vscroll.reset();
            a.window.invalidate();
        },
        else => {
            if (!ctrl and text.len > 0 and text[0] >= 0x20 and text[0] != 0x7f) {
                appendText(a, text);
            }
        },
    }
    return true;
}

fn ensureSelected(s: *State) void {
    const vh = @max(@as(f32, row_h), s.panel_rect.h - 64);
    const y0 = @as(f32, @floatFromInt(s.selected)) * row_h;
    s.vscroll.ensureVisible(y0, y0 + row_h, vh);
}

fn activate(a: *App, hit: Hit) void {
    close(a);
    a.showPage(hit.page);
    if (comptime @hasField(@TypeOf(a.keys), "search")) {
        if (hit.is_shortcut) {
            a.keys.search.set(hit.shortcut_q);
            a.vscroll.reset();
        }
    }
    a.window.invalidate();
}

pub fn click(a: *App, id: u32) bool {
    if (id < id_base or id >= id_end) return false;
    const s = &a.search;
    if (!s.open) return true;
    switch (id) {
        id_backdrop => close(a),
        id_clear => {
            s.query_len = 0;
            s.selected = 0;
            s.vscroll.reset();
            a.window.invalidate();
        },
        id_panel, id_input => {},
        else => if (id >= id_item_base) {
            const idx = id - id_item_base;
            var hits: [max_hits]Hit = undefined;
            const n = collectHits(a, s.query[0..s.query_len], &hits);
            if (idx < n) activate(a, hits[idx]);
        },
    }
    return true;
}

pub fn draw(a: *App, ui: *Ui) void {
    const s = &a.search;
    if (!s.open) {
        if (!s.closing) return;
        const elapsed = ui.now_ns -| s.close_start_ns;
        if (elapsed >= ui_mod.motion.close_delay_ms * std.time.ns_per_ms) {
            s.closing = false;
            return;
        }
        ui.retry = true;
    }

    var hits: [max_hits]Hit = undefined;
    const raw = s.query[0..s.query_len];
    const n = collectHits(a, raw, &hits);
    if (n > 0 and s.selected >= n) s.selected = n - 1;

    // Dimmed backdrop scrim.
    ui.push(tag_scrim, .{});
    const scrim_a: f32 = if (theme.is_light) 0.24 else 0.44;
    ui.box(0, ui.bounds(), 0, theme.alpha(theme.window_bg, scrim_a));
    if (s.open) ui.hit(ui.bounds(), id_backdrop);
    ui.pop();

    const pw = @min(@as(f32, 540), @max(@as(f32, 340), ui.width - 80));
    const max_list_h = @min(@as(f32, 380), @max(@as(f32, 140), ui.height - 180));
    const header_h: f32 = 54;
    const body_h = if (n == 0)
        @as(f32, 68)
    else
        @min(max_list_h, @as(f32, @floatFromInt(n)) * row_h + 12);
    const ph = header_h + body_h;
    const panel: Rect = .{
        .x = ui.snap((ui.width - pw) / 2),
        .y = ui.snap(@min(@as(f32, 68), (ui.height - ph) * 0.25)),
        .w = pw,
        .h = ph,
    };
    s.panel_rect = panel;

    ui.push(tag_panel, .{});
    ui.glass(panel, .l2, theme.r_l);
    if (s.open) ui.hit(panel, id_panel);

    // Search input header row.
    const in_r: Rect = .{ .x = panel.x + 14, .y = panel.y + 10, .w = panel.w - 28, .h = 34 };
    s.input_rect = in_r;
    if (s.open) {
        ui.hit(in_r, id_input);
        a.window.textinput.setCursor(a.window, .{
            .x = @intFromFloat(@max(0, in_r.x)),
            .y = @intFromFloat(@max(0, in_r.y)),
            .w = @intFromFloat(@max(1, in_r.w)),
            .h = @intFromFloat(@max(1, in_r.h)),
        });
    }
    ui.icon(.{ .x = in_r.x + 4, .y = in_r.y + 9, .w = 16, .h = 16 }, .search, theme.accent);

    // Clear button / Esc hint at right of input.
    var text_right = in_r.x + in_r.w;
    if (s.query_len > 0) {
        const clr: Rect = .{ .x = text_right - 26, .y = in_r.y + 4, .w = 26, .h = 26 };
        _ = ui.button(id_clear, clr, theme.controlRadius(26));
        ui.icon(ui_mod.centered(clr, 12, 12), .close, theme.text_secondary);
        text_right = clr.x - 6;
    } else {
        const esc_r: Rect = .{ .x = text_right - 36, .y = in_r.y + 6, .w = 36, .h = 22 };
        ui.boxEdge(0, esc_r, theme.r_s, theme.card_hover, theme.outline);
        ui.label(esc_r, "Esc", theme.caption, theme.text_tertiary, .medium, .center);
        text_right = esc_r.x - 8;
    }

    const pre = a.preedit_buf[0..a.preedit_len];
    const tx = in_r.x + 28;
    const tw_avail = @max(@as(f32, 40), text_right - tx);
    const tr: Rect = .{ .x = tx, .y = in_r.y, .w = tw_avail, .h = in_r.h };
    if (raw.len == 0 and pre.len == 0) {
        const ph_txt = i18n.t("settings.app.search_hint");
        ui.fitted(tr, ph_txt, theme.body, theme.text_tertiary, .regular, .start);
    } else {
        const shown = if (pre.len > 0) ui.fmt("{s}{s}", .{ raw, pre }) else raw;
        ui.fitted(tr, shown, theme.body, theme.text_primary, .medium, .start);
    }
    if (s.open) {
        const shown = if (pre.len > 0) ui.fmt("{s}{s}", .{ raw, pre }) else raw;
        const cw = if (shown.len > 0)
            @min(tw_avail - 2, ui.textWidth(shown, theme.body, .medium))
        else
            0;
        ui.box(0, .{
            .x = tx + cw + 1, .y = in_r.y + (in_r.h - 18) / 2, .w = 1.5, .h = 18,
        }, 0.75, theme.accent);
    }

    ui.separator(.{
        .x = panel.x + 12, .y = panel.y + header_h - 1, .w = panel.w - 24, .h = 1,
    });

    // Virtualized results list.
    const list_r: Rect = .{
        .x = panel.x, .y = panel.y + header_h, .w = panel.w, .h = body_h,
    };
    if (n == 0) {
        ui.label(
            list_r,
            i18n.t("settings.app.search_empty"),
            theme.body,
            theme.text_tertiary,
            .regular,
            .center,
        );
    } else {
        s.vscroll.extent = @as(f32, @floatFromInt(n)) * row_h + 12;
        if (s.vscroll.step(ui.now_ns, list_r.h)) ui.retry = true;
        const sy = ui.snap(s.vscroll.pos);
        ui.push(0, .{ .clip = .{ .rect = list_r } });
        ui.push(0, .{ .transform = .{ 1, 0, 0, 1, 0, -sy } });
        const g = vlist.geometry(.{ .total = @intCast(n) }, .{ .main = row_h });
        const span = vlist.visibleOverscan(g, sy - 6, sy - 6 + list_r.h, 1);
        for (span[0]..span[1]) |i| {
            const h = hits[i];
            const iy = list_r.y + 6 + vlist.start(g, @intCast(i));
            const rr: Rect = .{
                .x = list_r.x + 10, .y = iy + 2, .w = list_r.w - 20, .h = row_h - 4,
            };
            const id = id_item_base + @as(u32, @intCast(i));
            const sel = i == s.selected;
            const rad = theme.controlRadius(rr.h);
            if (sel) {
                const bg = theme.alpha(theme.accent, if (theme.is_light) 0.14 else 0.22);
                ui.glide(tag_sel, rr, rad, bg);
            }
            if (s.open) _ = ui.button(id, rr, rad);
            const ic_col = if (sel) theme.accent else theme.text_secondary;
            const ic_r: Rect = .{ .x = rr.x + 12, .y = rr.y + (rr.h - 16) / 2, .w = 16, .h = 16 };
            ui.icon(ic_r, sidebar_mod.pageIcon(h.page), ic_col);
            const tx_x = ic_r.x + 26;
            const tx_w = @max(@as(f32, 60), rr.x + rr.w - tx_x - 12);
            if (h.sub.len > 0) {
                ui.fitted(
                    .{ .x = tx_x, .y = rr.y + 4, .w = tx_w, .h = 18 },
                    h.title,
                    theme.body,
                    theme.text_primary,
                    if (sel) .bold else .medium,
                    .start,
                );
                ui.fitted(
                    .{ .x = tx_x, .y = rr.y + 22, .w = tx_w, .h = 16 },
                    h.sub,
                    theme.footnote,
                    theme.text_secondary,
                    .regular,
                    .start,
                );
            } else {
                ui.fitted(
                    .{ .x = tx_x, .y = rr.y, .w = tx_w, .h = rr.h },
                    h.title,
                    theme.body,
                    theme.text_primary,
                    if (sel) .bold else .medium,
                    .start,
                );
            }
        }
        ui.pop();
        ui.pop();
        ui.scrollbar(
            .{ .x = list_r.x, .y = list_r.y + 4, .w = list_r.w - 3, .h = @max(16, list_r.h - 8) },
            s.vscroll.extent,
            s.vscroll.pos,
        );
    }
    ui.pop();
}

test "global search matches bilingual catalog entries and pages" {
    try std.testing.expect(containsText("Liquid Glass", "liquid"));
    try std.testing.expect(containsText("Liquid Glass", "GLASS"));
    try std.testing.expect(catalog.len >= 20);
}
