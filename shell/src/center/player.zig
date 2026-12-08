// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The media views of the center popup: the media tab and the media card
//! of the overview. layout.zig calls mediaPage and mediaCard. All colors
//! come from the shell theme.
const std = @import("std");
const layout = @import("layout.zig");
const i18n = @import("../core/i18n.zig");
const shell_theme = @import("../theme.zig");
const st = shell_theme;
const theme = layout.theme;
const Builder = layout.Builder;
const Rect = layout.Rect;
const Icon = layout.Icon;
const Action = layout.Action;
const Kind = layout.Kind;
const Media = layout.Media;
const Model = layout.Model;

/// Width of the player card on the media tab.
const player_w: f32 = 268;
/// Edge of the album art (or of its placeholder) on the media tab.
const art_edge: f32 = 212;
/// Edge of the play button on the media tab.
const play_edge: f32 = 48;
/// The action that opens the media settings (the "center" settings page).
const settings_act: Action = .{ .kind = .open_settings, .index = 2 };

fn square(r: Rect, s: f32) Rect {
    return .{ .x = @round(r.x + (r.w - s) / 2), .y = @round(r.y + (r.h - s) / 2), .w = s, .h = s };
}

/// A rectangle of width w and height h, centered across r, with its top at y.
fn across(r: Rect, y: f32, w: f32, h: f32) Rect {
    return .{ .x = @round(r.x + (r.w - w) / 2), .y = y, .w = w, .h = h };
}

fn centered(cx: f32, cy: f32, s: f32) Rect {
    return .{ .x = @round(cx - s / 2), .y = @round(cy - s / 2), .w = s, .h = s };
}

/// Ink of the play button. A dark accent gets light ink in dark mode.
fn playButtonInk() layout.Color {
    if (!st.is_light and st.luma(st.accent_hex) < 0.58) {
        return shell_theme.rgb(0xF8FAFC, 1);
    }
    return st.on_accent;
}

/// A soft rounded square with a glyph. It replaces missing album art.
fn artTile(b: *Builder, r: Rect, i: Icon) !void {
    try b.box(r, theme.radiusArt(), shell_theme.alpha(st.accent, 0.12), st.separator, .{});
    try b.icon(square(r, @round(r.w * 0.3)), i, shell_theme.alpha(st.accent, 0.9));
}

fn albumArt(b: *Builder, r: Rect, key: ?[]const u8) !void {
    const k = key orelse return artTile(b, r, .music);
    try b.add(.{ .picture = .{ .key = k, .rect = r, .radius = theme.radiusArt() } });
    try b.box(r, theme.radiusArt(), theme.clear, st.separator, .{});
}

/// Card background with a soft glow of the album art. The scrim uses
/// st.glass_l2: alpha(st.card, high) turns white in dark mode.
fn drawTintedCard(b: *Builder, r: Rect, rad: f32, art_key: ?[]const u8) !void {
    if (art_key) |key| {
        const wash_a: f32 = if (st.is_light) 0.08 else 0.11;
        const wash: layout.Op = .{ .picture = .{
            .key = key, .rect = r, .radius = rad, .blur = 40, .alpha = wash_a,
        } };
        try b.add(wash);
        const scrim = shell_theme.alpha(st.glass_l2, if (st.is_light) 0.46 else 0.44);
        try b.box(r, rad, scrim, null, .{});
        try b.box(r, rad, st.card, st.separator, .{});
    } else {
        try b.box(r, rad, st.card, st.separator, .{});
    }
}

/// A transport button. The strong button (play or pause) has an accent
/// fill. The other buttons show a fill only on hover.
fn transportButton(b: *Builder, r: Rect, i: Icon, action: Action, strong: bool) !void {
    const hov = b.isHovered(action);
    const rad = theme.radiusControl(r.h);
    if (strong) {
        try b.box(r, rad, if (hov) shell_theme.alpha(st.accent, 0.88) else st.accent, null, action);
        var ir = square(r, @round(r.h * 0.42));
        if (i == .play) ir.x += 1;
        return b.icon(ir, i, playButtonInk());
    }
    try b.box(r, rad, if (hov) st.card_hover else theme.clear, null, action);
    try b.icon(square(r, @round(r.h * 0.5)), i, st.text_primary);
}

