// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The pages of the popup: center (calico-center), resources (Dux telemetry),
//! volume (rich PipeWire mixer + streams + device lists), network (hero card +
//! IP/VPN/public-IP telemetry + Wi-Fi), notifications, power (Dux profile +
//! hold/confirm/instant tiles), media, and tiling (COSMIC per-workspace +
//! global layout switcher).
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const linux = std.os.linux;
const zui = @import("zui");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const loop = @import("../core/loop.zig");
const proc = @import("../core/proc.zig");
const ui_mod = @import("../ui/ui.zig");
const widgets = @import("../settings/widgets.zig");
const popup_mod = @import("popup.zig");
const ws_page = @import("ws_page.zig");
const volume_layout = @import("pages_volume.zig");
const audio_mod = @import("../services/audio.zig");
const net_mod = @import("../services/net.zig");
const notes_mod = @import("../services/notes.zig");
const center_view = @import("../center/view.zig");
const noteicon = @import("noteicon.zig");
const live_config = @import("../core/live_config.zig");
const Shell = @import("../shell.zig").Shell;
const Popup = popup_mod.Popup;
const Page = popup_mod.Page;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const Power = enum(u8) { none, lock, logout, sleep, reboot, poweroff };

pub const State = struct {
    month_shift: i32 = 0,
    confirm: Power = .none,
    drag_id: u32 = 0,
    scroll_y: f32 = 0,
    scroll_until_ns: u64 = 0,
    sbar: ui_mod.ScrollDrag = .{},
    hold_action: Power = .none,
    hold_start_ns: u64 = 0,
    hold_hint_until_ns: u64 = 0,
    copied_id: u32 = 0,
    copied_until_ns: u64 = 0,
    /// The volume page shows the device rows of an open list only.
    vol_out_open: bool = false,
    vol_in_open: bool = false,

    pub fn reset(s: *State, page: Page) void {
        _ = page;
        s.* = .{};
    }
};

const pad: f32 = 14;
/// The scroll view of the volume and network pages ends this far above the
/// bottom of the popup. The popup height has this part, so content that
/// fits has no scrollbar.
const view_inset: f32 = 4;

pub fn size(p: *Popup) [2]f32 {
    const sh = p.shell;
    return switch (p.page) {
        .center => center_view.size,
        .resources => .{ 320, resourcesHeight(sh) },
        .volume => .{
            380,
            @min(@as(f32, 580), 46 + view_inset + volumeContentHeight(&sh.audio, &p.state)),
        },
        .network => .{ 380, @min(@as(f32, 600), 46 + view_inset + networkContentHeight(&sh.net)) },
        .notifications => .{ 380, @min(560, 96 + notesHeight(sh)) },
        .power => .{ 288, powerHeight(p) },
        .media => .{ theme.popup_width, 176 },
        .tiling => .{ 336, tilingHeight(sh) },
        .ime => .{ 264, imeHeight(sh) },
        .workspace => ws_page.size(),
        .none => .{ 100, 100 },
    };
}

pub fn opened(p: *Popup) void {
    const sh = p.shell;
    switch (p.page) {
        .resources => {
            if (@hasField(Shell, "sysmon")) {
                sh.sysmon.syncActive();
                sh.sysmon.sample();
            }
        },
        .volume => {
            sh.audio.refresh();
            sh.audio.refreshMic();
            sh.audio.refreshSinks();
        },
        .network => {
            sh.net.refresh();
            if (sh.net.kind == .wifi) sh.net.scan();
            sh.net.sampleRates(loop.nowNs());
            sh.net.fetchPublicIp(false);
            p.net_timer.after(1000);
        },
        .notifications => sh.notes.markRead(),
        .power => p.loadAvatar(),
        .ime => sh.kimpanel.queryController(),
        .center => p.center.show(),
        else => {},
    }
}

pub fn header(ui: *Ui, r: Rect, title: []const u8) Rect {
    ui.label(.{ .x = r.x + pad, .y = r.y + pad, .w = r.w - 2 * pad, .h = 24 }, title, theme.title2, theme.text_primary, .bold, .start);
    return .{ .x = r.x + pad, .y = r.y + pad + 32, .w = r.w - 2 * pad, .h = r.h - 2 * pad - 32 };
}

pub fn build(p: *Popup, ui: *Ui, r: Rect) void {
    switch (p.page) {
        .center => p.center.build(ui, r),
        .resources => resourcesPage(p, ui, r),
        .volume => volume(p, ui, r),
        .network => network(p, ui, r),
        .notifications => notifications(p, ui, r),
        .power => power(p, ui, r),
        .media => media(p, ui, r),
        .tiling => tilingPage(p, ui, r),
        .ime => imePage(p, ui, r),
        .workspace => ws_page.build(p, ui, r),
        .none => {},
    }
}

// --- shared helpers ---------------------------------------------------------

pub fn ago(ui: *Ui, t: i64) []const u8 {
    const d = @max(0, loop.realtimeS() - t);
    if (d < 60) return i18n.t("surfaces.pages.just_now");
    if (d < 3600) return i18n.fmt(ui, "surfaces.pages.ago_minutes", .{@divFloor(d, 60)});
    if (d < 86400) return i18n.fmt(ui, "surfaces.pages.ago_hours", .{@divFloor(d, 3600)});
    return i18n.fmt(ui, "surfaces.pages.ago_days", .{@divFloor(d, 86400)});
}

fn drawProgressBar(ui: *Ui, r: Rect, frac: f32, color: zui.Color) void {
    const f = std.math.clamp(frac, 0, 1);
    const rad = r.h / 2;
    ui.box(0, r, rad, theme.track);
    if (f > 0.005) {
        ui.box(0, .{ .x = r.x, .y = r.y, .w = @max(r.h, r.w * f), .h = r.h }, rad, color);
    }
}

fn drawSparkline(ui: *Ui, r: Rect, values: []const f32, color: zui.Color) void {
    const inner = ui_mod.insetXY(r, 2, 3);
    if (inner.w <= 1 or inner.h <= 1) return;
    const base_y = inner.y + inner.h;
    ui.box(0, .{ .x = inner.x, .y = base_y, .w = inner.w, .h = 1 }, 0, theme.separator);
    ui.sparkline(inner, values, color, 1.6, 0.12);
}

fn formatRate(ui: *Ui, bps: u64) []const u8 {
    if (bps < 1024) return ui.fmt("{d} B/s", .{bps});
    if (bps < 1024 * 1024) return ui.fmt("{d:.1} KB/s", .{@as(f64, @floatFromInt(bps)) / 1024.0});
    return ui.fmt("{d:.2} MB/s", .{@as(f64, @floatFromInt(bps)) / (1024.0 * 1024.0)});
}

// --- resources (Dux telemetry breakdown) ------------------------------------

fn formatUptime(ui: *Ui) []const u8 {
    var ts: linux.timespec = undefined;
    if (linux.errno(linux.clock_gettime(.BOOTTIME, &ts)) != .SUCCESS or ts.sec < 0) {
        return i18n.t("surfaces.pages.system_running");
    }
    const total_min: u64 = @intCast(@divTrunc(ts.sec, 60));
    const days = total_min / (60 * 24);
    const hours = (total_min / 60) % 24;
    const mins = total_min % 60;
    if (days > 0) return i18n.fmt(ui, "surfaces.pages.uptime_dh", .{ days, hours });
    if (hours > 0) return i18n.fmt(ui, "surfaces.pages.uptime_hm", .{ hours, mins });
    return i18n.fmt(ui, "surfaces.pages.uptime_m", .{@max(1, mins)});
}

/// Height of the CPU and memory cards. Without usage bars the sparkline
/// moves up into the space of the bar.
fn usageCardH(bars: bool) f32 {
    return if (bars) 98 else 87;
}

fn showVramRow(sh: *const Shell) bool {
    return sh.config.current.resources.show_vram and
        (sh.sysmon.vram_pct != null or sh.sysmon.vram_total_gib > 0);
}

/// Height of the GPU card. Collapses smoothly when VRAM is hidden or absent.
fn gpuCardH(bars: bool, has_vram: bool) f32 {
    if (has_vram) return if (bars) 108 else 62;
    return if (bars) 52 else 38;
}

fn resourcesHeight(sh: *const Shell) f32 {
    const bars = sh.config.current.resources.usage_bars;
    const uh = usageCardH(bars);
    var h: f32 = pad + 32 + uh + 8 + uh + 8 + 54 + pad;
    if (sh.sysmon.hasGpu()) h += gpuCardH(bars, showVramRow(sh)) + 8;
    return h;
}

fn drawUsageCard(
    ui: *Ui, card: Rect, icon: ui_mod.Icon, title: []const u8, sub: []const u8,
    pct: f32, hist: []const f32, bars: bool,
) void {
    ui.card(0, card, theme.r_m);
    const col = theme.usageColor(pct);
    ui.icon(.{ .x = card.x + 12, .y = card.y + 11, .w = 15, .h = 15 }, icon, theme.text_secondary);
    const tl: Rect = .{ .x = card.x + 32, .y = card.y + 9, .w = 80, .h = 18 };
    ui.label(tl, title, theme.body, theme.text_primary, .medium, .start);
    if (sub.len > 0) {
        const sr: Rect = .{ .x = card.x + 92, .y = card.y + 10, .w = card.w - 154, .h = 17 };
        ui.fitted(sr, sub, theme.caption, theme.text_secondary, .regular, .end);
    }
    const pr: Rect = .{ .x = card.x + card.w - 60, .y = card.y + 8, .w = 48, .h = 20 };
    ui.label(pr, ui.fmt("{d:.0}%", .{pct}), theme.body, col, .bold, .end);
    const sp_y: f32 = if (bars) 44 else 33;
    const sp: Rect = .{ .x = card.x + 12, .y = card.y + sp_y, .w = card.w - 24, .h = 44 };
    if (bars) {
        const br: Rect = .{ .x = card.x + 12, .y = card.y + 33, .w = card.w - 24, .h = 4 };
        drawProgressBar(ui, br, pct / 100, col);
    }
    drawSparkline(ui, sp, hist, col);
}

/// The result can be a part of rc.command: rc is a pointer, so the text
/// stays valid after the call.
fn sysmonHintLabel(rc: *const config.Config.Resources) []const u8 {
    if (rc.opener == .center) return i18n.t("surfaces.pages.dashboard");
    const cmd = std.mem.trim(u8, rc.command.slice(), " \t");
    if (cmd.len == 0) return i18n.t("surfaces.pages.dashboard");
    var it = std.mem.tokenizeScalar(u8, cmd, ' ');
    var last: []const u8 = cmd;
    while (it.next()) |tok| {
        if (tok.len > 0 and tok[0] != '-') last = tok;
    }
    if (std.mem.lastIndexOfScalar(u8, last, '/')) |s| {
        if (s + 1 < last.len) return last[s + 1 ..];
    }
    return last;
}

