// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! UI text of the system pages of the settings program (settings/pages_sys.zig,
//! pages_ime.zig, pages_plugins.zig, color_picker.zig): English and
//! Chinese side by side. Keys are "system.<area>.<item>" in code.
//! Rules (src/core/i18n.zig checks them when the code compiles):
//! - Every entry has en and zh.
//! - All languages use the same placeholders. Use argument indexes
//!   ("{1s} {0d}") when a language needs another word order.
//! Keep the entries sorted by key inside each area.
const Text = @import("../core/i18n.zig").Text;

// about
pub const @"about.credits" = Text{ .en = "Themes and credits", .zh = "主题与鸣谢" };
pub const @"about.gtk_theme" = Text{
    .en = "GTK theme · GPL-2.0 or later",
    .zh = "GTK 主题 · GPL-2.0 或更高版本",
};
pub const @"about.license_freetype" = Text{
    .en = "FreeType License (FTL) · The FreeType Project",
    .zh = "FreeType 许可证（FTL）· The FreeType Project",
};
pub const @"about.license_calico" = Text{
    .en = "MIT License · Copyright (c) 2026 Calico contributors",
    .zh = "MIT 许可证 · Copyright (c) 2026 Calico contributors",
};
pub const @"about.license_zui" = Text{
    .en = "MIT License (rendering library)",
    .zh = "MIT 许可证（渲染库）",
};
pub const @"about.licenses" = Text{ .en = "Licenses", .zh = "许可证" };
pub const @"about.materia_credit" = Text{
    .en = "By Yulliil · upstream materia-theme (nana-4)",
    .zh = "作者 Yulliil · 上游 materia-theme（nana-4）",
};
pub const @"about.name" = Text{ .en = "Calico", .zh = "Calico 外壳" };
pub const @"about.open_github" = Text{ .en = "Open GitHub", .zh = "打开 GitHub" };
pub const @"about.profile" = Text{
    .en = "Current user profile",
    .zh = "当前用户资料",
};
pub const @"about.profile_sub" = Text{
    .en = "Customize it on the Appearance page",
    .zh = "可在外观页自定义",
};
pub const @"about.settings_file" = Text{ .en = "Settings file", .zh = "设置文件" };
pub const @"about.source" = Text{ .en = "Source", .zh = "来源" };
pub const @"about.thanks" = Text{ .en = "Credits", .zh = "鸣谢" };
pub const @"about.user" = Text{ .en = "User", .zh = "用户" };
pub const @"about.version" = Text{
    .en = "Version {s} · calico-shell",
    .zh = "版本 {s} · calico-shell",
};
pub const @"about.weather_data" = Text{ .en = "Weather data", .zh = "天气数据" };

// center
pub const @"center.add" = Text{ .en = "Add", .zh = "添加" };
pub const @"center.add_wallpaper_dir" = Text{
    .en = "Add wallpaper folder",
    .zh = "添加壁纸目录",
};
pub const @"center.city" = Text{ .en = "City", .zh = "城市" };
pub const @"center.gpu" = Text{ .en = "GPU device", .zh = "GPU 设备" };
pub const @"center.gpu_auto" = Text{ .en = "Auto", .zh = "自动" };
pub const @"center.gpu_auto_named" = Text{ .en = "Auto ({s})", .zh = "自动 ({s})" };
pub const @"center.gpu_missing" = Text{
    .en = "{s} (not found)",
    .zh = "{s}（未找到）",
};
pub const @"center.gpu_off" = Text{ .en = "Off", .zh = "关闭" };
pub const @"center.mpd_enable" = Text{ .en = "Enable MPD", .zh = "启用 MPD" };
pub const @"center.mpd_host" = Text{ .en = "Host", .zh = "主机" };
pub const @"center.mpd_port" = Text{ .en = "Port", .zh = "端口" };
pub const @"center.music_dir" = Text{ .en = "Music folder", .zh = "音乐目录" };
pub const @"center.pick_dir" = Text{ .en = "Choose folder…", .zh = "选择目录…" };
pub const @"center.sysmon" = Text{ .en = "System monitor", .zh = "系统监控" };
pub const @"center.tabs" = Text{ .en = "Tabs", .zh = "标签页" };
pub const @"center.temp_unit" = Text{ .en = "Temperature unit", .zh = "温度单位" };
pub const @"center.wallpaper_dirs" = Text{
    .en = "Wallpaper folders",
    .zh = "壁纸目录",
};
pub const @"center.weather" = Text{ .en = "Weather", .zh = "天气" };

