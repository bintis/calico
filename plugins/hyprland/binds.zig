// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Key bindings of the Hyprland Lua configuration (Hyprland 0.57, hl.bind).
//! The reader does not run Lua. It follows dofile, pcall(dofile, ...) and
//! require from the root file and replays hl.bind and hl.unbind in load order.
//! It expands numeric for loops and ipairs loops over literal tables.
//! It records "local NAME = expr" with the value of expr (strings, integers,
//! "..", integer "+ - * %" and literal tables) and replays the calls of expr.
//! With the memory map of the running Hyprland, it skips the block
//! "if hl.plugin and hl.plugin.NAME then ... end" when libNAME.so is not loaded.
//! It skips function bodies, because they do not run at load time.
//! The writer renders the user shortcut file ($XDG_CONFIG_HOME/calico-shell/binds.lua)
//! and the Lua text that applies a change to a running Hyprland.
const std = @import("std");
const files = @import("shell").sdk.files;
const Allocator = std.mem.Allocator;
const Error = error{OutOfMemory};

/// The user shortcut file, relative to $XDG_CONFIG_HOME.
pub const user_rel = "calico-shell/binds.lua";

/// The Lua line that loads the user shortcut file. pcall ignores a missing file.
pub const include_line = "pcall(dofile, (os.getenv(\"XDG_CONFIG_HOME\") or " ++
    "((os.getenv(\"HOME\") or \"\") .. \"/.config\")) .. \"/" ++ user_rel ++ "\")\n";

pub const Bind = struct {
    /// Normalized combo, for example "SUPER + SHIFT + Return".
    combo: []const u8,
    /// Lua expression of the action (loop values are filled in).
    action: []const u8,
    /// Lua table of the bind options, or "".
    opts: []const u8 = "",
    file: u8 = 0,
    line: u32 = 0,
    /// False when a later hl.unbind removed the bind.
    active: bool = true,
    /// The file of the hl.unbind that removed the bind.
    removed_by: ?u8 = null,
    /// True when an other active bind uses the same combo.
    conflict: bool = false,
};

/// One change in the user shortcut file. action null: the combo is unbound only.
/// disabled true: temporarily commented out so the user can re-enable it.
pub const Entry = struct {
    combo: []const u8,
    action: ?[]const u8 = null,
    opts: []const u8 = "",
    disabled: bool = false,
};

pub const disabled_marker = "-- disabled:";

pub const ReadFn = *const fn (a: Allocator, path: []const u8) ?[]const u8;

pub const Env = struct {
    /// The values of os.getenv("XDG_CONFIG_HOME") and os.getenv("HOME").
    config_home: []const u8 = "",
    home: []const u8 = "",
    /// A file to leave out (the user shortcut file, for the base view).
    skip: []const u8 = "",
    /// The /proc/<pid>/maps text of the running Hyprland. Null: unknown, and
    /// every "if hl.plugin and hl.plugin.NAME then" block runs.
    maps: ?[]const u8 = null,
    read: ReadFn = readFile,
};

/// The loaded files (in first load order) and all binds (in load order).
pub const Set = struct {
    files: std.ArrayList([]const u8) = .empty,
    binds: std.ArrayList(Bind) = .empty,

    pub fn fileIndex(s: *const Set, path: []const u8) ?u8 {
        for (s.files.items, 0..) |p, i| if (std.mem.eql(u8, p, path)) return @intCast(i);
        return null;
    }
};

fn readFile(a: Allocator, path: []const u8) ?[]const u8 {
    const z = files.joinZ(a, &.{path}) orelse return null;
    return files.read(a, z, 1 << 20);
}

/// Read root and every file that it loads. Allocates in a (use an arena).
pub fn load(a: Allocator, root: []const u8, env: Env) Set {
    var set: Set = .{};
    var r: Reader = .{ .a = a, .env = env, .set = &set };
    _ = r.loadFile(root) catch false;
    markConflicts(&set);
    return set;
}

/// The entries of a user shortcut file, in file order. Includes are ignored.
/// Commented "-- disabled:" entries are recovered with disabled = true.
pub fn parseEntries(a: Allocator, body: []const u8) Error![]Entry {
    var set: Set = .{};
    var list: std.ArrayList(Entry) = .empty;
    try parseChunk(a, &set, &list, body);
    // Recover commented-out disabled entries ("-- disabled:" markers).
    var lines = std.mem.splitScalar(u8, body, '\n');
    var next_disabled = false;
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0) continue;
        if (std.mem.eql(u8, line, disabled_marker)) {
            next_disabled = true;
            continue;
        }
        if (std.mem.startsWith(u8, line, disabled_marker ++ " ")) {
            next_disabled = false;
            const tail = std.mem.trimStart(u8, line[disabled_marker.len + 1 ..], " \t");
            var sub_set: Set = .{};
            var sub: std.ArrayList(Entry) = .empty;
            try parseChunk(a, &sub_set, &sub, tail);
            for (sub.items) |*ce| {
                ce.disabled = true;
                try note(a, &list, ce.*);
            }
            continue;
        }
        if (std.mem.startsWith(u8, line, "--")) continue;
        if (next_disabled) {
            next_disabled = false;
            var sub_set: Set = .{};
            var sub: std.ArrayList(Entry) = .empty;
            try parseChunk(a, &sub_set, &sub, line);
            for (sub.items) |*ce| {
                ce.disabled = true;
                try note(a, &list, ce.*);
            }
        }
    }
    return list.items;
}

fn parseChunk(a: Allocator, set: *Set, list: *std.ArrayList(Entry), body: []const u8) Error!void {
    var r: Reader = .{ .a = a, .env = .{}, .set = set, .entries = list, .no_include = true };
    if (set.files.items.len == 0) try set.files.append(a, "");
    const toks = try tokenize(a, body);
    const src: Src = .{ .text = body, .toks = toks, .file = 0 };
    try r.run(&src, 0, toks.len - 1);
}

// ---- lexer

const Tag = enum { name, string, number, op, eof };
const Tok = struct { tag: Tag, start: u32, end: u32, line: u32 };

fn isNameStart(ch: u8) bool {
    return std.ascii.isAlphabetic(ch) or ch == '_';
}

fn isNameChar(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_';
}

/// The level of a long bracket ("[[" is 0, "[==[" is 2) at i, or null.
fn longLevel(src: []const u8, i: usize) ?usize {
    if (i >= src.len or src[i] != '[') return null;
    var j = i + 1;
    while (j < src.len and src[j] == '=') j += 1;
    return if (j < src.len and src[j] == '[') j - i - 1 else null;
}

fn skipLong(src: []const u8, i: usize, level: usize, line: *u32) usize {
    var j = i + level + 2;
    while (j < src.len) : (j += 1) {
        if (src[j] == '\n') line.* += 1;
        if (src[j] != ']') continue;
        var k = j + 1;
        while (k < src.len and src[k] == '=') k += 1;
        if (k < src.len and src[k] == ']' and k - j - 1 == level) return k + 1;
    }
    return src.len;
}

fn skipShort(src: []const u8, i: usize, line: *u32) usize {
    const q = src[i];
    var j = i + 1;
    while (j < src.len and src[j] != q) : (j += 1) {
        if (src[j] == '\\') j += 1 else if (src[j] == '\n') line.* += 1;
    }
    return @min(src.len, j + 1);
}

