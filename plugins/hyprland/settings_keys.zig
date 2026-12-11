// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The Shortcuts page of the settings program: a settings contribution of
//! the Hyprland driver (`settings.keys`, see settings_extra.zig). It lists the key bindings of the
//! active Hyprland Lua configuration (plugins/hyprland/binds.zig), grouped by source file.
//! Changes go to $XDG_CONFIG_HOME/calico-shell/binds.lua. The page applies them
//! live through the Lua eval socket of Hyprland (no hyprctl reload).
const std = @import("std");
const st = @import("shell").settings;
const c = st.c;
const config = st.config;
const files = st.files;
const i18n = st.i18n;
const proc = st.proc;
const hb = @import("binds.zig");
const hypr_mod = @import("ipc.zig");
const theme = st.theme;
const ui_mod = st.ui;
const widgets = st.widgets;
const pages_sys = st.pages_sys;
const app_mod = st.app;
const App = app_mod.App;
const Rect = ui_mod.Rect;
const Form = widgets.Form;
const Field = pages_sys.Field;
const Allocator = std.mem.Allocator;

/// Click ids: page buttons from 0x7000, then 4 ids per bind from 0x7100.
pub const id_base: u32 = 0x7000;
const id_add = id_base;
const id_restore_all = id_base + 1;
const id_reload = id_base + 2;
const id_save = id_base + 3;
const id_cancel = id_base + 4;
const id_record = id_base + 5;
const id_delete = id_base + 6;
const id_delete_all = id_base + 7;
const id_row = id_base + 0x100;
const id_end = id_base + 0x1000;
const max_rows = (id_end - id_row) / 4;
const tag_editor = ui_mod.tag("keys.editor", 0);

/// The modifier keys of a key press.
pub const Mods = struct { ctrl: bool, shift: bool, alt: bool, logo: bool };

const Mode = enum { add, edit };

pub const State = struct {
    arena: ?std.heap.ArenaAllocator = null,
    set: hb.Set = .{},
    entries: []const hb.Entry = &.{},
    /// One display line per bind (state, action and description).
    subs: []const []const u8 = &.{},
    /// The section caption per file (the home directory shows as "~").
    names: []const []const u8 = &.{},
    user_file: ?u8 = null,
    root: config.FixedText(256) = .{},
    user_path: config.FixedText(256) = .{},
    loaded: bool = false,
    mode: ?Mode = null,
    /// The bind that the editor changes (mode edit).
    target: usize = 0,
    combo: config.FixedText(96) = .{},
    action: config.FixedText(256) = .{},
    /// True while the action field holds the action of the target bind.
    action_same: bool = true,
    search: config.FixedText(64) = .{},
    recording: bool = false,
    scroll_editor: bool = false,
    status: []const u8 = "",

    pub fn deinit(s: *State) void {
        if (s.arena) |*ar| ar.deinit();
        s.arena = null;
    }

    /// Read all configuration files and the user shortcut file again.
    pub fn load(s: *State, gpa: Allocator, config_home: []const u8) void {
        s.deinit();
        s.arena = .init(gpa);
        const a = s.arena.?.allocator();
        const home = proc.env("HOME", "");
        _ = hb.ensureUserFile(gpa, config_home);
        s.user_path.fmt("{s}/{s}", .{ config_home, hb.user_rel });
        const env: hb.Env = .{ .config_home = config_home, .home = home };
        // The Calico session loads calico/hyprland.lua. The others are fallbacks.
        for (0..3) |k| {
            switch (k) {
                0 => s.root.fmt("{s}/calico/hyprland.lua", .{config_home}),
                1 => s.root.set("/etc/xdg/calico/hyprland.lua"),
                else => s.root.fmt("{s}/hypr/hyprland.lua", .{config_home}),
            }
            s.set = hb.load(a, s.root.slice(), env);
            if (s.set.files.items.len > 0) break;
        }
        s.user_file = s.set.fileIndex(s.user_path.slice());
        const text = env.read(a, s.user_path.slice()) orelse "";
        s.entries = hb.parseEntries(a, text) catch &.{};
        for (s.entries) |e| {
            if (!e.disabled or e.action == null) continue;
            const ufi = s.user_file orelse blk: {
                s.set.files.append(a, s.user_path.slice()) catch break;
                const idx: u8 = @intCast(s.set.files.items.len - 1);
                s.user_file = idx;
                break :blk idx;
            };
            s.set.binds.append(a, .{
                .combo = e.combo,
                .action = e.action.?,
                .opts = e.opts,
                .file = ufi,
                .active = false,
                .removed_by = ufi,
            }) catch break;
        }
        s.subs = buildSubs(a, s) catch &.{};
        s.names = buildNames(a, &s.set, home) catch &.{};
        s.loaded = true;
    }

    pub fn isUser(s: *const State, b: *const hb.Bind) bool {
        return s.user_file != null and b.file == s.user_file.?;
    }

    /// True when a file other than the user file binds combo.
    fn hasBase(s: *const State, combo: []const u8) bool {
        for (s.set.binds.items) |*b| {
            if (!s.isUser(b) and std.ascii.eqlIgnoreCase(b.combo, combo)) return true;
        }
        return false;
    }

    fn entryOf(s: *const State, combo: []const u8) ?hb.Entry {
        const idx = hb.findEntry(s.entries, combo) orelse return null;
        return s.entries[idx];
    }

    /// Active binds, and shortcuts temporarily disabled (commented out) by the user file.
    fn shown(s: *const State, b: *const hb.Bind) bool {
        if (b.active) return true;
        if (s.user_file == null or b.removed_by != s.user_file) return false;
        const e = s.entryOf(b.combo) orelse return false;
        if (!e.disabled) return false;
        if (e.action != null) return s.isUser(b);
        return !s.isUser(b);
    }
};

