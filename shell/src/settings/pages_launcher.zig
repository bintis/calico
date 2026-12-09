// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Launcher pages on the Launcher settings page. The list shows the tabs of
//! the launcher in order. Each row moves, hides, edits or deletes a page.
//! The editor sets the name, icon, categories and explicit apps of one user
//! page. All changes go to the [launcher] pages key of shell.toml.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const ui_mod = @import("../ui/ui.zig");
const apps_mod = @import("../services/apps.zig");
const widgets = @import("widgets.zig");
const pages_sys = @import("pages_sys.zig");
const app_mod = @import("app.zig");

const lp = config.launcher_pages;
const App = app_mod.App;
const Form = widgets.Form;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Page = lp.Page;

/// Hit ids (the range 0xB000..0xB140 is free in app.zig). Row ids add the page index.
pub const id_up: u32 = 0xB000;
pub const id_down: u32 = 0xB010;
pub const id_eye: u32 = 0xB020;
pub const id_edit: u32 = 0xB030;
pub const id_del: u32 = 0xB040;
pub const id_add: u32 = 0xB050;
pub const id_done: u32 = 0xB051;
pub const id_mode: u32 = 0xB052; // + 0 (add) or 1 (exclude)
pub const id_icon: u32 = 0xB060; // + 0 (no icon) or 1 + icon index
pub const id_cat: u32 = 0xB0A0; // + chip index
pub const id_added: u32 = 0xB0C0; // + chip index
pub const id_excl: u32 = 0xB0E0; // + chip index
pub const id_hit: u32 = 0xB100; // + hit index
pub const id_end: u32 = 0xB140;

pub const max_hits = 12;
const max_chips = 32;
const btn: f32 = 28;

/// The icons that a page can use.
pub const icon_choices = [_]ui_mod.Icon{
    .grid,     .apps,  .folder, .terminal,   .globe, .music,  .image,   .monitor, .settings,
    .sparkle,  .user,  .file,   .calculator, .cpu,   .memory, .calendar, .bell,   .lock,
    .github,   .mic,   .speaker, .wifi,      .list,  .pin,    .sun,     .moon,
};

/// Editor state. The settings program has one window, so one state is enough.
pub const State = struct {
    /// Index of the user page in the editor.
    open: ?usize = null,
    /// Index of the page that waits for a second delete click.
    confirm_del: ?usize = null,
    exclude_mode: bool = false,
    query: config.FixedText(64) = .{},
    /// Indexes into App.apps.list of the apps that match the query.
    hits: [max_hits]u16 = @splat(0),
    hit_n: usize = 0,
};
pub var state: State = .{};

fn pages(a: *const App) lp.List {
    return a.model.cfg.launcherPages();
}

fn save(a: *App, list: *const lp.List) void {
    var buf: [lp.literal_cap]u8 = undefined;
    const lit = list.literal(&buf) orelse return;
    a.model.set("launcher", "pages", lit);
}

/// The label of a page in the UI language.
fn pageLabel(p: *const Page) []const u8 {
    return switch (p.kind) {
        .all => i18n.t("surfaces.launcher.all"),
        .frequent => i18n.t("surfaces.launcher.frequent"),
        .page => config.categoryLabel(p.name.slice()),
    };
}

fn pageIcon(p: *const Page) ui_mod.Icon {
    if (std.meta.stringToEnum(ui_mod.Icon, p.icon.slice())) |ic| return ic;
    return switch (p.kind) {
        .all => .apps,
        .frequent => .sparkle,
        .page => .folder,
    };
}

fn csvCount(csv: []const u8) usize {
    var n: usize = 0;
    var it = std.mem.tokenizeScalar(u8, csv, ',');
    while (it.next()) |raw| {
        if (std.mem.trim(u8, raw, " \t").len > 0) n += 1;
    }
    return n;
}

/// The category chips of a page: the preset categories, then the other
/// categories or tags of the page. Returns the count.
fn catIds(p: *const Page, out: *[max_chips][]const u8) usize {
    var n: usize = 0;
    for (config.launcher_preset_categories) |c| {
        out[n] = c;
        n += 1;
    }
    var it = std.mem.tokenizeScalar(u8, p.cats.slice(), ',');
    while (it.next()) |raw| {
        const t = std.mem.trim(u8, raw, " \t");
        if (t.len == 0 or n >= out.len) continue;
        var known = false;
        for (out[0..n]) |c| known = known or std.mem.eql(u8, c, t);
        if (known) continue;
        out[n] = t;
        n += 1;
    }
    return n;
}

