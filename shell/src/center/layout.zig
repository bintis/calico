// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The center popup (calico-center): seven tabs
//! built as a list of drawing operations from a Model. Ported from
//! applets/center/src/layout.zig (same project, MIT). The view
//! (center/view.zig) draws the operations with the shell Ui.
const std = @import("std");
const settings = @import("settings.zig");
const calendar = @import("../core/calendar.zig");
const i18n = @import("../core/i18n.zig");
const shell_theme = @import("../theme.zig");
const player = @import("player.zig");
const weather = @import("weather.zig");
const st = shell_theme;
pub const Icon = @import("../ui/icons.zig").Icon;

pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,

    pub fn inset(r: Rect, d: f32) Rect {
        return .{ .x = r.x + d, .y = r.y + d, .w = @max(0, r.w - 2 * d), .h = @max(0, r.h - 2 * d) };
    }

    pub fn row(r: Rect, y: f32, h: f32) Rect {
        return .{ .x = r.x, .y = r.y + y, .w = r.w, .h = h };
    }

    pub fn col(r: Rect, x: f32, w: f32) Rect {
        return .{ .x = r.x + x, .y = r.y, .w = w, .h = r.h };
    }

    pub fn contains(r: Rect, p: [2]f32) bool {
        return p[0] >= r.x and p[0] < r.x + r.w and p[1] >= r.y and p[1] < r.y + r.h;
    }
};
pub const Color = [4]f32;

pub const theme = struct {
    pub const clear = Color{ 0, 0, 0, 0 };
    pub const padding: f32 = 14;
    pub const gap: f32 = 12;
    pub const nav_height: f32 = 44;
    pub const font_mini: f32 = 11;
    pub const font_caption: f32 = 13;
    pub const font_body: f32 = 14;
    pub const font_title: f32 = 16;
    pub const font_header: f32 = 20;
    pub const font_display: f32 = 32;

    pub fn radiusPanel() f32 {
        return st.r_l;
    }

    pub fn radiusCard() f32 {
        return switch (st.shape) {
            .rect => 0,
            .rounded => 14,
            .pill => 22,
        };
    }

    pub fn radiusButton() f32 {
        return switch (st.shape) {
            .rect => 0,
            .rounded => 10,
            .pill => 16,
        };
    }

    pub fn radiusControl(h: f32) f32 {
        return st.controlRadius(h);
    }

    pub fn radiusArt() f32 {
        return switch (st.shape) {
            .rect => 0,
            .rounded => 14,
            .pill => 22,
        };
    }
};

pub fn primarySoft() Color {
    return shell_theme.alpha(shell_theme.accent, if (shell_theme.is_light) 0.18 else 0.22);
}

pub const CalView = enum(u8) { days, months, years };

pub const CellDate = struct { date: calendar.Date, in_month: bool };

/// Map a 6x7 calendar grid slot (`0..41`) to its exact civil date,
/// including leading days from the previous month and trailing days from the next.
pub fn cellDate(m: calendar.Month, idx: usize) CellDate {
    if (idx < m.first) {
        const prev = m.shift(-1);
        const day: u8 = prev.days - @as(u8, @intCast(m.first - 1 - idx));
        return .{ .date = .{ .year = prev.year, .month = prev.month, .day = day }, .in_month = false };
    }
    const offset = idx - m.first;
    if (offset < m.days) {
        return .{ .date = .{ .year = m.year, .month = m.month, .day = @intCast(offset + 1) }, .in_month = true };
    }
    const next = m.shift(1);
    const day: u8 = @intCast(offset - m.days + 1);
    return .{ .date = .{ .year = next.year, .month = next.month, .day = day }, .in_month = false };
}

pub const size = [2]f32{ 720, 540 };
pub const Tab = settings.Tab;
/// The tab name in the UI language.
pub fn tabName(t: Tab) []const u8 {
    return switch (t) {
        inline else => |tag| i18n.t("center.tab." ++ @tagName(tag)),
    };
}
pub const tab_icons = [_]Icon{ .grid, .music, .calendar, .image, .partly_cloudy, .monitor };

pub const Kind = enum(u8) {
    none,
    tab,
    previous,
    play_pause,
    next,
    seek,
    shuffle,
    repeat,
    player_next,
    wallpaper,
    page_previous,
    page_next,
    wallpaper_previous,
    wallpaper_next,
    wall_scroll,
    month_previous,
    month_next,
    month_today,
    weather_refresh,
    open_settings,
    cal_day,
    cal_header,
    cal_month_pick,
    cal_year_pick,
    open_github,
    sys_cpu_mode,
    sys_proc_sort,
    sys_proc_pick,
};

pub const Action = struct {
    kind: Kind = .none,
    index: u16 = 0,

    pub fn eql(a: Action, b: Action) bool {
        return a.kind == b.kind and a.index == b.index;
    }
};

pub const Weight = enum(u8) { regular, medium, bold };
pub const Align = enum(u8) { start, center, end };

pub const Op = union(enum) {
    box: struct { rect: Rect, radius: f32, fill: Color, outline: ?Color = null, outline_width: f32 = 1, action: Action = .{} },
    text: struct {
        rect: Rect,
        value: []const u8,
        size: f32,
        color: Color,
        weight: Weight = .regular,
        alignment: Align = .start,
        caret: bool = false,
    },
    picture: struct { key: []const u8, rect: Rect, radius: f32, blur: f32 = 0, alpha: f32 = 1 },
    line: struct { rect: Rect, values: []const f32, color: Color },
    icon: struct { rect: Rect, icon: Icon, color: Color },
};

pub const Day = struct { name: []const u8, icon: Icon, high: f32, low: f32 };
pub const Weather = struct {
    temperature: f32,
    apparent: f32 = 0,
    humidity: f32 = 0,
    wind: f32 = 0,
    label: []const u8,
    icon: Icon = .cloud,
    high: f32,
    low: f32,
    place: []const u8 = "",
    updated: []const u8 = "",
    days: []const Day = &.{},
    /// Extra values for the detail tiles (null = not shown).
    details: weather.Details = .{},
};
pub const ProcItem = struct {
    name: []const u8,
    pid: u32 = 0,
    value: []const u8,
    sub: []const u8 = "",
    frac: f32 = 0,
};
pub const Usage = struct {
    cpu: f32 = 0,
    cpu_model: []const u8 = "",
    cpu_cores: u8 = 0,
    cpu_ghz: ?f32 = null,
    load_text: []const u8 = "",
    uptime_text: []const u8 = "",
    memory: f32 = 0,
    memory_text: []const u8 = "",
    swap_pct: ?f32 = null,
    swap_text: []const u8 = "",
    gpu: ?f32 = null,
    vram: ?f32 = null,
    vram_text: []const u8 = "",
    cpu_temp: ?f32 = null,
    gpu_temp: ?f32 = null,
    gpu_power_w: ?f32 = null,
    gpu_name: []const u8 = "",
    net_rx_text: []const u8 = "",
    net_tx_text: []const u8 = "",
    disk_r_text: []const u8 = "",
    disk_w_text: []const u8 = "",
    root_pct: ?f32 = null,
    root_text: []const u8 = "",
    home_pct: ?f32 = null,
    home_text: []const u8 = "",
    per_core: bool = false,
    proc_by_mem: bool = false,
    proc_sort: u8 = 0,
    proc_menu_open: bool = false,
};
pub const Media = struct {
    title: []const u8,
    artist: []const u8 = "",
    album: []const u8 = "",
    player: []const u8 = "",
    art_key: ?[]const u8 = null,
    position: f32 = 0,
    elapsed: []const u8 = "",
    length: []const u8 = "",
    playing: bool = false,
    shuffle: bool = false,
    repeat: bool = false,
    volume: ?u8 = null,
};
pub const Lyrics = struct {
    lines: []const []const u8 = &.{},
    current: ?usize = null,
    source: []const u8 = "",
};

pub const Model = struct {
    clock: []const u8 = "",
    date: []const u8 = "",
    user: []const u8 = "",
    profile_name: []const u8 = "",
    avatar_key: ?[]const u8 = null,
    github_handle: []const u8 = "",
    today: calendar.Date = .{ .year = 2026, .month = 1, .day = 1 },
    selected_date: calendar.Date = .{ .year = 2026, .month = 1, .day = 1 },
    month: calendar.Month = calendar.Month.of(2026, 1),
    cal_view: CalView = .days,
    cal_decade_start: i32 = 2020,
    weather: ?Weather = null,
    weather_status: []const u8 = "",
    unit: []const u8 = "°",
    usage: Usage = .{},
    cpu_history: []const f32 = &.{},
    memory_history: []const f32 = &.{},
    gpu_history: []const f32 = &.{},
    net_history: []const f32 = &.{},
    core_usages: []const f32 = &.{},
    top_procs: []const ProcItem = &.{},
    media: ?Media = null,
    lyrics: Lyrics = .{},
    /// Name of an MPRIS player without a track ("" for none).
    idle_player: []const u8 = "",
    /// MPD state text, for example "Connected 0.23.5".
    mpd_status: []const u8 = "",
    /// True when the MPD connection works.
    mpd_ok: bool = false,
    wallpaper_key: ?[]const u8 = null,
    wallpapers: []const []const u8 = &.{},
    wallpaper_is_video: []const bool = &.{},
    wallpaper_names: []const []const u8 = &.{},
    current_wallpaper: ?usize = null,
    wallpaper_page: usize = 0,
    wallpaper_scroll: f32 = 0,
    wallpaper_dir: []const u8 = "",
    tabs: []const Tab = &settings.shown_default,
    hover: ?Action = null,
    /// Tab bar at the top (panel at the bottom edge). The tab bar is always
    /// on the side away from the panel.
    nav_top: bool = false,
    /// No tab bar: the page uses the full panel. An island beside the Dock opens
    /// its own page so.
    bare: bool = false,
};