/// Shuffle or repeat. The "on" state has a soft accent fill.
fn toggleButton(b: *Builder, r: Rect, i: Icon, kind: Kind, on: bool) !void {
    const act: Action = .{ .kind = kind };
    const idle = if (b.isHovered(act)) st.card_hover else theme.clear;
    const fill = if (on) layout.primarySoft() else idle;
    try b.box(r, theme.radiusControl(r.h), fill, null, act);
    try b.icon(square(r, @round(r.h * 0.5)), i, if (on) st.accent else st.text_secondary);
}

/// The transport row around cx: previous, play and next. With extras,
/// shuffle and repeat are on the two ends. big is the play button edge.
fn transport(b: *Builder, cx: f32, cy: f32, m: Media, big: f32, extras: bool) !void {
    const mid = @round(big * 0.75);
    const aux = @round(big * 0.66);
    const gap: f32 = 8;
    const play_ic: Icon = if (m.playing) .pause else .play;
    try transportButton(b, centered(cx, cy, big), play_ic, .{ .kind = .play_pause }, true);
    const off = big / 2 + gap + mid / 2;
    try transportButton(b, centered(cx - off, cy, mid), .previous, .{ .kind = .previous }, false);
    try transportButton(b, centered(cx + off, cy, mid), .next, .{ .kind = .next }, false);
    if (!extras) return;
    const off2 = off + mid / 2 + gap + aux / 2;
    try toggleButton(b, centered(cx - off2, cy, aux), .shuffle, .shuffle, m.shuffle);
    try toggleButton(b, centered(cx + off2, cy, aux), .repeat, .repeat, m.repeat);
}

/// Height of the progress block: the bar, a gap and the time row.
const progress_h: f32 = 30;

/// The progress bar (top of r) with a knob, and the elapsed and total
/// times below it. The hit area is taller than the bar for easy clicks.
fn progress(b: *Builder, r: Rect, m: Media) !void {
    const cute = st.isCute();
    const th: f32 = if (cute) 6 else 4;
    const bar: Rect = .{ .x = r.x, .y = r.y + 4, .w = r.w, .h = th };
    const hit: Rect = .{ .x = bar.x, .y = bar.y - 8, .w = bar.w, .h = th + 16 };
    try b.box(hit, 0, theme.clear, null, .{ .kind = .seek });
    const tr = st.trackRadius(th);
    try b.box(bar, tr, st.track, null, .{});
    var done = bar;
    done.w = bar.w * std.math.clamp(m.position, 0, 1);
    if (done.w > 0) try b.box(done, tr, st.accent, null, .{});
    const ks: f32 = if (cute) 14 else 12;
    const kx = std.math.clamp(bar.x + done.w - ks / 2, bar.x, bar.x + bar.w - ks);
    const knob: Rect = .{ .x = @round(kx), .y = @round(bar.y + (th - ks) / 2), .w = ks, .h = ks };
    const kfill = if (st.is_light) shell_theme.rgb(0xFFFFFF, 1) else st.text_primary;
    try b.box(knob, ks * 0.5, kfill, st.separator, .{});
    const times = r.row(14, 16);
    try b.text(times, m.elapsed, theme.font_mini, st.text_tertiary, .medium);
    try b.aligned(times, m.length, theme.font_mini, st.text_tertiary, .medium, .end);
}

/// The top row of the player card: the source on the left, the volume on
/// the right.
fn sourceHeader(b: *Builder, r: Rect, m: Media) !void {
    try b.icon(.{ .x = r.x, .y = r.y + 4, .w = 13, .h = 13 }, .music, st.accent);
    const label = if (m.player.len > 0)
        m.player
    else if (m.playing)
        i18n.t("center.media.playing")
    else
        i18n.t("center.media.paused");
    const vol_w: f32 = if (m.volume != null) 48 else 0;
    const lr: Rect = .{ .x = r.x + 19, .y = r.y, .w = r.w - 22 - vol_w, .h = r.h };
    try b.text(lr, label, theme.font_mini, st.text_secondary, .medium);
    const v = m.volume orelse return;
    const vx = r.x + r.w - vol_w;
    try b.icon(.{ .x = vx, .y = r.y + 5, .w = 12, .h = 12 }, .speaker, st.text_tertiary);
    const vr: Rect = .{ .x = vx + 14, .y = r.y, .w = vol_w - 14, .h = r.h };
    try b.aligned(vr, try b.print("{d}%", .{v}), theme.font_mini, st.text_secondary, .medium, .end);
}