/// The app ids of a comma list. Returns the count.
fn appIds(csv: []const u8, out: *[max_chips][]const u8) usize {
    var n: usize = 0;
    var it = std.mem.tokenizeScalar(u8, csv, ',');
    while (it.next()) |raw| {
        const t = std.mem.trim(u8, raw, " \t");
        if (t.len == 0 or n >= out.len) continue;
        out[n] = t;
        n += 1;
    }
    return n;
}

fn appName(a: *const App, id: []const u8) []const u8 {
    for (a.apps.list.items) |*app| {
        if (std.mem.eql(u8, app.id, id)) return app.name;
    }
    return id;
}

/// Chip positions that wrap at the row width.
const Flow = struct {
    x0: f32,
    w: f32,
    x: f32,
    y: f32,

    fn init(x: f32, y: f32, w: f32) Flow {
        return .{ .x0 = x, .w = w, .x = x, .y = y };
    }

    fn place(fl: *Flow, w: f32) Rect {
        const pw = @min(fl.w, w);
        if (fl.x > fl.x0 and fl.x + pw > fl.x0 + fl.w) {
            fl.x = fl.x0;
            fl.y += 34;
        }
        const r: Rect = .{ .x = fl.x, .y = fl.y, .w = pw, .h = 28 };
        fl.x += pw + 6;
        return r;
    }
};

fn chipW(ui: *Ui, label: []const u8) f32 {
    return @max(@as(f32, 48), ui.textWidth(label, theme.footnote, .medium) + 22);
}

/// Height of a caption and a block of chips with these labels.
fn chipBlockH(ui: *Ui, w: f32, labels: []const []const u8) f32 {
    var fl: Flow = .init(0, 0, w);
    for (labels) |l| _ = fl.place(chipW(ui, l));
    return 34 + (if (labels.len > 0) fl.y + 28 else 16) + 12;
}

fn caption(ui: *Ui, r: Rect, label: []const u8, hint: []const u8) void {
    const lr: Rect = .{ .x = r.x, .y = r.y + 10, .w = r.w, .h = 18 };
    ui.fitted(lr, label, theme.body, theme.text_primary, .medium, .start);
    if (hint.len == 0) return;
    const hx = r.x + ui.textWidth(label, theme.body, .medium) + 12;
    const hr: Rect = .{ .x = hx, .y = r.y + 11, .w = @max(0, r.x + r.w - hx), .h = 16 };
    ui.fitted(hr, hint, theme.footnote, theme.text_secondary, .regular, .start);
}

/// A caption and chips. id + i is the hit id of chip i.
const Block = struct {
    label: []const u8,
    hint: []const u8 = "",
    labels: []const []const u8,
    on: []const bool,
    /// Hit id of chip 0.
    id: u32,
};

fn chipBlock(ui: *Ui, r: Rect, b: Block) void {
    caption(ui, r, b.label, b.hint);
    const labels = b.labels;
    const on = b.on;
    const id = b.id;
    var fl: Flow = .init(r.x, r.y + 34, r.w);
    for (labels, 0..) |l, i| {
        widgets.chip(ui, id + @as(u32, @intCast(i)), fl.place(chipW(ui, l)), l, on[i]);
    }
}

fn square(x: f32, y: f32) Rect {
    return .{ .x = x, .y = y, .w = btn, .h = btn };
}

fn iconButton(ui: *Ui, id: u32, r: Rect, icon: ui_mod.Icon, color: anytype) void {
    _ = ui.button(id, r, theme.r_s);
    ui.icon(ui_mod.centered(r, 14, 14), icon, color);
}

