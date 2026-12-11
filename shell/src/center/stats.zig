// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
const std = @import("std");
const c = @import("c");
const linux = std.os.linux;
const files = @import("../core/files.zig");
const i18n = @import("../core/i18n.zig");

pub const max_cores = 32;
pub const max_top_procs = 10;
const max_tracked_pids = 512;

pub const Cpu = struct {
    busy: u64 = 0,
    total: u64 = 0,

    pub fn parse(stat: []const u8) ?Cpu {
        var lines = std.mem.splitScalar(u8, stat, '\n');
        return parseLine(lines.first(), "cpu");
    }

    pub fn parseLine(line: []const u8, want: []const u8) ?Cpu {
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        const name = fields.next() orelse return null;
        if (!std.mem.eql(u8, name, want)) return null;
        return parseFields(&fields);
    }

    fn parseFields(fields: *std.mem.TokenIterator(u8, .scalar)) ?Cpu {
        var cpu: Cpu = .{};
        var index: usize = 0;
        while (fields.next()) |field| : (index += 1) {
            if (index == 8) break;
            const value = std.fmt.parseInt(u64, field, 10) catch return null;
            cpu.total += value;
            if (index != 3 and index != 4) cpu.busy += value;
        }
        if (index < 4) return null;
        return cpu;
    }

    pub fn percent(before: Cpu, after: Cpu) f32 {
        if (after.total <= before.total) return 0;
        const total: f32 = @floatFromInt(after.total - before.total);
        const busy: f32 = @floatFromInt(after.busy -| before.busy);
        return std.math.clamp(busy / total * 100, 0, 100);
    }
};

pub const CoreCpu = struct {
    cores: [max_cores]Cpu = @splat(.{}),
    n: u8 = 0,

    pub fn parse(stat: []const u8) CoreCpu {
        var out: CoreCpu = .{};
        var lines = std.mem.splitScalar(u8, stat, '\n');
        while (lines.next()) |line| {
            if (out.n >= max_cores) break;
            if (!std.mem.startsWith(u8, line, "cpu")) continue;
            if (line.len < 4 or !std.ascii.isDigit(line[3])) continue;
            var fields = std.mem.tokenizeScalar(u8, line, ' ');
            _ = fields.next();
            if (Cpu.parseFields(&fields)) |cpu| {
                out.cores[out.n] = cpu;
                out.n += 1;
            }
        }
        return out;
    }

    pub fn percents(before: CoreCpu, after: CoreCpu, out: *[max_cores]f32) []f32 {
        const n: usize = @min(before.n, after.n);
        for (0..n) |i| out[i] = Cpu.percent(before.cores[i], after.cores[i]);
        return out[0..n];
    }
};

pub const Memory = struct {
    total_kib: u64 = 0,
    available_kib: u64 = 0,
    swap_total_kib: u64 = 0,
    swap_free_kib: u64 = 0,
    cached_kib: u64 = 0,
    buffers_kib: u64 = 0,

    pub fn parse(meminfo: []const u8) ?Memory {
        var memory: Memory = .{};
        var lines = std.mem.splitScalar(u8, meminfo, '\n');
        while (lines.next()) |line| {
            if (field(line, "MemTotal:")) |v| memory.total_kib = v;
            if (field(line, "MemAvailable:")) |v| memory.available_kib = v;
            if (field(line, "SwapTotal:")) |v| memory.swap_total_kib = v;
            if (field(line, "SwapFree:")) |v| memory.swap_free_kib = v;
            if (field(line, "Cached:")) |v| memory.cached_kib = v;
            if (field(line, "Buffers:")) |v| memory.buffers_kib = v;
        }
        if (memory.total_kib == 0) return null;
        return memory;
    }

    pub fn usedPercent(m: Memory) f32 {
        if (m.total_kib == 0) return 0;
        const used: f32 = @floatFromInt(m.total_kib -| m.available_kib);
        return used / @as(f32, @floatFromInt(m.total_kib)) * 100;
    }

    pub fn swapUsedKib(m: Memory) u64 {
        return m.swap_total_kib -| m.swap_free_kib;
    }

    pub fn swapUsedPercent(m: Memory) ?f32 {
        if (m.swap_total_kib == 0) return null;
        const used: f32 = @floatFromInt(m.swapUsedKib());
        return std.math.clamp(used / @as(f32, @floatFromInt(m.swap_total_kib)) * 100, 0, 100);
    }

    fn field(line: []const u8, key: []const u8) ?u64 {
        if (!std.mem.startsWith(u8, line, key)) return null;
        var words = std.mem.tokenizeScalar(u8, line[key.len..], ' ');
        return std.fmt.parseInt(u64, words.next() orelse return null, 10) catch null;
    }
};

pub fn number(text: []const u8) ?u64 {
    return std.fmt.parseInt(u64, std.mem.trim(u8, text, " \n\t"), 10) catch null;
}

