// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//
// calico-test-input: inject pointer and keyboard input into a test compositor
// (for example a private, nested Hyprland). It uses the virtual pointer
// (zwlr_virtual_pointer_manager_v1) and virtual keyboard
// (zwp_virtual_keyboard_manager_v1) protocols. Connect it only to a private
// test session (WAYLAND_DISPLAY).
//
// Usage: calico-test-input [--size WxH] COMMAND...
//   --size WxH        logical size of the output layout (default 2560x1440)
//   move X Y          move the pointer to X Y (logical pixels)
//   click X Y [B]     move, then press and release button B (left, right, middle)
//   scroll X Y N      move, then scroll N wheel steps (positive: down)
//   key NAME          press and release one key (xkb keysym name: Return, Escape, ...)
//   type TEXT         type ASCII text (US layout)
//   down [B] / up [B] press or release button B at the pointer (drags)
//   mods ctrl|shift|alt|alt+shift|none  hold modifiers for the next clicks and keys
//   wait MS           wait MS milliseconds
// Serve mode: calico-test-input [--size WxH] --serve COMMAND_FIFO ANSWER_FIFO
//   keeps one pointer and one keyboard; reads one command line per write to
//   COMMAND_FIFO and answers "ok" or "error <name>" on ANSWER_FIFO; "quit" ends.
const std = @import("std");
const c = @import("c");
const linux = std.os.linux;

// zwp_virtual_keyboard_v1 interface tables. The wire format is the one of the
// virtual-keyboard-unstable-v1 protocol: requests keymap(uhu), key(uuu),
// modifiers(uuuu), destroy(); manager request create_virtual_keyboard(on).
const no_types = [_][*c]const c.struct_wl_interface{ null, null, null, null };
const keyboard_requests = [_]c.struct_wl_message{
    .{ .name = "keymap", .signature = "uhu", .types = @constCast(&no_types) },
    .{ .name = "key", .signature = "uuu", .types = @constCast(&no_types) },
    .{ .name = "modifiers", .signature = "uuuu", .types = @constCast(&no_types) },
    .{ .name = "destroy", .signature = "", .types = @constCast(&no_types) },
};
const keyboard_interface: c.struct_wl_interface = .{
    .name = "zwp_virtual_keyboard_v1",
    .version = 1,
    .method_count = keyboard_requests.len,
    .methods = &keyboard_requests,
    .event_count = 0,
    .events = null,
};
const manager_types = [_][*c]const c.struct_wl_interface{ &c.wl_seat_interface, &keyboard_interface };
const manager_requests = [_]c.struct_wl_message{
    .{ .name = "create_virtual_keyboard", .signature = "on", .types = @constCast(&manager_types) },
};
const manager_interface: c.struct_wl_interface = .{
    .name = "zwp_virtual_keyboard_manager_v1",
    .version = 1,
    .method_count = manager_requests.len,
    .methods = &manager_requests,
    .event_count = 0,
    .events = null,
};

const State = struct {
    seat: ?*c.struct_wl_seat = null,
    pointers: ?*c.struct_zwlr_virtual_pointer_manager_v1 = null,
    keyboards: ?*c.struct_wl_proxy = null,
};

fn global(data: ?*anyopaque, registry: ?*c.struct_wl_registry, name: u32, interface: [*c]const u8, version: u32) callconv(.c) void {
    const s: *State = @ptrCast(@alignCast(data.?));
    const id = std.mem.span(interface);
    if (std.mem.eql(u8, id, "wl_seat") and s.seat == null) {
        s.seat = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_seat_interface, 1));
    } else if (std.mem.eql(u8, id, "zwlr_virtual_pointer_manager_v1")) {
        s.pointers = @ptrCast(c.wl_registry_bind(registry, name, &c.zwlr_virtual_pointer_manager_v1_interface, @min(version, 2)));
    } else if (std.mem.eql(u8, id, "zwp_virtual_keyboard_manager_v1")) {
        s.keyboards = @ptrCast(c.wl_registry_bind(registry, name, &manager_interface, 1));
    }
}
fn globalRemove(_: ?*anyopaque, _: ?*c.struct_wl_registry, _: u32) callconv(.c) void {}
const registry_listener: c.struct_wl_registry_listener = .{ .global = global, .global_remove = globalRemove };

