// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Click-through floating text tooltip showing which workspace(s) a hovered
//! running-application stack on the bar belongs to.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const memory = @import("../core/memory.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const comp_mod = @import("../compositor/api.zig");
const shell_mod = @import("../shell.zig");
const bar_mod = @import("bar.zig");
const bar_dock = @import("bar_dock.zig");
const ws_menu = @import("ws_menu.zig");

const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Bar = bar_mod.Bar;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

const buf_w: f32 = 340;
const pill_h: f32 = 26;
const pad_v: f32 = 10;
const buf_h: f32 = pill_h + 2 * pad_v;
const tag_root = ui_mod.tag("wshover.root", 0);

pub fn collectClassWorkspaces(
    snap: comp_mod.Snapshot,
    class: []const u8,
    out: *[16]i64,
) usize {
    var n: usize = 0;
    for (snap.clients) |cl| {
        if (!cl.mapped or cl.workspace.id <= 0) continue;
        if (cl.special()) continue;
        const cls = if (cl.class.len > 0) cl.class else cl.initialClass;
        if (!std.mem.eql(u8, cls, class)) continue;
        const ws = cl.workspace.id;
        var pos: usize = 0;
        while (pos < n and out[pos] < ws) : (pos += 1) {}
        if (pos < n and out[pos] == ws) continue;
        if (n >= out.len) continue;
        var k = n;
        while (k > pos) : (k -= 1) out[k] = out[k - 1];
        out[pos] = ws;
        n += 1;
    }
    return n;
}

pub fn formatTipLabel(buf: []u8, app_name: []const u8, ws_ids: []const i64) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    if (ws_ids.len == 0) {
        w.print("{s}", .{app_name}) catch {};
        return w.buffered();
    }
    if (app_name.len > 0) {
        i18n.write(&w, "surfaces.ws.tip_app", .{app_name}) catch {};
    } else {
        i18n.write(&w, "surfaces.ws.tip", .{}) catch {};
    }
    for (ws_ids, 0..) |ws, i| {
        if (i > 0) w.print(", ", .{}) catch break;
        w.print("{d}", .{ws}) catch break;
    }
    return w.buffered();
}

