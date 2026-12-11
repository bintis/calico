// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The server side of the control CLI (calicoctl). shell.zig calls three
//! functions: before() checks the command against the command table and
//! serves "list" and the generic "config" commands, after() serves the
//! namespaces that have no older verb, and send() writes the reply (error
//! rules and the JSON mode).
const std = @import("std");
const shell_mod = @import("../shell.zig");
const control = @import("../core/control.zig");
const config = @import("../core/config.zig");
const user_cmds = @import("../core/user_cmds.zig");
const live_config = @import("../core/live_config.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const clock = @import("../core/clock.zig");
const calendar = @import("../core/calendar.zig");
const loop_mod = @import("../core/loop.zig");
const theme = @import("../theme.zig");
const weather = @import("../center/weather.zig");
pub const table = @import("table.zig");
const taskmgr = @import("../services/taskmgr.zig");
pub const reply = @import("reply.zig");
const stores = @import("stores.zig");

const Shell = shell_mod.Shell;
const Writer = std.Io.Writer;
const eql = std.mem.eql;
const prog = "calicoctl";
const ok = "ok\n";

/// True: the idle timeouts are stopped by "idle inhibit".
var idle_inhibited = false;

/// Checks the first word and serves "list" and "config". True: w has the reply.
pub fn before(s: *Shell, verb: []const u8, rest: []const u8, w: *Writer) bool {
    if (table.find(verb)) |ns| if (table.badWord(ns, rest)) |word| {
        table.writeBadWord(w, prog, ns, word) catch {};
        return true;
    };
    if (eql(u8, verb, "list") or eql(u8, verb, "help")) {
        table.writeNamespaceList(w) catch {};
        return true;
    }
    if (eql(u8, verb, "config")) return configCommand(s, rest, w);
    return false;
}

/// Serves the namespaces without an older verb. False: the verb is unknown.
pub fn after(s: *Shell, verb: []const u8, rest: []const u8, w: *Writer) bool {
    var it = std.mem.tokenizeScalar(u8, rest, ' ');
    const sub = it.next() orelse "state";
    const arg = std.mem.trim(u8, it.rest(), " ");
    const ns = table.find(verb) orelse return false;
    const name = ns.name;
    if (eql(u8, name, "brightness")) {
        brightness(s, sub, arg, w);
    } else if (eql(u8, name, "bluetooth")) {
        bluetooth(sub, w);
    } else if (eql(u8, name, "idle")) {
        idle(s, sub, arg, w);
    } else if (eql(u8, name, "theme")) {
        themeCommand(s, sub, arg, w);
    } else if (eql(u8, name, "appearance")) {
        if (eql(u8, sub, "state")) {
            listKeys(s, "appearance", .list, w);
        } else if (eql(u8, sub, "get")) {
            getKey(s, "appearance", arg, w);
        } else {
            var words = std.mem.tokenizeScalar(u8, arg, ' ');
            const key = words.next() orelse "";
            setKey(s, "appearance", key, std.mem.trim(u8, words.rest(), " "), w);
        }
    } else if (eql(u8, name, "screenshot")) {
        screenshot(sub, w);
    } else if (eql(u8, name, "sysmon")) {
        sysmon(s, w);
    } else if (eql(u8, name, "weather")) {
        weatherCommand(s, sub, w);
    } else if (eql(u8, name, "calendar")) {
        month(if (eql(u8, sub, "state")) "" else arg, w);
    } else if (eql(u8, name, "taskmgr")) {
        if (eql(u8, sub, "state")) {
            w.print("taskmgr installed={}\n", .{taskmgr.available()}) catch {};
        } else if (eql(u8, sub, "set")) {
            stores.taskmgrSet(s, arg, w);
        } else w.writeAll(if (taskmgr.open(s, null))
            "ok\n"
        else
            "error: cannot start calico-taskmgr\n") catch {};
    } else if (eql(u8, name, "island")) {
        s.islands.command(sub, arg, w);
    } else if (eql(u8, name, "settings")) {
        settingsOpen(sub, arg, w);
    } else return stores.command(s, name, sub, arg, w);
    return true;
}

/// Writes the reply: the error rules first, then the JSON mode.
pub fn send(conn: i32, req: reply.Request, verb: []const u8, text: []const u8) void {
    var buffer: [control.max_reply_bytes]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    reply.writeNormalized(&w, prog, verb, text) catch return control.reply(conn, text);
    if (!req.json or reply.exitCode(w.buffered()) != reply.exit_ok) {
        return control.reply(conn, w.buffered());
    }
    var json_buffer: [control.max_reply_bytes]u8 = undefined;
    var j: Writer = .fixed(&json_buffer);
    reply.writeJson(&j, w.buffered()) catch
        return control.reply(conn, "error: the reply is too long for JSON\n");
    control.reply(conn, j.buffered());
}

// --- config ---------------------------------------------------------------

fn configCommand(s: *Shell, rest: []const u8, w: *Writer) bool {
    var it = std.mem.tokenizeScalar(u8, rest, ' ');
    const sub = it.next() orelse return false;
    const arg = std.mem.trim(u8, it.rest(), " ");
    if (eql(u8, sub, "list")) {
        listKeys(s, if (arg.len > 0) arg else null, .list, w);
    } else if (eql(u8, sub, "keys")) {
        listKeys(s, null, .keys, w);
    } else if (eql(u8, sub, "describe")) {
        describeKeys(s, arg, w);
    } else if (eql(u8, sub, "get") or eql(u8, sub, "unset")) {
        const sk = splitKey(arg, w) orelse return true;
        if (eql(u8, sub, "get")) getKey(s, sk[0], sk[1], w) else unsetKey(s, sk[0], sk[1], w);
    } else if (eql(u8, sub, "set")) {
        var words = std.mem.tokenizeScalar(u8, arg, ' ');
        const sk = splitKey(words.next() orelse "", w) orelse return true;
        setKey(s, sk[0], sk[1], std.mem.trim(u8, words.rest(), " "), w);
    } else return false;
    return true;
}

fn splitKey(text: []const u8, w: *Writer) ?[2][]const u8 {
    const dot = std.mem.indexOfScalar(u8, text, '.') orelse {
        w.print("error: expected SECTION.KEY, got \"{s}\".\nusage: {s} config keys\n", .{
            text, prog,
        }) catch {};
        return null;
    };
    return .{ text[0..dot], text[dot + 1 ..] };
}

/// Calls ctx.visit(section, key, value) for every key of the filter (null: all).
/// Returns the count of visited keys.
fn forKeys(cfg: *const config.Config, sec: ?[]const u8, key: ?[]const u8, ctx: anytype) !usize {
    var n: usize = 0;
    const root = @typeInfo(config.Config).@"struct";
    inline for (root.field_names, root.field_types) |sn, ST| {
        const is_section = @typeInfo(ST) == .@"struct";
        if (is_section and (sec == null or eql(u8, sec.?, sn))) {
            const st = @typeInfo(ST).@"struct";
            inline for (st.field_names) |fname| {
                const hidden = ST == config.bar_cfg.Bar and comptime isLayoutField(fname);
                if (!hidden and (key == null or eql(u8, key.?, fname))) {
                    n += 1;
                    try ctx.visit(sn, fname, @field(@field(cfg, sn), fname));
                }
            }
            if (ST == config.bar_cfg.Bar and (key == null or eql(u8, key.?, "layout"))) {
                n += 1;
                try ctx.visit(sn, "layout", BarLayout{ .bar = &@field(cfg, sn) });
            }
        }
    }
    return n;
}

/// The [bar] layout key. Bar keeps it in four fields that are not TOML keys.
const BarLayout = struct {
    bar: *const config.bar_cfg.Bar,
    pub fn literal(l: BarLayout, buf: []u8) ?[]const u8 {
        return l.bar.formatLayout(buf);
    }
};

fn isLayoutField(comptime name: []const u8) bool {
    for ([_][]const u8{ "islands_def", "island_count", "slots", "slot_count" }) |f| {
        if (std.mem.eql(u8, f, name)) return true;
    }
    return false;
}

/// Writes a value in the text of the "config get" reply.
fn writeValue(w: *Writer, a: std.mem.Allocator, value: anytype) !void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .bool => try w.print("{}", .{value}),
        .int => if (T == u24) {
            var hex: [7]u8 = undefined;
            try w.writeAll(config.formatHexColor(&hex, value));
        } else try w.print("{d}", .{value}),
        .float => try w.print("{d}", .{value}),
        .@"enum" => try w.writeAll(@tagName(value)),
        .optional => if (value) |v| try writeValue(w, a, v) else try w.writeAll("null"),
        .array => if (T == [16]?config.LayoutMode) {
            var buf: [256]u8 = undefined;
            try w.writeAll(config.formatWsModes(&buf, value));
        } else if (comptime @typeInfo(@typeInfo(T).array.child) == .@"enum") {
            // An order of enum items (capsule_order, item_order): "a,b,c".
            for (value, 0..) |item, i| {
                try w.print("{s}{s}", .{ if (i > 0) "," else "", @tagName(item) });
            }
        } else try w.writeAll("unsupported"),
        .@"struct" => if (T == config.Pins) {
            try w.writeAll(try config.stringArray(a, &value));
        } else if (T == config.WidgetList) {
            try w.writeAll(try config.widgetArrayLiteral(a, &value));
        } else if (T == config.MonitorList) {
            try w.writeAll(try config.monitorArrayLiteral(a, &value));
        } else if (comptime @hasField(T, "bytes") and @hasDecl(T, "slice")) {
            try w.writeAll(value.slice());
        } else if (T == user_cmds.List) {
            const lit = user_cmds.literal(&value, try a.alloc(u8, 16 << 10));
            try w.writeAll(lit orelse "unsupported");
        } else if (comptime @hasDecl(T, "literal")) {
            // The lists of rules and pages, and the bar layout.
            try w.writeAll(value.literal(try a.alloc(u8, 16 << 10)) orelse "unsupported");
        } else try w.writeAll("unsupported"),
        else => try w.writeAll("unsupported"),
    }
}