// color
pub const @"color.collapse" = Text{ .en = "Hide", .zh = "收起" };
pub const @"color.palette" = Text{ .en = "Palette", .zh = "调色盘" };
pub const @"color.target_accent" = Text{ .en = "Accent", .zh = "强调色" };
pub const @"color.target_bg" = Text{ .en = "Background", .zh = "背景底色" };
pub const @"color.target_card" = Text{ .en = "Card", .zh = "卡片容器" };
pub const @"color.target_text" = Text{ .en = "Text", .zh = "文字颜色" };

// common
pub const @"common.cancel" = Text{ .en = "Cancel", .zh = "取消" };
pub const @"common.disabled" = Text{ .en = "Disabled", .zh = "已停用" };
pub const @"common.enable" = Text{ .en = "Enable", .zh = "启用" };
pub const @"common.enabled" = Text{ .en = "Enabled", .zh = "已启用" };
pub const @"common.not_connected" = Text{ .en = "Not connected", .zh = "未连接" };
pub const @"common.off" = Text{ .en = "Off", .zh = "关" };
pub const @"common.on" = Text{ .en = "On", .zh = "开" };
pub const @"common.open" = Text{ .en = "Open", .zh = "打开" };
pub const @"common.refresh" = Text{ .en = "Refresh", .zh = "刷新" };

