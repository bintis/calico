// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The wallpaper of the desktop surfaces (design M5): the source (the
//! cosmic-bg setting, else the shell's own state file), and the decode job.
//! A job runs on its own thread: it reads and decodes the image, scales it
//! to cover the output (Zoom), and cuts it into tiles of at most 1024 px per
//! side (the largest zui picture class), premultiplied RGBA8. An eventfd
//! wakes the shell loop when the job ends.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const images = @import("../core/images.zig");
const files = @import("../core/files.zig");
const loop_mod = @import("../core/loop.zig");
const memory = @import("../core/memory.zig");
const proc = @import("../core/proc.zig");
const palette = @import("../core/palette.zig");

extern var environ: [*:null]?[*:0]u8;

pub const Palette = palette.Palette;

/// The cosmic-bg setting (same parsing as applets/center/src/wallpaper.zig).
pub const cosmic_path = "cosmic/com.system76.CosmicBackground/v1/all";
pub const tile_side: u32 = 1024;

pub const Source = union(enum) {
    none,
    path: []const u8,
    color: [3]f32,
};

pub fn cosmicDir(a: std.mem.Allocator) ?[:0]const u8 {
    const config = files.baseDir(a, "XDG_CONFIG_HOME", ".config") orelse return null;
    return files.joinZ(a, &.{ config, "cosmic/com.system76.CosmicBackground/v1" });
}

pub fn stateDir(a: std.mem.Allocator) ?[:0]const u8 {
    const state = files.baseDir(a, "XDG_STATE_HOME", ".local/state") orelse return null;
    return files.joinZ(a, &.{ state, "calico-shell" });
}

fn statePath(a: std.mem.Allocator) ?[:0]const u8 {
    const dir = stateDir(a) orelse return null;
    return files.joinZ(a, &.{ dir, "wallpaper" });
}

/// The current source: the cosmic-bg setting (Path or Color), else the
/// state file of "wallpaper PATH", else none.
pub fn readSource(a: std.mem.Allocator) Source {
    if (cosmicDir(a)) |dir| if (files.joinZ(a, &.{ dir, "all" })) |p| if (files.read(a, p, 64 << 10)) |text| {
        if (sourcePath(text)) |path| return .{ .path = unescape(a, path) };
        if (sourceColor(text)) |rgb| return .{ .color = rgb };
    };
    if (statePath(a)) |p| if (files.read(a, p, 8 << 10)) |text| {
        const path = std.mem.trim(u8, text, " \r\n\t");
        if (path.len > 0 and path[0] == '/') return .{ .path = path };
    };
    return .none;
}

/// Write `wall_path` to a cosmic-bg RON file, preserving existing keys or
/// creating parent directories and a full default RON entry.
pub fn writePathConfig(
    a: std.mem.Allocator,
    file_path: [:0]const u8,
    wall_path: []const u8,
) bool {
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    if (files.read(a, file_path, 64 << 10)) |text| {
        if (sourceSpan(text) != null) {
            replaceSource(&out.writer, text, wall_path) catch return false;
            return files.writeAtomic(file_path, out.written());
        }
    }
    if (std.fs.path.dirname(file_path)) |dir| {
        if (!files.makePath(dir)) return false;
    }
    const w = &out.writer;
    w.writeAll("(\n    output: \"all\",\n    source: Path(\"") catch return false;
    for (wall_path) |byte| {
        if (byte == '"' or byte == '\\') w.writeByte('\\') catch return false;
        w.writeByte(byte) catch return false;
    }
    w.writeAll(
        "\"),\n    filter_by_theme: true,\n    rotation_frequency: 300,\n" ++
            "    filter_method: Lanczos,\n    scaling_mode: Zoom,\n" ++
            "    sampling_method: Alphanumeric,\n)\n",
    ) catch return false;
    return files.writeAtomic(file_path, out.written());
}

/// Store a new image path in the cosmic-bg setting (creating it when absent),
/// falling back to the shell state file only when cosmicDir is unavailable.
pub fn store(a: std.mem.Allocator, path: []const u8) bool {
    if (cosmicDir(a)) |dir| {
        if (files.joinZ(a, &.{ dir, "all" })) |p| return writePathConfig(a, p, path);
    }
    const p = statePath(a) orelse return false;
    if (!files.makePath(std.fs.path.dirname(p) orelse return false)) return false;
    return files.writeAtomic(p, path);
}

pub fn hexToRgbFloat(hex: u24) [3]f32 {
    return .{
        @as(f32, @floatFromInt((hex >> 16) & 0xff)) / 255.0,
        @as(f32, @floatFromInt((hex >> 8) & 0xff)) / 255.0,
        @as(f32, @floatFromInt(hex & 0xff)) / 255.0,
    };
}

pub fn rgbFloatToHex(rgb: [3]f32) u24 {
    const r: u24 = @intFromFloat(@round(std.math.clamp(rgb[0], 0, 1) * 255.0));
    const g: u24 = @intFromFloat(@round(std.math.clamp(rgb[1], 0, 1) * 255.0));
    const b: u24 = @intFromFloat(@round(std.math.clamp(rgb[2], 0, 1) * 255.0));
    return (r << 16) | (g << 8) | b;
}

/// Store a solid RGB color background in cosmic-bg RON format (live inotify reload).
pub fn storeColor(a: std.mem.Allocator, hex: u24) bool {
    const dir = cosmicDir(a) orelse return false;
    if (!files.makePath(dir)) return false;
    const p = files.joinZ(a, &.{ dir, "all" }) orelse return false;
    var out: std.Io.Writer.Allocating = .init(a);
    if (files.read(a, p, 64 << 10)) |text| {
        if (sourceSpan(text) != null) {
            replaceSourceColor(&out.writer, text, hex) catch return false;
            return files.writeAtomic(p, out.written());
        }
    }
    const rgb = hexToRgbFloat(hex);
    out.writer.print(
        "(\n    output: \"all\",\n    source: Color(Single(({d:.4}, {d:.4}, {d:.4}))),\n" ++
            "    filter_by_theme: true,\n    rotation_frequency: 300,\n" ++
            "    filter_method: Lanczos,\n    scaling_mode: Zoom,\n" ++
            "    sampling_method: Alphanumeric,\n)\n",
        .{ rgb[0], rgb[1], rgb[2] },
    ) catch return false;
    return files.writeAtomic(p, out.written());
}

pub fn sourcePath(config: []const u8) ?[]const u8 {
    const key = "source: Path(\"";
    const start = (std.mem.indexOf(u8, config, key) orelse return null) + key.len;
    var end = start;
    while (end < config.len) : (end += 1) {
        if (config[end] == '\\') {
            end += 1;
            continue;
        }
        if (config[end] == '"') return config[start..end];
    }
    return null;
}

fn unescape(a: std.mem.Allocator, value: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, value, '\\') == null) return value;
    var out = a.alloc(u8, value.len) catch return value;
    var n: usize = 0;
    var i: usize = 0;
    while (i < value.len) : (i += 1) {
        if (value[i] == '\\' and i + 1 < value.len) i += 1;
        out[n] = value[i];
        n += 1;
    }
    return out[0..n];
}

/// "source: Color(Single((r, g, b)))" or the first color of a gradient.
pub fn sourceColor(config: []const u8) ?[3]f32 {
    const key = "source: Color(";
    var i = (std.mem.indexOf(u8, config, key) orelse return null) + key.len;
    var rgb: [3]f32 = undefined;
    var n: usize = 0;
    while (i < config.len and n < 3) {
        const ch = config[i];
        if (std.ascii.isDigit(ch) or ch == '.' or ch == '-') {
            var end = i;
            while (end < config.len and (std.ascii.isDigit(config[end]) or config[end] == '.' or config[end] == '-' or config[end] == 'e')) end += 1;
            rgb[n] = std.math.clamp(std.fmt.parseFloat(f32, config[i..end]) catch return null, 0, 1);
            n += 1;
            i = end;
        } else i += 1;
    }
    return if (n == 3) rgb else null;
}

const Span = struct { start: usize, end: usize };

fn sourceSpan(config: []const u8) ?Span {
    const key = "source: ";
    const kpos = std.mem.indexOf(u8, config, key) orelse return null;
    const val_start = kpos + key.len;
    if (std.mem.startsWith(u8, config[val_start..], "Path(\"")) {
        var i = val_start + 6;
        while (i < config.len) : (i += 1) {
            if (config[i] == '\\') {
                i += 1;
                continue;
            }
            if (config[i] == '"') {
                if (i + 1 < config.len and config[i + 1] == ')') {
                    return .{ .start = kpos, .end = i + 2 };
                }
                return null;
            }
        }
        return null;
    }
    if (std.mem.startsWith(u8, config[val_start..], "Color(")) {
        var depth: usize = 0;
        var i = val_start + 5;
        while (i < config.len) : (i += 1) {
            if (config[i] == '(') {
                depth += 1;
            } else if (config[i] == ')') {
                if (depth <= 1) return .{ .start = kpos, .end = i + 1 };
                depth -= 1;
            }
        }
    }
    return null;
}