pub const Builder = struct {
    arena: std.mem.Allocator,
    ops: std.ArrayList(Op) = .empty,
    hover: ?Action = null,
    wall_grid: ?Rect = null,
    wall_body_start: usize = 0,
    wall_content_h: f32 = 0,
    wall_scroll: f32 = 0,

    pub fn isHovered(b: *const Builder, a: Action) bool {
        if (a.kind == .none) return false;
        return if (b.hover) |h| h.eql(a) else false;
    }

    pub fn add(b: *Builder, op: Op) !void {
        try b.ops.append(b.arena, op);
    }

    pub fn box(
        b: *Builder,
        r: Rect,
        rad: f32,
        fill: Color,
        outline: ?Color,
        action: Action,
    ) !void {
        try b.add(.{ .box = .{
            .rect = r, .radius = rad, .fill = fill, .outline = outline, .action = action,
        } });
    }

    pub fn card(b: *Builder, r: Rect) !void {
        try b.box(r, theme.radiusCard(), st.card, null, .{});
    }

    pub fn text(b: *Builder, r: Rect, val: []const u8, px: f32, col: Color, wt: Weight) !void {
        try b.add(.{ .text = .{
            .rect = r, .value = val, .size = px, .color = col, .weight = wt,
        } });
    }

    pub fn aligned(
        b: *Builder,
        r: Rect,
        val: []const u8,
        px: f32,
        col: Color,
        wt: Weight,
        al: Align,
    ) !void {
        try b.add(.{ .text = .{
            .rect = r, .value = val, .size = px, .color = col, .weight = wt, .alignment = al,
        } });
    }

    pub fn print(b: *Builder, comptime format: []const u8, args: anytype) ![]const u8 {
        var w: std.Io.Writer.Allocating = .init(b.arena);
        try w.writer.print(format, args);
        return w.written();
    }

    pub fn icon(b: *Builder, r: Rect, i: Icon, color: Color) !void {
        try b.add(.{ .icon = .{ .rect = r, .icon = i, .color = color } });
    }

    fn title(b: *Builder, r: Rect, value: []const u8) !void {
        try b.text(r.row(0, 20), value, theme.font_title, st.accent, .bold);
    }

    fn meter(b: *Builder, r: Rect, name: []const u8, value: ?f32, detail: []const u8) !void {
        try b.text(r.row(0, 16), name, theme.font_caption, st.text_secondary, .regular);
        const shown = if (value) |v| try b.print("{d:.0}%", .{v}) else "—";
        const right = if (detail.len > 0) try b.print("{s}  {s}", .{ detail, shown }) else shown;
        try b.aligned(r.row(0, 16), right, theme.font_caption, st.text_primary, .medium, .end);
        const bar = r.row(22, 6);
        try b.add(.{ .box = .{ .rect = bar, .radius = 3, .fill = st.track } });
        var fill = bar;
        fill.w = bar.w * std.math.clamp((value orelse 0) / 100, 0, 1);
        if (fill.w > 0) try b.add(.{ .box = .{ .rect = fill, .radius = 3, .fill = st.accent } });
    }

    fn iconButton(b: *Builder, r: Rect, i: Icon, action: Action, strong: bool) !void {
        const fill = if (strong) st.accent else if (b.isHovered(action)) st.card_hover else st.card;
        try b.box(r, theme.radiusControl(r.h), fill, null, action);
        const s = @min(r.w, r.h) * 0.45;
        try b.icon(
            .{ .x = r.x + (r.w - s) / 2, .y = r.y + (r.h - s) / 2, .w = s, .h = s },
            i, if (strong) st.on_accent else st.text_primary,
        );
    }

    pub fn chip(b: *Builder, r: Rect, label: []const u8, action: Action, on: bool) !void {
        const hov = b.isHovered(action);
        const fill = if (on) st.accent else if (hov) st.card_hover else st.card;
        const ink = if (on) st.on_accent else if (hov) st.text_primary else st.text_secondary;
        try b.box(r, theme.radiusControl(r.h), fill, null, action);
        try b.aligned(r, label, theme.font_caption, ink, .medium, .center);
    }
};

pub const Grid = struct {
    area: Rect,
    cell_w: f32,
    cell_h: f32,
    const columns = 6;
    const rows = 4;

    pub fn init(area: Rect) Grid {
        return .{
            .area = area,
            .cell_w = (area.w - theme.gap * (columns - 1)) / columns,
            .cell_h = (area.h - theme.gap * (rows - 1)) / rows,
        };
    }

    pub fn cell(g: Grid, c: f32, r: f32, span_w: f32, span_h: f32) Rect {
        return .{
            .x = g.area.x + c * (g.cell_w + theme.gap),
            .y = g.area.y + r * (g.cell_h + theme.gap),
            .w = span_w * g.cell_w + (span_w - 1) * theme.gap,
            .h = span_h * g.cell_h + (span_h - 1) * theme.gap,
        };
    }
};

pub fn panel() Rect {
    return .{ .w = size[0], .h = size[1] };
}

/// The area of the page. `bare`: no tab bar, so the page uses the full panel.
pub fn pageArea(nav_top: bool, bare: bool) Rect {
    return if (bare) panel().inset(theme.padding) else contentArea(nav_top);
}

pub fn contentArea(nav_top: bool) Rect {
    const inner = panel().inset(theme.padding);
    const skip = if (nav_top) theme.nav_height + theme.gap else 0;
    return .{ .x = inner.x, .y = inner.y + skip, .w = inner.w, .h = inner.h - theme.nav_height - theme.gap };
}

fn navBar(nav_top: bool) Rect {
    const inner = panel().inset(theme.padding);
    return inner.row(if (nav_top) 0 else inner.h - theme.nav_height, theme.nav_height);
}

/// The media card of the overview (for scroll on it).
pub fn mediaCardRect(nav_top: bool) Rect {
    return Grid.init(contentArea(nav_top)).cell(0, 2, 4, 2);
}

pub const Built = struct {
    ops: []const Op,
    nav_start: usize,
    area: Rect = .{},
    active_tab_rect: ?Rect = null,
    wall_grid: ?Rect = null,
    wall_body_start: usize = 0,
    wall_content_h: f32 = 0,
    wall_scroll: f32 = 0,
};

pub fn build(arena: std.mem.Allocator, model: Model, tab: Tab) ![]const Op {
    return (try buildSplit(arena, model, tab)).ops;
}

pub fn buildSplit(arena: std.mem.Allocator, model: Model, tab: Tab) !Built {
    var b: Builder = .{ .arena = arena, .hover = model.hover };
    try b.add(.{ .box = .{
        .rect = panel(), .radius = theme.radiusPanel(), .fill = st.glass_l2, .outline = st.outline,
    } });
    const area = pageArea(model.nav_top, model.bare);
    switch (tab) {
        .overview => try overview(&b, model, Grid.init(area)),
        .media => try player.mediaPage(&b, model, area),
        .calendar => try calendarPage(&b, model, area),
        .wallpapers => try wallpapers(&b, model, area),
        .weather => try weatherPage(&b, model, area),
        .system => try system(&b, model, area),
    }
    const nav_start = b.ops.items.len;
    const active_tab_rect = if (model.bare)
        null
    else
        try navigation(&b, model.tabs, tab, model.nav_top);
    return .{
        .ops = b.ops.items,
        .nav_start = nav_start,
        .area = area,
        .active_tab_rect = active_tab_rect,
        .wall_grid = b.wall_grid,
        .wall_body_start = b.wall_body_start,
        .wall_content_h = b.wall_content_h,
        .wall_scroll = b.wall_scroll,
    };
}

fn navigation(b: *Builder, tabs: []const Tab, active: Tab, nav_top: bool) !?Rect {
    const bar = navBar(nav_top);
    const bar_r = shell_theme.trackRadius(bar.h);
    try b.add(.{ .box = .{
        .rect = bar,
        .radius = bar_r,
        .fill = st.card,
        .outline = st.separator,
    } });
    const n: f32 = @floatFromInt(@max(tabs.len, 1));
    const slot = (bar.w - 8) / n;
    var active_rect: ?Rect = null;
    for (tabs, 0..) |t, i| {
        const r: Rect = .{
            .x = bar.x + 4 + slot * @as(f32, @floatFromInt(i)),
            .y = bar.y + 4,
            .w = slot,
            .h = bar.h - 8,
        };
        const on = t == active;
        if (on) active_rect = r;
        const act: Action = .{ .kind = .tab, .index = @intFromEnum(t) };
        const hov = !on and b.isHovered(act);
        const fill = if (hov) st.hover else theme.clear;
        const icon_ink = if (on) st.accent else if (hov) st.text_primary else st.text_secondary;
        const text_ink = if (on or hov) st.text_primary else st.text_secondary;
        const rad = shell_theme.controlRadius(r.h);
        try b.add(.{ .box = .{ .rect = r, .radius = rad, .fill = fill, .action = act } });
        const label = tabName(t);
        const label_w: f32 = @min(textWidth(label, theme.font_caption), r.w - 16 - 6 - 8);
        const start = r.x + (r.w - 16 - 6 - label_w) / 2;
        try b.icon(.{ .x = start, .y = r.y + (r.h - 16) / 2, .w = 16, .h = 16 }, tab_icons[@intFromEnum(t)], icon_ink);
        const tx = start + 22;
        const tw = @max(label_w + 8, r.x + r.w - tx - 2);
        const wt: Weight = if (on) .bold else .medium;
        const tr: Rect = .{ .x = tx, .y = r.y, .w = tw, .h = r.h };
        try b.text(tr, label, theme.font_caption, text_ink, wt);
    }
    return active_rect;
}

/// An estimate of the drawn width of a text line, in px.
/// A CJK character is about one em wide. Other characters are about 0.58 em wide.
/// The real width comes from the font. The draw step fits long text with an ellipsis.
pub fn textWidth(text: []const u8, px: f32) f32 {
    var w: f32 = 0;
    const view = std.unicode.Utf8View.init(text) catch return @as(
        f32,
        @floatFromInt(text.len),
    ) * px * 0.58;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| w += if (cp >= 0x2E80) px else px * 0.58;
    return w;
}

fn temperature(b: *Builder, value: f32, unit: []const u8) ![]const u8 {
    return b.print("{d:.0}{s}", .{ whole(value), unit });
}

/// Rounded for display, without "-0".
fn whole(value: f32) f32 {
    const r = @round(value);
    return if (r == 0) 0 else r;
}

