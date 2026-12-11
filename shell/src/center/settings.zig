// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
const std = @import("std");
const config = @import("../core/config.zig");

pub const Unit = enum { celsius, fahrenheit };
pub const Tab = enum(u8) { overview, media, calendar, wallpapers, weather, system };
pub const shown_default = [_]Tab{ .overview, .media, .calendar, .wallpapers, .weather, .system };

pub const file_name = "calico-center/config.toml";
pub const max_dirs = 8;
pub const Text = config.FixedPath;

pub const Settings = struct {
    city: Text = .{},
    place: Text = .{},
    latitude: ?f64 = null,
    longitude: ?f64 = null,
    unit: Unit = .celsius,
    gpu: Text = .{},
    dirs: [max_dirs]Text = @splat(.{}),
    dir_count: usize = 0,
    mpd_host: Text = .{},
    mpd_port: u16 = 6600,
    mpd_enabled: bool = true,
    music_dir: Text = .{},
    hidden: std.EnumSet(Tab) = .empty,

    pub fn defaults() Settings {
        var s: Settings = .{};
        s.gpu.set("auto");
        s.mpd_host.set("127.0.0.1");
        return s;
    }

    pub fn shown(s: *const Settings, tab: Tab) bool {
        return tab == .overview or !s.hidden.contains(tab);
    }

    pub fn dirSlice(s: *const Settings) []const Text {
        return s.dirs[0..s.dir_count];
    }

    pub fn addDir(s: *Settings, path: []const u8) bool {
        if (s.dir_count == max_dirs or path.len == 0 or path.len > 255) return false;
        for (s.dirSlice()) |d| if (std.mem.eql(u8, d.slice(), path)) return false;
        s.dirs[s.dir_count].set(path);
        s.dir_count += 1;
        return true;
    }

    pub fn removeDir(s: *Settings, index: usize) void {
        if (index >= s.dir_count) return;
        for (index..s.dir_count - 1) |i| s.dirs[i] = s.dirs[i + 1];
        s.dir_count -= 1;
    }
};

pub fn parse(text: []const u8) Settings {
    var s = Settings.defaults();
    var section: []const u8 = "";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            section = std.mem.trim(u8, line[1 .. std.mem.indexOfScalar(u8, line, ']') orelse line.len], " ");
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const value = std.mem.trim(u8, line[eq + 1 ..], " \t");
        apply(&s, section, key, value);
    }
    return s;
}

pub fn apply(s: *Settings, section: []const u8, key: []const u8, value: []const u8) void {
    const eql = std.mem.eql;
    var buffer: [256]u8 = undefined;
    if (eql(u8, section, "weather")) {
        if (eql(u8, key, "city")) s.city.set(string(value, &buffer) orelse "");
        if (eql(u8, key, "place")) s.place.set(string(value, &buffer) orelse "");
        if (eql(u8, key, "latitude")) s.latitude = std.fmt.parseFloat(f64, value) catch null;
        if (eql(u8, key, "longitude")) s.longitude = std.fmt.parseFloat(f64, value) catch null;
        if (eql(u8, key, "unit")) {
            s.unit = std.meta.stringToEnum(Unit, string(value, &buffer) orelse "") orelse .celsius;
        }
    } else if (eql(u8, section, "system")) {
        if (eql(u8, key, "gpu")) s.gpu.set(string(value, &buffer) orelse "auto");
    } else if (eql(u8, section, "wallpaper") and eql(u8, key, "directories")) {
        var items = Strings{ .rest = value };
        while (items.next(&buffer)) |item| _ = s.addDir(item);
    } else if (eql(u8, section, "mpd")) {
        if (eql(u8, key, "host")) s.mpd_host.set(string(value, &buffer) orelse "127.0.0.1");
        if (eql(u8, key, "port")) s.mpd_port = std.fmt.parseInt(u16, value, 10) catch 6600;
        if (eql(u8, key, "enabled")) s.mpd_enabled = !eql(u8, value, "false");
        if (eql(u8, key, "music_directory")) s.music_dir.set(string(value, &buffer) orelse "");
    } else if (eql(u8, section, "tabs") and eql(u8, key, "hidden")) {
        var items = Strings{ .rest = value };
        while (items.next(&buffer)) |item| {
            if (std.meta.stringToEnum(Tab, item)) |tab| if (tab != .overview) s.hidden.insert(tab);
        }
    }
}

