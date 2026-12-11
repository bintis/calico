// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
const std = @import("std");
const c = @import("c");
const files = @import("files.zig");
const proc = @import("proc.zig");

pub const Image = struct {
    width: u32,
    height: u32,
    pixels: []u8,

    pub fn deinit(i: Image, gpa: std.mem.Allocator) void {
        gpa.free(i.pixels);
    }
};

const Kind = enum { jpeg, png, webp, svg };

fn kindOf(bytes: []const u8) ?Kind {
    if (bytes.len > 3 and bytes[0] == 0xff and bytes[1] == 0xd8) return .jpeg;
    if (bytes.len > 8 and std.mem.eql(u8, bytes[0..8], "\x89PNG\r\n\x1a\n")) return .png;
    if (bytes.len > 12 and std.mem.eql(u8, bytes[0..4], "RIFF") and
        std.mem.eql(u8, bytes[8..12], "WEBP")) return .webp;
    const trimmed = std.mem.trimStart(u8, bytes, " \t\r\n\xef\xbb\xbf");
    if (std.mem.startsWith(u8, trimmed, "<svg")) return .svg;
    if (std.mem.startsWith(u8, trimmed, "<?xml") or std.mem.startsWith(u8, trimmed, "<!--")) {
        if (std.mem.indexOf(u8, trimmed[0..@min(trimmed.len, 512)], "<svg") != null) return .svg;
    }
    return null;
}

pub fn decode(gpa: std.mem.Allocator, bytes: []const u8, target_w: u32) !Image {
    const kind = kindOf(bytes) orelse return error.UnknownFormat;
    if (kind == .svg) return svg(gpa, bytes, target_w);
    const full = switch (kind) {
        .jpeg => try jpeg(gpa, bytes, target_w, 0),
        .png => try png(gpa, bytes),
        .webp => try webp(gpa, bytes),
        .svg => unreachable,
    };
    defer gpa.free(full.pixels);
    return shrink(gpa, full, target_w);
}

/// Decode without shrinking. JPEG uses the smallest DCT scale that keeps
/// both sides at least min_w and min_h. Pixels are not premultiplied (except SVG).
pub fn decodeAtLeast(gpa: std.mem.Allocator, bytes: []const u8, min_w: u32, min_h: u32) !Image {
    return switch (kindOf(bytes) orelse return error.UnknownFormat) {
        .jpeg => try jpeg(gpa, bytes, min_w, min_h),
        .png => try png(gpa, bytes),
        .webp => try webp(gpa, bytes),
        .svg => try svg(gpa, bytes, @max(min_w, min_h)),
    };
}

fn svg(gpa: std.mem.Allocator, bytes: []const u8, target_w: u32) !Image {
    if (bytes.len == 0 or bytes.len > std.math.maxInt(c_int)) return error.Svg;
    const doc = c.plutosvg_document_load_from_data(
        bytes.ptr,
        @intCast(bytes.len),
        -1,
        -1,
        null,
        null,
    ) orelse return error.Svg;
    defer c.plutosvg_document_destroy(doc);
    const side: c_int = @intCast(@max(1, target_w));
    const surf = c.plutosvg_document_render_to_surface(
        doc,
        null,
        side,
        -1,
        null,
        null,
        null,
    ) orelse return error.Svg;
    defer c.plutovg_surface_destroy(surf);
    const data = c.plutovg_surface_get_data(surf);
    const stride: usize = @intCast(c.plutovg_surface_get_stride(surf));
    const w: u32 = @intCast(c.plutovg_surface_get_width(surf));
    const h: u32 = @intCast(c.plutovg_surface_get_height(surf));
    const out = try gpa.alloc(u8, @as(usize, w) * h * 4);
    for (0..h) |y| for (0..w) |x| {
        const s = data[y * stride + x * 4 ..][0..4];
        const o = out[(y * w + x) * 4 ..][0..4];
        o.* = .{ s[2], s[1], s[0], s[3] };
    };
    return .{ .width = w, .height = h, .pixels = out };
}

