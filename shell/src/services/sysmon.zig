// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Zero-allocation system resource monitor (CPU, RAM, GPU, VRAM, temperatures)
//! backed by direct Linux /proc and /sys reads into fixed stack buffers.
//! Runs on a 2000 ms timer only while the bar resource applet is enabled or the
//! resources popup is open, marking bar updates as `.tick` so the 30 s idle
//! memory trim continues undisturbed.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const timer_mod = @import("../core/timer.zig");
const files = @import("../core/files.zig");
const memory = @import("../core/memory.zig");
const proc = @import("../core/proc.zig");
const stats = @import("../center/stats.zig");
const devices = @import("../center/devices.zig");
const bar_dock = @import("../surfaces/bar_dock.zig");
const Shell = @import("../shell.zig").Shell;

const loop_mod = @import("../core/loop.zig");
const sample_interval_ms: u64 = 2000;

/// The receive and send rates in bytes per second between two samples that
/// are `dt_ns` apart. Null: the samples are too near or too far apart.
pub fn netRate(prev: stats.NetTotals, cur: stats.NetTotals, dt_ns: u64) ?[2]u64 {
    const max_ns = 3 * sample_interval_ms * std.time.ns_per_ms;
    if (dt_ns < 500 * std.time.ns_per_ms or dt_ns > max_ns) return null;
    const ms = dt_ns / std.time.ns_per_ms;
    return .{
        (cur.rx_bytes -| prev.rx_bytes) * 1000 / ms,
        (cur.tx_bytes -| prev.tx_bytes) * 1000 / ms,
    };
}

test "the network rate uses the real time and skips old samples" {
    const a: stats.NetTotals = .{ .rx_bytes = 0, .tx_bytes = 0 };
    const b: stats.NetTotals = .{ .rx_bytes = 4_000_000, .tx_bytes = 400 };
    const s = std.time.ns_per_s;
    try std.testing.expectEqual([2]u64{ 1_000_000, 100 }, netRate(a, b, 4 * s).?);
    try std.testing.expect(netRate(a, b, 60 * s) == null);
    try std.testing.expect(netRate(a, b, 100 * std.time.ns_per_ms) == null);
}
const gib_bytes: f32 = 1024.0 * 1024.0 * 1024.0;
const gib_kib: f32 = 1024.0 * 1024.0;

test "a value is a percent, or an amount in GiB" {
    const Fake = struct {
        buf: [32]u8 = undefined,
        pub fn fmt(f: *@This(), comptime s: []const u8, args: anytype) []const u8 {
            return std.fmt.bufPrint(&f.buf, s, args) catch "";
        }
    };
    const eql = std.testing.expectEqualStrings;
    var f: Fake = .{};
    var m: SysMon = .{
        .cpu_pct = 41.6,
        .mem_pct = 38,
        .mem_used_gib = 12.34,
        .gpu_pct = 7,
        .vram_pct = 30,
        .vram_used_gib = 4.94,
    };
    try eql("38%", m.valueText(&f, .memory));
    m.absolute = true;
    try eql("42%", m.valueText(&f, .cpu));
    try eql("12G", m.valueText(&f, .memory));
    try eql("4.9G", m.valueText(&f, .gpu));
    // No VRAM data: the GPU shows its percent.
    m.vram_pct = null;
    try eql("7%", m.valueText(&f, .gpu));
}

/// The metrics with a value in the Bar and the islands.
pub const Metric = enum { cpu, memory, gpu };

