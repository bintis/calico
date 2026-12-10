// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Keybinding scan and provisioning of the niri driver.
//!
//! scan() reads the configuration file of the running niri read-only
//! (~/.config/niri/config.kdl, or the -c path of its command line) with its
//! include files, and matches the binds against the canonical Calico table.
//! It never writes the file. isStock() finds the default
//! config.kdl that niri wrote on its first start. mergeConfig() adds the
//! Calico keys to a configuration and keeps the other bindings.
//! canonicalConfig() renders the text for a missing file.
const std = @import("std");
const sdk = @import("shell").sdk;
const keybinds = sdk.keybinds;
const files = sdk.files;
const Allocator = std.mem.Allocator;

/// The user configuration file of niri, relative to $XDG_CONFIG_HOME.
pub const user_rel = "niri/config.kdl";

/// The marker lines of the Calico block at the end of config.kdl.
const block_begin = "// >>> calico-shell";
const block_end = "// <<< calico-shell";

/// Scan the niri configuration file `root` and its include files (one level),
/// in the order of niri. `config_home` is the absolute path of
/// $XDG_CONFIG_HOME. All memory lives in `a` (use an arena).
pub fn scan(a: Allocator, config_home: []const u8, root: []const u8) keybinds.Scan {
    var result: keybinds.Scan = .{};
    if (!keybinds.fileExists(root)) return result;
    result.config_exists = true;
    const root_z = files.joinZ(a, &.{root}) orelse return result;
    const main = files.read(a, root_z, 1 << 20) orelse {
        result.parse_error = true;
        return result;
    };
    // The main file in parts around its include lines, each include file at
    // the position of its line. A missing optional include gives no part.
    var chunks: std.ArrayList(keybinds.NiriChunk) = .empty;
    var piece: usize = 0;
    var pos: usize = 0;
    var file: usize = 1;
    while (keybinds.findWord(main, pos, "include")) |at| {
        const line_end = std.mem.indexOfScalarPos(u8, main, at, '\n') orelse main.len;
        pos = line_end;
        const path = includePath(a, main[at..line_end], config_home, root) orelse continue;
        chunks.append(a, .{ .text = main[piece..at], .file = 0 }) catch return result;
        piece = line_end;
        const path_z = files.joinZ(a, &.{path}) orelse continue;
        const body = files.read(a, path_z, 1 << 20) orelse continue;
        chunks.append(a, .{ .text = body, .file = file }) catch return result;
        file += 1;
    }
    chunks.append(a, .{ .text = main[piece..], .file = 0 }) catch return result;
    keybinds.scanNiriChunks(a, &result, chunks.items);
    return result;
}

/// The absolute path of the include line `line`. "~/" is the home directory;
/// a relative path is relative to the directory of the file `root`.
fn includePath(a: Allocator, line: []const u8, config_home: []const u8, root: []const u8) ?[]const u8 {
    const q1 = std.mem.indexOfScalar(u8, line, '"') orelse return null;
    const q2 = std.mem.indexOfScalarPos(u8, line, q1 + 1, '"') orelse return null;
    const inc = line[q1 + 1 .. q2];
    if (inc.len == 0) return null;
    if (std.mem.startsWith(u8, inc, "~/")) {
        var home = homeOf(config_home);
        if (home.len == 0) home = sdk.proc.env("HOME", "");
        if (home.len == 0) return null;
        return std.fmt.allocPrint(a, "{s}/{s}", .{ home, inc[2..] }) catch null;
    }
    if (inc[0] == '/') return inc;
    const dir = std.fs.path.dirname(root) orelse ".";
    return std.fmt.allocPrint(a, "{s}/{s}", .{ dir, inc }) catch null;
}

fn homeOf(config_home: []const u8) []const u8 {
    const suffix = "/.config";
    if (std.mem.endsWith(u8, config_home, suffix)) {
        return config_home[0 .. config_home.len - suffix.len];
    }
    return "";
}

/// The running niri process of the session. The pid is a part of the name of
/// $NIRI_SOCKET ("$XDG_RUNTIME_DIR/niri.<display>.<pid>.sock").
pub fn compositor(a: Allocator) ?keybinds.Compositor {
    const socket = sdk.proc.env("NIRI_SOCKET", "");
    const base = std.fs.path.basename(socket);
    if (!std.mem.endsWith(u8, base, ".sock")) return null;
    const stem = base[0 .. base.len - ".sock".len];
    const dot = std.mem.lastIndexOfScalar(u8, stem, '.') orelse return null;
    const pid = std.fmt.parseInt(u32, stem[dot + 1 ..], 10) catch return null;
    var c = keybinds.compositorOf(a, pid) orelse return null;
    // niri reads $NIRI_CONFIG when its command line has no -c path.
    const env_config = sdk.proc.env("NIRI_CONFIG", "");
    if (c.config_path.len == 0 and env_config.len > 0) c.config_path = env_config;
    return c;
}

