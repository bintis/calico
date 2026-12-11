// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! UI text of the settings program (src/settings/): English and Chinese side by side.
//! Keys are "settings.<area>.<item>" in code: i18n.t("settings.<area>.<item>").
//! Rules (src/core/i18n.zig checks them when the code compiles):
//! - Every entry has en and zh.
//! - All languages use the same placeholders. Use argument indexes
//!   ("{1s} {0d}") when a language needs another word order.
//! Keep the entries sorted by key inside each area.
const Text = @import("../core/i18n.zig").Text;

// ---- app
pub const @"app.banner_parse" = Text{
    .en = "shell.toml line {d}: {s}. The shell keeps the last valid settings.",
    .zh = "shell.toml 第 {d} 行：{s}。外壳继续使用上一次有效的设置。",
};
pub const @"app.banner_write" = Text{
    .en = "Cannot write shell.toml. Check the permissions of the directory.",
    .zh = "不能写入 shell.toml。请检查目录的权限。",
};
pub const @"app.display_rescanned" = Text{
    .en = "Scanned the displays again ({d} main displays)",
    .zh = "已重新扫描显示器 ({d} 台主屏)",
};
pub const @"app.display_reset" = Text{
    .en = "Reset to the current hardware state",
    .zh = "已重置为当前硬件状态",
};
pub const @"app.display_saved" = Text{
    .en = "Saved the configuration of {d} displays and applied it live",
    .zh = "已保存 {d} 台显示器配置并实时应用",
};
pub const @"app.fcitx_failed" = Text{
    .en = "Cannot write the Fcitx5 configuration",
    .zh = "写入 Fcitx5 配置失败",
};
pub const @"app.fcitx_written" = Text{
    .en = "Wrote a clean, minimal Fcitx5 configuration for Wayland",
    .zh = "已写入纯净 Wayland Fcitx5 精简配置",
};
pub const @"app.hypr_applied" = Text{
    .en = "Updated hyprland.lua and applied it live",
    .zh = "已更新 hyprland.lua 并实时应用",
};
pub const @"app.hypr_hooked" = Text{
    .en = "Wrote the load entry for ~/.config/calico/hyprland.lua",
    .zh = "已写入 ~/.config/calico/hyprland.lua 加载项",
};
pub const @"app.hypr_no_socket" = Text{
    .en = "Saved hyprland.lua (no connection to the Hyprland socket)",
    .zh = "已保存 hyprland.lua（Hyprland 套接字未连接）",
};
pub const @"app.hypr_not_found" = Text{
    .en = "~/.config/calico/hyprland.lua not found",
    .zh = "未找到 ~/.config/calico/hyprland.lua",
};
pub const @"app.pick_avatar" = Text{
    .en = "Select an avatar image",
    .zh = "选择头像图片",
};
pub const @"app.pick_video" = Text{
    .en = "Select a video wallpaper",
    .zh = "选择视频壁纸",
};
pub const @"app.pick_tray_icon_dir" = Text{
    .en = "Select the tray icon folder",
    .zh = "选择托盘图标目录",
};
pub const @"app.pick_wall_dir" = Text{
    .en = "Select the wallpaper folder",
    .zh = "选择壁纸目录",
};
pub const @"app.search" = Text{ .en = "Search settings", .zh = "搜索设置" };
pub const @"app.search_empty" = Text{
    .en = "No matching settings or shortcuts",
    .zh = "未找到匹配的设置项或快捷键",
};
pub const @"app.search_hint" = Text{
    .en = "Search pages, options, or shortcuts (Ctrl+F)",
    .zh = "搜索页面、设置项或快捷键 (Ctrl+F)",
};
pub const @"app.shell_no_answer" = Text{
    .en = "The shell did not answer",
    .zh = "外壳没有回答",
};
pub const @"app.shell_released" = Text{
    .en = "The shell released {d:.1} MB",
    .zh = "外壳交还了 {d:.1} MB",
};
pub const @"app.sysmon" = Text{ .en = "System Monitor", .zh = "系统监视器" };
pub const @"app.title" = Text{ .en = "Settings", .zh = "设置" };
pub const @"app.window_title" = Text{
    .en = "Calico Settings",
    .zh = "Calico 设置",
};

// ---- common
pub const @"common.always" = Text{ .en = "Always", .zh = "总是" };
pub const @"common.auto" = Text{ .en = "Auto", .zh = "自动" };
pub const @"common.bottom" = Text{ .en = "Bottom", .zh = "底部" };
pub const @"common.browse" = Text{ .en = "Browse…", .zh = "浏览…" };
pub const @"common.center" = Text{ .en = "Center", .zh = "中间" };
pub const @"common.current" = Text{ .en = "Current: {s}", .zh = "当前：{s}" };
pub const @"common.dark" = Text{ .en = "Dark", .zh = "深色" };
pub const @"common.default" = Text{ .en = "Default", .zh = "默认" };
pub const @"common.edit_desktop" = Text{ .en = "Edit desktop", .zh = "编辑桌面" };
pub const @"common.follow_appearance" = Text{
    .en = "Follow appearance",
    .zh = "跟随外观",
};
pub const @"common.grid" = Text{ .en = "Grid", .zh = "网格" };
pub const @"common.icon_size" = Text{ .en = "Icon size", .zh = "图标大小" };
pub const @"common.in_use" = Text{ .en = "In use", .zh = "使用中" };
pub const @"common.left" = Text{ .en = "Left", .zh = "左侧" };
pub const @"common.light" = Text{ .en = "Light", .zh = "浅色" };
pub const @"common.list" = Text{ .en = "List", .zh = "列表" };
pub const @"common.media" = Text{ .en = "Media", .zh = "媒体" };
pub const @"common.never" = Text{ .en = "Never", .zh = "从不" };
pub const @"common.no_change" = Text{ .en = "No change", .zh = "不更改" };
pub const @"common.off" = Text{ .en = "Off", .zh = "已关闭" };
pub const @"common.pill" = Text{ .en = "Pill", .zh = "胶囊" };
pub const @"common.position" = Text{ .en = "Position", .zh = "位置" };
pub const @"common.reset_default" = Text{
    .en = "Restore defaults",
    .zh = "恢复默认",
};
pub const @"common.right" = Text{ .en = "Right", .zh = "右侧" };
pub const @"common.rounded" = Text{ .en = "Rounded", .zh = "圆角" };
pub const @"common.square" = Text{ .en = "Square", .zh = "直角" };
pub const @"common.style" = Text{ .en = "Style", .zh = "样式" };
pub const @"common.top" = Text{ .en = "Top", .zh = "顶部" };
pub const @"common.use" = Text{ .en = "Use", .zh = "选用" };
pub const @"common.weather" = Text{ .en = "Weather", .zh = "天气" };
pub const @"common.window" = Text{ .en = "Active window", .zh = "活动窗口" };