pub fn replaceSource(w: *std.Io.Writer, config: []const u8, path: []const u8) !void {
    const sp = sourceSpan(config) orelse return error.NoPathSource;
    try w.writeAll(config[0..sp.start]);
    try w.writeAll("source: Path(\"");
    for (path) |byte| {
        if (byte == '"' or byte == '\\') try w.writeByte('\\');
        try w.writeByte(byte);
    }
    try w.writeAll("\")");
    try w.writeAll(config[sp.end..]);
}

pub fn replaceSourceColor(w: *std.Io.Writer, config: []const u8, hex: u24) !void {
    const sp = sourceSpan(config) orelse return error.NoPathSource;
    const rgb = hexToRgbFloat(hex);
    try w.writeAll(config[0..sp.start]);
    try w.print("source: Color(Single(({d:.4}, {d:.4}, {d:.4})))", .{ rgb[0], rgb[1], rgb[2] });
    try w.writeAll(config[sp.end..]);
}

pub fn isImage(name: []const u8) bool {
    const extensions = [_][]const u8{ ".jpg", ".jpeg", ".png", ".webp", ".jxl" };
    for (extensions) |e| {
        if (name.len > e.len and std.ascii.endsWithIgnoreCase(name, e)) return true;
    }
    return false;
}

pub fn isWallpaperMedia(name: []const u8) bool {
    return isImage(name) or isVideoPath(name);
}

/// The next image (by name) in the directory of the current one.
pub fn nextImage(a: std.mem.Allocator, current: []const u8) ?[]const u8 {
    const dir_path = std.fs.path.dirname(current) orelse return null;
    const z = a.dupeSentinel(u8, dir_path, 0) catch return null;
    const dir = c.opendir(z.ptr) orelse return null;
    defer _ = c.closedir(dir);
    var names: std.ArrayList([]const u8) = .empty;
    while (c.readdir(dir)) |entry| {
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.*.d_name)), 0);
        if (name[0] == '.' or !isImage(name)) continue;
        names.append(a, a.dupe(u8, name) catch continue) catch {};
    }
    if (names.items.len == 0) return null;
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    const base = std.fs.path.basename(current);
    var pick: usize = 0;
    for (names.items, 0..) |n, i| if (std.mem.eql(u8, n, base)) {
        pick = (i + 1) % names.items.len;
    };
    return std.fmt.allocPrint(a, "{s}/{s}", .{ dir_path, names.items[pick] }) catch null;
}

// --- decoding --------------------------------------------------------------

pub const Tiles = struct {
    width: u32,
    height: u32,
    cols: u32,
    rows: u32,
    tile_w: u32,
    tile_h: u32,
    bc7: bool = false,
    pal: palette.Palette = .{},
    list: []images.Image,

    pub fn deinit(t: *Tiles, gpa: std.mem.Allocator) void {
        for (t.list) |img| if (img.pixels.len > 0) img.deinit(gpa);
        gpa.free(t.list);
        t.list = &.{};
    }

    /// Rectangle of tile i in device pixels: x, y, w, h.
    pub fn rect(t: *const Tiles, i: usize) [4]u32 {
        return tileRect(t.width, t.height, t.cols, t.rows, t.tile_w, t.tile_h, i);
    }
};

pub fn tileRect(width: u32, height: u32, cols: u32, rows: u32, tile_w: u32, tile_h: u32, i: usize) [4]u32 {
    const cx: u32 = @intCast(i % cols);
    const cy: u32 = @intCast(i / cols);
    _ = rows;
    const x = cx * tile_w;
    const y = cy * tile_h;
    return .{ x, y, @min(tile_w, width - x), @min(tile_h, height - y) };
}

const CoverMap = struct {
    k: f64,
    ox: f64,
    oy: f64,
    xs: [][2]f64,

    fn init(gpa: std.mem.Allocator, src: images.Image, width: u32, height: u32) !CoverMap {
        const sw: f64 = @floatFromInt(src.width);
        const sh: f64 = @floatFromInt(src.height);
        const k = @max(@as(f64, @floatFromInt(width)) / sw, @as(f64, @floatFromInt(height)) / sh);
        const ox = (sw - @as(f64, @floatFromInt(width)) / k) / 2;
        const oy = (sh - @as(f64, @floatFromInt(height)) / k) / 2;
        const xs = try gpa.alloc([2]f64, width);
        for (xs, 0..) |*v, x| v.* = .{ ox + @as(f64, @floatFromInt(x)) / k, ox + @as(f64, @floatFromInt(x + 1)) / k };
        return .{ .k = k, .ox = ox, .oy = oy, .xs = xs };
    }

    fn deinit(m: CoverMap, gpa: std.mem.Allocator) void {
        gpa.free(m.xs);
    }

    fn fillTile(m: CoverMap, src: images.Image, r: [4]u32, pixels: []u8) void {
        for (0..r[3]) |ty| {
            const y = r[1] + ty;
            const y0 = m.oy + @as(f64, @floatFromInt(y)) / m.k;
            const y1 = m.oy + @as(f64, @floatFromInt(y + 1)) / m.k;
            for (0..r[2]) |tx| {
                const x = r[0] + tx;
                const o = pixels[(ty * r[2] + tx) * 4 ..][0..4];
                o.* = if (m.k < 1) area(src, m.xs[x][0], m.xs[x][1], y0, y1) else bilinear(src, (m.xs[x][0] + m.xs[x][1]) / 2 - 0.5, (y0 + y1) / 2 - 0.5);
            }
        }
    }
};

/// Scale src to cover width x height (centered crop) and cut it into tiles.
/// Shrinking averages the source pixels of each target pixel; growing is
/// bilinear. Output is premultiplied.
pub fn cover(gpa: std.mem.Allocator, src: images.Image, width: u32, height: u32, side: u32) !Tiles {
    const cols = (width + side - 1) / side;
    const rows = (height + side - 1) / side;
    const tile_w = (width + cols - 1) / cols;
    const tile_h = (height + rows - 1) / rows;
    var t: Tiles = .{
        .width = width,
        .height = height,
        .cols = cols,
        .rows = rows,
        .tile_w = tile_w,
        .tile_h = tile_h,
        .bc7 = false,
        .pal = palette.extract(src.pixels, src.width, src.height),
        .list = try gpa.alloc(images.Image, cols * rows),
    };
    for (t.list) |*img| img.* = .{ .width = 0, .height = 0, .pixels = &.{} };
    errdefer t.deinit(gpa);
    const map = try CoverMap.init(gpa, src, width, height);
    defer map.deinit(gpa);
    for (t.list, 0..) |*img, i| {
        const r = t.rect(i);
        const pixels = try gpa.alloc(u8, @as(usize, r[2]) * r[3] * 4);
        img.* = .{ .width = r[2], .height = r[3], .pixels = pixels };
        map.fillTile(src, r, pixels);
    }
    return t;
}

/// Scale src to cover width x height and encode each tile as BC7 Mode 6.
/// Tile dimensions are aligned up to multiples of 4 (<= side) so interior
/// tile borders have zero 4x4 block seams, and RGBA scratch memory is reused
/// one tile at a time to keep peak RAM low.
pub fn coverBc7(gpa: std.mem.Allocator, src: images.Image, width: u32, height: u32, side: u32) !Tiles {
    const base_cols = (width + side - 1) / side;
    const base_rows = (height + side - 1) / side;
    const raw_w = (width + base_cols - 1) / base_cols;
    const raw_h = (height + base_rows - 1) / base_rows;
    const tile_w = if (width > 4 and side >= 4) @min(side, (raw_w + 3) & ~@as(u32, 3)) else raw_w;
    const tile_h = if (height > 4 and side >= 4) @min(side, (raw_h + 3) & ~@as(u32, 3)) else raw_h;
    const cols = (width + tile_w - 1) / tile_w;
    const rows = (height + tile_h - 1) / tile_h;
    var t: Tiles = .{
        .width = width,
        .height = height,
        .cols = cols,
        .rows = rows,
        .tile_w = tile_w,
        .tile_h = tile_h,
        .bc7 = true,
        .pal = palette.extract(src.pixels, src.width, src.height),
        .list = try gpa.alloc(images.Image, cols * rows),
    };
    for (t.list) |*img| img.* = .{ .width = 0, .height = 0, .pixels = &.{} };
    errdefer t.deinit(gpa);
    const map = try CoverMap.init(gpa, src, width, height);
    defer map.deinit(gpa);
    const scratch = try gpa.alloc(u8, @as(usize, tile_w) * tile_h * 4);
    defer gpa.free(scratch);
    for (t.list, 0..) |*img, i| {
        const r = t.rect(i);
        const rgba = scratch[0 .. @as(usize, r[2]) * r[3] * 4];
        map.fillTile(src, r, rgba);
        const bc7_bytes = try encodeBc7(gpa, rgba, r[2], r[3]);
        img.* = .{ .width = r[2], .height = r[3], .pixels = bc7_bytes };
    }
    return t;
}

