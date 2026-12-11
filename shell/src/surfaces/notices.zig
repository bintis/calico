// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Notification toasts (design 2.4, 5.10): at the top right of the focused
//! output, under the bar, at most 4. A new toast slides in from the right;
//! the others move to their new place with a spring. Click: default action;
//! the close button dismisses. The surface is destroyed 2 s after the last
//! toast ends.
const std = @import("std");
const theme = @import("../theme.zig");
const loop = @import("../core/loop.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const bar_dock = @import("bar_dock.zig");
const pages = @import("pages.zig");
const comp_mod = @import("../compositor/api.zig");
const apps_mod = @import("../services/apps.zig");
const capture_mod = @import("../services/capture.zig");
const notes_mod = @import("../services/notes.zig");
const Shell = @import("../shell.zig").Shell;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

const w: f32 = 380;
/// The tallest card (with action buttons).
const card_h: f32 = 108;
const gap: f32 = 8;
const max_shown = 4;

const Shown = struct { id: u32, y: f32 };

pub const Notices = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    expire_timer: timer_mod.Timer = .{},
    drop_timer: timer_mod.Timer = .{},
    shown: [max_shown]Shown = undefined,
    shown_n: usize = 0,
    rows: usize = 0,

    pub fn init(n: *Notices, shell: *Shell) !void {
        n.* = .{ .shell = shell };
        try n.expire_timer.init(&shell.loop, n, onExpire);
        try n.drop_timer.init(&shell.loop, n, onDrop);
    }

    pub fn deinit(n: *Notices) void {
        if (n.surface) |s| s.destroy();
        n.expire_timer.deinit(&n.shell.loop);
        n.drop_timer.deinit(&n.shell.loop);
    }

    /// The store changed: show, move or hide toasts.
    pub fn update(n: *Notices) void {
        const notes = &n.shell.notes;
        const next = notes.expire(loop.nowNs());
        if (next != 0) n.expire_timer.after((next - loop.nowNs()) / std.time.ns_per_ms + 1);
        const count = @min(notes.toasts(), max_shown);
        if (count == 0) {
            if (n.surface) |s| {
                s.setInput(&.{});
                s.invalidate();
                n.drop_timer.after(2000);
            }
            n.rows = 0;
            return;
        }
        n.drop_timer.cancel();
        const m = theme.shadow_margin;
        const height: f32 = @as(f32, @floatFromInt(max_shown)) * (card_h + gap) + 2 * m;
        if (n.surface == null) {
            const output = n.shell.focusedOutput() orelse return;
            const bar_cfg = n.shell.config.current.bar;
            const bar_h: f32 = @floatFromInt(bar_dock.thickness(n.shell));
        const bar_edge = bar_dock.edge(n.shell);
            const top_off: f32 = if (bar_cfg.enabled and bar_edge == .top)
                bar_h + 8
            else
                12;
            const right_off: f32 = if (bar_cfg.enabled and bar_edge == .right)
                bar_h + 8
            else
                12;
            n.surface = Surface.create(n.shell, output, .{
                .namespace = theme.notice_namespace,
                .layer = .overlay,
                .anchor = surface_mod.anchor_top | surface_mod.anchor_right,
                .width = @intFromFloat(w + 2 * m),
                .height = @intFromFloat(height),
                .exclusive = -1,
                .margin = .{ @intFromFloat(top_off - m), @intFromFloat(right_off - m), 0, 0 },
            }, .{ .context = n, .build = build, .event = event }) catch null;
        }
        const s = n.surface orelse return;
        n.rows = count;
        var used: f32 = 0;
        var shown: usize = 0;
        for (notes.items.items) |*note| {
            if (note.toast_until_ns == 0) continue;
            if (shown == max_shown) break;
            used += pages.noteHeight(note) + gap;
            shown += 1;
        }
        s.setInput(&.{.{ .x = m, .y = m, .w = w, .h = used }});
        s.invalidate();
    }
};

fn noticesOf(context: *anyopaque) *Notices {
    return @ptrCast(@alignCast(context));
}

fn onExpire(context: *anyopaque) void {
    const n = noticesOf(context);
    n.update();
}

fn onDrop(context: *anyopaque) void {
    const n = noticesOf(context);
    if (n.rows != 0) return;
    if (n.surface) |s| s.destroy();
    n.surface = null;
    n.shown_n = 0;
}