// ---- model
pub const @"model.keep" = Text{ .en = "Keep", .zh = "保持" };
pub const @"model.min_1" = Text{ .en = "1 min", .zh = "1 分钟" };
pub const @"model.min_10" = Text{ .en = "10 min", .zh = "10 分钟" };
pub const @"model.min_15" = Text{ .en = "15 min", .zh = "15 分钟" };
pub const @"model.min_30" = Text{ .en = "30 min", .zh = "30 分钟" };
pub const @"model.min_5" = Text{ .en = "5 min", .zh = "5 分钟" };
pub const @"model.repeat_fast" = Text{ .en = "Fast", .zh = "较快" };
pub const @"model.repeat_max" = Text{ .en = "Very fast", .zh = "极速" };
pub const @"model.repeat_normal" = Text{ .en = "Normal", .zh = "标准" };
pub const @"model.sec_15" = Text{ .en = "15 s", .zh = "15 秒" };
pub const @"model.sec_3" = Text{ .en = "3 s", .zh = "3 秒" };
pub const @"model.sec_5" = Text{ .en = "5 s", .zh = "5 秒" };
pub const @"model.sec_8" = Text{ .en = "8 s", .zh = "8 秒" };

// ---- page
pub const @"page.about" = Text{ .en = "About", .zh = "关于" };
pub const @"page.advanced" = Text{ .en = "Advanced", .zh = "高级" };
pub const @"page.appearance" = Text{ .en = "Appearance", .zh = "外观" };
pub const @"page.bar" = Text{ .en = "Bar", .zh = "顶栏" };
pub const @"page.center" = Text{ .en = "Dashboard", .zh = "仪表盘" };
pub const @"page.desktop" = Text{ .en = "Desktop", .zh = "桌面" };
pub const @"page.displays" = Text{ .en = "Displays", .zh = "显示器" };
pub const @"page.dock" = Text{ .en = "Dock", .zh = "程序坞" };
pub const @"page.hyprland" = Text{ .en = "Windows", .zh = "窗口" };
pub const @"page.workspaces" = Text{ .en = "Workspaces", .zh = "工作区" };
pub const @"page.ime" = Text{ .en = "Input Method", .zh = "输入法" };
pub const @"page.launcher" = Text{ .en = "Launcher", .zh = "启动器" };
pub const @"page.lock" = Text{ .en = "Lock & Power", .zh = "锁屏与电源" };
pub const @"page.network" = Text{ .en = "Network", .zh = "网络" };
pub const @"page.notifications" = Text{ .en = "Notifications", .zh = "通知" };
pub const @"page.plugins" = Text{ .en = "Plugins", .zh = "插件" };
pub const @"page.resources" = Text{ .en = "Resources", .zh = "资源" };
pub const @"page.shortcuts" = Text{ .en = "Shortcuts", .zh = "快捷键" };
pub const @"page.sound" = Text{ .en = "Sound", .zh = "声音" };
pub const @"page.window_rules" = Text{ .en = "Window Rules", .zh = "窗口规则" };

