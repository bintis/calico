// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The text field of the Desktop Studio (surfaces/editmode.zig): one field has the
//! keyboard. It edits the text of a key of shell.toml or the hex value of a color
//! (surfaces/edit_schema.zig).
//! - The box is that of the settings program (settings/widgets.zig textFieldIn).
//! - A cursor: Left, Right, Home, End, and a click put it at a character.
//!   Backspace and Delete remove the character at its side. Ctrl+U removes all text.
//! - Ctrl+V puts the newest text of the clipboard history at the cursor.
//! - The input method writes through core/textinput.zig, as in the launcher.
//! - Enter gives the text to the parser of shell.toml. Esc discards it.
const std = @import("std");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const textinput = @import("../core/textinput.zig");
const form = @import("../settings/widgets.zig");
const schema = @import("edit_schema.zig");
const ed_mod = @import("editmode.zig");

const EditMode = ed_mod.EditMode;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const Field = struct {
    em: *EditMode,
    /// The key of edit_schema.zig that the field edits.
    key: usize,
    buf: [1024]u8 = undefined,
    len: usize = 0,
    /// The cursor: a byte offset at the start of a character.
    cur: usize = 0,
    /// The first byte that the box shows.
    first: usize = 0,
    /// True when the parser refused the text.
    bad: bool = false,
    /// The text that the input method composes now.
    pre: [256]u8 = undefined,
    pre_len: usize = 0,
    /// The x of a click. The next frame puts the cursor there.
    click_x: ?f32 = null,

    pub fn text(f: *const Field) []const u8 {
        return f.buf[0..f.len];
    }

    fn prev(f: *const Field, at: usize) usize {
        var i = at;
        while (i > 0) {
            i -= 1;
            if (f.buf[i] & 0xC0 != 0x80) break;
        }
        return i;
    }

    fn next(f: *const Field, at: usize) usize {
        var i = @min(at + 1, f.len);
        while (i < f.len and f.buf[i] & 0xC0 == 0x80) i += 1;
        return i;
    }

    /// Puts one line of `s` at the cursor. Control characters are left out.
    fn insert(f: *Field, s: []const u8) void {
        var n = @min(s.len, f.buf.len - f.len);
        while (n > 0 and n < s.len and s[n] & 0xC0 == 0x80) n -= 1;
        for (s[0..n]) |ch| {
            if (ch == '\n' or ch == '\r') break;
            if (ch < 0x20 or ch == 0x7f) continue;
            var i = f.len;
            while (i > f.cur) : (i -= 1) f.buf[i] = f.buf[i - 1];
            f.buf[f.cur] = ch;
            f.cur += 1;
            f.len += 1;
        }
    }

    fn erase(f: *Field, from: usize, to: usize) void {
        if (to <= from or to > f.len) return;
        const n = to - from;
        for (to..f.len) |i| f.buf[i - n] = f.buf[i];
        f.len -= n;
        f.cur = if (f.cur >= to) f.cur - n else @min(f.cur, from);
        f.first = @min(f.first, f.cur);
    }

    /// The byte of the character at the distance `dx` from the start of the box.
    fn hit(f: *const Field, ui: *Ui, dx: f32) usize {
        var b = f.first;
        var left: f32 = 0;
        while (b < f.len) {
            const n = f.next(b);
            const right = ui.textWidth(f.buf[f.first..n], theme.body, .regular);
            if (dx < (left + right) / 2) break;
            left = right;
            b = n;
        }
        return b;
    }
};

/// The field that has the keyboard, for the rows of edit_schema.zig.
pub fn view(em: *EditMode) ?*Field {
    return if (em.obj.field) |*f| f else null;
}

/// Draws the text field of key `ki` in `box`. `value` is the text of the
/// configuration: the field shows it when it does not have the keyboard.
pub fn draw(ui: *Ui, id: u32, box: Rect, value: []const u8, field: ?*Field, ki: usize) void {
    const f = field orelse return idle(ui, id, box, value);
    if (f.key != ki) return idle(ui, id, box, value);
    if (f.click_x) |cx| {
        f.click_x = null;
        f.cur = f.hit(ui, cx - (box.x + 10));
    }
    // The box shows the text from `first`. The cursor stays in view.
    const pre = f.pre[0..f.pre_len];
    const room = box.w - 30;
    f.first = @min(f.first, f.cur);
    var head = ui.fmt("{s}{s}", .{ f.buf[f.first..f.cur], pre });
    while (f.first < f.cur and ui.textWidth(head, theme.body, .regular) > room) {
        f.first = f.next(f.first);
        head = ui.fmt("{s}{s}", .{ f.buf[f.first..f.cur], pre });
    }
    const win = form.textFieldIn(ui, id, box, f.buf[f.first..f.cur], "", true, pre, false);
    // textFieldIn draws the text to the cursor. The text after the cursor follows.
    const tw = @min(box.w - 22, ui.textWidth(head, theme.body, .regular));
    const rest: Rect = .{ .x = box.x + 10 + tw + 4, .y = box.y, .w = box.w - 22 - tw, .h = box.h };
    if (rest.w > 8 and f.cur < f.len) {
        ui.fitted(rest, f.buf[f.cur..f.len], theme.body, theme.text_primary, .regular, .start);
    }
    if (f.bad) ui.boxEdge(0, box, theme.controlRadius(box.h), theme.clear, theme.destructive);
    // The window of the input method opens at the cursor.
    f.em.shell.textinput.setCursor(f.em, .{
        .x = @intFromFloat(win.x + 10 + tw),
        .y = @intFromFloat(win.y),
        .w = 2,
        .h = @intFromFloat(win.h),
    });
}