fn tokenize(a: Allocator, src: []const u8) Error![]Tok {
    var list: std.ArrayList(Tok) = .empty;
    var i: usize = 0;
    var line: u32 = 1;
    while (i < src.len) {
        const ch = src[i];
        if (ch == '\n') line += 1;
        if (ch == '\n' or ch == ' ' or ch == '\t' or ch == '\r') {
            i += 1;
            continue;
        }
        if (ch == '-' and i + 1 < src.len and src[i + 1] == '-') {
            i += 2;
            if (longLevel(src, i)) |lvl| {
                i = skipLong(src, i, lvl, &line);
            } else {
                while (i < src.len and src[i] != '\n') i += 1;
            }
            continue;
        }
        const start = i;
        const first_line = line;
        const tag: Tag = blk: {
            if (isNameStart(ch)) {
                while (i < src.len and isNameChar(src[i])) i += 1;
                break :blk .name;
            }
            if (std.ascii.isDigit(ch)) {
                while (i < src.len and isNameChar(src[i])) i += 1;
                break :blk .number;
            }
            if (ch == '"' or ch == '\'') {
                i = skipShort(src, i, &line);
                break :blk .string;
            }
            if (longLevel(src, i)) |lvl| {
                i = skipLong(src, i, lvl, &line);
                break :blk .string;
            }
            i += 1;
            const two = i < src.len and ((ch == '.' and src[i] == '.') or
                (src[i] == '=' and std.mem.indexOfScalar(u8, "=~<>", ch) != null));
            if (two) i += 1;
            break :blk .op;
        };
        try list.append(a, .{
            .tag = tag,
            .start = @intCast(start),
            .end = @intCast(i),
            .line = first_line,
        });
    }
    const n: u32 = @intCast(src.len);
    try list.append(a, .{ .tag = .eof, .start = n, .end = n, .line = line });
    return list.items;
}

/// The value of a string token (escapes resolved; zero copy without escapes).
fn strValue(a: Allocator, raw: []const u8) []const u8 {
    if (raw.len >= 2 and raw[0] == '[') {
        const lvl = longLevel(raw, 0) orelse 0;
        if (raw.len < 2 * lvl + 4) return "";
        const body = raw[lvl + 2 .. raw.len - lvl - 2];
        return if (body.len > 0 and body[0] == '\n') body[1..] else body;
    }
    if (raw.len < 2) return "";
    const body = raw[1 .. raw.len - 1];
    if (std.mem.indexOfScalar(u8, body, '\\') == null) return body;
    var aw: std.Io.Writer.Allocating = .init(a);
    var k: usize = 0;
    while (k < body.len) : (k += 1) {
        var ch = body[k];
        if (ch == '\\' and k + 1 < body.len) {
            k += 1;
            ch = switch (body[k]) {
                'n' => '\n',
                't' => '\t',
                'r' => '\r',
                else => body[k],
            };
        }
        aw.writer.writeByte(ch) catch return body;
    }
    return aw.written();
}

// ---- reader

const Value = union(enum) { str: []const u8, num: i64, list: []const Item };
const Item = struct { key: []const u8 = "", value: Value };
/// value null: the variable exists, but the reader does not know its value.
const Var = struct { name: []const u8, value: ?Value };
const Range = struct { from: usize, to: usize };
const Src = struct { text: []const u8, toks: []const Tok, file: u8 };

const max_depth = 8;
const max_files = 32;

