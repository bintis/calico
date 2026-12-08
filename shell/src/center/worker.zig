// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The data threads of the center popup:
//! weather (curl), wallpaper scan, thumbnails, cover art, MPD and MPRIS.
//! Results go back to the shell loop through an eventfd. Ported from
//! applets/center/src/worker.zig.
const std = @import("std");
const Io = std.Io;
const weather = @import("weather.zig");
const i18n = @import("../core/i18n.zig");
const config_mod = @import("../core/config.zig");
const wall_service = @import("../services/wallpaper.zig");
const images = @import("../core/images.zig");
const files = @import("../core/files.zig");
const media = @import("media.zig");
const c = @import("c");

extern var environ: [*:null]?[*:0]u8;

pub const thumb_width = 256;

pub const Job = union(enum) {
    /// lang: the language of the place name that the city search returns.
    /// city: a value in the job, so the job keeps no pointer to the settings.
    weather: struct {
        city: config_mod.FixedPath,
        latitude: ?f64,
        longitude: ?f64,
        fahrenheit: bool,
        lang: i18n.Lang = .en,
    },
    wallpapers: struct { dirs: []const []const u8 },
    picture: struct { path: []const u8, key: []const u8, width: u32 },
    art: struct { url: []const u8, key: []const u8, mpd: media.Config = .{} },
    media: media.Config,
    media_command: struct { config: media.Config, command: media.Command },
};

pub const Day = struct { date: []const u8, code: u8, high: f32, low: f32 };
pub const WeatherOut = struct {
    place: []const u8,
    latitude: f64,
    longitude: f64,
    geocoded: bool,
    temperature: f32,
    apparent: f32,
    humidity: f32,
    wind: f32,
    code: u8,
    days: []const Day,
    /// The extra values of the weather page (null = not shown).
    details: weather.Details = .{},
};

pub const Value = union(enum) {
    weather: WeatherOut,
    weather_error: []const u8,
    wallpapers: []const []const u8,
    /// A decoded picture. For cover art, encoded holds the file bytes when
    /// the Result keeps them (see Result.kept); else it is empty.
    picture: struct { key: []const u8, image: images.Image, encoded: []const u8 = "" },
    /// The cover art of this URL is not available (no cover, read error).
    /// The value is the art URL hash (App.art_url_hash).
    art_missing: u64,
    media: media.Snapshot,
};

/// Largest encoded cover that a Result keeps for the next popup open.
pub const art_keep_max: usize = 512 << 10;

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: Value,
    /// Owns the encoded cover bytes (value.picture.encoded) apart from the
    /// decoded pixels, so the app can keep the small encoded file after it
    /// releases the pixels. The app takes it (sets it to null) or release()
    /// frees it.
    kept: ?std.heap.ArenaAllocator = null,
};

const Queued = struct { arena: std.heap.ArenaAllocator, job: Job };

const Lane = enum { general, pictures, media };

