// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Context menus (design 2.4 "calico-menu", 5.2 L2 glass). One menu at a
//! time: a TOP layer surface at the pointer with the main panel and, when a
//! submenu entry is hovered, its panel beside it (right, or left at the
//! output edge). A Hyprland focus grab closes the menu on a click elsewhere;
//! Esc closes it too. Up, Down, Right, Left and Return work from the
//! keyboard. Entries and their labels must stay valid while the menu is open.
const std = @import("std");
const c = @import("c");
const theme = @import("../theme.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const namespace = "calico-menu";

pub const Entry = struct {
    id: u32 = 0,
    label: []const u8 = "",
    hint: []const u8 = "",
    icon: ?ui_mod.Icon = null,
    kind: Kind = .item,
    checked: bool = false,
    enabled: bool = true,
    danger: bool = false,
    children: []const Entry = &.{},

    pub const Kind = enum { item, separator, submenu };
};

pub const Select = *const fn (context: *anyopaque, id: u32) void;

pub const width: f32 = 240;
const row_h: f32 = 30;
const sep_h: f32 = 9;
const pad: f32 = 5;
const gap: f32 = 4;
const max_entries = 24;
const id_main: u32 = 0x100;
const id_sub: u32 = 0x200;

const tag_root = ui_mod.tag("menu.root", 0);
const tag_sub = ui_mod.tag("menu.sub", 0);

pub const Menu = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    output: ?*Output = null,
    entries: [max_entries]Entry = undefined,
    n: usize = 0,
    context: *anyopaque = undefined,
    select: Select = undefined,
    sub: ?usize = null,
    left: bool = false,
    main: Rect = .{},
    /// The top of the surface without its shadow, and the height of the output.
    top: f32 = 0,
    out_h: f32 = 0,
    focus: ?usize = null,
    sub_focus: ?usize = null,
    closing: bool = false,
    timer: timer_mod.Timer = .{},
    grab: surface_mod.FocusGrab = .{},

    pub fn init(m: *Menu, shell: *Shell) !void {
        m.* = .{ .shell = shell };
        try m.timer.init(&shell.loop, m, onTimer);
    }

    pub fn deinit(m: *Menu) void {
        m.grab.release();
        if (m.surface) |s| s.destroy();
        m.surface = null;
        m.timer.deinit(&m.shell.loop);
    }

    pub fn isOpen(m: *const Menu) bool {
        return m.surface != null and !m.closing;
    }

    /// Open at a point of the output (logical pixels; out: the output size).
    pub fn open(m: *Menu, output: *Output, at: [2]f32, out: [2]f32, entries: []const Entry, context: *anyopaque, select: Select) void {
        m.openOn(.top, output, at, out, entries, context, select);
    }

    /// Open on a given layer. An overlay surface (Edit Mode) uses .overlay,
    /// so that the menu shows above it.
    pub fn openOn(
        m: *Menu,
        layer: surface_mod.Layer,
        output: *Output,
        at: [2]f32,
        out: [2]f32,
        entries: []const Entry,
        context: *anyopaque,
        select: Select,
    ) void {
        m.shell.preview.destroyNow();
        m.grab.release();
        if (m.surface) |s| s.destroy();
        m.surface = null;
        m.timer.cancel();
        m.closing = false;
        m.n = @min(entries.len, max_entries);
        @memcpy(m.entries[0..m.n], entries[0..m.n]);
        m.context = context;
        m.select = select;
        m.output = output;
        m.sub = null;
        m.focus = null;
        m.sub_focus = null;
        const mh = panelHeight(m.entries[0..m.n]);
        const ms = theme.shadow_margin;
        var x = std.math.clamp(at[0], 4, @max(4, out[0] - width - 4));
        const y = std.math.clamp(at[1], 4, @max(4, out[1] - mh - 4));
        // The surface has room for each submenu. A submenu does not move the menu.
        m.out_h = out[1];
        m.top = y;
        var end = y + mh;
        for (m.entries[0..m.n], 0..) |e, i| if (e.kind == .submenu) {
            const h = panelHeight(e.children);
            const sy = subTop(y, mh, rowTop(m.entries[0..m.n], i) - pad, h, out[1]);
            m.top = @min(m.top, sy);
            end = @max(end, sy + h);
        };
        const total_h = end - m.top;
        m.left = x + 2 * width + gap > out[0] - 4;
        if (m.left and x - width - gap < 4) {
            m.left = false;
            x = @max(4, out[0] - 2 * width - gap - 4);
        }
        const surface_x = if (m.left) x - width - gap else x;
        const main_x = ms + (if (m.left) width + gap else 0);
        m.main = .{ .x = main_x, .y = ms + y - m.top, .w = width, .h = mh };
        const native = surface_mod.hasNativeFocusGrab(m.shell);
        const cfg: surface_mod.Config = .{
            .namespace = namespace,
            .layer = if (native) layer else .overlay,
            .anchor = surface_mod.anchor_top | surface_mod.anchor_left,
            .width = @intFromFloat(2 * width + gap + 2 * ms),
            .height = @intFromFloat(@ceil(total_h + 2 * ms)),
            .exclusive = -1,
            .margin = .{ @intFromFloat(m.top - ms), 0, 0, @intFromFloat(surface_x - ms) },
            .keyboard = if (native) .on_demand else .exclusive,
        };
        const s = Surface.create(m.shell, output, cfg, .{ .context = m, .build = build, .event = event }) catch return;
        m.surface = s;
        m.syncInput();
        ui_mod.motion.slideIn(s, tag_root, 0, -6);
    }

    pub fn surfaceShown(m: *Menu, s: *Surface) void {
        if (m.surface == s and !m.closing and !m.grab.active()) {
            m.grab.engage(m.shell, s.surface, false, m, cleared);
        }
    }

    pub fn close(m: *Menu) void {
        const s = m.surface orelse return;
        if (m.closing) return;
        m.closing = true;
        m.grab.release();
        if (!ui_mod.animOn()) {
            s.destroy();
            m.surface = null;
            m.closing = false;
            return;
        }
        ui_mod.motion.fadeOut(s, tag_root);
        s.setInput(&.{});
        var cfg = s.config;
        cfg.keyboard = .none;
        s.reconfigure(cfg);
        m.timer.after(ui_mod.motion.close_delay_ms);
    }

    /// The output went away.
    pub fn forgetOutput(m: *Menu, o: *Output) void {
        if (m.output != o) return;
        m.timer.cancel();
        m.grab.release();
        if (m.surface) |s| s.destroy();
        m.surface = null;
        m.output = null;
        m.closing = false;
    }

    fn subRect(m: *const Menu, i: usize) Rect {
        const e = m.entries[i];
        const h = panelHeight(e.children);
        const ms = theme.shadow_margin;
        const y = m.main.y - ms + m.top;
        const row = rowTop(m.entries[0..m.n], i) - pad;
        const top = subTop(y, m.main.h, row, h, m.out_h) - m.top + ms;
        const x = if (m.left) m.main.x - gap - width else m.main.x + width + gap;
        return .{ .x = x, .y = top, .w = width, .h = h };
    }

    fn syncInput(m: *Menu) void {
        const s = m.surface orelse return;
        if (m.sub) |i| {
            s.setInput(&.{ m.main, m.subRect(i) });
        } else s.setInput(&.{m.main});
    }

    fn setSub(m: *Menu, value: ?usize) void {
        if (m.sub == value) return;
        m.sub = value;
        m.sub_focus = null;
        m.syncInput();
        if (m.surface) |s| {
            if (value != null) ui_mod.motion.slideIn(s, tag_sub, -6, 0);
            s.invalidate();
        }
    }

    fn activate(m: *Menu, e: Entry) void {
        if (!e.enabled or e.kind == .separator) return;
        const context = m.context;
        const select = m.select;
        m.close();
        select(context, e.id);
    }
};

