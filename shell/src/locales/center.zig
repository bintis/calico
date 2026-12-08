// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! UI text of the center popup (src/center/): English and Chinese side by side.
//! Keys are "center.<area>.<item>" in code: i18n.t("center.<area>.<item>").
//! Rules (src/core/i18n.zig checks them when the code compiles):
//! - Every entry has en and zh.
//! - All languages use the same placeholders. Use argument indexes
//!   ("{1s} {0d}") when a language needs another word order.
//! Keep the entries sorted by key inside each area.
const Text = @import("../core/i18n.zig").Text;

// ---- aqi: US AQI level badge ------------------------------------------------
pub const @"aqi.extreme" = Text{ .en = "Very unhealthy", .zh = "重度污染" };
pub const @"aqi.high" = Text{ .en = "Poor", .zh = "轻度污染" };
pub const @"aqi.low" = Text{ .en = "Good", .zh = "优" };
pub const @"aqi.moderate" = Text{ .en = "Fair", .zh = "良" };
pub const @"aqi.very_high" = Text{ .en = "Unhealthy", .zh = "中度污染" };

// ---- calendar: calendar tab -------------------------------------------------
pub const @"calendar.back_today" = Text{ .en = "Back to today", .zh = "回到今天" };
pub const @"calendar.days_after" = Text{ .en = "In {d} days", .zh = "{d} 天后" };
pub const @"calendar.days_before" = Text{ .en = "{d} days ago", .zh = "{d} 天前" };
pub const @"calendar.month_cell" = Text{ .en = "{s}", .zh = "{s}月" };
pub const @"calendar.tomorrow" = Text{ .en = "Tomorrow", .zh = "明天" };
pub const @"calendar.year" = Text{ .en = "{d}", .zh = "{d}年" };
pub const @"calendar.yesterday" = Text{ .en = "Yesterday", .zh = "昨天" };

// ---- compass: the direction the wind comes from (8 points) ------------------
pub const @"compass.e" = Text{ .en = "E", .zh = "东" };
pub const @"compass.n" = Text{ .en = "N", .zh = "北" };
pub const @"compass.ne" = Text{ .en = "NE", .zh = "东北" };
pub const @"compass.nw" = Text{ .en = "NW", .zh = "西北" };
pub const @"compass.s" = Text{ .en = "S", .zh = "南" };
pub const @"compass.se" = Text{ .en = "SE", .zh = "东南" };
pub const @"compass.sw" = Text{ .en = "SW", .zh = "西南" };
pub const @"compass.w" = Text{ .en = "W", .zh = "西" };

// ---- day: relative day names ------------------------------------------------
pub const @"day.today" = Text{ .en = "Today", .zh = "今天" };

// ---- media: media tab and media card ----------------------------------------
pub const @"media.checking" = Text{ .en = "Checking…", .zh = "正在检查…" };
pub const @"media.idle_player" = Text{
    .en = "{s} · Not playing",
    .zh = "{s} · 未在播放",
};
pub const @"media.lyrics_lrc" = Text{ .en = ".lrc file", .zh = ".lrc 文件" };
pub const @"media.lyrics_mpd" = Text{ .en = "MPD tags", .zh = "MPD 标签" };
pub const @"media.mpd_connected" = Text{ .en = "Connected {s}", .zh = "已连接 {s}" };
pub const @"media.mpd_failed" = Text{
    .en = "MPD unavailable ({s})",
    .zh = "MPD 不可用（{s}）",
};
pub const @"media.mpd_off" = Text{ .en = "MPD off", .zh = "MPD 已关闭" };
pub const @"media.mpris" = Text{ .en = "MPRIS players", .zh = "MPRIS 播放器" };
pub const @"media.no_player" = Text{
    .en = "No player found",
    .zh = "未检测到播放器",
};
pub const @"media.nothing_playing" = Text{
    .en = "Nothing is playing",
    .zh = "没有正在播放的媒体",
};
pub const @"media.paused" = Text{ .en = "Paused", .zh = "已暂停" };
pub const @"media.playing" = Text{ .en = "Playing", .zh = "正在播放" };
pub const @"media.settings" = Text{ .en = "Media Settings", .zh = "媒体设置" };
pub const @"media.sources" = Text{ .en = "Sources", .zh = "播放来源" };
pub const @"media.sources_hint" = Text{
    .en = "The center reads the current media from these sources",
    .zh = "中心从这些来源读取正在播放的媒体",
};
pub const @"media.start_hint" = Text{
    .en = "Start a player or MPD to control it here",
    .zh = "启动播放器或 MPD 后在此控制",
};
pub const @"media.tip_lyrics" = Text{
    .en = "Lyrics come from MPD tags, .lrc files or MPRIS.",
    .zh = "歌词来自 MPD 标签、.lrc 文件或 MPRIS。",
};
pub const @"media.tip_mpd" = Text{
    .en = "Change the MPD address and the music folder in Settings.",
    .zh = "MPD 的地址和音乐目录在设置中修改。",
};
pub const @"media.tip_mpris" = Text{
    .en = "Players with MPRIS support show here automatically.",
    .zh = "支持 MPRIS 的播放器会自动显示在这里。",
};
pub const @"media.tips" = Text{ .en = "Tips", .zh = "提示" };
pub const @"media.unknown_artist" = Text{
    .en = "Unknown artist",
    .zh = "未知艺术家",
};

