// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The look of a tray icon next to the line icons of the bar. A monochrome
//! icon gets the ink of the line icons. Each icon is cropped to its opaque
//! area and is scaled on the CPU to the exact device pixels of its cell.
//! The GPU then draws it 1:1, so the icon stays sharp at all scales.
const std = @import("std");
const images = @import("images.zig");
const Image = images.Image;

/// The opaque side of a monochrome icon as a fraction of the cell. The line
/// icons of the bar fill about this fraction of the same cell.
pub const mono_fill: f32 = 0.82;
/// The opaque side of a full-color icon as a fraction of the cell. A filled
/// color shape looks heavier than a line, so it is a little smaller.
pub const color_fill: f32 = 0.74;

/// Write "<name>-symbolic" into `buf`. Return null when the name is a path,
/// has a file extension, is already symbolic, or does not fit.
pub fn symbolicName(buf: []u8, name: []const u8) ?[]const u8 {
    if (name.len == 0 or name[0] == '/' or name[0] == '~') return null;
    if (std.mem.endsWith(u8, name, "-symbolic")) return null;
    const dot = std.mem.lastIndexOfScalar(u8, name, '.');
    if (dot) |d| {
        const ext = name[d + 1 ..];
        for ([_][]const u8{ "svg", "png", "xpm", "webp", "jpg" }) |e| {
            if (std.ascii.eqlIgnoreCase(ext, e)) return null;
        }
    }
    return std.fmt.bufPrint(buf, "{s}-symbolic", .{name}) catch null;
}

/// Bilinear sample of premultiplied pixels at (x, y) in pixel centers.
fn sample(img: Image, x: f32, y: f32) [4]f32 {
    const mx: f32 = @floatFromInt(img.width - 1);
    const my: f32 = @floatFromInt(img.height - 1);
    const cx = std.math.clamp(x, 0, mx);
    const cy = std.math.clamp(y, 0, my);
    const x0: u32 = @intFromFloat(@floor(cx));
    const y0: u32 = @intFromFloat(@floor(cy));
    const x1 = @min(x0 + 1, img.width - 1);
    const y1 = @min(y0 + 1, img.height - 1);
    const fx = cx - @as(f32, @floatFromInt(x0));
    const fy = cy - @as(f32, @floatFromInt(y0));
    var out: [4]f32 = undefined;
    for (0..4) |k| {
        const a = px(img, x0, y0, k) * (1 - fx) + px(img, x1, y0, k) * fx;
        const b = px(img, x0, y1, k) * (1 - fx) + px(img, x1, y1, k) * fx;
        out[k] = a * (1 - fy) + b * fy;
    }
    return out;
}

/// The position of sub-sample `s` inside the output pixel `i`.
fn sub(i: usize, s: usize, n: f32) f32 {
    return @as(f32, @floatFromInt(i)) + (@as(f32, @floatFromInt(s)) + 0.5) / n;
}

fn px(img: Image, x: u32, y: u32, k: usize) f32 {
    return @floatFromInt(img.pixels[(@as(usize, y) * img.width + x) * 4 + k]);
}

/// Make a `side` x `side` premultiplied icon from a premultiplied image.
/// The opaque area of `src` is centered, and its larger side becomes
/// `fill` of `side` (whole pixels). With `ink`, all pixels get the ink
/// color and keep their alpha. The caller frees the result.
pub fn fit(
    gpa: std.mem.Allocator,
    src: Image,
    side: u32,
    fill: f32,
    ink: ?[4]f32,
) !Image {
    const box = images.opaqueBox(src, 9) orelse return error.Empty;
    const out = try gpa.alloc(u8, @as(usize, side) * side * 4);
    @memset(out, 0);
    const bw: f32 = @floatFromInt(box[2] - box[0]);
    const bh: f32 = @floatFromInt(box[3] - box[1]);
    const sf: f32 = @floatFromInt(side);
    const target = @max(1, @round(sf * fill));
    const s = target / @max(bw, bh);
    const dw: u32 = @intFromFloat(std.math.clamp(@round(bw * s), 1, sf));
    const dh: u32 = @intFromFloat(std.math.clamp(@round(bh * s), 1, sf));
    const ox = (side - dw) / 2;
    const oy = (side - dh) / 2;
    const kx = bw / @as(f32, @floatFromInt(dw));
    const ky = bh / @as(f32, @floatFromInt(dh));
    // Sub-samples per axis: enough to cover each source pixel once.
    const n: u32 = @intFromFloat(std.math.clamp(@ceil(@max(kx, ky)), 1, 8));
    const nf: f32 = @floatFromInt(n);
    const bx: f32 = @floatFromInt(box[0]);
    const by: f32 = @floatFromInt(box[1]);
    for (0..dh) |y| {
        for (0..dw) |x| {
            var acc: [4]f32 = @splat(0);
            for (0..n) |sy| {
                for (0..n) |sx| {
                    const u = sub(x, sx, nf);
                    const v = sub(y, sy, nf);
                    const p = sample(src, bx + u * kx - 0.5, by + v * ky - 0.5);
                    for (0..4) |k| acc[k] += p[k];
                }
            }
            const o = out[((oy + y) * side + ox + x) * 4 ..][0..4];
            const a = acc[3] / (nf * nf);
            o[3] = @intFromFloat(std.math.clamp(@round(a), 0, 255));
            for (0..3) |k| {
                const c = if (ink) |ik| std.math.clamp(ik[k], 0, 1) * a else acc[k] / (nf * nf);
                o[k] = @intFromFloat(std.math.clamp(@round(c), 0, @as(f32, @floatFromInt(o[3]))));
            }
        }
    }
    return .{ .width = side, .height = side, .pixels = out };
}

