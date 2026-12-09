// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The sources of the smaller pages: XDG autostart entries (Startup apps),
//! services of systemd or runit (Services, read only), and the accumulated
//! resource use of process names since the window opened (App history).
const std = @import("std");
const shell = @import("shell");
const linux = std.os.linux;
const files = shell.files;
const monitor = @import("monitor.zig");

fn getenv(name: [:0]const u8) []const u8 {
    const v = std.c.getenv(name) orelse return "";
    return std.mem.span(v);
}

fn getenvOpt(name: [:0]const u8) ?[]const u8 {
    const v = std.c.getenv(name) orelse return null;
    return std.mem.span(v);
}

// ---- startup apps (XDG autostart) ---------------------------------------------

pub const max_startups = 64;

pub const StartupApp = struct {
    name: [48]u8 = @splat(0),
    name_len: u8 = 0,
    /// The autostart file id (the file name), used for the user override.
    id: [48]u8 = @splat(0),
    id_len: u8 = 0,
    publisher: [48]u8 = @splat(0),
    publisher_len: u8 = 0,
    exec: [96]u8 = @splat(0),
    exec_len: u8 = 0,
    enabled: bool = true,
    /// True when the entry comes from the user directory (~/.config/autostart).
    user_entry: bool = false,

    pub fn nameSlice(s: *const StartupApp) []const u8 {
        return s.name[0..s.name_len];
    }
    pub fn idSlice(s: *const StartupApp) []const u8 {
        return s.id[0..s.id_len];
    }
    pub fn publisherSlice(s: *const StartupApp) []const u8 {
        return s.publisher[0..s.publisher_len];
    }
    pub fn execSlice(s: *const StartupApp) []const u8 {
        return s.exec[0..s.exec_len];
    }
};

fn put(dst: []u8, len: *u8, src: []const u8) void {
    const n = @min(dst.len, src.len);
    for (0..n) |i| dst[i] = src[i];
    len.* = @intCast(n);
}

/// One [Desktop Entry] group of a .desktop file.
fn parseDesktopEntry(text: []const u8, app: *StartupApp) void {
    var in_entry = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0) continue;
        if (line[0] == '[') {
            in_entry = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (!in_entry) continue;
        if (std.mem.startsWith(u8, line, "Name=") and app.name_len == 0) {
            put(&app.name, &app.name_len, line["Name=".len..]);
        } else if (std.mem.startsWith(u8, line, "Exec=")) {
            var cmd = line["Exec=".len..];
            if (std.mem.indexOfScalar(u8, cmd, ' ')) |sp| {
                cmd = cmd[0..sp];
            }
            put(&app.exec, &app.exec_len, std.fs.path.basename(cmd));
        } else if (std.mem.startsWith(u8, line, "Hidden=")) {
            if (std.mem.eql(u8, line["Hidden=".len..], "true")) app.enabled = false;
        } else if (std.mem.startsWith(u8, line, "X-DBUS-ServiceName=")) {
            if (app.publisher_len == 0) {
                const v = line["X-DBUS-ServiceName=".len..];
                put(&app.publisher, &app.publisher_len, v);
            }
        }
    }
}

fn scanAutostartDir(dir_path: [:0]const u8, user: bool,
    out: *[max_startups]StartupApp, n: *usize) void
{
    const Ctx = struct {
        out: *[max_startups]StartupApp,
        n: *usize,
        user: bool,
        dir: [:0]const u8,
    };
    var ctx: Ctx = .{ .out = out, .n = n, .user = user, .dir = dir_path };
    monitor.forEachDirEntry(dir_path, &ctx, struct {
        fn visit(cx: *Ctx, name: []const u8) bool {
            if (!std.mem.endsWith(u8, name, ".desktop")) return true;
            // A user entry of the same id overrides the system entry (the
            // user directory is scanned first).
            for (cx.out[0..cx.n.*]) |*e| {
                if (std.mem.eql(u8, e.idSlice(), name)) return true;
            }
            if (cx.n.* >= max_startups) return false;
            var pb: [512]u8 = undefined;
            const path = std.fmt.bufPrintSentinel(
                &pb, "{s}/{s}", .{ cx.dir, name }, 0,
            ) catch return true;
            var buf: [4096]u8 = undefined;
            const text = files.readStack(path, &buf) orelse return true;
            var app: StartupApp = .{ .user_entry = cx.user };
            put(&app.id, &app.id_len, name);
            parseDesktopEntry(text, &app);
            if (app.name_len == 0) {
                put(&app.name, &app.name_len, std.fs.path.stem(name));
            }
            cx.out[cx.n.*] = app;
            cx.n.* += 1;
            return true;
        }
    }.visit);
}