fn jpeg(gpa: std.mem.Allocator, bytes: []const u8, target_w: u32, target_h: u32) !Image {
    const handle = c.tj3Init(c.TJINIT_DECOMPRESS) orelse return error.Jpeg;
    defer c.tj3Destroy(handle);
    if (c.tj3DecompressHeader(handle, bytes.ptr, bytes.len) != 0) return error.Jpeg;
    const w: u32 = @intCast(c.tj3Get(handle, c.TJPARAM_JPEGWIDTH));
    const h: u32 = @intCast(c.tj3Get(handle, c.TJPARAM_JPEGHEIGHT));
    var denom: u32 = 8;
    while (denom > 1 and ((w + denom - 1) / denom < target_w or (h + denom - 1) / denom < target_h)) denom /= 2;
    _ = c.tj3SetScalingFactor(handle, .{ .num = 1, .denom = @intCast(denom) });
    const sw = (w + denom - 1) / denom;
    const sh = (h + denom - 1) / denom;
    const pixels = try gpa.alloc(u8, @as(usize, sw) * sh * 4);
    errdefer gpa.free(pixels);
    if (c.tj3Decompress8(handle, bytes.ptr, bytes.len, pixels.ptr, 0, c.TJPF_RGBA) != 0) return error.Jpeg;
    return .{ .width = sw, .height = sh, .pixels = pixels };
}

/// Decode a PNG file at path, then shrink it to target_w. libpng reads the
/// file through a small stdio buffer, so the memory peak is the pixels only.
/// error.Png when the file is not a PNG or the decode fails.
pub fn decodePngPath(gpa: std.mem.Allocator, path: [:0]const u8, target_w: u32) !Image {
    var image: c.png_image = std.mem.zeroes(c.png_image);
    image.version = 1;
    if (c.png_image_begin_read_from_file(&image, path.ptr) == 0) return error.Png;
    image.format = 3;
    const pixels = gpa.alloc(u8, @as(usize, image.width) * image.height * 4) catch |err| {
        c.png_image_free(&image);
        return err;
    };
    defer gpa.free(pixels);
    if (c.png_image_finish_read(&image, null, pixels.ptr, 0, null) == 0) return error.Png;
    const full: Image = .{ .width = image.width, .height = image.height, .pixels = pixels };
    return shrink(gpa, full, target_w);
}

fn png(gpa: std.mem.Allocator, bytes: []const u8) !Image {
    var image: c.png_image = std.mem.zeroes(c.png_image);
    image.version = 1;
    if (c.png_image_begin_read_from_memory(&image, bytes.ptr, bytes.len) == 0) return error.Png;
    image.format = 3;
    const pixels = try gpa.alloc(u8, @as(usize, image.width) * image.height * 4);
    errdefer gpa.free(pixels);
    if (c.png_image_finish_read(&image, null, pixels.ptr, 0, null) == 0) return error.Png;
    return .{ .width = image.width, .height = image.height, .pixels = pixels };
}

fn webp(gpa: std.mem.Allocator, bytes: []const u8) !Image {
    var w: c_int = 0;
    var h: c_int = 0;
    const data = c.WebPDecodeRGBA(bytes.ptr, bytes.len, &w, &h) orelse return error.Webp;
    defer c.WebPFree(data);
    const n: usize = @intCast(w * h * 4);
    const pixels = try gpa.dupe(u8, data[0..n]);
    return .{ .width = @intCast(w), .height = @intCast(h), .pixels = pixels };
}

pub fn shrink(gpa: std.mem.Allocator, src: Image, target_w: u32) !Image {
    const tw = @max(1, @min(target_w, src.width));
    const th: u32 = @max(1, @as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(src.height)) * tw / @as(f64, @floatFromInt(src.width))))));
    const out = try gpa.alloc(u8, @as(usize, tw) * th * 4);
    for (0..th) |y| {
        const y0 = y * src.height / th;
        const y1 = @max(y0 + 1, (y + 1) * src.height / th);
        for (0..tw) |x| {
            const x0 = x * src.width / tw;
            const x1 = @max(x0 + 1, (x + 1) * src.width / tw);
            const dy = @max(1, (y1 - y0) / 4);
            const dx = @max(1, (x1 - x0) / 4);
            var sum: [4]u32 = @splat(0);
            var count: u32 = 0;
            var sy = y0;
            while (sy < y1) : (sy += dy) {
                var sx = x0;
                while (sx < x1) : (sx += dx) {
                    const p = src.pixels[(sy * src.width + sx) * 4 ..][0..4];
                    const a: u32 = p[3];
                    sum[0] += @as(u32, p[0]) * a;
                    sum[1] += @as(u32, p[1]) * a;
                    sum[2] += @as(u32, p[2]) * a;
                    sum[3] += a;
                    count += 1;
                }
            }
            const o = out[(y * tw + x) * 4 ..][0..4];
            o[0] = @intCast(sum[0] / 255 / count);
            o[1] = @intCast(sum[1] / 255 / count);
            o[2] = @intCast(sum[2] / 255 / count);
            o[3] = @intCast(sum[3] / count);
        }
    }
    return .{ .width = tw, .height = th, .pixels = out };
}

