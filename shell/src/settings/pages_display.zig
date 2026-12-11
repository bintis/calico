// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! COSMIC-style Multi-Monitor Display Settings page for calico-shell settings:
//! - Live discovery through the driver or wlr_outputs.zig (also disabled outputs)
//! - Separates HDMI-SEPARATE / x>=10000 audio-only outputs into a read-only badge
//! - Interactive 240px arrangement canvas with click-to-select, drag-to-reposition,
//!   magnetic edge snapping, and auto-normalization to (0, 0)
//! - Full inspector for resolution, refresh rate, scale, rotation, mirror, enable,
//!   bitdepth (8/10-bit), Color Management / HDR, SDR brightness/saturation, and VRR.
const std = @import("std");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const comp_api = @import("../compositor/api.zig");
const caps_gate = @import("caps_gate.zig");
const wlr = @import("wlr_outputs.zig");
const ui_mod = @import("../ui/ui.zig");
const widgets = @import("widgets.zig");
const app_mod = @import("app.zig");
const model_mod = @import("model.zig");
const pages_sys = @import("pages_sys.zig");

const App = app_mod.App;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Form = widgets.Form;
const Slider = pages_sys.Slider;

pub const max_displays = config.max_monitor_rules;
pub const max_modes = 32;
pub const max_res = 16;
pub const max_rates = 12;

pub const scale_presets = [_]f64{ 1.00, 1.25, 1.50, 1.75, 2.00, 2.25, 2.50, 3.00 };
pub const scale_labels = [_][]const u8{ "1.00×", "1.25×", "1.50×", "1.75×", "2.00×", "2.25×", "2.50×", "3.00×" };
pub const cm_labels = [_][]const u8{ "sRGB", "EDID (P3)", "Wide (BT.2020)", "HDR", "HDR (EDID)" };

pub const ModeOption = struct {
    w: u32 = 1920,
    h: u32 = 1080,
    hz: f64 = 60.0,
};

const Text = config.FixedText;

pub const AuxOutput = struct {
    name: Text(32) = .{},
    desc: Text(96) = .{},
    x: i64 = 0,
    y: i64 = 0,
    w: i64 = 0,
    h: i64 = 0,

    pub fn displayName(a: *const AuxOutput) []const u8 {
        if (std.mem.indexOf(u8, a.desc.slice(), "HDMI-SEPARATE") != null) return "HDMI-SEPARATE";
        return if (a.name.len > 0) a.name.slice() else a.desc.slice();
    }
};

pub const DisplayEntry = struct {
    name: Text(32) = .{},
    desc: Text(96) = .{},
    make: Text(48) = .{},
    model: Text(64) = .{},
    serial: Text(48) = .{},
    current_format: Text(32) = .{},
    phys_w: i64 = 0,
    phys_h: i64 = 0,
    focused: bool = false,
    hw: comp_api.HardwareDetails = .{},
    modes: [max_modes]ModeOption = @splat(.{}),
    mode_n: usize = 0,

    // Editable fields
    w: u32 = 1920,
    h: u32 = 1080,
    hz: f64 = 60.0,
    x: i32 = 0,
    y: i32 = 0,
    scale: f64 = 1.0,
    transform: u8 = 0,
    bitdepth: u8 = 8,
    cm: config.ColorMgmt = .srgb,
    vrr: u8 = 0,
    sdr_brightness: f64 = 1.0,
    sdr_saturation: f64 = 1.0,
    disabled: bool = false,
    mirror: config.SmallText = .{},

    pub fn modelSlice(e: *const DisplayEntry) []const u8 {
        if (e.model.len > 0) return e.model.slice();
        if (e.desc.len > 0) return e.desc.slice();
        return e.name.slice();
    }

    pub fn supports10Bit(e: *const DisplayEntry) bool {
        const fmt = e.current_format.slice();
        return e.bitdepth == 10 or e.hw.hdr or e.hw.bt2020 or
            std.mem.indexOf(u8, fmt, "2101010") != null or
            std.mem.indexOf(u8, fmt, "10") != null;
    }

    pub fn logicalSize(e: *const DisplayEntry) [2]f32 {
        const sc: f64 = @max(0.5, e.scale);
        var lw: f32 = @floatCast(@as(f64, @floatFromInt(@max(e.w, 640))) / sc);
        var lh: f32 = @floatCast(@as(f64, @floatFromInt(@max(e.h, 480))) / sc);
        if ((e.transform % 2) == 1) {
            const tmp = lw;
            lw = lh;
            lh = tmp;
        }
        return .{ @max(320, lw), @max(240, lh) };
    }

    pub fn addMode(e: *DisplayEntry, opt: ModeOption) void {
        if (opt.w == 0 or opt.h == 0 or opt.hz <= 1.0) return;
        for (e.modes[0..e.mode_n]) |m| {
            if (m.w == opt.w and m.h == opt.h and @abs(m.hz - opt.hz) < 0.05) return;
        }
        if (e.mode_n >= max_modes) return;
        e.modes[e.mode_n] = opt;
        e.mode_n += 1;
    }

    pub fn sortModes(e: *DisplayEntry) void {
        var i: usize = 1;
        while (i < e.mode_n) : (i += 1) {
            const key = e.modes[i];
            const key_area: u64 = @as(u64, key.w) * @as(u64, key.h);
            var j = i;
            while (j > 0) : (j -= 1) {
                const prev = e.modes[j - 1];
                const prev_area: u64 = @as(u64, prev.w) * @as(u64, prev.h);
                const better = (key_area > prev_area) or
                    (key_area == prev_area and key.w > prev.w) or
                    (key_area == prev_area and key.w == prev.w and key.hz > prev.hz + 0.01);
                if (!better) break;
                e.modes[j] = prev;
            }
            e.modes[j] = key;
        }
    }

    pub fn uniqueResolutions(e: *const DisplayEntry, out: *[max_res][2]u32) usize {
        var n: usize = 0;
        outer: for (e.modes[0..e.mode_n]) |m| {
            for (out[0..n]) |r| if (r[0] == m.w and r[1] == m.h) continue :outer;
            if (n < max_res) {
                out[n] = .{ m.w, m.h };
                n += 1;
            }
        }
        if (n == 0 and e.w > 0 and e.h > 0) {
            out[0] = .{ e.w, e.h };
            n = 1;
        }
        return n;
    }

    pub fn ratesForResolution(e: *const DisplayEntry, w: u32, h: u32, out: *[max_rates]f64) usize {
        var n: usize = 0;
        outer: for (e.modes[0..e.mode_n]) |m| {
            if (m.w != w or m.h != h) continue;
            for (out[0..n]) |hz| if (@abs(hz - m.hz) < 0.05) continue :outer;
            if (n < max_rates) {
                out[n] = m.hz;
                n += 1;
            }
        }
        if (n == 0 and e.hz > 1.0) {
            out[0] = e.hz;
            n = 1;
        }
        return n;
    }

    pub fn stepResolution(e: *DisplayEntry, delta: i32) bool {
        var res: [max_res][2]u32 = undefined;
        const n = e.uniqueResolutions(&res);
        if (n <= 1) return false;
        var cur: i32 = 0;
        for (res[0..n], 0..) |r, i| if (r[0] == e.w and r[1] == e.h) {
            cur = @intCast(i);
            break;
        };
        const next: usize = @intCast(@mod(cur + delta, @as(i32, @intCast(n))));
        e.w = res[next][0];
        e.h = res[next][1];
        var rates: [max_rates]f64 = undefined;
        if (e.ratesForResolution(e.w, e.h, &rates) > 0) e.hz = rates[0];
        return true;
    }

    pub fn stepRate(e: *DisplayEntry, delta: i32) bool {
        var rates: [max_rates]f64 = undefined;
        const n = e.ratesForResolution(e.w, e.h, &rates);
        if (n <= 1) return false;
        var cur: i32 = 0;
        var best_diff: f64 = 1e9;
        for (rates[0..n], 0..) |hz, i| if (@abs(hz - e.hz) < best_diff) {
            best_diff = @abs(hz - e.hz);
            cur = @intCast(i);
        };
        e.hz = rates[@intCast(@mod(cur + delta, @as(i32, @intCast(n))))];
        return true;
    }
};

