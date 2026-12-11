// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The state of the center popup: settings, system samples, weather,
//! wallpapers, media and lyrics, and the actions of the seven tabs.
//! Ported from applets/center/src/app.zig (same project, MIT); the shell
//! view (center/view.zig) owns the drawing and the input routing.
const std = @import("std");
const Io = std.Io;
const layout = @import("layout.zig");
const settings = @import("settings.zig");
const calendar = @import("../core/calendar.zig");
const i18n = @import("../core/i18n.zig");
const stats = @import("stats.zig");
const weather = @import("weather.zig");
const devices = @import("devices.zig");
const lyrics = @import("lyrics.zig");
const media = @import("media.zig");
const worker_mod = @import("worker.zig");
const config_mod = @import("../core/config.zig");
const core_files = @import("../core/files.zig");
const wall_service = @import("../services/wallpaper.zig");
const sysmon = @import("../services/sysmon.zig");
const loop_mod = @import("../core/loop.zig");
const proc = @import("../core/proc.zig");
const Worker = worker_mod.Worker;
const Result = worker_mod.Result;
const c = @import("c");

pub const builtin_dir = "/run/current-system/sw/share/backgrounds/cosmic";
const weather_max_age_s = 30 * 60;

pub const Effect = struct {
    rebuild: bool = false,
    close: bool = false,
    slide: i8 = 0,
    open_settings: ?u8 = null,
    open_github: bool = false,
    /// Fade the content in once (the media layout changed).
    fade: bool = false,
};

pub const Picture = struct { key: []const u8, image: @import("../core/images.zig").Image };

/// Why the last weather update failed. App.weather_error holds the tag name
/// ("" when there is no error). The UI makes the text from it. calicoctl shows the tag name.
pub const WeatherError = enum { no_city, city_not_found, network_failed, failed };

