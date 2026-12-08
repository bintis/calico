// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
const std = @import("std");
const linux = std.os.linux;
const dbus = @import("../core/dbus.zig");
const files = @import("../core/files.zig");
const i18n = @import("../core/i18n.zig");
const lyrics = @import("lyrics.zig");

pub const Config = struct {
    mpd_enabled: bool = true,
    mpd_host: []const u8 = "127.0.0.1",
    mpd_port: u16 = 6600,
    music_dir: []const u8 = "",
    bus_address: []const u8 = "",

    pub fn copy(c: Config, a: std.mem.Allocator) !Config {
        return .{
            .mpd_enabled = c.mpd_enabled,
            .mpd_host = try a.dupe(u8, c.mpd_host),
            .mpd_port = c.mpd_port,
            .music_dir = try a.dupe(u8, c.music_dir),
            .bus_address = try a.dupe(u8, c.bus_address),
        };
    }
};

pub const Source = enum { none, mpd, mpris };

pub const Command = struct {
    kind: enum { play_pause, next, previous, seek, shuffle, repeat, volume },
    source: Source,
    bus: []const u8 = "",
    track: []const u8 = "",
    value_ms: u64 = 0,
    on: bool = false,
    playing: bool = false,

    pub fn copy(c: Command, a: std.mem.Allocator) !Command {
        var out = c;
        out.bus = try a.dupe(u8, c.bus);
        out.track = try a.dupe(u8, c.track);
        return out;
    }
};

pub const Snapshot = struct {
    source: Source = .none,
    player: []const u8 = "",
    title: []const u8 = "",
    artist: []const u8 = "",
    album: []const u8 = "",
    art_url: []const u8 = "",
    playing: bool = false,
    elapsed_ms: u64 = 0,
    length_ms: u64 = 0,
    shuffle: bool = false,
    repeat: bool = false,
    can_seek: bool = false,
    /// Volume 0..100; null when the player has no volume control.
    volume: ?u8 = null,
    lyrics: []const u8 = "",
    lyrics_source: []const u8 = "",
    /// The state of the MPD connection. The UI makes the text from it.
    mpd_state: MpdState = .off,
    /// The MPD version when connected, the error name when failed.
    mpd_status: []const u8 = "",
    bus: []const u8 = "",
    track: []const u8 = "",
};

pub const MpdState = enum { off, connected, failed };

pub fn poll(io: std.Io, a: std.mem.Allocator, config: Config) Snapshot {
    var mpd_state: MpdState = .off;
    var mpd_status: []const u8 = "";
    if (config.mpd_enabled) {
        if (Mpd.connect(a, config.mpd_host, config.mpd_port)) |*m| {
            var conn = m.*;
            defer conn.close();
            mpd_state = .connected;
            mpd_status = conn.version;
            if (mpdSnapshot(io, a, &conn, config)) |snap| {
                var s = snap;
                s.mpd_state = mpd_state;
                s.mpd_status = mpd_status;
                if (s.title.len > 0 and (s.playing or !mprisPlaying(a, config))) return s;
            } else |_| {}
        } else |err| {
            mpd_state = .failed;
            mpd_status = @errorName(err);
        }
    }
    var s = mpris(a, config) catch Snapshot{};
    s.mpd_state = mpd_state;
    s.mpd_status = mpd_status;
    return s;
}

