// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Procedural desktop folder & document icons and label pills shared by the
//! desktop surface, reusing squircle chrome from services/appicons.zig.
const std = @import("std");
const c = @import("c");
const linux = std.os.linux;
const zui = @import("zui");
const theme = @import("../theme.zig");
const files = @import("../core/files.zig");
const images = @import("../core/images.zig");
const proc = @import("../core/proc.zig");
const ui_mod = @import("../ui/ui.zig");
const appicons = @import("../services/appicons.zig");
const clipboard = @import("../services/clipboard.zig");

const wallpaper = @import("../services/wallpaper.zig");
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const Layer = struct {
    kind: enum { none, color, tiles } = .none,
    color: [3]f32 = .{ 0, 0, 0 },
    set: u8 = 0,
    serial: u16 = 0,
    width: u32 = 0,
    height: u32 = 0,
    cols: u32 = 0,
    rows: u32 = 0,
    tile_w: u32 = 0,
    tile_h: u32 = 0,

    pub fn count(l: Layer) usize {
        return if (l.kind == .tiles) l.cols * l.rows else 0;
    }
};

pub fn tileKey(buffer: *[32]u8, set: u8, i: usize) []const u8 {
    return std.fmt.bufPrint(buffer, "wall:{d}:{d}", .{ set, i }) catch "wall";
}

pub fn drawLayer(ui: *Ui, l: Layer) void {
    if (l.kind == .none) return;
    ui.push(ui_mod.tag("desk.wall", l.serial), .{});
    defer ui.pop();
    switch (l.kind) {
        .none => {},
        .color => ui.box(0, ui.bounds(), 0, .{ l.color[0], l.color[1], l.color[2], 1 }),
        .tiles => {
            const k = 1 / ui.scale;
            for (0..l.count()) |i| {
                var b: [32]u8 = undefined;
                const key = tileKey(&b, l.set, i);
                if (ui.canvas.pictureUse(key) == null) {
                    ui.retry = true;
                    continue;
                }
                const r = wallpaper.tileRect(
                    l.width, l.height, l.cols, l.rows, l.tile_w, l.tile_h, i,
                );
                const rect: Rect = .{
                    .x = @as(f32, @floatFromInt(r[0])) * k,
                    .y = @as(f32, @floatFromInt(r[1])) * k,
                    .w = @as(f32, @floatFromInt(r[2])) * k,
                    .h = @as(f32, @floatFromInt(r[3])) * k,
                };
                ui.scene.item(0, .{ .picture = .{ .key = key, .rect = rect, .fit = .fill } });
            }
        },
    }
}

pub const SizeMode = enum { large, medium, small };
pub const SortMode = enum { name, mtime, size };

pub const Grid = struct {
    x0: f32 = 12,
    y0: f32 = 40,
    cw: f32 = 96,
    ch: f32 = 104,
    icon: f32 = 64,
    font: f32 = 12,
    cols: u16 = 1,
    rows: u16 = 1,

    pub fn cell(g: Grid, col: u16, row: u16) Rect {
        return .{
            .x = g.x0 + @as(f32, @floatFromInt(col)) * g.cw,
            .y = g.y0 + @as(f32, @floatFromInt(row)) * g.ch,
            .w = g.cw,
            .h = g.ch,
        };
    }

    pub fn line(g: Grid) f32 {
        return @round(g.font * 1.35);
    }

    pub fn iconRect(g: Grid, cell_r: Rect) Rect {
        return .{
            .x = cell_r.x + (g.cw - g.icon) / 2, .y = cell_r.y + 4, .w = g.icon, .h = g.icon,
        };
    }

    pub fn labelRect(g: Grid, cell_r: Rect) Rect {
        return .{ .x = cell_r.x + 3, .y = cell_r.y + 8 + g.icon, .w = g.cw - 6, .h = 2 * g.line() };
    }

    pub fn itemRect(g: Grid, cell_r: Rect) Rect {
        const l = g.labelRect(cell_r);
        return .{
            .x = cell_r.x + 2, .y = cell_r.y + 1, .w = g.cw - 4, .h = l.y + l.h - cell_r.y + 1,
        };
    }

    pub fn cellAt(g: Grid, x: f32, y: f32) [2]u16 {
        const mc: f32 = @floatFromInt(g.cols - 1);
        const mr: f32 = @floatFromInt(g.rows - 1);
        const cx = std.math.clamp(@floor((x - g.x0) / g.cw), 0, mc);
        const cy = std.math.clamp(@floor((y - g.y0) / g.ch), 0, mr);
        return .{ @intFromFloat(cx), @intFromFloat(cy) };
    }
};

pub fn gridFor(width: f32, height: f32, mode: SizeMode) Grid {
    const k: f32 = switch (mode) { .large => 1.5, .medium => 1, .small => 0.75 };
    var g: Grid = .{
        .cw = 96 * k,
        .ch = 104 * k,
        .icon = 64 * k,
        .font = switch (mode) { .large => 13, .medium => 12, .small => 11 },
        .y0 = @as(f32, @floatFromInt(theme.bar_height)) + 10,
    };
    g.cols = @intFromFloat(std.math.clamp(@floor((width - 2 * g.x0) / g.cw), 1, 200));
    g.rows = @intFromFloat(std.math.clamp(@floor((height - g.y0 - 96) / g.ch), 1, 200));
    return g;
}