fn writeSub(w: *std.Io.Writer, s: *const State, b: *const hb.Bind) !void {
    if (!b.active) try w.print("{s} · ", .{i18n.t("shortcuts.disabled")});
    if (b.conflict) try w.print("{s} · ", .{i18n.t("shortcuts.conflict")});
    if (b.active and s.isUser(b)) try w.print("{s} · ", .{i18n.t("shortcuts.changed")});
    const d = hb.describe(b.action);
    const is_fn = std.mem.eql(u8, d.name, "function");
    try w.writeAll(if (is_fn) i18n.t("shortcuts.lua_function") else d.name);
    if (d.args.len > 0) try w.writeByte(' ');
    for (d.args) |ch| try w.writeByte(if (ch == '\n' or ch == '\t') ' ' else ch);
    const desc = hb.description(b.opts);
    if (desc.len > 0) try w.print(" · {s}", .{desc});
}

fn buildSubs(a: Allocator, s: *const State) ![]const []const u8 {
    const out = try a.alloc([]const u8, s.set.binds.items.len);
    for (s.set.binds.items, out) |*b, *o| {
        var aw: std.Io.Writer.Allocating = .init(a);
        try writeSub(&aw.writer, s, b);
        o.* = aw.written();
    }
    return out;
}

fn buildNames(a: Allocator, set: *const hb.Set, home: []const u8) ![]const []const u8 {
    const out = try a.alloc([]const u8, set.files.items.len);
    for (set.files.items, out) |path, *o| {
        const in_home = home.len > 1 and std.mem.startsWith(u8, path, home) and
            path.len > home.len and path[home.len] == '/';
        if (!in_home) {
            o.* = path;
            continue;
        }
        var aw: std.Io.Writer.Allocating = .init(a);
        try aw.writer.print("~{s}", .{path[home.len..]});
        o.* = aw.written();
    }
    return out;
}

// ---- drawing

/// Pill buttons from right to left at the right end of r.
fn pills(ui: *ui_mod.Ui, r: Rect, ids: []const u32, labels: []const []const u8) void {
    var rest = r;
    var k = ids.len;
    while (k > 0) {
        k -= 1;
        const b = widgets.pill(ui, ids[k], rest, labels[k], false);
        rest.w = @max(0, b.x - rest.x - 8);
    }
}

const PillTone = enum { normal, primary, danger };