fn overview(b: *Builder, model: Model, g: Grid) !void {
    const hero = g.cell(0, 0, 4, 2);
    const has_wp = model.wallpaper_key != null;
    const hero_act: Action = .{ .kind = .open_settings, .index = 0 };
    const hero_rad = theme.radiusCard();
    if (model.wallpaper_key) |key| {
        try b.add(.{ .picture = .{ .key = key, .rect = hero, .radius = hero_rad } });
        try b.box(hero, hero_rad, shell_theme.rgb(0x0B0D12, 0.50), null, hero_act);
    } else try b.box(hero, hero_rad, st.card, st.separator, hero_act);
    const on_hero = if (has_wp) shell_theme.rgb(0xF6F7FB, 1) else st.text_primary;
    const on_hero_sub = if (has_wp) shell_theme.rgb(0xF6F7FB, 0.78) else st.text_secondary;
    const lines = hero.inset(16);

    // User profile: crisp circular avatar + display name + clickable GitHub pill.
    const av: Rect = .{ .x = lines.x, .y = lines.y, .w = 44, .h = 44 };
    if (model.avatar_key) |akey| {
        try b.add(.{ .picture = .{ .key = akey, .rect = av, .radius = 22 } });
        const av_out = if (has_wp) shell_theme.rgb(0xFFFFFF, 0.38) else st.outline;
        try b.box(av, 22, theme.clear, av_out, .{});
    } else {
        const av_fill = if (has_wp) shell_theme.rgb(0xFFFFFF, 0.16) else primarySoft();
        const av_out = if (has_wp) shell_theme.rgb(0xFFFFFF, 0.26) else st.outline;
        try b.box(av, 22, av_fill, av_out, .{});
        try b.icon(av.inset(11), .user, if (has_wp) on_hero else st.accent);
    }
    const disp_name = if (model.profile_name.len > 0) model.profile_name else model.user;
    const text_x = lines.x + 56;
    const text_w = @max(60, lines.w - 56 - 44);
    if (model.github_handle.len > 0) {
        try b.text(.{ .x = text_x, .y = lines.y + 1, .w = text_w, .h = 20 }, disp_name, theme.font_title, on_hero, .bold);
        const gh_act: Action = .{ .kind = .open_github };
        const gh_hov = b.isHovered(gh_act);
        const gh_label = try b.print("@{s}", .{model.github_handle});
        const gh_w = @min(text_w, @max(@as(f32, 86), @as(f32, @floatFromInt(gh_label.len)) * 7.4 + 34));
        const gh_r: Rect = .{ .x = text_x, .y = lines.y + 23, .w = gh_w, .h = 22 };
        const gh_fill = if (has_wp)
            (if (gh_hov) shell_theme.rgb(0xFFFFFF, 0.24) else shell_theme.rgb(0x000000, 0.30))
        else
            (if (gh_hov) st.card_hover else st.card);
        const gh_edge = if (has_wp) shell_theme.rgb(0xFFFFFF, 0.22) else st.separator;
        try b.add(.{ .box = .{ .rect = gh_r, .radius = 11, .fill = gh_fill, .outline = gh_edge, .action = gh_act } });
        try b.icon(.{ .x = gh_r.x + 8, .y = gh_r.y + 5, .w = 12, .h = 12 }, .github, on_hero);
        try b.text(.{ .x = gh_r.x + 24, .y = gh_r.y, .w = @max(20, gh_r.w - 30), .h = gh_r.h }, gh_label, theme.font_mini, on_hero, .medium);
    } else if (model.profile_name.len > 0 and model.user.len > 0 and !std.mem.eql(u8, model.profile_name, model.user)) {
        try b.text(.{ .x = text_x, .y = lines.y + 3, .w = text_w, .h = 20 }, disp_name, theme.font_title, on_hero, .bold);
        try b.text(.{ .x = text_x, .y = lines.y + 24, .w = text_w, .h = 18 }, model.user, theme.font_mini, on_hero_sub, .regular);
    } else {
        try b.text(.{ .x = text_x, .y = lines.y + 12, .w = text_w, .h = 20 }, disp_name, theme.font_title, on_hero, .bold);
    }

    const clk_col = if (has_wp) shell_theme.rgb(0xFFFFFF, 0.96) else st.accent;
    try b.text(lines.row(lines.h - 70, 44), model.clock, 40, clk_col, .bold);
    try b.text(lines.row(lines.h - 22, 20), model.date, theme.font_body, on_hero_sub, .medium);

    // Settings gear button in the top-right corner of the overview hero picture.
    const gear_act: Action = .{ .kind = .open_settings, .index = 1 };
    const gear_hov = b.isHovered(gear_act);
    const gear: Rect = .{ .x = hero.x + hero.w - 44, .y = hero.y + 12, .w = 32, .h = 32 };
    const gear_fill = if (has_wp)
        (if (gear_hov) shell_theme.rgb(0xFFFFFF, 0.22) else shell_theme.rgb(0x000000, 0.34))
    else
        (if (gear_hov) st.card_hover else st.card);
    const gear_out = if (has_wp) shell_theme.rgb(0xFFFFFF, 0.18) else st.separator;
    try b.box(gear, theme.radiusControl(gear.h), gear_fill, gear_out, gear_act);
    try b.icon(gear.inset(7), .settings, on_hero);

    const sky = g.cell(4, 0, 2, 1);
    try b.card(sky);
    const sky_in = sky.inset(12);
    if (model.weather) |w| {
        const wic: Rect = .{ .x = sky_in.x + sky_in.w - 30, .y = sky_in.y, .w = 30, .h = 30 };
        try b.icon(wic, w.icon, st.text_primary);
        const cur_t = try temperature(b, w.temperature, model.unit);
        try b.text(sky_in.row(0, 34), cur_t, 28, st.text_primary, .bold);
        try b.text(sky_in.row(40, 18), w.label, theme.font_body, st.text_secondary, .regular);
        const hi = try temperature(b, w.high, model.unit);
        const lo = try temperature(b, w.low, model.unit);
        const range = try b.print("{s} / {s}", .{ hi, lo });
        try b.text(sky_in.row(60, 16), range, theme.font_caption, st.text_secondary, .regular);
    } else {
        const wic: Rect = .{ .x = sky_in.x, .y = sky_in.y, .w = 24, .h = 24 };
        try b.icon(wic, .partly_cloudy, st.text_tertiary);
        try b.text(
            sky_in.row(32, 18),
            i18n.t("center.weather.no_data"),
            theme.font_body,
            st.text_secondary,
            .regular,
        );
        const ws = model.weather_status;
        try b.text(sky_in.row(52, 16), ws, theme.font_mini, st.text_tertiary, .regular);
    }

    const sys = g.cell(4, 1, 2, 3);
    try b.card(sys);
    const sys_in = sys.inset(12);
    try b.title(sys_in, i18n.t("center.overview.system"));
    const has_gpu = model.usage.gpu != null;
    const has_vram = model.usage.vram != null;
    const rows: usize = 2 + @as(usize, @intFromBool(has_gpu)) + @as(usize, @intFromBool(has_vram));
    const step = (sys_in.h - 28) / @as(f32, @floatFromInt(rows));
    var ry: f32 = 28;
    try b.meter(sys_in.row(ry, step), "CPU", model.usage.cpu, "");
    ry += step;
    try b.meter(sys_in.row(ry, step), i18n.t("center.system.memory"), model.usage.memory, "");
    ry += step;
    if (has_gpu) {
        try b.meter(sys_in.row(ry, step), "GPU", model.usage.gpu, "");
        ry += step;
    }
    if (has_vram) {
        try b.meter(sys_in.row(ry, step), i18n.t("center.system.vram"), model.usage.vram, "");
    }

    try player.mediaCard(b, model, g.cell(0, 2, 4, 2));
}

fn calendarPage(b: *Builder, model: Model, area: Rect) !void {
    const left = area.col(0, 220);
    try b.card(left);
    const l = left.inset(18);
    const sel = model.selected_date;
    const ym = try i18n.printWith(b, "core.date.ym", .{ sel.year, calendar.monthLong(sel.month) });
    try b.text(l.row(0, 18), ym, theme.font_body, st.text_secondary, .medium);
    try b.text(l.row(26, 80), try b.print("{d}", .{sel.day}), 72, st.accent, .bold);
    const wd = calendar.weekdayMonday0(sel);
    const wds = calendar.weekdayLong(wd);
    try b.text(l.row(110, 22), wds, theme.font_header, st.text_primary, .medium);
    try b.text(l.row(140, 20), model.clock, theme.font_title, st.text_secondary, .regular);

    // Relative date badge (today, tomorrow, yesterday, in N days, N days ago).
    const diff = calendar.daysFromCivil(sel) - calendar.daysFromCivil(model.today);
    const rel_text: []const u8 = if (diff == 0) i18n.t("center.day.today") else if (diff == 1)
        i18n.t("center.calendar.tomorrow")
    else if (diff == -1) i18n.t("center.calendar.yesterday") else if (diff > 1)
        try i18n.printWith(b, "center.calendar.days_after", .{diff})
    else
        try i18n.printWith(b, "center.calendar.days_before", .{@abs(diff)});
    const bw = @min(l.w, @max(@as(f32, 64), @as(f32, @floatFromInt(rel_text.len)) * 7.2 + 20));
    const badge_r: Rect = .{ .x = l.x, .y = l.y + 172, .w = bw, .h = 26 };
    const b_out = if (diff == 0) shell_theme.alpha(shell_theme.accent, 0.35) else st.separator;
    try b.add(.{ .box = .{
        .rect = badge_r, .radius = 13,
        .fill = if (diff == 0) primarySoft() else st.card, .outline = b_out,
    } });
    try b.aligned(badge_r, rel_text, theme.font_mini,
        if (diff == 0) st.accent else st.text_secondary, .medium, .center);
    if (model.cal_view != .days or model.month.year != model.today.year or
        model.month.month != model.today.month or !std.meta.eql(sel, model.today))
        try b.chip(
            l.row(l.h - 34, 34),
            i18n.t("center.calendar.back_today"),
            .{ .kind = .month_today },
            false,
        );

    const right = area.col(220 + theme.gap, area.w - 220 - theme.gap);
    try b.card(right);
    const r = right.inset(16);
    const m = model.month;

    // Clickable header (days -> months -> years) + prev/next chevrons.
    const header_text = switch (model.cal_view) {
        .days => try i18n.printWith(b, "core.date.ym", .{ m.year, calendar.monthLong(m.month) }),
        .months => try i18n.printWith(b, "center.calendar.year", .{m.year}),
        .years => try b.print("{d} - {d}", .{ model.cal_decade_start, model.cal_decade_start + 11 }),
    };
    const hdr_act: Action = if (model.cal_view == .years) .{} else .{ .kind = .cal_header };
    const hdr_hov = b.isHovered(hdr_act);
    const hdr_r: Rect = .{ .x = r.x - 4, .y = r.y - 1, .w = @max(120, r.w - 82), .h = 32 };
    const hf = if (hdr_hov) st.hover else theme.clear;
    try b.add(.{ .box = .{
        .rect = hdr_r, .radius = theme.radiusControl(hdr_r.h), .fill = hf, .action = hdr_act,
    } });
    const ht: Rect = .{ .x = r.x + 4, .y = r.y, .w = hdr_r.w - 12, .h = 30 };
    try b.text(ht, header_text, theme.font_header, st.accent, .bold);

    const prev_r: Rect = .{ .x = r.x + r.w - 72, .y = r.y, .w = 32, .h = 30 };
    const next_r: Rect = .{ .x = r.x + r.w - 32, .y = r.y, .w = 32, .h = 30 };
    try b.iconButton(prev_r, .chevron_left, .{ .kind = .month_previous }, false);
    try b.iconButton(next_r, .chevron_right, .{ .kind = .month_next }, false);

    switch (model.cal_view) {
        .days => {
            const cw = r.w / 7;
            for (0..7) |i| {
                const name = calendar.weekdayMin(i);
                const cx = r.x + cw * @as(f32, @floatFromInt(i));
                const cell: Rect = .{ .x = cx, .y = r.y + 42, .w = cw, .h = 20 };
                const wc = if (i >= 5) st.text_tertiary else st.text_secondary;
                try b.aligned(cell, name, theme.font_caption, wc, .medium, .center);
            }
            const top = r.y + 70;
            const ch = (r.y + r.h - top) / 6;
            for (0..42) |idx| {
                const col = idx % 7;
                const cell: Rect = .{
                    .x = r.x + cw * @as(f32, @floatFromInt(col)),
                    .y = top + ch * @as(f32, @floatFromInt(idx / 7)),
                    .w = cw, .h = ch,
                };
                const info = cellDate(m, idx);
                const is_today = std.meta.eql(info.date, model.today);
                const is_sel = std.meta.eql(info.date, sel);
                const act: Action = .{ .kind = .cal_day, .index = @intCast(idx) };
                const dot = @min(cell.w, cell.h) - 6;
                const d: Rect = .{
                    .x = cell.x + (cell.w - dot) / 2, .y = cell.y + (cell.h - dot) / 2,
                    .w = dot, .h = dot,
                };
                const hov = b.isHovered(act);
                const df = if (is_today) st.accent else if (is_sel)
                    st.selection
                else if (hov) st.hover else theme.clear;
                const dout: ?Color = if (!is_today and is_sel) st.accent else null;
                try b.add(.{ .box = .{
                    .rect = d, .radius = dot / 2, .fill = df,
                    .outline = dout, .outline_width = 1.5, .action = act,
                } });
                const wk_c = if (col >= 5) st.text_secondary else st.text_primary;
                const mo_c = if (!info.in_month) st.text_tertiary else wk_c;
                const ink = if (is_today) st.on_accent else if (is_sel) st.text_primary else mo_c;
                const wt: Weight = if (is_today or is_sel) .bold else .regular;
                const day_s = try b.print("{d}", .{info.date.day});
                try b.aligned(cell, day_s, theme.font_body, ink, wt, .center);
            }
        },
        .months, .years => {
            const is_mo = model.cal_view == .months;
            const top = r.y + 48;
            const gap_g: f32 = 10;
            const gw = (r.w - gap_g * 3) / 4;
            const ch = (r.y + r.h - top - gap_g * 2) / 3;
            for (0..12) |k| {
                const cr: Rect = .{
                    .x = r.x + @as(f32, @floatFromInt(k % 4)) * (gw + gap_g),
                    .y = top + @as(f32, @floatFromInt(k / 4)) * (ch + gap_g),
                    .w = gw, .h = ch,
                };
                const yr = model.cal_decade_start + @as(i32, @intCast(k));
                const mo = k + 1;
                const td = model.today;
                const is_cur = if (is_mo) (m.year == td.year and mo == td.month) else yr == td.year;
                const is_sel = if (is_mo)
                    m.year == sel.year and mo == sel.month
                else
                    yr == sel.year;
                const act: Action = .{
                    .kind = if (is_mo) .cal_month_pick else .cal_year_pick,
                    .index = @intCast(if (is_mo) mo else k),
                };
                const cf = if (is_cur) st.accent else if (is_sel)
                    st.selection
                else if (b.isHovered(act)) st.card_hover else st.card;
                const cout: ?Color = if (!is_cur and is_sel) st.accent else null;
                try b.add(.{ .box = .{
                    .rect = cr, .radius = theme.radiusCard(), .fill = cf,
                    .outline = cout, .outline_width = 1.5, .action = act,
                } });
                const ink = if (is_cur) st.on_accent else st.text_primary;
                const lbl = if (is_mo) try i18n.printWith(
                    b,
                    "center.calendar.month_cell",
                    .{calendar.monthShort(@intCast(mo))},
                ) else try b.print("{d}", .{yr});
                const wt: Weight = if (is_cur or is_sel) .bold else .medium;
                try b.aligned(cr, lbl, theme.font_title, ink, wt, .center);
            }
        },
    }
}