pub const FileBadge = struct {
    label: []const u8,
    accent: u24,
    neon_core: u24,
};

fn extIn(name: []const u8, list: []const u8) bool {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return false;
    const ext = name[dot + 1 ..];
    if (ext.len == 0) return false;
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |e| if (std.ascii.eqlIgnoreCase(ext, e)) return true;
    return false;
}

pub fn fileTypeBadge(filename: []const u8) FileBadge {
    const R = struct { e: []const u8, l: []const u8, a: u24, n: u24 };
    const rules = [_]R{
        .{ .e = "txt log ini cfg conf", .l = "TXT", .a = 0x3B82F6, .n = 0xBFDBFE },
        .{ .e = "md markdown rst org", .l = "MD", .a = 0x7C5CE6, .n = 0xDDD6FE },
        .{ .e = "png jpg jpeg webp gif svg bmp avif", .l = "IMG", .a = 0x10B981, .n = 0xA7F3D0 },
        .{ .e = "mp4 mkv webm mov avi flv", .l = "MP4", .a = 0xE64872, .n = 0xFBCFE8 },
        .{ .e = "mp3 flac wav ogg opus m4a", .l = "AUD", .a = 0xC04CE6, .n = 0xF5D0FE },
        .{ .e = "pdf", .l = "PDF", .a = 0xDF3B42, .n = 0xFECACA },
        .{ .e = "zip tar gz xz 7z rar zst bz2", .l = "ZIP", .a = 0xE58E1A, .n = 0xFDE68A },
        .{ .e = "zig", .l = "ZIG", .a = 0xE59A20, .n = 0xFEF08A },
        .{ .e = "rs", .l = "RS", .a = 0xE06338, .n = 0xFED7AA },
        .{ .e = "py", .l = "PY", .a = 0x2B9AD8, .n = 0xBAE6FD },
        .{ .e = "ts tsx", .l = "TS", .a = 0x3178C6, .n = 0xBFDBFE },
        .{ .e = "js jsx", .l = "JS", .a = 0xD9A520, .n = 0xFEF08A },
        .{ .e = "sh bash zsh", .l = "SH", .a = 0x22A86B, .n = 0xBBF7D0 },
        .{ .e = "c h cpp hpp go lua json toml yaml", .l = "CODE", .a = 0x0EA5C6, .n = 0xA5F3FC },
        .{ .e = "yml nix html css xml", .l = "CODE", .a = 0x0EA5C6, .n = 0xA5F3FC },
    };
    for (rules) |r| {
        if (extIn(filename, r.e)) return .{ .label = r.l, .accent = r.a, .neon_core = r.n };
    }
    return .{ .label = "FILE", .accent = 0x64748B, .neon_core = 0xE2E8F0 };
}

pub fn wrapLine(
    ui: *Ui,
    text: []const u8,
    w: f32,
    size: f32,
    split: *usize,
    line2: *[120]u8,
    line2_len: *usize,
) void {
    line2_len.* = 0;
    split.* = text.len;
    if (ui.textWidth(text, size, .medium) <= w) return;
    var end: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        const n = @min(text.len - i, std.unicode.utf8ByteSequenceLength(text[i]) catch 1);
        if (ui.textWidth(text[0 .. i + n], size, .medium) > w) break;
        i += n;
        end = i;
    }
    if (end == 0) end = @min(text.len, std.unicode.utf8ByteSequenceLength(text[0]) catch 1);
    split.* = end;
    const rest = ui.fit(text[end..], w, size, .medium);
    line2_len.* = @min(rest.len, line2.len);
    var lw = std.Io.Writer.fixed(line2);
    lw.writeAll(rest[0..line2_len.*]) catch {};
}

pub fn drawLabel(ui: *Ui, r: Rect, value: []const u8, size: f32) void {
    if (value.len > 0) {
        const tw = @min(r.w, ui.textWidth(value, size, .medium) + 10);
        const pill: Rect = .{ .x = r.x + (r.w - tw) / 2, .y = r.y, .w = tw, .h = r.h };
        const bg = if (theme.is_light) theme.rgb(0xF8FAFC, 0.80) else theme.rgb(0x0B0D12, 0.56);
        ui.box(0, pill, 5, bg);
    }
    const shadow = if (theme.is_light) theme.rgb(0xFFFFFF, 0.45) else theme.rgb(0, 0.72);
    const sh_r: Rect = .{ .x = r.x, .y = r.y + 1, .w = r.w, .h = r.h };
    ui.label(sh_r, value, size, shadow, .medium, .center);
    ui.label(r, value, size, theme.text_primary, .medium, .center);
}