pub const Worker = struct {
    gpa: std.mem.Allocator,
    io: Io,
    cache_dir: []const u8,
    mutex: Io.Mutex = .init,
    wake: Io.Condition = .init,
    jobs: std.ArrayList(*Queued) = .empty,
    results: std.ArrayList(*Result) = .empty,
    event_fd: i32,
    stop: bool = false,
    /// Thread 0 takes every job except media, picture and art jobs. Thread 1
    /// takes only picture and art jobs (art first), so cover art does not
    /// wait for a weather request or a wallpaper scan. Thread 2 takes only
    /// media jobs (local MPD and D-Bus), so the media card does not wait for
    /// a weather request. Without thread 1 or 2, thread 0 also takes their jobs.
    threads: [3]?std.Thread = .{ null, null, null },
    media_lane: bool = false,
    picture_lane: bool = false,

    pub fn init(gpa: std.mem.Allocator, io: Io, cache_dir: []const u8) !*Worker {
        const fd = std.os.linux.eventfd(0, std.os.linux.EFD.CLOEXEC | std.os.linux.EFD.NONBLOCK);
        if (std.os.linux.errno(fd) != .SUCCESS) return error.EventFd;
        const w = try gpa.create(Worker);
        w.* = .{ .gpa = gpa, .io = io, .cache_dir = cache_dir, .event_fd = @intCast(fd) };
        w.threads[0] = try std.Thread.spawn(.{ .stack_size = 512 * 1024 }, run, .{ w, Lane.general });
        w.threads[1] = std.Thread.spawn(.{ .stack_size = 512 * 1024 }, run, .{ w, Lane.pictures }) catch null;
        w.threads[2] = std.Thread.spawn(.{ .stack_size = 512 * 1024 }, run, .{ w, Lane.media }) catch null;
        w.mutex.lockUncancelable(io);
        w.media_lane = w.threads[2] != null;
        w.picture_lane = w.threads[1] != null;
        w.mutex.unlock(io);
        return w;
    }

    pub fn deinit(w: *Worker) void {
        w.mutex.lockUncancelable(w.io);
        w.stop = true;
        w.mutex.unlock(w.io);
        w.wake.broadcast(w.io);
        for (w.threads) |thread| if (thread) |t| t.join();
        for (w.jobs.items) |q| {
            q.arena.deinit();
            w.gpa.destroy(q);
        }
        for (w.results.items) |r| release(w.gpa, r);
        w.jobs.deinit(w.gpa);
        w.results.deinit(w.gpa);
        _ = std.os.linux.close(w.event_fd);
        w.gpa.destroy(w);
    }

    pub fn submit(w: *Worker, job: Job) void {
        const q = w.gpa.create(Queued) catch return;
        q.* = .{ .arena = .init(w.gpa), .job = job };
        q.job = deepCopy(q.arena.allocator(), job) catch {
            q.arena.deinit();
            w.gpa.destroy(q);
            return;
        };
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        if (job == .media) for (w.jobs.items) |old| if (old.job == .media) {
            q.arena.deinit();
            w.gpa.destroy(q);
            return;
        };
        if (job == .picture) for (w.jobs.items) |old| {
            if (old.job == .picture and std.mem.eql(u8, old.job.picture.key, job.picture.key)) {
                q.arena.deinit();
                w.gpa.destroy(q);
                return;
            }
        };
        w.jobs.append(w.gpa, q) catch {
            q.arena.deinit();
            w.gpa.destroy(q);
            return;
        };
        w.wake.broadcast(w.io);
    }

    pub fn take(w: *Worker) ?*Result {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        if (w.results.items.len == 0) return null;
        return w.results.orderedRemove(0);
    }

    pub fn drain(w: *Worker) void {
        var counter: u64 = 0;
        _ = std.os.linux.read(w.event_fd, std.mem.asBytes(&counter), 8);
    }

    fn next(w: *Worker, lane: Lane) ?usize {
        if (lane == .pictures) {
            for (w.jobs.items, 0..) |q, i| if (q.job == .art) return i;
            var i = w.jobs.items.len;
            while (i > 0) {
                i -= 1;
                if (w.jobs.items[i].job == .picture) return i;
            }
            return null;
        }
        for (w.jobs.items, 0..) |q, i| {
            const media_job = q.job == .media or q.job == .media_command;
            const wanted = switch (lane) {
                .general => (!media_job or !w.media_lane) and (q.job != .art or !w.picture_lane),
                .pictures => unreachable,
                .media => media_job,
            };
            if (wanted and q.job != .picture) return i;
        }
        if (lane == .general) {
            var i = w.jobs.items.len;
            while (i > 0) {
                i -= 1;
                if (w.jobs.items[i].job == .picture) return i;
            }
        }
        return null;
    }

    fn run(w: *Worker, lane: Lane) void {
        var busy = false;
        while (true) {
            w.mutex.lockUncancelable(w.io);
            if (busy and lane != .media and w.next(lane) == null) {
                // libjpeg, libpng and libwebp allocate with malloc. Give the
                // freed decode buffers of this thread's arena back to the system.
                w.mutex.unlock(w.io);
                _ = malloc_trim(0);
                busy = false;
                w.mutex.lockUncancelable(w.io);
            }
            while (w.next(lane) == null and !w.stop) w.wake.waitUncancelable(w.io, &w.mutex);
            if (w.stop) {
                w.mutex.unlock(w.io);
                return;
            }
            const q = w.jobs.orderedRemove(w.next(lane).?);
            w.mutex.unlock(w.io);
            busy = true;
            const r = w.gpa.create(Result) catch continue;
            r.* = .{ .arena = .init(w.gpa), .value = undefined };
            const ok = w.process(r, q.job);
            q.arena.deinit();
            w.gpa.destroy(q);
            if (!ok) {
                release(w.gpa, r);
                continue;
            }
            w.mutex.lockUncancelable(w.io);
            w.results.append(w.gpa, r) catch {
                w.mutex.unlock(w.io);
                release(w.gpa, r);
                continue;
            };
            w.mutex.unlock(w.io);
            const one: u64 = 1;
            _ = std.os.linux.write(w.event_fd, std.mem.asBytes(&one), 8);
        }
    }

    fn process(w: *Worker, r: *Result, job: Job) bool {
        const a = r.arena.allocator();
        switch (job) {
            .weather => |j| {
                r.value = if (fetchWeather(
                    w,
                    a,
                    j.city.slice(),
                    j.latitude,
                    j.longitude,
                    j.fahrenheit,
                    j.lang,
                )) |out|
                    .{ .weather = out }
                else |err|
                    .{ .weather_error = @errorName(err) };
            },
            .wallpapers => |j| r.value = .{ .wallpapers = scan(w.io, a, j.dirs) catch return false },
            .picture => |j| {
                const image = thumbnail(w, a, j.path, j.width) catch return false;
                r.value = .{ .picture = .{ .key = a.dupe(u8, j.key) catch return false, .image = image } };
            },
            .art => |j| {
                r.value = .{ .art_missing = std.hash.Wyhash.hash(1, j.url) };
                var keep: std.heap.ArenaAllocator = .init(w.gpa);
                const bytes = artBytes(w, a, keep.allocator(), j.url, j.mpd) catch {
                    keep.deinit();
                    return true;
                };
                // release() frees r.kept, also when process() fails below.
                r.kept = keep;
                const image = images.decode(a, bytes, 512) catch return true;
                r.value = .{ .picture = .{ .key = a.dupe(u8, j.key) catch return false, .image = image } };
                if (bytes.len > art_keep_max) {
                    r.kept.?.deinit();
                    r.kept = null;
                } else r.value.picture.encoded = bytes;
            },
            .media => |config| r.value = .{ .media = media.poll(w.io, a, config) },
            .media_command => |j| {
                media.send(w.io, a, j.config, j.command);
                r.value = .{ .media = media.poll(w.io, a, j.config) };
            },
        }
        return true;
    }
};

