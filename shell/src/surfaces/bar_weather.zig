// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The weather of the bar: the weather applet and the weather item of the
//! center capsule. The place and the unit come from the settings of the center
//! popup. A bar that does not show the weather makes no request.
const std = @import("std");
const zui = @import("zui");
const i18n = @import("../core/i18n.zig");
const loop = @import("../core/loop.zig");
const files = @import("../core/files.zig");
const memory = @import("../core/memory.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const weather = @import("../center/weather.zig");
const center_settings = @import("../center/settings.zig");
const bar_dock = @import("bar_dock.zig");
const bar_capsule = @import("bar_capsule.zig");
const bar_mod = @import("bar.zig");
const Shell = @import("../shell.zig").Shell;
const Bar = bar_mod.Bar;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// New data is read after this time, or after `retry_s` when a request failed.
const max_age_s = 1800;
const retry_s = 120;

pub const State = struct {
    /// The values below are real.
    valid: bool = false,
    temp: f32 = 0,
    code: u8 = 0,
    night: bool = false,
    fahrenheit: bool = false,
    fetched_at_s: i64 = 0,
    attempt_at_s: i64 = 0,
    fetching: bool = false,
    /// The settings of the center have no city and no position.
    no_place: bool = false,
    /// The hash of the place and the unit of the values.
    place: u64 = 0,
    shell: ?*Shell = null,
};

pub var state: State = .{};

pub fn style(code: u8) struct { ui_mod.Icon, zui.Color } {
    return switch (weather.sky(code)) {
        .clear => .{ .sun, theme.warning },
        .partly_cloudy => .{ .partly_cloudy, theme.warning },
        .cloudy, .unknown => .{ .cloud, theme.text_secondary },
        .fog => .{ .fog, theme.text_secondary },
        .drizzle, .rain, .showers => .{ .rain, theme.rgb(waterHex(), 1) },
        .snow => .{ .snow, theme.rgb(waterHex(), 1) },
        .thunder => .{ .thunder, theme.warning },
    };
}

fn waterHex() u24 {
    return if (theme.is_light) 0x2F7FD0 else 0x6CB4EE;
}

/// The icon of the current values. No values: a pale cloud.
pub fn nowIcon() struct { ui_mod.Icon, zui.Color } {
    if (!state.valid) return .{ .cloud, theme.text_tertiary };
    if (state.night and weather.sky(state.code) == .clear) {
        return .{ .moon, theme.rgb(if (theme.is_light) 0x5B6BB5 else 0xB9C4F2, 1) };
    }
    const s = style(state.code);
    return .{ s[0], s[1] };
}

/// "25\u{b0}C". No values: two dashes.
pub fn tempText(ui: *Ui) []const u8 {
    if (!state.valid) return "--\u{b0}";
    const unit = if (state.fahrenheit) "F" else "C";
    // A value like -0.3 has the text "0", not "-0".
    const t = @round(state.temp);
    return ui.fmt("{d:.0}\u{b0}{s}", .{ if (t == 0) @as(f32, 0) else t, unit });
}

/// The first line of the two-line cell: the temperature, or the name of the applet.
pub fn headline(ui: *Ui) []const u8 {
    return if (state.valid) tempText(ui) else i18n.t("center.tab.weather");
}

/// The second line: the condition, or why there are no values.
pub fn note() []const u8 {
    if (state.valid) return weather.label(weather.sky(state.code));
    if (state.no_place) return i18n.t("surfaces.weather.no_place");
    if (state.fetching) return i18n.t("center.weather.updating");
    return i18n.t("surfaces.weather.no_data");
}

/// A bar shows the weather: the applet, or the item of the center capsule.
fn wanted(sh: *const Shell) bool {
    const cfg = &sh.config.current;
    if (!cfg.bar.enabled) return false;
    return cfg.bar.capsule_weather or cfg.bar.hasSlotKind(.weather, bar_dock.active(sh));
}

/// Each minute, and for a new bar: read new values when the old ones are old,
/// or when the user has a new place.
pub fn update(sh: *Shell) void {
    if (!wanted(sh)) return;
    const st = &state;
    st.shell = sh;
    const now_s = loop.realtimeS();
    if (st.fetching) return;

    var arena: std.heap.ArenaAllocator = .init(sh.gpa);
    defer arena.deinit();
    const cfg = readSettings(arena.allocator()) orelse center_settings.Settings.defaults();
    const place = placeHash(&cfg);
    if (place != st.place) {
        st.* = .{ .shell = sh, .place = place };
        sh.invalidateBars();
    }
    if (fromCenter(sh, &cfg)) return;
    st.no_place = cfg.city.len == 0 and (cfg.latitude == null or cfg.longitude == null);
    if (st.no_place) return;
    if (st.valid and now_s - st.fetched_at_s < max_age_s) return;
    if (st.attempt_at_s > 0 and now_s - st.attempt_at_s < retry_s) return;

    st.attempt_at_s = now_s;
    st.fahrenheit = cfg.unit == .fahrenheit;
    if (cfg.latitude != null and cfg.longitude != null) {
        forecast(sh, .{ .latitude = cfg.latitude.?, .longitude = cfg.longitude.? });
        return;
    }
    var url_buf: [1024]u8 = undefined;
    const url = weather.geocodeUrl(&url_buf, cfg.city.slice(), i18n.lang) catch return;
    st.fetching = sh.procs.run(&.{ "curl", "-fsS", "--max-time", "8", url }, st, onPlace);
}

fn readSettings(a: std.mem.Allocator) ?center_settings.Settings {
    const base = files.baseDir(a, "XDG_CONFIG_HOME", ".config") orelse return null;
    for ([_][]const u8{ center_settings.file_name, "calico-center/settings.toml" }) |rel| {
        const path = files.joinZ(a, &.{ base, rel }) orelse continue;
        const text = files.read(a, path, 128 << 10) orelse continue;
        return center_settings.parse(text);
    }
    return null;
}

fn placeHash(s: *const center_settings.Settings) u64 {
    var h: std.hash.Wyhash = .init(1);
    // The center writes the position of a city after its first request. The
    // city is the same place then.
    if (s.city.len > 0) {
        h.update(s.city.slice());
    } else {
        const at = [2]f64{ s.latitude orelse 0, s.longitude orelse 0 };
        h.update(std.mem.asBytes(&at));
    }
    h.update(@tagName(s.unit));
    return h.final();
}

/// Take the values of the center popup when they are newer. True: they are new
/// enough, and the bar makes no request.
fn fromCenter(sh: *Shell, cfg: *const center_settings.Settings) bool {
    const app = sh.popup.center.app orelse return false;
    const res = app.weather_result orelse return false;
    if (app.weather_at <= state.fetched_at_s or app.weather_pending) return false;
    if (placeHash(&app.values) != placeHash(cfg)) return false;
    switch (res.value) {
        .weather => |w| {
            state.valid = true;
            state.no_place = false;
            state.temp = w.temperature;
            state.code = w.code;
            state.night = isNight(w.details);
            state.fahrenheit = app.values.unit == .fahrenheit;
            state.fetched_at_s = app.weather_at;
        },
        else => return false,
    }
    return loop.realtimeS() - state.fetched_at_s < max_age_s;
}

fn isNight(d: weather.Details) bool {
    const now = d.now orelse return false;
    return now < (d.sunrise orelse return false) or now >= (d.sunset orelse return false);
}

fn forecast(sh: *Shell, place: weather.Place) void {
    var url_buf: [896]u8 = undefined;
    var w: std.Io.Writer = .fixed(&url_buf);
    var base_buf: [768]u8 = undefined;
    const base = weather.forecastUrl(&base_buf, place) catch return;
    const unit = if (state.fahrenheit) "&temperature_unit=fahrenheit" else "";
    w.print("{s}{s}", .{ base, unit }) catch return;
    const argv = [_][]const u8{ "curl", "-fsS", "--max-time", "8", w.buffered() };
    state.fetching = sh.procs.run(&argv, &state, onForecast);
}

const Geo = struct {
    results: ?[]const struct { latitude: f64, longitude: f64 } = null,
};

/// The position of the city. The forecast is the next request.
fn onPlace(_: *anyopaque, output: []const u8) void {
    state.fetching = false;
    const sh = state.shell orelse return;
    defer sh.invalidateBars();
    var arena: std.heap.ArenaAllocator = .init(sh.gpa);
    defer arena.deinit();
    const opts: std.json.ParseOptions = .{ .ignore_unknown_fields = true };
    const geo = std.json.parseFromSliceLeaky(Geo, arena.allocator(), output, opts) catch return;
    const list = geo.results orelse return;
    if (list.len == 0) return;
    forecast(sh, .{ .latitude = list[0].latitude, .longitude = list[0].longitude });
}

/// No output: the request failed. The old values stay, and `note` tells about
/// missing values.
fn onForecast(_: *anyopaque, output: []const u8) void {
    state.fetching = false;
    const sh = state.shell orelse return;
    defer sh.invalidateBars();
    if (output.len == 0) return;
    defer memory.trimHeap();
    const parsed = weather.parse(sh.gpa, output) catch return;
    defer parsed.deinit();
    const cur = parsed.value.current;
    state.temp = cur.temperature_2m;
    state.code = cur.weather_code;
    state.night = cur.is_day == 0;
    state.valid = true;
    state.fetched_at_s = loop.realtimeS();
}

/// Open the weather page of the center popup at the weather applet `r`. The
/// second click closes the popup.
pub fn open(b: *Bar, r: Rect) void {
    const p = &b.shell.popup;
    if (bar_dock.active(b.shell)) return bar_capsule.open(b, .weather, r, true);
    if (p.openPage() == .center and p.bar == b) if (p.center.app) |app| {
        if (app.tab == .weather) {
            p.anchor_override = null;
            return p.close();
        }
        app.tab = .weather;
    };
    p.center.start_tab = .weather;
    p.anchor_override = r;
    p.open(.center, b);
}

/// The applet of the usual bar: the icon and the temperature in one line.
pub fn measure(ui: *Ui) f32 {
    return 7 + 16 + 5 + @ceil(ui.textWidth(tempText(ui), theme.body, .medium)) + 9;
}

pub fn draw(ui: *Ui, b: *Bar, x: f32, y: f32) f32 {
    const w = measure(ui);
    const r: Rect = .{ .x = x, .y = y, .w = w, .h = theme.item_height };
    _ = ui.button(b.hitId(.weather), r, theme.controlRadius(r.h));
    b.recordSlot(.weather, r);
    const ic = nowIcon();
    ui.icon(.{ .x = r.x + 7, .y = r.y + (r.h - 16) / 2, .w = 16, .h = 16 }, ic[0], ic[1]);
    const tr: Rect = .{ .x = r.x + 28, .y = r.y, .w = w - 28, .h = r.h };
    ui.label(tr, tempText(ui), theme.body, theme.text_primary, .medium, .start);
    return w;
}

test "the place hash follows the city and the unit" {
    const eq = std.testing.expectEqual;
    var a = center_settings.Settings.defaults();
    const none = placeHash(&a);
    a.city.set("Berlin");
    const berlin = placeHash(&a);
    try std.testing.expect(berlin != none);
    a.latitude = 52.52;
    a.longitude = 13.41;
    try eq(berlin, placeHash(&a));
    a.unit = .fahrenheit;
    try std.testing.expect(berlin != placeHash(&a));
}

test "the night is before sunrise and after sunset" {
    try std.testing.expect(!isNight(.{}));
    try std.testing.expect(isNight(.{ .now = 300, .sunrise = 400, .sunset = 1000 }));
    try std.testing.expect(!isNight(.{ .now = 700, .sunrise = 400, .sunset = 1000 }));
    try std.testing.expect(isNight(.{ .now = 1000, .sunrise = 400, .sunset = 1000 }));
}