pub const App = struct {
    gpa: std.mem.Allocator,
    io: Io,
    config_dir: []const u8,
    cache_dir: []const u8,
    bus_address: []const u8,
    user: []const u8,
    worker: *Worker,
    values: settings.Settings,
    settings_path: []const u8,
    tab: layout.Tab = .overview,
    /// The page shows without the tab bar, and the arrow keys keep the tab.
    bare: bool = false,
    hover: ?layout.Action = null,
    visible: bool = false,
    show_gpu: bool = true,
    show_vram: bool = true,
    now_s: i64 = 0,
    today: calendar.Date = .{ .year = 2026, .month = 1, .day = 1 },
    selected_date: calendar.Date = .{ .year = 2026, .month = 1, .day = 1 },
    month: calendar.Month = calendar.Month.of(2026, 1),
    cal_view: layout.CalView = .days,
    cal_decade_start: i32 = 2020,
    clock: config_mod.FixedText(8) = .{},
    cpu_prev: ?stats.Cpu = null,
    core_prev: stats.CoreCpu = .{},
    core_usages: [stats.max_cores]f32 = @splat(0),
    core_count: u8 = 0,
    cpu_model: config_mod.FixedText(64) = .{},
    cpu_ghz: ?f32 = null,
    load_text: config_mod.FixedText(32) = .{},
    uptime_text: config_mod.FixedText(32) = .{},
    swap_text: config_mod.FixedText(40) = .{},
    swap_pct: ?f32 = null,
    usage: layout.Usage = .{},
    cpu_history: stats.History = .{},
    memory_history: stats.History = .{},
    gpu_history: stats.History = .{},
    net_history: stats.History = .{},
    net_prev: ?stats.NetTotals = null,
    net_rx_bps: u64 = 0,
    net_tx_bps: u64 = 0,
    net_peak_bps: f32 = 64 * 1024,
    disk_prev: ?stats.DiskTotals = null,
    disk_r_bps: u64 = 0,
    disk_w_bps: u64 = 0,
    last_sample_ns: u64 = 0,
    root_mount: ?stats.MountStat = null,
    home_mount: ?stats.MountStat = null,
    gpu_power_w: ?f32 = null,
    proc_tracker: stats.ProcTracker = .{},
    top_procs_all: [stats.proc_cat_count][stats.max_top_procs]stats.TopProc = @splat(@splat(.{})),
    top_proc_ns: [stats.proc_cat_count]u8 = @splat(0),
    sys_per_core: bool = false,
    sys_proc_sort: stats.ProcSort = .cpu,
    sys_proc_menu: bool = false,
    gpus: [8]devices.Gpu = undefined,
    gpu_count: usize = 0,
    cpu_temp_path: [96]u8 = @splat(0),
    cpu_temp_len: u8 = 0,
    weather_result: ?*Result = null,
    weather_error: []const u8 = "",
    weather_at: i64 = -weather_max_age_s,
    weather_pending: bool = false,
    wallpaper_result: ?*Result = null,
    wallpaper_paths: []const []const u8 = &.{},
    wallpaper_keys: [][]const u8 = &.{},
    wallpaper_is_video: []bool = &.{},
    wallpaper_names: [][]const u8 = &.{},
    wallpaper_page: usize = 0,
    wallpaper_scroll: f32 = 0,
    wallpaper_scroll_target: f32 = 0,
    current_wallpaper: std.ArrayList(u8) = .empty,
    requested: std.StringHashMapUnmanaged(void) = .empty,
    ready: std.StringHashMapUnmanaged(void) = .empty,
    key_arena: std.heap.ArenaAllocator,
    pictures: std.ArrayList(*Result) = .empty,
    media_result: ?*Result = null,
    media_at_ns: u64 = 0,
    lyric_arena: std.heap.ArenaAllocator,
    lyric_lines: []const lyrics.Line = &.{},
    lyric_key: u64 = 0,
    lyric_texts: [][]const u8 = &.{},
    art_url_hash: u64 = 0,
    art_key: config_mod.FixedText(24) = .{},
    /// The media tab layout of the last snapshot (true: no lyrics, wide).
    media_wide: ?bool = null,
    /// The last art key that was ready. While the art of a new track loads,
    /// the page keeps this art, so the cover does not change to the
    /// placeholder for some frames.
    art_shown: config_mod.FixedText(24) = .{},
    /// The art URL hash that has no cover (the worker sent art_missing).
    art_missing: u64 = 0,
    /// The encoded bytes of the current cover (in cover_arena) and their key.
    /// When a new canvas starts (the popup opens), primeCover() decodes them
    /// before the first frame, so the first frame shows the cover. The decoded
    /// pixels are not kept while the popup is closed.
    cover_arena: ?std.heap.ArenaAllocator = null,
    cover_bytes: []const u8 = "",
    cover_key: config_mod.FixedText(24) = .{},
    static_arena: std.heap.ArenaAllocator,
    /// "used / total GiB" of the last sample (not read again per build).
    memory_text: config_mod.FixedText(48) = .{},
    vram_used: u64 = 0,
    vram_total: u64 = 0,
    /// CALICO_CENTER_MPD_HOST and CALICO_CENTER_MPD_PORT override the MPD settings
    /// (for tests with a fake MPD). The settings file does not change.
    mpd_host_override: ?[]const u8 = null,
    mpd_port_override: ?u16 = null,

    pub fn init(gpa: std.mem.Allocator, io: Io) !*App {
        const app = try gpa.create(App);
        app.* = .{
            .gpa = gpa,
            .io = io,
            .config_dir = "",
            .cache_dir = "",
            .bus_address = "",
            .user = "",
            .worker = undefined,
            .values = settings.Settings.defaults(),
            .settings_path = "",
            .key_arena = .init(gpa),
            .lyric_arena = .init(gpa),
            .static_arena = .init(gpa),
        };
        const a = app.static_arena.allocator();
        app.config_dir = core_files.baseDir(a, "XDG_CONFIG_HOME", ".config") orelse "/tmp";
        app.cache_dir = core_files.baseDir(a, "XDG_CACHE_HOME", ".cache") orelse "/tmp";
        app.bus_address = core_files.busAddress(a);
        var host_buf: [256]u8 = undefined;
        const host = core_files.readStack("/proc/sys/kernel/hostname", &host_buf) orelse "linux";
        var u_w: std.Io.Writer.Allocating = .init(a);
        try u_w.writer.print("{s}@{s}", .{ proc.env("USER", "user"), devices.parseHostname(host) });
        app.user = u_w.written();
        app.settings_path = core_files.joinZ(a, &.{ app.config_dir, settings.file_name }) orelse
            return error.OutOfMemory;
        const mpd_host = proc.env("CALICO_CENTER_MPD_HOST", "");
        if (mpd_host.len > 0) app.mpd_host_override = mpd_host;
        const mpd_port = proc.env("CALICO_CENTER_MPD_PORT", "");
        if (mpd_port.len > 0) {
            app.mpd_port_override = std.fmt.parseInt(u16, mpd_port, 10) catch null;
        }
        if (core_files.readPath(gpa, app.settings_path, 1 << 20)) |text| {
            defer gpa.free(text);
            app.values = settings.parse(text);
        }
        app.worker = try Worker.init(gpa, io, app.cache_dir);
        app.findDevices();
        app.readCurrentWallpaper();
        app.updateClock();
        app.sample();
        app.selected_date = app.today;
        app.month = calendar.Month.of(app.today.year, app.today.month);
        app.cal_view = .days;
        app.cal_decade_start = decadeStart(app.today.year);
        return app;
    }

    pub fn deinit(app: *App) void {
        app.worker.deinit();
        inline for (.{ &app.weather_result, &app.wallpaper_result, &app.media_result }) |slot| {
            if (slot.*) |r| worker_mod.release(app.gpa, r);
        }
        for (app.pictures.items) |r| worker_mod.release(app.gpa, r);
        app.pictures.deinit(app.gpa);
        if (app.cover_arena) |*k| k.deinit();
        app.requested.deinit(app.gpa);
        app.ready.deinit(app.gpa);
        app.key_arena.deinit();
        app.current_wallpaper.deinit(app.gpa);
        app.lyric_arena.deinit();
        app.static_arena.deinit();
        app.gpa.destroy(app);
    }

    pub fn eventFd(app: *const App) i32 {
        return app.worker.event_fd;
    }

    fn saveSettings(app: *App) void {
        var buffer: [8192]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buffer);
        settings.write(&w, &app.values) catch return;
        if (std.fs.path.dirname(app.settings_path)) |dir| _ = core_files.makePath(dir);
        _ = core_files.writeAtomic(app.settings_path, w.buffered());
    }

    fn mediaConfig(app: *const App) media.Config {
        return .{
            .mpd_enabled = app.values.mpd_enabled,
            .mpd_host = app.mpd_host_override orelse app.values.mpd_host.slice(),
            .mpd_port = app.mpd_port_override orelse app.values.mpd_port,
            .music_dir = app.values.music_dir.slice(),
            .bus_address = app.bus_address,
        };
    }

    pub fn reloadSettings(app: *App) void {
        const text = core_files.readPath(app.gpa, app.settings_path, 1 << 20) orelse return;
        defer app.gpa.free(text);
        const old = app.values;
        app.values = settings.parse(text);
        if (!app.values.shown(app.tab)) app.tab = .overview;
        const weather_changed = !std.mem.eql(u8, old.city.slice(), app.values.city.slice()) or old.unit != app.values.unit;
        if (weather_changed) app.refreshWeather(true);
        app.scanWallpapers();
        app.sample();
        app.worker.submit(.{ .media = app.mediaConfig() });
    }

    pub fn show(app: *App) void {
        const was_visible = app.visible;
        app.visible = true;
        app.updateClock();
        if (!was_visible) {
            app.selected_date = app.today;
            app.month = calendar.Month.of(app.today.year, app.today.month);
            app.cal_view = .days;
            app.cal_decade_start = decadeStart(app.today.year);
        }
        app.readCurrentWallpaper();
        app.sample();
        app.refreshWeather(false);
        if (app.wallpaper_paths.len == 0 or app.tab == .wallpapers) app.scanWallpapers();
        app.worker.submit(.{ .media = app.mediaConfig() });
    }

    pub fn hide(app: *App) void {
        app.visible = false;
        app.hover = null;
    }

    pub fn canvasLost(app: *App) void {
        for (app.pictures.items) |r| worker_mod.release(app.gpa, r);
        app.pictures.clearRetainingCapacity();
        app.requested.clearRetainingCapacity();
        app.ready.clearRetainingCapacity();
        _ = app.key_arena.reset(.free_all);
        app.art_url_hash = 0;
    }

    fn updateClock(app: *App) void {
        var t: c.time_t = c.time(null);
        var tm: c.struct_tm = undefined;
        _ = c.localtime_r(&t, &tm);
        app.now_s = @intCast(t);
        app.today = .{
            .year = tm.tm_year + 1900,
            .month = @intCast(tm.tm_mon + 1),
            .day = @intCast(tm.tm_mday),
        };
        app.clock.fmt("{d:0>2}:{d:0>2}", .{
            @as(u32, @intCast(tm.tm_hour)), @as(u32, @intCast(tm.tm_min)),
        });
    }

    pub fn tick(app: *App, second: u64) Effect {
        if (!app.visible) return .{};
        const before = app.clock;
        app.updateClock();
        var effect: Effect = .{ .rebuild = app.media_result != null or !before.eql(app.clock) };
        if (second % 2 == 0) {
            app.sample();
            effect.rebuild = true;
        }
        app.worker.submit(.{ .media = app.mediaConfig() });
        if (app.now_s - app.weather_at > weather_max_age_s) app.refreshWeather(false);
        return effect;
    }

    fn findDevices(app: *App) void {
        app.gpu_count = sysmon.discoverGpus(&app.gpus);
        app.cpu_temp_len = sysmon.findCpuTempPath(&app.cpu_temp_path);
        var cbuf: [4096]u8 = undefined;
        if (sysmon.readStack("/proc/cpuinfo", &cbuf)) |ci| {
            var mbuf: [64]u8 = undefined;
            app.cpu_model.set(stats.parseCpuModel(ci, &mbuf));
        }
    }

    fn selectedGpu(app: *const App) ?*const devices.Gpu {
        const choice = app.values.gpu.slice();
        if (!app.show_gpu or std.mem.eql(u8, choice, "off")) return null;
        var fallback: ?*const devices.Gpu = null;
        for (app.gpus[0..app.gpu_count]) |*g| {
            const drv = g.driver[0..g.driver_len];
            if (std.mem.eql(u8, choice, "auto")) {
                if (!stats.isSupportedGpuDriver(drv)) continue;
                if (std.mem.eql(u8, drv, "amdgpu") or std.mem.eql(u8, drv, "nvidia") or
                    std.mem.eql(u8, drv, "xe")) return g;
                if (fallback == null) fallback = g;
            } else if (std.mem.eql(u8, choice, g.name())) return g;
        }
        return fallback;
    }

    fn sample(app: *App) void {
        const now_ns = loop_mod.nowNs();
        const dt_s: f64 = if (app.last_sample_ns > 0 and now_ns > app.last_sample_ns)
            @max(0.5, @as(f64, @floatFromInt(now_ns - app.last_sample_ns)) / 1e9)
        else
            2.0;
        app.last_sample_ns = now_ns;

        var sbuf: [8192]u8 = undefined;
        var mbuf: [2048]u8 = undefined;
        var tbuf: [64]u8 = undefined;
        const stat_text = sysmon.readStack("/proc/stat", &sbuf) orelse "";
        if (stats.Cpu.parse(stat_text)) |now| {
            if (app.cpu_prev) |prev| {
                app.usage.cpu = stats.Cpu.percent(prev, now);
                app.cpu_history.push(app.usage.cpu / 100);
            }
            app.cpu_prev = now;
        }
        const cores_now = stats.CoreCpu.parse(stat_text);
        if (app.core_prev.n > 0 and cores_now.n > 0) {
            const pcts = stats.CoreCpu.percents(app.core_prev, cores_now, &app.core_usages);
            app.core_count = @intCast(pcts.len);
        } else if (cores_now.n > 0) {
            app.core_count = cores_now.n;
        }
        app.core_prev = cores_now;

        var cibuf: [4096]u8 = undefined;
        if (sysmon.readStack("/proc/cpuinfo", &cibuf)) |ci| {
            app.cpu_ghz = if (stats.parseCpuMhz(ci)) |mhz| mhz / 1000.0 else null;
        }
        var lbuf: [128]u8 = undefined;
        if (sysmon.readStack("/proc/loadavg", &lbuf)) |lt| {
            var lf: [32]u8 = undefined;
            app.load_text.set(stats.parseLoadAvg(lt, &lf));
        }
        var ubuf: [32]u8 = undefined;
        app.uptime_text.set(stats.formatUptime(&ubuf));

        if (stats.Memory.parse(sysmon.readStack("/proc/meminfo", &mbuf) orelse "")) |m| {
            app.usage.memory = m.usedPercent();
            app.memory_history.push(app.usage.memory / 100);
            const used: f64 = @floatFromInt(m.total_kib -| m.available_kib);
            const total: f64 = @floatFromInt(m.total_kib);
            app.memory_text.fmt("{d:.1} / {d:.1} GiB", .{ used / 1048576, total / 1048576 });
            app.swap_pct = m.swapUsedPercent();
            if (m.swap_total_kib > 0) {
                const su: f64 = @as(f64, @floatFromInt(m.swapUsedKib())) / 1048576;
                const st: f64 = @as(f64, @floatFromInt(m.swap_total_kib)) / 1048576;
                app.swap_text.fmt("Swap {d:.1}/{d:.1}G", .{ su, st });
            } else {
                const c_gib: f64 = @as(f64, @floatFromInt(m.cached_kib +| m.buffers_kib)) / 1048576;
                var cache_buf: [40]u8 = undefined;
                app.swap_text.set(i18n.print(&cache_buf, "center.system.cache", .{c_gib}));
            }
        }
        if (app.cpu_temp_len > 0) {
            var pb: [100]u8 = undefined;
            const tp = app.cpu_temp_path[0..app.cpu_temp_len];
            if (std.fmt.bufPrintSentinel(&pb, "{s}", .{tp}, 0)) |p| {
                app.usage.cpu_temp = stats.cpuTemperature(sysmon.readStack(p, &tbuf) orelse "");
            } else |_| {}
        }

        var nbuf: [2048]u8 = undefined;
        if (sysmon.readStack("/proc/net/dev", &nbuf)) |nt| {
            const cur = stats.NetTotals.parse(nt);
            const dt_ns: u64 = @intFromFloat(dt_s * std.time.ns_per_s);
            const rate = if (app.net_prev) |prev| sysmon.netRate(prev, cur, dt_ns) else null;
            if (rate) |r| {
                app.net_rx_bps, app.net_tx_bps = r;
                const rx_f: f32 = @floatFromInt(app.net_rx_bps);
                app.net_peak_bps = @max(@as(f32, 64 * 1024), @max(app.net_peak_bps * 0.92, rx_f));
                app.net_history.push(std.math.clamp(rx_f / app.net_peak_bps, 0, 1));
            }
            app.net_prev = cur;
        }
        var dbuf: [4096]u8 = undefined;
        if (sysmon.readStack("/proc/diskstats", &dbuf)) |ds| {
            const cur = stats.DiskTotals.parse(ds);
            if (app.disk_prev) |prev| {
                const dr: f64 = @floatFromInt(cur.read_bytes -| prev.read_bytes);
                const dw: f64 = @floatFromInt(cur.write_bytes -| prev.write_bytes);
                app.disk_r_bps = @intFromFloat(dr / dt_s);
                app.disk_w_bps = @intFromFloat(dw / dt_s);
            }
            app.disk_prev = cur;
        }
        app.root_mount = stats.statMount("/");
        app.home_mount = null;
        if (app.root_mount) |rm| {
            if (stats.statMount("/home")) |hm| {
                const same_sz = @abs(hm.total_gib - rm.total_gib) < 0.5 and
                    @abs(hm.used_gib - rm.used_gib) < 0.5;
                if (hm.fsid != rm.fsid and !same_sz) app.home_mount = hm;
            }
        }
        if (app.tab == .system) if (app.cpu_prev) |cp| {
            stats.sampleAllTopProcs(
                &app.proc_tracker,
                cp.total,
                now_ns,
                &app.top_procs_all,
                &app.top_proc_ns,
            );
        };

        app.usage.gpu = null;
        app.usage.vram = null;
        app.usage.gpu_temp = null;
        app.gpu_power_w = null;
        const g = app.selectedGpu() orelse return;
        const gs = sysmon.sampleCardGpu(g.name());
        app.usage.gpu = gs.busy;
        app.usage.vram = if (app.show_vram) gs.vram_pct else null;
        app.usage.gpu_temp = gs.temp;
        app.gpu_power_w = gs.power_w;
        app.vram_used = if (app.show_vram) gs.vram_used else 0;
        app.vram_total = if (app.show_vram) gs.vram_total else 0;
        if (gs.busy) |bv| app.gpu_history.push(bv / 100.0);
    }

    pub fn refreshWeather(app: *App, force: bool) void {
        if (app.weather_pending and !force) return;
        if (app.values.city.len == 0 and app.values.latitude == null) {
            app.weather_error = @tagName(WeatherError.no_city);
            return;
        }
        app.weather_pending = true;
        app.weather_at = app.now_s;
        app.worker.submit(.{ .weather = .{
            .city = app.values.city,
            .latitude = app.values.latitude,
            .longitude = app.values.longitude,
            .fahrenheit = app.values.unit == .fahrenheit,
            .lang = i18n.lang,
        } });
    }

    fn wallpaperDirs(app: *App, out: *[settings.max_dirs + 2][]const u8) [][]const u8 {
        var n: usize = 0;
        if (std.fs.path.dirname(app.current_wallpaper.items)) |d| {
            out[n] = d;
            n += 1;
        }
        if (n == 0 or !std.mem.eql(u8, out[0], builtin_dir)) {
            out[n] = builtin_dir;
            n += 1;
        }
        for (app.values.dirSlice()) |*d| {
            out[n] = d.slice();
            n += 1;
        }
        return out[0..n];
    }

    fn scanWallpapers(app: *App) void {
        var dirs: [settings.max_dirs + 2][]const u8 = undefined;
        app.worker.submit(.{ .wallpapers = .{ .dirs = app.wallpaperDirs(&dirs) } });
    }

    fn setCurrentWallpaper(app: *App, path: []const u8) void {
        app.current_wallpaper.clearRetainingCapacity();
        app.current_wallpaper.ensureUnusedCapacity(app.gpa, path.len) catch return;
        const dst = app.current_wallpaper.unusedCapacitySlice()[0..path.len];
        var w = std.Io.Writer.fixed(dst);
        w.writeAll(path) catch return;
        app.current_wallpaper.items.len = path.len;
    }

    fn readCurrentWallpaper(app: *App) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const toml_parts = &.{ app.config_dir, config_mod.dir_name, config_mod.file_name };
        if (core_files.joinZ(a, toml_parts)) |shell_toml| {
            if (core_files.readPath(a, shell_toml, 1 << 20)) |text| {
                var err: config_mod.Error = .{};
                if (config_mod.parse(text, &err)) |cfg| {
                    const dp = cfg.desktop.dynamic_path.slice();
                    if (cfg.desktop.dynamic_wallpaper and dp.len > 0) {
                        app.setCurrentWallpaper(dp);
                        return;
                    }
                } else |_| {}
            }
        }
        if (core_files.joinZ(a, &.{ app.config_dir, wall_service.cosmic_path })) |cp| {
            if (core_files.readPath(a, cp, 1 << 20)) |text| {
                if (wall_service.sourcePath(text)) |path| {
                    app.setCurrentWallpaper(path);
                    return;
                }
            }
        }
        switch (wall_service.readSource(a)) {
            .path => |p| app.setCurrentWallpaper(p),
            else => {},
        }
    }

    fn writeDynamicWallpaperConfig(app: *App, enabled: bool, video_path: ?[]const u8) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const toml_parts = &.{ app.config_dir, config_mod.dir_name, config_mod.file_name };
        const shell_toml = core_files.joinZ(a, toml_parts) orelse return;
        const old: []const u8 = core_files.readPath(a, shell_toml, 1 << 20) orelse "";
        // i18n: data
        const base: []const u8 = if (old.len == 0) "# Calico 外壳的设置。\nversion = 1\n" else old;
        const en = if (enabled) "true" else "false";
        var next = config_mod.setValue(a, base, "desktop", "dynamic_wallpaper", en) catch return;
        if (video_path) |vp| {
            const quoted = config_mod.quote(a, vp) catch return;
            next = config_mod.setValue(a, next, "desktop", "dynamic_path", quoted) catch return;
        }
        if (std.fs.path.dirname(shell_toml)) |dir| _ = core_files.makePath(dir);
        _ = core_files.writeAtomic(shell_toml, next);
    }

    fn setWallpaper(app: *App, path: []const u8) void {
        if (wall_service.isVideoPath(path)) {
            app.writeDynamicWallpaperConfig(true, path);
            app.setCurrentWallpaper(path);
            return;
        }
        app.writeDynamicWallpaperConfig(false, null);
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var stored = false;
        if (app.config_dir.len > 0) {
            if (core_files.joinZ(a, &.{ app.config_dir, wall_service.cosmic_path })) |cp| {
                stored = wall_service.writePathConfig(a, cp, path);
            }
        }
        if (!stored) _ = wall_service.store(a, path);
        app.setCurrentWallpaper(path);
    }

    fn keyFor(a: std.mem.Allocator, prefix: []const u8, path: []const u8) ![]const u8 {
        return std.fmt.allocPrint(a, "{s}:{x:0>16}", .{ prefix, std.hash.Wyhash.hash(0, path) });
    }

    /// Request a picture. With a null job, only store the key (the caller
    /// has the picture already).
    fn want(app: *App, key: []const u8, job: ?worker_mod.Job) []const u8 {
        if (app.requested.getKey(key)) |stored| return stored;
        const stored = app.key_arena.allocator().dupe(u8, key) catch return key;
        app.requested.put(app.gpa, stored, {}) catch return key;
        if (job) |j| app.worker.submit(j);
        return stored;
    }

    /// A picture marked ready is not on the canvas (a new canvas, or zui
    /// removed it): request it again.
    pub fn forgetPicture(app: *App, key: []const u8) void {
        if (!app.ready.contains(key)) return;
        _ = app.ready.remove(key);
        _ = app.requested.remove(key);
    }

    pub fn popPicture(app: *App) ?*Result {
        if (app.pictures.items.len == 0) return null;
        return app.pictures.orderedRemove(0);
    }

    /// Keep the encoded bytes of a new cover (moved out of the Result).
    fn keepCover(app: *App, r: *Result) void {
        const kept = r.kept orelse return;
        const p = r.value.picture;
        if (!std.mem.startsWith(u8, p.key, "art:") or p.key.len > 24) return;
        if (app.cover_arena) |*old| old.deinit();
        app.cover_arena = kept;
        r.kept = null;
        app.cover_bytes = p.encoded;
        app.cover_key.set(p.key);
    }

    /// The encoded cover of the current track, when the app keeps it and the
    /// canvas does not have it ready.
    pub fn coverToPrime(app: *const App) ?[]const u8 {
        if (app.art_key.len == 0 or app.cover_bytes.len == 0) return null;
        if (!std.mem.eql(u8, app.art_key.slice(), app.cover_key.slice())) return null;
        if (app.ready.contains(app.art_key.slice())) return null;
        return app.cover_bytes;
    }

    /// The view uploaded the cover itself (see coverToPrime).
    pub fn markCoverReady(app: *App) void {
        const key = app.art_key.slice();
        const stored = app.want(key, null);
        if (stored.ptr == key.ptr) return; // out of memory
        app.ready.put(app.gpa, stored, {}) catch {};
    }

    /// The art key that the page shows. While the art of a new track loads,
    /// the last ready art stays, so the cover does not blink.
    fn artOnScreen(app: *App) ?[]const u8 {
        const key = app.art_key.slice();
        if (key.len == 0) return null;
        if (app.ready.contains(key)) {
            app.art_shown.set(key);
            return key;
        }
        if (app.art_missing == app.art_url_hash) return null;
        const last = app.art_shown.slice();
        if (last.len > 0 and app.ready.contains(last)) return last;
        return null;
    }

    pub fn markPictureUploaded(app: *App, r: *Result) void {
        const key = r.value.picture.key;
        if (app.requested.getKey(key)) |stored| app.ready.put(app.gpa, stored, {}) catch {};
        worker_mod.release(app.gpa, r);
    }

    pub fn onWallpaperScrollPx(app: *App, dy_px: f32, nav_top: bool) Effect {
        const wm = layout.wallpaperMetrics(nav_top, app.wallpaperList().len);
        const next = std.math.clamp(app.wallpaper_scroll + dy_px, 0, wm.max_scroll);
        if (@abs(next - app.wallpaper_scroll) < 0.1) return .{};
        app.wallpaper_scroll = next;
        app.wallpaper_scroll_target = next;
        return .{ .rebuild = true };
    }

    pub fn onWallpaperWheelPx(app: *App, dy_px: f32, nav_top: bool) Effect {
        const wm = layout.wallpaperMetrics(nav_top, app.wallpaperList().len);
        const next = std.math.clamp(app.wallpaper_scroll_target + dy_px, 0, wm.max_scroll);
        if (@abs(next - app.wallpaper_scroll_target) < 0.1) return .{};
        app.wallpaper_scroll_target = next;
        return .{ .rebuild = true };
    }

    pub fn setWallpaperScrollFrac(app: *App, frac: f32, nav_top: bool) Effect {
        const wm = layout.wallpaperMetrics(nav_top, app.wallpaperList().len);
        const next = std.math.clamp(frac, 0, 1) * wm.max_scroll;
        if (@abs(next - app.wallpaper_scroll) < 0.1) return .{};
        app.wallpaper_scroll = next;
        app.wallpaper_scroll_target = next;
        return .{ .rebuild = true };
    }

    pub fn onWorker(app: *App) Effect {
        app.worker.drain();
        var effect: Effect = .{};
        while (app.worker.take()) |r| {
            effect.rebuild = true;
            switch (r.value) {
                .weather => |w| {
                    app.weather_pending = false;
                    app.weather_error = "";
                    if (w.geocoded) {
                        app.values.latitude = w.latitude;
                        app.values.longitude = w.longitude;
                        app.values.place.set(w.place);
                        app.saveSettings();
                    }
                    if (app.weather_result) |old| worker_mod.release(app.gpa, old);
                    app.weather_result = r;
                },
                .weather_error => |e| {
                    app.weather_pending = false;
                    const why: WeatherError = if (std.mem.eql(
                        u8,
                        e,
                        "CityNotFound",
                    )) .city_not_found else if (std.mem.eql(
                        u8,
                        e,
                        "HttpFailed",
                    )) .network_failed else .failed;
                    app.weather_error = @tagName(why);
                    worker_mod.release(app.gpa, r);
                },
                .wallpapers => |list| {
                    if (app.wallpaper_result) |old| worker_mod.release(app.gpa, old);
                    app.wallpaper_result = r;
                    const a = r.arena.allocator();
                    app.wallpaper_paths = list;
                    app.wallpaper_keys = a.alloc([]const u8, list.len) catch &.{};
                    app.wallpaper_is_video = a.alloc(bool, list.len) catch &.{};
                    app.wallpaper_names = a.alloc([]const u8, list.len) catch &.{};
                    for (list, 0..) |p, idx| {
                        const is_vid = wall_service.isVideoPath(p);
                        const pref = if (is_vid) "vid" else "wp";
                        if (idx < app.wallpaper_keys.len) {
                            app.wallpaper_keys[idx] = keyFor(a, pref, p) catch "";
                        }
                        if (idx < app.wallpaper_is_video.len) app.wallpaper_is_video[idx] = is_vid;
                        if (idx < app.wallpaper_names.len) {
                            app.wallpaper_names[idx] = std.fs.path.basename(p);
                        }
                    }
                    const wm = layout.wallpaperMetrics(false, app.wallpaper_paths.len);
                    app.wallpaper_scroll = std.math.clamp(app.wallpaper_scroll, 0, wm.max_scroll);
                    app.wallpaper_scroll_target = std.math.clamp(
                        app.wallpaper_scroll_target,
                        0,
                        wm.max_scroll,
                    );
                    const pre_n = @min(list.len, 64);
                    for (list[0..pre_n], app.wallpaper_keys[0..pre_n]) |p, k| {
                        const job: worker_mod.Job = .{ .picture = .{
                            .path = p,
                            .key = k,
                            .width = worker_mod.thumb_width,
                        } };
                        _ = app.want(k, job);
                    }
                },
                .picture => |p| {
                    app.keepCover(r);
                    // Cover art goes first: the next frame uploads it before
                    // thumbnails, so its upload is not deferred.
                    const art = std.mem.startsWith(u8, p.key, "art:");
                    const at: usize = if (art) 0 else app.pictures.items.len;
                    app.pictures.insert(app.gpa, at, r) catch worker_mod.release(app.gpa, r);
                },
                .art_missing => |h| {
                    app.art_missing = h;
                    worker_mod.release(app.gpa, r);
                },
                .media => |m| {
                    if (app.media_result) |old| worker_mod.release(app.gpa, old);
                    app.media_result = r;
                    app.media_at_ns = loop_mod.nowNs();
                    app.updateLyrics(m);
                    app.updateArt(m);
                    // The media tab is wide when the track has no lyrics.
                    const wide = app.lyric_lines.len == 0;
                    if (app.media_wide) |was| {
                        if (was != wide and app.visible and app.tab == .media) effect.fade = true;
                    }
                    app.media_wide = wide;
                },
            }
        }
        return effect;
    }

    fn updateLyrics(app: *App, m: media.Snapshot) void {
        var h = std.hash.Wyhash.init(0);
        h.update(m.title);
        h.update(m.lyrics);
        const key = h.final();
        if (key == app.lyric_key) return;
        app.lyric_key = key;
        _ = app.lyric_arena.reset(.{ .retain_with_limit = 4 << 10 });
        const a = app.lyric_arena.allocator();
        app.lyric_lines = lyrics.parse(a, a.dupe(u8, m.lyrics) catch "") catch &.{};
        app.lyric_texts = a.alloc([]const u8, app.lyric_lines.len) catch &.{};
        for (app.lyric_texts, app.lyric_lines) |*t, l| t.* = l.text;
    }

    fn updateArt(app: *App, m: media.Snapshot) void {
        if (m.art_url.len == 0) {
            app.art_url_hash = 0;
            app.art_key.len = 0;
            return;
        }
        const h = std.hash.Wyhash.hash(1, m.art_url);
        if (h == app.art_url_hash) return;
        app.art_url_hash = h;
        app.art_key.fmt("art:{x:0>16}", .{h});
        const key = app.art_key.slice();
        _ = app.want(key, .{ .art = .{ .url = m.art_url, .key = key, .mpd = app.mediaConfig() } });
    }

    fn elapsedMs(app: *const App, m: media.Snapshot) u64 {
        if (!m.playing) return m.elapsed_ms;
        const extra = (loop_mod.nowNs() -| app.media_at_ns) / std.time.ns_per_ms;
        return @min(m.length_ms, m.elapsed_ms + extra);
    }

    fn mediaSnapshot(app: *const App) ?media.Snapshot {
        const r = app.media_result orelse return null;
        const m = r.value.media;
        if (m.source == .none or m.title.len == 0) return null;
        return m;
    }

    fn command(app: *App, kind: @FieldType(media.Command, "kind"), value_ms: u64, on: bool) void {
        const m = app.mediaSnapshot() orelse return;
        app.worker.submit(.{ .media_command = .{ .config = app.mediaConfig(), .command = .{
            .kind = kind,
            .source = m.source,
            .bus = m.bus,
            .track = m.track,
            .value_ms = value_ms,
            .on = on,
            .playing = m.playing,
        } } });
    }

    fn shownTabs(app: *const App, out: *[6]layout.Tab) []layout.Tab {
        var n: usize = 0;
        for (std.enums.values(layout.Tab)) |t| if (app.values.shown(t)) {
            out[n] = t;
            n += 1;
        };
        return out[0..n];
    }

    pub fn switchTab(app: *App, to: layout.Tab) Effect {
        if (to == app.tab) return .{};
        const slide: i8 = if (@backingInt(to) > @backingInt(app.tab)) 1 else -1;
        app.tab = to;
        app.sys_proc_menu = false;
        if (to == .system and app.top_proc_ns[0] == 0) app.sample();
        return .{ .rebuild = true, .slide = slide };
    }

    pub fn stepTab(app: *App, delta: i32) Effect {
        if (app.bare) return .{};
        var tabs: [6]layout.Tab = undefined;
        const list = app.shownTabs(&tabs);
        for (list, 0..) |t, i| if (t == app.tab) {
            const next = @as(i32, @intCast(i)) + delta;
            if (next < 0 or next >= list.len) return .{};
            return app.switchTab(list[@intCast(next)]);
        };
        return .{};
    }

    /// Wheel steps (positive: down) at a point of the popup.
    /// Media page and media card: volume. Wallpapers: page. Calendar: month.
    pub fn onScroll(app: *App, point: [2]f32, steps: i32) Effect {
        if (steps == 0) return .{};
        const nav_top = false;
        switch (app.tab) {
            .media, .overview => {
                const area = if (app.tab == .media)
                    layout.pageArea(nav_top, app.bare)
                else
                    layout.mediaCardRect(nav_top);
                if (!area.contains(point)) return .{};
                const m = app.mediaSnapshot() orelse return .{};
                const now: i32 = m.volume orelse return .{};
                const next: i32 = std.math.clamp(now - 5 * steps, 0, 100);
                if (next == now) return .{};
                app.command(.volume, @intCast(next), false);
                return .{};
            },
            .wallpapers => return app.onWallpaperWheelPx(
                @as(f32, @floatFromInt(steps)) * 72.0,
                nav_top,
            ),
            .calendar => {
                const dir: i32 = if (steps > 0) 1 else -1;
                switch (app.cal_view) {
                    .days => app.month = app.month.shift(dir),
                    .months => app.month = calendar.Month.of(app.month.year + dir, app.month.month),
                    .years => app.cal_decade_start += dir * 12,
                }
            },
            else => return .{},
        }
        return .{ .rebuild = true };
    }

    pub fn onHover(app: *App, action: ?layout.Action) Effect {
        const same = if (app.hover) |h| (action != null and h.eql(action.?)) else action == null;
        if (same) return .{};
        app.hover = action;
        return .{ .rebuild = true };
    }

    pub fn onAction(app: *App, hit: layout.Hit, point: [2]f32) Effect {
        const action = hit.action;
        const i = action.index;
        if (action.kind != .sys_proc_sort and action.kind != .sys_proc_pick) {
            app.sys_proc_menu = false;
        }
        switch (action.kind) {
            .none => return .{},
            .tab => return app.switchTab(@fromBackingInt(@intCast(i))),
            .play_pause => app.command(.play_pause, 0, false),
            .next => app.command(.next, 0, false),
            .previous => app.command(.previous, 0, false),
            .shuffle => if (app.mediaSnapshot()) |m| app.command(.shuffle, 0, !m.shuffle),
            .repeat => if (app.mediaSnapshot()) |m| app.command(.repeat, 0, !m.repeat),
            .seek => if (app.mediaSnapshot()) |m| {
                const f = std.math.clamp((point[0] - hit.rect.x) / @max(1, hit.rect.w), 0, 1);
                app.command(.seek, @intFromFloat(@as(f64, @floatFromInt(m.length_ms)) * f), false);
            },
            .player_next => {},
            .wallpaper => app.chooseWallpaper(i),
            .wallpaper_previous, .wallpaper_next => app.stepWallpaper(if (action.kind == .wallpaper_next) 1 else -1),
            .page_previous => {
                const wm = layout.wallpaperMetrics(false, app.wallpaperList().len);
                app.wallpaper_scroll_target = std.math.clamp(
                    app.wallpaper_scroll_target - wm.grid.h,
                    0,
                    wm.max_scroll,
                );
            },
            .page_next => {
                const wm = layout.wallpaperMetrics(false, app.wallpaperList().len);
                app.wallpaper_scroll_target = std.math.clamp(
                    app.wallpaper_scroll_target + wm.grid.h,
                    0,
                    wm.max_scroll,
                );
            },
            .wall_scroll => {
                const f = std.math.clamp((point[1] - hit.rect.y) / @max(1, hit.rect.h), 0, 1);
                _ = app.setWallpaperScrollFrac(f, false);
            },
            .month_previous => switch (app.cal_view) {
                .days => app.month = app.month.shift(-1),
                .months => app.month = calendar.Month.of(app.month.year - 1, app.month.month),
                .years => app.cal_decade_start -= 12,
            },
            .month_next => switch (app.cal_view) {
                .days => app.month = app.month.shift(1),
                .months => app.month = calendar.Month.of(app.month.year + 1, app.month.month),
                .years => app.cal_decade_start += 12,
            },
            .month_today => {
                app.selected_date = app.today;
                app.month = calendar.Month.of(app.today.year, app.today.month);
                app.cal_view = .days;
                app.cal_decade_start = decadeStart(app.today.year);
            },
            .cal_day => if (i < 42) {
                const info = layout.cellDate(app.month, i);
                app.selected_date = info.date;
                if (!info.in_month) app.month = calendar.Month.of(info.date.year, info.date.month);
            },
            .cal_header => switch (app.cal_view) {
                .days => app.cal_view = .months,
                .months => {
                    app.cal_decade_start = decadeStart(app.month.year);
                    app.cal_view = .years;
                },
                .years => {},
            },
            .cal_month_pick => if (i >= 1 and i <= 12) {
                app.month = calendar.Month.of(app.month.year, @intCast(i));
                app.cal_view = .days;
            },
            .cal_year_pick => if (i < 12) {
                const yr = app.cal_decade_start + @as(i32, @intCast(i));
                app.month = calendar.Month.of(yr, app.month.month);
                app.cal_view = .months;
            },
            .open_github => return .{ .open_github = true },
            .sys_cpu_mode => app.sys_per_core = !app.sys_per_core,
            .sys_proc_sort => {
                app.sys_proc_menu = !app.sys_proc_menu;
                if (app.top_proc_ns[0] == 0) app.sample();
            },
            .sys_proc_pick => {
                const idx: u8 = @intCast(@min(i, stats.proc_cat_count - 1));
                app.sys_proc_sort = @fromBackingInt(@intCast(idx));
                app.sys_proc_menu = false;
            },
            .weather_refresh => app.refreshWeather(true),
            .open_settings => return .{ .close = true, .open_settings = @intCast(i) },
        }
        return .{ .rebuild = true };
    }

    fn wallpaperList(app: *const App) []const []const u8 {
        if (app.wallpaper_result == null) return &.{};
        return app.wallpaper_paths;
    }

    fn currentIndex(app: *const App) ?usize {
        for (app.wallpaperList(), 0..) |p, i| if (std.mem.eql(u8, p, app.current_wallpaper.items)) return i;
        return null;
    }

    fn chooseWallpaper(app: *App, index: usize) void {
        const list = app.wallpaperList();
        if (index >= list.len) return;
        app.setWallpaper(list[index]);
    }

    fn stepWallpaper(app: *App, delta: i32) void {
        const list = app.wallpaperList();
        if (list.len == 0) return;
        const cur: i32 = @intCast(app.currentIndex() orelse 0);
        const n: i32 = @intCast(list.len);
        app.chooseWallpaper(@intCast(@mod(cur + delta, n)));
    }

    pub const Key = enum { escape, enter, backspace, left, right, other };

    pub fn onKey(app: *App, key: Key, _: []const u8) Effect {
        return switch (key) {
            .escape => .{ .close = true },
            .left => app.stepTab(-1),
            .right => app.stepTab(1),
            else => .{},
        };
    }

    pub fn model(app: *App, a: std.mem.Allocator) layout.Model {
        var m: layout.Model = .{
            .clock = app.clock.slice(),
            .date = todayText(a, app.today),
            .user = app.user,
            .today = app.today,
            .selected_date = app.selected_date,
            .month = app.month,
            .cal_view = app.cal_view,
            .cal_decade_start = app.cal_decade_start,
            .unit = if (app.values.unit == .celsius) "°" else "°F",
            .usage = app.usage,
            .hover = app.hover,
            .bare = app.bare,
        };
        const tabs = a.create([6]layout.Tab) catch unreachable;
        m.tabs = app.shownTabs(tabs);
        m.usage.cpu_model = app.cpu_model.slice();
        m.usage.cpu_cores = app.core_count;
        m.usage.cpu_ghz = app.cpu_ghz;
        m.usage.load_text = app.load_text.slice();
        m.usage.uptime_text = app.uptime_text.slice();
        m.usage.memory_text = app.memory_text.slice();
        m.usage.swap_pct = app.swap_pct;
        m.usage.swap_text = app.swap_text.slice();
        m.usage.gpu_power_w = app.gpu_power_w;
        m.usage.per_core = app.sys_per_core;
        m.usage.proc_by_mem = app.sys_proc_sort == .memory;
        m.usage.proc_sort = @backingInt(app.sys_proc_sort);
        m.usage.proc_menu_open = app.sys_proc_menu;
        var rbuf: [24]u8 = undefined;
        m.usage.net_rx_text = fmtArena(a, "{s}", .{stats.formatRate(&rbuf, app.net_rx_bps)});
        m.usage.net_tx_text = fmtArena(a, "{s}", .{stats.formatRate(&rbuf, app.net_tx_bps)});
        m.usage.disk_r_text = fmtArena(a, "{s}", .{stats.formatRate(&rbuf, app.disk_r_bps)});
        m.usage.disk_w_text = fmtArena(a, "{s}", .{stats.formatRate(&rbuf, app.disk_w_bps)});
        if (app.root_mount) |rm| {
            m.usage.root_pct = rm.pct;
            m.usage.root_text = fmtArena(a, "{d:.0}/{d:.0}G", .{ rm.used_gib, rm.total_gib });
        }
        if (app.home_mount) |hm| {
            m.usage.home_pct = hm.pct;
            m.usage.home_text = fmtArena(a, "{d:.0}/{d:.0}G", .{ hm.used_gib, hm.total_gib });
        }
        if (app.vram_total > 0) {
            const gib = 1024.0 * 1024.0 * 1024.0;
            const vu = @as(f64, @floatFromInt(app.vram_used)) / gib;
            const vt = @as(f64, @floatFromInt(app.vram_total)) / gib;
            m.usage.vram_text = fmtArena(a, "{d:.1} / {d:.0} GiB", .{ vu, vt });
        }
        if (app.selectedGpu()) |g| {
            const drv = g.driver[0..g.driver_len];
            m.usage.gpu_name = if (std.mem.eql(u8, drv, "amdgpu"))
                "AMD Radeon"
            else if (std.mem.eql(u8, drv, "nvidia"))
                "NVIDIA GPU"
            else if (std.mem.eql(u8, drv, "xe") or std.mem.eql(u8, drv, "i915"))
                "Intel Graphics"
            else if (drv.len > 0)
                drv
            else
                g.name();
        }
        const cpu_values = a.alloc(f32, 120) catch unreachable;
        m.cpu_history = app.cpu_history.ordered(cpu_values);
        const mem_values = a.alloc(f32, 120) catch unreachable;
        m.memory_history = app.memory_history.ordered(mem_values);
        const gpu_values = a.alloc(f32, 120) catch unreachable;
        m.gpu_history = app.gpu_history.ordered(gpu_values);
        const net_values = a.alloc(f32, 120) catch unreachable;
        m.net_history = app.net_history.ordered(net_values);
        m.core_usages = app.core_usages[0..app.core_count];
        const cat = @backingInt(app.sys_proc_sort);
        const pcount = app.top_proc_ns[cat];
        if (pcount > 0) if (a.alloc(layout.ProcItem, pcount)) |plist| {
            const src_arr = &app.top_procs_all[cat];
            const max_mem: f32 = if (src_arr[0].mem_kib > 0)
                @floatFromInt(src_arr[0].mem_kib)
            else
                1;
            const max_vram: f32 = if (src_arr[0].vram_kib > 0)
                @floatFromInt(src_arr[0].vram_kib)
            else
                1;
            const max_disk: f32 = if (src_arr[0].disk_bps > 0)
                @floatFromInt(src_arr[0].disk_bps)
            else if (src_arr[0].io_total_bytes > 0)
                @floatFromInt(src_arr[0].io_total_bytes)
            else
                1;
            for (plist, 0..) |*dst, pi| {
                const src = &src_arr[pi];
                var b1: [20]u8 = undefined;
                var b2: [20]u8 = undefined;
                var val: []const u8 = "";
                var sub: []const u8 = "";
                var frac: f32 = 0;
                switch (app.sys_proc_sort) {
                    .cpu => {
                        val = fmtArena(a, "{d:.1}%", .{src.cpu_pct});
                        sub = fmtArena(a, "{s}", .{stats.formatMemKib(&b1, src.mem_kib)});
                        frac = std.math.clamp(src.cpu_pct / 100.0, 0, 1);
                    },
                    .memory => {
                        val = fmtArena(a, "{s}", .{stats.formatMemKib(&b1, src.mem_kib)});
                        sub = fmtArena(a, "{d:.1}%", .{src.cpu_pct});
                        frac = @as(f32, @floatFromInt(src.mem_kib)) / max_mem;
                    },
                    .gpu => {
                        val = fmtArena(a, "{s}", .{stats.formatMemKib(&b1, src.vram_kib)});
                        sub = if (src.gpu_pct >= 0.1)
                            fmtArena(a, "{d:.1}%", .{src.gpu_pct})
                        else
                            "—";
                        frac = if (src.gpu_pct >= 0.5)
                            std.math.clamp(src.gpu_pct / 100.0, 0, 1)
                        else
                            @as(f32, @floatFromInt(src.vram_kib)) / max_vram;
                    },
                    .disk => {
                        if (src.disk_bps > 0) {
                            val = fmtArena(a, "{s}", .{stats.formatRate(&b1, src.disk_bps)});
                            const tot_kib = src.io_total_bytes / 1024;
                            sub = fmtArena(a, "{s}", .{stats.formatMemKib(&b2, tot_kib)});
                            frac = @as(f32, @floatFromInt(src.disk_bps)) / max_disk;
                        } else {
                            const tot_kib = src.io_total_bytes / 1024;
                            val = fmtArena(a, "{s}", .{stats.formatMemKib(&b1, tot_kib)});
                            sub = "—";
                            frac = @as(f32, @floatFromInt(src.io_total_bytes)) / max_disk;
                        }
                    },
                }
                dst.* = .{
                    .name = src.nameSlice(),
                    .pid = src.pid,
                    .value = val,
                    .sub = sub,
                    .frac = frac,
                };
            }
            m.top_procs = plist;
        } else |_| {};
        if (app.weather_result) |r| {
            const w = r.value.weather;
            const sky = weather.sky(w.code);
            const days = a.alloc(layout.Day, w.days.len) catch unreachable;
            for (days, w.days, 0..) |*d, src, k| d.* = .{
                .name = if (k == 0) i18n.t("center.day.today") else dayName(a, src.date),
                .icon = iconFor(weather.sky(src.code)),
                .high = src.high,
                .low = src.low,
            };
            m.weather = .{
                .temperature = w.temperature,
                .apparent = w.apparent,
                .humidity = w.humidity,
                .wind = w.wind,
                .label = weather.label(sky),
                .icon = iconFor(sky),
                .high = if (w.days.len > 0) w.days[0].high else w.temperature,
                .low = if (w.days.len > 0) w.days[0].low else w.temperature,
                .place = if (app.values.place.len > 0) app.values.place.slice() else w.place,
                .updated = "Open-Meteo",
                .details = w.details,
                .days = days,
            };
        }
        m.weather_status = if (app.weather_pending)
            i18n.t("center.weather.updating")
        else
            weatherErrorText(app.weather_error);
        const list = app.wallpaperList();
        m.wallpapers = app.wallpaper_keys;
        m.wallpaper_is_video = app.wallpaper_is_video;
        m.wallpaper_names = app.wallpaper_names;
        m.current_wallpaper = app.currentIndex();
        m.wallpaper_page = app.wallpaper_page;
        m.wallpaper_scroll = app.wallpaper_scroll;
        m.wallpaper_dir = std.fs.path.dirname(app.current_wallpaper.items) orelse "";
        if (app.tab == .wallpapers and list.len > 0) {
            const wm = layout.wallpaperMetrics(false, list.len);
            const lo_sy = std.math.clamp(
                @min(app.wallpaper_scroll, app.wallpaper_scroll_target),
                0,
                wm.max_scroll,
            );
            const hi_sy = std.math.clamp(
                @max(app.wallpaper_scroll, app.wallpaper_scroll_target),
                0,
                wm.max_scroll,
            );
            const fr: usize = @as(usize, @intFromFloat(@floor(lo_sy / wm.stride))) -| 2;
            const ceil_r: usize = @intFromFloat(@ceil((hi_sy + wm.grid.h) / wm.stride));
            const lr = @min(wm.total_rows, ceil_r + 3);
            const vis_start = fr * 4;
            const vis_end = @min(list.len, lr * 4);
            for (list[vis_start..vis_end], app.wallpaper_keys[vis_start..vis_end]) |p, k| {
                const job: worker_mod.Job = .{ .picture = .{
                    .path = p,
                    .key = k,
                    .width = worker_mod.thumb_width,
                } };
                _ = app.want(k, job);
            }
        }
        if (app.current_wallpaper.items.len > 0) {
            const path = app.current_wallpaper.items;
            const hero = keyFor(a, "hero", path) catch "";
            const stored = app.want(hero, .{ .picture = .{ .path = path, .key = hero, .width = 720 } });
            if (app.ready.contains(stored)) m.wallpaper_key = stored;
        }
        if (app.media_result) |r| {
            const raw = r.value.media;
            m.mpd_status = mpdText(a, raw);
            m.mpd_ok = raw.mpd_state == .connected;
            if (raw.source == .mpris) m.idle_player = raw.player;
        }
        if (app.mediaSnapshot()) |s| {
            const elapsed = app.elapsedMs(s);
            m.media = .{
                .title = s.title,
                .artist = s.artist,
                .album = s.album,
                .player = s.player,
                .art_key = app.artOnScreen(),
                .position = if (s.length_ms > 0) @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(s.length_ms)) else 0,
                .elapsed = duration(a, elapsed),
                .length = duration(a, s.length_ms),
                .playing = s.playing,
                .shuffle = s.shuffle,
                .repeat = s.repeat,
                .volume = s.volume,
            };
            m.lyrics = .{
                .lines = app.lyric_texts,
                .current = if (lyrics.timed(app.lyric_lines))
                    lyrics.current(app.lyric_lines, @intCast(@min(elapsed, std.math.maxInt(u32))))
                else
                    null,
                .source = s.lyrics_source,
            };
        }
        return m;
    }
};