// --- BC7 Mode-6 encoder ----------------------------------------------------

const bc7_weights4 = [16]i32{ 0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64 };

const Bc7Candidate = struct {
    c0: [4]u7,
    c1: [4]u7,
    p0: u1,
    p1: u1,
    idx: [16]u4,
    err: u64,
};

fn evalBc7Endpoints(texels: *const [16][4]u8, lo: [4]u8, hi: [4]u8) Bc7Candidate {
    const p0: u1 = if ((@as(u32, lo[0] & 1) + @as(u32, lo[1] & 1) + @as(u32, lo[2] & 1)) >= 2) 1 else 0;
    const p1: u1 = if ((@as(u32, hi[0] & 1) + @as(u32, hi[1] & 1) + @as(u32, hi[2] & 1)) >= 2) 1 else 0;
    var c0: [4]u7 = undefined;
    var c1: [4]u7 = undefined;
    var e0: [4]i32 = undefined;
    var e1: [4]i32 = undefined;
    var dir: [4]i32 = undefined;
    var den: i32 = 0;
    inline for (0..4) |k| {
        c0[k] = @truncate(lo[k] >> 1);
        c1[k] = @truncate(hi[k] >> 1);
        e0[k] = (@as(i32, c0[k]) << 1) | p0;
        e1[k] = (@as(i32, c1[k]) << 1) | p1;
        dir[k] = e1[k] - e0[k];
        den += dir[k] * dir[k];
    }
    var idx: [16]u4 = undefined;
    var total_err: u64 = 0;
    for (0..16) |i| {
        var q: i32 = 0;
        if (den != 0) {
            var num: i32 = 0;
            inline for (0..4) |k| num += (@as(i32, texels[i][k]) - e0[k]) * dir[k];
            const den64: i64 = den;
            const scaled: i64 = @as(i64, num) * 15;
            const half: i64 = @divTrunc(den64, 2);
            const q_raw: i64 = if (scaled >= 0) @divTrunc(scaled + half, den64) else @divTrunc(scaled - half, den64);
            q = @intCast(std.math.clamp(q_raw, 0, 15));
        }
        const lo_q: usize = @intCast(@max(0, q - 1));
        const hi_q: usize = @intCast(@min(15, q + 1));
        var best_q: usize = @intCast(q);
        var best_sq: u32 = std.math.maxInt(u32);
        for (lo_q .. hi_q + 1) |cand_q| {
            const w = bc7_weights4[cand_q];
            var sq: u32 = 0;
            inline for (0..4) |k| {
                const r = ((64 - w) * e0[k] + w * e1[k] + 32) >> 6;
                const diff = @as(i32, texels[i][k]) - r;
                sq += @intCast(diff * diff);
            }
            if (sq < best_sq) {
                best_sq = sq;
                best_q = cand_q;
            }
        }
        idx[i] = @intCast(best_q);
        total_err += best_sq;
    }
    return .{ .c0 = c0, .c1 = c1, .p0 = p0, .p1 = p1, .idx = idx, .err = total_err };
}

fn refineBc7LeastSquares(texels: *const [16][4]u8, idx: [16]u4) ?[2][4]u8 {
    var a: i64 = 0;
    var b: i64 = 0;
    var cc: i64 = 0;
    var rhs0: [4]i64 = @splat(0);
    var rhs1: [4]i64 = @splat(0);
    for (0..16) |i| {
        const w: i64 = bc7_weights4[idx[i]];
        const iw: i64 = 64 - w;
        a += iw * iw;
        b += iw * w;
        cc += w * w;
        inline for (0..4) |k| {
            const tv: i64 = texels[i][k];
            rhs0[k] += iw * tv;
            rhs1[k] += w * tv;
        }
    }
    const det = a * cc - b * b;
    if (det <= 0) return null;
    const inv = 64.0 / @as(f64, @floatFromInt(det));
    var lo: [4]u8 = undefined;
    var hi: [4]u8 = undefined;
    inline for (0..4) |k| {
        const v0 = @as(f64, @floatFromInt(cc * rhs0[k] - b * rhs1[k])) * inv;
        const v1 = @as(f64, @floatFromInt(a * rhs1[k] - b * rhs0[k])) * inv;
        lo[k] = @intFromFloat(std.math.clamp(@round(v0), 0.0, 255.0));
        hi[k] = @intFromFloat(std.math.clamp(@round(v1), 0.0, 255.0));
    }
    return .{ lo, hi };
}

fn packBc7Mode6(c0_in: [4]u7, c1_in: [4]u7, p0_in: u1, p1_in: u1, idx_in: [16]u4) u128 {
    var c0 = c0_in;
    var c1 = c1_in;
    var p0 = p0_in;
    var p1 = p1_in;
    var idx = idx_in;
    // Mode 6 anchor index 0 is 3 bits (0..7); swap endpoints and invert indices when >= 8.
    if (idx[0] >= 8) {
        std.mem.swap([4]u7, &c0, &c1);
        std.mem.swap(u1, &p0, &p1);
        for (&idx) |*v| v.* = 15 - v.*;
    }
    var word: u128 = @as(u128, 1) << 6;
    word |= @as(u128, c0[0]) << 7;
    word |= @as(u128, c1[0]) << 14;
    word |= @as(u128, c0[1]) << 21;
    word |= @as(u128, c1[1]) << 28;
    word |= @as(u128, c0[2]) << 35;
    word |= @as(u128, c1[2]) << 42;
    word |= @as(u128, c0[3]) << 49;
    word |= @as(u128, c1[3]) << 56;
    word |= @as(u128, p0) << 63;
    word |= @as(u128, p1) << 64;
    word |= @as(u128, idx[0] & 7) << 65;
    for (1..16) |k| {
        word |= @as(u128, idx[k]) << @as(u7, @intCast(68 + (k - 1) * 4));
    }
    return word;
}

fn decodeBc7Mode6Texel(block: *const [16]u8, k: usize) [4]u8 {
    const word = std.mem.readInt(u128, block, .little);
    const p0: i32 = @intCast((word >> 63) & 1);
    const p1: i32 = @intCast((word >> 64) & 1);
    const e0 = [4]i32{
        (@as(i32, @intCast((word >> 7) & 0x7f)) << 1) | p0,
        (@as(i32, @intCast((word >> 21) & 0x7f)) << 1) | p0,
        (@as(i32, @intCast((word >> 35) & 0x7f)) << 1) | p0,
        (@as(i32, @intCast((word >> 49) & 0x7f)) << 1) | p0,
    };
    const e1 = [4]i32{
        (@as(i32, @intCast((word >> 14) & 0x7f)) << 1) | p1,
        (@as(i32, @intCast((word >> 28) & 0x7f)) << 1) | p1,
        (@as(i32, @intCast((word >> 42) & 0x7f)) << 1) | p1,
        (@as(i32, @intCast((word >> 56) & 0x7f)) << 1) | p1,
    };
    const idx: usize = if (k == 0)
        @intCast((word >> 65) & 7)
    else
        @intCast((word >> @as(u7, @intCast(68 + (k - 1) * 4))) & 15);
    const w = bc7_weights4[idx];
    var out: [4]u8 = undefined;
    inline for (0..4) |ch| {
        out[ch] = @intCast(((64 - w) * e0[ch] + w * e1[ch] + 32) >> 6);
    }
    return out;
}

fn decodeBc7Mode6Block(block: *const [16]u8) [16][4]u8 {
    var out: [16][4]u8 = undefined;
    for (0..16) |k| out[k] = decodeBc7Mode6Texel(block, k);
    return out;
}