// hypr
pub const @"hypr.always" = Text{ .en = "Always", .zh = "总是" };
pub const @"hypr.anim_input" = Text{
    .en = "Animation and input",
    .zh = "动画与输入",
};
pub const @"hypr.anim_speed" = Text{ .en = "Animation speed", .zh = "动画速度" };
pub const @"hypr.animations" = Text{
    .en = "Compositor animations",
    .zh = "合成器动画",
};
pub const @"hypr.apply" = Text{ .en = "Apply", .zh = "应用" };
pub const @"hypr.autoload" = Text{ .en = "Load automatically", .zh = "自动加载" };
pub const @"hypr.blur" = Text{ .en = "Background blur", .zh = "背景模糊" };
pub const @"hypr.blur_acrylic" = Text{ .en = "Acrylic", .zh = "亚克力" };
pub const @"hypr.blur_passes" = Text{ .en = "Blur passes", .zh = "模糊迭代" };
pub const @"hypr.blur_shadow" = Text{ .en = "Blur and shadow", .zh = "模糊与阴影" };
pub const @"hypr.blur_size" = Text{ .en = "Blur radius", .zh = "模糊半径" };
pub const @"hypr.blur_standard" = Text{ .en = "Standard", .zh = "标准" };
pub const @"hypr.blur_variant" = Text{ .en = "Blur type", .zh = "模糊类型" };
pub const @"hypr.border_color" = Text{
    .en = "Active border color",
    .zh = "活动边框颜色",
};
pub const @"hypr.border_size" = Text{ .en = "Border width", .zh = "边框宽度" };
pub const @"hypr.color_accent" = Text{ .en = "Accent", .zh = "强调色" };
pub const @"hypr.color_amber" = Text{ .en = "Amber", .zh = "琥珀" };
pub const @"hypr.color_blue" = Text{ .en = "Blue", .zh = "蓝" };
pub const @"hypr.color_gray" = Text{ .en = "Light gray", .zh = "浅灰" };
pub const @"hypr.color_green" = Text{ .en = "Green", .zh = "绿" };
pub const @"hypr.config" = Text{ .en = "Configuration", .zh = "配置" };
pub const @"hypr.configure" = Text{ .en = "Configure", .zh = "配置" };
pub const @"hypr.cursor_follows" = Text{
    .en = "Pointer follows focus",
    .zh = "指针跟随焦点",
};
pub const @"hypr.cursor_follows_sub" = Text{
    .en = "The pointer moves to the window center when focus changes or an app opens",
    .zh = "焦点改变或打开程序时，指针移到窗口中心",
};
pub const @"hypr.default_layout" = Text{ .en = "Default layout", .zh = "默认布局" };
pub const @"hypr.displays" = Text{ .en = "Displays", .zh = "显示器" };
pub const @"hypr.follow_mouse" = Text{
    .en = "Focus follows pointer",
    .zh = "焦点跟随指针",
};
pub const @"hypr.follow_mouse_sub" = Text{
    .en = "Hover: the window under the pointer gets focus",
    .zh = "悬停：指针下的窗口获得焦点",
};
pub const @"hypr.gaps_border" = Text{ .en = "Gaps and borders", .zh = "间距与边框" };
pub const @"hypr.gaps_in" = Text{ .en = "Inner gap", .zh = "内间距" };
pub const @"hypr.gaps_out" = Text{ .en = "Outer gap", .zh = "外间距" };
pub const @"hypr.genie" = Text{
    .en = "Minimize zoom animation",
    .zh = "最小化缩放动画",
};
pub const @"hypr.genie_bar" = Text{ .en = "Top bar", .zh = "顶栏" };
pub const @"hypr.genie_dock" = Text{ .en = "Dock", .zh = "程序坞" };
pub const @"hypr.genie_target" = Text{ .en = "Zoom target", .zh = "缩放目标" };
pub const @"hypr.hook" = Text{ .en = "Hook in", .zh = "接入" };
pub const @"hypr.hooked" = Text{ .en = "Hooked in", .zh = "已接入" };
pub const @"hypr.hymission" = Text{ .en = "Workspace overview", .zh = "工作区总览" };
pub const @"hypr.inactive_opacity" = Text{
    .en = "Inactive window opacity",
    .zh = "非活动不透明度",
};
pub const @"hypr.layout" = Text{ .en = "Layout", .zh = "排布" };
pub const @"hypr.lua_config" = Text{ .en = "Lua config", .zh = "Lua 配置" };
pub const @"hypr.mode_float" = Text{ .en = "Float", .zh = "浮动" };
pub const @"hypr.mode_scroll" = Text{ .en = "Scroll", .zh = "滚动" };
pub const @"hypr.mode_tile" = Text{ .en = "Tile", .zh = "平铺" };
pub const @"hypr.mon_scale" = Text{
    .en = "Primary display scale",
    .zh = "主显示器缩放",
};
pub const @"hypr.monitor_rules" = Text{
    .en = "Monitor rules: {d}",
    .zh = "{d} 台显示器规则",
};
pub const @"hypr.mouse_natural" = Text{
    .en = "Mouse natural scrolling",
    .zh = "鼠标自然滚动",
};
pub const @"hypr.not_hooked" = Text{ .en = "Not hooked in", .zh = "未接入" };
pub const @"hypr.on_click" = Text{ .en = "Click", .zh = "点击" };
pub const @"hypr.on_hover" = Text{ .en = "Hover", .zh = "悬停" };
pub const @"hypr.preserve_split" = Text{
    .en = "Keep split direction",
    .zh = "保持分割方向",
};
pub const @"hypr.repeat_rate" = Text{ .en = "Key repeat rate", .zh = "按键重复速率" };
pub const @"hypr.rounding" = Text{ .en = "Window corner radius", .zh = "窗口圆角" };
pub const @"hypr.scroll_col_width" = Text{
    .en = "Scroll column width",
    .zh = "滚动列宽",
};
pub const @"hypr.scroll_follow" = Text{
    .en = "Scroll to focus",
    .zh = "聚焦滚动",
};
pub const @"hypr.scroll_single" = Text{
    .en = "Single column fills the screen",
    .zh = "单列占满",
};
pub const @"hypr.sensitivity" = Text{
    .en = "Pointer sensitivity",
    .zh = "指针灵敏度",
};
pub const @"hypr.shadow" = Text{ .en = "Window shadow", .zh = "窗口阴影" };
pub const @"hypr.shadow_range" = Text{ .en = "Shadow range", .zh = "阴影范围" };
pub const @"hypr.snap" = Text{ .en = "Snap to edges", .zh = "边缘吸附" };
pub const @"hypr.speed_fast" = Text{ .en = "Fast", .zh = "快" };
pub const @"hypr.speed_normal" = Text{ .en = "Normal", .zh = "标准" };
pub const @"hypr.speed_slow" = Text{ .en = "Slow", .zh = "慢" };
pub const @"hypr.tile_algorithm" = Text{ .en = "Tiling algorithm", .zh = "平铺算法" };
pub const @"hypr.touchpad_natural" = Text{
    .en = "Touchpad natural scrolling",
    .zh = "触控板自然滚动",
};
pub const @"hypr.vrr" = Text{ .en = "Variable refresh rate", .zh = "可变刷新率" };
pub const @"hypr.vrr_fullscreen" = Text{ .en = "Fullscreen", .zh = "全屏" };
pub const @"hypr.ws_default" = Text{ .en = "Default", .zh = "跟随默认" };
pub const @"hypr.ws_layouts" = Text{
    .en = "Per-workspace layout (1–9)",
    .zh = "工作区独立排布 (1–9)",
};
pub const @"hypr.ws_n" = Text{ .en = "Workspace {d}", .zh = "工作区 {d}" };

