// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The menu of a tray item (com.canonical.dbusmenu): a small layer surface
//! (namespace "calico-menu") with L2 glass under the tray item. GetLayout
//! gives the rows; a click sends Event "clicked" and closes the menu. A
//! submenu row shows the rows of the submenu with a back row on top. A
//! Hyprland focus grab (bar and menu whitelisted) closes the menu on a
//! click elsewhere; Esc closes it too.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const c = @import("c");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const files = @import("../core/files.zig");
const dbus = @import("../core/dbus.zig");
const loop_mod = @import("../core/loop.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const tray_mod = @import("../services/tray.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const bar_mod = @import("bar.zig");
const bar_dock = @import("bar_dock.zig");
const Bar = bar_mod.Bar;
const traybar = @import("traybar.zig");
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Item = tray_mod.Item;

pub const namespace = "calico-menu";
const menu_iface = "com.canonical.dbusmenu";
const row_h: f32 = 30;
const sep_h: f32 = 9;
const pad: f32 = 6;
const max_rows = 64;
const max_menu_h: f32 = 640;
const tag_root = ui_mod.tag("traymenu.root", 0);

const Toggle = enum { none, check, radio };

const Entry = struct {
    id: i32,
    label: []const u8,
    enabled: bool = true,
    separator: bool = false,
    toggle: Toggle = .none,
    on: bool = false,
    submenu: bool = false,
};

const Level = struct { id: i32, label: [64]u8 = undefined, len: usize = 0 };

const Fixed = config.FixedText;

pub const TrayMenu = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    grab: surface_mod.FocusGrab = .{},
    timer: timer_mod.Timer = .{},
    closing: bool = false,
    /// The menu object (bus name, path) and the item (owner, path).
    service: Fixed(256) = .{},
    menu_path: Fixed(256) = .{},
    owner: Fixed(64) = .{},
    item_path: Fixed(256) = .{},
    bar: ?*Bar = null,
    anchor_x: f32 = 0,
    anchor_y: f32 = 0,
    arena: std.heap.ArenaAllocator,
    entries: []Entry = &.{},
    stack: [8]Level = undefined,
    depth: usize = 0,
    size: [2]f32 = .{ 200, 100 },
    content_h: f32 = 0,
    scroll_y: f32 = 0,
    /// The item of the last left click (menu when Activate fails).
    act_owner: Fixed(64) = .{},
    act_path: Fixed(256) = .{},
    act_bar: ?*Bar = null,
    act_x: f32 = 0,
    act_y: f32 = 0,
    focus_timer: timer_mod.Timer = .{},
    focus_pid: i64 = 0,
    focus_hint: Fixed(64) = .{},
    focus_output: ?*Output = null,

    pub fn init(m: *TrayMenu, shell: *Shell) !void {
        m.* = .{ .shell = shell, .arena = .init(shell.gpa) };
        try m.timer.init(&shell.loop, m, onTimer);
        try m.focus_timer.init(&shell.loop, m, onFocusTimer);
    }

    /// Watch menu signals (after the bus is connected).
    pub fn connect(m: *TrayMenu, bus: *dbus.Bus) void {
        bus.addMatch("type='signal',interface='com.canonical.dbusmenu'") catch {};
        bus.watch(.{ .interface = menu_iface }, m, onMenuSignal) catch {};
    }

    pub fn deinit(m: *TrayMenu) void {
        m.grab.release();
        if (m.surface) |s| s.destroy();
        m.surface = null;
        m.timer.deinit(&m.shell.loop);
        m.focus_timer.deinit(&m.shell.loop);
        m.arena.deinit();
    }

    pub fn isOpen(m: *const TrayMenu) bool {
        return m.surface != null and !m.closing;
    }

    pub fn isOpenFor(m: *const TrayMenu, it: *const Item) bool {
        return m.isOpen() and m.owner.eqlStr(it.owner) and m.item_path.eqlStr(it.path);
    }

    /// Left click: Activate, or toggle dbusmenu only for ItemIsMenu items
    /// (and items whose Activate D-Bus call fails in onActivated).
    pub fn activate(m: *TrayMenu, it: *Item, bar: *Bar, r: Rect) void {
        if (it.item_is_menu and it.menu.len > 0) return m.toggle(it, bar, r);
        m.close();
        m.act_owner.set(it.owner);
        m.act_path.set(it.path);
        m.act_bar = bar;
        m.act_x = r.x + r.w / 2;
        m.act_y = r.y + r.h / 2;
        const hint = hintOf(it);
        const was_active = m.isAppActive(it.pid, hint);
        const pt = traybar.screenPoint(bar, m.act_x, @floatFromInt(theme.bar_height));
        m.shell.tray.activate(it, pt[0], pt[1], m, onActivated);
        if (!was_active and (it.pid > 0 or hint.len > 0)) {
            _ = m.restoreOrFocus(it.pid, hint, bar.output);
            m.focus_pid = it.pid;
            m.focus_hint.set(hint);
            m.focus_output = bar.output;
            m.focus_timer.after(180);
        }
    }

    pub fn toggle(m: *TrayMenu, it: *Item, bar: *Bar, r: Rect) void {
        if (m.isOpenFor(it)) return m.close();
        if (it.menu.len == 0) {
            m.close();
            const pt = traybar.screenPoint(bar, r.x + r.w / 2, @floatFromInt(theme.bar_height));
            m.shell.tray.contextMenu(it, pt[0], pt[1]);
            return;
        }
        m.open(it, bar, .{ r.x + r.w / 2, r.y + r.h / 2 });
    }

    fn open(m: *TrayMenu, it: *Item, bar: *Bar, at: [2]f32) void {
        if (it.service.len > 256 or it.menu.len > 256 or it.owner.len > 64 or
            it.path.len > 256) return;
        m.service.set(it.service);
        m.menu_path.set(it.menu);
        m.owner.set(it.owner);
        m.item_path.set(it.path);
        m.shell.popup.close();
        m.bar = bar;
        m.anchor_x = at[0];
        m.anchor_y = at[1];
        m.depth = 0;
        m.scroll_y = 0;
        m.fetch();
    }

    /// Ask for the rows of the current level: AboutToShow, then GetLayout.
    fn fetch(m: *TrayMenu) void {
        const bus = &m.shell.bus;
        bus.cancel(m);
        const parent: i32 = if (m.depth > 0) m.stack[m.depth - 1].id else 0;
        bus.call(.{
            .destination = m.service.slice(),
            .path = m.menu_path.slice(),
            .interface = menu_iface,
            .member = "AboutToShow",
            .signature = "i",
            .args = &.{.{ .int = parent }},
        }, m, onAboutToShow) catch {
            m.requestLayout();
        };
    }

    fn requestLayout(m: *TrayMenu) void {
        const bus = &m.shell.bus;
        const parent: i32 = if (m.depth > 0) m.stack[m.depth - 1].id else 0;
        bus.call(.{
            .destination = m.service.slice(),
            .path = m.menu_path.slice(),
            .interface = menu_iface,
            .member = "GetLayout",
            .signature = "iias",
            .args = &.{ .{ .int = parent }, .{ .int = -1 }, .{ .array = &.{} } },
        }, m, onLayout) catch {};
    }

    pub fn close(m: *TrayMenu) void {
        m.shell.bus.cancel(m);
        const s = m.surface orelse return;
        if (m.closing) return;
        m.closing = true;
        m.grab.release();
        if (!ui_mod.animOn()) {
            s.destroy();
            m.surface = null;
            m.closing = false;
            m.shell.invalidateBars();
            return;
        }
        s.animate(tag_root, .{ .property = .translation, .to = .{ 0, -6 }, .duration_ms = 110, .curve = theme.in });
        s.animate(tag_root, .{ .property = .opacity, .to = .{ 0, 0 }, .duration_ms = 110, .curve = theme.in });
        s.setInput(&.{});
        var cfg = s.config;
        cfg.keyboard = .none;
        s.reconfigure(cfg);
        m.timer.after(160);
        m.shell.invalidateBars();
    }

    /// The tray changed: close the menu when its item went away.
    pub fn itemsChanged(m: *TrayMenu) void {
        if (!m.isOpen()) return;
        for (m.shell.tray.items.items) |it| if (m.isOpenFor(it)) return;
        m.close();
    }

    /// A bar or output went away.
    pub fn forgetOutput(m: *TrayMenu, o: *Output) void {
        const b = m.bar orelse return;
        if (b.output != o) return;
        m.grab.release();
        if (m.surface) |s| s.destroy();
        m.surface = null;
        m.bar = null;
        m.closing = false;
    }

    fn show(m: *TrayMenu) void {
        const bar = m.bar orelse return;
        m.size = m.measure();
        const cfg = m.config(bar);
        m.timer.cancel();
        if (m.surface != null and m.surface.?.output == bar.output) {
            const s = m.surface.?;
            const was_closing = m.closing;
            m.closing = false;
            s.reconfigure(cfg);
            const ms = theme.shadow_margin;
            s.setInput(&.{.{ .x = ms, .y = ms, .w = m.size[0], .h = m.size[1] }});
            if (was_closing) animateOpen(s);
            s.invalidate();
        } else {
            if (m.surface) |s| s.destroy();
            m.grab.release();
            m.closing = false;
            m.surface = Surface.create(m.shell, bar.output, cfg, .{ .context = m, .build = build, .event = event }) catch null;
            if (m.surface) |s| animateOpen(s);
        }
        if (m.surface) |s| if (!s.first_frame and !m.grab.active()) {
            m.grab.engage(m.shell, s.surface, true, m, cleared);
        };
        m.shell.invalidateBars();
    }

    pub fn surfaceShown(m: *TrayMenu, s: *Surface) void {
        if (m.surface == s and !m.closing and !m.grab.active()) {
            m.grab.engage(m.shell, s.surface, true, m, cleared);
        }
    }

    fn headerHeight(m: *const TrayMenu) f32 {
        return if (m.depth > 0) row_h + sep_h else 0;
    }

    fn measure(m: *TrayMenu) [2]f32 {
        var rows_h: f32 = 0;
        var w: f32 = 180;
        const text = &m.shell.text;
        const hdr_h = m.headerHeight();
        if (m.depth > 0) {
            const lbl = m.stack[m.depth - 1].label[0..m.stack[m.depth - 1].len];
            w = @max(w, text.width(lbl, theme.body, .medium, 1) + 72);
        }
        for (m.entries) |e| {
            rows_h += if (e.separator) sep_h else row_h;
            if (!e.separator) w = @max(w, text.width(e.label, theme.body, .regular, 1) + 76);
        }
        if (m.entries.len == 0) rows_h += row_h;
        const full_h = 2 * pad + hdr_h + rows_h;
        const shown_h = @min(full_h, max_menu_h);
        m.content_h = rows_h;
        const view_h = @max(0, shown_h - 2 * pad - hdr_h);
        m.scroll_y = std.math.clamp(m.scroll_y, 0, @max(0, rows_h - view_h));
        return .{ @min(@ceil(w), 380), shown_h };
    }

    fn config(m: *TrayMenu, bar: *Bar) surface_mod.Config {
        const sm = theme.shadow_margin;
        const out_w: f32 = @floatFromInt(bar.surface.width);
        const left = std.math.clamp(m.anchor_x - m.size[0] / 2, 8, @max(8, out_w - m.size[0] - 8));
        const bottom = bar_dock.edge(m.shell) == .bottom;
        const reach: f32 = @floatFromInt(bar_dock.thickness(m.shell));
        const edge_m: i32 = @intFromFloat(reach + theme.popup_gap - sm);
        const vert = bar_mod.isVertical(bar_dock.edge(m.shell));
        const place = bar_mod.placeNear(bar, .{ m.anchor_x, m.anchor_y }, m.size, sm);
        const native = surface_mod.hasNativeFocusGrab(m.shell);
        return .{
            .namespace = namespace,
            .layer = .overlay,
            .anchor = if (vert)
                place.anchor
            else
                (if (bottom) surface_mod.anchor_bottom else surface_mod.anchor_top) |
                    surface_mod.anchor_left,
            .width = @intFromFloat(m.size[0] + 2 * sm),
            .height = @intFromFloat(m.size[1] + 2 * sm),
            .exclusive = -1,
            .margin = if (vert) place.margin else .{
                if (bottom) 0 else edge_m,
                0,
                if (bottom) edge_m else 0,
                @intFromFloat(left - sm),
            },
            .keyboard = if (native) .on_demand else .exclusive,
        };
    }

    fn click(m: *TrayMenu, index: usize) void {
        if (index >= m.entries.len) return;
        const e = m.entries[index];
        if (!e.enabled or e.separator) return;
        if (e.submenu and m.depth < m.stack.len) {
            var level: Level = .{ .id = e.id };
            const s = std.fmt.bufPrint(
                &level.label,
                "{s}",
                .{e.label[0..@min(e.label.len, level.label.len)]},
            ) catch "";
            level.len = s.len;
            m.stack[m.depth] = level;
            m.depth += 1;
            m.scroll_y = 0;
            m.fetch();
            return;
        }
        var svc_buf: [256]u8 = undefined;
        var path_buf: [256]u8 = undefined;
        const svc = std.fmt.bufPrint(&svc_buf, "{s}", .{m.service.slice()}) catch "";
        const mpath = std.fmt.bufPrint(&path_buf, "{s}", .{m.menu_path.slice()}) catch "";
        const is_show = isShowAction(e.label);
        var target_pid: i64 = 0;
        var hint_ft: Fixed(64) = .{};
        if (is_show) if (m.shell.tray.find(m.owner.slice(), m.item_path.slice())) |it| {
            target_pid = it.pid;
            hint_ft.set(hintOf(it));
        };
        const out_opt: ?*Output = if (m.bar) |b| b.output else m.shell.focusedOutput();
        m.close();
        const ts_ms: u32 = @truncate(@as(u64, @intCast(@max(1, loop_mod.realtimeS()))) * 1000);
        m.shell.bus.call(.{
            .destination = svc,
            .path = mpath,
            .interface = menu_iface,
            .member = "Event",
            .signature = "isvu",
            .args = &.{
                .{ .int = e.id },
                .{ .string = "clicked" },
                .{ .variant = .{ .signature = "i", .value = &zero } },
                .{ .uint = ts_ms },
            },
        }, m.shell, onEventDone) catch {};
        if (is_show and (target_pid > 0 or hint_ft.len > 0)) {
            m.focus_pid = target_pid;
            m.focus_hint.set(hint_ft.slice());
            m.focus_output = out_opt;
            m.focus_timer.after(180);
        }
    }

    fn isAppActive(m: *TrayMenu, pid: i64, hint: []const u8) bool {
        const sh = m.shell;
        if (sh.comp.available) sh.comp.call(.refresh, .{});
        for (sh.comp.snapshot.clients) |cl| {
            if (!clientMatches(cl, pid, hint)) continue;
            if (cl.minimized()) continue;
            if (std.mem.eql(u8, cl.address, sh.comp.snapshot.active)) return true;
        }
        return false;
    }

    fn restoreOrFocus(m: *TrayMenu, pid: i64, hint: []const u8, out_opt: ?*Output) bool {
        const sh = m.shell;
        if (sh.comp.available) sh.comp.call(.refresh, .{});
        for (sh.comp.snapshot.clients) |cl| {
            if (!clientMatches(cl, pid, hint)) continue;
            if (cl.minimized()) {
                if (out_opt orelse sh.focusedOutput()) |o| {
                    sh.restoreWindow(cl.address, o);
                } else {
                    sh.comp.call(.setMinimized, .{ cl.address, false, 1 });
                }
            } else {
                sh.comp.call(.focusWindow, .{cl.address});
            }
            return true;
        }
        return false;
    }
};