pub fn send(io: std.Io, a: std.mem.Allocator, config: Config, c: Command) void {
    _ = io;
    switch (c.source) {
        .none => {},
        .mpd => if (Mpd.connect(a, config.mpd_host, config.mpd_port)) |*m| {
            var conn = m.*;
            defer conn.close();
            const line = switch (c.kind) {
                .play_pause => if (c.playing) "pause 1" else "play",
                .next => "next",
                .previous => "previous",
                .seek => std.fmt.allocPrint(a, "seekcur {d}.{d:0>3}", .{ c.value_ms / 1000, c.value_ms % 1000 }) catch return,
                .shuffle => if (c.on) "random 1" else "random 0",
                .repeat => if (c.on) "repeat 1" else "repeat 0",
                .volume => std.fmt.allocPrint(a, "setvol {d}", .{@min(c.value_ms, 100)}) catch return,
            };
            _ = conn.command(a, line) catch {};
        } else |_| {},
        .mpris => {
            var bus = dbus.SyncBus.open(a, config.bus_address) catch return;
            defer bus.close();
            const path = "/org/mpris/MediaPlayer2";
            const iface = "org.mpris.MediaPlayer2.Player";
            const props = "org.freedesktop.DBus.Properties";
            const bv: dbus.Value = .{ .boolean = c.on };
            const sv: dbus.Value = .{ .string = if (c.on) "Playlist" else "None" };
            const vol: f64 = @as(f64, @floatFromInt(@min(c.value_ms, 100))) / 100.0;
            const dv: dbus.Value = .{ .float = vol };
            const track = if (c.track.len > 0) c.track else "/";
            const pos_us: i64 = @intCast(c.value_ms * 1000);
            const call: dbus.Call = switch (c.kind) {
                .play_pause => .{
                    .destination = c.bus,
                    .path = path,
                    .interface = iface,
                    .member = "PlayPause",
                },
                .next => .{
                    .destination = c.bus,
                    .path = path,
                    .interface = iface,
                    .member = "Next",
                },
                .previous => .{
                    .destination = c.bus,
                    .path = path,
                    .interface = iface,
                    .member = "Previous",
                },
                .seek => .{
                    .destination = c.bus,
                    .path = path,
                    .interface = iface,
                    .member = "SetPosition",
                    .signature = "ox",
                    .args = &.{ .{ .string = track }, .{ .int = pos_us } },
                },
                .shuffle => .{
                    .destination = c.bus,
                    .path = path,
                    .interface = props,
                    .member = "Set",
                    .signature = "ssv",
                    .args = &.{
                        .{ .string = iface },
                        .{ .string = "Shuffle" },
                        .{ .variant = .{ .signature = "b", .value = &bv } },
                    },
                },
                .repeat => .{
                    .destination = c.bus,
                    .path = path,
                    .interface = props,
                    .member = "Set",
                    .signature = "ssv",
                    .args = &.{
                        .{ .string = iface },
                        .{ .string = "LoopStatus" },
                        .{ .variant = .{ .signature = "s", .value = &sv } },
                    },
                },
                .volume => .{
                    .destination = c.bus,
                    .path = path,
                    .interface = props,
                    .member = "Set",
                    .signature = "ssv",
                    .args = &.{
                        .{ .string = iface },
                        .{ .string = "Volume" },
                        .{ .variant = .{ .signature = "d", .value = &dv } },
                    },
                },
            };
            _ = bus.call(a, call) catch {};
        },
    }
}

