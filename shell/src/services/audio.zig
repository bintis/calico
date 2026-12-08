// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Audio service: default sink/source volume & mute, device list, friendly
//! PipeWire descriptions, per-application output streams, and sound card
//! profiles via wpctl and pw-dump child processes (no pactl dependency).
const std = @import("std");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const proc = @import("../core/proc.zig");
const memory = @import("../core/memory.zig");

const Text = config.FixedText;

pub const Sink = struct {
    id: u32 = 0,
    name: Text(96) = .{},
    desc: Text(128) = .{},
    default: bool = false,

    pub fn displayName(s: *const Sink) []const u8 {
        return if (s.desc.len > 0) s.desc.slice() else s.name.slice();
    }
};

pub const Stream = struct {
    id: u32 = 0,
    app: Text(64) = .{},
    media: Text(96) = .{},
    volume: f32 = 1.0,
    muted: bool = false,
};

pub const Profile = struct {
    index: u32 = 0,
    name: Text(64) = .{},
    desc: Text(96) = .{},
    available: bool = true,

    pub fn displayName(p: *const Profile) []const u8 {
        return if (p.desc.len > 0) p.desc.slice() else p.name.slice();
    }
};

pub const Card = struct {
    id: u32 = 0,
    desc: Text(96) = .{},
    active_index: u32 = 0,
    profiles: [8]Profile = @splat(.{}),
    profile_n: u8 = 0,

    pub fn displayName(c: *const Card) []const u8 {
        return c.desc.slice();
    }

    pub fn activeProfileDesc(c: *const Card) []const u8 {
        for (c.profiles[0..c.profile_n]) |*p| {
            if (p.index == c.active_index) return p.displayName();
        }
        return if (c.profile_n > 0) c.profiles[0].displayName() else "";
    }
};

const max_stream_queries = 6;

