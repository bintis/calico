// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Repository lint checker for Calico:
//! - Every first-party code file <= 2000 lines.
//! - Every changed or new Zig line <= 100 UTF-8 code points.
//! - Zero-copy AST & zlinter enforcement on changed or new first-party Zig lines.
//! - Net first-party product lines and function counts compared against merge-base.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;

const limit: usize = 100;
const file_limit: usize = 2000;

const code_exts = [_][]const u8{
    ".zig", ".zon", ".c",  ".h",  ".cpp", ".cc", ".hpp", ".glsl",
    ".vert", ".frag", ".comp", ".sh", ".nix", ".py", ".lua",
};
const first_party_exts = [_][]const u8{
    ".zig", ".c", ".h", ".cpp", ".hpp", ".glsl", ".vert", ".frag", ".comp",
};
const skip_dirs = [_][]const u8{
    "deps/",
    "shell/deps/",
    "zig-pkg/",
    "shell/zig-pkg/",
    "patches/",
    "wip/",
};
const exempt = skip_dirs ++ [_][]const u8{
    "shell/build-support/",
    "shell/build.zig",
    "shell/build.zig.zon",
    "tools/",
    "shell/tools/",
    "applets/",
    "plugins/",
};

const Ban = struct { name: []const u8, receiver: ?[]const u8 = null };
const copy_bans = [_]Ban{
    .{ .name = "@memcpy" },
    .{ .name = "@memmove" },
    .{ .name = "dupe" },
    .{ .name = "dupeZ" },
    .{ .name = "dupeSentinel" },
    .{ .name = "clone" },
    .{ .name = "copyForwards" },
    .{ .name = "copyBackwards" },
    .{ .name = "appendSlice" },
    .{ .name = "appendSliceAssumeCapacity" },
    .{ .name = "insertSlice" },
    .{ .name = "allocPrint" },
    .{ .name = "allocPrintSentinel" },
    .{ .name = "replaceOwned" },
    .{ .name = "concat", .receiver = "mem" },
    .{ .name = "concatWithSentinel", .receiver = "mem" },
    .{ .name = "join", .receiver = "mem" },
    .{ .name = "join", .receiver = "path" },
    .{ .name = "joinZ", .receiver = "mem" },
    .{ .name = "joinZ", .receiver = "path" },
};

const Total = struct {
    lines: usize = 0,
    tests: usize = 0,
    fns: usize = 0,
};
const Found = struct {
    files: usize = 0,
    lines: usize = 0,
    copies: usize = 0,
    size: Total = .{},
};

const Spans = []const [2]usize;
const Changes = std.StringHashMapUnmanaged(Spans);
const Tracked = std.StringHashMapUnmanaged(void);

fn listed(name: []const u8, skip: []const []const u8, extensions: []const []const u8) bool {
    for (skip) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return false;
        if (std.mem.eql(u8, std.fs.path.basename(name), prefix)) return false;
    }
    for (extensions) |ext| {
        if (std.mem.endsWith(u8, name, ext)) return true;
    }
    return false;
}

fn isTestFile(name: []const u8) bool {
    var parts = std.mem.splitBackwardsScalar(u8, std.fs.path.stem(name), '_');
    return std.mem.eql(u8, std.mem.trimEnd(u8, parts.first(), "s"), "test");
}

fn isCFamily(name: []const u8) bool {
    return std.mem.endsWith(u8, name, ".c") or
        std.mem.endsWith(u8, name, ".cpp") or
        std.mem.endsWith(u8, name, ".hpp");
}