/// Draw the page list and, when a page is open, its editor.
pub fn draw(a: *App, f: *Form) void {
    const ui = f.ui;
    var list = pages(a);
    if (state.open) |o| {
        if (o >= list.n or list.items[o].kind != .page) state.open = null;
    }
    f.sectionButton(
        i18n.t("settings.launcher.pages"),
        app_mod.controlId(.launcher_cats_reset),
        i18n.t("settings.common.reset_default"),
    );
    _ = f.card(@as(f32, @floatFromInt(list.n + 1)) * widgets.row_h);
    const vr = f.virtualRows(list.n, widgets.row_h, 1);
    const items = list.slice();
    for (vr.first..vr.end) |i| {
        const r = vr.rowRect(ui, i);
        drawRow(a, ui, &list, &items[i], i, r);
    }
    const ar = f.rowR(i18n.t("settings.launcher.pages_hint"), "", 160);
    if (list.n < lp.max_pages)
        _ = widgets.pill(ui, id_add, ar, i18n.t("settings.launcher.add_page"), true);
    if (state.open) |o| {
        f.space(24);
        drawEditor(a, f, &list.items[o]);
    }
}

fn drawRow(a: *App, ui: *Ui, list: *const lp.List, p: *const Page, i: usize, r: Rect) void {
    const idx: u32 = @intCast(i);
    const freq_off = p.kind == .frequent and !a.model.cfg.launcher.show_frequent;
    const hidden = p.hidden or freq_off;
    const ink = if (hidden) theme.text_tertiary else theme.text_primary;
    const sec = theme.text_secondary;
    ui.icon(.{ .x = r.x, .y = r.y + (r.h - 18) / 2, .w = 18, .h = 18 }, pageIcon(p), ink);

    // Buttons from the right: delete, edit (user pages), hide, down, up.
    var bx = r.x + r.w;
    const by = r.y + (r.h - btn) / 2;
    if (p.kind == .page) {
        if (state.confirm_del == i) {
            const dr: Rect = .{ .x = bx - 120, .y = r.y, .w = 120, .h = r.h };
            const del_label = i18n.t("settings.launcher.delete_confirm");
            const b = widgets.pill(ui, id_del + idx, dr, del_label, true);
            bx = b.x - 4;
        } else {
            bx -= btn;
            iconButton(ui, id_del + idx, square(bx, by), .trash, sec);
            bx -= 4;
        }
        bx -= btn;
        const on = state.open == i;
        iconButton(ui, id_edit + idx, square(bx, by), .sliders, if (on) theme.accent else sec);
        bx -= 4;
    }
    bx -= btn;
    iconButton(ui, id_eye + idx, square(bx, by), if (hidden) .eye_off else .eye, sec);
    bx -= 4 + btn;
    if (i + 1 < list.n) iconButton(ui, id_down + idx, square(bx, by), .chevron_down, sec);
    bx -= 4 + btn;
    if (i > 0) iconButton(ui, id_up + idx, square(bx, by), .chevron_up, sec);

    const tx = r.x + 30;
    const tw = @max(0, bx - 8 - tx);
    const sub = switch (p.kind) {
        .all => i18n.t("settings.launcher.page_all_sub"),
        .frequent => i18n.t("settings.launcher.page_freq_sub"),
        .page => i18n.fmt(ui, "settings.launcher.page_sub", .{
            csvCount(p.cats.slice()), csvCount(p.add.slice()), csvCount(p.exclude.slice()),
        }),
    };
    const lr: Rect = .{ .x = tx, .y = r.y + r.h / 2 - 19, .w = tw, .h = 18 };
    ui.fitted(lr, pageLabel(p), theme.body, ink, .medium, .start);
    const sr: Rect = .{ .x = tx, .y = r.y + r.h / 2 + 2, .w = tw, .h = 16 };
    ui.fitted(sr, sub, theme.footnote, sec, .regular, .start);
}

/// The query of the app field: the text in edit, else the stored query.
fn query(a: *const App) []const u8 {
    if (a.editing) |e| if (e == .launcher_app_query) return a.edit_buf[0..a.edit_len];
    return state.query.slice();
}

fn findHits(a: *const App, p: *const Page) void {
    state.hit_n = 0;
    const q = std.mem.trim(u8, query(a), " ");
    if (q.len == 0) return;
    for (a.apps.list.items, 0..) |*app, i| {
        if (state.hit_n >= max_hits or i > std.math.maxInt(u16)) break;
        if (apps_mod.score(app.*, q) <= 0) continue;
        const own = if (state.exclude_mode) p.exclude.slice() else p.add.slice();
        if (config.hasCategory(own, app.id)) continue;
        state.hits[state.hit_n] = @intCast(i);
        state.hit_n += 1;
    }
}

