// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Keybinding scan and provisioning for the onboarding guide.
//!
//! scan() reads the compositor configuration of the user read-only: it never
//! writes the file of the user. It reports the status of the eight Calico
//! actions, the conflicts (one combo on more than one command) and the parse
//! errors. The startup provisioning writes the Calico keys only on a fresh
//! compositor install: when no configuration file exists, or when the file is
//! still the stock file that the compositor wrote on its first start. The
//! stock check compares bytes: the stock text is a part of the program file
//! of the running compositor. A stock file is backed up as
//! <file>.calico-backup first, and the Calico keys are merged into it (the
//! other bindings stay). The file of a user with own content is never
//! written by scan() or by the startup: only an explicit user action merges
//! the keys into it, with the same backup. A compositor that reads the
//! configuration path of its command line (-c or --config) gets a scan of
//! that file and no write.
const std = @import("std");
const files = @import("files.zig");

pub const Action = enum(u8) {
    launcher,
    terminal,
    switcher,
    overview,
    close_win,
    edit_mode,
    settings,
    clipboard,
    task_manager,

    pub const count = 9;
};

/// One action of the canonical table. The shell command is the command that
/// the compositor runs for the action; compositor actions (close_win, overview)
/// use the native dispatcher of the compositor.
pub const Spec = struct {
    action: Action,
    /// Combo in canonical form, for example "SUPER + R" (Hyprland spelling).
    combo: []const u8,
    /// Command text of the shell actions, without the program name.
    shell_cmd: []const u8 = "",
};

/// The canonical Calico keybindings. The same table feeds the provisioning
/// text and the matching of the scan; the guide shows the scan result.
pub const canonical = [Action.count]Spec{
    .{ .action = .launcher, .combo = "SUPER + R", .shell_cmd = "launcher toggle" },
    .{ .action = .terminal, .combo = "SUPER + Return", .shell_cmd = "" }, // runs the terminal
    .{ .action = .switcher, .combo = "ALT + Tab", .shell_cmd = "switcher next" },
    .{ .action = .overview, .combo = "SUPER + S", .shell_cmd = "" }, // native overview
    .{ .action = .close_win, .combo = "SUPER + Q", .shell_cmd = "" }, // native close
    .{ .action = .edit_mode, .combo = "SUPER + E", .shell_cmd = "edit toggle" },
    .{ .action = .settings, .combo = "SUPER + I", .shell_cmd = "settings" },
    .{ .action = .clipboard, .combo = "SUPER + V", .shell_cmd = "clipboard toggle" },
    .{ .action = .task_manager, .combo = "CTRL + SHIFT + Escape", .shell_cmd = "taskmgr open" },
};

pub fn specOf(action: Action) Spec {
    for (canonical) |s| if (s.action == action) return s;
    unreachable;
}

/// The canonical casing of a key name: single characters uppercase, the
/// special names in title case (Tab, Return, Space, Escape, Comma, Slash).
pub fn canonicalKey(a: std.mem.Allocator, raw: []const u8) ?[]const u8 {
    const special = [_][]const u8{
        "TAB", "RETURN", "ENTER", "SPACE", "ESCAPE", "ESC", "COMMA", "PERIOD",
        "SLASH", "BACKSPACE", "DELETE", "INSERT", "HOME", "END", "PAGE_UP",
        "PAGE_DOWN", "UP", "DOWN", "LEFT", "RIGHT", "PRINT", "MINUS", "EQUAL",
    };
    var upper: [24]u8 = undefined;
    if (raw.len == 0 or raw.len > upper.len) return null;
    const up = std.ascii.upperString(upper[0..raw.len], raw);
    if (raw.len == 1) return a.dupe(u8, up) catch null;
    for (special) |name| {
        if (!std.mem.eql(u8, up, name)) continue;
        var buf: [24]u8 = undefined;
        var n: usize = 0;
        var cap = true;
        for (name) |ch| {
            if (ch == '_') {
                buf[n] = '_';
                cap = true;
            } else if (cap) {
                buf[n] = ch;
                cap = false;
            } else {
                buf[n] = std.ascii.toLower(ch);
            }
            n += 1;
        }
        return a.dupe(u8, buf[0..n]) catch null;
    }
    if (up.len >= 2 and up[0] == 'F' and up[1] >= '1' and up[1] <= '9') {
        return a.dupe(u8, up) catch null;
    }
    return a.dupe(u8, up) catch null;
}

