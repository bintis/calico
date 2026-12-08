// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! An asynchronous D-Bus connection in the shell loop (design 7.x: own Zig
//! code, no libdbus, no sd-bus). Parts:
//! - the wire format: encode and decode by signature (y b n q i u x t d s o
//!   g a ( ) a{ } v; "ay" decodes to one byte slice; no unix fds),
//! - the connection: AUTH EXTERNAL, then Hello; non-blocking socket in the
//!   epoll loop with an output queue,
//! - method calls with a reply callback (matched by serial), replies,
//!   errors, signals, signal handlers (local filter plus AddMatch),
//! - exported objects: method dispatch by path, Introspect, Peer.Ping and
//!   Properties.Get/GetAll from a property callback.
//! A received message is valid only during its callback.
const std = @import("std");
const linux = std.os.linux;
const loop_mod = @import("loop.zig");
/// The epoll loop (for programs that use this file as a module).
pub const event_loop = loop_mod;

pub const Kind = enum(u8) { invalid = 0, call = 1, ret = 2, err = 3, signal = 4, _ };

pub const flag_no_reply: u8 = 1;
pub const flag_no_auto_start: u8 = 2;

/// RequestName flags and replies.
pub const name_allow_replacement: u32 = 1;
pub const name_replace_existing: u32 = 2;
pub const name_do_not_queue: u32 = 4;
pub const name_primary_owner: u32 = 1;
pub const name_in_queue: u32 = 2;
pub const name_exists: u32 = 3;
pub const name_already_owner: u32 = 4;

pub const Value = union(enum) {
    int: i64,
    uint: u64,
    float: f64,
    boolean: bool,
    /// s, o, g
    string: []const u8,
    /// ay
    bytes: []const u8,
    array: []const Value,
    dict: []const Entry,
    tuple: []const Value,
    variant: Variant,

    pub fn inner(v: Value) Value {
        return switch (v) {
            .variant => |x| x.value.inner(),
            else => v,
        };
    }

    pub fn str(v: Value) ?[]const u8 {
        return switch (v.inner()) {
            .string => |s| s,
            .bytes => |s| s,
            else => null,
        };
    }

    pub fn first(v: Value) ?[]const u8 {
        if (v.str()) |s| return s;
        const arr = v.items();
        return if (arr.len > 0) arr[0].str() else null;
    }

    pub fn number(v: Value) ?i64 {
        return switch (v.inner()) {
            .int => |i| i,
            .uint => |u| @intCast(@min(u, std.math.maxInt(i64))),
            .float => |f| if (std.math.isFinite(f)) @intFromFloat(std.math.clamp(f, -9.0e18, 9.0e18)) else null,
            .boolean => |b| @intFromBool(b),
            else => null,
        };
    }

    pub fn flag(v: Value) ?bool {
        return switch (v.inner()) {
            .boolean => |b| b,
            .int => |i| i != 0,
            .uint => |u| u != 0,
            else => null,
        };
    }

    pub fn items(v: Value) []const Value {
        return switch (v.inner()) {
            .array => |a| a,
            .tuple => |t| t,
            else => &.{},
        };
    }

    /// The value of a key in a dictionary with string keys.
    pub fn get(v: Value, key: []const u8) ?Value {
        const entries = switch (v.inner()) {
            .dict => |d| d,
            else => return null,
        };
        for (entries) |e| if (e.key.str()) |k| if (std.mem.eql(u8, k, key)) return e.value;
        return null;
    }
};

pub const Variant = struct { signature: []const u8, value: *const Value };
pub const Entry = struct { key: Value, value: Value };

// --- encoding ---------------------------------------------------------------

pub const Encoder = struct {
    out: *std.ArrayList(u8),
    a: std.mem.Allocator,

    fn pad(e: Encoder, n: usize) !void {
        while (e.out.items.len % n != 0) try e.out.append(e.a, 0);
    }

    fn int(e: Encoder, comptime T: type, v: T) !void {
        try e.pad(@sizeOf(T));
        var b: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &b, v, .little);
        try e.out.appendSlice(e.a, &b);
    }

    fn string(e: Encoder, s: []const u8) !void {
        try e.int(u32, @intCast(s.len));
        try e.out.appendSlice(e.a, s);
        try e.out.append(e.a, 0);
    }

    fn signature(e: Encoder, s: []const u8) !void {
        if (s.len > 255) return error.BadSignature;
        try e.out.append(e.a, @intCast(s.len));
        try e.out.appendSlice(e.a, s);
        try e.out.append(e.a, 0);
    }

    /// Encode one complete type of sig (from i) with the value v.
    pub fn value(e: Encoder, sig: []const u8, i: *usize, v: Value) EncodeError!void {
        if (i.* >= sig.len) return error.BadSignature;
        const code = sig[i.*];
        i.* += 1;
        switch (code) {
            'y' => {
                try e.out.append(e.a, @truncate(unsignedOf(v)));
            },
            'b' => try e.int(u32, @intFromBool(v.flag() orelse false)),
            'n' => try e.int(i16, @truncate(signedOf(v))),
            'q' => try e.int(u16, @truncate(unsignedOf(v))),
            'i' => try e.int(i32, @truncate(signedOf(v))),
            'u', 'h' => try e.int(u32, @truncate(unsignedOf(v))),
            'x' => try e.int(i64, signedOf(v)),
            't' => try e.int(u64, unsignedOf(v)),
            'd' => {
                const f: f64 = switch (v.inner()) {
                    .float => |f| f,
                    else => @floatFromInt(signedOf(v)),
                };
                try e.int(u64, @bitCast(f));
            },
            's', 'o' => try e.string(v.str() orelse ""),
            'g' => try e.signature(v.str() orelse ""),
            'v' => {
                const x = switch (v) {
                    .variant => |x| x,
                    else => return error.BadValue,
                };
                try e.signature(x.signature);
                var j: usize = 0;
                try e.value(x.signature, &j, x.value.*);
                if (j != x.signature.len) return error.BadSignature;
            },
            '(' => {
                try e.pad(8);
                const fields = v.items();
                var n: usize = 0;
                while (i.* < sig.len and sig[i.*] != ')') : (n += 1) {
                    try e.value(sig, i, if (n < fields.len) fields[n] else .{ .uint = 0 });
                }
                if (i.* >= sig.len) return error.BadSignature;
                i.* += 1;
            },
            'a' => {
                const elem = i.*;
                const elem_end = try skipType(sig, elem);
                i.* = elem_end;
                try e.int(u32, 0);
                const len_at = e.out.items.len - 4;
                try e.pad(alignOf(sig[elem]));
                const start = e.out.items.len;
                if (sig[elem] == '{') {
                    const entries = switch (v.inner()) {
                        .dict => |d| d,
                        else => &.{},
                    };
                    for (entries) |entry| {
                        try e.pad(8);
                        var j = elem + 1;
                        try e.value(sig, &j, entry.key);
                        try e.value(sig, &j, entry.value);
                    }
                } else if (sig[elem] == 'y' and v.inner() == .bytes) {
                    try e.out.appendSlice(e.a, v.inner().bytes);
                } else {
                    for (v.items()) |item| {
                        var j = elem;
                        try e.value(sig, &j, item);
                    }
                }
                const len: u32 = @intCast(e.out.items.len - start);
                std.mem.writeInt(u32, e.out.items[len_at..][0..4], len, .little);
            },
            else => return error.BadSignature,
        }
    }
};

