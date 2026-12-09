// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Child processes without blocking the loop: run a command and get its
//! standard output when it ends, or keep a command running and get each
//! output line (event streams such as "pactl subscribe"), or start a
//! detached program (applications). SIGCHLD is ignored in the shell, so the
//! kernel reaps every child. Children get default signal dispositions and
//! an empty signal mask (the shell blocks TERM, INT and HUP for its
//! signalfd).
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const loop_mod = @import("loop.zig");

extern var environ: [*:null]?[*:0]u8;

pub const Done = *const fn (context: *anyopaque, output: []const u8) void;

const output_limit = 1 << 20;
/// glibc POSIX_SPAWN_SETSID (a GNU extension; not visible without _GNU_SOURCE).
const spawn_setsid: c_short = 0x80;

pub const Job = struct {
    pool: *Pool = undefined,
    used: bool = false,
    fd: i32 = -1,
    pid: i32 = 0,
    lines: bool = false,
    context: *anyopaque = undefined,
    done: Done = undefined,
    output: std.ArrayList(u8) = .empty,
    read_pos: usize = 0,
    handler: loop_mod.Handler = undefined,

    /// Stop a line job (the child gets SIGTERM).
    pub fn stop(j: *Job) void {
        if (!j.used) return;
        if (j.pid > 0) _ = linux.kill(j.pid, linux.SIG.TERM);
        j.finish(false);
    }

    fn finish(j: *Job, report: bool) void {
        const p = j.pool;
        p.loop.remove(j.fd);
        _ = linux.close(j.fd);
        j.used = false;
        const tail = j.output.items[j.read_pos..];
        if (report and !j.lines) j.done(j.context, tail);
        if (report and j.lines and tail.len > 0) j.done(j.context, tail);
        j.output.clearRetainingCapacity();
        j.read_pos = 0;
        if (j.output.capacity > 64 << 10) j.output.clearAndFree(p.gpa);
    }
};

pub const Pool = struct {
    gpa: std.mem.Allocator,
    loop: *loop_mod.Loop,
    jobs: [24]Job = @splat(.{}),

    pub fn deinit(p: *Pool) void {
        for (&p.jobs) |*j| {
            j.stop();
            j.output.deinit(p.gpa);
        }
    }

    /// Run argv; done gets the whole standard output after the child closes it.
    pub fn run(p: *Pool, argv: []const []const u8, context: *anyopaque, done: Done) bool {
        return p.start(argv, context, done, false) != null;
    }

    /// Run argv and call done once per output line until the child ends.
    pub fn watch(p: *Pool, argv: []const []const u8, context: *anyopaque, done: Done) ?*Job {
        return p.start(argv, context, done, true);
    }

    fn start(p: *Pool, argv: []const []const u8, context: *anyopaque, done: Done, lines: bool) ?*Job {
        const job = for (&p.jobs) |*j| {
            if (!j.used) break j;
        } else return null;
        var fds: [2]i32 = undefined;
        if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return null;
        const pid = spawn(argv, fds[1], false, false) orelse {
            _ = linux.close(fds[0]);
            _ = linux.close(fds[1]);
            return null;
        };
        _ = linux.close(fds[1]);
        _ = c.fcntl(fds[0], c.F_SETFL, c.fcntl(fds[0], c.F_GETFL) | c.O_NONBLOCK);
        job.* = .{
            .pool = p,
            .used = true,
            .fd = fds[0],
            .pid = pid,
            .lines = lines,
            .context = context,
            .done = done,
            .output = job.output,
            .read_pos = 0,
            .handler = .{ .context = job, .ready = onReady },
        };
        job.output.clearRetainingCapacity();
        p.loop.add(fds[0], linux.EPOLL.IN, &job.handler) catch {
            _ = linux.close(fds[0]);
            job.used = false;
            return null;
        };
        return job;
    }
};