fn folderWireframe(fx: f32, fy: f32, fw: f32, fh: f32, tab_ratio: f32, slope: f32) [8]zui.Command {
    const tab_w = fw * tab_ratio;
    const tab_h = fh * 0.19;
    return .{
        .{ .move = .{ fx, fy + tab_h } },
        .{ .line = .{ fx, fy } },
        .{ .line = .{ fx + tab_w, fy } },
        .{ .line = .{ fx + tab_w + tab_h * slope, fy + tab_h } },
        .{ .line = .{ fx + fw, fy + tab_h } },
        .{ .line = .{ fx + fw, fy + fh } },
        .{ .line = .{ fx, fy + fh } },
        .close,
    };
}

fn docWireframe(fx: f32, fy: f32, fw: f32, fh: f32) [9]zui.Command {
    const fold = fw * 0.34;
    return .{
        .{ .move = .{ fx, fy } },
        .{ .line = .{ fx + fw - fold, fy } },
        .{ .line = .{ fx + fw, fy + fold } },
        .{ .line = .{ fx + fw, fy + fh } },
        .{ .line = .{ fx, fy + fh } },
        .close,
        .{ .move = .{ fx + fw - fold, fy } },
        .{ .line = .{ fx + fw - fold, fy + fold } },
        .{ .line = .{ fx + fw, fy + fold } },
    };
}

fn arcCmd(cx: f32, cy: f32, r: f32, from: f32, to: f32) zui.Command {
    return .{ .arc = .{
        .center = .{ cx, cy }, .radius = r, .from = from, .to = to, .clockwise = true,
    } };
}

fn gradPath(
    ui: *Ui, cmds: []const zui.Command, deg: f32, stops: []const zui.Stop, sw: f32, sc: zui.Color,
) void {
    ui.scene.item(0, .{ .path = .{
        .commands = cmds,
        .fill = .{ .gradient = .{ .linear = .{ .angle_degrees = deg, .stops = stops } } },
        .stroke = if (sw > 0) .{ .width = sw, .color = sc } else null,
    } });
}

fn gradBox(ui: *Ui, r: Rect, rad: [4]f32, stops: []const zui.Stop, ew: f32, ec: zui.Color) void {
    ui.scene.item(0, .{ .box = .{
        .rect = r,
        .radii = rad,
        .fill = .{ .gradient = .{ .linear = .{ .angle_degrees = 180, .stops = stops } } },
        .edge = if (ew > 0) .{ .color = ec, .width = ew } else null,
    } });
}

fn strokePath(ui: *Ui, cmds: []const zui.Command, w: f32, col: zui.Color) void {
    ui.scene.item(0, .{ .path = .{
        .commands = cmds,
        .stroke = .{ .width = w, .color = col, .join = .round, .cap = .round },
    } });
}

