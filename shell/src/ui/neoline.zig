// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! NeoLine icons (MIT, Morzilla, https://github.com/Morzilla/neoline-icons)
//! for the in-shell icon set. The SVG files in neoline/ are embedded. Each
//! path is parsed when it is drawn and filled at the target size, so the
//! icons are sharp at every output scale.
const std = @import("std");
const zui = @import("zui");
const Icon = @import("icons.zig").Icon;

const files = .{
    .{ "previous", @embedFile("neoline/previous.svg") },
    .{ "next", @embedFile("neoline/next.svg") },
    .{ "play", @embedFile("neoline/play.svg") },
    .{ "pause", @embedFile("neoline/pause.svg") },
    .{ "chevron_left", @embedFile("neoline/chevron_left.svg") },
    .{ "chevron_right", @embedFile("neoline/chevron_right.svg") },
    .{ "close", @embedFile("neoline/close.svg") },
    .{ "plus", @embedFile("neoline/plus.svg") },
    .{ "minus", @embedFile("neoline/minus.svg") },
    .{ "check", @embedFile("neoline/check.svg") },
    .{ "sun", @embedFile("neoline/sun.svg") },
    .{ "music", @embedFile("neoline/music.svg") },
    .{ "monitor", @embedFile("neoline/monitor.svg") },
    .{ "grid", @embedFile("neoline/grid.svg") },
    .{ "shuffle", @embedFile("neoline/shuffle.svg") },
    .{ "repeat", @embedFile("neoline/repeat.svg") },
    .{ "speaker", @embedFile("neoline/speaker.svg") },
    .{ "volume_low", @embedFile("neoline/volume_low.svg") },
    .{ "volume_mute", @embedFile("neoline/volume_mute.svg") },
    .{ "wifi", @embedFile("neoline/wifi.svg") },
    .{ "wifi_off", @embedFile("neoline/wifi_off.svg") },
    .{ "ethernet", @embedFile("neoline/ethernet.svg") },
    .{ "bell", @embedFile("neoline/bell.svg") },
    .{ "moon", @embedFile("neoline/moon.svg") },
    .{ "power", @embedFile("neoline/power.svg") },
    .{ "lock", @embedFile("neoline/lock.svg") },
    .{ "logout", @embedFile("neoline/logout.svg") },
    .{ "restart", @embedFile("neoline/restart.svg") },
    .{ "bluetooth", @embedFile("neoline/bluetooth.svg") },
    .{ "battery", @embedFile("neoline/battery.svg") },
    .{ "tiling", @embedFile("neoline/tiling.svg") },
    .{ "search", @embedFile("neoline/search.svg") },
    .{ "folder", @embedFile("neoline/folder.svg") },
    .{ "trash", @embedFile("neoline/trash.svg") },
    .{ "apps", @embedFile("neoline/apps.svg") },
    .{ "user", @embedFile("neoline/user.svg") },
    .{ "window", @embedFile("neoline/window.svg") },
    .{ "list", @embedFile("neoline/list.svg") },
    .{ "settings", @embedFile("neoline/settings.svg") },
    .{ "layout_float", @embedFile("neoline/layout_float.svg") },
    .{ "mic", @embedFile("neoline/mic.svg") },
    .{ "mic_off", @embedFile("neoline/mic_off.svg") },
    .{ "eye", @embedFile("neoline/eye.svg") },
    .{ "eye_off", @embedFile("neoline/eye_off.svg") },
    .{ "copy", @embedFile("neoline/copy.svg") },
    .{ "paste", @embedFile("neoline/paste.svg") },
    .{ "cut", @embedFile("neoline/cut.svg") },
    .{ "chevron_up", @embedFile("neoline/chevron_up.svg") },
    .{ "chevron_down", @embedFile("neoline/chevron_down.svg") },
    .{ "image", @embedFile("neoline/image.svg") },
    .{ "file", @embedFile("neoline/file.svg") },
    .{ "layout_scroll", @embedFile("neoline/layout_scroll.svg") },
};

/// The SVG source of the NeoLine drawing for `icon`, or null.
pub fn source(icon: Icon) ?[]const u8 {
    inline for (files) |f| {
        if (icon == @field(Icon, f[0])) return f[1];
    }
    return null;
}

/// Commands of one parsed path, already placed in the target rectangle.
pub const Parsed = struct {
    commands: [max_commands]zui.Command = undefined,
    n: usize = 0,
    /// Opacity of the path: NeoLine draws inactive parts at 0.35.
    opacity: f32 = 1,
};

pub const max_commands = 256;
pub const max_paths = 4;

