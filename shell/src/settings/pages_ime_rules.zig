// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Per-app input methods on the Input Method page (pages_ime.zig).
//! The user adds rules "window class -> fcitx5 input method". The class
//! comes from the text field, an open window or an installed app. The
//! rules go to [ime] app_rules of shell.toml; the shell reloads the file
//! and applies a rule on each focus change (services/ime_switch.zig).
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const ime_rules = @import("../core/ime_rules.zig");
const class_picker = @import("class_picker.zig");
const ui_mod = @import("../ui/ui.zig");
const widgets = @import("widgets.zig");
const pages_sys = @import("pages_sys.zig");
const app_mod = @import("app.zig");

const App = app_mod.App;
const Form = widgets.Form;
const Rect = ui_mod.Rect;
const Class = config.FixedText(ime_rules.class_cap);

/// Hit ids (the range 0x7800..0x78FF is free in app.zig).
const id_rule_im: u32 = 0x7800;
const id_rule_del: u32 = 0x7820;
/// The chips of the class picker: one id for each chip.
const id_pick: u32 = 0x7840;
const id_draft_im: u32 = 0x7880;
const id_rule_add: u32 = 0x78A0;

/// The rule that the user builds, and the class suggestions (class_picker.zig).
pub const Draft = struct {
    app: Class = .{},
    im: usize = 0,
    note: config.FixedText(96) = .{},
    pick: class_picker.Picker = .{},
};

/// The fcitx5 name of an input method id, else the id.
fn imName(a: *const App, id: []const u8) []const u8 {
    const st = &a.ime;
    for (st.group_ims[0..st.group_n]) |*it| if (it.id.eqlStr(id)) return it.name.slice();
    return id;
}

/// The query of the app field: the text in edit, else the draft class.
fn query(a: *const App) []const u8 {
    if (a.editing) |e| if (e == .ime_rule_app) return a.edit_buf[0..a.edit_len];
    return a.ime.rules.app.slice();
}

pub fn draw(a: *App, f: *Form) void {
    const ui = f.ui;
    f.section(i18n.t("system.ime.switch_section"));
    _ = f.card(widgets.row_h);
    const osd_on = a.model.cfg.ime.osd_enabled;
    const osd_id = app_mod.controlId(.ime_osd);
    f.toggleRow(osd_id, i18n.t("system.ime.osd"), i18n.t("system.ime.osd_sub"), osd_on);
    f.space(24);

    f.section(i18n.t("system.ime.rules"));
    drawRules(a, f);
    f.space(12);
    const d = &a.ime.rules;
    d.pick.find(a, query(a));
    const inner = f.w - 2 * widgets.pad;
    var lbuf: [class_picker.max_chips][]const u8 = undefined;
    const labels = d.pick.labels(a, &lbuf);
    var im_labels: [32][]const u8 = undefined;
    const im_n = @min(a.ime.group_n, im_labels.len);
    for (a.ime.group_ims[0..im_n], 0..) |*it, i| im_labels[i] = it.name.slice();
    const pick_h = class_picker.chipBlockH(ui, inner, labels);
    const im_h = class_picker.chipBlockH(ui, inner, im_labels[0..im_n]);
    _ = f.card(2 * widgets.row_h + pick_h + im_h);
    const fr = f.rowR(i18n.t("system.ime.rule_app"), i18n.t("system.ime.rule_app_sub"), 260);
    pages_sys.fieldRow(a, ui, .ime_rule_app, fr, 260, d.app.slice(), "firefox");
    const pr = f.rowH("", "", pick_h);
    const hint = if (labels.len == 0) i18n.t("system.ime.rule_pick_hint") else "";
    if (widgets.visible(ui, pr.y, pr.h)) {
        class_picker.caption(ui, pr, i18n.t("system.ime.rule_pick"), hint);
        d.pick.draw(a, ui, pr, id_pick, d.app.slice());
    }
    const ir = f.rowH("", "", im_h);
    if (widgets.visible(ui, ir.y, ir.h)) {
        const off = if (!a.ime.online) i18n.t("system.ime.not_running") else "";
        class_picker.caption(ui, ir, i18n.t("system.ime.rule_im"), off);
        var fl: class_picker.Flow = .init(ir.x, ir.y + 34, ir.w);
        for (im_labels[0..im_n], 0..) |l, i| {
            widgets.chip(ui, id_draft_im + @as(u32, @intCast(i)), fl.place(ui, l), l, i == d.im);
        }
    }
    const ar = f.rowR(if (d.note.len > 0) d.note.slice() else "", "", 140);
    _ = widgets.pill(ui, id_rule_add, ar, i18n.t("system.ime.rule_add"), true);
    f.space(24);
}