/// A normalized combo in canonical order: SUPER, CTRL, ALT, SHIFT, then the
/// key, joined with " + ". Case and whitespace of the input do not matter.
/// Returns null when the combo has no key part.
pub fn normalizeCombo(a: std.mem.Allocator, raw: []const u8) ?[]const u8 {
    const order = [_][]const u8{ "SUPER", "CTRL", "ALT", "SHIFT" };
    var flags = [_]bool{ false, false, false, false };
    var key: []const u8 = "";
    var it = std.mem.tokenizeAny(u8, raw, "+ \t");
    while (it.next()) |part| {
        var upper: [24]u8 = undefined;
        if (part.len > upper.len) return null;
        const up = std.ascii.upperString(upper[0..part.len], part);
        var mod = false;
        for (order, 0..) |name, i| {
            if (std.mem.eql(u8, up, name)) {
                flags[i] = true;
                mod = true;
            }
        }
        if (std.mem.eql(u8, up, "CONTROL")) flags[1] = true;
        if (mod or std.mem.eql(u8, up, "CONTROL")) continue;
        key = canonicalKey(a, part) orelse return null;
    }
    if (key.len == 0) return null;
    var out: std.ArrayList(u8) = .empty;
    for (order, 0..) |name, i| {
        if (!flags[i]) continue;
        out.appendSlice(a, name) catch return null;
        out.appendSlice(a, " + ") catch return null;
    }
    out.appendSlice(a, key) catch return null;
    return out.items;
}

pub const ActionState = struct {
    /// The combo that the user configuration uses for this action, or empty.
    combo: []const u8 = "",
    bound: bool = false,
    /// The action is bound, but to a combo that is not the canonical one.
    remapped: bool = false,
};

pub const Scan = struct {
    /// The compositor configuration file has own (user or stock) content.
    config_exists: bool = false,
    /// The scan could not read or parse the configuration.
    parse_error: bool = false,
    /// The compositor reads the configuration path of its command line, not
    /// the default user file. The scan reads that file; nothing writes it.
    explicit_config: bool = false,
    /// One combo serves more than one command in the user configuration.
    conflict_count: usize = 0,
    states: [Action.count]ActionState = @splat(.{}),

    pub fn stateOf(s: *const Scan, action: Action) ActionState {
        return s.states[@intFromEnum(action)];
    }
};

// ---- combo matching --------------------------------------------------------

/// True when the normalized combos are equal.
pub fn comboEql(x: []const u8, y: []const u8) bool {
    return std.mem.eql(u8, x, y);
}

/// Fill `scan.states` for the action `action` from the combo of the user.
pub fn noteAction(a: std.mem.Allocator, scan: *Scan, action: Action, user_combo_raw: []const u8) void {
    const user_combo = normalizeCombo(a, user_combo_raw) orelse return;
    const want = normalizeCombo(a, specOf(action).combo) orelse return;
    const st = &scan.states[@intFromEnum(action)];
    // The first bind wins, in config order. A later bind on the canonical
    // combo replaces a bind on another combo.
    if (st.bound and (!st.remapped or !comboEql(user_combo, want))) return;
    st.bound = true;
    st.combo = user_combo;
    st.remapped = !comboEql(user_combo, want);
}

/// The terminal emulators that the canonical terminal command starts. A bind
/// that runs one of them is the terminal action.
pub const terminal_cmds = [_][]const u8{ "ghostty", "kitty", "foot", "alacritty", "wezterm" };

pub fn startsTerminal(cmd: []const u8) bool {
    for (terminal_cmds) |term| {
        if (std.mem.indexOf(u8, cmd, term) != null) return true;
    }
    return false;
}

// ---- niri KDL scan ---------------------------------------------------------

/// Parse the `binds {}` blocks of niri config.kdl text. For each binding the
/// callback gets the combo (already in canonical order) and the command text
/// of the spawn arguments joined with spaces. Returns false on a syntax error
/// (an unbalanced block). The parser reads only the first level of binds;
/// comments and strings follow the KDL rules.
pub const NiriBind = struct {
    combo: []const u8,
    cmd: []const u8,
    /// The bytes of the bind node in the text: from the combo to the end of
    /// the child block.
    start: usize = 0,
    end: usize = 0,
};