fn rowPill(ui: *ui_mod.Ui, id: u32, r: Rect, label: []const u8, tone: PillTone) Rect {
    if (tone != .danger) return widgets.pill(ui, id, r, label, tone == .primary);
    const w = ui.textWidth(label, theme.body, .medium) + 28;
    const b: Rect = .{ .x = r.x + r.w - w, .y = r.y + (r.h - 28) / 2, .w = w, .h = 28 };
    const rad = theme.controlRadius(b.h);
    const bg = theme.alpha(theme.destructive, if (theme.is_light) 0.10 else 0.16);
    const edge = theme.alpha(theme.destructive, 0.42);
    ui.boxEdge(id | 0x4000_0000, b, rad, bg, edge);
    _ = ui.button(id, b, rad);
    ui.label(b, label, theme.body, theme.destructive, .medium, .center);
    return b;
}

fn tonedPills(
    ui: *ui_mod.Ui,
    r: Rect,
    ids: []const u32,
    labels: []const []const u8,
    tones: []const PillTone,
) void {
    var rest = r;
    var k = ids.len;
    while (k > 0) {
        k -= 1;
        const b = rowPill(ui, ids[k], rest, labels[k], tones[k]);
        rest.w = @max(0, b.x - rest.x - 8);
    }
}

pub fn draw(a: *App, f: *Form) void {
    const s = &a.keys;
    if (!s.loaded) s.load(a.gpa, a.config_home.slice());
    const ui = f.ui;
    f.section(i18n.t("shortcuts.title"));
    _ = f.card(2 * widgets.row_h);
    {
        const r = f.rowR(i18n.t("shortcuts.file"), s.user_path.slice(), 120);
        _ = widgets.pill(ui, id_reload, r, i18n.t("shortcuts.reload"), false);
    }
    {
        var active: usize = 0;
        for (s.set.binds.items) |*b| active += @intFromBool(b.active);
        var buf: [96]u8 = undefined;
        const sum = i18n.print(&buf, "shortcuts.count", .{ active, hb.conflictCount(&s.set) });
        const note = if (s.status.len > 0)
            s.status
        else if (s.set.files.items.len == 0)
            i18n.t("shortcuts.no_config")
        else if (s.user_file == null and s.entries.len > 0)
            i18n.t("shortcuts.not_loaded")
        else
            "";
        const r = f.rowR(sum, note, 360);
        const labels = [_][]const u8{
            i18n.t("shortcuts.add"),
            i18n.t("shortcuts.delete_all"),
            i18n.t("shortcuts.restore_all"),
        };
        pills(ui, r, &.{ id_add, id_delete_all, id_restore_all }, &labels);
    }
    f.space(24);
    const q = activeQuery(a);
    const inline_edit = s.mode == .edit and targetListed(s, q);
    if (s.mode) |mode| {
        if (!inline_edit) drawEditor(a, f, mode);
    }
    _ = f.card(widgets.row_h);
    {
        const r = f.rowR(i18n.t("shortcuts.search"), "", 290);
        const ph = i18n.t("shortcuts.search_hint");
        pages_sys.fieldRow(a, ui, .keys_search, r, 280, s.search.slice(), ph);
    }
    f.space(24);
    drawList(a, f, q, inline_edit);
}