fn countCFns(text: []const u8) usize {
    const blocked = [_][]const u8{ "if", "for", "while", "switch", "catch", "else", "do" };
    var count: usize = 0;
    var depth: usize = 0;
    var paren: usize = 0;
    var saw_close = false;
    var kw_ctrl = false;
    var i: usize = 0;
    while (i < text.len) {
        const ch = text[i];
        if (ch == '/' and i + 1 < text.len and text[i + 1] == '/') {
            i = std.mem.indexOfScalarPos(u8, text, i + 2, '\n') orelse text.len;
            continue;
        }
        if (ch == '/' and i + 1 < text.len and text[i + 1] == '*') {
            i = (std.mem.indexOfPos(u8, text, i + 2, "*/") orelse text.len - 2) + 2;
            continue;
        }
        if (ch == '"' or ch == '\'') {
            i += 1;
            while (i < text.len and text[i] != ch) : (i += 1) {
                if (text[i] == '\\' and i + 1 < text.len) i += 1;
            }
            if (i < text.len) i += 1;
            continue;
        }
        if (ch == '#' and (i == 0 or text[i - 1] == '\n')) {
            while (i < text.len) {
                const nl = std.mem.indexOfScalarPos(u8, text, i, '\n') orelse text.len;
                const cont = nl > 0 and text[nl - 1] == '\\';
                i = if (nl < text.len) nl + 1 else text.len;
                if (!cont) break;
            }
            continue;
        }
        if (std.ascii.isAlphabetic(ch) or ch == '_') {
            const start = i;
            while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_')) i += 1;
            if (paren == 0 and !saw_close) {
                kw_ctrl = false;
                for (blocked) |b| {
                    if (std.mem.eql(u8, b, text[start..i])) {
                        kw_ctrl = true;
                        break;
                    }
                }
            }
            continue;
        }
        if (ch == '(') {
            paren += 1;
        } else if (ch == ')') {
            if (paren > 0) paren -= 1;
            if (paren == 0) saw_close = !kw_ctrl;
        } else if (ch == ';') {
            saw_close = false;
            kw_ctrl = false;
        } else if (ch == '{') {
            if (saw_close and depth <= 1) count += 1;
            depth += 1;
            saw_close = false;
            kw_ctrl = false;
        } else if (ch == '}') {
            if (depth > 0) depth -= 1;
            saw_close = false;
            kw_ctrl = false;
        }
        i += 1;
    }
    return count;
}

fn inside(spans: []const [2]usize, offset: usize) bool {
    for (spans) |span| {
        if (offset >= span[0] and offset <= span[1]) return true;
    }
    return false;
}

fn within(spans: Spans, line: usize) bool {
    for (spans) |span| {
        if (line >= span[0] and line < span[1]) return true;
    }
    return false;
}

fn pickBan(name: []const u8, receiver: ?[]const u8) ?[]const u8 {
    for (copy_bans) |ban| {
        if (!std.mem.eql(u8, ban.name, name)) continue;
        const want = ban.receiver orelse return name;
        if (std.mem.eql(u8, want, receiver orelse continue)) return name;
    }
    return null;
}

fn bannedNode(tree: Ast, node: Ast.Node.Index) ?[]const u8 {
    var buffer: [1]Ast.Node.Index = undefined;
    var receiver: ?[]const u8 = null;
    const name = switch (tree.nodeTag(node)) {
        .builtin_call, .builtin_call_comma, .builtin_call_two, .builtin_call_two_comma => {
            return pickBan(tree.tokenSlice(tree.nodeMainToken(node)), null);
        },
        .assign => {
            const rhs = tree.nodeData(node).node_and_node[1];
            return if (tree.nodeTag(rhs) == .deref) "a by-value .* read" else null;
        },
        .simple_var_decl, .local_var_decl, .aligned_var_decl, .global_var_decl => {
            const init_node = tree.fullVarDecl(node).?.ast.init_node.unwrap() orelse return null;
            return if (tree.nodeTag(init_node) == .deref) "a by-value .* read" else null;
        },
        else => blk: {
            const call = tree.fullCall(&buffer, node) orelse return null;
            const callee = call.ast.fn_expr;
            const last = tree.lastToken(callee);
            if (tree.nodeTag(callee) == .field_access) receiver = tree.tokenSlice(last - 2);
            break :blk tree.tokenSlice(last);
        },
    };
    return pickBan(name, receiver);
}