/// True when a value of type T is a quoted string in shell.toml.
fn needsQuotes(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .bool, .float => false,
        .int => T == u24,
        .optional => |o| needsQuotes(o.child),
        .@"struct" => !(T == config.Pins or T == config.WidgetList or T == config.MonitorList),
        else => true,
    };
}

/// The valid words of a value type (bool and enum types), or nothing.
fn writeChoices(w: *Writer, comptime T: type) !void {
    switch (@typeInfo(T)) {
        .bool => try w.writeAll(" Valid: true, false."),
        .@"enum" => |e| {
            try w.writeAll(" Valid: ");
            inline for (e.field_names, 0..) |f, i| try w.print("{s}{s}", .{
                if (i > 0) ", " else "", f,
            });
            try w.writeAll(".");
        },
        .optional => |o| try writeChoices(w, o.child),
        else => {},
    }
}

const ListCtx = struct {
    w: *Writer,
    a: std.mem.Allocator,
    /// list: key=value. keys: key. value: value. describe: the schema line.
    mode: enum { list, keys, value, describe },

    fn visit(ctx: *ListCtx, sec: []const u8, key: []const u8, value: anytype) !void {
        if (ctx.mode == .describe) return describeKey(ctx.w, ctx.a, sec, key, value);
        if (ctx.mode != .value) try ctx.w.print("{s}.{s}", .{ sec, key });
        if (ctx.mode != .keys) {
            if (ctx.mode == .list) try ctx.w.writeAll("=");
            try writeValue(ctx.w, ctx.a, value);
        }
        try ctx.w.writeAll("\n");
    }
};