fn resourcesPage(p: *Popup, ui: *Ui, r: Rect) void {
    const m = &p.shell.sysmon;
    var cpu_h: [60]f32 = undefined;
    var mem_h: [60]f32 = undefined;
    const body = header(ui, r, i18n.t("surfaces.pages.resources"));
    // The button of the system monitor, at the right end of the title row.
    const mon_hint = sysmonHintLabel(&p.shell.config.current.resources);
    const mon_text_w = @ceil(ui.textWidth(mon_hint, theme.caption, .medium));
    const mon_w = @min(body.w * 0.5, mon_text_w + 58);
    const mon_x = body.x + body.w - mon_w;
    const mon_btn: Rect = .{ .x = mon_x, .y = r.y + pad - 2, .w = mon_w, .h = 28 };
    ui.card(0x8001, mon_btn, theme.controlRadius(mon_btn.h));
    const mon_ic: Rect = .{ .x = mon_btn.x + 10, .y = mon_btn.y + 7, .w = 14, .h = 14 };
    ui.icon(mon_ic, .terminal, theme.accent);
    const mon_lbl: Rect = .{ .x = mon_btn.x + 30, .y = mon_btn.y, .w = mon_w - 52, .h = mon_btn.h };
    ui.fitted(mon_lbl, mon_hint, theme.caption, theme.text_secondary, .medium, .start);
    const mon_cv: Rect = .{ .x = mon_btn.x + mon_w - 20, .y = mon_btn.y + 8, .w = 12, .h = 12 };
    ui.icon(mon_cv, .chevron_right, theme.text_tertiary);

    const bars = p.shell.config.current.resources.usage_bars;
    const uh = usageCardH(bars);
    var y = body.y;
    const cpu_sub = if (m.cpu_temp) |t| ui.fmt("{d:.0}°C", .{t}) else "";
    const cc: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = uh };
    drawUsageCard(ui, cc, .cpu, "CPU", cpu_sub, m.cpu_pct, m.cpu_hist.ordered(&cpu_h), bars);
    y += cc.h + 8;

    const mem_sub: []const u8 = if (m.mem_total_gib > 0 and m.swap_total_gib > 0)
        ui.fmt("{d:.1}/{d:.1}G · Sw {d:.1}G", .{ m.mem_used_gib, m.mem_total_gib, m.swap_used_gib })
    else if (m.mem_total_gib > 0)
        ui.fmt("{d:.1} / {d:.1} GiB", .{ m.mem_used_gib, m.mem_total_gib })
    else
        "—";
    const rc: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = uh };
    drawUsageCard(
        ui,
        rc,
        .memory,
        i18n.t("surfaces.pages.memory"),
        mem_sub,
        m.mem_pct,
        m.mem_hist.ordered(&mem_h),
        bars,
    );
    y += rc.h + 8;

    if (m.hasGpu()) {
        const has_vram = showVramRow(p.shell);
        const gc: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = gpuCardH(bars, has_vram) };
        ui.card(0, gc, theme.r_m);
        const gp = m.gpu_pct orelse 0;
        const gpu_col = theme.usageColor(gp);
        const gic: Rect = .{ .x = gc.x + 12, .y = gc.y + 11, .w = 15, .h = 15 };
        ui.icon(gic, .monitor, theme.text_secondary);
        const gtr: Rect = .{ .x = gc.x + 32, .y = gc.y + 9, .w = 72, .h = 18 };
        ui.label(gtr, "GPU", theme.body, theme.text_primary, .medium, .start);
        if (m.gpu_temp != null or m.gpu_power_w != null) {
            const gtp: Rect = .{ .x = gc.x + 104, .y = gc.y + 10, .w = gc.w - 166, .h = 17 };
            const ts = if (m.gpu_temp != null and m.gpu_power_w != null)
                ui.fmt("{d:.0}°C · {d:.0}W", .{ m.gpu_temp.?, m.gpu_power_w.? })
            else if (m.gpu_temp) |gt|
                ui.fmt("{d:.0}°C", .{gt})
            else
                ui.fmt("{d:.0}W", .{m.gpu_power_w.?});
            ui.label(gtp, ts, theme.caption, theme.text_secondary, .regular, .end);
        }
        const gpct_str: []const u8 = if (m.gpu_pct) |v| ui.fmt("{d:.0}%", .{v}) else "—";
        const gpr: Rect = .{ .x = gc.x + gc.w - 60, .y = gc.y + 8, .w = 48, .h = 20 };
        ui.label(gpr, gpct_str, theme.body, gpu_col, .bold, .end);
        if (bars) {
            const gbar: Rect = .{ .x = gc.x + 12, .y = gc.y + 34, .w = gc.w - 24, .h = 4 };
            drawProgressBar(ui, gbar, gp / 100, gpu_col);
        }

        if (has_vram) {
            const vp = m.vram_pct orelse 0;
            const vram_col = theme.usageColor(vp);
            // Without usage bars the VRAM row takes the place of the GPU bar.
            const vy: f32 = if (bars) 52 else 34;
            const vlr: Rect = .{ .x = gc.x + 12, .y = gc.y + vy, .w = 60, .h = 18 };
            ui.label(
                vlr,
                i18n.t("surfaces.pages.vram"),
                theme.footnote,
                theme.text_secondary,
                .medium,
                .start,
            );
            const vram_str: []const u8 = if (m.vram_total_gib > 0)
                ui.fmt("{d:.1} / {d:.1} GiB ({d:.0}%)", .{ m.vram_used_gib, m.vram_total_gib, vp })
            else
                "—";
            const vsr: Rect = .{ .x = gc.x + 76, .y = gc.y + vy, .w = gc.w - 88, .h = 18 };
            ui.label(vsr, vram_str, theme.caption, theme.text_secondary, .regular, .end);
            if (bars) {
                const vbar: Rect = .{ .x = gc.x + 12, .y = gc.y + 78, .w = gc.w - 24, .h = 4 };
                drawProgressBar(ui, vbar, vp / 100, vram_col);
            }
        }
        y += gc.h + 8;
    }

    const io_c: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 54 };
    ui.card(0, io_c, theme.r_m);
    const half_w = (io_c.w - 28) / 2;
    const n_lbl: Rect = .{ .x = io_c.x + 12, .y = io_c.y + 7, .w = half_w, .h = 16 };
    ui.label(
        n_lbl,
        i18n.t("surfaces.pages.network"),
        theme.caption,
        theme.text_tertiary,
        .medium,
        .start,
    );
    const rx_s = formatRate(ui, m.net_rx_bps);
    const tx_s = formatRate(ui, m.net_tx_bps);
    const n_val = ui.fmt("↓ {s}  ↑ {s}", .{ rx_s, tx_s });
    const n_vr: Rect = .{ .x = io_c.x + 12, .y = io_c.y + 26, .w = half_w + 12, .h = 18 };
    ui.fitted(n_vr, n_val, theme.footnote, theme.text_primary, .medium, .start);
    const dx = io_c.x + half_w + 26;
    const dw = io_c.x + io_c.w - dx - 12;
    const rp = m.root_pct orelse 0;
    const dl_r: Rect = .{ .x = dx, .y = io_c.y + 7, .w = dw * 0.5, .h = 16 };
    ui.label(
        dl_r,
        i18n.t("surfaces.pages.storage"),
        theme.caption,
        theme.text_tertiary,
        .medium,
        .start,
    );
    const r_txt: []const u8 = if (m.root_pct != null) ui.fmt("{d:.0}%", .{rp}) else "—";
    const dv_r: Rect = .{ .x = dx + dw * 0.5, .y = io_c.y + 7, .w = dw * 0.5, .h = 16 };
    ui.label(dv_r, r_txt, theme.caption, theme.usageColor(rp), .bold, .end);
    if (bars) {
        const db_r: Rect = .{ .x = dx, .y = io_c.y + 32, .w = dw, .h = 4 };
        drawProgressBar(ui, db_r, rp / 100, theme.usageColor(rp));
    }
}

// --- media ------------------------------------------------------------------

fn mediaCard(p: *Popup, ui: *Ui, r: Rect, base: u32) void {
    const m = &p.shell.media;
    if (!m.present()) {
        ui.icon(.{ .x = r.x, .y = r.y + 1, .w = 20, .h = 20 }, .music, theme.text_tertiary);
        ui.label(
            .{ .x = r.x + 28, .y = r.y, .w = r.w - 28, .h = 22 },
            i18n.t("surfaces.pages.no_media"),
            theme.body,
            theme.text_tertiary,
            .regular,
            .start,
        );
        return;
    }
    ui.icon(.{ .x = r.x, .y = r.y + 1, .w = 20, .h = 20 }, .music, theme.accent);
    ui.fitted(.{ .x = r.x + 28, .y = r.y, .w = r.w - 28, .h = 22 }, m.title(), theme.title3, theme.text_primary, .bold, .start);
    ui.fitted(.{ .x = r.x + 28, .y = r.y + 22, .w = r.w - 28, .h = 18 }, m.artistText(), theme.footnote, theme.text_secondary, .regular, .start);
    const by = r.y + r.h - 40;
    const mid = r.x + r.w / 2;
    const buttons = [_]struct { id: u32, icon: ui_mod.Icon, x: f32 }{
        .{ .id = base, .icon = .previous, .x = mid - 70 },
        .{ .id = base + 1, .icon = if (m.playing()) .pause else .play, .x = mid - 20 },
        .{ .id = base + 2, .icon = .next, .x = mid + 30 },
    };
    for (buttons, 0..) |b, i| {
        const br: Rect = .{ .x = b.x, .y = by, .w = 40, .h = 40 };
        if (i == 1) {
            const fill = if (ui.hover == b.id) theme.pressed else theme.card_hover;
            ui.box(b.id | 0x8000_0000, br, 20, fill);
        } else _ = ui.button(b.id, br, 20);
        if (i == 1) ui.hit(br, b.id);
        ui.icon(ui_mod.centered(br, 22, 22), b.icon, theme.text_primary);
    }
}

fn media(p: *Popup, ui: *Ui, r: Rect) void {
    const body = header(ui, r, i18n.t("surfaces.pages.now_playing"));
    const player = p.shell.media.playerText();
    ui.label(.{ .x = body.x, .y = r.y + pad, .w = body.w, .h = 24 }, player, theme.footnote, theme.text_tertiary, .medium, .end);
    mediaCard(p, ui, body, 0x6001);
}

// --- volume (Rich PipeWire mixer) -------------------------------------------

fn volumeContentHeight(a: *const audio_mod.Audio, st: *const State) f32 {
    return pad - view_inset + volume_layout.contentHeight(.{
        .mic = a.source_n > 0 or a.mic_known,
        .streams = a.stream_n,
        .sinks = a.sink_n,
        .sources = a.source_n,
        .out_open = st.vol_out_open,
        .in_open = st.vol_in_open,
    });
}

fn headerGear(ui: *Ui, r: Rect, id: u32) Rect {
    const g: Rect = .{ .x = r.x + r.w - pad - 32, .y = r.y + pad - 4, .w = 32, .h = 32 };
    _ = ui.button(id, g, theme.r_s);
    ui.icon(ui_mod.centered(g, 18, 18), .settings, theme.text_secondary);
    return g;
}