pub const Gpu = struct {
    busy_percent: ?u64 = null,
    vram_used: ?u64 = null,
    vram_total: ?u64 = null,

    pub fn vramPercent(g: Gpu) ?f32 {
        const total = g.vram_total orelse return null;
        const used = g.vram_used orelse return null;
        if (total == 0) return null;
        return @as(f32, @floatFromInt(used)) / @as(f32, @floatFromInt(total)) * 100;
    }
};

pub const NvidiaMetrics = struct {
    busy: ?f32 = null,
    vram_used_bytes: ?u64 = null,
    vram_total_bytes: ?u64 = null,
    temp: ?f32 = null,
    power_w: ?f32 = null,
};

fn parseFloatTrim(raw: []const u8) ?f32 {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len == 0 or s[0] == '[') return null;
    return std.fmt.parseFloat(f32, s) catch null;
}

fn mibToBytes(mib: ?f32) ?u64 {
    const v = mib orelse return null;
    return @intFromFloat(@max(0.0, @round(@as(f64, v) * 1024.0 * 1024.0)));
}

/// Parse CSV row from nvidia-smi (utilization, mem used/total, temp, power).
pub fn parseNvidiaSmiCsv(csv: []const u8) ?NvidiaMetrics {
    var lines = std.mem.tokenizeAny(u8, csv, "\r\n");
    const line = lines.next() orelse return null;
    var it = std.mem.splitScalar(u8, line, ',');
    const busy = parseFloatTrim(it.next() orelse return null);
    const used_mib = parseFloatTrim(it.next() orelse return null);
    const total_mib = parseFloatTrim(it.next() orelse return null);
    const temp = parseFloatTrim(it.next() orelse "");
    const power_w = parseFloatTrim(it.next() orelse "");
    return .{
        .busy = if (busy) |b| std.math.clamp(b, 0, 100) else null,
        .vram_used_bytes = mibToBytes(used_mib),
        .vram_total_bytes = mibToBytes(total_mib),
        .temp = temp,
        .power_w = power_w,
    };
}

pub fn isSupportedGpuDriver(driver: []const u8) bool {
    return std.mem.eql(u8, driver, "amdgpu") or
        std.mem.eql(u8, driver, "nvidia") or
        std.mem.eql(u8, driver, "xe") or
        std.mem.eql(u8, driver, "i915") or
        std.mem.eql(u8, driver, "nouveau");
}

pub fn gpuDriverName(uevent: []const u8) []const u8 {
    var lines = std.mem.splitScalar(u8, uevent, '\n');
    while (lines.next()) |line| {
        const clean = std.mem.trimEnd(u8, line, "\r");
        if (std.mem.startsWith(u8, clean, "DRIVER=")) return clean["DRIVER=".len..];
    }
    return "";
}

pub fn gpuReadable(uevent: []const u8, runtime_status: []const u8) bool {
    const rt = std.mem.trim(u8, runtime_status, " \n\r\t");
    if (std.mem.eql(u8, rt, "suspended")) return false;
    return isSupportedGpuDriver(gpuDriverName(uevent));
}

pub fn cpuTemperature(temp_input: []const u8) ?f32 {
    const milli = number(temp_input) orelse return null;
    return @as(f32, @floatFromInt(milli)) / 1000;
}

pub fn gpuPowerWatts(power_input: []const u8) ?f32 {
    const micro = number(power_input) orelse return null;
    if (micro == 0) return null;
    return @as(f32, @floatFromInt(micro)) / 1_000_000.0;
}

/// Extract a compact CPU model name from `/proc/cpuinfo` into `out`.
pub fn parseCpuModel(cpuinfo: []const u8, out: []u8) []const u8 {
    var lines = std.mem.splitScalar(u8, cpuinfo, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "model name")) continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const raw = std.mem.trim(u8, line[colon + 1 ..], " \t\r");
        var n: usize = 0;
        var prev_sp = false;
        var i: usize = 0;
        while (i < raw.len and n < out.len) {
            if (std.mem.startsWith(u8, raw[i..], "(R)")) {
                i += 3;
                continue;
            }
            if (std.mem.startsWith(u8, raw[i..], "(TM)")) {
                i += 4;
                continue;
            }
            if (std.mem.startsWith(u8, raw[i..], "Processor")) {
                i += 9;
                continue;
            }
            if (std.mem.startsWith(u8, raw[i..], "w/ ") or
                std.mem.startsWith(u8, raw[i..], "with Radeon")) break;
            const ch = raw[i];
            i += 1;
            if (ch == ' ' or ch == '\t') {
                if (!prev_sp and n > 0) {
                    out[n] = ' ';
                    n += 1;
                    prev_sp = true;
                }
                continue;
            }
            out[n] = ch;
            n += 1;
            prev_sp = false;
        }
        return std.mem.trimEnd(u8, out[0..n], " ");
    }
    return "";
}

/// Mean frequency (MHz) across online logical CPUs from `/proc/cpuinfo`.
pub fn parseCpuMhz(cpuinfo: []const u8) ?f32 {
    var sum: f64 = 0;
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, cpuinfo, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "cpu MHz")) continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const val = std.fmt.parseFloat(f64, std.mem.trim(u8, line[colon + 1 ..], " \t\r")) catch
            continue;
        if (val > 0) {
            sum += val;
            count += 1;
        }
    }
    if (count == 0) return null;
    return @floatCast(sum / @as(f64, @floatFromInt(count)));
}

