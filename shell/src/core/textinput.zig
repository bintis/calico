// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Text input through an input method (fcitx5, Rime) with the
//! text-input-unstable-v3 protocol. One zwp_text_input_v3 for the seat.
//! A text field (the launcher search, later the settings program and the
//! desktop rename) asks for input with want(); the module enables the text
//! input while the surface of that field has the keyboard focus (the
//! compositor sends enter and leave), sends the content type and the
//! cursor rectangle (the candidate window follows it), and gives the field
//! the strings of the input method at each done event: text to delete
//! before the cursor, text to insert (commit_string) and the preedit
//! (composition) text with its cursor. Without the protocol or without an
//! input method nothing is sent; keys still arrive as wl_keyboard keys.
const std = @import("std");
const c = @import("c");

pub const Rect = struct { x: i32 = 0, y: i32 = 0, w: i32 = 0, h: i32 = 0 };

pub const Purpose = enum(u32) {
    normal = c.ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_NORMAL,
    terminal = c.ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_TERMINAL,
    name = c.ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_NAME,
};

/// A text field. The callbacks run in the done event, in this order:
/// delete (bytes before and after the cursor), commit, preedit.
pub const Client = struct {
    context: *anyopaque,
    surface: *c.struct_wl_surface,
    purpose: Purpose = .normal,
    commit: *const fn (context: *anyopaque, text: []const u8) void,
    /// The new preedit text ("" ends it) and its cursor (byte offsets in
    /// the text; -1: no cursor shown).
    preedit: *const fn (context: *anyopaque, text: []const u8, cursor_begin: i32, cursor_end: i32) void,
    delete: ?*const fn (context: *anyopaque, before: u32, after: u32) void = null,
};

/// The strings of the input method between two done events.
pub const Pending = struct {
    commit: [1024]u8 = undefined,
    commit_len: usize = 0,
    preedit: [512]u8 = undefined,
    preedit_len: usize = 0,
    cursor: [2]i32 = .{ -1, -1 },
    delete: [2]u32 = .{ 0, 0 },

    pub fn setCommit(p: *Pending, text: []const u8) void {
        p.commit_len = copyCut(&p.commit, text);
    }

    pub fn setPreedit(p: *Pending, text: []const u8, begin: i32, end: i32) void {
        p.preedit_len = copyCut(&p.preedit, text);
        p.cursor = .{ @min(begin, @as(i32, @intCast(p.preedit_len))), @min(end, @as(i32, @intCast(p.preedit_len))) };
    }

    pub fn commitText(p: *const Pending) []const u8 {
        return p.commit[0..p.commit_len];
    }

    pub fn preeditText(p: *const Pending) []const u8 {
        return p.preedit[0..p.preedit_len];
    }
};

/// Copy at most out.len bytes without cutting a UTF-8 character.
fn copyCut(out: []u8, text: []const u8) usize {
    var n = @min(out.len, text.len);
    if (n < text.len) while (n > 0 and text[n] & 0xC0 == 0x80) : (n -= 1) {};
    @memcpy(out[0..n], text[0..n]);
    return n;
}

pub const TextInput = struct {
    manager: ?*c.struct_zwp_text_input_manager_v3 = null,
    input: ?*c.struct_zwp_text_input_v3 = null,
    /// The surface that has the keyboard focus for text input (enter).
    focus: ?*c.struct_wl_surface = null,
    client: ?Client = null,
    enabled: bool = false,
    /// Commit requests sent (the done event carries the last one).
    serial: u32 = 0,
    cursor: Rect = .{},
    pending: Pending = .{},
    /// Counters for "launcher state" and tests.
    commits: u32 = 0,
    preedits: u32 = 0,

    /// Bind zwp_text_input_manager_v3 (registry global).
    pub fn bind(t: *TextInput, registry: ?*c.struct_wl_registry, name: u32, interface: []const u8) bool {
        if (!std.mem.eql(u8, interface, "zwp_text_input_manager_v3")) return false;
        t.manager = @ptrCast(c.wl_registry_bind(registry, name, &c.zwp_text_input_manager_v3_interface, 1));
        return true;
    }

    /// Create the text input of the seat (after the registry round trip).
    pub fn start(t: *TextInput, seat: ?*c.struct_wl_seat) void {
        const m = t.manager orelse return;
        const st = seat orelse return;
        if (t.input != null) return;
        t.input = c.zwp_text_input_manager_v3_get_text_input(m, st);
        if (t.input) |i| _ = c.zwp_text_input_v3_add_listener(i, &listener, t);
    }

    pub fn deinit(t: *TextInput) void {
        if (t.input) |i| c.zwp_text_input_v3_destroy(i);
        if (t.manager) |m| c.zwp_text_input_manager_v3_destroy(m);
        t.* = .{};
    }

    pub fn available(t: *const TextInput) bool {
        return t.input != null;
    }

    /// The field wants input (call when its surface gets the keyboard).
    pub fn want(t: *TextInput, client: Client) void {
        if (t.client) |old| if (old.context != client.context) old.preedit(old.context, "", -1, -1);
        t.client = client;
        t.sync(true);
    }

    /// The field of this context does not want input any more.
    pub fn unwant(t: *TextInput, context: *anyopaque) void {
        const cl = t.client orelse return;
        if (cl.context != context) return;
        t.client = null;
        t.sync(false);
    }

    /// The cursor rectangle in surface coordinates (sent when it changed).
    pub fn setCursor(t: *TextInput, context: *anyopaque, r: Rect) void {
        const cl = t.client orelse return;
        if (cl.context != context or std.meta.eql(r, t.cursor)) return;
        t.cursor = r;
        if (!t.enabled) return;
        const i = t.input orelse return;
        c.zwp_text_input_v3_set_cursor_rectangle(i, r.x, r.y, r.w, r.h);
        t.send(i);
    }

    pub fn active(t: *const TextInput) bool {
        return t.enabled;
    }

    /// Enable while the wanted surface has the focus; else disable.
    fn sync(t: *TextInput, again: bool) void {
        const i = t.input orelse return;
        const on = if (t.client) |cl| t.focus == cl.surface else false;
        if (on and (!t.enabled or again)) {
            const cl = t.client.?;
            c.zwp_text_input_v3_enable(i);
            c.zwp_text_input_v3_set_content_type(i, c.ZWP_TEXT_INPUT_V3_CONTENT_HINT_NONE, @intFromEnum(cl.purpose));
            c.zwp_text_input_v3_set_cursor_rectangle(i, t.cursor.x, t.cursor.y, t.cursor.w, t.cursor.h);
            t.enabled = true;
            t.send(i);
        } else if (!on and t.enabled) {
            c.zwp_text_input_v3_disable(i);
            t.enabled = false;
            t.send(i);
        }
    }

    fn send(t: *TextInput, i: *c.struct_zwp_text_input_v3) void {
        c.zwp_text_input_v3_commit(i);
        t.serial +%= 1;
    }

    /// Apply the pending strings (done event).
    fn done(t: *TextInput) void {
        const p = t.pending;
        t.pending = .{};
        const cl = t.client orelse return;
        if (!t.enabled) return;
        if (p.delete[0] > 0 or p.delete[1] > 0) if (cl.delete) |d| d(cl.context, p.delete[0], p.delete[1]);
        if (p.commit_len > 0) {
            t.commits += 1;
            cl.commit(cl.context, p.commitText());
        }
        t.preedits += @intFromBool(p.preedit_len > 0);
        cl.preedit(cl.context, p.preeditText(), p.cursor[0], p.cursor[1]);
    }
};

