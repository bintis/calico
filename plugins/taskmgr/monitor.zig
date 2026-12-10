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
const windows = @import("windows.zig");
const bulk_mod = @import("bulk.zig");
const sysmon = shell.sysmon;

pub const max_procs = 1024;
pub const max_name = 48;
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
    name: [max_name]u8 = @splat(0),
    name_len: u8 = 0,
    /// A thread of the kernel: it has no memory and no program file.
    kernel: bool = false,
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

// ---- cpu detail: user and kernel time of the cpu lines ------------------------

/// The split of one cpu line of /proc/stat: the busy total (user,
/// kernel and the rest) plus the user (user + nice) and kernel (system) parts,
/// for the kernel-time overlay of the performance graph.
pub const CpuDetail = struct {
    busy: u64 = 0,
    total: u64 = 0,
    user: u64 = 0,
    system: u64 = 0,
};

pub fn parseCpuDetail(stat: []const u8) ?CpuDetail {
    var lines = std.mem.splitScalar(u8, stat, '\n');
    const line = lines.first();
    var fields = std.mem.tokenizeScalar(u8, line, ' ');
    const name = fields.next() orelse return null;
    if (!std.mem.eql(u8, name, "cpu")) return null;
    return parseDetailFields(&fields);
}

fn parseDetailFields(fields: *std.mem.TokenIterator(u8, .scalar)) ?CpuDetail {
    var out: CpuDetail = .{};
    var index: usize = 0;
    while (fields.next()) |field| : (index += 1) {
        if (index == 8) break;
        const value = std.fmt.parseInt(u64, field, 10) catch return null;
        out.total += value;
        if (index != 3 and index != 4) out.busy += value;
        if (index == 0 or index == 1) out.user += value;
        if (index == 2) out.system += value;
    }
    if (index < 4) return null;
    return out;
}

/// The lines of the logical processors ("cpu0", "cpu1", ...).
pub const CoreDetail = struct {
    cores: [stats.max_cores]CpuDetail = @splat(.{}),
    n: u8 = 0,

    pub fn parse(stat: []const u8) CoreDetail {
        var out: CoreDetail = .{};
        var lines = std.mem.splitScalar(u8, stat, '\n');
        while (lines.next()) |line| {
            if (out.n >= stats.max_cores) break;
            if (!std.mem.startsWith(u8, line, "cpu")) continue;
            if (line.len < 4 or !std.ascii.isDigit(line[3])) continue;
            var fields = std.mem.tokenizeScalar(u8, line, ' ');
            _ = fields.next();
            out.cores[out.n] = parseDetailFields(&fields) orelse continue;
            out.n += 1;
        }
        return out;
    }
};

/// The delta percents between two detail snapshots: the total busy time
/// and the kernel-only part of it, each 0..100.
pub fn cpuDetailPercents(before: CpuDetail, after: CpuDetail) struct { total: f32, system: f32 } {
    if (after.total <= before.total) return .{ .total = 0, .system = 0 };
    const dt: f32 = @floatFromInt(after.total - before.total);
    const busy: f32 = @floatFromInt(after.busy -| before.busy);
    const sys: f32 = @floatFromInt(after.system -| before.system);
    return .{
        .total = std.math.clamp(busy / dt * 100, 0, 100),
        .system = std.math.clamp(sys / dt * 100, 0, 100),
    };
}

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
/// is not read as a delta of its predecessor. The values that do not change
/// (owner, full name) stay here, so a later sample does not read them again.
const Prev = struct {
    key: PidKey = .{ .pid = 0, .start_ticks = 0 },
    ticks: u64 = 0,
    io: ProcIo = .{},
    io_denied: bool = false,
    uid: u32 = 0,
    comm: u64 = 0,
    name: [max_name]u8 = undefined,
    name_len: u8 = 0,
    /// The last DRM scan of the process: its time, counters and result.
    gfx_at: u64 = 0,
    gfx_ns: u64 = 0,
    vram_kib: u64 = 0,
    gpu_pct: f32 = 0,
};