const zero: dbus.Value = .{ .int = 0 };

fn onEventDone(_: *anyopaque, _: *dbus.Bus, _: *const dbus.Message) void {}

fn onFocusTimer(context: *anyopaque) void {
    const m = menuOf(context);
    if (m.focus_pid <= 0 and m.focus_hint.len == 0) return;
    _ = m.restoreOrFocus(m.focus_pid, m.focus_hint.slice(), m.focus_output);
    m.focus_pid = 0;
    m.focus_hint.len = 0;
    m.focus_output = null;
}

fn hintOf(it: *const Item) []const u8 {
    if (it.title.len > 0) return it.title;
    if (it.id.len > 0 and !std.mem.startsWith(u8, it.id, "chrome_status_icon")) return it.id;
    return it.commSlice();
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0 or needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i..][0..needle.len], needle)) return true;
    }
    return false;
}

fn clientMatches(cl: anytype, pid: i64, hint: []const u8) bool {
    const pid_ok = pid > 0 and
        (cl.pid == pid or isChildPid(cl.pid, pid) or isChildPid(pid, cl.pid));
    const hint_ok = hint.len > 0 and (containsIgnoreCase(cl.class, hint) or
        containsIgnoreCase(cl.initialClass, hint) or containsIgnoreCase(cl.title, hint));
    return pid_ok or hint_ok;
}