pub const Audio = struct {
    pool: *proc.Pool,
    known: bool = false,
    volume: f32 = 0,
    muted: bool = false,
    sinks: [8]Sink = @splat(.{}),
    sink_n: usize = 0,
    busy: bool = false,
    pending: ?f32 = null,
    mic_known: bool = false,
    mic_volume: f32 = 0,
    mic_muted: bool = false,
    sources: [8]Sink = @splat(.{}),
    source_n: usize = 0,
    mic_busy: bool = false,
    mic_pending: ?f32 = null,
    streams: [12]Stream = @splat(.{}),
    stream_n: usize = 0,
    cards: [6]Card = @splat(.{}),
    card_n: usize = 0,
    stream_query_idx: usize = 0,
    stream_query_id: u32 = 0,
    stream_busy: bool = false,
    stream_pending_id: u32 = 0,
    stream_pending_vol: ?f32 = null,
    changed: bool = false,

    pub fn refresh(a: *Audio) void {
        _ = a.pool.run(&.{ "wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@" }, a, onVolume);
    }

    pub fn refreshMic(a: *Audio) void {
        _ = a.pool.run(&.{ "wpctl", "get-volume", "@DEFAULT_AUDIO_SOURCE@" }, a, onMicVolume);
    }

    pub fn refreshSinks(a: *Audio) void {
        _ = a.pool.run(&.{ "wpctl", "status", "-n" }, a, onStatus);
        _ = a.pool.run(&.{"pw-dump"}, a, onPwDump);
    }

    fn setChannel(a: *Audio, v: f32, comptime mic: bool) void {
        const clamped = std.math.clamp(v, 0, 1.5);
        const busy = if (mic) &a.mic_busy else &a.busy;
        if (mic) {
            a.mic_volume = clamped;
            a.mic_known = true;
        } else {
            a.volume = clamped;
            a.known = true;
        }
        a.changed = true;
        if (busy.*) {
            if (mic) a.mic_pending = clamped else a.pending = clamped;
            return;
        }
        busy.* = true;
        var buf: [16]u8 = undefined;
        const txt = std.fmt.bufPrint(&buf, "{d:.3}", .{clamped}) catch return;
        const dev = if (mic) "@DEFAULT_AUDIO_SOURCE@" else "@DEFAULT_AUDIO_SINK@";
        const cb = if (mic) onMicSet else onSet;
        if (!a.pool.run(&.{ "wpctl", "set-volume", "-l", "1.5", dev, txt }, a, cb)) busy.* = false;
    }

    pub fn set(a: *Audio, v: f32) void {
        a.setChannel(v, false);
    }

    pub fn setMic(a: *Audio, v: f32) void {
        a.setChannel(v, true);
    }

    pub fn step(a: *Audio, delta: f32) void {
        a.set(a.volume + delta);
    }

    pub fn toggleMute(a: *Audio) void {
        a.muted = !a.muted;
        a.changed = true;
        _ = a.pool.run(&.{ "wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle" }, a, onSet);
    }

    pub fn toggleMicMute(a: *Audio) void {
        a.mic_muted = !a.mic_muted;
        a.changed = true;
        _ = a.pool.run(&.{ "wpctl", "set-mute", "@DEFAULT_AUDIO_SOURCE@", "toggle" }, a, onMicSet);
    }

    pub fn setDefault(a: *Audio, id: u32) void {
        var buffer: [16]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "{d}", .{id}) catch return;
        _ = a.pool.run(&.{ "wpctl", "set-default", text }, a, onDefault);
    }

    pub fn setStreamVolume(a: *Audio, id: u32, v: f32) void {
        const clamped = std.math.clamp(v, 0, 1.5);
        for (a.streams[0..a.stream_n]) |*s| if (s.id == id) {
            s.volume = clamped;
            break;
        };
        a.changed = true;
        if (a.stream_busy) {
            a.stream_pending_id = id;
            a.stream_pending_vol = clamped;
            return;
        }
        a.stream_busy = true;
        var id_buf: [16]u8 = undefined;
        var vol_buf: [16]u8 = undefined;
        const id_text = std.fmt.bufPrint(&id_buf, "{d}", .{id}) catch {
            a.stream_busy = false;
            return;
        };
        const vol_text = std.fmt.bufPrint(&vol_buf, "{d:.3}", .{clamped}) catch {
            a.stream_busy = false;
            return;
        };
        if (!a.pool.run(&.{ "wpctl", "set-volume", "-l", "1.5", id_text, vol_text }, a, onStreamSet)) {
            a.stream_busy = false;
        }
    }

    pub fn toggleStreamMute(a: *Audio, id: u32) void {
        for (a.streams[0..a.stream_n]) |*s| if (s.id == id) {
            s.muted = !s.muted;
            break;
        };
        a.changed = true;
        var id_buf: [16]u8 = undefined;
        const id_text = std.fmt.bufPrint(&id_buf, "{d}", .{id}) catch return;
        _ = a.pool.run(&.{ "wpctl", "set-mute", id_text, "toggle" }, a, onStreamMute);
    }

    pub fn setCardProfile(a: *Audio, card_id: u32, profile_idx: u32) void {
        for (a.cards[0..a.card_n]) |*card| if (card.id == card_id) {
            card.active_index = profile_idx;
            break;
        };
        a.changed = true;
        var cid_buf: [16]u8 = undefined;
        var pid_buf: [16]u8 = undefined;
        const cid = std.fmt.bufPrint(&cid_buf, "{d}", .{card_id}) catch return;
        const pid = std.fmt.bufPrint(&pid_buf, "{d}", .{profile_idx}) catch return;
        _ = a.pool.run(&.{ "wpctl", "set-profile", cid, pid }, a, onDefault);
    }

    fn queryNextStream(a: *Audio) void {
        const limit = @min(a.stream_n, max_stream_queries);
        if (a.stream_query_idx >= limit) {
            a.stream_query_id = 0;
            return;
        }
        const id = a.streams[a.stream_query_idx].id;
        a.stream_query_id = id;
        var buf: [16]u8 = undefined;
        const id_text = std.fmt.bufPrint(&buf, "{d}", .{id}) catch return;
        if (!a.pool.run(&.{ "wpctl", "get-volume", id_text }, a, onStreamVolume)) {
            a.stream_query_id = 0;
        }
    }
};

fn self(context: *anyopaque) *Audio {
    return @ptrCast(@alignCast(context));
}

fn applyVol(out: []const u8, known: *bool, busy: bool, vol: *f32, muted: *bool) void {
    if (parseVolume(out)) |v| {
        known.* = true;
        if (!busy) vol.* = v.volume;
        muted.* = v.muted;
    } else known.* = false;
}

fn onVolume(context: *anyopaque, output: []const u8) void {
    const a = self(context);
    applyVol(output, &a.known, a.busy, &a.volume, &a.muted);
    a.changed = true;
}

