// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//
// fake-mpd: a small MPD protocol server for tests of calico-center.
//
// It speaks the part of the MPD text protocol that calico-center uses:
// greeting "OK MPD 0.23.5", commands, notcommands, status, currentsong,
// playlistinfo, readcomments (LYRICS with synced LRC, UNSYNCEDLYRICS),
// albumart, readpicture (chunked binary responses), idle, noidle, play,
// pause, stop, next, previous, seek, seekcur, setvol, volume, random,
// repeat, ping, password, close and command lists.
// It plays nothing. "elapsed" follows the monotonic clock while the state
// is "play". Cover images are PNG files made in code.
//
// It listens on 127.0.0.1 only and refuses port 6600 (the port of a real MPD).
// Every received command is written to the log (stderr or --log FILE), one
// line per command: "fake-mpd: <client> <command line>".
//
// Usage: fake-mpd [--port N] [--port-file FILE] [--log FILE] [--state play|pause|stop]
//        (port 0 or no --port: the kernel chooses a free port)
const std = @import("std");
const linux = std.os.linux;

pub const version = "0.23.5";

pub const Song = struct {
    file: []const u8,
    title: []const u8,
    artist: []const u8,
    album: []const u8,
    duration_ms: u32,
    /// Comment name and value for readcomments ("" for none).
    lyrics_tag: []const u8 = "",
    lyrics: []const u8 = "",
    /// Cover color (RGB). albumart gives the cover file; readpicture gives
    /// the embedded picture. A song can have one, both or none.
    color: [3]u8,
    cover_file: bool = true,
    embedded: bool = false,
};

pub const synced_lyrics =
    "[ti:Glass Harbour]\n[ar:Test Ensemble]\n" ++
    "[00:00.50]Lights come up over the glass harbour\n" ++
    "[00:04.00]Second line of the synced lyrics\n" ++
    "[00:08.00]Third line, still on time\n" ++
    "[00:12.00]Fourth line: the chorus starts\n" ++
    "[00:16.00]Fifth line of the test song\n" ++
    "[00:20.00]Sixth line\n" ++
    "[00:24.00]Seventh line\n" ++
    "[00:28.00]Eighth line, end of the test\n";

pub const plain_lyrics = "This song has plain lyrics\nwithout time stamps\n第三行是中文歌词\nlast line";

pub const songs = [_]Song{
    .{ .file = "Test Ensemble/Glass Harbour/01 Glass Harbour.flac", .title = "Glass Harbour", .artist = "Test Ensemble", .album = "Glass Harbour", .duration_ms = 214_000, .lyrics_tag = "LYRICS", .lyrics = synced_lyrics, .color = .{ 0x3a, 0x6e, 0xa5 } },
    .{ .file = "Test Ensemble/Glass Harbour/02 Paper Lanterns.flac", .title = "Paper Lanterns", .artist = "Test Ensemble", .album = "Glass Harbour", .duration_ms = 187_000, .lyrics_tag = "UNSYNCEDLYRICS", .lyrics = plain_lyrics, .color = .{ 0xb0, 0x5a, 0x3c } },
    .{ .file = "Other Artist/Single/03 No Words.mp3", .title = "No Words", .artist = "Other Artist", .album = "Single", .duration_ms = 95_000, .color = .{ 0x4c, 0x8a, 0x52 }, .cover_file = false, .embedded = true },
};

pub const State = enum { stop, play, pause };

/// Changed MPD subsystems (for idle).
const player_changed: u8 = 1;
const mixer_changed: u8 = 2;
const options_changed: u8 = 4;

const Client = struct {
    fd: i32 = -1,
    id: u32 = 0,
    in: [16384]u8 = undefined,
    in_len: usize = 0,
    idle: bool = false,
    idle_mask: u8 = 0xff,
    pending: u8 = 0,
    list: ?std.ArrayList([]u8) = null,
    list_ok: bool = false,
};

pub const Options = struct {
    port: u16 = 0,
    log_fd: i32 = 2,
    state: State = .play,
};