/// The default values. "config describe" prints them.
const defaults: config.Config = .{};

fn listKeys(s: *Shell, sec: ?[]const u8, mode: @FieldType(ListCtx, "mode"), w: *Writer) void {
    var arena: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena.deinit();
    var ctx: ListCtx = .{ .w = w, .a = arena.allocator(), .mode = mode };
    const cfg = if (mode == .describe) &defaults else &s.config.current;
    const n = forKeys(cfg, sec, null, &ctx) catch return;
    if (n > 0) return;
    w.writeAll("error: unknown section \"") catch {};
    w.print("{s}\". Valid: ", .{sec orelse ""}) catch {};
    var first = true;
    const root = @typeInfo(config.Config).@"struct";
    inline for (root.field_names, root.field_types) |sn, ST| {
        if (@typeInfo(ST) == .@"struct") {
            w.print("{s}{s}", .{ if (first) "" else ", ", sn }) catch {};
            first = false;
        }
    }
    w.print(".\nusage: {s} config list [SECTION]\n", .{prog}) catch {};
}

/// Writes the schema of all keys, of one SECTION or of one SECTION.KEY.
fn describeKeys(s: *Shell, arg: []const u8, w: *Writer) void {
    const dot = std.mem.indexOfScalar(u8, arg, '.') orelse
        return listKeys(s, if (arg.len > 0) arg else null, .describe, w);
    var arena: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena.deinit();
    var ctx: ListCtx = .{ .w = w, .a = arena.allocator(), .mode = .describe };
    const n = forKeys(&defaults, arg[0..dot], arg[dot + 1 ..], &ctx) catch return;
    if (n == 0) unknownKey(s, arg[0..dot], arg[dot + 1 ..], w);
}