/// The media tab. Layout rules:
/// - No player: the placeholder page (emptyPage).
/// - The track has lyrics: a player card on the left and a track card with
///   the lyrics on the right.
/// - The track has no lyrics: one wide player card (widePage). There is no
///   empty lyrics column.
/// The lyrics come in the same media poll as the title (MPD readcomments or
/// the .lrc file, MPRIS xesam:asText), so a track has no "lyrics loading"
/// state and the layout does not jump. The app fades the content once when
/// the layout changes (App.media_wide).
pub fn mediaPage(b: *Builder, model: Model, area: Rect) !void {
    const m = model.media orelse return emptyPage(b, model, area);
    if (model.lyrics.lines.len == 0) return widePage(b, m, area);
    const left = area.col(0, player_w);
    try drawTintedCard(b, left, theme.radiusCard(), m.art_key);
    const l = left.inset(16);
    try sourceHeader(b, l.row(0, 22), m);
    // Center the art, the progress block and the transport row below the header.
    const block: f32 = art_edge + 18 + progress_h + 16 + play_edge;
    const top = l.y + 22 + @round((l.h - 22 - block) / 2);
    const art = across(l, top, art_edge, art_edge);
    try albumArt(b, art, m.art_key);
    const bar_y = art.y + art.h + 18;
    try progress(b, .{ .x = art.x, .y = bar_y, .w = art.w, .h = progress_h }, m);
    try transport(b, l.x + l.w / 2, bar_y + progress_h + 16 + play_edge / 2, m, play_edge, true);

    const right = area.col(player_w + theme.gap, area.w - player_w - theme.gap);
    try b.box(right, theme.radiusCard(), st.card, st.separator, .{});
    const r = right.inset(18);
    try b.text(r.row(0, 28), m.title, theme.font_header, st.text_primary, .bold);
    const artist = if (m.artist.len > 0) m.artist else i18n.t("center.media.unknown_artist");
    const sub = if (m.album.len > 0) try b.print("{s} · {s}", .{ artist, m.album }) else artist;
    try b.text(r.row(32, 20), sub, theme.font_body, st.text_secondary, .regular);
    try b.box(r.row(66, 1), 0, st.separator, null, .{});
    try lyricsView(b, model, m, r.row(78, r.h - 78));
}

/// The media tab without lyrics: one card with a large cover on the left and
/// the track, the progress and the transport on the right.
fn widePage(b: *Builder, m: Media, area: Rect) !void {
    try drawTintedCard(b, area, theme.radiusCard(), m.art_key);
    const inner = area.inset(24);
    const side = @min(inner.h, @round(inner.w * 0.45), 300);
    const art: Rect = .{
        .x = inner.x, .y = @round(inner.y + (inner.h - side) / 2), .w = side, .h = side,
    };
    try albumArt(b, art, m.art_key);
    const cx = art.x + art.w + 28;
    const col: Rect = .{ .x = cx, .y = inner.y, .w = inner.x + inner.w - cx, .h = inner.h };
    // Header, title, artist, album, progress and transport as one block,
    // centered on the art.
    const block: f32 = 22 + 20 + 34 + 6 + 22 + 4 + 20 + 26 + progress_h + 18 + play_edge;
    const top = @round(art.y + (art.h - block) / 2);
    try sourceHeader(b, .{ .x = col.x, .y = top, .w = col.w, .h = 22 }, m);
    var y = top + 22 + 20;
    const title_r: Rect = .{ .x = col.x, .y = y, .w = col.w, .h = 34 };
    try b.text(title_r, m.title, wide_title, st.text_primary, .bold);
    y += 34 + 6;
    const artist = if (m.artist.len > 0) m.artist else i18n.t("center.media.unknown_artist");
    const artist_r: Rect = .{ .x = col.x, .y = y, .w = col.w, .h = 22 };
    try b.text(artist_r, artist, theme.font_title, st.text_secondary, .medium);
    y += 22 + 4;
    if (m.album.len > 0) {
        const album_r: Rect = .{ .x = col.x, .y = y, .w = col.w, .h = 20 };
        try b.text(album_r, m.album, theme.font_body, st.text_tertiary, .regular);
    }
    y += 20 + 26;
    try progress(b, .{ .x = col.x, .y = y, .w = col.w, .h = progress_h }, m);
    y += progress_h + 18;
    try transport(b, col.x + col.w / 2, y + play_edge / 2, m, play_edge, true);
}