pub const Server = struct {
    gpa: std.mem.Allocator,
    listen_fd: i32,
    port: u16,
    log_fd: i32,
    clients: [16]Client = @splat(.{}),
    next_id: u32 = 1,
    stop_flag: std.atomic.Value(bool) = .init(false),
    state: State,
    song: usize = 0,
    elapsed_ms: u64 = 0,
    since_ns: u64 = 0,
    volume: u8 = 50,
    random: bool = false,
    repeat: bool = false,
    covers: [songs.len][]u8,
    /// Count of handled commands (for tests).
    handled: std.atomic.Value(u32) = .init(0),

    pub fn init(gpa: std.mem.Allocator, options: Options) !*Server {
        if (options.port == 6600) return error.RealMpdPort;
        const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
        if (linux.errno(rc) != .SUCCESS) return error.Socket;
        const fd: i32 = @intCast(rc);
        errdefer _ = linux.close(fd);
        const one: i32 = 1;
        _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), 4);
        var addr: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, options.port), .addr = @bitCast([4]u8{ 127, 0, 0, 1 }) };
        if (linux.errno(linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.in))) != .SUCCESS) return error.Bind;
        if (linux.errno(linux.listen(fd, 16)) != .SUCCESS) return error.Listen;
        var len: linux.socklen_t = @sizeOf(linux.sockaddr.in);
        _ = linux.getsockname(fd, @ptrCast(&addr), &len);
        const port = std.mem.bigToNative(u16, addr.port);
        if (port == 6600) return error.RealMpdPort;
        const s = try gpa.create(Server);
        errdefer gpa.destroy(s);
        var covers: [songs.len][]u8 = undefined;
        for (&covers, songs) |*cover, song| cover.* = try coverPng(gpa, 240, song.color);
        s.* = .{ .gpa = gpa, .listen_fd = fd, .port = port, .log_fd = options.log_fd, .state = options.state, .covers = covers };
        s.since_ns = nowNs();
        return s;
    }

    pub fn deinit(s: *Server) void {
        for (&s.clients) |*cl| if (cl.fd >= 0) s.drop(cl);
        _ = linux.close(s.listen_fd);
        for (s.covers) |cover| s.gpa.free(cover);
        s.gpa.destroy(s);
    }

    pub fn stop(s: *Server) void {
        s.stop_flag.store(true, .release);
    }

    /// Serve until stop() is called (poll timeout 50 ms).
    pub fn run(s: *Server) void {
        while (!s.stop_flag.load(.acquire)) {
            var fds: [17]linux.pollfd = undefined;
            var map: [17]?*Client = undefined;
            fds[0] = .{ .fd = s.listen_fd, .events = linux.POLL.IN, .revents = 0 };
            map[0] = null;
            var n: usize = 1;
            for (&s.clients) |*cl| if (cl.fd >= 0) {
                fds[n] = .{ .fd = cl.fd, .events = linux.POLL.IN, .revents = 0 };
                map[n] = cl;
                n += 1;
            };
            _ = linux.poll(&fds, n, 50);
            if (fds[0].revents & linux.POLL.IN != 0) s.accept();
            for (fds[1..n], map[1..n]) |p, cl| if (p.revents != 0) s.read(cl.?);
            s.advance();
        }
    }

    fn accept(s: *Server) void {
        const rc = linux.accept4(s.listen_fd, null, null, linux.SOCK.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return;
        const fd: i32 = @intCast(rc);
        for (&s.clients) |*cl| if (cl.fd < 0) {
            cl.* = .{ .fd = fd, .id = s.next_id };
            s.next_id += 1;
            s.send(cl, "OK MPD " ++ version ++ "\n");
            return;
        };
        _ = linux.close(fd);
    }

    fn drop(s: *Server, cl: *Client) void {
        _ = s;
        _ = linux.close(cl.fd);
        if (cl.list) |*l| {
            for (l.items) |item| std.heap.page_allocator.free(item);
            l.deinit(std.heap.page_allocator);
        }
        cl.* = .{};
    }

    fn read(s: *Server, cl: *Client) void {
        if (cl.in_len == cl.in.len) return s.drop(cl);
        const rc = linux.read(cl.fd, cl.in[cl.in_len..].ptr, cl.in.len - cl.in_len);
        if (linux.errno(rc) != .SUCCESS or rc == 0) return s.drop(cl);
        cl.in_len += rc;
        while (cl.fd >= 0) {
            const nl = std.mem.indexOfScalar(u8, cl.in[0..cl.in_len], '\n') orelse break;
            var line_buffer: [4096]u8 = undefined;
            const line_len = @min(nl, line_buffer.len);
            @memcpy(line_buffer[0..line_len], cl.in[0..line_len]);
            std.mem.copyForwards(u8, cl.in[0 .. cl.in_len - nl - 1], cl.in[nl + 1 .. cl.in_len]);
            cl.in_len -= nl + 1;
            s.line(cl, std.mem.trimEnd(u8, line_buffer[0..line_len], "\r"));
        }
    }

    fn logLine(s: *Server, cl: *Client, line_text: []const u8) void {
        if (s.log_fd < 0) return;
        var buffer: [600]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "fake-mpd: {d} {s}\n", .{ cl.id, line_text[0..@min(line_text.len, 500)] }) catch return;
        _ = linux.write(s.log_fd, text.ptr, text.len);
    }

    fn line(s: *Server, cl: *Client, text: []const u8) void {
        s.logLine(cl, text);
        if (cl.list) |*l| {
            if (std.mem.eql(u8, text, "command_list_end")) {
                const items = l.items;
                var ok = true;
                for (items, 0..) |item, i| {
                    var out: std.ArrayList(u8) = .empty;
                    defer out.deinit(s.gpa);
                    const failed = s.execute(cl, item, &out, @intCast(i)) catch true;
                    s.send(cl, out.items);
                    if (failed) {
                        ok = false;
                        break;
                    }
                    if (cl.list_ok) s.send(cl, "list_OK\n");
                }
                for (items) |item| std.heap.page_allocator.free(item);
                l.deinit(std.heap.page_allocator);
                cl.list = null;
                if (ok) s.send(cl, "OK\n");
                return;
            }
            const copy = std.heap.page_allocator.dupe(u8, text) catch return;
            l.append(std.heap.page_allocator, copy) catch std.heap.page_allocator.free(copy);
            return;
        }
        if (std.mem.eql(u8, text, "command_list_begin") or std.mem.eql(u8, text, "command_list_ok_begin")) {
            cl.list = .empty;
            cl.list_ok = std.mem.eql(u8, text, "command_list_ok_begin");
            return;
        }
        if (cl.idle) {
            // While idle, MPD accepts only "noidle".
            if (std.mem.eql(u8, text, "noidle")) {
                cl.idle = false;
                s.flushIdle(cl, true);
            } else s.drop(cl);
            return;
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(s.gpa);
        // "complete": the answer has its end already (ACK, idle, close).
        const complete = s.execute(cl, text, &out, 0) catch true;
        if (cl.fd < 0) return;
        if (!complete) out.appendSlice(s.gpa, "OK\n") catch {};
        s.send(cl, out.items);
        _ = s.handled.fetchAdd(1, .monotonic);
    }

    fn send(s: *Server, cl: *Client, bytes: []const u8) void {
        _ = s;
        var sent: usize = 0;
        while (sent < bytes.len and cl.fd >= 0) {
            const rc = linux.write(cl.fd, bytes[sent..].ptr, bytes.len - sent);
            switch (linux.errno(rc)) {
                .SUCCESS => sent += rc,
                .AGAIN, .INTR => {
                    var p = [_]linux.pollfd{.{ .fd = cl.fd, .events = linux.POLL.OUT, .revents = 0 }};
                    _ = linux.poll(&p, 1, 1000);
                },
                else => return,
            }
        }
    }

    fn changed(s: *Server, mask: u8) void {
        for (&s.clients) |*cl| if (cl.fd >= 0) {
            cl.pending |= mask;
            if (cl.idle and cl.pending & cl.idle_mask != 0) {
                cl.idle = false;
                s.flushIdle(cl, false);
            }
        };
    }

    fn flushIdle(s: *Server, cl: *Client, all: bool) void {
        var buffer: [128]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buffer);
        const wanted = if (all) cl.pending else cl.pending & cl.idle_mask;
        if (wanted & player_changed != 0) w.writeAll("changed: player\n") catch {};
        if (wanted & mixer_changed != 0) w.writeAll("changed: mixer\n") catch {};
        if (wanted & options_changed != 0) w.writeAll("changed: options\n") catch {};
        w.writeAll("OK\n") catch {};
        cl.pending &= ~wanted;
        s.send(cl, w.buffered());
    }

    fn elapsed(s: *Server) u64 {
        if (s.state != .play) return s.elapsed_ms;
        return s.elapsed_ms + (nowNs() - s.since_ns) / std.time.ns_per_ms;
    }

    fn setElapsed(s: *Server, ms: u64) void {
        s.elapsed_ms = ms;
        s.since_ns = nowNs();
    }

    /// Go to the next song when the current one ends.
    fn advance(s: *Server) void {
        if (s.state != .play) return;
        if (s.elapsed() < songs[s.song].duration_ms) return;
        s.song = (s.song + 1) % songs.len;
        s.setElapsed(0);
        s.changed(player_changed);
    }

    fn execute(s: *Server, cl: *Client, text: []const u8, out: *std.ArrayList(u8), list_index: u32) !bool {
        var args_buffer: [8][]const u8 = undefined;
        var unquote_buffer: [4096]u8 = undefined;
        const args = splitArgs(text, &args_buffer, &unquote_buffer) catch return s.ack(out, 2, list_index, "", "bad quoting");
        if (args.len == 0) return s.ack(out, 5, list_index, "", "No command given");
        const cmd = args[0];
        const a = s.gpa;
        const eql = std.mem.eql;
        if (eql(u8, cmd, "ping") or eql(u8, cmd, "password") or eql(u8, cmd, "clearerror")) return false;
        if (eql(u8, cmd, "close")) {
            s.drop(cl);
            return true;
        }
        if (eql(u8, cmd, "commands")) {
            for (command_names) |name| try out.print(a, "command: {s}\n", .{name});
            return false;
        }
        if (eql(u8, cmd, "notcommands") or eql(u8, cmd, "tagtypes") or eql(u8, cmd, "outputs")) return false;
        if (eql(u8, cmd, "status")) {
            const song = songs[s.song];
            const e = @min(s.elapsed(), song.duration_ms);
            try out.print(a, "volume: {d}\nrepeat: {d}\nrandom: {d}\nsingle: 0\nconsume: 0\nplaylist: 1\nplaylistlength: {d}\nmixrampdb: 0\nstate: {s}\n", .{ s.volume, @intFromBool(s.repeat), @intFromBool(s.random), songs.len, @tagName(s.state) });
            if (s.state != .stop) {
                try out.print(a, "song: {d}\nsongid: {d}\ntime: {d}:{d}\nelapsed: {d}.{d:0>3}\nbitrate: 320\nduration: {d}.{d:0>3}\naudio: 44100:24:2\n", .{ s.song, s.song + 1, e / 1000, song.duration_ms / 1000, e / 1000, e % 1000, song.duration_ms / 1000, song.duration_ms % 1000 });
            }
            return false;
        }
        if (eql(u8, cmd, "currentsong")) {
            try songInfo(a, out, s.song);
            return false;
        }
        if (eql(u8, cmd, "playlistinfo")) {
            for (0..songs.len) |i| try songInfo(a, out, i);
            return false;
        }
        if (eql(u8, cmd, "readcomments")) {
            if (args.len < 2) return s.ack(out, 2, list_index, cmd, "too few arguments");
            const song = findSong(args[1]) orelse return s.ack(out, 50, list_index, cmd, "No such file");
            try out.print(a, "ENCODER: fake-mpd\n", .{});
            // Like MPD, the value is written as it is; lines of a
            // multi-line value follow without a "key: " prefix.
            if (song.lyrics_tag.len > 0) try out.print(a, "{s}: {s}\n", .{ song.lyrics_tag, std.mem.trimEnd(u8, song.lyrics, "\n") });
            return false;
        }
        if (eql(u8, cmd, "albumart") or eql(u8, cmd, "readpicture")) {
            if (args.len < 3) return s.ack(out, 2, list_index, cmd, "too few arguments");
            const index = findSongIndex(args[1]) orelse return s.ack(out, 50, list_index, cmd, "No such file");
            const offset = std.fmt.parseInt(usize, args[2], 10) catch return s.ack(out, 2, list_index, cmd, "bad offset");
            const song = songs[index];
            const has = if (eql(u8, cmd, "albumart")) song.cover_file else song.embedded;
            if (!has) {
                // MPD: albumart without a cover file is an error; readpicture
                // without a picture is an empty answer.
                if (eql(u8, cmd, "albumart")) return s.ack(out, 50, list_index, cmd, "No file exists");
                return false;
            }
            const bytes = s.covers[index];
            if (offset > bytes.len) return s.ack(out, 2, list_index, cmd, "Offset too large");
            const part = @min(bytes.len - offset, 8192);
            try out.print(a, "size: {d}\n", .{bytes.len});
            if (eql(u8, cmd, "readpicture")) try out.print(a, "type: image/png\n", .{});
            try out.print(a, "binary: {d}\n", .{part});
            try out.appendSlice(a, bytes[offset..][0..part]);
            try out.append(a, '\n');
            return false;
        }
        if (eql(u8, cmd, "idle")) {
            var mask: u8 = 0;
            for (args[1..]) |sub| {
                if (eql(u8, sub, "player")) mask |= player_changed;
                if (eql(u8, sub, "mixer")) mask |= mixer_changed;
                if (eql(u8, sub, "options")) mask |= options_changed;
            }
            cl.idle_mask = if (args.len > 1) mask else 0xff;
            cl.idle = true;
            if (cl.pending & cl.idle_mask != 0) {
                cl.idle = false;
                s.flushIdle(cl, false);
            }
            // The answer comes later ("changed: ...", then "OK").
            return true;
        }
        if (eql(u8, cmd, "noidle")) return false;
        if (eql(u8, cmd, "play") or eql(u8, cmd, "playid")) {
            if (args.len > 1) {
                const pos = std.fmt.parseInt(usize, args[1], 10) catch return s.ack(out, 2, list_index, cmd, "bad position");
                const index = if (eql(u8, cmd, "playid")) pos -| 1 else pos;
                if (index >= songs.len) return s.ack(out, 2, list_index, cmd, "Bad song index");
                s.song = index;
                s.setElapsed(0);
            } else if (s.state == .pause) s.setElapsed(s.elapsed_ms) else if (s.state == .stop) s.setElapsed(0);
            s.state = .play;
            s.changed(player_changed);
            return false;
        }
        if (eql(u8, cmd, "pause")) {
            const want_pause = if (args.len > 1) eql(u8, args[1], "1") else s.state == .play;
            if (want_pause and s.state == .play) {
                s.elapsed_ms = s.elapsed();
                s.state = .pause;
            } else if (!want_pause and s.state == .pause) {
                s.setElapsed(s.elapsed_ms);
                s.state = .play;
            }
            s.changed(player_changed);
            return false;
        }
        if (eql(u8, cmd, "stop")) {
            s.state = .stop;
            s.setElapsed(0);
            s.changed(player_changed);
            return false;
        }
        if (eql(u8, cmd, "next") or eql(u8, cmd, "previous")) {
            s.song = if (eql(u8, cmd, "next")) (s.song + 1) % songs.len else (s.song + songs.len - 1) % songs.len;
            s.setElapsed(0);
            if (s.state == .stop) s.state = .play;
            s.changed(player_changed);
            return false;
        }
        if (eql(u8, cmd, "seek") or eql(u8, cmd, "seekid") or eql(u8, cmd, "seekcur")) {
            const time_arg = if (eql(u8, cmd, "seekcur")) (if (args.len > 1) args[1] else "") else (if (args.len > 2) args[2] else "");
            if (time_arg.len == 0) return s.ack(out, 2, list_index, cmd, "too few arguments");
            if (!eql(u8, cmd, "seekcur")) {
                const pos = std.fmt.parseInt(usize, args[1], 10) catch return s.ack(out, 2, list_index, cmd, "bad position");
                const index = if (eql(u8, cmd, "seekid")) pos -| 1 else pos;
                if (index >= songs.len) return s.ack(out, 2, list_index, cmd, "Bad song index");
                s.song = index;
            }
            const relative = time_arg[0] == '+' or time_arg[0] == '-';
            const value = std.fmt.parseFloat(f64, time_arg) catch return s.ack(out, 2, list_index, cmd, "bad time");
            var target: f64 = value * 1000;
            if (relative) target += @floatFromInt(s.elapsed());
            const limit: f64 = @floatFromInt(songs[s.song].duration_ms);
            const ms: u64 = @intFromFloat(std.math.clamp(target, 0, limit));
            s.setElapsed(ms);
            s.changed(player_changed);
            return false;
        }
        if (eql(u8, cmd, "setvol") or eql(u8, cmd, "volume")) {
            if (args.len < 2) return s.ack(out, 2, list_index, cmd, "too few arguments");
            const v = std.fmt.parseInt(i32, args[1], 10) catch return s.ack(out, 2, list_index, cmd, "bad volume");
            const next: i32 = if (eql(u8, cmd, "volume")) @as(i32, s.volume) + v else v;
            if (eql(u8, cmd, "setvol") and (v < 0 or v > 100)) return s.ack(out, 2, list_index, cmd, "Invalid volume value");
            s.volume = @intCast(std.math.clamp(next, 0, 100));
            s.changed(mixer_changed);
            return false;
        }
        if (eql(u8, cmd, "random") or eql(u8, cmd, "repeat")) {
            if (args.len < 2) return s.ack(out, 2, list_index, cmd, "too few arguments");
            const on = eql(u8, args[1], "1");
            if (eql(u8, cmd, "random")) s.random = on else s.repeat = on;
            s.changed(options_changed);
            return false;
        }
        var buffer: [96]u8 = undefined;
        const message = std.fmt.bufPrint(&buffer, "unknown command \"{s}\"", .{cmd[0..@min(cmd.len, 60)]}) catch "unknown command";
        return s.ack(out, 5, list_index, "", message);
    }

    fn ack(s: *Server, out: *std.ArrayList(u8), code: u32, index: u32, cmd: []const u8, message: []const u8) bool {
        out.print(s.gpa, "ACK [{d}@{d}] {{{s}}} {s}\n", .{ code, index, cmd, message }) catch {};
        return true;
    }
};

