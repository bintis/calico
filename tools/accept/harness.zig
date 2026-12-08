// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Isolated headless Hyprland harness (3840x2160@240 scale 2 on renderD128).
const std = @import("std");
const linux = std.os.linux;
const ipc = @import("ipc.zig");

pub const host_pci = "0000:03:00.0";
pub const vm_pci = "0000:0f:00.0";
pub const render_node = "/dev/dri/renderD128";
pub const lock_pw = "calico-accept-pw";

pub const MemTotals = struct {
    pss_kib: u64 = 0,
    rss_kib: u64 = 0,
    procs: u32 = 0,
};

pub const CmdResult = struct {
    code: u8,
    text: []const u8,
};

pub const Session = struct {
    gpa: std.mem.Allocator,
    calico_bin: []const u8,
    out_dir: []const u8,
    run_dir: []const u8,
    tools_dir: []const u8,
    hypr_bin: []const u8,
    hyprctl_bin: []const u8,
    dbus_bin: []const u8,
    orig_path: []const u8,
    orig_user: []const u8,
    orig_ld: []const u8,
    home_dir: []const u8,
    cfg_dir: []const u8,
    cache_dir: []const u8,
    data_dir: []const u8,
    desktop_dir: []const u8,
    sock_path: []const u8,
    settings_sock: []const u8,
    dbus_addr: []const u8 = "",
    hypr_sig: []const u8 = "",
    pids: [16]linux.pid_t = @splat(0),
    pid_n: usize = 0,
    shell_pid: linux.pid_t = 0,

    pub fn init(
        gpa: std.mem.Allocator,
        calico_bin: []const u8,
        out_dir: []const u8,
        orig_path: []const u8,
        orig_user: []const u8,
        orig_ld: []const u8,
    ) !*Session {
        try checkGpuSafety();
        const s = try gpa.create(Session);
        errdefer gpa.destroy(s);

        var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
        const self_exe = ipc.readLinkBuf("/proc/self/exe", &exe_buf) orelse ".";
        const tdir = std.fs.path.dirname(self_exe) orelse ".";
        const pid = linux.getpid();
        const run_dir = try std.fmt.allocPrint(gpa, "/tmp/rsh-acc-{d}", .{pid});
        ipc.removeTree(gpa, run_dir);
        try ipc.makePath(run_dir);
        {
            var rz: [256]u8 = undefined;
            const rp = try std.fmt.bufPrintSentinel(&rz, "{s}", .{run_dir}, 0);
            _ = linux.chmod(rp.ptr, 0o700);
        }

        const hypr = findOnPath(gpa, orig_path, "Hyprland") orelse return error.MissingHyprland;
        const hctl = findOnPath(gpa, orig_path, "hyprctl") orelse return error.MissingHyprctl;
        const dbus = findOnPath(gpa, orig_path, "dbus-daemon") orelse return error.MissingDbus;

        s.* = .{
            .gpa = gpa,
            .calico_bin = try gpa.dupe(u8, calico_bin),
            .out_dir = try gpa.dupe(u8, out_dir),
            .run_dir = run_dir,
            .tools_dir = try gpa.dupe(u8, tdir),
            .hypr_bin = try gpa.dupe(u8, hypr),
            .hyprctl_bin = try gpa.dupe(u8, hctl),
            .dbus_bin = try gpa.dupe(u8, dbus),
            .orig_path = try gpa.dupe(u8, orig_path),
            .orig_user = try gpa.dupe(u8, orig_user),
            .orig_ld = try gpa.dupe(u8, orig_ld),
            .home_dir = try std.fmt.allocPrint(gpa, "{s}/home", .{out_dir}),
            .cfg_dir = try std.fmt.allocPrint(gpa, "{s}/config", .{out_dir}),
            .cache_dir = try std.fmt.allocPrint(gpa, "{s}/cache", .{out_dir}),
            .data_dir = try std.fmt.allocPrint(gpa, "{s}/data", .{out_dir}),
            .desktop_dir = try std.fmt.allocPrint(gpa, "{s}/desktop", .{out_dir}),
            .sock_path = try std.fmt.allocPrint(gpa, "{s}/calico-shell.sock", .{run_dir}),
            .settings_sock = try std.fmt.allocPrint(gpa, "calico-shell-settings:{s}", .{run_dir}),
        };
        errdefer s.deinit();

        ipc.removeTree(gpa, out_dir);
        for ([_][]const u8{
            s.out_dir, s.home_dir, s.cfg_dir, s.cache_dir, s.data_dir, s.desktop_dir,
        }) |d| try ipc.makePath(d);

        const udirs_p = try std.fmt.allocPrint(gpa, "{s}/user-dirs.dirs", .{s.cfg_dir});
        defer gpa.free(udirs_p);
        const udirs = try std.fmt.allocPrint(gpa, "XDG_DESKTOP_DIR=\"{s}\"\n", .{s.desktop_dir});
        defer gpa.free(udirs);
        try ipc.writeFile(udirs_p, udirs);

        const lua_p = try std.fmt.allocPrint(gpa, "{s}/hyprland.lua", .{s.out_dir});
        defer gpa.free(lua_p);
        try ipc.writeFile(lua_p, hypr_lua_cfg);

        try s.startDbus();
        try s.startHost();
        try s.startHyprland(lua_p);
        try s.startShell();
        return s;
    }

    pub fn deinit(s: *Session) void {
        var b: [128]u8 = undefined;
        _ = ipc.sendUnix(s.sock_path, "quit", &b) catch {};
        for (s.pids[0..s.pid_n]) |p| if (p > 0) {
            _ = linux.kill(p, linux.SIG.TERM);
        };
        ipc.sleepMs(250);
        for (s.pids[0..s.pid_n]) |p| if (p > 0) {
            _ = linux.kill(p, linux.SIG.KILL);
            var st: i32 = 0;
            _ = linux.waitpid(p, &st, 0);
        };
        ipc.removeTree(s.gpa, s.run_dir);
    }

    fn trackPid(s: *Session, pid: linux.pid_t) void {
        if (s.pid_n < s.pids.len) {
            s.pids[s.pid_n] = pid;
            s.pid_n += 1;
        }
    }

    fn buildEnv(
        s: *Session,
        a: std.mem.Allocator,
        extra: []const []const u8,
    ) ![*:null]const ?[*:0]const u8 {
        var list: std.ArrayList(?[*:0]const u8) = .empty;
        const base = [_][]const u8{
            try std.fmt.allocPrint(a, "HOME={s}", .{s.home_dir}),
            try std.fmt.allocPrint(a, "USER={s}", .{s.orig_user}),
            try std.fmt.allocPrint(a, "PATH={s}", .{s.orig_path}),
            "LANG=C.UTF-8",
            "TERM=dumb",
            try std.fmt.allocPrint(a, "XDG_RUNTIME_DIR={s}", .{s.run_dir}),
            try std.fmt.allocPrint(a, "XDG_CONFIG_HOME={s}", .{s.cfg_dir}),
            try std.fmt.allocPrint(a, "XDG_CACHE_HOME={s}", .{s.cache_dir}),
            try std.fmt.allocPrint(a, "XDG_DATA_HOME={s}", .{s.data_dir}),
            try std.fmt.allocPrint(a, "XDG_DESKTOP_DIR={s}", .{s.desktop_dir}),
            "XDG_DATA_DIRS=/run/opengl-driver/share:/run/current-system/sw/share",
        };
        for (base) |e| try list.append(a, try a.dupeSentinel(u8, e, 0));
        if (s.orig_ld.len > 0) {
            const ld = try std.fmt.allocPrint(a, "LD_LIBRARY_PATH={s}", .{s.orig_ld});
            try list.append(a, try a.dupeSentinel(u8, ld, 0));
        }
        if (s.dbus_addr.len > 0) {
            const d = try std.fmt.allocPrint(a, "DBUS_SESSION_BUS_ADDRESS={s}", .{s.dbus_addr});
            try list.append(a, try a.dupeSentinel(u8, d, 0));
        }
        if (s.hypr_sig.len > 0) {
            const h = try std.fmt.allocPrint(a, "HYPRLAND_INSTANCE_SIGNATURE={s}", .{s.hypr_sig});
            try list.append(a, try a.dupeSentinel(u8, h, 0));
        }
        for (extra) |e| try list.append(a, try a.dupeSentinel(u8, e, 0));
        try list.append(a, null);
        return @ptrCast(list.items.ptr);
    }

    pub fn spawnBg(
        s: *Session,
        argv: []const []const u8,
        extra_env: []const []const u8,
        log_path: ?[]const u8,
    ) !linux.pid_t {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const envp = try s.buildEnv(a, extra_env);
        var av: std.ArrayList(?[*:0]const u8) = .empty;
        for (argv) |arg| try av.append(a, try a.dupeSentinel(u8, arg, 0));
        try av.append(a, null);
        const exe = av.items[0].?;
        const log_z: ?[:0]const u8 = if (log_path) |lp|
            try a.dupeSentinel(u8, lp, 0)
        else
            null;

        const rc = linux.fork();
        if (linux.errno(rc) != .SUCCESS) return error.ForkFailed;
        const pid: linux.pid_t = @intCast(rc);
        if (pid == 0) {
            const null_fd = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
            if (linux.errno(null_fd) == .SUCCESS) {
                _ = linux.dup2(@intCast(null_fd), 0);
                if (log_z == null) {
                    _ = linux.dup2(@intCast(null_fd), 1);
                    _ = linux.dup2(@intCast(null_fd), 2);
                }
                if (null_fd > 2) _ = linux.close(@intCast(null_fd));
            }
            if (log_z) |lz| {
                const lfd = linux.open(lz.ptr, .{
                    .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true,
                }, 0o644);
                if (linux.errno(lfd) == .SUCCESS) {
                    _ = linux.dup2(@intCast(lfd), 1);
                    _ = linux.dup2(@intCast(lfd), 2);
                    if (lfd > 2) _ = linux.close(@intCast(lfd));
                }
            }
            _ = linux.execve(exe, @ptrCast(av.items.ptr), envp);
            linux.exit_group(127);
        }
        s.trackPid(pid);
        return pid;
    }

    pub fn runCmd(
        s: *Session,
        argv: []const []const u8,
        extra_env: []const []const u8,
        out: []u8,
    ) !CmdResult {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const envp = try s.buildEnv(a, extra_env);
        var av: std.ArrayList(?[*:0]const u8) = .empty;
        for (argv) |arg| try av.append(a, try a.dupeSentinel(u8, arg, 0));
        try av.append(a, null);
        var pipe_fds: [2]i32 = undefined;
        if (linux.errno(linux.pipe2(&pipe_fds, .{ .CLOEXEC = true })) != .SUCCESS)
            return error.PipeFailed;
        const rc = linux.fork();
        if (linux.errno(rc) != .SUCCESS) {
            _ = linux.close(pipe_fds[0]);
            _ = linux.close(pipe_fds[1]);
            return error.ForkFailed;
        }
        const pid: linux.pid_t = @intCast(rc);
        if (pid == 0) {
            _ = linux.close(pipe_fds[0]);
            _ = linux.dup2(pipe_fds[1], 1);
            _ = linux.dup2(pipe_fds[1], 2);
            _ = linux.close(pipe_fds[1]);
            _ = linux.execve(av.items[0].?, @ptrCast(av.items.ptr), envp);
            linux.exit_group(127);
        }
        _ = linux.close(pipe_fds[1]);
        var used: usize = 0;
        while (used < out.len) {
            const n = linux.read(pipe_fds[0], out[used..].ptr, out.len - used);
            if (linux.errno(n) != .SUCCESS or n == 0) break;
            used += n;
        }
        _ = linux.close(pipe_fds[0]);
        var st: i32 = 0;
        _ = linux.waitpid(pid, &st, 0);
        const su: u32 = @bitCast(st);
        const code: u8 = if ((su & 0x7f) == 0) @intCast((su >> 8) & 0xff) else 128;
        return .{ .code = code, .text = out[0..used] };
    }

    fn startDbus(s: *Session) !void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const envp = try s.buildEnv(a, &.{});
        var pfd: [2]i32 = undefined;
        if (linux.errno(linux.pipe2(&pfd, .{ .CLOEXEC = true })) != .SUCCESS)
            return error.PipeFailed;
        const av = [_]?[*:0]const u8{
            try a.dupeSentinel(u8, s.dbus_bin, 0), "--session", "--nofork",
            "--nopidfile",                         "--print-address=1", null,
        };
        const rc = linux.fork();
        if (linux.errno(rc) != .SUCCESS) return error.ForkFailed;
        const pid: linux.pid_t = @intCast(rc);
        if (pid == 0) {
            _ = linux.close(pfd[0]);
            _ = linux.dup2(pfd[1], 1);
            _ = linux.close(pfd[1]);
            _ = linux.execve(av[0].?, @ptrCast(&av), envp);
            linux.exit_group(127);
        }
        _ = linux.close(pfd[1]);
        s.trackPid(pid);
        var buf: [512]u8 = undefined;
        var used: usize = 0;
        while (used < buf.len) {
            const n = linux.read(pfd[0], buf[used..].ptr, buf.len - used);
            if (linux.errno(n) != .SUCCESS or n == 0) break;
            used += n;
            if (std.mem.indexOfScalar(u8, buf[0..used], '\n') != null) break;
        }
        _ = linux.close(pfd[0]);
        const line = std.mem.trim(u8, buf[0..used], " \r\n\t");
        if (line.len == 0) return error.DbusFailed;
        s.dbus_addr = try s.gpa.dupe(u8, line);
    }

    fn startHost(s: *Session) !void {
        const bin = try std.fmt.allocPrint(s.gpa, "{s}/calico-test-host", .{s.tools_dir});
        defer s.gpa.free(bin);
        const log = try std.fmt.allocPrint(s.gpa, "{s}/host.log", .{s.out_dir});
        defer s.gpa.free(log);
        _ = try s.spawnBg(&.{ bin, "wayland-host", render_node }, &.{}, log);
        const sock = try std.fmt.allocPrint(s.gpa, "{s}/wayland-host", .{s.run_dir});
        defer s.gpa.free(sock);
        var i: usize = 0;
        while (i < 50) : (i += 1) {
            if (ipc.pathExists(sock)) return;
            ipc.sleepMs(100);
        }
        return error.TestHostTimeout;
    }

    fn startHyprland(s: *Session, lua_path: []const u8) !void {
        const log = try std.fmt.allocPrint(s.gpa, "{s}/hyprland.log", .{s.out_dir});
        defer s.gpa.free(log);
        _ = try s.spawnBg(&.{ s.hypr_bin, "-c", lua_path }, &.{
            "WAYLAND_DISPLAY=wayland-host",
            "AQ_DRM_DEVICES=/dev/null",
            "LIBSEAT_BACKEND=noop",
        }, log);
        const wl1 = try std.fmt.allocPrint(s.gpa, "{s}/wayland-1", .{s.run_dir});
        defer s.gpa.free(wl1);
        var i: usize = 0;
        while (i < 100) : (i += 1) {
            if (ipc.pathExists(wl1)) {
                if (findHyprSig(s.gpa, s.run_dir)) |sig| {
                    s.hypr_sig = sig;
                    break;
                }
            }
            ipc.sleepMs(100);
        }
        if (s.hypr_sig.len == 0) return error.HyprlandTimeout;

        var buf: [4096]u8 = undefined;
        const c_args = [_][]const u8{
            s.hyprctl_bin, "output", "create", "headless", "HEADLESS-1",
        };
        _ = try s.runCmd(&c_args, &.{}, &buf);
        i = 0;
        while (i < 40) : (i += 1) {
            const res = try s.runCmd(&.{ s.hyprctl_bin, "monitors" }, &.{}, &buf);
            if (std.mem.indexOf(u8, res.text, "HEADLESS-1") != null) {
                ipc.sleepMs(250);
                return;
            }
            ipc.sleepMs(100);
        }
        return error.HeadlessOutputTimeout;
    }

    pub fn startShell(s: *Session) !void {
        const log = try std.fmt.allocPrint(s.gpa, "{s}/shell.log", .{s.out_dir});
        defer s.gpa.free(log);
        const tr = try std.fmt.allocPrint(s.gpa, "{s}/trace.txt", .{s.out_dir});
        defer s.gpa.free(tr);
        const pid = try s.spawnBg(&.{ s.calico_bin, "--trace", tr, "--lock-after", "0" }, &.{
            "WAYLAND_DISPLAY=wayland-1",
            "MESA_VK_DEVICE_SELECT=1002:7550",
            "CALICO_POWER_DRY_RUN=1",
            "CALICO_TEST_LOCK_PASSWORD=" ++ lock_pw,
            "CALICO_NO_FCITX_RESTART=1",
        }, log);
        s.shell_pid = pid;
        var buf: [8192]u8 = undefined;
        var i: usize = 0;
        while (i < 80) : (i += 1) {
            if (ipc.sendUnix(s.sock_path, "state", &buf)) |ans| {
                if (std.mem.indexOf(u8, ans, "bar 0") != null and
                    std.mem.indexOf(u8, ans, "canvas=true") != null)
                {
                    ipc.sleepMs(150);
                    return;
                }
            } else |_| {}
            ipc.sleepMs(100);
        }
        return error.ShellStartTimeout;
    }

    pub fn restartShell(s: *Session) !void {
        var b: [128]u8 = undefined;
        _ = ipc.sendUnix(s.sock_path, "quit", &b) catch {};
        if (s.shell_pid > 0) {
            var i: usize = 0;
            var exited = false;
            while (i < 30) : (i += 1) {
                var st: i32 = 0;
                const w = linux.waitpid(s.shell_pid, &st, linux.W.NOHANG);
                if (linux.errno(w) != .SUCCESS or w > 0) {
                    exited = true;
                    break;
                }
                ipc.sleepMs(50);
            }
            if (!exited) {
                _ = linux.kill(s.shell_pid, linux.SIG.KILL);
                var st: i32 = 0;
                _ = linux.waitpid(s.shell_pid, &st, 0);
            }
            for (s.pids[0..s.pid_n]) |*p| if (p.* == s.shell_pid) {
                p.* = 0;
            };
            s.shell_pid = 0;
        }
        try s.startShell();
    }

    pub fn shellIpc(s: *Session, cmd: []const u8, out: []u8) ![]const u8 {
        return ipc.sendUnix(s.sock_path, cmd, out);
    }

    pub fn settingsIpc(s: *Session, cmd: []const u8, out: []u8) ![]const u8 {
        return ipc.sendAbstract(s.settings_sock, cmd, out);
    }

    pub fn sumSuiteMemory(s: *Session) MemTotals {
        var tot: MemTotals = .{};
        var needle_b: [256]u8 = undefined;
        const needle = std.fmt.bufPrint(
            &needle_b, "XDG_RUNTIME_DIR={s}\x00", .{s.run_dir},
        ) catch return tot;
        const rc = linux.open("/proc", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
        if (linux.errno(rc) != .SUCCESS) return tot;
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        var dbuf: [4096]u8 align(@alignOf(ipc.Dirent64)) = undefined;
        while (true) {
            const n = linux.getdents64(fd, &dbuf, dbuf.len);
            if (linux.errno(n) != .SUCCESS or n == 0) break;
            var pos: usize = 0;
            while (pos < n) {
                const de: *const ipc.Dirent64 = @ptrCast(@alignCast(&dbuf[pos]));
                const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&de.name)), 0);
                pos += de.reclen;
                if (name.len == 0 or name[0] < '0' or name[0] > '9') continue;
                const pid = std.fmt.parseInt(linux.pid_t, name, 10) catch continue;
                if (pid == linux.getpid()) continue;
                var pb: [96]u8 = undefined;
                const ep = std.fmt.bufPrint(&pb, "/proc/{d}/environ", .{pid}) catch continue;
                const env = ipc.readFileAlloc(s.gpa, ep, 65536) orelse continue;
                defer s.gpa.free(env);
                if (std.mem.indexOf(u8, env, needle) == null) continue;
                const cp = std.fmt.bufPrint(&pb, "/proc/{d}/comm", .{pid}) catch continue;
                const comm_raw = ipc.readFileAlloc(s.gpa, cp, 128) orelse continue;
                defer s.gpa.free(comm_raw);
                const comm = std.mem.trim(u8, comm_raw, " \r\n\t");
                if (!isProductProc(comm)) continue;
                const sp = std.fmt.bufPrint(&pb, "/proc/{d}/smaps_rollup", .{pid}) catch continue;
                const sm = ipc.readFileAlloc(s.gpa, sp, 8192) orelse continue;
                defer s.gpa.free(sm);
                tot.pss_kib += ipc.parseProcKib(sm, "Pss:");
                tot.rss_kib += ipc.parseProcKib(sm, "Rss:");
                tot.procs += 1;
            }
        }
        return tot;
    }
};