pub const WsHover = struct {
    shell: *Shell = undefined,
    surface: ?*Surface = null,
    output: ?*Output = null,
    bar: ?*Bar = null,
    closing: bool = false,
    app_class: config.FixedText(64) = .{},
    label: config.FixedText(160) = .{},
    anchor_x: f32 = 0,
    surf_left: f32 = 0,
    anchor_y: f32 = 0,
    /// The workspace of the window list. 0: the tip shows the workspaces of
    /// an application.
    ws_id: i64 = 0,
    ws_item: Rect = .{},
    /// Size of the surface: the tip, or the window list.
    size_w: f32 = buf_w,
    size_h: f32 = buf_h,
    hide_timer: timer_mod.Timer = .{},
    drop_timer: timer_mod.Timer = .{},

    pub fn init(wh: *WsHover, shell: *Shell) !void {
        wh.* = .{ .shell = shell };
        try wh.hide_timer.init(&shell.loop, wh, onHideTimer);
        try wh.drop_timer.init(&shell.loop, wh, onDropTimer);
    }

    pub fn deinit(wh: *WsHover) void {
        if (wh.surface) |s| s.destroy();
        wh.surface = null;
        wh.hide_timer.deinit(&wh.shell.loop);
        wh.drop_timer.deinit(&wh.shell.loop);
    }

    pub fn isOpen(wh: *const WsHover) bool {
        return wh.surface != null and !wh.closing;
    }

    pub fn forgetOutput(wh: *WsHover, out: *Output) void {
        if (wh.output != out) return;
        wh.destroyNow();
        wh.output = null;
        wh.bar = null;
    }

    fn refreshLabel(wh: *WsHover, class: []const u8) bool {
        var ws_ids: [16]i64 = undefined;
        const n = collectClassWorkspaces(wh.shell.comp.snapshot, class, &ws_ids);
        if (n == 0) return false;
        const app_name = if (wh.shell.apps.forClass(class)) |ap| ap.name else class;
        var tbuf: [160]u8 = undefined;
        wh.label.set(formatTipLabel(&tbuf, app_name, ws_ids[0..n]));
        return true;
    }

    pub fn onAppHover(wh: *WsHover, bar: *Bar, class: []const u8, app_rect: Rect) void {
        const sh = wh.shell;
        wh.hide_timer.cancel();
        if (wh.ws_id != 0) wh.destroyNow();
        if (class.len == 0 or app_rect.w <= 0) {
            wh.close();
            return;
        }
        if (sh.popup.openPage() != .none or sh.context_menu.isOpen() or sh.launcher.isOpen()) {
            wh.close();
            return;
        }
        if (!wh.refreshLabel(class)) {
            wh.close();
            return;
        }
        const was_open = wh.isOpen();
        const same_out = wh.output == bar.output;
        wh.app_class.set(class);
        wh.bar = bar;
        wh.output = bar.output;
        wh.anchor_x = app_rect.x + app_rect.w * 0.5;
        wh.anchor_y = app_rect.y + app_rect.h * 0.5;
        wh.closing = false;
        wh.drop_timer.cancel();

        const cfg = wh.surfaceConfig();
        if (same_out and wh.surface != null) {
            const s = wh.surface.?;
            s.setMargin(cfg.margin, false);
            s.setInput(&.{});
            s.invalidate();
            if (!was_open) wh.animateOpen(s);
        } else {
            if (wh.surface) |s| s.destroy();
            const v: surface_mod.View = .{ .context = wh, .build = build, .event = event };
            wh.surface = Surface.create(sh, bar.output, cfg, v) catch null;
            if (wh.surface) |s| {
                s.setInput(&.{});
                wh.animateOpen(s);
            }
        }
    }

    /// Shows the windows of the workspace ws_id next to its bar item.
    pub fn onWsHover(wh: *WsHover, bar: *Bar, ws_id: i64, item: Rect) void {
        const sh = wh.shell;
        wh.hide_timer.cancel();
        const busy = sh.popup.openPage() != .none or sh.context_menu.isOpen() or
            sh.launcher.isOpen();
        if (item.w <= 0 or busy) {
            wh.close();
            return;
        }
        const h = hudHeight(wsWindowCount(sh.comp.snapshot, ws_id));
        // A surface of a different size or output is made again.
        const keep = wh.isOpen() and wh.ws_id != 0 and wh.output == bar.output and wh.size_h == h;
        if (!keep) wh.destroyNow();
        wh.ws_id = ws_id;
        wh.ws_item = item;
        wh.size_w = hud_w;
        wh.size_h = h;
        wh.bar = bar;
        wh.output = bar.output;
        wh.anchor_x = item.x + item.w * 0.5;
        wh.anchor_y = item.y + item.h * 0.5;
        wh.closing = false;
        wh.drop_timer.cancel();
        const cfg = wh.surfaceConfig();
        if (wh.surface) |s| {
            s.setMargin(cfg.margin, false);
            s.invalidate();
            return;
        }
        const v: surface_mod.View = .{ .context = wh, .build = build, .event = event };
        wh.surface = Surface.create(sh, bar.output, cfg, v) catch null;
        if (wh.surface) |s| {
            s.setInput(&.{});
            wh.animateOpen(s);
        }
    }

    pub fn onBarLeave(wh: *WsHover) void {
        if (wh.isOpen() and !wh.hide_timer.armed) wh.hide_timer.after(60);
    }

    pub fn compChanged(wh: *WsHover) void {
        if (!wh.isOpen()) return;
        if (wh.ws_id != 0) {
            // The window list can have a different number of rows now.
            if (wh.bar) |b| wh.onWsHover(b, wh.ws_id, wh.ws_item);
            return;
        }
        const cls = wh.app_class.slice();
        if (!wh.refreshLabel(cls)) {
            wh.close();
            return;
        }
        if (wh.bar) |b| {
            for (b.apps[0..b.app_n], 0..) |a, i| {
                if (std.mem.eql(u8, a.class, cls) and b.app_rects[i].w > 0) {
                    wh.anchor_x = b.app_rects[i].x + b.app_rects[i].w * 0.5;
                    wh.anchor_y = b.app_rects[i].y + b.app_rects[i].h * 0.5;
                    if (wh.surface) |s| s.setMargin(wh.surfaceConfig().margin, false);
                    break;
                }
            }
        }
        if (wh.surface) |s| s.invalidate();
    }

    pub fn close(wh: *WsHover) void {
        wh.hide_timer.cancel();
        const s = wh.surface orelse return;
        if (wh.closing) return;
        wh.closing = true;
        if (!ui_mod.animOn()) {
            wh.destroyNow();
            return;
        }
        const dy = bar_mod.slideToBar(bar_dock.edge(wh.shell), 4);
        s.animate(tag_root, .{
            .property = .translation, .to = dy, .duration_ms = 80, .curve = theme.in,
        });
        s.animate(tag_root, .{
            .property = .opacity, .to = .{ 0, 0 }, .duration_ms = 80, .curve = theme.in,
        });
        s.setInput(&.{});
        wh.drop_timer.after(95);
    }

    fn destroyNow(wh: *WsHover) void {
        wh.hide_timer.cancel();
        wh.drop_timer.cancel();
        if (wh.surface) |s| s.destroy();
        wh.surface = null;
        wh.closing = false;
        wh.app_class.len = 0;
        wh.label.len = 0;
        wh.ws_id = 0;
        wh.size_w = buf_w;
        wh.size_h = buf_h;
        memory.trimHeap();
    }

    fn surfaceConfig(wh: *WsHover) surface_mod.Config {
        const out_w: f32 = if (wh.bar) |b|
            (if (b.surface.width > 0)
                @as(f32, @floatFromInt(b.surface.width))
            else
                b.output.logicalSize(wh.shell)[0])
        else
            1920;
        const max_left = @max(0, out_w - wh.size_w);
        const left = std.math.clamp(@round(wh.anchor_x - wh.size_w * 0.5), 0, max_left);
        wh.surf_left = left;
        const bottom = bar_dock.edge(wh.shell) == .bottom;
        const bh_u = if (wh.bar) |b| bar_dock.farSide(b) else theme.bar_height;
        const bh: f32 = @floatFromInt(bh_u);
        const edge_f = @round(bh + theme.popup_gap - pad_v);
        const edge_m: i32 = @max(0, @as(i32, @intFromFloat(edge_f)));
        const v_anc = if (bottom) surface_mod.anchor_bottom else surface_mod.anchor_top;
        if (wh.bar) |b| if (bar_mod.isVertical(bar_dock.edge(b.shell))) {
            // Vertical bar: the tip sits beside the bar, centered on the app.
            wh.surf_left = wh.anchor_x - wh.size_w * 0.5;
            const pl = bar_mod.placeNear(
                b,
                .{ wh.anchor_x, wh.anchor_y },
                .{ wh.size_w - 2 * pad_v, wh.size_h - 2 * pad_v },
                pad_v,
            );
            return .{
                .namespace = theme.popup_namespace,
                .layer = .top,
                .anchor = pl.anchor,
                .width = @intFromFloat(wh.size_w),
                .height = @intFromFloat(wh.size_h),
                .exclusive = -1,
                .margin = pl.margin,
                .keyboard = .none,
            };
        };
        return .{
            .namespace = theme.popup_namespace,
            .layer = .top,
            .anchor = v_anc | surface_mod.anchor_left,
            .width = @intFromFloat(wh.size_w),
            .height = @intFromFloat(wh.size_h),
            .exclusive = -1,
            .margin = .{
                if (bottom) 0 else edge_m, 0, if (bottom) edge_m else 0, @intFromFloat(left),
            },
            .keyboard = .none,
        };
    }

    fn animateOpen(wh: *WsHover, s: *Surface) void {
        const dy = bar_mod.slideToBar(bar_dock.edge(wh.shell), 6);
        s.animateAfterBuild(tag_root, .{
            .property = .translation, .from = dy, .to = .{ 0, 0 },
            .duration_ms = 110, .curve = theme.snappy,
        });
        s.animateAfterBuild(tag_root, .{
            .property = .opacity, .from = .{ 0.4, 0.4 }, .to = .{ 1, 1 },
            .duration_ms = 90, .curve = theme.out,
        });
    }
};