const Reader = struct {
    a: Allocator,
    env: Env,
    set: *Set,
    entries: ?*std.ArrayList(Entry) = null,
    no_include: bool = false,
    depth: u8 = 0,
    vars: std.ArrayList(Var) = .empty,

    fn loadFile(r: *Reader, path: []const u8) Error!bool {
        if (r.no_include or r.depth >= max_depth or r.set.files.items.len >= max_files)
            return false;
        if (r.env.skip.len > 0 and std.mem.eql(u8, path, r.env.skip)) return true;
        const body = r.env.read(r.a, path) orelse return false;
        const idx = r.set.fileIndex(path) orelse blk: {
            try r.set.files.append(r.a, path);
            break :blk @as(u8, @intCast(r.set.files.items.len - 1));
        };
        const toks = try tokenize(r.a, body);
        // A loaded chunk does not see the locals of its caller.
        const saved = r.vars;
        r.vars = .empty;
        r.depth += 1;
        defer {
            r.vars = saved;
            r.depth -= 1;
        }
        const src: Src = .{ .text = body, .toks = toks, .file = idx };
        try r.run(&src, 0, toks.len - 1);
        return true;
    }

    /// Replay the statements of tokens [from, to).
    fn run(r: *Reader, s: *const Src, from: usize, to: usize) Error!void {
        var i = from;
        while (i < to) {
            if (s.toks[i].tag != .name or isMember(s, i)) {
                i += 1;
                continue;
            }
            const w = text(s, i);
            if (std.mem.eql(u8, w, "function")) {
                i = skipBlock(s, i);
                continue;
            }
            if (std.mem.eql(u8, w, "for")) {
                i = try r.forLoop(s, i);
                continue;
            }
            if (std.mem.eql(u8, w, "if") and r.pluginMissing(s, i)) {
                i = skipBlock(s, i);
                continue;
            }
            if (std.mem.eql(u8, w, "local") and s.toks[i + 1].tag == .name and isOp(s, i + 2, "=")) {
                const value = r.eval(s, .{ .from = i + 3, .to = exprEnd(s, i + 3) });
                try r.vars.append(r.a, .{ .name = text(s, i + 1), .value = value });
                // The calls of the expression run too, for example
                // local closeWindowBind = hl.bind(...).
                i += 3;
                continue;
            }
            const p = pathEnd(s, i);
            if (!isOp(s, p, "(")) {
                i = p;
                continue;
            }
            const close = matchClose(s, p);
            const callee = s.text[s.toks[i].start..s.toks[p - 1].end];
            // pcall(function() ... end) runs its body now.
            if (std.mem.eql(u8, callee, "pcall") and isName(s, p + 1, "function") and
                isOp(s, p + 2, "("))
            {
                i = matchClose(s, p + 2) + 1;
                continue;
            }
            var args: [4]Range = undefined;
            const n = split(s, p + 1, close, ",", &args);
            try r.call(s, callee, args[0..n]);
            i = close + 1;
        }
    }

    fn call(r: *Reader, s: *const Src, callee: []const u8, args: []const Range) Error!void {
        if (std.mem.eql(u8, callee, "pcall")) {
            if (args.len < 2) return;
            const inner = args[0];
            if (pathEnd(s, inner.from) != inner.to) return;
            const name = s.text[s.toks[inner.from].start..s.toks[inner.to - 1].end];
            return r.call(s, name, args[1..]);
        }
        if (args.len == 0) return;
        if (std.mem.eql(u8, callee, "hl.bind")) return r.bind(s, args);
        if (std.mem.eql(u8, callee, "hl.unbind")) return r.unbind(s, args[0]);
        if (std.mem.eql(u8, callee, "dofile")) {
            if (r.evalStr(s, args[0])) |path| _ = try r.loadFile(path);
            return;
        }
        if (std.mem.eql(u8, callee, "require")) {
            if (r.evalStr(s, args[0])) |name| try r.require(name);
        }
    }

    /// True when the "if" at i is "if hl.plugin and hl.plugin.NAME then",
    /// the block has no else part, and the running Hyprland has no libNAME.so.
    fn pluginMissing(r: *const Reader, s: *const Src, i: usize) bool {
        const maps = r.env.maps orelse return false;
        if (i + 11 >= s.toks.len) return false;
        const words = [_][]const u8{ "hl", ".", "plugin", "and", "hl", ".", "plugin", "." };
        for (words, 1..) |word, k| if (!std.mem.eql(u8, text(s, i + k), word)) return false;
        if (s.toks[i + 9].tag != .name or !isName(s, i + 10, "then")) return false;
        var depth: i32 = 1;
        var j = i + 11;
        while (s.toks[j].tag != .eof) : (j += 1) {
            if (depth == 1 and (isName(s, j, "else") or isName(s, j, "elseif"))) return false;
            depth += blockDelta(s, j);
            if (depth == 0) break;
        }
        return !libraryMapped(maps, text(s, i + 9));
    }

    fn bind(r: *Reader, s: *const Src, args: []const Range) Error!void {
        if (args.len < 2) return;
        const combo = try r.comboOf(s, args[0]);
        const action = try r.subst(s, args[1]);
        const opts = if (args.len >= 3) try r.subst(s, args[2]) else "";
        try r.set.binds.append(r.a, .{
            .combo = combo,
            .action = action,
            .opts = opts,
            .file = s.file,
            .line = s.toks[args[0].from].line,
        });
        const e: Entry = .{ .combo = combo, .action = action, .opts = opts };
        if (r.entries) |list| try note(r.a, list, e);
    }

    fn unbind(r: *Reader, s: *const Src, arg: Range) Error!void {
        const combo = try r.comboOf(s, arg);
        for (r.set.binds.items) |*b| {
            if (!b.active or !std.ascii.eqlIgnoreCase(b.combo, combo)) continue;
            b.active = false;
            b.removed_by = s.file;
        }
        if (r.entries) |list| try note(r.a, list, .{ .combo = combo });
    }

    /// require("a.b") loads $XDG_CONFIG_HOME/calico/a/b.lua or a/b/init.lua
    /// (the package.path of the Calico session).
    fn require(r: *Reader, name: []const u8) Error!void {
        if (r.env.config_home.len == 0) return;
        for ([_][]const u8{ ".lua", "/init.lua" }) |tail| {
            var aw: std.Io.Writer.Allocating = .init(r.a);
            aw.writer.print("{s}/calico/", .{r.env.config_home}) catch return error.OutOfMemory;
            for (name) |ch| aw.writer.writeByte(if (ch == '.') '/' else ch) catch
                return error.OutOfMemory;
            aw.writer.writeAll(tail) catch return error.OutOfMemory;
            if (try r.loadFile(aw.written())) return;
        }
    }

    fn forLoop(r: *Reader, s: *const Src, i: usize) Error!usize {
        var j = i + 1;
        while (s.toks[j].tag != .eof and !isName(s, j, "do")) j = stepOver(s, j);
        if (s.toks[j].tag == .eof) return j;
        const end = skipBlock(s, j);
        const body: Range = .{ .from = j + 1, .to = end - 1 };
        const mark = r.vars.items.len;
        defer r.vars.shrinkRetainingCapacity(mark);
        if (s.toks[i + 1].tag == .name and isOp(s, i + 2, "=")) {
            var parts: [3]Range = undefined;
            const n = split(s, i + 3, j, ",", &parts);
            if (n >= 2) if (r.evalNum(s, parts[0])) |lo| if (r.evalNum(s, parts[1])) |hi| {
                const step = if (n == 3) r.evalNum(s, parts[2]) orelse 1 else 1;
                if (step == 0 or @abs(hi - lo) > 64 * @abs(step)) return end;
                var v = lo;
                while ((step > 0 and v <= hi) or (step < 0 and v >= hi)) : (v += step) {
                    r.vars.shrinkRetainingCapacity(mark);
                    try r.vars.append(r.a, .{ .name = text(s, i + 1), .value = .{ .num = v } });
                    try r.run(s, body.from, body.to);
                }
                return end;
            };
        } else if (r.iterList(s, i, j)) |items| {
            var names: [2][]const u8 = .{ "", "" };
            var k = i + 1;
            var n: usize = 0;
            while (k < j and !isName(s, k, "in")) : (k += 1) {
                if (s.toks[k].tag == .name and n < 2) {
                    names[n] = text(s, k);
                    n += 1;
                }
            }
            var index: i64 = 0;
            for (items) |item| {
                if (item.key.len > 0) continue;
                index += 1;
                r.vars.shrinkRetainingCapacity(mark);
                try r.vars.append(r.a, .{ .name = names[0], .value = .{ .num = index } });
                try r.vars.append(r.a, .{ .name = names[1], .value = item.value });
                try r.run(s, body.from, body.to);
            }
            return end;
        }
        // An unknown loop: replay the body once.
        try r.run(s, body.from, body.to);
        return end;
    }

    /// The items of "for k, v in ipairs({ ... }) do" (tokens [i, do_idx)).
    fn iterList(r: *Reader, s: *const Src, i: usize, do_idx: usize) ?[]const Item {
        var k = i + 1;
        while (k < do_idx and !isName(s, k, "in")) k += 1;
        if (k + 2 >= do_idx or !isOp(s, k + 2, "(")) return null;
        if (!isName(s, k + 1, "ipairs") and !isName(s, k + 1, "pairs")) return null;
        const close = matchClose(s, k + 2);
        const v = r.eval(s, .{ .from = k + 3, .to = close }) orelse return null;
        return if (v == .list) v.list else null;
    }

    fn lookup(r: *const Reader, name: []const u8) ?Value {
        var k = r.vars.items.len;
        while (k > 0) {
            k -= 1;
            if (std.mem.eql(u8, r.vars.items[k].name, name)) return r.vars.items[k].value;
        }
        return null;
    }

    fn getenv(r: *const Reader, name: []const u8) ?[]const u8 {
        const v = if (std.mem.eql(u8, name, "XDG_CONFIG_HOME"))
            r.env.config_home
        else if (std.mem.eql(u8, name, "HOME")) r.env.home else "";
        return if (v.len > 0) v else null;
    }

    /// Evaluate "a or b", "a .. b", literals, loop variables, fields of loop
    /// tables, os.getenv("NAME") and table constructors. Null: unknown.
    fn eval(r: *Reader, s: *const Src, range: Range) ?Value {
        var parts: [8]Range = undefined;
        const n = split(s, range.from, range.to, "or", &parts);
        for (parts[0..n]) |p| if (r.concat(s, p)) |v| return v;
        return null;
    }

    fn concat(r: *Reader, s: *const Src, range: Range) ?Value {
        var parts: [8]Range = undefined;
        const n = split(s, range.from, range.to, "..", &parts);
        if (n == 1) return r.arith(s, parts[0]);
        var aw: std.Io.Writer.Allocating = .init(r.a);
        for (parts[0..n]) |p| switch (r.arith(s, p) orelse return null) {
            .str => |v| aw.writer.writeAll(v) catch return null,
            .num => |v| aw.writer.print("{d}", .{v}) catch return null,
            .list => return null,
        };
        return .{ .str = aw.written() };
    }

    /// Integer "+", "-", "*", "%" and unary "-" with the Lua precedence.
    /// Null: an operand is not an integer, or the result overflows.
    fn arith(r: *Reader, s: *const Src, range: Range) ?Value {
        inline for (.{ "+-", "*%" }) |ops| if (lastBinary(s, range, ops)) |k| {
            const lhs = r.arith(s, .{ .from = range.from, .to = k }) orelse return null;
            const rhs = r.arith(s, .{ .from = k + 1, .to = range.to }) orelse return null;
            if (lhs != .num or rhs != .num) return null;
            const x = lhs.num;
            const y = rhs.num;
            return .{ .num = switch (text(s, k)[0]) {
                '+' => std.math.add(i64, x, y) catch return null,
                '-' => std.math.sub(i64, x, y) catch return null,
                '*' => std.math.mul(i64, x, y) catch return null,
                else => if (y > 0) @mod(x, y) else return null,
            } };
        };
        if (range.to > range.from + 1 and isOp(s, range.from, "-")) {
            const v = r.arith(s, .{ .from = range.from + 1, .to = range.to }) orelse return null;
            if (v != .num) return null;
            return .{ .num = std.math.sub(i64, 0, v.num) catch return null };
        }
        return r.term(s, range);
    }

    fn term(r: *Reader, s: *const Src, range: Range) ?Value {
        const from = range.from;
        const n = range.to -| from;
        if (n == 0) return null;
        if (isOp(s, from, "(") and matchClose(s, from) == range.to - 1)
            return r.eval(s, .{ .from = from + 1, .to = range.to - 1 });
        if (isOp(s, from, "{") and matchClose(s, from) == range.to - 1) return r.table(s, range);
        const t = s.toks[from];
        if (n == 1) return switch (t.tag) {
            .string => .{ .str = strValue(r.a, text(s, from)) },
            .number => .{ .num = std.fmt.parseInt(i64, text(s, from), 0) catch return null },
            .name => r.lookup(text(s, from)),
            else => null,
        };
        if (n == 6 and isName(s, from, "os") and isOp(s, from + 1, ".") and
            isName(s, from + 2, "getenv") and isOp(s, from + 3, "(") and
            s.toks[from + 4].tag == .string)
        {
            return .{ .str = r.getenv(strValue(r.a, text(s, from + 4))) orelse return null };
        }
        if (n == 3 and t.tag == .name and isOp(s, from + 1, ".") and s.toks[from + 2].tag == .name)
            return field(r.lookup(text(s, from)) orelse return null, text(s, from + 2));
        return null;
    }

    fn table(r: *Reader, s: *const Src, range: Range) ?Value {
        var parts: [64]Range = undefined;
        const n = split(s, range.from + 1, range.to - 1, ",", &parts);
        var items: std.ArrayList(Item) = .empty;
        for (parts[0..n]) |p| {
            if (p.to <= p.from) continue;
            const keyed = p.to - p.from >= 3 and s.toks[p.from].tag == .name and
                isOp(s, p.from + 1, "=");
            const vr: Range = if (keyed) .{ .from = p.from + 2, .to = p.to } else p;
            const v = r.eval(s, vr) orelse continue;
            const key = if (keyed) text(s, p.from) else "";
            items.append(r.a, .{ .key = key, .value = v }) catch return null;
        }
        return .{ .list = items.items };
    }

    fn evalStr(r: *Reader, s: *const Src, range: Range) ?[]const u8 {
        return switch (r.eval(s, range) orelse return null) {
            .str => |v| v,
            .num => |v| blk: {
                var aw: std.Io.Writer.Allocating = .init(r.a);
                aw.writer.print("{d}", .{v}) catch break :blk null;
                break :blk aw.written();
            },
            .list => null,
        };
    }

    fn evalNum(r: *Reader, s: *const Src, range: Range) ?i64 {
        const v = r.eval(s, range) orelse return null;
        return if (v == .num) v.num else null;
    }

    fn comboOf(r: *Reader, s: *const Src, range: Range) Error![]const u8 {
        const raw = r.evalStr(s, range) orelse return rangeText(s, range);
        return normalize(r.a, raw);
    }

    /// The source text of range with loop variables replaced by literals.
    fn subst(r: *Reader, s: *const Src, range: Range) Error![]const u8 {
        if (range.to <= range.from) return "";
        var aw: std.Io.Writer.Allocating = .init(r.a);
        var last = s.toks[range.from].start;
        var changed = false;
        var j = range.from;
        while (j < range.to) {
            const plain = s.toks[j].tag == .name and !isOp(s, j + 1, "=") and !isMember(s, j);
            var v = (if (plain) r.lookup(text(s, j)) else null) orelse {
                j += 1;
                continue;
            };
            var e = j + 1;
            if (v == .list and isOp(s, e, ".") and s.toks[e + 1].tag == .name) {
                v = field(v, text(s, e + 1)) orelse Value{ .list = &.{} };
                e += 2;
            }
            if (v == .list) {
                j = e;
                continue;
            }
            const w = &aw.writer;
            w.writeAll(s.text[last..s.toks[j].start]) catch return error.OutOfMemory;
            switch (v) {
                .str => |sv| writeString(w, sv) catch return error.OutOfMemory,
                .num => |nv| w.print("{d}", .{nv}) catch return error.OutOfMemory,
                .list => {},
            }
            last = s.toks[e - 1].end;
            changed = true;
            j = e;
        }
        const end = s.toks[range.to - 1].end;
        if (!changed) return s.text[s.toks[range.from].start..end];
        aw.writer.writeAll(s.text[last..end]) catch return error.OutOfMemory;
        return aw.written();
    }
};