fn drawEditor(a: *App, f: *Form, p: *const Page) void {
    const ui = f.ui;
    const inner = f.w - 2 * widgets.pad;
    findHits(a, p);

    var cat_ids: [max_chips][]const u8 = undefined;
    const cat_n = catIds(p, &cat_ids);
    var cat_labels: [max_chips][]const u8 = undefined;
    var cat_on: [max_chips]bool = undefined;
    for (cat_ids[0..cat_n], 0..) |c, i| {
        cat_labels[i] = config.categoryLabel(c);
        cat_on[i] = config.hasCategory(p.cats.slice(), c);
    }
    var add_ids: [max_chips][]const u8 = undefined;
    const add_n = appIds(p.add.slice(), &add_ids);
    var ex_ids: [max_chips][]const u8 = undefined;
    const ex_n = appIds(p.exclude.slice(), &ex_ids);
    var add_labels: [max_chips][]const u8 = undefined;
    for (add_ids[0..add_n], 0..) |id, i| add_labels[i] = appName(a, id);
    var ex_labels: [max_chips][]const u8 = undefined;
    for (ex_ids[0..ex_n], 0..) |id, i| ex_labels[i] = appName(a, id);
    var hit_labels: [max_hits][]const u8 = undefined;
    for (state.hits[0..state.hit_n], 0..) |h, i| hit_labels[i] = a.apps.list.items[h].name;
    const all_on: [max_chips]bool = @splat(true);
    const off: [max_chips]bool = @splat(false);

    var icon_fl: Flow = .init(0, 0, inner);
    for (0..icon_choices.len + 1) |_| _ = icon_fl.place(btn + 6);
    const icon_h = 34 + icon_fl.y + 34 + 8;
    const cat_h = chipBlockH(ui, inner, cat_labels[0..cat_n]);
    const hit_h = if (state.hit_n > 0) chipBlockH(ui, inner, hit_labels[0..state.hit_n]) else 0;
    const add_h = if (add_n > 0) chipBlockH(ui, inner, add_labels[0..add_n]) else 0;
    const ex_h = if (ex_n > 0) chipBlockH(ui, inner, ex_labels[0..ex_n]) else 0;

    f.section(pageLabel(p));
    _ = f.card(4 * widgets.row_h + icon_h + cat_h + hit_h + add_h + ex_h);

    const nr = f.rowR(i18n.t("settings.launcher.page_name"), "", 320);
    const name_ph = i18n.t("settings.launcher.new_page");
    pages_sys.fieldRow(a, ui, .launcher_page_name, nr, 300, pageLabel(p), name_ph);

    const ir = f.rowH("", "", icon_h);
    if (widgets.visible(ui, ir.y, ir.h)) {
        caption(ui, ir, i18n.t("settings.launcher.page_icon"), "");
        var fl: Flow = .init(ir.x, ir.y + 34, ir.w);
        const cur = std.meta.stringToEnum(ui_mod.Icon, p.icon.slice());
        for (0..icon_choices.len + 1) |k| {
            const cell = fl.place(btn + 6);
            const r: Rect = .{ .x = cell.x, .y = cell.y, .w = btn + 6, .h = btn + 6 };
            const sel = if (cur) |c| k > 0 and c == icon_choices[k - 1] else k == 0;
            widgets.chip(ui, id_icon + @as(u32, @intCast(k)), r, "", sel);
            const ic: ui_mod.Icon = if (k == 0) .close else icon_choices[k - 1];
            const ink = if (sel) theme.accent else theme.text_secondary;
            ui.icon(ui_mod.centered(r, 16, 16), ic, ink);
        }
    }

    const cr = f.rowH("", "", cat_h);
    if (widgets.visible(ui, cr.y, cr.h))
        chipBlock(ui, cr, .{
            .label = i18n.t("settings.launcher.page_cats"),
            .hint = i18n.t("settings.launcher.page_cats_sub"),
            .labels = cat_labels[0..cat_n],
            .on = cat_on[0..cat_n],
            .id = id_cat,
        });

    const mr = f.rowR(
        i18n.t("settings.launcher.page_apps"),
        i18n.t("settings.launcher.page_apps_sub"),
        220,
    );
    const modes = [_][]const u8{
        i18n.t("settings.launcher.mode_add"),
        i18n.t("settings.launcher.mode_exclude"),
    };
    widgets.segmented(ui, id_mode, mr, &modes, @as(usize, if (state.exclude_mode) 1 else 0));

    const qr = f.rowR(i18n.t("settings.launcher.app_search"), "", 320);
    const q_ph = i18n.t("settings.launcher.app_search_ph");
    pages_sys.fieldRow(a, ui, .launcher_app_query, qr, 300, state.query.slice(), q_ph);

    if (state.hit_n > 0) {
        const hr = f.rowH("", "", hit_h);
        if (widgets.visible(ui, hr.y, hr.h))
            chipBlock(ui, hr, .{
                .label = i18n.t("settings.launcher.app_hits"),
                .labels = hit_labels[0..state.hit_n],
                .on = off[0..state.hit_n],
                .id = id_hit,
            });
    }
    if (add_n > 0) {
        const r = f.rowH("", "", add_h);
        if (widgets.visible(ui, r.y, r.h))
            chipBlock(ui, r, .{
                .label = i18n.t("settings.launcher.added"),
                .hint = i18n.t("settings.launcher.click_remove"),
                .labels = add_labels[0..add_n],
                .on = all_on[0..add_n],
                .id = id_added,
            });
    }
    if (ex_n > 0) {
        const r = f.rowH("", "", ex_h);
        if (widgets.visible(ui, r.y, r.h))
            chipBlock(ui, r, .{
                .label = i18n.t("settings.launcher.excluded"),
                .hint = i18n.t("settings.launcher.click_remove"),
                .labels = ex_labels[0..ex_n],
                .on = all_on[0..ex_n],
                .id = id_excl,
            });
    }
    const dr = f.rowR("", "", 120);
    _ = widgets.pill(ui, id_done, dr, i18n.t("settings.launcher.done"), false);
}