/// True when `text` is the default config.kdl that niri writes on its first
/// start: the whole text is a part of the niri program file `program`.
pub fn isStock(text: []const u8, program: []const u8) bool {
    if (std.mem.indexOf(u8, text, "calico-shell") != null) return false;
    return keybinds.programContains(program, &.{text});
}

/// The canonical niri configuration of calico-shell for a missing file.
/// `exe` is the shell command name or path.
pub fn canonicalConfig(a: Allocator, exe: []const u8) []const u8 {
    return mergeConfig(a, "// calico-shell on niri, written by the Calico onboarding guide.\n" ++
        "// Edit this file as you like: it is yours now. The guide scans it read-only.\n", exe);
}

/// `text` with the Calico keys: the binds on the canonical combos are
/// replaced, the other binds stay. The stock waybar autostart is commented
/// out (the shell has its own bar). The autostart of the shell, the layer
/// rule and the appearance include go into a marked block at the end. A
/// second merge replaces the Calico parts of the first one. Returns "" when
/// the binds of `text` do not parse.
pub fn mergeConfig(a: Allocator, text: []const u8, exe: []const u8) []const u8 {
    const base = keybinds.dropBlock(a, text, block_begin, block_end);
    var binds: std.ArrayList(keybinds.NiriBind) = .empty;
    if (!keybinds.scanNiri(a, base, &binds)) return "";
    var drops: std.ArrayList([2]usize) = .empty;
    for (binds.items) |b| {
        if (!isCanonicalCombo(a, b.combo)) continue;
        drops.append(a, lineSpan(base, b.start, b.end)) catch return "";
    }
    const open = keybinds.niriBindsOpen(base);
    // The Calico binds go on the line after "binds {". A block that has more
    // text on the line of its brace is not merged.
    const insert_at: ?usize = if (open) |o| blk: {
        const nl = std.mem.indexOfScalarPos(u8, base, o, '\n') orelse return "";
        const rest = std.mem.trim(u8, base[o + 1 .. nl], " \t\r");
        if (rest.len > 0 and !std.mem.startsWith(u8, rest, "//")) return "";
        break :blk nl + 1;
    } else null;

    var w: std.Io.Writer.Allocating = .init(a);
    const wr = &w.writer;
    var copy: Copy = .{ .wr = wr, .base = base, .insert_at = insert_at, .exe = exe };
    var pos: usize = 0;
    for (drops.items) |d| {
        copy.range(pos, d[0]) catch return "";
        pos = d[1];
    }
    copy.range(pos, base.len) catch return "";
    if (base.len > 0 and base[base.len - 1] != '\n') wr.writeAll("\n") catch return "";
    if (base.len > 0 and !std.mem.endsWith(u8, w.written(), "\n\n")) wr.writeAll("\n") catch return "";
    wr.writeAll(block_begin ++ ": written by the Calico onboarding guide.\n") catch return "";
    wr.writeAll("// The guide merges this block and the Calico binds again on each write.\n") catch return "";
    if (open == null) {
        wr.writeAll("binds {\n") catch return "";
        writeBinds(wr, exe) catch return "";
        wr.writeAll("}\n") catch return "";
    }
    if (!hasShellAutostart(base)) {
        wr.writeAll("spawn-at-startup \"") catch return "";
        wr.writeAll(exe) catch return "";
        wr.writeAll("\"\n") catch return "";
    }
    wr.writeAll("// Keep the notifications of the shell out of a screen recording.\n") catch return "";
    wr.writeAll("layer-rule {\n    match namespace=\"^calico-notifications$\"\n    block-out-from \"screencast\"\n}\n") catch return "";
    // "include" needs niri 25.11 or newer, "optional=true" needs niri 26.04 or newer.
    wr.writeAll("// The appearance settings of the shell (gaps, border, shadow, blur).\n") catch return "";
    wr.writeAll("include optional=true \"~/.config/calico-shell/appearance.kdl\"\n") catch return "";
    wr.writeAll(block_end ++ "\n") catch return "";
    return w.written();
}