pub const DisplayState = struct {
    entries: [max_displays]DisplayEntry = @splat(.{}),
    count: usize = 0,
    aux: [4]AuxOutput = @splat(.{}),
    aux_n: usize = 0,
    selected: usize = 0,
    dirty: bool = false,
    status: Text(128) = .{},

    // Arrangement canvas interactive state (window coordinates).
    canvas_rect: Rect = .{},
    tile_rects: [max_displays]Rect = @splat(.{}),
    view_scale: f32 = 0.05,
    view_off_x: f32 = 0,
    view_off_y: f32 = 0,
    dragging: ?usize = null,
    drag_start_ptr: [2]f32 = .{ 0, 0 },
    drag_start_pos: [2]i32 = .{ 0, 0 },
    drag_moved: bool = false,

    pub fn selectedEntry(ds: *DisplayState) ?*DisplayEntry {
        if (ds.count == 0) return null;
        if (ds.selected >= ds.count) ds.selected = 0;
        return &ds.entries[ds.selected];
    }

    pub fn load(ds: *DisplayState, gpa: std.mem.Allocator, sock_path: []const u8, saved: *const config.MonitorList, apply_saved: bool) void {
        var tmp: std.heap.ArenaAllocator = .init(gpa);
        defer tmp.deinit();
        const mons = caps_gate.monitors(tmp.allocator(), sock_path);
        // Saved rules are the state of Hyprland only. A wlr compositor shows its live state.
        ds.loadFromMonitors(mons, saved, apply_saved and !caps_gate.wlrOutputs());
    }

    pub fn loadFromMonitors(
        ds: *DisplayState,
        monitors: []const comp_api.Monitor,
        saved: *const config.MonitorList,
        apply_saved: bool,
    ) void {
        var prev_sel: Text(32) = .{};
        if (ds.selected < ds.count) prev_sel.set(ds.entries[ds.selected].name.slice());

        ds.count = 0;
        ds.aux_n = 0;
        ds.dragging = null;
        ds.drag_moved = false;

        for (monitors) |m| {
            if (isAuxMonitor(m)) {
                if (ds.aux_n < ds.aux.len) {
                    var ax: AuxOutput = .{ .x = m.x, .y = m.y, .w = m.width, .h = m.height };
                    ax.name.set(m.name);
                    ax.desc.set(m.description);
                    ds.aux[ds.aux_n] = ax;
                    ds.aux_n += 1;
                }
                continue;
            }
            if (ds.count >= max_displays) continue;
            var e: DisplayEntry = .{
                .phys_w = m.physicalWidth,
                .phys_h = m.physicalHeight,
                .focused = m.focused,
                .hw = m.hardwareDetails,
                .w = @intCast(std.math.clamp(m.width, 640, 16384)),
                .h = @intCast(std.math.clamp(m.height, 480, 16384)),
                .hz = if (m.refreshRate > 1.0) m.refreshRate else 60.0,
                .x = @intCast(std.math.clamp(m.x, -32768, 32767)),
                .y = @intCast(std.math.clamp(m.y, -32768, 32767)),
                .scale = std.math.clamp(if (m.scale > 0.25) m.scale else 1.0, 0.5, 4.0),
                .transform = @intCast(@mod(@max(@as(i64, 0), m.transform), 4)),
                .bitdepth = if (std.mem.indexOf(u8, m.currentFormat, "2101010") != null or std.mem.indexOf(u8, m.currentFormat, "10") != null) 10 else 8,
                .cm = parseColorMgmt(m.colorManagementPreset),
                .vrr = if (m.vrr) 1 else 0,
                .sdr_brightness = std.math.clamp(if (m.sdrBrightness > 0.1) m.sdrBrightness else 1.0, 0.5, 2.0),
                .sdr_saturation = std.math.clamp(if (m.sdrSaturation > 0.1) m.sdrSaturation else 1.0, 0.5, 1.5),
                .disabled = m.disabled,
            };
            e.name.set(m.name);
            e.desc.set(m.description);
            e.make.set(m.make);
            e.model.set(m.model);
            e.serial.set(m.serial);
            e.current_format.set(m.currentFormat);
            if (m.mirrorOf.len > 0 and !std.ascii.eqlIgnoreCase(m.mirrorOf, "none")) {
                e.mirror.set(m.mirrorOf);
            }
            for (m.availableModes) |raw| {
                if (parseMode(raw)) |opt| e.addMode(opt);
            }
            e.addMode(.{ .w = e.w, .h = e.h, .hz = e.hz });
            e.sortModes();

            if (apply_saved) {
                if (findSavedRule(saved, e.name.slice(), e.desc.slice())) |rule| {
                    if (parseMode(rule.mode.slice())) |opt| {
                        e.w = opt.w;
                        e.h = opt.h;
                        e.hz = opt.hz;
                        e.addMode(opt);
                        e.sortModes();
                    }
                    e.x = rule.x;
                    e.y = rule.y;
                    e.scale = std.math.clamp(rule.scale, 0.5, 4.0);
                    e.transform = @min(rule.transform, 3);
                    e.bitdepth = if (rule.bitdepth == 10) 10 else 8;
                    e.cm = rule.cm;
                    e.vrr = @min(rule.vrr, 2);
                    e.sdr_brightness = std.math.clamp(rule.sdr_brightness, 0.5, 2.0);
                    e.sdr_saturation = std.math.clamp(rule.sdr_saturation, 0.5, 1.5);
                    e.disabled = rule.disabled;
                    e.mirror = rule.mirror;
                }
            }
            ds.entries[ds.count] = e;
            ds.count += 1;
        }

        ds.selected = 0;
        if (prev_sel.len > 0) {
            for (ds.entries[0..ds.count], 0..) |*e, i| {
                if (e.name.eqlStr(prev_sel.slice())) {
                    ds.selected = i;
                    break;
                }
            }
        } else {
            for (ds.entries[0..ds.count], 0..) |*e, i| {
                if (e.focused) {
                    ds.selected = i;
                    break;
                }
            }
        }
        ds.dirty = false;
    }

    pub fn normalizePositions(ds: *DisplayState) void {
        if (ds.count == 0) return;
        var min_x: i32 = std.math.maxInt(i32);
        var min_y: i32 = std.math.maxInt(i32);
        for (ds.entries[0..ds.count]) |*e| if (!e.disabled) {
            min_x = @min(min_x, e.x);
            min_y = @min(min_y, e.y);
        };
        if (min_x == std.math.maxInt(i32)) for (ds.entries[0..ds.count]) |*e| {
            min_x = @min(min_x, e.x);
            min_y = @min(min_y, e.y);
        };
        for (ds.entries[0..ds.count]) |*e| {
            e.x -= min_x;
            e.y -= min_y;
        }
    }

    pub fn snapPosition(ds: *const DisplayState, idx: usize, raw_x: i32, raw_y: i32, threshold: i32) [2]i32 {
        if (idx >= ds.count or ds.count <= 1) return .{ raw_x, raw_y };
        const sz = ds.entries[idx].logicalSize();
        const mw: i32 = @intFromFloat(@round(sz[0]));
        const mh: i32 = @intFromFloat(@round(sz[1]));
        var best_x = raw_x;
        var best_y = raw_y;
        var best_dx: i32 = threshold + 1;
        var best_dy: i32 = threshold + 1;

        for (ds.entries[0..ds.count], 0..) |*other, j| {
            if (j == idx or other.disabled) continue;
            const osz = other.logicalSize();
            const ow: i32 = @intFromFloat(@round(osz[0]));
            const oh: i32 = @intFromFloat(@round(osz[1]));
            const ox0 = other.x;
            const oy0 = other.y;
            const ox1 = ox0 + ow;
            const oy1 = oy0 + oh;

            // X candidates: attach right/left edges or align left/right/center.
            const x_cands = [_]i32{ ox1, ox0 - mw, ox0, ox1 - mw, ox0 + @divTrunc(ow - mw, 2) };
            for (x_cands) |cx| {
                const diff: u64 = @abs(@as(i64, raw_x) - @as(i64, cx));
                const d: i32 = @intCast(@min(diff, @as(u64, std.math.maxInt(i32))));
                if (d < best_dx) {
                    best_dx = d;
                    best_x = cx;
                }
            }
            // Y candidates: attach bottom/top edges or align top/bottom/center.
            const y_cands = [_]i32{ oy1, oy0 - mh, oy0, oy1 - mh, oy0 + @divTrunc(oh - mh, 2) };
            for (y_cands) |cy| {
                const diff: u64 = @abs(@as(i64, raw_y) - @as(i64, cy));
                const d: i32 = @intCast(@min(diff, @as(u64, std.math.maxInt(i32))));
                if (d < best_dy) {
                    best_dy = d;
                    best_y = cy;
                }
            }
        }
        return .{ best_x, best_y };
    }

    pub fn beginDrag(ds: *DisplayState, idx: usize, ptr: [2]f32) void {
        if (idx >= ds.count) return;
        ds.selected = idx;
        ds.dragging = idx;
        ds.drag_start_ptr = ptr;
        ds.drag_start_pos = .{ ds.entries[idx].x, ds.entries[idx].y };
        ds.drag_moved = false;
    }

    pub fn moveDrag(ds: *DisplayState, ptr: [2]f32) bool {
        const idx = ds.dragging orelse return false;
        if (idx >= ds.count or ds.view_scale <= 0.001) return false;
        const dx_px = ptr[0] - ds.drag_start_ptr[0];
        const dy_px = ptr[1] - ds.drag_start_ptr[1];
        if (!ds.drag_moved and @abs(dx_px) < 3 and @abs(dy_px) < 3) return false;
        ds.drag_moved = true;
        const raw_x = ds.drag_start_pos[0] + @as(i32, @intFromFloat(@round(dx_px / ds.view_scale)));
        const raw_y = ds.drag_start_pos[1] + @as(i32, @intFromFloat(@round(dy_px / ds.view_scale)));
        const thresh: i32 = @max(60, @as(i32, @intFromFloat(@round(16.0 / ds.view_scale))));
        const snapped = ds.snapPosition(idx, raw_x, raw_y, thresh);
        ds.entries[idx].x = snapped[0];
        ds.entries[idx].y = snapped[1];
        return true;
    }

    pub fn endDrag(ds: *DisplayState) bool {
        if (ds.dragging == null) return false;
        const moved = ds.drag_moved;
        ds.dragging = null;
        ds.drag_moved = false;
        if (moved) {
            ds.normalizePositions();
            ds.dirty = true;
        }
        return moved;
    }

    pub fn stepMirror(ds: *DisplayState, delta: i32) bool {
        if (ds.count <= 1 or ds.selected >= ds.count) return false;
        var choices: [max_displays][]const u8 = undefined;
        var n: usize = 1;
        choices[0] = "";
        for (ds.entries[0..ds.count], 0..) |*e, i| if (i != ds.selected and n < choices.len) {
            choices[n] = e.name.slice();
            n += 1;
        };
        var cur: i32 = 0;
        const now = ds.entries[ds.selected].mirror.slice();
        for (choices[0..n], 0..) |c_name, i| if (std.mem.eql(u8, c_name, now)) {
            cur = @intCast(i);
            break;
        };
        const next: usize = @intCast(@mod(cur + delta, @as(i32, @intCast(n))));
        ds.entries[ds.selected].mirror.set(choices[next]);
        ds.dirty = true;
        return true;
    }

    pub fn toMonitorList(ds: *const DisplayState) config.MonitorList {
        var list: config.MonitorList = .{};
        for (ds.entries[0..ds.count]) |*e| {
            if (e.name.len == 0 or comp_api.isAudioOnlyOutput(e.name.slice()) or
                comp_api.isAudioOnlyOutput(e.desc.slice())) continue;
            var r: config.MonitorRule = .{
                .x = e.x,
                .y = e.y,
                .scale = e.scale,
                .transform = @min(e.transform, 3),
                .bitdepth = if (e.bitdepth == 10) 10 else 8,
                .cm = e.cm,
                .vrr = @min(e.vrr, 2),
                .sdr_brightness = e.sdr_brightness,
                .sdr_saturation = e.sdr_saturation,
                .disabled = e.disabled,
                .mirror = e.mirror,
            };
            r.output.set(e.name.slice());
            var mbuf: [40]u8 = undefined;
            const mode_s = std.fmt.bufPrint(&mbuf, "{d}x{d}@{d:.2}", .{ e.w, e.h, e.hz }) catch "preferred";
            r.mode.set(mode_s);
            _ = list.upsert(r);
        }
        return list;
    }
};

