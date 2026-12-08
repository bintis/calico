// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Calendar widget: a month grid with today highlighted, month navigation
//! and a selected day. The widget owns its state and its hit ids, relative
//! to a base id that the desktop layer gives.
const std = @import("std");
const i18n = @import("../../core/i18n.zig");
const theme = @import("../../theme.zig");
const clock = @import("../../core/clock.zig");
const calendar = @import("../../core/calendar.zig");
const ui_mod = @import("../../ui/ui.zig");
const card = @import("card.zig");
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// Smallest card size (logical pixels) that shows the full grid.
pub const min_size = [2]f32{ 252, 224 };
/// Card size of a new calendar widget.
pub const default_size = [2]f32{ 316, 268 };

/// Hit ids relative to the base id. Days use off_day + day (1..31).
const off_prev: u32 = 0;
const off_today: u32 = 1;
const off_next: u32 = 2;
const off_day: u32 = 15;
/// Number of hit ids that the calendar uses after its base id.
pub const id_span: u32 = off_day + 32;

pub const State = struct {
    cal_offset: i32 = 0,
    cal_selected_day: u8 = 0,
};

/// Handle a click on a calendar hit id. Returns true when the id belongs
/// to the calendar.
pub fn handleClick(st: *State, base: u32, id: u32) bool {
    if (id < base or id >= base + id_span) return false;
    const rel = id - base;
    switch (rel) {
        off_prev, off_next => {
            st.cal_offset += if (rel == off_prev) -1 else 1;
            st.cal_selected_day = 0;
        },
        off_today => {
            st.cal_offset = 0;
            st.cal_selected_day = 0;
        },
        else => {
            if (rel <= off_day) return false;
            st.cal_selected_day = @intCast(rel - off_day);
        },
    }
    return true;
}

pub fn draw(st: *State, ui: *Ui, r: Rect, now_s: i64, op: f32, base: u32) void {
    card.draw(ui, r, op);
    const id_prev = base + off_prev;
    const id_today = base + off_today;
    const id_next = base + off_next;
    const id_day = base + off_day;
    const t = clock.local(now_s);
    const base_month = calendar.Month.of(t.year, t.month);
    const m = if (st.cal_offset == 0) base_month else base_month.shift(st.cal_offset);
    const is_cur_month = m.year == t.year and m.month == t.month;

    const pad_x = card.pad;
    const pad_y = card.pad - 2;
    const head_r: Rect = .{ .x = r.x + pad_x, .y = r.y + pad_y, .w = r.w - 2 * pad_x, .h = 26 };

    const title = i18n.fmt(
        ui,
        "surfaces.widgets.month_title",
        .{ m.year, calendar.monthLong(m.month) },
    );
    ui.label(
        .{ .x = head_r.x + 2, .y = head_r.y, .w = @max(40, head_r.w - 96), .h = head_r.h },
        title,
        theme.title3,
        theme.text_primary,
        .bold,
        .start,
    );

    // Navigation buttons: < [今] >
    const next_r: Rect = .{ .x = head_r.x + head_r.w - 24, .y = head_r.y + 1, .w = 24, .h = 24 };
    const prev_r: Rect = .{ .x = next_r.x - 28, .y = head_r.y + 1, .w = 24, .h = 24 };
    _ = ui.button(id_prev, prev_r, theme.r_xs);
    ui.icon(ui_mod.centered(prev_r, 13, 13), .chevron_left, theme.text_secondary);
    _ = ui.button(id_next, next_r, theme.r_xs);
    ui.icon(ui_mod.centered(next_r, 13, 13), .chevron_right, theme.text_secondary);
    if (st.cal_offset != 0) {
        const today_r: Rect = .{ .x = prev_r.x - 36, .y = head_r.y + 2, .w = 32, .h = 22 };
        ui.box(0, today_r, theme.r_xs, theme.alpha(theme.accent, 0.20));
        _ = ui.button(id_today, today_r, theme.r_xs);
        ui.label(
            today_r,
            i18n.t("surfaces.widgets.today"),
            theme.caption,
            theme.accent,
            .bold,
            .center,
        );
    }

    // Weekday header row.
    const grid_x = r.x + pad_x;
    const grid_w = r.w - 2 * pad_x;
    const col_w = grid_w / 7.0;
    const wd_y = head_r.y + head_r.h + 8;
    for (0..7) |ci| {
        const name = calendar.weekdayMin(ci);
        const col = if (ci >= 5) theme.alpha(theme.accent, 0.85) else theme.text_tertiary;
        ui.label(
            .{ .x = grid_x + @as(f32, @floatFromInt(ci)) * col_w, .y = wd_y, .w = col_w, .h = 18 },
            name,
            theme.caption,
            col,
            .medium,
            .center,
        );
    }
    ui.separator(.{ .x = grid_x, .y = wd_y + 20, .w = grid_w, .h = 1 });

    // 6x7 day grid.
    const days_y = wd_y + 22;
    const rows_h = @max(60, r.y + r.h - 12 - days_y);
    const cell_h = rows_h / 6.0;
    const pill_d = @min(col_w - 4, cell_h - 3);
    var day: u8 = 1;
    while (day <= m.days) : (day += 1) {
        const pos = m.cell(day);
        const cx = grid_x + @as(f32, @floatFromInt(pos[0])) * col_w;
        const cy = days_y + @as(f32, @floatFromInt(pos[1])) * cell_h;
        const cell_r: Rect = .{ .x = cx, .y = cy, .w = col_w, .h = cell_h };
        const pill = ui_mod.centered(cell_r, pill_d, pill_d);
        const is_today = is_cur_month and day == t.day;
        const is_sel = st.cal_selected_day == day;
        const hit_id = id_day + day;
        if (is_today) {
            ui.box(0, pill, pill_d / 2, theme.accent);
        } else if (is_sel) {
            ui.boxEdge(0, pill, pill_d / 2, theme.selection, theme.alpha(theme.accent, 0.7));
        } else if (ui.hover == hit_id) {
            ui.box(0, pill, pill_d / 2, theme.hover);
        }
        ui.hit(pill, hit_id);
        const txt_col = if (is_today) theme.on_accent else if (pos[0] >= 5)
            theme.text_secondary
        else
            theme.text_primary;
        ui.label(
            cell_r,
            ui.fmt("{d}", .{day}),
            theme.footnote,
            txt_col,
            if (is_today) .bold else .medium,
            .center,
        );
    }
}

test "calendar clicks change month and selection" {
    var st: State = .{};
    const base: u32 = 0x8000;
    try std.testing.expect(handleClick(&st, base, base + off_next));
    try std.testing.expectEqual(@as(i32, 1), st.cal_offset);
    try std.testing.expect(handleClick(&st, base, base + off_day + 12));
    try std.testing.expectEqual(@as(u8, 12), st.cal_selected_day);
    try std.testing.expect(handleClick(&st, base, base + off_today));
    try std.testing.expectEqual(@as(i32, 0), st.cal_offset);
    try std.testing.expectEqual(@as(u8, 0), st.cal_selected_day);
    try std.testing.expect(!handleClick(&st, base, base + id_span));
}