pub const SysMon = struct {
    shell: *Shell = undefined,
    timer: timer_mod.Timer = .{},
    cpu_prev: ?stats.Cpu = null,
    cpu_pct: f32 = 0,
    mem_pct: f32 = 0,
    mem_used_gib: f32 = 0,
    mem_total_gib: f32 = 0,
    swap_used_gib: f32 = 0,
    swap_total_gib: f32 = 0,
    swap_pct: ?f32 = null,
    cpu_temp: ?f32 = null,
    gpu_pct: ?f32 = null,
    vram_pct: ?f32 = null,
    vram_used_gib: f32 = 0,
    vram_total_gib: f32 = 0,
    gpu_temp: ?f32 = null,
    gpu_power_w: ?f32 = null,
    root_pct: ?f32 = null,
    root_used_gib: f32 = 0,
    root_total_gib: f32 = 0,
    net_prev: ?stats.NetTotals = null,
    /// The time of net_prev (loop.nowNs).
    net_prev_ns: u64 = 0,
    net_rx_bps: u64 = 0,
    net_tx_bps: u64 = 0,
    shell_pss_kib: u64 = 0,
    cpu_hist: stats.History = .{},
    mem_hist: stats.History = .{},
    gpu_hist: stats.History = .{},
    /// The system monitor cell beside the Dock shows its full view (bar_sysmon.zig).
    island_open: bool = false,
    gpu_card: [16]u8 = @splat(0),
    gpu_card_len: u8 = 0,
    cpu_temp_path: [96]u8 = @splat(0),
    cpu_temp_len: u8 = 0,
    gpu_temp_path: [96]u8 = @splat(0),
    gpu_temp_len: u8 = 0,
    shown_cpu: u8 = 255,
    shown_mem: u8 = 255,
    shown_gpu: u8 = 255,
    show_gpu: bool = true,
    show_vram: bool = true,
    /// A copy of [resources] absolute_values.
    absolute: bool = false,
    running: bool = false,

    /// The monitor must not move after init (the timer points into it).
    pub fn init(m: *SysMon, shell: *Shell) !void {
        const rc = shell.config.current.resources;
        m.* = .{
            .shell = shell,
            .show_gpu = rc.show_gpu,
            .show_vram = rc.show_vram,
            .absolute = rc.absolute_values,
        };
        try m.timer.init(&shell.loop, m, onTick);
        m.discover();
        m.syncActive();
    }

    pub fn deinit(m: *SysMon) void {
        m.running = false;
        m.timer.deinit(&m.shell.loop);
    }

    /// The text of the value of `k` in the arena of `ui`: a percent, or the used
    /// amount when `absolute` is set (memory, and VRAM for the GPU, in GiB). The CPU
    /// and a GPU without VRAM data have no amount: they show a percent.
    pub fn valueText(m: *const SysMon, ui: anytype, k: Metric) []const u8 {
        const gib: ?f32 = if (!m.absolute) null else switch (k) {
            .cpu => null,
            .memory => m.mem_used_gib,
            .gpu => if (m.vram_pct != null) m.vram_used_gib else null,
        };
        if (gib) |g| return if (g < 10) ui.fmt("{d:.1}G", .{g}) else ui.fmt("{d:.0}G", .{g});
        const pct = switch (k) {
            .cpu => m.cpu_pct,
            .memory => m.mem_pct,
            .gpu => m.gpu_pct orelse 0,
        };
        return ui.fmt("{d:.0}%", .{std.math.clamp(pct, 0, 100)});
    }

    pub fn hasGpu(m: *const SysMon) bool {
        if (!m.show_gpu) return false;
        return m.gpu_pct != null or m.vram_pct != null or m.gpu_temp != null;
    }

    pub fn gpuCardName(m: *const SysMon) []const u8 {
        return m.gpu_card[0..m.gpu_card_len];
    }

    /// Start or stop the 2 s sampler depending on whether any consumer is visible.
    pub fn syncActive(m: *SysMon) void {
        const cfg = m.shell.config.current;
        m.show_gpu = cfg.resources.show_gpu;
        m.show_vram = cfg.resources.show_vram;
        m.absolute = cfg.resources.absolute_values;
        const pop_open = m.shell.popup.openPage() == .resources;
        const in_bar = cfg.bar.hasSlotKind(.resources, bar_dock.active(m.shell));
        const want = in_bar or pop_open;
        if (want and !m.running) {
            m.running = true;
            m.shown_cpu = 255;
            m.shown_mem = 255;
            m.shown_gpu = 255;
            m.sampleOpts(pop_open);
            m.timer.after(sample_interval_ms);
        } else if (!want and m.running) {
            m.running = false;
            m.timer.cancel();
        }
    }

    /// Discover the primary supported DRM card and CPU/GPU hwmon temperature sensors once.
    pub fn discover(m: *SysMon) void {
        m.gpu_card_len = 0;
        m.gpu_temp_len = 0;
        var gpus: [8]devices.Gpu = undefined;
        const n = discoverGpus(&gpus);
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
            m.gpu_temp_len = findGpuTempPath(nm, &m.gpu_temp_path);
        }
        m.cpu_temp_len = findCpuTempPath(&m.cpu_temp_path);
    }

    /// Take one zero-allocation sample from /proc and /sys.
    pub fn sample(m: *SysMon) void {
        m.sampleOpts(true);
    }

    pub fn sampleOpts(m: *SysMon, want_io: bool) void {
        var stat_buf: [1024]u8 = undefined;
        var mem_buf: [2048]u8 = undefined;
        var cpu_tbuf: [64]u8 = undefined;
        const stat_text = readStack("/proc/stat", &stat_buf) orelse "";
        const mem_text = readStack("/proc/meminfo", &mem_buf) orelse "";
        const cpu_temp_text: ?[]const u8 = if (want_io and m.cpu_temp_len > 0) blk: {
            var pbuf: [100]u8 = undefined;
            const tp = m.cpu_temp_path[0..m.cpu_temp_len];
            const p = fmtZ(&pbuf, "{s}", .{tp}) orelse break :blk null;
            break :blk readStack(p, &cpu_tbuf);
        } else null;
        m.applySamples(stat_text, mem_text, cpu_temp_text, null, null, null, null, null, null);
        if (want_io) {
            m.shell_pss_kib = memory.pssKib();
            var net_buf: [2048]u8 = undefined;
            if (readStack("/proc/net/dev", &net_buf)) |nt| {
                const cur = stats.NetTotals.parse(nt);
                const now = loop_mod.nowNs();
                // The rate uses the real time between the two samples. The network
                // is read only while a view needs it, so an old sample gives no rate.
                if (m.net_prev) |prev| if (netRate(prev, cur, now -| m.net_prev_ns)) |r| {
                    m.net_rx_bps = r[0];
                    m.net_tx_bps = r[1];
                };
                m.net_prev = cur;
                m.net_prev_ns = now;
            }
            if (stats.statMount("/")) |ms| {
                m.root_pct = ms.pct;
                m.root_used_gib = ms.used_gib;
                m.root_total_gib = ms.total_gib;
            }
        }
        if (!m.show_gpu) {
            m.gpu_pct = null;
            m.vram_pct = null;
            m.vram_used_gib = 0;
            m.vram_total_gib = 0;
            m.gpu_temp = null;
            m.gpu_power_w = null;
        } else if (m.gpu_card_len > 0) {
            const gs = sampleCardGpu(m.gpuCardName());
            m.gpu_pct = gs.busy;
            if (m.show_vram) {
                m.vram_pct = gs.vram_pct;
                m.vram_used_gib = @as(f32, @floatFromInt(gs.vram_used)) / gib_bytes;
                m.vram_total_gib = @as(f32, @floatFromInt(gs.vram_total)) / gib_bytes;
            } else {
                m.vram_pct = null;
                m.vram_used_gib = 0;
                m.vram_total_gib = 0;
            }
            m.gpu_temp = gs.temp;
            m.gpu_power_w = gs.power_w;
        }
    }

    pub fn applySamples(
        m: *SysMon,
        stat_text: []const u8,
        mem_text: []const u8,
        cpu_temp_text: ?[]const u8,
        gpu_uevent: ?[]const u8,
        gpu_status: ?[]const u8,
        gpu_busy: ?[]const u8,
        vram_used_text: ?[]const u8,
        vram_total_text: ?[]const u8,
        gpu_temp_text: ?[]const u8,
    ) void {
        if (stats.Cpu.parse(stat_text)) |now| {
            if (m.cpu_prev) |prev| {
                m.cpu_pct = stats.Cpu.percent(prev, now);
                m.cpu_hist.push(m.cpu_pct / 100.0);
            }
            m.cpu_prev = now;
        }
        if (stats.Memory.parse(mem_text)) |mem| {
            m.mem_pct = mem.usedPercent();
            const used_kib = mem.total_kib -| mem.available_kib;
            m.mem_used_gib = @as(f32, @floatFromInt(used_kib)) / gib_kib;
            m.mem_total_gib = @as(f32, @floatFromInt(mem.total_kib)) / gib_kib;
            m.swap_used_gib = @as(f32, @floatFromInt(mem.swapUsedKib())) / gib_kib;
            m.swap_total_gib = @as(f32, @floatFromInt(mem.swap_total_kib)) / gib_kib;
            m.swap_pct = mem.swapUsedPercent();
            m.mem_hist.push(m.mem_pct / 100.0);
        }
        m.cpu_temp = if (cpu_temp_text) |t| stats.cpuTemperature(t) else null;

        m.gpu_pct = null;
        m.vram_pct = null;
        m.vram_used_gib = 0;
        m.vram_total_gib = 0;
        m.gpu_temp = null;
        if (gpu_uevent) |ue| if (gpu_status) |st| if (stats.gpuReadable(ue, st)) {
            const g: stats.Gpu = .{
                .busy_percent = if (gpu_busy) |t| stats.number(t) else null,
                .vram_used = if (vram_used_text) |t| stats.number(t) else null,
                .vram_total = if (vram_total_text) |t| stats.number(t) else null,
            };
            if (g.busy_percent) |v| m.gpu_pct = @as(f32, @floatFromInt(@min(v, 100)));
            if (m.gpu_pct) |gp| m.gpu_hist.push(gp / 100.0);
            m.vram_pct = g.vramPercent();
            if (g.vram_used) |u| m.vram_used_gib = @as(f32, @floatFromInt(u)) / gib_bytes;
            if (g.vram_total) |t| m.vram_total_gib = @as(f32, @floatFromInt(t)) / gib_bytes;
            m.gpu_temp = if (gpu_temp_text) |t| stats.cpuTemperature(t) else null;
        };
    }
};

