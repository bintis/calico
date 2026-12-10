// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Input Method (Fcitx5) settings page for Calico Settings.
//! Talks directly to org.fcitx.Fcitx5 /controller via short-lived SyncBus
//! calls on demand, keeping zero persistent connections or background threads.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const dbus = @import("../core/dbus.zig");
const files = @import("../core/files.zig");
const memory = @import("../core/memory.zig");
const proc = @import("../core/proc.zig");
const kimpanel_mod = @import("../services/kimpanel.zig");
const tray_mod = @import("../services/tray.zig");
const ime_prereq = @import("../services/ime_prereq.zig");
const caps_gate = @import("caps_gate.zig");
const ui_mod = @import("../ui/ui.zig");
const widgets = @import("widgets.zig");
const model_mod = @import("model.zig");
const app_mod = @import("app.zig");
const pages_sys = @import("pages_sys.zig");
const pages_ime_rules = @import("pages_ime_rules.zig");

const App = app_mod.App;
const Form = widgets.Form;
const Rect = ui_mod.Rect;
const cid = app_mod.controlId;
const chb = app_mod.choiceBase;

pub const max_group: usize = 12;
pub const max_avail: usize = 24;

pub const ImItem = struct {
    id: config.FixedText(64) = .{},
    name: config.FixedText(64) = .{},
    icon: config.FixedText(64) = .{},
    layout: config.FixedText(32) = .{},
};