pub const EncodeError = error{ BadSignature, BadValue, OutOfMemory };

fn signedOf(v: Value) i64 {
    return v.number() orelse 0;
}

fn unsignedOf(v: Value) u64 {
    return switch (v.inner()) {
        .uint => |u| u,
        else => @bitCast(v.number() orelse 0),
    };
}

fn alignOf(code: u8) usize {
    return switch (code) {
        'y', 'g', 'v' => 1,
        'n', 'q' => 2,
        'x', 't', 'd', '(', '{' => 8,
        else => 4,
    };
}

fn skipType(sig: []const u8, start: usize) error{BadSignature}!usize {
    if (start >= sig.len) return error.BadSignature;
    switch (sig[start]) {
        'a' => return skipType(sig, start + 1),
        '(', '{' => {
            const close: u8 = if (sig[start] == '(') ')' else '}';
            var i = start + 1;
            while (i < sig.len and sig[i] != close) i = try skipType(sig, i);
            if (i >= sig.len) return error.BadSignature;
            return i + 1;
        },
        else => return start + 1,
    }
}

/// Encode values by a signature (a body).
pub fn encodeBody(a: std.mem.Allocator, out: *std.ArrayList(u8), sig: []const u8, args: []const Value) EncodeError!void {
    const e: Encoder = .{ .out = out, .a = a };
    var i: usize = 0;
    var n: usize = 0;
    while (i < sig.len) : (n += 1) {
        if (n >= args.len) return error.BadValue;
        try e.value(sig, &i, args[n]);
    }
}

pub const Header = struct {
    kind: Kind,
    flags: u8 = 0,
    serial: u32 = 0,
    path: []const u8 = "",
    interface: []const u8 = "",
    member: []const u8 = "",
    error_name: []const u8 = "",
    reply_serial: u32 = 0,
    destination: []const u8 = "",
    sender: []const u8 = "",
    signature: []const u8 = "",
};

/// A complete message (header and body) in the native little-endian order,
/// appended to out.
pub fn encodeMessage(a: std.mem.Allocator, out: *std.ArrayList(u8), h: Header, args: []const Value) EncodeError!void {
    if (out.items.len % 8 == 0) return encodeAligned(a, out, h, args);
    // Alignment is relative to the message start: encode apart, then copy.
    var one: std.ArrayList(u8) = .empty;
    defer one.deinit(a);
    try encodeAligned(a, &one, h, args);
    try out.appendSlice(a, one.items);
}

fn encodeAligned(a: std.mem.Allocator, out: *std.ArrayList(u8), h: Header, args: []const Value) EncodeError!void {
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(a);
    try encodeBody(a, &body, h.signature, args);
    const start = out.items.len;
    const e: Encoder = .{ .out = out, .a = a };
    try out.appendSlice(a, &.{ 'l', @intFromEnum(h.kind), h.flags, 1 });
    try e.int(u32, @intCast(body.items.len));
    try e.int(u32, h.serial);
    try e.int(u32, 0);
    const fields_start = out.items.len;
    const strings = [_]struct { code: u8, sig: []const u8, value: []const u8 }{
        .{ .code = 1, .sig = "o", .value = h.path },
        .{ .code = 2, .sig = "s", .value = h.interface },
        .{ .code = 3, .sig = "s", .value = h.member },
        .{ .code = 4, .sig = "s", .value = h.error_name },
        .{ .code = 6, .sig = "s", .value = h.destination },
        .{ .code = 7, .sig = "s", .value = h.sender },
        .{ .code = 8, .sig = "g", .value = h.signature },
    };
    for (strings) |f| {
        if (f.value.len == 0) continue;
        try e.pad(8);
        try out.append(a, f.code);
        try e.signature(f.sig);
        if (f.sig[0] == 'g') try e.signature(f.value) else try e.string(f.value);
    }
    if (h.reply_serial != 0) {
        try e.pad(8);
        try out.append(a, 5);
        try e.signature("u");
        try e.int(u32, h.reply_serial);
    }
    const fields_len: u32 = @intCast(out.items.len - fields_start);
    std.mem.writeInt(u32, out.items[start + 12 ..][0..4], fields_len, .little);
    try e.pad(8);
    try out.appendSlice(a, body.items);
}

// --- decoding ---------------------------------------------------------------

pub const Message = struct {
    kind: Kind,
    flags: u8 = 0,
    serial: u32 = 0,
    reply_serial: u32 = 0,
    path: []const u8 = "",
    interface: []const u8 = "",
    member: []const u8 = "",
    error_name: []const u8 = "",
    destination: []const u8 = "",
    sender: []const u8 = "",
    signature: []const u8 = "",
    body: []const Value = &.{},

    pub fn arg(m: *const Message, i: usize) Value {
        return if (i < m.body.len) m.body[i] else .{ .uint = 0 };
    }

    pub fn is(m: *const Message, interface: []const u8, member: []const u8) bool {
        return std.mem.eql(u8, m.interface, interface) and std.mem.eql(u8, m.member, member);
    }

    /// The first argument of an error reply (its text), if any.
    pub fn errorText(m: *const Message) []const u8 {
        return if (m.body.len > 0) m.body[0].str() orelse "" else "";
    }
};

pub const DecodeError = error{ Truncated, BadSignature, BigEndian, TooLarge, OutOfMemory };