fn of(data: ?*anyopaque) *TextInput {
    return @ptrCast(@alignCast(data.?));
}

fn onEnter(data: ?*anyopaque, _: ?*c.struct_zwp_text_input_v3, surface: ?*c.struct_wl_surface) callconv(.c) void {
    const t = of(data);
    t.focus = surface;
    t.sync(false);
}

fn onLeave(data: ?*anyopaque, _: ?*c.struct_zwp_text_input_v3, surface: ?*c.struct_wl_surface) callconv(.c) void {
    const t = of(data);
    if (t.focus == surface) t.focus = null;
    if (t.client) |cl| if (cl.surface == surface) cl.preedit(cl.context, "", -1, -1);
    t.sync(false);
}

fn onPreedit(data: ?*anyopaque, _: ?*c.struct_zwp_text_input_v3, text: [*c]const u8, begin: i32, end: i32) callconv(.c) void {
    const t = of(data);
    const s: []const u8 = if (text != null) std.mem.span(text) else "";
    t.pending.setPreedit(s, begin, end);
}

fn onCommit(data: ?*anyopaque, _: ?*c.struct_zwp_text_input_v3, text: [*c]const u8) callconv(.c) void {
    const t = of(data);
    t.pending.setCommit(if (text != null) std.mem.span(text) else "");
}

fn onDelete(data: ?*anyopaque, _: ?*c.struct_zwp_text_input_v3, before: u32, after: u32) callconv(.c) void {
    of(data).pending.delete = .{ before, after };
}

fn onDone(data: ?*anyopaque, _: ?*c.struct_zwp_text_input_v3, _: u32) callconv(.c) void {
    of(data).done();
}

const listener: c.struct_zwp_text_input_v3_listener = .{
    .enter = onEnter,
    .leave = onLeave,
    .preedit_string = onPreedit,
    .commit_string = onCommit,
    .delete_surrounding_text = onDelete,
    .done = onDone,
};

/// The text of a field after the input method deleted bytes before its end
/// (the cursor is at the end): the cut stays on a character boundary.
pub fn deleteBefore(text: []const u8, before: u32) usize {
    var n = text.len -| before;
    while (n > 0 and n < text.len and text[n] & 0xC0 == 0x80) n -= 1;
    return n;
}

test "pending strings are cut on character boundaries" {
    var p: Pending = .{};
    p.setPreedit("ni hao", 6, 6);
    try std.testing.expectEqualStrings("ni hao", p.preeditText());
    try std.testing.expectEqual([2]i32{ 6, 6 }, p.cursor);
    var big: [600]u8 = undefined;
    for (0..200) |k| @memcpy(big[k * 3 ..][0..3], "中");
    p.setPreedit(&big, 0, 900);
    try std.testing.expectEqual(@as(usize, 510), p.preedit_len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(p.preeditText()));
    try std.testing.expectEqual(@as(i32, 510), p.cursor[1]);
    p.setCommit("你好");
    try std.testing.expectEqualStrings("你好", p.commitText());
}

test "delete before the cursor keeps whole characters" {
    try std.testing.expectEqual(@as(usize, 3), deleteBefore("abcd", 1));
    try std.testing.expectEqual(@as(usize, 0), deleteBefore("ab", 5));
    // Two bytes of "好" (3 bytes): the whole character goes.
    try std.testing.expectEqual(@as(usize, 3), deleteBefore("你好", 2));
}