/// Format 1m/5m/15m load averages from `/proc/loadavg`.
pub fn parseLoadAvg(text: []const u8, out: []u8) []const u8 {
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    const a = it.next() orelse return "";
    const b = it.next() orelse return a;
    const d = it.next() orelse return a;
    return std.fmt.bufPrint(out, "{s} · {s} · {s}", .{ a, b, d }) catch "";
}

/// True for an interface whose bytes also pass a physical interface (loopback,
/// VPN tunnels, container and VM bridges). Counting them would count the
/// same bytes two times.
pub fn virtualIface(name: []const u8) bool {
    const prefixes = [_][]const u8{
        "lo",   "tailscale", "tun", "tap",   "wg",   "zt",
        "veth", "docker",    "br-", "virbr", "vnet", "podman",
    };
    for (prefixes) |p| if (std.mem.startsWith(u8, name, p)) return true;
    return false;
}

pub const NetTotals = struct {
    rx_bytes: u64 = 0,
    tx_bytes: u64 = 0,

    pub fn parse(net_dev: []const u8) NetTotals {
        var out: NetTotals = .{};
        var lines = std.mem.splitScalar(u8, net_dev, '\n');
        _ = lines.next();
        _ = lines.next();
        while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            const iface = std.mem.trim(u8, line[0..colon], " \t");
            if (iface.len == 0 or virtualIface(iface)) continue;
            var it = std.mem.tokenizeScalar(u8, line[colon + 1 ..], ' ');
            const rx = std.fmt.parseInt(u64, it.next() orelse continue, 10) catch continue;
            var skip: usize = 0;
            while (skip < 7) : (skip += 1) _ = it.next() orelse break;
            if (skip < 7) continue;
            const tx = std.fmt.parseInt(u64, it.next() orelse continue, 10) catch continue;
            out.rx_bytes +%= rx;
            out.tx_bytes +%= tx;
        }
        return out;
    }
};

pub fn isWholeBlockDev(name: []const u8) bool {
    if (std.mem.startsWith(u8, name, "sd") or std.mem.startsWith(u8, name, "vd")) {
        if (name.len < 3) return false;
        for (name[2..]) |ch| if (!std.ascii.isLower(ch)) return false;
        return true;
    }
    if (std.mem.startsWith(u8, name, "nvme")) {
        const n_pos = std.mem.indexOfScalarPos(u8, name, 4, 'n') orelse return false;
        if (n_pos == 4 or n_pos + 1 >= name.len) return false;
        for (name[4..n_pos]) |ch| if (!std.ascii.isDigit(ch)) return false;
        for (name[n_pos + 1 ..]) |ch| if (!std.ascii.isDigit(ch)) return false;
        return true;
    }
    if (std.mem.startsWith(u8, name, "mmcblk")) {
        if (name.len <= 6) return false;
        for (name[6..]) |ch| if (!std.ascii.isDigit(ch)) return false;
        return true;
    }
    return false;
}

pub const DiskTotals = struct {
    read_bytes: u64 = 0,
    write_bytes: u64 = 0,

    pub fn parse(diskstats: []const u8) DiskTotals {
        var out: DiskTotals = .{};
        var lines = std.mem.splitScalar(u8, diskstats, '\n');
        while (lines.next()) |line| {
            var it = std.mem.tokenizeScalar(u8, line, ' ');
            _ = it.next() orelse continue;
            _ = it.next() orelse continue;
            const dev = it.next() orelse continue;
            if (!isWholeBlockDev(dev)) continue;
            var i: usize = 0;
            var r_sec: u64 = 0;
            var w_sec: u64 = 0;
            while (it.next()) |tok| : (i += 1) {
                if (i == 2) r_sec = std.fmt.parseInt(u64, tok, 10) catch 0;
                if (i == 6) {
                    w_sec = std.fmt.parseInt(u64, tok, 10) catch 0;
                    break;
                }
            }
            out.read_bytes +%= r_sec *| 512;
            out.write_bytes +%= w_sec *| 512;
        }
        return out;
    }
};

pub const MountStat = struct {
    fsid: u64 = 0,
    used_gib: f32 = 0,
    total_gib: f32 = 0,
    pct: f32 = 0,
};

pub fn statMount(path: [:0]const u8) ?MountStat {
    var st: c.struct_statvfs = std.mem.zeroes(c.struct_statvfs);
    if (c.statvfs(path.ptr, &st) != 0 or st.f_blocks == 0) return null;
    const fr: f64 = @floatFromInt(if (st.f_frsize > 0) st.f_frsize else st.f_bsize);
    const total = @as(f64, @floatFromInt(st.f_blocks)) * fr;
    const free = @as(f64, @floatFromInt(st.f_bfree)) * fr;
    const avail = @as(f64, @floatFromInt(st.f_bavail)) * fr;
    const used = @max(@as(f64, 0), total - free);
    const gib = 1024.0 * 1024.0 * 1024.0;
    const denom = used + avail;
    const pct: f32 = if (denom > 0)
        @floatCast(std.math.clamp(used / denom * 100.0, 0, 100))
    else
        0;
    return .{
        .fsid = @intCast(st.f_fsid),
        .used_gib = @floatCast(used / gib),
        .total_gib = @floatCast(total / gib),
        .pct = pct,
    };
}