fn lineAtOffset(text: []const u8, offset: usize) usize {
    const end = @min(offset, text.len);
    return std.mem.count(u8, text[0..end], "\n") + 1;
}

fn measureAndAudit(
    gpa: Allocator,
    name: []const u8,
    text: [:0]const u8,
    check_copies: bool,
    spans: ?Spans,
    out: ?*Io.Writer,
    copies_found: ?*usize,
) !Total {
    const open = text.len != 0 and text[text.len - 1] != '\n';
    var size: Total = .{ .lines = std.mem.count(u8, text, "\n") + @intFromBool(open) };
    if (isCFamily(name)) {
        size.fns = countCFns(text);
        return size;
    }
    if (!std.mem.endsWith(u8, name, ".zig")) return size;
    if (isTestFile(name)) return .{ .lines = size.lines, .tests = size.lines };
    var tree = try Ast.parse(gpa, text, .{});
    defer tree.deinit(gpa);
    var tests: std.ArrayList([2]usize) = .empty;
    defer tests.deinit(gpa);
    const tags = tree.nodes.items(.tag);
    for (tags, 0..) |tag, index| {
        if (tag != .test_decl) continue;
        const node: Ast.Node.Index = @fromBackingInt(@intCast(index));
        const head = text[0..tree.tokenStart(tree.firstToken(node))];
        const first = std.mem.trimEnd(u8, head, " \t\r\n").len;
        const span: [2]usize = .{ first, tree.tokenStart(tree.lastToken(node)) };
        size.tests += std.mem.count(u8, text[span[0]..span[1]], "\n") + @intFromBool(first == 0);
        try tests.append(gpa, span);
    }
    for (tags, 0..) |tag, index| {
        if (tag != .fn_decl) continue;
        const start = tree.tokenStart(tree.firstToken(@fromBackingInt(@intCast(index))));
        size.fns += @intFromBool(!inside(tests.items, start));
    }
    if (check_copies) {
        for (0..tree.nodes.len) |index| {
            const node: Ast.Node.Index = @fromBackingInt(@intCast(index));
            const reason = bannedNode(tree, node) orelse continue;
            const start = tree.tokenStart(tree.firstToken(node));
            if (inside(tests.items, start)) continue;
            const line_no = lineAtOffset(text, start);
            if (spans) |changed| if (!within(changed, line_no)) continue;
            if (out) |w| {
                try w.print("{s}:{d}: zero_copy: {s} copies data; borrow it instead\n", .{
                    name, line_no, reason,
                });
            }
            if (copies_found) |cf| cf.* += 1;
        }
    }
    return size;
}

fn checkLineWidths(
    text: []const u8,
    name: []const u8,
    spans: ?Spans,
    long: *Io.Writer,
    found: *Found,
) !void {
    var number: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| : (number += 1) {
        if (raw.len == 0 and lines.index == null) break;
        const line = std.mem.trimEnd(u8, raw, "\r");
        const length = std.unicode.utf8CountCodepoints(line) catch line.len;
        if (length <= limit) continue;
        if (spans) |changed| if (!within(changed, number + 1)) continue;
        try long.print("{s}:{d}: {d} cp: {s}\n", .{
            name, number + 1, length, line[0..@min(line.len, 60)],
        });
        found.lines += 1;
    }
}

