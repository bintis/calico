// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Generates and syncs three Fcitx5 ClassicUI skins (`calico-rect`, `calico-rounded`,
//! `calico-pill`) under `$XDG_DATA_HOME/fcitx5/themes/` and updates `Theme=` in
//! `$XDG_CONFIG_HOME/fcitx5/conf/classicui.conf` alongside Calico's native
//! Kimpanel skins.
const std = @import("std");
const theme = @import("../theme.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");

pub fn themeNameFor(shape: theme.ShapeStyle) []const u8 {
    return switch (shape) {
        .rect => "calico-rect",
        .rounded => "calico-rounded",
        .pill => "calico-pill",
    };
}

/// Write all 3 Fcitx5 skins (`calico-rect`, `calico-rounded`, `calico-pill`) and select
/// the active theme in `classicui.conf`. Safe to call on startup/theme change.
pub fn syncThemes(
    data_override: ?[]const u8,
    cfg_override: ?[]const u8,
    shape: theme.ShapeStyle,
    is_light: bool,
    accent_hex: u24,
) bool {
    var dbuf: [512]u8 = undefined;
    var cbuf: [512]u8 = undefined;
    const data_base = data_override orelse resolveDataBase(&dbuf) orelse return false;
    const cfg_base = cfg_override orelse resolveCfgBase(&cbuf) orelse return false;

    const bg_hex: u24 = if (theme.base_bg_hex != 0x1C1C1E)
        theme.base_bg_hex
    else if (is_light)
        0xF5F3EE
    else
        0x1A1D24;
    const raw_fg: u24 = if (is_light) 0x16181F else 0xF2F4F8;
    const fg_hex: u24 = theme.ensureContrast(raw_fg, bg_hex, 8.0);
    const border_hex: u24 = theme.mixHex(bg_hex, fg_hex, 0.18);
    const sub_hex: u24 = theme.mixHex(bg_hex, fg_hex, 0.65);
    const hl_bg: u24 = theme.mixHex(bg_hex, accent_hex, if (is_light) 0.20 else 0.28);

    const specs = [_]struct {
        name: []const u8,
        title: []const u8,
        panel_rx: u8,
        hl_rx: u8,
        margin_x: u8,
        margin_y: u8,
        accent_bar: bool,
    }{
        .{
            .name = "calico-rect", .title = "Calico Rect",
            .panel_rx = 0, .hl_rx = 0, .margin_x = 10, .margin_y = 8, .accent_bar = true,
        },
        .{
            .name = "calico-rounded", .title = "Calico Rounded",
            .panel_rx = 14, .hl_rx = 9, .margin_x = 11, .margin_y = 9, .accent_bar = false,
        },
        .{
            .name = "calico-pill", .title = "Calico Pill",
            .panel_rx = 22, .hl_rx = 15, .margin_x = 14, .margin_y = 8, .accent_bar = false,
        },
    };

    var ok = true;
    for (specs) |sp| {
        var dir_buf: [600]u8 = undefined;
        const tdir = std.fmt.bufPrint(
            &dir_buf, "{s}/fcitx5/themes/{s}", .{ data_base, sp.name },
        ) catch continue;
        if (!files.makePath(tdir)) {
            ok = false;
            continue;
        }
        if (!writePanelSvg(tdir, sp.panel_rx, bg_hex, border_hex, accent_hex, sp.accent_bar)) {
            ok = false;
        }
        if (!writeHighlightSvg(tdir, sp.hl_rx, hl_bg, accent_hex, sp.accent_bar)) {
            ok = false;
        }
        if (!writeThemeConf(
            tdir,
            sp.title,
            fg_hex,
            sub_hex,
            accent_hex,
            sp.margin_x,
            sp.margin_y,
        )) {
            ok = false;
        }
    }
    if (!updateClassicUiConf(cfg_base, themeNameFor(shape))) ok = false;
    return ok;
}

fn resolveDataBase(buf: []u8) ?[]const u8 {
    const xdg = proc.env("XDG_DATA_HOME", "");
    if (xdg.len > 0) return std.fmt.bufPrint(buf, "{s}", .{xdg}) catch null;
    const home = proc.env("HOME", "");
    if (home.len == 0) return null;
    return std.fmt.bufPrint(buf, "{s}/.local/share", .{home}) catch null;
}

fn resolveCfgBase(buf: []u8) ?[]const u8 {
    const xdg = proc.env("XDG_CONFIG_HOME", "");
    if (xdg.len > 0) return std.fmt.bufPrint(buf, "{s}", .{xdg}) catch null;
    const home = proc.env("HOME", "");
    if (home.len == 0) return null;
    return std.fmt.bufPrint(buf, "{s}/.config", .{home}) catch null;
}

fn writePanelSvg(
    dir: []const u8,
    rx: u8,
    bg: u24,
    border: u24,
    accent: u24,
    top_bar: bool,
) bool {
    var pbuf: [640]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pbuf, "{s}/panel.svg", .{dir}, 0) catch return false;
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.print(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" " ++
            "width=\"64\" height=\"48\" viewBox=\"0 0 64 48\">\n" ++
            "  <rect x=\"1\" y=\"1\" width=\"62\" height=\"46\" rx=\"{d}\" " ++
            "fill=\"#{x:0>6}\" fill-opacity=\"0.92\" stroke=\"#{x:0>6}\" stroke-width=\"1\"/>\n",
        .{ rx, bg, border },
    ) catch return false;
    if (top_bar) {
        w.print(
            "  <rect x=\"1\" y=\"1\" width=\"62\" height=\"2\" fill=\"#{x:0>6}\"/>\n",
            .{accent},
        ) catch return false;
    }
    w.writeAll("</svg>\n") catch return false;
    return files.writeAtomic(path, w.buffered());
}