/// Apply the page through wlr-output-management (wlr_outputs.zig). caps_gate
/// calls it for a driver that has `outputs_config` and no own code.
pub fn applyOutputs(a: *App) void {
    const ds = &a.display;
    if (ds.count == 0) return;
    var wants: [max_displays]wlr.Want = undefined;
    var n: usize = 0;
    for (ds.entries[0..ds.count]) |*e| {
        if (e.name.len == 0) continue;
        wants[n] = .{
            .name = e.name.slice(),
            .enabled = !e.disabled,
            .w = @intCast(e.w),
            .h = @intCast(e.h),
            .hz = e.hz,
            .x = e.x,
            .y = e.y,
            .scale = e.scale,
            .transform = @min(e.transform, 3),
        };
        n += 1;
    }
    const r = wlr.apply(a.gpa, wants[0..n]);
    if (r != .applied and r != .unchanged) std.log.warn("display configuration: {t}", .{r});
}

pub fn draw(a: *App, f: *Form) void {
    if (!caps_gate.caps.outputs_config) return;
    const ds = &a.display;
    const ui = f.ui;
    const cid = app_mod.controlId;

    f.sectionButton(
        i18n.t("settings.display.arrange"),
        cid(.disp_rescan),
        i18n.t("settings.display.rescan"),
    );
    drawArrangementCanvas(ds, f);
    f.space(8);
    const tip = i18n.t("settings.display.arrange_tip");
    const tr: Rect = .{ .x = f.x + 4, .y = f.y, .w = f.w - 8, .h = 16 };
    ui.fitted(tr, tip, theme.footnote, theme.text_tertiary, .regular, .start);
    f.space(32);

    if (ds.selectedEntry()) |e| drawSelectedInspector(a, ds, e, f);

    if (ds.aux_n > 0) {
        f.space(24);
        f.section(i18n.t("settings.display.aux"));
        _ = f.card(@as(f32, @floatFromInt(ds.aux_n)) * widgets.row_h);
        for (ds.aux[0..ds.aux_n]) |*ax| {
            const r = f.rowH("", "", widgets.row_h);
            if (!widgets.visible(ui, r.y, r.h)) continue;
            const ir: Rect = .{ .x = r.x, .y = r.y + 12, .w = 32, .h = 32 };
            ui.box(0, ir, theme.r_s, theme.alpha(theme.accent, 0.16));
            ui.icon(.{ .x = r.x + 8, .y = r.y + 20, .w = 16, .h = 16 }, .speaker, theme.accent);
            const t_txt = i18n.fmt(
                ui,
                "settings.display.aux_title",
                .{ ax.displayName(), ax.x, ax.y },
            );
            const lr: Rect = .{ .x = r.x + 44, .y = r.y + 9, .w = r.w - 132, .h = 18 };
            const sr: Rect = .{ .x = r.x + 44, .y = r.y + 29, .w = r.w - 132, .h = 16 };
            ui.fitted(lr, t_txt, theme.body, theme.text_primary, .medium, .start);
            const asub = i18n.t("settings.display.aux_sub");
            ui.fitted(sr, asub, theme.footnote, theme.text_secondary, .regular, .start);
            const badge: Rect = .{ .x = r.x + r.w - 76, .y = r.y + 16, .w = 76, .h = 24 };
            ui.boxEdge(0, badge, 12, theme.card_hover, theme.outline);
            ui.label(
                badge,
                i18n.t("settings.display.read_only"),
                theme.caption,
                theme.text_secondary,
                .medium,
                .center,
            );
        }
    }
}