fn onReady(context: *anyopaque, _: u32) void {
    const j: *Job = @ptrCast(@alignCast(context));
    while (true) {
        if (j.output.items.len < output_limit) {
            const want = @min(@as(usize, 8192), output_limit - j.output.items.len);
            j.output.ensureUnusedCapacity(j.pool.gpa, want) catch break;
            const buf = j.output.unusedCapacitySlice();
            const cap = @min(buf.len, want);
            const rc = linux.read(j.fd, buf.ptr, cap);
            const e = linux.errno(rc);
            if (e == .AGAIN) break;
            if (e != .SUCCESS or rc == 0) {
                j.finish(true);
                return;
            }
            j.output.items.len += rc;
        } else {
            var discard: [4096]u8 = undefined;
            const rc = linux.read(j.fd, &discard, discard.len);
            const e = linux.errno(rc);
            if (e == .AGAIN) break;
            if (e != .SUCCESS or rc == 0) {
                j.finish(true);
                return;
            }
        }
        if (j.lines) {
            while (std.mem.indexOfScalarPos(u8, j.output.items, j.read_pos, '\n')) |nl| {
                const line = j.output.items[j.read_pos..nl];
                j.read_pos = nl + 1;
                j.done(j.context, line);
                if (!j.used) return;
            }
            if (j.read_pos == j.output.items.len) {
                j.output.clearRetainingCapacity();
                j.read_pos = 0;
            } else if (j.read_pos >= 16384) {
                const tail = j.output.items[j.read_pos..];
                for (tail, 0..) |byte, idx| j.output.items[idx] = byte;
                j.output.shrinkRetainingCapacity(tail.len);
                j.read_pos = 0;
            }
        }
    }
}

/// Run argv synchronously, capture up to max_bytes of stdout, and reap the
/// child process (safe both with and without SIGCHLD ignored).
pub fn runCapture(
    a: std.mem.Allocator,
    argv: []const []const u8,
    max_bytes: usize,
) ?[]u8 {
    var fds: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return null;
    defer _ = linux.close(fds[0]);
    const pid = spawn(argv, fds[1], false, true) orelse {
        _ = linux.close(fds[1]);
        return null;
    };
    _ = linux.close(fds[1]);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    while (true) {
        if (out.items.len >= max_bytes) {
            _ = linux.kill(pid, linux.SIG.TERM);
            reapChild(pid);
            out.deinit(a);
            return null;
        }
        const want = @min(@as(usize, 16384), max_bytes - out.items.len);
        out.ensureUnusedCapacity(a, want) catch {
            reapChild(pid);
            out.deinit(a);
            return null;
        };
        const buf = out.unusedCapacitySlice();
        const n = linux.read(fds[0], buf.ptr, @min(buf.len, want));
        const e = linux.errno(n);
        if (e == .INTR) continue;
        if (e != .SUCCESS or n == 0) break;
        out.items.len += n;
    }
    reapChild(pid);
    return out.items;
}

fn reapChild(pid: i32) void {
    var status: i32 = 0;
    while (true) {
        const rc = linux.wait4(pid, &status, 0, null);
        if (linux.errno(rc) != .INTR) break;
    }
}

/// Active locale language tag without encoding/modifier (e.g. "zh_CN").
pub fn language() []const u8 {
    var v = env("LC_ALL", "");
    if (v.len == 0) v = env("LC_MESSAGES", "");
    if (v.len == 0) v = env("LANG", "C");
    const end = std.mem.indexOfAny(u8, v, ".@") orelse v.len;
    return v[0..end];
}

/// Start a program detached from the shell (own session, no output pipe).
pub fn launch(argv: []const []const u8) bool {
    return spawn(argv, -1, true, false) != null;
}

/// Start "sh -c command" detached.
pub fn launchShell(command: []const u8) bool {
    return launch(&.{ "/bin/sh", "-c", command });
}

fn spawn(argv: []const []const u8, stdout_fd: i32, detach: bool, quiet_err: bool) ?i32 {
    var arena_state: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cargv = arena.allocSentinel(?[*:0]const u8, argv.len, null) catch return null;
    for (argv, 0..) |a, i| {
        const z = arena.allocSentinel(u8, a.len, 0) catch return null;
        var w = std.Io.Writer.fixed(z);
        w.writeAll(a) catch return null;
        cargv[i] = z.ptr;
    }
    var actions: c.posix_spawn_file_actions_t = undefined;
    var attr: c.posix_spawnattr_t = undefined;
    _ = c.posix_spawn_file_actions_init(&actions);
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    _ = c.posix_spawnattr_init(&attr);
    defer _ = c.posix_spawnattr_destroy(&attr);
    if (stdout_fd >= 0) {
        _ = c.posix_spawn_file_actions_adddup2(&actions, stdout_fd, 1);
    } else {
        _ = c.posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", c.O_WRONLY, 0);
    }
    if (quiet_err) {
        _ = c.posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", c.O_WRONLY, 0);
    }
    _ = c.posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", c.O_RDONLY, 0);
    var empty: c.sigset_t = undefined;
    _ = c.sigemptyset(&empty);
    _ = c.posix_spawnattr_setsigmask(&attr, &empty);
    var defaults: c.sigset_t = undefined;
    _ = c.sigemptyset(&defaults);
    for ([_]c_int{ c.SIGCHLD, c.SIGTERM, c.SIGINT, c.SIGHUP, c.SIGPIPE }) |sig| _ = c.sigaddset(&defaults, sig);
    _ = c.posix_spawnattr_setsigdefault(&attr, &defaults);
    var flags: c_short = c.POSIX_SPAWN_SETSIGMASK | c.POSIX_SPAWN_SETSIGDEF;
    if (detach) flags |= spawn_setsid;
    _ = c.posix_spawnattr_setflags(&attr, flags);
    var pid: c.pid_t = 0;
    const rc = c.posix_spawnp(&pid, cargv[0].?, &actions, &attr, @ptrCast(cargv.ptr), @ptrCast(environ));
    if (rc != 0) return null;
    return pid;
}