/// An image buffer of `n` equal pixels (test data).
fn tile(comptime n: usize, p: [4]u8) [n * 4]u8 {
    var out: [n * 4]u8 = undefined;
    for (0..n) |i| out[i * 4 ..][0..4].* = p;
    return out;
}

test "symbolicName adds the suffix only to plain theme names" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("qq-symbolic", symbolicName(&buf, "qq").?);
    try std.testing.expect(symbolicName(&buf, "nm-applet-symbolic") == null);
    try std.testing.expect(symbolicName(&buf, "/opt/app/icon.png") == null);
    try std.testing.expect(symbolicName(&buf, "~/x") == null);
    try std.testing.expect(symbolicName(&buf, "tray.SVG") == null);
    try std.testing.expect(symbolicName(&buf, "") == null);
    try std.testing.expectEqualStrings(
        "org.app.Tray-symbolic",
        symbolicName(&buf, "org.app.Tray").?,
    );
    var small: [8]u8 = undefined;
    try std.testing.expect(symbolicName(&small, "long-name") == null);
}

test "isMono finds flat silhouettes and keeps color or detail" {
    var white = tile(4, .{ 255, 255, 255, 255 });
    try std.testing.expect(images.isMono(.{ .width = 2, .height = 2, .pixels = &white }));
    var color = tile(4, .{ 200, 20, 20, 255 });
    try std.testing.expect(!images.isMono(.{ .width = 2, .height = 2, .pixels = &color }));
    // Black body, white belly: gray only, but with inner detail.
    var panda = tile(2, .{ 0, 0, 0, 255 }) ++ tile(2, .{ 255, 255, 255, 255 });
    try std.testing.expect(!images.isMono(.{ .width = 2, .height = 2, .pixels = &panda }));
    var empty = tile(4, .{ 0, 0, 0, 0 });
    try std.testing.expect(!images.isMono(.{ .width = 2, .height = 2, .pixels = &empty }));
}

test "fit crops, centers, scales and tints" {
    const gpa = std.testing.allocator;
    // A 2x2 opaque square in the corner of an 8x8 image.
    var src = tile(64, .{ 0, 0, 0, 0 });
    for ([_]usize{ 0, 1, 8, 9 }) |i| @memcpy(src[i * 4 ..][0..4], &[_]u8{ 255, 255, 255, 255 });
    const img: Image = .{ .width = 8, .height = 8, .pixels = &src };
    try std.testing.expectEqual([4]u32{ 0, 0, 2, 2 }, images.opaqueBox(img, 9).?);
    const out = try fit(gpa, img, 10, 0.8, .{ 0.5, 0, 0, 1 });
    defer out.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 10), out.width);
    // The square fills 8 of 10 pixels and is centered: 1..9.
    try std.testing.expectEqual([4]u32{ 1, 1, 9, 9 }, images.opaqueBox(out, 9).?);
    const mid = out.pixels[(5 * 10 + 5) * 4 ..][0..4];
    try std.testing.expectEqualSlices(u8, &.{ 128, 0, 0, 255 }, mid);
    try std.testing.expectError(error.Empty, fit(gpa, .{
        .width = 2,
        .height = 2,
        .pixels = src[16..32],
    }, 4, 1, null));
}