// ---- appearance
pub const @"appearance.accent" = Text{ .en = "Accent color", .zh = "强调色" };
pub const @"appearance.animations" = Text{
    .en = "UI animations",
    .zh = "界面动画",
};
pub const @"appearance.auto_shade" = Text{
    .en = "Derive card and text colors",
    .zh = "自动推导卡片与文字配色",
};
pub const @"appearance.auto_shade_sub" = Text{
    .en = "Balance the card shade and the text contrast from the background color",
    .zh = "根据底色自动平衡容器明暗与文字对比度",
};
pub const @"appearance.avatar" = Text{ .en = "Avatar", .zh = "头像" };
pub const @"appearance.background" = Text{ .en = "Background color", .zh = "背景底色" };
pub const @"appearance.blur" = Text{ .en = "Background blur", .zh = "背景模糊" };
pub const @"appearance.blur_passes" = Text{ .en = "Blur passes", .zh = "模糊迭代" };
pub const @"appearance.blur_size" = Text{ .en = "Blur radius", .zh = "模糊半径" };
pub const @"appearance.cursor_size" = Text{ .en = "Cursor size", .zh = "光标大小" };
pub const @"appearance.cursor_theme" = Text{ .en = "Cursor theme", .zh = "光标主题" };
pub const @"appearance.display_name" = Text{ .en = "Display name", .zh = "显示名称" };
pub const @"appearance.font" = Text{ .en = "Font", .zh = "字体" };
pub const @"appearance.font_presets" = Text{
    .en = "Font presets",
    .zh = "字体预设",
};
pub const @"appearance.font_scale" = Text{ .en = "Font scale", .zh = "字号缩放" };
pub const @"appearance.glass" = Text{ .en = "Transparency", .zh = "透明效果" };
pub const @"appearance.gtk" = Text{ .en = "GTK apps", .zh = "GTK 应用" };
pub const @"appearance.gtk_scheme" = Text{ .en = "Color scheme", .zh = "配色方案" };
pub const @"appearance.gtk_theme" = Text{ .en = "GTK theme", .zh = "GTK 主题" };
pub const @"appearance.hover_lift" = Text{ .en = "Lift on hover", .zh = "悬停抬起" };
pub const @"appearance.icon_theme" = Text{
    .en = "Icon theme (XDG)",
    .zh = "图标主题 (XDG)",
};
pub const @"appearance.icons" = Text{ .en = "Icons", .zh = "图标" };
pub const @"appearance.language" = Text{ .en = "Language", .zh = "语言" };
pub const @"appearance.mon_scale" = Text{
    .en = "Display scale",
    .zh = "显示器缩放",
};
pub const @"appearance.morph" = Text{ .en = "Open and close morph", .zh = "进出形变" };
pub const @"appearance.motion" = Text{
    .en = "Animation and switching",
    .zh = "动画与切换",
};
pub const @"appearance.native_blur" = Text{
    .en = "Compositor-managed blur",
    .zh = "由合成器接管模糊",
};
pub const @"appearance.native_blur_sub" = Text{
    .en = "The compositor blurs the bar, Dock and popups by pixel: smooth round corners",
    .zh = "顶栏、程序坞与弹窗的背景模糊交给合成器逐像素处理，圆角更平滑",
};
pub const @"appearance.noise" = Text{ .en = "Noise", .zh = "噪点" };
pub const @"appearance.opacity" = Text{ .en = "Opacity", .zh = "不透明度" };
pub const @"appearance.open" = Text{ .en = "Open", .zh = "打开" };
pub const @"appearance.palette" = Text{
    .en = "Palette and theme builder",
    .zh = "调色盘与主题构造",
};
pub const @"appearance.preset_aurora" = Text{ .en = "Aurora Cyan", .zh = "极光青" };
pub const @"appearance.preset_dracula" = Text{
    .en = "Dracula Purple",
    .zh = "德古拉紫",
};
pub const @"appearance.preset_mocha" = Text{ .en = "Mocha Night", .zh = "摩卡夜" };
pub const @"appearance.preset_night" = Text{
    .en = "Night Violet",
    .zh = "暗夜紫韵",
};
pub const @"appearance.preset_sand" = Text{ .en = "Warm Sand", .zh = "暖沙浅" };
pub const @"appearance.preset_space" = Text{ .en = "Deep Space", .zh = "宇宙深空" };
pub const @"appearance.presets" = Text{ .en = "Presets", .zh = "预设方案" };
pub const @"appearance.profile" = Text{ .en = "Profile", .zh = "个人资料" };
pub const @"appearance.quick_pick" = Text{ .en = "Quick pick", .zh = "快捷选择" };
pub const @"appearance.reduce_motion" = Text{ .en = "Reduce motion", .zh = "减少动画" };
pub const @"appearance.reflections" = Text{
    .en = "Card reflections",
    .zh = "卡片倒影",
};
pub const @"appearance.rim" = Text{ .en = "Edge highlight", .zh = "边缘高光" };
pub const @"appearance.shape" = Text{ .en = "Shape style", .zh = "几何风格" };
pub const @"appearance.sw_coverflow" = Text{
    .en = "Cover Flow",
    .zh = "Cover Flow",
};
pub const @"appearance.sw_niri" = Text{
    .en = "Niri",
    .zh = "Niri",
};
pub const @"appearance.sw_umbriel" = Text{
    .en = "Umbriel",
    .zh = "Umbriel",
};
pub const @"appearance.sw_waterfall" = Text{
    .en = "3D waterfall",
    .zh = "3D 瀑布流",
};
pub const @"appearance.switcher" = Text{
    .en = "Alt+Tab style",
    .zh = "Alt+Tab 样式",
};
pub const @"appearance.theme" = Text{ .en = "Theme", .zh = "主题" };
pub const @"appearance.theme_custom" = Text{ .en = "Custom", .zh = "自定义" };
pub const @"appearance.theme_glass" = Text{ .en = "Glass", .zh = "毛玻璃" };
pub const @"appearance.theme_liquid" = Text{ .en = "Liquid Glass", .zh = "液态玻璃" };
pub const @"appearance.tint" = Text{ .en = "Wallpaper tint", .zh = "壁纸着色" };
pub const @"appearance.user" = Text{ .en = "User", .zh = "用户" };
pub const @"appearance.vibrancy" = Text{ .en = "Vibrancy", .zh = "鲜艳度" };
pub const @"appearance.wallpaper_colors" = Text{
    .en = "Colors from wallpaper",
    .zh = "壁纸取色",
};