/// Record a user file statement: an unbind starts an entry, a bind sets its action.
fn note(a: Allocator, list: *std.ArrayList(Entry), e: Entry) Error!void {
    for (list.items) |*old| {
        if (!std.ascii.eqlIgnoreCase(old.combo, e.combo)) continue;
        if (e.action != null) {
            old.action = e.action;
            old.opts = e.opts;
            old.disabled = e.disabled;
        } else if (e.disabled) {
            old.disabled = true;
        }
        return;
    }
    try list.append(a, e);
}

fn field(v: Value, key: []const u8) ?Value {
    if (v != .list) return null;
    for (v.list) |item| if (std.mem.eql(u8, item.key, key)) return item.value;
    return null;
}

/// True when a line of the /proc/<pid>/maps text maps a file lib<name>.so.
fn libraryMapped(maps: []const u8, name: []const u8) bool {
    var lines = std.mem.splitScalar(u8, maps, '\n');
    while (lines.next()) |line| {
        const base = line[(std.mem.lastIndexOfScalar(u8, line, '/') orelse continue) + 1 ..];
        if (base.len < 6 or !std.mem.startsWith(u8, base, "lib") or !std.mem.endsWith(u8, base, ".so"))
            continue;
        if (std.mem.eql(u8, base[3 .. base.len - 3], name)) return true;
    }
    return false;
}

fn text(s: *const Src, i: usize) []const u8 {
    return s.text[s.toks[i].start..s.toks[i].end];
}

fn rangeText(s: *const Src, range: Range) []const u8 {
    if (range.to <= range.from) return "";
    return s.text[s.toks[range.from].start..s.toks[range.to - 1].end];
}

fn isOp(s: *const Src, i: usize, op: []const u8) bool {
    return i < s.toks.len and s.toks[i].tag == .op and std.mem.eql(u8, text(s, i), op);
}

/// True when the name at i follows "." or ":" (a field, not a variable).
fn isMember(s: *const Src, i: usize) bool {
    return i > 0 and (isOp(s, i - 1, ".") or isOp(s, i - 1, ":"));
}

fn isName(s: *const Src, i: usize, name: []const u8) bool {
    return i < s.toks.len and s.toks[i].tag == .name and std.mem.eql(u8, text(s, i), name);
}

/// The index after a dotted name such as hl.dsp.exec_cmd.
fn pathEnd(s: *const Src, i: usize) usize {
    var j = i + 1;
    while (isOp(s, j, ".") and s.toks[j + 1].tag == .name) j += 2;
    return j;
}