fn drawEditor(a: *App, f: *Form, mode: Mode) void {
    const s = &a.keys;
    const ui = f.ui;
    const add = mode == .add;
    const ed_top = f.y;
    ui.push(tag_editor, .{});
    f.section(if (add) i18n.t("shortcuts.add_title") else i18n.t("shortcuts.edit_title"));
    const card_r = f.card(3 * widgets.row_h);
    if (f.inView(card_r.y, card_r.h)) {
        ui.boxEdge(0, card_r, theme.r_m, theme.clear, theme.alpha(theme.accent, 0.48));
    }
    {
        const r = f.rowR(i18n.t("shortcuts.combo"), i18n.t("shortcuts.combo_hint"), 360);
        const rec_label = if (s.recording)
            i18n.t("shortcuts.recording")
        else
            i18n.t("shortcuts.record");
        const rec = widgets.pill(ui, id_record, r, rec_label, s.recording);
        var rest = r;
        rest.w = @max(0, rec.x - r.x - 8);
        pages_sys.fieldRow(a, ui, .keys_combo, rest, 240, s.combo.slice(), "SUPER + T");
    }
    {
        const r = f.rowR(i18n.t("shortcuts.action"), i18n.t("shortcuts.action_hint"), 370);
        const keep = !add and s.action_same and s.action.len == 0;
        const ph = if (keep) i18n.t("shortcuts.action_same") else "hl.dsp.exec_cmd(\"...\")";
        pages_sys.fieldRow(a, ui, .keys_action, r, 360, s.action.slice(), ph);
    }
    {
        const title = if (!add and s.target < s.set.binds.items.len)
            s.set.binds.items[s.target].combo
        else
            "";
        var buf: [320]u8 = undefined;
        const warn = if (clash(a)) |ci|
            i18n.print(&buf, "shortcuts.replaces", .{if (ci < s.subs.len) s.subs[ci] else ""})
        else
            "";
        const r = f.rowR(title, warn, if (add) 220 else 300);
        if (add) {
            const labels = [_][]const u8{ i18n.t("shortcuts.cancel"), i18n.t("shortcuts.save") };
            const tones = [_]PillTone{ .normal, .primary };
            tonedPills(ui, r, &.{ id_cancel, id_save }, &labels, &tones);
        } else {
            const labels = [_][]const u8{
                i18n.t("shortcuts.delete"),
                i18n.t("shortcuts.cancel"),
                i18n.t("shortcuts.save"),
            };
            const tones = [_]PillTone{ .danger, .normal, .primary };
            tonedPills(ui, r, &.{ id_delete, id_cancel, id_save }, &labels, &tones);
        }
    }
    ui.pop();
    const ed_bot = f.y;
    if (s.scroll_editor) {
        s.scroll_editor = false;
        const vh = @max(@as(f32, 1), @as(f32, @floatFromInt(a.window.height)) - 44);
        a.vscroll.ensureVisible(@max(0, ed_top - 44 - 64), @max(0, ed_bot - 44 + 24), vh);
        ui.retry = true;
    }
    f.space(20);
}

/// The index of an other active bind with the combo of the editor, or null.
/// Saving replaces that bind (the user file unbinds the combo first).
fn clash(a: *App) ?usize {
    const s = &a.keys;
    const typed = if (a.editing == .keys_combo) a.edit_buf[0..a.edit_len] else s.combo.slice();
    var mem: [512]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&mem);
    const want = hb.normalize(fba.allocator(), std.mem.trim(u8, typed, " \t")) catch return null;
    if (want.len == 0) return null;
    for (s.set.binds.items, 0..) |*b, i| {
        if (s.mode == .edit and i == s.target) continue;
        if (b.active and std.ascii.eqlIgnoreCase(b.combo, want)) return i;
    }
    return null;
}

fn matches(s: *const State, i: usize, q: []const u8) bool {
    if (q.len == 0) return true;
    const b = &s.set.binds.items[i];
    const sub = if (i < s.subs.len) s.subs[i] else "";
    const name = if (b.file < s.names.len) s.names[b.file] else "";
    for ([_][]const u8{ b.combo, b.action, sub, name }) |hay| {
        if (std.ascii.findIgnoreCase(hay, q) != null) return true;
    }
    return false;
}

fn listed(s: *const State, i: usize, file: usize, q: []const u8) bool {
    const b = &s.set.binds.items[i];
    return i < max_rows and b.file == file and s.shown(b) and matches(s, i, q);
}

fn activeQuery(a: *const App) []const u8 {
    return std.mem.trim(u8, if (a.editing == .keys_search)
        a.edit_buf[0..a.edit_len]
    else
        a.keys.search.slice(), " \t");
}

fn targetListed(s: *const State, q: []const u8) bool {
    if (s.target >= s.set.binds.items.len) return false;
    const b = &s.set.binds.items[s.target];
    return b.file < s.names.len and listed(s, s.target, b.file, q);
}