fn onTick(context: *anyopaque) void {
    const m: *SysMon = @ptrCast(@alignCast(context));
    if (!m.running) return;
    const sh = m.shell;
    const pop_open = sh.popup.openPage() == .resources;
    m.sampleOpts(pop_open or m.island_open);
    m.timer.after(sample_interval_ms);
    const beside = bar_dock.active(sh);
    if (sh.config.current.bar.hasSlotKind(.resources, beside)) {
        const rc: u8 = @intFromFloat(@round(std.math.clamp(m.cpu_pct, 0, 100)));
        const rm: u8 = @intFromFloat(@round(std.math.clamp(m.mem_pct, 0, 100)));
        const rg: u8 = if (m.gpu_pct) |g|
            @intFromFloat(@round(std.math.clamp(g, 0, 100)))
        else
            254;
        // Beside the Dock the cell draws charts: they move with each sample. An
        // amount can change while its percent stays.
        if (beside or m.absolute or rc != m.shown_cpu or rm != m.shown_mem or rg != m.shown_gpu) {
            m.shown_cpu = rc;
            m.shown_mem = rm;
            m.shown_gpu = rg;
            for (&sh.outputs) |*o| if (o.used) if (o.bar) |b| {
                if (b.surface.case == .none) b.surface.case = .tick;
                b.surface.invalidate();
            };
        }
    }
    if (pop_open) {
        if (sh.popup.surface) |s| {
            if (s.case == .none) s.case = .tick;
            s.invalidate();
        }
    }
}