fn isShowAction(label: []const u8) bool {
    if (std.mem.indexOf(u8, label, "退出") != null or // i18n: data
        std.mem.indexOf(u8, label, "关于") != null or // i18n: data
        containsIgnoreCase(label, "quit") or
        containsIgnoreCase(label, "exit") or
        containsIgnoreCase(label, "about")) return false;
    return std.mem.indexOf(u8, label, "显示") != null or // i18n: data
        std.mem.indexOf(u8, label, "打开") != null or // i18n: data
        std.mem.indexOf(u8, label, "主面板") != null or // i18n: data
        std.mem.indexOf(u8, label, "恢复") != null or // i18n: data
        containsIgnoreCase(label, "show") or
        containsIgnoreCase(label, "open") or
        containsIgnoreCase(label, "restore");
}

fn parentPidOf(pid: i64) i64 {
    if (pid <= 1) return 0;
    var pbuf: [64]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/stat", .{pid}, 0) catch return 0;
    var buf: [256]u8 = undefined;
    const text = files.readStack(p, &buf) orelse return 0;
    const rparen = std.mem.lastIndexOfScalar(u8, text, ')') orelse return 0;
    if (rparen + 2 >= text.len) return 0;
    var it = std.mem.tokenizeScalar(u8, text[rparen + 2 ..], ' ');
    _ = it.next();
    return std.fmt.parseInt(i64, it.next() orelse return 0, 10) catch 0;
}