pub const per_page = 16;

pub const WallMetrics = struct {
    grid: Rect,
    cells_w: f32,
    row_h: f32,
    stride: f32,
    total_rows: usize,
    content_h: f32,
    max_scroll: f32,
};

pub fn wallpaperMetrics(nav_top: bool, count: usize) WallMetrics {
    const area = contentArea(nav_top);
    const grid = area.row(36, area.h - 36);
    const gap: f32 = 10;
    const total_rows = (count + 3) / 4;
    const row_h = (grid.h - gap * 3) / 4;
    const stride = row_h + gap;
    const content_h: f32 = if (total_rows == 0)
        0
    else
        @as(f32, @floatFromInt(total_rows)) * stride - gap;
    const max_scroll = @max(0, content_h - grid.h);
    const cells_w = if (max_scroll > 0.5) grid.w - 10 else grid.w;
    return .{
        .grid = grid,
        .cells_w = cells_w,
        .row_h = row_h,
        .stride = stride,
        .total_rows = total_rows,
        .content_h = content_h,
        .max_scroll = max_scroll,
    };
}

fn wallpapers(b: *Builder, model: Model, area: Rect) !void {
    const cols: usize = 4;
    const head = area.row(0, 28);
    const m = wallpaperMetrics(model.nav_top, model.wallpapers.len);
    const sy = std.math.clamp(model.wallpaper_scroll, 0, m.max_scroll);
    const head_r = head.col(0, head.w - 140);
    try b.text(head_r, model.wallpaper_dir, theme.font_caption, st.text_secondary, .medium);
    if (m.max_scroll > 0.5) {
        const cur_p: usize = @intFromFloat(@floor((sy + m.stride * 0.5) / m.grid.h));
        const pages = @max(@as(usize, 1), (model.wallpapers.len + per_page - 1) / per_page);
        const label = try b.print("{d} / {d}", .{ @min(cur_p + 1, pages), pages });
        const lr: Rect = .{ .x = head.x + head.w - 124, .y = head.y, .w = 52, .h = head.h };
        try b.aligned(lr, label, theme.font_caption, st.text_secondary, .regular, .center);
        const pr: Rect = .{ .x = head.x + head.w - 68, .y = head.y, .w = 32, .h = 28 };
        const nr: Rect = .{ .x = head.x + head.w - 32, .y = head.y, .w = 32, .h = 28 };
        try b.iconButton(pr, .chevron_left, .{ .kind = .page_previous }, false);
        try b.iconButton(nr, .chevron_right, .{ .kind = .page_next }, false);
    } else if (model.wallpapers.len > 0) {
        const lbl = try i18n.printWith(b, "center.wallpapers.count", .{model.wallpapers.len});
        const lr: Rect = .{ .x = head.x + head.w - 64, .y = head.y, .w = 64, .h = head.h };
        try b.aligned(lr, lbl, theme.font_caption, st.text_tertiary, .regular, .end);
    }
    const grid = m.grid;
    b.wall_grid = grid;
    b.wall_body_start = b.ops.items.len;
    b.wall_content_h = m.content_h;
    b.wall_scroll = sy;
    if (model.wallpapers.len == 0) {
        try b.card(grid);
        const msg = i18n.t("center.wallpapers.empty");
        return b.aligned(grid, msg, theme.font_body, st.text_secondary, .regular, .center);
    }
    const gap: f32 = 10;
    const w = @floor(
        (m.cells_w - gap * @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols)),
    );
    const h = @round(m.row_h);
    const first_row: usize = @intFromFloat(@floor(sy / m.stride));
    const last_row = @min(m.total_rows, @as(usize, @intFromFloat(@ceil((sy + grid.h) / m.stride))));
    const start = first_row * cols;
    const end = @min(model.wallpapers.len, last_row * cols);
    for (model.wallpapers[start..end], start..) |key, i| {
        const col: f32 = @floatFromInt(i % cols);
        const row: f32 = @floatFromInt(i / cols);
        const r: Rect = .{
            .x = grid.x + col * (w + gap),
            .y = @round(grid.y + row * m.stride - sy),
            .w = w,
            .h = h,
        };
        const act: Action = .{ .kind = .wallpaper, .index = @intCast(i) };
        const hov = b.isHovered(act);
        const is_video = i < model.wallpaper_is_video.len and model.wallpaper_is_video[i];
        const wf = if (hov) st.card_hover else st.card;
        const wr = theme.radiusButton();
        try b.add(.{ .box = .{ .rect = r, .radius = wr, .fill = wf } });
        try b.add(.{ .picture = .{ .key = key, .rect = r, .radius = wr } });
        if (is_video) {
            const ps: f32 = 28;
            const pr: Rect = .{
                .x = r.x + (r.w - ps) / 2, .y = r.y + (r.h - ps) / 2 - 6, .w = ps, .h = ps,
            };
            const white = shell_theme.rgb(0xF8FAFC, 0.98);
            const dim_bg = shell_theme.rgb(0x0A0C10, 0.64);
            const rim_w = shell_theme.rgb(0xFFFFFF, 0.24);
            try b.box(pr, ps / 2, shell_theme.rgb(0x0A0C10, 0.56), rim_w, .{});
            try b.icon(.{ .x = pr.x + 9, .y = pr.y + 8, .w = 12, .h = 12 }, .play, white);
            const tag_r: Rect = .{ .x = r.x + r.w - 40, .y = r.y + 6, .w = 34, .h = 16 };
            try b.box(tag_r, theme.radiusControl(16), shell_theme.rgb(0x0A0C10, 0.72), rim_w, .{});
            try b.aligned(tag_r, i18n.t("center.wallpapers.live_tag"), 10, white, .bold, .center);
            const cap_r: Rect = .{ .x = r.x, .y = r.y + r.h - 22, .w = r.w, .h = 22 };
            try b.box(cap_r, wr, dim_bg, null, .{});
            const name = if (i < model.wallpaper_names.len)
                model.wallpaper_names[i]
            else
                i18n.t("center.wallpapers.live");
            const lbl_r: Rect = .{ .x = r.x + 6, .y = r.y + r.h - 21, .w = r.w - 12, .h = 18 };
            try b.aligned(lbl_r, name, theme.font_mini, white, .medium, .center);
        }
        const current = model.current_wallpaper != null and model.current_wallpaper.? == i;
        const edge: ?Color = if (current) st.accent else st.outline;
        const overlay_fill = if (hov) st.hover else theme.clear;
        try b.add(.{ .box = .{
            .rect = r, .radius = wr, .fill = overlay_fill,
            .outline = edge, .outline_width = if (current) 2 else 1, .action = act,
        } });
    }
    if (m.max_scroll > 0.5) {
        const sb_act: Action = .{ .kind = .wall_scroll };
        const hot = b.isHovered(sb_act);
        const bw: f32 = if (hot) 5 else 3.5;
        const bx = grid.x + grid.w - bw;
        const thumb_h = @max(@as(f32, 28), grid.h * (grid.h / m.content_h));
        const frac = std.math.clamp(sy / m.max_scroll, 0, 1);
        const ty = grid.y + frac * (grid.h - thumb_h);
        const hit_r: Rect = .{ .x = grid.x + grid.w - 10, .y = grid.y, .w = 10, .h = grid.h };
        try b.box(hit_r, 0, theme.clear, null, sb_act);
        if (hot) {
            const tr: Rect = .{ .x = bx, .y = grid.y, .w = bw, .h = grid.h };
            try b.box(tr, bw * 0.5, shell_theme.alpha(st.track, 0.5), null, .{});
        }
        const fg = if (hot) st.text_secondary else shell_theme.alpha(st.text_tertiary, 0.6);
        try b.box(.{ .x = bx, .y = ty, .w = bw, .h = thumb_h }, bw * 0.5, fg, null, .{});
    }
}