/// Writes one schema line: the type, the valid words, the range and the default.
fn describeKey(
    w: *Writer,
    a: std.mem.Allocator,
    sec: []const u8,
    key: []const u8,
    value: anytype,
) !void {
    const T = @TypeOf(value);
    const C = if (@typeInfo(T) == .optional) @typeInfo(T).optional.child else T;
    try w.print("{s}.{s} type={s}", .{ sec, key, typeName(C) });
    if (C != T) try w.writeAll(" optional=true");
    if (comptime enumOf(C)) |E| {
        try w.writeAll(" choices=");
        inline for (@typeInfo(E).@"enum".field_names, 0..) |f, i| {
            try w.print("{s}{s}", .{ if (i > 0) "," else "", f });
        }
    }
    inline for (@typeInfo(@TypeOf(config.num_ranges)).@"struct".field_names) |sn| {
        if (eql(u8, sn, sec)) {
            inline for (@field(config.num_ranges, sn)) |r| {
                if (eql(u8, r[0], key)) try w.print(" min={d} max={d}", .{ r[1], r[2] });
            }
        }
    }
    try w.writeAll(" default=");
    try writeValue(w, a, value);
    try w.writeAll("\n");
}

/// The type word of "config describe". It names the syntax of the value.
fn typeName(comptime T: type) []const u8 {
    if (T == u24) return "color";
    if (T == config.Pins) return "strings";
    if (T == config.WidgetList) return "widgets";
    if (T == config.MonitorList) return "monitors";
    if (T == [16]?config.LayoutMode) return "workspace_modes";
    if (T == BarLayout) return "layout";
    if (T == user_cmds.List) return "strings";
    return switch (@typeInfo(T)) {
        .bool, .int, .float, .@"enum" => @tagName(@typeInfo(T)),
        .array => "order",
        .@"struct" => if (@hasField(T, "bytes"))
            "text"
        else if (@hasDecl(T, "literal")) "strings" else "other",
        else => "other",
    };
}

/// The enum type of a value, of its array items or of its optional child.
fn enumOf(comptime T: type) ?type {
    return switch (@typeInfo(T)) {
        .@"enum" => T,
        .array => |arr| enumOf(arr.child),
        .optional => |o| enumOf(o.child),
        else => null,
    };
}

fn getKey(s: *Shell, sec: []const u8, key: []const u8, w: *Writer) void {
    var arena: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena.deinit();
    var ctx: ListCtx = .{ .w = w, .a = arena.allocator(), .mode = .value };
    const n = forKeys(&s.config.current, sec, key, &ctx) catch return;
    if (n == 0) unknownKey(s, sec, key, w);
}