// ime
pub const @"ime.active" = Text{ .en = "Active", .zh = "已激活" };
pub const @"ime.add" = Text{ .en = "Add input method", .zh = "添加输入法" };
pub const @"ime.advanced" = Text{ .en = "Advanced", .zh = "高级" };
pub const @"ime.bar_item" = Text{ .en = "Top bar indicator", .zh = "顶栏指示器" };
pub const @"ime.configtool" = Text{
    .en = "Fcitx5 configuration tool",
    .zh = "Fcitx5 配置工具",
};
pub const @"ime.current" = Text{ .en = "Current", .zh = "当前" };
pub const @"ime.empty" = Text{ .en = "The list is empty", .zh = "列表为空" };
pub const @"ime.enabled_list" = Text{
    .en = "Enabled input methods",
    .zh = "已启用输入法",
};
pub const @"ime.not_running" = Text{
    .en = "Fcitx5 is not running",
    .zh = "Fcitx5 未运行",
};
pub const @"ime.osd" = Text{
    .en = "Switch indicator",
    .zh = "切换提示",
};
pub const @"ime.osd_sub" = Text{
    .en = "Show the new input method in the center of the screen",
    .zh = "在屏幕中央显示新的输入法",
};
pub const @"ime.overlay" = Text{
    .en = "Custom candidate overlay",
    .zh = "自定义候选浮窗",
};
pub const @"ime.overlay_on_default" = Text{
    .en = "Enabled by default (caret-anchored)",
    .zh = "默认已开启（支持光标定位）",
};
pub const @"ime.overlay_on_manual" = Text{
    .en = "Enabled manually",
    .zh = "已手动开启",
};
pub const @"ime.overlay_on_limited" = Text{
    .en = "Enabled (IM module caret & Tab 9-grid; text-input-v3 needs hypr-ime-cursor)",
    .zh = "已开启（IM 跟随与九宫格；纯 text-input-v3 需 hypr-ime-cursor）",
};
pub const @"ime.overlay_off_manual" = Text{
    .en = "Disabled manually (using native IME UI)",
    .zh = "已手动关闭（使用原生界面）",
};
pub const @"ime.overlay_off_unsupported" = Text{
    .en = "Default off (WM lacks full IME caret support)",
    .zh = "默认关闭（当前 WM 不支持完整光标定位）",
};
pub const @"ime.overlay_off_no_patch" = Text{
    .en = "Default off (missing compositor caret patch/plugin)",
    .zh = "默认关闭（缺少合成器光标补丁或插件）",
};
pub const @"ime.overlay_enabled" = Text{
    .en = "Custom candidate overlay enabled",
    .zh = "已开启自定义候选浮窗",
};
pub const @"ime.overlay_disabled" = Text{
    .en = "Custom candidate overlay disabled",
    .zh = "已关闭自定义候选浮窗",
};
pub const @"ime.prereq_no_caret" = Text{
    .en = "Cannot start: current WM does not export IME caret coordinates",
    .zh = "无法启动：当前窗口管理器未导出输入法光标坐标",
};
pub const @"ime.prereq_no_patch" = Text{
    .en = "Cannot start: compositor caret patch or plugin is missing",
    .zh = "无法启动：缺少合成器光标定位补丁或插件",
};
pub const @"ime.prereq_kimpanel" = Text{
    .en = "Cannot start: Kimpanel addon is disabled in Fcitx5 config",
    .zh = "无法启动：Fcitx5 配置中已禁用 kimpanel 插件",
};
pub const @"ime.prereq_fcitx" = Text{
    .en = "Cannot start: Fcitx5 is not running",
    .zh = "无法启动：Fcitx5 未运行",
};
pub const @"ime.reload" = Text{ .en = "Reload", .zh = "重载" };
pub const @"ime.reloaded" = Text{
    .en = "Configuration reloaded",
    .zh = "已重载配置",
};
pub const @"ime.restart" = Text{ .en = "Restart", .zh = "重启" };
pub const @"ime.restarted" = Text{
    .en = "Fcitx5 restarted",
    .zh = "已重启 Fcitx5",
};
pub const @"ime.rule_add" = Text{ .en = "Add rule", .zh = "添加规则" };
pub const @"ime.rule_added" = Text{ .en = "Rule saved", .zh = "已保存规则" };
pub const @"ime.rule_app" = Text{ .en = "App", .zh = "应用" };
pub const @"ime.rule_app_sub" = Text{
    .en = "Window class (type it, or pick below)",
    .zh = "窗口类名（输入，或在下方选择）",
};
pub const @"ime.rule_full" = Text{
    .en = "The rule list is full (16 at most)",
    .zh = "规则已满（最多 16 条）",
};
pub const @"ime.rule_im" = Text{ .en = "Input method", .zh = "输入法" };
pub const @"ime.rule_need_app" = Text{
    .en = "Enter a window class first",
    .zh = "请先输入窗口类名",
};
pub const @"ime.rule_pick" = Text{
    .en = "Open windows and installed apps",
    .zh = "已打开的窗口和已安装的应用",
};
pub const @"ime.rule_pick_hint" = Text{
    .en = "Type a name in the field to search installed apps",
    .zh = "在输入框中输入名称以搜索已安装的应用",
};
pub const @"ime.rules" = Text{
    .en = "Per-app input methods",
    .zh = "按应用设置输入法",
};
pub const @"ime.rules_empty" = Text{
    .en = "No rules. Focused apps keep the current input method.",
    .zh = "没有规则。获得焦点的应用保持当前输入法。",
};
pub const @"ime.saved" = Text{
    .en = "Input method list saved",
    .zh = "已保存输入法列表",
};
pub const @"ime.scale" = Text{
    .en = "Candidate window size",
    .zh = "候选窗大小",
};
pub const @"ime.scale_sub" = Text{
    .en = "Adjust candidate window padding and text scale",
    .zh = "调节输入法候选窗与文字显示大小",
};
pub const @"ime.skin" = Text{ .en = "Candidate window skin", .zh = "候选窗皮肤" };
pub const @"ime.skin_section" = Text{
    .en = "Input method skin",
    .zh = "输入法皮肤",
};
pub const @"ime.skin_sub" = Text{
    .en = "Set the input method skin separately (the global shape style does not change)",
    .zh = "独立设置输入法皮肤（不影响全局几何风格）",
};
pub const @"ime.slim" = Text{
    .en = "Wayland slim mode",
    .zh = "Wayland 精简模式",
};
pub const @"ime.status" = Text{ .en = "Status", .zh = "状态" };
pub const @"ime.switch_section" = Text{
    .en = "Input method switching",
    .zh = "输入法切换",
};
pub const @"ime.toggle" = Text{ .en = "Switch", .zh = "切换" };
pub const @"ime.use" = Text{ .en = "Use", .zh = "使用" };

