// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The tray items of the bar (left of the tiling, volume and network
//! items): one icon per visible StatusNotifierItem. Left click: opens the
//! dbusmenu when the item exports one, else Activate; middle click:
//! SecondaryActivate; right click: dbusmenu or ContextMenu; scroll: Scroll.
const std = @import("std");
const theme = @import("../theme.zig");
const files = @import("../core/files.zig");
const images = @import("../core/images.zig");
const ui_mod = @import("../ui/ui.zig");
const surface_mod = @import("../core/surface.zig");
const appicons = @import("../services/appicons.zig");
const tray_mod = @import("../services/tray.zig");
const Bar = @import("bar.zig").Bar;
const bar_dock = @import("bar_dock.zig");
const Shell = @import("../shell.zig").Shell;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Item = tray_mod.Item;

pub const id_base: u32 = 0x300;
const item_w: f32 = 28;
const icon_px: f32 = 16;

fn isTray(id: u32) bool {
    return id >= id_base and id < id_base + tray_mod.max_items;
}

/// Measure the logical width of all visible tray items (including trailing gap).
pub fn measure(b: *const Bar) f32 {
    var count: usize = 0;
    for (b.shell.tray.items.items) |it| {
        if (it.known and it.status != .passive) count += 1;
    }
    if (count == 0) return 0;
    return @as(f32, @floatFromInt(count)) * (item_w + 2) + 4;
}

/// Tight width of visible tray items with no trailing gap (for capsule islands).
pub fn measureTight(b: *const Bar) f32 {
    var count: usize = 0;
    for (b.shell.tray.items.items) |it| {
        if (it.known and it.status != .passive) count += 1;
    }
    if (count == 0) return 0;
    return @as(f32, @floatFromInt(count)) * item_w + @as(f32, @floatFromInt(count - 1)) * 2;
}

/// Draw visible tray items tightly left to right starting at `start_x`.
pub fn drawTight(ui: *Ui, b: *Bar, start_x: f32) f32 {
    const sh = b.shell;
    const items = sh.tray.items.items;
    var x = start_x;
    var count: usize = 0;
    for (items, 0..) |it, i| {
        if (!it.known or it.status == .passive) continue;
        if (count > 0) x += 2;
        const r: Rect = .{
            .x = x, .y = (ui.height - theme.item_height) / 2,
            .w = item_w, .h = theme.item_height,
        };
        const rad = theme.controlRadius(r.h);
        if (sh.traymenu.isOpenFor(it)) ui.box(0, r, rad, theme.hover);
        _ = ui.button(id_base + @as(u32, @intCast(i)), r, rad);
        icon(ui, b, i, it, ui_mod.centered(r, icon_px, icon_px));
        if (it.status == .attention) {
            ui.box(0, .{ .x = r.x + r.w - 7, .y = r.y + 3, .w = 5, .h = 5 }, 2.5, theme.warning);
        }
        x += item_w;
        count += 1;
    }
    return x - start_x;
}

/// Draw the items left to right from x (x moves right).
pub fn drawLeft(ui: *Ui, b: *Bar, x: *f32) void {
    const sh = b.shell;
    const items = sh.tray.items.items;
    var any = false;
    for (items, 0..) |it, i| {
        if (!it.known or it.status == .passive) continue;
        any = true;
        const r: Rect = .{ .x = x.*, .y = (ui.height - theme.item_height) / 2, .w = item_w, .h = theme.item_height };
        if (sh.traymenu.isOpenFor(it)) ui.box(0, r, theme.r_s, theme.hover);
        _ = ui.button(id_base + @as(u32, @intCast(i)), r, theme.r_s);
        icon(ui, b, i, it, ui_mod.centered(r, icon_px, icon_px));
        if (it.status == .attention) ui.box(0, .{ .x = r.x + r.w - 7, .y = r.y + 3, .w = 5, .h = 5 }, 2.5, theme.warning);
        x.* += item_w + 2;
    }
    if (any) x.* += 4;
}

/// Number of tray items the bar shows.
pub fn visibleCount(sh: anytype) usize {
    var n: usize = 0;
    for (sh.tray.items.items) |it| {
        if (it.known and it.status != .passive) n += 1;
    }
    return n;
}