/// Scan the user autostart directory first, then the system one, so a user
/// entry (or its Hidden=true disable override) wins the id.
pub fn scanStartupApps(out: *[max_startups]StartupApp) usize {
    var n: usize = 0;
    var pb: [512]u8 = undefined;
    const home = getenv("HOME");
    const cfg_home = getenv("XDG_CONFIG_HOME");
    if (cfg_home.len > 0) {
        if (std.fmt.bufPrintSentinel(&pb, "{s}/autostart", .{cfg_home}, 0)) |p| {
            scanAutostartDir(p, true, out, &n);
        } else |_| {}
    } else if (home.len > 0) {
        if (std.fmt.bufPrintSentinel(&pb, "{s}/.config/autostart", .{home}, 0)) |p| {
            scanAutostartDir(p, true, out, &n);
        } else |_| {}
    }
    // XDG_CONFIG_DIRS is a colon list of system config roots (NixOS puts the
    // desktop entries of system packages in /run/current-system/sw/etc/xdg).
    const dirs = getenv("XDG_CONFIG_DIRS");
    if (dirs.len > 0) {
        var it = std.mem.splitScalar(u8, dirs, ':');
        while (it.next()) |root| {
            if (root.len == 0) continue;
            if (std.fmt.bufPrintSentinel(&pb, "{s}/autostart", .{root}, 0)) |p| {
                scanAutostartDir(p, false, out, &n);
            } else |_| {}
        }
    } else {
        scanAutostartDir("/etc/xdg/autostart", false, out, &n);
    }
    return n;
}

/// Enable or disable one autostart entry. A system entry is overridden by a
/// user file of the same id with Hidden=true; enable removes that override.
/// Returns false when the write failed.
pub fn setStartupEnabled(app: *const StartupApp, enabled: bool) bool {
    const home = getenv("HOME");
    const cfg_home = getenvOpt("XDG_CONFIG_HOME");
    var base_buf: [256]u8 = undefined;
    const base = if (cfg_home) |ch|
        std.fmt.bufPrint(&base_buf, "{s}/autostart", .{ch}) catch return false
    else
        std.fmt.bufPrint(&base_buf, "{s}/.config/autostart", .{home}) catch return false;
    var pb: [512]u8 = undefined;
    const path = std.fmt.bufPrint(&pb, "{s}/{s}", .{ base, app.idSlice() }) catch return false;
    if (!enabled) {
        var fb: [1024]u8 = undefined;
        const body = std.fmt.bufPrint(
            &fb,
            "[Desktop Entry]\nType=Application\nName={s}\nHidden=true\n",
            .{app.nameSlice()},
        ) catch return false;
        _ = files.makePath(base);
        return files.writeAtomic(path, body);
    }
    if (app.user_entry) {
        var ob: [4096]u8 = undefined;
        var zb: [512]u8 = undefined;
        const zp = std.fmt.bufPrintSentinel(&zb, "{s}", .{path}, 0) catch return false;
        if (files.readStack(zp, &ob)) |old| {
            var fb: [4608]u8 = undefined;
            var out_len: usize = 0;
            var lines = std.mem.splitScalar(u8, old, '\n');
            var first = true;
            while (lines.next()) |line| {
                if (std.mem.startsWith(u8, line, "Hidden=")) continue;
                if (line.len == 0 and lines.index == null) break;
                if (!first and out_len < fb.len) {
                    fb[out_len] = '\n';
                    out_len += 1;
                }
                first = false;
                if (out_len + line.len > fb.len - 8) break;
                for (line, 0..) |ch, i| fb[out_len + i] = ch;
                out_len += line.len;
            }
            if (out_len < fb.len) {
                fb[out_len] = '\n';
                out_len += 1;
            }
            return files.writeAtomic(path, fb[0..out_len]);
        }
    }
    // A system entry with a user disable override: remove the override.
    var zb: [512]u8 = undefined;
    const zp = std.fmt.bufPrintSentinel(&zb, "{s}", .{path}, 0) catch return false;
    return linux.errno(linux.unlink(zp.ptr)) == .SUCCESS;
}

// ---- services (systemd or runit, read only) ------------------------------------

pub const max_services = 128;

pub const Service = struct {
    name: [64]u8 = @splat(0),
    name_len: u8 = 0,
    state: [24]u8 = @splat(0),
    state_len: u8 = 0,
    running: bool = false,
    /// True for a user service (the runit user supervision tree).
    user_scope: bool = false,

    pub fn nameSlice(s: *const Service) []const u8 {
        return s.name[0..s.name_len];
    }
    pub fn stateSlice(s: *const Service) []const u8 {
        return s.state[0..s.state_len];
    }
};