/// Which processes the DRM scan reads. It opens every file of a process, so
/// most scans read only the processes that used the GPU before.
pub const GpuScan = enum { none, known, all };

/// The name of a process. The kernel cuts it at 15 bytes: the first word of
/// the command line has the full name when it starts with the same bytes.
pub fn fullName(comm: []const u8, arg0: []const u8) []const u8 {
    const base = std.fs.path.basename(arg0);
    const cutoff = comm.len >= 15 and std.mem.startsWith(u8, base, comm);
    const wrapped = comm.len > 1 and comm[0] == '.' and base.len > 0;
    return stats.cleanProcName(if (cutoff or wrapped) base else comm);
}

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
    /// The kernel-time part of cpu_pct (the system columns of /proc/stat),
    /// for the overlay of the performance graph.
    cpu_sys_pct: f32 = 0,
    core_pct: [stats.max_cores]f32 = @splat(0),
    /// The kernel-time part of core_pct.
    core_sys_pct: [stats.max_cores]f32 = @splat(0),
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
    /// Only procs[0..proc_n] has values.
    procs: [max_procs]Proc = undefined,
    proc_n: usize = 0,
    proc_total: usize = 0,
    has_procs: bool = false,
    /// The processes that own a window.
    wins: windows.List = .{},
    thread_total: u64 = 0,
    overflow: bool = false,
    at_ns: u64 = 0,
    /// The command line and executable of the process the view selected
    /// (the inspector), read here on the scan thread.
    sel_pid: u32 = 0,
    sel_cmdline: [512]u8 = @splat(0),
    sel_cmdline_len: u16 = 0,
    sel_exe: [256]u8 = @splat(0),
    sel_exe_len: u16 = 0,

    pub const bulk = [_][]const u8{"procs"};

    pub fn copyFrom(s: *Sample, in: *const Sample) void {
        bulk_mod.copyRest(Sample, s, in);
        bulk_mod.copy(Proc, s.procs[0..in.proc_n], in.procs[0..in.proc_n]);
    }

    pub fn cpuModelSlice(s: *const Sample) []const u8 {
        return s.cpu_model[0..s.cpu_model_len];
    }
    pub fn selCmdlineSlice(s: *const Sample) []const u8 {
        return s.sel_cmdline[0..s.sel_cmdline_len];
    }
    pub fn selExeSlice(s: *const Sample) []const u8 {
        return s.sel_exe[0..s.sel_exe_len];
    }
    pub fn loadAvgSlice(s: *const Sample) []const u8 {
        return s.load_avg[0..s.load_avg_len];
    }
};

