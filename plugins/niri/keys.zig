// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Keybinding scan and provisioning of the niri driver.
//!
//! scan() reads ~/.config/niri/config.kdl read-only (with the include files
//! inside ~/.config/calico-shell/) and matches the binds against the canonical
//! Calico table. It never writes the user file. canonicalConfig() renders the
//! provisioning text for a fresh niri install.
const std = @import("std");
const sdk = @import("shell").sdk;
const keybinds = sdk.keybinds;
const files = sdk.files;
const Allocator = std.mem.Allocator;

/// The user configuration file of niri, relative to $XDG_CONFIG_HOME.
pub const user_rel = "niri/config.kdl";

/// Scan the niri configuration of the user. `config_home` is the absolute path
/// of $XDG_CONFIG_HOME. All memory lives in `a` (use an arena).
pub fn scan(a: Allocator, config_home: []const u8) keybinds.Scan {
    var result: keybinds.Scan = .{};
    const root_z = files.joinZ(a, &.{ config_home, user_rel }) orelse return result;
    const root = root_z[0..root_z.len];
    if (!keybinds.fileExists(root)) return result;
    result.config_exists = true;
    const main = files.read(a, root_z, 1 << 20) orelse {
        result.parse_error = true;
        return result;
    };
    var text: std.ArrayList(u8) = .empty;
    text.appendSlice(a, main) catch return result;
    text.append(a, '\n') catch return result;
    // Read the include files inside ~/.config/calico-shell/ (one level).
    var lines = std.mem.splitScalar(u8, main, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, "include")) continue;
        const q1 = std.mem.indexOfScalar(u8, line, '"') orelse continue;
        const q2 = std.mem.indexOfScalarPos(u8, line, q1 + 1, '"') orelse continue;
        var inc = line[q1 + 1 .. q2];
        if (std.mem.startsWith(u8, inc, "~/")) {
            const home = homeOf(config_home);
            if (home.len == 0) continue;
            inc = std.fmt.allocPrint(a, "{s}/{s}", .{ home, inc[2..] }) catch continue;
        } else if (inc.len > 0 and inc[0] != '/') {
            // Relative to the niri config directory.
            inc = std.fmt.allocPrint(a, "{s}/niri/{s}", .{ config_home, inc }) catch continue;
        }
        // Read only includes inside ~/.config/calico-shell/ (the shell files).
        const calico_dir = std.fmt.allocPrint(a, "{s}/calico-shell/", .{config_home}) catch continue;
        if (!std.mem.startsWith(u8, inc, calico_dir)) continue;
        const inc_z = files.joinZ(a, &.{inc}) orelse continue;
        const body = files.read(a, inc_z, 1 << 20) orelse continue;
        text.appendSlice(a, body) catch return result;
        text.append(a, '\n') catch return result;
    }
    keybinds.scanNiriConfig(a, &result, text.items);
    return result;
}

fn homeOf(config_home: []const u8) []const u8 {
    const suffix = "/.config";
    if (std.mem.endsWith(u8, config_home, suffix)) {
        return config_home[0 .. config_home.len - suffix.len];
    }
    return "";
}

/// The canonical niri configuration of calico-shell for a fresh install.
/// `exe` is the shell command name or path.
pub fn canonicalConfig(a: Allocator, exe: []const u8) []const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    const wr = &w.writer;
    wr.writeAll("// calico-shell on niri, written by the Calico onboarding guide.\n") catch return "";
    wr.writeAll("// Edit this file as you like: it is yours now. The guide scans it read-only.\n\n") catch return "";
    wr.writeAll("spawn-at-startup \"") catch return "";
    wr.writeAll(exe) catch return "";
    wr.writeAll("\"\n\nbinds {\n") catch return "";
    for (keybinds.canonical) |spec| {
        wr.writeAll("    ") catch return "";
        writeNiriCombo(wr, spec.combo) catch return "";
        wr.writeAll(" { ") catch return "";
        switch (spec.action) {
            .terminal => wr.writeAll("spawn \"sh\" \"-c\" \"ghostty || kitty || foot || alacritty\";") catch return "",
            .close_win => wr.writeAll("close-window;") catch return "",
            .overview => wr.writeAll("toggle-overview;") catch return "",
            else => {
                wr.writeAll("spawn \"") catch return "";
                wr.writeAll(exe) catch return "";
                // niri spawn takes one argument per word ("launcher" "toggle"),
                // not the whole verb in one argument.
                var words = std.mem.tokenizeScalar(u8, spec.shell_cmd, ' ');
                while (words.next()) |word| {
                    wr.writeAll("\" \"") catch return "";
                    wr.writeAll(word) catch return "";
                }
                wr.writeAll("\";") catch return "";
            },
        }
        wr.writeAll(" }\n") catch return "";
    }
    wr.writeAll("}\n\n// Keep the notifications of the shell out of a screen recording.\n") catch return "";
    wr.writeAll("layer-rule {\n    match namespace=\"^calico-notifications$\"\n    block-out-from \"screencast\"\n}\n\n") catch return "";
    // "include" needs niri 25.11 or newer, "optional=true" needs niri 26.04 or newer.
    wr.writeAll("// The appearance settings of the shell (gaps, border, shadow, blur).\n") catch return "";
    wr.writeAll("include optional=true \"~/.config/calico-shell/appearance.kdl\"\n") catch return "";
    return w.written();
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