pub const ImeState = struct {
    loaded: bool = false,
    online: bool = false,
    group: config.FixedText(64) = .{},
    default_layout: config.FixedText(32) = .{},
    current: config.FixedText(64) = .{},
    group_ims: [max_group]ImItem = @splat(.{}),
    group_n: usize = 0,
    avail_ims: [max_avail]ImItem = @splat(.{}),
    avail_n: usize = 0,
    overrides: tray_mod.Overrides = .{},
    prereq: ime_prereq.Report = .{},
    status: config.FixedText(128) = .{},
    rules: pages_ime_rules.Draft = .{},

    pub fn hasInGroup(st: *const ImeState, id: []const u8) bool {
        for (st.group_ims[0..st.group_n]) |*it| {
            if (it.id.eqlStr(id)) return true;
        }
        return false;
    }

    pub fn currentName(st: *const ImeState) []const u8 {
        const cur = st.current.slice();
        for (st.group_ims[0..st.group_n]) |*it| {
            if (it.id.eqlStr(cur)) return it.name.slice();
        }
        return if (cur.len > 0) cur else i18n.t("system.common.not_connected");
    }

    pub fn load(st: *ImeState, gpa: std.mem.Allocator) void {
        st.loaded = true;
        st.online = false;
        st.group_n = 0;
        st.avail_n = 0;
        st.overrides.configure(true, "");
        st.current.len = 0;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer {
            arena.deinit();
            memory.trimHeap();
        }
        const a = arena.allocator();
        const addr = files.busAddress(a);
        if (addr.len == 0) return;
        var bus = dbus.SyncBus.open(a, addr) catch return;
        defer bus.close();

        if (callFcitx(&bus, a, "CurrentInputMethod", "", &.{})) |m| {
            if (m.arg(0).str()) |s| st.current.set(s);
            st.online = true;
        } else return;

        if (callFcitx(&bus, a, "CurrentInputMethodGroup", "", &.{})) |m| {
            if (m.arg(0).str()) |g| st.group.set(g);
        }
        const grp = if (st.group.len > 0) st.group.slice() else "Default";
        if (callFcitx(&bus, a, "InputMethodGroupInfo", "s", &.{.{ .string = grp }})) |m| {
            if (m.arg(0).str()) |dl| st.default_layout.set(dl);
            for (m.arg(1).items()) |pair| {
                if (st.group_n >= max_group) break;
                const f = pair.items();
                if (f.len < 2) continue;
                const id = f[0].str() orelse continue;
                const lay = f[1].str() orelse "";
                st.group_ims[st.group_n].id.set(id);
                st.group_ims[st.group_n].name.set(id);
                st.group_ims[st.group_n].layout.set(lay);
                st.group_n += 1;
            }
        }
        if (callFcitx(&bus, a, "FullInputMethodGroupInfo", "s", &.{.{ .string = grp }})) |m| {
            for (m.arg(4).items()) |row| {
                const f = row.items();
                if (f.len < 4) continue;
                const id = f[0].str() orelse continue;
                const nm = f[1].str() orelse "";
                const nat = f[2].str() orelse "";
                const ic = f[3].str() orelse "";
                const nice = if (nat.len > 0) nat else if (nm.len > 0) nm else id;
                for (st.group_ims[0..st.group_n]) |*it| {
                    if (it.id.eqlStr(id)) {
                        it.name.set(nice);
                        it.icon.set(ic);
                    }
                }
            }
        }
        if (callFcitx(&bus, a, "AvailableInputMethods", "", &.{})) |m| {
            for (m.arg(0).items()) |row| {
                if (st.avail_n >= max_avail) break;
                const f = row.items();
                if (f.len < 4) continue;
                const id = f[0].str() orelse continue;
                if (!isSuggestedIm(id)) continue;
                const nat = f[1].str() orelse "";
                const nm = f[2].str() orelse "";
                const ic = f[3].str() orelse "";
                const nice = if (nat.len > 0) nat else if (nm.len > 0) nm else id;
                st.avail_ims[st.avail_n].id.set(id);
                st.avail_ims[st.avail_n].name.set(nice);
                st.avail_ims[st.avail_n].icon.set(ic);
                st.avail_ims[st.avail_n].layout.len = 0;
                st.avail_n += 1;
            }
        }
    }

    pub fn toggle(st: *ImeState, gpa: std.mem.Allocator) void {
        sendSimple(gpa, "Toggle", "", &.{});
        st.load(gpa);
    }

    pub fn reload(st: *ImeState, gpa: std.mem.Allocator) void {
        sendSimple(gpa, "ReloadConfig", "", &.{});
        st.status.set(i18n.t("system.ime.reloaded"));
        st.load(gpa);
    }

    pub fn activate(st: *ImeState, gpa: std.mem.Allocator, idx: usize) void {
        if (idx >= st.group_n) return;
        const id = st.group_ims[idx].id.slice();
        sendSimple(gpa, "SetCurrentIM", "s", &.{.{ .string = id }});
        st.current.set(id);
        st.status.len = 0;
    }

    pub fn move(st: *ImeState, gpa: std.mem.Allocator, idx: usize, delta: i32) void {
        if (st.group_n < 2 or idx >= st.group_n) return;
        const target_i: i64 = @as(i64, @intCast(idx)) + delta;
        if (target_i < 0 or target_i >= @as(i64, @intCast(st.group_n))) return;
        const dst: usize = @intCast(target_i);
        const tmp = st.group_ims[idx];
        st.group_ims[idx] = st.group_ims[dst];
        st.group_ims[dst] = tmp;
        st.saveGroup(gpa);
    }

    pub fn remove(st: *ImeState, gpa: std.mem.Allocator, idx: usize) void {
        if (st.group_n <= 1 or idx >= st.group_n) return;
        for (idx..st.group_n - 1) |i| st.group_ims[i] = st.group_ims[i + 1];
        st.group_n -= 1;
        st.saveGroup(gpa);
    }

    pub fn add(st: *ImeState, gpa: std.mem.Allocator, avail_idx: usize) void {
        if (avail_idx >= st.avail_n or st.group_n >= max_group) return;
        const src = st.avail_ims[avail_idx];
        if (st.hasInGroup(src.id.slice())) return;
        st.group_ims[st.group_n] = src;
        st.group_n += 1;
        st.saveGroup(gpa);
    }

    fn saveGroup(st: *ImeState, gpa: std.mem.Allocator) void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer {
            arena.deinit();
            memory.trimHeap();
        }
        const a = arena.allocator();
        const addr = files.busAddress(a);
        if (addr.len == 0) return;
        var bus = dbus.SyncBus.open(a, addr) catch return;
        defer bus.close();

        var pairs: [max_group][2]dbus.Value = undefined;
        var items: [max_group]dbus.Value = undefined;
        for (0..st.group_n) |i| {
            pairs[i] = .{
                .{ .string = st.group_ims[i].id.slice() },
                .{ .string = st.group_ims[i].layout.slice() },
            };
            items[i] = .{ .tuple = &pairs[i] };
        }
        const grp = if (st.group.len > 0) st.group.slice() else "Default";
        const dl = if (st.default_layout.len > 0) st.default_layout.slice() else "us";
        _ = callFcitx(&bus, a, "SetInputMethodGroupInfo", "ssa(ss)", &.{
            .{ .string = grp },
            .{ .string = dl },
            .{ .array = items[0..st.group_n] },
        });
        _ = callFcitx(&bus, a, "Save", "", &.{});
        st.status.set(i18n.t("system.ime.saved"));
    }
};