pub fn scanNiri(a: std.mem.Allocator, text: []const u8, out: *std.ArrayList(NiriBind)) bool {
    var pos: usize = 0;
    while (findWord(text, pos, "binds")) |bpos| {
        pos = bpos + 5;
        const open = skipToBrace(text, pos) orelse return false;
        var i = open + 1;
        while (i < text.len) {
            i = skipSpace(text, i);
            if (i >= text.len) return false;
            if (text[i] == '}') break;
            // One binding line: "Mod+R { spawn "cmd" "arg"; }" or a bare combo.
            const name_end = kdlNameEnd(text, i);
            if (name_end == i) {
                i += 1;
                continue;
            }
            const combo_src = text[i..name_end];
            // "/-" comments out the node.
            if (std.mem.startsWith(u8, combo_src, "/-")) {
                i = skipNode(text, name_end) orelse return false;
                continue;
            }
            var combo_buf: std.ArrayList(u8) = .empty;
            if (!niriCombo(a, &combo_buf, combo_src)) {
                i = skipNode(text, name_end) orelse return false;
                continue;
            }
            var cmd: std.ArrayList(u8) = .empty;
            // The properties of the bind (repeat=false, hotkey-overlay-title="...")
            // come before the child block.
            const sub_open = nodeBlock(text, name_end);
            if (sub_open) |so| {
                // Read the spawn arguments; a native action keeps its name.
                const j = skipSpace(text, so + 1);
                const ne = kdlNameEnd(text, j);
                const verb = text[j..ne];
                if (!std.mem.eql(u8, verb, "spawn") and !std.mem.eql(u8, verb, "spawn-sh")) {
                    cmd.appendSlice(a, text[j..ne]) catch return false;
                } else if (true) {
                    var k = ne;
                    var first = true;
                    while (k < text.len) {
                        k = skipSpace(text, k);
                        if (k >= text.len or text[k] == ';' or text[k] == '}') break;
                        if (text[k] == '"') {
                            const close = stringEnd(text, k) orelse return false;
                            if (!first) cmd.append(a, ' ') catch return false;
                            cmd.appendSlice(a, text[k + 1 .. close - 1]) catch return false;
                            first = false;
                            k = close;
                        } else {
                            const ae = kdlNameEnd(text, k);
                            if (ae == k) break;
                            if (!first) cmd.append(a, ' ') catch return false;
                            cmd.appendSlice(a, text[k..ae]) catch return false;
                            first = false;
                            k = ae;
                        }
                    }
                }
            }
            const combo_copy = a.dupe(u8, combo_buf.items) catch return false;
            const cmd_copy = a.dupe(u8, cmd.items) catch return false;
            const node_start = i;
            i = skipNode(text, name_end) orelse return false;
            out.append(a, .{ .combo = combo_copy, .cmd = cmd_copy, .start = node_start, .end = i }) catch return false;
        }
        if (i >= text.len) return false;
        pos = i + 1;
    }
    return true;
}

/// The index of the '{' of the first top-level `binds` block, or null.
pub fn niriBindsOpen(text: []const u8) ?usize {
    const bpos = findWord(text, 0, "binds") orelse return null;
    return skipToBrace(text, bpos + "binds".len);
}

/// Find `word` as the first word of a line, outside line comments.
pub fn findWord(text: []const u8, from: usize, word: []const u8) ?usize {
    var i: usize = from;
    while (i + word.len <= text.len) : (i += 1) {
        if (std.mem.startsWith(u8, text[i..], "//")) {
            const nl = std.mem.indexOfScalarPos(u8, text, i, '\n') orelse return null;
            i = nl;
            continue;
        }
        if (text[i] == '"') {
            const close = stringEnd(text, i) orelse return null;
            i = close - 1;
            continue;
        }
        if (!std.mem.eql(u8, text[i .. i + word.len], word)) continue;
        const line_start = if (std.mem.lastIndexOfScalar(u8, text[0..i], '\n')) |nl| nl + 1 else 0;
        const before_ok = std.mem.trim(u8, text[line_start..i], " \t").len == 0;
        const after_ok = i + word.len == text.len or !isKdlNameChar(text[i + word.len]);
        if (before_ok and after_ok) return i;
    }
    return null;
}

fn isKdlNameChar(ch: u8) bool {
    return switch (ch) {
        ' ', '\t', '\n', '\r', '{', '}', ';', '"' => false,
        else => true,
    };
}

fn kdlNameEnd(text: []const u8, i: usize) usize {
    var j = i;
    while (j < text.len and isKdlNameChar(text[j])) j += 1;
    return j;
}

fn skipSpace(text: []const u8, from: usize) usize {
    var i = from;
    while (i < text.len) {
        if (std.mem.startsWith(u8, text[i..], "//")) {
            const nl = std.mem.indexOfScalarPos(u8, text, i, '\n') orelse return text.len;
            i = nl + 1;
            continue;
        }
        if (text[i] == ' ' or text[i] == '\t' or text[i] == '\n' or text[i] == '\r') {
            i += 1;
            continue;
        }
        break;
    }
    return i;
}

