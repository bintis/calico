// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Plugin options: the settings a plugin declares in plugin.toml.
//!
//!     option = "key|Label|toggle|true"
//!     option = "fps|Frame limit|choice|30=30 fps,60=60 fps,0=No limit"
//!     opt.fps = "60"
//!
//! A toggle has the values "true" and "false". A choice has the values
//! before "=". The fourth field of a toggle is its default value; a choice
//! defaults to its first value. The settings program shows the options on
//! the plugin page. Scripts read them as CALICO_OPT_<KEY> (key in upper case).
const std = @import("std");
const config = @import("../core/config.zig");
const Text = config.FixedText;

pub const max_options = 8;
pub const max_choices = 8;

pub const Kind = enum(u8) { toggle, choice };

pub const Option = struct {
    key: Text(24) = .{},
    label: Text(48) = .{},
    kind: Kind = .toggle,
    /// Choices "value=Label,value=Label" or the toggle default.
    spec: Text(192) = .{},
    value: Text(64) = .{},
    defined: bool = false,

    /// The current value, or the default when the value is not set.
    pub fn current(o: *const Option) []const u8 {
        if (o.value.len > 0) return o.value.slice();
        return switch (o.kind) {
            .toggle => if (std.mem.eql(u8, o.spec.slice(), "true")) "true" else "false",
            .choice => if (o.choiceAt(0)) |c| c.value else "",
        };
    }

    pub fn isOn(o: *const Option) bool {
        return std.mem.eql(u8, o.current(), "true");
    }

    pub const Choice = struct { value: []const u8, label: []const u8 };

    pub fn choiceCount(o: *const Option) usize {
        if (o.kind != .choice or o.spec.len == 0) return 0;
        return @min(std.mem.count(u8, o.spec.slice(), ",") + 1, max_choices);
    }

    pub fn choiceAt(o: *const Option, index: usize) ?Choice {
        if (o.kind != .choice) return null;
        var it = std.mem.splitScalar(u8, o.spec.slice(), ',');
        var i: usize = 0;
        while (it.next()) |raw| : (i += 1) {
            if (i != index) continue;
            const item = std.mem.trim(u8, raw, " ");
            const eq = std.mem.indexOfScalar(u8, item, '=') orelse
                return .{ .value = item, .label = item };
            return .{ .value = item[0..eq], .label = item[eq + 1 ..] };
        }
        return null;
    }

    /// Index of the current value in the choices (0 when not found).
    pub fn selected(o: *const Option) usize {
        const cur = o.current();
        for (0..o.choiceCount()) |i| {
            if (o.choiceAt(i)) |c| if (std.mem.eql(u8, c.value, cur)) return i;
        }
        return 0;
    }
};

pub const Options = struct {
    items: [max_options]Option = @splat(.{}),
    n: u8 = 0,

    pub fn slice(os: *Options) []Option {
        return os.items[0..os.n];
    }

    pub fn constSlice(os: *const Options) []const Option {
        return os.items[0..os.n];
    }

    fn entry(os: *Options, key: []const u8) ?*Option {
        for (os.items[0..os.n]) |*o| if (o.key.eqlStr(key)) return o;
        if (os.n == max_options or key.len == 0 or key.len > 24) return null;
        const o = &os.items[os.n];
        o.* = .{};
        o.key.set(key);
        os.n += 1;
        return o;
    }

    /// Add the definition "key|Label|kind|spec".
    pub fn define(os: *Options, text: []const u8) void {
        var it = std.mem.splitScalar(u8, text, '|');
        const key = std.mem.trim(u8, it.next() orelse return, " ");
        const o = os.entry(key) orelse return;
        o.label.set(std.mem.trim(u8, it.next() orelse key, " "));
        const kind = std.mem.trim(u8, it.next() orelse "toggle", " ");
        o.kind = std.meta.stringToEnum(Kind, kind) orelse .toggle;
        o.spec.set(std.mem.trim(u8, it.rest(), " "));
        o.defined = true;
    }

    /// Set the value of "key". A value that comes before its definition is kept.
    pub fn set(os: *Options, key: []const u8, value: []const u8) void {
        const o = os.entry(key) orelse return;
        o.value.set(value);
    }

    pub fn find(os: *const Options, key: []const u8) ?*const Option {
        for (os.items[0..os.n]) |*o| if (o.key.eqlStr(key)) return o;
        return null;
    }

    /// Write the definitions and the values as plugin.toml lines.
    pub fn write(os: *const Options, w: *std.Io.Writer) !void {
        for (os.items[0..os.n]) |*o| {
            if (!o.defined) continue;
            try w.print("option = \"{s}|{s}|{s}|{s}\"\n", .{
                o.key.slice(), o.label.slice(), @tagName(o.kind), o.spec.slice(),
            });
        }
        for (os.items[0..os.n]) |*o| {
            if (o.value.len == 0) continue;
            try w.print("opt.{s} = \"{s}\"\n", .{ o.key.slice(), o.value.slice() });
        }
    }

    /// Write "export CALICO_OPT_KEY='value' " for every option.
    pub fn exportEnv(os: *const Options, w: *std.Io.Writer) !void {
        for (os.items[0..os.n]) |*o| {
            try w.writeAll("export CALICO_OPT_");
            for (o.key.slice()) |ch| {
                const up = std.ascii.toUpper(ch);
                try w.writeByte(if (std.ascii.isAlphanumeric(up)) up else '_');
            }
            try w.writeAll("='");
            for (o.current()) |ch| if (ch != '\'') try w.writeByte(ch);
            try w.writeAll("' && ");
        }
    }
};

test "plugin options parse, defaults, choices and env export" {
    var os: Options = .{};
    os.set("fps", "60");
    os.define("fps|帧率|choice|30=30 帧,60=60 帧,0=不限");
    os.define("pause|全屏时暂停|toggle|true");
    try std.testing.expectEqual(@as(u8, 2), os.n);
    const fps = os.find("fps").?;
    try std.testing.expectEqual(@as(usize, 3), fps.choiceCount());
    try std.testing.expectEqual(@as(usize, 1), fps.selected());
    try std.testing.expectEqualStrings("不限", fps.choiceAt(2).?.label);
    try std.testing.expect(os.find("pause").?.isOn());
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try os.exportEnv(&w);
    try std.testing.expectEqualStrings(
        "export CALICO_OPT_FPS='60' && export CALICO_OPT_PAUSE='true' && ",
        w.buffered(),
    );
    w = .fixed(&buf);
    try os.write(&w);
    var back: Options = .{};
    var lines = std.mem.splitScalar(u8, w.buffered(), '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "option = \"")) back.define(line[10 .. line.len - 1]);
        if (std.mem.startsWith(u8, line, "opt.fps = ")) back.set("fps", "60");
    }
    try std.testing.expectEqual(@as(usize, 1), back.find("fps").?.selected());
}