fn opens(s: *const Src, i: usize) bool {
    return isOp(s, i, "(") or isOp(s, i, "{") or isOp(s, i, "[");
}

fn closes(s: *const Src, i: usize) bool {
    return isOp(s, i, ")") or isOp(s, i, "}") or isOp(s, i, "]");
}

/// The index of the bracket that closes the bracket at open (or of eof).
fn matchClose(s: *const Src, open: usize) usize {
    var depth: usize = 0;
    var j = open;
    while (s.toks[j].tag != .eof) : (j += 1) {
        if (opens(s, j)) depth += 1;
        if (closes(s, j)) {
            depth -= 1;
            if (depth == 0) return j;
        }
    }
    return j;
}

fn blockDelta(s: *const Src, i: usize) i32 {
    if (s.toks[i].tag != .name) return 0;
    const w = text(s, i);
    if (std.mem.eql(u8, w, "function") or std.mem.eql(u8, w, "if") or std.mem.eql(u8, w, "do"))
        return 1;
    return if (std.mem.eql(u8, w, "end")) -1 else 0;
}

/// The index after the "end" of the block that the token at i opens.
fn skipBlock(s: *const Src, i: usize) usize {
    var depth: i32 = 1;
    var j = i + 1;
    while (s.toks[j].tag != .eof) : (j += 1) {
        depth += blockDelta(s, j);
        if (depth == 0) return j + 1;
    }
    return j;
}

/// The index after the token at i; a bracket or a function skips to its end.
fn stepOver(s: *const Src, i: usize) usize {
    if (opens(s, i)) return matchClose(s, i) + 1;
    if (isName(s, i, "function")) return skipBlock(s, i);
    return i + 1;
}

fn isKeywordOp(s: *const Src, i: usize) bool {
    return isName(s, i, "and") or isName(s, i, "or") or isName(s, i, "not");
}

/// The token count of the binary operator at i ("//", "<<" and ">>" are two
/// tokens), or 0.
fn binaryLen(s: *const Src, i: usize) usize {
    if (isName(s, i, "and") or isName(s, i, "or")) return 1;
    const ops = [_][]const u8{ "+", "-", "*", "/", "%", "^", "..", "==", "~=", "<", "<=", ">", ">=", "&", "|", "~" };
    for (ops) |op| if (isOp(s, i, op)) {
        const twice = op.len == 1 and std.mem.indexOfScalar(u8, "/<>", op[0]) != null and isOp(s, i + 1, op);
        return if (twice) 2 else 1;
    };
    return 0;
}

/// The index after the Lua expression that starts at i.
fn exprEnd(s: *const Src, i: usize) usize {
    var j = i;
    while (true) {
        while (isOp(s, j, "-") or isOp(s, j, "#") or isOp(s, j, "~") or isName(s, j, "not")) j += 1;
        if (s.toks[j].tag == .eof) return j;
        j = stepOver(s, j);
        // Suffixes: fields, methods, indexes and call arguments.
        while (s.toks[j].tag != .eof) {
            if ((isOp(s, j, ".") or isOp(s, j, ":")) and s.toks[j + 1].tag == .name) {
                j += 2;
            } else if (opens(s, j) or s.toks[j].tag == .string) {
                j = stepOver(s, j);
            } else break;
        }
        const n = binaryLen(s, j);
        if (n == 0) return j;
        j += n;
    }
}

/// The index of the last top-level binary operator in range whose character
/// is in ops, or null. An operator is binary when an operand comes before it.
fn lastBinary(s: *const Src, range: Range, ops: []const u8) ?usize {
    var found: ?usize = null;
    var operand = false;
    var j = range.from;
    while (j < range.to) {
        if (s.toks[j].tag == .op and !opens(s, j)) {
            const w = text(s, j);
            if (operand and w.len == 1 and std.mem.indexOfScalar(u8, ops, w[0]) != null) found = j;
            operand = false;
            j += 1;
            continue;
        }
        operand = !isKeywordOp(s, j);
        j = @min(range.to, stepOver(s, j));
    }
    return found;
}

/// Split tokens [from, to) at the top-level separator sep. Returns the count.
fn split(s: *const Src, from: usize, to: usize, sep: []const u8, out: []Range) usize {
    if (to <= from) return 0;
    var n: usize = 0;
    var start = from;
    var j = from;
    while (j < to) {
        const at_sep = std.mem.eql(u8, text(s, j), sep) and
            (s.toks[j].tag == .op or s.toks[j].tag == .name);
        if (at_sep and n + 1 < out.len) {
            out[n] = .{ .from = start, .to = j };
            n += 1;
            start = j + 1;
            j += 1;
            continue;
        }
        j = @min(to, stepOver(s, j));
    }
    out[n] = .{ .from = start, .to = to };
    return n + 1;
}

// ---- combos, actions and options

const mod_names = [_][]const u8{ "SUPER", "CTRL", "ALT", "SHIFT" };

fn modIndex(part: []const u8) ?usize {
    const groups = [_][]const []const u8{
        &.{ "SUPER", "WIN", "LOGO", "MOD4" },
        &.{ "CTRL", "CONTROL" },
        &.{ "ALT", "MOD1" },
        &.{"SHIFT"},
    };
    for (groups, 0..) |g, i| for (g) |name| if (std.ascii.eqlIgnoreCase(part, name)) return i;
    return null;
}

/// "shift+super + Return" gives "SUPER + SHIFT + Return".
pub fn normalize(a: Allocator, raw: []const u8) Error![]const u8 {
    var mods: [4]bool = @splat(false);
    var extra: [4][]const u8 = undefined;
    var n_extra: usize = 0;
    var key: []const u8 = "";
    var it = std.mem.splitScalar(u8, raw, '+');
    while (it.next()) |p| {
        const part = std.mem.trim(u8, p, " \t");
        if (part.len == 0) continue;
        if (key.len > 0 and n_extra < extra.len) {
            extra[n_extra] = key;
            n_extra += 1;
        }
        key = "";
        if (modIndex(part)) |m| mods[m] = true else key = part;
    }
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    for (mods, mod_names) |on, name| {
        if (on) w.print("{s} + ", .{name}) catch return error.OutOfMemory;
    }
    for (extra[0..n_extra]) |e| w.print("{s} + ", .{e}) catch return error.OutOfMemory;
    w.writeAll(key) catch return error.OutOfMemory;
    var out = aw.written();
    if (key.len == 0 and out.len >= 3) out = out[0 .. out.len - 3];
    return out;
}

pub const Action = struct { name: []const u8, args: []const u8 };

/// The dispatcher and the arguments of an action, for display.
/// "hl.dsp.exec_cmd(\"ghostty\")" gives .{ "exec_cmd", "ghostty" }.
pub fn describe(action: []const u8) Action {
    const s = std.mem.trim(u8, action, " \t\r\n");
    if (std.mem.startsWith(u8, s, "function")) return .{ .name = "function", .args = "" };
    const open = std.mem.indexOfScalar(u8, s, '(') orelse return .{ .name = s, .args = "" };
    const prefix = "hl.dsp.";
    const name = if (std.mem.startsWith(u8, s, prefix)) s[prefix.len..open] else s[0..open];
    const close = std.mem.lastIndexOfScalar(u8, s, ')') orelse s.len;
    var args = std.mem.trim(u8, s[open + 1 .. @max(open + 1, close)], " \t\r\n");
    if (args.len >= 2 and (args[0] == '"' or args[0] == '\'') and args[args.len - 1] == args[0] and
        std.mem.indexOfScalar(u8, args[1 .. args.len - 1], args[0]) == null)
    {
        args = args[1 .. args.len - 1];
    }
    return .{ .name = name, .args = args };
}