// ---- bar
pub const @"bar.accent_fill" = Text{ .en = "Accent", .zh = "强调色" };
pub const @"bar.add_island" = Text{ .en = "Add island", .zh = "添加分岛" };
pub const @"bar.applet_apps" = Text{ .en = "Running apps", .zh = "运行中应用" };
pub const @"bar.applet_battery" = Text{ .en = "Battery", .zh = "电池" };
pub const @"bar.applet_clock" = Text{ .en = "Clock and center", .zh = "时钟与中心" };
pub const @"bar.applet_ime" = Text{ .en = "Input method", .zh = "输入法" };
pub const @"bar.applet_launcher" = Text{ .en = "Launcher", .zh = "启动器" };
pub const @"bar.applet_media" = Text{ .en = "Media", .zh = "媒体" };
pub const @"bar.applet_network" = Text{ .en = "Network", .zh = "网络" };
pub const @"bar.applet_notifications" = Text{ .en = "Notifications", .zh = "通知" };
pub const @"bar.applet_plugin" = Text{ .en = "Plugin", .zh = "插件" };
pub const @"bar.applet_power" = Text{ .en = "Power", .zh = "电源" };
pub const @"bar.applet_resources" = Text{
    .en = "System resources",
    .zh = "系统资源",
};
pub const @"bar.applet_separator" = Text{ .en = "Separator", .zh = "分隔线" };
pub const @"bar.applet_show_desktop" = Text{ .en = "Show desktop", .zh = "显示桌面" };
pub const @"bar.applet_spacer" = Text{ .en = "Spacer", .zh = "空白间隔" };
pub const @"bar.applet_tiling" = Text{ .en = "Window layout", .zh = "窗口排布" };
pub const @"bar.applet_tray" = Text{ .en = "System tray", .zh = "系统托盘" };
pub const @"bar.applet_volume" = Text{ .en = "Sound", .zh = "声音" };
pub const @"bar.applet_weather" = Text{ .en = "Weather", .zh = "天气" };
pub const @"bar.applet_workspaces" = Text{ .en = "Workspaces", .zh = "工作区" };
pub const @"bar.custom_mode" = Text{ .en = "Layout mode", .zh = "布局模式" };
pub const @"bar.free_islands" = Text{
    .en = "Free islands (multi-instance)",
    .zh = "自由分岛（多实例）",
};
pub const @"bar.island_n" = Text{ .en = "Island #{d}", .zh = "分岛 #{d}" };
pub const @"bar.preset_zones" = Text{ .en = "Standard zones", .zh = "标准分区" };
pub const @"bar.target_island" = Text{
    .en = "Add component to Island #{d}",
    .zh = "添加组件到分岛 #{d}",
};
pub const @"bar.capsule" = Text{ .en = "Main capsule", .zh = "主胶囊" };
pub const @"bar.capsule_mode" = Text{ .en = "Display mode", .zh = "显示模式" };
pub const @"bar.capsule_order" = Text{
    .en = "Main capsule order",
    .zh = "主胶囊排序",
};
pub const @"bar.capsule_side" = Text{ .en = "Side by side", .zh = "并排" };
pub const @"bar.capsule_smart" = Text{ .en = "Smart", .zh = "智能" };
pub const @"bar.clock" = Text{ .en = "Clock", .zh = "时钟" };
pub const @"bar.clock_24h" = Text{ .en = "24-hour clock", .zh = "24 小时制" };
pub const @"bar.clock_date" = Text{ .en = "Show date", .zh = "显示日期" };
pub const @"bar.clock_seconds" = Text{ .en = "Show seconds", .zh = "显示秒" };
pub const @"bar.date_time" = Text{ .en = "Date and time", .zh = "日期时间" };
pub const @"bar.drop_here" = Text{
    .en = "Drag applets here",
    .zh = "拖动组件到这里",
};
pub const @"bar.enabled" = Text{ .en = "On", .zh = "已启用" };
pub const @"bar.height" = Text{ .en = "Height", .zh = "高度" };
pub const @"bar.hover_hud" = Text{ .en = "Hover tips", .zh = "悬停提示" };
pub const @"bar.hover_hud_sub" = Text{
    .en = "Show the windows of a workspace and the workspaces of an app",
    .zh = "显示工作区的窗口和应用所在的工作区",
};
pub const @"bar.hover_expand" = Text{ .en = "Open on hover", .zh = "悬停展开" };
pub const @"bar.hover_expand_sub" = Text{
    .en = "Beside the Dock, the tray and the power arrow open under the pointer",
    .zh = "Dock 两侧的托盘和电源箭头在鼠标悬停时展开，移开后收起",
};
pub const @"bar.ime_icon" = Text{ .en = "Input method icon", .zh = "输入法图标" };
pub const @"bar.ime_icon_sub" = Text{
    .en = "Show the icon of the current input method instead of its text badge",
    .zh = "输入法小组件显示当前输入法的图标，不显示文字标记",
};
pub const @"bar.icon_override" = Text{
    .en = "Override tray icons",
    .zh = "替换托盘图标",
};
pub const @"bar.icon_override_default" = Text{
    .en = "Default folders",
    .zh = "默认目录",
};
pub const @"bar.icon_override_dir" = Text{ .en = "Icon folder", .zh = "图标目录" };
pub const @"bar.tray_mono" = Text{ .en = "Monochrome tray icons", .zh = "单色托盘图标" };
pub const @"bar.tray_mono_sub" = Text{
    .en = "Draw tray icons in the style of the system icons",
    .zh = "以系统图标的样式显示托盘图标",
};
pub const @"bar.icon_override_sub" = Text{
    .en = "Use SVG files from a folder for tray icons",
    .zh = "用目录中的 SVG 文件显示托盘图标",
};
pub const @"bar.icons" = Text{ .en = "Tray icons", .zh = "托盘图标" };
pub const @"bar.islands" = Text{ .en = "Island capsules", .zh = "分段胶囊" };
pub const @"bar.beside_dock" = Text{ .en = "Beside the Dock", .zh = "放在 Dock 两侧" };
pub const @"bar.beside_dock_sub" = Text{
    .en = "Weather at the left, the Dock at the center, status at the right",
    .zh = "天气在左侧，Dock 在中间，状态在右侧",
};
pub const @"bar.island_look" = Text{ .en = "Island look", .zh = "分岛外观" };
pub const @"bar.look_nested" = Text{ .en = "Nested", .zh = "嵌套" };
pub const @"bar.look_separate" = Text{ .en = "Separate", .zh = "独立" };
pub const @"bar.islands_sub" = Text{
    .en = "Show each area as a separate floating capsule",
    .zh = "每个区域显示为独立的浮动胶囊",
};
pub const @"bar.items" = Text{ .en = "Applet positions", .zh = "组件位置" };
pub const @"bar.layout" = Text{ .en = "Layout", .zh = "布局" };
pub const @"bar.left_end" = Text{ .en = "Left end", .zh = "左端" };
pub const @"bar.minimize" = Text{ .en = "Minimize", .zh = "最小化" };
pub const @"bar.minimize_off" = Text{ .en = "Off", .zh = "关闭" };
pub const @"bar.music" = Text{ .en = "Music", .zh = "音乐" };
pub const @"bar.preview" = Text{ .en = "Preview", .zh = "预览" };
pub const @"bar.right_end" = Text{ .en = "Right end", .zh = "右端" };
pub const @"bar.shape" = Text{ .en = "Shape", .zh = "外形" };
pub const @"bar.show" = Text{ .en = "Show the bar", .zh = "显示顶栏" };
pub const @"bar.style_arrow" = Text{ .en = "Arrow", .zh = "箭头" };
pub const @"bar.board" = Text{ .en = "Drawing board", .zh = "画板" };
pub const @"bar.board_hint" = Text{
    .en = "Drag a point or a square handle. Click the left end to add a point.",
    .zh = "拖动圆点或方形手柄可以改变形状。点击左端可以添加圆点。",
};
pub const @"bar.edit_svg" = Text{ .en = "Edit SVG file", .zh = "编辑 SVG 文件" };
pub const @"bar.segment" = Text{ .en = "Segment", .zh = "线段" };
pub const @"bar.seg_line" = Text{ .en = "Line", .zh = "直线" };
pub const @"bar.seg_arc" = Text{ .en = "Arc", .zh = "圆弧" };
pub const @"bar.seg_quad" = Text{ .en = "Quadratic", .zh = "二次曲线" };
pub const @"bar.seg_cubic" = Text{ .en = "Cubic", .zh = "三次曲线" };
pub const @"bar.end" = Text{ .en = "Right end", .zh = "右端" };
pub const @"bar.end_mirror" = Text{ .en = "Mirror", .zh = "镜像" };
pub const @"bar.end_rotate" = Text{ .en = "Rotate", .zh = "旋转" };
pub const @"bar.end_shift" = Text{ .en = "Follow", .zh = "平移" };
pub const @"bar.point_remove" = Text{ .en = "Remove point", .zh = "删除圆点" };
pub const @"bar.style_chamfer" = Text{ .en = "Chamfer", .zh = "切角" };
pub const @"bar.style_custom" = Text{ .en = "Custom", .zh = "自定义" };
pub const @"bar.style_diamond" = Text{ .en = "Diamond", .zh = "菱形" };
pub const @"bar.style_parallelogram" = Text{ .en = "Parallelogram", .zh = "平行四边形" };