fn isSuggestedIm(id: []const u8) bool {
    const eql = std.mem.eql;
    if (eql(u8, id, "keyboard-us") or eql(u8, id, "keyboard-cn") or
        eql(u8, id, "keyboard-jp")) return true;
    return !std.mem.startsWith(u8, id, "keyboard-");
}

fn callFcitx(
    bus: *dbus.SyncBus,
    a: std.mem.Allocator,
    member: []const u8,
    sig: []const u8,
    args: []const dbus.Value,
) ?dbus.Message {
    return bus.call(a, .{
        .destination = "org.fcitx.Fcitx5",
        .path = "/controller",
        .interface = "org.fcitx.Fcitx.Controller1",
        .member = member,
        .signature = sig,
        .args = args,
    }) catch null;
}

fn sendSimple(
    gpa: std.mem.Allocator, member: []const u8, sig: []const u8, args: []const dbus.Value,
) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer {
        arena.deinit();
        memory.trimHeap();
    }
    const a = arena.allocator();
    const addr = files.busAddress(a);
    if (addr.len == 0) return;
    var bus = dbus.SyncBus.open(a, addr) catch return;
    defer bus.close();
    _ = callFcitx(&bus, a, member, sig, args);
}

pub fn draw(a: *App, f: *Form) void {
    const ui = f.ui;
    const st = &a.ime;
    const zones = [_][]const u8{
        i18n.t("system.zone.off"),
        i18n.t("system.zone.left"),
        i18n.t("system.zone.center"),
        i18n.t("system.zone.right"),
    };

    f.section(i18n.t("system.ime.status"));
    _ = f.card(4 * widgets.row_h);
    {
        const sub = if (st.status.len > 0) st.status.slice() else st.currentName();
        const r = f.rowR("Fcitx5", sub, 280);
        const b3 = widgets.pill(ui, cid(.ime_restart), r, i18n.t("system.ime.restart"), false);
        const r2: Rect = .{ .x = r.x, .y = r.y, .w = r.w - b3.w - 8, .h = r.h };
        const b2 = widgets.pill(ui, cid(.ime_reload), r2, i18n.t("system.ime.reload"), false);
        const r1: Rect = .{ .x = r2.x, .y = r2.y, .w = r2.w - b2.w - 8, .h = r2.h };
        _ = widgets.pill(ui, cid(.ime_toggle), r1, i18n.t("system.ime.toggle"), st.online);
    }
    f.segRow(
        chb(.bar_item_ime),
        i18n.t("system.ime.bar_item"),
        "",
        &zones,
        @intFromEnum(a.model.cfg.bar.zoneOf(.ime, a.model.cfg.barBeside())),
    );
    {
        const effective_on = st.prereq.overlayRunnable() and (a.model.cfg.ime.overlay orelse true);
        f.toggleRow(cid(.ime_overlay), i18n.t("system.ime.overlay"), "", effective_on);
    }
    {
        const slimmed = kimpanel_mod.isFcitxConfigSlimmed(null);
        f.toggleRow(cid(.ime_slim), i18n.t("system.ime.slim"), "", slimmed);
    }
    f.space(24);

    f.section(i18n.t("system.ime.skin_section"));
    _ = f.card(2 * widgets.row_h);
    const cur_sh = @intFromEnum(a.model.cfg.appearance.ime_skin);
    f.segRow(chb(.ime_skin), i18n.t("system.ime.skin"), i18n.t("system.ime.skin_sub"),
        &app_mod.shape_style_labels, cur_sh);
    const ime_sc_sel = pages_sys.findNearF64(
        &model_mod.ime_scale_choices, a.model.cfg.ime.scale,
    );
    f.segRow(
        chb(.ime_scale),
        i18n.t("system.ime.scale"),
        i18n.t("system.ime.scale_sub"),
        &model_mod.ime_scale_labels,
        ime_sc_sel,
    );
    f.space(24);

    f.section(i18n.t("system.ime.enabled_list"));
    if (!st.online) {
        _ = f.card(widgets.row_h);
        _ = f.row(i18n.t("system.ime.not_running"), "");
    } else {
        const rows = @max(@as(usize, 1), st.group_n);
        _ = f.card(@as(f32, @floatFromInt(rows)) * widgets.row_h);
        if (st.group_n == 0) {
            _ = f.row(i18n.t("system.ime.empty"), "");
        } else for (st.group_ims[0..st.group_n], 0..) |*it, i| {
            const active = st.current.eqlStr(it.id.slice());
            const r = f.rowInsetR(
                28,
                it.name.slice(),
                if (active) i18n.t("system.ime.current") else it.id.slice(),
                176,
            );
            if (widgets.visible(ui, r.y, r.h)) {
                const ir: Rect = .{
                    .x = f.x + widgets.pad, .y = r.y + (r.h - 20) / 2, .w = 20, .h = 20,
                };
                a.icons.drawIm(
                    &st.overrides,
                    a.gpa,
                    ui,
                    it.icon.slice(),
                    it.id.slice(),
                    ir,
                    it.name.slice(),
                    theme.text_primary,
                );
            }
            const idx: u32 = @intCast(i);
            const del_r: Rect = .{
                .x = r.x + r.w - 28, .y = r.y + (r.h - 28) / 2, .w = 28, .h = 28,
            };
            const dn_r: Rect = .{ .x = del_r.x - 32, .y = del_r.y, .w = 28, .h = 28 };
            const up_r: Rect = .{ .x = dn_r.x - 32, .y = del_r.y, .w = 28, .h = 28 };
            const use_r: Rect = .{
                .x = r.x, .y = r.y, .w = up_r.x - r.x - 8, .h = r.h,
            };
            const ulbl = if (active) i18n.t("system.ime.active") else i18n.t("system.ime.use");
            _ = widgets.pill(ui, app_mod.id_ime_use + idx, use_r, ulbl, active);
            _ = ui.button(app_mod.id_ime_up + idx, up_r, theme.r_s);
            ui.icon(ui_mod.centered(up_r, 13, 13), .chevron_up, theme.text_secondary);
            _ = ui.button(app_mod.id_ime_down + idx, dn_r, theme.r_s);
            ui.icon(ui_mod.centered(dn_r, 13, 13), .chevron_down, theme.text_secondary);
            if (st.group_n > 1) {
                _ = ui.button(app_mod.id_ime_del + idx, del_r, theme.r_s);
                ui.icon(ui_mod.centered(del_r, 13, 13), .close, theme.text_secondary);
            }
        }
    }
    f.space(24);

    pages_ime_rules.draw(a, f);

    if (st.online and st.avail_n > 0) {
        var addable: usize = 0;
        for (st.avail_ims[0..st.avail_n]) |*it| {
            if (!st.hasInGroup(it.id.slice())) addable += 1;
        }
        if (addable > 0) {
            f.section(i18n.t("system.ime.add"));
            const inner_w = f.w - 2 * widgets.pad;
            const rows_est: usize = @max(1, (addable + 3) / 4);
            const ch: f32 = 16 + @as(f32, @floatFromInt(rows_est)) * 34;
            _ = f.card(ch);
            const r = f.rowH("", "", ch);
            if (widgets.visible(ui, r.y, r.h)) {
                var cx = r.x;
                var cy = r.y + 10;
                for (st.avail_ims[0..st.avail_n], 0..) |*it, i| {
                    if (st.hasInGroup(it.id.slice())) continue;
                    const nm = it.name.slice();
                    const tw = ui.textWidth(nm, theme.footnote, .medium) + 22;
                    const pw = @min(inner_w, @max(@as(f32, 64), tw));
                    if (cx > r.x and cx + pw > r.x + r.w) {
                        cx = r.x;
                        cy += 34;
                    }
                    const cr: Rect = .{ .x = cx, .y = cy, .w = pw, .h = 28 };
                    widgets.chip(ui, app_mod.id_ime_add + @as(u32, @intCast(i)), cr, nm, false);
                    cx += pw + 6;
                }
            }
            f.space(24);
        }
    }

    f.section(i18n.t("system.ime.advanced"));
    _ = f.card(widgets.row_h);
    const cr = f.rowR(i18n.t("system.ime.configtool"), "", 96);
    _ = widgets.pill(ui, cid(.ime_configtool), cr, i18n.t("system.common.open"), false);
    f.space(16);
}