fn isChildPid(pid: i64, ancestor: i64) bool {
    if (pid <= 1 or ancestor <= 1) return false;
    var cur = pid;
    var depth: usize = 0;
    while (depth < 4 and cur > 1) : (depth += 1) {
        cur = parentPidOf(cur);
        if (cur == ancestor) return true;
    }
    return false;
}

fn onAboutToShow(context: *anyopaque, _: *dbus.Bus, _: *const dbus.Message) void {
    menuOf(context).requestLayout();
}

fn menuOf(context: *anyopaque) *TrayMenu {
    return @ptrCast(@alignCast(context));
}

fn animateOpen(s: *Surface) void {
    s.animateAfterBuild(tag_root, .{ .property = .translation, .from = .{ 0, -10 },
        .to = .{ 0, 0 }, .duration_ms = 180, .curve = theme.snappy });
    s.animateAfterBuild(tag_root, .{ .property = .opacity, .from = .{ 0, 0 },
        .to = .{ 1, 1 }, .duration_ms = 120, .curve = theme.out });
}

fn onTimer(context: *anyopaque) void {
    const m = menuOf(context);
    if (!m.closing) return;
    m.grab.release();
    if (m.surface) |s| s.destroy();
    m.surface = null;
    m.closing = false;
    m.entries = &.{};
    _ = m.arena.reset(.free_all);
}