/// The key nearest to a wrong key ("did you mean"). The names are static.
const KeyName = struct {
    buf: [128]u8 = undefined,
    best: ?[2][]const u8 = null,
    score: usize = 4,
    word: []const u8,

    fn visit(k: *KeyName, sec: []const u8, key: []const u8, _: anytype) !void {
        const name = std.fmt.bufPrint(&k.buf, "{s}.{s}", .{ sec, key }) catch return;
        const d = table.distance(k.word, name);
        if (d >= k.score) return;
        k.score = d;
        k.best = .{ sec, key };
    }
};

fn unknownKey(s: *Shell, sec: []const u8, key: []const u8, w: *Writer) void {
    var word_buf: [128]u8 = undefined;
    const word = std.fmt.bufPrint(&word_buf, "{s}.{s}", .{ sec, key }) catch sec;
    var near: KeyName = .{ .word = word };
    _ = forKeys(&s.config.current, null, null, &near) catch {};
    w.print("error: unknown config key \"{s}\".", .{word}) catch {};
    if (near.best) |b| w.print(" Did you mean \"{s}.{s}\"?", .{ b[0], b[1] }) catch {};
    w.print("\nusage: {s} config keys\n", .{prog}) catch {};
}

const SetCtx = struct {
    s: *Shell,
    a: std.mem.Allocator,
    w: *Writer,
    value: []const u8,
    unset: bool,

    fn visit(ctx: *SetCtx, sec: []const u8, key: []const u8, current: anytype) !void {
        const T = @TypeOf(current);
        const v = ctx.value;
        const raw = v.len > 0 and (v[0] == '"' or v[0] == '[');
        const literal: ?[]const u8 = if (ctx.unset) null else if (raw or !needsQuotes(T))
            v
        else
            try config.quote(ctx.a, v);
        var path_buf: [600]u8 = undefined;
        const path = ctx.s.config.path(&path_buf) orelse
            return ctx.w.writeAll("error: no config folder (set XDG_CONFIG_HOME or HOME)\n");
        const old = files.read(ctx.a, path, 1 << 20) orelse "";
        const base = if (old.len == 0) "version = 1\n" else old;
        const next = try config.setValue(ctx.a, base, sec, key, literal);
        var err: config.Error = .{};
        _ = config.parse(next, &err) catch {
            try ctx.w.print("error: invalid value \"{s}\" for {s}.{s}: {s} " ++
                "(shell.toml line {d}).", .{
                v, sec, key, err.message, err.line,
            });
            try writeChoices(ctx.w, T);
            return ctx.w.writeAll("\n");
        };
        if (literal) |lit| {
            ctx.s.config.setKey(sec, key, lit);
        } else {
            _ = files.makePath(std.fs.path.dirname(path) orelse "");
            if (!files.writeAtomic(path, next)) {
                return ctx.w.writeAll("error: cannot write shell.toml\n");
            }
            ctx.s.config.reload();
        }
        try ctx.w.writeAll(ok);
    }
};

fn writeKey(
    s: *Shell,
    sec: []const u8,
    key: []const u8,
    value: []const u8,
    unset: bool,
    w: *Writer,
) void {
    var arena: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena.deinit();
    var ctx: SetCtx = .{ .s = s, .a = arena.allocator(), .w = w, .value = value, .unset = unset };
    const n = forKeys(&s.config.current, sec, key, &ctx) catch {
        w.writeAll("error: out of memory\n") catch {};
        return;
    };
    if (n == 0) unknownKey(s, sec, key, w);
}

/// Checks VALUE against the parser of shell.toml, writes it and applies it live.
fn setKey(s: *Shell, sec: []const u8, key: []const u8, value: []const u8, w: *Writer) void {
    if (key.len == 0 or value.len == 0) {
        const usage = "error: expected KEY VALUE.\nusage: {s} config set SECTION.KEY VALUE\n";
        w.print(usage, .{prog}) catch {};
        return;
    }
    writeKey(s, sec, key, value, false, w);
}

fn unsetKey(s: *Shell, sec: []const u8, key: []const u8, w: *Writer) void {
    writeKey(s, sec, key, "", true, w);
}

// --- devices --------------------------------------------------------------