fn masterSliderRect(card_r: Rect) Rect {
    return .{
        .x = card_r.x + 52, .y = card_r.y + (card_r.h - 36) / 2, .w = card_r.w - 118, .h = 36,
    };
}

fn streamSliderRect(card_r: Rect) Rect {
    return .{ .x = card_r.x + 14, .y = card_r.y + 27, .w = card_r.w - 28, .h = 22 };
}

fn audioMasterCard(
    ui: *Ui, body: Rect, y: *f32, h: f32, mute_id: u32, sl_id: u32,
    icon: ui_mod.Icon, ic_col: zui.Color, vol: f32,
) void {
    const c_r: Rect = .{ .x = body.x, .y = y.*, .w = body.w, .h = h };
    ui.card(0, c_r, theme.r_m);
    const mr: Rect = .{ .x = c_r.x + 8, .y = c_r.y + (h - 36) / 2, .w = 36, .h = 36 };
    _ = ui.button(mute_id, mr, theme.r_s);
    ui.icon(ui_mod.centered(mr, 22, 22), icon, ic_col);
    ui.slider(sl_id, masterSliderRect(c_r), vol);
    const lr: Rect = .{ .x = c_r.x + c_r.w - 56, .y = c_r.y, .w = 42, .h = c_r.h };
    const pv = ui.fmt("{d:.0}%", .{vol * 100});
    ui.label(lr, pv, theme.caption, theme.text_secondary, .medium, .end);
    y.* += h;
}

/// One device list. The header row shows the section label, the current device and a
/// chevron. The device rows follow when the list is open.
fn deviceList(
    ui: *Ui, body: Rect, y: *f32, head_id: u32, base: u32,
    title: []const u8, items: []const audio_mod.Sink, open: bool,
) void {
    y.* += volume_layout.gap;
    const hr: Rect = .{ .x = body.x - 4, .y = y.*, .w = body.w + 8, .h = 34 };
    // An empty list has no rows to show, thus its header is not a button.
    if (items.len > 0) _ = ui.button(head_id, hr, theme.r_s);
    const tw = @min(ui.textWidth(title, theme.footnote, .medium), body.w / 2);
    const tr: Rect = .{ .x = body.x, .y = hr.y, .w = tw, .h = hr.h };
    ui.label(tr, title, theme.footnote, theme.text_tertiary, .medium, .start);
    var name: []const u8 = if (items.len == 0) i18n.t("surfaces.pages.no_device") else "";
    for (items) |*d| {
        if (d.default) name = d.displayName();
    }
    const nx = tr.x + tw + 10;
    const nr: Rect = .{ .x = nx, .y = hr.y, .w = hr.x + hr.w - 28 - nx, .h = hr.h };
    const fg = if (items.len == 0) theme.text_tertiary else theme.text_primary;
    ui.fitted(nr, name, theme.footnote, fg, .medium, .end);
    if (items.len > 0) {
        const chev: ui_mod.Icon = if (open) .chevron_up else .chevron_down;
        const cr: Rect = .{ .x = hr.x + hr.w - 22, .y = hr.y + 10, .w = 14, .h = 14 };
        ui.icon(cr, chev, theme.text_tertiary);
    }
    y.* += volume_layout.dev_row;
    if (open) drawAudioDevs(ui, body, y, base, items);
}

fn volume(p: *Popup, ui: *Ui, r: Rect) void {
    const a = &p.shell.audio;
    const body = header(ui, r, i18n.t("surfaces.pages.sound"));
    _ = headerGear(ui, r, 0x2010);

    const pct: []const u8 = if (!a.known)
        i18n.t("surfaces.pages.no_device")
    else if (a.muted)
        i18n.t("surfaces.pages.muted")
    else
        ui.fmt(
        "{d:.0}%", .{a.volume * 100},
    );
    const pr: Rect = .{ .x = body.x + 80, .y = r.y + pad, .w = body.w - 116, .h = 24 };
    const pc = if (a.muted) theme.text_tertiary else theme.text_secondary;
    ui.label(pr, pct, theme.body, pc, .medium, .end);
    const content_h = volumeContentHeight(a, &p.state);
    const view = beginScrollView(p, ui, r, body, content_h);
    var y = body.y;
    const mute_or_unk = a.muted or !a.known;
    const vol_ic: ui_mod.Icon = if (mute_or_unk) .volume_mute else if (a.volume < 0.34)
        .volume_low
    else
        .speaker;
    const vol_c = if (mute_or_unk) theme.text_tertiary else theme.text_primary;
    audioMasterCard(ui, body, &y, 46, 0x2002, 0x2001, vol_ic, vol_c, a.volume);
    if (a.source_n > 0 or a.mic_known) {
        y += 12;
        const mh: Rect = .{ .x = body.x, .y = y, .w = body.w - 60, .h = 18 };
        ui.label(
            mh,
            i18n.t("surfaces.pages.input"),
            theme.footnote,
            theme.text_tertiary,
            .medium,
            .start,
        );
        const mp = if (a.mic_muted) i18n.t("surfaces.pages.muted") else ui.fmt(
            "{d:.0}%",
            .{a.mic_volume * 100},
        );
        const mpr: Rect = .{ .x = body.x + body.w - 60, .y = y, .w = 60, .h = 18 };
        ui.label(mpr, mp, theme.caption, theme.text_tertiary, .medium, .end);
        y += 20;
        const mic_ic: ui_mod.Icon = if (a.mic_muted) .mic_off else .mic;
        const mic_c = if (a.mic_muted) theme.destructive else theme.text_primary;
        audioMasterCard(ui, body, &y, 44, 0x2004, 0x2003, mic_ic, mic_c, a.mic_volume);
    }

    // 3. Per-App Volume
    if (a.stream_n > 0) {
        y += 12;
        ui.label(
            .{ .x = body.x, .y = y, .w = body.w, .h = 18 },
            i18n.t("surfaces.pages.app_volume"),
            theme.footnote,
            theme.text_tertiary,
            .medium,
            .start,
        );
        y += 20;
        for (a.streams[0..a.stream_n], 0..) |*st, i| {
            const idx: u32 = @intCast(i);
            const scard: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 52 };
            ui.card(0, scard, theme.r_s);
            const smute: Rect = .{ .x = scard.x + 9, .y = scard.y + 3, .w = 26, .h = 26 };
            _ = ui.button(0x2280 + idx, smute, 6);
            const st_ic: ui_mod.Icon = if (st.muted) .volume_mute else .speaker;
            const st_col = if (st.muted) theme.text_tertiary else theme.accent;
            ui.icon(ui_mod.centered(smute, 18, 18), st_ic, st_col);
            const title = if (st.media.len > 0 and !st.media.eqlStr(st.app.slice()))
                ui.fmt("{s} · {s}", .{ st.app.slice(), st.media.slice() })
            else
                st.app.slice();
            const tcol = if (st.muted) theme.text_tertiary else theme.text_primary;
            ui.fitted(
                .{ .x = scard.x + 40, .y = scard.y + 5, .w = scard.w - 98, .h = 20 },
                title,
                theme.footnote,
                tcol,
                .medium,
                .start,
            );
            ui.label(
                .{ .x = scard.x + scard.w - 56, .y = scard.y + 5, .w = 42, .h = 20 },
                if (st.muted) @as(
                    []const u8,
                    i18n.t("surfaces.pages.muted"),
                ) else ui.fmt("{d:.0}%", .{st.volume * 100}),
                theme.caption,
                theme.text_secondary,
                .medium,
                .end,
            );
            ui.slider(0x2200 + idx, streamSliderRect(scard), st.volume);
            y += 56;
        }
    }

    // 4. Output and input device lists. A click on a header opens or closes its list.
    const out_t = i18n.t("surfaces.pages.output_devices");
    const outs = a.sinks[0..a.sink_n];
    deviceList(ui, body, &y, 0x2020, 0x2100, out_t, outs, p.state.vol_out_open);
    if (a.source_n > 0) {
        const in_t = i18n.t("surfaces.pages.input_devices");
        const ins = a.sources[0..a.source_n];
        deviceList(ui, body, &y, 0x2021, 0x2180, in_t, ins, p.state.vol_in_open);
    }

    ui.pop();
    ui.pop();
    ui.scrollbar(view, content_h, p.state.scroll_y);
}

// --- network (Rich Network Telemetry) ---------------------------------------

fn drawAudioDevs(ui: *Ui, body: Rect, y: *f32, base: u32, items: []const audio_mod.Sink) void {
    for (items, 0..) |*d, i| {
        const sr: Rect = .{ .x = body.x - 4, .y = y.*, .w = body.w + 8, .h = 34 };
        _ = ui.button(base + @as(u32, @intCast(i)), sr, theme.r_s);
        if (d.default) {
            ui.icon(.{ .x = sr.x + 8, .y = sr.y + 9, .w = 16, .h = 16 }, .check, theme.accent);
        }
        const fg = if (d.default) theme.text_primary else theme.text_secondary;
        const lr: Rect = .{ .x = sr.x + 30, .y = sr.y, .w = sr.w - 38, .h = sr.h };
        const wt: ui_mod.Weight = if (d.default) .medium else .regular;
        ui.fitted(lr, d.displayName(), theme.body, fg, wt, .start);
        y.* += volume_layout.dev_row;
    }
}

fn telemetryRowCount(n: *const net_mod.Net) usize {
    if (n.kind == .none and n.vpn_dev.len == 0) return 0;
    var count: usize = 0;
    if (n.device.len > 0 or n.hwaddr.len > 0) count += 1;
    if (n.ip.len > 0) count += 1;
    if (n.gateway.len > 0 or n.dns.len > 0) count += 1;
    if (n.ipv6.len > 0) count += 1;
    if (n.vpn_dev.len > 0 and n.vpn_ip.len > 0) count += 1;
    if (n.kind != .none) count += 1; // public IP row
    return count;
}

fn networkContentHeight(n: *const net_mod.Net) f32 {
    var h: f32 = if (n.kind != .none) 72 else 54;
    const rows = telemetryRowCount(n);
    if (rows > 0) h += 10 + 12 + @as(f32, @floatFromInt(rows)) * 30;
    if (n.wifi_enabled) {
        h += 12 + 24; // Wi-Fi header
        if (n.kind == .ethernet and n.ap_n == 0 and !n.scanning) {
            h += 42;
        } else if (n.ap_n == 0) {
            h += 34;
        } else {
            h += @as(f32, @floatFromInt(@min(n.ap_n, 8))) * 42;
        }
    }
    return h + pad - view_inset;
}