/// The index of the '{' after `from` (skipping whitespace/comments), or null.
fn skipToBrace(text: []const u8, from: usize) ?usize {
    const i = skipSpace(text, from);
    if (i < text.len and text[i] == '{') return i;
    return null;
}

/// The index of the '{' that opens the child block of the node whose name
/// ends at `name_end`, after the arguments and properties of the node on the
/// same line. Null when the node ends without a child block.
fn nodeBlock(text: []const u8, name_end: usize) ?usize {
    var i = name_end;
    while (i < text.len) {
        switch (text[i]) {
            '{' => return i,
            ';', '}', '\n' => return null,
            '"' => i = stringEnd(text, i) orelse return null,
            '/' => {
                if (std.mem.startsWith(u8, text[i..], "//")) return null;
                i += 1;
            },
            else => i += 1,
        }
    }
    return null;
}

/// The index after the closing '}' of the string starting at the quote `open`.
fn stringEnd(text: []const u8, open: usize) ?usize {
    var i = open + 1;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\\') i += 1;
        if (i < text.len and text[i] == '"') return i + 1;
    }
    return null;
}

/// Skip one KDL node from `name_end`: whitespace, arguments, and the optional
/// child block. Returns the index after the node, or null on an unbalanced block.
fn skipNode(text: []const u8, name_end: usize) ?usize {
    var i = name_end;
    while (i < text.len) {
        i = skipSpace(text, i);
        if (i >= text.len) return i;
        switch (text[i]) {
            ';' => return i + 1,
            '}' => return i, // the caller closes the block
            '\n' => return i + 1,
            '{' => {
                var depth: usize = 1;
                i += 1;
                while (i < text.len and depth > 0) : (i += 1) {
                    if (text[i] == '"') {
                        const close = stringEnd(text, i) orelse return null;
                        i = close - 1;
                        continue;
                    }
                    if (text[i] == '{') depth += 1;
                    if (text[i] == '}') depth -= 1;
                }
                if (depth != 0) return null;
                return i;
            },
            '"' => {
                const close = stringEnd(text, i) orelse return null;
                i = close;
            },
            else => {
                i = kdlNameEnd(text, i);
                if (i == name_end) return i + 1;
            },
        }
    }
    return i;
}

/// Convert the niri combo spelling "Mod+Shift+R" to the canonical form.
fn niriCombo(a: std.mem.Allocator, out: *std.ArrayList(u8), src: []const u8) bool {
    var canon: std.ArrayList(u8) = .empty;
    defer canon.deinit(a);
    var it = std.mem.splitScalar(u8, src, '+');
    var key: []const u8 = "";
    var mods: std.ArrayList([]const u8) = .empty;
    defer mods.deinit(a);
    while (it.next()) |part_raw| {
        const part = std.mem.trim(u8, part_raw, " \t");
        if (part.len == 0) continue;
        const mod: ?[]const u8 = if (std.ascii.eqlIgnoreCase(part, "mod") or std.ascii.eqlIgnoreCase(part, "super"))
            "SUPER"
        else if (std.ascii.eqlIgnoreCase(part, "ctrl") or std.ascii.eqlIgnoreCase(part, "control"))
            "CTRL"
        else if (std.ascii.eqlIgnoreCase(part, "alt"))
            "ALT"
        else if (std.ascii.eqlIgnoreCase(part, "shift"))
            "SHIFT"
        else
            null;
        if (mod) |m| {
            mods.append(a, m) catch return false;
        } else {
            var upper: [24]u8 = undefined;
            if (part.len > upper.len) return false;
            const up = std.ascii.upperString(upper[0..part.len], part);
            key = a.dupe(u8, up) catch return false;
        }
    }
    if (key.len == 0) return false;
    const order = [_][]const u8{ "SUPER", "CTRL", "ALT", "SHIFT" };
    for (order) |name| {
        var present = false;
        for (mods.items) |m| if (std.mem.eql(u8, m, name)) {
            present = true;
        };
        if (!present) continue;
        canon.appendSlice(a, name) catch return false;
        canon.appendSlice(a, " + ") catch return false;
    }
    canon.appendSlice(a, key) catch return false;
    out.appendSlice(a, canon.items) catch return false;
    return true;
}

/// Match the scan result of a niri configuration against the canonical table.
/// `text` is the content of the user config.kdl plus the includes that niri
/// reads. The states of the actions and the conflict count go into `scan`.
pub fn scanNiriConfig(a: std.mem.Allocator, scan: *Scan, text: []const u8) void {
    scanNiriChunks(a, scan, &.{.{ .text = text, .file = 0 }});
}