fn decadeStart(year: i32) i32 {
    return @divFloor(year, 10) * 10;
}

fn iconFor(s: weather.Sky) layout.Icon {
    return switch (s) {
        .clear => .sun,
        .partly_cloudy => .partly_cloudy,
        .cloudy, .unknown => .cloud,
        .fog => .fog,
        .drizzle, .rain, .showers => .rain,
        .snow => .snow,
        .thunder => .thunder,
    };
}

fn weatherErrorText(code: []const u8) []const u8 {
    const e = std.meta.stringToEnum(WeatherError, code) orelse return "";
    return switch (e) {
        .no_city => i18n.t("center.weather.no_city"),
        .city_not_found => i18n.t("center.weather.city_not_found"),
        .network_failed => i18n.t("center.weather.network_failed"),
        .failed => i18n.t("center.weather.failed"),
    };
}

/// The MPD state text of the media tab, for example "Connected 0.23.5".
fn mpdText(a: std.mem.Allocator, s: media.Snapshot) []const u8 {
    const buf = a.alloc(u8, 160) catch return "";
    return switch (s.mpd_state) {
        .off => i18n.t("center.media.mpd_off"),
        .connected => i18n.print(buf, "center.media.mpd_connected", .{s.mpd_status}),
        .failed => i18n.print(buf, "center.media.mpd_failed", .{s.mpd_status}),
    };
}