pub const Monitor = struct {
    users: UserNames = .{},
    cpu_prev: ?stats.Cpu = null,
    cpu_detail_prev: ?CpuDetail = null,
    cores_prev: ?CoreDetail = null,
    net_prev: ?stats.NetTotals = null,
    disk_prev: ?stats.DiskTotals = null,
    /// Two lists in the order of the pids: the last scan and the new one.
    prev: [2][max_procs]Prev = undefined,
    prev_at: u1 = 0,
    prev_n: usize = 0,
    scan_ns: u64 = 0,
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

    pub const bulk = [_][]const u8{"prev"};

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

    /// Take one full sample.
    pub fn sample(m: *Monitor, out: *Sample, now_ns: u64, gpu: GpuScan) void {
        m.totals(out, now_ns);
        m.scanProcs(out, now_ns, gpu);
        out.has_procs = true;
        scanSelected(out);
    }

    /// Read the totals of the machine only. This is a few small files, so the
    /// graphs stay complete while nobody sees the window.
    pub fn totals(m: *Monitor, out: *Sample, now_ns: u64) void {
        // sel_pid is a request of the caller (the inspector), keep it.
        const sel_pid = out.sel_pid;
        bulk_mod.reset(Sample, out);
        out.at_ns = now_ns;
        out.boot_epoch = m.boot_epoch;
        out.sel_pid = sel_pid;
        var stat_buf: [4096]u8 = undefined;
        const stat_text = files.readStack("/proc/stat", &stat_buf) orelse "";
        var mem_buf: [4096]u8 = undefined;
        const mem_text = files.readStack("/proc/meminfo", &mem_buf) orelse "";

        if (stats.Cpu.parse(stat_text)) |now_cpu| {
            if (m.cpu_prev) |prev| out.cpu_pct = stats.Cpu.percent(prev, now_cpu);
            m.cpu_prev = now_cpu;
            m.prev_total_cpu = now_cpu.total;
        }
        if (parseCpuDetail(stat_text)) |detail| {
            if (m.cpu_detail_prev) |prev| {
                out.cpu_sys_pct = cpuDetailPercents(prev, detail).system;
            }
            m.cpu_detail_prev = detail;
        }
        const cores_now = CoreDetail.parse(stat_text);
        if (m.cores_prev) |prev| {
            out.core_n = @min(prev.n, cores_now.n);
            for (0..out.core_n) |i| {
                const v = cpuDetailPercents(prev.cores[i], cores_now.cores[i]);
                out.core_pct[i] = v.total;
                out.core_sys_pct[i] = v.system;
            }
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

        m.prev_ns = now_ns;
        m.tick += 1;
    }

    /// Read /proc/<pid>/cmdline and /proc/<pid>/exe of the process the view
    /// selected (the pid is in out.sel_pid, copied from the atomic request).
    /// The command line arrives NUL-separated; the display joins it with
    /// spaces.
    fn scanSelected(out: *Sample) void {
        if (out.sel_pid == 0) return;
        var alive = false;
        for (out.procs[0..out.proc_n]) |*p| {
            if (p.pid == out.sel_pid) {
                alive = true;
                break;
            }
        }
        if (!alive) return;
        var pbuf: [64]u8 = undefined;
        if (std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/cmdline", .{out.sel_pid}, 0)) |cp| {
            var cbuf: [512]u8 = undefined;
            if (files.readStack(cp, &cbuf)) |raw| {
                var n: usize = 0;
                for (raw, 0..) |ch, i| {
                    if (n >= out.sel_cmdline.len - 1) break;
                    // Join the NUL-separated argv with spaces, trim the end.
                    out.sel_cmdline[n] = if (ch == 0) ' ' else ch;
                    n += 1;
                    _ = i;
                }
                while (n > 0 and out.sel_cmdline[n - 1] == ' ') n -= 1;
                out.sel_cmdline_len = @intCast(n);
            }
        } else |_| {}
        if (std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/exe", .{out.sel_pid}, 0)) |ep| {
            var lbuf: [256]u8 = undefined;
            const rc = linux.readlink(ep, &lbuf, lbuf.len);
            if (linux.errno(rc) == .SUCCESS) {
                const n: usize = @intCast(rc);
                const m = @min(n, out.sel_exe.len);
                for (lbuf[0..m], 0..) |ch, i| out.sel_exe[i] = ch;
                out.sel_exe_len = @intCast(m);
            }
        } else |_| {}
    }

    fn gpuCardName(m: *const Monitor) []const u8 {
        return m.gpu_card[0..m.gpu_card_len];
    }

    /// Read every process. /proc lists the pids in order, so the last scan
    /// and this one advance together and no process needs a search.
    fn scanProcs(m: *Monitor, out: *Sample, now_ns: u64, gpu: GpuScan) void {
        const dir = c.opendir("/proc") orelse return;
        defer _ = c.closedir(dir);
        const page_kib: u64 = @max(1, std.heap.pageSize() / 1024);
        const dtotal = if (m.prev_total_scan > 0) m.prev_total_cpu -| m.prev_total_scan else 0;
        m.prev_total_scan = m.prev_total_cpu;
        const dt_ns = if (m.scan_ns > 0) now_ns -| m.scan_ns else 0;
        m.scan_ns = now_ns;
        const old = m.prev[m.prev_at][0..m.prev_n];
        const next = &m.prev[m.prev_at ^ 1];
        var next_n: usize = 0;
        var at: usize = 0;

        var pbuf: [64]u8 = undefined;
        var sbuf: [512]u8 = undefined;
        while (c.readdir(dir)) |ent| {
            const ep: *const c.struct_dirent = @ptrCast(ent);
            const dname = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ep.d_name)), 0);
            if (dname.len == 0 or !std.ascii.isDigit(dname[0])) continue;
            const pid = std.fmt.parseInt(u32, dname, 10) catch continue;
            out.proc_total += 1;
            const path = std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/stat", .{pid}, 0) catch
                continue;
            const text = files.readStack(path, &sbuf) orelse continue;
            const ps = parseProcStatFull(text) orelse continue;
            out.thread_total += ps.threads;
            if (next_n >= next.len or out.proc_n >= out.procs.len) {
                out.overflow = true;
                continue;
            }

            while (at < old.len and old[at].key.pid < pid) at += 1;
            const seen = at < old.len and old[at].key.pid == pid and
                old[at].key.start_ticks == ps.start_ticks;
            const rec = &next[next_n];
            next_n += 1;
            rec.* = if (seen) old[at] else .{
                .key = .{ .pid = pid, .start_ticks = ps.start_ticks },
            };
            const comm = std.hash.Wyhash.hash(0, ps.name);
            // A new process, or a process that started another program.
            if (!seen or rec.comm != comm) {
                rec.comm = comm;
                rec.uid = procUid(pid);
                rec.io_denied = false;
                readName(rec, ps.name);
            }

            var p: Proc = .{
                .pid = pid,
                .ppid = ps.ppid,
                .uid = rec.uid,
                .state = ProcState.of(ps.state),
                .ticks = ps.ticks(),
                .mem_kib = @as(u64, @intCast(@max(0, ps.rss_pages))) *| page_kib,
                .vmem_bytes = ps.vsize,
                .threads = ps.threads,
                .nice = ps.nice,
                .kernel = ps.vsize == 0 and (pid == 2 or ps.ppid == 2),
                .name = rec.name,
                .name_len = rec.name_len,
            };
            if (m.boot_epoch > 0) p.start_epoch = m.boot_epoch + ps.start_ticks / ticks_per_sec;
            if (seen and dtotal > 0) {
                const dt: f32 = @floatFromInt(p.ticks -| rec.ticks);
                p.cpu_pct = std.math.clamp(dt / @as(f32, @floatFromInt(dtotal)) * 100, 0, 100);
            }
            rec.ticks = p.ticks;

            if (!rec.io_denied and !p.kernel) readIo(rec, &p, seen, dt_ns);
            const want_gpu = switch (gpu) {
                .none => false,
                .known => rec.gfx_ns > 0 or rec.vram_kib > 0,
                .all => !p.kernel and !rec.io_denied,
            };
            if (want_gpu) readGpu(rec, now_ns);
            p.gpu_pct = rec.gpu_pct;
            p.vram_kib = rec.vram_kib;
            out.procs[out.proc_n] = p;
            out.proc_n += 1;
        }
        m.prev_at ^= 1;
        m.prev_n = next_n;
    }

    fn readName(rec: *Prev, comm: []const u8) void {
        var pbuf: [64]u8 = undefined;
        var cbuf: [256]u8 = undefined;
        var arg0: []const u8 = "";
        if (comm.len >= 15 or (comm.len > 0 and comm[0] == '.')) {
            if (std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/cmdline", .{rec.key.pid}, 0)) |path| {
                arg0 = std.mem.sliceTo(files.readStack(path, &cbuf) orelse "", 0);
            } else |_| {}
        }
        putText(&rec.name, &rec.name_len, fullName(comm, arg0));
    }

    /// The kernel shows the I/O counters only to the owner. A refused read is
    /// not tried again.
    fn readIo(rec: *Prev, p: *Proc, seen: bool, dt_ns: u64) void {
        var pbuf: [64]u8 = undefined;
        var buf: [256]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/io", .{p.pid}, 0) catch return;
        const text = files.readStack(path, &buf) orelse {
            rec.io_denied = true;
            return;
        };
        const io = parseProcIoFull(text);
        if (seen and dt_ns > 0) {
            const bytes = (io.read -| rec.io.read) +| (io.write -| rec.io.write);
            const secs = @as(f64, @floatFromInt(dt_ns)) / 1e9;
            p.disk_bps = @intFromFloat(@as(f64, @floatFromInt(bytes)) / @max(0.1, secs));
        }
        rec.io = io;
        p.io_read_bytes = io.read;
        p.io_write_bytes = io.write;
        p.io_total_bytes = io.read +| io.write;
    }

    fn readGpu(rec: *Prev, now_ns: u64) void {
        const drm = stats.samplePidDrm(rec.key.pid);
        rec.gpu_pct = 0;
        if (rec.gfx_at > 0 and now_ns > rec.gfx_at and rec.gfx_ns > 0) {
            const busy: f32 = @floatFromInt(drm.gfx_ns -| rec.gfx_ns);
            const dt: f32 = @floatFromInt(now_ns - rec.gfx_at);
            rec.gpu_pct = std.math.clamp(busy / dt * 100, 0, 100);
        }
        rec.gfx_at = now_ns;
        rec.gfx_ns = drm.gfx_ns;
        rec.vram_kib = drm.vram_kib;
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

// ---- connections: the TCP and UDP socket tables of /proc/net --------------------

pub const max_conns = 1024;

pub const ConnProto = enum(u8) { tcp4, tcp6, udp4, udp6 };

pub const TcpState = enum(u8) {
    established,
    listen,
    syn_sent,
    syn_recv,
    fin_wait,
    time_wait,
    close_wait,
    last_ack,
    closing,
    unconnected,
    other,

    pub fn ofHex(x: u8) TcpState {
        return switch (x) {
            1 => .established,
            2 => .syn_sent,
            3 => .syn_recv,
            4 => .fin_wait,
            6 => .time_wait,
            7 => .close_wait,
            8 => .close_wait,
            9 => .last_ack,
            10 => .listen,
            11 => .closing,
            else => .other,
        };
    }
};

pub const Conn = struct {
    proto: ConnProto = .tcp4,
    state: TcpState = .other,
    local: [48]u8 = @splat(0),
    local_len: u8 = 0,
    remote: [48]u8 = @splat(0),
    remote_len: u8 = 0,
    inode: u64 = 0,
    pid: u32 = 0,
    name: [32]u8 = @splat(0),
    name_len: u8 = 0,

    pub fn localSlice(cn: *const Conn) []const u8 {
        return cn.local[0..cn.local_len];
    }
    pub fn remoteSlice(cn: *const Conn) []const u8 {
        return cn.remote[0..cn.remote_len];
    }
    pub fn nameSlice(cn: *const Conn) []const u8 {
        return cn.name[0..cn.name_len];
    }
};

fn hexVal(ch: u8) u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => 0,
    };
}