fn entryHeight(e: Entry) f32 {
    return if (e.kind == .separator) sep_h else row_h;
}

pub fn panelHeight(list: []const Entry) f32 {
    var h: f32 = 2 * pad;
    for (list) |e| h += entryHeight(e);
    return h;
}

/// The top of a submenu of height `h` on the output. It is at its row (`row`
/// from the top `y` of the menu). With too little room below, the submenu and
/// the menu end at the same line.
fn subTop(y: f32, menu_h: f32, row: f32, h: f32, out_h: f32) f32 {
    if (y + row + h <= out_h - 4) return y + row;
    return std.math.clamp(y + menu_h - h, 4, @max(4, out_h - h - 4));
}

/// Top of row i inside its panel.
fn rowTop(list: []const Entry, i: usize) f32 {
    var y: f32 = pad;
    for (list[0..i]) |e| y += entryHeight(e);
    return y;
}

fn menuOf(context: *anyopaque) *Menu {
    return @ptrCast(@alignCast(context));
}

fn onTimer(context: *anyopaque) void {
    const m = menuOf(context);
    if (!m.closing) return;
    if (m.surface) |s| s.destroy();
    m.surface = null;
    m.closing = false;
}

fn panel(ui: *Ui, r: Rect, list: []const Entry, base: u32, focus: ?usize, open_sub: ?usize) void {
    ui.glass(r, .l2, theme.r_m);
    var y = r.y + pad;
    for (list, 0..) |e, i| {
        const h = entryHeight(e);
        const row: Rect = .{ .x = r.x + pad, .y = y, .w = r.w - 2 * pad, .h = h };
        y += h;
        if (e.kind == .separator) {
            ui.separator(.{ .x = row.x + 8, .y = row.y + sep_h / 2, .w = row.w - 16, .h = 1 });
            continue;
        }
        const id = base + @as(u32, @intCast(i));
        const lit = focus == i or open_sub == i;
        if (e.enabled) {
            const lit_bg = if (lit and ui.hover != id) theme.hover else theme.clear;
            ui.box(id | 0x4000_0000, row, theme.r_s, lit_bg);
            _ = ui.button(id, row, theme.r_s);
        }
        const color = if (!e.enabled) theme.text_tertiary else if (e.danger) theme.destructive else theme.text_primary;
        if (e.icon) |icon| ui.icon(.{ .x = row.x + 9, .y = row.y + (h - 16) / 2, .w = 16, .h = 16 }, icon, if (e.enabled) theme.text_secondary else theme.text_tertiary);
        const text_x: f32 = row.x + 34;
        const right_pad: f32 = if (e.kind == .item and !e.checked and e.hint.len > 0) 76 else 28;
        ui.fitted(.{ .x = text_x, .y = row.y, .w = @max(40, row.w - 34 - right_pad), .h = h }, e.label, theme.body, color, .regular, .start);
        const mark: Rect = .{ .x = row.x + row.w - 24, .y = row.y + (h - 14) / 2, .w = 14, .h = 14 };
        if (e.kind == .submenu) {
            ui.icon(mark, .chevron_right, theme.text_secondary);
        } else if (e.checked) {
            ui.icon(mark, .check, theme.accent);
        } else if (e.hint.len > 0) {
            ui.label(.{ .x = row.x + row.w - 76, .y = row.y, .w = 66, .h = h }, e.hint, theme.caption, theme.text_tertiary, .regular, .end);
        }
    }
}