fn drawList(a: *App, f: *Form, q: []const u8, inline_edit: bool) void {
    const s = &a.keys;
    var any = false;
    for (s.names, 0..) |name, fi| {
        var idx_buf: [512]u16 = undefined;
        var n: usize = 0;
        var edit_pos: ?usize = null;
        for (0..s.set.binds.items.len) |i| {
            if (listed(s, i, fi, q) and n < idx_buf.len and i <= std.math.maxInt(u16)) {
                if (inline_edit and i == s.target) edit_pos = n;
                idx_buf[n] = @intCast(i);
                n += 1;
            }
        }
        if (n == 0) continue;
        any = true;
        f.section(name);
        if (edit_pos) |ep| {
            const first_n = ep + 1;
            drawVirtualSlice(a, f, idx_buf[0..first_n]);
            f.space(12);
            drawEditor(a, f, .edit);
            if (first_n < n) drawVirtualSlice(a, f, idx_buf[first_n..n]);
        } else {
            drawVirtualSlice(a, f, idx_buf[0..n]);
        }
        f.space(24);
    }
    if (!any) {
        _ = f.card(widgets.row_h);
        _ = f.row(i18n.t("shortcuts.none"), "");
    }
}

fn drawVirtualSlice(a: *App, f: *Form, idxs: []const u16) void {
    _ = f.card(@as(f32, @floatFromInt(idxs.len)) * widgets.row_h);
    const vr = f.virtualRows(idxs.len, widgets.row_h, 1);
    for (vr.first..vr.end) |row_i| {
        const r = vr.rowRect(f.ui, row_i);
        drawRowAt(a, f, idxs[row_i], r);
    }
}

fn drawRowAt(a: *App, f: *Form, i: usize, r: Rect) void {
    const s = &a.keys;
    const b = &s.set.binds.items[i];
    const sub = if (i < s.subs.len) s.subs[i] else "";
    if (s.mode == .edit and s.target == i) {
        const hl: Rect = .{ .x = r.x - 10, .y = r.y + 4, .w = r.w + 20, .h = r.h - 8 };
        f.ui.box(0, hl, theme.r_s, theme.alpha(theme.accent, if (theme.is_light) 0.10 else 0.14));
    }
    const base = id_row + @as(u32, @intCast(i)) * 4;
    const edit = i18n.t("shortcuts.edit");
    const del = i18n.t("shortcuts.delete");
    const has_reset = b.active and s.hasBase(b.combo) and hb.hasEntry(s.entries, b.combo);
    widgets.drawRowText(f.ui, r, b.combo, sub, 0, if (has_reset) 310 else 250);
    if (!b.active) {
        const en = i18n.t("shortcuts.enable");
        const labels = [_][]const u8{ edit, en, del };
        const tones = [_]PillTone{ .normal, .primary, .danger };
        return tonedPills(f.ui, r, &.{ base, base + 1, base + 2 }, &labels, &tones);
    }
    const dis = i18n.t("shortcuts.disable");
    if (has_reset) {
        const reset = i18n.t("shortcuts.reset");
        const labels = [_][]const u8{ edit, dis, del, reset };
        const tones = [_]PillTone{ .normal, .normal, .danger, .normal };
        return tonedPills(f.ui, r, &.{ base, base + 1, base + 2, base + 3 }, &labels, &tones);
    }
    const labels = [_][]const u8{ edit, dis, del };
    const tones = [_]PillTone{ .normal, .normal, .danger };
    tonedPills(f.ui, r, &.{ base, base + 1, base + 2 }, &labels, &tones);
}

// ---- input

/// The text of a page field when the field starts editing.
pub fn fieldText(a: *App, f: Field) []const u8 {
    return switch (f) {
        .keys_combo => a.keys.combo.slice(),
        .keys_action => a.keys.action.slice(),
        else => a.keys.search.slice(),
    };
}

/// Store the value of a page field when the field stops editing.
pub fn commitField(a: *App, f: Field, val: []const u8) void {
    const s = &a.keys;
    switch (f) {
        .keys_combo => s.combo.set(val),
        .keys_action => {
            s.action.set(val);
            s.action_same = s.mode == .edit and s.target < s.set.binds.items.len and
                sameAction(s.set.binds.items[s.target].action, val);
        },
        else => s.search.set(val),
    }
}

