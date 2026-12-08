// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Run a file from the desktop. This module finds the kind of an executable
//! file and builds the argv to start it. ELF binaries start directly. Scripts
//! start in a terminal emulator that waits for Enter after the script ends.
//! The terminal comes from [desktop] terminal in shell.toml: empty or "auto"
//! selects the first installed known terminal, a known name selects that
//! terminal, and other text is a custom command that gets the argv appended.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const files = @import("../core/files.zig");

pub const Kind = enum {
    /// Not runnable (a directory, or a file without the execute bit).
    none,
    /// An ELF binary with the execute bit. It starts directly.
    binary,
    /// A text file with the execute bit (shebang or shell text).
    script,
    /// A *.sh file without the execute bit. It runs through /bin/sh.
    shell_text,
};

/// The kind of a file from its mode, its first bytes and its name.
pub fn classify(mode: u32, head: []const u8, name: []const u8) Kind {
    if (mode & linux.S.IFMT != linux.S.IFREG) return .none;
    const exec = mode & 0o111 != 0;
    if (std.mem.startsWith(u8, head, "\x7fELF")) return if (exec) .binary else .none;
    const text = std.mem.indexOfScalar(u8, head, 0) == null;
    if (exec and (std.mem.startsWith(u8, head, "#!") or text)) return .script;
    if (text and std.mem.endsWith(u8, name, ".sh")) return .shell_text;
    return .none;
}

/// The kind of the file at path. The execute bit counts only when this user
/// can execute the file.
pub fn detect(path: [:0]const u8) Kind {
    var st: linux.Statx = undefined;
    const mask: linux.STATX = .{ .TYPE = true, .MODE = true };
    if (linux.errno(linux.statx(linux.AT.FDCWD, path.ptr, 0, mask, &st)) != .SUCCESS) return .none;
    if (st.mode & linux.S.IFMT != linux.S.IFREG) return .none;
    const mode: u32 = if (c.access(path.ptr, c.X_OK) == 0) st.mode else st.mode & ~@as(u32, 0o111);
    var buffer: [64]u8 = undefined;
    const head = files.readStack(path, &buffer) orelse return .none;
    return classify(mode, head, std.fs.path.basename(path));
}

/// A known terminal and the argv prefix that runs a command in it.
pub const Terminal = struct { name: []const u8, prefix: []const []const u8 };

/// Known terminals in auto-detect order.
pub const terminals = [_]Terminal{
    .{ .name = "ghostty", .prefix = &.{ "ghostty", "-e" } },
    .{ .name = "kitty", .prefix = &.{"kitty"} },
    .{ .name = "foot", .prefix = &.{"foot"} },
    .{ .name = "alacritty", .prefix = &.{ "alacritty", "-e" } },
    .{ .name = "wezterm", .prefix = &.{ "wezterm", "start", "--" } },
    .{ .name = "cosmic-term", .prefix = &.{ "cosmic-term", "-e" } },
    .{ .name = "konsole", .prefix = &.{ "konsole", "-e" } },
    .{ .name = "gnome-terminal", .prefix = &.{ "gnome-terminal", "--" } },
    .{ .name = "xterm", .prefix = &.{ "xterm", "-e" } },
};

/// The known terminal with this name, or null.
pub fn find(name: []const u8) ?*const Terminal {
    for (&terminals) |*t| if (std.mem.eql(u8, t.name, name)) return t;
    return null;
}

/// True when the program name is an executable file in a PATH directory.
pub fn installed(name: []const u8) bool {
    const path_env = std.mem.span(c.getenv("PATH") orelse return false);
    var it = std.mem.tokenizeScalar(u8, path_env, ':');
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    while (it.next()) |dir| {
        const p = std.fmt.bufPrintSentinel(&buffer, "{s}/{s}", .{ dir, name }, 0) catch continue;
        if (c.access(p.ptr, c.X_OK) == 0) return true;
    }
    return false;
}

/// Room for a terminal command, the scripts and the selected file paths.
pub const max_argv = 64;

/// A fixed argv. The items borrow the caller's strings.
pub const Argv = struct {
    items: [max_argv][]const u8 = undefined,
    len: usize = 0,

    pub fn add(a: *Argv, s: []const u8) void {
        if (a.len == max_argv) return;
        a.items[a.len] = s;
        a.len += 1;
    }

    pub fn slice(a: *const Argv) []const []const u8 {
        return a.items[0..a.len];
    }
};

pub const Installed = *const fn (name: []const u8) bool;

/// Add the terminal command of the setting to out. "auto" (or empty) uses
/// preferred ($TERMINAL) when it is a known installed terminal, else the
/// first installed known terminal. Returns false when no terminal is found.
pub fn terminalPrefix(out: *Argv, setting: []const u8, preferred: []const u8, has: Installed) bool {
    const s = std.mem.trim(u8, setting, " \t");
    if (s.len == 0 or std.mem.eql(u8, s, "auto")) {
        const t = autoTerminal(preferred, has) orelse return false;
        for (t.prefix) |p| out.add(p);
        return true;
    }
    if (find(s)) |t| {
        for (t.prefix) |p| out.add(p);
        return true;
    }
    var it = std.mem.tokenizeAny(u8, s, " \t");
    while (it.next()) |word| out.add(word);
    return true;
}