pub const ServiceKind = enum { none, systemd, runit };

fn pathExists(path: [:0]const u8) bool {
    var st: linux.Statx = undefined;
    const mask: linux.STATX = .{};
    return linux.errno(linux.statx(linux.AT.FDCWD, path.ptr, 0, mask, &st)) == .SUCCESS;
}

/// Scan one runit supervision directory. supervise/stat holds one word ("run"
/// or "down"); without read permission the state falls back to supervise/pid
/// ("run" or "unknown"). Names already in the list are skipped.
fn scanRunitDir(dir_path: [:0]const u8, user: bool, out: *[max_services]Service, n: *usize) void {
    const Ctx = struct {
        out: *[max_services]Service,
        n: *usize,
        dir: [:0]const u8,
        user: bool,
    };
    var ctx: Ctx = .{ .out = out, .n = n, .dir = dir_path, .user = user };
    monitor.forEachDirEntry(dir_path, &ctx, struct {
        fn visit(cx: *Ctx, name: []const u8) bool {
            if (cx.n.* >= max_services) return false;
            for (cx.out[0..cx.n.*]) |*e| {
                if (std.mem.eql(u8, e.nameSlice(), name)) return true;
            }
            var svc: Service = .{};
            put(&svc.name, &svc.name_len, name);
            svc.user_scope = cx.user;
            var pb: [256]u8 = undefined;
            const path = std.fmt.bufPrintSentinel(
                &pb,
                "{s}/{s}/supervise/stat",
                .{ cx.dir, name },
                0,
            ) catch return true;
            var sb: [64]u8 = undefined;
            if (files.readStack(path, &sb)) |raw| {
                const text = std.mem.trim(u8, raw, " \n\r\t");
                const word = if (std.mem.indexOfScalar(u8, text, ' ')) |sp| text[0..sp] else text;
                put(&svc.state, &svc.state_len, if (word.len > 0) word else "down");
                svc.running = std.mem.eql(u8, word, "run");
            } else {
                var pb2: [256]u8 = undefined;
                const pp = std.fmt.bufPrintSentinel(
                    &pb2,
                    "{s}/{s}/supervise/pid",
                    .{ cx.dir, name },
                    0,
                ) catch return true;
                var fb2: [16]u8 = undefined;
                svc.running = files.readStack(pp, &fb2) != null;
                put(&svc.state, &svc.state_len, if (svc.running) "run" else "unknown");
            }
            cx.out[cx.n.*] = svc;
            cx.n.* += 1;
            return true;
        }
    }.visit);
}

/// Parse `systemctl list-units --type=service --all --no-legend` output.
pub fn parseSystemctlUnits(text: []const u8, out: *[max_services]Service, n: *usize) void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (n.* >= max_services) break;
        var it = std.mem.tokenizeScalar(u8, line, ' ');
        const unit = it.next() orelse continue;
        if (!std.mem.endsWith(u8, unit, ".service")) continue;
        const load = it.next() orelse continue;
        const active = it.next() orelse continue;
        const sub = it.next() orelse continue;
        var svc: Service = .{};
        put(&svc.name, &svc.name_len, unit[0 .. unit.len - ".service".len]);
        put(&svc.state, &svc.state_len, sub);
        svc.running = std.mem.eql(u8, active, "active") and std.mem.eql(u8, sub, "running");
        if (std.mem.eql(u8, load, "not-found")) continue;
        out[n.*] = svc;
        n.* += 1;
    }
}

pub fn serviceManager() ServiceKind {
    var st: linux.Statx = undefined;
    const mask: linux.STATX = .{};
    const have_systemd = linux.errno(
        linux.statx(linux.AT.FDCWD, "/run/systemd/system", 0, mask, &st),
    ) == .SUCCESS;
    if (have_systemd and std.mem.eql(u8, procComm1(), "systemd"))
        return .systemd;
    // runit: the scanned supervision directory can be /service (the common
    // default), /etc/service or /run/runit/service.
    if (pathExists("/service") or pathExists("/etc/service") or pathExists("/run/runit/service"))
        return .runit;
    return .none;
}

/// The name of pid 1, used to tell a real systemd boot from a leftover
/// /run/systemd directory.
fn procComm1() []const u8 {
    var buf: [64]u8 = undefined;
    const text = files.readStack("/proc/1/comm", &buf) orelse return "";
    return std.mem.trim(u8, text, " \n\r\t");
}
/// Fill out from `systemctl list-units` output.
pub fn scanServicesSystemd(text: []const u8, out: *[max_services]Service) usize {
    var n: usize = 0;
    parseSystemctlUnits(text, out, &n);
    return n;
}