fn hexByte(text: []const u8) u8 {
    if (text.len < 2) return 0;
    return hexVal(text[0]) * 16 + hexVal(text[1]);
}

/// The dotted-quad text of the little-endian hex word of /proc/net.
fn ipv4Text(hex: []const u8, buf: []u8) usize {
    if (hex.len < 8 or buf.len < 15) return 0;
    const b = [4]u8{
        hexByte(hex[6..8]),
        hexByte(hex[4..6]),
        hexByte(hex[2..4]),
        hexByte(hex[0..2]),
    };
    const s = std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}", .{ b[0], b[1], b[2], b[3] }) catch return 0;
    return s.len;
}

/// The compressed hex-group text of the little-endian hex of /proc/net/tcp6.
/// The full expansion keeps this simple and correct for every address.
fn ipv6Text(hex: []const u8, buf: []u8) usize {
    if (hex.len < 32 or buf.len < 39) return 0;
    // /proc/net/tcp6 stores the address as four little-endian u32 words.
    var w: [4]u32 = undefined;
    for (0..4) |wi| {
        var v: u32 = 0;
        const off = wi * 8;
        // Word bytes in memory order: least significant byte first.
        const b0 = hexByte(hex[off + 6 .. off + 8]);
        const b1 = hexByte(hex[off + 4 .. off + 6]);
        const b2 = hexByte(hex[off + 2 .. off + 4]);
        const b3 = hexByte(hex[off + 0 .. off + 2]);
        v = @as(u32, b3) | @as(u32, b2) << 8 | @as(u32, b1) << 16 | @as(u32, b0) << 24;
        w[wi] = v;
    }
    const s = std.fmt.bufPrint(buf, "{x}:{x}:{x}:{x}:{x}:{x}:{x}:{x}", .{
        (w[0] >> 16) & 0xffff, w[0] & 0xffff,
        (w[1] >> 16) & 0xffff, w[1] & 0xffff,
        (w[2] >> 16) & 0xffff, w[2] & 0xffff,
        (w[3] >> 16) & 0xffff, w[3] & 0xffff,
    }) catch return 0;
    return s.len;
}