fn hoverOf(context: *anyopaque) *WsHover {
    return @ptrCast(@alignCast(context));
}

fn onHideTimer(context: *anyopaque) void {
    hoverOf(context).close();
}

fn onDropTimer(context: *anyopaque) void {
    hoverOf(context).destroyNow();
}

const hud_w: f32 = 300;
const hud_row: f32 = 26;
/// Largest number of rows below the title. The last row shows the count
/// of the other windows when the workspace has more windows.
const hud_rows: usize = 6;

fn onWorkspace(cl: comp_mod.Client, id: i64) bool {
    return cl.mapped and cl.workspace.id == id;
}

pub fn wsWindowCount(snap: comp_mod.Snapshot, id: i64) usize {
    var n: usize = 0;
    for (snap.clients) |cl| {
        if (onWorkspace(cl, id)) n += 1;
    }
    return n;
}

/// Height of the window list surface for a workspace with n windows.
pub fn hudHeight(n: usize) f32 {
    const rows: f32 = @floatFromInt(std.math.clamp(n, 1, hud_rows));
    return 2 * pad_v + 6 + 24 + 2 + rows * hud_row + 6;
}

/// The window list of a workspace: its name, then one row for each
/// window with the application icon and the window title.
fn buildWs(wh: *WsHover, ui: *Ui) void {
    const sh = wh.shell;
    const snap = sh.comp.snapshot;
    ui.push(tag_root, .{});
    defer ui.pop();

    const cw = hud_w - 2 * pad_v;
    const card: Rect = .{ .x = pad_v, .y = pad_v, .w = cw, .h = wh.size_h - 2 * pad_v };
    var fill = theme.glass_l3;
    fill[3] = @max(fill[3], 0.78);
    ui.blur(card, theme.r_m);
    ui.shadow(card, theme.r_m, theme.rgb(0, 0.20), 8, 2);
    ui.boxEdge(0, card, theme.r_m, fill, theme.outline);

    const n = wsWindowCount(snap, wh.ws_id);
    const ws_name = ws_menu.nameOf(sh, wh.ws_id);
    const title = if (ws_name.len > 0) ws_name else i18n.fmt(ui, "surfaces.ws.name", .{wh.ws_id});
    const head: Rect = .{ .x = card.x + 12, .y = card.y + 6, .w = card.w - 24, .h = 24 };
    ui.fitted(head, title, theme.footnote, theme.text_primary, .bold, .start);
    var y = head.y + head.h + 2;
    if (n == 0) {
        const er: Rect = .{ .x = head.x, .y = y, .w = head.w, .h = hud_row };
        const et = i18n.t("surfaces.ws.empty");
        ui.fitted(er, et, theme.footnote, theme.text_tertiary, .regular, .start);
        return;
    }
    ui.label(head, ui.fmt("{d}", .{n}), theme.caption, theme.text_tertiary, .medium, .end);
    const shown = if (n > hud_rows) hud_rows - 1 else n;
    var i: usize = 0;
    for (snap.clients) |cl| {
        if (!onWorkspace(cl, wh.ws_id)) continue;
        if (i == shown) break;
        i += 1;
        const class = if (cl.class.len > 0) cl.class else cl.initialClass;
        const app = sh.apps.forClass(class);
        const app_name = if (app) |a| a.name else class;
        const ir: Rect = .{ .x = head.x, .y = y + 4, .w = 18, .h = 18 };
        sh.icons.draw(ui, if (app) |a| a.icon else class, ir, app_name);
        const tr: Rect = .{ .x = head.x + 26, .y = y, .w = head.w - 26, .h = hud_row };
        const text = if (cl.title.len > 0) cl.title else app_name;
        ui.fitted(tr, text, theme.footnote, theme.text_secondary, .regular, .start);
        y += hud_row;
    }
    if (n > shown) {
        const mr: Rect = .{ .x = head.x + 26, .y = y, .w = head.w - 26, .h = hud_row };
        const mt = i18n.fmt(ui, "surfaces.ws.more", .{n - shown});
        ui.fitted(mr, mt, theme.caption, theme.text_tertiary, .regular, .start);
    }
}