/// Resolve and decode a user's avatar (custom path, ~/.face, ~/.face.icon,
/// AccountsService) into an owned premultiplied RGBA Image.
pub fn loadUserAvatar(
    gpa: std.mem.Allocator,
    custom_raw: []const u8,
    user: []const u8,
    home_override: []const u8,
    max_side: u32,
) ?Image {
    const custom = std.mem.trim(u8, custom_raw, " \t");
    const home = if (home_override.len > 0) home_override else proc.env("HOME", "");
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    const a = tmp.allocator();
    if (custom.len > 0) {
        const z = if (std.mem.startsWith(u8, custom, "~/") and home.len > 0)
            std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}", .{ home, custom[2..] }, 0) catch null
        else
            std.fmt.bufPrintSentinel(&pbuf, "{s}", .{custom}, 0) catch null;
        if (z) |p| if (files.read(a, p, 8 << 20)) |bytes|
            if (decode(gpa, bytes, max_side)) |img| return img else |_| {};
    }
    const fallbacks = [_][2][]const u8{
        .{ home, "/.face" },                                                    .{ home, "/.face.icon" },
        .{ if (user.len > 0) "/var/lib/AccountsService/icons/" else "", user },
    };
    for (fallbacks) |fb| {
        if (fb[0].len == 0 or fb[1].len == 0) continue;
        const z = std.fmt.bufPrintSentinel(&pbuf, "{s}{s}", .{ fb[0], fb[1] }, 0) catch continue;
        if (files.read(a, z, 8 << 20)) |bytes|
            if (decode(gpa, bytes, max_side)) |img| return img else |_| {};
    }
    return null;
}

/// The box of the pixels with alpha `min_alpha` or more: x0, y0, x1, y1 (x1 and y1 are
/// exclusive). Null when no pixel has this alpha.
pub fn opaqueBox(img: Image, min_alpha: u8) ?[4]u32 {
    var b: [4]u32 = .{ img.width, img.height, 0, 0 };
    for (0..img.height) |y| {
        for (0..img.width) |x| {
            if (img.pixels[(y * img.width + x) * 4 + 3] < min_alpha) continue;
            const ux: u32 = @intCast(x);
            const uy: u32 = @intCast(y);
            b = .{ @min(b[0], ux), @min(b[1], uy), @max(b[2], ux + 1), @max(b[3], uy + 1) };
        }
    }
    if (b[2] <= b[0] or b[3] <= b[1]) return null;
    return b;
}

/// The tone of the pixels with alpha `min_alpha` or more. Alpha weights each pixel.
pub const Tone = struct {
    chroma: f32,
    lum: f32,
    /// The variance of the luminance.
    lum_var: f32,
    /// The parts of the weight with chroma above 0.2, luminance below 0.42, above 0.58.
    vivid: f32,
    dark: f32,
    light: f32,
};