/// Multi-layer procedural Folder icon.
pub fn drawFolderIcon(ui: *Ui, r: Rect) void {
    const s = @min(r.w, r.h);
    ui.push(0, .{ .transform = .{ 1, 0, 0, 1, r.x + (r.w - s) / 2.0, r.y + (r.h - s) / 2.0 } });
    defer ui.pop();
    const x: f32 = 0;
    const y: f32 = 0;

    const is_aero = true;
    const pi = std.math.pi;
    const sh_r: Rect = .{ .x = x + s * 0.07, .y = y + s * 0.25, .w = s * 0.86, .h = s * 0.64 };
    ui.shadow(sh_r, s * 0.11, theme.rgb(0, 0.34), s * 0.14, s * 0.055);
    const bx = x + s * 0.08;
    const by = y + s * 0.13;
    const bw = s * 0.84;
    const bh = s * 0.74;
    const tr = s * 0.065;
    const br = s * 0.095;
    const tab_end = bx + bw * 0.36;
    const slope_end = bx + bw * 0.49;
    const shelf_y = by + s * 0.095;
    const back_cmds = [_]zui.Command{
        .{ .move = .{ bx + tr, by } }, .{ .line = .{ tab_end, by } },
        .{ .cubic = .{
            .{ tab_end + s * 0.045, by },
            .{ slope_end - s * 0.045, shelf_y },
            .{ slope_end, shelf_y },
        } },
        .{ .line = .{ bx + bw - tr, shelf_y } },
        arcCmd(bx + bw - tr, shelf_y + tr, tr, -pi / 2.0, 0),
        .{ .line = .{ bx + bw, by + bh - br } },
        arcCmd(bx + bw - br, by + bh - br, br, 0, pi / 2.0),
        .{ .line = .{ bx + br, by + bh } }, arcCmd(bx + br, by + bh - br, br, pi / 2.0, pi),
        .{ .line = .{ bx, by + tr } }, arcCmd(bx + tr, by + tr, tr, pi, pi * 1.5), .close,
    };
    const back_st: [3]zui.Stop = if (is_aero) .{
        .{ .color = theme.rgb(0xF8CE52, 0.98), .position = 0 },
        .{ .color = theme.rgb(0xD9841A, 0.98), .position = 0.55 },
        .{ .color = theme.rgb(0x9E4D08, 0.98), .position = 1 },
    } else .{
        .{ .color = theme.rgb(0x5EB2FA, 0.98), .position = 0 },
        .{ .color = theme.rgb(0x2B78DA, 0.98), .position = 0.55 },
        .{ .color = theme.rgb(0x164694, 0.98), .position = 1 },
    };
    gradPath(ui, &back_cmds, 180, &back_st, 1, theme.rgb(0, 0.18));
    const gr: Rect = .{
        .x = bx + tr * 0.7, .y = by + 1,
        .w = (tab_end - bx) - tr * 0.6, .h = @max(1, s * 0.018),
    };
    ui.box(0, gr, 1, theme.rgb(0xFFFFFF, 0.45));
    const rs: Rect = .{ .x = x + s * 0.17, .y = y + s * 0.255, .w = s * 0.66, .h = s * 0.26 };
    ui.boxEdge(0, rs, s * 0.04, theme.rgb(0xE2E8F0, 0.92), theme.rgb(0, 0.08));
    const fr: Rect = .{ .x = x + s * 0.135, .y = y + s * 0.285, .w = s * 0.73, .h = s * 0.28 };
    gradBox(ui, fr, @splat(s * 0.045), &.{
        .{ .color = theme.rgb(0xFFFFFF, 0.99), .position = 0 },
        .{ .color = theme.rgb(0xE8EEF7, 0.96), .position = 1 },
    }, 1, theme.rgb(0, 0.10));
    const lh = @max(1.2, s * 0.022);
    const l1_col = theme.rgb(if (is_aero) 0xD9841A else 0x2B78DA, 0.30);
    const lr1: Rect = .{ .x = fr.x + s * 0.06, .y = fr.y + s * 0.045, .w = fr.w * 0.44, .h = lh };
    const lr2: Rect = .{ .x = fr.x + s * 0.06, .y = fr.y + s * 0.088, .w = fr.w * 0.66, .h = lh };
    ui.box(0, lr1, lh * 0.5, l1_col);
    ui.box(0, lr2, lh * 0.5, theme.rgb(0x64748B, 0.22));
    const pk: Rect = .{ .x = x + s * 0.055, .y = y + s * 0.365, .w = s * 0.89, .h = s * 0.515 };
    const p_rad: [4]f32 = .{ s * 0.075, s * 0.075, s * 0.115, s * 0.115 };
    const ls_r: Rect = .{
        .x = pk.x + s * 0.03, .y = pk.y - s * 0.035, .w = pk.w - s * 0.06, .h = s * 0.04,
    };
    ui.gradient(ls_r, 2, 180, &.{
        .{ .color = theme.rgb(0, 0), .position = 0 },
        .{ .color = theme.rgb(0, 0.24), .position = 1 },
    });
    const pk_st: [3]zui.Stop = if (is_aero) .{
        .{ .color = theme.rgb(0xFFE98E, 0.87), .position = 0 },
        .{ .color = theme.rgb(0xF5AE31, 0.91), .position = 0.46 },
        .{ .color = theme.rgb(0xC96E0D, 0.96), .position = 1 },
    } else .{
        .{ .color = theme.rgb(0x88CCFF, 0.85), .position = 0 },
        .{ .color = theme.rgb(0x3D8EF2, 0.90), .position = 0.48 },
        .{ .color = theme.rgb(0x1E5BC2, 0.96), .position = 1 },
    };
    gradBox(ui, pk, p_rad, &pk_st, 1, theme.rgb(0, 0.22));
    var in_rad: [4]f32 = undefined;
    for (0..4) |k| in_rad[k] = @max(0, p_rad[k] - 1);
    const gc = theme.rgb(if (is_aero) 0xFFF3B8 else 0xA8DCFF, if (is_aero) 0.44 else 0.34);
    ui.scene.item(0, .{ .box = .{
        .rect = ui_mod.inset(pk, 1),
        .radii = in_rad,
        .fill = .{ .gradient = .{ .radial = .{
            .center = .{ 0.5, 0.95 }, .radius = .{ 0.66, 0.52 },
            .stops = &.{
                .{ .color = gc, .position = 0 },
                .{ .color = theme.rgb(0xFFFFFF, 0), .position = 1 },
            },
        } } },
    } });
    const pk_k = s * 0.07;
    const pk_r = @max(@as(f32, 0.5), pk_k - 1);
    const glare_cmds = [_]zui.Command{
        .{ .move = .{ pk.x + 1, pk.y + pk_k } },
        arcCmd(pk.x + pk_k, pk.y + pk_k, pk_r, pi, pi * 1.5),
        .{ .line = .{ pk.x + pk.w - pk_k, pk.y + 1 } },
        arcCmd(pk.x + pk.w - pk_k, pk.y + pk_k, pk_r, -pi / 2.0, 0),
        .{ .line = .{ pk.x + pk.w - 1, pk.y + pk.h * 0.36 } },
        .{ .cubic = .{
            .{ pk.x + pk.w * 0.65, pk.y + pk.h * 0.54 },
            .{ pk.x + pk.w * 0.32, pk.y + pk.h * 0.46 },
            .{ pk.x + 1, pk.y + pk.h * 0.44 },
        } },
        .close,
    };
    gradPath(ui, &glare_cmds, 180, &.{
        .{ .color = theme.rgb(0xFFFFFF, if (is_aero) 0.38 else 0.28), .position = 0 },
        .{ .color = theme.rgb(0xFFFFFF, 0.02), .position = 1 },
    }, 0, theme.clear);
    const cy = pk.y + pk.h * 0.78;
    const cx = pk.x + s * 0.08;
    const cw = pk.w - s * 0.16;
    ui.box(0, .{ .x = cx, .y = cy, .w = cw, .h = 1 }, 0, theme.rgb(0, 0.14));
    ui.box(0, .{ .x = cx, .y = cy + 1, .w = cw, .h = 1 }, 0, theme.rgb(0xFFFFFF, 0.18));
    const top_r: Rect = .{
        .x = pk.x + s * 0.055, .y = pk.y + 1, .w = pk.w - s * 0.11, .h = @max(1, s * 0.02),
    };
    ui.box(0, top_r, 1, theme.rgb(0xFFFFFF, 0.78));
}