pub const Mpd = struct {
    fd: i32,
    version: []const u8,
    pending: std.ArrayList(u8) = .empty,
    pending_pos: usize = 0,
    a: std.mem.Allocator,

    pub fn connect(a: std.mem.Allocator, host: []const u8, port: u16) !Mpd {
        const fd = try openSocket(host, port);
        errdefer _ = linux.close(fd);
        var m: Mpd = .{ .fd = fd, .version = "", .a = a };
        const greeting = try m.line();
        if (!std.mem.startsWith(u8, greeting, "OK MPD ")) return error.NotMpd;
        m.version = greeting[3..];
        return m;
    }

    pub fn close(m: *Mpd) void {
        _ = linux.close(m.fd);
    }

    fn line(m: *Mpd) ![]const u8 {
        while (true) {
            const avail = m.pending.items[m.pending_pos..];
            if (std.mem.indexOfScalar(u8, avail, '\n')) |nl| {
                const out = try m.a.alloc(u8, nl);
                var w = std.Io.Writer.fixed(out);
                w.writeAll(avail[0..nl]) catch unreachable;
                m.pending_pos += nl + 1;
                if (m.pending_pos == m.pending.items.len) {
                    m.pending.clearRetainingCapacity();
                    m.pending_pos = 0;
                }
                return out;
            }
            try m.pending.ensureUnusedCapacity(m.a, 4096);
            const space = m.pending.unusedCapacitySlice();
            const rc = linux.read(m.fd, space.ptr, space.len);
            if (linux.errno(rc) != .SUCCESS or rc == 0) return error.Read;
            m.pending.items.len += rc;
        }
    }

    fn write(m: *Mpd, a: std.mem.Allocator, text: []const u8) !void {
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(a, text);
        try out.append(a, '\n');
        var sent: usize = 0;
        while (sent < out.items.len) {
            const rc = linux.write(m.fd, out.items[sent..].ptr, out.items.len - sent);
            if (linux.errno(rc) != .SUCCESS) return error.Write;
            sent += rc;
        }
    }

    pub fn command(m: *Mpd, a: std.mem.Allocator, text: []const u8) ![]const Pair {
        var pairs: std.ArrayList(Pair) = .empty;
        for (try m.lines(a, text)) |l| if (parsePair(l)) |p| try pairs.append(a, p);
        return pairs.items;
    }

    /// The answer lines of a command, without the final "OK".
    pub fn lines(m: *Mpd, a: std.mem.Allocator, text: []const u8) ![]const []const u8 {
        try m.write(a, text);
        var out: std.ArrayList([]const u8) = .empty;
        while (true) {
            const l = try m.line();
            if (std.mem.eql(u8, l, "OK")) return out.items;
            if (std.mem.startsWith(u8, l, "ACK ")) return error.Ack;
            try out.append(a, l);
        }
    }

    fn exact(m: *Mpd, a: std.mem.Allocator, n: usize) ![]u8 {
        const out = try a.alloc(u8, n);
        try m.fill(out);
        return out;
    }

    /// Read exactly out.len bytes into out.
    fn fill(m: *Mpd, out: []u8) !void {
        const n = out.len;
        const avail = m.pending.items[m.pending_pos..];
        var have = @min(n, avail.len);
        if (have > 0) {
            var w = std.Io.Writer.fixed(out[0..have]);
            w.writeAll(avail[0..have]) catch unreachable;
            m.pending_pos += have;
            if (m.pending_pos == m.pending.items.len) {
                m.pending.clearRetainingCapacity();
                m.pending_pos = 0;
            }
        }
        while (have < n) {
            const rc = linux.read(m.fd, out[have..].ptr, n - have);
            if (linux.errno(rc) != .SUCCESS or rc == 0) return error.Read;
            have += rc;
        }
    }

    /// A whole picture of "albumart" or "readpicture" (chunked binary
    /// answers). Returns null when the server has no picture.
    /// The picture bytes go to keep; the protocol buffers go to a.
    pub fn picture(
        m: *Mpd,
        a: std.mem.Allocator,
        keep: std.mem.Allocator,
        cmd: []const u8,
        file: []const u8,
        limit: usize,
    ) !?[]u8 {
        const quoted = try quote(a, file);
        var data: std.ArrayList(u8) = .empty;
        var total: ?usize = null;
        while (total == null or data.items.len < total.?) {
            try m.write(a, try std.fmt.allocPrint(a, "{s} {s} {d}", .{ cmd, quoted, data.items.len }));
            var chunk_len: ?usize = null;
            while (true) {
                const l = try m.line();
                if (std.mem.eql(u8, l, "OK")) break;
                if (std.mem.startsWith(u8, l, "ACK ")) return if (data.items.len == 0) null else error.Ack;
                const p = parsePair(l) orelse continue;
                if (std.mem.eql(u8, p.key, "size")) {
                    total = try std.fmt.parseInt(usize, p.value, 10);
                    if (total.? <= limit) try data.ensureTotalCapacity(keep, total.?);
                }
                if (std.mem.eql(u8, p.key, "binary")) {
                    const n = try std.fmt.parseInt(usize, p.value, 10);
                    chunk_len = n;
                    if (data.items.len + n > limit) return error.TooLarge;
                    // Read the chunk straight into the picture (no copy).
                    try m.fill(try data.addManyAsSlice(keep, n));
                    _ = try m.exact(a, 1); // the newline after the data
                }
            }
            if (total == null) return null; // readpicture without a picture
            if (chunk_len == null or chunk_len.? == 0) break;
        }
        return data.items;
    }
};

