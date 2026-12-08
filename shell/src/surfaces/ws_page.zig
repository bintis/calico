// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The "rename workspace" page of the bar popup: one text field.
//! Enter saves the name. Escape (or a click outside) closes the page.
//! An empty name makes the workspace show its number again.
const std = @import("std");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const textinput = @import("../core/textinput.zig");
const ws_names = @import("../core/ws_names.zig");
const ui_mod = @import("../ui/ui.zig");
const pages = @import("pages.zig");
const ws_menu = @import("ws_menu.zig");
const Popup = @import("popup.zig").Popup;
const Shell = @import("../shell.zig").Shell;
const Bar = @import("bar.zig").Bar;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

const pad: f32 = 14;
const field_h: f32 = 36;

/// The shell has one popup, so the page has one state.
var ws: i64 = 0;
var name: [ws_names.max_name]u8 = undefined;
var name_len: usize = 0;
var preedit: config.FixedText(96) = .{};

pub fn size() [2]f32 {
    return .{ 300, pad + 32 + field_h + 8 + 16 + pad + 4 };
}

/// Opens the page for the workspace id, below (or above) its bar item.
pub fn open(sh: *Shell, b: *Bar, id: i64) void {
    if (id < 1 or id > ws_names.max_ws) return;
    ws = id;
    name_len = 0;
    preedit.len = 0;
    insert(ws_menu.nameOf(sh, id));
    sh.popup.anchor_override = b.ws_rects[@intCast(id - 1)];
    sh.popup.open(.workspace, b);
    const s = sh.popup.surface orelse return;
    sh.textinput.want(.{
        .context = &sh.popup,
        .surface = s.surface,
        .commit = onCommit,
        .preedit = onPreedit,
        .delete = onDelete,
    });
}

/// The page closes or the popup shows a different page.
pub fn stop(p: *Popup) void {
    p.shell.textinput.unwant(p);
    preedit.len = 0;
}

pub fn build(p: *Popup, ui: *Ui, r: Rect) void {
    var tbuf: [64]u8 = undefined;
    const body = pages.header(ui, r, i18n.print(&tbuf, "surfaces.ws.name", .{ws}));
    const box: Rect = .{ .x = body.x, .y = body.y, .w = body.w, .h = field_h };
    const fill = if (theme.is_light) theme.rim_top else theme.inner_shadow;
    ui.boxEdge(0, box, theme.controlRadius(box.h), fill, theme.accent);
    const inner = ui_mod.insetXY(box, 12, 0);
    const text = name[0..name_len];
    const pre = preedit.slice();
    if (text.len == 0 and pre.len == 0) {
        const ph = i18n.t("surfaces.ws.name_placeholder");
        ui.fitted(inner, ph, theme.body, theme.text_tertiary, .regular, .start);
    }
    const full = if (pre.len > 0) ui.fmt("{s}{s}", .{ text, pre }) else text;
    ui.fitted(inner, full, theme.body, theme.text_primary, .regular, .start);
    const tw = @min(inner.w - 2, ui.textWidth(full, theme.body, .regular));
    const caret_y = box.y + (box.h - 16) / 2;
    const caret: Rect = .{ .x = inner.x + tw + 1, .y = caret_y, .w = 1.5, .h = 16 };
    ui.box(0, caret, 0.75, theme.accent);
    // The candidate window of the input method opens at the caret.
    const win = ui.toWindow(caret);
    p.shell.textinput.setCursor(p, .{
        .x = @intFromFloat(@max(0, win.x)),
        .y = @intFromFloat(@max(0, win.y)),
        .w = 2,
        .h = @intFromFloat(@max(1, win.h)),
    });
    const hint: Rect = .{ .x = body.x, .y = box.y + box.h + 8, .w = body.w, .h = 16 };
    const hint_text = i18n.t("surfaces.ws.rename_hint");
    ui.fitted(hint, hint_text, theme.caption, theme.text_tertiary, .regular, .start);
}

/// A key of the keyboard. The popup handles Escape before this.
pub fn key(p: *Popup, sym: u32, text: []const u8, ctrl: bool) void {
    switch (sym) {
        0xff0d, 0xff8d => {
            ws_menu.setName(p.shell, ws, name[0..name_len]);
            p.close();
        },
        0xff08 => name_len = if (ctrl) 0 else textinput.deleteBefore(name[0..name_len], 1),
        else => if (ctrl and sym == 'u') {
            name_len = 0;
        } else if (!ctrl and text.len > 0 and text[0] >= 0x20 and text[0] != 0x7f) {
            insert(text);
        },
    }
}

/// Adds the characters of text that fit. A name has no comma, quote
/// character or backslash (core/ws_names.zig).
fn insert(text: []const u8) void {
    var it = (std.unicode.Utf8View.init(text) catch return).iterator();
    while (it.nextCodepointSlice()) |cp| {
        if (cp.len == 1 and (cp[0] < 0x20 or cp[0] == 0x7f)) continue;
        if (cp.len == 1 and (cp[0] == ',' or cp[0] == '"' or cp[0] == '\\')) continue;
        if (name_len + cp.len > name.len) break;
        for (cp) |ch| {
            name[name_len] = ch;
            name_len += 1;
        }
    }
}

fn redraw(ctx: *anyopaque) void {
    const p: *Popup = @ptrCast(@alignCast(ctx));
    if (p.surface) |s| s.invalidate();
}

fn onCommit(ctx: *anyopaque, text: []const u8) void {
    preedit.len = 0;
    insert(text);
    redraw(ctx);
}

fn onPreedit(ctx: *anyopaque, text: []const u8, _: i32, _: i32) void {
    preedit.set(text);
    redraw(ctx);
}

fn onDelete(ctx: *anyopaque, before: u32, _: u32) void {
    name_len = textinput.deleteBefore(name[0..name_len], before);
    redraw(ctx);
}