fn onActivated(context: *anyopaque, _: *dbus.Bus, reply: *const dbus.Message) void {
    const m = menuOf(context);
    if (reply.kind != .err) return;
    const bar = m.act_bar orelse return;
    const it = m.shell.tray.find(m.act_owner.slice(), m.act_path.slice()) orelse return;
    if (it.menu.len > 0) m.open(it, bar, .{ m.act_x, m.act_y }) else {
        const pt = traybar.screenPoint(bar, m.act_x, @floatFromInt(theme.bar_height));
        m.shell.tray.contextMenu(it, pt[0], pt[1]);
    }
}

fn onMenuSignal(context: *anyopaque, _: *dbus.Bus, sig: *const dbus.Message) void {
    const m = menuOf(context);
    if (!m.isOpen()) return;
    const from_item = m.owner.eqlStr(sig.sender) or m.service.eqlStr(sig.sender);
    if (!from_item or !m.menu_path.eqlStr(sig.path)) return;
    const eql = std.mem.eql;
    if (eql(u8, sig.member, "LayoutUpdated") or eql(u8, sig.member, "ItemsPropertiesUpdated")) {
        m.fetch();
    }
}

fn onLayout(context: *anyopaque, _: *dbus.Bus, reply: *const dbus.Message) void {
    const m = menuOf(context);
    if (reply.kind != .ret) {
        std.debug.print(
            "calico-shell: tray menu: GetLayout failed: {s} {s}\n",
            .{ reply.error_name, reply.errorText() },
        );
        if (m.depth == 0) {
            if (m.shell.tray.find(m.owner.slice(), m.item_path.slice())) |it| {
                const pt: [2]i32 = if (m.bar) |bar| traybar.screenPoint(bar, m.anchor_x, @floatFromInt(theme.bar_height)) else .{ @intFromFloat(m.anchor_x), @intCast(theme.bar_height) };
                m.shell.tray.contextMenu(it, pt[0], pt[1]);
            }
            m.close();
        }
        return;
    }
    _ = m.arena.reset(.{ .retain_with_limit = 4 << 10 });
    const a = m.arena.allocator();
    var list: std.ArrayList(Entry) = .empty;
    // (u revision, (ia{sv}av) layout): the rows are the children.
    const root = reply.arg(1).items();
    if (root.len >= 3) for (root[2].items()) |child| {
        if (list.items.len == max_rows) break;
        const f = child.items();
        if (f.len < 2) continue;
        const props = f[1];
        const visible = if (props.get("visible")) |v| v.flag() orelse true else true;
        if (!visible) continue;
        const kind = if (props.get("type")) |v| v.str() orelse "" else "";
        const toggle_type = if (props.get("toggle-type")) |v| v.str() orelse "" else "";
        const display = if (props.get("children-display")) |v| v.str() orelse "" else "";
        const has_children = f.len >= 3 and f[2].items().len > 0;
        list.append(a, .{
            .id = @intCast(std.math.clamp(f[0].number() orelse 0, std.math.minInt(i32), std.math.maxInt(i32))),
            .label = mnemonicless(a, if (props.get("label")) |v| v.str() orelse "" else ""),
            .enabled = if (props.get("enabled")) |v| v.flag() orelse true else true,
            .separator = std.mem.eql(u8, kind, "separator"),
            .toggle = if (std.mem.eql(u8, toggle_type, "checkmark")) .check else if (std.mem.eql(u8, toggle_type, "radio")) .radio else .none,
            .on = if (props.get("toggle-state")) |v| (v.number() orelse 0) == 1 else false,
            .submenu = std.mem.eql(u8, display, "submenu") or has_children,
        }) catch break;
    };
    // No separators at the ends or twice in a row.
    var rows: std.ArrayList(Entry) = .empty;
    for (list.items) |e| {
        if (e.separator and (rows.items.len == 0 or rows.items[rows.items.len - 1].separator)) continue;
        rows.append(a, e) catch break;
    }
    while (rows.items.len > 0 and rows.items[rows.items.len - 1].separator) _ = rows.pop();
    m.entries = rows.items;
    m.show();
}