/// Procedural document icon with folded top-right dog-ear and type pill.
pub fn drawFileIcon(ui: *Ui, r: Rect, filename: []const u8) void {
    const s = @min(r.w, r.h);
    ui.push(0, .{ .transform = .{ 1, 0, 0, 1, r.x + (r.w - s) / 2.0, r.y + (r.h - s) / 2.0 } });
    defer ui.pop();
    const x: f32 = 0;
    const y: f32 = 0;
    const badge = fileTypeBadge(filename);

    const is_aero = true;
    const pi = std.math.pi;
    const pw = s * 0.72;
    const ph = s * 0.86;
    const px = x + (s - pw) / 2.0;
    const py = y + (s - ph) / 2.0;
    const fold = pw * 0.30;
    const cr = s * 0.075;
    const sh_r: Rect = .{ .x = px, .y = py + s * 0.02, .w = pw, .h = ph - s * 0.02 };
    ui.shadow(sh_r, cr, theme.rgb(0, 0.30), s * 0.14, s * 0.05);
    const page_cmds = [_]zui.Command{
        .{ .move = .{ px + cr, py } }, .{ .line = .{ px + pw - fold, py } },
        .{ .line = .{ px + pw, py + fold } }, .{ .line = .{ px + pw, py + ph - cr } },
        arcCmd(px + pw - cr, py + ph - cr, cr, 0, pi / 2.0), .{ .line = .{ px + cr, py + ph } },
        arcCmd(px + cr, py + ph - cr, cr, pi / 2.0, pi), .{ .line = .{ px, py + cr } },
        arcCmd(px + cr, py + cr, cr, pi, pi * 1.5), .close,
    };
    const aero_pg = [_]zui.Stop{
        .{ .color = theme.rgb(0xFFFFFF, 0.99), .position = 0 },
        .{ .color = theme.rgb(0xEDF3FC, 0.97), .position = 0.55 },
        .{ .color = theme.rgb(0xD8E3F4, 0.96), .position = 1 },
    };
    const sys_pg = [_]zui.Stop{
        .{ .color = theme.rgb(0xFDFDFE, 0.99), .position = 0 },
        .{ .color = theme.rgb(0xEEF1F7, 0.97), .position = 1 },
    };
    gradPath(ui, &page_cmds, 180, if (is_aero) &aero_pg else &sys_pg, 1, theme.rgb(0x0F172A, 0.18));
    if (is_aero) {
        const cr_i = @max(@as(f32, 0.5), cr - 1);
        const gloss = [_]zui.Command{
            .{ .move = .{ px + cr, py + 1 } }, .{ .line = .{ px + pw - fold - 1, py + 1 } },
            .{ .line = .{ px + pw - 1, py + fold + 1 } },
            .{ .line = .{ px + pw - 1, py + ph * 0.34 } },
            .{ .cubic = .{
                .{ px + pw * 0.62, py + ph * 0.44 },
                .{ px + pw * 0.30, py + ph * 0.38 },
                .{ px + 1, py + ph * 0.36 },
            } },
            .{ .line = .{ px + 1, py + cr } }, arcCmd(px + cr, py + cr, cr_i, pi, pi * 1.5), .close,
        };
        gradPath(ui, &gloss, 180, &.{
            .{ .color = theme.rgb(0xFFFFFF, 0.65), .position = 0 },
            .{ .color = theme.rgb(0xFFFFFF, 0), .position = 1 },
        }, 0, theme.clear);
    }
    const fold_sh = [_]zui.Command{
        .{ .move = .{ px + pw - fold, py + fold } }, .{ .line = .{ px + pw, py + fold } },
        .{ .line = .{ px + pw, py + fold + fold * 0.42 } },
        .{ .line = .{ px + pw - fold * 0.85, py + fold + fold * 0.22 } }, .close,
    };
    gradPath(ui, &fold_sh, 180, &.{
        .{ .color = theme.rgb(0x0F172A, 0.16), .position = 0 },
        .{ .color = theme.rgb(0x0F172A, 0), .position = 1 },
    }, 0, theme.clear);
    const flap_r = @max(1.5, fold * 0.18);
    const flap_cmds = [_]zui.Command{
        .{ .move = .{ px + pw - fold, py } }, .{ .line = .{ px + pw, py + fold } },
        .{ .line = .{ px + pw - fold + flap_r, py + fold } },
        arcCmd(px + pw - fold + flap_r, py + fold - flap_r, flap_r, pi / 2.0, pi), .close,
    };
    gradPath(ui, &flap_cmds, 135, &.{
        .{ .color = theme.rgb(0xCBD5E6, 0.96), .position = 0 },
        .{ .color = theme.rgb(0xF1F5FB, 0.98), .position = 1 },
    }, 0.8, theme.rgb(0x0F172A, 0.14));
    const lh = @max(1.5, s * 0.032);
    const lines = [_]struct { yf: f32, wf: f32, hf: f32, col: zui.Color }{
        .{ .yf = 0.24, .wf = 0.52, .hf = 1.15, .col = theme.rgb(badge.accent, 0.42) },
        .{ .yf = 0.35, .wf = 0.96, .hf = 1.0, .col = theme.rgb(0x475569, 0.28) },
        .{ .yf = 0.45, .wf = 0.84, .hf = 1.0, .col = theme.rgb(0x475569, 0.24) },
        .{ .yf = 0.55, .wf = 0.64, .hf = 1.0, .col = theme.rgb(0x475569, 0.20) },
    };
    for (lines) |ln| {
        const lr: Rect = .{
            .x = px + pw * 0.14, .y = py + ph * ln.yf, .w = pw * 0.72 * ln.wf, .h = lh * ln.hf,
        };
        ui.box(0, lr, lh * 0.5 * ln.hf, ln.col);
    }
    const pill_w = pw * 0.88;
    const pill_h = ph * 0.26;
    const px_p = px + (pw - pill_w) / 2;
    const pill: Rect = .{ .x = px_p, .y = py + ph * 0.655, .w = pill_w, .h = pill_h };
    const pill_r = pill_h * 0.36;
    ui.shadow(pill, pill_r, theme.rgb(badge.accent, 0.34), s * 0.08, s * 0.025);
    gradBox(ui, pill, @splat(pill_r), &.{
        .{ .color = theme.rgb(badge.accent, 0.98), .position = 0 },
        .{ .color = theme.rgb(theme.mixHex(badge.accent, 0, 0.24), 0.98), .position = 1 },
    }, 0.8, theme.rgb(0xFFFFFF, 0.28));
    const fsz = @max(7.5, pill.h * 0.60);
    const p_sh: Rect = .{ .x = pill.x, .y = pill.y + 0.5, .w = pill.w, .h = pill.h };
    ui.label(p_sh, badge.label, fsz, theme.rgb(0, 0.26), .bold, .center);
    ui.label(pill, badge.label, fsz, theme.rgb(0xFFFFFF, 0.98), .bold, .center);
}