fn drawArrangementCanvas(ds: *DisplayState, f: *Form) void {
    const ui = f.ui;
    const stage_h: f32 = 240;
    const stage: Rect = .{ .x = f.x, .y = f.y, .w = f.w, .h = stage_h };
    ds.canvas_rect = ui.toWindow(stage);
    const stage_bg = if (theme.is_light) theme.track else theme.inner_shadow;
    ui.boxEdge(0, stage, theme.r_l, stage_bg, theme.outline);

    // Subtle dot grid inside the stage.
    const dot_col = theme.alpha(theme.text_tertiary, 0.25);
    var gx: f32 = stage.x + 24;
    while (gx < stage.x + stage.w - 16) : (gx += 28) {
        var gy: f32 = stage.y + 24;
        while (gy < stage.y + stage.h - 16) : (gy += 28) {
            ui.box(0, .{ .x = gx, .y = gy, .w = 2, .h = 2 }, 1, dot_col);
        }
    }

    if (ds.count == 0) {
        ui.label(
            stage,
            i18n.t("settings.display.none"),
            theme.body,
            theme.text_tertiary,
            .regular,
            .center,
        );
        f.y += stage_h;
        return;
    }

    // Recompute viewport fit only when not actively dragging (keeps pointer mapping stable).
    if (ds.dragging == null) {
        var min_x: f32 = std.math.inf(f32);
        var min_y: f32 = std.math.inf(f32);
        var max_x: f32 = -std.math.inf(f32);
        var max_y: f32 = -std.math.inf(f32);
        for (ds.entries[0..ds.count]) |*e| {
            const sz = e.logicalSize();
            const ex: f32 = @floatFromInt(e.x);
            const ey: f32 = @floatFromInt(e.y);
            min_x = @min(min_x, ex);
            min_y = @min(min_y, ey);
            max_x = @max(max_x, ex + sz[0]);
            max_y = @max(max_y, ey + sz[1]);
        }
        const span_w = @max(@as(f32, 800), max_x - min_x);
        const span_h = @max(@as(f32, 600), max_y - min_y);
        const pad_x: f32 = 44;
        const pad_y: f32 = 30;
        const sx = (stage.w - 2 * pad_x) / span_w;
        const sy = (stage.h - 2 * pad_y) / span_h;
        ds.view_scale = std.math.clamp(@min(sx, sy), 0.025, 0.11);
        const drawn_w = span_w * ds.view_scale;
        const drawn_h = span_h * ds.view_scale;
        ds.view_off_x = (stage.w - drawn_w) * 0.5 - min_x * ds.view_scale;
        ds.view_off_y = (stage.h - drawn_h) * 0.5 - min_y * ds.view_scale;
    }

    // Clip the tiles to the stage. A dragged tile keeps the frozen fit and can leave it.
    ui.push(0, .{ .clip = .{ .rect = stage, .radius = theme.r_l } });
    defer ui.pop();
    for (ds.entries[0..ds.count], 0..) |*e, i| {
        const sz = e.logicalSize();
        const tx = stage.x + ds.view_off_x + @as(f32, @floatFromInt(e.x)) * ds.view_scale;
        const ty = stage.y + ds.view_off_y + @as(f32, @floatFromInt(e.y)) * ds.view_scale;
        const tw = @max(@as(f32, 118), sz[0] * ds.view_scale);
        const th = @max(@as(f32, 74), sz[1] * ds.view_scale);
        const tr: Rect = .{ .x = ui.snap(tx), .y = ui.snap(ty), .w = ui.snap(tw), .h = ui.snap(th) };
        ds.tile_rects[i] = ui.toWindow(tr);

        const sel = i == ds.selected;
        const id = app_mod.id_disp_tile + @as(u32, @intCast(i));
        const hovered = ui.hover == id;
        if (sel) {
            // Soft outer glow + translucent interior + crisp 2px accent border.
            const fill = if (e.disabled) theme.alpha(theme.card, 0.55) else theme.alpha(theme.accent, if (theme.is_light) 0.16 else 0.22);
            ui.shadow(tr, theme.r_m, theme.alpha(theme.accent, 0.34), 16, 2);
            ui.scene.item(0, .{ .box = .{
                .rect = tr,
                .radii = @splat(theme.r_m),
                .fill = .{ .color = fill },
                .edge = .{ .color = theme.accent, .width = 2 },
            } });
        } else {
            const fill = if (e.disabled)
                theme.alpha(theme.card, 0.40)
            else if (hovered)
                theme.card_hover
            else
                theme.card;
            const hov_e = theme.alpha(theme.text_primary, 0.28);
            ui.boxEdge(0, tr, theme.r_m, fill, if (hovered) hov_e else theme.outline);
        }
        ui.hit(tr, id);

        const pad_i: f32 = 10;
        const inner_w = @max(@as(f32, 40), tr.w - 2 * pad_i);
        const is_primary = !e.disabled and (e.focused or (e.x == 0 and e.y == 0));
        const badge_txt: []const u8 = if (e.disabled)
            i18n.t("settings.display.disabled")
        else if (is_primary)
            i18n.t("settings.display.primary")
        else
            "";
        const badge_w: f32 = if (badge_txt.len > 0) ui.textWidth(badge_txt, theme.caption, .medium) + 12 else 0;

        const nr: Rect = .{
            .x = tr.x + pad_i, .y = tr.y + 8,
            .w = @max(@as(f32, 24), inner_w - badge_w - 6), .h = 18,
        };
        const nc = if (e.disabled) theme.text_tertiary else theme.text_primary;
        ui.fitted(nr, e.name.slice(), theme.body, nc, .bold, .start);
        if (badge_txt.len > 0 and tr.w >= 110) {
            const br: Rect = .{
                .x = tr.x + tr.w - pad_i - badge_w, .y = tr.y + 8, .w = badge_w, .h = 18,
            };
            ui.box(0, br, 9, if (e.disabled) theme.track else theme.alpha(theme.accent, 0.28));
            const bc = if (e.disabled) theme.text_secondary else theme.text_primary;
            ui.label(br, badge_txt, theme.caption, bc, .medium, .center);
        }
        if (tr.h >= 68) {
            const mr: Rect = .{ .x = tr.x + pad_i, .y = tr.y + 28, .w = inner_w, .h = 16 };
            ui.fitted(mr, e.modelSlice(), theme.caption, theme.text_secondary, .regular, .start);
            const ml = ui.fmt("{d}×{d} @ {d:.0}Hz · {d:.2}×", .{ e.w, e.h, e.hz, e.scale });
            const lr: Rect = .{ .x = tr.x + pad_i, .y = tr.y + 46, .w = inner_w, .h = 16 };
            const mc = if (sel) theme.text_primary else theme.text_tertiary;
            ui.fitted(lr, ml, theme.caption, mc, .medium, .start);
        }
        if (tr.h >= 84) {
            const pr: Rect = .{ .x = tr.x + pad_i, .y = tr.y + tr.h - 20, .w = inner_w, .h = 14 };
            const pt = ui.fmt("{d}, {d}", .{ e.x, e.y });
            ui.label(pr, pt, theme.caption, theme.text_tertiary, .regular, .end);
        }
    }
    f.y += stage_h;
}