const Reader = struct {
    bytes: []const u8,
    at: usize,
    a: std.mem.Allocator,
    depth: u32 = 0,

    fn align_(r: *Reader, n: usize) !void {
        r.at += (n - r.at % n) % n;
        if (r.at > r.bytes.len) return error.Truncated;
    }

    fn take(r: *Reader, n: usize) ![]const u8 {
        if (n > r.bytes.len or r.at > r.bytes.len - n) return error.Truncated;
        defer r.at += n;
        return r.bytes[r.at..][0..n];
    }

    fn int(r: *Reader, comptime T: type) !T {
        try r.align_(@sizeOf(T));
        return std.mem.readInt(T, (try r.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }

    fn value(r: *Reader, sig: []const u8, i: *usize) DecodeError!Value {
        if (i.* >= sig.len) return error.BadSignature;
        if (r.depth > 64) return error.BadSignature;
        r.depth += 1;
        defer r.depth -= 1;
        const code = sig[i.*];
        i.* += 1;
        switch (code) {
            'y' => return .{ .uint = (try r.take(1))[0] },
            'b' => return .{ .boolean = try r.int(u32) != 0 },
            'n' => return .{ .int = try r.int(i16) },
            'q' => return .{ .uint = try r.int(u16) },
            'i' => return .{ .int = try r.int(i32) },
            'u', 'h' => return .{ .uint = try r.int(u32) },
            'x' => return .{ .int = try r.int(i64) },
            't' => return .{ .uint = try r.int(u64) },
            'd' => return .{ .float = @bitCast(try r.int(u64)) },
            's', 'o' => {
                const n = try r.int(u32);
                const s = try r.take(n);
                _ = try r.take(1);
                return .{ .string = s };
            },
            'g' => {
                const n = (try r.take(1))[0];
                const s = try r.take(n);
                _ = try r.take(1);
                return .{ .string = s };
            },
            'v' => {
                const n = (try r.take(1))[0];
                const s = try r.take(n);
                _ = try r.take(1);
                var j: usize = 0;
                const inner = try r.a.create(Value);
                inner.* = try r.value(s, &j);
                if (j != s.len) return error.BadSignature;
                return .{ .variant = .{ .signature = s, .value = inner } };
            },
            '(' => {
                try r.align_(8);
                var list: std.ArrayList(Value) = .empty;
                while (i.* < sig.len and sig[i.*] != ')') try list.append(r.a, try r.value(sig, i));
                if (i.* >= sig.len) return error.BadSignature;
                i.* += 1;
                return .{ .tuple = list.items };
            },
            'a' => {
                const n = try r.int(u32);
                if (n > 64 << 20) return error.TooLarge;
                const elem = i.*;
                const elem_end = try skipType(sig, elem);
                i.* = elem_end;
                try r.align_(alignOf(sig[elem]));
                if (n > r.bytes.len or r.at > r.bytes.len - n) return error.Truncated;
                const end = r.at + n;
                if (sig[elem] == 'y') {
                    const bytes = try r.take(n);
                    return .{ .bytes = bytes };
                }
                if (sig[elem] == '{') {
                    var entries: std.ArrayList(Entry) = .empty;
                    while (r.at < end) {
                        try r.align_(8);
                        var j = elem + 1;
                        const k = try r.value(sig, &j);
                        const v = try r.value(sig, &j);
                        try entries.append(r.a, .{ .key = k, .value = v });
                    }
                    return .{ .dict = entries.items };
                }
                var list: std.ArrayList(Value) = .empty;
                while (r.at < end) {
                    var j = elem;
                    try list.append(r.a, try r.value(sig, &j));
                }
                return .{ .array = list.items };
            },
            else => return error.BadSignature,
        }
    }
};

/// The size of the first complete message in bytes, or null when more
/// bytes are needed.
pub fn messageSize(bytes: []const u8) DecodeError!?usize {
    if (bytes.len < 16) return null;
    if (bytes[0] != 'l') return error.BigEndian;
    const body_len = std.mem.readInt(u32, bytes[4..8], .little);
    const fields_len = std.mem.readInt(u32, bytes[12..16], .little);
    if (body_len > 128 << 20 or fields_len > 1 << 20) return error.TooLarge;
    const header_end = 16 + @as(usize, fields_len);
    const total = header_end + (8 - header_end % 8) % 8 + body_len;
    return if (bytes.len >= total) total else null;
}

pub fn decode(a: std.mem.Allocator, bytes: []const u8) DecodeError!Message {
    const total = (try messageSize(bytes)) orelse return error.Truncated;
    const fields_len = std.mem.readInt(u32, bytes[12..16], .little);
    const header_end = 16 + @as(usize, fields_len);
    const body_start = header_end + (8 - header_end % 8) % 8;
    var m: Message = .{
        .kind = @enumFromInt(bytes[1]),
        .flags = bytes[2],
        .serial = std.mem.readInt(u32, bytes[8..12], .little),
    };
    var r: Reader = .{ .bytes = bytes[0..header_end], .at = 16, .a = a };
    while (r.at < header_end) {
        try r.align_(8);
        if (r.at >= header_end) break;
        const code = (try r.take(1))[0];
        var i: usize = 0;
        const v = try r.value("v", &i);
        switch (code) {
            1 => m.path = v.str() orelse "",
            2 => m.interface = v.str() orelse "",
            3 => m.member = v.str() orelse "",
            4 => m.error_name = v.str() orelse "",
            5 => m.reply_serial = @intCast(@as(u64, @bitCast(v.number() orelse 0)) & 0xffff_ffff),
            6 => m.destination = v.str() orelse "",
            7 => m.sender = v.str() orelse "",
            8 => m.signature = v.str() orelse "",
            else => {},
        }
    }
    var list: std.ArrayList(Value) = .empty;
    var br: Reader = .{ .bytes = bytes[body_start..total], .at = 0, .a = a };
    var i: usize = 0;
    while (i < m.signature.len) try list.append(a, try br.value(m.signature, &i));
    m.body = list.items;
    return m;
}

// --- the connection ---------------------------------------------------------

/// Called with the reply (kind .ret) or the error (kind .err) of a call.
pub const ReplyFn = *const fn (context: *anyopaque, bus: *Bus, reply: *const Message) void;
/// Called with a matching signal.
pub const SignalFn = *const fn (context: *anyopaque, bus: *Bus, signal: *const Message) void;

pub const Call = struct {
    destination: []const u8,
    path: []const u8,
    interface: []const u8,
    member: []const u8,
    signature: []const u8 = "",
    args: []const Value = &.{},
};

/// Local filter of a signal handler ("": any).
pub const Match = struct {
    sender: []const u8 = "",
    path: []const u8 = "",
    interface: []const u8 = "",
    member: []const u8 = "",
};

pub const Prop = struct { signature: []const u8, value: Value };
pub const PropName = struct { interface: []const u8, name: []const u8 };

/// An exported object. Strings must live as long as the export.
pub const Object = struct {
    path: []const u8,
    context: *anyopaque,
    /// The <interface> elements of the introspection data.
    xml: []const u8 = "",
    /// Handle a method call; return false when the method is unknown.
    method: *const fn (context: *anyopaque, bus: *Bus, call: *const Message) bool,
    /// Return the value of a property (null: unknown).
    get: ?*const fn (context: *anyopaque, a: std.mem.Allocator, interface: []const u8, name: []const u8) ?Prop = null,
    /// The properties that GetAll returns.
    props: []const PropName = &.{},
};

const Pending = struct { serial: u32, context: *anyopaque, done: ReplyFn };
const Watch = struct { match: Match, context: *anyopaque, handler: SignalFn };

pub const Bus = struct {
    gpa: std.mem.Allocator,
    loop: *loop_mod.Loop,
    fd: i32 = -1,
    handler: loop_mod.Handler = undefined,
    state: enum { closed, auth, ready } = .closed,
    serial: u32 = 0,
    in: std.ArrayList(u8) = .empty,
    in_pos: usize = 0,
    out: std.ArrayList(u8) = .empty,
    out_pos: usize = 0,
    writing: bool = false,
    unique: [64]u8 = undefined,
    unique_len: usize = 0,
    pending: std.ArrayList(Pending) = .empty,
    watches: std.ArrayList(Watch) = .empty,
    objects: std.ArrayList(Object) = .empty,
    /// Decoded values of the message in dispatch.
    scratch: std.heap.ArenaAllocator,
    /// Called once when the connection is ready (Hello answered).
    ready_hook: ?*const fn (context: *anyopaque, bus: *Bus) void = null,
    ready_context: *anyopaque = undefined,

    pub fn init(gpa: std.mem.Allocator, loop: *loop_mod.Loop) Bus {
        return .{ .gpa = gpa, .loop = loop, .scratch = .init(gpa) };
    }

    pub fn deinit(b: *Bus) void {
        b.close();
        b.in.deinit(b.gpa);
        b.out.deinit(b.gpa);
        b.pending.deinit(b.gpa);
        b.watches.deinit(b.gpa);
        b.objects.deinit(b.gpa);
        b.scratch.deinit();
    }

    pub fn connected(b: *const Bus) bool {
        return b.state != .closed;
    }

    pub fn uniqueName(b: *const Bus) []const u8 {
        return b.unique[0..b.unique_len];
    }

    /// Connect to a bus address ("unix:path=..." or "unix:abstract=...").
    /// The bus must not move after open.
    pub fn open(b: *Bus, address: []const u8) !void {
        var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
        const len = try parseAddress(address, &addr.path);
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(rc) != .SUCCESS) return error.Socket;
        const fd: i32 = @intCast(rc);
        errdefer _ = linux.close(fd);
        const socklen: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + len);
        if (linux.errno(linux.connect(fd, @ptrCast(&addr), socklen)) != .SUCCESS) return error.Connect;
        const fl = linux.fcntl(fd, linux.F.GETFL, 0);
        _ = linux.fcntl(fd, linux.F.SETFL, fl | @as(usize, @as(u32, @bitCast(linux.O{ .NONBLOCK = true }))));
        // AUTH EXTERNAL with the uid in hex digits of its decimal text.
        var uid_text: [16]u8 = undefined;
        const uid = std.fmt.bufPrint(&uid_text, "{d}", .{linux.getuid()}) catch unreachable;
        var line: [80]u8 = undefined;
        var w: std.Io.Writer = .fixed(&line);
        w.writeAll("\x00AUTH EXTERNAL ") catch unreachable;
        for (uid) |ch| w.print("{x:0>2}", .{ch}) catch unreachable;
        w.writeAll("\r\n") catch unreachable;
        const auth = w.buffered();
        if (linux.errno(linux.write(fd, auth.ptr, auth.len)) != .SUCCESS) return error.Write;
        b.fd = fd;
        b.state = .auth;
        b.handler = .{ .context = b, .ready = onReady };
        try b.loop.add(fd, linux.EPOLL.IN | linux.EPOLL.RDHUP, &b.handler);
        try b.call(.{
            .destination = "org.freedesktop.DBus",
            .path = "/org/freedesktop/DBus",
            .interface = "org.freedesktop.DBus",
            .member = "Hello",
        }, b, onHello);
    }

    pub fn close(b: *Bus) void {
        if (b.fd < 0) return;
        b.loop.remove(b.fd);
        _ = linux.close(b.fd);
        b.fd = -1;
        b.state = .closed;
        b.in.clearRetainingCapacity();
        b.in_pos = 0;
        b.out.clearRetainingCapacity();
        b.out_pos = 0;
        b.pending.clearRetainingCapacity();
    }

    // --- sending ----------------------------------------------------------

    fn nextSerial(b: *Bus) u32 {
        b.serial +%= 1;
        if (b.serial == 0) b.serial = 1;
        return b.serial;
    }

    /// Queue a message; returns its serial.
    pub fn send(b: *Bus, header: Header, args: []const Value) !u32 {
        if (b.fd < 0) return error.NotConnected;
        var h = header;
        h.serial = b.nextSerial();
        const before = b.out.items.len;
        encodeMessage(b.gpa, &b.out, h, args) catch |err| {
            b.out.shrinkRetainingCapacity(before);
            return err;
        };
        if (b.state == .ready) b.flush();
        return h.serial;
    }

    /// A method call. done: null for no reply.
    pub fn call(b: *Bus, c: Call, context: *anyopaque, done: ?ReplyFn) !void {
        const serial = try b.send(.{
            .kind = .call,
            .flags = if (done == null) flag_no_reply else 0,
            .destination = c.destination,
            .path = c.path,
            .interface = c.interface,
            .member = c.member,
            .signature = c.signature,
        }, c.args);
        if (done) |d| try b.pending.append(b.gpa, .{ .serial = serial, .context = context, .done = d });
    }

    /// A method call to the bus daemon.
    pub fn daemon(b: *Bus, member: []const u8, signature: []const u8, args: []const Value, context: *anyopaque, done: ?ReplyFn) !void {
        try b.call(.{
            .destination = "org.freedesktop.DBus",
            .path = "/org/freedesktop/DBus",
            .interface = "org.freedesktop.DBus",
            .member = member,
            .signature = signature,
            .args = args,
        }, context, done);
    }

    pub fn requestName(b: *Bus, name: []const u8, flags: u32, context: *anyopaque, done: ?ReplyFn) !void {
        try b.daemon("RequestName", "su", &.{ .{ .string = name }, .{ .uint = flags } }, context, done);
    }

    pub fn releaseName(b: *Bus, name: []const u8) void {
        b.daemon("ReleaseName", "s", &.{.{ .string = name }}, b, null) catch {};
    }

    /// Ask the daemon to route the signals of a match rule to us.
    pub fn addMatch(b: *Bus, rule: []const u8) !void {
        try b.daemon("AddMatch", "s", &.{.{ .string = rule }}, b, null);
    }

    /// Call handler for every received signal that matches (local filter).
    pub fn watch(b: *Bus, match: Match, context: *anyopaque, handler: SignalFn) !void {
        try b.watches.append(b.gpa, .{ .match = match, .context = context, .handler = handler });
    }

    pub fn unwatch(b: *Bus, context: *anyopaque) void {
        var i: usize = 0;
        while (i < b.watches.items.len) {
            if (b.watches.items[i].context == context) _ = b.watches.orderedRemove(i) else i += 1;
        }
    }

    pub fn signal(b: *Bus, path: []const u8, interface: []const u8, member: []const u8, signature: []const u8, args: []const Value) !void {
        _ = try b.send(.{ .kind = .signal, .path = path, .interface = interface, .member = member, .signature = signature }, args);
    }

    /// Reply to a method call (nothing when the caller expects no reply).
    pub fn reply(b: *Bus, to: *const Message, signature: []const u8, args: []const Value) void {
        if (to.flags & flag_no_reply != 0) return;
        _ = b.send(.{ .kind = .ret, .reply_serial = to.serial, .destination = to.sender, .signature = signature }, args) catch |err| {
            std.debug.print(
                "calico-shell: dbus reply to {s}.{s} failed: {s}\n",
                .{ to.interface, to.member, @errorName(err) },
            );
        };
    }

    pub fn replyError(b: *Bus, to: *const Message, name: []const u8, text: []const u8) void {
        if (to.flags & flag_no_reply != 0) return;
        _ = b.send(.{ .kind = .err, .reply_serial = to.serial, .destination = to.sender, .error_name = name, .signature = "s" }, &.{.{ .string = text }}) catch {};
    }

    pub fn exportObject(b: *Bus, object: Object) !void {
        try b.objects.append(b.gpa, object);
    }

    pub fn unexport(b: *Bus, path: []const u8) void {
        for (b.objects.items, 0..) |o, i| if (std.mem.eql(u8, o.path, path)) {
            _ = b.objects.orderedRemove(i);
            return;
        };
    }

    /// Forget the reply callbacks of a context (its owner goes away).
    pub fn cancel(b: *Bus, context: *anyopaque) void {
        var i: usize = 0;
        while (i < b.pending.items.len) {
            if (b.pending.items[i].context == context) _ = b.pending.orderedRemove(i) else i += 1;
        }
    }

    fn flush(b: *Bus) void {
        while (b.out_pos < b.out.items.len) {
            const rest = b.out.items[b.out_pos..];
            const rc = linux.write(b.fd, rest.ptr, rest.len);
            switch (linux.errno(rc)) {
                .SUCCESS => b.out_pos += rc,
                .INTR => continue,
                .AGAIN => break,
                else => {
                    std.debug.print("calico-shell: dbus write failed\n", .{});
                    b.close();
                    return;
                },
            }
        }
        if (b.out_pos == b.out.items.len) {
            b.out.clearRetainingCapacity();
            b.out_pos = 0;
        } else if (b.out_pos >= 16384) {
            const left = b.out.items[b.out_pos..];
            for (left, 0..) |byte, idx| b.out.items[idx] = byte;
            b.out.shrinkRetainingCapacity(left.len);
            b.out_pos = 0;
        }
        const left_len = b.out.items.len - b.out_pos;
        const want = left_len > 0;
        if (want != b.writing) {
            b.writing = want;
            const out_ev: u32 = if (want) linux.EPOLL.OUT else 0;
            var ev: linux.epoll_event = .{
                .events = linux.EPOLL.IN | linux.EPOLL.RDHUP | out_ev,
                .data = .{ .ptr = @intFromPtr(&b.handler) },
            };
            _ = linux.epoll_ctl(b.loop.fd, linux.EPOLL.CTL_MOD, b.fd, &ev);
        }
        if (b.out.capacity > 256 << 10 and left_len == 0) b.out.clearAndFree(b.gpa);
    }

    // --- receiving --------------------------------------------------------

    fn readAll(b: *Bus) bool {
        while (true) {
            b.in.ensureUnusedCapacity(b.gpa, 16 << 10) catch return false;
            const space = b.in.unusedCapacitySlice();
            const rc = linux.read(b.fd, space.ptr, space.len);
            switch (linux.errno(rc)) {
                .SUCCESS => {
                    if (rc == 0) return false;
                    b.in.items.len += rc;
                },
                .INTR => continue,
                .AGAIN => return true,
                else => return false,
            }
        }
    }

    fn authLine(b: *Bus) void {
        const avail = b.in.items[b.in_pos..];
        const end = std.mem.indexOf(u8, avail, "\r\n") orelse return;
        const line = avail[0..end];
        if (!std.mem.startsWith(u8, line, "OK ")) {
            std.debug.print("calico-shell: dbus authentication failed: {s}\n", .{line});
            b.close();
            return;
        }
        b.in_pos += end + 2;
        if (b.in_pos == b.in.items.len) {
            b.in.clearRetainingCapacity();
            b.in_pos = 0;
        }
        const begin = "BEGIN\r\n";
        if (linux.errno(linux.write(b.fd, begin, begin.len)) != .SUCCESS) {
            b.close();
            return;
        }
        b.state = .ready;
        b.flush();
    }

    fn receive(b: *Bus) void {
        while (b.fd >= 0) {
            const bytes = b.in.items[b.in_pos..];
            const size = messageSize(bytes) catch |err| {
                std.debug.print("calico-shell: dbus stream error: {s}\n", .{@errorName(err)});
                b.close();
                return;
            } orelse break;
            defer _ = b.scratch.reset(.{ .retain_with_limit = 8 << 10 });
            if (decode(b.scratch.allocator(), bytes[0..size])) |m| {
                b.dispatch(&m);
            } else |err| {
                std.debug.print("calico-shell: dbus message dropped: {s}\n", .{@errorName(err)});
            }
            b.in_pos += size;
        }
        if (b.fd < 0) return;
        if (b.in_pos == b.in.items.len) {
            b.in.clearRetainingCapacity();
            b.in_pos = 0;
            if (b.in.capacity > 128 << 10) b.in.clearAndFree(b.gpa);
        } else if (b.in_pos >= 16384) {
            const rest = b.in.items[b.in_pos..];
            for (rest, 0..) |byte, idx| b.in.items[idx] = byte;
            b.in.shrinkRetainingCapacity(rest.len);
            b.in_pos = 0;
        }
    }

    fn dispatch(b: *Bus, m: *const Message) void {
        switch (m.kind) {
            .ret, .err => {
                for (b.pending.items, 0..) |p, i| if (p.serial == m.reply_serial) {
                    _ = b.pending.orderedRemove(i);
                    p.done(p.context, b, m);
                    return;
                };
            },
            .signal => {
                var i: usize = 0;
                while (i < b.watches.items.len) : (i += 1) {
                    const w = b.watches.items[i];
                    if (matches(w.match, m)) w.handler(w.context, b, m);
                }
            },
            .call => b.dispatchCall(m),
            else => {},
        }
    }

    fn dispatchCall(b: *Bus, m: *const Message) void {
        const eql = std.mem.eql;
        if (eql(u8, m.interface, "org.freedesktop.DBus.Peer")) {
            if (eql(u8, m.member, "Ping")) return b.reply(m, "", &.{});
        }
        const object = b.find(m.path) orelse {
            if (m.is("org.freedesktop.DBus.Introspectable", "Introspect")) return b.introspect(m, null);
            return b.replyError(m, "org.freedesktop.DBus.Error.UnknownObject", "no such object");
        };
        if (m.is("org.freedesktop.DBus.Introspectable", "Introspect")) return b.introspect(m, object);
        if (eql(u8, m.interface, "org.freedesktop.DBus.Properties")) return b.properties(m, object);
        if (!object.method(object.context, b, m)) b.replyError(m, "org.freedesktop.DBus.Error.UnknownMethod", "unknown method");
    }

    fn find(b: *Bus, path: []const u8) ?Object {
        for (b.objects.items) |o| if (std.mem.eql(u8, o.path, path)) return o;
        return null;
    }

    fn introspect(b: *Bus, m: *const Message, object: ?Object) void {
        const a = b.scratch.allocator();
        var xml: std.ArrayList(u8) = .empty;
        xml.appendSlice(a,
            \\<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
            \\<node>
            \\<interface name="org.freedesktop.DBus.Introspectable"><method name="Introspect"><arg name="xml" type="s" direction="out"/></method></interface>
            \\<interface name="org.freedesktop.DBus.Peer"><method name="Ping"/></interface>
            \\
        ) catch return;
        if (object) |o| {
            xml.appendSlice(a,
                \\<interface name="org.freedesktop.DBus.Properties"><method name="Get"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method><method name="GetAll"><arg type="s" direction="in"/><arg type="a{sv}" direction="out"/></method><method name="Set"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="in"/></method><signal name="PropertiesChanged"><arg type="s"/><arg type="a{sv}"/><arg type="as"/></signal></interface>
                \\
            ) catch return;
            xml.appendSlice(a, o.xml) catch return;
        }
        // Child nodes: the next path element of every deeper object.
        var seen: std.ArrayList([]const u8) = .empty;
        const base = if (std.mem.eql(u8, m.path, "/")) "" else m.path;
        for (b.objects.items) |o| {
            if (o.path.len <= base.len + 1 or !std.mem.startsWith(u8, o.path, base) or o.path[base.len] != '/') continue;
            const rest = o.path[base.len + 1 ..];
            const child = rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse rest.len];
            var dup = false;
            for (seen.items) |s| dup = dup or std.mem.eql(u8, s, child);
            if (dup) continue;
            seen.append(a, child) catch return;
            xml.print(a, "<node name=\"{s}\"/>\n", .{child}) catch return;
        }
        xml.appendSlice(a, "</node>\n") catch return;
        b.reply(m, "s", &.{.{ .string = xml.items }});
    }

    fn properties(b: *Bus, m: *const Message, o: Object) void {
        const a = b.scratch.allocator();
        const iface = m.arg(0).str() orelse "";
        if (std.mem.eql(u8, m.member, "Get")) {
            const name = m.arg(1).str() orelse "";
            const getter = o.get orelse return b.replyError(m, "org.freedesktop.DBus.Error.UnknownProperty", "no properties");
            const p = getter(o.context, a, iface, name) orelse return b.replyError(m, "org.freedesktop.DBus.Error.UnknownProperty", "unknown property");
            const inner = a.create(Value) catch return;
            inner.* = p.value;
            return b.reply(m, "v", &.{.{ .variant = .{ .signature = p.signature, .value = inner } }});
        }
        if (std.mem.eql(u8, m.member, "GetAll")) {
            var entries: std.ArrayList(Entry) = .empty;
            if (o.get) |getter| for (o.props) |pn| {
                if (iface.len > 0 and !std.mem.eql(u8, pn.interface, iface)) continue;
                const p = getter(o.context, a, pn.interface, pn.name) orelse continue;
                const inner = a.create(Value) catch return;
                inner.* = p.value;
                entries.append(a, .{ .key = .{ .string = pn.name }, .value = .{ .variant = .{ .signature = p.signature, .value = inner } } }) catch return;
            };
            return b.reply(m, "a{sv}", &.{.{ .dict = entries.items }});
        }
        if (std.mem.eql(u8, m.member, "Set")) return b.replyError(m, "org.freedesktop.DBus.Error.PropertyReadOnly", "read-only property");
        b.replyError(m, "org.freedesktop.DBus.Error.UnknownMethod", "unknown method");
    }

    /// Emit org.freedesktop.DBus.Properties.PropertiesChanged.
    pub fn propertiesChanged(b: *Bus, path: []const u8, interface: []const u8, changed: []const Entry) void {
        b.signal(path, "org.freedesktop.DBus.Properties", "PropertiesChanged", "sa{sv}as", &.{
            .{ .string = interface }, .{ .dict = changed }, .{ .array = &.{} },
        }) catch {};
    }
};

