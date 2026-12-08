// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
const std = @import("std");
const zui = @import("zui");
const neoline = @import("neoline.zig");

pub const Icon = enum(u8) {
    previous,
    next,
    play,
    pause,
    chevron_left,
    chevron_right,
    close,
    plus,
    minus,
    check,
    sun,
    cloud,
    partly_cloudy,
    rain,
    snow,
    fog,
    thunder,
    calendar,
    sliders,
    music,
    image,
    monitor,
    grid,
    lyrics,
    shuffle,
    repeat,
    speaker,
    volume_low,
    volume_mute,
    wifi,
    wifi_off,
    ethernet,
    bell,
    moon,
    power,
    lock,
    logout,
    restart,
    bluetooth,
    battery,
    tiling,
    search,
    folder,
    trash,
    terminal,
    apps,
    user,
    window,
    list,
    calculator,
    settings,
    layout_scroll,
    layout_float,
    mic,
    mic_off,
    eye,
    copy,
    paste,
    cut,
    pin,
    file,
    sparkle,
    cpu,
    memory,
    github,
    eye_off,
    chevron_up,
    chevron_down,
    globe,
};

const tau = std.math.tau;
const pi = std.math.pi;

pub const Builder = struct {
    commands: [128]zui.Command = undefined,
    n: usize = 0,
    dots: [12][3]f32 = undefined,
    dot_n: usize = 0,

    fn put(b: *Builder, command: zui.Command) void {
        if (b.n == b.commands.len) return;
        b.commands[b.n] = command;
        b.n += 1;
    }

    fn move(b: *Builder, x: f32, y: f32) void {
        b.put(.{ .move = .{ x, y } });
    }

    fn line(b: *Builder, x: f32, y: f32) void {
        b.put(.{ .line = .{ x, y } });
    }

    fn seg(b: *Builder, x0: f32, y0: f32, x1: f32, y1: f32) void {
        b.move(x0, y0);
        b.line(x1, y1);
    }

    fn poly(b: *Builder, pts: []const [2]f32, close_path: bool) void {
        if (pts.len == 0) return;
        b.move(pts[0][0], pts[0][1]);
        for (pts[1..]) |pt| b.line(pt[0], pt[1]);
        if (close_path) b.put(.close);
    }

    fn segs(b: *Builder, ls: []const [4]f32) void {
        for (ls) |s| b.seg(s[0], s[1], s[2], s[3]);
    }

    fn arc(b: *Builder, cx: f32, cy: f32, r: f32, from: f32, to: f32, clockwise: bool) void {
        b.put(.{ .arc = .{
            .center = .{ cx, cy }, .radius = r, .from = from, .to = to, .clockwise = clockwise,
        } });
    }

    fn arcOpen(b: *Builder, cx: f32, cy: f32, r: f32, from: f32, to: f32, clockwise: bool) void {
        b.move(cx + r * @cos(from), cy + r * @sin(from));
        b.arc(cx, cy, r, from, to, clockwise);
    }

    fn speaker(b: *Builder) void {
        b.poly(&.{
            .{ 2.5, 6.2 }, .{ 4.8, 6.2 }, .{ 8, 3.2 },
            .{ 8, 12.8 },  .{ 4.8, 9.8 }, .{ 2.5, 9.8 },
        }, true);
    }

    fn waves(b: *Builder, n: u8, cx: f32, cy: f32) void {
        const radii = [_]f32{ 3, 6, 9 };
        for (radii[0..n]) |r| b.arcOpen(cx, cy, r, -pi * 0.75, -pi * 0.25, true);
    }

    fn circle(b: *Builder, cx: f32, cy: f32, r: f32) void {
        b.move(cx + r, cy);
        b.arc(cx, cy, r, 0, tau, true);
        b.put(.close);
    }

    fn dot(b: *Builder, cx: f32, cy: f32, r: f32) void {
        if (b.dot_n == b.dots.len) return;
        b.dots[b.dot_n] = .{ cx, cy, r };
        b.dot_n += 1;
    }

    fn rounded(b: *Builder, x: f32, y: f32, w: f32, h: f32, r: f32) void {
        b.move(x + r, y);
        b.line(x + w - r, y);
        b.arc(x + w - r, y + r, r, -pi / 2.0, 0, true);
        b.line(x + w, y + h - r);
        b.arc(x + w - r, y + h - r, r, 0, pi / 2.0, true);
        b.line(x + r, y + h);
        b.arc(x + r, y + h - r, r, pi / 2.0, pi, true);
        b.line(x, y + r);
        b.arc(x + r, y + r, r, pi, pi * 1.5, true);
        b.put(.close);
    }

    fn cloud(b: *Builder, dy: f32) void {
        b.move(4.5, 12.5 + dy);
        b.line(11.8, 12.5 + dy);
        b.arc(11.8, 10 + dy, 2.5, pi / 2.0, -pi / 2.0, false);
        b.arc(8.3, 8.2 + dy, 3.4, -0.17, -pi + 0.55, false);
        b.arc(4.5, 10 + dy, 2.5, -pi / 2.0, -pi * 1.5, false);
        b.put(.close);
    }
};