/// An environment variable, or the default when it is not set.
pub fn env(name: [*:0]const u8, default: []const u8) []const u8 {
    const p = c.getenv(name);
    if (p == null) return default;
    return std.mem.span(p);
}

const FileId = struct { dev_major: u32, dev_minor: u32, ino: u64 };

fn statOf(path: []const u8) ?FileId {
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= zbuf.len) return null;
    @memcpy(zbuf[0..path.len], path);
    zbuf[path.len] = 0;
    var st: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, zbuf[0..path.len :0].ptr, 0, linux.STATX.BASIC_STATS, &st);
    if (linux.errno(rc) != .SUCCESS) return null;
    return .{ .dev_major = st.dev_major, .dev_minor = st.dev_minor, .ino = st.ino };
}

fn sameFile(a: FileId, b: FileId) bool {
    return a.dev_major == b.dev_major and a.dev_minor == b.dev_minor and a.ino == b.ino;
}

/// The first PATH entry that is the same file as `target` (device + inode),
/// or null.
fn pathLookup(buf: *[std.fs.max_path_bytes]u8, name: []const u8, target: FileId) ?[]const u8 {
    const path_env = env("PATH", "");
    var it = std.mem.splitScalar(u8, path_env, ':');
    while (it.next()) |dir| {
        if (dir.len == 0) continue;
        const joined = std.fmt.bufPrint(buf, "{s}/{s}", .{ dir, name }) catch continue;
        const st = statOf(joined) orelse continue;
        if (sameFile(st, target)) return joined;
    }
    return null;
}

/// The command that starts the calico-shell program that runs now, for use in
/// generated configuration files. A Nix store path dies with garbage
/// collection, so a bare `calico-shell` wins whenever a PATH entry is the
/// same file as the running program: the shell then survives store cleanup
/// through the stable PATH location. The wrapper of the Nix package runs
/// `.calico-shell-wrapped`: the result is then the wrapper `calico-shell` in
/// the same directory. The default is the bare name "calico-shell".
pub fn selfExe(buf: *[std.fs.max_path_bytes]u8) []const u8 {
    const name = "calico-shell";
    const wrapped = "/.calico-shell-wrapped";
    var real: [std.fs.max_path_bytes]u8 = undefined;
    const rc = linux.readlink("/proc/self/exe", &real, real.len);
    if (linux.errno(rc) != .SUCCESS or rc == 0) return name;
    const p = real[0..rc];

    // Resolve the command path the same way as before: direct binary or the
    // Nix wrapper in the directory of the wrapped binary.
    var resolved: []const u8 = "";
    if (std.mem.endsWith(u8, p, "/" ++ name)) {
        resolved = p;
    } else if (std.mem.endsWith(u8, p, wrapped)) {
        const dir_len = p.len - wrapped.len;
        const tail = std.fmt.bufPrint(buf[dir_len..], "/" ++ name, .{}) catch return name;
        resolved = buf[0 .. dir_len + tail.len];
    } else {
        return name;
    }

    // Prefer the bare name when PATH reaches the same file: the generated
    // config then does not depend on a store path or an install location.
    const st = statOf(resolved) orelse return name;
    var lbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (pathLookup(&lbuf, name, st) != null) return name;
    if (!std.mem.eql(u8, resolved, p)) {
        // The wrapper path case wrote into buf already.
        return resolved;
    }
    if (resolved.len > buf.len) return name;
    @memcpy(buf[0..resolved.len], resolved);
    return buf[0..resolved.len];
}

/// Ignore SIGCHLD: the kernel reaps children at once.
pub fn reapAutomatically() void {
    var action: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.IGN }, .mask = linux.sigemptyset(), .flags = 0 };
    _ = linux.sigaction(linux.SIG.CHLD, &action, null);
}