/// Fast clean-room BC7 Mode-6 encoder (7777.1 endpoints + 4-bit indices).
/// Encodes RGBA8 pixels into ceil(width/4) * ceil(height/4) * 16 bytes.
pub fn encodeBc7(gpa: std.mem.Allocator, rgba: []const u8, width: u32, height: u32) ![]u8 {
    if (width == 0 or height == 0) return gpa.alloc(u8, 0);
    if (rgba.len < @as(usize, width) * height * 4) return error.InvalidInput;
    const bw: usize = (width + 3) / 4;
    const bh: usize = (height + 3) / 4;
    const out = try gpa.alloc(u8, bw * bh * 16);
    errdefer gpa.free(out);
    for (0..bh) |by| {
        for (0..bw) |bx| {
            var texels: [16][4]u8 = undefined;
            var min_c: [4]u8 = .{ 255, 255, 255, 255 };
            var max_c: [4]u8 = .{ 0, 0, 0, 0 };
            var sum: [4]i32 = @splat(0);
            for (0..4) |ty| {
                const sy: usize = @min(by * 4 + ty, height - 1);
                for (0..4) |tx| {
                    const sx: usize = @min(bx * 4 + tx, width - 1);
                    const p = rgba[(sy * width + sx) * 4 ..][0..4].*;
                    texels[ty * 4 + tx] = p;
                    inline for (0..4) |k| {
                        if (p[k] < min_c[k]) min_c[k] = p[k];
                        if (p[k] > max_c[k]) max_c[k] = p[k];
                        sum[k] += p[k];
                    }
                }
            }
            const off = (by * bw + bx) * 16;
            // Solid block fast path: exact match on uniform parity and almost all mixed parities.
            if (min_c[0] == max_c[0] and min_c[1] == max_c[1] and min_c[2] == max_c[2] and min_c[3] == max_c[3]) {
                const par: u1 = @truncate(min_c[0] & 1);
                const same_parity = (@as(u1, @truncate(min_c[1] & 1)) == par) and
                    (@as(u1, @truncate(min_c[2] & 1)) == par) and
                    (@as(u1, @truncate(min_c[3] & 1)) == par);
                var c0: [4]u7 = undefined;
                var c1: [4]u7 = undefined;
                var p0: u1 = par;
                var p1: u1 = par;
                var idx: [16]u4 = @splat(0);
                if (same_parity) {
                    inline for (0..4) |k| {
                        c0[k] = @truncate(min_c[k] >> 1);
                        c1[k] = c0[k];
                    }
                } else if ((min_c[0] > 0 and min_c[1] > 0 and min_c[2] > 0 and min_c[3] > 0) or min_c[3] == 255) {
                    p0 = 1;
                    p1 = 0;
                    idx = @splat(7);
                    inline for (0..4) |k| {
                        const v = min_c[k];
                        if ((v & 1) == 1) {
                            c0[k] = @truncate(v >> 1);
                            c1[k] = c0[k];
                        } else if (v >= 2) {
                            c0[k] = @truncate(v >> 1);
                            c1[k] = @truncate((v >> 1) - 1);
                        } else {
                            c0[k] = 0;
                            c1[k] = 0;
                        }
                    }
                } else {
                    p0 = 0;
                    p1 = 1;
                    idx = @splat(7);
                    inline for (0..4) |k| {
                        const v = min_c[k];
                        if ((v & 1) == 0) {
                            c0[k] = @truncate(v >> 1);
                            c1[k] = c0[k];
                        } else if (v <= 253) {
                            c0[k] = @truncate(v >> 1);
                            c1[k] = @truncate((v >> 1) + 1);
                        } else {
                            c0[k] = 127;
                            c1[k] = 127;
                        }
                    }
                }
                const word = packBc7Mode6(c0, c1, p0, p1, idx);
                std.mem.writeInt(u128, out[off..][0..16], word, .little);
                continue;
            }
            // Find dominant channel and orient remaining channels by covariance polarity.
            var dom: usize = 0;
            var dom_span: u8 = max_c[0] - min_c[0];
            inline for (1..4) |k| {
                const sp = max_c[k] - min_c[k];
                if (sp > dom_span) {
                    dom_span = sp;
                    dom = k;
                }
            }
            var flip: [4]bool = @splat(false);
            for (0..4) |k| {
                if (k == dom or min_c[k] == max_c[k]) continue;
                var cov: i64 = 0;
                for (0..16) |i| {
                    const dk: i64 = @as(i32, texels[i][k]) * 16 - sum[k];
                    const dd: i64 = @as(i32, texels[i][dom]) * 16 - sum[dom];
                    cov += dk * dd;
                }
                if (cov < 0) flip[k] = true;
            }
            var lo: [4]u8 = min_c;
            var hi: [4]u8 = max_c;
            var lo_in: [4]u8 = min_c;
            var hi_in: [4]u8 = max_c;
            var has_inset = false;
            inline for (0..4) |k| {
                if (k < 3) {
                    const span = max_c[k] - min_c[k];
                    if (span >= 16) {
                        const inset = span >> 4;
                        lo_in[k] = min_c[k] + inset;
                        hi_in[k] = max_c[k] - inset;
                        has_inset = true;
                    }
                }
                if (flip[k]) {
                    std.mem.swap(u8, &lo[k], &hi[k]);
                    std.mem.swap(u8, &lo_in[k], &hi_in[k]);
                }
            }
            var best = evalBc7Endpoints(&texels, lo, hi);
            if (best.err > 0 and has_inset) {
                const inset_cand = evalBc7Endpoints(&texels, lo_in, hi_in);
                if (inset_cand.err < best.err) best = inset_cand;
            }
            if (best.err > 0) {
                if (refineBc7LeastSquares(&texels, best.idx)) |refined| {
                    const ls_cand = evalBc7Endpoints(&texels, refined[0], refined[1]);
                    if (ls_cand.err < best.err) best = ls_cand;
                }
            }
            const word = packBc7Mode6(best.c0, best.c1, best.p0, best.p1, best.idx);
            std.mem.writeInt(u128, out[off..][0..16], word, .little);
        }
    }
    return out;
}

fn px(src: images.Image, x: usize, y: usize) [4]u32 {
    const p = src.pixels[(y * src.width + x) * 4 ..][0..4];
    const a: u32 = p[3];
    return .{ @as(u32, p[0]) * a / 255, @as(u32, p[1]) * a / 255, @as(u32, p[2]) * a / 255, a };
}

fn area(src: images.Image, x0: f64, x1: f64, y0: f64, y1: f64) [4]u8 {
    const ax: usize = @intFromFloat(@max(0, @floor(x0)));
    const ay: usize = @intFromFloat(@max(0, @floor(y0)));
    const bx: usize = @min(src.width, @max(ax + 1, @as(usize, @intFromFloat(@ceil(x1)))));
    const by: usize = @min(src.height, @max(ay + 1, @as(usize, @intFromFloat(@ceil(y1)))));
    var sum: [4]u32 = @splat(0);
    for (ay..by) |y| for (ax..bx) |x| {
        const p = px(src, x, y);
        inline for (0..4) |ch| sum[ch] += p[ch];
    };
    const n: u32 = @intCast((by - ay) * (bx - ax));
    return .{ @intCast(sum[0] / n), @intCast(sum[1] / n), @intCast(sum[2] / n), @intCast(sum[3] / n) };
}

fn bilinear(src: images.Image, fx: f64, fy: f64) [4]u8 {
    const mx: f64 = @floatFromInt(src.width - 1);
    const my: f64 = @floatFromInt(src.height - 1);
    const x = std.math.clamp(fx, 0, mx);
    const y = std.math.clamp(fy, 0, my);
    const x0: usize = @intFromFloat(@floor(x));
    const y0: usize = @intFromFloat(@floor(y));
    const x1 = @min(x0 + 1, src.width - 1);
    const y1 = @min(y0 + 1, src.height - 1);
    const wx = x - @floor(x);
    const wy = y - @floor(y);
    const a = px(src, x0, y0);
    const b = px(src, x1, y0);
    const cc = px(src, x0, y1);
    const d = px(src, x1, y1);
    var out: [4]u8 = undefined;
    inline for (0..4) |ch| {
        const top = @as(f64, @floatFromInt(a[ch])) * (1 - wx) + @as(f64, @floatFromInt(b[ch])) * wx;
        const bottom = @as(f64, @floatFromInt(cc[ch])) * (1 - wx) + @as(f64, @floatFromInt(d[ch])) * wx;
        out[ch] = @intFromFloat(@round(std.math.clamp(top * (1 - wy) + bottom * wy, 0, 255)));
    }
    return out;
}

/// One decode on its own thread. The owner calls start(), then gets
/// done(context) in the shell loop and takes the tiles.
pub const Job = struct {
    gpa: std.mem.Allocator,
    loop: *loop_mod.Loop,
    efd: i32 = -1,
    handler: loop_mod.Handler = undefined,
    context: *anyopaque,
    done: *const fn (context: *anyopaque) void,
    thread: ?std.Thread = null,
    path: []u8 = &.{},
    width: u32 = 0,
    height: u32 = 0,
    result: ?Tiles = null,
    failed: bool = false,
    ms: u64 = 0,

    /// The job must not move after init.
    pub fn init(j: *Job) !void {
        const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) return error.EventFd;
        j.efd = @intCast(rc);
        j.handler = .{ .context = j, .ready = onReady };
        try j.loop.add(j.efd, linux.EPOLL.IN, &j.handler);
    }

    pub fn deinit(j: *Job) void {
        if (j.thread) |t| t.join();
        j.thread = null;
        if (j.result) |*r| r.deinit(j.gpa);
        j.result = null;
        if (j.efd >= 0) {
            j.loop.remove(j.efd);
            _ = linux.close(j.efd);
        }
        j.efd = -1;
        j.gpa.free(j.path);
        j.path = &.{};
    }

    pub fn busy(j: *const Job) bool {
        return j.thread != null;
    }

    pub fn start(j: *Job, path: []const u8, width: u32, height: u32) bool {
        if (j.thread != null or j.efd < 0) return false;
        if (j.result) |*r| r.deinit(j.gpa);
        j.result = null;
        j.failed = false;
        j.gpa.free(j.path);
        j.path = j.gpa.dupe(u8, path) catch return false;
        j.width = width;
        j.height = height;
        j.thread = std.Thread.spawn(.{ .stack_size = 512 * 1024 }, run, .{j}) catch return false;
        return true;
    }

    /// Take the result (the caller frees it).
    pub fn take(j: *Job) ?Tiles {
        const r = j.result;
        j.result = null;
        return r;
    }
};

