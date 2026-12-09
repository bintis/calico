// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The "Window Rules" page of the settings program: the list of the window
//! rules and the editor of one rule (core/window_rules.zig).
//! The page writes $XDG_CONFIG_HOME/calico-shell/window-rules.toml. Then the
//! active compositor driver renders the rules (caps_gate.applyRules). The
//! page shows a row only when the driver renders the field of that row.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const files = @import("../core/files.zig");
const wr = @import("../core/window_rules.zig");
const class_picker = @import("class_picker.zig");
const caps_gate = @import("caps_gate.zig");
const ui_mod = @import("../ui/ui.zig");
const widgets = @import("widgets.zig");
const pages_sys = @import("pages_sys.zig");
const app_mod = @import("app.zig");

const App = app_mod.App;
const Form = widgets.Form;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const fld: pages_sys.Field = .rule_text;

/// Hit ids (the range 0xA000..0xA07F is free). The Shortcuts page takes each
/// click in 0x7000..0x7FFF, thus the ids of this page are not in that range.
const id_base: u32 = 0xA000;
const id_edit = id_base;
const id_del = id_base + 0x20;
const id_pick = id_base + 0x40;
const id_text = id_base + 0x60;
const id_place = id_base + 0x68;
const id_position = id_base + 0x6C;
const id_state = id_base + 0x70;
const id_opacity = id_base + 0x74;
const id_pin = id_base + 0x76;
const id_add = id_base + 0x78;
const id_save = id_base + 0x79;
const id_cancel = id_base + 0x7A;

/// The text fields of the editor.
const Text = enum { class, title, workspace, size, at };

const State = struct {
    list: wr.List = .{},
    loaded: bool = false,
    /// The rule in the editor.
    draft: wr.Rule = .{},
    /// The index of the rule in the editor. list.n is a new rule. Null: the
    /// editor is closed.
    sel: ?usize = null,
    /// The text field in edit.
    which: Text = .class,
    pick: class_picker.Picker = .{},
    note: config.FixedText(128) = .{},
    num_buf: [16]u8 = undefined,
};
var st: State = .{};

/// The path of window-rules.toml in the arena a. It makes the directory.
fn path(a: std.mem.Allocator, config_home: []const u8) ?[:0]const u8 {
    const dir = files.joinZ(a, &.{ config_home, config.dir_name }) orelse return null;
    _ = files.makePath(dir);
    return files.joinZ(a, &.{ dir, wr.file_name });
}

fn load(a: *App) void {
    st.loaded = true;
    var tmp: std.heap.ArenaAllocator = .init(a.gpa);
    defer tmp.deinit();
    const p = path(tmp.allocator(), a.config_home.slice()) orelse return;
    st.list = wr.parse(files.read(tmp.allocator(), p, wr.text_cap) orelse return);
}

fn writeFile(a: *App) bool {
    var buf: [wr.text_cap]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    wr.write(st.list.slice(), &w) catch return false;
    var tmp: std.heap.ArenaAllocator = .init(a.gpa);
    defer tmp.deinit();
    const p = path(tmp.allocator(), a.config_home.slice()) orelse return false;
    return files.writeAtomic(p, w.buffered());
}

/// Write the file. Then the driver of the compositor applies the rules.
fn save(a: *App) void {
    if (!writeFile(a)) return st.note.set(i18n.t("system.rules.write_failed"));
    const applied = caps_gate.applyRules(a, st.list.slice());
    const failed = i18n.t("system.rules.not_applied");
    st.note.set(if (applied) i18n.t("system.rules.applied") else failed);
}

/// The text of a value of an enum field of the rule.
fn enumLabel(comptime key: []const u8, v: anytype) []const u8 {
    return switch (v) {
        inline else => |t| i18n.t(key ++ "." ++ @tagName(t)),
    };
}