fn matches(w: Match, m: *const Message) bool {
    const eql = std.mem.eql;
    if (w.sender.len > 0 and !eql(u8, w.sender, m.sender)) return false;
    if (w.path.len > 0 and !eql(u8, w.path, m.path)) return false;
    if (w.interface.len > 0 and !eql(u8, w.interface, m.interface)) return false;
    if (w.member.len > 0 and !eql(u8, w.member, m.member)) return false;
    return true;
}

fn busOf(context: *anyopaque) *Bus {
    return @ptrCast(@alignCast(context));
}

fn onHello(context: *anyopaque, b: *Bus, m: *const Message) void {
    _ = context;
    if (m.kind != .ret) {
        std.debug.print("calico-shell: dbus Hello failed: {s}\n", .{m.error_name});
        b.close();
        return;
    }
    const name = m.arg(0).str() orelse "";
    b.unique_len = @min(name.len, b.unique.len);
    @memcpy(b.unique[0..b.unique_len], name[0..b.unique_len]);
    if (b.ready_hook) |hook| hook(b.ready_context, b);
}

fn onReady(context: *anyopaque, events: u32) void {
    const b = busOf(context);
    if (b.fd < 0) return;
    if (events & linux.EPOLL.OUT != 0 and b.state == .ready) b.flush();
    if (b.fd < 0) return;
    if (events & (linux.EPOLL.IN | linux.EPOLL.HUP | linux.EPOLL.RDHUP | linux.EPOLL.ERR) == 0) return;
    const open = b.readAll();
    if (b.state == .auth) b.authLine();
    if (b.state == .ready) b.receive();
    if (!open and b.fd >= 0) {
        std.debug.print("calico-shell: the dbus connection closed\n", .{});
        b.close();
    }
}

