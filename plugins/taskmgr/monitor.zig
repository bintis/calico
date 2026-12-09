// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The data source of the task manager window. One module owns every read of
//! /proc, /sys and the user database: system CPU (total and per core), memory
//! and swap, the primary GPU, network and disk rates, the root volume, and
//! the full process table with per-process CPU, memory, disk and GPU use.
//! The view asks for the last Sample; it never opens a file itself.
const std = @import("std");
const shell = @import("shell");
const linux = std.os.linux;
const c = @import("c");
const files = shell.files;
const stats = shell.stats;
const sysmon = shell.sysmon;

pub const max_procs = 1024;
pub const ticks_per_sec: u64 = 100;

pub const ProcState = enum(u8) {
    running,
    sleeping,
    disk_sleep,
    stopped,
    zombie,
    idle,
    dead,
    other,

    pub fn of(ch: u8) ProcState {
        return switch (ch) {
            'R' => .running,
            'S' => .sleeping,
            'D' => .disk_sleep,
            'T', 't' => .stopped,
            'Z' => .zombie,
            'I' => .idle,
            'X', 'x' => .dead,
            else => .other,
        };
    }

    /// True for a process that can react to SIGTERM in a useful way.
    pub fn endable(s: ProcState) bool {
        return s != .zombie and s != .dead;
    }
};

pub const Proc = struct {
    pid: u32 = 0,
    ppid: u32 = 0,
    uid: u32 = 0,
    state: ProcState = .other,
    name: [32]u8 = @splat(0),
    name_len: u8 = 0,
    cpu_pct: f32 = 0,
    ticks: u64 = 0,
    mem_kib: u64 = 0,
    vmem_bytes: u64 = 0,
    threads: u16 = 0,
    nice: i8 = 0,
    start_epoch: u64 = 0,
    io_total_bytes: u64 = 0,
    io_read_bytes: u64 = 0,
    io_write_bytes: u64 = 0,
    disk_bps: u64 = 0,
    gpu_pct: f32 = 0,
    vram_kib: u64 = 0,

    pub fn nameSlice(p: *const Proc) []const u8 {
        return p.name[0..p.name_len];
    }
};

/// The full /proc/<pid>/stat record: state, parent, ticks, memory, threads,
/// priority and start time in one parse (extends stats.parseProcStat).
pub const ProcStat = struct {
    name: []const u8 = "",
    state: u8 = '?',
    ppid: u32 = 0,
    utime: u64 = 0,
    stime: u64 = 0,
    nice: i8 = 0,
    threads: u16 = 0,
    start_ticks: u64 = 0,
    vsize: u64 = 0,
    rss_pages: i64 = 0,

    pub fn ticks(ps: ProcStat) u64 {
        return ps.utime +| ps.stime;
    }
};

pub fn parseProcStatFull(text: []const u8) ?ProcStat {
    const lp = std.mem.indexOfScalar(u8, text, '(') orelse return null;
    const rp = std.mem.lastIndexOfScalar(u8, text, ')') orelse return null;
    if (rp <= lp + 1 or rp + 2 >= text.len) return null;
    var ps: ProcStat = .{ .name = text[lp + 1 .. rp] };
    var it = std.mem.tokenizeScalar(u8, text[rp + 1 ..], ' ');
    var idx: usize = 0;
    while (it.next()) |tok| : (idx += 1) {
        switch (idx) {
            0 => ps.state = if (tok.len > 0) tok[0] else '?',
            1 => ps.ppid = std.fmt.parseInt(u32, tok, 10) catch 0,
            11 => ps.utime = std.fmt.parseInt(u64, tok, 10) catch 0,
            12 => ps.stime = std.fmt.parseInt(u64, tok, 10) catch 0,
            16 => ps.nice = std.fmt.parseInt(i8, tok, 10) catch 0,
            17 => ps.threads = std.fmt.parseInt(u16, tok, 10) catch 0,
            19 => ps.start_ticks = std.fmt.parseInt(u64, tok, 10) catch 0,
            20 => ps.vsize = std.fmt.parseInt(u64, tok, 10) catch 0,
            21 => {
                ps.rss_pages = std.fmt.parseInt(i64, tok, 10) catch 0;
                return ps;
            },
            else => {},
        }
    }
    return null;
}