fn run(j: *Job) void {
    const start = loop_mod.nowNs();
    j.result = decodeFile(j.gpa, j.path, j.width, j.height) catch null;
    j.failed = j.result == null;
    j.ms = (loop_mod.nowNs() - start) / std.time.ns_per_ms;
    const one: u64 = 1;
    _ = linux.write(j.efd, std.mem.asBytes(&one).ptr, 8);
}

// --- disk cache & thumbnail ------------------------------------------------

const bc7_cache_magic = "RYNBC701";
const thumb_magic = "RYNTHM01";

var cache_write_busy: std.atomic.Value(bool) = .init(false);

fn lockCacheWrite() void {
    while (cache_write_busy.swap(true, .acquire)) {
        var ts: linux.timespec = .{ .sec = 0, .nsec = 1 * std.time.ns_per_ms };
        _ = linux.nanosleep(&ts, null);
    }
}

fn unlockCacheWrite() void {
    cache_write_busy.store(false, .release);
}

fn cacheDir(a: std.mem.Allocator) ?[:0]u8 {
    const base = files.baseDir(a, "XDG_CACHE_HOME", ".cache") orelse return null;
    return files.joinZ(a, &.{ base, "calico-shell" });
}

fn cacheKey(path: []const u8, width: u32, height: u32) ?u64 {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&path_buf, "{s}", .{path}, 0) catch return null;
    var st: linux.Statx = undefined;
    const mask: linux.STATX = .{ .SIZE = true, .MTIME = true };
    if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, mask, &st)) != .SUCCESS) return null;
    var h = std.hash.Wyhash.init(0x72796e5f626337);
    h.update(path);
    h.update(std.mem.asBytes(&width));
    h.update(std.mem.asBytes(&height));
    h.update(std.mem.asBytes(&st.size));
    h.update(std.mem.asBytes(&st.mtime.sec));
    h.update(std.mem.asBytes(&st.mtime.nsec));
    return h.final();
}

fn cachePath(a: std.mem.Allocator, path: []const u8, width: u32, height: u32) ?[:0]u8 {
    const dir = cacheDir(a) orelse return null;
    const key = cacheKey(path, width, height) orelse return null;
    var name_buf: [48]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "wall-{x:0>16}.bc7", .{key}) catch return null;
    return files.joinZ(a, &.{ dir, name });
}

fn thumbPath(a: std.mem.Allocator) ?[:0]u8 {
    const dir = cacheDir(a) orelse return null;
    return files.joinZ(a, &.{ dir, "wall-thumb.bin" });
}

fn thumbDims(width: u32, height: u32) [2]u32 {
    const fw: f64 = @floatFromInt(@max(1, width));
    const fh: f64 = @floatFromInt(@max(1, height));
    const s = @min(320.0 / fw, 180.0 / fh);
    const tw: u32 = @max(1, @min(320, @as(u32, @intFromFloat(@round(fw * s)))));
    const th: u32 = @max(1, @min(180, @as(u32, @intFromFloat(@round(fh * s)))));
    return .{ tw, th };
}

fn writeThumbBytes(a: std.mem.Allocator, w: u32, h: u32, pixels: []const u8) void {
    const dir = cacheDir(a) orelse return;
    if (!files.makePath(dir)) return;
    const path = thumbPath(a) orelse return;
    const blob = a.alloc(u8, 16 + pixels.len) catch return;
    @memcpy(blob[0..8], thumb_magic);
    std.mem.writeInt(u32, blob[8..12], w, .little);
    std.mem.writeInt(u32, blob[12..16], h, .little);
    @memcpy(blob[16..], pixels);
    lockCacheWrite();
    defer unlockCacheWrite();
    _ = files.writeAtomic(path, blob);
}

fn writeThumb(gpa: std.mem.Allocator, src: images.Image, width: u32, height: u32) void {
    const dims = thumbDims(width, height);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const map = CoverMap.init(a, src, dims[0], dims[1]) catch return;
    const pixels = a.alloc(u8, @as(usize, dims[0]) * dims[1] * 4) catch return;
    map.fillTile(src, .{ 0, 0, dims[0], dims[1] }, pixels);
    writeThumbBytes(a, dims[0], dims[1], pixels);
}

fn sampleBc7Grid(tiles: *const Tiles, w: u32, h: u32, out: []u8) void {
    for (0..h) |ty| {
        const ny = (@as(u64, ty) * 2 + 1) * tiles.height / (@as(u64, h) * 2);
        const sy: u32 = @min(tiles.height - 1, @as(u32, @intCast(ny)));
        const cy: u32 = @min(tiles.rows - 1, sy / tiles.tile_h);
        const ly: u32 = sy - cy * tiles.tile_h;
        for (0..w) |tx| {
            const nx = (@as(u64, tx) * 2 + 1) * tiles.width / (@as(u64, w) * 2);
            const sx: u32 = @min(tiles.width - 1, @as(u32, @intCast(nx)));
            const cx: u32 = @min(tiles.cols - 1, sx / tiles.tile_w);
            const lx: u32 = sx - cx * tiles.tile_w;
            const ti: usize = @as(usize, cy) * tiles.cols + cx;
            const dst = out[(ty * w + tx) * 4 ..][0..4];
            if (ti >= tiles.list.len) {
                dst.* = .{ 0, 0, 0, 0 };
                continue;
            }
            const tile = tiles.list[ti];
            if (tile.width == 0 or tile.height == 0) {
                dst.* = .{ 0, 0, 0, 0 };
                continue;
            }
            const clx = @min(lx, tile.width - 1);
            const cly = @min(ly, tile.height - 1);
            const boff: usize = (@as(usize, cly / 4) * ((tile.width + 3) / 4) + (clx / 4)) * 16;
            if (boff + 16 > tile.pixels.len) {
                dst.* = .{ 0, 0, 0, 0 };
                continue;
            }
            dst.* = decodeBc7Mode6Texel(tile.pixels[boff..][0..16], (cly % 4) * 4 + (clx % 4));
        }
    }
}

fn writeThumbFromBc7(gpa: std.mem.Allocator, tiles: *const Tiles) void {
    if (!tiles.bc7 or tiles.width == 0 or tiles.height == 0 or tiles.list.len == 0) return;
    const dims = thumbDims(tiles.width, tiles.height);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const pixels = a.alloc(u8, @as(usize, dims[0]) * dims[1] * 4) catch return;
    sampleBc7Grid(tiles, dims[0], dims[1], pixels);
    writeThumbBytes(a, dims[0], dims[1], pixels);
}

/// Read the cached <= 320x180 RGBA8 wallpaper thumbnail from
/// $XDG_CACHE_HOME/calico-shell/wall-thumb.bin. Caller frees with img.deinit(gpa).
pub fn readThumb(gpa: std.mem.Allocator) ?images.Image {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const path = thumbPath(a) orelse return null;
    const bytes = files.read(a, path, 2 << 20) orelse return null;
    if (bytes.len < 16 or !std.mem.eql(u8, bytes[0..8], thumb_magic)) return null;
    const w = std.mem.readInt(u32, bytes[8..12], .little);
    const h = std.mem.readInt(u32, bytes[12..16], .little);
    if (w == 0 or w > 512 or h == 0 or h > 512) return null;
    const need: usize = 16 + @as(usize, w) * h * 4;
    if (bytes.len != need) return null;
    const pixels = gpa.dupe(u8, bytes[16..need]) catch return null;
    return .{ .width = w, .height = h, .pixels = pixels };
}

fn saveCache(gpa: std.mem.Allocator, path: []const u8, tiles: *const Tiles) void {
    if (!tiles.bc7 or tiles.list.len == 0) return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = cacheDir(a) orelse return;
    if (!files.makePath(dir)) return;
    const cpath = cachePath(a, path, tiles.width, tiles.height) orelse return;
    var total: usize = 32;
    for (tiles.list) |img| total += 12 + img.pixels.len;
    const buf = gpa.alloc(u8, total) catch return;
    defer gpa.free(buf);
    @memcpy(buf[0..8], bc7_cache_magic);
    std.mem.writeInt(u32, buf[8..12], tiles.width, .little);
    std.mem.writeInt(u32, buf[12..16], tiles.height, .little);
    std.mem.writeInt(u32, buf[16..20], tiles.cols, .little);
    std.mem.writeInt(u32, buf[20..24], tiles.rows, .little);
    std.mem.writeInt(u32, buf[24..28], tiles.tile_w, .little);
    std.mem.writeInt(u32, buf[28..32], tiles.tile_h, .little);
    var pos: usize = 32;
    for (tiles.list) |img| {
        std.mem.writeInt(u32, buf[pos..][0..4], img.width, .little);
        std.mem.writeInt(u32, buf[pos + 4 ..][0..4], img.height, .little);
        std.mem.writeInt(u32, buf[pos + 8 ..][0..4], @intCast(img.pixels.len), .little);
        pos += 12;
        @memcpy(buf[pos .. pos + img.pixels.len], img.pixels);
        pos += img.pixels.len;
    }
    lockCacheWrite();
    defer unlockCacheWrite();
    _ = files.writeAtomic(cpath, buf);
}