/// Copy the socket path of the first unix address into path; returns the
/// length used in sockaddr_un (abstract names start with a zero byte).
pub fn parseAddress(address: []const u8, path: []u8) !usize {
    var list = std.mem.tokenizeScalar(u8, address, ';');
    while (list.next()) |one| {
        if (!std.mem.startsWith(u8, one, "unix:")) continue;
        var keys = std.mem.tokenizeScalar(u8, one["unix:".len..], ',');
        while (keys.next()) |kv| {
            const eq = std.mem.indexOfScalar(u8, kv, '=') orelse continue;
            const key = kv[0..eq];
            const abstract = std.mem.eql(u8, key, "abstract");
            if (!abstract and !std.mem.eql(u8, key, "path")) continue;
            var n: usize = @intFromBool(abstract);
            var i: usize = eq + 1;
            while (i < kv.len) : (i += 1) {
                if (n + 1 >= path.len) return error.UnsupportedAddress;
                var ch = kv[i];
                if (ch == '%' and i + 2 < kv.len) {
                    ch = std.fmt.parseInt(u8, kv[i + 1 .. i + 3], 16) catch return error.UnsupportedAddress;
                    i += 2;
                }
                path[n] = ch;
                n += 1;
            }
            if (abstract) path[0] = 0;
            return n + @intFromBool(!abstract);
        }
    }
    return error.UnsupportedAddress;
}