fn drawSelectedInspector(a: *App, ds: *DisplayState, e: *const DisplayEntry, f: *Form) void {
    const ui = f.ui;
    const cid = app_mod.controlId;
    const chb = app_mod.choiceBase;
    // wlr-output-management has no mirror and no color settings.
    const wlr_mode = caps_gate.wlrOutputs();

    // Header info card with hardware capability badges.
    f.section(i18n.fmt(ui, "settings.display.selected", .{e.name.slice()}));
    const head_h: f32 = 76;
    const hr = f.card(head_h);
    f.y += head_h;
    if (widgets.visible(ui, hr.y, hr.h)) {
        const icon_box: Rect = .{ .x = hr.x + 16, .y = hr.y + 16, .w = 44, .h = 44 };
        ui.box(0, icon_box, theme.r_m, theme.alpha(theme.accent, 0.18));
        ui.icon(ui_mod.centered(icon_box, 22, 22), .monitor, theme.accent);

        var badges: [4][]const u8 = undefined;
        var bn: usize = 0;
        const lum = e.hw.maxLuminance;
        const hdr_lbl = if (lum >= 100) ui.fmt("HDR · {d:.0} nits", .{lum}) else "HDR";
        const caps = .{
            .{ e.hw.hdr, hdr_lbl },        .{ e.hw.bt2020, "BT.2020" },
            .{ e.hw.vrrCapable, "VRR" },   .{ e.supports10Bit(), "10-bit" },
        };
        inline for (caps) |cap| if (cap[0]) {
            badges[bn] = cap[1];
            bn += 1;
        };
        var bx = hr.x + hr.w - 16;
        var bi = bn;
        while (bi > 0) {
            bi -= 1;
            const bw = ui.textWidth(badges[bi], theme.caption, .medium) + 16;
            bx -= bw;
            const br: Rect = .{ .x = bx, .y = hr.y + 26, .w = bw, .h = 24 };
            ui.boxEdge(0, br, 12, theme.alpha(theme.accent, 0.16), theme.alpha(theme.accent, 0.40));
            ui.label(br, badges[bi], theme.caption, theme.text_primary, .medium, .center);
            bx -= 6;
        }

        const text_x = hr.x + 74;
        const text_w = @max(@as(f32, 120), bx - text_x - 8);
        const title_str = if (e.make.len > 0 and e.model.len > 0)
            ui.fmt("{s} {s}", .{ e.make.slice(), e.modelSlice() })
        else
            e.modelSlice();
        const tr1: Rect = .{ .x = text_x, .y = hr.y + 15, .w = text_w, .h = 22 };
        ui.fitted(tr1, title_str, theme.title3, theme.text_primary, .bold, .start);
        const sub_str = if (e.phys_w > 0 and e.phys_h > 0 and e.serial.len > 0)
            i18n.fmt(ui, "settings.display.sub_serial", .{
                e.name.slice(), e.serial.slice(), e.phys_w, e.phys_h,
            })
        else if (e.phys_w > 0 and e.phys_h > 0)
            i18n.fmt(ui, "settings.display.sub_size", .{
                e.name.slice(), e.phys_w, e.phys_h, e.x, e.y,
            })
        else
            i18n.fmt(ui, "settings.display.sub_position", .{ e.name.slice(), e.x, e.y });
        const sr1: Rect = .{ .x = text_x, .y = hr.y + 42, .w = text_w, .h = 18 };
        ui.fitted(sr1, sub_str, theme.footnote, theme.text_secondary, .regular, .start);
    }
    f.space(20);

    f.section(i18n.t("settings.display.display"));
    const scale_row_h: f32 = 82;
    const rows: f32 = if (wlr_mode) 4 else 5;
    _ = f.card(rows * widgets.row_h + scale_row_h);
    f.toggleRow(cid(.disp_enable), i18n.t("settings.display.enable"), "", !e.disabled);
    if (!wlr_mode) {
        const mv = if (ds.count <= 1)
            i18n.t("settings.display.single")
        else if (e.mirror.len > 0)
            e.mirror.slice()
        else
            i18n.t("settings.display.mirror_off");
        f.stepperRow(
            i18n.t("settings.display.mirror"),
            "",
            cid(.disp_mirror_prev),
            cid(.disp_mirror_next),
            mv,
        );
    }
    const rv = ui.fmt("{d} × {d}", .{ e.w, e.h });
    f.stepperRow(
        i18n.t("settings.display.resolution"),
        "",
        cid(.disp_res_prev),
        cid(.disp_res_next),
        rv,
    );
    const hz = ui.fmt("{d:.2} Hz", .{e.hz});
    f.stepperRow(
        i18n.t("settings.display.refresh"),
        "",
        cid(.disp_rate_prev),
        cid(.disp_rate_next),
        hz,
    );
    {
        const r = f.rowH("", "", scale_row_h);
        if (widgets.visible(ui, r.y, r.h)) {
            const sl: Rect = .{ .x = r.x, .y = r.y + 10, .w = r.w - 80, .h = 18 };
            const sv: Rect = .{ .x = r.x + r.w - 76, .y = r.y + 10, .w = 76, .h = 18 };
            ui.fitted(
                sl,
                i18n.t("settings.display.scale"),
                theme.body,
                theme.text_primary,
                .medium,
                .start,
            );
            ui.label(sv, ui.fmt("{d:.2}×", .{e.scale}), theme.body, theme.accent, .bold, .end);
            const gap: f32 = 6;
            const sn: f32 = @floatFromInt(scale_presets.len);
            const chip_w = (r.w - gap * (sn - 1)) / sn;
            for (scale_presets, 0..) |sc, i| {
                const bx = r.x + @as(f32, @floatFromInt(i)) * (chip_w + gap);
                const b: Rect = .{ .x = bx, .y = r.y + 38, .w = chip_w, .h = 30 };
                const id = app_mod.id_disp_scale + @as(u32, @intCast(i));
                widgets.chip(ui, id, b, scale_labels[i], @abs(e.scale - sc) < 0.02);
            }
        }
    }
    const transform_labels = [_][]const u8{
        i18n.t("settings.display.transform_normal"),
        "90°",
        "180°",
        "270°",
    };
    f.segRow(
        chb(.disp_transform),
        i18n.t("settings.display.transform"),
        "",
        &transform_labels,
        @min(e.transform, 3),
    );
    f.space(20);

    if (!wlr_mode) drawColorCard(a, f, e);


    _ = f.card(widgets.row_h);
    {
        const sub = if (ds.status.len > 0)
            ds.status.slice()
        else if (ds.dirty)
            i18n.t("settings.display.unapplied")
        else
            "";
        const r = f.rowR(i18n.t("settings.display.changes"), sub, 220);
        const apply_b = widgets.pill(
            ui,
            cid(.disp_apply),
            r,
            i18n.t("settings.display.apply"),
            true,
        );
        const reset_area: Rect = .{ .x = r.x, .y = r.y, .w = r.w - apply_b.w - 10, .h = r.h };
        _ = widgets.pill(ui, cid(.disp_reset), reset_area, i18n.t("settings.display.reset"), false);
    }
}