/// The uid of the owner of /proc/<pid> (one stat syscall, no file parse).
fn procUid(pid: u32) u32 {
    var pbuf: [48]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}", .{pid}, 0) catch return 0;
    var st: linux.Statx = undefined;
    const mask: linux.STATX = .{ .UID = true };
    if (linux.errno(linux.statx(linux.AT.FDCWD, path.ptr, 0, mask, &st)) != .SUCCESS) return 0;
    return st.uid;
}

/// read_bytes and write_bytes of /proc/<pid>/io separately.
pub const ProcIo = struct { read: u64 = 0, write: u64 = 0 };

pub fn parseProcIoFull(text: []const u8) ProcIo {
    var out: ProcIo = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "read_bytes:")) {
            out.read = stats.number(line["read_bytes:".len..]) orelse 0;
        } else if (std.mem.startsWith(u8, line, "write_bytes:")) {
            out.write = stats.number(line["write_bytes:".len..]) orelse 0;
        }
    }
    return out;
}

/// The names of user ids from /etc/passwd, read once.
pub const UserNames = struct {
    pub const Entry = struct {
        uid: u32,
        name: [32]u8,
        name_len: u8,
    };
    entries: [64]Entry = undefined,
    n: usize = 0,

    pub fn load(u: *UserNames) void {
        u.n = 0;
        var buf: [8192]u8 = undefined;
        const text = files.readStack("/etc/passwd", &buf) orelse return;
        u.parse(text);
    }

    pub fn parse(u: *UserNames, text: []const u8) void {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (u.n >= u.entries.len) break;
            var fields = std.mem.splitScalar(u8, line, ':');
            const login = fields.next() orelse continue;
            _ = fields.next();
            const uid = std.fmt.parseInt(u32, fields.next() orelse continue, 10) catch continue;
            if (login.len == 0) continue;
            const len: u8 = @intCast(@min(login.len, 32));
            var e: Entry = .{ .uid = uid, .name = @splat(0), .name_len = len };
            for (0..len) |i| e.name[i] = login[i];
            u.entries[u.n] = e;
            u.n += 1;
        }
    }

    /// The name of uid, or "" when /etc/passwd has no entry for it.
    pub fn name(u: *const UserNames, uid: u32) []const u8 {
        for (u.entries[0..u.n]) |*e| {
            if (e.uid == uid) return e.name[0..e.name_len];
        }
        return "";
    }
};

const PidKey = struct {
    pid: u32,
    start_ticks: u64,
};

/// Previous counters of one pid, keyed by pid and start time so a reused pid
/// is not read as a delta of its predecessor.
const Prev = struct {
    key: PidKey = .{ .pid = 0, .start_ticks = 0 },
    ticks: u64 = 0,
    io_bytes: u64 = 0,
    gfx_ns: u64 = 0,
};

pub const GpuInfo = struct {
    card: [16]u8 = @splat(0),
    card_len: u8 = 0,
    label: [64]u8 = @splat(0),
    label_len: u8 = 0,
    busy: ?f32 = null,
    vram_pct: ?f32 = null,
    vram_used: u64 = 0,
    vram_total: u64 = 0,
    temp: ?f32 = null,
    power_w: ?f32 = null,

    pub fn cardName(g: *const GpuInfo) []const u8 {
        return g.card[0..g.card_len];
    }
    pub fn labelSlice(g: *const GpuInfo) []const u8 {
        return g.label[0..g.label_len];
    }
    pub fn present(g: *const GpuInfo) bool {
        return g.busy != null or g.vram_pct != null or g.temp != null;
    }
};

/// One full observation of the machine. The view renders this struct.
pub const Sample = struct {
    cpu_pct: f32 = 0,
    core_pct: [stats.max_cores]f32 = @splat(0),
    core_n: u8 = 0,
    mem: stats.Memory = .{},
    cpu_temp: ?f32 = null,
    cpu_mhz: ?f32 = null,
    cpu_model: [64]u8 = @splat(0),
    cpu_model_len: u8 = 0,
    load_avg: [48]u8 = @splat(0),
    load_avg_len: u8 = 0,
    net_rx_bps: u64 = 0,
    net_tx_bps: u64 = 0,
    disk_read_bps: u64 = 0,
    disk_write_bps: u64 = 0,
    root: ?stats.MountStat = null,
    gpu: GpuInfo = .{},
    boot_epoch: u64 = 0,
    procs: [max_procs]Proc = @splat(.{}),
    proc_n: usize = 0,
    proc_total: usize = 0,
    thread_total: u64 = 0,
    overflow: bool = false,
    at_ns: u64 = 0,

    pub fn cpuModelSlice(s: *const Sample) []const u8 {
        return s.cpu_model[0..s.cpu_model_len];
    }
    pub fn loadAvgSlice(s: *const Sample) []const u8 {
        return s.load_avg[0..s.load_avg_len];
    }
};