/// Refresh cached compositor & Fcitx5 prerequisite status for the overlay toggle.
pub fn refreshPrereq(a: *App) void {
    a.ime.prereq = ime_prereq.check(caps_gate.id, a.comp_sock.slice(), a.ime.online, null);
}

fn issueText(issue: ime_prereq.Issue) []const u8 {
    return switch (issue) {
        .none => "",
        .no_compositor_caret => i18n.t("system.ime.prereq_no_caret"),
        .missing_caret_patch => i18n.t("system.ime.prereq_no_patch"),
        .kimpanel_disabled => i18n.t("system.ime.prereq_kimpanel"),
        .fcitx_offline => i18n.t("system.ime.prereq_fcitx"),
    };
}

/// Load the page data: fcitx5 state, prerequisites, installed apps and open windows.
pub fn open(a: *App) void {
    a.ime.load(a.gpa);
    refreshPrereq(a);
    a.apps.load();
    a.ime.rules.pick.loadWindows(a.gpa, a.comp_sock.slice());
}

pub fn handleClick(a: *App, id: u32) bool {
    if (pages_ime_rules.handleClick(a, id)) return true;
    if (id >= app_mod.id_ime_use and id < app_mod.id_ime_use + max_group) {
        a.ime.activate(a.gpa, id - app_mod.id_ime_use);
        return true;
    }
    if (id >= app_mod.id_ime_up and id < app_mod.id_ime_up + max_group) {
        a.ime.move(a.gpa, id - app_mod.id_ime_up, -1);
        return true;
    }
    if (id >= app_mod.id_ime_down and id < app_mod.id_ime_down + max_group) {
        a.ime.move(a.gpa, id - app_mod.id_ime_down, 1);
        return true;
    }
    if (id >= app_mod.id_ime_del and id < app_mod.id_ime_del + max_group) {
        a.ime.remove(a.gpa, id - app_mod.id_ime_del);
        return true;
    }
    if (id >= app_mod.id_ime_add and id < app_mod.id_ime_add + max_avail) {
        a.ime.add(a.gpa, id - app_mod.id_ime_add);
        return true;
    }
    return false;
}