const command_names = [_][]const u8{
    "albumart", "clearerror", "close", "command_list_begin", "command_list_end", "command_list_ok_begin",
    "commands", "currentsong", "idle", "next", "noidle", "notcommands", "outputs", "password", "pause",
    "ping", "play", "playid", "playlistinfo", "previous", "random", "readcomments", "readpicture",
    "repeat", "seek", "seekcur", "seekid", "setvol", "status", "stop", "tagtypes", "volume",
};

fn songInfo(a: std.mem.Allocator, out: *std.ArrayList(u8), i: usize) !void {
    const song = songs[i];
    try out.print(a, "file: {s}\nLast-Modified: 2026-01-01T00:00:00Z\nArtist: {s}\nAlbumArtist: {s}\nTitle: {s}\nAlbum: {s}\nTrack: {d}\nTime: {d}\nduration: {d}.{d:0>3}\nPos: {d}\nId: {d}\n", .{
        song.file, song.artist, song.artist, song.title, song.album, i + 1, song.duration_ms / 1000, song.duration_ms / 1000, song.duration_ms % 1000, i, i + 1,
    });
}

fn findSongIndex(file: []const u8) ?usize {
    for (songs, 0..) |song, i| if (std.mem.eql(u8, song.file, file)) return i;
    return null;
}