pub const Monitor = struct {
    users: UserNames = .{},
    cpu_prev: ?stats.Cpu = null,
    cores_prev: ?stats.CoreCpu = null,
    net_prev: ?stats.NetTotals = null,
    disk_prev: ?stats.DiskTotals = null,
    prev: [max_procs]Prev = @splat(.{}),
    prev_n: usize = 0,
    prev_total_cpu: u64 = 0,
    prev_total_scan: u64 = 0,
    prev_ns: u64 = 0,
    tick: u32 = 0,
    boot_epoch: u64 = 0,
    gpu_card: [16]u8 = @splat(0),
    gpu_card_len: u8 = 0,
    gpu_label: [64]u8 = @splat(0),
    gpu_label_len: u8 = 0,
    cpu_temp_path: [96]u8 = @splat(0),
    cpu_temp_len: u8 = 0,

    pub fn init(m: *Monitor) void {
        m.users.load();
        m.boot_epoch = readBootEpoch();
        m.discoverGpu();
        m.cpu_temp_len = sysmon.findCpuTempPath(&m.cpu_temp_path);
    }

    fn discoverGpu(m: *Monitor) void {
        const devices = shell.devices;
        var gpus: [8]devices.Gpu = undefined;
        const n = sysmon.discoverGpus(&gpus);
        var best: ?*const devices.Gpu = null;
        for (gpus[0..n]) |*g| {
            const drv = g.driver[0..g.driver_len];
            if (!stats.isSupportedGpuDriver(drv)) continue;
            if (best == null or std.mem.eql(u8, drv, "amdgpu") or
                std.mem.eql(u8, drv, "nvidia") or std.mem.eql(u8, drv, "xe"))
            {
                best = g;
                if (!std.mem.eql(u8, drv, "i915") and !std.mem.eql(u8, drv, "nouveau")) break;
            }
        }
        if (best) |g| {
            const nm = g.name();
            const s = std.fmt.bufPrint(&m.gpu_card, "{s}", .{nm}) catch "";
            m.gpu_card_len = @intCast(s.len);
            var scratch: [64]u8 = undefined;
            const ls = std.fmt.bufPrint(&m.gpu_label, "{s}", .{g.label(&scratch)}) catch "";
            m.gpu_label_len = @intCast(ls.len);
        }
    }

    /// Take one full sample. `want_gpu_procs` scans /proc/<pid>/fd of every
    /// process for DRM usage (costly; the app does it on alternating ticks).
    pub fn sample(m: *Monitor, out: *Sample, now_ns: u64, want_gpu_procs: bool) void {
        out.* = .{ .at_ns = now_ns, .boot_epoch = m.boot_epoch };
        var stat_buf: [4096]u8 = undefined;
        const stat_text = files.readStack("/proc/stat", &stat_buf) orelse "";
        var mem_buf: [4096]u8 = undefined;
        const mem_text = files.readStack("/proc/meminfo", &mem_buf) orelse "";

        if (stats.Cpu.parse(stat_text)) |now_cpu| {
            if (m.cpu_prev) |prev| out.cpu_pct = stats.Cpu.percent(prev, now_cpu);
            m.cpu_prev = now_cpu;
            m.prev_total_cpu = now_cpu.total;
        }
        const cores_now = stats.CoreCpu.parse(stat_text);
        if (m.cores_prev) |prev| {
            var buf: [stats.max_cores]f32 = undefined;
            const got = stats.CoreCpu.percents(prev, cores_now, &buf);
            out.core_n = @intCast(got.len);
            for (got, 0..) |v, i| out.core_pct[i] = v;
        }
        m.cores_prev = cores_now;
        if (stats.Memory.parse(mem_text)) |mem| out.mem = mem;

        if (m.cpu_temp_len > 0) {
            var pb: [100]u8 = undefined;
            var tb: [64]u8 = undefined;
            const path_text = m.cpu_temp_path[0..m.cpu_temp_len];
            if (std.fmt.bufPrintSentinel(&pb, "{s}", .{path_text}, 0)) |p| {
                if (files.readStack(p, &tb)) |t| out.cpu_temp = stats.cpuTemperature(t);
            } else |_| {}
        }

        var ci_buf: [8192]u8 = undefined;
        if (files.readStack("/proc/cpuinfo", &ci_buf)) |ci| {
            out.cpu_mhz = stats.parseCpuMhz(ci);
            const ml = stats.parseCpuModel(ci, &out.cpu_model);
            out.cpu_model_len = @intCast(@min(ml.len, out.cpu_model.len));
        }
        var la_buf: [64]u8 = undefined;
        if (files.readStack("/proc/loadavg", &la_buf)) |la| {
            const s = stats.parseLoadAvg(la, &out.load_avg);
            out.load_avg_len = @intCast(@min(s.len, out.load_avg.len));
        }

        const dt_ns: u64 = if (m.prev_ns > 0 and now_ns > m.prev_ns) now_ns - m.prev_ns else 0;
        const dt_s: f64 = if (dt_ns > 0) @max(0.1, @as(f64, @floatFromInt(dt_ns)) / 1e9) else 0;
        var net_buf: [4096]u8 = undefined;
        if (files.readStack("/proc/net/dev", &net_buf)) |nt| {
            const cur = stats.NetTotals.parse(nt);
            if (m.net_prev) |prev| if (dt_s > 0) {
                const drx: f64 = @floatFromInt(cur.rx_bytes -| prev.rx_bytes);
                const dtx: f64 = @floatFromInt(cur.tx_bytes -| prev.tx_bytes);
                out.net_rx_bps = @intFromFloat(drx / dt_s);
                out.net_tx_bps = @intFromFloat(dtx / dt_s);
            };
            m.net_prev = cur;
        }
        var ds_buf: [8192]u8 = undefined;
        if (files.readStack("/proc/diskstats", &ds_buf)) |ds| {
            const cur = stats.DiskTotals.parse(ds);
            if (m.disk_prev) |prev| if (dt_s > 0) {
                const dr: f64 = @floatFromInt(cur.read_bytes -| prev.read_bytes);
                const dw: f64 = @floatFromInt(cur.write_bytes -| prev.write_bytes);
                out.disk_read_bps = @intFromFloat(dr / dt_s);
                out.disk_write_bps = @intFromFloat(dw / dt_s);
            };
            m.disk_prev = cur;
        }
        out.root = stats.statMount("/");

        if (m.gpu_card_len > 0) {
            const gs = sysmon.sampleCardGpu(m.gpuCardName());
            out.gpu.busy = gs.busy;
            out.gpu.vram_pct = gs.vram_pct;
            out.gpu.vram_used = gs.vram_used;
            out.gpu.vram_total = gs.vram_total;
            out.gpu.temp = gs.temp;
            out.gpu.power_w = gs.power_w;
            for (m.gpu_card[0..m.gpu_card_len], 0..) |ch, i| out.gpu.card[i] = ch;
            out.gpu.card_len = m.gpu_card_len;
            for (m.gpu_label[0..m.gpu_label_len], 0..) |ch, i| out.gpu.label[i] = ch;
            out.gpu.label_len = m.gpu_label_len;
        }

        m.scanProcs(out, now_ns, want_gpu_procs, dt_s, dt_ns);
        m.prev_ns = now_ns;
        m.tick += 1;
    }

    fn gpuCardName(m: *const Monitor) []const u8 {
        return m.gpu_card[0..m.gpu_card_len];
    }

    fn scanProcs(m: *Monitor, out: *Sample, now_ns: u64, want_gpu: bool,
        dt_s: f64, dt_ns: u64) void
    {
        const dir = c.opendir("/proc") orelse return;
        defer _ = c.closedir(dir);
        const page_kib: u64 = @max(1, std.heap.pageSize() / 1024);
        const total_ticks = m.prev_total_cpu;
        var dtotal: u64 = 0;
        // The total-CPU delta comes from the previous scan bookkeeping: use
        // the delta of the cpu aggregate stored in prev_total_scan.
        if (m.prev_total_scan > 0 and total_ticks > m.prev_total_scan) {
            dtotal = total_ticks - m.prev_total_scan;
        }
        defer m.prev_total_scan = total_ticks;

        var next_prev: [max_procs]Prev = @splat(.{});
        var next_n: usize = 0;
        var pbuf: [64]u8 = undefined;
        var sbuf: [512]u8 = undefined;
        var iobuf: [256]u8 = undefined;
        var cmdbuf: [192]u8 = undefined;

        while (c.readdir(dir)) |ent| {
            const ep: *const c.struct_dirent = @ptrCast(ent);
            const dname = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ep.d_name)), 0);
            if (dname.len == 0 or !std.ascii.isDigit(dname[0])) continue;
            const pid = std.fmt.parseInt(u32, dname, 10) catch continue;
            out.proc_total += 1;
            const path = std.fmt.bufPrintSentinel(
                &pbuf, "/proc/{d}/stat", .{pid}, 0,
            ) catch continue;
            const text = files.readStack(path, &sbuf) orelse continue;
            const ps = parseProcStatFull(text) orelse continue;

            const key: PidKey = .{ .pid = pid, .start_ticks = ps.start_ticks };
            var prev_opt: ?Prev = null;
            for (m.prev[0..m.prev_n]) |e| {
                if (e.key.pid == key.pid and e.key.start_ticks == key.start_ticks) {
                    prev_opt = e;
                    break;
                }
            }

            var io: ProcIo = .{};
            if (std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/io", .{pid}, 0)) |ip| {
                if (files.readStack(ip, &iobuf)) |iot| io = parseProcIoFull(iot);
            } else |_| {}
            const io_total = io.read +| io.write;
            const drm: stats.PidDrm = if (want_gpu) stats.samplePidDrm(pid) else blk: {
                // Between DRM scans: keep the rates from the key match.
                break :blk if (prev_opt) |pv| .{ .vram_kib = 0, .gfx_ns = pv.gfx_ns } else .{};
            };

            if (next_n < max_procs) {
                next_prev[next_n] = .{
                    .key = key,
                    .ticks = ps.ticks(),
                    .io_bytes = io_total,
                    .gfx_ns = drm.gfx_ns,
                };
                next_n += 1;
            }

            if (out.proc_n >= max_procs) {
                out.overflow = true;
                continue;
            }
            var p: Proc = .{
                .pid = pid,
                .ppid = ps.ppid,
                .state = ProcState.of(ps.state),
                .ticks = ps.ticks(),
                .mem_kib = @as(u64, @intCast(@max(0, ps.rss_pages))) *| page_kib,
                .vmem_bytes = ps.vsize,
                .threads = ps.threads,
                .nice = ps.nice,
                .io_total_bytes = io_total,
                .io_read_bytes = io.read,
                .io_write_bytes = io.write,
                .vram_kib = drm.vram_kib,
            };
            out.thread_total += ps.threads;
            if (m.boot_epoch > 0) p.start_epoch = m.boot_epoch + ps.start_ticks / ticks_per_sec;
            p.uid = procUid(pid);
            if (prev_opt) |pv| {
                if (dtotal > 0) {
                    const dt = ps.ticks() -| pv.ticks;
                    p.cpu_pct = std.math.clamp(
                        @as(f32, @floatFromInt(dt)) / @as(f32, @floatFromInt(dtotal)) * 100.0,
                        0, 400,
                    );
                }
                if (dt_s > 0) {
                    const dio = io_total -| pv.io_bytes;
                    p.disk_bps = @intFromFloat(@as(f64, @floatFromInt(dio)) / dt_s);
                }
                if (dt_ns > 0 and drm.gfx_ns > 0) {
                    const dg = drm.gfx_ns -| pv.gfx_ns;
                    p.gpu_pct = std.math.clamp(
                        @as(f32, @floatFromInt(dg)) / @as(f32, @floatFromInt(dt_ns)) * 100.0,
                        0, 100,
                    );
                }
            }
            var pname = stats.cleanProcName(ps.name);
            if (ps.name.len > 1 and ps.name[0] == '.') {
                if (std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/cmdline", .{pid}, 0)) |cp| {
                    if (files.readStack(cp, &cmdbuf)) |raw_cmd| {
                        const arg0 = std.mem.sliceTo(raw_cmd, 0);
                        const base = std.fs.path.basename(arg0);
                        if (base.len > 0) pname = stats.cleanProcName(base);
                    }
                } else |_| {}
            }
            const nlen = @min(pname.len, p.name.len);
            for (0..nlen) |k| p.name[k] = pname[k];
            p.name_len = @intCast(nlen);
            out.procs[out.proc_n] = p;
            out.proc_n += 1;
        }
        const n_copy = @min(next_n, max_procs);
        for (0..n_copy) |i| m.prev[i] = next_prev[i];
        m.prev_n = n_copy;
        _ = now_ns;
    }

    /// End the process (SIGTERM). The caller checks endable() first.
    pub fn endTask(pid: u32) bool {
        return linux.errno(linux.kill(@intCast(pid), linux.SIG.TERM)) == .SUCCESS;
    }

    /// Send SIGTERM to the process and every descendant in `procs` (children
    /// first, then the root). Returns the number of processes signalled.
    pub fn endTree(procs: []const Proc, root: u32) u16 {
        var sent: u16 = 0;
        var depth: usize = 0;
        signalTree(procs, root, root, &sent, &depth);
        return sent;
    }

    fn signalTree(procs: []const Proc, root: u32, pid: u32, sent: *u16, depth: *usize) void {
        depth.* += 1;
        defer depth.* -= 1;
        // A pid namespace can hold at most a shallow tree; 32 levels are
        // enough for any real desktop process tree.
        if (depth.* > 32) return;
        for (procs) |*p| {
            if (p.ppid == pid and p.pid != root and p.pid != 0) {
                signalTree(procs, root, p.pid, sent, depth);
            }
        }
        if (pid != root or depth.* == 1) {
            if (endTask(pid)) sent.* += 1;
        }
    }

    /// Set the nice value of a process (the priority of the context menu).
    /// Returns false when the kernel rejects it (not owner, or a lower nice
    /// value without CAP_SYS_NICE).
    pub fn setPriority(pid: u32, nice: i8) bool {
        const prio_process: usize = 0;
        const rc = linux.syscall3(
            .setpriority,
            prio_process,
            @intCast(pid),
            @as(usize, @bitCast(@as(i64, nice))),
        );
        return linux.errno(rc) == .SUCCESS;
    }

    /// The target of /proc/<pid>/exe (the binary path of the process).
    /// Returns "" for kernel threads and processes without permission.
    pub fn exePath(pid: u32, buf: []u8) []const u8 {
        var pb: [48]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&pb, "/proc/{d}/exe", .{pid}, 0) catch return "";
        const n = linux.readlink(path.ptr, buf.ptr, buf.len);
        if (linux.errno(n) != .SUCCESS) return "";
        return buf[0..n];
    }
};