fn weatherPage(b: *Builder, model: Model, area: Rect) !void {
    const top = area.row(0, if (model.weather == null) 200 else 132);
    try b.card(top);
    const t = top.inset(20);
    const w = model.weather orelse {
        try b.icon(.{ .x = t.x, .y = t.y, .w = 48, .h = 48 }, .partly_cloudy, st.text_tertiary);
        try b.text(
            t.row(64, 24),
            i18n.t("center.weather.no_data"),
            theme.font_header,
            st.text_primary,
            .medium,
        );
        const ws = model.weather_status;
        try b.text(t.row(96, 20), ws, theme.font_body, st.text_secondary, .regular);
        const os_r: Rect = .{ .x = t.x, .y = t.y + t.h - 32, .w = 120, .h = 32 };
        try b.chip(
            os_r,
            i18n.t("center.weather.open_settings"),
            .{ .kind = .open_settings, .index = 2 },
            false,
        );
        return;
    };
    const more = w.details;
    try b.icon(.{ .x = t.x, .y = t.y + 6, .w = 80, .h = 80 }, w.icon, st.text_primary);
    const info = t.col(96, 216);
    const cur_t = try temperature(b, w.temperature, model.unit);
    try b.text(info.row(0, 50), cur_t, 44, st.accent, .bold);
    try b.text(info.row(52, 22), w.label, theme.font_header, st.text_primary, .medium);
    const meta = try i18n.printWith(
        b,
        "center.weather.feels_like_place",
        .{ whole(w.apparent), model.unit, w.place },
    );
    // A small, quiet refresh button sits at the top-right of the place block,
    // level with the weather icon, clear of the chart.
    // The chart keeps the full width of the card.
    const meta_r = info.row(t.h - 18, 18);
    try b.text(meta_r, meta, theme.font_caption, st.text_tertiary, .regular);
    const ref_s: f32 = 20;
    const ref_r: Rect = .{ .x = t.x + 330 - ref_s - 12, .y = t.y + 4, .w = ref_s, .h = ref_s };
    const ref_act: Action = .{ .kind = .weather_refresh };
    const ref_hot = b.isHovered(ref_act);
    const ref_fill = if (ref_hot) st.card_hover else shell_theme.alpha(st.card, 0);
    try b.box(ref_r, theme.radiusControl(ref_r.h), ref_fill, null, ref_act);
    const ref_ink = if (ref_hot) st.text_secondary else st.text_tertiary;
    try b.icon(ref_r.inset(4), .repeat, ref_ink);
    const strip: Rect = .{ .x = t.x + 330, .y = t.y, .w = t.w - 330, .h = t.h };
    try hourStrip(b, strip, more, model.unit);

    // Detail tiles: 4 columns, 2 rows. A tile without data is not shown.
    var tiles: [8]Tile = undefined;
    const count = try weatherTiles(b, w, model.unit, &tiles);
    const tile_gap: f32 = 10;
    const tile_h: f32 = 80;
    const tile_w = @floor((area.w - tile_gap * 3) / 4);
    for (tiles[0..count], 0..) |tile, i| {
        const col: f32 = @floatFromInt(i % 4);
        const line: f32 = @floatFromInt(i / 4);
        try weatherTile(b, .{
            .x = area.x + (tile_w + tile_gap) * col,
            .y = area.y + 142 + (tile_h + tile_gap) * line,
            .w = tile_w,
            .h = tile_h,
        }, tile);
    }
    const lines: f32 = @floatFromInt((count + 3) / 4);
    const row_y = 142 + (tile_h + tile_gap) * lines;
    const row = area.row(row_y, area.h - row_y);
    const n = @min(w.days.len, 7);
    if (n == 0) return;
    const gap: f32 = 10;
    const dw = (row.w - gap * @as(f32, @floatFromInt(n - 1))) / @as(f32, @floatFromInt(n));
    for (w.days[0..n], 0..) |d, i| {
        const dx = row.x + (dw + gap) * @as(f32, @floatFromInt(i));
        const r: Rect = .{ .x = dx, .y = row.y, .w = dw, .h = row.h };
        try b.card(r);
        const in = r.inset(10);
        const dn_r = in.row(4, 18);
        try b.aligned(dn_r, d.name, theme.font_caption, st.text_secondary, .medium, .center);
        // Center the icon between the day name and the high temperature.
        const icon_y = in.y + 22 + @max((in.h - 50 - 22 - 32) / 2, 0);
        const dir: Rect = .{ .x = in.x + (in.w - 32) / 2, .y = icon_y, .w = 32, .h = 32 };
        try b.icon(dir, d.icon, st.text_primary);
        const hi = try temperature(b, d.high, model.unit);
        const lo = try temperature(b, d.low, model.unit);
        try b.aligned(in.row(in.h - 50, 20), hi, theme.font_title, st.text_primary, .bold, .center);
        const lo_r = in.row(in.h - 26, 18);
        try b.aligned(lo_r, lo, theme.font_caption, st.text_secondary, .regular, .center);
    }
}

/// One detail tile of the weather page.
const Tile = struct {
    name: []const u8,
    value: []const u8,
    sub: []const u8 = "",
    badge: []const u8 = "",
    badge_color: Color = .{ 0, 0, 0, 0 },
    /// The part of the day that is gone (sunrise = 0, sunset = 1).
    progress: ?f32 = null,
};

fn levelColor(l: weather.Level) Color {
    return switch (l) {
        .low => st.success,
        .moderate, .high => st.warning,
        .very_high, .extreme => st.destructive,
    };
}

fn hhmm(b: *Builder, minutes: u16) ![]const u8 {
    return b.print("{d:0>2}:{d:0>2}", .{ minutes / 60, minutes % 60 });
}

/// Fills out with the tiles that have data. Returns the tile count.
fn weatherTiles(b: *Builder, w: Weather, unit: []const u8, out: *[8]Tile) !usize {
    const d = w.details;
    const rain_unit = if (d.imperial) "in" else "mm";
    var n: usize = 0;
    if (d.sunrise != null and d.sunset != null) {
        const rise = d.sunrise.?;
        const set = d.sunset.?;
        const span: f32 = @floatFromInt(@max(set -| rise, 1));
        const value = try b.print("{s}  {s}", .{ try hhmm(b, rise), try hhmm(b, set) });
        const gone: ?f32 = if (d.now) |now|
            (@as(f32, @floatFromInt(now)) - @as(f32, @floatFromInt(rise))) / span
        else
            null;
        const progress: ?f32 = if (gone) |g| std.math.clamp(g, 0, 1) else null;
        out[n] = .{ .name = i18n.t("center.weather.sun"), .value = value, .progress = progress };
        n += 1;
    }
    if (d.uv) |uv| {
        const l = weather.uvLevel(uv);
        const top = if (d.uv_max) |m| try i18n.printWith(
            b,
            "center.weather.uv_max",
            .{whole(m)},
        ) else "";
        out[n] = .{ .name = i18n.t("center.weather.uv"), .value = try b.print(
            "{d:.0}",
            .{whole(uv)},
        ), .sub = top, .badge = weather.uvLabel(l), .badge_color = levelColor(l) };
        n += 1;
    }
    const dir = if (d.wind_dir) |deg| try i18n.printWith(
        b,
        "center.weather.wind_from",
        .{weather.compass(deg)},
    ) else "";
    const speed_unit = if (d.imperial) "mph" else "km/h";
    const gust = if (d.gusts) |g| try i18n.printWith(
        b,
        "center.weather.gusts",
        .{ whole(g), speed_unit },
    ) else "";
    const speed = try b.print("{d:.0} {s}", .{ whole(w.wind), speed_unit });
    out[n] = .{
        .name = i18n.t("center.weather.wind"),
        .value = speed,
        .sub = try b.print("{s}{s}", .{ dir, gust }),
    };
    n += 1;
    const dew = if (d.dew_point) |v| try i18n.printWith(
        b,
        "center.weather.dew_point",
        .{ whole(v), unit },
    ) else "";
    out[n] = .{
        .name = i18n.t("center.weather.humidity"),
        .value = try b.print("{d:.0}%", .{w.humidity}),
        .sub = dew,
    };
    n += 1;
    if (d.pressure) |p| {
        const cloud = if (d.cloud) |c| try i18n.printWith(
            b,
            "center.weather.cloud_cover",
            .{c},
        ) else "";
        out[n] = .{
            .name = i18n.t("center.weather.pressure"),
            .value = try b.print("{d:.0} hPa", .{p}),
            .sub = cloud,
        };
        n += 1;
    }
    if (d.visibility) |v| {
        // Open-Meteo gives metres, or feet in imperial units.
        const value = if (d.imperial)
            try b.print("{d:.1} mi", .{v / 5280})
        else if (v >= 1000)
            try b.print("{d:.1} km", .{v / 1000})
        else
            try b.print("{d:.0} m", .{v});
        const p_now = d.precipitation;
        const now = if (p_now) |p| try i18n.printWith(
            b,
            "center.weather.precip_now",
            .{ p, rain_unit },
        ) else "";
        out[n] = .{ .name = i18n.t("center.weather.visibility"), .value = value, .sub = now };
        n += 1;
    }
    if (d.rain_chance) |p| {
        const sum = if (d.rain_sum) |s| try i18n.printWith(
            b,
            "center.weather.precip_today",
            .{ s, rain_unit },
        ) else "";
        out[n] = .{
            .name = i18n.t("center.weather.rain_chance"),
            .value = try b.print("{d:.0}%", .{p}),
            .sub = sum,
        };
        n += 1;
    }
    if (d.aqi) |aqi| {
        const l = weather.aqiLevel(aqi);
        const pm = if (d.pm25) |v| try b.print("PM2.5  {d:.1} μg/m³", .{v}) else "";
        out[n] = .{ .name = i18n.t("center.weather.air_quality"), .value = try b.print(
            "{d:.0}",
            .{aqi},
        ), .sub = pm, .badge = weather.aqiLabel(l), .badge_color = levelColor(l) };
        n += 1;
    }
    return n;
}

fn weatherTile(b: *Builder, r: Rect, tile: Tile) !void {
    try b.card(r);
    const in = r.inset(12);
    try b.text(in.row(0, 14), tile.name, theme.font_mini, st.text_secondary, .medium);
    try b.text(in.row(18, 22), tile.value, theme.font_title, st.text_primary, .bold);
    if (tile.badge.len > 0) {
        const badge_r = in.row(20, 18);
        try b.aligned(badge_r, tile.badge, theme.font_caption, tile.badge_color, .bold, .end);
    }
    if (tile.progress) |p| {
        const bar = in.row(in.h - 4, 4);
        try b.add(.{ .box = .{ .rect = bar, .radius = 2, .fill = st.track } });
        var fill = bar;
        fill.w = @max(bar.w * p, 4);
        try b.add(.{ .box = .{ .rect = fill, .radius = 2, .fill = st.accent } });
    } else {
        try b.text(in.row(in.h - 14, 14), tile.sub, theme.font_mini, st.text_tertiary, .regular);
    }
}

/// The next hours: a temperature line and rain probability bars.
fn hourStrip(b: *Builder, r: Rect, d: weather.Details, unit: []const u8) !void {
    const n: usize = d.hours;
    if (n < 2) return;
    var lo = std.math.inf(f32);
    var hi = -std.math.inf(f32);
    for (d.hour_temp[0..n]) |v| if (v) |x| {
        lo = @min(lo, x);
        hi = @max(hi, x);
    };
    if (lo > hi) return;
    const head = r.row(0, 16);
    try b.text(
        head,
        i18n.t("center.weather.next_24h"),
        theme.font_mini,
        st.text_secondary,
        .medium,
    );
    const range = try b.print("{d:.0}{s} ~ {d:.0}{s}", .{ whole(lo), unit, whole(hi), unit });
    try b.aligned(head, range, theme.font_mini, st.text_secondary, .medium, .end);
    const plot = r.row(22, r.h - 42);
    try b.box(plot, theme.radiusControl(plot.h), wellFill(), null, .{});
    const in = plot.inset(6);
    const step = in.w / @as(f32, @floatFromInt(n - 1));
    const bar_w = step * 0.6;
    for (d.hour_rain[0..n], 0..) |rain, i| if (rain) |p| if (p > 0) {
        const h = in.h * std.math.clamp(p / 100, 0, 1);
        const x = in.x + step * @as(f32, @floatFromInt(i)) - bar_w / 2;
        const bar: Rect = .{ .x = x, .y = in.y + in.h - h, .w = bar_w, .h = h };
        const fill = shell_theme.alpha(st.primary_btn, 0.45);
        try b.add(.{ .box = .{ .rect = bar, .radius = 1.5, .fill = fill } });
    };
    const values = try b.arena.alloc(f32, n);
    var last = lo;
    const span = @max(hi - lo, 1);
    for (values, d.hour_temp[0..n]) |*v, t| {
        if (t) |x| last = x;
        v.* = 0.15 + 0.7 * (last - lo) / span;
    }
    try b.add(.{ .line = .{ .rect = in, .values = values, .color = st.accent } });
    const labels = r.row(r.h - 16, 16);
    var i: usize = 0;
    while (i < n) : (i += 6) {
        const x = in.x + step * @as(f32, @floatFromInt(i));
        const hour = (@as(usize, d.hour_first) + i) % 24;
        const text = if (i == 0) i18n.t("center.weather.now") else try b.print(
            "{d:0>2}:00",
            .{hour},
        );
        const cell: Rect = .{ .x = if (i == 0) in.x else x - 20, .y = labels.y, .w = 40, .h = 16 };
        const al: Align = if (i == 0) .start else .center;
        try b.aligned(cell, text, theme.font_mini, st.text_tertiary, .regular, al);
    }
}