/// Blocking D-Bus client for worker threads (reuses the shared wire codec).
pub const SyncBus = struct {
    fd: i32,
    serial: u32 = 0,
    in: std.ArrayList(u8) = .empty,
    in_pos: usize = 0,

    pub fn open(a: std.mem.Allocator, address: []const u8) !SyncBus {
        var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
        const len = try parseAddress(address, &addr.path);
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(rc) != .SUCCESS) return error.Socket;
        const fd: i32 = @intCast(rc);
        errdefer _ = linux.close(fd);
        const tv: linux.timeval = .{ .sec = 2, .usec = 0 };
        const t = std.mem.asBytes(&tv);
        _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.RCVTIMEO, t.ptr, t.len);
        _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.SNDTIMEO, t.ptr, t.len);
        const socklen: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + len);
        if (linux.errno(linux.connect(fd, @ptrCast(&addr), socklen)) != .SUCCESS) {
            return error.Connect;
        }
        var uid_text: [16]u8 = undefined;
        const uid = std.fmt.bufPrint(&uid_text, "{d}", .{linux.getuid()}) catch unreachable;
        var line: [80]u8 = undefined;
        var w: std.Io.Writer = .fixed(&line);
        w.writeAll("\x00AUTH EXTERNAL ") catch unreachable;
        for (uid) |ch| w.print("{x:0>2}", .{ch}) catch unreachable;
        w.writeAll("\r\n") catch unreachable;
        try writeAllFd(fd, w.buffered());
        var bus: SyncBus = .{ .fd = fd };
        while (std.mem.indexOf(u8, bus.in.items[bus.in_pos..], "\r\n") == null) {
            try bus.readChunk(a);
        }
        const avail = bus.in.items[bus.in_pos..];
        const nl = std.mem.indexOf(u8, avail, "\r\n").?;
        if (!std.mem.startsWith(u8, avail[0..nl], "OK ")) return error.AuthFailed;
        bus.in_pos += nl + 2;
        try writeAllFd(fd, "BEGIN\r\n");
        _ = try bus.call(a, .{
            .destination = "org.freedesktop.DBus",
            .path = "/org/freedesktop/DBus",
            .interface = "org.freedesktop.DBus",
            .member = "Hello",
        });
        return bus;
    }

    pub fn close(b: *SyncBus) void {
        if (b.fd >= 0) _ = linux.close(b.fd);
        b.fd = -1;
    }

    pub fn setTimeoutSec(b: *SyncBus, sec: i64) void {
        if (b.fd < 0) return;
        const tv: linux.timeval = .{ .sec = sec, .usec = 0 };
        const t = std.mem.asBytes(&tv);
        _ = linux.setsockopt(b.fd, linux.SOL.SOCKET, linux.SO.RCVTIMEO, t.ptr, t.len);
    }

    pub fn nextMessage(b: *SyncBus, a: std.mem.Allocator) !Message {
        while (true) {
            const avail = b.in.items[b.in_pos..];
            if (try messageSize(avail)) |sz| {
                const msg = try decode(a, avail[0..sz]);
                b.in_pos += sz;
                if (b.in_pos == b.in.items.len) {
                    b.in = .empty;
                    b.in_pos = 0;
                }
                return msg;
            }
            try b.readChunk(a);
        }
    }

    pub fn call(b: *SyncBus, a: std.mem.Allocator, c_req: Call) !Message {
        b.serial +%= 1;
        if (b.serial == 0) b.serial = 1;
        var out: std.ArrayList(u8) = .empty;
        try encodeMessage(a, &out, .{
            .kind = .call,
            .serial = b.serial,
            .destination = c_req.destination,
            .path = c_req.path,
            .interface = c_req.interface,
            .member = c_req.member,
            .signature = c_req.signature,
        }, c_req.args);
        try writeAllFd(b.fd, out.items);
        while (true) {
            const avail = b.in.items[b.in_pos..];
            if (try messageSize(avail)) |sz| {
                const msg = try decode(a, avail[0..sz]);
                b.in_pos += sz;
                if (b.in_pos == b.in.items.len) {
                    b.in = .empty;
                    b.in_pos = 0;
                }
                if ((msg.kind == .ret or msg.kind == .err) and msg.reply_serial == b.serial) {
                    if (msg.kind == .err) return error.DbusError;
                    return msg;
                }
                continue;
            }
            try b.readChunk(a);
        }
    }

    fn readChunk(b: *SyncBus, a: std.mem.Allocator) !void {
        if (b.in.items.len > 0 and b.in.items.len + 4096 > b.in.capacity) {
            const unread = b.in.items[b.in_pos..];
            const nb = try a.alloc(u8, unread.len + 4096);
            var w = std.Io.Writer.fixed(nb);
            w.writeAll(unread) catch unreachable;
            var list = std.ArrayList(u8).initBuffer(nb);
            list.items.len = unread.len;
            b.in = list;
            b.in_pos = 0;
        }
        try b.in.ensureUnusedCapacity(a, 4096);
        const space = b.in.unusedCapacitySlice();
        const rc = linux.read(b.fd, space.ptr, space.len);
        if (linux.errno(rc) != .SUCCESS or rc == 0) return error.Read;
        b.in.items.len += rc;
    }
};