/// Copies the kept parts of the base text line by line: it inserts the Calico
/// binds at `insert_at` once and comments out the stock waybar autostart.
const Copy = struct {
    wr: *std.Io.Writer,
    base: []const u8,
    insert_at: ?usize,
    exe: []const u8,
    inserted: bool = false,

    fn range(c: *Copy, from: usize, to: usize) !void {
        var p = from;
        while (p < to) {
            try c.insertAt(p);
            const nl = std.mem.indexOfScalarPos(u8, c.base, p, '\n');
            const line_end = @min(if (nl) |n| n + 1 else c.base.len, to);
            const chunk = c.base[p..line_end];
            if (std.mem.eql(u8, std.mem.trim(u8, chunk, " \t\r\n"), "spawn-at-startup \"waybar\"")) {
                try c.wr.writeAll("// calico-shell has its own bar: ");
            }
            try c.wr.writeAll(chunk);
            p = line_end;
        }
        try c.insertAt(to);
    }

    fn insertAt(c: *Copy, p: usize) !void {
        if (c.inserted or c.insert_at != p) return;
        c.inserted = true;
        try writeBinds(c.wr, c.exe);
    }
};

/// The bind lines of the canonical Calico keys, for the inside of `binds {}`.
fn writeBinds(wr: *std.Io.Writer, exe: []const u8) !void {
    for (keybinds.canonical) |spec| {
        try wr.writeAll("    ");
        try writeNiriCombo(wr, spec.combo);
        try wr.writeAll(" { ");
        switch (spec.action) {
            .terminal => try wr.writeAll("spawn \"sh\" \"-c\" \"ghostty || kitty || foot || alacritty\";"),
            .close_win => try wr.writeAll("close-window;"),
            .overview => try wr.writeAll("toggle-overview;"),
            else => {
                try wr.writeAll("spawn \"");
                try wr.writeAll(exe);
                // niri spawn takes one argument per word ("launcher" "toggle"),
                // not the whole verb in one argument.
                var words = std.mem.tokenizeScalar(u8, spec.shell_cmd, ' ');
                while (words.next()) |word| {
                    try wr.writeAll("\" \"");
                    try wr.writeAll(word);
                }
                try wr.writeAll("\";");
            },
        }
        try wr.writeAll(" }\n");
    }
}

fn isCanonicalCombo(a: Allocator, combo: []const u8) bool {
    for (keybinds.canonical) |spec| {
        const want = keybinds.normalizeCombo(a, spec.combo) orelse continue;
        const have = keybinds.normalizeCombo(a, combo) orelse continue;
        if (keybinds.comboEql(want, have)) return true;
    }
    return false;
}

/// The bytes to remove for the node [start, end): the whole line when the
/// node is alone on its line, else the node only.
fn lineSpan(text: []const u8, start: usize, end: usize) [2]usize {
    const line_start = if (std.mem.lastIndexOfScalar(u8, text[0..start], '\n')) |nl| nl + 1 else 0;
    const line_end = if (std.mem.indexOfScalarPos(u8, text, end, '\n')) |nl| nl + 1 else text.len;
    const before = std.mem.trim(u8, text[line_start..start], " \t");
    const after = std.mem.trim(u8, text[end..line_end], " \t\r\n");
    if (before.len == 0 and (after.len == 0 or std.mem.startsWith(u8, after, "//"))) return .{ line_start, line_end };
    return .{ start, end };
}

/// True when a spawn-at-startup line outside comments starts the shell.
fn hasShellAutostart(text: []const u8) bool {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, "spawn-at-startup")) continue;
        if (std.mem.indexOf(u8, line, "calico-shell\"") != null) return true;
    }
    return false;
}

/// "SUPER + R" -> "Mod+R" in the niri spelling.
fn writeNiriCombo(wr: *std.Io.Writer, combo: []const u8) !void {
    var it = std.mem.tokenizeAny(u8, combo, "+ \t");
    var first = true;
    while (it.next()) |part| {
        if (!first) try wr.writeAll("+");
        first = false;
        if (std.mem.eql(u8, part, "SUPER")) {
            try wr.writeAll("Mod");
        } else if (std.mem.eql(u8, part, "CTRL")) {
            try wr.writeAll("Ctrl");
        } else if (std.mem.eql(u8, part, "ALT")) {
            try wr.writeAll("Alt");
        } else if (std.mem.eql(u8, part, "SHIFT")) {
            try wr.writeAll("Shift");
        } else {
            try wr.writeAll(part);
        }
    }
}

test "writeNiriCombo renders the niri spelling" {
    var buf: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeNiriCombo(&w, "SUPER + SHIFT + R");
    try std.testing.expectEqualStrings("Mod+Shift+R", w.buffered());
    var w2: std.Io.Writer = .fixed(&buf);
    try writeNiriCombo(&w2, "ALT + Tab");
    try std.testing.expectEqualStrings("Alt+Tab", w2.buffered());
}