/// True when the action works outside its source file (no local functions).
pub fn portable(action: []const u8) bool {
    const s = std.mem.trim(u8, action, " \t\r\n");
    return std.mem.startsWith(u8, s, "hl.") or std.mem.startsWith(u8, s, "function");
}

/// The Lua action for an input text: a Lua expression (hl.* or function)
/// stays as it is; other text becomes a shell command (hl.dsp.exec_cmd).
pub fn actionFromInput(a: Allocator, input: []const u8) Error![]const u8 {
    const s = std.mem.trim(u8, input, " \t\r\n");
    if (portable(s)) return s;
    var aw: std.Io.Writer.Allocating = .init(a);
    aw.writer.writeAll("hl.dsp.exec_cmd(") catch return error.OutOfMemory;
    writeString(&aw.writer, s) catch return error.OutOfMemory;
    aw.writer.writeByte(')') catch return error.OutOfMemory;
    return aw.written();
}

/// The description option of a bind ("" when none).
pub fn description(opts: []const u8) []const u8 {
    const at = std.mem.indexOf(u8, opts, "description") orelse return "";
    const rest = std.mem.trimStart(u8, opts[at + "description".len ..], " \t");
    if (rest.len == 0 or rest[0] != '=') return "";
    const v = std.mem.trimStart(u8, rest[1..], " \t");
    if (v.len < 2 or (v[0] != '"' and v[0] != '\'')) return "";
    const end = std.mem.indexOfScalarPos(u8, v, 1, v[0]) orelse return "";
    return v[1..end];
}

/// True when the options set flag to true, for example "release".
pub fn hasFlag(opts: []const u8, flag: []const u8) bool {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, opts, from, flag)) |at| {
        from = at + flag.len;
        if (at > 0 and isNameChar(opts[at - 1])) continue;
        const rest = std.mem.trimStart(u8, opts[from..], " \t");
        if (rest.len == 0 or rest[0] != '=') continue;
        if (std.mem.startsWith(u8, std.mem.trimStart(u8, rest[1..], " \t"), "true")) return true;
    }
    return false;
}

/// Mark active binds that share a combo (and the release flag) with an other one.
pub fn markConflicts(set: *Set) void {
    const all = set.binds.items;
    for (all, 0..) |*b, i| {
        if (!b.active) continue;
        for (all[i + 1 ..]) |*o| {
            if (!o.active or !std.ascii.eqlIgnoreCase(b.combo, o.combo)) continue;
            if (hasFlag(b.opts, "release") != hasFlag(o.opts, "release")) continue;
            b.conflict = true;
            o.conflict = true;
        }
    }
}

/// The number of active binds with a conflict.
pub fn conflictCount(set: *const Set) usize {
    var n: usize = 0;
    for (set.binds.items) |b| {
        if (b.active and b.conflict) n += 1;
    }
    return n;
}

// ---- user entries

pub fn findEntry(list: []const Entry, combo: []const u8) ?usize {
    for (list, 0..) |e, i| if (std.ascii.eqlIgnoreCase(e.combo, combo)) return i;
    return null;
}

pub fn hasEntry(list: []const Entry, combo: []const u8) bool {
    return findEntry(list, combo) != null;
}

/// A new list with e (an entry with the same combo is replaced).
pub fn setEntry(a: Allocator, list: []const Entry, e: Entry) Error![]Entry {
    var out: std.ArrayList(Entry) = .empty;
    var done = false;
    for (list) |old| {
        const same = std.ascii.eqlIgnoreCase(old.combo, e.combo);
        try out.append(a, if (same) e else old);
        done = done or same;
    }
    if (!done) try out.append(a, e);
    return out.items;
}

/// A new list without the entry of combo.
pub fn dropEntry(a: Allocator, list: []const Entry, combo: []const u8) Error![]Entry {
    var out: std.ArrayList(Entry) = .empty;
    for (list) |old| {
        if (!std.ascii.eqlIgnoreCase(old.combo, combo)) try out.append(a, old);
    }
    return out.items;
}

fn writeString(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    try w.writeByte('"');
    for (s) |ch| switch (ch) {
        '"', '\\' => {
            try w.writeByte('\\');
            try w.writeByte(ch);
        },
        '\n' => try w.writeAll("\\n"),
        else => try w.writeByte(ch),
    };
    try w.writeByte('"');
}

/// A bind in a pcall, so that a bad action does not stop the config.
fn writeBind(w: *std.Io.Writer, combo: []const u8, action: []const u8, opts: []const u8) !void {
    try w.writeAll("pcall(function() hl.bind(");
    try writeString(w, combo);
    try w.print(", {s}", .{action});
    if (opts.len > 0) try w.print(", {s}", .{opts});
    try w.writeAll(") end)\n");
}

fn writeUnbind(w: *std.Io.Writer, combo: []const u8) !void {
    try w.writeAll("pcall(hl.unbind, ");
    try writeString(w, combo);
    try w.writeAll(")\n");
}

/// The text of the user shortcut file.
pub fn renderUser(w: *std.Io.Writer, entries: []const Entry) !void {
    try w.writeAll("-- Calico shortcuts. The Shortcuts page of calico-shell settings\n" ++
        "-- writes this file. Each entry unbinds a combo, then binds the new action.\n");
    for (entries) |e| {
        if (e.disabled and e.action == null) try w.writeAll(disabled_marker ++ "\n");
        try writeUnbind(w, e.combo);
        if (e.action) |act| {
            if (e.disabled) try w.writeAll(disabled_marker ++ " ");
            try writeBind(w, e.combo, act, e.opts);
        }
    }
}

/// Create `$XDG_CONFIG_HOME/calico-shell/binds.lua` with an empty header if
/// missing, without overwriting an existing user shortcut file.
pub fn ensureUserFile(gpa: Allocator, config_home: []const u8) bool {
    if (config_home.len == 0) return false;
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    const a = tmp.allocator();
    const path_z = files.joinZ(a, &.{ config_home, user_rel }) orelse return false;
    if (files.read(a, path_z, 1) != null) return true;
    const path: []const u8 = path_z;
    if (std.fs.path.dirname(path)) |dir| _ = files.makePath(dir);
    var aw: std.Io.Writer.Allocating = .init(a);
    renderUser(&aw.writer, &.{}) catch return false;
    return files.writeAtomic(path, aw.written());
}

/// Lua text that changes a running Hyprland from the old user entries to the
/// new ones: unbind every touched combo, bind the base binds of the combos
/// that the user file no longer changes, then load the user file again.
/// base: the binds without the user file (Env.skip).
pub fn renderApply(
    w: *std.Io.Writer,
    old: []const Entry,
    new: []const Entry,
    base: *const Set,
    user_path: []const u8,
) !void {
    for (old, 0..) |e, i| {
        if (findEntry(old[0..i], e.combo) == null) try writeUnbind(w, e.combo);
    }
    for (new, 0..) |e, i| {
        if (findEntry(new[0..i], e.combo) == null and !hasEntry(old, e.combo))
            try writeUnbind(w, e.combo);
    }
    for (old, 0..) |e, i| {
        if (hasEntry(new, e.combo) or findEntry(old[0..i], e.combo) != null) continue;
        for (base.binds.items) |b| {
            if (b.active and std.ascii.eqlIgnoreCase(b.combo, e.combo))
                try writeBind(w, b.combo, b.action, b.opts);
        }
    }
    try w.writeAll("pcall(dofile, ");
    try writeString(w, user_path);
    try w.writeAll(")\n");
}