/// Fast synchronous read of BC7 tiles from $XDG_CACHE_HOME/calico-shell/.
/// Returns null on cache miss or corrupt/mismatched file.
pub fn loadCached(gpa: std.mem.Allocator, path: []const u8, width: u32, height: u32) ?Tiles {
    if (width == 0 or height == 0) return null;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const cpath = cachePath(a, path, width, height) orelse return null;
    const bytes = files.read(a, cpath, 64 << 20) orelse return null;
    if (bytes.len < 32 or !std.mem.eql(u8, bytes[0..8], bc7_cache_magic)) return null;
    const w = std.mem.readInt(u32, bytes[8..12], .little);
    const h = std.mem.readInt(u32, bytes[12..16], .little);
    const cols = std.mem.readInt(u32, bytes[16..20], .little);
    const rows = std.mem.readInt(u32, bytes[20..24], .little);
    const tile_w = std.mem.readInt(u32, bytes[24..28], .little);
    const tile_h = std.mem.readInt(u32, bytes[28..32], .little);
    if (w != width or h != height) return null;
    if (cols == 0 or cols > 64 or rows == 0 or rows > 64) return null;
    if (tile_w == 0 or tile_w > tile_side or tile_h == 0 or tile_h > tile_side) return null;
    const count: usize = @as(usize, cols) * rows;
    var t: Tiles = .{
        .width = w,
        .height = h,
        .cols = cols,
        .rows = rows,
        .tile_w = tile_w,
        .tile_h = tile_h,
        .bc7 = true,
        .list = gpa.alloc(images.Image, count) catch return null,
    };
    for (t.list) |*img| img.* = .{ .width = 0, .height = 0, .pixels = &.{} };
    var ok = false;
    defer if (!ok) t.deinit(gpa);
    var pos: usize = 32;
    for (t.list) |*img| {
        if (pos + 12 > bytes.len) return null;
        const tw = std.mem.readInt(u32, bytes[pos..][0..4], .little);
        const th = std.mem.readInt(u32, bytes[pos + 4 ..][0..4], .little);
        const len = std.mem.readInt(u32, bytes[pos + 8 ..][0..4], .little);
        pos += 12;
        if (tw == 0 or tw > tile_side or th == 0 or th > tile_side) return null;
        const expected: usize = @as(usize, (tw + 3) / 4) * ((th + 3) / 4) * 16;
        if (len != expected or pos + len > bytes.len) return null;
        const pixels = gpa.dupe(u8, bytes[pos .. pos + len]) catch return null;
        img.* = .{ .width = tw, .height = th, .pixels = pixels };
        pos += len;
    }
    if (pos != bytes.len) return null;
    t.pal = extractFromBc7(&t);
    if (!t.pal.valid) t.pal = extractFromPath(gpa, path);
    ok = true;
    return t;
}

/// Zero-allocation palette extraction directly from cached BC7 tiles by
/// decoding a tiny 32x32 sample grid on the stack.
pub fn extractFromBc7(tiles: *const Tiles) palette.Palette {
    if (!tiles.bc7 or tiles.width == 0 or tiles.height == 0 or tiles.list.len == 0) return .{};
    const sw: u32 = @min(32, tiles.width);
    const sh: u32 = @min(32, tiles.height);
    var sample: [32 * 32 * 4]u8 = undefined;
    const len = @as(usize, sw) * sh * 4;
    sampleBc7Grid(tiles, sw, sh, sample[0..len]);
    return palette.extract(sample[0..len], sw, sh);
}

/// Extract a palette from an image or video file on disk by decoding a small
/// cached thumbnail and freeing all temporary buffers immediately.
pub fn extractFromPath(gpa: std.mem.Allocator, path: []const u8) palette.Palette {
    if (path.len == 0) return .{};
    if (isVideoPath(path)) {
        const thumb = decodeThumbCached(gpa, path, 160) orelse return .{};
        defer thumb.deinit(gpa);
        const pal = palette.extract(thumb.pixels, thumb.width, thumb.height);
        memory.trimHeap();
        return pal;
    }
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const z = arena.allocator().dupeSentinel(u8, path, 0) catch return .{};
    const bytes = files.read(arena.allocator(), z, 256 << 20) orelse return .{};
    const thumb = images.decode(gpa, bytes, 96) catch return .{};
    defer thumb.deinit(gpa);
    const pal = palette.extract(thumb.pixels, thumb.width, thumb.height);
    memory.trimHeap();
    return pal;
}

// --- video frame thumbnails & palette cache --------------------------------

pub fn isVideoPath(path: []const u8) bool {
    const exts = [_][]const u8{ ".mp4", ".webm", ".mkv", ".mov" };
    for (exts) |ext| {
        if (path.len > ext.len and std.ascii.endsWithIgnoreCase(path, ext)) return true;
    }
    return false;
}

pub fn thumbCacheKey(width: u32, path: []const u8, size: u64, mtime_ns: i128) u64 {
    var h = std.hash.Wyhash.init(width);
    h.update(path);
    h.update(std.mem.asBytes(&size));
    h.update(std.mem.asBytes(&mtime_ns));
    return h.final();
}

fn isNearBlack(img: images.Image) bool {
    const data = img.pixels;
    const total = @as(usize, img.width) * img.height;
    if (total == 0 or data.len < total * 4) return true;
    const step = @max(@as(usize, 1), total / 64);
    var sum: u64 = 0;
    var max_v: u8 = 0;
    var count: u64 = 0;
    var i: usize = 0;
    while (i < total) : (i += step) {
        const off = i * 4;
        const r = data[off];
        const g = data[off + 1];
        const b = data[off + 2];
        const hi = @max(r, @max(g, b));
        if (hi > max_v) max_v = hi;
        sum += @as(u64, r) + g + b;
        count += 3;
    }
    if (count == 0) return true;
    return (sum / count) < 8 and max_v < 28;
}

fn runFfmpegPng(
    a: std.mem.Allocator,
    exe: []const u8,
    path: []const u8,
    scale: []const u8,
    seek_s: ?[]const u8,
) ?[]u8 {
    const out = (if (seek_s) |ss| blk: {
        const argv_seek = [_][]const u8{
            exe, "-nostdin", "-loglevel", "error", "-ss", ss,
            "-i", path, "-frames:v", "1", "-vf", scale,
            "-f", "image2pipe", "-vcodec", "png", "-",
        };
        break :blk proc.runCapture(a, &argv_seek, 8 << 20);
    } else blk: {
        const argv_start = [_][]const u8{
            exe, "-nostdin", "-loglevel", "error",
            "-i", path, "-frames:v", "1", "-vf", scale,
            "-f", "image2pipe", "-vcodec", "png", "-",
        };
        break :blk proc.runCapture(a, &argv_start, 8 << 20);
    }) orelse return null;
    if (out.len < 24 or !std.mem.eql(u8, out[0..8], "\x89PNG\r\n\x1a\n")) return null;
    return out;
}

/// Extract a single scaled PNG frame from a video wallpaper via ffmpeg.
pub fn extractVideoBmp(a: std.mem.Allocator, path: []const u8, width: u32) ?[]u8 {
    if (path.len == 0) return null;
    const w = @max(@as(u32, 64), @min(width, 1024));
    var scale_buf: [48]u8 = undefined;
    const scale = std.fmt.bufPrint(&scale_buf, "scale=w={d}:h=-2", .{w}) catch return null;
    for ([_][]const u8{ "ffmpeg", "/run/current-system/sw/bin/ffmpeg" }) |exe| {
        if (runFfmpegPng(a, exe, path, scale, "1.2")) |png| return png;
        if (runFfmpegPng(a, exe, path, scale, null)) |png| return png;
    }
    return null;
}

fn decodeVideoFrame(
    gpa: std.mem.Allocator,
    a: std.mem.Allocator,
    path: []const u8,
    width: u32,
) ?images.Image {
    const w = @max(@as(u32, 64), @min(width, 1024));
    var scale_buf: [48]u8 = undefined;
    const scale = std.fmt.bufPrint(&scale_buf, "scale=w={d}:h=-2", .{w}) catch return null;
    var fallback: ?images.Image = null;
    const seeks = [_]?[]const u8{ "1.2", "3.0", "0.2", null };
    for ([_][]const u8{ "ffmpeg", "/run/current-system/sw/bin/ffmpeg" }) |exe| {
        var ran_exe = false;
        for (seeks) |ss| {
            const png = runFfmpegPng(a, exe, path, scale, ss) orelse continue;
            ran_exe = true;
            const img = images.decode(gpa, png, width) catch continue;
            if (!isNearBlack(img)) {
                if (fallback) |old| old.deinit(gpa);
                return img;
            }
            if (fallback == null) fallback = img else img.deinit(gpa);
        }
        if (ran_exe) break;
    }
    return fallback;
}