pub fn scanServicesRunit(out: *[max_services]Service) usize {
    var n: usize = 0;
    if (pathExists("/run/runit/service")) scanRunitDir("/run/runit/service", false, out, &n);
    if (pathExists("/service")) scanRunitDir("/service", false, out, &n);
    if (pathExists("/etc/service")) scanRunitDir("/etc/service", false, out, &n);
    var ub: [160]u8 = undefined;
    const rt = getenv("XDG_RUNTIME_DIR");
    if (rt.len > 0) {
        if (std.fmt.bufPrintSentinel(&ub, "{s}/calico/sv", .{rt}, 0)) |up| {
            if (pathExists(up)) scanRunitDir(up, true, out, &n);
        } else |_| {}
    }
    scanRunsvProcesses(out, n);
    return n;
}

/// The supervision directory of one service for the `sv` command: the user
/// tree below XDG_RUNTIME_DIR for a user service, or /service for a system
/// service. Writes the path into `buf` and returns it ("" when unknown).
pub fn runitSvcDir(user_scope: bool, buf: []u8) []const u8 {
    if (user_scope) {
        const rt = getenv("XDG_RUNTIME_DIR");
        if (rt.len > 0) {
            return std.fmt.bufPrint(buf, "{s}/calico/sv", .{rt}) catch "";
        }
        return "";
    }
    if (pathExists("/service")) return std.fmt.bufPrint(buf, "/service", .{}) catch "";
    if (pathExists("/run/runit/service"))
        return std.fmt.bufPrint(buf, "/run/runit/service", .{}) catch "";
    if (pathExists("/etc/service")) return std.fmt.bufPrint(buf, "/etc/service", .{}) catch "";
    return "";
}

/// Resolve the state of services whose supervise directory is not readable.
/// On runit a service in state "run" has a supervisor process
/// "runsv <name>". /proc is readable for every process, so the names of the
/// supervisors give the running services without root permission. A service
/// with a readable supervise directory keeps its precise state.
fn scanRunsvProcesses(out: *[max_services]Service, n: usize) void {
    const Ctx = struct {
        out: *[max_services]Service,
        n: usize,
    };
    var ctx: Ctx = .{ .out = out, .n = n };
    monitor.forEachDirEntry("/proc", &ctx, struct {
        fn visit(cx: *Ctx, entry: []const u8) bool {
            if (entry.len == 0 or entry[0] < '0' or entry[0] > '9') return true;
            var cb: [128]u8 = undefined;
            const cpath = std.fmt.bufPrintSentinel(&cb, "/proc/{s}/comm", .{entry}, 0) catch
                return true;
            var rb: [64]u8 = undefined;
            const comm = files.readStack(cpath, &rb) orelse return true;
            if (!std.mem.eql(u8, std.mem.trim(u8, comm, " \n\r\t"), "runsv")) return true;
            var kb: [128]u8 = undefined;
            const kpath = std.fmt.bufPrintSentinel(&kb, "/proc/{s}/cmdline", .{entry}, 0) catch
                return true;
            var vb: [256]u8 = undefined;
            const raw = files.readStack(kpath, &vb) orelse return true;
            // The cmdline words end at a zero byte: runsv\0<name>\0.
            var words = std.mem.splitScalar(u8, raw, 0);
            _ = words.first();
            const name = words.next() orelse return true;
            if (name.len == 0) return true;
            for (cx.out[0..cx.n]) |*svc| {
                if (std.mem.eql(u8, svc.nameSlice(), name) and
                    std.mem.eql(u8, svc.stateSlice(), "unknown"))
                {
                    put(&svc.state, &svc.state_len, "run");
                    svc.running = true;
                }
            }
            return true;
        }
    }.visit);
}

// ---- app history ----------------------------------------------------------------

pub const max_history = 96;

pub const HistoryEntry = struct {
    name: [32]u8 = @splat(0),
    name_len: u8 = 0,
    cpu_ticks: u64 = 0,
    io_read_bytes: u64 = 0,
    io_write_bytes: u64 = 0,

    pub fn nameSlice(h: *const HistoryEntry) []const u8 {
        return h.name[0..h.name_len];
    }
    pub fn cpuSeconds(h: *const HistoryEntry) u64 {
        return h.cpu_ticks / monitor.ticks_per_sec;
    }
};