/// Draw the items top to bottom from y (y moves down). Used by the vertical bar.
pub fn drawDown(ui: *Ui, b: *Bar, x: f32, y: *f32) void {
    const sh = b.shell;
    for (sh.tray.items.items, 0..) |it, i| {
        if (!it.known or it.status == .passive) continue;
        const r: Rect = .{ .x = x, .y = y.*, .w = item_w, .h = theme.item_height };
        if (sh.traymenu.isOpenFor(it)) ui.box(0, r, theme.r_s, theme.hover);
        _ = ui.button(id_base + @as(u32, @intCast(i)), r, theme.r_s);
        icon(ui, b, i, it, ui_mod.centered(r, icon_px, icon_px));
        const att: Rect = .{ .x = r.x + r.w - 7, .y = r.y + 3, .w = 5, .h = 5 };
        if (it.status == .attention) ui.box(0, att, 2.5, theme.warning);
        y.* += theme.item_height + 2;
    }
}

/// Draw the items right to left from rx (rx moves left).
pub fn draw(ui: *Ui, b: *Bar, rx: *f32) void {
    const sh = b.shell;
    const items = sh.tray.items.items;
    var any = false;
    var i = items.len;
    while (i > 0) {
        i -= 1;
        const it = items[i];
        if (!it.known or it.status == .passive) continue;
        any = true;
        rx.* -= item_w;
        const r: Rect = .{ .x = rx.*, .y = (ui.height - theme.item_height) / 2, .w = item_w, .h = theme.item_height };
        if (sh.traymenu.isOpenFor(it)) ui.box(0, r, theme.r_s, theme.hover);
        _ = ui.button(id_base + @as(u32, @intCast(i)), r, theme.r_s);
        icon(ui, b, i, it, ui_mod.centered(r, icon_px, icon_px));
        if (it.status == .attention) ui.box(0, .{ .x = r.x + r.w - 7, .y = r.y + 3, .w = 5, .h = 5 }, 2.5, theme.warning);
        rx.* -= 2;
    }
    if (any) rx.* -= theme.item_gap + 4;
}

fn uploadTrayImg(ui: *Ui, gpa: std.mem.Allocator, key: []const u8, img: images.Image) void {
    if (images.needsTrayRecolor(img, theme.is_light)) {
        if (images.recolorTray(gpa, img, theme.text_primary)) |recol| {
            defer recol.deinit(gpa);
            ui.canvas.atlas.picture(key, .{
                .format = .rgba8,
                .width = recol.width,
                .height = recol.height,
                .bytes = recol.pixels,
            }) catch {};
            return;
        } else |_| {}
    }
    ui.canvas.atlas.picture(key, .{
        .format = .rgba8,
        .width = img.width,
        .height = img.height,
        .bytes = img.pixels,
    }) catch {};
}

pub fn icon(ui: *Ui, b: *Bar, slot: usize, it: *const Item, r: Rect) void {
    const sh = b.shell;
    const name = it.iconName();
    if (name.len > 0) {
        const px: u32 = @max(1, @as(u32, @intFromFloat(@round(r.w * ui.scale))));
        const key = ui.fmt(
            "trayf:{d}:{d}:{s}@{d}",
            .{ sh.icons.pack_gen, @intFromBool(theme.is_light), name, px },
        );
        if (ui.canvas.atlas.pictureSize(key) == null) {
            if (sh.icons.resolvePath(name, px)) |path| {
                var tmp: std.heap.ArenaAllocator = .init(sh.gpa);
                defer tmp.deinit();
                if (files.read(tmp.allocator(), path, 4 << 20)) |bytes| {
                    if (images.decode(sh.gpa, bytes, @min(px, 64))) |img| {
                        defer img.deinit(sh.gpa);
                        uploadTrayImg(ui, sh.gpa, key, img);
                    } else |_| {}
                }
            }
        }
        if (ui.canvas.atlas.pictureSize(key) != null) {
            if (ui.canvas.pictureUse(key) != null) ui.picture(key, r, 0, 1) else ui.retry = true;
            return;
        }
        return sh.icons.draw(ui, name, r, it.label());
    }
    if (it.picture()) |img| {
        const att = it.status == .attention and it.attention_pixmap != null;
        const key = ui.fmt("tray:{d}", .{slot});
        const stale = slot >= b.tray_uid.len or
            b.tray_uid[slot] != it.uid or
            b.tray_gen[slot] != it.gen or
            b.tray_att[slot] != att or
            b.tray_light[slot] != theme.is_light;
        if (stale or ui.canvas.atlas.pictureSize(key) == null) {
            uploadTrayImg(ui, sh.gpa, key, img);
            if (slot < b.tray_uid.len) {
                b.tray_uid[slot] = it.uid;
                b.tray_gen[slot] = it.gen;
                b.tray_att[slot] = att;
                b.tray_light[slot] = theme.is_light;
            }
        }
        if (ui.canvas.atlas.pictureSize(key) != null) {
            if (ui.canvas.pictureUse(key) != null) ui.picture(key, r, 0, 1) else ui.retry = true;
            return;
        }
    }
    appicons.tile(ui, r, if (it.label().len > 0) it.label() else "?");
}