// ---- dock
pub const @"dock.add_app" = Text{ .en = "Add app", .zh = "添加应用" };
pub const @"dock.autohide" = Text{ .en = "Auto-hide", .zh = "自动隐藏" };
pub const @"dock.autohide_overlap" = Text{ .en = "When overlapped", .zh = "重叠时" };
pub const @"dock.collapse_apps" = Text{ .en = "Apps above the Dock", .zh = "应用收到 Dock 上方" };
pub const @"dock.collapse_apps_sub" = Text{
    .en = "Beside the bar: the capsule stays at the center, and the apps come up on hover",
    .zh = "放在顶栏两侧时：胶囊保持居中，指针悬停时应用从上方弹出",
};
pub const @"dock.done" = Text{ .en = "Done", .zh = "完成" };
pub const @"dock.genie" = Text{
    .en = "Minimize zoom animation",
    .zh = "最小化缩放动画",
};
pub const @"dock.library" = Text{ .en = "Show app library", .zh = "显示应用库" };
pub const @"dock.magnify" = Text{ .en = "Magnify icons", .zh = "放大图标" };
pub const @"dock.no_more" = Text{ .en = "No more apps", .zh = "没有更多的应用" };
pub const @"dock.no_pins" = Text{ .en = "No pinned apps", .zh = "没有固定的应用" };
pub const @"dock.not_installed" = Text{
    .en = "{s} (not installed)",
    .zh = "{s}（没有安装）",
};
pub const @"dock.pick" = Text{ .en = "Select apps to pin", .zh = "选择要固定的应用" };
pub const @"dock.pins" = Text{ .en = "Pinned apps", .zh = "固定的应用" };
pub const @"dock.pins_default" = Text{
    .en = "Pinned apps (default)",
    .zh = "固定的应用（默认）",
};
pub const @"dock.previews" = Text{ .en = "Window previews", .zh = "窗口预览" };
pub const @"dock.previews_sub" = Text{
    .en = "Show the windows on hover, in the Dock and in the bar",
    .zh = "悬停时显示窗口缩略图，用于程序坞和顶栏",
};
pub const @"dock.show" = Text{ .en = "Show the dock", .zh = "显示程序坞" };
pub const @"dock.style_bar" = Text{ .en = "Full width", .zh = "通栏" };
pub const @"dock.labels" = Text{ .en = "Applications", .zh = "应用显示" };
pub const @"dock.labels_sub" = Text{
    .en = "Names show only in a Dock at the bottom or the top.",
    .zh = "名字只在底部或顶部的 Dock 中显示。",
};
pub const @"dock.labels_icon" = Text{ .en = "Icon", .zh = "图标" };
pub const @"dock.labels_both" = Text{ .en = "Icon and name", .zh = "图标和名字" };
pub const @"dock.labels_name" = Text{ .en = "Name", .zh = "名字" };
pub const @"dock.style_glass" = Text{ .en = "Glass", .zh = "玻璃" };
pub const @"dock.style_none" = Text{ .en = "No frame", .zh = "无框" };