fn compactMeter(b: *Builder, r: Rect, name: []const u8, value: ?f32, detail: []const u8) !void {
    try b.text(r.row(0, 15), name, theme.font_mini, st.text_secondary, .medium);
    const shown = if (value) |v| try b.print("{d:.0}%", .{v}) else "—";
    const right = if (detail.len > 0) try b.print("{s}  {s}", .{ detail, shown }) else shown;
    try b.aligned(r.row(0, 15), right, theme.font_mini, st.text_primary, .medium, .end);
    const bar = r.row(19, 5);
    try b.add(.{ .box = .{ .rect = bar, .radius = 2.5, .fill = st.track } });
    const v = value orelse 0;
    var fill = bar;
    fill.w = bar.w * std.math.clamp(v / 100, 0, 1);
    if (fill.w > 0) {
        const col = shell_theme.usageColor(v);
        try b.add(.{ .box = .{ .rect = fill, .radius = 2.5, .fill = col } });
    }
}

fn wellFill() Color {
    return shell_theme.rgb(
        if (st.is_light) 0x000000 else 0xFFFFFF,
        if (st.is_light) 0.035 else 0.04,
    );
}

fn subtleButton(b: *Builder, r: Rect, label: []const u8, action: Action) !void {
    const hov = b.isHovered(action);
    const fill = if (hov) st.hover else wellFill();
    try b.box(r, theme.radiusControl(r.h), fill, st.separator, action);
    const ink = if (hov) st.text_primary else st.text_secondary;
    try b.aligned(r, label, theme.font_mini, ink, .medium, .center);
}

fn procCatLabel(idx: u8) []const u8 {
    return switch (idx) {
        1 => i18n.t("center.system.sort_memory"),
        2 => i18n.t("center.system.sort_vram"),
        3 => i18n.t("center.system.sort_disk"),
        else => i18n.t("center.system.sort_cpu"),
    };
}

fn drawCoreGrid(b: *Builder, plot: Rect, cores: []const f32) !void {
    const nc = cores.len;
    if (nc == 0) return;
    const cols: usize = if (nc <= 8) @max(nc, 2) else if (nc <= 16) 4 else 8;
    const rows: usize = (nc + cols - 1) / cols;
    const cg: f32 = 5;
    const rg: f32 = 4;
    const cw = (plot.w - cg * @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols));
    const ch = (plot.h - rg * @as(f32, @floatFromInt(rows - 1))) / @as(f32, @floatFromInt(rows));
    const rad: f32 = if (st.shape == .rect) 0 else 5;
    for (cores, 0..) |pct, ci| {
        const col_i: f32 = @floatFromInt(ci % cols);
        const row_i: f32 = @floatFromInt(ci / cols);
        const cr: Rect = .{
            .x = plot.x + col_i * (cw + cg), .y = plot.y + row_i * (ch + rg), .w = cw, .h = ch,
        };
        try b.box(cr, rad, wellFill(), null, .{});
        const col = shell_theme.usageColor(pct);
        const bw = @max(2, (cr.w - 8) * std.math.clamp(pct / 100.0, 0, 1));
        const by = cr.y + cr.h - 5;
        const br: f32 = if (st.shape == .rect) 0 else 1.25;
        try b.box(.{ .x = cr.x + 4, .y = by, .w = cr.w - 8, .h = 2.5 }, br, st.track, null, .{});
        try b.box(.{ .x = cr.x + 4, .y = by, .w = bw, .h = 2.5 }, br, col, null, .{});
        if (ch >= 16) {
            const tr: Rect = .{ .x = cr.x + 4, .y = cr.y + 1, .w = cr.w - 8, .h = cr.h - 7 };
            const lbl = if (cw >= 56)
                try b.print("C{d} {d:.0}%", .{ ci, pct })
            else
                try b.print("{d:.0}%", .{pct});
            try b.aligned(tr, lbl, 10, st.text_primary, .medium, .center);
        }
    }
}