// ---- overview: overview tab -------------------------------------------------
pub const @"overview.system" = Text{ .en = "System", .zh = "系统" };

// ---- sky: weather condition (WMO code group) --------------------------------
pub const @"sky.clear" = Text{ .en = "Clear", .zh = "晴" };
pub const @"sky.cloudy" = Text{ .en = "Cloudy", .zh = "阴" };
pub const @"sky.drizzle" = Text{ .en = "Drizzle", .zh = "毛毛雨" };
pub const @"sky.fog" = Text{ .en = "Fog", .zh = "雾" };
pub const @"sky.partly_cloudy" = Text{ .en = "Partly cloudy", .zh = "少云" };
pub const @"sky.rain" = Text{ .en = "Rain", .zh = "雨" };
pub const @"sky.showers" = Text{ .en = "Showers", .zh = "阵雨" };
pub const @"sky.snow" = Text{ .en = "Snow", .zh = "雪" };
pub const @"sky.thunder" = Text{ .en = "Thunderstorm", .zh = "雷雨" };
pub const @"sky.unknown" = Text{ .en = "Unknown", .zh = "未知" };

// ---- status: popup state before the dashboard is ready ----------------------
pub const @"status.starting" = Text{ .en = "Starting…", .zh = "正在启动…" };
pub const @"status.unavailable" = Text{
    .en = "Dashboard unavailable",
    .zh = "仪表盘不可用",
};

// ---- system: system tab and overview meters ---------------------------------
pub const @"system.cache" = Text{
    .en = "Cache {d:.1}G",
    .zh = "缓存 {d:.1}G",
};
pub const @"system.col_rate" = Text{ .en = "Rate", .zh = "速率" };
pub const @"system.col_total" = Text{ .en = "Total", .zh = "累计" };
pub const @"system.cores" = Text{ .en = "Cores", .zh = "核心" };
pub const @"system.cpu" = Text{ .en = "Processor", .zh = "处理器" };
pub const @"system.disk" = Text{ .en = "Disk", .zh = "磁盘" };
pub const @"system.disk_io" = Text{
    .en = "Read {s} · Write {s}",
    .zh = "读 {s} · 写 {s}",
};
pub const @"system.empty_disk" = Text{
    .en = "No disk activity",
    .zh = "暂无磁盘读写活动",
};
pub const @"system.empty_vram" = Text{
    .en = "No process uses VRAM",
    .zh = "暂无进程占用显存",
};
pub const @"system.memory" = Text{ .en = "Memory", .zh = "内存" };
pub const @"system.network" = Text{ .en = "Network", .zh = "网络" };
pub const @"system.no_gpu" = Text{
    .en = "No discrete GPU found",
    .zh = "未检测到独立 GPU",
};
pub const @"system.process" = Text{ .en = "Process", .zh = "进程" };
pub const @"system.root" = Text{ .en = "Root /", .zh = "根目录 /" };
pub const @"system.sampling" = Text{
    .en = "Sampling processes…",
    .zh = "正在采样进程…",
};
pub const @"system.sort_cpu" = Text{ .en = "CPU usage", .zh = "CPU 占用" };
pub const @"system.sort_disk" = Text{ .en = "Disk I/O", .zh = "磁盘读写" };
pub const @"system.sort_memory" = Text{ .en = "Memory usage", .zh = "内存占用" };
pub const @"system.sort_vram" = Text{ .en = "GPU memory", .zh = "GPU / 显存" };
pub const @"system.top_processes" = Text{ .en = "Top processes", .zh = "进程排行" };
pub const @"system.trend" = Text{ .en = "Trend", .zh = "趋势" };
pub const @"system.uptime_load" = Text{
    .en = "{s}  ·  Load {s}",
    .zh = "{s}  ·  负载 {s}",
};
pub const @"system.used" = Text{ .en = "Used {s}", .zh = "已用 {s}" };
pub const @"system.vram" = Text{ .en = "VRAM", .zh = "显存" };
pub const @"system.vram_value" = Text{ .en = "VRAM {s}", .zh = "显存 {s}" };