/// Read the art of an MPD song: the cover file (albumart), else the picture
/// in the music file (readpicture).
/// The bytes go to keep; the connection buffers go to a.
pub fn mpdArt(
    a: std.mem.Allocator,
    keep: std.mem.Allocator,
    config: Config,
    file: []const u8,
) ![]u8 {
    var m = try Mpd.connect(a, config.mpd_host, config.mpd_port);
    defer m.close();
    const limit = 16 << 20;
    if (m.picture(a, keep, "albumart", file, limit) catch null) |bytes| return bytes;
    if (try m.picture(a, keep, "readpicture", file, limit)) |bytes| return bytes;
    return error.NoPicture;
}

/// Comments of "readcomments". MPD writes a multi-line value as it is: the
/// lines after the first have no "key: " prefix. A line starts a new
/// comment only when its key is an upper-case name (LYRICS, UNSYNCEDLYRICS,
/// ENCODER, ...); other lines continue the value before them.
pub fn parseComments(a: std.mem.Allocator, answer: []const []const u8) ![]const Pair {
    var out: std.ArrayList(Pair) = .empty;
    var value: std.ArrayList(u8) = .empty;
    var key: ?[]const u8 = null;
    for (answer) |l| {
        if (parsePair(l)) |p| if (isCommentName(p.key)) {
            if (key) |k| try out.append(a, .{ .key = k, .value = try value.toOwnedSlice(a) });
            key = p.key;
            try value.appendSlice(a, p.value);
            continue;
        };
        if (key == null) continue;
        try value.append(a, '\n');
        try value.appendSlice(a, l);
    }
    if (key) |k| try out.append(a, .{ .key = k, .value = try value.toOwnedSlice(a) });
    return out.items;
}

fn isCommentName(key: []const u8) bool {
    if (key.len == 0 or key.len > 40) return false;
    for (key) |ch| if (!(std.ascii.isUpper(ch) or std.ascii.isDigit(ch) or ch == '_' or ch == '-' or ch == ':')) return false;
    return true;
}

pub const Pair = struct { key: []const u8, value: []const u8 };

pub fn parsePair(l: []const u8) ?Pair {
    const colon = std.mem.indexOf(u8, l, ": ") orelse return null;
    return .{ .key = l[0..colon], .value = l[colon + 2 ..] };
}

pub fn find(pairs: []const Pair, key: []const u8) ?[]const u8 {
    for (pairs) |p| if (std.ascii.eqlIgnoreCase(p.key, key)) return p.value;
    return null;
}

fn seconds(text: ?[]const u8) u64 {
    const t = text orelse return 0;
    const v = std.fmt.parseFloat(f64, t) catch return 0;
    return @intFromFloat(@max(0, v * 1000));
}