// ---- tests

const fake_files = [_][2][]const u8{
    .{ "/home/u/.config/calico/hyprland.lua",
        \\dofile("/etc/xdg/calico/hyprland.lua")
        \\hl.bind("SUPER + T", hl.dsp.exec_cmd("kitty"))
        \\local m = require("mine")
        \\pcall(dofile, "/home/u/.config/calico-shell/binds.lua")
    },
    .{ "/etc/xdg/calico/hyprland.lua",
        \\-- system
        \\hl.bind("SUPER + Q",      hl.dsp.window.close())
        \\hl.bind("SUPER + Super_L", hl.dsp.exec_cmd("shell launcher toggle"),
        \\    { release = true, description = "Launcher" })
        \\for _, dir in ipairs({
        \\    { key = "left", dir = "left" },
        \\    { key = "right", dir = "right" },
        \\}) do
        \\    hl.bind("SUPER + " .. dir.key, hl.dsp.focus({ direction = dir.dir }))
        \\end
        \\for i = 1, 3 do
        \\    hl.bind("SUPER + SHIFT + " .. i, hl.dsp.window.move({ workspace = i }))
        \\end
        \\local function resizeBy(dx, dy)
        \\    return function() hl.bind("SUPER + X", hl.dsp.exit()) end
        \\end
        \\hl.bind("SUPER + minus", resizeBy(-1, 0), { repeating = true })
        \\if hl.plugin and hl.plugin.hymission then
        \\    pcall(hl.unbind, "SUPER + A")
        \\    hl.bind("SUPER + A", function ()
        \\        hl.plugin.hymission.toggle("forceall")
        \\    end, { description = "Mission Control" })
        \\end
        \\hl.bind("ALT + F4", hl.dsp.window.close())
        \\hl.bind("alt+f4", hl.dsp.window.kill())
        \\pcall(dofile, (os.getenv("XDG_CONFIG_HOME") or ((os.getenv("HOME") or "")
        \\    .. "/.config")) .. "/calico-shell/binds.lua")
    },
    .{ "/home/u/.config/calico-shell/binds.lua",
        \\pcall(hl.unbind, "SUPER + Q")
        \\pcall(hl.unbind, "SUPER + T")
        \\pcall(function() hl.bind("SUPER + T", hl.dsp.exec_cmd("foot")) end)
    },
    .{ "/home/u/.config/calico/mine.lua", "hl.bind(\"SUPER + M\", hl.dsp.exec_cmd('m'))" },
    .{ "/home/u/.config/hypr/hyprland.lua",
        \\local terminal    = "kitty"
        \\local mainMod = "SUPER" -- Sets "Windows" key as main modifier
        \\hl.bind(mainMod .. " + Q", hl.dsp.exec_cmd(terminal))
        \\local closeWindowBind = hl.bind(mainMod .. " + C", hl.dsp.window.close())
        \\for i = 1, 10 do
        \\    local key = i % 10 -- 10 maps to key 0
        \\    hl.bind(mainMod .. " + " .. key,             hl.dsp.focus({ workspace = i}))
        \\    hl.bind(mainMod .. " + SHIFT + " .. key,     hl.dsp.window.move({ workspace = i }))
        \\end
        \\for i = 10, 1, -3 do
        \\    hl.bind("CTRL + " .. i * 2 - 1, hl.dsp.focus({ workspace = i }))
        \\end
        \\local key = "K"
        \\local key = unknown()
        \\hl.bind("ALT + " .. key, hl.dsp.exit())
        \\local cfgDir = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/calico-shell"
        \\pcall(dofile, cfgDir .. "/binds.lua")
    },
};

fn fakeRead(_: Allocator, path: []const u8) ?[]const u8 {
    for (fake_files) |f| if (std.mem.eql(u8, f[0], path)) return f[1];
    return null;
}

const test_env: Env = .{ .config_home = "/home/u/.config", .home = "/home/u", .read = fakeRead };

fn findActive(set: *const Set, combo: []const u8) ?Bind {
    for (set.binds.items) |b| if (b.active and std.mem.eql(u8, b.combo, combo)) return b;
    return null;
}

test "load follows dofile, pcall(dofile) and require in load order" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const set = load(arena.allocator(), fake_files[0][0], test_env);
    try std.testing.expectEqual(@as(usize, 4), set.files.items.len);
    try std.testing.expectEqualStrings(fake_files[1][0], set.files.items[1]);
    try std.testing.expectEqualStrings(fake_files[2][0], set.files.items[2]);
    try std.testing.expectEqualStrings(fake_files[3][0], set.files.items[3]);
    const m = findActive(&set, "SUPER + M") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u8, 3), m.file);
}

test "load expands loops, skips function bodies and keeps actions" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const set = load(arena.allocator(), fake_files[1][0], test_env);
    const left = findActive(&set, "SUPER + left") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("hl.dsp.focus({ direction = \"left\" })", left.action);
    try std.testing.expect(findActive(&set, "SUPER + right") != null);
    const w3 = findActive(&set, "SUPER + SHIFT + 3") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("hl.dsp.window.move({ workspace = 3 })", w3.action);
    try std.testing.expectEqual(@as(u32, 12), w3.line);
    try std.testing.expect(findActive(&set, "SUPER + SHIFT + 4") == null);
    try std.testing.expect(findActive(&set, "SUPER + X") == null);
    const minus = findActive(&set, "SUPER + minus") orelse return error.TestUnexpectedResult;
    try std.testing.expect(!portable(minus.action));
    try std.testing.expect(hasFlag(minus.opts, "repeating"));
    const sup = findActive(&set, "SUPER + Super_L") orelse return error.TestUnexpectedResult;
    try std.testing.expect(hasFlag(sup.opts, "release"));
    try std.testing.expectEqualStrings("Launcher", description(sup.opts));
    const mc = findActive(&set, "SUPER + A") orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.startsWith(u8, mc.action, "function"));
    try std.testing.expectEqualStrings("Mission Control", description(mc.opts));
}

test "load reads locals and integer arithmetic of the stock configuration" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const set = load(arena.allocator(), fake_files[4][0], test_env);
    // local cfgDir ... pcall(dofile, cfgDir .. "/binds.lua") loads the user file.
    try std.testing.expectEqual(@as(usize, 2), set.files.items.len);
    try std.testing.expectEqualStrings(fake_files[2][0], set.files.items[1]);
    try std.testing.expect(findActive(&set, "SUPER + Q") == null);
    const q = set.binds.items[0];
    try std.testing.expectEqualStrings("SUPER + Q", q.combo);
    try std.testing.expectEqualStrings("hl.dsp.exec_cmd(\"kitty\")", q.action);
    try std.testing.expectEqual(@as(?u8, 1), q.removed_by);
    const c = findActive(&set, "SUPER + C") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("hl.dsp.window.close()", c.action);
    // i % 10: workspace 10 is on key 0, and no key "10" exists.
    const w0 = findActive(&set, "SUPER + 0") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("hl.dsp.focus({ workspace = 10})", w0.action);
    try std.testing.expect(findActive(&set, "SUPER + SHIFT + 1") != null);
    try std.testing.expect(findActive(&set, "SUPER + 10") == null);
    // i * 2 - 1 with the step -3: i = 10, 7, 4, 1.
    try std.testing.expect(findActive(&set, "CTRL + 19") != null);
    try std.testing.expect(findActive(&set, "CTRL + 13") != null);
    try std.testing.expect(findActive(&set, "CTRL + 10") == null);
    try std.testing.expect(findActive(&set, "CTRL + 4") == null);
    // A local with an unknown value hides the earlier local of the same name.
    try std.testing.expect(findActive(&set, "ALT + K") == null);
    try std.testing.expectEqual(@as(usize, 0), conflictCount(&set));
}