// --- user-manageable custom desktop icon sets -------------------------------

pub var set_gen: u32 = 1;
var last_set_decode_ns: u64 = 0;

pub fn bumpSetGen() void {
    set_gen +%= 1;
}

pub const SetList = struct {
    names: [16][48]u8 = @splat(@splat(0)),
    lens: [16]u8 = @splat(0),
    n: usize = 0,

    pub fn nameAt(l: *const SetList, i: usize) []const u8 {
        return l.names[i][0..l.lens[i]];
    }
};

fn iconSetsBase(b: *[512]u8, override: ?[]const u8) ?[]const u8 {
    return override orelse files.configSubdir(b, "calico-shell/icon-sets");
}

pub fn listIconSets(base_override: ?[]const u8) SetList {
    var out: SetList = .{};
    var b: [512]u8 = undefined;
    var bz: [520]u8 = undefined;
    const base = iconSetsBase(&b, base_override) orelse return out;
    const dz = std.fmt.bufPrintSentinel(&bz, "{s}", .{base}, 0) catch return out;
    const dir = c.opendir(dz.ptr) orelse return out;
    defer _ = c.closedir(dir);
    while (c.readdir(dir)) |ent| {
        if (out.n >= out.names.len) break;
        const nm = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
        if (!files.validSlug(nm)) continue;
        const s = std.fmt.bufPrint(&out.names[out.n], "{s}", .{nm}) catch continue;
        out.lens[out.n] = @intCast(s.len);
        out.n += 1;
    }
    return out;
}