/// Parse one socket table (/proc/net/tcp, tcp6, udp, udp6) into `out`. The
/// inode of every row is collected for the owner lookup of the process scan.
pub fn parseSocketTable(
    text: []const u8,
    proto: ConnProto,
    v6: bool,
    out: *[max_conns]Conn,
    n: *usize,
) void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    _ = lines.next(); // the header row
    var nb: [16]u8 = undefined;
    while (lines.next()) |raw| {
        if (n.* >= out.len) return;
        var it = std.mem.tokenizeAny(u8, raw, " \t");
        _ = it.next() orelse continue; // sl
        const local = it.next() orelse continue;
        const remote = it.next() orelse continue;
        const state_hex = it.next() orelse continue;
        // Fields 4..8 (tx/rx queue, timers, retr) are skipped; inode is 9th.
        var inode: u64 = 0;
        var idx: usize = 4;
        while (it.next()) |tok| : (idx += 1) {
            if (idx == 9) {
                inode = std.fmt.parseInt(u64, tok, 10) catch 0;
                break;
            }
        }
        if (inode == 0) continue;
        const col = std.mem.indexOfScalar(u8, local, ':') orelse continue;
        const rcol = std.mem.indexOfScalar(u8, remote, ':') orelse continue;
        var cn: Conn = .{ .proto = proto, .inode = inode };
        if (proto == .udp4 or proto == .udp6) {
            cn.state = .unconnected;
        } else {
            cn.state = TcpState.ofHex(hexByte(state_hex));
        }
        var ab: [48]u8 = undefined;
        const laddr_n = if (v6) ipv6Text(local[0..col], &ab) else ipv4Text(local[0..col], &ab);
        if (laddr_n == 0) continue;
        const lport = std.fmt.parseInt(u32, local[col + 1 ..], 16) catch continue;
        const ls = std.fmt.bufPrint(&nb, "{d}", .{lport}) catch continue;
        cn.local_len = @intCast(@min(laddr_n + 1 + ls.len, cn.local.len));
        for (ab[0..laddr_n], 0..) |ch, i| cn.local[i] = ch;
        cn.local[laddr_n] = ':';
        for (ls, 0..) |ch, i| {
            if (laddr_n + 1 + i < cn.local.len) cn.local[laddr_n + 1 + i] = ch;
        }
        const raddr_n = if (v6) ipv6Text(remote[0..rcol], &ab) else ipv4Text(remote[0..rcol], &ab);
        if (raddr_n > 0) {
            const rport = std.fmt.parseInt(u32, remote[rcol + 1 ..], 16) catch 0;
            const zero = std.mem.allEqual(u8, remote[0..rcol], '0');
            if (zero) {
                putText(&cn.remote, &cn.remote_len, "*");
            } else {
                cn.remote_len = @intCast(@min(raddr_n + 1 + nb.len, cn.remote.len));
                for (ab[0..raddr_n], 0..) |ch, i| cn.remote[i] = ch;
                cn.remote[raddr_n] = ':';
                const rs = std.fmt.bufPrint(&nb, "{d}", .{rport}) catch "";
                cn.remote_len = @intCast(@min(raddr_n + 1 + rs.len, cn.remote.len));
                for (rs, 0..) |ch, i| {
                    if (raddr_n + 1 + i < cn.remote.len) cn.remote[raddr_n + 1 + i] = ch;
                }
            }
        }
        out[n.*] = cn;
        n.* += 1;
    }
}