fn openSocket(host: []const u8, port: u16) !i32 {
    if (host.len > 0 and host[0] == '/') {
        var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
        if (host.len >= addr.path.len) return error.PathTooLong;
        @memcpy(addr.path[0..host.len], host);
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(rc) != .SUCCESS) return error.Socket;
        const fd: i32 = @intCast(rc);
        timeouts(fd);
        if (linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) != .SUCCESS) {
            _ = linux.close(fd);
            return error.ConnectionRefused;
        }
        return fd;
    }
    const ip = try parseIp(if (std.mem.eql(u8, host, "localhost")) "127.0.0.1" else host);
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return error.Socket;
    const fd: i32 = @intCast(rc);
    timeouts(fd);
    const addr: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = @bitCast(ip) };
    if (linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.in))) != .SUCCESS) {
        _ = linux.close(fd);
        return error.ConnectionRefused;
    }
    return fd;
}

fn timeouts(fd: i32) void {
    const t: linux.timeval = .{ .sec = 2, .usec = 0 };
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.RCVTIMEO, std.mem.asBytes(&t), @sizeOf(linux.timeval));
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.SNDTIMEO, std.mem.asBytes(&t), @sizeOf(linux.timeval));
}

pub fn parseIp(text: []const u8) ![4]u8 {
    var out: [4]u8 = undefined;
    var parts = std.mem.splitScalar(u8, text, '.');
    for (&out) |*b| b.* = std.fmt.parseInt(u8, parts.next() orelse return error.BadHost, 10) catch return error.BadHost;
    if (parts.next() != null) return error.BadHost;
    return out;
}

fn mpdSnapshot(io: std.Io, a: std.mem.Allocator, m: *Mpd, config: Config) !Snapshot {
    const status = try m.command(a, "status");
    const song = try m.command(a, "currentsong");
    const state = find(status, "state") orelse "stop";
    var s: Snapshot = .{
        .source = .mpd,
        .player = "MPD",
        .title = find(song, "Title") orelse find(song, "Name") orelse (if (find(song, "file")) |f| std.fs.path.basename(f) else ""),
        .artist = find(song, "Artist") orelse find(song, "AlbumArtist") orelse "",
        .album = find(song, "Album") orelse "",
        .playing = std.mem.eql(u8, state, "play"),
        .elapsed_ms = seconds(find(status, "elapsed")),
        .length_ms = seconds(find(status, "duration") orelse find(song, "duration")),
        .shuffle = std.mem.eql(u8, find(status, "random") orelse "0", "1"),
        .repeat = std.mem.eql(u8, find(status, "repeat") orelse "0", "1"),
        .can_seek = true,
        .volume = blk: {
            const v = std.fmt.parseInt(i32, find(status, "volume") orelse "-1", 10) catch -1;
            break :blk if (v < 0) null else @intCast(@min(v, 100));
        },
    };
    if (std.mem.eql(u8, state, "stop")) s.title = "";
    const file = find(song, "file") orelse return s;
    const commands = m.command(a, "commands") catch &.{};
    // Some MPD-compatible servers answer "commands" with an empty list. Then
    // try readcomments and accept an ACK as "not supported".
    var has_comments = commands.len == 0;
    for (commands) |p| if (std.mem.eql(u8, p.value, "readcomments")) {
        has_comments = true;
    };
    if (has_comments) {
        const quoted = try quote(a, file);
        if (m.lines(a, try std.fmt.allocPrint(a, "readcomments {s}", .{quoted}))) |answer| {
            const tags = try parseComments(a, answer);
            if (find(tags, "LYRICS") orelse find(tags, "UNSYNCEDLYRICS") orelse find(tags, "SYNCEDLYRICS")) |text| {
                s.lyrics = try unescape(a, text);
                s.lyrics_source = i18n.t("center.media.lyrics_mpd");
            }
        } else |_| {}
    }
    if (config.music_dir.len > 0) {
        const full = try std.fs.path.join(a, &.{ config.music_dir, file });
        var buffer: [std.fs.max_path_bytes]u8 = undefined;
        if (s.lyrics.len == 0) if (lyrics.lrcPath(&buffer, full)) |lrc| {
            if (files.readPath(a, lrc, 1 << 20)) |text| {
                s.lyrics = text;
                s.lyrics_source = i18n.t("center.media.lyrics_lrc");
            }
        };
        if (s.art_url.len == 0) {
            const dir = std.fs.path.dirname(full) orelse "";
            for ([_][]const u8{ "cover.jpg", "cover.png", "folder.jpg", "front.jpg" }) |name| {
                const p = try std.fs.path.join(a, &.{ dir, name });
                std.Io.Dir.cwd().access(io, p, .{}) catch continue;
                s.art_url = p;
                break;
            }
        }
    }
    // Without a cover file in the music directory, ask MPD (albumart, then
    // readpicture). The worker reads "mpd:" URLs with mpdArt().
    if (s.art_url.len == 0) s.art_url = try std.fmt.allocPrint(a, "{s}{s}", .{ mpd_art_prefix, file });
    return s;
}