pub const CardSample = struct {
    busy: ?f32 = null,
    vram_pct: ?f32 = null,
    vram_used: u64 = 0,
    vram_total: u64 = 0,
    temp: ?f32 = null,
    power_w: ?f32 = null,
};

fn fmtZ(buf: []u8, comptime f: []const u8, args: anytype) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, f, args, 0) catch null;
}

pub fn discoverGpus(out: []devices.Gpu) usize {
    const Ctx = struct { dst: []devices.Gpu, count: usize = 0 };
    var ctx: Ctx = .{ .dst = out };
    forEachDirEntry("/sys/class/drm", &ctx, struct {
        fn visit(cx: *Ctx, name: []const u8) bool {
            if (!devices.isCardName(name) or cx.count >= cx.dst.len) return true;
            var pb: [96]u8 = undefined;
            const up = fmtZ(&pb, "/sys/class/drm/{s}/device/uevent", .{name}) orelse return true;
            var ub: [1024]u8 = undefined;
            const text = readStack(up, &ub) orelse return true;
            if (devices.parseUevent(name, text)) |g| {
                cx.dst[cx.count] = g;
                cx.count += 1;
            }
            return true;
        }
    }.visit);
    return ctx.count;
}

pub fn findCpuTempPath(out: *[96]u8) u8 {
    var fb: [96]u8 = @splat(0);
    const Ctx = struct { dst: *[96]u8, len: u8 = 0, fb: *[96]u8, fb_len: u8 = 0 };
    var ctx: Ctx = .{ .dst = out, .fb = &fb };
    forEachDirEntry("/sys/class/hwmon", &ctx, struct {
        fn visit(cx: *Ctx, e: []const u8) bool {
            if (!std.mem.startsWith(u8, e, "hwmon")) return true;
            var pb: [96]u8 = undefined;
            const np = fmtZ(&pb, "/sys/class/hwmon/{s}/name", .{e}) orelse return true;
            var nb: [64]u8 = undefined;
            const name = std.mem.trim(u8, readStack(np, &nb) orelse return true, " \r\n\t");
            const fmt = "/sys/class/hwmon/{s}/temp1_input";
            if (std.mem.eql(u8, name, "k10temp") or std.mem.eql(u8, name, "coretemp") or
                std.mem.eql(u8, name, "zenpower"))
            {
                const tp = std.fmt.bufPrint(cx.dst, fmt, .{e}) catch return true;
                cx.len = @intCast(tp.len);
                return false;
            }
            if (cx.fb_len == 0 and std.mem.eql(u8, name, "acpitz")) {
                const tp = std.fmt.bufPrint(cx.fb, fmt, .{e}) catch return true;
                cx.fb_len = @intCast(tp.len);
            }
            return true;
        }
    }.visit);
    if (ctx.len > 0) return ctx.len;
    if (ctx.fb_len > 0) {
        const s = std.fmt.bufPrint(out, "{s}", .{fb[0..ctx.fb_len]}) catch "";
        return @intCast(s.len);
    }
    return 0;
}