/// True when val is the field text of action (an action that does not fit
/// in one line of the field shows as an empty field).
fn sameAction(action: []const u8, val: []const u8) bool {
    if (fitsField(action)) return std.mem.eql(u8, action, val);
    return val.len == 0;
}

fn fitsField(action: []const u8) bool {
    return action.len < 256 and std.mem.indexOfScalar(u8, action, '\n') == null;
}

/// Record a key combo while recording is on. Returns true when the key was used.
pub fn capture(a: *App, sym: u32, m: Mods) bool {
    const s = &a.keys;
    if (!s.recording or a.model.page != .shortcuts) return false;
    // Modifier keys alone (Shift_L .. Hyper_R, ISO_Level3_Shift, Mode_switch).
    if ((sym >= 0xffe1 and sym <= 0xffee) or sym == 0xfe03 or sym == 0xff7e) return true;
    s.recording = false;
    a.window.invalidate();
    if (sym == 0xff1b and !(m.ctrl or m.shift or m.alt or m.logo)) return true;
    var name: [64]u8 = undefined;
    const n = c.xkb_keysym_get_name(sym, &name, name.len);
    if (n <= 0) return true;
    const key = name[0..@min(@as(usize, @intCast(n)), name.len - 1)];
    if (key.len == 1) key[0] = std.ascii.toLower(key[0]);
    s.combo.fmt("{s}{s}{s}{s}{s}", .{
        if (m.logo) "SUPER + " else "",
        if (m.ctrl) "CTRL + " else "",
        if (m.alt) "ALT + " else "",
        if (m.shift) "SHIFT + " else "",
        key,
    });
    return true;
}

fn openEditor(a: *App, mode: Mode, i: usize) void {
    const s = &a.keys;
    s.mode = mode;
    s.target = i;
    s.recording = false;
    s.scroll_editor = true;
    ui_mod.motion.slideIn(a.window, tag_editor, 0, -8);
    if (mode == .add or i >= s.set.binds.items.len) {
        s.combo.set("");
        s.action.set("");
        s.action_same = false;
        return;
    }
    const b = &s.set.binds.items[i];
    s.combo.set(b.combo);
    s.action.set(if (fitsField(b.action)) b.action else "");
    s.action_same = true;
}

/// Handle a click on this page. Returns true when id belongs to the page.
pub fn click(a: *App, id: u32) bool {
    if (id < id_base or id >= id_end) return false;
    const s = &a.keys;
    s.status = "";
    var tmp: std.heap.ArenaAllocator = .init(a.gpa);
    defer tmp.deinit();
    const ta = tmp.allocator();
    switch (id) {
        id_add => openEditor(a, .add, 0),
        id_delete_all => {
            const next = deleteAllEntries(s, ta) catch &.{};
            if (save(a, next)) {
                s.mode = null;
                s.recording = false;
            }
        },
        id_restore_all => {
            if (save(a, &.{})) {
                s.mode = null;
                s.recording = false;
            }
        },
        id_reload => s.load(a.gpa, a.config_home.slice()),
        id_save => submit(a, ta) catch {},
        id_delete => if (s.mode == .edit) {
            const next = removeBindEntries(s, ta, s.target) catch null;
            if (next) |n| if (save(a, n)) {
                s.mode = null;
                s.recording = false;
            };
        },
        id_cancel => {
            s.mode = null;
            s.recording = false;
        },
        id_record => s.recording = !s.recording,
        else => if (id >= id_row) rowClick(a, ta, (id - id_row) / 4, (id - id_row) % 4) catch {},
    }
    a.window.invalidate();
    return true;
}

/// Remove or unbind shortcut `i` cleanly: user-only binds vanish from binds.lua,
/// while base binds gain an unbind override.
pub fn removeBindEntries(s: *const State, ta: Allocator, i: usize) !?[]const hb.Entry {
    if (i >= s.set.binds.items.len) return null;
    const b = &s.set.binds.items[i];
    return if (s.isUser(b) and !s.hasBase(b.combo))
        try hb.dropEntry(ta, s.entries, b.combo)
    else
        try hb.setEntry(ta, s.entries, .{ .combo = b.combo });
}