/// The values of an enum field that the driver renders (the first value has
/// no effect, thus the page always shows it).
fn shown(comptime E: type, caps: wr.Caps) [3]bool {
    return switch (E) {
        wr.Place => .{ true, caps.place, caps.place },
        wr.Position => .{ true, caps.center, caps.position },
        wr.State => .{ true, caps.maximize, caps.fullscreen },
        else => @compileError("not an enum field of a window rule"),
    };
}

/// A row with the shown values of an enum field as segments. A row with one
/// value is not drawn. The result is the number of rows (0 or 1).
fn enumRow(f: ?*Form, base: u32, comptime key: []const u8, cur: anytype, caps: wr.Caps) f32 {
    const E = @TypeOf(cur);
    const on = shown(E, caps);
    var labels: [3][]const u8 = undefined;
    var n: usize = 0;
    var sel: ?usize = null;
    inline for (comptime std.enums.values(E), 0..) |v, i| {
        if (on[i]) {
            if (v == cur) sel = n;
            labels[n] = enumLabel(key, v);
            n += 1;
        }
    }
    if (n < 2) return 0;
    if (f) |form| form.segRowR(base, i18n.t(key), "", 300, labels[0..n], sel);
    return 1;
}

/// The value of the segment with the hit id in the row at base, or null.
fn segValue(comptime E: type, id: u32, base: u32, caps: wr.Caps) ?E {
    if (id < base or id >= base + 3) return null;
    var k = id - base;
    for (std.enums.values(E), shown(E, caps)) |v, on| {
        if (!on) continue;
        if (k == 0) return v;
        k -= 1;
    }
    return null;
}

/// The text of a text field of the editor.
fn text(e: Text) []const u8 {
    const d = &st.draft;
    const b = &st.num_buf;
    return switch (e) {
        .class => d.class.slice(),
        .title => d.title.slice(),
        .workspace => d.workspace.slice(),
        .size => if (d.width == 0 or d.height == 0) "" else size: {
            break :size std.fmt.bufPrint(b, "{d}x{d}", .{ d.width, d.height }) catch "";
        },
        .at => std.fmt.bufPrint(b, "{d},{d}", .{ d.x, d.y }) catch "",
    };
}

/// The text of the field when the edit starts (also the app field of the
/// input method rules: the two rule pages share one line in app.zig).
pub fn fieldText(a: *const App, f: pages_sys.Field) []const u8 {
    return if (f == .ime_rule_app) a.ime.rules.app.slice() else text(st.which);
}

fn setText(t: anytype, val: []const u8) void {
    const ok = val.len <= t.bytes.len and wr.textOk(val);
    if (ok) t.set(val) else st.note.set(i18n.t("system.rules.bad_text"));
}

/// The end of a text edit (see fieldText).
pub fn commitField(a: *App, f: pages_sys.Field, val: []const u8) void {
    if (f == .ime_rule_app) a.ime.rules.app.set(val) else commitText(val);
}

/// Put the text of the field in edit into the rule of the editor.
fn commitText(val: []const u8) void {
    const d = &st.draft;
    st.note.len = 0;
    switch (st.which) {
        .class => setText(&d.class, val),
        .title => setText(&d.title, val),
        .workspace => setText(&d.workspace, val),
        .size => {
            const p = wr.parsePair(u16, val, "xX*") orelse [2]u16{ 0, 0 };
            d.width = p[0];
            d.height = p[1];
            const bad = val.len > 0 and (p[0] == 0 or p[1] == 0);
            if (bad) st.note.set(i18n.t("system.rules.bad_size"));
        },
        .at => if (wr.parsePair(u16, val, ", ")) |p| {
            d.x = p[0];
            d.y = p[1];
        } else st.note.set(i18n.t("system.rules.bad_at")),
    }
}