// ---- tab: tab names of the popup and of the settings page -------------------
pub const @"tab.calendar" = Text{ .en = "Calendar", .zh = "日历" };
pub const @"tab.media" = Text{ .en = "Media", .zh = "媒体" };
pub const @"tab.overview" = Text{ .en = "Overview", .zh = "概览" };
pub const @"tab.system" = Text{ .en = "System", .zh = "系统" };
pub const @"tab.wallpapers" = Text{ .en = "Wallpapers", .zh = "壁纸" };
pub const @"tab.weather" = Text{ .en = "Weather", .zh = "天气" };

// ---- uptime: time since boot ------------------------------------------------
pub const @"uptime.days" = Text{ .en = "Up {d}d {d}h", .zh = "运行 {d}天{d}时" };
pub const @"uptime.hours" = Text{ .en = "Up {d}h {d}m", .zh = "运行 {d}时{d}分" };
pub const @"uptime.minutes" = Text{ .en = "Up {d}m", .zh = "运行 {d}分" };

// ---- uv: WHO UV index level badge -------------------------------------------
pub const @"uv.extreme" = Text{ .en = "Extreme", .zh = "极高" };
pub const @"uv.high" = Text{ .en = "High", .zh = "高" };
pub const @"uv.low" = Text{ .en = "Low", .zh = "低" };
pub const @"uv.moderate" = Text{ .en = "Moderate", .zh = "中等" };
pub const @"uv.very_high" = Text{ .en = "Very high", .zh = "很高" };

// ---- wallpapers: wallpaper tab ----------------------------------------------
pub const @"wallpapers.count" = Text{ .en = "{d} images", .zh = "{d} 张" };
pub const @"wallpapers.empty" = Text{
    .en = "No images or live wallpapers found",
    .zh = "没有找到图片或动态壁纸",
};
pub const @"wallpapers.live" = Text{ .en = "Live wallpaper", .zh = "动态壁纸" };
pub const @"wallpapers.live_tag" = Text{ .en = "Live", .zh = "动态" };

// ---- weather: weather tab and weather card ----------------------------------
pub const @"weather.air_quality" = Text{
    .en = "Air quality (US AQI)",
    .zh = "空气质量 (US AQI)",
};
pub const @"weather.city_not_found" = Text{
    .en = "City not found",
    .zh = "找不到这个城市",
};
pub const @"weather.cloud_cover" = Text{
    .en = "Cloud cover {d:.0}%",
    .zh = "云量 {d:.0}%",
};
pub const @"weather.dew_point" = Text{
    .en = "Dew point {d:.0}{s}",
    .zh = "露点 {d:.0}{s}",
};
pub const @"weather.failed" = Text{
    .en = "Weather update failed",
    .zh = "天气更新失败",
};
pub const @"weather.feels_like_place" = Text{
    .en = "Feels like {d:.0}{s}  ·  {s}",
    .zh = "体感 {d:.0}{s}  ·  {s}",
};
pub const @"weather.gusts" = Text{
    .en = "Gusts {d:.0} {s}",
    .zh = "阵风 {d:.0} {s}",
};
pub const @"weather.humidity" = Text{ .en = "Humidity", .zh = "湿度" };
pub const @"weather.network_failed" = Text{
    .en = "Network request failed",
    .zh = "网络请求失败",
};
pub const @"weather.next_24h" = Text{ .en = "Next 24 hours", .zh = "未来 24 小时" };
pub const @"weather.no_city" = Text{
    .en = "Set a city in Settings",
    .zh = "请在设置中填写城市",
};
pub const @"weather.no_data" = Text{ .en = "No weather data", .zh = "没有天气数据" };
pub const @"weather.now" = Text{ .en = "Now", .zh = "现在" };
pub const @"weather.open_settings" = Text{ .en = "Open Settings", .zh = "打开设置" };
pub const @"weather.precip_now" = Text{
    .en = "Now {d:.1} {s}",
    .zh = "当前降水 {d:.1} {s}",
};
pub const @"weather.precip_today" = Text{
    .en = "Today {d:.1} {s}",
    .zh = "今日 {d:.1} {s}",
};
pub const @"weather.pressure" = Text{ .en = "Pressure", .zh = "气压" };
pub const @"weather.rain_chance" = Text{ .en = "Rain chance", .zh = "降水概率" };
pub const @"weather.sun" = Text{ .en = "Sunrise / Sunset", .zh = "日出 / 日落" };
pub const @"weather.updating" = Text{ .en = "Updating…", .zh = "正在更新…" };
pub const @"weather.uv" = Text{ .en = "UV index", .zh = "紫外线" };
pub const @"weather.uv_max" = Text{
    .en = "Today max {d:.0}",
    .zh = "今日最高 {d:.0}",
};
pub const @"weather.visibility" = Text{ .en = "Visibility", .zh = "能见度" };
pub const @"weather.wind" = Text{ .en = "Wind", .zh = "风" };
pub const @"weather.wind_from" = Text{ .en = "{s} wind  ", .zh = "{s}风  " };
