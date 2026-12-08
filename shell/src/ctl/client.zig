// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The client of the control socket: calicoctl and "calico-shell COMMAND" use
//! it. It checks the command against the command table before it connects,
//! so help, completions and errors work without a running shell.
//! This file has no GPU dependencies.
const std = @import("std");
const linux = std.os.linux;
const control = @import("../core/control.zig");
const table = @import("table.zig");
const reply = @import("reply.zig");

const eql = std.mem.eql;

pub const version = "0.1.0";

/// Writes all bytes to a file descriptor.
fn writeFd(fd: i32, bytes: []const u8) void {
    var off: usize = 0;
    while (off < bytes.len) {
        const n = linux.write(fd, bytes[off..].ptr, bytes.len - off);
        if (linux.errno(n) != .SUCCESS or n == 0) return;
        off += n;
    }
}

/// The parsed options and words of a command line.
pub const Args = struct {
    json: bool = false,
    socket: ?[]const u8 = null,
    help: bool = false,
    version: bool = false,
    words: []const []const u8 = &.{},
    /// An option error ("--socket" without PATH, or an unknown option).
    bad: ?[]const u8 = null,
};

pub fn parseArgs(args: []const []const u8) Args {
    var out: Args = .{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (eql(u8, a, "-j") or eql(u8, a, "--json")) {
            out.json = true;
        } else if (eql(u8, a, "--socket")) {
            i += 1;
            if (i >= args.len) {
                out.bad = a;
                return out;
            }
            out.socket = args[i];
        } else if (std.mem.startsWith(u8, a, "--socket=")) {
            out.socket = a["--socket=".len..];
        } else if (eql(u8, a, "-h") or eql(u8, a, "--help")) {
            out.help = true;
        } else if (eql(u8, a, "-V") or eql(u8, a, "-v") or eql(u8, a, "--version")) {
            out.version = true;
        } else if (a.len > 1 and a[0] == '-' and !std.ascii.isDigit(a[1])) {
            out.bad = a;
            return out;
        } else break;
    }
    out.words = args[i..];
    return out;
}

/// Runs one client command and returns the exit code (0 ok, 1 error, 2 usage).
/// runtime is $XDG_RUNTIME_DIR.
pub fn run(
    a: std.mem.Allocator,
    prog: []const u8,
    runtime: []const u8,
    args: []const []const u8,
) u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = runTo(&out.writer, &err.writer, prog, runtime, parseArgs(args)) catch blk: {
        err.writer.writeAll("error: out of memory\n") catch {};
        break :blk reply.exit_error;
    };
    writeFd(1, out.written());
    writeFd(2, err.written());
    return code;
}

fn usageError(err: *std.Io.Writer, prog: []const u8, text: []const u8) !u8 {
    try err.print("error: {s}\nusage: {s} help\n", .{ text, prog });
    return reply.exit_usage;
}