pub const ProcSort = enum(u8) { cpu = 0, memory = 1, gpu = 2, disk = 3 };
pub const proc_cat_count: usize = 4;

pub const TopProc = struct {
    pid: u32 = 0,
    name: [24]u8 = @splat(0),
    name_len: u8 = 0,
    cpu_pct: f32 = 0,
    mem_kib: u64 = 0,
    gpu_pct: f32 = 0,
    vram_kib: u64 = 0,
    disk_bps: u64 = 0,
    io_total_bytes: u64 = 0,

    pub fn nameSlice(p: *const TopProc) []const u8 {
        return p.name[0..p.name_len];
    }
};

pub const ParsedProc = struct {
    name: []const u8,
    ticks: u64,
    rss_pages: u64,
};

pub fn parseProcStat(text: []const u8) ?ParsedProc {
    const lp = std.mem.indexOfScalar(u8, text, '(') orelse return null;
    const rp = std.mem.lastIndexOfScalar(u8, text, ')') orelse return null;
    if (rp <= lp + 1 or rp + 2 >= text.len) return null;
    var it = std.mem.tokenizeScalar(u8, text[rp + 1 ..], ' ');
    var idx: usize = 0;
    var utime: u64 = 0;
    var stime: u64 = 0;
    var rss: u64 = 0;
    while (it.next()) |tok| : (idx += 1) {
        if (idx == 11) utime = std.fmt.parseInt(u64, tok, 10) catch 0;
        if (idx == 12) stime = std.fmt.parseInt(u64, tok, 10) catch 0;
        if (idx == 21) {
            rss = std.fmt.parseInt(u64, tok, 10) catch 0;
            break;
        }
    }
    if (idx < 21) return null;
    return .{ .name = text[lp + 1 .. rp], .ticks = utime +| stime, .rss_pages = rss };
}

pub const PidTick = struct {
    pid: u32 = 0,
    ticks: u64 = 0,
    io_bytes: u64 = 0,
    gfx_ns: u64 = 0,
};

pub const ProcTracker = struct {
    prev: [max_tracked_pids]PidTick = @splat(.{}),
    prev_n: u16 = 0,
    prev_total_cpu: u64 = 0,
    prev_ns: u64 = 0,

    fn lookup(t: *const ProcTracker, pid: u32) ?PidTick {
        for (t.prev[0..t.prev_n]) |e| if (e.pid == pid) return e;
        return null;
    }
};

pub fn parseProcIo(text: []const u8) u64 {
    var r_bytes: u64 = 0;
    var w_bytes: u64 = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "read_bytes:")) {
            r_bytes = number(line["read_bytes:".len..]) orelse 0;
        } else if (std.mem.startsWith(u8, line, "write_bytes:")) {
            w_bytes = number(line["write_bytes:".len..]) orelse 0;
        }
    }
    return r_bytes +| w_bytes;
}

pub const DrmFdSample = struct {
    client_id: u64 = 0,
    has_id: bool = false,
    vram_kib: u64 = 0,
    gfx_ns: u64 = 0,
};

fn parseDrmVramKib(line: []const u8) ?u64 {
    const prefixes = [_][]const u8{
        "drm-memory-vram:",
        "drm-resident-vram0:",
        "drm-total-vram0:",
    };
    for (prefixes) |pfx| {
        if (!std.mem.startsWith(u8, line, pfx)) continue;
        var it = std.mem.tokenizeAny(u8, line[pfx.len..], " \t\r");
        const val = std.fmt.parseInt(u64, it.next() orelse return null, 10) catch return null;
        const unit = it.next() orelse "KiB";
        return if (std.mem.eql(u8, unit, "MiB"))
            val *| 1024
        else if (std.mem.eql(u8, unit, "GiB"))
            val *| (1024 * 1024)
        else if (std.mem.eql(u8, unit, "B"))
            val / 1024
        else
            val;
    }
    return null;
}

pub fn parseFdInfoDrm(text: []const u8) DrmFdSample {
    var out: DrmFdSample = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "drm-client-id:")) {
            if (number(line["drm-client-id:".len..])) |cid| {
                out.client_id = cid;
                out.has_id = true;
            }
        } else if (parseDrmVramKib(line)) |kib| {
            out.vram_kib = kib;
        } else if (std.mem.startsWith(u8, line, "drm-engine-gfx:")) {
            var it = std.mem.tokenizeAny(u8, line["drm-engine-gfx:".len..], " \t\r");
            out.gfx_ns = std.fmt.parseInt(u64, it.next() orelse continue, 10) catch 0;
        }
    }
    return out;
}

pub const PidDrm = struct { vram_kib: u64 = 0, gfx_ns: u64 = 0 };