/// Title size of the wide media page.
const wide_title: f32 = 26;

fn lyricsView(b: *Builder, model: Model, m: Media, r: Rect) !void {
    const lines = model.lyrics.lines;
    if (lines.len == 0) return;
    const center = model.lyrics.current orelse return plainLyrics(b, lines, m, r);
    // Synced lyrics: seven rows around the current line.
    const shown: usize = 7;
    const first = center -| 3;
    const line_h = r.h / @as(f32, @floatFromInt(shown));
    for (0..shown) |k| {
        const idx = first + k;
        if (idx >= lines.len) break;
        const on = idx == center;
        const dist = if (idx >= center) idx - center else center - idx;
        const row_r = r.row(line_h * @as(f32, @floatFromInt(k)), line_h);
        if (on) {
            const hi = row_r.inset(2);
            try b.box(hi, theme.radiusControl(hi.h), layout.primarySoft(), null, .{});
            const bar_y = @round(row_r.y + (row_r.h - 18) / 2);
            const ind: Rect = .{ .x = row_r.x + 5, .y = bar_y, .w = 3, .h = 18 };
            try b.box(ind, if (st.shape == .rect) 0 else 1.5, st.accent, null, .{});
        }
        const tx: Rect = .{ .x = row_r.x + 14, .y = row_r.y, .w = row_r.w - 20, .h = row_r.h };
        const sz: f32 = if (on) 15 else if (dist == 1) 14 else theme.font_caption;
        const near = if (dist == 1) st.text_secondary else st.text_tertiary;
        const col = if (on) st.text_primary else near;
        const wt: layout.Weight = if (on) .bold else if (dist == 1) .medium else .regular;
        try b.text(tx, lines[idx], sz, col, wt);
    }
}

/// Lyrics without time stamps: one even list. The list moves with the
/// play position when it is longer than the view.
fn plainLyrics(b: *Builder, lines: []const []const u8, m: Media, r: Rect) !void {
    const line_h: f32 = 30;
    const shown: usize = @intFromFloat(@max(1, @floor(r.h / line_h)));
    const extra: f32 = @floatFromInt(lines.len -| shown);
    const first: usize = @intFromFloat(@round(std.math.clamp(m.position, 0, 1) * extra));
    for (0..shown) |k| {
        const idx = first + k;
        if (idx >= lines.len) break;
        const row_r = r.row(line_h * @as(f32, @floatFromInt(k)), line_h);
        const tx: Rect = .{ .x = row_r.x + 14, .y = row_r.y, .w = row_r.w - 20, .h = row_r.h };
        try b.text(tx, lines[idx], theme.font_body, st.text_secondary, .regular);
    }
}