fn build(context: *anyopaque, ui: *Ui) void {
    const wh = hoverOf(context);
    if (wh.ws_id != 0) return buildWs(wh, ui);
    const txt = wh.label.slice();
    if (txt.len == 0) return;
    ui.push(tag_root, .{});
    defer ui.pop();

    const tw = @ceil(ui.textWidth(txt, theme.footnote, .medium));
    const pw = std.math.clamp(tw + 20, 56, buf_w - 16);
    const local_cx = wh.anchor_x - wh.surf_left;
    const tx = std.math.clamp(@round(local_cx - pw * 0.5), 8, buf_w - pw - 8);
    const tip: Rect = .{ .x = tx, .y = pad_v, .w = pw, .h = pill_h };
    const tr = theme.controlRadius(tip.h);
    var fill = theme.glass_l3;
    fill[3] = @max(fill[3], 0.78);
    ui.blur(tip, tr);
    ui.shadow(tip, tr, theme.rgb(0, 0.20), 8, 2);
    ui.boxEdge(0, tip, tr, fill, theme.outline);
    ui.fitted(
        ui_mod.insetXY(tip, 10, 0),
        txt,
        theme.footnote,
        theme.text_primary,
        .medium,
        .center,
    );
}

fn event(context: *anyopaque, _: *Surface, ev: surface_mod.Event) void {
    if (ev == .closed) hoverOf(context).destroyNow();
}