pub fn runTo(
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    prog: []const u8,
    runtime: []const u8,
    args: Args,
) !u8 {
    if (args.bad) |b| {
        try err.print("error: unknown option or missing value \"{s}\".", .{b});
        try err.writeAll(
            " Valid: -j, --json, --socket PATH, -h, --help, -V, --version.\n",
        );
        try err.print("usage: {s} help\n", .{prog});
        return reply.exit_usage;
    }
    if (args.version) {
        try out.print("{s} {s}\n", .{ prog, version });
        return reply.exit_ok;
    }
    const words = args.words;
    if (args.help or words.len == 0) {
        try table.writeHelp(if (args.help) out else err, prog);
        return if (args.help) reply.exit_ok else reply.exit_usage;
    }
    const verb = words[0];
    if (eql(u8, verb, "version") and words.len == 1) {
        try out.print("{s} {s}\n", .{ prog, version });
        return reply.exit_ok;
    }
    if (eql(u8, verb, "help")) {
        if (words.len < 2) {
            try table.writeHelp(out, prog);
            return reply.exit_ok;
        }
        const ns = table.find(words[1]) orelse {
            try table.writeBadNamespace(err, prog, words[1]);
            return reply.exit_usage;
        };
        try table.writeNamespaceHelp(out, prog, ns);
        return reply.exit_ok;
    }
    if (eql(u8, verb, "completions")) {
        const sh = if (words.len == 2) std.meta.stringToEnum(table.Shell, words[1]) else null;
        const shell = sh orelse {
            try err.print("error: expected one shell name. Valid: bash, zsh, fish.\n" ++
                "usage: {s} completions bash|zsh|fish\n", .{prog});
            return reply.exit_usage;
        };
        try table.writeCompletions(out, shell, prog);
        return reply.exit_ok;
    }
    const ns = table.find(verb) orelse {
        try table.writeBadNamespace(err, prog, verb);
        return reply.exit_usage;
    };
    var line_buf: [control.max_cmd_bytes]u8 = undefined;
    var line: std.Io.Writer = .fixed(&line_buf);
    for (words, 0..) |word, i| {
        line.print("{s}{s}", .{ if (i > 0) " " else "", word }) catch
            return usageError(err, prog, "the command is too long");
    }
    const text = line.buffered();
    const rest = std.mem.trim(u8, text[verb.len..], " ");
    if (table.badWord(ns, rest)) |word| {
        try table.writeBadWord(err, prog, ns, word);
        return reply.exit_usage;
    }
    var answer_buf: [control.max_reply_bytes]u8 = undefined;
    const answer = if (eql(u8, ns.name, "settings") and !std.mem.startsWith(u8, rest, "open"))
        settings(rest, runtime, &answer_buf)
    else
        shellAnswer(args, text, runtime, &answer_buf) orelse {
            const where = args.socket orelse "$XDG_RUNTIME_DIR/calico-shell.sock";
            try err.print("error: no running shell at {s}\n", .{where});
            return reply.exit_error;
        };
    const code = reply.exitCode(answer);
    if (code != reply.exit_ok) {
        try reply.writeNormalized(err, prog, verb, answer);
        return code;
    }
    // The shell converts its own replies; the settings replies are converted here.
    const converted = answer.len > 0 and std.mem.indexOfScalar(u8, "{[\"", answer[0]) != null;
    if (args.json and !converted) {
        try reply.writeJson(out, answer);
    } else try out.writeAll(answer);
    return code;
}

fn shellAnswer(args: Args, text: []const u8, runtime: []const u8, buf: []u8) ?[]const u8 {
    var path_buf: [256]u8 = undefined;
    const path = args.socket orelse
        (std.fmt.bufPrint(&path_buf, "{s}/calico-shell.sock", .{runtime}) catch return null);
    var req_buf: [control.max_cmd_bytes + 4]u8 = undefined;
    const req = std.fmt.bufPrint(&req_buf, "{s}{s}", .{ if (args.json) "-j " else "", text }) catch
        return null;
    return control.send(path, req, buf) catch null;
}

// --- the settings program ---------------------------------------------------

/// The settings program listens on the abstract socket "calico-shell-settings:$XDG_RUNTIME_DIR".
fn settings(rest: []const u8, runtime: []const u8, buf: []u8) []const u8 {
    var it = std.mem.tokenizeScalar(u8, rest, ' ');
    const sub = it.next() orelse "state";
    const arg = it.next() orelse "";
    const pages = table.findCommand(table.find("settings").?, "page").?.values;
    if (eql(u8, sub, "pages")) {
        var w: std.Io.Writer = .fixed(buf);
        for (pages) |p| w.print("{s}\n", .{p}) catch break;
        return w.buffered();
    }
    if (eql(u8, sub, "page")) {
        for (pages) |p| {
            if (eql(u8, p, arg)) break;
        } else return std.fmt.bufPrint(buf, "error: unknown settings page \"{s}\".\n" ++
            "usage: calicoctl settings pages\n", .{arg}) catch "error: bad page\n";
    }
    var cmd_buf: [128]u8 = undefined;
    const cmd = if (eql(u8, sub, "page"))
        std.fmt.bufPrint(&cmd_buf, "page {s}", .{arg}) catch return "error: bad page\n"
    else
        sub;
    if (sendSettings(runtime, cmd, buf)) |answer| return answer;
    if (eql(u8, sub, "state")) return "settings open=false\n";
    return "error: the settings window is not open\n";
}