fn putText(dst: []u8, len: *u8, src: []const u8) void {
    const n = @min(dst.len, src.len);
    for (0..n) |i| dst[i] = src[i];
    len.* = @intCast(n);
}

/// Read the four socket tables into `out`. Returns the row count.
pub fn scanSocketTables(out: *[max_conns]Conn) usize {
    var n: usize = 0;
    const paths = [4][]const u8{
        "/proc/net/tcp", "/proc/net/tcp6", "/proc/net/udp", "/proc/net/udp6",
    };
    const protos = [4]ConnProto{ .tcp4, .tcp6, .udp4, .udp6 };
    var buf: [64 * 1024]u8 = undefined;
    for (paths, protos) |path, proto| {
        if (n >= out.len) break;
        var pbuf: [64]u8 = undefined;
        const zp = std.fmt.bufPrintSentinel(&pbuf, "{s}", .{path}, 0) catch continue;
        const text = files.readStack(zp, &buf) orelse continue;
        parseSocketTable(text, proto, proto == .tcp6 or proto == .udp6, out, &n);
    }
    return n;
}

/// Fill the pid and the process name of every connection row: scan the file
/// descriptors of /proc for symlinks "socket:[inode]". Unowned rows keep
/// pid 0 (foreign users need root to be inspected).
pub fn resolveConnOwners(conns: []Conn) void {
    const dir = c.opendir("/proc") orelse return;
    defer _ = c.closedir(dir);
    var pbuf: [64]u8 = undefined;
    var lb: [128]u8 = undefined;
    var procs_done: usize = 0;
    while (c.readdir(dir)) |ent| {
        if (procs_done >= 2048) break;
        const ep: *const c.struct_dirent = @ptrCast(ent);
        const dname = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ep.d_name)), 0);
        if (dname.len == 0 or !std.ascii.isDigit(dname[0])) continue;
        const pid = std.fmt.parseInt(u32, dname, 10) catch continue;
        procs_done += 1;
        scanPidFds(pid, conns, &pbuf, &lb);
    }
    // Fill the names of the owned rows.
    var sbuf: [512]u8 = undefined;
    for (conns) |*cn| {
        if (cn.pid == 0 or cn.name_len > 0) continue;
        const path = std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/stat", .{cn.pid}, 0) catch continue;
        const text = files.readStack(path, &sbuf) orelse continue;
        const ps = parseProcStatFull(text) orelse continue;
        const nm = stats.cleanProcName(ps.name);
        putText(&cn.name, &cn.name_len, nm);
    }
}