fn drawTelemetryRow(p: *Popup, ui: *Ui, r: Rect, id: u32, key: []const u8, val: []const u8, right_reserve: f32) void {
    const hovered = ui.button(id, r, theme.r_xs);
    const now_ns = loop.nowNs();
    const copied = p.state.copied_id == id and now_ns < p.state.copied_until_ns;
    ui.label(.{ .x = r.x + 8, .y = r.y, .w = 88, .h = r.h }, key, theme.caption, theme.text_tertiary, .medium, .start);
    const val_x = r.x + 98;
    const val_w = @max(40, r.w - 106 - right_reserve - (if (copied) @as(f32, 46) else if (hovered) @as(f32, 18) else 0));
    ui.fitted(.{ .x = val_x, .y = r.y, .w = val_w, .h = r.h }, val, theme.footnote, theme.text_primary, .regular, .end);
    if (copied) {
        const badge: Rect = .{ .x = r.x + r.w - right_reserve - 46, .y = r.y + 6, .w = 40, .h = 18 };
        ui.box(0, badge, 9, theme.alpha(theme.success, 0.22));
        ui.label(badge, i18n.t("surfaces.pages.copied"), 10, theme.success, .bold, .center);
    } else if (hovered) {
        ui.icon(.{ .x = r.x + r.w - right_reserve - 18, .y = r.y + 8, .w = 13, .h = 13 }, .copy, theme.text_secondary);
    }
}

fn beginScrollView(p: *Popup, ui: *Ui, r: Rect, body: Rect, content_h: f32) Rect {
    const view: Rect = .{ .x = r.x, .y = body.y, .w = r.w, .h = r.h - (body.y - r.y) - view_inset };
    p.state.scroll_y = std.math.clamp(p.state.scroll_y, 0, @max(@as(f32, 0), content_h - view.h));
    ui.push(0, .{ .clip = .{ .rect = view } });
    ui.push(0, .{ .transform = .{ 1, 0, 0, 1, 0, -p.state.scroll_y } });
    return view;
}

fn drawTelemetryItem(
    p: *Popup, ui: *Ui, rx: f32, ry: *f32, rw: f32,
    id: u32, key: []const u8, val: []const u8, right_reserve: f32,
) void {
    drawTelemetryRow(p, ui, .{ .x = rx, .y = ry.*, .w = rw, .h = 30 }, id, key, val, right_reserve);
    ry.* += 30;
}

fn network(p: *Popup, ui: *Ui, r: Rect) void {
    const n = &p.shell.net;
    const body = header(ui, r, i18n.t("surfaces.pages.network"));

    const gear = headerGear(ui, r, 0x3010);

    const tr: Rect = .{ .x = gear.x - 48, .y = r.y + pad, .w = 44, .h = 24 };
    ui.toggle(0x3001, tr, n.wifi_enabled);
    ui.label(.{ .x = tr.x - 56, .y = tr.y, .w = 50, .h = 24 }, "Wi-Fi", theme.footnote, theme.text_secondary, .medium, .end);

    const content_h = networkContentHeight(n);
    const view = beginScrollView(p, ui, r, body, content_h);
    var y = body.y;

    // 1. Active Connection Hero Card
    const hero_h: f32 = if (n.kind != .none) 72 else 54;
    const cur: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = hero_h };
    ui.card(0, cur, theme.r_m);
    const icon: ui_mod.Icon = switch (n.kind) {
        .ethernet => .ethernet,
        .wifi => .wifi,
        .none => .wifi_off,
    };
    const badge: Rect = .{ .x = cur.x + 12, .y = cur.y + (if (n.kind != .none) @as(f32, 12) else 9), .w = 36, .h = 36 };
    ui.box(0, badge, 10, if (n.kind == .none) theme.card else theme.alpha(theme.accent, 0.16));
    const hero_ic = if (n.kind == .none) theme.text_tertiary else theme.accent;
    ui.icon(ui_mod.centered(badge, 22, 22), icon, hero_ic);

    const status: []const u8 = if (!n.known)
        i18n.t("surfaces.pages.no_nm")
    else if (n.kind == .none)
        i18n.t("surfaces.pages.not_connected")
    else
        n.connection.slice();
    const st_r: Rect = .{ .x = cur.x + 56, .y = cur.y + 8, .w = cur.w - 134, .h = 20 };
    ui.fitted(st_r, status, theme.body, theme.text_primary, .bold, .start);
    const sub: []const u8 = switch (n.kind) {
        .ethernet => if (n.device.len > 0 and n.link_speed.len > 0)
            i18n.fmt(
                ui,
                "surfaces.pages.wired_dev_speed",
                .{ n.device.slice(), n.link_speed.slice() },
            )
        else if (n.device.len > 0)
            i18n.fmt(ui, "surfaces.pages.wired_dev", .{n.device.slice()})
        else
            i18n.t("surfaces.pages.wired"),
        .wifi => if (n.device.len > 0)
            i18n.fmt(ui, "surfaces.pages.wireless_dev", .{ n.device.slice(), n.signal })
        else
            i18n.fmt(ui, "surfaces.pages.wireless_signal", .{n.signal}),
        .none => if (n.status.len > 0) n.status.slice() else i18n.t("surfaces.pages.offline"),
    };
    ui.fitted(.{ .x = cur.x + 56, .y = cur.y + 28, .w = cur.w - 134, .h = 16 }, sub, theme.caption, theme.text_secondary, .regular, .start);

    if (n.kind != .none) {
        const dr: Rect = .{ .x = cur.x + cur.w - 68, .y = cur.y + 12, .w = 56, .h = 26 };
        ui.card(0x3002, dr, theme.r_s);
        ui.label(
            dr,
            i18n.t("surfaces.pages.disconnect"),
            theme.caption,
            theme.text_primary,
            .medium,
            .center,
        );

        const rate_line = ui.fmt("↓ {s}    ↑ {s}", .{ formatRate(ui, n.rx_bps), formatRate(ui, n.tx_bps) });
        ui.label(.{ .x = cur.x + 56, .y = cur.y + 48, .w = cur.w - 68, .h = 18 }, rate_line, theme.caption, theme.accent, .medium, .start);
    }
    y += hero_h;

    // 2. Structured Glass Telemetry Card
    const rows = telemetryRowCount(n);
    if (rows > 0) {
        y += 10;
        const card_h: f32 = 12 + @as(f32, @floatFromInt(rows)) * 30;
        const tc: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = card_h };
        ui.card(0, tc, theme.r_m);
        var ry = tc.y + 6;
        const rx = tc.x + 4;
        const rw = tc.w - 8;

        if (n.device.len > 0 or n.hwaddr.len > 0) {
            const dev_mac: []const u8 = if (n.device.len > 0 and n.hwaddr.len > 0)
                ui.fmt("{s} · {s}", .{ n.device.slice(), n.hwaddr.slice() })
            else if (n.hwaddr.len > 0) n.hwaddr.slice() else n.device.slice();
            drawTelemetryItem(
                p,
                ui,
                rx,
                &ry,
                rw,
                0x3201,
                i18n.t("surfaces.pages.interface_mac"),
                dev_mac,
                0,
            );
        }
        if (n.ip.len > 0) drawTelemetryItem(
            p,
            ui,
            rx,
            &ry,
            rw,
            0x3202,
            i18n.t("surfaces.pages.local_ipv4"),
            n.ip.slice(),
            0,
        );
        if (n.gateway.len > 0 or n.dns.len > 0) {
            const gw_dns: []const u8 = if (n.gateway.len > 0 and n.dns.len > 0)
                ui.fmt("{s} · DNS {s}", .{ n.gateway.slice(), n.dns.slice() })
            else if (n.gateway.len > 0) n.gateway.slice() else ui.fmt("DNS {s}", .{n.dns.slice()});
            drawTelemetryItem(
                p,
                ui,
                rx,
                &ry,
                rw,
                0x3203,
                i18n.t("surfaces.pages.gateway_dns"),
                gw_dns,
                0,
            );
        }
        if (n.ipv6.len > 0)
            drawTelemetryItem(p, ui, rx, &ry, rw, 0x3204, "IPv6", n.ipv6.slice(), 0);
        if (n.vpn_dev.len > 0 and n.vpn_ip.len > 0) {
            const vpn_ip = std.mem.sliceTo(n.vpn_ip.slice(), '/');
            const vpn_val = ui.fmt("{s} · {s}", .{ n.vpn_dev.slice(), vpn_ip });
            drawTelemetryItem(p, ui, rx, &ry, rw, 0x3205, i18n.t("surfaces.pages.vpn"), vpn_val, 0);
        }
        if (n.kind != .none) {
            const pub_val: []const u8 = if (n.public_fetching and n.public_ip.len == 0)
                i18n.t("surfaces.pages.public_ip_loading")
            else if (n.public_ip.len == 0)
                i18n.t("surfaces.pages.public_ip_hint")
            else if (n.public_masked) "•••.•••.•••.•••" else n.public_ip.slice();
            drawTelemetryRow(
                p,
                ui,
                .{
                    .x = rx,
                    .y = ry,
                    .w = rw,
                    .h = 30,
                },
                0x3206,
                i18n.t("surfaces.pages.public_ip"),
                pub_val,
                54,
            );
            // Eye mask toggle + refresh buttons (registered AFTER row hit so they win hit test)
            const eye_r: Rect = .{ .x = rx + rw - 52, .y = ry + 3, .w = 24, .h = 24 };
            const ref_r: Rect = .{ .x = rx + rw - 26, .y = ry + 3, .w = 24, .h = 24 };
            _ = ui.button(0x3207, eye_r, 6);
            ui.icon(ui_mod.centered(eye_r, 14, 14), if (n.public_masked) .eye_off else .eye, theme.text_secondary);
            _ = ui.button(0x3208, ref_r, 6);
            ui.icon(ui_mod.centered(ref_r, 13, 13), .restart, if (n.public_fetching) theme.accent else theme.text_secondary);
        }
        y += card_h;
    }

    // 3. Wi-Fi AP section (hidden when Wi-Fi is disabled)
    if (n.wifi_enabled) {
        y += 12;
        const w_hdr = if (n.scanning)
            i18n.t("surfaces.pages.wifi_scanning")
        else
            i18n.t("surfaces.pages.wifi_title");
        const w_r: Rect = .{ .x = body.x, .y = y, .w = body.w - 72, .h = 20 };
        ui.label(w_r, w_hdr, theme.footnote, theme.text_tertiary, .medium, .start);
        const scan_r: Rect = .{ .x = body.x + body.w - 58, .y = y - 2, .w = 58, .h = 22 };
        _ = ui.button(0x3003, scan_r, 6);
        const sl = if (n.scanning)
            i18n.t("surfaces.pages.wifi_scanning_short")
        else
            i18n.t("surfaces.common.refresh");
        ui.label(scan_r, sl, theme.caption, theme.accent, .medium, .center);
        y += 24;

        if (n.kind == .ethernet and n.ap_n == 0 and !n.scanning) {
            const wired: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 38 };
            ui.card(0, wired, theme.r_s);
            const eir: Rect = .{ .x = wired.x + 12, .y = wired.y + 11, .w = 16, .h = 16 };
            ui.icon(eir, .ethernet, theme.text_secondary);
            const elr: Rect = .{ .x = wired.x + 36, .y = wired.y, .w = wired.w - 48, .h = wired.h };
            ui.label(
                elr,
                i18n.t("surfaces.pages.wired_in_use"),
                theme.footnote,
                theme.text_secondary,
                .regular,
                .start,
            );
        } else if (n.ap_n == 0) {
            const em = if (n.scanning)
                i18n.t("surfaces.pages.wifi_searching")
            else
                i18n.t("surfaces.pages.wifi_none");
            const er: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 32 };
            ui.label(er, em, theme.footnote, theme.text_tertiary, .regular, .start);
        } else {
            for (n.aps[0..@min(n.ap_n, 8)], 0..) |*ap, i| {
                const ar: Rect = .{ .x = body.x - 4, .y = y, .w = body.w + 8, .h = 38 };
                _ = ui.button(0x3100 + @as(u32, @intCast(i)), ar, theme.r_s);
                const strength: f32 = @as(f32, @floatFromInt(ap.signal)) / 100;
                const ic = if (ap.active) theme.accent else theme.text_primary;
                const wir: Rect = .{ .x = ar.x + 8, .y = ar.y + 9, .w = 20, .h = 20 };
                ui.icon(wir, .wifi, theme.alpha(ic, 0.35 + 0.65 * strength));
                const nr: Rect = .{ .x = ar.x + 34, .y = ar.y, .w = ar.w - 92, .h = ar.h };
                const wt: ui_mod.Weight = if (ap.active) .bold else .regular;
                ui.fitted(nr, ap.name(), theme.body, ic, wt, .start);
                const sr: Rect = .{ .x = ar.x + ar.w - 60, .y = ar.y, .w = 32, .h = ar.h };
                const stxt = ui.fmt("{d}%", .{ap.signal});
                ui.label(sr, stxt, theme.caption, theme.text_tertiary, .regular, .end);
                if (ap.secure) {
                    const lr: Rect = .{ .x = ar.x + ar.w - 22, .y = ar.y + 12, .w = 14, .h = 14 };
                    ui.icon(lr, .lock, theme.text_tertiary);
                }
                y += 42;
            }
        }
    }

    ui.pop();
    ui.pop();
    ui.scrollbar(view, content_h, p.state.scroll_y);
}