fn scan(
    io: Io,
    dir: Io.Dir,
    gpa: Allocator,
    list: []const u8,
    changed: ?*const Changes,
    base_files: ?*const Tracked,
    run_ast_zero_copy: bool,
    out: [2]*Io.Writer,
) !Found {
    const files_w, const long_w = out;
    var found: Found = .{};
    var names = std.mem.tokenizeScalar(u8, list, 0);
    while (names.next()) |name| {
        if (!listed(name, &skip_dirs, &code_exts)) continue;
        const read = dir.readFileAllocOptions(io, name, gpa, .unlimited, .of(u8), 0);
        const text = read catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer gpa.free(text);
        const is_fp = listed(name, &exempt, &first_party_exts);
        const is_new = if (base_files) |bf| !bf.contains(name) else false;
        const spans: ?Spans = if (changed) |c|
            (if (is_new) null else c.get(name) orelse &.{})
        else
            null;
        const audit_copy = run_ast_zero_copy and is_fp and std.mem.endsWith(u8, name, ".zig");
        const size = try measureAndAudit(
            gpa,
            name,
            text,
            audit_copy,
            spans,
            long_w,
            &found.copies,
        );
        if (is_fp) {
            found.size.lines += size.lines - size.tests;
            found.size.fns += size.fns;
        }
        if (size.lines > file_limit) {
            try files_w.print("{s}: {d} lines\n", .{ name, size.lines });
            found.files += 1;
        }
        if (std.mem.endsWith(u8, name, ".zig")) {
            try checkLineWidths(text, name, spans, long_w, &found);
        }
    }
    return found;
}

fn mergeBase(io: Io, arena: Allocator) ![]const u8 {
    for ([_][]const u8{ "origin/main", "main", "HEAD" }) |ref| {
        const argv = [_][]const u8{ "git", "merge-base", "HEAD", ref };
        const base = std.process.run(arena, io, .{ .argv = &argv }) catch continue;
        const commit = std.mem.trim(u8, base.stdout, " \t\r\n");
        if (commit.len >= 7) return commit;
    }
    return error.NoMergeBase;
}

fn changes(arena: Allocator, diff: []const u8) !Changes {
    var map: Changes = .empty;
    var spans: std.ArrayList([2]usize) = .empty;
    var file: ?[]const u8 = null;
    var rows = std.mem.splitScalar(u8, diff, '\n');
    while (rows.next()) |row| {
        if (std.mem.startsWith(u8, row, "+++ ")) {
            if (file) |name| try map.put(arena, name, try spans.toOwnedSlice(arena));
            const path = row[4..];
            file = if (std.mem.startsWith(u8, path, "b/")) path[2..] else null;
            continue;
        }
        if (file == null or !std.mem.startsWith(u8, row, "@@ ")) continue;
        const plus = std.mem.indexOfScalar(u8, row, '+') orelse return error.BadDiff;
        const end = std.mem.indexOfScalarPos(u8, row, plus, ' ') orelse return error.BadDiff;
        var range = std.mem.splitScalar(u8, row[plus + 1 .. end], ',');
        const start = try std.fmt.parseInt(usize, range.first(), 10);
        const count = if (range.next()) |n| try std.fmt.parseInt(usize, n, 10) else 1;
        if (count > 0) try spans.append(arena, .{ start, start + count });
    }
    if (file) |name| try map.put(arena, name, try spans.toOwnedSlice(arena));
    return map;
}

fn baseline(
    io: Io,
    gpa: Allocator,
    arena: Allocator,
    commit: []const u8,
    tracked: *Tracked,
) !Total {
    const format = "--format=%(objectname) %(path)";
    const tree = try std.process.run(arena, io, .{
        .argv = &.{ "git", "ls-tree", "-rz", format, commit },
    });
    const batch = [_][]const u8{ "git", "cat-file", "--batch=%(objectsize)" };
    var git = try std.process.spawn(io, .{ .argv = &batch, .stdin = .pipe, .stdout = .pipe });
    defer git.kill(io);
    var req_buf: [256]u8 = undefined;
    var rep_buf: [64 * 1024]u8 = undefined;
    var request = git.stdin.?.writerStreaming(io, &req_buf);
    var reply = git.stdout.?.readerStreaming(io, &rep_buf);
    var total: Total = .{};
    var entries = std.mem.tokenizeScalar(u8, tree.stdout, 0);
    while (entries.next()) |entry| {
        const space = std.mem.indexOfScalar(u8, entry, ' ') orelse return error.BadTree;
        const path = entry[space + 1 ..];
        try tracked.put(arena, path, {});
        if (!listed(path, &exempt, &first_party_exts)) continue;
        try request.interface.print("{s}\n", .{entry[0..space]});
        try request.interface.flush();
        const header = try reply.interface.takeDelimiterInclusive('\n');
        const length = try std.fmt.parseInt(usize, header[0 .. header.len - 1], 10);
        const body = try reply.interface.readAllocAll(gpa, length + 1);
        defer gpa.free(body);
        body[length] = 0;
        const size = try measureAndAudit(gpa, path, body[0..length :0], false, null, null, null);
        total.lines += size.lines - size.tests;
        total.fns += size.fns;
    }
    return total;
}