/// The media tab when nothing plays: a placeholder player card with an
/// action, and a card that lists the media sources and their state.
fn emptyPage(b: *Builder, model: Model, area: Rect) !void {
    const left = area.col(0, player_w);
    try b.card(left);
    const l = left.inset(16);
    try b.icon(.{ .x = l.x, .y = l.y + 4, .w = 13, .h = 13 }, .music, st.text_tertiary);
    const hr: Rect = .{ .x = l.x + 19, .y = l.y, .w = l.w - 19, .h = 22 };
    try b.text(hr, i18n.t("center.tab.media"), theme.font_mini, st.text_secondary, .medium);
    const tile_s: f32 = 168;
    const block: f32 = tile_s + 20 + 22 + 4 + 18 + 22 + 32;
    const top = l.y + 22 + @round((l.h - 22 - block) / 2);
    const art = across(l, top, tile_s, tile_s);
    try artTile(b, art, .music);
    const ty = art.y + art.h + 20 - l.y;
    try b.aligned(
        l.row(ty, 22),
        i18n.t("center.media.nothing_playing"),
        theme.font_title,
        st.text_primary,
        .medium,
        .center,
    );
    const hint = i18n.t("center.media.start_hint");
    const hint_r = l.row(ty + 26, 18);
    try b.aligned(hint_r, hint, theme.font_caption, st.text_tertiary, .regular, .center);
    try b.chip(
        across(l, l.y + ty + 66, 112, 32),
        i18n.t("center.media.settings"),
        settings_act,
        false,
    );

    const right = area.col(player_w + theme.gap, area.w - player_w - theme.gap);
    try b.card(right);
    const r = right.inset(18);
    try b.text(
        r.row(0, 28),
        i18n.t("center.media.sources"),
        theme.font_header,
        st.text_primary,
        .bold,
    );
    const lead = i18n.t("center.media.sources_hint");
    try b.text(r.row(32, 20), lead, theme.font_body, st.text_secondary, .regular);
    try b.box(r.row(66, 1), 0, st.separator, null, .{});
    const idle = model.idle_player;
    const mpris = if (idle.len > 0) try i18n.printWith(
        b,
        "center.media.idle_player",
        .{idle},
    ) else i18n.t("center.media.no_player");
    try sourceRow(b, r.row(82, 60), .music, i18n.t("center.media.mpris"), mpris, idle.len > 0);
    const mpd = if (model.mpd_status.len > 0) model.mpd_status else i18n.t("center.media.checking");
    try sourceRow(b, r.row(152, 60), .speaker, "MPD", mpd, model.mpd_ok);
    try b.text(
        r.row(232, 18),
        i18n.t("center.media.tips"),
        theme.font_caption,
        st.text_secondary,
        .medium,
    );
    const tips = [_][]const u8{
        i18n.t("center.media.tip_mpris"),
        i18n.t("center.media.tip_mpd"),
        i18n.t("center.media.tip_lyrics"),
    };
    for (tips, 0..) |tip, k| {
        const y = 258 + 24 * @as(f32, @floatFromInt(k));
        const dot: Rect = .{ .x = r.x + 2, .y = r.y + y + 7, .w = 4, .h = 4 };
        try b.box(dot, 2, st.text_tertiary, null, .{});
        const tr: Rect = .{ .x = r.x + 14, .y = r.y + y, .w = r.w - 14, .h = 18 };
        try b.text(tr, tip, theme.font_caption, st.text_tertiary, .regular);
    }
}

/// One media source: a glyph tile, the name, the state text and a dot.
/// The dot is green when the source is ready.
fn sourceRow(b: *Builder, r: Rect, i: Icon, name: []const u8, detail: []const u8, ok: bool) !void {
    try b.box(r, theme.radiusButton(), st.card, st.separator, .{});
    const tile: Rect = .{ .x = r.x + 12, .y = @round(r.y + (r.h - 36) / 2), .w = 36, .h = 36 };
    try b.box(tile, theme.radiusControl(tile.h), layout.primarySoft(), null, .{});
    try b.icon(square(tile, 18), i, st.accent);
    const tx = tile.x + tile.w + 12;
    const tw = r.x + r.w - tx - 36;
    const nr: Rect = .{ .x = tx, .y = r.y + 10, .w = tw, .h = 20 };
    try b.text(nr, name, theme.font_body, st.text_primary, .medium);
    const dr: Rect = .{ .x = tx, .y = r.y + 31, .w = tw, .h = 18 };
    try b.text(dr, detail, theme.font_caption, st.text_secondary, .regular);
    const dot: Rect = .{ .x = r.x + r.w - 24, .y = @round(r.y + r.h / 2 - 4), .w = 8, .h = 8 };
    try b.box(dot, 4, if (ok) st.success else st.text_tertiary, null, .{});
}

/// The media card of the overview tab.
pub fn mediaCard(b: *Builder, model: Model, r: Rect) !void {
    const m = model.media orelse return emptyCard(b, r);
    try drawTintedCard(b, r, theme.radiusCard(), m.art_key);
    const inner = r.inset(16);
    const art_side = inner.h;
    try albumArt(b, .{ .x = inner.x, .y = inner.y, .w = art_side, .h = art_side }, m.art_key);
    const left = inner.x + art_side + 18;
    const t: Rect = .{ .x = left, .y = inner.y, .w = inner.x + inner.w - left, .h = inner.h };
    try b.text(t.row(2, 22), m.title, theme.font_title, st.text_primary, .bold);
    const artist = if (m.artist.len > 0) m.artist else i18n.t("center.media.unknown_artist");
    try b.text(t.row(26, 18), artist, theme.font_body, st.text_secondary, .regular);
    if (model.lyrics.current) |i| if (i < model.lyrics.lines.len) {
        const lyr = model.lyrics.lines[i];
        try b.text(t.row(52, 18), lyr, theme.font_caption, st.accent, .medium);
    };
    const big: f32 = 40;
    try progress(b, t.row(t.h - big - 12 - progress_h, progress_h), m);
    try transport(b, t.x + t.w / 2, t.y + t.h - big / 2, m, big, false);
}

