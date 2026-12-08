// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
const std = @import("std");
const i18n = @import("../core/i18n.zig");

pub const Place = struct { latitude: f64, longitude: f64 };

pub fn forecastUrl(buffer: []u8, place: Place) ![]const u8 {
    return std.fmt.bufPrint(buffer, "https://api.open-meteo.com/v1/forecast" ++
        "?latitude={d:.2}&longitude={d:.2}" ++
        "&current=temperature_2m,apparent_temperature,relative_humidity_2m," ++
        "weather_code,is_day,wind_speed_10m,uv_index,wind_direction_10m,wind_gusts_10m," ++
        "pressure_msl,visibility,precipitation,cloud_cover,dew_point_2m" ++
        "&daily=weather_code,temperature_2m_max,temperature_2m_min," ++
        "precipitation_probability_max,sunrise,sunset,uv_index_max,precipitation_sum" ++
        "&hourly=temperature_2m,precipitation_probability&forecast_hours=" ++
        std.fmt.comptimePrint("{d}", .{hour_max}) ++
        "&timezone=auto&forecast_days=7", .{ place.latitude, place.longitude });
}

/// The URL of the air quality request. This request is optional.
/// The weather page stays correct when it fails.
pub fn airUrl(buffer: []u8, place: Place) ![]const u8 {
    return std.fmt.bufPrint(buffer, "https://air-quality-api.open-meteo.com/v1/air-quality" ++
        "?latitude={d:.2}&longitude={d:.2}&current=us_aqi,pm2_5&timezone=auto", .{
        place.latitude, place.longitude,
    });
}

/// The URL of the city search. The place name comes back in the language
/// lang. Open-Meteo takes the ISO 639-1 code, the same as the Lang tag.
pub fn geocodeUrl(buffer: []u8, city: []const u8, lang: i18n.Lang) ![]const u8 {
    var w: std.Io.Writer = .fixed(buffer);
    try w.print(
        "https://geocoding-api.open-meteo.com/v1/search?count=1&language={s}&name=",
        .{@tagName(lang)},
    );
    for (city) |byte| {
        if (std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '.' or byte == '_') {
            try w.writeByte(byte);
        } else {
            try w.print("%{X:0>2}", .{byte});
        }
    }
    return w.buffered();
}

pub const Response = struct {
    current: struct {
        time: []const u8 = "",
        temperature_2m: f32,
        apparent_temperature: f32 = 0,
        relative_humidity_2m: f32 = 0,
        weather_code: u8,
        is_day: u8 = 1,
        wind_speed_10m: f32 = 0,
        uv_index: ?f32 = null,
        wind_direction_10m: ?f32 = null,
        wind_gusts_10m: ?f32 = null,
        pressure_msl: ?f32 = null,
        visibility: ?f32 = null,
        precipitation: ?f32 = null,
        cloud_cover: ?f32 = null,
        dew_point_2m: ?f32 = null,
    },
    daily: ?struct {
        time: []const []const u8,
        weather_code: []const u8,
        temperature_2m_max: []const f32,
        temperature_2m_min: []const f32,
        sunrise: []const ?[]const u8 = &.{},
        sunset: []const ?[]const u8 = &.{},
        uv_index_max: []const ?f32 = &.{},
        precipitation_probability_max: []const ?f32 = &.{},
        precipitation_sum: []const ?f32 = &.{},
    } = null,
    hourly: ?struct {
        time: []const []const u8 = &.{},
        temperature_2m: []const ?f32 = &.{},
        precipitation_probability: []const ?f32 = &.{},
    } = null,
};

/// The number of hours in the hourly strip.
pub const hour_max = 24;