fn dayName(_: std.mem.Allocator, date: []const u8) []const u8 {
    if (date.len < 10) return date;
    const y = std.fmt.parseInt(i32, date[0..4], 10) catch return date;
    const mo = std.fmt.parseInt(u8, date[5..7], 10) catch return date;
    const d = std.fmt.parseInt(u8, date[8..10], 10) catch return date;
    const wd = calendar.weekdayMonday0(.{ .year = y, .month = mo, .day = d });
    return calendar.weekdayShort(wd);
}

/// "12月5日 星期六", "12月5日 土曜日", "Saturday, Dec 5".
fn todayText(a: std.mem.Allocator, today: calendar.Date) []const u8 {
    const buf = a.alloc(u8, 64) catch return "";
    return i18n.print(buf, "core.date.md_wdl", .{
        calendar.monthShort(today.month),
        today.day,
        calendar.weekdayLong(calendar.weekdayMonday0(today)),
    });
}

fn fmtArena(a: std.mem.Allocator, comptime f: []const u8, args: anytype) []const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    w.writer.print(f, args) catch return "";
    return w.written();
}

fn duration(a: std.mem.Allocator, ms: u64) []const u8 {
    const s = ms / 1000;
    var w: std.Io.Writer.Allocating = .init(a);
    w.writer.print("{d}:{d:0>2}", .{ s / 60, s % 60 }) catch return "";
    return w.written();
}