fn system(b: *Builder, model: Model, area: Rect) !void {
    const u = model.usage;
    const cr = theme.radiusCard();
    const wrad: f32 = if (st.shape == .rect) 0 else 8;
    const left = area.col(0, 352);
    const right = area.col(364, area.w - 364);

    // Left 1: CPU card with clean two-line metadata and recessed chart well.
    const cpu_r = left.row(0, 148);
    try b.box(cpu_r, cr, st.card, st.separator, .{});
    const cin = cpu_r.inset(14);
    try b.text(
        cin.row(0, 18).col(0, cin.w - 60),
        i18n.t("center.system.cpu"),
        theme.font_caption,
        st.text_secondary,
        .medium,
    );
    const cm_btn: Rect = .{ .x = cin.x + cin.w - 50, .y = cin.y - 1, .w = 50, .h = 22 };
    try subtleButton(
        b,
        cm_btn,
        if (u.per_core) i18n.t("center.system.trend") else i18n.t("center.system.cores"),
        .{ .kind = .sys_cpu_mode },
    );
    const cpu_col = shell_theme.usageColor(u.cpu);
    const cpu_ink = if (u.cpu >= 75) cpu_col else st.text_primary;
    try b.text(cin.row(22, 28).col(0, 78), try b.print("{d:.0}%", .{u.cpu}), 24, cpu_ink, .bold);
    if (u.cpu_model.len > 0) {
        const cm_s = if (u.cpu_cores > 0)
            try b.print("{s} · {d}T", .{ u.cpu_model, u.cpu_cores })
        else
            u.cpu_model;
        const cm_r: Rect = .{ .x = cin.x + 80, .y = cin.y + 22, .w = cin.w - 80, .h = 15 };
        try b.aligned(cm_r, cm_s, theme.font_mini, st.text_tertiary, .regular, .end);
    }
    const cpu_sub = if (u.cpu_temp != null and u.cpu_ghz != null)
        try b.print("{d:.2} GHz · {d:.0}°C", .{ u.cpu_ghz.?, u.cpu_temp.? })
    else if (u.cpu_temp) |t|
        try b.print("{d:.0}°C", .{t})
    else
        "";
    if (cpu_sub.len > 0) {
        const csr: Rect = .{ .x = cin.x + 80, .y = cin.y + 38, .w = cin.w - 80, .h = 15 };
        try b.aligned(csr, cpu_sub, theme.font_mini, st.text_secondary, .regular, .end);
    }
    const cplot = cin.row(56, cin.h - 56);
    if (u.per_core and model.core_usages.len > 0) {
        try drawCoreGrid(b, cplot, model.core_usages);
    } else {
        try b.box(cplot, wrad, wellFill(), null, .{});
        try b.add(.{ .line = .{
            .rect = cplot.inset(3), .values = model.cpu_history, .color = cpu_col,
        } });
    }

    // Left 2: Memory & GPU side-by-side cards.
    const mid_r = left.row(158, 144);
    const mem_r = mid_r.col(0, 171);
    const gpu_r = mid_r.col(181, mid_r.w - 181);

    try b.box(mem_r, cr, st.card, st.separator, .{});
    const min = mem_r.inset(13);
    const swap_w = if (u.swap_text.len > 0) textWidth(u.swap_text, 10) + 6 else 0;
    try b.text(
        min.row(0, 16).col(0, min.w - swap_w),
        i18n.t("center.system.memory"),
        theme.font_caption,
        st.text_secondary,
        .medium,
    );
    if (u.swap_text.len > 0) {
        const swr = min.row(0, 16).col(min.w - swap_w, swap_w);
        try b.aligned(swr, u.swap_text, 10, st.text_tertiary, .regular, .end);
    }
    const mem_col = shell_theme.usageColor(u.memory);
    const mem_ink = if (u.memory >= 80) mem_col else st.text_primary;
    try b.text(min.row(20, 24), try b.print("{d:.0}%", .{u.memory}), 20, mem_ink, .bold);
    try b.text(min.row(46, 16), u.memory_text, theme.font_mini, st.text_secondary, .regular);
    const mplot = min.row(68, min.h - 68);
    try b.box(mplot, wrad, wellFill(), null, .{});
    try b.add(.{ .line = .{
        .rect = mplot.inset(3), .values = model.memory_history, .color = mem_col,
    } });

    try b.box(gpu_r, cr, st.card, st.separator, .{});
    const gin = gpu_r.inset(13);
    try b.text(gin.row(0, 16).col(0, 40), "GPU", theme.font_caption, st.text_secondary, .medium);
    const gmeta = if (u.gpu_temp != null and u.gpu_power_w != null)
        try b.print("{d:.0}°C · {d:.0}W", .{ u.gpu_temp.?, u.gpu_power_w.? })
    else if (u.gpu_temp) |gt|
        try b.print("{d:.0}°C", .{gt})
    else
        "";
    if (gmeta.len > 0) {
        const gmr = gin.row(0, 16).col(38, gin.w - 38);
        try b.aligned(gmr, gmeta, 10, st.text_tertiary, .regular, .end);
    }
    const gpct = u.gpu orelse 0;
    const gcol = shell_theme.usageColor(gpct);
    const gink = if (gpct >= 80) gcol else st.text_primary;
    const g_txt = if (u.gpu) |gv| try b.print("{d:.0}%", .{gv}) else "—";
    try b.text(gin.row(20, 24), g_txt, 20, gink, .bold);
    const vram_s = if (u.vram_text.len > 0)
        try i18n.printWith(b, "center.system.vram_value", .{u.vram_text})
    else if (u.gpu_name.len > 0)
        u.gpu_name
    else
        i18n.t("center.system.no_gpu");
    try b.text(gin.row(46, 16), vram_s, theme.font_mini, st.text_secondary, .regular);
    const gplot = gin.row(68, gin.h - 68);
    try b.box(gplot, wrad, wellFill(), null, .{});
    try b.add(.{ .line = .{
        .rect = gplot.inset(3), .values = model.gpu_history, .color = gcol,
    } });

    // Left 3: Network & Disk side-by-side cards.
    const bot_r = left.row(312, left.h - 312);
    const net_r = bot_r.col(0, 171);
    const dsk_r = bot_r.col(181, bot_r.w - 181);

    try b.box(net_r, cr, st.card, st.separator, .{});
    const nin = net_r.inset(13);
    const tx_t = if (u.net_tx_text.len > 0) try b.print("↑ {s}", .{u.net_tx_text}) else "↑ 0 B/s";
    const tx_w = textWidth(tx_t, 10) + 6;
    try b.text(
        nin.row(0, 16).col(0, nin.w - tx_w),
        i18n.t("center.system.network"),
        theme.font_caption,
        st.text_secondary,
        .medium,
    );
    try b.aligned(
        nin.row(0, 16).col(nin.w - tx_w, tx_w),
        tx_t,
        10,
        st.text_secondary,
        .regular,
        .end,
    );
    const rx_t = if (u.net_rx_text.len > 0) try b.print("↓ {s}", .{u.net_rx_text}) else "↓ 0 B/s";
    try b.text(nin.row(20, 22), rx_t, theme.font_title, st.text_primary, .bold);
    const nplot = nin.row(50, nin.h - 50);
    try b.box(nplot, wrad, wellFill(), null, .{});
    try b.add(.{ .line = .{
        .rect = nplot.inset(3), .values = model.net_history, .color = st.accent,
    } });

    try b.box(dsk_r, cr, st.card, st.separator, .{});
    const din = dsk_r.inset(13);
    try b.text(
        din.row(0, 16),
        i18n.t("center.system.disk"),
        theme.font_caption,
        st.text_secondary,
        .medium,
    );
    const io_r = if (u.disk_r_text.len > 0) u.disk_r_text else "0 B/s";
    const io_w = if (u.disk_w_text.len > 0) u.disk_w_text else "0 B/s";
    const io_s = try i18n.printWith(b, "center.system.disk_io", .{ io_r, io_w });
    try b.text(din.row(20, 16), io_s, theme.font_mini, st.text_secondary, .regular);
    if (u.home_pct != null) {
        try compactMeter(b, din.row(44, 30), i18n.t("center.system.root"), u.root_pct, u.root_text);
        try compactMeter(b, din.row(80, 30), "/home", u.home_pct, u.home_text);
    } else {
        const root_l = din.row(48, 18).col(0, 72);
        try b.text(
            root_l,
            i18n.t("center.system.root"),
            theme.font_caption,
            st.text_primary,
            .medium,
        );
        const rpct_s = if (u.root_pct) |v| try b.print("{d:.0}%", .{v}) else "—";
        const root_v = din.row(48, 18).col(74, din.w - 74);
        try b.aligned(root_v, rpct_s, 14, st.text_primary, .bold, .end);
        const bar = din.row(72, 6);
        const brad: f32 = if (st.shape == .rect) 0 else 3;
        try b.add(.{ .box = .{ .rect = bar, .radius = brad, .fill = st.track } });
        const rv = u.root_pct orelse 0;
        var fill = bar;
        fill.w = bar.w * std.math.clamp(rv / 100, 0, 1);
        if (fill.w > 0) {
            try b.add(.{ .box = .{
                .rect = fill, .radius = brad, .fill = shell_theme.usageColor(rv),
            } });
        }
        if (u.root_text.len > 0) {
            const det = try i18n.printWith(b, "center.system.used", .{u.root_text});
            try b.text(din.row(86, 16), det, theme.font_mini, st.text_tertiary, .regular);
        }
    }

    // Right column: Sleek Top 10 Process Monitor with proportional accent bars.
    try b.box(right, cr, st.card, st.separator, .{});
    const pin = right.inset(14);
    const top_t = i18n.t("center.system.top_processes");
    // The title gets the space left of the sort menu (108 px) and the "Top 10" text (52 px).
    const top_w = @min(textWidth(top_t, 15) + 4, pin.w - 108 - 52 - 8);
    try b.text(pin.row(1, 22).col(0, top_w), top_t, 15, st.text_primary, .bold);
    try b.text(pin.row(5, 16).col(top_w + 2, 52), "Top 10", 11, st.text_tertiary, .medium);
    const dd_act: Action = .{ .kind = .sys_proc_sort };
    const dd_hov = b.isHovered(dd_act);
    const dd_r: Rect = .{ .x = pin.x + pin.w - 108, .y = pin.y, .w = 108, .h = 24 };
    const dd_fill = if (u.proc_menu_open or dd_hov) st.hover else wellFill();
    const dd_edge = if (u.proc_menu_open) st.accent else st.separator;
    try b.box(dd_r, theme.radiusControl(dd_r.h), dd_fill, dd_edge, dd_act);
    const dd_lbl: Rect = .{ .x = dd_r.x + 10, .y = dd_r.y, .w = dd_r.w - 26, .h = dd_r.h };
    try b.text(dd_lbl, procCatLabel(u.proc_sort), theme.font_mini, st.text_primary, .medium);
    const dd_ic: Rect = .{ .x = dd_r.x + dd_r.w - 17, .y = dd_r.y + 6, .w = 12, .h = 12 };
    try b.icon(dd_ic, if (u.proc_menu_open) .chevron_up else .chevron_down, st.text_secondary);

    const th_y = pin.y + 32;
    const th_rk: Rect = .{ .x = pin.x + 4, .y = th_y, .w = 18, .h = 15 };
    try b.text(th_rk, "#", 10, st.text_tertiary, .medium);
    const th_nm: Rect = .{ .x = pin.x + 22, .y = th_y, .w = 142, .h = 15 };
    try b.text(th_nm, i18n.t("center.system.process"), 10, st.text_tertiary, .medium);
    const sub_hdr = switch (u.proc_sort) {
        1 => "CPU",
        2 => "GPU",
        3 => i18n.t("center.system.col_total"),
        else => i18n.t("center.system.memory"),
    };
    const th_sub: Rect = .{ .x = pin.x + 166, .y = th_y, .w = 64, .h = 15 };
    try b.aligned(th_sub, sub_hdr, 10, st.text_tertiary, .medium, .end);
    const metric_hdr = switch (u.proc_sort) {
        1 => i18n.t("center.system.memory"),
        2 => i18n.t("center.system.vram"),
        3 => i18n.t("center.system.col_rate"),
        else => "CPU",
    };
    const th_mv: Rect = .{ .x = pin.x + 232, .y = th_y, .w = pin.w - 238, .h = 15 };
    try b.aligned(th_mv, metric_hdr, 10, st.text_tertiary, .medium, .end);
    try b.box(.{ .x = pin.x, .y = th_y + 18, .w = pin.w, .h = 1 }, 0, st.separator, null, .{});

    const list_top = th_y + 23;
    const footer_h: f32 = 26;
    const list_h = @max(120, pin.y + pin.h - footer_h - list_top);
    if (model.top_procs.len == 0) {
        const er: Rect = .{ .x = pin.x, .y = list_top, .w = pin.w, .h = list_h };
        const empty_msg = switch (u.proc_sort) {
            2 => i18n.t("center.system.empty_vram"),
            3 => i18n.t("center.system.empty_disk"),
            else => i18n.t("center.system.sampling"),
        };
        try b.aligned(er, empty_msg, theme.font_caption, st.text_tertiary, .regular, .center);
    } else {
        const max_rows = @min(model.top_procs.len, 10);
        const step_y: f32 = @min(34.0, list_h / 10.0);
        const row_box_h: f32 = @max(22.0, step_y - 4.0);
        const rrad: f32 = if (st.shape == .rect) 0 else 7;
        const zebra = shell_theme.rgb(
            if (st.is_light) 0x000000 else 0xFFFFFF,
            if (st.is_light) 0.024 else 0.028,
        );
        const bar_tint = shell_theme.alpha(st.accent, if (st.is_light) 0.09 else 0.11);
        for (model.top_procs[0..max_rows], 0..) |pr, idx| {
            const ry = list_top + @as(f32, @floatFromInt(idx)) * step_y;
            const rr: Rect = .{ .x = pin.x, .y = ry, .w = pin.w, .h = row_box_h };
            if (idx % 2 == 0) try b.box(rr, rrad, zebra, null, .{});
            if (pr.frac > 0.015) {
                const bw = @max(6, rr.w * std.math.clamp(pr.frac, 0, 1));
                try b.box(.{ .x = rr.x, .y = rr.y, .w = bw, .h = rr.h }, rrad, bar_tint, null, .{});
            }
            const ty = rr.y + (rr.h - 16) * 0.5;
            const rk_col = if (idx < 3) st.accent else st.text_tertiary;
            const rk_wt: Weight = if (idx < 3) .bold else .medium;
            const rk_r: Rect = .{ .x = rr.x + 4, .y = ty, .w = 18, .h = 16 };
            try b.text(rk_r, try b.print("{d}", .{idx + 1}), 11, rk_col, rk_wt);
            const nm_r: Rect = .{ .x = rr.x + 22, .y = ty, .w = 142, .h = 16 };
            try b.text(nm_r, pr.name, 12, st.text_primary, .medium);
            if (pr.sub.len > 0) {
                const sub_r: Rect = .{ .x = rr.x + 166, .y = ty, .w = 64, .h = 16 };
                try b.aligned(sub_r, pr.sub, 11, st.text_tertiary, .regular, .end);
            }
            const val_col = if (u.proc_sort == 0 and pr.frac >= 0.70)
                shell_theme.usageColor(pr.frac * 100.0)
            else
                st.text_primary;
            const vr: Rect = .{ .x = rr.x + 232, .y = ty, .w = rr.w - 238, .h = 16 };
            try b.aligned(vr, pr.value, 12, val_col, .bold, .end);
        }
    }

    const fy = pin.y + pin.h - footer_h;
    try b.box(.{ .x = pin.x, .y = fy, .w = pin.w, .h = 1 }, 0, st.separator, null, .{});
    const foot = if (u.uptime_text.len > 0 and u.load_text.len > 0)
        try i18n.printWith(b, "center.system.uptime_load", .{ u.uptime_text, u.load_text })
    else if (u.uptime_text.len > 0)
        u.uptime_text
    else
        u.load_text;
    if (foot.len > 0) {
        const fr: Rect = .{ .x = pin.x, .y = fy + 7, .w = pin.w, .h = 18 };
        try b.text(fr, foot, 11, st.text_tertiary, .regular);
    }

    if (u.proc_menu_open) {
        const mw: f32 = 128;
        const item_h: f32 = 30;
        const mh: f32 = item_h * 4 + 8;
        const mr: Rect = .{ .x = dd_r.x + dd_r.w - mw, .y = dd_r.y + dd_r.h + 4, .w = mw, .h = mh };
        const mrad: f32 = if (st.shape == .rect) 0 else 10;
        try b.box(mr, mrad, st.window_bg, st.outline, .{});
        for (0..4) |ci| {
            const act: Action = .{ .kind = .sys_proc_pick, .index = @intCast(ci) };
            const ir: Rect = .{
                .x = mr.x + 4,
                .y = mr.y + 4 + @as(f32, @floatFromInt(ci)) * item_h,
                .w = mr.w - 8,
                .h = item_h,
            };
            const sel = u.proc_sort == ci;
            const hov = b.isHovered(act);
            const bg = if (sel) st.selection else if (hov) st.hover else theme.clear;
            try b.box(ir, theme.radiusControl(ir.h), bg, null, act);
            const tx: Rect = .{ .x = ir.x + 10, .y = ir.y, .w = ir.w - 28, .h = ir.h };
            const ink = if (sel) st.accent else st.text_primary;
            const wt: Weight = if (sel) .bold else .regular;
            try b.text(tx, procCatLabel(@intCast(ci)), theme.font_caption, ink, wt);
            if (sel) {
                const ck: Rect = .{ .x = ir.x + ir.w - 20, .y = ir.y + 8, .w = 14, .h = 14 };
                try b.icon(ck, .check, st.accent);
            }
        }
    }
}