fn idle(ui: *Ui, id: u32, box: Rect, value: []const u8) void {
    _ = form.textFieldIn(ui, id, box, value, "", false, "", false);
}

fn redraw(em: *EditMode) void {
    if (em.surface) |s| s.invalidate();
}

fn begin(em: *EditMode, ki: usize) void {
    var arena = std.heap.ArenaAllocator.init(em.shell.gpa);
    defer arena.deinit();
    var tmp: [256]u8 = undefined;
    const now = schema.text(&em.shell.config.current, ki, arena.allocator(), &tmp);
    em.obj.field = .{ .em = em, .key = ki };
    const f = &em.obj.field.?;
    f.insert(now);
    // The click that opens the field also puts the cursor.
    f.cur = 0;
    f.click_x = em.pointer[0];
    const s = em.surface orelse return;
    em.shell.textinput.want(.{
        .context = em,
        .surface = s.surface,
        .commit = imeCommit,
        .preedit = imePreedit,
        .delete = imeDelete,
    });
}

/// Ends the edit. The text of the field is lost.
pub fn stop(em: *EditMode) void {
    if (em.obj.field == null) return;
    em.obj.field = null;
    em.shell.textinput.unwant(em);
    redraw(em);
}

/// Puts the text of the field into the configuration. False: the parser of
/// shell.toml refused the text. The field then stays open.
fn commit(em: *EditMode) bool {
    const f = view(em) orelse return true;
    var arena = std.heap.ArenaAllocator.init(em.shell.gpa);
    defer arena.deinit();
    var next = em.shell.config.current;
    if (!schema.setText(&next, f.key, arena.allocator(), f.text())) {
        f.bad = true;
        redraw(em);
        return false;
    }
    stop(em);
    em.applyMut(next, true);
    return true;
}

/// A press on another control or on the desktop applies the text.
pub fn blur(em: *EditMode, id: u32) void {
    if (em.obj.field != null and schema.fieldOf(id) == null) _ = commit(em);
}

/// A click. On a text field it starts the edit or puts the cursor.
/// True: the click is done.
pub fn click(em: *EditMode, id: u32) bool {
    if (schema.fieldOf(id)) |ki| {
        if (view(em)) |f| {
            if (f.key == ki) {
                f.click_x = em.pointer[0];
                redraw(em);
                return true;
            }
            if (!commit(em)) return true;
        }
        begin(em, ki);
        redraw(em);
        return true;
    }
    // A text that the parser refused keeps the field open.
    return em.obj.field != null;
}

fn paste(em: *EditMode, f: *Field) void {
    const cb = &em.shell.clipboard;
    if (cb.item_n == 0 or cb.items[0].kind != .text) return;
    var arena = std.heap.ArenaAllocator.init(em.shell.gpa);
    defer arena.deinit();
    f.insert(cb.readItemPayload(arena.allocator(), cb.items[0]) orelse return);
}

/// A key for the text field. True: the field used the key.
pub fn key(em: *EditMode, sym: u32, text: []const u8, ctrl: bool) bool {
    const f = view(em) orelse return false;
    f.bad = false;
    switch (sym) {
        0xff1b => stop(em),
        0xff0d, 0xff8d => _ = commit(em),
        0xff08 => f.erase(f.prev(f.cur), f.cur),
        0xffff => f.erase(f.cur, f.next(f.cur)),
        0xff51 => f.cur = f.prev(f.cur),
        0xff53 => f.cur = f.next(f.cur),
        0xff50 => f.cur = 0,
        0xff57 => f.cur = f.len,
        else => if (!ctrl) {
            f.insert(text);
        } else switch (sym) {
            'u', 'U' => f.erase(0, f.len),
            'v', 'V' => paste(em, f),
            else => {},
        },
    }
    redraw(em);
    return true;
}

fn emOf(ctx: *anyopaque) *EditMode {
    return @ptrCast(@alignCast(ctx));
}

fn imeCommit(ctx: *anyopaque, text: []const u8) void {
    const em = emOf(ctx);
    const f = view(em) orelse return;
    f.pre_len = 0;
    f.insert(text);
    redraw(em);
}

fn imePreedit(ctx: *anyopaque, text: []const u8, _: i32, _: i32) void {
    const em = emOf(ctx);
    const f = view(em) orelse return;
    var n = @min(text.len, f.pre.len);
    while (n > 0 and n < text.len and text[n] & 0xC0 == 0x80) n -= 1;
    for (0..n) |i| f.pre[i] = text[i];
    f.pre_len = n;
    redraw(em);
}

fn imeDelete(ctx: *anyopaque, before: u32, _: u32) void {
    const em = emOf(ctx);
    const f = view(em) orelse return;
    f.erase(textinput.deleteBefore(f.buf[0..f.cur], before), f.cur);
    redraw(em);
}

test "the field moves its cursor by characters and edits at the cursor" {
    var f: Field = .{ .em = undefined, .key = 0 };
    f.insert("ab\xe4\xb8\xadd\nnext line");
    try std.testing.expectEqualStrings("ab\xe4\xb8\xadd", f.text());
    f.cur = f.prev(f.cur);
    f.cur = f.prev(f.cur);
    try std.testing.expectEqual(@as(usize, 2), f.cur);
    f.insert("X");
    try std.testing.expectEqualStrings("abX\xe4\xb8\xadd", f.text());
    f.erase(f.cur, f.next(f.cur));
    try std.testing.expectEqualStrings("abXd", f.text());
    f.erase(f.prev(f.cur), f.cur);
    try std.testing.expectEqualStrings("abd", f.text());
    try std.testing.expectEqual(@as(usize, 2), f.cur);
}