/// Build entries that remove all user-only binds and unbind every base shortcut.
fn deleteAllEntries(s: *const State, ta: Allocator) ![]const hb.Entry {
    var next: []const hb.Entry = &.{};
    for (s.set.binds.items) |*b| {
        if (!s.isUser(b)) next = try hb.setEntry(ta, next, .{ .combo = b.combo });
    }
    return next;
}

/// Toggle commented-out disabled state of shortcut `i` without deleting it.
pub fn toggleDisableEntries(s: *const State, ta: Allocator, i: usize) !?[]const hb.Entry {
    if (i >= s.set.binds.items.len) return null;
    const b = &s.set.binds.items[i];
    if (b.active) {
        return if (s.isUser(b))
            try hb.setEntry(ta, s.entries, .{
                .combo = b.combo,
                .action = b.action,
                .opts = b.opts,
                .disabled = true,
            })
        else
            try hb.setEntry(ta, s.entries, .{ .combo = b.combo, .disabled = true });
    }
    if (s.entryOf(b.combo)) |e| {
        if (e.action != null) {
            return try hb.setEntry(ta, s.entries, .{
                .combo = e.combo,
                .action = e.action,
                .opts = e.opts,
                .disabled = false,
            });
        }
    }
    return try hb.dropEntry(ta, s.entries, b.combo);
}

fn rowClick(a: *App, ta: Allocator, i: usize, button: u32) !void {
    const s = &a.keys;
    if (i >= s.set.binds.items.len) return;
    const b = &s.set.binds.items[i];
    switch (button) {
        0 => openEditor(a, .edit, i),
        1 => {
            if (try toggleDisableEntries(s, ta, i)) |next| _ = save(a, next);
        },
        2 => {
            if (try removeBindEntries(s, ta, i)) |next| {
                if (save(a, next) and s.mode == .edit and s.target == i) {
                    s.mode = null;
                    s.recording = false;
                }
            }
        },
        else => _ = save(a, try hb.dropEntry(ta, s.entries, b.combo)),
    }
}

fn submit(a: *App, ta: Allocator) !void {
    const s = &a.keys;
    const mode = s.mode orelse return;
    const raw = std.mem.trim(u8, s.combo.slice(), " \t");
    if (raw.len == 0) {
        s.status = i18n.t("shortcuts.need_combo");
        return;
    }
    const combo = try hb.normalize(ta, raw);
    const input = std.mem.trim(u8, s.action.slice(), " \t");
    const keep = mode == .edit and s.action_same;
    if (!keep and input.len == 0) {
        s.status = i18n.t("shortcuts.need_action");
        return;
    }
    var list: []const hb.Entry = s.entries;
    if (mode == .add) {
        const act = try hb.actionFromInput(ta, input);
        list = try hb.setEntry(ta, list, .{ .combo = combo, .action = act });
    } else {
        if (s.target >= s.set.binds.items.len) return;
        const b = &s.set.binds.items[s.target];
        const act = if (keep) b.action else try hb.actionFromInput(ta, input);
        const moved = !std.ascii.eqlIgnoreCase(combo, b.combo);
        if (moved and keep and !hb.portable(b.action)) {
            s.status = i18n.t("shortcuts.local_action");
            return;
        }
        if (s.isUser(b)) {
            list = try hb.dropEntry(ta, list, b.combo);
        } else if (moved) {
            list = try hb.setEntry(ta, list, .{ .combo = b.combo });
        }
        list = try hb.setEntry(ta, list, .{ .combo = combo, .action = act, .opts = b.opts });
    }
    if (save(a, list)) s.mode = null;
}

/// Write the user shortcut file, apply the change live, then read all again.
fn save(a: *App, next: []const hb.Entry) bool {
    const s = &a.keys;
    const live = write(s, a.gpa, a.config_home.slice(), a.comp_sock.slice(), next) orelse {
        s.status = i18n.t("shortcuts.write_failed");
        return false;
    };
    s.status = if (live) i18n.t("shortcuts.applied") else i18n.t("shortcuts.no_socket");
    return true;
}