/// One line with the effects of a rule, for the list.
fn summary(ui: *Ui, r: *const wr.Rule) []const u8 {
    var buf: [384]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    if (r.class.len > 0 and r.title.len > 0) part(&w, "{s}", .{r.title.slice()});
    if (r.place != .keep) part(&w, "{s}", .{enumLabel("system.rules.place", r.place)});
    const ws = r.workspace.slice();
    if (ws.len > 0) part(&w, "{s} {s}", .{ i18n.t("system.rules.field.workspace"), ws });
    if (r.width > 0 and r.height > 0) part(&w, "{d}x{d}", .{ r.width, r.height });
    switch (r.position) {
        .keep => {},
        .center => part(&w, "{s}", .{enumLabel("system.rules.position", r.position)}),
        .at => part(&w, "{d},{d}", .{ r.x, r.y }),
    }
    if (r.opacity > 0) part(&w, "{d}%", .{r.opacity});
    if (r.state != .normal) part(&w, "{s}", .{enumLabel("system.rules.state", r.state)});
    if (r.pin) part(&w, "{s}", .{i18n.t("system.rules.pin")});
    return ui.fmt("{s}", .{w.buffered()});
}

fn part(w: *std.Io.Writer, comptime format: []const u8, args: anytype) void {
    if (w.buffered().len > 0) w.writeAll(" · ") catch {};
    w.print(format, args) catch {};
}

pub fn draw(a: *App, f: *Form) void {
    const ui = f.ui;
    if (!st.loaded) load(a);
    f.sectionButton(i18n.t("system.rules.list"), id_add, i18n.t("system.ime.rule_add"));
    _ = f.card(@as(f32, @floatFromInt(@max(1, st.list.n))) * widgets.row_h);
    if (st.list.n == 0) {
        _ = f.row(i18n.t("system.rules.empty"), i18n.t("system.rules.empty_sub"));
    } else {
        const vr = f.virtualRows(st.list.n, widgets.row_h, 1);
        const rules = st.list.slice();
        for (vr.first..vr.end) |i| {
            const rule = &rules[i];
            const name = if (rule.class.len > 0) rule.class.slice() else rule.title.slice();
            const r = vr.rowRect(ui, i);
            widgets.drawRowText(ui, r, name, summary(ui, rule), 0, 2 * 34);
            const icons = [_]ui_mod.Icon{ .sliders, .trash };
            for (icons, [_]u32{ id_edit, id_del }, 0..) |icon, id, k| {
                const x = r.x + r.w - 2 * 34 + 6 + 34 * @as(f32, @floatFromInt(k));
                const b: Rect = .{ .x = x, .y = r.y + (r.h - 28) / 2, .w = 28, .h = 28 };
                _ = ui.button(id + @as(u32, @intCast(i)), b, theme.r_s);
                ui.icon(ui_mod.centered(b, 13, 13), icon, theme.text_secondary);
            }
        }
    }
    if (st.sel != null) return editor(a, f, caps_gate.ruleCaps() orelse .{});
    if (st.note.len > 0) f.section(st.note.slice());
    f.space(24);
}

/// A row with one text field of the editor.
fn textRow(a: *App, f: *Form, e: Text, sub: []const u8, placeholder: []const u8) void {
    const r = f.rowR(enumLabel("system.rules.field", e), sub, 260);
    const ed = a.editing == fld and st.which == e;
    const val = if (ed) a.edit_buf[0..a.edit_len] else text(e);
    const pre = if (ed) a.preedit_buf[0..a.preedit_len] else "";
    const id = id_text + @backingInt(e);
    const box = widgets.textField(f.ui, id, r, 260, val, placeholder, ed, pre, false);
    if (ed) a.field_rects[@backingInt(fld)] = box;
}