fn build(context: *anyopaque, ui: *Ui) void {
    const m = menuOf(context);
    ui.push(tag_root, .{});
    panel(ui, m.main, m.entries[0..m.n], id_main, m.focus, m.sub);
    if (m.sub) |i| {
        ui.push(tag_sub, .{});
        panel(ui, m.subRect(i), m.entries[i].children, id_sub, m.sub_focus, null);
        ui.pop();
    }
    ui.pop();
}

fn step(list: []const Entry, from: ?usize, dir: i32) ?usize {
    if (list.len == 0) return null;
    var i: i32 = if (from) |f| @intCast(f) else if (dir > 0) -1 else @intCast(list.len);
    var tries: usize = 0;
    while (tries < list.len) : (tries += 1) {
        i = @mod(i + dir, @as(i32, @intCast(list.len)));
        const e = list[@intCast(i)];
        if (e.kind != .separator and e.enabled) return @intCast(i);
    }
    return null;
}

fn event(context: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const m = menuOf(context);
    if (m.closing) return;
    switch (ev) {
        .hover => |id| {
            if (id >= id_main and id < id_sub) {
                const i = id - id_main;
                m.focus = i;
                m.setSub(if (m.entries[i].kind == .submenu) i else null);
            } else if (id >= id_sub) m.sub_focus = id - id_sub;
            s.invalidate();
        },
        .release => |r| {
            if (r.id >= id_main and r.id < id_sub) {
                const e = m.entries[r.id - id_main];
                if (e.kind == .submenu) m.setSub(r.id - id_main) else m.activate(e);
            } else if (r.id >= id_sub) if (m.sub) |i| {
                const list = m.entries[i].children;
                const k = r.id - id_sub;
                if (k < list.len) m.activate(list[k]);
            };
        },
        .key => |k| {
            const list = m.entries[0..m.n];
            switch (k.sym) {
                0xff1b => m.close(),
                0xff52, 0xff54 => {
                    const dir: i32 = if (k.sym == 0xff54) 1 else -1;
                    if (m.sub != null and m.sub_focus != null) {
                        m.sub_focus = step(list[m.sub.?].children, m.sub_focus, dir);
                    } else m.focus = step(list, m.focus, dir);
                    s.invalidate();
                },
                0xff53 => if (m.focus) |f| if (list[f].kind == .submenu) {
                    m.setSub(f);
                    m.sub_focus = step(list[f].children, null, 1);
                },
                0xff51 => {
                    m.sub_focus = null;
                    s.invalidate();
                },
                0xff0d, 0xff8d => {
                    if (m.sub) |i| if (m.sub_focus) |f| return m.activate(list[i].children[f]);
                    if (m.focus) |f| {
                        if (list[f].kind == .submenu) {
                            m.setSub(f);
                            m.sub_focus = step(list[f].children, null, 1);
                        } else m.activate(list[f]);
                    }
                },
                else => {},
            }
        },
        .closed => m.forgetOutput(m.output orelse return),
        else => {},
    }
}

fn cleared(ctx: *anyopaque) void {
    menuOf(ctx).close();
}

test "menu geometry" {
    const list = [_]Entry{ .{ .label = "a" }, .{ .kind = .separator }, .{ .label = "b", .kind = .submenu } };
    try std.testing.expectEqual(2 * pad + 2 * row_h + sep_h, panelHeight(&list));
    try std.testing.expectEqual(pad + row_h + sep_h, rowTop(&list, 2));
    try std.testing.expectEqual(@as(?usize, 2), step(&list, 0, 1));
    try std.testing.expectEqual(@as(?usize, 0), step(&list, 2, 1));
}

test "a submenu near the screen edge moves up and the menu stays" {
    const eq = std.testing.expectEqual;
    try eq(@as(f32, 240), subTop(100, 200, 140, 250, 1080));
    try eq(@as(f32, 740), subTop(790, 200, 140, 250, 1080));
    try eq(@as(f32, 4), subTop(10, 200, 140, 250, 300));
}