fn onMicVolume(context: *anyopaque, output: []const u8) void {
    const a = self(context);
    applyVol(output, &a.mic_known, a.mic_busy, &a.mic_volume, &a.mic_muted);
    a.changed = true;
}

fn onSet(context: *anyopaque, _: []const u8) void {
    const a = self(context);
    a.busy = false;
    if (a.pending) |v| {
        a.pending = null;
        return a.set(v);
    }
    a.refresh();
}

fn onMicSet(context: *anyopaque, _: []const u8) void {
    const a = self(context);
    a.mic_busy = false;
    if (a.mic_pending) |v| {
        a.mic_pending = null;
        return a.setMic(v);
    }
    a.refreshMic();
}

fn onStreamSet(context: *anyopaque, _: []const u8) void {
    const a = self(context);
    a.stream_busy = false;
    if (a.stream_pending_vol) |v| {
        const id = a.stream_pending_id;
        a.stream_pending_vol = null;
        a.setStreamVolume(id, v);
    }
}

fn onStreamMute(context: *anyopaque, _: []const u8) void {
    const a = self(context);
    a.stream_query_idx = 0;
    a.queryNextStream();
}

fn onStreamVolume(context: *anyopaque, output: []const u8) void {
    const a = self(context);
    if (parseVolume(output)) |v| {
        for (a.streams[0..a.stream_n]) |*s| if (s.id == a.stream_query_id) {
            if (!a.stream_busy) s.volume = v.volume;
            s.muted = v.muted;
            break;
        };
        a.changed = true;
    }
    a.stream_query_idx += 1;
    a.queryNextStream();
}

fn onDefault(context: *anyopaque, _: []const u8) void {
    const a = self(context);
    a.refresh();
    a.refreshMic();
    a.refreshSinks();
}

fn preserveDesc(dst: []Sink, old_list: []const Sink) void {
    for (dst) |*s| for (old_list) |*old| if (old.id == s.id and old.desc.len > 0) {
        s.desc.set(old.desc.slice());
        break;
    };
}

fn onStatus(context: *anyopaque, output: []const u8) void {
    const a = self(context);
    const old_sinks = a.sinks;
    const old_sn = a.sink_n;
    const old_sources = a.sources;
    const old_src_n = a.source_n;
    a.sink_n = parseSinks(output, &a.sinks);
    a.source_n = parseSources(output, &a.sources);
    preserveDesc(a.sinks[0..a.sink_n], old_sinks[0..old_sn]);
    preserveDesc(a.sources[0..a.source_n], old_sources[0..old_src_n]);
    a.changed = true;
}

fn onPwDump(context: *anyopaque, output: []const u8) void {
    const a = self(context);
    parsePwDump(a, a.pool.gpa, output);
    a.changed = true;
    if (a.stream_n > 0) {
        a.stream_query_idx = 0;
        a.queryNextStream();
    }
}

pub const Volume = struct { volume: f32, muted: bool };

pub fn parseVolume(text: []const u8) ?Volume {
    const at = std.mem.indexOf(u8, text, "Volume:") orelse return null;
    var it = std.mem.tokenizeAny(u8, text[at + 7 ..], " \n");
    const number = it.next() orelse return null;
    const v = std.fmt.parseFloat(f32, number) catch return null;
    return .{ .volume = v, .muted = std.mem.indexOf(u8, text, "[MUTED]") != null };
}

/// The sinks of "wpctl status -n" (the "Sinks:" block of the Audio section).
pub fn parseSinks(text: []const u8, out: []Sink) usize {
    return parseSection(text, "Sinks:", out);
}

/// The input sources of "wpctl status -n" (the "Sources:" block of Audio).
pub fn parseSources(text: []const u8, out: []Sink) usize {
    return parseSection(text, "Sources:", out);
}