pub const mpd_art_prefix = "mpd:";

fn quote(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(a, '"');
    for (s) |ch| {
        if (ch == '"' or ch == '\\') try out.append(a, '\\');
        try out.append(a, ch);
    }
    try out.append(a, '"');
    return out.items;
}

fn unescape(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    if (std.mem.indexOf(u8, s, "\\n") == null) return s;
    return std.mem.replaceOwned(u8, a, s, "\\n", "\n");
}

fn mprisPlaying(a: std.mem.Allocator, config: Config) bool {
    const s = mpris(a, config) catch return false;
    return s.playing;
}

fn mpris(a: std.mem.Allocator, config: Config) !Snapshot {
    if (config.bus_address.len == 0) return .{};
    var bus = try dbus.SyncBus.open(a, config.bus_address);
    defer bus.close();
    const names = try bus.call(a, .{
        .destination = "org.freedesktop.DBus",
        .path = "/org/freedesktop/DBus",
        .interface = "org.freedesktop.DBus",
        .member = "ListNames",
    });
    if (names.body.len == 0 or names.body[0] != .array) return .{};
    var best: ?Snapshot = null;
    var best_score: i32 = -1;
    for (names.body[0].array) |n| {
        const name = n.str() orelse continue;
        if (!std.mem.startsWith(u8, name, "org.mpris.MediaPlayer2.")) continue;
        if (std.mem.endsWith(u8, name, ".playerctld")) continue;
        const s = player(a, &bus, name) catch continue;
        const score: i32 = if (s.playing) 100 else if (s.title.len > 0) 10 else 0;
        if (score > best_score) {
            best = s;
            best_score = score;
        }
    }
    return best orelse .{};
}