/// One part of a niri configuration: an include file, or a part of the main
/// file between its include lines.
pub const NiriChunk = struct {
    text: []const u8,
    /// The number of the file of the text. The parts of one file have the
    /// same number.
    file: usize,
};

/// Fill `scan` from the parts of a niri configuration, in the order of niri.
/// One combo twice in one file is a conflict (niri rejects that file). A bind
/// in a later file replaces the bind of an earlier file on the same combo, as
/// niri does for include files.
pub fn scanNiriChunks(a: std.mem.Allocator, scan: *Scan, chunks: []const NiriChunk) void {
    const Active = struct { bind: NiriBind, file: usize };
    var active: std.ArrayList(Active) = .empty;
    for (chunks) |chunk| {
        var binds: std.ArrayList(NiriBind) = .empty;
        if (!scanNiri(a, chunk.text, &binds)) {
            scan.parse_error = true;
            return;
        }
        for (binds.items) |b| {
            var replaced = false;
            for (active.items) |*entry| {
                if (!std.mem.eql(u8, entry.bind.combo, b.combo)) continue;
                if (entry.file == chunk.file) {
                    scan.conflict_count += 1;
                    continue;
                }
                entry.* = .{ .bind = b, .file = chunk.file };
                replaced = true;
                break;
            }
            if (!replaced) active.append(a, .{ .bind = b, .file = chunk.file }) catch return;
        }
    }
    for (active.items) |entry| {
        const b = entry.bind;
        // A shell action: spawn calico-shell "<verb> ...", any program path.
        if (shellVerb(b.cmd)) |verb| {
            for (canonical) |spec| {
                if (spec.shell_cmd.len == 0) continue;
                if (std.mem.eql(u8, verb, spec.shell_cmd)) noteAction(a, scan, spec.action, b.combo);
            }
        }
        // The native overview of niri.
        if (std.mem.indexOf(u8, b.cmd, "toggle-overview") != null) {
            noteAction(a, scan, .overview, b.combo);
        }
        // The native close of niri.
        if (std.mem.indexOf(u8, b.cmd, "close-window") != null) {
            noteAction(a, scan, .close_win, b.combo);
            continue;
        }
        // The terminal: a spawn of a terminal emulator.
        if (startsTerminal(b.cmd)) noteAction(a, scan, .terminal, b.combo);
    }
}

/// The verb text of a shell command ("launcher toggle" of
/// "/nix/store/.../bin/calico-shell launcher toggle"), or null when the
/// command does not run calico-shell.
pub fn shellVerb(args: []const u8) ?[]const u8 {
    var it = std.mem.tokenizeScalar(u8, args, ' ');
    const program = it.next() orelse return null;
    const base = std.fs.path.basename(program);
    if (!std.mem.eql(u8, base, "calico-shell")) {
        // "sh -c 'calico-shell ...'" and chained commands still contain the verb.
        const at = std.mem.indexOf(u8, args, "calico-shell ") orelse return null;
        const rest = args[at + "calico-shell ".len ..];
        return verbText(rest);
    }
    const at = std.mem.indexOf(u8, args, program) orelse return null;
    const rest = args[at + program.len ..];
    return verbText(std.mem.trim(u8, rest, " \t"));
}

fn verbText(rest_raw: []const u8) ?[]const u8 {
    // The command can be chained (for example "calico-shell launcher toggle &"):
    // the verbs of the canonical table are single words at the start.
    var rest = rest_raw;
    if (rest.len >= 2 and rest[0] == '"' and rest[rest.len - 1] == '"') {
        rest = rest[1 .. rest.len - 1];
    }
    var end = rest.len;
    for (rest, 0..) |ch, i| {
        if (ch == '&' or ch == '|' or ch == ';') {
            end = i;
            break;
        }
    }
    const verb = std.mem.trim(u8, rest[0..end], " \t");
    if (verb.len == 0) return null;
    return verb;
}

// ---- stock configuration and merge -----------------------------------------

/// The running compositor process of the session.
pub const Compositor = struct {
    /// "/proc/<pid>/exe": the program file of the compositor.
    program: []const u8,
    /// The configuration path of the command line (-c or --config), or ""
    /// when the compositor reads the default user file.
    config_path: []const u8 = "",
};