fn parseSection(text: []const u8, header: []const u8, out: []Sink) usize {
    var n: usize = 0;
    var in_audio = false;
    var in_block = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        if (std.mem.eql(u8, std.mem.trim(u8, raw, " \r\t"), "Audio")) {
            in_audio = true;
            continue;
        }
        if (in_audio and raw.len > 0 and raw[0] != ' ' and !std.mem.startsWith(u8, raw, "│") and !std.mem.startsWith(u8, raw, "├") and !std.mem.startsWith(u8, raw, "└")) {
            break;
        }
        if (std.mem.indexOf(u8, raw, header) != null) {
            in_block = true;
            continue;
        }
        if (!in_block) continue;
        var line = std.mem.trimStart(u8, raw, " │├└─\t");
        if (line.len == 0) break;
        if (std.mem.endsWith(u8, std.mem.trimEnd(u8, line, " "), ":")) break;
        var default = false;
        if (line[0] == '*') {
            default = true;
            line = std.mem.trimStart(u8, line[1..], " ");
        }
        const dot = std.mem.indexOfScalar(u8, line, '.') orelse continue;
        const id = std.fmt.parseInt(u32, line[0..dot], 10) catch continue;
        var name = std.mem.trim(u8, line[dot + 1 ..], " ");
        if (std.mem.indexOf(u8, name, " [vol:")) |cut| name = name[0..cut];
        if (n == out.len) break;
        out[n] = .{ .id = id, .default = default };
        out[n].name.set(name);
        n += 1;
    }
    return n;
}

fn jsonStr(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    return switch (obj.get(key) orelse return null) {
        .string => |s| if (s.len > 0) s else null,
        else => null,
    };
}

fn jsonU32(obj: std.json.ObjectMap, key: []const u8) ?u32 {
    return switch (obj.get(key) orelse return null) {
        .integer => |i| if (i >= 0 and i <= std.math.maxInt(u32)) @intCast(i) else null,
        else => null,
    };
}

fn jsonObj(obj: std.json.ObjectMap, key: []const u8) ?std.json.ObjectMap {
    return switch (obj.get(key) orelse return null) { .object => |o| o, else => null };
}

fn jsonArr(obj: std.json.ObjectMap, key: []const u8) ?[]const std.json.Value {
    return switch (obj.get(key) orelse return null) { .array => |arr| arr.items, else => null };
}

fn firstProp(props: std.json.ObjectMap, keys: []const []const u8) []const u8 {
    for (keys) |k| if (jsonStr(props, k)) |s| return s;
    return "";
}

fn upsertDesc(list: []Sink, count: *usize, id: u32, name: []const u8, desc: []const u8) void {
    for (list[0..count.*]) |*s| if (s.id == id) {
        if (desc.len > 0) s.desc.set(desc);
        if (s.name.len == 0 and name.len > 0) s.name.set(name);
        return;
    };
    if (count.* < list.len) {
        var s: Sink = .{ .id = id };
        if (name.len > 0) s.name.set(name);
        if (desc.len > 0) s.desc.set(desc);
        list[count.*] = s;
        count.* += 1;
    }
}

fn parseProfileEntry(entry: std.json.ObjectMap) ?Profile {
    const idx = jsonU32(entry, "index") orelse return null;
    var p: Profile = .{ .index = idx };
    if (jsonStr(entry, "name")) |nm| p.name.set(nm);
    if (jsonStr(entry, "description")) |ds| p.desc.set(ds);
    if (entry.get("available")) |av| {
        p.available = switch (av) {
            .string => |s| !std.mem.eql(u8, s, "no"),
            .bool => |b| b,
            else => true,
        };
    }
    return p;
}