fn writeAllFd(fd: i32, bytes: []const u8) !void {
    var done: usize = 0;
    while (done < bytes.len) {
        const rc = linux.write(fd, bytes[done..].ptr, bytes.len - done);
        const e = linux.errno(rc);
        if (e == .INTR) continue;
        if (e != .SUCCESS or rc == 0) return error.Write;
        done += rc;
    }
}

/// A variant value in an arena.
pub fn variant(a: std.mem.Allocator, signature: []const u8, value: Value) !Value {
    const inner = try a.create(Value);
    inner.* = value;
    return .{ .variant = .{ .signature = signature, .value = inner } };
}

// --- tests --------------------------------------------------------------------

test "encode a message and decode it back" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    const hints = [_]Entry{
        .{ .key = .{ .string = "urgency" }, .value = try variant(a, "y", .{ .uint = 2 }) },
        .{ .key = .{ .string = "image-data" }, .value = try variant(a, "(iiibiiay)", .{ .tuple = &.{
            .{ .int = 2 }, .{ .int = 1 }, .{ .int = 8 }, .{ .boolean = true }, .{ .int = 8 }, .{ .int = 4 }, .{ .bytes = "\x01\x02\x03\x04\x05\x06\x07\x08" },
        } }) },
    };
    try encodeMessage(a, &out, .{
        .kind = .call,
        .serial = 42,
        .destination = "org.freedesktop.Notifications",
        .path = "/org/freedesktop/Notifications",
        .interface = "org.freedesktop.Notifications",
        .member = "Notify",
        .signature = "susssasa{sv}i",
    }, &.{
        .{ .string = "app" },
        .{ .uint = 7 },
        .{ .string = "dialog-information" },
        .{ .string = "Summary" },
        .{ .string = "Body text" },
        .{ .array = &.{ .{ .string = "default" }, .{ .string = "Open" } } },
        .{ .dict = &hints },
        .{ .int = -1 },
    });
    try std.testing.expectEqual(@as(?usize, out.items.len), try messageSize(out.items));
    const m = try decode(a, out.items);
    try std.testing.expectEqual(Kind.call, m.kind);
    try std.testing.expectEqual(@as(u32, 42), m.serial);
    try std.testing.expectEqualStrings("Notify", m.member);
    try std.testing.expectEqualStrings("/org/freedesktop/Notifications", m.path);
    try std.testing.expectEqualStrings("susssasa{sv}i", m.signature);
    try std.testing.expectEqual(@as(usize, 8), m.body.len);
    try std.testing.expectEqual(@as(i64, 7), m.arg(1).number().?);
    try std.testing.expectEqualStrings("Body text", m.arg(4).str().?);
    try std.testing.expectEqualStrings("Open", m.arg(5).items()[1].str().?);
    try std.testing.expectEqual(@as(i64, 2), m.arg(6).get("urgency").?.number().?);
    const image = m.arg(6).get("image-data").?.items();
    try std.testing.expectEqual(@as(usize, 7), image.len);
    try std.testing.expectEqual(true, image[3].flag().?);
    try std.testing.expectEqualSlices(u8, "\x01\x02\x03\x04\x05\x06\x07\x08", image[6].str().?);
    try std.testing.expectEqual(@as(i64, -1), m.arg(7).number().?);
}