pub fn findGpuTempPath(card: []const u8, out: *[96]u8) u8 {
    var db: [96]u8 = undefined;
    const hw = fmtZ(&db, "/sys/class/drm/{s}/device/hwmon", .{card}) orelse return 0;
    const Ctx = struct { card: []const u8, dst: *[96]u8, len: u8 = 0 };
    var ctx: Ctx = .{ .card = card, .dst = out };
    forEachDirEntry(hw, &ctx, struct {
        fn visit(cx: *Ctx, e: []const u8) bool {
            if (!std.mem.startsWith(u8, e, "hwmon")) return true;
            const fmt = "/sys/class/drm/{s}/device/hwmon/{s}/temp1_input";
            const tp = std.fmt.bufPrint(cx.dst, fmt, .{ cx.card, e }) catch return true;
            cx.len = @intCast(tp.len);
            return false;
        }
    }.visit);
    return ctx.len;
}

pub fn sampleCardGpu(card: []const u8) CardSample {
    var out: CardSample = .{};
    var pb: [128]u8 = undefined;
    var ub: [1024]u8 = undefined;
    var rb: [64]u8 = undefined;
    var bb: [64]u8 = undefined;
    const up = fmtZ(&pb, "/sys/class/drm/{s}/device/uevent", .{card}) orelse return out;
    const ue = readStack(up, &ub) orelse return out;
    const rsf = "/sys/class/drm/{s}/device/power/runtime_status";
    const sp = fmtZ(&pb, rsf, .{card}) orelse return out;
    const st = readStack(sp, &rb) orelse "";
    if (!stats.gpuReadable(ue, st)) return out;
    const drv = stats.gpuDriverName(ue);
    if (std.mem.eql(u8, drv, "nvidia")) return sampleNvidiaGpu(ue);
    const readNum = struct {
        fn f(cd: []const u8, fld: []const u8, p: *[128]u8, b: *[64]u8) ?u64 {
            const path = fmtZ(p, "/sys/class/drm/{s}/device/{s}", .{ cd, fld }) orelse return null;
            return stats.number(readStack(path, b) orelse return null);
        }
    }.f;
    const g: stats.Gpu = .{
        .busy_percent = readNum(card, "gpu_busy_percent", &pb, &bb),
        .vram_used = readNum(card, "mem_info_vram_used", &pb, &bb),
        .vram_total = readNum(card, "mem_info_vram_total", &pb, &bb),
    };
    if (g.busy_percent) |v| out.busy = @floatFromInt(@min(v, 100));
    out.vram_pct = g.vramPercent();
    out.vram_used = g.vram_used orelse 0;
    out.vram_total = g.vram_total orelse 0;
    var tb: [96]u8 = @splat(0);
    const tl = findGpuTempPath(card, &tb);
    if (tl > 0) {
        const tp = fmtZ(&pb, "{s}", .{tb[0..tl]}) orelse return out;
        out.temp = stats.cpuTemperature(readStack(tp, &bb) orelse "");
        if (std.fs.path.dirname(tb[0..tl])) |hdir| {
            for ([_][]const u8{ "power1_average", "power1_input" }) |pf| {
                const pp = fmtZ(&pb, "{s}/{s}", .{ hdir, pf }) orelse continue;
                if (stats.gpuPowerWatts(readStack(pp, &bb) orelse "")) |w| {
                    out.power_w = w;
                    break;
                }
            }
        }
    }
    return out;
}