pub fn build(icon: Icon) Builder {
    var b: Builder = .{};
    switch (icon) {
        .previous => {
            b.seg(4, 3.5, 4, 12.5);
            b.poly(&.{ .{ 12, 3.5 }, .{ 6.5, 8 }, .{ 12, 12.5 } }, true);
        },
        .next => {
            b.seg(12, 3.5, 12, 12.5);
            b.poly(&.{ .{ 4, 3.5 }, .{ 9.5, 8 }, .{ 4, 12.5 } }, true);
        },
        .play => b.poly(&.{ .{ 5, 3 }, .{ 13, 8 }, .{ 5, 13 } }, true),
        .pause => b.segs(&.{ .{ 5.5, 3.5, 5.5, 12.5 }, .{ 10.5, 3.5, 10.5, 12.5 } }),
        .chevron_left => b.poly(&.{ .{ 10, 3.5 }, .{ 5.5, 8 }, .{ 10, 12.5 } }, false),
        .chevron_right => b.poly(&.{ .{ 6, 3.5 }, .{ 10.5, 8 }, .{ 6, 12.5 } }, false),
        .close => b.segs(&.{ .{ 4, 4, 12, 12 }, .{ 12, 4, 4, 12 } }),
        .plus => b.segs(&.{ .{ 8, 3, 8, 13 }, .{ 3, 8, 13, 8 } }),
        .minus => b.seg(3, 8, 13, 8),
        .check => b.poly(&.{ .{ 3, 8.5 }, .{ 6.5, 12 }, .{ 13, 4.5 } }, false),
        .sun => {
            b.circle(8, 8, 2.8);
            for (0..8) |i| {
                const a = @as(f32, @floatFromInt(i)) * tau / 8.0;
                const ca = @cos(a);
                const sa = @sin(a);
                b.seg(8 + 4.6 * ca, 8 + 4.6 * sa, 8 + 6.2 * ca, 8 + 6.2 * sa);
            }
        },
        .cloud => b.cloud(0),
        .partly_cloudy => {
            b.move(3.2, 6.6);
            b.arc(6, 6, 2.8, pi * 0.95, pi * 1.9, true);
            b.segs(&.{ .{ 6, 1.2, 6, 2 }, .{ 1.6, 4.4, 2.3, 4.8 }, .{ 10.4, 4.4, 9.7, 4.8 } });
            b.cloud(1.5);
        },
        .rain => {
            b.cloud(-2.5);
            b.segs(&.{
                .{ 5.5, 12.5, 4.8, 14.5 }, .{ 8.5, 12.5, 7.8, 14.5 }, .{ 11.5, 12.5, 10.8, 14.5 },
            });
        },
        .snow => {
            b.cloud(-2.5);
            b.dot(5.2, 13.2, 0.9);
            b.dot(8.2, 14.3, 0.9);
            b.dot(11.2, 13.2, 0.9);
        },
        .fog => b.segs(&.{ .{ 2.5, 5, 13.5, 5 }, .{ 4, 8, 12, 8 }, .{ 2.5, 11, 13.5, 11 } }),
        .thunder => {
            b.cloud(-2.5);
            b.poly(&.{ .{ 8.8, 11 }, .{ 7, 13 }, .{ 9, 13 }, .{ 7.2, 15 } }, false);
        },
        .calendar => {
            b.rounded(2.5, 3.5, 11, 10, 2);
            b.segs(&.{ .{ 2.5, 6.8, 13.5, 6.8 }, .{ 5.5, 2, 5.5, 4.5 }, .{ 10.5, 2, 10.5, 4.5 } });
        },
        .sliders => {
            b.segs(&.{ .{ 2.5, 5, 13.5, 5 }, .{ 2.5, 11, 13.5, 11 } });
            b.circle(6, 5, 1.6);
            b.circle(10, 11, 1.6);
        },
        .music => {
            b.circle(5, 12, 2);
            b.poly(&.{ .{ 7, 12 }, .{ 7, 3 }, .{ 12.5, 4.5 } }, false);
        },
        .image => {
            b.rounded(2.5, 3, 11, 10, 2);
            b.poly(&.{
                .{ 2.8, 11.2 }, .{ 6.5, 7.5 }, .{ 9.5, 10.5 }, .{ 11, 9 }, .{ 13.2, 11.2 },
            }, false);
            b.dot(10.5, 6, 1.1);
        },
        .monitor => {
            b.rounded(2, 3, 12, 8, 1.8);
            b.segs(&.{ .{ 8, 11, 8, 13.5 }, .{ 5.5, 13.5, 10.5, 13.5 } });
        },
        .grid => for ([_]f32{ 2.5, 9 }) |x| for ([_]f32{ 2.5, 9 }) |y| {
            b.rounded(x, y, 4.5, 4.5, 1.2);
        },
        .lyrics => b.segs(&.{ .{ 2.5, 4, 13.5, 4 }, .{ 2.5, 8, 10.5, 8 }, .{ 2.5, 12, 12, 12 } }),
        .shuffle => {
            b.poly(&.{ .{ 2.5, 4.5 }, .{ 5.5, 4.5 }, .{ 10.5, 11.5 }, .{ 13.5, 11.5 } }, false);
            b.poly(&.{ .{ 2.5, 11.5 }, .{ 5.5, 11.5 }, .{ 10.5, 4.5 }, .{ 13.5, 4.5 } }, false);
            b.poly(&.{ .{ 11.5, 2.5 }, .{ 13.5, 4.5 }, .{ 11.5, 6.5 } }, false);
            b.poly(&.{ .{ 11.5, 9.5 }, .{ 13.5, 11.5 }, .{ 11.5, 13.5 } }, false);
        },
        .repeat => {
            b.seg(3, 9, 3, 7);
            b.arc(5.5, 7, 2.5, pi, pi * 1.5, true);
            b.line(12.5, 4.5);
            b.poly(&.{ .{ 10.5, 2.5 }, .{ 12.5, 4.5 }, .{ 10.5, 6.5 } }, false);
            b.seg(13, 7, 13, 9);
            b.arc(10.5, 9, 2.5, 0, pi / 2.0, true);
            b.line(3.5, 11.5);
            b.poly(&.{ .{ 5.5, 9.5 }, .{ 3.5, 11.5 }, .{ 5.5, 13.5 } }, false);
        },
        .speaker => {
            b.speaker();
            b.arcOpen(8, 8, 3, -0.85, 0.85, true);
            b.arcOpen(8, 8, 5.6, -0.85, 0.85, true);
        },
        .volume_low => {
            b.speaker();
            b.arcOpen(8, 8, 3, -0.85, 0.85, true);
        },
        .volume_mute => {
            b.speaker();
            b.segs(&.{ .{ 10.5, 6, 14, 10 }, .{ 14, 6, 10.5, 10 } });
        },
        .wifi, .wifi_off => {
            b.waves(3, 8, 13.2);
            b.dot(8, 13, 1.1);
            if (icon == .wifi_off) b.seg(2.5, 2.5, 13.5, 13.5);
        },
        .ethernet => {
            b.rounded(6, 2, 4, 3.5, 0.9);
            b.seg(8, 5.5, 8, 8);
            b.poly(&.{ .{ 3.5, 10 }, .{ 3.5, 8 }, .{ 12.5, 8 }, .{ 12.5, 10 } }, false);
            b.rounded(1.5, 10, 4, 3.5, 0.9);
            b.rounded(10.5, 10, 4, 3.5, 0.9);
        },
        .bell => {
            b.segs(&.{ .{ 3, 11.5, 13, 11.5 }, .{ 4.5, 11.5, 4.5, 7.5 } });
            b.arc(8, 7.5, 3.5, pi, 2 * pi, true);
            b.line(11.5, 11.5);
            b.seg(6.6, 13.8, 9.4, 13.8);
        },
        .moon => {
            b.arcOpen(8, 8, 5.6, -pi / 3.0, -pi / 3.0 - pi * 1.5, false);
            b.put(.{ .cubic = .{ .{ 9.2, 10.4 }, .{ 7.4, 6.2 }, .{ 10.8, 3.15 } } });
        },
        .power => {
            b.arcOpen(8, 8.6, 5.2, -pi / 2.0 + 0.75, -pi / 2.0 - 0.75 + 2 * pi, true);
            b.seg(8, 2, 8, 7.6);
        },
        .lock => {
            b.rounded(3.5, 7.5, 9, 6.5, 1.6);
            b.seg(5.3, 7.5, 5.3, 5.5);
            b.arc(8, 5.5, 2.7, pi, 2 * pi, true);
            b.line(10.7, 7.5);
        },
        .logout => {
            b.poly(&.{ .{ 9, 2.5 }, .{ 3.5, 2.5 }, .{ 3.5, 13.5 }, .{ 9, 13.5 } }, false);
            b.seg(6.5, 8, 13.5, 8);
            b.poly(&.{ .{ 11, 5.5 }, .{ 13.5, 8 }, .{ 11, 10.5 } }, false);
        },
        .restart => {
            b.arcOpen(8, 8.5, 5, -pi / 2.0, pi * 1.2, true);
            b.poly(&.{ .{ 6.2, 1.8 }, .{ 8, 3.5 }, .{ 6.2, 5.2 } }, false);
        },
        .bluetooth => b.poly(&.{
            .{ 4.5, 5 }, .{ 11.5, 11 }, .{ 8, 14 }, .{ 8, 2 }, .{ 11.5, 5 }, .{ 4.5, 11 },
        }, false),
        .battery => {
            b.rounded(2, 4.5, 11, 7, 1.8);
            b.seg(14.2, 7, 14.2, 9);
        },
        .tiling => {
            b.rounded(2.5, 3, 11, 10, 1.8);
            b.segs(&.{ .{ 8, 3, 8, 13 }, .{ 8, 8, 13.5, 8 } });
        },
        .search => {
            b.circle(7, 7, 4.2);
            b.seg(10.2, 10.2, 13.5, 13.5);
        },
        .folder => b.poly(&.{
            .{ 2.5, 4 }, .{ 6.3, 4 }, .{ 7.8, 5.8 }, .{ 13.5, 5.8 },
            .{ 13.5, 12.5 }, .{ 2.5, 12.5 },
        }, true),
        .trash => {
            b.seg(3, 4.5, 13, 4.5);
            b.poly(&.{ .{ 4.5, 4.5 }, .{ 5.3, 13.5 }, .{ 10.7, 13.5 }, .{ 11.5, 4.5 } }, false);
            b.poly(&.{ .{ 6.5, 4.5 }, .{ 6.5, 2.5 }, .{ 9.5, 2.5 }, .{ 9.5, 4.5 } }, false);
        },
        .terminal => {
            b.rounded(2, 3, 12, 10, 1.8);
            b.poly(&.{ .{ 4.8, 6 }, .{ 6.8, 8 }, .{ 4.8, 10 } }, false);
            b.seg(8.2, 10, 11, 10);
        },
        .apps => for (0..3) |i| for (0..3) |j| {
            const x = 4 + 4 * @as(f32, @floatFromInt(i));
            const y = 4 + 4 * @as(f32, @floatFromInt(j));
            b.dot(x, y, 1.15);
        },
        .user => {
            b.circle(8, 5.5, 2.8);
            b.arcOpen(8, 14, 5, pi, 2 * pi, true);
        },
        .window => {
            b.rounded(2, 3, 12, 10, 1.8);
            b.seg(2, 6, 14, 6);
        },
        .list => for ([_]f32{ 4, 8, 12 }) |y| {
            b.dot(3, y, 1.1);
            b.seg(6, y, 13.5, y);
        },
        .calculator => {
            b.rounded(3, 1.5, 10, 13, 2);
            b.seg(5.5, 4.5, 10.5, 4.5);
            for (0..3) |i| for (0..2) |j| {
                const x = 5.5 + 2.5 * @as(f32, @floatFromInt(i));
                const y = 8.5 + 3 * @as(f32, @floatFromInt(j));
                b.dot(x, y, 0.8);
            };
        },
        .settings => {
            // A gear: a ring with 8 teeth. The hole of the ring is the center hole.
            // Each tooth is an open path with two legs and a flat top. The legs are
            // 1.2 apart, so the 1.4 stroke fills the tooth. A full tooth is a block,
            // and the icon does not look like `.sun`.
            b.circle(8, 8, 3.8);
            for (0..8) |i| {
                const a = @as(f32, @floatFromInt(i)) * tau / 8.0;
                const ca = @cos(a);
                const sa = @sin(a);
                const tx = -0.6 * sa;
                const ty = 0.6 * ca;
                b.move(8 + 3.8 * ca - tx, 8 + 3.8 * sa - ty);
                b.line(8 + 6.3 * ca - tx, 8 + 6.3 * sa - ty);
                b.line(8 + 6.3 * ca + tx, 8 + 6.3 * sa + ty);
                b.line(8 + 3.8 * ca + tx, 8 + 3.8 * sa + ty);
            }
        },
        .layout_scroll => {
            b.rounded(1.8, 3, 12.4, 10, 1.8);
            b.segs(&.{ .{ 4.8, 3, 4.8, 13 }, .{ 11.2, 3, 11.2, 13 } });
        },
        .layout_float => {
            b.rounded(2, 2.5, 8.2, 6.8, 1.5);
            b.rounded(5.8, 6.7, 8.2, 6.8, 1.5);
            b.seg(5.8, 9.2, 14, 9.2);
        },
        .mic, .mic_off => {
            b.rounded(6, 2, 4, 6.8, 2);
            b.arcOpen(8, 7.6, 4.2, 0.15, pi - 0.15, true);
            b.segs(&.{ .{ 8, 11.8, 8, 14 }, .{ 5.5, 14, 10.5, 14 } });
            if (icon == .mic_off) b.seg(2.5, 2.5, 13.5, 13.5);
        },
        .eye, .eye_off => {
            b.move(1.8, 8);
            b.put(.{ .cubic = .{ .{ 4.5, 3.8 }, .{ 11.5, 3.8 }, .{ 14.2, 8 } } });
            b.put(.{ .cubic = .{ .{ 11.5, 12.2 }, .{ 4.5, 12.2 }, .{ 1.8, 8 } } });
            if (icon == .eye) {
                b.put(.close);
                b.circle(8, 8, 2.1);
            } else b.seg(2.6, 13.4, 13.4, 2.6);
        },
        .copy => {
            b.rounded(5.5, 5.5, 8.0, 8.5, 1.5);
            b.poly(&.{
                .{ 10.5, 5.5 }, .{ 10.5, 3.5 }, .{ 3.5, 3.5 }, .{ 3.5, 11.5 }, .{ 5.5, 11.5 },
            }, false);
        },
        .paste => {
            b.rounded(3.5, 3.5, 9.0, 10.5, 1.5);
            b.rounded(6.0, 2.0, 4.0, 2.5, 0.8);
            b.segs(&.{ .{ 6.0, 8.0, 10.0, 8.0 }, .{ 6.0, 10.5, 9.5, 10.5 } });
        },
        .cut => {
            b.circle(4.5, 12.0, 2.0);
            b.circle(11.5, 12.0, 2.0);
            b.segs(&.{ .{ 5.8, 10.5, 12.5, 3.0 }, .{ 10.2, 10.5, 3.5, 3.0 } });
        },
        .pin => {
            b.seg(5.0, 3.0, 11.0, 3.0);
            b.poly(&.{ .{ 6.0, 3.0 }, .{ 5.0, 8.5 }, .{ 11.0, 8.5 }, .{ 10.0, 3.0 } }, false);
            b.seg(8.0, 8.5, 8.0, 14.0);
        },
        .file => {
            b.poly(&.{
                .{ 4.0, 2.0 }, .{ 9.5, 2.0 }, .{ 12.5, 5.0 }, .{ 12.5, 14.0 }, .{ 4.0, 14.0 },
            }, true);
            b.poly(&.{ .{ 9.5, 2.0 }, .{ 9.5, 5.0 }, .{ 12.5, 5.0 } }, false);
        },
        .sparkle => b.poly(&.{
            .{ 8.0, 2.0 }, .{ 9.6, 6.4 }, .{ 14.0, 8.0 }, .{ 9.6, 9.6 },
            .{ 8.0, 14.0 }, .{ 6.4, 9.6 }, .{ 2.0, 8.0 }, .{ 6.4, 6.4 },
        }, true),
        .cpu => {
            b.rounded(4.4, 4.4, 7.2, 7.2, 1.4);
            b.rounded(6.5, 6.5, 3.0, 3.0, 0.5);
            b.segs(&.{
                .{ 6.4, 2.0, 6.4, 4.4 }, .{ 9.6, 2.0, 9.6, 4.4 },
                .{ 6.4, 11.6, 6.4, 14.0 }, .{ 9.6, 11.6, 9.6, 14.0 },
                .{ 2.0, 6.4, 4.4, 6.4 }, .{ 2.0, 9.6, 4.4, 9.6 },
                .{ 11.6, 6.4, 14.0, 6.4 }, .{ 11.6, 9.6, 14.0, 9.6 },
            });
        },
        .memory => {
            b.rounded(2.0, 4.4, 12.0, 6.4, 1.4);
            b.segs(&.{
                .{ 4.8, 6.2, 4.8, 9.0 }, .{ 8.0, 6.2, 8.0, 9.0 }, .{ 11.2, 6.2, 11.2, 9.0 },
                .{ 4.2, 10.8, 4.2, 13.0 }, .{ 6.8, 10.8, 6.8, 13.0 },
                .{ 9.2, 10.8, 9.2, 13.0 }, .{ 11.8, 10.8, 11.8, 13.0 },
            });
        },
        .github => {
            b.circle(8.0, 8.0, 6.0);
            b.dot(5.8, 6.0, 0.85);
            b.dot(10.2, 6.0, 0.85);
            b.dot(8.0, 10.8, 0.85);
            b.segs(&.{
                .{ 5.8, 6.8, 8.0, 8.4 }, .{ 10.2, 6.8, 8.0, 8.4 }, .{ 8.0, 8.4, 8.0, 10.2 },
            });
        },
        .chevron_up => b.poly(&.{ .{ 4.2, 10.0 }, .{ 8.0, 6.0 }, .{ 11.8, 10.0 } }, false),
        .chevron_down => b.poly(&.{ .{ 4.2, 6.0 }, .{ 8.0, 10.0 }, .{ 11.8, 6.0 } }, false),
        .globe => {
            b.circle(8.0, 8.0, 6.0);
            b.seg(2.0, 8.0, 14.0, 8.0);
            b.move(8.0, 2.0);
            b.put(.{ .cubic = .{ .{ 5.0, 4.8 }, .{ 5.0, 11.2 }, .{ 8.0, 14.0 } } });
            b.move(8.0, 2.0);
            b.put(.{ .cubic = .{ .{ 11.0, 4.8 }, .{ 11.0, 11.2 }, .{ 8.0, 14.0 } } });
        },
    }
    return b;
}