fn findSong(file: []const u8) ?Song {
    return songs[findSongIndex(file) orelse return null];
}

/// Split a command line into arguments. Double quotes group words; a
/// backslash in quotes escapes the next byte.
pub fn splitArgs(text: []const u8, out: *[8][]const u8, buffer: []u8) ![]const []const u8 {
    var n: usize = 0;
    var used: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        while (i < text.len and (text[i] == ' ' or text[i] == '\t')) i += 1;
        if (i == text.len) break;
        if (n == out.len) return error.TooManyArguments;
        const start = used;
        if (text[i] == '"') {
            i += 1;
            while (i < text.len and text[i] != '"') : (i += 1) {
                if (text[i] == '\\' and i + 1 < text.len) i += 1;
                if (used == buffer.len) return error.TooLong;
                buffer[used] = text[i];
                used += 1;
            }
            if (i == text.len) return error.Unterminated;
            i += 1;
        } else {
            while (i < text.len and text[i] != ' ' and text[i] != '\t') : (i += 1) {
                if (used == buffer.len) return error.TooLong;
                buffer[used] = text[i];
                used += 1;
            }
        }
        out[n] = buffer[start..used];
        n += 1;
    }
    return out[0..n];
}

fn nowNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

// PNG cover (stored deflate blocks, no compression) -------------------------