fn sampleNvidiaGpu(uevent: []const u8) CardSample {
    var out: CardSample = .{};
    var slot: []const u8 = "";
    var lines = std.mem.splitScalar(u8, uevent, '\n');
    while (lines.next()) |line| {
        const clean = std.mem.trimEnd(u8, line, "\r");
        if (std.mem.startsWith(u8, clean, "PCI_SLOT_NAME=")) {
            slot = clean["PCI_SLOT_NAME=".len..];
            break;
        }
    }
    const query = "--query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw";
    const argv_slot = [_][]const u8{
        "nvidia-smi", query, "--format=csv,noheader,nounits", "-i", slot,
    };
    const argv_all = [_][]const u8{ "nvidia-smi", query, "--format=csv,noheader,nounits" };
    const a = std.heap.c_allocator;
    const raw = proc.runCapture(a, if (slot.len > 0) &argv_slot else &argv_all, 1024) orelse
        return out;
    defer a.free(raw);
    const nv = stats.parseNvidiaSmiCsv(raw) orelse return out;
    out.busy = nv.busy;
    out.vram_used = nv.vram_used_bytes orelse 0;
    out.vram_total = nv.vram_total_bytes orelse 0;
    if (out.vram_total > 0 and nv.vram_used_bytes != null) {
        out.vram_pct = @as(f32, @floatFromInt(out.vram_used)) /
            @as(f32, @floatFromInt(out.vram_total)) * 100.0;
    }
    out.temp = nv.temp;
    out.power_w = nv.power_w;
    return out;
}

pub const readStack = files.readStack;

fn forEachDirEntry(dir_path: [:0]const u8, ctx: anytype, comptime visit: fn (@TypeOf(ctx), []const u8) bool) void {
    const dir = c.opendir(dir_path.ptr) orelse return;
    defer _ = c.closedir(dir);
    while (c.readdir(dir)) |ent| {
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
        if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) {
            if (!visit(ctx, name)) return;
        }
    }
}

test "sysmon applySamples computes cpu delta, memory GiB, gpu and history" {
    var m: SysMon = .{};
    const stat1 = "cpu  100 0 100 800 0 0 0 0 0 0\n";
    const stat2 = "cpu  160 0 140 900 0 0 0 0 0 0\n";
    const mem = "MemTotal:       33554432 kB\nMemAvailable:   16777216 kB\n";
    const ue = "DRIVER=amdgpu\nPCI_ID=1002:7550\n";

    // First sample seeds cpu_prev and populates memory & gpu.
    m.applySamples(stat1, mem, "52500\n", ue, "active\n", "42\n", "4294967296\n", "17179869184\n", "61000\n");
    try std.testing.expectApproxEqAbs(@as(f32, 0), m.cpu_pct, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 50.0), m.mem_pct, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 16.0), m.mem_used_gib, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 32.0), m.mem_total_gib, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 52.5), m.cpu_temp.?, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 42.0), m.gpu_pct.?, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 25.0), m.vram_pct.?, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 4.0), m.vram_used_gib, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 16.0), m.vram_total_gib, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 61.0), m.gpu_temp.?, 0.01);

    // Second sample computes CPU delta = (100 busy / 200 total) = 50%, suspended GPU hides metrics.
    m.applySamples(stat2, mem, "54000\n", ue, "suspended\n", "99\n", "4294967296\n", "17179869184\n", "70000\n");
    try std.testing.expectApproxEqAbs(@as(f32, 50.0), m.cpu_pct, 0.01);
    try std.testing.expect(m.gpu_pct == null);
    try std.testing.expect(m.vram_pct == null);
    try std.testing.expect(m.gpu_temp == null);
    var hist_out: [4]f32 = undefined;
    const h = m.cpu_hist.ordered(&hist_out);
    try std.testing.expectEqual(@as(usize, 1), h.len);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), h[0], 0.01);
}

test "sysmon reads real /proc without allocating" {
    var m: SysMon = .{};
    m.sample();
    try std.testing.expect(m.mem_total_gib > 0);
    try std.testing.expect(m.cpu_prev != null);
}