// --- notifications ----------------------------------------------------------

fn notifications(p: *Popup, ui: *Ui, r: Rect) void {
    const sh = p.shell;
    const body = header(ui, r, i18n.t("surfaces.notes.title"));
    const tr: Rect = .{ .x = body.x + body.w - 44, .y = r.y + pad, .w = 44, .h = 24 };
    ui.toggle(0x4002, tr, sh.notes.dnd);
    ui.label(
        .{ .x = tr.x - 80, .y = tr.y, .w = 72, .h = 24 },
        i18n.t("surfaces.pages.dnd"),
        theme.footnote,
        theme.text_secondary,
        .medium,
        .end,
    );
    const items = sh.notes.items.items;
    if (items.len == 0) {
        ui.icon(ui_mod.centered(.{ .x = body.x, .y = body.y, .w = body.w, .h = body.h - 20 }, 28, 28), .bell, theme.text_tertiary);
        ui.label(
            .{ .x = body.x, .y = body.y + body.h - 30, .w = body.w, .h = 20 },
            i18n.t("surfaces.notes.empty"),
            theme.body,
            theme.text_tertiary,
            .regular,
            .center,
        );
        return;
    }
    const clear: Rect = .{ .x = r.x + r.w - pad - 80, .y = r.y + r.h - pad - 28, .w = 80, .h = 28 };
    var y = body.y;
    for (items, 0..) |*note, i| {
        const h = noteHeight(note);
        if (y + h > clear.y - 6) break;
        const n: u32 = @intCast(i);
        noteCard(ui, sh, .{ .x = body.x, .y = y, .w = body.w, .h = h }, note, 0x4100 + n, 0x4200 + n, 0x4300 + n * 8);
        y += h + 8;
    }
    ui.card(0x4001, clear, theme.r_s);
    ui.label(
        clear,
        i18n.t("surfaces.notes.clear_all"),
        theme.footnote,
        theme.text_primary,
        .medium,
        .center,
    );
}

/// Card height of a notification: 76, plus a row for its action buttons.
pub fn noteHeight(note: *const notes_mod.Note) f32 {
    for (note.actions) |a| if (!std.mem.eql(u8, a.key, "default")) return 108;
    return 76;
}

fn notesHeight(sh: *Shell) f32 {
    var h: f32 = 0;
    for (sh.notes.items.items) |*note| h += noteHeight(note) + 8;
    return @max(h, 84);
}

/// A notification card: picture, application, time, summary, body, close
/// button and action buttons (ids action_base + index in note.actions).
pub fn noteCard(ui: *Ui, sh: *Shell, r: Rect, note: *const notes_mod.Note, close_id: u32, body_id: u32, action_base: u32) void {
    ui.card(body_id, r, theme.r_m);
    if (note.urgency == .critical) ui.box(0, .{ .x = r.x, .y = r.y + 12, .w = 3, .h = r.h - 24 }, 1.5, theme.destructive);
    var tx = r.x + 12;
    if (noteicon.has(sh, note)) {
        noteicon.draw(sh, ui, note, .{ .x = r.x + 12, .y = r.y + 20, .w = 36, .h = 36 });
        tx = r.x + 58;
    }
    const tw = r.x + r.w - 12 - tx;
    ui.fitted(.{ .x = tx, .y = r.y + 8, .w = tw - 98, .h = 16 }, note.app, theme.caption, theme.text_tertiary, .medium, .start);
    ui.label(.{ .x = r.x + r.w - 104, .y = r.y + 8, .w = 64, .h = 16 }, ago(ui, note.time_s), theme.caption, theme.text_tertiary, .regular, .end);
    ui.fitted(.{ .x = tx, .y = r.y + 26, .w = tw, .h = 20 }, note.summary, theme.body, theme.text_primary, .bold, .start);
    ui.fitted(.{ .x = tx, .y = r.y + 48, .w = tw, .h = 18 }, note.body, theme.footnote, theme.text_secondary, .regular, .start);
    const cr: Rect = .{ .x = r.x + r.w - 32, .y = r.y + 6, .w = 24, .h = 24 };
    _ = ui.button(close_id, cr, 12);
    ui.icon(ui_mod.centered(cr, 12, 12), .close, theme.text_secondary);
    if (r.h < 100) return;
    var ax = tx;
    for (note.actions, 0..) |a, k| {
        if (k >= 8 or std.mem.eql(u8, a.key, "default")) continue;
        const label = if (a.label.len > 0) a.label else a.key;
        const aw = @min(ui.textWidth(label, theme.footnote, .medium) + 24, r.x + r.w - 12 - ax);
        if (aw < 40) break;
        const ar: Rect = .{ .x = ax, .y = r.y + 74, .w = aw, .h = 24 };
        ui.box(0, ar, theme.r_s, theme.card);
        _ = ui.button(action_base + @as(u32, @intCast(k)), ar, theme.r_s);
        ui.fitted(ar, label, theme.footnote, theme.text_primary, .medium, .center);
        ax += aw + 6;
    }
}

// --- power (clean native desktop system menu) -------------------------------

fn powerHeight(p: *const Popup) f32 {
    const cfg = p.shell.config.current;
    const has_gh = config.githubHandle(cfg.profile.github.slice()).len > 0;
    const profile_h: f32 = if (has_gh) 76 else 48;
    const footer_h: f32 = if (cfg.power.mode == .confirm and p.state.confirm != .none)
        48
    else if (cfg.power.mode == .hold)
        22
    else
        0;
    return pad + profile_h + 19 + 188 + footer_h + pad;
}

fn powerActionLabel(a: Power) []const u8 {
    return switch (a) {
        .lock => i18n.t("surfaces.power.lock"),
        .sleep => i18n.t("surfaces.power.sleep"),
        .logout => i18n.t("surfaces.power.logout"),
        .reboot => i18n.t("surfaces.power.reboot"),
        .poweroff => i18n.t("surfaces.power.poweroff"),
        .none => "",
    };
}

fn powerActionTint(a: Power) zui.Color {
    return switch (a) {
        .poweroff => theme.destructive,
        else => theme.accent,
    };
}