fn crc32(bytes: []const u8, start: u32) u32 {
    var crc = ~start;
    for (bytes) |b| {
        crc ^= b;
        for (0..8) |_| crc = if (crc & 1 != 0) (crc >> 1) ^ 0xEDB88320 else crc >> 1;
    }
    return ~crc;
}

fn chunk(a: std.mem.Allocator, out: *std.ArrayList(u8), kind: *const [4]u8, data: []const u8) !void {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(data.len), .big);
    try out.appendSlice(a, &len);
    try out.appendSlice(a, kind);
    try out.appendSlice(a, data);
    var crc: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc, crc32(data, crc32(kind, 0)), .big);
    try out.appendSlice(a, &crc);
}

/// A square RGB PNG: a diagonal gradient of the color with a ring and a dot.
pub fn coverPng(a: std.mem.Allocator, side: u32, color: [3]u8) ![]u8 {
    const row = 1 + side * 3;
    const raw = try a.alloc(u8, row * side);
    defer a.free(raw);
    const center = @as(f32, @floatFromInt(side)) / 2;
    for (0..side) |y| {
        raw[y * row] = 0;
        for (0..side) |x| {
            const fx: f32 = @floatFromInt(x);
            const fy: f32 = @floatFromInt(y);
            const t = (fx + fy) / @as(f32, @floatFromInt(2 * side));
            const d = @sqrt((fx - center) * (fx - center) + (fy - center) * (fy - center));
            const ring = @abs(d - center * 0.62) < center * 0.05;
            const dot = d < center * 0.12;
            const p = raw[y * row + 1 + x * 3 ..][0..3];
            for (p, color) |*o, base| {
                const v = @as(f32, @floatFromInt(base)) * (1.25 - 0.6 * t);
                o.* = if (ring or dot) 0xF2 else @intFromFloat(std.math.clamp(v, 0, 255));
            }
        }
    }
    var z: std.ArrayList(u8) = .empty;
    defer z.deinit(a);
    try z.appendSlice(a, &.{ 0x78, 0x01 });
    var pos: usize = 0;
    while (pos < raw.len) {
        const n = @min(raw.len - pos, 65535);
        const last = pos + n == raw.len;
        try z.append(a, @intFromBool(last));
        var hdr: [4]u8 = undefined;
        std.mem.writeInt(u16, hdr[0..2], @intCast(n), .little);
        std.mem.writeInt(u16, hdr[2..4], ~@as(u16, @intCast(n)), .little);
        try z.appendSlice(a, &hdr);
        try z.appendSlice(a, raw[pos..][0..n]);
        pos += n;
    }
    var s1: u32 = 1;
    var s2: u32 = 0;
    for (raw) |b| {
        s1 = (s1 + b) % 65521;
        s2 = (s2 + s1) % 65521;
    }
    var adler: [4]u8 = undefined;
    std.mem.writeInt(u32, &adler, (s2 << 16) | s1, .big);
    try z.appendSlice(a, &adler);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.appendSlice(a, "\x89PNG\r\n\x1a\n");
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], side, .big);
    std.mem.writeInt(u32, ihdr[4..8], side, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 2; // RGB
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;
    try chunk(a, &out, "IHDR", &ihdr);
    try chunk(a, &out, "IDAT", z.items);
    try chunk(a, &out, "IEND", "");
    return out.toOwnedSlice(a);
}