test "canonicalConfig binds every canonical action" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = canonicalConfig(a, "calico-shell");
    try std.testing.expect(std.mem.indexOf(u8, text, "spawn-at-startup") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Mod+R") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Mod+Return") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Alt+Tab") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "toggle-overview") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "close-window") != null);
    // The provisioning text parses back with every shell action bound.
    var result: keybinds.Scan = .{ .config_exists = true };
    keybinds.scanNiriConfig(a, &result, text);
    try std.testing.expect(!result.parse_error);
    try std.testing.expect(result.stateOf(.launcher).bound);
    try std.testing.expect(!result.stateOf(.launcher).remapped);
    try std.testing.expect(result.stateOf(.settings).bound);
    try std.testing.expect(result.stateOf(.close_win).bound);
    try std.testing.expect(result.stateOf(.overview).bound);
}

test "mergeConfig keeps the stock binds and replaces the canonical combos" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const stock =
        \\input {
        \\    keyboard { numlock; }
        \\}
        \\spawn-at-startup "waybar"
        \\binds {
        \\    // Terminal.
        \\    Mod+T hotkey-overlay-title="Open a Terminal: alacritty" { spawn "alacritty"; }
        \\    Mod+Q repeat=false { close-window; }
        \\    Mod+R { switch-preset-column-width; }
        \\    Mod+Shift+R { switch-preset-window-height; }
        \\    Mod+V       { toggle-window-floating; }
        \\    Alt+Tab { focus-window-previous; } // a trailing comment
        \\}
        \\
    ;
    const merged = mergeConfig(a, stock, "calico-shell");
    try std.testing.expect(merged.len > 0);
    try std.testing.expect(std.mem.indexOf(u8, merged, "// calico-shell has its own bar: spawn-at-startup \"waybar\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, merged, "switch-preset-column-width") == null);
    try std.testing.expect(std.mem.indexOf(u8, merged, "toggle-window-floating") == null);
    try std.testing.expect(std.mem.indexOf(u8, merged, "focus-window-previous") == null);
    try std.testing.expect(std.mem.indexOf(u8, merged, "switch-preset-window-height") != null);
    try std.testing.expect(std.mem.indexOf(u8, merged, "Mod+T hotkey-overlay-title") != null);
    try std.testing.expect(std.mem.indexOf(u8, merged, "spawn-at-startup \"calico-shell\"") != null);
    try std.testing.expect(std.mem.endsWith(u8, merged, "appearance.kdl\"\n" ++ block_end ++ "\n"));
    var binds: std.ArrayList(keybinds.NiriBind) = .empty;
    try std.testing.expect(keybinds.scanNiri(a, merged, &binds));
    var result: keybinds.Scan = .{ .config_exists = true };
    keybinds.scanNiriConfig(a, &result, merged);
    try std.testing.expect(!result.parse_error);
    try std.testing.expectEqual(@as(usize, 0), result.conflict_count);
    for (keybinds.canonical) |spec| {
        const st = result.stateOf(spec.action);
        try std.testing.expect(st.bound);
        try std.testing.expect(!st.remapped);
    }
    // A second merge gives the same text.
    try std.testing.expectEqualStrings(merged, mergeConfig(a, merged, "calico-shell"));
    // A binds block with a bind on the line of its brace is not merged.
    try std.testing.expectEqualStrings("", mergeConfig(a, "binds { Mod+R { spawn \"x\"; } }\n", "calico-shell"));
}

test "scan reads a session file and its include files in the order of niri" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    const binds_path = try std.fmt.allocPrint(a, "{s}/calico-binds.kdl", .{dir});
    const shell = "/nix/store/x/bin/calico-shell";
    try std.testing.expect(files.writeAtomic(binds_path, canonicalConfig(a, shell)));
    const session_path = try std.fmt.allocPrint(a, "{s}/session.kdl", .{dir});
    const session = try std.fmt.allocPrint(a,
        \\// "-c" session file.
        \\include "calico-binds.kdl"
        \\binds {{
        \\    Mod+E {{ spawn "luciole"; }}
        \\}}
        \\include optional=true "{s}/missing.kdl"
        \\
    , .{dir});
    try std.testing.expect(files.writeAtomic(session_path, session));
    const result = scan(a, dir, session_path);
    try std.testing.expect(result.config_exists);
    try std.testing.expect(!result.parse_error);
    try std.testing.expectEqual(@as(usize, 0), result.conflict_count);
    try std.testing.expect(result.stateOf(.launcher).bound);
    try std.testing.expect(result.stateOf(.settings).bound);
    try std.testing.expect(result.stateOf(.terminal).bound);
    try std.testing.expect(!result.stateOf(.edit_mode).bound);
}