/// The extra values of the weather page. A null value was not in the
/// response. The page does not show it.
pub const Details = struct {
    /// True when the request asked for imperial units (°F, mph, inch, ft).
    imperial: bool = false,
    uv: ?f32 = null,
    uv_max: ?f32 = null,
    wind_dir: ?f32 = null,
    gusts: ?f32 = null,
    /// Sea level pressure in hPa.
    pressure: ?f32 = null,
    /// Metres, or feet in imperial units.
    visibility: ?f32 = null,
    precipitation: ?f32 = null,
    rain_sum: ?f32 = null,
    rain_chance: ?f32 = null,
    cloud: ?f32 = null,
    dew_point: ?f32 = null,
    /// Local clock times in minutes after midnight.
    sunrise: ?u16 = null,
    sunset: ?u16 = null,
    now: ?u16 = null,
    aqi: ?f32 = null,
    pm25: ?f32 = null,
    /// The local hour of the first hourly value.
    hour_first: u8 = 0,
    hours: u8 = 0,
    hour_temp: [hour_max]?f32 = @splat(null),
    hour_rain: [hour_max]?f32 = @splat(null),
};

/// Copies the extra values out of a parsed response.
pub fn details(r: *const Response, imperial: bool) Details {
    const c = r.current;
    var d: Details = .{
        .imperial = imperial,
        .uv = c.uv_index,
        .wind_dir = c.wind_direction_10m,
        .gusts = c.wind_gusts_10m,
        .pressure = c.pressure_msl,
        .visibility = c.visibility,
        .precipitation = c.precipitation,
        .cloud = c.cloud_cover,
        .dew_point = c.dew_point_2m,
        .now = clock(c.time),
    };
    if (r.daily) |day| {
        d.sunrise = if (first([]const u8, day.sunrise)) |s| clock(s) else null;
        d.sunset = if (first([]const u8, day.sunset)) |s| clock(s) else null;
        d.uv_max = first(f32, day.uv_index_max);
        d.rain_chance = first(f32, day.precipitation_probability_max);
        d.rain_sum = first(f32, day.precipitation_sum);
    }
    if (r.hourly) |h| if (h.time.len > 0) {
        const n = @min(h.time.len, hour_max);
        d.hours = @intCast(n);
        d.hour_first = @intCast((clock(h.time[0]) orelse 0) / 60);
        for (0..n) |i| {
            d.hour_temp[i] = if (i < h.temperature_2m.len) h.temperature_2m[i] else null;
            const rain = h.precipitation_probability;
            d.hour_rain[i] = if (i < rain.len) rain[i] else null;
        }
    };
    return d;
}

fn first(comptime T: type, values: []const ?T) ?T {
    return if (values.len > 0) values[0] else null;
}

/// Reads "HH:MM" out of an ISO time ("2026-12-04T07:58") as minutes.
pub fn clock(iso: []const u8) ?u16 {
    if (iso.len < 16 or iso[10] != 'T' or iso[13] != ':') return null;
    const h = std.fmt.parseInt(u16, iso[11..13], 10) catch return null;
    const m = std.fmt.parseInt(u16, iso[14..16], 10) catch return null;
    if (h > 23 or m > 59) return null;
    return h * 60 + m;
}

const Air = struct {
    current: ?struct {
        us_aqi: ?f32 = null,
        pm2_5: ?f32 = null,
    } = null,
};

/// Adds the air quality values to d. A bad response adds nothing.
pub fn applyAir(d: *Details, a: std.mem.Allocator, text: []const u8) void {
    const opts: std.json.ParseOptions = .{ .ignore_unknown_fields = true };
    const air = std.json.parseFromSliceLeaky(Air, a, text, opts) catch return;
    const cur = air.current orelse return;
    d.aqi = cur.us_aqi;
    d.pm25 = cur.pm2_5;
}

/// Five steps for the UV index and the US AQI.
pub const Level = enum { low, moderate, high, very_high, extreme };

/// WHO UV index steps: 0-2, 3-5, 6-7, 8-10, 11+.
pub fn uvLevel(uv: f32) Level {
    const v = @round(uv);
    if (v < 3) return .low;
    if (v < 6) return .moderate;
    if (v < 8) return .high;
    if (v < 11) return .very_high;
    return .extreme;
}

pub fn uvLabel(l: Level) []const u8 {
    return switch (l) {
        inline else => |tag| i18n.t("center.uv." ++ @tagName(tag)),
    };
}

/// US AQI steps: 0-50, 51-100, 101-150, 151-200, 201+.
pub fn aqiLevel(aqi: f32) Level {
    const v = @round(aqi);
    if (v <= 50) return .low;
    if (v <= 100) return .moderate;
    if (v <= 150) return .high;
    if (v <= 200) return .very_high;
    return .extreme;
}