/// Parse pw-dump JSON in a local arena (freed and trimmed before return) to
/// populate friendly sink/source descriptions, playing app streams, and sound
/// card profiles.
pub fn parsePwDump(a: *Audio, gpa: std.mem.Allocator, output: []const u8) void {
    if (output.len == 0) return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer {
        arena.deinit();
        memory.trimHeap();
    }
    const root = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), output, .{}) catch return;
    if (root != .array) return;

    const old_streams = a.streams;
    const old_stream_n = a.stream_n;
    a.stream_n = 0;
    a.card_n = 0;

    for (root.array.items) |item| {
        const obj = switch (item) {
            .object => |o| o,
            else => continue,
        };
        const id = jsonU32(obj, "id") orelse continue;
        const kind = jsonStr(obj, "type") orelse continue;
        const info = jsonObj(obj, "info") orelse continue;
        const props = jsonObj(info, "props") orelse continue;
        const media_class = jsonStr(props, "media.class") orelse continue;

        if (std.mem.eql(u8, kind, "PipeWire:Interface:Node")) {
            if (std.mem.eql(u8, media_class, "Audio/Sink")) {
                const desc = firstProp(props, &.{ "node.description", "node.nick", "alsa.card_name" });
                const name = firstProp(props, &.{"node.name"});
                upsertDesc(&a.sinks, &a.sink_n, id, name, desc);
            } else if (std.mem.eql(u8, media_class, "Audio/Source")) {
                const desc = firstProp(props, &.{ "node.description", "node.nick", "alsa.card_name" });
                const name = firstProp(props, &.{"node.name"});
                upsertDesc(&a.sources, &a.source_n, id, name, desc);
            } else if (std.mem.eql(u8, media_class, "Stream/Output/Audio")) {
                if (a.stream_n >= a.streams.len) continue;
                const app = firstProp(props, &.{ "application.name", "node.name", "application.process.binary" });
                const media = firstProp(props, &.{"media.name"});
                var st: Stream = .{ .id = id };
                st.app.set(if (app.len > 0) app else i18n.t("services.audio.app_stream"));
                if (media.len > 0) st.media.set(media);
                for (old_streams[0..old_stream_n]) |prev| if (prev.id == id) {
                    st.volume = prev.volume;
                    st.muted = prev.muted;
                    break;
                };
                a.streams[a.stream_n] = st;
                a.stream_n += 1;
            }
        } else if (std.mem.eql(u8, kind, "PipeWire:Interface:Device") and std.mem.eql(u8, media_class, "Audio/Device")) {
            if (a.card_n >= a.cards.len) continue;
            const desc = firstProp(props, &.{ "device.description", "alsa.card_name", "device.nick", "device.name" });
            var card: Card = .{ .id = id };
            card.desc.set(if (desc.len > 0) desc else i18n.t("services.audio.device"));
            if (jsonObj(info, "params")) |params| {
                if (jsonArr(params, "Profile")) |prof_arr| {
                    if (prof_arr.len > 0) {
                        if (prof_arr[0] == .object) {
                            card.active_index = jsonU32(prof_arr[0].object, "index") orelse 0;
                        }
                    }
                }
                if (jsonArr(params, "EnumProfile")) |enum_arr| {
                    const keep_all = enum_arr.len <= card.profiles.len;
                    for ([_]bool{ true, false }) |pass1| {
                        if (!pass1 and (keep_all or card.profile_n >= card.profiles.len)) break;
                        for (enum_arr) |ev| {
                            if (card.profile_n >= card.profiles.len) break;
                            if (ev != .object) continue;
                            const prof = parseProfileEntry(ev.object) orelse continue;
                            const act = prof.index == card.active_index;
                            if ((keep_all or prof.available or act) != pass1) continue;
                            card.profiles[card.profile_n] = prof;
                            card.profile_n += 1;
                        }
                    }
                }
            }
            a.cards[a.card_n] = card;
            a.card_n += 1;
        }
    }
}

test "parse wpctl volume" {
    const v = parseVolume("Volume: 0.40 [MUTED]\n").?;
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), v.volume, 0.001);
    try std.testing.expect(v.muted);
    try std.testing.expect(!parseVolume("Volume: 1.00\n").?.muted);
    try std.testing.expect(parseVolume("error") == null);
}

test "parse wpctl sinks" {
    const text =
        \\Audio
        \\ ├─ Devices:
        \\ │      42. alsa_card.pci-0000_00_1f.3
        \\ │
        \\ ├─ Sinks:
        \\ │  *   48. alsa_output.pci.analog-stereo [vol: 0.40]
        \\ │      51. alsa_output.hdmi-stereo [vol: 1.00]
        \\ │
        \\ ├─ Sources:
        \\ │  *   55. alsa_input.usb-mic.mono [vol: 0.90]
        \\ │      56. alsa_input.pci.analog-stereo [vol: 1.00]
        \\ │
        \\Video
        \\ ├─ Sources:
        \\ │      99. v4l2_camera
    ;
    var sinks: [4]Sink = @splat(.{});
    const n = parseSinks(text, &sinks);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expect(sinks[0].default);
    try std.testing.expectEqual(@as(u32, 51), sinks[1].id);
    try std.testing.expectEqualStrings("alsa_output.hdmi-stereo", sinks[1].name.slice());
    try std.testing.expectEqualStrings("alsa_output.hdmi-stereo", sinks[1].displayName());
    var sources: [4]Sink = @splat(.{});
    const sn = parseSources(text, &sources);
    try std.testing.expectEqual(@as(usize, 2), sn);
    try std.testing.expect(sources[0].default);
    try std.testing.expectEqual(@as(u32, 55), sources[0].id);
    try std.testing.expectEqualStrings("alsa_input.usb-mic.mono", sources[0].name.slice());
}