/// The item rectangles of a bar (control command "tray").
pub fn describe(b: *Bar, w: *std.Io.Writer) void {
    for (b.surface.hits.items) |h| if (isTray(h.id)) {
        w.print("bar {s} item {d} rect={d:.1},{d:.1},{d:.1},{d:.1}\n", .{ b.output.nameText(), h.id - id_base, h.rect.x, h.rect.y, h.rect.w, h.rect.h }) catch {};
    };
}

fn rectOf(b: *Bar, id: u32) Rect {
    for (b.surface.hits.items) |h| if (h.id == id) return h.rect;
    return .{};
}

fn itemOf(b: *Bar, id: u32) ?*Item {
    const items = b.shell.tray.items.items;
    const i = id - id_base;
    return if (i < items.len) items[i] else null;
}

/// Convert a bar-local logical point to global layout coordinates (StatusNotifierItem).
pub fn screenPoint(b: *const Bar, bar_x: f32, bar_y: f32) [2]i32 {
    var ox: i64 = 0;
    var oy: i64 = 0;
    if (b.shell.comp.snapshot.monitor(b.output.nameText())) |m| {
        ox = m.x;
        oy = m.y;
        const pos = bar_dock.edge(b.shell);
        // Beside the Dock the panels are higher than the usual bar. The point stays at
        // the far side of the panels.
        if (pos == .top) oy += @as(i64, bar_dock.thickness(b.shell)) - theme.bar_height;
        if (pos == .bottom) {
            const sc: f64 = if (m.scale > 0) m.scale else 1;
            const mh: i64 = @intFromFloat(@round(@as(f64, @floatFromInt(if (@mod(m.transform, 2) == 1) m.width else m.height)) / sc));
            oy += mh - @as(i64, @intCast(theme.bar_height));
            // Beside the Dock: the point is at the far side of the panels.
            if (bar_dock.active(b.shell)) oy -= bar_dock.thickness(b.shell);
        }
    }
    return .{
        @intCast(std.math.clamp(ox + @as(i64, @intFromFloat(@round(bar_x))), std.math.minInt(i32), std.math.maxInt(i32))),
        @intCast(std.math.clamp(oy + @as(i64, @intFromFloat(@round(bar_y))), std.math.minInt(i32), std.math.maxInt(i32))),
    };
}

/// A button release on the bar. Returns true when a tray item took it;
/// any other release closes the tray menu.
pub fn release(b: *Bar, id: u32, button: surface_mod.Button) bool {
    const sh = b.shell;
    if (!isTray(id)) {
        sh.traymenu.close();
        return false;
    }
    const it = itemOf(b, id) orelse return true;
    const r = rectOf(b, id);
    const pt = screenPoint(b, r.x + r.w / 2, @floatFromInt(theme.bar_height));
    switch (button) {
        .left => {
            sh.popup.close();
            sh.traymenu.activate(it, b, r);
        },
        .middle => sh.tray.secondaryActivate(it, pt[0], pt[1]),
        .right => sh.traymenu.toggle(it, b, r),
        else => {},
    }
    b.surface.invalidate();
    return true;
}

pub fn scroll(b: *Bar, id: u32, dy: f32) bool {
    if (!isTray(id)) return false;
    const it = itemOf(b, id) orelse return true;
    b.shell.tray.scroll(it, if (dy > 0) -120 else 120);
    return true;
}