// lock
pub const @"lock.auto_lock" = Text{
    .en = "Lock screen automatically",
    .zh = "自动锁屏",
};
pub const @"lock.hold_time" = Text{ .en = "Hold duration", .zh = "长按时长" };
pub const @"lock.idle" = Text{ .en = "Idle", .zh = "空闲" };
pub const @"lock.power" = Text{ .en = "Power", .zh = "电源" };
pub const @"lock.power_confirm" = Text{ .en = "Confirm", .zh = "确认" };
pub const @"lock.power_hold" = Text{ .en = "Hold", .zh = "长按" };
pub const @"lock.power_mode" = Text{ .en = "Power confirmation", .zh = "电源确认" };
pub const @"lock.power_now" = Text{ .en = "Now", .zh = "立即" };
pub const @"lock.screen_off" = Text{ .en = "Turn off screen", .zh = "关闭屏幕" };
pub const @"lock.seconds" = Text{ .en = "{d:.1} s", .zh = "{d:.1} 秒" };
pub const @"lock.screen" = Text{ .en = "Lock screen", .zh = "锁屏界面" };
pub const @"lock.sharp_wallpaper" = Text{
    .en = "Sharp wallpaper",
    .zh = "清晰壁纸",
};
pub const @"lock.sharp_wallpaper_sub" = Text{
    .en = "Show the wallpaper at full resolution before you unlock",
    .zh = "解锁前以完整分辨率显示壁纸",
};
pub const @"lock.session" = Text{ .en = "Session", .zh = "会话" };
pub const @"lock.session_manager" = Text{ .en = "Session manager", .zh = "会话管理" };
pub const @"lock.unknown" = Text{ .en = "Unknown", .zh = "未知" };