/// The label without the mnemonic marks ("_File" -> "File", "__" -> "_").
fn mnemonicless(a: std.mem.Allocator, s: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, s, '_') == null) return a.dupe(u8, s) catch "";
    var out = a.alloc(u8, s.len) catch return "";
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '_') {
            if (i + 1 < s.len and s[i + 1] == '_') {
                out[n] = '_';
                n += 1;
                i += 1;
            }
            continue;
        }
        out[n] = s[i];
        n += 1;
    }
    return out[0..n];
}

fn build(context: *anyopaque, ui: *Ui) void {
    const m = menuOf(context);
    const sm = theme.shadow_margin;
    const r: Rect = .{ .x = sm, .y = sm, .w = m.size[0], .h = m.size[1] };
    ui.push(tag_root, .{});
    ui.glass(r, .l2, theme.r_m);
    ui.push(0, .{ .clip = .{ .rect = r, .radius = theme.r_m } });
    var y = r.y + pad;
    const x = r.x + pad;
    const w = r.w - 2 * pad;
    if (m.depth > 0) {
        const level = &m.stack[m.depth - 1];
        const rr: Rect = .{ .x = x, .y = y, .w = w, .h = row_h };
        _ = ui.button(0x1ff, rr, theme.r_s);
        ui.icon(.{ .x = rr.x + 8, .y = rr.y + 8, .w = 14, .h = 14 }, .chevron_left, theme.text_secondary);
        ui.fitted(.{ .x = rr.x + 30, .y = rr.y, .w = rr.w - 38, .h = rr.h }, level.label[0..level.len], theme.body, theme.text_primary, .medium, .start);
        y += row_h;
        ui.separator(.{ .x = x + 4, .y = y + 4, .w = w - 8, .h = 1 });
        y += sep_h;
    }
    if (m.entries.len == 0) {
        ui.label(
            .{ .x = x, .y = y, .w = w, .h = row_h },
            i18n.t("surfaces.traymenu.empty"),
            theme.body,
            theme.text_tertiary,
            .regular,
            .center,
        );
    }
    const vp: Rect = .{ .x = x, .y = y, .w = w, .h = @max(0, r.y + r.h - pad - y) };
    ui.push(0, .{ .clip = .{ .rect = vp, .radius = 0 } });
    var ry = vp.y - m.scroll_y;
    for (m.entries, 0..) |e, i| {
        const eh = if (e.separator) sep_h else row_h;
        if (ry + eh < vp.y) {
            ry += eh;
            continue;
        }
        if (ry > vp.y + vp.h) break;
        if (e.separator) {
            ui.separator(.{ .x = x + 4, .y = ry + 4, .w = w - 8, .h = 1 });
            ry += sep_h;
            continue;
        }
        const rr: Rect = .{ .x = x, .y = ry, .w = w, .h = row_h };
        if (e.enabled) _ = ui.button(0x100 + @as(u32, @intCast(i)), rr, theme.r_s);
        const color = if (e.enabled) theme.text_primary else theme.text_tertiary;
        switch (e.toggle) {
            .check => if (e.on) {
                ui.icon(.{ .x = rr.x + 8, .y = rr.y + 8, .w = 14, .h = 14 }, .check, theme.accent);
            },
            .radio => {
                const dot: Rect = .{ .x = rr.x + 10, .y = rr.y + 10, .w = 10, .h = 10 };
                const fill = if (e.on) theme.accent else theme.clear;
                const edge = if (e.on) theme.accent else theme.text_tertiary;
                ui.boxEdge(0, dot, 5, fill, edge);
            },
            .none => {},
        }
        const lr: Rect = .{ .x = rr.x + 30, .y = rr.y, .w = rr.w - 56, .h = rr.h };
        ui.fitted(lr, e.label, theme.body, color, .regular, .start);
        if (e.submenu) {
            const sr: Rect = .{ .x = rr.x + rr.w - 22, .y = rr.y + 8, .w = 14, .h = 14 };
            ui.icon(sr, .chevron_right, theme.text_secondary);
        }
        ry += row_h;
    }
    if (m.content_h > vp.h + 0.5) ui.scrollbar(vp, m.content_h, m.scroll_y);
    ui.pop();
    ui.pop();
    ui.pop();
}