fn writeHighlightSvg(dir: []const u8, rx: u8, fill: u24, accent: u24, left_bar: bool) bool {
    var pbuf: [640]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(
        &pbuf, "{s}/highlight.svg", .{dir}, 0,
    ) catch return false;
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.print(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" " ++
            "width=\"48\" height=\"32\" viewBox=\"0 0 48 32\">\n" ++
            "  <rect x=\"0.5\" y=\"0.5\" width=\"47\" height=\"31\" rx=\"{d}\" " ++
            "fill=\"#{x:0>6}\" stroke=\"#{x:0>6}\" stroke-opacity=\"0.65\" stroke-width=\"1\"/>\n",
        .{ rx, fill, accent },
    ) catch return false;
    if (left_bar) {
        w.print(
            "  <rect x=\"0.5\" y=\"4\" width=\"2.5\" height=\"24\" fill=\"#{x:0>6}\"/>\n",
            .{accent},
        ) catch return false;
    }
    w.writeAll("</svg>\n") catch return false;
    return files.writeAtomic(path, w.buffered());
}

fn writeThemeConf(
    dir: []const u8,
    title: []const u8,
    fg: u24,
    sub: u24,
    accent: u24,
    mx: u8,
    my: u8,
) bool {
    var pbuf: [640]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pbuf, "{s}/theme.conf", .{dir}, 0) catch return false;
    var buf: [1536]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.print(
        "[Metadata]\nName={s}\nVersion=1.0\nAuthor=Calico\n" ++
            "Description=Calico synchronized Fcitx5 skin\nScaleWithDPI=True\n\n" ++
            "[InputPanel]\nNormalColor=#{x:0>6}\nHighlightCandidateColor=#{x:0>6}\n" ++
            "HighlightColor=#{x:0>6}\nHighlightBackgroundColor=#{x:0>6}\n" ++
            "PageButtonAlignment=Last Candidate\n\n" ++
            "[InputPanel/TextMargin]\nLeft={d}\nRight={d}\nTop={d}\nBottom={d}\n\n" ++
            "[InputPanel/ContentMargin]\nLeft={d}\nRight={d}\nTop={d}\nBottom={d}\n\n" ++
            "[InputPanel/Background]\nImage=panel.svg\n\n" ++
            "[InputPanel/Background/Margin]\nLeft={d}\nRight={d}\nTop={d}\nBottom={d}\n\n" ++
            "[InputPanel/Highlight]\nImage=highlight.svg\n\n" ++
            "[InputPanel/Highlight/Margin]\nLeft=8\nRight=8\nTop=6\nBottom=6\n",
        .{
            title, fg, accent, fg, sub,
            mx,    mx, my,     my,
            mx,    mx, my,     my,
            mx,    mx, my,     my,
        },
    ) catch return false;
    return files.writeAtomic(path, w.buffered());
}

fn updateClassicUiConf(cfg_base: []const u8, theme_name: []const u8) bool {
    var dbuf: [560]u8 = undefined;
    const cdir = std.fmt.bufPrint(&dbuf, "{s}/fcitx5/conf", .{cfg_base}) catch return false;
    if (!files.makePath(cdir)) return false;
    var pbuf: [600]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(
        &pbuf, "{s}/classicui.conf", .{cdir}, 0,
    ) catch return false;
    var existing_buf: [4096]u8 = undefined;
    const existing = files.readStack(path, &existing_buf) orelse "";
    var out_buf: [4608]u8 = undefined;
    var w: std.Io.Writer = .fixed(&out_buf);
    var wrote_theme = false;
    var lines = std.mem.splitScalar(u8, existing, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (existing.len == 0) break;
        if (std.mem.startsWith(u8, line, "Theme=")) {
            if (!wrote_theme) {
                w.print("Theme={s}\n", .{theme_name}) catch return false;
                wrote_theme = true;
            }
            continue;
        }
        if (line.len == 0 and lines.peek() == null) break;
        w.writeAll(line) catch return false;
        w.writeByte('\n') catch return false;
    }
    if (!wrote_theme) {
        if (existing.len == 0) {
            w.writeAll("Vertical Candidate List=False\nPerScreenDPI=True\n") catch return false;
        }
        w.print("Theme={s}\n", .{theme_name}) catch return false;
    }
    return files.writeAtomic(path, w.buffered());
}

test "fcitx_themes generates rect, rounded, and pill themes and updates classicui.conf" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const base = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    try std.testing.expect(syncThemes(base, base, .pill, true, 0x6CB4EE));
    var fbuf: [600]u8 = undefined;
    for ([_][]const u8{ "calico-rect", "calico-rounded", "calico-pill" }) |tn| {
        const tp = try std.fmt.bufPrintSentinel(
            &fbuf, "{s}/fcitx5/themes/{s}/theme.conf", .{ base, tn }, 0,
        );
        try std.testing.expect(files.exists(tp));
    }
    const cp = try std.fmt.bufPrintSentinel(&fbuf, "{s}/fcitx5/conf/classicui.conf", .{base}, 0);
    var rbuf: [1024]u8 = undefined;
    const ctext = files.readStack(cp, &rbuf).?;
    try std.testing.expect(std.mem.indexOf(u8, ctext, "Theme=calico-pill") != null);
}