fn power(p: *Popup, ui: *Ui, r: Rect) void {
    const cfg = p.shell.config.current;
    const gh_handle = config.githubHandle(cfg.profile.github.slice());
    const has_gh = gh_handle.len > 0;
    const body: Rect = .{ .x = r.x + pad, .y = r.y + pad, .w = r.w - 2 * pad, .h = r.h - 2 * pad };
    var y = body.y;

    const av_r: Rect = .{ .x = body.x + 2, .y = y + 6, .w = 36, .h = 36 };
    var drew_avatar = false;
    if (p.avatar) |img| {
        const key = ui.fmt("popup-avatar:{d}", .{p.avatar_gen});
        if (ui.canvas.atlas.pictureSize(key) == null) {
            ui.canvas.atlas.picture(key, .{
                .format = .rgba8, .width = img.width, .height = img.height, .bytes = img.pixels,
            }) catch {};
        }
        if (ui.canvas.atlas.pictureSize(key) != null) {
            if (ui.canvas.pictureUse(key) != null) {
                ui.scene.item(0, .{ .picture = .{
                    .key = key, .rect = av_r, .fit = .cover, .radii = @splat(18), .alpha = 1,
                } });
                drew_avatar = true;
            } else ui.retry = true;
        }
    }
    if (!drew_avatar) {
        ui.box(0, av_r, 18, theme.alpha(theme.accent, 0.16));
        ui.icon(ui_mod.centered(av_r, 18, 18), .user, theme.accent);
    }

    const raw_name = std.mem.trim(u8, cfg.profile.display_name.slice(), " \t");
    const display_name = if (raw_name.len > 0) raw_name else proc.env("USER", "User");
    const nr: Rect = .{ .x = body.x + 48, .y = y + 6, .w = body.w - 86, .h = 20 };
    const ur: Rect = .{ .x = body.x + 48, .y = y + 26, .w = body.w - 86, .h = 16 };
    ui.fitted(nr, display_name, theme.body, theme.text_primary, .bold, .start);
    ui.fitted(ur, formatUptime(ui), theme.caption, theme.text_tertiary, .regular, .start);

    const gear: Rect = .{ .x = body.x + body.w - 30, .y = y + 9, .w = 28, .h = 28 };
    _ = ui.button(0x5010, gear, theme.r_s);
    ui.icon(ui_mod.centered(gear, 15, 15), .settings, theme.text_secondary);

    if (has_gh) {
        const gh_lbl = ui.fmt("@{s}", .{gh_handle});
        const pw = @min(body.w - 52, ui.textWidth(gh_lbl, theme.caption, .medium) + 30);
        const pill: Rect = .{ .x = body.x + 48, .y = y + 48, .w = pw, .h = 22 };
        _ = ui.button(0x5011, pill, 11);
        ui.boxEdge(0, pill, 11, theme.clear, theme.outline);
        const gi: Rect = .{ .x = pill.x + 7, .y = pill.y + 4, .w = 13, .h = 13 };
        ui.icon(gi, .github, theme.text_secondary);
        const glr: Rect = .{ .x = pill.x + 24, .y = pill.y, .w = pill.w - 30, .h = pill.h };
        ui.fitted(glr, gh_lbl, theme.caption, theme.text_secondary, .medium, .start);
    }
    y += (if (has_gh) @as(f32, 76) else 48) + 10;

    ui.separator(.{ .x = body.x, .y = y, .w = body.w, .h = 1 });
    y += 9;

    const Row = struct { action: Power, icon: ui_mod.Icon, label: []const u8 };
    const rows = [_]Row{
        .{ .action = .lock, .icon = .lock, .label = i18n.t("surfaces.power.lock") },
        .{ .action = .sleep, .icon = .moon, .label = i18n.t("surfaces.power.sleep") },
        .{ .action = .logout, .icon = .logout, .label = i18n.t("surfaces.power.logout") },
        .{ .action = .reboot, .icon = .restart, .label = i18n.t("surfaces.power.reboot") },
        .{ .action = .poweroff, .icon = .power, .label = i18n.t("surfaces.power.poweroff") },
    };
    const now_ns = loop.nowNs();
    const hold_ms: f32 = @floatFromInt(@max(@as(u16, 500), cfg.power.hold_ms));

    for (rows, 0..) |item, i| {
        const rr: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 36 };
        const id: u32 = 0x5000 + @as(u32, @intFromEnum(item.action));
        const danger = item.action == .poweroff;
        const tint = powerActionTint(item.action);
        const holding = cfg.power.mode == .hold and p.state.hold_action == item.action;
        const selected = cfg.power.mode == .confirm and p.state.confirm == item.action;
        const hov = ui.hover == id;

        if (holding or selected) {
            ui.box(0, rr, theme.r_s, theme.alpha(tint, 0.14));
            ui.hit(rr, id);
        } else {
            _ = ui.button(id, rr, theme.r_s);
        }

        var rem_txt: []const u8 = "";
        if (holding) {
            const ns_ms: f32 = @floatFromInt(std.time.ns_per_ms);
            const elapsed = @as(f32, @floatFromInt(now_ns -| p.state.hold_start_ns)) / ns_ms;
            const prog = std.math.clamp(elapsed / hold_ms, 0, 1);
            ui.push(0, .{ .clip = .{ .rect = rr, .radius = theme.r_s } });
            const fill_r: Rect = .{ .x = rr.x, .y = rr.y, .w = rr.w * prog, .h = rr.h };
            ui.box(0, fill_r, 0, theme.alpha(tint, 0.24));
            ui.pop();
            rem_txt = ui.fmt("{d:.1}s", .{@max(@as(f32, 0), (hold_ms * (1 - prog)) / 1000.0)});
        }

        const ic_col = if (danger and (hov or holding or selected))
            theme.destructive
        else if (holding or selected)
            tint
        else
            theme.text_secondary;
        const tx_col = if (danger and (hov or holding or selected))
            theme.destructive
        else
            theme.text_primary;
        ui.icon(.{ .x = rr.x + 10, .y = rr.y + 9, .w = 18, .h = 18 }, item.icon, ic_col);
        const lr: Rect = .{ .x = rr.x + 36, .y = rr.y, .w = rr.w - 86, .h = rr.h };
        ui.label(lr, item.label, theme.body, tx_col, .medium, .start);
        if (rem_txt.len > 0) {
            const rt: Rect = .{ .x = rr.x + rr.w - 50, .y = rr.y, .w = 40, .h = rr.h };
            ui.label(rt, rem_txt, theme.caption, tint, .bold, .end);
        }
        y += if (i + 1 < rows.len) @as(f32, 38) else 36;
    }

    if (cfg.power.mode == .confirm and p.state.confirm != .none) {
        y += 8;
        const bar_r: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 40 };
        const tint = powerActionTint(p.state.confirm);
        ui.boxEdge(0, bar_r, theme.r_s, theme.alpha(tint, 0.12), theme.alpha(tint, 0.45));
        const cr: Rect = .{ .x = bar_r.x + 10, .y = bar_r.y, .w = bar_r.w - 122, .h = bar_r.h };
        const clbl = i18n.fmt(ui, "surfaces.power.confirm_q", .{powerActionLabel(p.state.confirm)});
        ui.fitted(cr, clbl, theme.footnote, theme.text_primary, .bold, .start);
        const can_r: Rect = .{ .x = bar_r.x + bar_r.w - 108, .y = bar_r.y + 6, .w = 48, .h = 28 };
        const ok_r: Rect = .{ .x = bar_r.x + bar_r.w - 54, .y = bar_r.y + 6, .w = 48, .h = 28 };
        ui.card(0x5020, can_r, theme.r_xs);
        ui.label(
            can_r,
            i18n.t("surfaces.common.cancel"),
            theme.caption,
            theme.text_secondary,
            .medium,
            .center,
        );
        ui.box(0x5021 | 0x8000_0000, ok_r, theme.r_xs, tint);
        ui.hit(ok_r, 0x5021);
        ui.label(
            ok_r,
            i18n.t("surfaces.power.confirm"),
            theme.caption,
            theme.on_accent,
            .bold,
            .center,
        );
    } else if (cfg.power.mode == .hold) {
        const warn = now_ns < p.state.hold_hint_until_ns;
        const hint = i18n.fmt(ui, "surfaces.power.hold_hint", .{hold_ms / 1000.0});
        const hr: Rect = .{ .x = body.x, .y = y + 6, .w = body.w, .h = 16 };
        const hc = if (warn) theme.warning else theme.text_tertiary;
        ui.label(hr, hint, theme.caption, hc, if (warn) .medium else .regular, .center);
    }
}

fn runPower(p: *Popup, action: Power) void {
    const sh = p.shell;
    switch (action) {
        .none => {},
        .lock => sh.lockNow(),
        .logout => sh.power.start(.logout, false),
        .sleep => sh.power.start(.sleep, false),
        .reboot => sh.power.start(.reboot, false),
        .poweroff => sh.power.start(.poweroff, false),
    }
}

pub fn onHoldTick(p: *Popup) void {
    if (p.openPage() != .power or p.state.hold_action == .none) return;
    const cfg = p.shell.config.current.power;
    if (cfg.mode != .hold) {
        p.state.hold_action = .none;
        return;
    }
    const hold_ns: u64 = @as(u64, @max(@as(u16, 500), cfg.hold_ms)) * std.time.ns_per_ms;
    const elapsed = loop.nowNs() -| p.state.hold_start_ns;
    if (elapsed >= hold_ns) {
        const action = p.state.hold_action;
        p.state.hold_action = .none;
        p.hold_timer.cancel();
        p.close();
        runPower(p, action);
        return;
    }
    if (p.surface) |s| s.invalidate();
    p.hold_timer.after(16);
}

// --- tiling (COSMIC-aligned per-workspace + global layout switcher) ---------

fn focusedWorkspaceId(p: *const Popup) i64 {
    const snap = p.shell.comp.snapshot;
    for (snap.monitors) |m| if (m.focused) {
        if (m.activeWorkspace.id >= 1 and m.activeWorkspace.id <= 16) return m.activeWorkspace.id;
    };
    if (p.output) |o| {
        if (snap.monitor(o.nameText())) |m| {
            if (m.activeWorkspace.id >= 1 and m.activeWorkspace.id <= 16) return m.activeWorkspace.id;
        }
    }
    return 1;
}

fn tilingHeight(sh: *const Shell) f32 {
    const cp = @import("../compositor/api.zig").caps(sh.comp.driver);
    if (!cp.layouts) return pad + 32 + 34 + pad;
    const ctrl_rows: f32 = if (cp.window_float) 3 else 2;
    return pad + 32 + 30 + 10 + 36 + 12 + 10 + ctrl_rows * 38 + 30 + 34 + pad;
}