pub fn aqiLabel(l: Level) []const u8 {
    return switch (l) {
        inline else => |tag| i18n.t("center.aqi." ++ @tagName(tag)),
    };
}

/// The wind comes from this direction (8 compass points, in the UI language).
pub fn compass(degrees: f32) []const u8 {
    const step: u8 = @intFromFloat(@mod(@round(degrees / 45), 8));
    return switch (step) {
        0 => i18n.t("center.compass.n"),
        1 => i18n.t("center.compass.ne"),
        2 => i18n.t("center.compass.e"),
        3 => i18n.t("center.compass.se"),
        4 => i18n.t("center.compass.s"),
        5 => i18n.t("center.compass.sw"),
        6 => i18n.t("center.compass.w"),
        else => i18n.t("center.compass.nw"),
    };
}

pub fn parse(gpa: std.mem.Allocator, text: []const u8) !std.json.Parsed(Response) {
    return std.json.parseFromSlice(Response, gpa, text, .{ .ignore_unknown_fields = true });
}

pub const Sky = enum { clear, partly_cloudy, cloudy, fog, drizzle, rain, snow, showers, thunder, unknown };

pub fn sky(code: u8) Sky {
    return switch (code) {
        0 => .clear,
        1, 2 => .partly_cloudy,
        3 => .cloudy,
        45, 48 => .fog,
        51...57 => .drizzle,
        61...67 => .rain,
        71...77, 85, 86 => .snow,
        80...82 => .showers,
        95...99 => .thunder,
        else => .unknown,
    };
}

pub fn label(s: Sky) []const u8 {
    return switch (s) {
        inline else => |tag| i18n.t("center.sky." ++ @tagName(tag)),
    };
}

test "forecast url rounds the position to two decimals" {
    var buffer: [512]u8 = undefined;
    const url = try forecastUrl(&buffer, .{ .latitude = 35.68123, .longitude = 139.76712 });
    try std.testing.expect(std.mem.indexOf(u8, url, "latitude=35.68&longitude=139.77") != null);
    try std.testing.expect(std.mem.startsWith(u8, url, "https://api.open-meteo.com/v1/forecast?"));
}

test "geocode url escapes the city name" {
    var buffer: [256]u8 = undefined;
    const url = try geocodeUrl(&buffer, "São Paulo", .zh);
    try std.testing.expect(std.mem.endsWith(u8, url, "name=S%C3%A3o%20Paulo"));
    try std.testing.expect(std.mem.indexOf(u8, url, "&language=zh&") != null);
}

test "parse an Open-Meteo response" {
    const text =
        \\{"latitude":35.7,"current":{"time":"2026-12-02T10:00","temperature_2m":8.4,
        \\"apparent_temperature":6.1,"relative_humidity_2m":55,"weather_code":2,"is_day":1,
        \\"wind_speed_10m":7.2},"daily":{"time":["2026-12-02","2026-12-03"],
        \\"weather_code":[2,61],"temperature_2m_max":[12.1,10.0],
        \\"temperature_2m_min":[3.2,4.4],"precipitation_probability_max":[5,80]}}
    ;
    const parsed = try parse(std.testing.allocator, text);
    defer parsed.deinit();
    try std.testing.expectApproxEqAbs(@as(f32, 8.4), parsed.value.current.temperature_2m, 0.01);
    try std.testing.expectEqual(Sky.partly_cloudy, sky(parsed.value.current.weather_code));
    try std.testing.expectEqual(Sky.rain, sky(parsed.value.daily.?.weather_code[1]));
}