extern "c" fn malloc_trim(pad: usize) c_int;

pub fn release(gpa: std.mem.Allocator, r: *Result) void {
    if (r.kept) |*k| k.deinit();
    r.arena.deinit();
    gpa.destroy(r);
}

fn deepCopy(a: std.mem.Allocator, job: Job) !Job {
    return switch (job) {
        .weather => |j| .{ .weather = j },
        .wallpapers => |j| blk: {
            const dirs = try a.alloc([]const u8, j.dirs.len);
            for (dirs, j.dirs) |*d, s| d.* = try a.dupe(u8, s);
            break :blk .{ .wallpapers = .{ .dirs = dirs } };
        },
        .picture => |j| .{ .picture = .{ .path = try a.dupe(u8, j.path), .key = try a.dupe(u8, j.key), .width = j.width } },
        .art => |j| .{ .art = .{ .url = try a.dupe(u8, j.url), .key = try a.dupe(u8, j.key), .mpd = try j.mpd.copy(a) } },
        .media => |cfg| .{ .media = try cfg.copy(a) },
        .media_command => |j| .{ .media_command = .{ .config = try j.config.copy(a), .command = try j.command.copy(a) } },
    };
}

/// curl as a child process (posix_spawn). The shell ignores SIGCHLD (the
/// kernel reaps every child), so the exit status is not available: an empty
/// answer is a failure (curl -f writes nothing on an HTTP error).
fn curl(io: Io, a: std.mem.Allocator, url: []const u8) ![]u8 {
    _ = io;
    const linux = std.os.linux;
    var fds: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return error.HttpFailed;
    defer _ = linux.close(fds[0]);
    var actions: c.posix_spawn_file_actions_t = undefined;
    var attr: c.posix_spawnattr_t = undefined;
    _ = c.posix_spawn_file_actions_init(&actions);
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    _ = c.posix_spawnattr_init(&attr);
    defer _ = c.posix_spawnattr_destroy(&attr);
    _ = c.posix_spawn_file_actions_adddup2(&actions, fds[1], 1);
    _ = c.posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", c.O_RDONLY, 0);
    _ = c.posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", c.O_WRONLY, 0);
    var empty: c.sigset_t = undefined;
    _ = c.sigemptyset(&empty);
    _ = c.posix_spawnattr_setsigmask(&attr, &empty);
    var defaults: c.sigset_t = undefined;
    _ = c.sigemptyset(&defaults);
    for ([_]c_int{ c.SIGCHLD, c.SIGTERM, c.SIGINT, c.SIGHUP, c.SIGPIPE }) |sig| _ = c.sigaddset(&defaults, sig);
    _ = c.posix_spawnattr_setsigdefault(&attr, &defaults);
    _ = c.posix_spawnattr_setflags(&attr, c.POSIX_SPAWN_SETSIGMASK | c.POSIX_SPAWN_SETSIGDEF);
    const url_z = try a.dupeSentinel(u8, url, 0);
    const argv = [_:null]?[*:0]const u8{
        "curl",
        "-fsS",
        "--max-time",
        "12",
        "-A",
        "calico-center",
        url_z.ptr,
    };
    var pid: c.pid_t = 0;
    const rc = c.posix_spawnp(&pid, "curl", &actions, &attr, @ptrCast(&argv), @ptrCast(environ));
    _ = linux.close(fds[1]);
    if (rc != 0) return error.HttpFailed;
    var out: std.ArrayList(u8) = .empty;
    var chunk: [16384]u8 = undefined;
    while (true) {
        const n = linux.read(fds[0], &chunk, chunk.len);
        if (linux.errno(n) == .INTR) continue;
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        if (out.items.len + n > 4 << 20) return error.HttpFailed;
        try out.appendSlice(a, chunk[0..n]);
    }
    if (out.items.len == 0) return error.HttpFailed;
    return out.items;
}

