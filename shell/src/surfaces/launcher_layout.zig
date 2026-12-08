// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The placement of the launcher cells (grid and list) and the arrow-key neighbor.
//! It was moved out of launcher.zig to keep that file under the line limit.
const ui_mod = @import("../ui/ui.zig");
const launcher = @import("launcher.zig");
const Rect = ui_mod.Rect;
const cell_w = launcher.cell_w;
const cell_h = launcher.cell_h;
const head_h = launcher.head_h;
const freq_h = launcher.freq_h;
const row_h = launcher.row_h;
const section_gap = launcher.section_gap;

pub const Placement = struct {
    content_h: f32 = 0,
    cols: usize = 1,
    headers: [2]f32 = .{ -1, -1 },
};

/// Place grid cells. The frequent section (when present) uses one row of
/// compact tiles. Columns stretch to fill the width, so the left and right
/// margins are equal.
pub fn placeGrid(rects: []Rect, n_frequent: usize, width: f32) Placement {
    const cols: usize = @max(1, @as(usize, @intFromFloat(@floor(width / cell_w))));
    const cw = width / @as(f32, @floatFromInt(cols));
    var p: Placement = .{ .cols = cols };
    var y: f32 = 0;
    const sections = [2][2]usize{ .{ 0, n_frequent }, .{ n_frequent, rects.len } };
    for (sections, 0..) |sec, k| {
        if (sec[1] <= sec[0]) continue;
        if (n_frequent > 0) {
            p.headers[k] = y;
            y += head_h;
        }
        const h = if (k == 0) freq_h else cell_h;
        for (sec[0]..sec[1]) |j| {
            const col = (j - sec[0]) % cols;
            const row = (j - sec[0]) / cols;
            rects[j] = .{
                .x = @as(f32, @floatFromInt(col)) * cw,
                .y = y + @as(f32, @floatFromInt(row)) * h,
                .w = cw,
                .h = h,
            };
        }
        const rows = (sec[1] - sec[0] + cols - 1) / cols;
        y += @as(f32, @floatFromInt(rows)) * h + (if (k == 0) section_gap else 0);
    }
    p.content_h = y + 8;
    return p;
}

pub fn placeList(rects: []Rect, width: f32) Placement {
    for (rects, 0..) |*r, j| {
        r.* = .{ .x = 0, .y = @as(f32, @floatFromInt(j)) * row_h, .w = width, .h = row_h };
    }
    return .{ .content_h = @as(f32, @floatFromInt(rects.len)) * row_h + 8 };
}

pub const Dir = enum { up, down, left, right };

pub fn neighbor(rects: []const Rect, from: usize, dir: Dir) ?usize {
    if (from >= rects.len) return null;
    switch (dir) {
        .left => return if (from > 0) from - 1 else null,
        .right => return if (from + 1 < rects.len) from + 1 else null,
        .up, .down => {},
    }
    const r = rects[from];
    const cx = r.x + r.w / 2;
    var best: ?usize = null;
    var best_dy: f32 = 0;
    var best_dx: f32 = 0;
    for (rects, 0..) |q, i| {
        const ok = if (dir == .up) q.y + 0.5 < r.y else q.y > r.y + 0.5;
        if (!ok) continue;
        const dy = @abs(q.y - r.y);
        const dx = @abs(q.x + q.w / 2 - cx);
        if (best == null or dy < best_dy - 0.5 or (@abs(dy - best_dy) <= 0.5 and dx < best_dx)) {
            best = i;
            best_dy = dy;
            best_dx = dx;
        }
    }
    return best;
}