/// Read the program file and the command line of the process `pid`.
pub fn compositorOf(a: std.mem.Allocator, pid: u32) ?Compositor {
    const program = std.fmt.allocPrint(a, "/proc/{d}/exe", .{pid}) catch return null;
    var cbuf: [64]u8 = undefined;
    const cmdline_path = std.fmt.bufPrint(&cbuf, "/proc/{d}/cmdline", .{pid}) catch return null;
    const cmdline = files.readPath(a, cmdline_path, 64 << 10) orelse return null;
    if (cmdline.len == 0) return null;
    const arg = configArg(cmdline) orelse return .{ .program = program };
    // A relative path is relative to the working directory of the compositor.
    if (arg[0] == '/') return .{ .program = program, .config_path = arg };
    const path = std.fmt.allocPrint(a, "/proc/{d}/cwd/{s}", .{ pid, arg }) catch return null;
    return .{ .program = program, .config_path = path };
}

/// The value of the -c or --config argument of the zero-separated command
/// line, or null.
fn configArg(cmdline: []const u8) ?[]const u8 {
    var args = std.mem.splitScalar(u8, cmdline, 0);
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "-c") or std.mem.eql(u8, arg, "--config")) {
            const value = args.next() orelse return null;
            return if (value.len > 0) value else null;
        }
        if (std.mem.startsWith(u8, arg, "--config=")) {
            const value = arg["--config=".len..];
            return if (value.len > 0) value else null;
        }
    }
    return null;
}

/// True when each part is a contiguous byte sequence of the program file at
/// `path`. A compositor that writes a default configuration file carries the
/// text of that file in its program.
pub fn programContains(path: []const u8, parts: []const []const u8) bool {
    const linux = std.os.linux;
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&zbuf, "{s}", .{path}, 0) catch return false;
    const rc = linux.open(z.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var st: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, linux.STATX.BASIC_STATS, &st)) != .SUCCESS) return false;
    const size: usize = @intCast(st.size);
    if (size == 0) return false;
    const addr = linux.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
    if (linux.errno(addr) != .SUCCESS) return false;
    defer _ = linux.munmap(@ptrFromInt(addr), size);
    const bytes = @as([*]const u8, @ptrFromInt(addr))[0..size];
    for (parts) |part| {
        if (part.len == 0 or std.mem.indexOf(u8, bytes, part) == null) return false;
    }
    return true;
}

/// `text` without the lines from the line that starts with `begin` up to and
/// including the line that starts with `end` (leading whitespace ignored).
pub fn dropBlock(a: std.mem.Allocator, text: []const u8, begin: []const u8, end: []const u8) []const u8 {
    if (std.mem.indexOf(u8, text, begin) == null) return text;
    var out: std.ArrayList(u8) = .empty;
    var inside = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (lines.next()) |line| {
        const trimmed = std.mem.trimStart(u8, line, " \t");
        if (!inside and std.mem.startsWith(u8, trimmed, begin)) {
            inside = true;
            continue;
        }
        if (inside) {
            if (std.mem.startsWith(u8, trimmed, end)) inside = false;
            continue;
        }
        if (!first) out.append(a, '\n') catch return text;
        first = false;
        out.appendSlice(a, line) catch return text;
    }
    return out.items;
}

// ---- provisioning ----------------------------------------------------------

/// True when `path` exists.
pub fn fileExists(path: []const u8) bool {
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= zbuf.len) return false;
    @memcpy(zbuf[0..path.len], path);
    zbuf[path.len] = 0;
    var st: std.os.linux.Statx = undefined;
    const rc = std.os.linux.statx(std.os.linux.AT.FDCWD, zbuf[0..path.len :0].ptr, 0, std.os.linux.STATX.BASIC_STATS, &st);
    return std.os.linux.errno(rc) == .SUCCESS;
}

/// Copy `path` to "<path>.calico-backup" (once: an existing backup stays).
/// Returns false when the copy fails.
pub fn backupOnce(path: []const u8) bool {
    var arena_st: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena_st.deinit();
    const a = arena_st.allocator();
    const src_z = files.joinZ(a, &.{path}) orelse return false;
    const text = files.read(a, src_z, 4 << 20) orelse return false;
    var bbuf: [std.fs.max_path_bytes]u8 = undefined;
    const bak = std.fmt.bufPrint(&bbuf, "{s}.calico-backup", .{path}) catch return false;
    if (fileExists(bak)) return true; // keep the first backup
    return files.writeAtomic(bak, text);
}

/// Provision the canonical configuration at `path` when no file exists.
/// Returns: .provisioned (file written), .user_config (a file exists already,
/// nothing written), .failed (write error).
pub const ProvisionResult = enum { provisioned, user_config, failed };

pub fn provisionIfFresh(path: []const u8, content: []const u8) ProvisionResult {
    if (fileExists(path)) return .user_config;
    if (!files.writeAtomic(path, content)) return .failed;
    return .provisioned;
}