const Geo = struct {
    results: ?[]const struct { name: []const u8, latitude: f64, longitude: f64, country: ?[]const u8 = null } = null,
};

fn fetchWeather(
    w: *Worker,
    a: std.mem.Allocator,
    city: []const u8,
    lat: ?f64,
    lon: ?f64,
    fahrenheit: bool,
    lang: i18n.Lang,
) !WeatherOut {
    var place: weather.Place = undefined;
    var name: []const u8 = city;
    var geocoded = false;
    if (lat != null and lon != null) {
        place = .{ .latitude = lat.?, .longitude = lon.? };
    } else {
        if (city.len == 0) return error.NoCity;
        var buffer: [512]u8 = undefined;
        const body = try curl(w.io, a, try weather.geocodeUrl(&buffer, city, lang));
        const geo = try std.json.parseFromSliceLeaky(Geo, a, body, .{ .ignore_unknown_fields = true });
        const list = geo.results orelse return error.CityNotFound;
        if (list.len == 0) return error.CityNotFound;
        place = .{ .latitude = list[0].latitude, .longitude = list[0].longitude };
        name = if (list[0].country) |country| try std.fmt.allocPrint(a, "{s}, {s}", .{ list[0].name, country }) else list[0].name;
        geocoded = true;
    }
    var buffer: [768]u8 = undefined;
    var url = try weather.forecastUrl(&buffer, place);
    var units: [896]u8 = undefined;
    if (fahrenheit) url = try std.fmt.bufPrint(&units, "{s}&temperature_unit=fahrenheit" ++
        "&wind_speed_unit=mph&precipitation_unit=inch", .{url});
    const body = try curl(w.io, a, url);
    const parsed = try std.json.parseFromSliceLeaky(weather.Response, a, body, .{ .ignore_unknown_fields = true });
    var days: std.ArrayList(Day) = .empty;
    if (parsed.daily) |d| {
        const n = @min(d.time.len, d.weather_code.len, d.temperature_2m_max.len, d.temperature_2m_min.len);
        for (0..n) |i| try days.append(a, .{ .date = d.time[i], .code = d.weather_code[i], .high = d.temperature_2m_max[i], .low = d.temperature_2m_min[i] });
    }
    const cur = parsed.current;
    var more = weather.details(&parsed, fahrenheit);
    // Air quality is a second request. A failure only hides the AQI tile.
    var air_buffer: [256]u8 = undefined;
    if (weather.airUrl(&air_buffer, place)) |air_url| {
        if (curl(w.io, a, air_url)) |air| weather.applyAir(&more, a, air) else |_| {}
    } else |_| {}
    return .{
        .place = name,
        .latitude = place.latitude,
        .longitude = place.longitude,
        .geocoded = geocoded,
        .temperature = cur.temperature_2m,
        .apparent = cur.apparent_temperature,
        .humidity = cur.relative_humidity_2m,
        .wind = cur.wind_speed_10m,
        .code = cur.weather_code,
        .days = days.items,
        .details = more,
    };
}