/// Runs brightnessctl on the backlight class and returns its percent, or null.
fn backlight(s: *Shell, args: []const []const u8) ?u32 {
    var argv: [6][]const u8 = .{ "brightnessctl", "-m", "-c", "backlight", "", "" };
    for (args, 0..) |a, i| argv[4 + i] = a;
    var arena: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const out = proc.runCapture(a, argv[0 .. 4 + args.len], 4096) orelse return null;
    // Format: device,class,current,percent%,max
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, ',');
        _ = fields.next();
        const class = fields.next() orelse continue;
        if (!eql(u8, class, "backlight")) continue;
        _ = fields.next();
        const pct = std.mem.trimEnd(u8, fields.next() orelse continue, "%");
        return std.fmt.parseInt(u32, pct, 10) catch continue;
    }
    return null;
}

fn brightness(s: *Shell, sub: []const u8, arg: []const u8, w: *Writer) void {
    if (eql(u8, sub, "state")) {
        if (backlight(s, &.{})) |pct| {
            w.print("brightness available=true percent={d}\n", .{pct}) catch {};
        } else w.writeAll("brightness available=false\n") catch {};
        return;
    }
    const step = if (arg.len > 0) arg else "5";
    const n = std.fmt.parseInt(u8, step, 10) catch 0;
    if (n == 0 or n > 100) {
        w.print("error: invalid brightness \"{s}\". Valid: 1..100.\n" ++
            "usage: {s} help brightness\n", .{
            step, prog,
        }) catch {};
        return;
    }
    var buf: [8]u8 = undefined;
    const value = if (eql(u8, sub, "up"))
        std.fmt.bufPrint(&buf, "+{d}%", .{n}) catch return
    else if (eql(u8, sub, "down"))
        std.fmt.bufPrint(&buf, "{d}%-", .{n}) catch return
    else
        std.fmt.bufPrint(&buf, "{d}%", .{n}) catch return;
    _ = backlight(s, &.{ "set", value });
    const pct = backlight(s, &.{}) orelse {
        w.writeAll("error: no backlight device (brightnessctl -c backlight found none)\n") catch {};
        return;
    };
    s.osd.showBrightness(@as(f32, @floatFromInt(pct)) / 100.0);
    w.print("ok percent={d}\n", .{pct}) catch {};
}

/// The rfkill switch of the first Bluetooth adapter (sysfs).
const Rfkill = struct { soft: bool, hard: bool };

fn rfkillFile(a: std.mem.Allocator, i: usize, name: []const u8) []const u8 {
    var buf: [64]u8 = undefined;
    const fmt = "/sys/class/rfkill/rfkill{d}/{s}";
    const path = std.fmt.bufPrintSentinel(&buf, fmt, .{ i, name }, 0) catch return "";
    return std.mem.trim(u8, files.read(a, path, 64) orelse "", " \n");
}

fn bluetoothSwitch(a: std.mem.Allocator) ?Rfkill {
    for (0..64) |i| {
        if (!eql(u8, rfkillFile(a, i, "type"), "bluetooth")) continue;
        return .{
            .soft = eql(u8, rfkillFile(a, i, "soft"), "1"),
            .hard = eql(u8, rfkillFile(a, i, "hard"), "1"),
        };
    }
    return null;
}

fn bluetooth(sub: []const u8, w: *Writer) void {
    var buf: [4096]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buf);
    const sw = bluetoothSwitch(fba.allocator()) orelse {
        if (eql(u8, sub, "state")) {
            w.writeAll("bluetooth available=false\n") catch {};
        } else w.writeAll("error: no Bluetooth adapter (no rfkill switch)\n") catch {};
        return;
    };
    if (eql(u8, sub, "state")) {
        const fmt = "bluetooth available=true blocked={} hard_blocked={}\n";
        w.print(fmt, .{ sw.soft, sw.hard }) catch {};
        return;
    }
    const block = if (eql(u8, sub, "on")) false else if (eql(u8, sub, "off")) true else !sw.soft;
    if (!proc.launch(&.{ "rfkill", if (block) "block" else "unblock", "bluetooth" })) {
        w.writeAll("error: cannot start rfkill\n") catch {};
        return;
    }
    w.writeAll(ok) catch {};
}