// ---- launcher
pub const @"launcher.add_page" = Text{ .en = "Add page", .zh = "添加页面" };
pub const @"launcher.added" = Text{ .en = "Added apps", .zh = "已添加的应用" };
pub const @"launcher.app_hits" = Text{
    .en = "Matching apps (click to put on the page)",
    .zh = "匹配的应用（点击放入页面）",
};
pub const @"launcher.app_search" = Text{ .en = "Find an app", .zh = "查找应用" };
pub const @"launcher.app_search_ph" = Text{ .en = "App name", .zh = "应用名称" };
pub const @"launcher.click_remove" = Text{
    .en = "Click an app to remove it.",
    .zh = "点击应用即可移除。",
};
pub const @"launcher.default_view" = Text{ .en = "Default view", .zh = "默认视图" };
pub const @"launcher.delete_confirm" = Text{ .en = "Delete?", .zh = "确认删除？" };
pub const @"launcher.done" = Text{ .en = "Done", .zh = "完成" };
pub const @"launcher.excluded" = Text{ .en = "Excluded apps", .zh = "已排除的应用" };
pub const @"launcher.mode_add" = Text{ .en = "Add", .zh = "添加" };
pub const @"launcher.mode_exclude" = Text{ .en = "Exclude", .zh = "排除" };
pub const @"launcher.new_page" = Text{ .en = "New page", .zh = "新页面" };
pub const @"launcher.page_all_sub" = Text{
    .en = "Built-in page: all apps",
    .zh = "内置页面：全部应用",
};
pub const @"launcher.page_apps" = Text{ .en = "Specific apps", .zh = "指定应用" };
pub const @"launcher.page_apps_sub" = Text{
    .en = "Add an app, or exclude it from the page.",
    .zh = "添加应用，或把应用排除在页面外。",
};
pub const @"launcher.page_cats" = Text{ .en = "Categories", .zh = "分类" };
pub const @"launcher.page_cats_sub" = Text{
    .en = "Apps in these categories show on the page.",
    .zh = "这些分类中的应用显示在页面上。",
};
pub const @"launcher.page_freq_sub" = Text{
    .en = "Built-in page: the apps that you use most",
    .zh = "内置页面：最常用的应用",
};
pub const @"launcher.page_icon" = Text{ .en = "Icon", .zh = "图标" };
pub const @"launcher.page_name" = Text{ .en = "Name", .zh = "名称" };
pub const @"launcher.page_sub" = Text{
    .en = "{d} categories, {d} added, {d} excluded",
    .zh = "{d} 个分类，添加 {d} 个，排除 {d} 个",
};
pub const @"launcher.pages" = Text{ .en = "Launcher pages", .zh = "启动器页面" };
pub const @"launcher.pages_hint" = Text{
    .en = "The launcher shows these pages as tabs, in this order.",
    .zh = "启动器按此顺序把这些页面显示为标签。",
};
pub const @"launcher.show_frequent" = Text{
    .en = "Show the “Frequent” category",
    .zh = "显示「常用」分类",
};
pub const @"launcher.view" = Text{ .en = "View", .zh = "视图" };

