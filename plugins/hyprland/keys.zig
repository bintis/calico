// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Keybinding scan and provisioning of the Hyprland driver.
//!
//! scan() reads ~/.config/hypr/hyprland.lua read-only with the Lua bind
//! parser (binds.zig) and matches the active binds against the canonical
//! Calico table (shell core keybinds.zig). It never writes the user file.
//! canonicalConfig() renders the provisioning text for a fresh Hyprland
//! install: autostart of the shell, the canonical keybindings, the Calico
//! hooks and the screencopy permissions of the screenshot tools.
const std = @import("std");
const sdk = @import("shell").sdk;
const keybinds = sdk.keybinds;
const files = sdk.files;
const hb = @import("binds.zig");
const lua_mod = @import("lua.zig");
const Allocator = std.mem.Allocator;

/// The user configuration file of Hyprland, relative to $XDG_CONFIG_HOME.
/// Hyprland itself reads only ~/.config/hypr/hyprland.lua (the calico/ path
/// of the NixOS session is an internal layout, not a user file).
pub const user_rel = "hypr/hyprland.lua";

/// Scan the Hyprland configuration of the user. `config_home` is the absolute
/// path of $XDG_CONFIG_HOME. All memory lives in `a` (use an arena).
pub fn scan(a: Allocator, config_home: []const u8) keybinds.Scan {
    var result: keybinds.Scan = .{};
    const root_z = files.joinZ(a, &.{ config_home, user_rel }) orelse return result;
    const root = root_z[0..root_z.len];
    if (!keybinds.fileExists(root)) return result;
    result.config_exists = true;
    const env: hb.Env = .{
        .config_home = config_home,
        .home = homeOf(config_home),
    };
    const set = hb.load(a, root, env);
    if (set.files.items.len == 0) {
        result.parse_error = true;
        return result;
    }
    result.conflict_count = hb.conflictCount(&set);
    for (set.binds.items) |b| {
        if (!b.active) continue;
        matchBind(a, &result, b);
    }
    return result;
}

fn homeOf(config_home: []const u8) []const u8 {
    // ~/.config -> ~ ; other XDG_CONFIG_HOME values give no home guess.
    const suffix = "/.config";
    if (std.mem.endsWith(u8, config_home, suffix)) {
        return config_home[0 .. config_home.len - suffix.len];
    }
    return "";
}

const terminal_cmds = [_][]const u8{ "ghostty", "kitty", "foot", "alacritty", "wezterm" };

fn matchBind(a: Allocator, out: *keybinds.Scan, b: hb.Bind) void {
    const d = hb.describe(b.action);
    // Shell actions: exec_cmd("calico-shell <verb> ..."), any program path.
    if (std.mem.eql(u8, d.name, "exec_cmd")) {
        const args = std.mem.trim(u8, d.args, " \t");
        if (shellVerb(args)) |verb| {
            for (keybinds.canonical) |spec| {
                if (spec.shell_cmd.len == 0) continue;
                if (std.mem.eql(u8, verb, spec.shell_cmd)) {
                    keybinds.noteAction(a, out, spec.action, b.combo);
                    return;
                }
            }
        }
        // Terminal: an exec that starts a terminal emulator.
        for (terminal_cmds) |term| {
            if (std.mem.indexOf(u8, args, term) != null) {
                keybinds.noteAction(a, out, .terminal, b.combo);
                return;
            }
        }
        return;
    }
    // Native close of the focused window.
    if (std.mem.eql(u8, d.name, "window.close") or std.mem.eql(u8, d.name, "killactive")) {
        keybinds.noteAction(a, out, .close_win, b.combo);
        return;
    }
    // Overview: the hymission plugin or the function action of the stock config.
    if (std.mem.indexOf(u8, b.action, "hymission") != null) {
        keybinds.noteAction(a, out, .overview, b.combo);
        return;
    }
}