/// Bit depth, color management, SDR and VRR rows. Only the Hyprland driver
/// applies them. wlr-output-management has no request for them.
fn drawColorCard(a: *App, f: *Form, e: *const DisplayEntry) void {
    const ui = f.ui;
    const chb = app_mod.choiceBase;
    f.section(i18n.t("settings.display.color"));
    const show_sdr = e.cm != .srgb;
    const cm_rows: usize = if (show_sdr) 5 else 3;
    _ = f.card(@as(f32, @floatFromInt(cm_rows)) * widgets.row_h);
    const bd_sel: usize = if (e.bitdepth == 10) 1 else 0;
    f.segRow(
        chb(.disp_bitdepth),
        i18n.t("settings.display.bitdepth"),
        "",
        &.{ "8-bit", "10-bit" },
        bd_sel,
    );
    const cm_s = @intFromEnum(e.cm);
    f.segRowR(chb(.disp_cm), i18n.t("settings.display.cm"), "", 360, &cm_labels, cm_s);
    if (show_sdr) {
        const sb_cur: f32 = @floatCast((e.sdr_brightness - 0.50) / 1.50);
        const sb = if (a.drag_slider == .disp_sdr_bright) a.drag_val else sb_cur;
        const sbt = ui.fmt("{d:.2}", .{0.50 + sb * 1.50});
        pages_sys.slRow(
            a,
            f,
            .disp_sdr_bright,
            i18n.t("settings.display.sdr_brightness"),
            "",
            sb,
            sbt,
        );
        const ss_cur: f32 = @floatCast((e.sdr_saturation - 0.50) / 1.00);
        const ss = if (a.drag_slider == .disp_sdr_sat) a.drag_val else ss_cur;
        const sst = ui.fmt("{d:.2}", .{0.50 + ss * 1.00});
        pages_sys.slRow(
            a,
            f,
            .disp_sdr_sat,
            i18n.t("settings.display.sdr_saturation"),
            "",
            ss,
            sst,
        );
    }
    const vrr_labels = model_mod.texts(&.{
        "settings.display.vrr_off",
        "settings.display.vrr_on",
        "settings.display.vrr_fullscreen",
    });
    f.segRow(chb(.disp_vrr), i18n.t("settings.display.vrr"), "", &vrr_labels, @min(e.vrr, 2));
    f.space(20);
}