fn isProductProc(comm: []const u8) bool {
    const eql = std.mem.eql;
    if (eql(u8, comm, "calico-shell") or eql(u8, comm, ".calico-shell-wrap")) return true;
    if (eql(u8, comm, "calico-center")) return true;
    return false;
}

pub fn checkGpuSafety() !void {
    var lbuf: [512]u8 = undefined;
    const target = ipc.readLinkBuf("/sys/class/drm/renderD128/device", &lbuf) orelse
        return error.NoRenderNode;
    if (!std.mem.eql(u8, std.fs.path.basename(target), host_pci))
        return error.WrongRenderNodePci;

    const rc = linux.open("/sys/class/drm", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return error.DrmDirFailed;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var dbuf: [4096]u8 align(@alignOf(ipc.Dirent64)) = undefined;
    while (true) {
        const n = linux.getdents64(fd, &dbuf, dbuf.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        var pos: usize = 0;
        while (pos < n) {
            const de: *const ipc.Dirent64 = @ptrCast(@alignCast(&dbuf[pos]));
            const nm = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&de.name)), 0);
            pos += de.reclen;
            const is_node = std.mem.startsWith(u8, nm, "renderD") or
                (std.mem.startsWith(u8, nm, "card") and nm.len > 4 and nm[4] >= '0' and
                    nm[4] <= '9' and std.mem.indexOfScalar(u8, nm, '-') == null);
            if (!is_node) continue;
            var pb: [256]u8 = undefined;
            const dp = std.fmt.bufPrint(&pb, "/sys/class/drm/{s}/device", .{nm}) catch continue;
            const resolved = ipc.readLinkBuf(dp, &lbuf) orelse continue;
            const pci = std.fs.path.basename(resolved);
            if (std.mem.eql(u8, pci, vm_pci)) return error.VfioGpuHasDrmNode;
            if (!std.mem.eql(u8, pci, host_pci)) return error.UnexpectedDrmNode;
        }
    }
}