/// Write `content` over an existing configuration file after a backup. Only an
/// explicit user action (the button of the guide) calls this function.
pub fn provisionOver(path: []const u8, content: []const u8) bool {
    if (fileExists(path) and !backupOnce(path)) return false;
    return files.writeAtomic(path, content);
}

test "normalizeCombo orders the modifiers" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("SUPER + SHIFT + R", normalizeCombo(a, "shift+ super +r").?);
    try std.testing.expectEqualStrings("ALT + Tab", normalizeCombo(a, "Alt+Tab").?);
    try std.testing.expect(normalizeCombo(a, "+") == null);
}

test "scanNiri reads the canonical binds" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\binds {
        \\    Mod+R { spawn "calico-shell" "launcher" "toggle"; }
        \\    Mod+Comma { spawn "calico-shell" "settings"; }
        \\    Alt+Tab { spawn "calico-shell" "switcher" "next"; }
        \\    Mod+A { toggle-overview; }
        \\    Mod+Q { close-window; }
        \\}
    ;
    var scan: Scan = .{ .config_exists = true };
    scanNiriConfig(a, &scan, text);
    try std.testing.expect(!scan.parse_error);
    try std.testing.expect(scan.stateOf(.launcher).bound);
    try std.testing.expect(scan.stateOf(.settings).bound);
    try std.testing.expect(scan.stateOf(.switcher).bound);
    try std.testing.expect(scan.stateOf(.overview).bound);
    try std.testing.expect(scan.stateOf(.close_win).bound);
    // "Mod+R" is not the canonical "SUPER + R": it is (canonical is SUPER + R, Mod maps to SUPER).
    try std.testing.expect(!scan.stateOf(.launcher).remapped);
    try std.testing.expect(!scan.stateOf(.terminal).bound);
}

test "scanNiri counts conflicts on one combo" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\binds {
        \\    Mod+R { spawn "calico-shell" "launcher" "toggle"; }
        \\    Mod+R { spawn "foot"; }
        \\}
    ;
    var scan: Scan = .{};
    scanNiriConfig(a, &scan, text);
    try std.testing.expectEqual(@as(usize, 1), scan.conflict_count);
}

test "scanNiri reports a syntax error on an unbalanced block" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var scan: Scan = .{};
    scanNiriConfig(a, &scan, "binds {\n    Mod+R { spawn \"x\"; \n");
    try std.testing.expect(scan.parse_error);
}

test "scanNiri reads the binds of the stock niri configuration" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\// "/-" comments out the following node.
        \\/-output "eDP-1" { mode "1920x1080"; }
        \\binds {
        \\    Mod+Shift+Slash { show-hotkey-overlay; }
        \\    Mod+T hotkey-overlay-title="Open a Terminal: alacritty" { spawn "alacritty"; }
        \\    Super+Alt+L hotkey-overlay-title="Lock the Screen: swaylock" { spawn "swaylock"; }
        \\    Mod+O repeat=false { toggle-overview; }
        \\    Mod+Q repeat=false { close-window; }
        \\    /-Mod+X { spawn "never"; }
        \\    XF86AudioMute allow-when-locked=true { spawn-sh "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"; }
        \\}
    ;
    var binds: std.ArrayList(NiriBind) = .empty;
    try std.testing.expect(scanNiri(a, text, &binds));
    try std.testing.expectEqual(@as(usize, 6), binds.items.len);
    try std.testing.expectEqualStrings("alacritty", binds.items[1].cmd);
    try std.testing.expectEqualStrings("Mod+Q repeat=false { close-window; }", text[binds.items[4].start..binds.items[4].end]);
    var scan: Scan = .{ .config_exists = true };
    scanNiriConfig(a, &scan, text);
    try std.testing.expect(!scan.parse_error);
    try std.testing.expectEqual(@as(usize, 0), scan.conflict_count);
    try std.testing.expect(scan.stateOf(.close_win).bound);
    try std.testing.expect(!scan.stateOf(.close_win).remapped);
    try std.testing.expectEqualStrings("SUPER + O", scan.stateOf(.overview).combo);
    try std.testing.expectEqualStrings("SUPER + T", scan.stateOf(.terminal).combo);
    try std.testing.expect(scan.stateOf(.terminal).remapped);
}

test "noteAction prefers a later bind on the canonical combo" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var scan: Scan = .{};
    noteAction(a, &scan, .close_win, "SUPER + C");
    noteAction(a, &scan, .close_win, "SUPER + Q");
    noteAction(a, &scan, .close_win, "SUPER + W");
    try std.testing.expectEqualStrings("SUPER + Q", scan.stateOf(.close_win).combo);
    try std.testing.expect(!scan.stateOf(.close_win).remapped);
}