/// Scan the tone of a premultiplied icon. Null when no pixel has enough alpha.
pub fn toneOf(img: Image, min_alpha: u8) ?Tone {
    const count: usize = @as(usize, img.width) * img.height;
    if (count == 0 or img.pixels.len < count * 4) return null;
    var w_sum: f32 = 0;
    var c_sum: f32 = 0;
    var l_sum: f32 = 0;
    var l2_sum: f32 = 0;
    var vivid: f32 = 0;
    var dark: f32 = 0;
    var light: f32 = 0;
    for (0..count) |i| {
        const p = img.pixels[i * 4 ..][0..4];
        if (p[3] < min_alpha) continue;
        const af: f32 = @as(f32, @floatFromInt(p[3])) / 255.0;
        const inv: f32 = 1.0 / @as(f32, @floatFromInt(p[3]));
        const r = @min(1.0, @as(f32, @floatFromInt(p[0])) * inv);
        const g = @min(1.0, @as(f32, @floatFromInt(p[1])) * inv);
        const b = @min(1.0, @as(f32, @floatFromInt(p[2])) * inv);
        const chroma = @max(r, @max(g, b)) - @min(r, @min(g, b));
        const lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        w_sum += af;
        c_sum += chroma * af;
        l_sum += lum * af;
        l2_sum += lum * lum * af;
        if (chroma > 0.2) vivid += af;
        if (lum < 0.42) dark += af;
        if (lum > 0.58) light += af;
    }
    if (w_sum <= 0.01) return null;
    const mean_l = l_sum / w_sum;
    return .{
        .chroma = c_sum / w_sum,
        .lum = mean_l,
        .lum_var = @max(0, l2_sum / w_sum - mean_l * mean_l),
        .vivid = vivid / w_sum,
        .dark = dark / w_sum,
        .light = light / w_sum,
    };
}

/// Detect monochrome/near-monochrome tray icons whose luminance blends into
/// the current bar theme (e.g. white/pale silhouettes on a light bar, or dark
/// symbolic icons on a dark bar). Colorful brand icons and two-tone icons are
/// left untouched.
pub fn needsTrayRecolor(img: Image, is_light: bool) bool {
    const t = toneOf(img, 20) orelse return false;
    if (t.chroma >= 0.18 or t.vivid >= 0.08) return false;
    if (is_light) return t.lum > 0.68 and t.dark < 0.06;
    return t.lum < 0.34 and t.light < 0.06;
}

/// True when a premultiplied icon is one flat tone: no color and no light/dark detail
/// inside the shape. Such an icon is a silhouette, and a tint to the bar ink keeps its
/// meaning. An icon with detail stays as is.
pub fn isMono(img: Image) bool {
    const t = toneOf(img, 41) orelse return false;
    return t.chroma < 0.08 and @sqrt(t.lum_var) < 0.15;
}

/// Recolor a premultiplied RGBA8 tray icon into `ink` while preserving its
/// exact anti-aliased alpha coverage.
pub fn recolorTray(gpa: std.mem.Allocator, src: Image, ink: [4]f32) !Image {
    const count: usize = @as(usize, src.width) * src.height;
    const out = try gpa.alloc(u8, count * 4);
    const ir = std.math.clamp(ink[0], 0, 1);
    const ig = std.math.clamp(ink[1], 0, 1);
    const ib = std.math.clamp(ink[2], 0, 1);
    for (0..count) |i| {
        const off = i * 4;
        const a = src.pixels[off + 3];
        const af: f32 = @floatFromInt(a);
        out[off] = @intFromFloat(@round(ir * af));
        out[off + 1] = @intFromFloat(@round(ig * af));
        out[off + 2] = @intFromFloat(@round(ib * af));
        out[off + 3] = a;
    }
    return .{ .width = src.width, .height = src.height, .pixels = out };
}

test "decodePngPath streams a PNG file and matches the in-memory decode" {
    const gpa = std.testing.allocator;
    var src: [32 * 32 * 4]u8 = undefined;
    for (&src, 0..) |*b, i| b.* = @truncate(i *% 7);
    var w: c.png_image = std.mem.zeroes(c.png_image);
    w.version = 1;
    w.width = 32;
    w.height = 32;
    w.format = 3;
    var buf: [64]u8 = @splat(0);
    const name = std.fmt.bufPrint(buf[0..63], "/tmp/calico-png-test-{d}.png", .{
        std.os.linux.getpid(),
    }) catch unreachable;
    const path: [:0]const u8 = buf[0..name.len :0];
    if (c.png_image_write_to_file(&w, path.ptr, 0, &src, 0, null) == 0) return error.SkipZigTest;
    defer _ = std.os.linux.unlink(path.ptr);
    const a = try decodePngPath(gpa, path, 16);
    defer a.deinit(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const bytes = files.read(arena.allocator(), path, 1 << 20) orelse return error.Read;
    const b = try decode(gpa, bytes, 16);
    defer b.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 16), a.width);
    try std.testing.expectEqual(b.height, a.height);
    try std.testing.expectEqualSlices(u8, b.pixels, a.pixels);
    try std.testing.expectError(error.Png, decodePngPath(gpa, "/proc/self/status", 16));
}