fn scanPidFds(pid: u32, conns: []Conn, pbuf: *[64]u8, lb: *[128]u8) void {
    const fd_dir_path = std.fmt.bufPrintSentinel(pbuf, "/proc/{d}/fd", .{pid}, 0) catch return;
    const dir = c.opendir(fd_dir_path.ptr) orelse return;
    defer _ = c.closedir(dir);
    var targets: usize = 0;
    for (conns) |*cn| {
        if (cn.pid == 0) targets += 1;
    }
    if (targets == 0) return;
    while (c.readdir(dir)) |ent| {
        const ep: *const c.struct_dirent = @ptrCast(ent);
        const fname = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ep.d_name)), 0);
        if (fname.len == 0 or !std.ascii.isDigit(fname[0])) continue;
        const fp = std.fmt.bufPrintSentinel(
            pbuf,
            "/proc/{d}/fd/{s}",
            .{ pid, fname },
            0,
        ) catch continue;
        const n = linux.readlink(fp.ptr, lb.ptr, lb.len);
        if (linux.errno(n) != .SUCCESS) continue;
        const link = lb[0..n];
        if (!std.mem.startsWith(u8, link, "socket:[")) continue;
        const end = std.mem.indexOfScalar(u8, link, ']') orelse continue;
        const inode = std.fmt.parseInt(u64, link["socket:[".len..end], 10) catch continue;
        for (conns) |*cn| {
            if (cn.pid == 0 and cn.inode == inode) {
                cn.pid = pid;
                targets -|= 1;
                break;
            }
        }
        if (targets == 0) return;
    }
}