pub fn samplePidDrm(pid: u32) PidDrm {
    var fd_dir_buf: [48]u8 = undefined;
    const fd_dir_path = std.fmt.bufPrintSentinel(
        &fd_dir_buf,
        "/proc/{d}/fd",
        .{pid},
        0,
    ) catch return .{};
    const dir = c.opendir(fd_dir_path.ptr) orelse return .{};
    defer _ = c.closedir(dir);

    var out: PidDrm = .{};
    var seen_ids: [8]u64 = @splat(0);
    var seen_n: usize = 0;
    var link_pbuf: [64]u8 = undefined;
    var target_buf: [96]u8 = undefined;
    var info_pbuf: [64]u8 = undefined;
    var ibuf: [1024]u8 = undefined;

    while (c.readdir(dir)) |ent| {
        const ep: *const c.struct_dirent = @ptrCast(ent);
        const dname = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ep.d_name)), 0);
        if (dname.len == 0 or !std.ascii.isDigit(dname[0])) continue;
        const lp = std.fmt.bufPrintSentinel(
            &link_pbuf,
            "/proc/{d}/fd/{s}",
            .{ pid, dname },
            0,
        ) catch continue;
        const rc = linux.readlink(lp.ptr, &target_buf, target_buf.len);
        if (linux.errno(rc) != .SUCCESS or rc < 9) continue;
        if (!std.mem.startsWith(u8, target_buf[0..rc], "/dev/dri/")) continue;
        const ip = std.fmt.bufPrintSentinel(
            &info_pbuf,
            "/proc/{d}/fdinfo/{s}",
            .{ pid, dname },
            0,
        ) catch continue;
        const text = files.readStack(ip, &ibuf) orelse continue;
        const s = parseFdInfoDrm(text);
        if (s.vram_kib == 0 and s.gfx_ns == 0) continue;
        if (s.has_id) {
            var dup = false;
            for (seen_ids[0..seen_n]) |id| if (id == s.client_id) {
                dup = true;
                break;
            };
            if (dup) continue;
            if (seen_n < seen_ids.len) {
                seen_ids[seen_n] = s.client_id;
                seen_n += 1;
            }
        }
        out.vram_kib +|= s.vram_kib;
        out.gfx_ns +|= s.gfx_ns;
    }
    return out;
}

fn betterProc(a: TopProc, b: TopProc, sort: ProcSort) bool {
    return switch (sort) {
        .cpu => if (a.cpu_pct != b.cpu_pct) a.cpu_pct > b.cpu_pct else a.mem_kib > b.mem_kib,
        .memory => if (a.mem_kib != b.mem_kib) a.mem_kib > b.mem_kib else a.cpu_pct > b.cpu_pct,
        .gpu => blk: {
            if (a.gpu_pct >= 0.5 or b.gpu_pct >= 0.5) {
                if (a.gpu_pct != b.gpu_pct) break :blk a.gpu_pct > b.gpu_pct;
            }
            if (a.vram_kib != b.vram_kib) break :blk a.vram_kib > b.vram_kib;
            break :blk a.gpu_pct > b.gpu_pct;
        },
        .disk => if (a.disk_bps != b.disk_bps)
            a.disk_bps > b.disk_bps
        else
            a.io_total_bytes > b.io_total_bytes,
    };
}

fn insertTop(
    cand: TopProc,
    sort: ProcSort,
    list: *[max_top_procs]TopProc,
    n_cur: u8,
) u8 {
    var pos: usize = n_cur;
    var next_n = n_cur;
    if (n_cur == max_top_procs) {
        if (!betterProc(cand, list[max_top_procs - 1], sort)) return n_cur;
        pos = max_top_procs - 1;
    } else {
        next_n = n_cur + 1;
    }
    while (pos > 0 and betterProc(cand, list[pos - 1], sort)) : (pos -= 1) {
        list[pos] = list[pos - 1];
    }
    list[pos] = cand;
    return next_n;
}

/// Unwrap NixOS wrapper comm names like ".Hyprland-wrapp" or ".qemu-system-x8".
pub fn cleanProcName(raw: []const u8) []const u8 {
    var s = std.mem.trim(u8, raw, " \t\r\n\x00");
    const wrapped = s.len > 1 and s[0] == '.';
    if (wrapped) s = s[1..];
    if (std.mem.endsWith(u8, s, "-wrapped")) {
        s = s[0 .. s.len - "-wrapped".len];
    } else if (wrapped) {
        const sufs = [_][]const u8{ "-wrapp", "-wrap", "-wra", "-wr", "-w" };
        for (sufs) |suf| {
            if (s.len > suf.len and std.mem.endsWith(u8, s, suf)) {
                s = s[0 .. s.len - suf.len];
                break;
            }
        }
    }
    return if (s.len > 0) s else raw;
}