test "shrink averages and premultiplies" {
    var src_pixels = [_]u8{ 255, 0, 0, 255, 0, 0, 255, 255, 255, 255, 255, 0, 0, 0, 0, 0 };
    const src: Image = .{ .width = 2, .height = 2, .pixels = &src_pixels };
    const out = try shrink(std.testing.allocator, src, 1);
    defer out.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 1), out.height);
    try std.testing.expectEqualSlices(u8, &.{ 63, 0, 63, 127 }, out.pixels);
}

test "cute calico-shell mascot svg decodes cleanly via plutosvg" {
    const theme_mod = @import("../theme.zig");
    const img = try decode(std.testing.allocator, theme_mod.mascot_svg, 64);
    defer img.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 64), img.width);
    try std.testing.expectEqual(@as(u32, 64), img.height);
    var non_zero: usize = 0;
    for (img.pixels) |b| if (b != 0) {
        non_zero += 1;
    };
    try std.testing.expect(non_zero > 1000);
}

test "tray contrast recoloring adapts monochrome icons without touching brand icons" {
    const gpa = std.testing.allocator;
    var white_px = [_]u8{ 255, 255, 255, 255, 128, 128, 128, 128, 0, 0, 0, 0, 255, 255, 255, 255 };
    const white: Image = .{ .width = 2, .height = 2, .pixels = &white_px };
    try std.testing.expect(needsTrayRecolor(white, true));
    try std.testing.expect(!needsTrayRecolor(white, false));

    const dark_ink = [4]f32{ 0.1, 0.12, 0.16, 1.0 };
    const recol = try recolorTray(gpa, white, dark_ink);
    defer recol.deinit(gpa);
    try std.testing.expectEqual(@as(u8, 255), recol.pixels[3]);
    try std.testing.expectEqual(@as(u8, 128), recol.pixels[7]);
    try std.testing.expectEqual(@as(u8, 0), recol.pixels[11]);
    try std.testing.expect(recol.pixels[0] < 32 and recol.pixels[1] < 36);

    // Pale icy star (Calico applet) in premultiplied RGBA8: visible on dark, invisible on light.
    var pale_px = [_]u8{ 182, 190, 200, 200, 232, 240, 255, 255 };
    const pale: Image = .{ .width = 2, .height = 1, .pixels = &pale_px };
    try std.testing.expect(needsTrayRecolor(pale, true));
    try std.testing.expect(!needsTrayRecolor(pale, false));

    // Dark symbolic icon (#363636): needs recolor in dark mode only.
    var dark_px = [_]u8{ 54, 54, 54, 255, 54, 54, 54, 255 };
    const dark: Image = .{ .width = 2, .height = 1, .pixels = &dark_px };
    try std.testing.expect(!needsTrayRecolor(dark, true));
    try std.testing.expect(needsTrayRecolor(dark, false));

    // Colorful brand icon (Chrome-like): never recolored.
    var color_px = [_]u8{
        230, 50,  40,  255, 40,  180, 70, 255,
        50,  120, 240, 255, 245, 200, 30, 255,
    };
    const color: Image = .{ .width = 2, .height = 2, .pixels = &color_px };
    try std.testing.expect(!needsTrayRecolor(color, true));
    try std.testing.expect(!needsTrayRecolor(color, false));

    // Two-tone black & white icon: self-contrasting, never recolored.
    var bw_px = [_]u8{ 255, 255, 255, 255, 20, 20, 20, 255 };
    const bw: Image = .{ .width = 2, .height = 1, .pixels = &bw_px };
    try std.testing.expect(!needsTrayRecolor(bw, true));
    try std.testing.expect(!needsTrayRecolor(bw, false));
}
