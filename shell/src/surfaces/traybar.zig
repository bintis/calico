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
const tray_fit = @import("../core/tray_fit.zig");
const Bar = @import("bar.zig").Bar;
const bar_dock = @import("bar_dock.zig");
const Shell = @import("../shell.zig").Shell;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Item = tray_mod.Item;

pub const id_base: u32 = 0x300;
const item_w: f32 = 28;
const icon_px: f32 = 16;

pub fn isTray(id: u32) bool {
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
            .x = x,
            .y = (ui.height - theme.item_height) / 2,
            .w = item_w,
            .h = theme.item_height,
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

/// The [bar] tray_mono look of an icon: a square of `side` device pixels.
const Mono = struct {
    side: u32,
    /// A symbolic icon always gets the ink.
    symbolic: bool = false,
};

/// Put `img` in the atlas. Return false when this fails.
/// Without `mono`, a flat icon that blends into the bar gets the text ink.
/// With `mono`, the CPU crops and scales the icon to the square. A symbolic or flat
/// icon gets the ink of the line icons. Another icon keeps its colors.
fn upload(ui: *Ui, gpa: std.mem.Allocator, key: []const u8, img: images.Image, mono: ?Mono) bool {
    var out = img;
    var owned = false;
    if (mono) |m| {
        const flat = m.symbolic or images.isMono(img);
        const fill = if (flat) tray_fit.mono_fill else tray_fit.color_fill;
        const ink: ?[4]f32 = if (flat) theme.text_primary else null;
        out = tray_fit.fit(gpa, img, m.side, fill, ink) catch return false;
        owned = true;
    } else if (images.needsTrayRecolor(img, theme.is_light)) {
        if (images.recolorTray(gpa, img, theme.text_primary)) |recol| {
            out = recol;
            owned = true;
        } else |_| {}
    }
    defer if (owned) out.deinit(gpa);
    ui.canvas.atlas.picture(key, .{
        .format = .rgba8,
        .width = out.width,
        .height = out.height,
        .bytes = out.pixels,
    }) catch return false;
    return true;
}

/// Decode the theme icon `name` at `px` pixels and put it in the atlas.
fn loadFile(ui: *Ui, sh: *Shell, key: []const u8, name: []const u8, px: u32, mono: ?Mono) bool {
    const path = sh.icons.resolvePath(name, px) orelse return false;
    var tmp: std.heap.ArenaAllocator = .init(sh.gpa);
    defer tmp.deinit();
    const bytes = files.read(tmp.allocator(), path, 4 << 20) orelse return false;
    const img = images.decode(sh.gpa, bytes, px) catch return false;
    defer img.deinit(sh.gpa);
    return upload(ui, sh.gpa, key, img, mono);
}

/// Load a theme icon. The monochrome look tries the symbolic variant first.
fn loadNamed(ui: *Ui, sh: *Shell, key: []const u8, name: []const u8, side: u32, mono: bool) bool {
    if (!mono) return loadFile(ui, sh, key, name, @min(side, 64), null);
    // Decode with a margin: the crop removes the padding of the icon.
    const px = @min(side * 2, 128);
    var buf: [192]u8 = undefined;
    if (tray_fit.symbolicName(&buf, name)) |sym| {
        if (loadFile(ui, sh, key, sym, px, .{ .side = side, .symbolic = true })) return true;
    }
    return loadFile(ui, sh, key, name, px, .{ .side = side });
}

/// Draw the atlas picture `key`, or draw again when it is not on the GPU yet.
fn drawKey(ui: *Ui, key: []const u8, dst: Rect) void {
    if (ui.canvas.pictureUse(key) != null) ui.picture(key, dst, 0, 1) else ui.retry = true;
}

/// A color as 0xRRGGBB.
fn rgb8(c: [4]f32) u32 {
    var v: u32 = 0;
    for (c[0..3]) |ch| v = v << 8 | @as(u32, @intFromFloat(@round(std.math.clamp(ch, 0, 1) * 255)));
    return v;
}

pub fn icon(ui: *Ui, b: *Bar, slot: usize, it: *const Item, r: Rect) void {
    const sh = b.shell;
    const mono = sh.config.current.bar.tray_mono;
    // A square of whole device pixels: the atlas texels map 1:1.
    const side: u32 = @max(1, @as(u32, @intFromFloat(@round(@min(r.w, r.h) * ui.scale))));
    const w = @as(f32, @floatFromInt(side)) / ui.scale;
    const dst = ui_mod.centered(r, w, w);
    const look = .{ @intFromBool(mono), @intFromBool(theme.is_light), rgb8(theme.text_primary) };
    const name = it.iconName();
    if (name.len > 0) {
        const key = ui.fmt("trayf:{d}:{d}:{d}:{x}:{s}@{d}", .{
            sh.icons.pack_gen, look[0], look[1], look[2], name, side,
        });
        if (ui.canvas.atlas.pictureSize(key) == null and !sh.icons.failed.contains(key)) {
            if (!loadNamed(ui, sh, key, name, side, mono)) sh.icons.markFailed(key);
        }
        if (ui.canvas.atlas.pictureSize(key) != null) return drawKey(ui, key, dst);
        return sh.icons.draw(ui, name, r, it.label());
    }
    if (it.picture()) |img| {
        const att = it.status == .attention and it.attention_pixmap != null;
        const key = ui.fmt("tray:{d}:{d}:{d}:{x}@{d}", .{ slot, look[0], look[1], look[2], side });
        const stale = slot >= b.tray_uid.len or
            b.tray_uid[slot] != it.uid or
            b.tray_gen[slot] != it.gen or
            b.tray_att[slot] != att or
            b.tray_light[slot] != theme.is_light;
        if (stale or ui.canvas.atlas.pictureSize(key) == null) {
            // The plain upload is the fallback when the crop finds no opaque pixel.
            if (!mono or !upload(ui, sh.gpa, key, img, .{ .side = side }))
                _ = upload(ui, sh.gpa, key, img, null);
            if (slot < b.tray_uid.len) {
                b.tray_uid[slot] = it.uid;
                b.tray_gen[slot] = it.gen;
                b.tray_att[slot] = att;
                b.tray_light[slot] = theme.is_light;
            }
        }
        if (ui.canvas.atlas.pictureSize(key) != null) return drawKey(ui, key, dst);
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
            const mh: i64 = @intFromFloat(@round(m.logicalSize()[1]));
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