fn tilingPage(p: *Popup, ui: *Ui, r: Rect) void {
    const sh = p.shell;
    // Capability gate (plan 2.6): the rows of this page select a layout.
    const cp = @import("../compositor/api.zig").caps(sh.comp.driver);
    if (!cp.layouts) {
        const body = header(ui, r, i18n.t("surfaces.layout.title"));
        const row: Rect = .{ .x = body.x, .y = body.y, .w = body.w, .h = 34 };
        ui.label(
            row,
            i18n.t("surfaces.layout.scrolling"),
            theme.body,
            theme.text_secondary,
            .regular,
            .start,
        );
        return;
    }
    const hcfg = sh.config.current.hyprland;
    const ws_id = focusedWorkspaceId(p);
    const ws_idx: usize = @intCast(std.math.clamp(ws_id, 1, 16) - 1);
    const ws_override = sh.ws_modes[ws_idx];
    const eff_mode = sh.workspaceMode(ws_id);

    const body = header(ui, r, i18n.t("surfaces.layout.title"));
    const gr = headerGear(ui, r, 0x7010);
    if (ws_override != null) {
        const follow = i18n.t("surfaces.layout.follow_default");
        const fw = @min(ui.textWidth(follow, theme.caption, .medium) + 16, body.w * 0.5);
        const rr: Rect = .{ .x = gr.x - 6 - fw, .y = gr.y + 3, .w = fw, .h = 24 };
        _ = ui.button(0x7008, rr, theme.r_xs);
        ui.fitted(ui_mod.insetXY(rr, 8, 0), follow, theme.caption, theme.accent, .medium, .center);
    }

    var y = body.y;
    const cur_r: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 30 };
    const ws_lbl = i18n.fmt(ui, "surfaces.layout.current_ws", .{ws_id});
    const badge_txt: []const u8 = if (ws_override != null)
        i18n.t("surfaces.layout.custom_rule")
    else
        i18n.t("surfaces.layout.follow_default");
    // The badge is as wide as its text; the workspace label gets the rest of the row.
    const bw = @min(ui.textWidth(badge_txt, theme.caption, .medium) + 16, cur_r.w * 0.5);
    const badge_r: Rect = .{ .x = cur_r.x + cur_r.w - bw, .y = cur_r.y + 4, .w = bw, .h = 22 };
    const wl: Rect = .{ .x = cur_r.x + 2, .y = cur_r.y, .w = cur_r.w - bw - 10, .h = cur_r.h };
    ui.fitted(wl, ws_lbl, theme.footnote, theme.text_primary, .bold, .start);
    const badge_bg = if (ws_override != null) theme.alpha(theme.accent, 0.16) else theme.card;
    const badge_fg = if (ws_override != null) theme.accent else theme.text_secondary;
    ui.box(0, badge_r, theme.r_xs, badge_bg);
    const badge_l = ui_mod.insetXY(badge_r, 8, 0);
    ui.fitted(badge_l, badge_txt, theme.caption, badge_fg, .medium, .center);
    y += 30 + 10;

    // The mode of this workspace: the same segmented choice as in the settings program.
    const modes = [_]config.LayoutMode{ .tile, .scroll, .float };
    const mode_lbls = [_][]const u8{
        i18n.t("surfaces.layout.tiling"),
        i18n.t("surfaces.layout.scrolling"),
        i18n.t("surfaces.layout.floating"),
    };
    const mode_icons = [_]ui_mod.Icon{ .tiling, .layout_scroll, .layout_float };
    const mode_lbls2 = [_][]const u8{
        i18n.t("surfaces.layout.tiling"),
        i18n.t("surfaces.layout.floating"),
    };
    const mode_icons2 = [_]ui_mod.Icon{ .tiling, .layout_float };
    const seg_r: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 36 };
    if (cp.layout_scroll) {
        const mode_i = std.mem.indexOfScalar(config.LayoutMode, &modes, eff_mode);
        widgets.segmentedFill(ui, 0x7001, seg_r, &mode_lbls, &mode_icons, mode_i);
    } else {
        const mode_i: ?usize = if (eff_mode == .float) 1 else 0;
        widgets.segmentedFill(ui, 0x7001, seg_r, &mode_lbls2, &mode_icons2, mode_i);
    }
    y += 36 + 12;

    ui.separator(.{ .x = body.x, .y = y, .w = body.w, .h = 1 });
    y += 9;

    if (cp.window_float) {
        const active_cl = sh.comp.snapshot.activeClient();
        const r1: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 34 };
        const l1: Rect = .{ .x = r1.x, .y = r1.y, .w = r1.w - 52, .h = r1.h };
        ui.label(
            l1,
            i18n.t("surfaces.layout.float_window"),
            theme.body,
            theme.text_primary,
            .medium,
            .start,
        );
        const t1: Rect = .{ .x = r1.x + r1.w - 44, .y = r1.y + 3, .w = 44, .h = 28 };
        ui.toggle(0x7004, t1, if (active_cl) |cl| cl.floating else false);
        y += 38;
    }

    const r2: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 34 };
    const l2: Rect = .{ .x = r2.x, .y = r2.y, .w = r2.w - 52, .h = r2.h };
    ui.label(
        l2,
        i18n.t("surfaces.layout.active_border"),
        theme.body,
        theme.text_primary,
        .medium,
        .start,
    );
    const t2: Rect = .{ .x = r2.x + r2.w - 44, .y = r2.y + 3, .w = 44, .h = 28 };
    const border_on = if (sh.comp.driver == .cosmic)
        hcfg.border_size > 0
    else
        hcfg.border_preset != .glass;
    ui.toggle(0x7005, t2, border_on);
    y += 38;

    const r3: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 34 };
    const l3: Rect = .{ .x = r3.x, .y = r3.y, .w = r3.w - 116, .h = r3.h };
    ui.label(l3, i18n.t("surfaces.layout.gaps"), theme.body, theme.text_primary, .medium, .start);
    const minus_r: Rect = .{ .x = r3.x + r3.w - 104, .y = r3.y + 3, .w = 26, .h = 26 };
    const plus_r: Rect = .{ .x = r3.x + r3.w - 26, .y = r3.y + 3, .w = 26, .h = 26 };
    ui.card(0x7006, minus_r, theme.r_xs);
    ui.icon(ui_mod.centered(minus_r, 13, 13), .minus, theme.text_primary);
    const glr: Rect = .{ .x = minus_r.x + 26, .y = r3.y, .w = 52, .h = r3.h };
    const gtxt = ui.fmt("{d} px", .{hcfg.gaps_in});
    ui.label(glr, gtxt, theme.footnote, theme.text_secondary, .medium, .center);
    ui.card(0x7007, plus_r, theme.r_xs);
    ui.icon(ui_mod.centered(plus_r, 13, 13), .plus, theme.text_primary);
    y += 38;

    const r4: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 26 };
    const def_lbl = i18n.t("surfaces.layout.default");
    ui.label(r4, def_lbl, theme.body, theme.text_primary, .medium, .start);
    y += 30;
    // The default layout for all workspaces: the same choice in its own full-width row.
    const def_r: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 34 };
    if (cp.layout_scroll) {
        const def_i = std.mem.indexOfScalar(config.LayoutMode, &modes, sh.layout_mode);
        widgets.segmentedFill(ui, 0x7021, def_r, &mode_lbls, &.{}, def_i);
    } else {
        const def_i: ?usize = if (sh.layout_mode == .float) 1 else 0;
        widgets.segmentedFill(ui, 0x7021, def_r, &mode_lbls2, &.{}, def_i);
    }
}

// --- ime (Fcitx5 quick switcher) --------------------------------------------

fn imeHeight(sh: *const Shell) f32 {
    const list_h = @max(@as(f32, 34), @as(f32, @floatFromInt(sh.kimpanel.im_n)) * 36);
    return pad + 32 + 36 + 10 + list_h + pad;
}

fn imePage(p: *Popup, ui: *Ui, r: Rect) void {
    const kp = &p.shell.kimpanel;
    const body = header(ui, r, i18n.t("surfaces.ime_page.title"));
    _ = headerGear(ui, r, 0x9010);
    var y = body.y;

    const tog: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 36 };
    ui.card(0x9001, tog, theme.r_s);
    ui.icon(.{ .x = tog.x + 10, .y = tog.y + 9, .w = 18, .h = 18 }, .globe, theme.accent);
    const tl: Rect = .{ .x = tog.x + 34, .y = tog.y, .w = tog.w - 86, .h = tog.h };
    ui.label(
        tl,
        i18n.t("surfaces.ime_page.switch"),
        theme.body,
        theme.text_primary,
        .medium,
        .start,
    );
    const br: Rect = .{ .x = tog.x + tog.w - 50, .y = tog.y, .w = 40, .h = tog.h };
    ui.label(br, kp.shortBadge(), theme.caption, theme.accent, .bold, .end);
    y += 36 + 10;

    if (kp.im_n == 0) {
        const er: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 34 };
        ui.label(
            er,
            i18n.t("surfaces.ime_page.none"),
            theme.footnote,
            theme.text_tertiary,
            .regular,
            .center,
        );
        return;
    }
    for (kp.ims[0..kp.im_n], 0..) |*ent, i| {
        const rr: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = 34 };
        const id: u32 = 0x9100 + @as(u32, @intCast(i));
        const active = kp.current_im.eql(ent.id);
        if (active) {
            ui.box(0, rr, theme.r_s, theme.alpha(theme.accent, 0.14));
            ui.hit(rr, id);
        } else {
            _ = ui.button(id, rr, theme.r_s);
        }
        const icon_r: Rect = .{ .x = rr.x + 10, .y = rr.y + 8, .w = 18, .h = 18 };
        const nr: Rect = .{ .x = rr.x + 34, .y = rr.y, .w = rr.w - 66, .h = rr.h };
        const tc = if (active) theme.accent else theme.text_primary;
        p.shell.icons.drawIm(
            &p.shell.tray.overrides,
            p.shell.gpa,
            ui,
            ent.icon.slice(),
            ent.id.slice(),
            icon_r,
            ent.name.slice(),
            tc,
        );
        ui.fitted(nr, ent.name.slice(), theme.body, tc, if (active) .bold else .regular, .start);
        if (active) {
            const ck: Rect = .{ .x = rr.x + rr.w - 24, .y = rr.y + 10, .w = 14, .h = 14 };
            ui.icon(ck, .check, theme.accent);
        }
        y += 36;
    }
}

// --- input ------------------------------------------------------------------

fn isSliderId(id: u32) bool {
    return id == 0x2001 or id == 0x2003 or (id >= 0x2200 and id < 0x2210);
}

pub fn press(p: *Popup, id: u32, right: bool, at: [2]f32) void {
    if (right) return;
    if (id == ui_mod.id_scrollbar or isSliderId(id)) {
        p.state.drag_id = id;
        return drag(p, id, at);
    }
    if (p.page == .power and p.shell.config.current.power.mode == .hold and
        id >= 0x5002 and id <= 0x5005)
    {
        p.state.hold_action = @enumFromInt(id - 0x5000);
        p.state.hold_start_ns = loop.nowNs();
        p.hold_timer.after(16);
    }
}

pub fn drag(p: *Popup, id: u32, at: [2]f32) void {
    if (p.state.drag_id == 0 or p.state.drag_id != id) return;
    const r = p.glassRect();
    if (id == ui_mod.id_scrollbar) {
        const ch: f32 = switch (p.page) {
            .volume => volumeContentHeight(&p.shell.audio, &p.state),
            .network => networkContentHeight(&p.shell.net),
            else => 0,
        };
        p.state.scroll_y = p.state.sbar.drag(
            !p.state.sbar.active, r.y + pad + 32, r.h - pad - 36, ch, p.state.scroll_y, at[1],
        );
        if (p.surface) |s| s.invalidate();
        return;
    }
    const card_rect: Rect = .{ .x = r.x + pad, .y = 0, .w = r.w - 2 * pad, .h = 46 };
    if (id == 0x2001 or id == 0x2003) {
        const v = ui_mod.sliderValue(masterSliderRect(card_rect), at[0]);
        if (id == 0x2001) p.shell.audio.set(v) else p.shell.audio.setMic(v);
    } else if (id >= 0x2200 and id < 0x2210) {
        const idx = id - 0x2200;
        if (idx < p.shell.audio.stream_n) {
            const v = ui_mod.sliderValue(streamSliderRect(card_rect), at[0]);
            p.shell.audio.setStreamVolume(p.shell.audio.streams[idx].id, v);
        }
    }
    if (p.surface) |s| s.invalidate();
    p.shell.invalidateBars();
}

pub fn cancel(p: *Popup) void {
    p.state.drag_id = 0; p.state.sbar.active = false;
    if (p.state.hold_action != .none) { p.state.hold_action = .none; p.hold_timer.cancel(); }
}

pub fn release(p: *Popup, id: u32, right: bool) void {
    const sb = p.state.sbar.active;
    p.state.drag_id = 0; p.state.sbar.active = false;
    if (sb) return;
    if (p.state.hold_action != .none) {
        p.state.hold_action = .none;
        p.hold_timer.cancel();
        p.state.hold_hint_until_ns = loop.nowNs() + 2_200 * std.time.ns_per_ms;
        return;
    }
    if (id != 0) click(p, id, right);
}

fn copyTelemetry(p: *Popup, id: u32, text: []const u8) void {
    if (text.len == 0) return;
    p.shell.clipboard.setText(text);
    p.state.copied_id = id;
    p.state.copied_until_ns = loop.nowNs() + 1_500 * std.time.ns_per_ms;
}