/// The overview media card when nothing plays.
fn emptyCard(b: *Builder, r: Rect) !void {
    try b.card(r);
    const inner = r.inset(16);
    if (inner.h < 120) {
        const s: f32 = 28;
        try b.icon(centered(r.x + r.w / 2, r.y + r.h / 2 - s / 2 - 4, s), .music, st.text_tertiary);
        const mr = r.row(r.h / 2 + 4, 20);
        return b.aligned(
            mr,
            i18n.t("center.media.nothing_playing"),
            theme.font_body,
            st.text_secondary,
            .regular,
            .center,
        );
    }
    const tile_s = @min(inner.h, 120);
    const tile_y = @round(inner.y + (inner.h - tile_s) / 2);
    const tile: Rect = .{ .x = inner.x + 4, .y = tile_y, .w = tile_s, .h = tile_s };
    try artTile(b, tile, .music);
    const tx = tile.x + tile_s + 20;
    const tw = inner.x + inner.w - tx;
    const block: f32 = 22 + 4 + 18 + 16 + 30;
    const ty = @round(inner.y + (inner.h - block) / 2);
    const title = i18n.t("center.media.nothing_playing");
    const title_r: Rect = .{ .x = tx, .y = ty, .w = tw, .h = 22 };
    try b.text(title_r, title, theme.font_title, st.text_primary, .medium);
    const hint = i18n.t("center.media.start_hint");
    const hint_r: Rect = .{ .x = tx, .y = ty + 26, .w = tw, .h = 18 };
    try b.text(hint_r, hint, theme.font_caption, st.text_tertiary, .regular);
    try b.chip(
        .{ .x = tx, .y = ty + 60, .w = 96, .h = 30 },
        i18n.t("center.media.settings"),
        settings_act,
        false,
    );
}

fn findAction(ops: []const layout.Op, kind: Kind, index: u16) ?Rect {
    for (ops) |op| if (op == .box and op.box.action.kind == kind and op.box.action.index == index) {
        return op.box.rect;
    };
    return null;
}

test "media tab without media shows the settings action inside the panel" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var m = layout.demo();
    m.media = null;
    m.mpd_status = "未运行";
    for ([_]layout.Tab{ .media, .overview }) |tab| {
        const ops = try layout.build(arena.allocator(), m, tab);
        const r = findAction(ops, .open_settings, 2) orelse return error.NoSettingsAction;
        try std.testing.expect(r.x >= 0 and r.y >= 0);
        try std.testing.expect(r.x + r.w <= layout.size[0] and r.y + r.h <= layout.size[1]);
    }
}

test "media tab keeps all transport actions and plain lyrics" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var m = layout.demo();
    m.lyrics.current = null;
    const ops = try layout.build(arena.allocator(), m, .media);
    for ([_]Kind{ .play_pause, .previous, .next, .shuffle, .repeat, .seek }) |k| {
        try std.testing.expect(findAction(ops, k, 0) != null);
    }
    var lyric_rows: usize = 0;
    for (ops) |op| if (op == .text and std.mem.endsWith(u8, op.text.value, "line")) {
        lyric_rows += 1;
    };
    try std.testing.expectEqual(@as(usize, 3), lyric_rows);
}

test "media tab without lyrics uses the full width" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var m = layout.demo();
    m.lyrics = .{};
    const ops = try layout.build(arena.allocator(), m, .media);
    for ([_]Kind{ .play_pause, .previous, .next, .shuffle, .repeat, .seek }) |k| {
        try std.testing.expect(findAction(ops, k, 0) != null);
    }
    // The seek bar starts right of a cover that is larger than the
    // cover of the two-column layout.
    const seek = findAction(ops, .seek, 0).?;
    try std.testing.expect(seek.x > art_edge + 40);
    try std.testing.expect(seek.x + seek.w <= layout.size[0]);
    for (ops) |op| if (op == .text) {
        try std.testing.expect(!std.mem.endsWith(u8, op.text.value, "line"));
    };
}