/// Single-pass `/proc` scan returning Top 10 processes across CPU, Memory, GPU,
/// and Disk I/O simultaneously so category switching in UI is instantaneous.
pub fn sampleAllTopProcs(
    tracker: *ProcTracker,
    total_cpu_ticks: u64,
    now_ns: u64,
    out: *[proc_cat_count][max_top_procs]TopProc,
    out_n: *[proc_cat_count]u8,
) void {
    out.* = @splat(@splat(.{}));
    out_n.* = @splat(0);
    const dir = c.opendir("/proc") orelse return;
    defer _ = c.closedir(dir);
    const page_kib: u64 = @max(1, std.heap.pageSize() / 1024);
    const dtotal = if (tracker.prev_total_cpu > 0 and total_cpu_ticks > tracker.prev_total_cpu)
        total_cpu_ticks - tracker.prev_total_cpu
    else
        0;
    const dt_ns: u64 = if (tracker.prev_ns > 0 and now_ns > tracker.prev_ns)
        now_ns - tracker.prev_ns
    else
        0;
    const dt_s: f64 = if (dt_ns > 0) @max(0.25, @as(f64, @floatFromInt(dt_ns)) / 1e9) else 0;

    var next_prev: [max_tracked_pids]PidTick = @splat(.{});
    var next_n: u16 = 0;
    var pbuf: [48]u8 = undefined;
    var sbuf: [384]u8 = undefined;
    var iobuf: [256]u8 = undefined;
    var cmdbuf: [192]u8 = undefined;

    while (c.readdir(dir)) |ent| {
        const ep: *const c.struct_dirent = @ptrCast(ent);
        const dname = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ep.d_name)), 0);
        if (dname.len == 0 or !std.ascii.isDigit(dname[0])) continue;
        const pid = std.fmt.parseInt(u32, dname, 10) catch continue;
        const path = std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/stat", .{pid}, 0) catch continue;
        const text = files.readStack(path, &sbuf) orelse continue;
        const ps = parseProcStat(text) orelse continue;
        const prev_opt = tracker.lookup(pid);

        var io_bytes: u64 = 0;
        const io_path = std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/io", .{pid}, 0) catch null;
        if (io_path) |ip| {
            if (files.readStack(ip, &iobuf)) |iot| io_bytes = parseProcIo(iot);
        }
        const drm = samplePidDrm(pid);

        if (next_n < max_tracked_pids) {
            next_prev[next_n] = .{
                .pid = pid,
                .ticks = ps.ticks,
                .io_bytes = io_bytes,
                .gfx_ns = drm.gfx_ns,
            };
            next_n += 1;
        }

        const cpu_pct: f32 = if (dtotal > 0) blk: {
            const pt = prev_opt orelse break :blk 0;
            const dt = ps.ticks -| pt.ticks;
            break :blk std.math.clamp(
                @as(f32, @floatFromInt(dt)) / @as(f32, @floatFromInt(dtotal)) * 100.0,
                0,
                100,
            );
        } else 0;
        const mem_kib = ps.rss_pages *| page_kib;
        const disk_bps: u64 = if (dt_s > 0) blk: {
            const pt = prev_opt orelse break :blk 0;
            const dio = io_bytes -| pt.io_bytes;
            break :blk @intFromFloat(@as(f64, @floatFromInt(dio)) / dt_s);
        } else 0;
        const gpu_pct: f32 = if (dt_ns > 0 and drm.gfx_ns > 0) blk: {
            const pt = prev_opt orelse break :blk 0;
            const dg = drm.gfx_ns -| pt.gfx_ns;
            break :blk std.math.clamp(
                @as(f32, @floatFromInt(dg)) / @as(f32, @floatFromInt(dt_ns)) * 100.0,
                0,
                100,
            );
        } else 0;

        if (mem_kib == 0 and cpu_pct <= 0 and drm.vram_kib == 0 and io_bytes == 0) continue;
        var cand: TopProc = .{
            .pid = pid,
            .cpu_pct = cpu_pct,
            .mem_kib = mem_kib,
            .gpu_pct = gpu_pct,
            .vram_kib = drm.vram_kib,
            .disk_bps = disk_bps,
            .io_total_bytes = io_bytes,
        };
        var pname = cleanProcName(ps.name);
        if (ps.name.len > 1 and ps.name[0] == '.') {
            if (std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/cmdline", .{pid}, 0)) |cp| {
                if (files.readStack(cp, &cmdbuf)) |raw_cmd| {
                    const arg0 = std.mem.sliceTo(raw_cmd, 0);
                    const base = std.fs.path.basename(arg0);
                    if (base.len > 0) pname = cleanProcName(base);
                }
            } else |_| {}
        }
        const nlen = @min(pname.len, cand.name.len);
        for (0..nlen) |k| cand.name[k] = pname[k];
        cand.name_len = @intCast(nlen);

        out_n[0] = insertTop(cand, .cpu, &out[0], out_n[0]);
        out_n[1] = insertTop(cand, .memory, &out[1], out_n[1]);
        if (cand.vram_kib > 0 or cand.gpu_pct > 0) {
            out_n[2] = insertTop(cand, .gpu, &out[2], out_n[2]);
        }
        if (cand.disk_bps > 0 or cand.io_total_bytes > 0) {
            out_n[3] = insertTop(cand, .disk, &out[3], out_n[3]);
        }
    }
    for (0..next_n) |i| tracker.prev[i] = next_prev[i];
    tracker.prev_n = next_n;
    tracker.prev_total_cpu = total_cpu_ticks;
    tracker.prev_ns = now_ns;
}