fn readCachedRgba(gpa: std.mem.Allocator, path: [:0]const u8) ?images.Image {
    const rc = linux.open(path.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var hdr: [8]u8 = undefined;
    var hpos: usize = 0;
    while (hpos < 8) {
        const n = linux.read(fd, hdr[hpos..].ptr, 8 - hpos);
        const e = linux.errno(n);
        if (e == .INTR) continue;
        if (e != .SUCCESS or n == 0) return null;
        hpos += n;
    }
    const tw = std.mem.readInt(u32, hdr[0..4], .little);
    const th = std.mem.readInt(u32, hdr[4..8], .little);
    if (tw == 0 or th == 0 or tw > 4096 or th > 4096) return null;
    const expected: usize = @as(usize, tw) * th * 4;
    if (expected > 16 << 20) return null;
    const pixels = gpa.alloc(u8, expected) catch return null;
    var done: usize = 0;
    while (done < expected) {
        const n = linux.read(fd, pixels[done..].ptr, expected - done);
        const e = linux.errno(n);
        if (e == .INTR) continue;
        if (e != .SUCCESS or n == 0) break;
        done += n;
    }
    if (done != expected) {
        gpa.free(pixels);
        return null;
    }
    return .{ .width = tw, .height = th, .pixels = pixels };
}

fn thumbCachePath(a: std.mem.Allocator, path: []const u8, width: u32) ?[:0]u8 {
    if (path.len == 0) return null;
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path_z = std.fmt.bufPrintSentinel(&path_buf, "{s}", .{path}, 0) catch return null;
    var st: linux.Statx = undefined;
    const mask: linux.STATX = .{ .SIZE = true, .MTIME = true };
    const st_rc = linux.statx(linux.AT.FDCWD, path_z.ptr, 0, mask, &st);
    if (linux.errno(st_rc) != .SUCCESS) return null;
    const mtime_ns: i128 = @as(i128, st.mtime.sec) * std.time.ns_per_s + st.mtime.nsec;
    const key = thumbCacheKey(width, path, st.size, mtime_ns);
    const cache_base = files.baseDir(a, "XDG_CACHE_HOME", ".cache") orelse return null;
    var name_buf: [32]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "{x:0>16}.rgba", .{key}) catch return null;
    return files.joinZ(a, &.{ cache_base, "calico-center/thumbs", name });
}

/// Fast non-spawning cache lookup for an already-generated RGBA thumbnail.
pub fn readCachedThumb(gpa: std.mem.Allocator, path: []const u8, width: u32) ?images.Image {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const cp = thumbCachePath(arena.allocator(), path, width) orelse return null;
    return readCachedRgba(gpa, cp);
}

/// Decode an image or video thumbnail using the shared ~/.cache/calico-center/thumbs
/// RGBA cache so Center, Settings and wallpaper palette extraction share frames.
pub fn decodeThumbCached(gpa: std.mem.Allocator, path: []const u8, width: u32) ?images.Image {
    if (path.len == 0) return null;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path_z = std.fmt.bufPrintSentinel(&path_buf, "{s}", .{path}, 0) catch return null;
    const is_vid = isVideoPath(path);
    const cache_path = thumbCachePath(a, path, width);
    if (cache_path) |cp| {
        if (readCachedRgba(gpa, cp)) |cached| {
            if (!is_vid or !isNearBlack(cached)) return cached;
            cached.deinit(gpa);
        }
    }

    const decoded = if (is_vid)
        decodeVideoFrame(gpa, a, path, width) orelse return null
    else blk: {
        const bytes = files.read(a, path_z, 128 << 20) orelse return null;
        break :blk images.decode(gpa, bytes, width) catch return null;
    };

    if (cache_path) |cp| {
        if (std.fs.path.dirname(cp)) |dir| _ = files.makePath(dir);
        var hdr: [8]u8 = undefined;
        std.mem.writeInt(u32, hdr[0..4], decoded.width, .little);
        std.mem.writeInt(u32, hdr[4..8], decoded.height, .little);
        lockCacheWrite();
        defer unlockCacheWrite();
        _ = files.writeAtomicSlices(cp, &.{ &hdr, decoded.pixels });
    }
    return decoded;
}

const palette_magic = "RYNPAL02";

fn paletteCachePath(a: std.mem.Allocator) ?[:0]u8 {
    const dir = cacheDir(a) orelse return null;
    return files.joinZ(a, &.{ dir, "wall-palette.bin" });
}

pub fn saveCachedPalette(gpa: std.mem.Allocator, pal: palette.Palette) void {
    if (!pal.valid) return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = cacheDir(a) orelse return;
    if (!files.makePath(dir)) return;
    const p = paletteCachePath(a) orelse return;
    var blob: [37]u8 = undefined;
    var w = std.Io.Writer.fixed(&blob);
    w.writeAll(palette_magic) catch unreachable;
    std.mem.writeInt(u32, blob[8..12], pal.accent, .little);
    std.mem.writeInt(u32, blob[12..16], pal.accent_light, .little);
    std.mem.writeInt(u32, blob[16..20], pal.tint, .little);
    std.mem.writeInt(u32, blob[20..24], pal.tint_light, .little);
    std.mem.writeInt(u32, blob[24..28], @bitCast(pal.avg_luma), .little);
    std.mem.writeInt(u32, blob[28..32], @bitCast(pal.top_luma), .little);
    std.mem.writeInt(u32, blob[32..36], @bitCast(pal.p85_luma), .little);
    blob[36] = @as(u8, if (pal.is_light) 1 else 0) | 2;
    lockCacheWrite();
    defer unlockCacheWrite();
    _ = files.writeAtomic(p, &blob);
}

pub fn loadCachedPalette(gpa: std.mem.Allocator) ?palette.Palette {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const p = paletteCachePath(a) orelse return null;
    const bytes = files.read(a, p, 256) orelse return null;
    if (bytes.len != 37 or !std.mem.eql(u8, bytes[0..8], palette_magic)) return null;
    if ((bytes[36] & 2) == 0) return null;
    return .{
        .accent = @truncate(std.mem.readInt(u32, bytes[8..12], .little)),
        .accent_light = @truncate(std.mem.readInt(u32, bytes[12..16], .little)),
        .tint = @truncate(std.mem.readInt(u32, bytes[16..20], .little)),
        .tint_light = @truncate(std.mem.readInt(u32, bytes[20..24], .little)),
        .avg_luma = @bitCast(std.mem.readInt(u32, bytes[24..28], .little)),
        .top_luma = @bitCast(std.mem.readInt(u32, bytes[28..32], .little)),
        .p85_luma = @bitCast(std.mem.readInt(u32, bytes[32..36], .little)),
        .is_light = (bytes[36] & 1) != 0,
        .valid = true,
    };
}

fn decodeRaw(gpa: std.mem.Allocator, path: []const u8, w: u32, h: u32, bc7: bool) !Tiles {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&pbuf, "{s}", .{path}, 0) catch return error.Read;
    const bytes = files.read(arena.allocator(), z, 256 << 20) orelse return error.Read;
    const image = try images.decodeAtLeast(gpa, bytes, w, h);
    defer image.deinit(gpa);
    writeThumb(gpa, image, w, h);
    var tiles = if (bc7)
        try coverBc7(gpa, image, w, h, tile_side)
    else
        try cover(gpa, image, w, h, tile_side);
    errdefer tiles.deinit(gpa);
    if (bc7) saveCache(gpa, path, &tiles);
    memory.trimHeap();
    return tiles;
}

pub fn decodeFile(gpa: std.mem.Allocator, path: []const u8, width: u32, height: u32) !Tiles {
    if (loadCached(gpa, path, width, height)) |cached| {
        writeThumbFromBc7(gpa, &cached);
        memory.trimHeap();
        return cached;
    }
    return decodeRaw(gpa, path, width, height, true);
}

/// Fallback RGBA8 tile decoder when the GPU does not support BC7 textures.
pub fn decodeFileRgba(gpa: std.mem.Allocator, path: []const u8, width: u32, height: u32) !Tiles {
    return decodeRaw(gpa, path, width, height, false);
}

fn onReady(context: *anyopaque, _: u32) void {
    const j: *Job = @ptrCast(@alignCast(context));
    var count: u64 = 0;
    _ = linux.read(j.efd, std.mem.asBytes(&count).ptr, 8);
    if (j.thread) |t| t.join();
    j.thread = null;
    j.done(j.context);
}