pub fn readBootEpoch() u64 {
    var buf: [4096]u8 = undefined;
    const text = files.readStack("/proc/stat", &buf) orelse return 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "btime ")) continue;
        return stats.number(line["btime ".len..]) orelse 0;
    }
    return 0;
}

pub fn forEachDirEntry(
    dir_path: [:0]const u8,
    ctx: anytype,
    comptime visit: fn (@TypeOf(ctx), []const u8) bool,
) void {
    const dir = c.opendir(dir_path.ptr) orelse return;
    defer _ = c.closedir(dir);
    while (c.readdir(dir)) |ent| {
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
        if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) {
            if (!visit(ctx, name)) return;
        }
    }
}

test "parseProcStatFull reads state, parent, threads and memory" {
    const line =
        "42 (calico-shell) S 7 1 1 0 -1 0 0 0 0 0 120 30 0 0 20 -2 4 0 100 1000000 512 0\n";
    const ps = parseProcStatFull(line).?;
    try std.testing.expectEqualStrings("calico-shell", ps.name);
    try std.testing.expectEqual(@as(u8, 'S'), ps.state);
    try std.testing.expectEqual(@as(u32, 7), ps.ppid);
    try std.testing.expectEqual(@as(u64, 150), ps.ticks());
    try std.testing.expectEqual(@as(i8, -2), ps.nice);
    try std.testing.expectEqual(@as(u16, 4), ps.threads);
    try std.testing.expectEqual(@as(u64, 100), ps.start_ticks);
    try std.testing.expectEqual(@as(u64, 1000000), ps.vsize);
    try std.testing.expectEqual(@as(i64, 512), ps.rss_pages);
    try std.testing.expectEqual(ProcState.sleeping, ProcState.of(ps.state));
}

test "parseProcIoFull reads read and write separately" {
    const io = parseProcIoFull("rchar: 100\nread_bytes: 4096\nwrite_bytes: 8192\n");
    try std.testing.expectEqual(@as(u64, 4096), io.read);
    try std.testing.expectEqual(@as(u64, 8192), io.write);
}

test "UserNames parses /etc/passwd" {
    var u: UserNames = .{};
    u.parse("root:x:0:0:root:/root:/bin/sh\nbintis:x:1000:100::/home/bintis:/bin/bash\n");
    try std.testing.expectEqualStrings("root", u.name(0));
    try std.testing.expectEqualStrings("bintis", u.name(1000));
    try std.testing.expectEqualStrings("", u.name(999));
}

test "readBootEpoch finds btime" {
    const epoch = readBootEpoch();
    try std.testing.expect(epoch > 1_000_000_000);
}