fn string(value: []const u8, buffer: []u8) ?[]const u8 {
    if (value.len < 2 or value[0] != '"') return null;
    var n: usize = 0;
    var i: usize = 1;
    while (i < value.len and value[i] != '"') : (i += 1) {
        var byte = value[i];
        if (byte == '\\' and i + 1 < value.len) {
            i += 1;
            byte = switch (value[i]) {
                'n' => '\n',
                't' => '\t',
                else => value[i],
            };
        }
        if (n == buffer.len) return null;
        buffer[n] = byte;
        n += 1;
    }
    return buffer[0..n];
}

const Strings = struct {
    rest: []const u8,

    fn next(it: *Strings, buffer: []u8) ?[]const u8 {
        const start = std.mem.indexOfScalar(u8, it.rest, '"') orelse return null;
        var end = start + 1;
        while (end < it.rest.len and it.rest[end] != '"') : (end += 1) {
            if (it.rest[end] == '\\') end += 1;
        }
        if (end >= it.rest.len) return null;
        const item = string(it.rest[start .. end + 1], buffer);
        it.rest = it.rest[end + 1 ..];
        return item;
    }
};

fn quoted(w: *std.Io.Writer, value: []const u8) !void {
    try w.writeByte('"');
    for (value) |byte| switch (byte) {
        '"', '\\' => {
            try w.writeByte('\\');
            try w.writeByte(byte);
        },
        '\n' => try w.writeAll("\\n"),
        else => try w.writeByte(byte),
    };
    try w.writeByte('"');
}

pub fn write(w: *std.Io.Writer, s: *const Settings) !void {
    try w.writeAll("# calico-center settings. calico-center writes this " ++
        "file.\n\n[weather]\ncity = ");
    try quoted(w, s.city.slice());
    try w.writeAll("\nplace = ");
    try quoted(w, s.place.slice());
    if (s.latitude) |v| try w.print("\nlatitude = {d:.4}", .{v});
    if (s.longitude) |v| try w.print("\nlongitude = {d:.4}", .{v});
    try w.print("\nunit = \"{s}\"\n\n[system]\ngpu = ", .{@tagName(s.unit)});
    try quoted(w, s.gpu.slice());
    try w.writeAll("\n\n[wallpaper]\ndirectories = [");
    for (s.dirSlice(), 0..) |d, i| {
        if (i > 0) try w.writeAll(", ");
        try quoted(w, d.slice());
    }
    try w.writeAll("]\n\n[mpd]\nhost = ");
    try quoted(w, s.mpd_host.slice());
    try w.print("\nport = {d}\nenabled = {}\nmusic_directory = ", .{ s.mpd_port, s.mpd_enabled });
    try quoted(w, s.music_dir.slice());
    try w.writeAll("\n\n[tabs]\nhidden = [");
    var first = true;
    var it = s.hidden.iterator();
    while (it.next()) |tab| {
        if (!first) try w.writeAll(", ");
        first = false;
        try w.print("\"{s}\"", .{@tagName(tab)});
    }
    try w.writeAll("]\n");
}

test "settings round trip" {
    var s = Settings.defaults();
    s.city.set("São \"Paulo\"");
    s.latitude = -23.55;
    s.longitude = -46.63;
    s.unit = .fahrenheit;
    _ = s.addDir("/home/u/Pictures/Wallpapers");
    _ = s.addDir("/tmp/a\\b");
    s.hidden.insert(.system);
    s.mpd_port = 6601;
    var buffer: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try write(&w, &s);
    const back = parse(w.buffered());
    try std.testing.expectEqualStrings(s.city.slice(), back.city.slice());
    try std.testing.expectApproxEqAbs(@as(f64, -23.55), back.latitude.?, 1e-6);
    try std.testing.expectEqual(Unit.fahrenheit, back.unit);
    try std.testing.expectEqual(@as(usize, 2), back.dir_count);
    try std.testing.expectEqualStrings("/tmp/a\\b", back.dirs[1].slice());
    try std.testing.expect(!back.shown(.system));
    try std.testing.expect(back.shown(.overview));
    try std.testing.expectEqual(@as(u16, 6601), back.mpd_port);
}

test "defaults for a missing or broken file" {
    const s = parse("[weather]\ncity = broken\n[mpd]\nport = x\n");
    try std.testing.expectEqualStrings("auto", s.gpu.slice());
    try std.testing.expectEqual(@as(u16, 6600), s.mpd_port);
    try std.testing.expectEqual(@as(usize, 0), s.city.len);
}