fn event(context: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const m = menuOf(context);
    if (m.closing) return;
    switch (ev) {
        .key => |k| if (k.sym == 0xff1b) {
            if (m.depth > 0) {
                m.depth -= 1;
                m.scroll_y = 0;
                m.fetch();
            } else m.close();
        },
        .scroll => |sc| {
            const view_h = @max(0, m.size[1] - 2 * pad - m.headerHeight());
            const max_sc = @max(0, m.content_h - view_h);
            if (max_sc > 0) {
                m.scroll_y = std.math.clamp(m.scroll_y + sc.dy * 24, 0, max_sc);
                s.invalidate();
            }
        },
        .release => |rel| {
            if (rel.id == 0x1ff and m.depth > 0) {
                m.depth -= 1;
                m.scroll_y = 0;
                m.fetch();
            } else if (rel.id >= 0x100 and rel.id < 0x100 + max_rows) m.click(rel.id - 0x100);
            s.invalidate();
        },
        .closed => {
            m.grab.release();
            if (m.surface) |sf| sf.destroy();
            m.surface = null;
            m.closing = false;
        },
        else => {},
    }
}

fn cleared(ctx: *anyopaque) void {
    menuOf(ctx).close();
}

test "mnemonic marks are removed" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("File", mnemonicless(arena.allocator(), "_File"));
    try std.testing.expectEqualStrings("a_b", mnemonicless(arena.allocator(), "a__b"));
}