fn build(context: *anyopaque, ui: *Ui) void {
    const n = noticesOf(context);
    const m = theme.shadow_margin;
    const s = n.surface.?;
    var next: [max_shown]Shown = undefined;
    var next_n: usize = 0;
    var y: f32 = m;
    for (n.shell.notes.items.items) |*note| {
        if (note.toast_until_ns == 0) continue;
        const card = pages.noteHeight(note);
        if (next_n == max_shown) break;
        const t = ui_mod.tag("notice", note.id);
        var old_y: ?f32 = null;
        for (n.shown[0..n.shown_n]) |sh| if (sh.id == note.id) {
            old_y = sh.y;
        };
        if (old_y) |oy| {
            if (oy != y) s.animateAfterBuild(t, .{
                .property = .translation, .from = .{ 0, oy - y }, .to = .{ 0, 0 },
                .duration_ms = ui_mod.motion.duration_ms, .curve = theme.smooth,
            });
        } else {
            ui_mod.motion.slideIn(s, t, 28, 0);
        }
        const r: Rect = .{ .x = m, .y = y, .w = w, .h = card };
        ui.push(t, .{ .exit = .{
            .property = .opacity,
            .to = .{ 0, 0 },
            .duration_ms = ui_mod.motion.duration_ms,
            .curve = theme.in,
        } });
        ui.glass(r, .l2, theme.r_l);
        const k: u32 = @intCast(next_n);
        pages.noteCard(ui, n.shell, r, note, 0x100 + k, 0x200 + k, 0x300 + k * 8);
        ui.pop();
        next[next_n] = .{ .id = note.id, .y = y };
        next_n += 1;
        y += card + gap;
    }
    n.shown = next;
    n.shown_n = next_n;
}

/// The user clicked notification `id` (a toast or the notification center).
/// The default action goes to the sender, and the window of the application
/// that sent it gets the focus. A minimized window comes back. With no
/// window and no default action, the application starts.
pub fn open(sh: *Shell, id: u32) void {
    const at = sh.notes.find(id) orelse return;
    const note = &sh.notes.items.items[at];
    const app = appOf(sh, note);
    const win = windowOf(sh, app, note);
    const offered = note.hasAction("default");
    if (offered) sh.notes.invoke(id, "default") else sh.notes.endToast(id);
    if (win) |found| {
        if (found.minimized) {
            if (sh.focusedOutput()) |o| sh.restoreWindow(found.address.slice(), o);
        } else sh.comp.call(.focusWindow, .{found.address.slice()});
    } else if (!offered) if (app) |a| sh.apps.launch(a.*);
}

/// The application of a notification: its desktop entry, else its name.
fn appOf(sh: *Shell, note: *const notes_mod.Note) ?*const apps_mod.App {
    if (note.desktop_entry.len > 0) {
        var buf: [160]u8 = undefined;
        if (std.fmt.bufPrint(&buf, "{s}.desktop", .{note.desktop_entry})) |file| {
            if (sh.apps.byId(file)) |a| return a;
        } else |_| {}
        if (sh.apps.forClass(note.desktop_entry)) |a| return a;
    }
    return sh.apps.forClass(note.app);
}

/// The address is a copy: a restore reads the compositor again.
const Window = struct { address: capture_mod.Address, minimized: bool };

/// The window that had the focus last of the application of a notification.
fn windowOf(sh: *Shell, app: ?*const apps_mod.App, note: *const notes_mod.Note) ?Window {
    var best: ?comp_mod.Client = null;
    for (sh.comp.snapshot.clients) |cl| {
        const class = if (cl.class.len > 0) cl.class else cl.initialClass;
        if (class.len == 0 or !cl.mapped) continue;
        const same = if (app) |a| sh.apps.forClass(class) == a else false;
        if (!same and !std.ascii.eqlIgnoreCase(class, note.desktop_entry) and
            !std.ascii.eqlIgnoreCase(class, note.app)) continue;
        if (best == null or cl.focusHistoryID < best.?.focusHistoryID) best = cl;
    }
    const cl = best orelse return null;
    return .{ .address = .from(cl.address), .minimized = cl.minimized() };
}

fn event(context: *anyopaque, _: *Surface, ev: surface_mod.Event) void {
    const n = noticesOf(context);
    switch (ev) {
        .release => |r| {
            const notes = &n.shell.notes;
            if (r.id & 0xf00 == 0x300) {
                const i = (r.id & 0xff) / 8;
                if (i >= n.shown_n) return;
                const id = n.shown[i].id;
                const at = notes.find(id) orelse return;
                const k = (r.id & 0xff) % 8;
                const actions = notes.items.items[at].actions;
                if (k < actions.len) notes.invoke(id, actions[k].key);
                n.update();
                return;
            }
            const i = r.id & 0xff;
            if (i >= n.shown_n) return;
            const id = n.shown[i].id;
            if (r.id & 0xf00 == 0x100) {
                notes.remove(id, .dismissed);
            } else if (r.id & 0xf00 == 0x200) {
                open(n.shell, id);
            }
            n.update();
        },
        .closed => {
            n.expire_timer.cancel();
            n.drop_timer.cancel();
            if (n.surface) |s| s.destroy();
            n.surface = null;
        },
        else => {},
    }
}