/// Convenience single-category wrapper over `sampleAllTopProcs`.
pub fn sampleTopProcs(
    tracker: *ProcTracker,
    total_cpu_ticks: u64,
    sort: ProcSort,
    out: *[max_top_procs]TopProc,
) u8 {
    var all: [proc_cat_count][max_top_procs]TopProc = @splat(@splat(.{}));
    var ns: [proc_cat_count]u8 = @splat(0);
    sampleAllTopProcs(tracker, total_cpu_ticks, 0, &all, &ns);
    const idx = @backingInt(sort);
    out.* = all[idx];
    return ns[idx];
}

pub fn formatRate(buf: []u8, bps: u64) []const u8 {
    if (bps < 1024) return std.fmt.bufPrint(buf, "{d} B/s", .{bps}) catch "";
    const kib = @as(f64, @floatFromInt(bps)) / 1024.0;
    if (kib < 1024.0) return std.fmt.bufPrint(buf, "{d:.0} K/s", .{kib}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1} M/s", .{kib / 1024.0}) catch "";
}

pub fn formatMemKib(buf: []u8, kib: u64) []const u8 {
    if (kib < 1024) return std.fmt.bufPrint(buf, "{d} K", .{kib}) catch "";
    const mib = @as(f64, @floatFromInt(kib)) / 1024.0;
    if (mib < 1024.0) return std.fmt.bufPrint(buf, "{d:.0} M", .{mib}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1} G", .{mib / 1024.0}) catch "";
}

pub fn formatUptime(buf: []u8) []const u8 {
    var ts: linux.timespec = undefined;
    if (linux.errno(linux.clock_gettime(.BOOTTIME, &ts)) != .SUCCESS or ts.sec < 0) return "";
    const mins: u64 = @intCast(@divTrunc(ts.sec, 60));
    const days = mins / (60 * 24);
    const hrs = (mins / 60) % 24;
    const rem = mins % 60;
    if (days > 0) return i18n.print(buf, "center.uptime.days", .{ days, hrs });
    if (hrs > 0) return i18n.print(buf, "center.uptime.hours", .{ hrs, rem });
    return i18n.print(buf, "center.uptime.minutes", .{@max(1, rem)});
}

pub const History = struct {
    values: [120]f32 = @splat(0),
    count: usize = 0,
    head: usize = 0,

    pub fn push(h: *History, value: f32) void {
        h.values[h.head] = value;
        h.head = (h.head + 1) % h.values.len;
        h.count = @min(h.count + 1, h.values.len);
    }

    pub fn ordered(h: *const History, out: []f32) []f32 {
        const n = @min(out.len, h.count);
        for (out[0..n], 0..) |*slot, i| {
            const start = (h.head + h.values.len - n) % h.values.len;
            slot.* = h.values[(start + i) % h.values.len];
        }
        return out[0..n];
    }
};

test "cpu percent from two /proc/stat samples" {
    const a = Cpu.parse("cpu  100 0 100 800 0 0 0 0 0 0\ncpu0 1 2 3 4\n").?;
    const b = Cpu.parse("cpu  150 0 150 900 0 0 0 0 0 0\n").?;
    try std.testing.expectApproxEqAbs(@as(f32, 50), Cpu.percent(a, b), 0.01);
    try std.testing.expect(Cpu.parse("intr 1 2 3") == null);
}

test "memory from /proc/meminfo" {
    const text = "MemTotal:       16000000 kB\nMemFree: 1 kB\nMemAvailable:    4000000 kB\n";
    const m = Memory.parse(text).?;
    try std.testing.expectEqual(@as(u64, 16000000), m.total_kib);
    try std.testing.expectApproxEqAbs(@as(f32, 75), m.usedPercent(), 0.01);
}

test "gpu readability supports amdgpu/nvidia/intel and parseNvidiaSmiCsv" {
    try std.testing.expect(gpuReadable("DRIVER=amdgpu\nPCI_ID=1002:15BF\n", "active\n"));
    try std.testing.expect(gpuReadable("DRIVER=nvidia\nPCI_ID=10DE:2684\n", "active\n"));
    try std.testing.expect(gpuReadable("DRIVER=xe\nPCI_ID=8086:56A0\n", "active\n"));
    try std.testing.expect(gpuReadable("DRIVER=i915\nPCI_ID=8086:A7A0\n", ""));
    try std.testing.expect(!gpuReadable("DRIVER=nvidia\n", "suspended\n"));
    try std.testing.expect(!gpuReadable("DRIVER=vfio-pci\n", "active\n"));

    const nv = parseNvidiaSmiCsv("34, 4096, 16384, 58, 125.5\n").?;
    try std.testing.expectApproxEqAbs(@as(f32, 34), nv.busy.?, 0.01);
    try std.testing.expectEqual(@as(u64, 4096 * 1024 * 1024), nv.vram_used_bytes.?);
    try std.testing.expectEqual(@as(u64, 16384 * 1024 * 1024), nv.vram_total_bytes.?);
    try std.testing.expectApproxEqAbs(@as(f32, 58), nv.temp.?, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 125.5), nv.power_w.?, 0.01);
    const xe_vram = parseFdInfoDrm("drm-resident-vram0:\t256 MiB\n");
    try std.testing.expectEqual(@as(u64, 256 * 1024), xe_vram.vram_kib);
}