pub fn isAuxMonitor(m: comp_api.Monitor) bool {
    return comp_api.isAudioOnlyOutput(m.description) or
        comp_api.isAudioOnlyOutput(m.name) or
        m.x >= 10000 or
        m.y >= 10000;
}

pub fn parseMode(raw: []const u8) ?ModeOption {
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == 0) return null;
    const x_pos = std.mem.indexOfAny(u8, trimmed, "xX") orelse return null;
    const at_pos = std.mem.indexOfScalar(u8, trimmed[x_pos + 1 ..], '@') orelse return null;
    const w = std.fmt.parseInt(u32, trimmed[0..x_pos], 10) catch return null;
    const h = std.fmt.parseInt(u32, trimmed[x_pos + 1 ..][0..at_pos], 10) catch return null;
    var hz_str = trimmed[x_pos + 1 + at_pos + 1 ..];
    if (std.mem.endsWith(u8, hz_str, "Hz") or std.mem.endsWith(u8, hz_str, "hz")) {
        hz_str = hz_str[0 .. hz_str.len - 2];
    }
    const hz = std.fmt.parseFloat(f64, std.mem.trim(u8, hz_str, " \t")) catch return null;
    if (w < 320 or h < 240 or !(hz > 1.0)) return null;
    return .{ .w = w, .h = h, .hz = hz };
}

fn parseColorMgmt(raw: []const u8) config.ColorMgmt {
    const s = std.mem.trim(u8, raw, " \t");
    for (std.enums.values(config.ColorMgmt)) |v| {
        if (std.ascii.eqlIgnoreCase(s, @tagName(v))) return v;
    }
    return .srgb;
}

fn findSavedRule(list: *const config.MonitorList, name: []const u8, desc: []const u8) ?*const config.MonitorRule {
    if (list.find(name)) |r| return r;
    if (desc.len > 0) {
        for (list.slice()) |*r| {
            const out = r.output.slice();
            if (std.mem.startsWith(u8, out, "desc:") and std.mem.eql(u8, out[5..], desc)) return r;
            if (std.mem.eql(u8, out, desc)) return r;
        }
    }
    return null;
}