/// The terminal that "auto" selects, or null when none is installed.
pub fn autoTerminal(preferred: []const u8, has: Installed) ?*const Terminal {
    if (find(preferred)) |t| if (has(t.name)) return t;
    for (&terminals) |*t| if (has(t.name)) return t;
    return null;
}

/// sh script for binaries: $1 is the directory, $2 the program.
const start_in_dir = "cd -- \"$1\" && exec \"$2\"";
/// sh script in the terminal: $1 is the directory, the rest is the command.
/// It shows the exit status and waits for Enter, so the window stays open.
pub const hold =
    "cd -- \"$1\" && shift && \"$@\"; " ++
    "printf '\\n[exit %s] Press Enter to close. ' \"$?\"; read -r _";

/// Build the argv that runs the file at path (absolute). Returns false when
/// the file is not runnable or no terminal is found.
pub fn build(
    out: *Argv,
    kind: Kind,
    path: []const u8,
    setting: []const u8,
    preferred: []const u8,
    has: Installed,
) bool {
    const dir = std.fs.path.dirname(path) orelse "/";
    switch (kind) {
        .none => return false,
        .binary => {
            for ([_][]const u8{ "/bin/sh", "-c", start_in_dir, "sh", dir, path }) |s| out.add(s);
        },
        .script, .shell_text => {
            if (!terminalPrefix(out, setting, preferred, has)) return false;
            for ([_][]const u8{ "/bin/sh", "-c", hold, "sh", dir }) |s| out.add(s);
            if (kind == .shell_text) out.add("/bin/sh");
            out.add(path);
        },
    }
    return true;
}

test "classify executables, scripts and plain files" {
    const reg = linux.S.IFREG;
    try std.testing.expectEqual(Kind.binary, classify(reg | 0o755, "\x7fELF\x02\x01", "app"));
    try std.testing.expectEqual(Kind.none, classify(reg | 0o644, "\x7fELF\x02\x01", "lib.so"));
    try std.testing.expectEqual(Kind.script, classify(reg | 0o755, "#!/usr/bin/python3\n", "a.py"));
    try std.testing.expectEqual(Kind.script, classify(reg | 0o700, "echo hi\n", "run"));
    try std.testing.expectEqual(Kind.shell_text, classify(reg | 0o644, "echo hi\n", "a.sh"));
    try std.testing.expectEqual(Kind.none, classify(reg | 0o644, "#!/bin/sh\n", "notes"));
    try std.testing.expectEqual(Kind.none, classify(reg | 0o644, "hello", "a.txt"));
    try std.testing.expectEqual(Kind.none, classify(reg | 0o755, "\x89PNG\x00\x00", "p.png"));
    try std.testing.expectEqual(Kind.none, classify(linux.S.IFDIR | 0o755, "", "dir.sh"));
}

test "build argv for binaries and scripts" {
    const hasNone = struct {
        fn f(_: []const u8) bool {
            return false;
        }
    }.f;
    const hasFootXterm = struct {
        fn f(name: []const u8) bool {
            return std.mem.eql(u8, name, "foot") or std.mem.eql(u8, name, "xterm");
        }
    }.f;
    var bin: Argv = .{};
    try std.testing.expect(build(&bin, .binary, "/home/u/Desktop/app", "", "", hasNone));
    try std.testing.expectEqualStrings("/home/u/Desktop", bin.slice()[4]);
    try std.testing.expectEqualStrings("/home/u/Desktop/app", bin.slice()[5]);

    var none: Argv = .{};
    try std.testing.expect(!build(&none, .script, "/d/a.sh", "auto", "", hasNone));
    try std.testing.expect(!build(&none, .none, "/d/a.txt", "xterm", "", hasFootXterm));

    var auto: Argv = .{};
    try std.testing.expect(build(&auto, .shell_text, "/d/a.sh", "", "", hasFootXterm));
    const a = auto.slice();
    try std.testing.expectEqualStrings("foot", a[0]);
    try std.testing.expectEqualStrings("/bin/sh", a[1]);
    try std.testing.expectEqualStrings("/d", a[5]);
    try std.testing.expectEqualStrings("/bin/sh", a[6]);
    try std.testing.expectEqualStrings("/d/a.sh", a[7]);

    var pref: Argv = .{};
    try std.testing.expect(build(&pref, .script, "/d/run", "auto", "xterm", hasFootXterm));
    try std.testing.expectEqualStrings("xterm", pref.slice()[0]);
    try std.testing.expectEqualStrings("-e", pref.slice()[1]);
    try std.testing.expectEqualStrings("/d/run", pref.slice()[pref.len - 1]);

    var named: Argv = .{};
    try std.testing.expect(build(&named, .script, "/d/run", "wezterm", "", hasNone));
    try std.testing.expectEqualStrings("start", named.slice()[1]);
    try std.testing.expectEqualStrings("--", named.slice()[2]);

    var custom: Argv = .{};
    try std.testing.expect(build(&custom, .script, "/d/run", " my-term  --exec ", "", hasNone));
    try std.testing.expectEqualStrings("my-term", custom.slice()[0]);
    try std.testing.expectEqualStrings("--exec", custom.slice()[1]);
    try std.testing.expectEqualStrings("/bin/sh", custom.slice()[2]);
}