const tmpl_folder =
    "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\" viewBox=\"0 0 64 64\">" ++
    "<rect x=\"6\" y=\"14\" width=\"52\" height=\"40\" rx=\"10\" fill=\"#FFBE55\"/>" ++
    "<rect x=\"6\" y=\"10\" width=\"24\" height=\"12\" rx=\"5\" fill=\"#FFD584\"/>" ++
    "<circle cx=\"24\" cy=\"36\" r=\"3\" fill=\"#4A2C1A\"/>" ++
    "<circle cx=\"40\" cy=\"36\" r=\"3\" fill=\"#4A2C1A\"/>" ++
    "<path d=\"M28 42 Q32 46 36 42\" stroke=\"#4A2C1A\"" ++
    " stroke-width=\"2.5\" fill=\"none\"/></svg>\n";
const tmpl_file =
    "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\" viewBox=\"0 0 64 64\">" ++
    "<rect x=\"12\" y=\"6\" width=\"40\" height=\"52\" rx=\"9\" fill=\"#EEF4FF\"" ++
    " stroke=\"#7AA8FF\" stroke-width=\"2\"/>" ++
    "<rect x=\"20\" y=\"20\" width=\"24\" height=\"4\" rx=\"2\" fill=\"#7AA8FF\"/>" ++
    "<rect x=\"20\" y=\"30\" width=\"18\" height=\"4\" rx=\"2\" fill=\"#A5C4FF\"/></svg>\n";
const tmpl_code =
    "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\" viewBox=\"0 0 64 64\">" ++
    "<rect x=\"10\" y=\"8\" width=\"44\" height=\"48\" rx=\"10\" fill=\"#232946\"/>" ++
    "<path d=\"M24 24 L17 32 L24 40 M40 24 L47 32 L40 40\" stroke=\"#7DF9FF\"" ++
    " stroke-width=\"3\" fill=\"none\"/></svg>\n";
const tmpl_image =
    "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\" viewBox=\"0 0 64 64\">" ++
    "<rect x=\"8\" y=\"10\" width=\"48\" height=\"44\" rx=\"10\" fill=\"#A8E6CF\"/>" ++
    "<circle cx=\"22\" cy=\"24\" r=\"5\" fill=\"#FFF3A1\"/>" ++
    "<path d=\"M12 46 L26 30 L38 42 L45 35 L52 46 Z\" fill=\"#3AAFA9\"/></svg>\n";

pub fn addIconSet(base_override: ?[]const u8, name: []const u8, src_dir: ?[]const u8) bool {
    if (!files.validSlug(name)) return false;
    var b: [512]u8 = undefined;
    const base = iconSetsBase(&b, base_override) orelse return false;
    var db: [520]u8 = undefined;
    const target = std.fmt.bufPrintSentinel(&db, "{s}/{s}", .{ base, name }, 0) catch return false;
    if (!files.makePath(base)) return false;
    if (src_dir) |src| {
        const st = std.mem.trim(u8, src, " \t\r\n");
        if (st.len > 0) {
            var sb: [520]u8 = undefined;
            const sz = std.fmt.bufPrintSentinel(&sb, "{s}", .{st}, 0) catch return false;
            if (!files.exists(sz)) return false;
            _ = linux.unlink(target.ptr);
            const ok = linux.errno(linux.symlink(sz.ptr, target.ptr)) == .SUCCESS;
            if (ok) bumpSetGen();
            return ok;
        }
    }
    if (!files.makePath(target)) return false;
    const items = [_]struct { f: []const u8, d: []const u8 }{
        .{ .f = "folder.svg", .d = tmpl_folder },
        .{ .f = "file.svg", .d = tmpl_file },
        .{ .f = "code.svg", .d = tmpl_code },
        .{ .f = "image.svg", .d = tmpl_image },
    };
    for (items) |it| {
        var fb: [560]u8 = undefined;
        const fp = std.fmt.bufPrintSentinel(&fb, "{s}/{s}", .{ target, it.f }, 0) catch continue;
        if (!files.exists(fp)) _ = files.writeAtomic(fp, it.d);
    }
    bumpSetGen();
    return true;
}

pub fn removeIconSet(base_override: ?[]const u8, name: []const u8) bool {
    if (!files.validSlug(name)) return false;
    var b: [512]u8 = undefined;
    const base = iconSetsBase(&b, base_override) orelse return false;
    var db: [520]u8 = undefined;
    const target = std.fmt.bufPrintSentinel(&db, "{s}/{s}", .{ base, name }, 0) catch return false;
    const ok = linux.errno(linux.unlink(target.ptr)) == .SUCCESS or clipboard.removeTree(target);
    if (ok) bumpSetGen();
    return ok;
}

fn kindSlug(is_dir: bool, filename: []const u8) []const u8 {
    if (is_dir) return "folder";
    const lbl = fileTypeBadge(filename).label;
    if (std.mem.eql(u8, lbl, "IMG")) return "image";
    if (std.mem.eql(u8, lbl, "MP4")) return "video";
    if (std.mem.eql(u8, lbl, "AUD")) return "audio";
    if (std.mem.eql(u8, lbl, "PDF")) return "pdf";
    if (std.mem.eql(u8, lbl, "ZIP")) return "archive";
    if (std.mem.eql(u8, lbl, "TXT") or std.mem.eql(u8, lbl, "MD")) return "doc";
    if (!std.mem.eql(u8, lbl, "FILE")) return "code";
    return "file";
}