// --- session ----------------------------------------------------------------

fn idle(s: *Shell, sub: []const u8, arg: []const u8, w: *Writer) void {
    const o = &s.lock.options;
    if (eql(u8, sub, "state")) {
        const wall = if (s.config.current.lock.sharp_wallpaper) "sharp" else "blur";
        const fmt = "idle inhibited={} lock_after_ms={d} screen_off_after_ms={d} " ++
            "lock_wallpaper={s}\n";
        w.print(fmt, .{
            idle_inhibited, o.lock_after_ms, o.screen_off_after_ms, wall,
        }) catch {};
    } else if (eql(u8, sub, "inhibit")) {
        const on = if (eql(u8, arg, "on"))
            true
        else if (eql(u8, arg, "off")) false else !idle_inhibited;
        idle_inhibited = on;
        const lock_ms = if (on) 0 else o.lock_after_ms;
        const off_ms = if (on or o.screen_off_after_ms == 0) 0 else lock_ms + o.screen_off_after_ms;
        s.lock.idle.restart(lock_ms, off_ms);
        w.writeAll(ok) catch {};
    } else if (eql(u8, sub, "lock-after")) {
        setKey(s, "lock", "lock_after_min", arg, w);
    } else if (eql(u8, sub, "lock-wallpaper")) {
        const sharp = eql(u8, arg, "sharp");
        if (!sharp and !eql(u8, arg, "blur")) {
            w.writeAll("error: expected blur or sharp\n") catch {};
            return;
        }
        setKey(s, "lock", "sharp_wallpaper", if (sharp) "true" else "false", w);
    } else {
        setKey(s, "lock", "screen_off_after_min", arg, w);
    }
}

fn themeCommand(s: *Shell, sub: []const u8, arg: []const u8, w: *Writer) void {
    const ap = s.config.current.appearance;
    if (eql(u8, sub, "state")) {
        var hex: [7]u8 = undefined;
        w.print("theme mode={s} light={} accent={s} accent_hex={s}\n", .{
            @tagName(ap.theme),                            theme.is_light, @tagName(ap.accent),
            config.formatHexColor(&hex, theme.accent_hex),
        }) catch {};
    } else if (eql(u8, sub, "mode")) {
        setKey(s, "appearance", "theme", arg, w);
    } else if (eql(u8, sub, "accent")) {
        setKey(s, "appearance", "accent", arg, w);
    } else {
        const pal = s.activePalette() orelse {
            w.writeAll("palette valid=false\n") catch {};
            return;
        };
        var b: [4][7]u8 = undefined;
        const hex = config.formatHexColor;
        w.print("palette valid=true light={} accent={s} accent_light={s} tint={s} " ++
            "tint_light={s} avg_luma={d:.2}\n", .{
            pal.is_light,
            hex(&b[0], pal.accent),
            hex(&b[1], pal.accent_light),
            hex(&b[2], pal.tint),
            hex(&b[3], pal.tint_light),
            pal.avg_luma,
        }) catch {};
    }
}

fn screenshot(sub: []const u8, w: *Writer) void {
    const tool = if (eql(u8, sub, "region"))
        "calico-screenshot-region"
    else if (eql(u8, sub, "clip"))
        "calico-screenshot-clip"
    else
        "calico-screenshot-full";
    if (!proc.launch(&.{tool})) {
        w.print("error: cannot start {s} (not in PATH)\n", .{tool}) catch {};
        return;
    }
    w.writeAll(ok) catch {};
}

// --- information ------------------------------------------------------------

fn writeOpt(w: *Writer, key: []const u8, v: ?f32) !void {
    if (v) |x| try w.print(" {s}={d:.1}", .{ key, x }) else try w.print(" {s}=null", .{key});
}

