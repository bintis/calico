// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Media (prototype): the current MPRIS player through "playerctl --follow"
//! (one line per change). Controls through playerctl. Later a native MPRIS
//! client on the shell D-Bus connection replaces both (resource phase).
const std = @import("std");
const config = @import("../core/config.zig");
const proc = @import("../core/proc.zig");

pub const Media = struct {
    pool: *proc.Pool,
    job: ?*proc.Job = null,
    status: config.FixedText(16) = .{},
    player: config.FixedText(48) = .{},
    artist: config.FixedText(128) = .{},
    title_buf: config.FixedText(192) = .{},
    changed: bool = false,

    pub fn start(m: *Media) void {
        m.job = m.pool.watch(&.{
            "playerctl",                                         "--follow", "metadata", "--format",
            "{{status}}\t{{playerName}}\t{{artist}}\t{{title}}",
        }, m, onLine);
    }

    pub fn present(m: *const Media) bool {
        return m.title_buf.len > 0 or m.artist.len > 0;
    }

    pub fn playing(m: *const Media) bool {
        return m.status.eqlStr("Playing");
    }

    pub fn title(m: *const Media) []const u8 {
        return if (m.title_buf.len > 0) m.title_buf.slice() else m.artist.slice();
    }

    pub fn artistText(m: *const Media) []const u8 {
        return m.artist.slice();
    }

    /// A key of the song: a hash of the title and the artist. 0: no song.
    pub fn songKey(m: *const Media) u64 {
        if (m.title().len == 0) return 0;
        var h = std.hash.Wyhash.init(0);
        h.update(m.title());
        h.update("\x00");
        h.update(m.artist.slice());
        return h.final();
    }

    pub fn playerText(m: *const Media) []const u8 {
        return m.player.slice();
    }

    pub fn control(m: *Media, verb: []const u8) void {
        _ = m.pool.run(&.{ "playerctl", verb }, m, onDone);
        if (std.mem.eql(u8, verb, "play-pause")) {
            m.status.set(if (m.playing()) "Paused" else "Playing");
            m.changed = true;
        }
    }
};

fn onLine(context: *anyopaque, line: []const u8) void {
    const m: *Media = @ptrCast(@alignCast(context));
    var f = std.mem.splitScalar(u8, line, '\t');
    m.status.set(f.next() orelse "");
    m.player.set(f.next() orelse "");
    m.artist.set(f.next() orelse "");
    m.title_buf.set(f.next() orelse "");
    if (m.status.len == 0) {
        m.title_buf.len = 0;
        m.artist.len = 0;
    }
    m.changed = true;
}

fn onDone(_: *anyopaque, _: []const u8) void {}