test "history keeps the newest values in order" {
    var h: History = .{};
    for (0..130) |i| h.push(@floatFromInt(i));
    var out: [3]f32 = undefined;
    const got = h.ordered(&out);
    try std.testing.expectEqualSlices(f32, &.{ 127, 128, 129 }, got);
}

test "extended sysmon parsers: per-core, swap, cpuinfo, net, disk, proc stat" {
    const st1 = "cpu  100 0 100 800 0 0 0 0\ncpu0 50 0 50 100 0 0 0 0\ncpu1 20 0 0 180 0 0 0 0\n";
    const st2 =
        "cpu  150 0 150 900 0 0 0 0\n" ++
        "cpu0 100 0 100 100 0 0 0 0\n" ++
        "cpu1 30 0 10 260 0 0 0 0\n";
    const c1 = CoreCpu.parse(st1);
    const c2 = CoreCpu.parse(st2);
    try std.testing.expectEqual(@as(u8, 2), c1.n);
    var pcts: [max_cores]f32 = undefined;
    const res = CoreCpu.percents(c1, c2, &pcts);
    try std.testing.expectApproxEqAbs(@as(f32, 100), res[0], 0.1);
    try std.testing.expectApproxEqAbs(@as(f32, 20), res[1], 0.1);

    const mi =
        "MemTotal: 16000000 kB\nMemAvailable: 8000000 kB\n" ++
        "SwapTotal: 4000000 kB\nSwapFree: 3000000 kB\n";
    const mem = Memory.parse(mi).?;
    try std.testing.expectApproxEqAbs(@as(f32, 25), mem.swapUsedPercent().?, 0.1);

    var mbuf: [64]u8 = undefined;
    const ci =
        "model name\t: AMD Ryzen(TM) 9 9950X 16-Core Processor\n" ++
        "cpu MHz\t\t: 4500.0\ncpu MHz\t\t: 4700.0\n";
    try std.testing.expectEqualStrings("AMD Ryzen 9 9950X 16-Core", parseCpuModel(ci, &mbuf));
    try std.testing.expectApproxEqAbs(@as(f32, 4600), parseCpuMhz(ci).?, 0.1);

    const nd = "Inter-|\n face |\n  lo: 999 0 0 0 0 0 0 0 999\n enp3s0: 2048 0 0 0 0 0 0 0 1024\n";
    const nt = NetTotals.parse(nd);
    try std.testing.expectEqual(@as(u64, 2048), nt.rx_bytes);
    try std.testing.expectEqual(@as(u64, 1024), nt.tx_bytes);

    const ds = " 259 0 nvme0n1 1 0 10 0 1 0 20 0\n 259 1 nvme0n1p1 1 0 99 0 1 0 99 0\n";
    const dt = DiskTotals.parse(ds);
    try std.testing.expectEqual(@as(u64, 5120), dt.read_bytes);
    try std.testing.expectEqual(@as(u64, 10240), dt.write_bytes);

    const ps_line = "42 (calico-shell) S 1 1 1 0 -1 0 0 0 0 0 120 30 0 0 20 0 4 0 100 1000 512 0\n";
    const ps = parseProcStat(ps_line).?;
    try std.testing.expectEqualStrings("calico-shell", ps.name);
    try std.testing.expectEqual(@as(u64, 150), ps.ticks);
    try std.testing.expectEqual(@as(u64, 512), ps.rss_pages);

    const io_txt = "rchar: 100\nread_bytes: 4096\nwrite_bytes: 8192\n";
    try std.testing.expectEqual(@as(u64, 12288), parseProcIo(io_txt));
    const drm_txt = "drm-client-id:\t6\ndrm-memory-vram:\t1024 KiB\ndrm-engine-gfx:\t5000 ns\n";
    const ds_drm = parseFdInfoDrm(drm_txt);
    try std.testing.expect(ds_drm.has_id and ds_drm.client_id == 6);
    try std.testing.expectEqual(@as(u64, 1024), ds_drm.vram_kib);
    try std.testing.expectEqual(@as(u64, 5000), ds_drm.gfx_ns);
    try std.testing.expectEqualStrings("Hyprland", cleanProcName(".Hyprland-wrapp"));
    try std.testing.expectEqualStrings(
        "qemu-system-x86_64",
        cleanProcName(".qemu-system-x86_64-wrapped"),
    );
    try std.testing.expectEqualStrings("calico-shell", cleanProcName("calico-shell"));
    var apu_buf: [64]u8 = undefined;
    const apu = "model name\t: AMD Ryzen 7 8700G w/ Radeon 780M Graphics\n";
    try std.testing.expectEqualStrings("AMD Ryzen 7 8700G", parseCpuModel(apu, &apu_buf));
}