fn player(a: std.mem.Allocator, bus: *dbus.SyncBus, name: []const u8) !Snapshot {
    const path = "/org/mpris/MediaPlayer2";
    const props = "org.freedesktop.DBus.Properties";
    const all = try bus.call(a, .{
        .destination = name,
        .path = path,
        .interface = props,
        .member = "GetAll",
        .signature = "s",
        .args = &.{.{ .string = "org.mpris.MediaPlayer2.Player" }},
    });
    if (all.body.len == 0) return error.Empty;
    const d = all.body[0];
    var identity: []const u8 = cleanMprisName(name["org.mpris.MediaPlayer2.".len..]);
    if (bus.call(a, .{
        .destination = name,
        .path = path,
        .interface = props,
        .member = "Get",
        .signature = "ss",
        .args = &.{ .{ .string = "org.mpris.MediaPlayer2" }, .{ .string = "Identity" } },
    })) |reply| {
        if (reply.body.len > 0) {
            if (reply.body[0].str()) |id_raw| {
                const id_clean = cleanText(id_raw);
                if (id_clean.len > 0) identity = id_clean;
            }
        }
    } else |_| {}
    const meta = d.get("Metadata") orelse dbus.Value{ .dict = &.{} };
    const status = if (d.get("PlaybackStatus")) |v| v.str() orelse "" else "";
    const length: i64 = if (meta.get("mpris:length")) |v| v.number() orelse 0 else 0;
    const position: i64 = if (d.get("Position")) |v| v.number() orelse 0 else 0;
    const loop = if (d.get("LoopStatus")) |v| v.str() orelse "None" else "None";
    const title_raw = if (meta.get("xesam:title")) |v| v.str() orelse "" else "";
    const artist_raw = if (meta.get("xesam:artist")) |v| v.first() orelse "" else "";
    const album_raw = if (meta.get("xesam:album")) |v| v.str() orelse "" else "";
    return .{
        .source = .mpris,
        .player = identity,
        .title = cleanText(title_raw),
        .artist = cleanText(artist_raw),
        .album = cleanText(album_raw),
        .art_url = if (meta.get("mpris:artUrl")) |v| v.str() orelse "" else "",
        .playing = std.mem.eql(u8, status, "Playing"),
        .elapsed_ms = @intCast(@max(0, @divTrunc(position, 1000))),
        .length_ms = @intCast(@max(0, @divTrunc(length, 1000))),
        .shuffle = if (d.get("Shuffle")) |v| v.flag() orelse false else false,
        .repeat = !std.mem.eql(u8, loop, "None"),
        .can_seek = if (d.get("CanSeek")) |v| v.flag() orelse false else false,
        .volume = if (d.get("Volume")) |v| volumePercent(v) else null,
        .lyrics = if (meta.get("xesam:asText")) |v| v.str() orelse "" else "",
        .lyrics_source = "MPRIS",
        .bus = name,
        .track = if (meta.get("mpris:trackid")) |v| v.str() orelse "" else "",
    };
}

fn cleanText(raw: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    for (trimmed, 0..) |ch, i| {
        if (ch < 0x20) return std.mem.trimEnd(u8, trimmed[0..i], " \t");
    }
    return trimmed;
}

fn cleanMprisName(raw: []const u8) []const u8 {
    const t = cleanText(raw);
    const base = if (std.mem.indexOfScalar(u8, t, '.')) |dot| t[0..dot] else t;
    if (std.ascii.eqlIgnoreCase(base, "chromium")) return "Chromium";
    if (std.ascii.eqlIgnoreCase(base, "chrome")) return "Chrome";
    if (std.ascii.eqlIgnoreCase(base, "firefox")) return "Firefox";
    if (std.ascii.eqlIgnoreCase(base, "ryn")) return "Ryn";
    if (std.ascii.eqlIgnoreCase(base, "spotify")) return "Spotify";
    if (std.ascii.eqlIgnoreCase(base, "vlc")) return "VLC";
    return if (base.len > 0) base else t;
}

fn volumePercent(v: dbus.Value) ?u8 {
    const f: f64 = switch (v.inner()) {
        .float => |x| x,
        else => return null,
    };
    return @intFromFloat(std.math.clamp(@round(f * 100), 0, 100));
}

test "readcomments values over several lines" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const answer = [_][]const u8{ "ENCODER: x", "LYRICS: [00:01.00]one", "[00:02.00]two", "Chorus: three", "TITLE: t" };
    const tags = try parseComments(arena.allocator(), &answer);
    try std.testing.expectEqual(@as(usize, 3), tags.len);
    try std.testing.expectEqualStrings("[00:01.00]one\n[00:02.00]two\nChorus: three", find(tags, "LYRICS").?);
    try std.testing.expectEqualStrings("t", find(tags, "TITLE").?);
}

test "mpd pairs" {
    const p = parsePair("Title: Song: Part 2").?;
    try std.testing.expectEqualStrings("Title", p.key);
    try std.testing.expectEqualStrings("Song: Part 2", p.value);
    try std.testing.expectEqual([4]u8{ 127, 0, 0, 1 }, try parseIp("127.0.0.1"));
    try std.testing.expectError(error.BadHost, parseIp("example.org"));
    try std.testing.expectEqual(@as(u64, 12345), seconds("12.345"));
}