var name_text: config.FixedText(lp.name_cap) = .{};

/// The text of the name field when editing starts.
pub fn nameText(a: *const App) []const u8 {
    const o = state.open orelse return "";
    const list = pages(a);
    if (o >= list.n) return "";
    name_text.set(pageLabel(&list.items[o]));
    return name_text.slice();
}

/// Rename the open page. Names that are not valid or in use are ignored.
pub fn rename(a: *App, value: []const u8) void {
    const o = state.open orelse return;
    var list = pages(a);
    if (o >= list.n or list.items[o].kind != .page) return;
    const p = &list.items[o];
    const name = std.mem.trim(u8, value, " \t");
    if (std.mem.eql(u8, name, pageLabel(p))) return;
    if (Page.make(name, "") == null) return;
    if (list.find(name)) |other| if (other != o) return;
    p.name.set(name);
    save(a, &list);
}

pub fn setQuery(value: []const u8) void {
    state.query.set(std.mem.trim(u8, value, " \t"));
}

/// A name for a new page that no other page uses.
fn newName(list: *const lp.List, buf: []u8) []const u8 {
    const base = i18n.t("settings.launcher.new_page");
    if (list.find(base) == null) return base;
    var k: usize = 2;
    while (k < 100) : (k += 1) {
        const n = std.fmt.bufPrint(buf, "{s} {d}", .{ base, k }) catch return base;
        if (list.find(n) == null) return n;
    }
    return base;
}