test "parse pw-dump sinks, sources, streams and card profiles" {
    const sample =
        \\[
        \\  {
        \\    "id": 59,
        \\    "type": "PipeWire:Interface:Node",
        \\    "info": {
        \\      "props": {
        \\        "media.class": "Audio/Sink",
        \\        "node.name": "alsa_output.pci-0000_03_00.1.hdmi-stereo-extra3",
        \\        "node.description": "HDA ATI HDMI Digital Stereo (HDMI 4)"
        \\      }
        \\    }
        \\  },
        \\  {
        \\    "id": 58,
        \\    "type": "PipeWire:Interface:Node",
        \\    "info": {
        \\      "props": {
        \\        "media.class": "Audio/Source",
        \\        "node.name": "alsa_input.usb-capture",
        \\        "node.description": "UGREEN HDMI Capture Analog Stereo"
        \\      }
        \\    }
        \\  },
        \\  {
        \\    "id": 88,
        \\    "type": "PipeWire:Interface:Node",
        \\    "info": {
        \\      "props": {
        \\        "media.class": "Stream/Output/Audio",
        \\        "application.name": "Firefox",
        \\        "media.name": "Lo-Fi Radio"
        \\      }
        \\    }
        \\  },
        \\  {
        \\    "id": 55,
        \\    "type": "PipeWire:Interface:Device",
        \\    "info": {
        \\      "props": {
        \\        "media.class": "Audio/Device",
        \\        "device.description": "HDA ATI HDMI"
        \\      },
        \\      "params": {
        \\        "EnumProfile": [
        \\          {"index": 0, "name": "off", "description": "Off", "available": "yes"},
        \\          {"index": 1, "name": "output:hdmi-stereo", "description": "Digital Stereo (HDMI)", "available": "no"},
        \\          {"index": 4, "name": "output:hdmi-stereo-extra3", "description": "Digital Stereo (HDMI 4)", "available": "yes"}
        \\        ],
        \\        "Profile": [
        \\          {"index": 4, "name": "output:hdmi-stereo-extra3", "description": "Digital Stereo (HDMI 4)", "available": "yes"}
        \\        ]
        \\      }
        \\    }
        \\  }
        \\]
    ;

    var audio: Audio = .{ .pool = undefined };
    audio.sink_n = 1;
    audio.sinks[0] = .{ .id = 59, .default = true };
    audio.sinks[0].name.set("alsa_output.pci-0000_03_00.1.hdmi-stereo-extra3");

    parsePwDump(&audio, std.testing.allocator, sample);

    try std.testing.expectEqual(@as(usize, 1), audio.sink_n);
    try std.testing.expect(audio.sinks[0].default);
    try std.testing.expectEqualStrings("HDA ATI HDMI Digital Stereo (HDMI 4)", audio.sinks[0].displayName());

    try std.testing.expectEqual(@as(usize, 1), audio.source_n);
    try std.testing.expectEqualStrings("UGREEN HDMI Capture Analog Stereo", audio.sources[0].displayName());

    try std.testing.expectEqual(@as(usize, 1), audio.stream_n);
    try std.testing.expectEqual(@as(u32, 88), audio.streams[0].id);
    try std.testing.expectEqualStrings("Firefox", audio.streams[0].app.slice());
    try std.testing.expectEqualStrings("Lo-Fi Radio", audio.streams[0].media.slice());

    try std.testing.expectEqual(@as(usize, 1), audio.card_n);
    try std.testing.expectEqual(@as(u32, 55), audio.cards[0].id);
    try std.testing.expectEqualStrings("HDA ATI HDMI", audio.cards[0].displayName());
    try std.testing.expectEqual(@as(u32, 4), audio.cards[0].active_index);
    try std.testing.expectEqual(@as(u8, 3), audio.cards[0].profile_n);
    try std.testing.expect(!audio.cards[0].profiles[1].available);
    try std.testing.expectEqualStrings("Digital Stereo (HDMI 4)", audio.cards[0].activeProfileDesc());
}