test "dropBlock removes the marked lines" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "a\n// >>> calico\nb\n  // <<< calico\nc\n";
    try std.testing.expectEqualStrings("a\nc\n", dropBlock(a, text, "// >>> calico", "// <<< calico"));
    try std.testing.expectEqualStrings("a\n", dropBlock(a, "a\n", "// >>> calico", "// <<< calico"));
}

test "configArg reads an explicit configuration path" {
    try std.testing.expectEqualStrings("/etc/niri.kdl", configArg("niri\x00-c\x00/etc/niri.kdl\x00").?);
    try std.testing.expectEqualStrings("/x.lua", configArg("Hyprland\x00--config\x00/x.lua").?);
    try std.testing.expectEqualStrings("y.lua", configArg("Hyprland\x00--config=y.lua\x00").?);
    try std.testing.expect(configArg("niri\x00--session\x00") == null);
    try std.testing.expect(configArg("niri\x00-c\x00") == null);
    try std.testing.expect(configArg("Hyprland") == null);
}

test "shellVerb reads bare and path forms of the shell command" {
    try std.testing.expectEqualStrings("launcher toggle", shellVerb("calico-shell launcher toggle").?);
    try std.testing.expectEqualStrings("settings", shellVerb("/nix/store/xx/bin/calico-shell settings").?);
    try std.testing.expectEqualStrings("clipboard toggle", shellVerb("calico-shell \"clipboard toggle\"").?);
    try std.testing.expect(shellVerb("ghostty") == null);
}

test "scanNiriChunks: a later include file replaces a bind, one file conflicts" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const stock = "binds {\n    Mod+E { spawn \"/nix/store/x/bin/calico-shell\" \"edit\" \"toggle\"; }\n    Mod+Q { close-window; }\n}\n";
    const session = "binds {\n    Mod+E { spawn \"luciole\"; }\n}\n";
    var scan: Scan = .{ .config_exists = true };
    scanNiriChunks(a, &scan, &.{ .{ .text = stock, .file = 1 }, .{ .text = session, .file = 0 } });
    try std.testing.expectEqual(@as(usize, 0), scan.conflict_count);
    try std.testing.expect(!scan.stateOf(.edit_mode).bound);
    try std.testing.expect(scan.stateOf(.close_win).bound);
    var forward: Scan = .{ .config_exists = true };
    scanNiriChunks(a, &forward, &.{ .{ .text = session, .file = 0 }, .{ .text = stock, .file = 1 } });
    try std.testing.expect(forward.stateOf(.edit_mode).bound);
    var twice: Scan = .{};
    scanNiriChunks(a, &twice, &.{ .{ .text = stock, .file = 0 }, .{ .text = session, .file = 0 } });
    try std.testing.expectEqual(@as(usize, 1), twice.conflict_count);
}

test "programContains compares the bytes of the program file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    var fbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&fbuf, "{s}/prog", .{dir}) catch unreachable;
    try std.testing.expect(files.writeAtomic(path, "\x7fELF head\x00stock text\x00tail"));
    try std.testing.expect(programContains(path, &.{ "stock text", "head" }));
    try std.testing.expect(!programContains(path, &.{ "stock text", "edited" }));
    try std.testing.expect(!programContains(path, &.{""}));
}

test "provisionIfFresh writes only without a file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    var fbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&fbuf, "{s}/cfg.lua", .{dir}) catch unreachable;
    try std.testing.expectEqual(ProvisionResult.provisioned, provisionIfFresh(path, "one"));
    try std.testing.expectEqual(ProvisionResult.user_config, provisionIfFresh(path, "two"));
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const z = files.joinZ(arena.allocator(), &.{path}).?;
    try std.testing.expectEqualStrings("one", files.read(arena.allocator(), z, 1 << 10).?);
}

test "provisionOver keeps a backup of the user file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    var fbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&fbuf, "{s}/cfg.lua", .{dir}) catch unreachable;
    try std.testing.expect(files.writeAtomic(path, "user content"));
    try std.testing.expect(provisionOver(path, "calico content"));
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const z = files.joinZ(a, &.{path}).?;
    try std.testing.expectEqualStrings("calico content", files.read(a, z, 1 << 10).?);
    var bbuf: [std.fs.max_path_bytes]u8 = undefined;
    const bak = std.fmt.bufPrint(&bbuf, "{s}.calico-backup", .{path}) catch unreachable;
    const bz = files.joinZ(a, &.{bak}).?;
    try std.testing.expectEqualStrings("user content", files.read(a, bz, 1 << 10).?);
}