/// Handle a click in the id range of this module. True when handled.
pub fn handleClick(a: *App, id: u32) bool {
    if (id < id_up or id >= id_end) {
        state.confirm_del = null;
        return false;
    }
    var list = pages(a);
    const rel = id & 0xF;
    if (!(id >= id_del and id < id_del + 0x10)) state.confirm_del = null;
    if (id >= id_up and id < id_up + 0x10) {
        if (list.move(rel, true)) {
            fixOpen(rel, rel - 1);
            save(a, &list);
        }
    } else if (id >= id_down and id < id_down + 0x10) {
        if (list.move(rel, false)) {
            fixOpen(rel, rel + 1);
            save(a, &list);
        }
    } else if (id >= id_eye and id < id_eye + 0x10) {
        if (rel >= list.n) return true;
        const p = &list.items[rel];
        if (p.kind == .frequent) {
            const show = p.hidden or !a.model.cfg.launcher.show_frequent;
            if (p.hidden) {
                p.hidden = false;
                save(a, &list);
            }
            a.model.setBool("launcher", "show_frequent", show);
        } else {
            p.hidden = !p.hidden;
            save(a, &list);
        }
    } else if (id >= id_edit and id < id_edit + 0x10) {
        if (rel >= list.n or list.items[rel].kind != .page) return true;
        state.open = if (state.open == rel) null else rel;
        state.query = .{};
        a.apps.load();
    } else if (id >= id_del and id < id_del + 0x10) {
        if (rel >= list.n or list.items[rel].kind != .page) return true;
        if (state.confirm_del != rel) {
            state.confirm_del = rel;
            return true;
        }
        state.confirm_del = null;
        list.remove(rel);
        if (state.open) |o| {
            if (o == rel) state.open = null else if (o > rel) state.open = o - 1;
        }
        save(a, &list);
    } else if (id == id_add) {
        var nbuf: [lp.name_cap]u8 = undefined;
        const p = Page.make(newName(&list, &nbuf), "") orelse return true;
        if (!list.append(p)) return true;
        state.open = list.n - 1;
        state.query = .{};
        a.apps.load();
        save(a, &list);
    } else if (id == id_done) {
        state.open = null;
    } else {
        const o = state.open orelse return true;
        if (o >= list.n or list.items[o].kind != .page) return true;
        if (editorClick(a, &list.items[o], id)) save(a, &list);
    }
    return true;
}

/// Keep the editor on the same page after a move from index from to index to.
fn fixOpen(from: usize, to: usize) void {
    const o = state.open orelse return;
    if (o == from) state.open = to else if (o == to) state.open = from;
}

/// A click inside the editor of page p. True when p changed.
fn editorClick(a: *App, p: *Page, id: u32) bool {
    if (id >= id_mode and id < id_mode + 2) {
        state.exclude_mode = id == id_mode + 1;
        return false;
    }
    if (id >= id_icon and id < id_icon + icon_choices.len + 1) {
        const k = id - id_icon;
        p.icon.set(if (k == 0) "" else @tagName(icon_choices[k - 1]));
        return true;
    }
    if (id >= id_cat and id < id_cat + max_chips) {
        var ids: [max_chips][]const u8 = undefined;
        const n = catIds(p, &ids);
        const k = id - id_cat;
        if (k >= n) return false;
        // toggleCat builds the new list in its own buffer, so ids[k] can point into p.cats.
        return p.toggleCat(ids[k]);
    }
    const on_added = id >= id_added and id < id_added + max_chips;
    if (on_added or (id >= id_excl and id < id_excl + max_chips)) {
        const in_add = id < id_excl;
        var ids: [max_chips][]const u8 = undefined;
        const n = appIds(if (in_add) p.add.slice() else p.exclude.slice(), &ids);
        const k = id - (if (in_add) id_added else id_excl);
        if (k >= n) return false;
        // clearApp changes the list that ids[k] points into: keep the id first.
        var app_id: config.FixedText(lp.apps_cap) = .{};
        app_id.set(ids[k]);
        p.clearApp(app_id.slice());
        return true;
    }
    if (id >= id_hit and id < id_hit + max_hits) {
        const k = id - id_hit;
        if (k >= state.hit_n) return false;
        const hi = state.hits[k];
        if (hi >= a.apps.list.items.len) return false;
        return p.putApp(a.apps.list.items[hi].id, state.exclude_mode);
    }
    return false;
}

test "launcher page hit ids stay in their ranges" {
    try std.testing.expect(id_del + lp.max_pages <= id_add);
    try std.testing.expect(id_icon + icon_choices.len + 1 <= id_cat);
    try std.testing.expect(id_hit + max_hits <= id_end);
    try std.testing.expect(lp.max_pages <= 0x10);
}