test "fullName repairs a cut name" {
    const eq = std.testing.expectEqualStrings;
    try eq(
        "a-process-with-a-long-name",
        fullName("a-process-with-", "/x/a-process-with-a-long-name"),
    );
    try eq("Isolated Web Co", fullName("Isolated Web Co", "/usr/lib/firefox/firefox"));
    try eq("firefox", fullName(".firefox-wrappe", "/x/.firefox-wrapped"));
}

test "parseCpuDetail reads user and system" {
    const stat_text = "cpu  100 0 50 800 20 0 30 0 0 0\ncpu0 1 0 1 8 0 0 0 0 0 0\n";
    const d = parseCpuDetail(stat_text).?;
    try std.testing.expectEqual(@as(u64, 100), d.user);
    try std.testing.expectEqual(@as(u64, 50), d.system);
    try std.testing.expectEqual(@as(u64, 1000), d.total);
    // busy is total minus idle (index 3) minus iowait (index 4).
    try std.testing.expectEqual(@as(u64, 1000 - 800 - 20), d.busy);
}

test "CoreDetail gives the total and the kernel share of each processor" {
    const before = CoreDetail.parse("cpu  70 0 60 270 0\ncpu0 50 0 50 100 0\ncpu1 20 0 10 170 0\n");
    const after = CoreDetail.parse(
        "cpu  120 0 90 390 0\ncpu0 90 0 60 150 0\ncpu1 30 0 30 240 0\nintr 5 0 0 0 0\n",
    );
    try std.testing.expectEqual(@as(u8, 2), after.n);
    const first = cpuDetailPercents(before.cores[0], after.cores[0]);
    try std.testing.expectApproxEqAbs(@as(f32, 50), first.total, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 10), first.system, 0.01);
    const second = cpuDetailPercents(before.cores[1], after.cores[1]);
    try std.testing.expectApproxEqAbs(@as(f32, 30), second.total, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 20), second.system, 0.01);
}

test "parseSocketTable reads tcp rows" {
    const head = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt\n";
    const row0 =
        "   0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000 1000 0 123\n";
    const row1 =
        "   1: 0100007F:9C41 C033001F:01BB 01 00000000:00000000 00:00000000 00000000 1000 0 234\n";
    const text = head ++ row0 ++ row1;
    var out: [max_conns]Conn = @splat(.{});
    var n: usize = 0;
    parseSocketTable(text, .tcp4, false, &out, &n);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqual(TcpState.listen, out[0].state);
    try std.testing.expectEqualStrings("127.0.0.1:8080", out[0].localSlice());
    try std.testing.expectEqual(TcpState.established, out[1].state);
    try std.testing.expectEqualStrings("31.0.51.192:443", out[1].remoteSlice());
    try std.testing.expectEqual(@as(u64, 234), out[1].inode);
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