pub fn drawCustomSetIcon(
    gpa: std.mem.Allocator,
    ui: *Ui,
    set_name: []const u8,
    is_dir: bool,
    filename: []const u8,
    r: Rect,
) bool {
    if (!files.validSlug(set_name)) return false;
    const slug = kindSlug(is_dir, filename);
    var kbuf: [96]u8 = undefined;
    const key = std.fmt.bufPrint(
        &kbuf,
        "dset:{d}:{s}:{s}",
        .{ set_gen, set_name, slug },
    ) catch return false;
    if (ui.canvas.pictureUse(key) != null) {
        const rad = if (theme.shape == .rect) @as(f32, 0) else r.w * 0.14;
        ui.picture(key, r, rad, 1);
        return true;
    }
    if (ui.now_ns != 0 and last_set_decode_ns == ui.now_ns) {
        ui.retry = true;
        return false;
    }
    var db: [512]u8 = undefined;
    const base = files.configSubdir(&db, "calico-shell/icon-sets") orelse return false;
    const slugs = [_][]const u8{ slug, if (is_dir) "folder" else "file" };
    const exts = [_][]const u8{ "svg", "png" };
    var pbuf: [600]u8 = undefined;
    var found: ?[:0]const u8 = null;
    outer: for (slugs) |sl| for (exts) |ex| {
        const p = std.fmt.bufPrintSentinel(
            &pbuf,
            "{s}/{s}/{s}.{s}",
            .{ base, set_name, sl, ex },
            0,
        ) catch continue;
        if (files.exists(p)) {
            found = p;
            break :outer;
        }
    };
    const path = found orelse return false;
    last_set_decode_ns = ui.now_ns;
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    const bytes = files.read(tmp.allocator(), path, 4 << 20) orelse return false;
    const px: u32 = @max(32, @min(256, @as(u32, @intFromFloat(@ceil(r.w * ui.scale)))));
    const img = images.decode(gpa, bytes, px) catch return false;
    defer img.deinit(gpa);
    ui.canvas.atlas.picture(key, .{
        .format = .rgba8,
        .width = img.width,
        .height = img.height,
        .bytes = img.pixels,
    }) catch return false;
    if (ui.canvas.pictureUse(key) != null) {
        const rad = if (theme.shape == .rect) @as(f32, 0) else r.w * 0.14;
        ui.picture(key, r, rad, 1);
        return true;
    }
    ui.retry = true;
    return false;
}

test "custom icon sets add, list, decode svg templates, and remove cleanly" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const base = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    try std.testing.expect(!files.validSlug("../evil"));
    try std.testing.expect(files.validSlug("pastel-kitty"));
    try std.testing.expect(addIconSet(base, "pastel-kitty", null));
    const listed = listIconSets(base);
    try std.testing.expectEqual(@as(usize, 1), listed.n);
    try std.testing.expectEqualStrings("pastel-kitty", listed.nameAt(0));
    const img = try images.decode(std.testing.allocator, tmpl_folder, 48);
    defer img.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 48), img.width);
    try std.testing.expect(removeIconSet(base, "pastel-kitty"));
    try std.testing.expectEqual(@as(usize, 0), listIconSets(base).n);
}

test "procedural file type badges classify common extensions" {
    try std.testing.expectEqualStrings("TXT", fileTypeBadge("notes.txt").label);
    try std.testing.expectEqualStrings("MD", fileTypeBadge("README.MD").label);
    try std.testing.expectEqualStrings("IMG", fileTypeBadge("wallpaper.webp").label);
    try std.testing.expectEqualStrings("MP4", fileTypeBadge("loop.mp4").label);
    try std.testing.expectEqualStrings("PDF", fileTypeBadge("spec.pdf").label);
    try std.testing.expectEqualStrings("ZIP", fileTypeBadge("archive.tar.gz").label);
    try std.testing.expectEqualStrings("ZIG", fileTypeBadge("desktop.zig").label);
    try std.testing.expectEqualStrings("CODE", fileTypeBadge("shell.toml").label);
    try std.testing.expectEqualStrings("FILE", fileTypeBadge("unknown").label);
}

test "grid metrics and cells" {
    const g = gridFor(1920, 1080, .medium);
    try std.testing.expectEqual(@as(u16, 19), g.cols);
    try std.testing.expectEqual(@as(u16, 9), g.rows);
    try std.testing.expectEqual([2]u16{ 0, 0 }, g.cellAt(0, 0));
    try std.testing.expectEqual([2]u16{ 1, 2 }, g.cellAt(g.x0 + 96 + 10, g.y0 + 2 * 104 + 3));
    try std.testing.expectEqual([2]u16{ 18, 8 }, g.cellAt(5000, 5000));
    const large = gridFor(1920, 1080, .large);
    try std.testing.expect(large.icon == 96 and large.cols < g.cols);
}