test "a response without the new fields gives no details" {
    const text =
        \\{"current":{"time":"2026-12-02T10:00","temperature_2m":8.4,"weather_code":2},
        \\"daily":{"time":["2026-12-02"],"weather_code":[2],"temperature_2m_max":[12.1],
        \\"temperature_2m_min":[3.2]}}
    ;
    const parsed = try parse(std.testing.allocator, text);
    defer parsed.deinit();
    const d = details(&parsed.value, false);
    try std.testing.expectEqual(@as(?f32, null), d.uv);
    try std.testing.expectEqual(@as(?f32, null), d.uv_max);
    try std.testing.expectEqual(@as(?f32, null), d.pressure);
    try std.testing.expectEqual(@as(?f32, null), d.rain_chance);
    try std.testing.expectEqual(@as(?u16, null), d.sunrise);
    try std.testing.expectEqual(@as(?u16, 600), d.now);
    try std.testing.expectEqual(@as(u8, 0), d.hours);
}

test "parse the new current, daily and hourly fields" {
    const text =
        \\{"current":{"time":"2026-12-04T22:00","temperature_2m":-1.0,"weather_code":3,
        \\"uv_index":0.0,"wind_direction_10m":104,"wind_gusts_10m":7.2,"pressure_msl":1040.6,
        \\"visibility":60.0,"precipitation":0.0,"cloud_cover":100,"dew_point_2m":null},
        \\"daily":{"time":["2026-12-04"],"weather_code":[3],"temperature_2m_max":[2.0],
        \\"temperature_2m_min":[-2.0],"sunrise":["2026-12-04T07:58"],
        \\"sunset":["2026-12-04T15:54"],"uv_index_max":[1.1],
        \\"precipitation_probability_max":[54],"precipitation_sum":[7.5]},
        \\"hourly":{"time":["2026-12-04T22:00","2026-12-04T23:00"],
        \\"temperature_2m":[-1.0,null],"precipitation_probability":[0,40]}}
    ;
    const parsed = try parse(std.testing.allocator, text);
    defer parsed.deinit();
    const d = details(&parsed.value, false);
    try std.testing.expectEqual(@as(?f32, 0), d.uv);
    try std.testing.expectEqual(@as(?f32, 1040.6), d.pressure);
    try std.testing.expectEqual(@as(?f32, null), d.dew_point);
    try std.testing.expectEqual(@as(?u16, 7 * 60 + 58), d.sunrise);
    try std.testing.expectEqual(@as(?u16, 15 * 60 + 54), d.sunset);
    try std.testing.expectEqual(@as(?f32, 54), d.rain_chance);
    try std.testing.expectEqual(@as(u8, 2), d.hours);
    try std.testing.expectEqual(@as(u8, 22), d.hour_first);
    try std.testing.expectEqual(@as(?f32, null), d.hour_temp[1]);
    try std.testing.expectEqual(@as(?f32, 40), d.hour_rain[1]);
    try std.testing.expectEqualStrings("E", compass(d.wind_dir.?));
}

test "air quality is optional" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: Details = .{};
    applyAir(&d, arena.allocator(), "not json");
    try std.testing.expectEqual(@as(?f32, null), d.aqi);
    applyAir(&d, arena.allocator(), "{\"current\":{\"us_aqi\":63,\"pm2_5\":22.8}}");
    try std.testing.expectEqual(@as(?f32, 63), d.aqi);
    try std.testing.expectEqual(Level.moderate, aqiLevel(d.aqi.?));
}

test "levels, clock and compass" {
    try std.testing.expectEqual(Level.low, uvLevel(2.4));
    try std.testing.expectEqual(Level.moderate, uvLevel(2.6));
    try std.testing.expectEqual(Level.very_high, uvLevel(10.4));
    try std.testing.expectEqual(Level.extreme, uvLevel(11));
    try std.testing.expectEqual(Level.extreme, aqiLevel(301));
    try std.testing.expectEqual(@as(?u16, null), clock("2026-12-04"));
    try std.testing.expectEqualStrings("N", compass(350));
    try std.testing.expectEqualStrings("NW", compass(-45));
}

test "the forecast url fits the worker buffer" {
    var buffer: [768]u8 = undefined;
    const url = try forecastUrl(&buffer, .{ .latitude = -35.68123, .longitude = -139.76712 });
    try std.testing.expect(std.mem.indexOf(u8, url, "forecast_hours=24&") != null);
    var air: [256]u8 = undefined;
    _ = try airUrl(&air, .{ .latitude = -35.68123, .longitude = -139.76712 });
}