// net
pub const @"net.actions" = Text{ .en = "Actions", .zh = "操作" };
pub const @"net.connect" = Text{ .en = "Connect", .zh = "连接" };
pub const @"net.connect_to" = Text{ .en = "Connect to {s}", .zh = "连接到 {s}" };
pub const @"net.connected_signal" = Text{
    .en = "Connected · {d}%",
    .zh = "已连接 · {d}%",
};
pub const @"net.disconnect" = Text{ .en = "Disconnect", .zh = "断开" };
pub const @"net.nearby" = Text{
    .en = "Nearby wireless networks",
    .zh = "附近的无线网络",
};
pub const @"net.nearby_scanning" = Text{
    .en = "Nearby wireless networks (scanning…)",
    .zh = "附近的无线网络（正在扫描…）",
};
pub const @"net.no_networks" = Text{
    .en = "No wireless networks found",
    .zh = "没有找到无线网络",
};
pub const @"net.no_networks_sub" = Text{
    .en = "Click Rescan to refresh",
    .zh = "点击重新扫描刷新",
};
pub const @"net.no_nm" = Text{
    .en = "NetworkManager not detected",
    .zh = "未检测到 NetworkManager",
};
pub const @"net.none_sub" = Text{
    .en = "Turn on Wi-Fi or plug in a network cable",
    .zh = "请启用 Wi-Fi 或插入网线",
};
pub const @"net.password" = Text{ .en = "Wi-Fi password", .zh = "Wi-Fi 密码" };
pub const @"net.password_hint" = Text{
    .en = "Wireless network password",
    .zh = "输入无线网络密码",
};
pub const @"net.password_sub" = Text{
    .en = "Type the password, then press Enter or click Connect",
    .zh = "输入密码后按 Enter 或点击连接",
};
pub const @"net.rescan" = Text{ .en = "Rescan", .zh = "重新扫描" };
pub const @"net.saved_by_nm" = Text{
    .en = "NetworkManager stores the credentials",
    .zh = "由 NetworkManager 保存凭据",
};
pub const @"net.scanning" = Text{ .en = "Scanning…", .zh = "正在扫描…" };
pub const @"net.status" = Text{ .en = "Network status", .zh = "当前网络状态" };
pub const @"net.wifi_off" = Text{ .en = "Wi-Fi is off", .zh = "Wi-Fi 已关闭" };
pub const @"net.wifi_off_sub" = Text{
    .en = "Turn on the switch above to search for nearby networks",
    .zh = "打开上方开关以搜索附近网络",
};
pub const @"net.wired" = Text{ .en = "Wired · {s}", .zh = "有线 · {s}" };
pub const @"net.wired_ip" = Text{
    .en = "Wired · {s} · {s}",
    .zh = "有线 · {s} · {s}",
};

// notify
pub const @"notify.dnd" = Text{ .en = "Do not disturb", .zh = "勿扰模式" };
pub const @"notify.timeout" = Text{ .en = "Display time", .zh = "显示时长" };
pub const @"notify.title" = Text{ .en = "Notifications", .zh = "通知" };

// plugins
pub const @"plugins.dir" = Text{ .en = "Plugin folder", .zh = "插件目录" };
pub const @"plugins.install" = Text{ .en = "Install plugin", .zh = "安装插件" };
pub const @"plugins.install_sub" = Text{ .en = "A git URL or OWNER/REPO on GitHub", .zh = "git 地址或 GitHub 的 OWNER/REPO" };
pub const @"plugins.install_btn" = Text{ .en = "Install", .zh = "安装" };
pub const @"plugins.installing" = Text{ .en = "Installing…", .zh = "正在安装…" };
pub const @"plugins.installed" = Text{ .en = "Installed {s}", .zh = "已安装 {s}" };
pub const @"plugins.install_error" = Text{ .en = "Install failed: {s}", .zh = "安装失败：{s}" };
pub const @"plugins.install_failed" = Text{ .en = "Install failed: git cannot start", .zh = "安装失败：无法启动 git" };
pub const @"plugins.bad_url" = Text{ .en = "Enter a git URL or OWNER/REPO", .zh = "请输入 git 地址或 OWNER/REPO" };
pub const @"plugins.remove" = Text{ .en = "Remove plugin", .zh = "删除插件" };
pub const @"plugins.remove_btn" = Text{ .en = "Remove", .zh = "删除" };
pub const @"plugins.remove_confirm" = Text{ .en = "Click again", .zh = "再点一次确认" };
pub const @"plugins.removed" = Text{ .en = "Removed {s}", .zh = "已删除 {s}" };
pub const @"plugins.remove_failed" = Text{ .en = "Cannot remove {s}", .zh = "无法删除 {s}" };
pub const @"plugins.none" = Text{
    .en = "No plugins installed",
    .zh = "未安装插件",
};
pub const @"plugins.scaffold" = Text{ .en = "New example", .zh = "新建示例" };
pub const @"plugins.title" = Text{ .en = "Plugins", .zh = "插件" };
pub const @"plugins.window" = Text{ .en = "Dropdown window", .zh = "下拉窗口" };
pub const @"plugins.zone" = Text{ .en = "Bar position", .zh = "栏上位置" };