fn nowMs() u32 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @truncate(@as(u64, @intCast(ts.sec)) * 1000 + @as(u64, @intCast(ts.nsec)) / 1_000_000);
}

fn sleepMs(ms: u64) void {
    const ts: linux.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * 1_000_000) };
    _ = linux.nanosleep(&ts, null);
}

const Keyboard = struct {
    proxy: *c.struct_wl_proxy,
    keymap: *c.struct_xkb_keymap,
    shift: u32,
    ctrl: u32 = 0,
    alt: u32 = 0,

    fn open(manager: *c.struct_wl_proxy, seat: *c.struct_wl_seat) !Keyboard {
        const ctx = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS) orelse return error.Xkb;
        var names: c.struct_xkb_rule_names = .{ .rules = "evdev", .model = "pc105", .layout = "us", .variant = null, .options = null };
        const km = c.xkb_keymap_new_from_names(ctx, &names, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse return error.Xkb;
        const text = c.xkb_keymap_get_as_string(km, c.XKB_KEYMAP_FORMAT_TEXT_V1) orelse return error.Xkb;
        const bytes = std.mem.span(text);
        const rc = linux.memfd_create("calico-test-input-keymap", linux.MFD.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return error.Memfd;
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        _ = linux.write(fd, bytes.ptr, bytes.len + 1);
        const proxy: *c.struct_wl_proxy = c.wl_proxy_marshal_flags(manager, 0, &keyboard_interface, 1, 0, seat, @as(?*anyopaque, null)) orelse return error.Keyboard;
        _ = c.wl_proxy_marshal_flags(proxy, 0, null, 1, 0, @as(c_uint, c.WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1), @as(c_int, fd), @as(c_uint, @intCast(bytes.len + 1)));
        const shift_index = c.xkb_keymap_mod_get_index(km, c.XKB_MOD_NAME_SHIFT);
        const ctrl_index = c.xkb_keymap_mod_get_index(km, c.XKB_MOD_NAME_CTRL);
        const alt_index = c.xkb_keymap_mod_get_index(km, c.XKB_MOD_NAME_ALT);
        return .{
            .proxy = proxy,
            .keymap = km,
            .shift = if (shift_index == c.XKB_MOD_INVALID) 0 else @as(u32, 1) << @intCast(shift_index),
            .ctrl = if (ctrl_index == c.XKB_MOD_INVALID) 0 else @as(u32, 1) << @intCast(ctrl_index),
            .alt = if (alt_index == c.XKB_MOD_INVALID) 0 else @as(u32, 1) << @intCast(alt_index),
        };
    }

    fn modifiers(k: Keyboard, depressed: u32) void {
        _ = c.wl_proxy_marshal_flags(k.proxy, 2, null, 1, 0, @as(c_uint, depressed), @as(c_uint, 0), @as(c_uint, 0), @as(c_uint, 0));
    }

    fn key(k: Keyboard, code: u32, pressed: bool) void {
        _ = c.wl_proxy_marshal_flags(k.proxy, 1, null, 1, 0, @as(c_uint, nowMs()), @as(c_uint, code), @as(c_uint, @intFromBool(pressed)));
    }

    /// The xkb keycode and shift level that produce this keysym (layout 0).
    fn find(k: Keyboard, sym: u32) ?struct { code: u32, shift: bool } {
        const lo = c.xkb_keymap_min_keycode(k.keymap);
        const hi = c.xkb_keymap_max_keycode(k.keymap);
        var level: u32 = 0;
        while (level < 2) : (level += 1) {
            var code = lo;
            while (code <= hi) : (code += 1) {
                var syms: [*c]const c.xkb_keysym_t = undefined;
                const n = c.xkb_keymap_key_get_syms_by_level(k.keymap, code, 0, level, &syms);
                var i: usize = 0;
                while (i < n) : (i += 1) if (syms[i] == sym) return .{ .code = code, .shift = level == 1 };
            }
        }
        return null;
    }

    fn tap(k: Keyboard, display: *c.struct_wl_display, sym: u32) !void {
        const hit = k.find(sym) orelse return error.NoKey;
        if (hit.shift) k.modifiers(k.shift);
        k.key(hit.code - 8, true);
        _ = c.wl_display_roundtrip(display);
        sleepMs(15);
        k.key(hit.code - 8, false);
        if (hit.shift) k.modifiers(0);
        _ = c.wl_display_roundtrip(display);
        sleepMs(15);
    }
};

const Session = struct {
    display: *c.struct_wl_display,
    state: State = .{},
    width: f64 = 2560,
    height: f64 = 1440,
    pointer: ?*c.struct_zwlr_virtual_pointer_v1 = null,
    keyboard: ?Keyboard = null,

    fn ensurePointer(s: *Session) !*c.struct_zwlr_virtual_pointer_v1 {
        if (s.pointer) |p| return p;
        const manager = s.state.pointers orelse return error.NoVirtualPointer;
        s.pointer = c.zwlr_virtual_pointer_manager_v1_create_virtual_pointer(manager, s.state.seat);
        _ = c.wl_display_roundtrip(s.display);
        return s.pointer.?;
    }

    fn ensureKeyboard(s: *Session) !Keyboard {
        if (s.keyboard) |k| return k;
        s.keyboard = try Keyboard.open(s.state.keyboards orelse return error.NoVirtualKeyboard, s.state.seat orelse return error.NoSeat);
        _ = c.wl_display_roundtrip(s.display);
        sleepMs(50);
        return s.keyboard.?;
    }

    /// Run commands. "type" takes the next token as the whole text.
    fn exec(s: *Session, args: []const []const u8) !void {
        const eql = std.mem.eql;
        var i: usize = 0;
        const num = struct {
            fn f(list: []const []const u8, at: usize) !f64 {
                if (at >= list.len) return error.MissingArgument;
                return std.fmt.parseFloat(f64, list[at]);
            }
        }.f;
        while (i < args.len) : (i += 1) {
            const cmd = args[i];
            if (eql(u8, cmd, "--size")) {
                i += 1;
                if (i >= args.len) return error.MissingArgument;
                const v = args[i];
                const x = std.mem.indexOfScalar(u8, v, 'x') orelse return error.BadSize;
                s.width = try std.fmt.parseFloat(f64, v[0..x]);
                s.height = try std.fmt.parseFloat(f64, v[x + 1 ..]);
            } else if (eql(u8, cmd, "move") or eql(u8, cmd, "click") or eql(u8, cmd, "scroll")) {
                const p = try s.ensurePointer();
                const x = try num(args, i + 1);
                const y = try num(args, i + 2);
                i += 2;
                const scale = 100.0;
                c.zwlr_virtual_pointer_v1_motion_absolute(p, nowMs(), @intFromFloat(@round(x * scale)), @intFromFloat(@round(y * scale)), @intFromFloat(s.width * scale), @intFromFloat(s.height * scale));
                c.zwlr_virtual_pointer_v1_frame(p);
                _ = c.wl_display_roundtrip(s.display);
                sleepMs(40);
                if (eql(u8, cmd, "click")) {
                    var code: u32 = 0x110;
                    if (i + 1 < args.len and (eql(u8, args[i + 1], "right") or eql(u8, args[i + 1], "middle") or eql(u8, args[i + 1], "left"))) {
                        i += 1;
                        code = if (eql(u8, args[i], "right")) 0x111 else if (eql(u8, args[i], "middle")) 0x112 else 0x110;
                    }
                    c.zwlr_virtual_pointer_v1_button(p, nowMs(), code, c.WL_POINTER_BUTTON_STATE_PRESSED);
                    c.zwlr_virtual_pointer_v1_frame(p);
                    _ = c.wl_display_roundtrip(s.display);
                    sleepMs(30);
                    c.zwlr_virtual_pointer_v1_button(p, nowMs(), code, c.WL_POINTER_BUTTON_STATE_RELEASED);
                    c.zwlr_virtual_pointer_v1_frame(p);
                    _ = c.wl_display_roundtrip(s.display);
                    sleepMs(30);
                } else if (eql(u8, cmd, "scroll")) {
                    const steps: i32 = @intFromFloat(try num(args, i + 1));
                    i += 1;
                    const count: u32 = @abs(steps);
                    const sign: f64 = if (steps < 0) -1 else 1;
                    var k: u32 = 0;
                    while (k < count) : (k += 1) {
                        c.zwlr_virtual_pointer_v1_axis_source(p, c.WL_POINTER_AXIS_SOURCE_WHEEL);
                        c.zwlr_virtual_pointer_v1_axis_discrete(p, nowMs(), c.WL_POINTER_AXIS_VERTICAL_SCROLL, c.wl_fixed_from_double(15 * sign), @intFromFloat(sign));
                        c.zwlr_virtual_pointer_v1_frame(p);
                        _ = c.wl_display_roundtrip(s.display);
                        sleepMs(40);
                    }
                }
            } else if (eql(u8, cmd, "key") or eql(u8, cmd, "type")) {
                if (i + 1 >= args.len) return error.MissingArgument;
                const k = try s.ensureKeyboard();
                i += 1;
                if (eql(u8, cmd, "key")) {
                    var name: [64]u8 = undefined;
                    if (args[i].len >= name.len) return error.UnknownKey;
                    @memcpy(name[0..args[i].len], args[i]);
                    name[args[i].len] = 0;
                    const sym = c.xkb_keysym_from_name(&name, c.XKB_KEYSYM_NO_FLAGS);
                    if (sym == 0) return error.UnknownKey;
                    try k.tap(s.display, sym);
                } else {
                    const view = try std.unicode.Utf8View.init(args[i]);
                    var it = view.iterator();
                    while (it.nextCodepoint()) |cp| try k.tap(s.display, c.xkb_utf32_to_keysym(cp));
                }
            } else if (eql(u8, cmd, "down") or eql(u8, cmd, "up")) {
                const p = try s.ensurePointer();
                var code: u32 = 0x110;
                if (i + 1 < args.len and (eql(u8, args[i + 1], "right") or eql(u8, args[i + 1], "middle") or eql(u8, args[i + 1], "left"))) {
                    i += 1;
                    code = if (eql(u8, args[i], "right")) 0x111 else if (eql(u8, args[i], "middle")) 0x112 else 0x110;
                }
                const state: u32 = if (eql(u8, cmd, "down")) c.WL_POINTER_BUTTON_STATE_PRESSED else c.WL_POINTER_BUTTON_STATE_RELEASED;
                c.zwlr_virtual_pointer_v1_button(p, nowMs(), code, state);
                c.zwlr_virtual_pointer_v1_frame(p);
                _ = c.wl_display_roundtrip(s.display);
                sleepMs(30);
            } else if (eql(u8, cmd, "mods")) {
                if (i + 1 >= args.len) return error.MissingArgument;
                const k = try s.ensureKeyboard();
                i += 1;
                const mask: u32 = if (eql(u8, args[i], "ctrl")) k.ctrl else if (eql(u8, args[i], "shift")) k.shift else if (eql(u8, args[i], "alt")) k.alt else if (eql(u8, args[i], "alt+shift")) k.alt | k.shift else 0;
                k.modifiers(mask);
                _ = c.wl_display_roundtrip(s.display);
                sleepMs(20);
            } else if (eql(u8, cmd, "wait")) {
                sleepMs(@intFromFloat(try num(args, i + 1)));
                i += 1;
            } else {
                std.debug.print("calico-test-input: unknown command {s}\n", .{cmd});
                return error.UnknownCommand;
            }
        }
    }

    fn close(s: *Session) void {
        if (s.pointer) |p| c.zwlr_virtual_pointer_v1_destroy(p);
        if (s.keyboard) |k| _ = c.wl_proxy_marshal_flags(k.proxy, 3, null, 1, c.WL_MARSHAL_FLAG_DESTROY);
        _ = c.wl_display_roundtrip(s.display);
    }
};

fn openFifo(path: []const u8, flags: linux.O) !i32 {
    var buffer: [512]u8 = undefined;
    if (path.len >= buffer.len) return error.PathTooLong;
    @memcpy(buffer[0..path.len], path);
    buffer[path.len] = 0;
    const rc = linux.open(@ptrCast(&buffer), flags, 0);
    if (linux.errno(rc) != .SUCCESS) return error.Open;
    return @intCast(rc);
}

/// Serve mode: keep one virtual pointer and one virtual keyboard, read one
/// command line per open of the command FIFO, answer "ok" or "error <name>"
/// on the answer FIFO. The devices stay, so the seat capabilities do not
/// change between commands (cosmic-panel mirrors the seat).
fn serve(s: *Session, command_path: []const u8, answer_path: []const u8) !void {
    _ = try s.ensurePointer();
    _ = try s.ensureKeyboard();
    // Put the pointer at the top-left corner; the seat gets its pointer now.
    try s.exec(&.{ "move", "1", "1" });
    while (true) {
        const fd = try openFifo(command_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
        var buffer: [4096]u8 = undefined;
        var len: usize = 0;
        while (len < buffer.len) {
            const n = linux.read(fd, buffer[len..].ptr, buffer.len - len);
            if (linux.errno(n) != .SUCCESS or n == 0) break;
            len += n;
        }
        _ = linux.close(fd);
        const line = std.mem.trim(u8, buffer[0..len], " \r\n");
        if (line.len == 0) continue;
        if (std.mem.eql(u8, line, "quit")) return;
        var tokens: [32][]const u8 = undefined;
        var n: usize = 0;
        if (std.mem.startsWith(u8, line, "type ")) {
            tokens[0] = "type";
            tokens[1] = line[5..];
            n = 2;
        } else {
            var it = std.mem.tokenizeScalar(u8, line, ' ');
            while (it.next()) |t| {
                if (n == tokens.len) break;
                tokens[n] = t;
                n += 1;
            }
        }
        var reply: [96]u8 = undefined;
        const text = if (s.exec(tokens[0..n])) "ok\n" else |err| std.fmt.bufPrint(&reply, "error {s}\n", .{@errorName(err)}) catch "error\n";
        const out = try openFifo(answer_path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true });
        _ = linux.write(out, text.ptr, text.len);
        _ = linux.close(out);
    }
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const display = c.wl_display_connect(null) orelse {
        std.debug.print("calico-test-input: no Wayland display\n", .{});
        return 1;
    };
    defer c.wl_display_disconnect(display);
    var s: Session = .{ .display = display };
    const registry = c.wl_display_get_registry(display);
    _ = c.wl_registry_add_listener(registry, &registry_listener, &s.state);
    _ = c.wl_display_roundtrip(display);
    if (s.state.seat == null) return error.NoSeat;
    var list: std.ArrayList([]const u8) = .empty;
    var serve_paths: ?[2][]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--serve") and i + 2 < args.len) {
            serve_paths = .{ args[i + 1], args[i + 2] };
            i += 2;
        } else try list.append(init.arena.allocator(), args[i]);
    }
    if (serve_paths) |paths| {
        try s.exec(list.items);
        try serve(&s, paths[0], paths[1]);
    } else {
        s.exec(list.items) catch return 2;
    }
    s.close();
    return 0;
}