/// The editor of the rule st.draft: one card.
fn editor(a: *App, f: *Form, caps: wr.Caps) void {
    const ui = f.ui;
    const d = &st.draft;
    const class_edit = a.editing == fld and st.which == .class;
    st.pick.find(a, if (class_edit) a.edit_buf[0..a.edit_len] else d.class.slice());
    var lbuf: [class_picker.max_chips][]const u8 = undefined;
    const labels = st.pick.labels(a, &lbuf);
    const pick_h = class_picker.chipBlockH(ui, f.w - 2 * widgets.pad, labels);
    const at = caps.position and d.position == .at;
    var rows: f32 = 2 + enumRow(null, 0, "system.rules.place", d.place, caps) +
        enumRow(null, 0, "system.rules.position", d.position, caps) +
        enumRow(null, 0, "system.rules.state", d.state, caps);
    for ([_]bool{ caps.title, caps.workspace, caps.size, at, caps.opacity, caps.pin }) |on| {
        if (on) rows += 1;
    }
    f.space(16);
    _ = f.card(rows * widgets.row_h + pick_h);
    const pattern_sub = i18n.t("system.rules.pattern_sub");
    textRow(a, f, .class, pattern_sub, "firefox");
    const pr = f.rowH("", "", pick_h);
    if (widgets.visible(ui, pr.y, pr.h)) {
        const hint = if (labels.len == 0) i18n.t("system.ime.rule_pick_hint") else "";
        class_picker.caption(ui, pr, i18n.t("system.rules.pick_open_apps"), hint);
        st.pick.draw(a, ui, pr, id_pick, d.class.slice());
    }
    if (caps.title) textRow(a, f, .title, pattern_sub, "Picture-in-Picture");
    _ = enumRow(f, id_place, "system.rules.place", d.place, caps);
    if (caps.workspace) textRow(a, f, .workspace, "", "3");
    if (caps.size) textRow(a, f, .size, "", "1280x720");
    _ = enumRow(f, id_position, "system.rules.position", d.position, caps);
    if (at) textRow(a, f, .at, "", "100,80");
    if (caps.opacity) {
        const keep = i18n.t("system.rules.place.keep");
        const value = if (d.opacity == 0) keep else ui.fmt("{d}%", .{d.opacity});
        f.stepperRow(i18n.t("system.rules.opacity"), "", id_opacity, id_opacity + 1, value);
    }
    _ = enumRow(f, id_state, "system.rules.state", d.state, caps);
    const pin_sub = i18n.t("system.rules.pin_sub");
    if (caps.pin) f.toggleRow(id_pin, i18n.t("system.rules.pin"), pin_sub, d.pin);
    const ar = f.rowR(st.note.slice(), "", 220);
    const save_b = widgets.pill(ui, id_save, ar, i18n.t("system.rules.save"), true);
    const cancel_r: Rect = .{ .x = ar.x, .y = ar.y, .w = save_b.x - ar.x - 8, .h = ar.h };
    _ = widgets.pill(ui, id_cancel, cancel_r, i18n.t("system.common.cancel"), false);
    f.space(24);
}

/// Open the editor with the rule at index (list.n: a new rule).
fn openEditor(a: *App, index: usize) void {
    st.note.len = 0;
    if (index >= wr.max_rules) return st.note.set(i18n.t("system.rules.full"));
    st.draft = if (index < st.list.n) st.list.items[index] else .{};
    st.sel = index;
    st.pick.loadWindows(a.gpa, a.comp_sock.slice());
}

/// Put the rule of the editor into the list. Then save the list.
fn saveDraft(a: *App) void {
    const i = st.sel orelse return;
    if (st.draft.class.len == 0 and st.draft.title.len == 0)
        return st.note.set(i18n.t("system.rules.need_pattern"));
    if (!st.list.put(if (i < st.list.n) i else null, st.draft))
        return st.note.set(i18n.t("system.rules.full"));
    st.sel = null;
    save(a);
}

/// The next opacity: "keep" (0) is after 100. One step is 5 percent.
fn stepOpacity(cur: u8, up: bool) u8 {
    if (cur == 0) return if (up) 0 else 100;
    if (up) return if (cur >= 100) 0 else cur + 5;
    return @max(10, cur -| 5);
}