// ---- desktop
pub const @"desktop.add" = Text{ .en = "Add", .zh = "添加" };
pub const @"desktop.add_set" = Text{ .en = "Add icon set", .zh = "添加图标集" };
pub const @"desktop.clock_seconds" = Text{
    .en = "Show seconds on the clock",
    .zh = "时钟显示秒",
};
pub const @"desktop.cmd_add" = Text{ .en = "Add", .zh = "添加" };
pub const @"desktop.cmd_background" = Text{ .en = "In background", .zh = "后台" };
pub const @"desktop.cmd_command" = Text{ .en = "Command", .zh = "命令" };
pub const @"desktop.cmd_command_sub" = Text{
    .en = "Runs with /bin/sh -c. Files: \"$@\" and $CALICO_FILES",
    .zh = "用 /bin/sh -c 运行。文件：\"$@\" 与 $CALICO_FILES",
};
pub const @"desktop.cmd_empty" = Text{ .en = "No commands", .zh = "没有命令" };
pub const @"desktop.cmd_empty_sub" = Text{
    .en = "Add a command for the desktop or file right-click menu",
    .zh = "为桌面或文件的右键菜单添加命令",
};
pub const @"desktop.cmd_icon" = Text{ .en = "Icon", .zh = "图标" };
pub const @"desktop.cmd_icon_sub" = Text{
    .en = "Optional. An icon name such as terminal",
    .zh = "可选。图标名称，例如 terminal",
};
pub const @"desktop.cmd_label" = Text{ .en = "Name", .zh = "名称" };
pub const @"desktop.cmd_mode" = Text{ .en = "Run", .zh = "运行方式" };
pub const @"desktop.cmd_new" = Text{ .en = "New command", .zh = "新命令" };
pub const @"desktop.cmd_on_both" = Text{ .en = "Both", .zh = "两者" };
pub const @"desktop.cmd_on_desktop" = Text{ .en = "Desktop", .zh = "桌面" };
pub const @"desktop.cmd_on_files" = Text{ .en = "Files", .zh = "文件" };
pub const @"desktop.cmd_section" = Text{
    .en = "Right-click commands",
    .zh = "右键命令",
};
pub const @"desktop.cmd_target" = Text{ .en = "Show in", .zh = "显示于" };
pub const @"desktop.cmd_terminal" = Text{ .en = "In terminal", .zh = "在终端中" };
pub const @"desktop.default_set" = Text{
    .en = "Default icon set",
    .zh = "默认图标集",
};
pub const @"desktop.edit" = Text{ .en = "Desktop editing", .zh = "桌面编辑" };
pub const @"desktop.icon_sets" = Text{ .en = "Icon sets", .zh = "图标集" };
pub const @"desktop.icons" = Text{ .en = "Desktop icons", .zh = "桌面图标" };
pub const @"desktop.icons_show" = Text{
    .en = "Show desktop icons",
    .zh = "显示桌面图标",
};
pub const @"desktop.layout_widgets" = Text{
    .en = "Desktop layout and widgets",
    .zh = "桌面布局与小组件",
};
pub const @"desktop.live" = Text{ .en = "Live", .zh = "动态" };
pub const @"desktop.local_videos" = Text{
    .en = "Local video wallpapers",
    .zh = "本地视频壁纸",
};
pub const @"desktop.no_videos" = Text{
    .en = "No video files in ~/Pictures/Wallpapers or ~/Videos",
    .zh = "未在 ~/Pictures/Wallpapers 或 ~/Videos 中发现视频文件",
};
pub const @"desktop.quick_hint" = Text{
    .en = "Quick pick from the local wallpaper and video folders",
    .zh = "从本地壁纸/视频目录快速选择",
};
pub const @"desktop.script_terminal" = Text{
    .en = "Terminal for scripts",
    .zh = "运行脚本的终端",
};
pub const @"desktop.script_terminal_sub" = Text{
    .en = "Right-click Run opens scripts in this terminal",
    .zh = "右键“运行”时在此终端中打开脚本",
};
pub const @"desktop.set_placeholder" = Text{
    .en = "name or name:/folder",
    .zh = "名称或 名称:/目录",
};
pub const @"desktop.size_large" = Text{ .en = "Large", .zh = "大" };
pub const @"desktop.size_medium" = Text{ .en = "Medium", .zh = "中" };
pub const @"desktop.size_small" = Text{ .en = "Small", .zh = "小" };
pub const @"desktop.solid" = Text{ .en = "Solid background", .zh = "纯色背景" };
pub const @"desktop.solid_row" = Text{
    .en = "Solid desktop wallpaper",
    .zh = "桌面纯色壁纸",
};
pub const @"desktop.solid_sub" = Text{
    .en = "Set a solid desktop background with the palette",
    .zh = "使用调色盘设置纯色桌面背景",
};
pub const @"desktop.sort" = Text{ .en = "Sort by", .zh = "排序方式" };
pub const @"desktop.sort_mtime" = Text{ .en = "Modified", .zh = "修改时间" };
pub const @"desktop.sort_name" = Text{ .en = "Name", .zh = "名称" };
pub const @"desktop.sort_size" = Text{ .en = "Size", .zh = "大小" };
pub const @"desktop.terminal_auto" = Text{ .en = "Auto", .zh = "自动" };
pub const @"desktop.terminal_placeholder" = Text{
    .en = "auto, a terminal name, or a command such as konsole -e",
    .zh = "auto、终端名称，或命令（如 konsole -e）",
};
pub const @"desktop.video" = Text{ .en = "Video wallpaper", .zh = "视频壁纸" };
pub const @"desktop.video_enable" = Text{
    .en = "Enable video wallpaper",
    .zh = "启用视频壁纸",
};
pub const @"desktop.video_path" = Text{ .en = "Video path", .zh = "视频路径" };
pub const @"desktop.widget_count" = Text{
    .en = "{d} widgets",
    .zh = "{d} 个组件",
};
pub const @"desktop.widgets" = Text{ .en = "Desktop widgets", .zh = "桌面小组件" };
pub const @"desktop.widgets_added" = Text{
    .en = "Added widgets",
    .zh = "已添加组件",
};
pub const @"desktop.widgets_add" = Text{ .en = "Add widget", .zh = "添加小组件" };
pub const @"desktop.widgets_opacity" = Text{
    .en = "Widget opacity",
    .zh = "小组件不透明度",
};
pub const @"desktop.widgets_show" = Text{ .en = "Show widgets", .zh = "显示小组件" };