test "load skips the block of a plugin that Hyprland has not loaded" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // Without a map, the hymission block runs (test "load expands loops").
    var env = test_env;
    env.maps = "7f00-7f01 r-xp 0 00:00 1 /usr/lib/libc.so.6\n" ++
        "7f02-7f03 r-xp 0 00:00 2 /nix/store/x-hyprbars/lib/libhyprbars.so\n";
    const without = load(arena.allocator(), fake_files[1][0], env);
    try std.testing.expect(findActive(&without, "SUPER + A") == null);
    try std.testing.expect(findActive(&without, "ALT + F4") != null);
    env.maps = "7f00-7f01 r-xp 0 00:00 3 /nix/store/x-hymission/lib/libhymission.so\n";
    const with = load(arena.allocator(), fake_files[1][0], env);
    try std.testing.expect(findActive(&with, "SUPER + A") != null);
}

test "user file unbinds, overrides and conflicts" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const set = load(arena.allocator(), fake_files[0][0], test_env);
    const user = set.fileIndex(fake_files[2][0]) orelse return error.TestUnexpectedResult;
    try std.testing.expect(findActive(&set, "SUPER + Q") == null);
    for (set.binds.items) |b| {
        if (!std.mem.eql(u8, b.combo, "SUPER + Q")) continue;
        try std.testing.expectEqual(user, b.removed_by.?);
    }
    // The user file loads last again, so its SUPER + T wins over the root file.
    const t = findActive(&set, "SUPER + T") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("hl.dsp.exec_cmd(\"foot\")", t.action);
    try std.testing.expectEqual(user, t.file);
    try std.testing.expect(!t.conflict);
    // "ALT + F4" and "alt+f4" are one combo: a conflict.
    const f4 = findActive(&set, "ALT + F4") orelse return error.TestUnexpectedResult;
    try std.testing.expect(f4.conflict);
    try std.testing.expectEqual(@as(usize, 2), conflictCount(&set));
    // The base view leaves the user file out.
    var env = test_env;
    env.skip = fake_files[2][0];
    const base = load(arena.allocator(), fake_files[0][0], env);
    try std.testing.expect(findActive(&base, "SUPER + Q") != null);
}

test "normalize, describe and actionFromInput" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const eq = std.testing.expectEqualStrings;
    try eq("SUPER + SHIFT + Return", try normalize(a, "shift+super + Return"));
    try eq("CTRL + ALT + BackSpace", try normalize(a, "ALT + CONTROL + BackSpace"));
    try eq("Print", try normalize(a, " Print "));
    try eq("SUPER", try normalize(a, "SUPER"));
    const d = describe("hl.dsp.exec_cmd(\"ghostty\")");
    try eq("exec_cmd", d.name);
    try eq("ghostty", d.args);
    const d2 = describe("hl.dsp.window.fullscreen({ mode = \"maximized\" })");
    try eq("window.fullscreen", d2.name);
    try eq("{ mode = \"maximized\" }", d2.args);
    try eq("hl.dsp.exec_cmd(\"a \\\"b\\\"\")", try actionFromInput(a, " a \"b\" "));
    try eq("hl.dsp.exit()", try actionFromInput(a, "hl.dsp.exit()"));
    try std.testing.expect(!hasFlag("{ unrelease = true }", "release"));
}

test "user entries round trip and the apply text" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var list = try setEntry(a, &.{}, .{ .combo = "SUPER + Q" });
    list = try setEntry(a, list, .{ .combo = "SUPER + T", .action = "hl.dsp.exec_cmd(\"foot\")" });
    list = try setEntry(a, list, .{
        .combo = "SUPER + Y",
        .action = "function() hl.dsp.exit() end",
        .opts = "{ locked = true }",
    });
    var aw: std.Io.Writer.Allocating = .init(a);
    try renderUser(&aw.writer, list);
    const back = try parseEntries(a, aw.written());
    try std.testing.expectEqual(@as(usize, 3), back.len);
    try std.testing.expect(back[0].action == null);
    try std.testing.expectEqualStrings("hl.dsp.exec_cmd(\"foot\")", back[1].action.?);
    try std.testing.expectEqualStrings("{ locked = true }", back[2].opts);
    const fewer = try dropEntry(a, list, "super + q");
    try std.testing.expectEqual(@as(usize, 2), fewer.len);
    // Drop SUPER + Q: the apply text binds the base SUPER + Q again.
    var env = test_env;
    env.skip = fake_files[2][0];
    const base = load(a, fake_files[0][0], env);
    var ap: std.Io.Writer.Allocating = .init(a);
    try renderApply(&ap.writer, list, fewer, &base, fake_files[2][0]);
    const out = ap.written();
    try std.testing.expect(std.mem.indexOf(u8, out, "pcall(hl.unbind, \"SUPER + Q\")") != null);
    const rebind = "pcall(function() hl.bind(\"SUPER + Q\", hl.dsp.window.close()) end)";
    try std.testing.expect(std.mem.indexOf(u8, out, rebind) != null);
    const tail = "pcall(dofile, \"" ++ fake_files[2][0] ++ "\")\n";
    try std.testing.expect(std.mem.endsWith(u8, out, tail));
}

test "ensureUserFile creates empty binds.lua and preserves existing edits" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const home = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    const gpa = std.testing.allocator;
    try std.testing.expect(ensureUserFile(gpa, home));
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const p = files.joinZ(a, &.{ home, user_rel }).?;
    const created = files.read(a, p, 4096).?;
    try std.testing.expect(std.mem.startsWith(u8, created, "-- Calico shortcuts."));
    try std.testing.expect(files.writeAtomic(p, "-- custom\n"));
    try std.testing.expect(ensureUserFile(gpa, home));
    try std.testing.expectEqualStrings("-- custom\n", files.read(a, p, 4096).?);
}

test "disabled user and base shortcut entries round trip via comments" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var list = try setEntry(a, &.{}, .{ .combo = "SUPER + Q", .disabled = true });
    list = try setEntry(a, list, .{
        .combo = "SUPER + T",
        .action = "hl.dsp.exec_cmd(\"foot\")",
        .disabled = true,
    });
    list = try setEntry(a, list, .{ .combo = "SUPER + K" });
    var aw: std.Io.Writer.Allocating = .init(a);
    try renderUser(&aw.writer, list);
    const txt = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, txt, "-- disabled:\npcall(hl.unbind") != null);
    try std.testing.expect(std.mem.indexOf(u8, txt, "-- disabled: pcall(function()") != null);
    const back = try parseEntries(a, txt);
    try std.testing.expectEqual(@as(usize, 3), back.len);
    try std.testing.expect(back[0].disabled and back[0].action == null);
    try std.testing.expect(back[1].disabled);
    try std.testing.expectEqualStrings("hl.dsp.exec_cmd(\"foot\")", back[1].action.?);
    try std.testing.expect(!back[2].disabled and back[2].action == null);
}