pub fn draw(scene: *zui.Scene, icon: Icon, rect: zui.Rect, color: zui.Color) void {
    drawScaled(scene, icon, rect, color, 1.0);
}

pub fn drawScaled(
    scene: *zui.Scene,
    icon: Icon,
    rect: zui.Rect,
    color: zui.Color,
    width_mul: f32,
) void {
    // The paths use local coordinates under a translation to the icon corner.
    // zui keys a rasterized path by its commands and the scale, not by the
    // translation. So an icon that moves (dock magnify, scrolling lists,
    // animations) keeps its one atlas entry, and the path atlas does not fill
    // with copies of the same icon at other positions.
    const s = if (scene.scale > 0) scene.scale else 1;
    const tx = @round(rect.x * s) / s;
    const ty = @round(rect.y * s) / s;
    scene.push(0, .{ .transform = .{ 1, 0, 0, 1, tx, ty } });
    defer scene.pop();
    const local: zui.Rect = .{ .x = 0, .y = 0, .w = rect.w, .h = rect.h };
    drawLocal(scene, icon, local, color, width_mul);
}

/// The NeoLine drawing for `icon`, or null when the icon uses its built-in drawing.
/// NeoLine draws `settings` as a ring with eight rays, and that drawing looks like
/// `sun`. Thus `settings` uses the built-in gear.
fn neolineSource(icon: Icon) ?[]const u8 {
    return if (icon == .settings) null else neoline.source(icon);
}