test "cosmic-bg sources" {
    const text = "(\n    output: \"all\",\n    source: Path(\"/a/old \\\"x\\\".jpg\"),\n    rotation_frequency: 300,\n)";
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("/a/old \"x\".jpg", unescape(arena.allocator(), sourcePath(text).?));
    var buffer: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try replaceSource(&w, text, "/b/new.png");
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "rotation_frequency: 300") != null);
    try std.testing.expectEqualStrings("/b/new.png", sourcePath(w.buffered()).?);
    const color = sourceColor("(source: Color(Single((0.1, 0.5, 1.0))))").?;
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), color[1], 0.001);
    try std.testing.expect(sourceColor("(source: Path(\"/x\"))") == null);
    var cbuf: [256]u8 = undefined;
    var cw: std.Io.Writer = .fixed(&cbuf);
    try replaceSourceColor(&cw, text, 0xBD93F9);
    const parsed_col = sourceColor(cw.buffered()).?;
    try std.testing.expectEqual(@as(u24, 0xBD93F9), rgbFloatToHex(parsed_col));
    var pbuf: [256]u8 = undefined;
    var pw: std.Io.Writer = .fixed(&pbuf);
    try replaceSource(&pw, cw.buffered(), "/c/back.jpg");
    try std.testing.expectEqualStrings("/c/back.jpg", sourcePath(pw.buffered()).?);
}

test "cover tiles keep the center and the size" {
    const gpa = std.testing.allocator;
    // 4x2 source: left half red, right half blue.
    var pixels: [4 * 2 * 4]u8 = undefined;
    for (0..2) |y| for (0..4) |x| {
        const p = pixels[(y * 4 + x) * 4 ..][0..4];
        p.* = if (x < 2) .{ 255, 0, 0, 255 } else .{ 0, 0, 255, 255 };
    };
    const src: images.Image = .{ .width = 4, .height = 2, .pixels = &pixels };
    var t = try cover(gpa, src, 5, 6, 4);
    defer t.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 2), t.cols);
    try std.testing.expectEqual(@as(u32, 2), t.rows);
    try std.testing.expectEqual(@as(u32, 3), t.tile_w);
    try std.testing.expectEqual(@as(u32, 2), t.list[1].width);
    try std.testing.expectEqual(@as(u32, 3), t.list[3].height);
    // Growing: the left edge is red, the right edge blue.
    try std.testing.expectEqual(@as(u8, 255), t.list[0].pixels[0]);
    try std.testing.expectEqual(@as(u8, 255), t.list[1].pixels[(1) * 4 + 2]);
    var small = try cover(gpa, src, 2, 1, 1024);
    defer small.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), small.list.len);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 0, 255, 255 }, small.list[0].pixels);
}

test "encodeBc7 Mode-6 accuracy on solids and smooth gradients" {
    const gpa = std.testing.allocator;
    const solids = [_][4]u8{
        .{ 100, 140, 200, 254 },
        .{ 101, 141, 201, 255 },
        .{ 64, 127, 192, 255 },
        .{ 0, 128, 255, 255 },
        .{ 0, 127, 200, 128 },
    };
    for (solids, 0..) |col, si| {
        var rgba: [4 * 4 * 4]u8 = undefined;
        for (0..16) |i| rgba[i * 4 ..][0..4].* = col;
        const bc7 = try encodeBc7(gpa, &rgba, 4, 4);
        defer gpa.free(bc7);
        try std.testing.expectEqual(@as(usize, 16), bc7.len);
        try std.testing.expectEqual(@as(u8, 64), bc7[0] & 0x7f);
        const dec = decodeBc7Mode6Block(bc7[0..16]);
        for (dec) |px_out| {
            for (0..4) |ch| {
                const err = @abs(@as(i32, px_out[ch]) - @as(i32, col[ch]));
                if (si < 2) {
                    try std.testing.expectEqual(@as(u32, 0), err);
                } else {
                    try std.testing.expect(err <= 1);
                }
            }
        }
    }
    const w: u32 = 32;
    const h: u32 = 16;
    var grad: [w * h * 4]u8 = undefined;
    for (0..h) |y| for (0..w) |x| {
        const off = (y * w + x) * 4;
        grad[off + 0] = @intCast(20 + x * 7);
        grad[off + 1] = @intCast(240 - x * 6);
        grad[off + 2] = @intCast(40 + x * 5);
        grad[off + 3] = 255;
    };
    const bc7 = try encodeBc7(gpa, &grad, w, h);
    defer gpa.free(bc7);
    try std.testing.expectEqual(@as(usize, (w / 4) * (h / 4) * 16), bc7.len);
    for (0..h / 4) |by| for (0..w / 4) |bx| {
        const boff = (by * (w / 4) + bx) * 16;
        try std.testing.expectEqual(@as(u8, 64), bc7[boff] & 0x7f);
        const dec = decodeBc7Mode6Block(bc7[boff..][0..16]);
        for (0..4) |ty| for (0..4) |tx| {
            const sx = bx * 4 + tx;
            const sy = by * 4 + ty;
            const orig = grad[(sy * w + sx) * 4 ..][0..4];
            const got = dec[ty * 4 + tx];
            for (0..4) |ch| {
                const err = @abs(@as(i32, got[ch]) - @as(i32, orig[ch]));
                try std.testing.expect(err <= 4);
            }
        };
    };
    // Verify coverBc7 handles non-multiple-of-4 target sizes and marks bc7 = true.
    const src: images.Image = .{ .width = w, .height = h, .pixels = &grad };
    var tiles = try coverBc7(gpa, src, 10, 9, 8);
    defer tiles.deinit(gpa);
    try std.testing.expect(tiles.bc7);
    try std.testing.expectEqual(@as(u32, 8), tiles.tile_w);
    try std.testing.expectEqual(@as(u32, 8), tiles.tile_h);
    try std.testing.expectEqual(@as(usize, 4), tiles.list.len);
    try std.testing.expect(tiles.pal.valid);
    const bc7_pal = extractFromBc7(&tiles);
    try std.testing.expect(bc7_pal.valid);
}

test "palette helpers" {
    const gpa = std.testing.allocator;
    // Invalid / empty paths cleanly return an invalid default palette with zero leaks.
    try std.testing.expect(!extractFromPath(gpa, "").valid);
    try std.testing.expect(!extractFromPath(gpa, "/nonexistent/calico-shell-test-wall.png").valid);

    // Vivid cobalt image yields a valid blue-leaning palette from BC7 tiles too.
    var blue_px: [16 * 16 * 4]u8 = undefined;
    for (0..16 * 16) |i| {
        blue_px[i * 4 ..][0..4].* = .{ 24, 110, 232, 255 };
    }
    const src: images.Image = .{ .width = 16, .height = 16, .pixels = &blue_px };
    var tiles = try coverBc7(gpa, src, 16, 16, 16);
    defer tiles.deinit(gpa);
    try std.testing.expect(tiles.pal.valid);
    const extracted = extractFromBc7(&tiles);
    try std.testing.expect(extracted.valid);
    try std.testing.expect((extracted.accent & 0xFF) > ((extracted.accent >> 16) & 0xFF));
}

test "writePathConfig creates escaped RON from scratch and replaces Color" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rbuf: [64]u8 = undefined;
    const root = try std.fmt.bufPrintSentinel(&rbuf, "/tmp/calico-wall-{d}", .{linux.getpid()}, 0);
    const sub = files.joinZ(a, &.{ root, "v1" }).?;
    const file = files.joinZ(a, &.{ sub, "all" }).?;
    _ = linux.unlink(file.ptr);
    _ = linux.rmdir(sub.ptr);
    _ = linux.rmdir(root.ptr);
    defer {
        _ = linux.unlink(file.ptr);
        _ = linux.rmdir(sub.ptr);
        _ = linux.rmdir(root.ptr);
    }

    const escaped = "/wall/dir \"q\" \\ pic.png";
    try std.testing.expect(writePathConfig(a, file, escaped));
    const created = files.read(a, file, 64 << 10).?;
    try std.testing.expect(std.mem.indexOf(u8, created, "scaling_mode: Zoom") != null);
    const raw_path = sourcePath(created).?;
    try std.testing.expectEqualStrings(escaped, unescape(a, raw_path));

    const color_ron =
        "(\n    output: \"all\",\n    source: Color(Single((0.1000, 0.2000, 0.3000))),\n" ++
        "    rotation_frequency: 777,\n)\n";
    try std.testing.expect(files.writeAtomic(file, color_ron));
    try std.testing.expect(sourceColor(files.read(a, file, 64 << 10).?) != null);

    try std.testing.expect(writePathConfig(a, file, "/wall/next.jpg"));
    const updated = files.read(a, file, 64 << 10).?;
    try std.testing.expect(sourceColor(updated) == null);
    try std.testing.expectEqualStrings("/wall/next.jpg", unescape(a, sourcePath(updated).?));
    try std.testing.expect(std.mem.indexOf(u8, updated, "rotation_frequency: 777") != null);
}