pub const Hit = struct { action: Action, rect: Rect };

pub fn hit(ops: []const Op, point: [2]f32) ?Hit {
    var i = ops.len;
    while (i > 0) {
        i -= 1;
        if (ops[i] != .box) continue;
        const b = ops[i].box;
        if (b.action.kind == .none) continue;
        if (b.rect.contains(point)) return .{ .action = b.action, .rect = b.rect };
    }
    return null;
}

pub fn demo() Model {
    return .{
        .clock = "10:24",
        .date = "12月2日 星期三", // i18n: data
        .user = "calico@desktop",
        .profile_name = "Calico",
        .github_handle = "calico-shell",
        .today = .{ .year = 2026, .month = 12, .day = 2 },
        .selected_date = .{ .year = 2026, .month = 12, .day = 2 },
        .month = calendar.Month.of(2026, 12),
        .weather = .{
            .temperature = 8,
            .label = "少云", // i18n: data
            .icon = .partly_cloudy,
            .high = 12,
            .low = 3,
            .place = "Berlin",
            .updated = "10:00",
            .details = .{
                .uv = 1, .uv_max = 2.4, .wind_dir = 290, .gusts = 24, .pressure = 1018,
                .visibility = 24000, .precipitation = 0, .rain_sum = 1.2, .rain_chance = 40,
                .cloud = 64, .dew_point = -1, .sunrise = 7 * 60 + 58, .sunset = 15 * 60 + 54,
                .now = 10 * 60 + 24, .aqi = 42, .pm25 = 9.6, .hours = 4, .hour_first = 10,
                .hour_temp = .{ 8, 10, 12, 9 } ++ @as([20]?f32, @splat(null)),
            },
        },
        .usage = .{
            .cpu = 23,
            .cpu_model = "AMD Ryzen 9 9950X",
            .cpu_cores = 16,
            .cpu_ghz = 4.65,
            .load_text = "0.82 · 0.65 · 0.54",
            .uptime_text = "运行 3时12分", // i18n: data
            .memory = 41,
            .memory_text = "12.5 / 30.5 GiB",
            .swap_pct = 12,
            .swap_text = "Swap 0.5 / 4.0 G",
            .gpu = 25,
            .vram = 24,
            .vram_text = "3.9 / 16 GiB",
            .cpu_temp = 50,
            .gpu_temp = 62,
            .gpu_power_w = 48,
            .gpu_name = "card1 · 03:00.0 · 1002:7550",
            .net_rx_text = "1.8 M/s",
            .net_tx_text = "128 K/s",
            .disk_r_text = "4.2 M/s",
            .disk_w_text = "1.1 M/s",
            .root_pct = 42,
            .root_text = "210/500G",
        },
        .cpu_history = &.{ 0.1, 0.3, 0.2, 0.5, 0.4, 0.23 },
        .memory_history = &.{ 0.4, 0.41, 0.42, 0.41 },
        .gpu_history = &.{ 0.15, 0.22, 0.28, 0.25 },
        .net_history = &.{ 0.05, 0.4, 0.2, 0.35 },
        .core_usages = &.{ 12, 34, 8, 55, 22, 18, 41, 9 },
        .top_procs = &.{
            .{ .name = "firefox", .value = "8.4%", .frac = 0.084 },
            .{ .name = "calico-shell", .value = "1.2%", .frac = 0.012 },
            .{ .name = "pipewire", .value = "0.6%", .frac = 0.006 },
        },
        .media = .{
            .title = "Track title",
            .artist = "Artist",
            .album = "Album",
            .player = "Ryn",
            .art_key = "art:demo",
            .position = 0.35,
            .elapsed = "1:24",
            .length = "4:01",
            .playing = true,
            .volume = 80,
        },
        .lyrics = .{ .lines = &.{ "first line", "second line", "third line" }, .current = 1 },
        .wallpapers = &.{ "wp:0", "wp:1", "wp:2", "wp:3", "wp:4", "wp:5" },
        .current_wallpaper = 0,
        .wallpaper_key = "wp:0",
    };
}

fn inside(outer: Rect, r: Rect) bool {
    const e = 0.01;
    return r.x >= outer.x - e and r.y >= outer.y - e and
        r.x + r.w <= outer.x + outer.w + e and r.y + r.h <= outer.y + outer.h + e;
}

fn rectOf(op: Op) Rect {
    return switch (op) {
        inline else => |v| v.rect,
    };
}

test "every tab stays inside the panel and shows all tab buttons" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for (std.enums.values(Tab)) |tab| {
        const ops = try build(arena.allocator(), demo(), tab);
        var tabs: usize = 0;
        for (ops) |op| {
            if (!inside(panel(), rectOf(op))) {
                std.debug.print("tab {s} op outside: {any}\n", .{ @tagName(tab), rectOf(op) });
                return error.Outside;
            }
            if (op == .box and op.box.action.kind == .tab) tabs += 1;
        }
        try std.testing.expectEqual(settings.shown_default.len, tabs);
    }
}

test "tab bar on the side away from the panel" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var model = demo();
    model.nav_top = true;
    for (std.enums.values(Tab)) |tab| {
        const built = try buildSplit(arena.allocator(), model, tab);
        for (built.ops) |op| try std.testing.expect(inside(panel(), rectOf(op)));
        for (built.ops[built.nav_start..]) |op| try std.testing.expect(rectOf(op).y < built.area.y);
    }
    const ops = try build(arena.allocator(), model, .overview);
    const nav_y = theme.padding + theme.nav_height / 2;
    try std.testing.expectEqual(Kind.tab, hit(ops, .{ theme.padding + 20, nav_y }).?.action.kind);
}

test "temperatures have no negative zero" {
    try std.testing.expectEqual(@as(f32, 0), whole(-0.3));
    try std.testing.expectEqual(@as(f32, -1), whole(-0.6));
}

test "grid cells tile the content area" {
    const g = Grid.init(contentArea(false));
    const last = g.cell(5, 3, 1, 1);
    const area = contentArea(false);
    try std.testing.expectApproxEqAbs(area.x + area.w, last.x + last.w, 0.01);
    try std.testing.expectApproxEqAbs(area.y + area.h, last.y + last.h, 0.01);
}

test "hit finds the front-most action" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const ops = try build(arena.allocator(), demo(), .overview);
    const inner = panel().inset(theme.padding);
    const nav_y = inner.y + inner.h - theme.nav_height / 2;
    try std.testing.expectEqual(Kind.tab, hit(ops, .{ inner.x + 20, nav_y }).?.action.kind);
    try std.testing.expectEqual(@as(u16, @intFromEnum(Tab.system)), hit(ops, .{ inner.x + inner.w - 20, nav_y }).?.action.index);
    try std.testing.expect(hit(ops, .{ 1, 1 }) == null);
    // Top-right settings gear on the hero picture card hits open_settings index 1.
    const hero = Grid.init(contentArea(false)).cell(0, 0, 4, 2);
    try std.testing.expectEqual(Kind.open_settings, hit(ops, .{ hero.x + hero.w - 28, hero.y + 28 }).?.action.kind);
    try std.testing.expectEqual(@as(u16, 1), hit(ops, .{ hero.x + hero.w - 28, hero.y + 28 }).?.action.index);
}

test "calendar cellDate spans previous, current, and next months cleanly" {
    const dec = calendar.Month.of(2026, 12); // Dec 1, 2026 is Tuesday (first = 1), 31 days
    const c0 = cellDate(dec, 0);
    try std.testing.expect(!c0.in_month);
    try std.testing.expectEqual(calendar.Date{ .year = 2026, .month = 11, .day = 30 }, c0.date);
    const c1 = cellDate(dec, 1);
    try std.testing.expect(c1.in_month);
    try std.testing.expectEqual(calendar.Date{ .year = 2026, .month = 12, .day = 1 }, c1.date);
    const c31 = cellDate(dec, 31);
    try std.testing.expect(c31.in_month);
    try std.testing.expectEqual(calendar.Date{ .year = 2026, .month = 12, .day = 31 }, c31.date);
    const c32 = cellDate(dec, 32);
    try std.testing.expect(!c32.in_month);
    try std.testing.expectEqual(calendar.Date{ .year = 2027, .month = 1, .day = 1 }, c32.date);
}

test "calendar hides back-to-today chip on today and renders all zoom views inside panel" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    const base = demo();
    const ops_today = try build(arena.allocator(), base, .calendar);
    var has_today_chip = false;
    for (ops_today) |op| {
        try std.testing.expect(inside(panel(), rectOf(op)));
        if (op == .box and op.box.action.kind == .month_today) has_today_chip = true;
    }
    try std.testing.expect(!has_today_chip);

    // Selecting another day reveals the "Back to today" chip.
    var other_day = base;
    other_day.selected_date = .{ .year = 2026, .month = 12, .day = 15 };
    const ops_other = try build(arena.allocator(), other_day, .calendar);
    has_today_chip = false;
    for (ops_other) |op| {
        try std.testing.expect(inside(panel(), rectOf(op)));
        if (op == .box and op.box.action.kind == .month_today) has_today_chip = true;
    }
    try std.testing.expect(has_today_chip);

    // Months & years zoom views stay inside panel and show "Back to today".
    for ([_]CalView{ .months, .years }) |v| {
        var zoomed = base;
        zoomed.cal_view = v;
        const ops_z = try build(arena.allocator(), zoomed, .calendar);
        var found = false;
        for (ops_z) |op| {
            try std.testing.expect(inside(panel(), rectOf(op)));
            if (op == .box and op.box.action.kind == .month_today) found = true;
        }
        try std.testing.expect(found);
    }
}

test "system per-core mode and media no-lyrics mode stay inside panel" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var m = demo();
    m.usage.per_core = true;
    m.usage.proc_menu_open = true;
    const ops_sys = try build(arena.allocator(), m, .system);
    var has_mode = false;
    var has_sort = false;
    var pick_n: usize = 0;
    for (ops_sys) |op| {
        try std.testing.expect(inside(panel(), rectOf(op)));
        if (op == .box and op.box.action.kind == .sys_cpu_mode) has_mode = true;
        if (op == .box and op.box.action.kind == .sys_proc_sort) has_sort = true;
        if (op == .box and op.box.action.kind == .sys_proc_pick) pick_n += 1;
    }
    try std.testing.expect(has_mode and has_sort and pick_n == 4);
    m.lyrics = .{};
    const ops_med = try build(arena.allocator(), m, .media);
    for (ops_med) |op| try std.testing.expect(inside(panel(), rectOf(op)));
}

test "wallpapers virtual list culls off-screen rows in O(1)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var keys: [200][]const u8 = undefined;
    for (&keys) |*k| k.* = "wp:demo";
    var m = demo();
    m.wallpapers = &keys;
    m.wallpaper_scroll = 320;
    const built = try buildSplit(arena.allocator(), m, .wallpapers);
    var wp_ops: usize = 0;
    for (built.ops) |op| {
        if (op == .box and op.box.action.kind == .wallpaper) wp_ops += 1;
    }
    try std.testing.expect(wp_ops >= 16 and wp_ops <= 24);
    try std.testing.expect(built.wall_grid != null);
}