pub fn click(a: *App, id: u32) bool {
    if (id < id_base or id > id_cancel) return false;
    const d = &st.draft;
    const caps: wr.Caps = caps_gate.ruleCaps() orelse .{};
    if (id == id_add) {
        openEditor(a, st.list.n);
    } else if (id >= id_edit and id < id_edit + st.list.n) {
        openEditor(a, id - id_edit);
    } else if (id >= id_del and id < id_del + st.list.n) {
        st.list.remove(id - id_del);
        st.sel = null;
        save(a);
    } else if (id >= id_text and id < id_text + std.enums.values(Text).len) {
        st.which = @fromBackingInt(@intCast(id - id_text));
        a.startField(fld);
    } else if (st.pick.clicked(a, id, id_pick)) |cls| {
        d.class.set(cls);
    } else if (segValue(wr.Place, id, id_place, caps)) |v| {
        d.place = v;
    } else if (segValue(wr.Position, id, id_position, caps)) |v| {
        d.position = v;
    } else if (segValue(wr.State, id, id_state, caps)) |v| {
        d.state = v;
    } else if (id == id_opacity or id == id_opacity + 1) {
        d.opacity = stepOpacity(d.opacity, id != id_opacity);
    } else if (id == id_pin) {
        d.pin = !d.pin;
    } else if (id == id_save) {
        saveDraft(a);
    } else if (id == id_cancel) {
        st.sel = null;
        st.note.len = 0;
    }
    return true;
}

test "rule page hit ids stay in their own ranges" {
    try std.testing.expect(id_edit + wr.max_rules <= id_del);
    try std.testing.expect(id_del + wr.max_rules <= id_pick);
    try std.testing.expect(id_pick + class_picker.max_chips <= id_text);
    try std.testing.expect(id_text + std.enums.values(Text).len <= id_place);
    try std.testing.expect(wr.pattern_cap >= class_picker.class_cap);
}

test "enum rows show only the values that the driver renders" {
    var all: wr.Caps = .{ .place = true, .position = true, .center = true };
    all.maximize = true;
    all.fullscreen = true;
    const P = wr.Position;
    try std.testing.expectEqual(P.at, segValue(P, id_position + 2, id_position, all).?);
    const one: f32 = 1;
    try std.testing.expectEqual(one, enumRow(null, 0, "system.rules.state", wr.State.normal, all));
    // A driver without "center": the second segment is "at".
    const some: wr.Caps = .{ .position = true, .fullscreen = true };
    try std.testing.expectEqual(P.at, segValue(P, id_position + 1, id_position, some).?);
    const full = segValue(wr.State, id_state + 1, id_state, some).?;
    try std.testing.expectEqual(wr.State.fullscreen, full);
    try std.testing.expect(segValue(P, id_position + 2, id_position, some) == null);
    try std.testing.expect(segValue(wr.Place, id_state, id_place, all) == null);
    const place_rows = enumRow(null, 0, "system.rules.place", wr.Place.keep, some);
    try std.testing.expectEqual(one - 1, place_rows);
}

test "opacity steps go through keep after 100" {
    try std.testing.expectEqual(@as(u8, 100), stepOpacity(0, false));
    try std.testing.expectEqual(@as(u8, 95), stepOpacity(100, false));
    try std.testing.expectEqual(@as(u8, 0), stepOpacity(100, true));
    try std.testing.expectEqual(@as(u8, 0), stepOpacity(0, true));
    try std.testing.expectEqual(@as(u8, 10), stepOpacity(10, false));
    try std.testing.expectEqual(@as(u8, 10), stepOpacity(12, false));
}

test "a text field of the editor puts its value into the rule" {
    st = .{};
    defer st = .{};
    st.which = .size;
    commitText("1280 x 720");
    try std.testing.expectEqualStrings("1280x720", text(.size));
    commitText("wide");
    try std.testing.expectEqualStrings("", text(.size));
    try std.testing.expect(st.note.len > 0);
    st.which = .at;
    commitText("100, 80");
    try std.testing.expectEqualStrings("100,80", text(.at));
    st.which = .class;
    commitText("org.app");
    commitText("bad\"quote");
    try std.testing.expectEqualStrings("org.app", st.draft.class.slice());
}