fn findOnPath(a: std.mem.Allocator, path_env: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.tokenizeScalar(u8, path_env, ':');
    while (it.next()) |dir| {
        const cand = std.fmt.allocPrint(a, "{s}/{s}", .{ dir, name }) catch continue;
        if (ipc.pathExists(cand)) return cand;
        a.free(cand);
    }
    return null;
}

fn findHyprSig(a: std.mem.Allocator, run_dir: []const u8) ?[]const u8 {
    var pb: [256]u8 = undefined;
    const hdir = std.fmt.bufPrintSentinel(&pb, "{s}/hypr", .{run_dir}, 0) catch return null;
    const rc = linux.open(hdir.ptr, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var dbuf: [4096]u8 align(@alignOf(ipc.Dirent64)) = undefined;
    while (true) {
        const n = linux.getdents64(fd, &dbuf, dbuf.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        var pos: usize = 0;
        while (pos < n) {
            const de: *const ipc.Dirent64 = @ptrCast(@alignCast(&dbuf[pos]));
            const nm = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&de.name)), 0);
            pos += de.reclen;
            if (std.mem.eql(u8, nm, ".") or std.mem.eql(u8, nm, "..")) continue;
            var sb: [320]u8 = undefined;
            const sp = std.fmt.bufPrint(&sb, "{s}/hypr/{s}/.socket.sock", .{
                run_dir, nm,
            }) catch continue;
            if (ipc.pathExists(sp)) return a.dupe(u8, nm) catch null;
        }
    }
    return null;
}

const hypr_lua_cfg =
    \\hl.monitor({ output = "WAYLAND-1", disabled = true })
    \\hl.monitor({ output = "HEADLESS-1", mode = "3840x2160@240", position = "0x0", scale = 2 })
    \\hl.config({
    \\    decoration = { rounding = 0, shadow = { enabled = false }, blur = { enabled = false } },
    \\    animations = { enabled = false },
    \\    debug = { suppress_errors = true },
    \\    misc = {
    \\        disable_watchdog_warning = true,
    \\        allow_session_lock_restore = true,
    \\        force_default_wallpaper = 1,
    \\        disable_splash_rendering = true,
    \\        disable_hyprland_guiutils_check = true,
    \\    },
    \\    ecosystem = { no_update_news = true, no_donation_nag = true },
    \\})
    \\
;