/// Accumulates CPU ticks and I/O bytes per process name since init.
pub const HistoryAccum = struct {
    entries: [max_history]HistoryEntry = @splat(.{}),
    n: usize = 0,
    prev_key: [monitor.max_procs]u64 = @splat(0),
    prev_ticks: [monitor.max_procs]u64 = @splat(0),
    prev_io_r: [monitor.max_procs]u64 = @splat(0),
    prev_io_w: [monitor.max_procs]u64 = @splat(0),
    prev_n: usize = 0,

    pub fn reset(h: *HistoryAccum) void {
        h.entries = @splat(.{});
        h.n = 0;
    }

    pub fn accumulate(h: *HistoryAccum, sample: *const monitor.Sample) void {
        for (sample.procs[0..sample.proc_n]) |*p| {
            const key = @as(u64, p.pid) << 32 | @as(u64, @truncate(p.start_epoch));
            var idx: ?usize = null;
            for (0..h.prev_n) |i| {
                if (h.prev_key[i] == key) {
                    idx = i;
                    break;
                }
            }
            var dt: u64 = 0;
            var dr: u64 = 0;
            var dw: u64 = 0;
            if (idx) |i| {
                dt = p.ticks -| h.prev_ticks[i];
                dr = p.io_read_bytes -| h.prev_io_r[i];
                dw = p.io_write_bytes -| h.prev_io_w[i];
                h.prev_ticks[i] = p.ticks;
                h.prev_io_r[i] = p.io_read_bytes;
                h.prev_io_w[i] = p.io_write_bytes;
            } else if (h.prev_n < monitor.max_procs) {
                h.prev_key[h.prev_n] = key;
                h.prev_ticks[h.prev_n] = p.ticks;
                h.prev_io_r[h.prev_n] = p.io_read_bytes;
                h.prev_io_w[h.prev_n] = p.io_write_bytes;
                h.prev_n += 1;
            }
            if (dt == 0 and dr == 0 and dw == 0) continue;
            h.add(p.nameSlice(), dt, dr, dw);
        }
    }

    fn add(h: *HistoryAccum, name: []const u8, dt: u64, dr: u64, dw: u64) void {
        for (h.entries[0..h.n]) |*e| {
            if (std.mem.eql(u8, e.nameSlice(), name)) {
                e.cpu_ticks +|= dt;
                e.io_read_bytes +|= dr;
                e.io_write_bytes +|= dw;
                return;
            }
        }
        if (h.n >= max_history) return;
        var e: HistoryEntry = .{ .cpu_ticks = dt, .io_read_bytes = dr, .io_write_bytes = dw };
        put(&e.name, &e.name_len, name);
        h.entries[h.n] = e;
        h.n += 1;
    }
};

test "parseDesktopEntry reads name, exec and hidden" {
    const text =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Calendar
        \\Exec=/usr/bin/gnome-calendar --gapplication-service
        \\Hidden=true
        \\
    ;
    var app: StartupApp = .{};
    parseDesktopEntry(text, &app);
    try std.testing.expectEqualStrings("Calendar", app.nameSlice());
    try std.testing.expectEqualStrings("gnome-calendar", app.execSlice());
    try std.testing.expect(!app.enabled);
}

test "parseSystemctlUnits reads unit states" {
    const text =
        \\  sshd.service   loaded active running OpenSSH server
        \\  cron.service   loaded active exited  Cron daemon
        \\  x.timer        loaded active waiting x
        \\
    ;
    var out: [max_services]Service = undefined;
    var n: usize = 0;
    parseSystemctlUnits(text, &out, &n);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("sshd", out[0].nameSlice());
    try std.testing.expect(out[0].running);
    try std.testing.expect(!out[1].running);
}

test "HistoryAccum adds deltas per name" {
    var h: HistoryAccum = .{};
    var s: monitor.Sample = .{};
    s.procs[0] = .{
        .pid = 5,
        .ticks = 100,
        .io_read_bytes = 10,
        .io_write_bytes = 20,
        .start_epoch = 7,
    };
    s.proc_n = 1;
    h.accumulate(&s);
    try std.testing.expectEqual(@as(usize, 0), h.n);
    s.procs[0].ticks = 150;
    s.procs[0].io_read_bytes = 40;
    h.accumulate(&s);
    try std.testing.expectEqual(@as(usize, 1), h.n);
    try std.testing.expectEqual(@as(u64, 50), h.entries[0].cpu_ticks);
    try std.testing.expectEqual(@as(u64, 30), h.entries[0].io_read_bytes);
    try std.testing.expectEqual(@as(u64, 0), h.entries[0].io_write_bytes);
}