fn sysmon(s: *Shell, w: *Writer) void {
    const m = &s.sysmon;
    w.print("sysmon cpu_pct={d:.1} mem_pct={d:.1} mem_used_gib={d:.2} mem_total_gib={d:.2}", .{
        m.cpu_pct, m.mem_pct, m.mem_used_gib, m.mem_total_gib,
    }) catch return;
    writeOpt(w, "swap_pct", m.swap_pct) catch return;
    writeOpt(w, "cpu_temp", m.cpu_temp) catch return;
    writeOpt(w, "gpu_pct", m.gpu_pct) catch return;
    writeOpt(w, "gpu_temp", m.gpu_temp) catch return;
    writeOpt(w, "root_pct", m.root_pct) catch return;
    w.print(" net_rx_bps={d} net_tx_bps={d} shell_pss_kib={d}\n", .{
        m.net_rx_bps, m.net_tx_bps, m.shell_pss_kib,
    }) catch {};
}

fn weatherCommand(s: *Shell, sub: []const u8, w: *Writer) void {
    const app = s.popup.center.app orelse {
        if (eql(u8, sub, "state")) {
            w.writeAll("weather available=false\n") catch {};
        } else w.print("error: the center has no data yet. Run \"{s} center open\" first.\n", .{
            prog,
        }) catch {};
        return;
    };
    if (eql(u8, sub, "refresh")) {
        app.refreshWeather(true);
        w.writeAll(ok) catch {};
        return;
    }
    const r = app.weather_result orelse {
        w.print("weather available=false pending={} error={s}\n", .{
            app.weather_pending, app.weather_error,
        }) catch {};
        return;
    };
    const x = r.value.weather;
    w.print("weather available=true pending={} unit={s} code={d} sky={s} temperature={d:.1} " ++
        "apparent={d:.1} humidity={d:.0} wind={d:.1} place={s}\n", .{
        app.weather_pending,           @tagName(app.values.unit), x.code,
        @tagName(weather.sky(x.code)), x.temperature,             x.apparent,
        x.humidity,                    x.wind,                    x.place,
    }) catch {};
}

/// "calendar month [YYYY-MM]": a month grid like cal(1), weeks start on Monday.
fn month(arg: []const u8, w: *Writer) void {
    const today = clock.local(loop_mod.realtimeS());
    var year: i32 = today.year;
    var mon: u8 = today.month;
    if (arg.len > 0) {
        var parts = std.mem.splitScalar(u8, arg, '-');
        year = std.fmt.parseInt(i32, parts.next() orelse "", 10) catch 0;
        mon = std.fmt.parseInt(u8, parts.next() orelse "", 10) catch 0;
        if (year < 1 or year > 9999 or mon < 1 or mon > 12) {
            w.print("error: invalid month \"{s}\". Valid: YYYY-MM (01..12).\n" ++
                "usage: {s} help calendar\n", .{ arg, prog }) catch {};
            return;
        }
    }
    const m = calendar.Month.of(year, mon);
    const is_now = year == today.year and mon == today.month;
    w.print("calendar year={d} month={d} days={d} today={d}\nMo Tu We Th Fr Sa Su\n", .{
        year, mon, m.days, if (is_now) today.day else 0,
    }) catch return;
    for (0..m.first) |_| w.writeAll("   ") catch return;
    var col: usize = m.first;
    for (1..@as(usize, m.days) + 1) |d| {
        w.print("{d:>2}", .{d}) catch return;
        col += 1;
        const end = col % 7 == 0 or d == m.days;
        w.writeAll(if (end) "\n" else " ") catch return;
    }
}

fn settingsOpen(sub: []const u8, arg: []const u8, w: *Writer) void {
    if (!eql(u8, sub, "open")) {
        w.print("error: the settings program serves \"{s}\" itself.\nusage: {s} settings {s}\n", .{
            sub, prog, sub,
        }) catch {};
        return;
    }
    const pages = table.findCommand(table.find("settings").?, "open").?.values;
    if (arg.len > 0) for (pages) |p| {
        if (eql(u8, p, arg)) break;
    } else {
        const fmt = "error: unknown settings page \"{s}\".\nusage: {s} settings pages\n";
        w.print(fmt, .{ arg, prog }) catch {};
        return;
    };
    if (!live_config.openSettingsPage(if (arg.len > 0) arg else null)) {
        w.writeAll("error: cannot start the settings program\n") catch {};
        return;
    }
    w.writeAll(ok) catch {};
}