/// Parse every <path> of `svg` (viewBox 0 0 24 24) into `out` and place it
/// in `rect`. Returns the number of paths.
pub fn parse(svg: []const u8, rect: zui.Rect, out: *[max_paths]Parsed) usize {
    var n: usize = 0;
    var rest = svg;
    while (n < max_paths) {
        const at = std.mem.indexOf(u8, rest, "<path") orelse break;
        rest = rest[at + 5 ..];
        const end = std.mem.indexOfScalar(u8, rest, '>') orelse break;
        const tag = rest[0..end];
        const d = attr(tag, " d=\"") orelse continue;
        out[n] = .{};
        if (attr(tag, " opacity=\"")) |o| out[n].opacity = std.fmt.parseFloat(f32, o) catch 1;
        const k = @min(rect.w, rect.h) / 24.0;
        const org = [2]f32{ rect.x + (rect.w - 24 * k) / 2, rect.y + (rect.h - 24 * k) / 2 };
        var p: PathParser = .{ .src = d, .out = &out[n], .k = k, .org = org };
        p.run();
        if (out[n].n > 0) n += 1;
    }
    return n;
}

fn attr(tag: []const u8, key: []const u8) ?[]const u8 {
    const i = std.mem.indexOf(u8, tag, key) orelse return null;
    const s = tag[i + key.len ..];
    const e = std.mem.indexOfScalar(u8, s, '"') orelse return null;
    return s[0..e];
}