test "formatTipLabel formats single and stacked multi-workspace labels" {
    const saved = i18n.lang;
    defer i18n.lang = saved;
    i18n.lang = .zh;
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("QQ · 工作区 2", formatTipLabel(&buf, "QQ", &.{2}));
    try std.testing.expectEqualStrings(
        "Ghostty · 工作区 1, 3",
        formatTipLabel(&buf, "Ghostty", &.{ 1, 3 }),
    );
    try std.testing.expectEqualStrings("工作区 4", formatTipLabel(&buf, "", &.{4}));
}

test "collectClassWorkspaces deduplicates, sorts, and ignores special or unmapped clients" {
    var clients = [_]comp_mod.Client{
        .{ .class = "ghostty", .mapped = true, .workspace = .{ .id = 3, .name = "3" } },
        .{ .class = "ghostty", .mapped = true, .workspace = .{ .id = 1, .name = "1" } },
        .{ .class = "ghostty", .mapped = true, .workspace = .{ .id = 3, .name = "3" } },
        .{ .class = "ghostty", .mapped = false, .workspace = .{ .id = 2, .name = "2" } },
        .{
            .class = "ghostty",
            .mapped = true,
            .workspace = .{ .id = -99, .name = "special:minimized" },
        },
        .{ .class = "QQ", .mapped = true, .workspace = .{ .id = 2, .name = "2" } },
    };
    const snap: comp_mod.Snapshot = .{ .clients = &clients };
    var out: [16]i64 = undefined;
    const n = collectClassWorkspaces(snap, "ghostty", &out);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqual(@as(i64, 1), out[0]);
    try std.testing.expectEqual(@as(i64, 3), out[1]);
}