fn scan(io: Io, a: std.mem.Allocator, dirs: []const []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (dirs) |dir_path| {
        var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var names: std.ArrayList([]const u8) = .empty;
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (entry.kind != .file and entry.kind != .sym_link) continue;
            if (entry.name[0] == '.' or !wall_service.isWallpaperMedia(entry.name)) continue;
            try names.append(a, try a.dupe(u8, entry.name));
        }
        std.mem.sort([]const u8, names.items, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.ascii.lessThanIgnoreCase(x, y);
            }
        }.less);
        for (names.items) |name| {
            const full = try std.fs.path.join(a, &.{ dir_path, name });
            for (out.items) |seen| {
                if (std.mem.eql(u8, seen, full)) break;
            } else try out.append(a, full);
        }
    }
    return out.items;
}

fn thumbnail(_: *Worker, a: std.mem.Allocator, path: []const u8, width: u32) !images.Image {
    return wall_service.decodeThumbCached(a, path, width) orelse error.ThumbFailed;
}

/// The encoded bytes of a cover (MPD albumart/readpicture, a file or http).
/// The bytes go to keep; other buffers go to a.
fn artBytes(
    w: *Worker,
    a: std.mem.Allocator,
    keep: std.mem.Allocator,
    url: []const u8,
    mpd: media.Config,
) ![]const u8 {
    return if (std.mem.startsWith(u8, url, media.mpd_art_prefix))
        try media.mpdArt(a, keep, mpd, url[media.mpd_art_prefix.len..])
    else if (std.mem.startsWith(u8, url, "file://"))
        files.readPath(keep, try percentDecode(a, url[7..]), 64 << 20) orelse
            return error.ReadFailed
    else if (std.mem.startsWith(u8, url, "https://") or std.mem.startsWith(u8, url, "http://"))
        try curl(w.io, keep, url)
    else if (std.mem.startsWith(u8, url, "/"))
        files.readPath(keep, url, 64 << 20) orelse return error.ReadFailed
    else
        error.UnsupportedUrl;
}

pub fn percentDecode(a: std.mem.Allocator, s: []const u8) ![]u8 {
    var out = try a.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '%' and i + 2 < s.len) {
            out[n] = std.fmt.parseInt(u8, s[i + 1 .. i + 3], 16) catch s[i];
            if (out[n] != s[i]) i += 2;
        } else out[n] = s[i];
        n += 1;
    }
    return out[0..n];
}