const PathParser = struct {
    src: []const u8,
    i: usize = 0,
    out: *Parsed,
    k: f32,
    org: [2]f32,
    cur: [2]f32 = .{ 0, 0 },
    start: [2]f32 = .{ 0, 0 },

    fn put(p: *PathParser, c: zui.Command) void {
        if (p.out.n == max_commands) return;
        p.out.commands[p.out.n] = c;
        p.out.n += 1;
    }

    fn map(p: *const PathParser, v: [2]f32) [2]f32 {
        return .{ p.org[0] + v[0] * p.k, p.org[1] + v[1] * p.k };
    }

    fn skip(p: *PathParser) void {
        while (p.i < p.src.len and (p.src[p.i] == ' ' or p.src[p.i] == ',' or
            p.src[p.i] == '\n' or p.src[p.i] == '\t')) p.i += 1;
    }

    fn number(p: *PathParser) ?f32 {
        p.skip();
        const s = p.i;
        if (p.i < p.src.len and (p.src[p.i] == '-' or p.src[p.i] == '+')) p.i += 1;
        var dot = false;
        while (p.i < p.src.len) : (p.i += 1) {
            const c = p.src[p.i];
            if (c >= '0' and c <= '9') continue;
            if (c == '.' and !dot) {
                dot = true;
                continue;
            }
            if ((c == 'e' or c == 'E') and p.i + 1 < p.src.len) {
                p.i += 1;
                if (p.src[p.i] == '-' or p.src[p.i] == '+') continue;
                continue;
            }
            break;
        }
        if (p.i == s) return null;
        return std.fmt.parseFloat(f32, p.src[s..p.i]) catch null;
    }

    fn flag(p: *PathParser) bool {
        p.skip();
        if (p.i >= p.src.len) return false;
        const c = p.src[p.i];
        p.i += 1;
        return c == '1';
    }

    fn pair(p: *PathParser) ?[2]f32 {
        const x = p.number() orelse return null;
        const y = p.number() orelse return null;
        return .{ x, y };
    }

    fn run(p: *PathParser) void {
        var op: u8 = 'M';
        while (true) {
            p.skip();
            if (p.i >= p.src.len) return;
            const c = p.src[p.i];
            if (std.ascii.isAlphabetic(c)) {
                op = c;
                p.i += 1;
            }
            switch (op) {
                'M' => {
                    const v = p.pair() orelse return;
                    p.put(.{ .move = p.map(v) });
                    p.cur = v;
                    p.start = v;
                    op = 'L';
                },
                'L' => {
                    const v = p.pair() orelse return;
                    p.put(.{ .line = p.map(v) });
                    p.cur = v;
                },
                'C' => {
                    const a = p.pair() orelse return;
                    const b = p.pair() orelse return;
                    const v = p.pair() orelse return;
                    p.put(.{ .cubic = .{ p.map(a), p.map(b), p.map(v) } });
                    p.cur = v;
                },
                'Q' => {
                    const q = p.pair() orelse return;
                    const v = p.pair() orelse return;
                    const c0 = p.cur;
                    const a = [2]f32{
                        c0[0] + (q[0] - c0[0]) * 2 / 3,
                        c0[1] + (q[1] - c0[1]) * 2 / 3,
                    };
                    const b = [2]f32{ v[0] + (q[0] - v[0]) * 2 / 3, v[1] + (q[1] - v[1]) * 2 / 3 };
                    p.put(.{ .cubic = .{ p.map(a), p.map(b), p.map(v) } });
                    p.cur = v;
                },
                'A' => {
                    const rx = p.number() orelse return;
                    const ry = p.number() orelse return;
                    const rot = p.number() orelse return;
                    const large = p.flag();
                    const sweep = p.flag();
                    const v = p.pair() orelse return;
                    p.arc(rx, ry, rot, large, sweep, v);
                    p.cur = v;
                },
                'Z', 'z' => {
                    p.put(.close);
                    p.cur = p.start;
                },
                else => return,
            }
        }
    }

    /// SVG endpoint arc to cubic segments (at most 90 degrees each).
    fn arc(
        p: *PathParser,
        rx_in: f32,
        ry_in: f32,
        rot_deg: f32,
        large: bool,
        sweep: bool,
        to: [2]f32,
    ) void {
        const from = p.cur;
        if (rx_in == 0 or ry_in == 0 or (from[0] == to[0] and from[1] == to[1])) {
            p.put(.{ .line = p.map(to) });
            return;
        }
        var rx = @abs(rx_in);
        var ry = @abs(ry_in);
        const phi = rot_deg * std.math.pi / 180.0;
        const cp = @cos(phi);
        const sp = @sin(phi);
        const dx = (from[0] - to[0]) / 2;
        const dy = (from[1] - to[1]) / 2;
        const x1 = cp * dx + sp * dy;
        const y1 = -sp * dx + cp * dy;
        const lam = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry);
        if (lam > 1) {
            rx *= @sqrt(lam);
            ry *= @sqrt(lam);
        }
        const num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
        const den = rx * rx * y1 * y1 + ry * ry * x1 * x1;
        var co = @sqrt(@max(0, num / den));
        if (large == sweep) co = -co;
        const cxp = co * rx * y1 / ry;
        const cyp = -co * ry * x1 / rx;
        const cx = cp * cxp - sp * cyp + (from[0] + to[0]) / 2;
        const cy = sp * cxp + cp * cyp + (from[1] + to[1]) / 2;
        const t1 = std.math.atan2((y1 - cyp) / ry, (x1 - cxp) / rx);
        const t2 = std.math.atan2((-y1 - cyp) / ry, (-x1 - cxp) / rx);
        var dt = t2 - t1;
        if (sweep and dt < 0) dt += 2 * std.math.pi;
        if (!sweep and dt > 0) dt -= 2 * std.math.pi;
        const segs: usize = @intFromFloat(@ceil(@abs(dt) / (std.math.pi / 2.0) - 0.001));
        const n = @max(segs, 1);
        const step = dt / @as(f32, @floatFromInt(n));
        const alpha = 4.0 / 3.0 * @tan(step / 4);
        var t = t1;
        for (0..n) |_| {
            const c1 = @cos(t);
            const s1 = @sin(t);
            const c2 = @cos(t + step);
            const s2 = @sin(t + step);
            const e1 = [2]f32{ c1 - alpha * s1, s1 + alpha * c1 };
            const e2 = [2]f32{ c2 + alpha * s2, s2 - alpha * c2 };
            const pts = [3][2]f32{ e1, e2, .{ c2, s2 } };
            var o: [3][2]f32 = undefined;
            for (pts, 0..) |q, j| {
                const ux = q[0] * rx;
                const uy = q[1] * ry;
                o[j] = p.map(.{ cx + cp * ux - sp * uy, cy + sp * ux + cp * uy });
            }
            p.put(.{ .cubic = o });
            t += step;
        }
    }
};

test "every NeoLine icon parses inside its rectangle" {
    var out: [max_paths]Parsed = undefined;
    inline for (files) |f| {
        const n = parse(f[1], .{ .x = 0, .y = 0, .w = 16, .h = 16 }, &out);
        try std.testing.expect(n > 0);
        for (out[0..n]) |pp| {
            try std.testing.expect(pp.n > 2 and pp.n < max_commands);
            for (pp.commands[0..pp.n]) |c| switch (c) {
                .move, .line => |v| {
                    try std.testing.expect(v[0] >= -0.5 and v[0] <= 16.5);
                    try std.testing.expect(v[1] >= -0.5 and v[1] <= 16.5);
                },
                else => {},
            };
        }
    }
}