pub fn handleControl(a: *App, ctrl: app_mod.Control) bool {
    switch (ctrl) {
        .ime_overlay => {
            a.ime.load(a.gpa);
            refreshPrereq(a);
            const was_on = a.ime.prereq.overlayRunnable() and (a.model.cfg.ime.overlay orelse true);
            if (was_on) {
                a.model.setBool("ime", "overlay", false);
                a.ime.status.set(i18n.t("system.ime.overlay_disabled"));
                a.status.set(a.ime.status.slice());
            } else if (!a.ime.prereq.canEnableManually()) {
                a.ime.status.set(issueText(a.ime.prereq.issue));
                a.status.set(a.ime.status.slice());
            } else {
                a.model.setBool("ime", "overlay", true);
                a.ime.status.set(i18n.t("system.ime.overlay_enabled"));
                a.status.set(a.ime.status.slice());
            }
            return true;
        },
        .ime_toggle => {
            a.ime.toggle(a.gpa);
            refreshPrereq(a);
            return true;
        },
        .ime_reload => {
            a.ime.reload(a.gpa);
            refreshPrereq(a);
            return true;
        },
        .ime_restart => {
            _ = proc.launch(&.{ "fcitx5", "-r", "-d" });
            a.ime.status.set(i18n.t("system.ime.restarted"));
            refreshPrereq(a);
            return true;
        },
        .ime_configtool => {
            _ = proc.launch(&.{"fcitx5-configtool"});
            return true;
        },
        else => return false,
    }
}

test "isSuggestedIm filters redundant keyboard layouts while keeping CJK engines" {
    try std.testing.expect(isSuggestedIm("rime"));
    try std.testing.expect(isSuggestedIm("pinyin"));
    try std.testing.expect(isSuggestedIm("mozc"));
    try std.testing.expect(isSuggestedIm("keyboard-us"));
    try std.testing.expect(!isSuggestedIm("keyboard-de-neo"));
}