// ---- display
pub const @"display.apply" = Text{ .en = "Apply", .zh = "应用" };
pub const @"display.arrange" = Text{
    .en = "Display arrangement",
    .zh = "显示器排列",
};
pub const @"display.arrange_tip" = Text{
    .en = "Click a display to select it. Drag a block to move it. The block snaps into " ++
        "alignment. On release, the layout moves back to 0,0.",
    .zh = "点击选择显示器；按住拖动方块可重新排列并自动磁吸对齐（释放后归零至 0,0）",
};
pub const @"display.aux" = Text{
    .en = "Separate audio output",
    .zh = "独立音频辅助输出",
};
pub const @"display.aux_sub" = Text{
    .en = "For HDMI audio passthrough only · Stays separate. The display arrangement does " ++
        "not move it.",
    .zh = "HDMI 音频直通专用 · 自动保持独立，不受显示器排列影响",
};
pub const @"display.aux_title" = Text{
    .en = "Audio output ({s} · {d}×{d})",
    .zh = "音频辅助输出 ({s} · {d}×{d})",
};
pub const @"display.bitdepth" = Text{ .en = "Color depth", .zh = "色彩位深" };
pub const @"display.changes" = Text{ .en = "Changes", .zh = "更改" };
pub const @"display.cm" = Text{ .en = "Color management", .zh = "色彩管理" };
pub const @"display.color" = Text{
    .en = "Color and refresh rate",
    .zh = "色彩与刷新率",
};
pub const @"display.disabled" = Text{ .en = "Disabled", .zh = "已禁用" };
pub const @"display.display" = Text{ .en = "Display", .zh = "显示" };
pub const @"display.enable" = Text{ .en = "Enable display", .zh = "启用显示器" };
pub const @"display.mirror" = Text{ .en = "Mirror", .zh = "镜像" };
pub const @"display.mirror_off" = Text{ .en = "Off", .zh = "关" };
pub const @"display.none" = Text{
    .en = "No Hyprland displays found. Make sure that Hyprland runs, then click “Scan " ++
        "displays again”.",
    .zh = "未检测到 Hyprland 显示器（请确认 Hyprland 正在运行并点击“重新扫描显示器”）",
};
pub const @"display.primary" = Text{ .en = "Primary", .zh = "主显示器" };
pub const @"display.read_only" = Text{ .en = "Read-only", .zh = "只读保留" };
pub const @"display.refresh" = Text{ .en = "Refresh rate", .zh = "刷新率" };
pub const @"display.rescan" = Text{
    .en = "Scan displays again",
    .zh = "重新扫描显示器",
};
pub const @"display.reset" = Text{ .en = "Reset", .zh = "重置" };
pub const @"display.resolution" = Text{ .en = "Resolution", .zh = "分辨率" };
pub const @"display.scale" = Text{ .en = "Scale", .zh = "缩放" };
pub const @"display.sdr_brightness" = Text{
    .en = "SDR brightness",
    .zh = "SDR 亮度",
};
pub const @"display.sdr_saturation" = Text{
    .en = "SDR saturation",
    .zh = "SDR 饱和度",
};
pub const @"display.selected" = Text{
    .en = "Selected display · {s}",
    .zh = "已选显示器 · {s}",
};
pub const @"display.single" = Text{ .en = "Single display", .zh = "单屏" };
pub const @"display.sub_position" = Text{
    .en = "{s} · Logical position ({d}, {d})",
    .zh = "{s} · 逻辑坐标 ({d}, {d})",
};
pub const @"display.sub_serial" = Text{
    .en = "{s} · Serial {s} · Size {d}×{d} mm",
    .zh = "{s} · 序列号 {s} · 物理尺寸 {d}×{d} mm",
};
pub const @"display.sub_size" = Text{
    .en = "{s} · Size {d}×{d} mm · Position ({d}, {d})",
    .zh = "{s} · 物理尺寸 {d}×{d} mm · 坐标 ({d}, {d})",
};
pub const @"display.transform" = Text{ .en = "Orientation", .zh = "方向" };
pub const @"display.transform_normal" = Text{ .en = "Normal 0°", .zh = "正常 0°" };
pub const @"display.unapplied" = Text{
    .en = "Unapplied changes",
    .zh = "有未应用的更改",
};
pub const @"display.vrr" = Text{
    .en = "Variable refresh rate",
    .zh = "可变刷新率",
};
pub const @"display.vrr_fullscreen" = Text{
    .en = "Fullscreen only (2)",
    .zh = "仅全屏 (2)",
};
pub const @"display.vrr_off" = Text{ .en = "Off (0)", .zh = "关闭 (0)" };
pub const @"display.vrr_on" = Text{ .en = "On (1)", .zh = "开启 (1)" };

// ---- advanced
pub const @"advanced.cfg_reload" = Text{
    .en = "Reload configuration",
    .zh = "重新加载配置",
};
pub const @"advanced.cfg_reload_sub" = Text{
    .en = "Re-read shell.toml immediately",
    .zh = "立即重新读取并应用 shell.toml",
};
pub const @"advanced.clear_log" = Text{ .en = "Clear log", .zh = "清空日志" };
pub const @"advanced.guide_on_start" = Text{
    .en = "Show onboarding HUD at startup",
    .zh = "启动时显示新手引导与键位提示",
};
pub const @"advanced.guide_on_start_sub" = Text{
    .en = "Display compositor shortcuts & quick launch panel when starting",
    .zh = "未点击不再显示前，每次启动显示当前合成器键位与预设引导",
};
pub const @"advanced.guide_open" = Text{
    .en = "Onboarding & Keybindings HUD",
    .zh = "新手引导与快捷键面板",
};
pub const @"advanced.guide_open_btn" = Text{ .en = "Open HUD", .zh = "打开面板" };
pub const @"advanced.guide_open_sub" = Text{
    .en = "Open the interactive compositor guide and style preset HUD now",
    .zh = "立即打开交互式新手引导、快捷启动与预设切换面板",
};
pub const @"advanced.log_enabled" = Text{
    .en = "Enable runtime debug logging",
    .zh = "启用运行时调试日志",
};
pub const @"advanced.log_enabled_sub" = Text{
    .en = "Write live logs to $XDG_STATE_HOME/calico-shell/calico-shell.log",
    .zh = "将实时运行日志写入 ~/.local/state/calico-shell/calico-shell.log",
};
pub const @"advanced.log_level" = Text{ .en = "Log verbosity", .zh = "日志级别" };
pub const @"advanced.log_path" = Text{ .en = "Log file path", .zh = "日志文件路径" };
pub const @"advanced.log_section" = Text{
    .en = "Runtime Debug Logging",
    .zh = "调试与日志输出",
};
pub const @"advanced.log_trace" = Text{
    .en = "Mirror logs to stderr (--trace / journal)",
    .zh = "同步输出到标准错误输出 (stderr / journal)",
};
pub const @"advanced.log_trace_sub" = Text{
    .en = "Also print formatted log lines to stderr",
    .zh = "同时将格式化日志打印到 stderr 便于终端查看",
};
pub const @"advanced.lvl_debug" = Text{ .en = "Debug", .zh = "调试" };
pub const @"advanced.lvl_err" = Text{ .en = "Error", .zh = "错误" };
pub const @"advanced.lvl_info" = Text{ .en = "Info", .zh = "信息" };
pub const @"advanced.lvl_warn" = Text{ .en = "Warn", .zh = "警告" };
pub const @"advanced.onboarding_section" = Text{
    .en = "Onboarding Guide",
    .zh = "新手引导",
};
pub const @"advanced.open_log" = Text{ .en = "Open log", .zh = "打开日志" };
pub const @"advanced.tools_section" = Text{
    .en = "Diagnostics & Memory",
    .zh = "诊断与内存",
};