fn sendSettings(runtime: []const u8, cmd: []const u8, buf: []u8) ?[]const u8 {
    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    const name = std.fmt.bufPrint(addr.path[1..], "calico-shell-settings:{s}", .{runtime}) catch
        return null;
    const len: u32 = @intCast(@offsetOf(linux.sockaddr.un, "path") + 1 + name.len);
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    if (linux.errno(linux.connect(fd, @ptrCast(&addr), len)) != .SUCCESS) return null;
    _ = linux.write(fd, cmd.ptr, cmd.len);
    _ = linux.shutdown(fd, linux.SHUT.WR);
    var used: usize = 0;
    while (used < buf.len) {
        const n = linux.read(fd, buf[used..].ptr, buf.len - used);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        used += n;
    }
    return buf[0..used];
}

test "options and words" {
    const a = parseArgs(&.{ "-j", "--socket", "/tmp/x.sock", "bar", "state" });
    try std.testing.expect(a.json);
    try std.testing.expectEqualStrings("/tmp/x.sock", a.socket.?);
    try std.testing.expectEqual(@as(usize, 2), a.words.len);
    try std.testing.expect(parseArgs(&.{"--socket"}).bad != null);
    try std.testing.expect(parseArgs(&.{"--bogus"}).bad != null);
    try std.testing.expectEqualStrings("-5", parseArgs(&.{"-5"}).words[0]);
}

test "usage errors need no shell" {
    var ob: [4096]u8 = undefined;
    var eb: [4096]u8 = undefined;
    var o: std.Io.Writer = .fixed(&ob);
    var e: std.Io.Writer = .fixed(&eb);
    const code = try runTo(&o, &e, "calicoctl", "/nonexistent", parseArgs(&.{ "net", "wfi" }));
    try std.testing.expectEqual(reply.exit_usage, code);
    try std.testing.expect(std.mem.indexOf(u8, e.buffered(), "Did you mean \"wifi\"?") != null);
    e = .fixed(&eb);
    const c2 = try runTo(&o, &e, "calicoctl", "/nonexistent", parseArgs(&.{"brightnes"}));
    try std.testing.expectEqual(reply.exit_usage, c2);
    try std.testing.expect(std.mem.indexOf(u8, e.buffered(), "\"brightness\"") != null);
    e = .fixed(&eb);
    const c3 = try runTo(&o, &e, "calicoctl", "/nonexistent", parseArgs(&.{"state"}));
    try std.testing.expectEqual(reply.exit_error, c3);
    try std.testing.expect(std.mem.startsWith(u8, e.buffered(), "error: no running shell"));
    o = .fixed(&ob);
    const c4 = try runTo(&o, &e, "calicoctl", "/x", parseArgs(&.{ "help", "bar" }));
    try std.testing.expectEqual(reply.exit_ok, c4);
    try std.testing.expect(std.mem.indexOf(u8, o.buffered(), "position") != null);
    o = .fixed(&ob);
    const c5 = try runTo(&o, &e, "calicoctl", "/x", parseArgs(&.{"--version"}));
    try std.testing.expectEqual(reply.exit_ok, c5);
    try std.testing.expect(std.mem.startsWith(u8, o.buffered(), "calicoctl 0.1.0"));
    try std.testing.expect(parseArgs(&.{"-V"}).version);
    try std.testing.expect(parseArgs(&.{"-v"}).version);
}