test "every basic type survives a round trip" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    const sig = "ybnqiuxtdsogv(ia{su})aay";
    const dict = [_]Entry{.{ .key = .{ .string = "k" }, .value = .{ .uint = 9 } }};
    try encodeMessage(a, &out, .{ .kind = .ret, .serial = 3, .reply_serial = 2, .signature = sig }, &.{
        .{ .uint = 200 },
        .{ .boolean = true },
        .{ .int = -300 },
        .{ .uint = 60000 },
        .{ .int = -70000 },
        .{ .uint = 4000000000 },
        .{ .int = -5000000000 },
        .{ .uint = 18000000000000000000 },
        .{ .float = 2.5 },
        .{ .string = "text" },
        .{ .string = "/a/b" },
        .{ .string = "a{sv}" },
        try variant(a, "as", .{ .array = &.{ .{ .string = "x" }, .{ .string = "y" } } }),
        .{ .tuple = &.{ .{ .int = 5 }, .{ .dict = &dict } } },
        .{ .array = &.{ .{ .bytes = "ab" }, .{ .bytes = "" } } },
    });
    const m = try decode(a, out.items);
    try std.testing.expectEqual(Kind.ret, m.kind);
    try std.testing.expectEqual(@as(u32, 2), m.reply_serial);
    const b = m.body;
    try std.testing.expectEqual(@as(i64, 200), b[0].number().?);
    try std.testing.expectEqual(true, b[1].flag().?);
    try std.testing.expectEqual(@as(i64, -300), b[2].number().?);
    try std.testing.expectEqual(@as(i64, 60000), b[3].number().?);
    try std.testing.expectEqual(@as(i64, -70000), b[4].number().?);
    try std.testing.expectEqual(@as(i64, 4000000000), b[5].number().?);
    try std.testing.expectEqual(@as(i64, -5000000000), b[6].number().?);
    try std.testing.expectEqual(@as(u64, 18000000000000000000), b[7].uint);
    try std.testing.expectEqual(@as(f64, 2.5), b[8].float);
    try std.testing.expectEqualStrings("text", b[9].str().?);
    try std.testing.expectEqualStrings("/a/b", b[10].str().?);
    try std.testing.expectEqualStrings("a{sv}", b[11].str().?);
    try std.testing.expectEqualStrings("as", b[12].variant.signature);
    try std.testing.expectEqualStrings("y", b[12].items()[1].str().?);
    try std.testing.expectEqual(@as(i64, 5), b[13].items()[0].number().?);
    try std.testing.expectEqual(@as(i64, 9), b[13].items()[1].get("k").?.number().?);
    try std.testing.expectEqualStrings("ab", b[14].items()[0].str().?);
    try std.testing.expectEqual(@as(usize, 0), b[14].items()[1].str().?.len);
}

test "messages back to back keep their own alignment" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    try encodeMessage(a, &out, .{ .kind = .call, .serial = 1, .path = "/", .member = "A", .signature = "s" }, &.{.{ .string = "odd1" }});
    try std.testing.expect(out.items.len % 8 != 0);
    const first = out.items.len;
    try encodeMessage(a, &out, .{ .kind = .call, .serial = 2, .path = "/", .member = "B", .signature = "t" }, &.{.{ .uint = 77 }});
    try std.testing.expectEqual(@as(?usize, first), try messageSize(out.items));
    const m = try decode(a, out.items[first..]);
    try std.testing.expectEqualStrings("B", m.member);
    try std.testing.expectEqual(@as(u64, 77), m.body[0].uint);
}

test "truncated input asks for more bytes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    try encodeMessage(a, &out, .{ .kind = .signal, .serial = 1, .path = "/", .interface = "x.y", .member = "Z", .signature = "s" }, &.{.{ .string = "hello" }});
    try std.testing.expectEqual(@as(?usize, null), try messageSize(out.items[0 .. out.items.len - 1]));
    try std.testing.expectError(error.Truncated, decode(a, out.items[0 .. out.items.len - 1]));
}

test "bus addresses" {
    var path: [108]u8 = undefined;
    const n = try parseAddress("unix:path=/run/user/1000/bus,guid=abc", &path);
    try std.testing.expectEqualStrings("/run/user/1000/bus", path[0 .. n - 1]);
    const m = try parseAddress("tcp:host=x;unix:abstract=/tmp/dbus-X%41", &path);
    try std.testing.expectEqual(@as(u8, 0), path[0]);
    try std.testing.expectEqualStrings("/tmp/dbus-XA", path[1..m]);
}