// res
pub const @"res.anon" = Text{ .en = "Anon {s}", .zh = "匿名 {s}" };
pub const @"res.command" = Text{ .en = "Monitor command", .zh = "监控命令" };
pub const @"res.gpu_card" = Text{ .en = "GPU & VRAM", .zh = "显卡与显存" };
pub const @"res.no_answer" = Text{
    .en = "The shell did not answer",
    .zh = "外壳没有回答",
};
pub const @"res.no_answer_sub" = Text{
    .en = "The shell is not running, or the control socket is not available",
    .zh = "外壳没有运行，或者控制套接字不可用",
};
pub const @"res.opener" = Text{ .en = "Open with", .zh = "打开方式" };
pub const @"res.opener_command" = Text{ .en = "Command", .zh = "命令" };
pub const @"res.opener_dashboard" = Text{ .en = "Dashboard", .zh = "仪表盘" };
pub const @"res.absolute" = Text{ .en = "Show amounts (GiB)", .zh = "显示绝对数值（GiB）" };
pub const @"res.presets" = Text{ .en = "Presets", .zh = "预设" };
pub const @"res.run" = Text{ .en = "Run", .zh = "运行" };
pub const @"res.settings" = Text{ .en = "Settings process", .zh = "设置进程" };
pub const @"res.show_gpu" = Text{ .en = "Show GPU metrics", .zh = "显示 GPU 用量" };
pub const @"res.show_vram" = Text{ .en = "Show VRAM metrics", .zh = "显示显存用量" };
pub const @"res.shell" = Text{ .en = "Shell process", .zh = "外壳进程" };
pub const @"res.sysmon" = Text{ .en = "System monitor", .zh = "系统监控器" };
pub const @"res.threads" = Text{ .en = "{d} threads", .zh = "{d} 个线程" };
pub const @"res.trim" = Text{ .en = "Reclaim memory", .zh = "回收内存" };
pub const @"res.trim_button" = Text{ .en = "Reclaim", .zh = "回收" };
pub const @"res.usage_bars" = Text{ .en = "Usage bars", .zh = "用量条" };
pub const @"res.usage_bars_sub" = Text{
    .en = "Show a bar under each system resources value in the Bar",
    .zh = "在顶栏的系统资源数值下显示用量条",
};
pub const @"res.vram" = Text{ .en = "VRAM", .zh = "显存" };

// rules
pub const @"rules.applied" = Text{ .en = "Rules saved and applied", .zh = "规则已保存并应用" };
pub const @"rules.bad_at" = Text{
    .en = "Enter the position as X,Y in pixels, for example 100,80",
    .zh = "请按 X,Y 输入位置（像素），例如 100,80",
};
pub const @"rules.bad_size" = Text{
    .en = "Enter the size as WIDTHxHEIGHT in pixels, for example 1280x720",
    .zh = "请按 宽x高 输入尺寸（像素），例如 1280x720",
};
pub const @"rules.bad_text" = Text{
    .en = "The text is too long, or it contains a quotation mark or a backslash",
    .zh = "文字过长，或包含引号、反斜杠",
};
pub const @"rules.empty" = Text{ .en = "No rules", .zh = "没有规则" };
pub const @"rules.empty_sub" = Text{
    .en = "A rule sets the layout, workspace, size and state of new windows of an app",
    .zh = "规则设定某个应用的新窗口的布局、工作区、尺寸和状态",
};
pub const @"rules.field.at" = Text{ .en = "Position (X,Y)", .zh = "位置（X,Y）" };
pub const @"rules.field.class" = Text{ .en = "Window class", .zh = "窗口类名" };
pub const @"rules.field.size" = Text{ .en = "Size", .zh = "尺寸" };
pub const @"rules.field.title" = Text{ .en = "Window title", .zh = "窗口标题" };
pub const @"rules.field.workspace" = Text{ .en = "Workspace", .zh = "工作区" };
pub const @"rules.full" = Text{
    .en = "The rule list is full (32 at most)",
    .zh = "规则已满（最多 32 条）",
};
pub const @"rules.list" = Text{ .en = "Window rules", .zh = "窗口规则" };
pub const @"rules.need_pattern" = Text{
    .en = "Enter a window class or a window title first",
    .zh = "请先输入窗口类名或窗口标题",
};
pub const @"rules.not_applied" = Text{
    .en = "Rules saved. The compositor did not apply them.",
    .zh = "规则已保存。合成器没有应用规则。",
};
pub const @"rules.opacity" = Text{ .en = "Opacity", .zh = "不透明度" };
pub const @"rules.pattern_sub" = Text{
    .en = "Text to match; * matches any text",
    .zh = "要匹配的文字；* 匹配任意文字",
};
pub const @"rules.pick_open_apps" = Text{
    .en = "Open apps",
    .zh = "已打开的应用",
};
pub const @"rules.pin" = Text{ .en = "Pin", .zh = "置顶" };
pub const @"rules.pin_sub" = Text{
    .en = "A floating window stays visible on all workspaces",
    .zh = "浮动窗口在所有工作区保持可见",
};
pub const @"rules.place" = Text{ .en = "Layout", .zh = "布局" };
pub const @"rules.place.float" = Text{ .en = "Float", .zh = "浮动" };
pub const @"rules.place.keep" = Text{ .en = "Default", .zh = "默认" };
pub const @"rules.place.tile" = Text{ .en = "Tile", .zh = "平铺" };
pub const @"rules.position" = Text{ .en = "Position", .zh = "位置" };
pub const @"rules.position.at" = Text{ .en = "Fixed", .zh = "固定" };
pub const @"rules.position.center" = Text{ .en = "Center", .zh = "居中" };
pub const @"rules.position.keep" = Text{ .en = "Default", .zh = "默认" };
pub const @"rules.save" = Text{ .en = "Save rule", .zh = "保存规则" };
pub const @"rules.state" = Text{ .en = "State", .zh = "状态" };
pub const @"rules.state.fullscreen" = Text{ .en = "Fullscreen", .zh = "全屏" };
pub const @"rules.state.maximize" = Text{ .en = "Maximized", .zh = "最大化" };
pub const @"rules.state.normal" = Text{ .en = "Normal", .zh = "正常" };
pub const @"rules.write_failed" = Text{
    .en = "Cannot write window-rules.toml. Check the permissions of the directory.",
    .zh = "不能写入 window-rules.toml。请检查目录的权限。",
};