pub fn click(p: *Popup, id: u32, right: bool) void {
    const sh = p.shell;
    if (p.page == .power and id != 0x5021 and id != 0x5001 and !(id >= 0x5002 and id <= 0x5005)) {
        if (p.state.confirm != .none) {
            p.state.confirm = .none;
            p.relayout();
        }
    }
    switch (id) {
        0x1001 => p.state.month_shift -= 1,
        0x1002 => p.state.month_shift += 1,
        0x1003 => p.state.month_shift = 0,
        0x1005, 0x4002 => sh.notes.toggleDnd(),
        0x1010, 0x6001 => sh.media.control("previous"),
        0x1011, 0x6002 => sh.media.control("play-pause"),
        0x1012, 0x6003 => sh.media.control("next"),
        // Volume
        0x2002 => sh.audio.toggleMute(),
        0x2004 => sh.audio.toggleMicMute(),
        // A click on a device list header opens or closes that list.
        0x2020, 0x2021 => {
            const open = if (id == 0x2020) &p.state.vol_out_open else &p.state.vol_in_open;
            open.* = !open.*;
            p.relayout();
        },
        0x2010, 0x3010, 0x5010, 0x7010, 0x9010 => {
            p.close();
            if (id == 0x5010) _ = live_config.openSettings() else _ = live_config.openSettingsPage(
                switch (id) {
                    0x2010 => "sound",
                    0x3010 => "network",
                    0x9010 => "ime",
                    else => "hyprland",
                },
            );
        },
        // Network
        0x3001 => {
            sh.net.setWifi(!sh.net.wifi_enabled);
            p.relayout();
        },
        0x3002 => sh.net.disconnect(),
        0x3003 => sh.net.rescan(),
        0x3201 => copyTelemetry(p, 0x3201,
            if (sh.net.hwaddr.len > 0) sh.net.hwaddr.slice() else sh.net.device.slice()),
        0x3202 => copyTelemetry(p, 0x3202, std.mem.sliceTo(sh.net.ip.slice(), '/')),
        0x3203 => copyTelemetry(p, 0x3203,
            if (sh.net.gateway.len > 0) sh.net.gateway.slice() else sh.net.dns.slice()),
        0x3204 => copyTelemetry(p, 0x3204, std.mem.sliceTo(sh.net.ipv6.slice(), '/')),
        0x3205 => copyTelemetry(p, 0x3205, std.mem.sliceTo(sh.net.vpn_ip.slice(), '/')),
        0x3206 => if (sh.net.public_ip.len > 0)
            copyTelemetry(p, 0x3206, sh.net.public_ip.slice())
        else
            sh.net.fetchPublicIp(true),
        0x3207 => sh.net.public_masked = !sh.net.public_masked,
        0x3208 => sh.net.fetchPublicIp(true),
        // Notifications
        0x4001 => {
            sh.notes.clear();
            p.relayout();
        },
        // Power
        0x5011 => {
            var ubuf: [160]u8 = undefined;
            if (config.githubUrl(&ubuf, sh.config.current.profile.github.slice())) |url| {
                p.close();
                _ = proc.launch(&.{ "xdg-open", url });
            }
        },
        0x5001 => {
            if (right) return;
            p.close();
            runPower(p, .lock);
        },
        0x5002...0x5005 => {
            if (right) return;
            const action: Power = @enumFromInt(id - 0x5000);
            switch (sh.config.current.power.mode) {
                .instant => {
                    p.close();
                    runPower(p, action);
                },
                .confirm => {
                    p.state.confirm = if (p.state.confirm == action) .none else action;
                    p.relayout();
                },
                .hold => {
                    p.state.hold_hint_until_ns = loop.nowNs() + 2_200 * std.time.ns_per_ms;
                },
            }
        },
        0x5020 => {
            if (right) return;
            p.state.confirm = .none;
            p.relayout();
        },
        0x5021 => {
            if (right) return;
            const action = p.state.confirm;
            p.state.confirm = .none;
            if (action != .none) {
                p.close();
                runPower(p, action);
            }
        },
        // Tiling (per-workspace + global default + overview)
        0x7001 => sh.setWorkspaceMode(focusedWorkspaceId(p), .tile, true),
        0x7002 => {
            const cp = @import("../compositor/api.zig").caps(sh.comp.driver);
            const m: config.LayoutMode = if (cp.layout_scroll) .scroll else .float;
            sh.setWorkspaceMode(focusedWorkspaceId(p), m, true);
        },
        0x7003 => sh.setWorkspaceMode(focusedWorkspaceId(p), .float, true),
        0x7008 => sh.setWorkspaceMode(focusedWorkspaceId(p), null, true),
        0x7021 => sh.setLayoutMode(.tile, true),
        0x7022 => {
            const cp = @import("../compositor/api.zig").caps(sh.comp.driver);
            const m: config.LayoutMode = if (cp.layout_scroll) .scroll else .float;
            sh.setLayoutMode(m, true);
        },
        0x7023 => sh.setLayoutMode(.float, true),
        0x7004 => sh.comp.call(.toggleFloat, .{}),
        0x7005 => {
            if (sh.comp.driver == .cosmic) {
                const next: u16 = if (sh.config.current.hyprland.border_size > 0) 0 else 2;
                sh.config.current.hyprland.border_size = next;
                var b: [16]u8 = undefined;
                const val = std.fmt.bufPrint(&b, "{d}", .{next}) catch "2";
                _ = sh.config.save("hyprland", "border_size", val);
            } else {
                const cur = sh.config.current.hyprland.border_preset;
                const next: config.BorderPreset = if (cur == .glass) .accent else .glass;
                sh.config.current.hyprland.border_preset = next;
                var lit: [24]u8 = undefined;
                const val = std.fmt.bufPrint(&lit, "\"{s}\"", .{@tagName(next)}) catch
                    "\"glass\"";
                _ = sh.config.save("hyprland", "border_preset", val);
            }
            sh.config.syncHyprLua();
            sh.comp.call(.applyConfig, .{ sh.config.current, false });
        },
        0x7006, 0x7007 => {
            const cur = sh.config.current.hyprland.gaps_in;
            const next: u16 = if (id == 0x7006)
                (if (cur >= 2) cur - 2 else 0)
            else
                @min(24, cur + 2);
            if (next != cur) {
                sh.config.current.hyprland.gaps_in = next;
                sh.config.current.hyprland.gaps_out = next + 4;
                var b1: [16]u8 = undefined;
                var b2: [16]u8 = undefined;
                const s1 = std.fmt.bufPrint(&b1, "{d}", .{next}) catch "6";
                const s2 = std.fmt.bufPrint(&b2, "{d}", .{next + 4}) catch "10";
                _ = sh.config.save("hyprland", "gaps_in", s1);
                _ = sh.config.save("hyprland", "gaps_out", s2);
                sh.config.syncHyprLua();
                sh.comp.call(.applyConfig, .{ sh.config.current, false });
            }
        },
        // Resources
        0x8001 => {
            const rc = sh.config.current.resources;
            const cmd = std.mem.trim(u8, rc.command.slice(), " \t");
            if (rc.opener == .command and cmd.len > 0) {
                p.close();
                _ = proc.launchShell(cmd);
            } else if (p.bar) |bar| {
                p.center.start_tab = .system;
                p.open(.center, bar);
            }
        },
        // IME
        0x9001 => sh.kimpanel.toggle(),
        else => {
            if (id >= 0x1100 and id < 0x1200) {
                if (p.bar) |bar| p.open(.notifications, bar);
            } else if (id >= 0x2100 and id < 0x2110) {
                const i = id - 0x2100;
                if (i < sh.audio.sink_n) sh.audio.setDefault(sh.audio.sinks[i].id);
            } else if (id >= 0x2180 and id < 0x2190) {
                const i = id - 0x2180;
                if (i < sh.audio.source_n) sh.audio.setDefault(sh.audio.sources[i].id);
            } else if (id >= 0x2280 and id < 0x2290) {
                const i = id - 0x2280;
                if (i < sh.audio.stream_n) sh.audio.toggleStreamMute(sh.audio.streams[i].id);
            } else if (id >= 0x3100 and id < 0x3120) {
                const i = id - 0x3100;
                if (i < sh.net.ap_n and !sh.net.aps[i].active) sh.net.connect(sh.net.aps[i].name());
            } else if (id >= 0x4100 and id < 0x4200) {
                const i = id - 0x4100;
                if (i < sh.notes.items.items.len) sh.notes.remove(sh.notes.items.items[i].id, .dismissed);
                p.relayout();
            } else if (id >= 0x4300 and id < 0x4400) {
                const i = (id - 0x4300) / 8;
                const k = (id - 0x4300) % 8;
                if (i < sh.notes.items.items.len) {
                    const note = sh.notes.items.items[i];
                    if (k < note.actions.len) sh.notes.invoke(note.id, note.actions[k].key);
                    p.relayout();
                }
            } else if (id >= 0x4200 and id < 0x4300) {
                const i = id - 0x4200;
                if (i < sh.notes.items.items.len) {
                    const note = sh.notes.items.items[i];
                    sh.notes.invoke(note.id, "default");
                    p.close();
                }
            } else if (id >= 0x9100 and id < 0x9120) {
                const i = id - 0x9100;
                if (i < sh.kimpanel.im_n) {
                    sh.kimpanel.activateIm(sh.kimpanel.ims[i].id.slice());
                    p.close();
                }
            }
        },
    }
}

pub fn scroll(p: *Popup, id: u32, dy: f32) void {
    const sh = p.shell;
    switch (p.page) {
        .volume => {
            if (id == 0x2001 or id == 0x2002) {
                sh.audio.step(if (dy < 0) 0.05 else -0.05);
                sh.invalidateBars();
                return;
            }
            if (id == 0x2003 or id == 0x2004) {
                sh.audio.setMic(sh.audio.mic_volume + (if (dy < 0) @as(f32, 0.05) else -0.05));
                return;
            }
            if (id >= 0x2200 and id < 0x2210) {
                const i = id - 0x2200;
                if (i < sh.audio.stream_n) {
                    const st = sh.audio.streams[i];
                    sh.audio.setStreamVolume(st.id, st.volume + (if (dy < 0) @as(f32, 0.05) else -0.05));
                    return;
                }
            }
            const content_h = volumeContentHeight(&sh.audio, &p.state);
            const view_h = p.size[1] - 46 - view_inset;
            if (content_h > view_h + 1) {
                p.state.scroll_until_ns = loop.nowNs() + 160 * std.time.ns_per_ms;
                p.state.scroll_y = std.math.clamp(
                    p.state.scroll_y + dy * 2.5,
                    0,
                    content_h - view_h,
                );
            } else {
                sh.audio.step(if (dy < 0) 0.05 else -0.05);
                sh.invalidateBars();
            }
        },
        .network => {
            const content_h = networkContentHeight(&sh.net);
            const view_h = p.size[1] - 46 - view_inset;
            if (content_h > view_h + 1) {
                p.state.scroll_until_ns = loop.nowNs() + 160 * std.time.ns_per_ms;
                p.state.scroll_y = std.math.clamp(
                    p.state.scroll_y + dy * 2.5,
                    0,
                    content_h - view_h,
                );
            }
        },
        else => {},
    }
}