fn drawRules(a: *App, f: *Form) void {
    const ui = f.ui;
    const rules = &a.model.cfg.ime.app_rules;
    const rows: f32 = @floatFromInt(@max(1, rules.n));
    _ = f.card(rows * widgets.row_h);
    if (rules.n == 0) {
        _ = f.row(i18n.t("system.ime.rules_empty"), "");
        return;
    }
    for (rules.slice(), 0..) |*rule, i| {
        const cls = rule.class.slice();
        const sub = if (a.apps.forClass(cls)) |app| app.name else "";
        const r = f.rowR(cls, sub, 240);
        if (!widgets.visible(ui, r.y, r.h)) continue;
        const idx: u32 = @intCast(i);
        const del_r: Rect = .{ .x = r.x + r.w - 28, .y = r.y + (r.h - 28) / 2, .w = 28, .h = 28 };
        _ = ui.button(id_rule_del + idx, del_r, theme.r_s);
        ui.icon(ui_mod.centered(del_r, 13, 13), .close, theme.text_secondary);
        const im_r: Rect = .{ .x = r.x, .y = r.y, .w = del_r.x - r.x - 8, .h = r.h };
        _ = widgets.pill(ui, id_rule_im + idx, im_r, imName(a, rule.im.slice()), false);
    }
}

fn save(a: *App, list: *const ime_rules.List) void {
    if (list.n == 0) return a.model.set("ime", "app_rules", null);
    var buf: [ime_rules.literal_cap]u8 = undefined;
    const lit = list.literal(&buf) orelse return;
    a.model.set("ime", "app_rules", lit);
}

fn addRule(a: *App) void {
    const st = &a.ime;
    const d = &st.rules;
    if (d.app.len == 0) return d.note.set(i18n.t("system.ime.rule_need_app"));
    if (st.group_n == 0) return d.note.set(i18n.t("system.ime.not_running"));
    const im = st.group_ims[@min(d.im, st.group_n - 1)].id.slice();
    const rule = ime_rules.Rule.make(d.app.slice(), im) orelse
        return d.note.set(i18n.t("system.ime.rule_need_app"));
    var list = a.model.cfg.ime.app_rules;
    if (!list.put(rule)) return d.note.set(i18n.t("system.ime.rule_full"));
    save(a, &list);
    d.app.len = 0;
    d.note.set(i18n.t("system.ime.rule_added"));
}

/// Next input method of the group for rule i (wraps around).
fn cycleRule(a: *App, i: usize) void {
    const st = &a.ime;
    var list = a.model.cfg.ime.app_rules;
    if (i >= list.n or st.group_n == 0) return;
    const cur = list.items[i].im.slice();
    var next: usize = 0;
    for (st.group_ims[0..st.group_n], 0..) |*it, k| {
        if (it.id.eqlStr(cur)) next = (k + 1) % st.group_n;
    }
    list.items[i].im.set(st.group_ims[next].id.slice());
    save(a, &list);
}

pub fn handleClick(a: *App, id: u32) bool {
    const d = &a.ime.rules;
    const n_rules = a.model.cfg.ime.app_rules.n;
    if (id >= id_rule_im and id < id_rule_im + n_rules) {
        cycleRule(a, id - id_rule_im);
    } else if (id >= id_rule_del and id < id_rule_del + n_rules) {
        var list = a.model.cfg.ime.app_rules;
        list.remove(id - id_rule_del);
        save(a, &list);
    } else if (d.pick.clicked(a, id, id_pick)) |cls| {
        d.app.set(cls);
        d.note.len = 0;
    } else if (id >= id_draft_im and id < id_draft_im + a.ime.group_n) {
        d.im = id - id_draft_im;
    } else if (id == id_rule_add) {
        addRule(a);
    } else return false;
    return true;
}

test "rule hit ids stay in their own ranges" {
    try std.testing.expect(id_rule_im + ime_rules.max_rules <= id_rule_del);
    try std.testing.expect(id_pick + class_picker.max_chips <= id_draft_im);
}