/// The verb part of a shell command: the text after the program name of
/// calico-shell (bare or a path), or null when the command is not the shell.
fn shellVerb(args: []const u8) ?[]const u8 {
    var it = std.mem.tokenizeScalar(u8, args, ' ');
    const program = it.next() orelse return null;
    const base = std.fs.path.basename(program);
    if (!std.mem.eql(u8, base, "calico-shell")) {
        // "sh -c 'calico-shell ...'" and chained commands still contain the verb.
        const at = std.mem.indexOf(u8, args, "calico-shell ") orelse return null;
        const rest = args[at + "calico-shell ".len ..];
        return verbText(rest);
    }
    const rest = args[program.len..];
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

/// The canonical Hyprland configuration of calico-shell for a fresh install.
/// `exe` is the shell command name or path. The text starts the shell with the
/// session, binds the canonical keys and loads the Calico hooks.
pub fn canonicalConfig(a: Allocator, exe: []const u8) []const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    const wr = &w.writer;
    wr.writeAll("-- calico-shell on Hyprland, written by the Calico onboarding guide.\n") catch return "";
    wr.writeAll("-- Edit this file as you like: it is yours now. The guide scans it read-only.\n\n") catch return "";
    wr.writeAll("hl.monitor({ output = \"\", mode = \"preferred\", position = \"auto\", scale = \"auto\" })\n\n") catch return "";
    wr.writeAll("-- Start the shell with the session.\n") catch return "";
    wr.writeAll("hl.on(\"hyprland.start\", function ()\n    hl.exec_cmd(\"") catch return "";
    lua_mod.writeLuaEscaped(wr, exe) catch return "";
    wr.writeAll("\")\nend)\n\n") catch return "";
    wr.writeAll("-- Canonical Calico keybindings.\n") catch return "";
    for (keybinds.canonical) |spec| {
        // Hyprland has no native overview: the key is bound only when the
        // hymission plugin is loaded (the scan reads the same condition).
        const hymission_gate = spec.action == .overview;
        if (hymission_gate) wr.writeAll("if hl.plugin and hl.plugin.hymission then\n    ") catch return "";
        wr.writeAll("hl.bind(\"") catch return "";
        wr.writeAll(spec.combo) catch return "";
        wr.writeAll("\", ") catch return "";
        switch (spec.action) {
            .terminal => wr.writeAll("hl.dsp.exec_cmd(\"ghostty || kitty || foot || alacritty\")") catch return "",
            .close_win => wr.writeAll("hl.dsp.window.close()") catch return "",
            .overview => wr.writeAll("function () hl.plugin.hymission.toggle(\"forceall\") end") catch return "",
            else => {
                wr.writeAll("hl.dsp.exec_cmd(\"") catch return "";
                lua_mod.writeLuaEscaped(wr, exe) catch return "";
                wr.writeAll(" ") catch return "";
                wr.writeAll(spec.shell_cmd) catch return "";
                wr.writeAll("\")") catch return "";
            },
        }
        wr.writeAll(")\n") catch return "";
        if (hymission_gate) wr.writeAll("end\n") catch return "";
    }
    wr.writeAll("\n-- Screenshot tools: no permission dialog on each use.\n") catch return "";
    wr.writeAll("hl.permission(\"/(usr|nix/store)/.*/grim\", \"screencopy\", \"allow\")\n") catch return "";
    wr.writeAll("hl.permission(\"/(usr|nix/store)/.*/xdg-desktop-portal-hyprland\", \"screencopy\", \"allow\")\n\n") catch return "";
    wr.writeAll(lua_mod.hook_snippet) catch return "";
    wr.writeAll(hb.include_line) catch return "";
    return w.written();
}

test "shellVerb reads bare and path forms of the shell command" {
    try std.testing.expectEqualStrings("launcher toggle", shellVerb("calico-shell launcher toggle").?);
    try std.testing.expectEqualStrings("settings", shellVerb("/nix/store/xx/bin/calico-shell settings").?);
    try std.testing.expectEqualStrings("clipboard toggle", shellVerb("calico-shell \"clipboard toggle\"").?);
    try std.testing.expect(shellVerb("ghostty") == null);
}

test "scan matches the canonical binds of the example configuration" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Use the load() test environment shape: a fake tree is not available for
    // scan(), so test the matching layer directly.
    var result: keybinds.Scan = .{};
    const binds = [_]hb.Bind{
        .{ .combo = "SUPER + R", .action = "hl.dsp.exec_cmd(\"calico-shell launcher toggle\")" },
        .{ .combo = "SUPER + Return", .action = "hl.dsp.exec_cmd(\"ghostty || kitty\")" },
        .{ .combo = "ALT + Tab", .action = "hl.dsp.exec_cmd(\"calico-shell switcher next\")" },
        .{ .combo = "SUPER + Q", .action = "hl.dsp.window.close()" },
        .{ .combo = "SUPER + A", .action = "function () hl.plugin.hymission.toggle(\"forceall\") end" },
        .{ .combo = "SUPER + I", .action = "hl.dsp.exec_cmd(\"/nix/store/hash-calico-shell/bin/calico-shell settings\")" },
    };
    for (binds) |b| matchBind(a, &result, b);
    try std.testing.expect(result.stateOf(.launcher).bound);
    try std.testing.expect(!result.stateOf(.launcher).remapped);
    try std.testing.expect(result.stateOf(.terminal).bound);
    try std.testing.expect(!result.stateOf(.terminal).remapped);
    try std.testing.expect(result.stateOf(.switcher).bound);
    try std.testing.expect(result.stateOf(.close_win).bound);
    try std.testing.expect(result.stateOf(.overview).bound);
    try std.testing.expect(result.stateOf(.settings).bound);
    // A remapped action: launcher on a different combo.
    var r2: keybinds.Scan = .{};
    matchBind(a, &r2, .{ .combo = "SUPER + Space", .action = "hl.dsp.exec_cmd(\"calico-shell launcher toggle\")" });
    try std.testing.expect(r2.stateOf(.launcher).remapped);
}

test "canonicalConfig binds every canonical action" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = canonicalConfig(a, "calico-shell");
    try std.testing.expect(std.mem.indexOf(u8, text, "hyprland.start") != null);
    for (keybinds.canonical) |spec| {
        const needle = std.fmt.allocPrint(a, "\"{s}\"", .{spec.combo}) catch unreachable;
        try std.testing.expect(std.mem.indexOf(u8, text, needle) != null);
    }
    try std.testing.expect(std.mem.indexOf(u8, text, "calico-shell/hyprland.lua") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "screencopy") != null);
}