// sound
pub const @"sound.app_audio" = Text{ .en = "App audio", .zh = "应用音频" };
pub const @"sound.app_volume" = Text{ .en = "Per-app volume", .zh = "应用独立音量" };
pub const @"sound.card_active" = Text{ .en = "Current: {s}", .zh = "当前：{s}" };
pub const @"sound.card_fallback" = Text{ .en = "Audio device", .zh = "音频设备" };
pub const @"sound.cards" = Text{
    .en = "Sound cards and profiles",
    .zh = "声卡与配置文件",
};
pub const @"sound.check_service" = Text{
    .en = "Check the PipeWire / WirePlumber service",
    .zh = "请检查 PipeWire / WirePlumber 服务",
};
pub const @"sound.in_devices" = Text{ .en = "Input devices", .zh = "输入设备" };
pub const @"sound.input" = Text{ .en = "Input", .zh = "输入" };
pub const @"sound.mic_mute" = Text{ .en = "Mute microphone", .zh = "静音麦克风" };
pub const @"sound.mic_volume" = Text{ .en = "Microphone volume", .zh = "麦克风音量" };
pub const @"sound.no_cards" = Text{
    .en = "No PipeWire sound cards detected",
    .zh = "未检测到 PipeWire 声卡设备",
};
pub const @"sound.no_cards_sub" = Text{
    .en = "Click Refresh at the top right to read them again",
    .zh = "点击右上角刷新重新读取",
};
pub const @"sound.no_in_devices" = Text{
    .en = "No input devices found",
    .zh = "未发现输入设备",
};
pub const @"sound.no_input" = Text{ .en = "No input device", .zh = "无输入设备" };
pub const @"sound.no_out_devices" = Text{
    .en = "No output devices found",
    .zh = "未发现输出设备",
};
pub const @"sound.no_pipewire" = Text{
    .en = "PipeWire not detected",
    .zh = "未检测到 PipeWire",
};
pub const @"sound.no_streams" = Text{
    .en = "No app is playing audio",
    .zh = "当前没有正在播放音频的应用",
};
pub const @"sound.no_streams_sub" = Text{
    .en = "Volume and mute controls show here when an app plays sound",
    .zh = "应用发声时显示独立音量与静音控制",
};
pub const @"sound.node" = Text{ .en = "Node #{d}", .zh = "节点 #{d}" };
pub const @"sound.osd" = Text{ .en = "Volume popup", .zh = "音量提示" };
pub const @"sound.osd_pos" = Text{ .en = "OSD position", .zh = "OSD 显示位置" };
pub const @"sound.osd_pos_sub" = Text{
    .en = "Anchor for volume, brightness, and IME indicators",
    .zh = "音量、亮度与输入法指示器的九宫格停靠位置",
};
pub const @"sound.out_devices" = Text{ .en = "Output devices", .zh = "输出设备" };
pub const @"sound.out_mute" = Text{ .en = "Mute output", .zh = "静音输出" };
pub const @"sound.out_volume" = Text{ .en = "Output volume", .zh = "输出音量" };
pub const @"sound.output" = Text{ .en = "Output", .zh = "输出" };

// zone
pub const @"zone.center" = Text{ .en = "Center", .zh = "中" };
pub const @"zone.left" = Text{ .en = "Left", .zh = "左" };
pub const @"zone.off" = Text{ .en = "Off", .zh = "关闭" };
pub const @"zone.right" = Text{ .en = "Right", .zh = "右" };
pub const @"ws.names" = Text{ .en = "Names", .zh = "名称" };
pub const @"ws.combined" = Text{
    .en = "Workspaces 1–9 (Name & Layout)",
    .zh = "工作区 1–9（名称与独立排布）",
};