/// Draw an icon in the rectangle rect of the current coordinates.
fn drawLocal(
    scene: *zui.Scene,
    icon: Icon,
    rect: zui.Rect,
    color: zui.Color,
    width_mul: f32,
) void {
    if (neolineSource(icon)) |svg| {
        var paths: [neoline.max_paths]neoline.Parsed = undefined;
        const n = neoline.parse(svg, rect, &paths);
        for (paths[0..n]) |*p| {
            var c = color;
            c[3] *= p.opacity;
            scene.item(
                0,
                .{ .path = .{ .commands = p.commands[0..p.n], .fill = .{ .color = c } } },
            );
        }
        if (n > 0) return;
    }
    var b = build(icon);
    const k = rect.w / 16;
    for (b.commands[0..b.n]) |*command| switch (command.*) {
        .move, .line => |*p| p.* = .{ rect.x + p[0] * k, rect.y + p[1] * k },
        .cubic => |*q| for (q) |*p| {
            p.* = .{ rect.x + p[0] * k, rect.y + p[1] * k };
        },
        .arc => |*a| {
            a.center = .{ rect.x + a.center[0] * k, rect.y + a.center[1] * k };
            a.radius *= k;
        },
        .close => {},
    };
    if (b.n > 0) scene.item(0, .{ .path = .{
        .commands = b.commands[0..b.n],
        .stroke = .{
            .width = 1.4 * width_mul * k, .color = color, .join = .round, .cap = .round,
        },
    } });
    const dmul = @max(@as(f32, 1.0), width_mul * 0.72);
    for (b.dots[0..b.dot_n]) |d| {
        var dot: Builder = .{};
        dot.circle(rect.x + d[0] * k, rect.y + d[1] * k, d[2] * k * dmul);
        scene.item(0, .{ .path = .{
            .commands = dot.commands[0..dot.n], .fill = .{ .color = color },
        } });
    }
}

test "every icon builds inside the grid" {
    for (std.enums.values(Icon)) |icon| {
        const b = build(icon);
        try std.testing.expect((b.n > 0 or b.dot_n > 0) and b.n < b.commands.len);
        for (b.commands[0..b.n]) |command| switch (command) {
            .move, .line => |p| try std.testing.expect(p[0] >= 0 and p[0] <= 16 and p[1] >= 0 and p[1] <= 16),
            else => {},
        };
    }
}