/// Write next to the user shortcut file, apply it live and read all again
/// (also for calicoctl). Null when the write failed, else true when applied.
pub fn write(
    s: *State,
    gpa: Allocator,
    home: []const u8,
    sock: []const u8,
    next: []const hb.Entry,
) ?bool {
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    const ta = tmp.allocator();
    var aw: std.Io.Writer.Allocating = .init(ta);
    hb.renderUser(&aw.writer, next) catch return null;
    const path = s.user_path.slice();
    if (std.fs.path.dirname(path)) |dir| _ = files.makePath(dir);
    if (!files.writeAtomic(path, aw.written())) return null;
    const live = apply(s, gpa, home, sock, ta, next);
    s.load(gpa, home);
    return live;
}

/// Change the running Hyprland from the current entries to next. The Lua text
/// goes to $XDG_RUNTIME_DIR/calico-binds-apply.lua; the eval socket runs it.
fn apply(
    s: *const State,
    gpa: Allocator,
    home: []const u8,
    sock: []const u8,
    ta: Allocator,
    next: []const hb.Entry,
) bool {
    if (sock.len == 0) return false;
    const env: hb.Env = .{
        .config_home = home,
        .home = proc.env("HOME", ""),
        .skip = s.user_path.slice(),
    };
    const base = hb.load(ta, s.root.slice(), env);
    var aw: std.Io.Writer.Allocating = .init(ta);
    hb.renderApply(&aw.writer, s.entries, next, &base, s.user_path.slice()) catch return false;
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const runtime = proc.env("XDG_RUNTIME_DIR", "/tmp");
    const script = std.fmt.bufPrint(&pbuf, "{s}/calico-binds-apply.lua", .{runtime}) catch
        return false;
    if (!files.writeAtomic(script, aw.written())) return false;
    var ebuf: [std.fs.max_path_bytes + 16]u8 = undefined;
    const lua = std.fmt.bufPrint(&ebuf, "dofile(\"{s}\")", .{script}) catch return false;
    return hypr_mod.evalSocket(gpa, sock, lua);
}

test "shortcut ids stay inside their range" {
    try std.testing.expect(id_row + max_rows * 4 <= id_end);
    try std.testing.expect(id_end <= 0x8000);
    try std.testing.expect(sameAction("hl.dsp.exit()", "hl.dsp.exit()"));
    try std.testing.expect(sameAction("function()\nend", ""));
}

test "deleteAllEntries drops custom binds and unbinds all base shortcuts" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const ta = arena.allocator();
    var s: State = .{ .user_file = 1 };
    defer s.set.binds.deinit(ta);
    try s.set.binds.append(ta, .{ .combo = "SUPER + Q", .action = "hl.dsp.exit()", .file = 0 });
    try s.set.binds.append(ta, .{
        .combo = "SUPER + T",
        .action = "hl.dsp.exec_cmd(\"foot\")",
        .file = 1,
    });
    const out = try deleteAllEntries(&s, ta);
    try std.testing.expectEqual(@as(usize, 1), out.len);
    try std.testing.expectEqualStrings("SUPER + Q", out[0].combo);
    try std.testing.expect(out[0].action == null);

    // removeBindEntries drops a user-only bind cleanly.
    s.entries = &.{.{ .combo = "SUPER + T", .action = "hl.dsp.exec_cmd(\"foot\")" }};
    const dropped = (try removeBindEntries(&s, ta, 1)).?;
    try std.testing.expectEqual(@as(usize, 0), dropped.len);

    // toggleDisableEntries comments out without dropping, then re-enables cleanly.
    const dis_user = (try toggleDisableEntries(&s, ta, 1)).?;
    try std.testing.expectEqual(@as(usize, 1), dis_user.len);
    try std.testing.expect(dis_user[0].disabled);
    try std.testing.expectEqualStrings("hl.dsp.exec_cmd(\"foot\")", dis_user[0].action.?);
    const dis_base = (try toggleDisableEntries(&s, ta, 0)).?;
    const qi = hb.findEntry(dis_base, "SUPER + Q").?;
    try std.testing.expect(dis_base[qi].disabled and dis_base[qi].action == null);
}