// Command line --------------------------------------------------------------------

var global_server: ?*Server = null;

fn onSignal(_: linux.SIG) callconv(.c) void {
    if (global_server) |s| s.stop();
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var options: Options = .{};
    var port_file: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const eql = std.mem.eql;
        if (i + 1 >= args.len) {
            std.debug.print("usage: fake-mpd [--port N] [--port-file FILE] [--log FILE] [--state play|pause|stop]\n", .{});
            return 2;
        }
        if (eql(u8, args[i], "--port")) {
            options.port = try std.fmt.parseInt(u16, args[i + 1], 10);
        } else if (eql(u8, args[i], "--port-file")) {
            port_file = args[i + 1];
        } else if (eql(u8, args[i], "--log")) {
            const rc = linux.open(args[i + 1].ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o644);
            if (linux.errno(rc) != .SUCCESS) return error.Log;
            options.log_fd = @intCast(rc);
        } else if (eql(u8, args[i], "--state")) {
            options.state = std.meta.stringToEnum(State, args[i + 1]) orelse return error.BadState;
        } else {
            std.debug.print("fake-mpd: unknown option {s}\n", .{args[i]});
            return 2;
        }
        i += 1;
    }
    const s = Server.init(init.gpa, options) catch |err| {
        std.debug.print("fake-mpd: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer s.deinit();
    global_server = s;
    var action: linux.Sigaction = .{ .handler = .{ .handler = onSignal }, .mask = linux.sigemptyset(), .flags = 0 };
    _ = linux.sigaction(linux.SIG.TERM, &action, null);
    _ = linux.sigaction(linux.SIG.INT, &action, null);
    if (port_file) |path| {
        var buffer: [16]u8 = undefined;
        const text = try std.fmt.bufPrint(&buffer, "{d}\n", .{s.port});
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = text });
    }
    std.debug.print("fake-mpd: listening on 127.0.0.1:{d}\n", .{s.port});
    s.run();
    return 0;
}

test "split arguments with quotes" {
    var out: [8][]const u8 = undefined;
    var buffer: [256]u8 = undefined;
    const args = try splitArgs("readcomments \"A \\\"B\\\"/c d.flac\" 0", &out, &buffer);
    try std.testing.expectEqual(@as(usize, 3), args.len);
    try std.testing.expectEqualStrings("A \"B\"/c d.flac", args[1]);
}

test "cover PNG has a valid signature and size" {
    const png = try coverPng(std.testing.allocator, 16, .{ 10, 20, 30 });
    defer std.testing.allocator.free(png);
    try std.testing.expectEqualStrings("\x89PNG\r\n\x1a\n", png[0..8]);
    try std.testing.expectEqual(@as(u32, 16), std.mem.readInt(u32, png[16..20], .big));
}