const Message = struct { line: usize, message: []const u8 };
const Lint = struct {
    results: []const struct {
        file_path: []const u8,
        messages: []const Message,
        suppressed_messages: []const Message,
    },
};

fn parseZlinterCopies(
    arena: Allocator,
    text: [:0]const u8,
    root: []const u8,
    map: *const Changes,
    base_files: *const Tracked,
    out: *Io.Writer,
) !usize {
    if (text.len == 0) return 0;
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const lint = try std.zon.parse.fromSlice(Lint, .{
        .gpa = arena,
        .arena = arena,
        .source = text,
        .diagnostics = &diagnostics,
        .ignore_unknown_fields = true,
    });
    var bad: usize = 0;
    for (lint.results) |result| {
        if (!std.mem.startsWith(u8, result.file_path, root)) continue;
        if (result.file_path.len <= root.len + 1) continue;
        const name = result.file_path[root.len + 1 ..];
        if (!listed(name, &exempt, &first_party_exts)) continue;
        const is_new = !base_files.contains(name);
        const spans = if (is_new) null else (map.get(name) orelse continue);
        const lists = [_][]const Message{ result.messages, result.suppressed_messages };
        for (lists) |list| for (list) |item| {
            if (spans) |sp| if (!within(sp, item.line)) continue;
            try out.print("{s}:{d}: zero_copy: {s}\n", .{ name, item.line, item.message });
            bad += 1;
        };
    }
    return bad;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var buffer: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(io, &buffer);
    const out = &stderr.interface;
    const list = try Io.Dir.cwd().readFileAlloc(io, args[1], arena, .unlimited);
    var files_out: Io.Writer.Allocating = .init(arena);
    var long_out: Io.Writer.Allocating = .init(arena);
    const writers: [2]*Io.Writer = .{ &files_out.writer, &long_out.writer };
    const commit = try mergeBase(io, arena);
    const diff = try std.process.run(arena, io, .{
        .argv = &.{ "git", "diff", "-U0", "--no-color", "--no-ext-diff", commit },
    });
    const changed = try changes(arena, diff.stdout);
    var base_files: Tracked = .empty;
    const base = try baseline(io, init.gpa, arena, commit, &base_files);
    const root = try std.process.currentPathAlloc(io, arena);
    const lint_path = if (args.len > 2) args[2] else "";
    const lint_text: [:0]const u8 = if (lint_path.len > 0)
        try Io.Dir.cwd().readFileAllocOptions(io, lint_path, arena, .unlimited, .of(u8), 0)
    else
        "";
    const use_ast = lint_text.len == 0;
    var found = try scan(io, .cwd(), init.gpa, list, &changed, &base_files, use_ast, writers);
    if (!use_ast) {
        found.copies = try parseZlinterCopies(
            arena,
            lint_text,
            root,
            &changed,
            &base_files,
            &long_out.writer,
        );
    }
    const now = found.size;
    const lines_delta = @as(i64, @intCast(now.lines)) - @as(i64, @intCast(base.lines));
    const fns_delta = @as(i64, @intCast(now.fns)) - @as(i64, @intCast(base.fns));
    const summary =
        "{d} code files over {d} lines\n" ++
        "{d} Zig lines over {d} code points\n" ++
        "{d} zero-copy problems on changed lines\n" ++
        "first-party lines {d} -> {d} ({d})\n" ++
        "first-party functions {d} -> {d} ({d})\n";
    const counts = .{
        found.files, file_limit,  found.lines, limit,
        found.copies, base.lines, now.lines,   lines_delta,
        base.fns,     now.fns,    fns_delta,
    };
    try out.print("{s}{s}" ++ summary, .{ files_out.written(), long_out.written() } ++ counts);
    try out.flush();
    const allow = if (init.environ_map.get("CALICO_ALLOW_NEW_FEATURE_GROWTH")) |v|
        std.mem.eql(u8, v, "1")
    else
        false;
    const net_bad = !allow and (lines_delta > 0 or fns_delta > 0);
    if (found.files + found.lines + found.copies != 0 or net_bad) std.process.exit(1);
}

test "file over 2000 lines fails and line over 100 code points fails on changed spans" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const rows: [file_limit][2]u8 = @splat("a\n".*);
    const ok_file: [2 * file_limit]u8 = @bitCast(rows);
    try tmp.dir.writeFile(io, .{ .sub_path = "ok.c", .data = &ok_file });
    try tmp.dir.writeFile(io, .{ .sub_path = "big.c", .data = &ok_file ++ "a" });
    const wide: [limit + 1][3]u8 = @splat("歌".*);
    const wide_line: [303]u8 = @bitCast(wide);
    const data = "const a = 1;\n" ++ &wide_line ++ "\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "x.zig", .data = data });
    var files_w: Io.Writer.Allocating = .init(gpa);
    defer files_w.deinit();
    var long_w: Io.Writer.Allocating = .init(gpa);
    defer long_w.deinit();
    const found = try scan(
        io,
        tmp.dir,
        gpa,
        "ok.c\x00big.c\x00x.zig\x00",
        null,
        null,
        true,
        .{ &files_w.writer, &long_w.writer },
    );
    try std.testing.expectEqual(@as(usize, 1), found.files);
    try std.testing.expectEqual(@as(usize, 1), found.lines);
}

test "ast zero_copy catches banned copies outside test blocks only" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const zig =
        \\fn bad(a: anytype, p: *u32, s: []const u8) !void {
        \\    const v = p.*;
        \\    const d = try a.dupe(u8, s);
        \\    _ = .{ v, d };
        \\}
        \\test "ignored" {
        \\    const x: u32 = 1;
        \\    const p = &x;
        \\    const v = p.*;
        \\    _ = v;
        \\}
        \\
    ;
    try tmp.dir.createDirPath(io, "shell/src");
    try tmp.dir.writeFile(io, .{ .sub_path = "shell/src/sample.zig", .data = zig });
    var files_w: Io.Writer.Allocating = .init(gpa);
    defer files_w.deinit();
    var long_w: Io.Writer.Allocating = .init(gpa);
    defer long_w.deinit();
    const found = try scan(
        io,
        tmp.dir,
        gpa,
        "shell/src/sample.zig\x00",
        null,
        null,
        true,
        .{ &files_w.writer, &long_w.writer },
    );
    try std.testing.expectEqual(@as(usize, 2), found.copies);
    try std.testing.expectEqual(@as(usize, 1), found.size.fns);
    try std.testing.expectEqual(@as(usize, 5), found.size.lines);
}

test "zlinter zon parser catches changed lines including suppressed messages" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var changed: Changes = .empty;
    try changed.put(arena, "shell/src/a.zig", &.{.{ 3, 5 }});
    var base_files: Tracked = .empty;
    try base_files.put(arena, "shell/src/a.zig", {});
    const zon =
        \\.{ .status = "failure", .results = .{
        \\  .{ .file_path = "/r/shell/src/a.zig",
        \\    .messages = .{ .{ .line = 2, .message = "old" },
        \\      .{ .line = 3, .message = "dupe copies" } },
        \\    .suppressed_messages = .{ .{ .line = 4, .message = "@memcpy copies" } } },
        \\} }
    ;
    var out: Io.Writer.Allocating = .init(arena);
    const bad = try parseZlinterCopies(arena, zon, "/r", &changed, &base_files, &out.writer);
    try std.testing.expectEqual(@as(usize, 2), bad);
}
