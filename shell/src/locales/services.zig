// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! UI text of the services and the config (src/services/, src/core/config.zig,
//! live_config.zig, textinput.zig): English and Chinese side by side.
//! Keys are "services.<area>.<item>" in code: i18n.t("services.<area>.<item>").
//! Rules (src/core/i18n.zig checks them when the code compiles):
//! - Every entry has en and zh.
//! - All languages use the same placeholders. Use argument indexes
//!   ("{1s} {0d}") when a language needs another word order.
//! Keep the entries sorted by key inside each area.
const Text = @import("../core/i18n.zig").Text;

// ---- apps: the built-in Calico Settings desktop entry (services/apps.zig)
pub const @"apps.settings_comment" = Text{
    .en = "Settings of the Calico desktop shell",
    .zh = "Calico 外壳设置",
};
pub const @"apps.settings_keywords" = Text{
    .en = "Settings;Preferences;Config;Panel;Dock;Desktop;Appearance;",
    .zh = "设置;外观;顶栏;程序坞;桌面;",
};
pub const @"apps.settings_name" = Text{
    .en = "Calico Settings",
    .zh = "Calico 设置",
};

// ---- audio: fallback names of streams and devices
pub const @"audio.app_stream" = Text{ .en = "App audio", .zh = "应用音频" };
pub const @"audio.device" = Text{ .en = "Audio device", .zh = "音频设备" };

// ---- category: launcher category labels (config.categoryLabel)
pub const @"category.audio" = Text{ .en = "Audio", .zh = "音频" };
pub const @"category.dev" = Text{ .en = "Development", .zh = "开发" };
pub const @"category.education" = Text{ .en = "Education", .zh = "教育" };
pub const @"category.game" = Text{ .en = "Games", .zh = "游戏" };
pub const @"category.graphics" = Text{ .en = "Graphics", .zh = "图形" };
pub const @"category.media" = Text{ .en = "Multimedia", .zh = "影音" };
pub const @"category.network" = Text{ .en = "Network", .zh = "网络" };
pub const @"category.office" = Text{ .en = "Office", .zh = "办公" };
pub const @"category.science" = Text{ .en = "Science", .zh = "科学" };
pub const @"category.settings" = Text{ .en = "Settings", .zh = "设置" };
pub const @"category.social" = Text{ .en = "Social", .zh = "社交" };
pub const @"category.system" = Text{ .en = "System", .zh = "系统" };
pub const @"category.tool" = Text{ .en = "Utilities", .zh = "工具" };
pub const @"category.video" = Text{ .en = "Video", .zh = "视频" };

// ---- clipboard: previews and copy names
pub const @"clipboard.copied" = Text{ .en = "Copied", .zh = "复制" };
pub const @"clipboard.copy_suffix" = Text{ .en = " - Copy", .zh = " - 副本" };
pub const @"clipboard.copy_suffix_n" = Text{
    .en = " - Copy ({d})",
    .zh = " - 副本 ({d})",
};
pub const @"clipboard.cut" = Text{ .en = "Cut", .zh = "剪切" };
pub const @"clipboard.file" = Text{ .en = "File", .zh = "文件" };
pub const @"clipboard.files" = Text{
    .en = "[{0s}] {1s} and more ({2d} items)",
    .zh = "[{0s}] {1s} 等 {2d} 个项目",
};
pub const @"clipboard.image" = Text{ .en = "Image", .zh = "图片" };
pub const @"clipboard.image_dims" = Text{
    .en = "{s} image · {d}×{d} ({d} KB)",
    .zh = "{s} 图片 · {d}×{d} ({d} KB)",
};
pub const @"clipboard.image_size" = Text{
    .en = "{s} image ({d} KB)",
    .zh = "{s} 图片 ({d} KB)",
};

// ---- config: parse errors of shell.toml (config.Error)
pub const @"config.array_comma" = Text{
    .en = "Put a comma between array items",
    .zh = "数组项之间需要逗号",
};
pub const @"config.array_open" = Text{
    .en = "The array has no end (] is missing)",
    .zh = "数组没有结束（缺少 ]）",
};
pub const @"config.array_quoted" = Text{
    .en = "Array items must be quoted strings",
    .zh = "数组中需要带引号的字符串",
};
pub const @"config.array_too_long" = Text{
    .en = "The array is too long",
    .zh = "数组太长",
};
pub const @"config.bad_enum" = Text{
    .en = "Unknown option value",
    .zh = "不认识的选项值",
};
pub const @"config.bad_ime_rule" = Text{
    .en = "Use the input method rule format CLASS=IM",
    .zh = "输入法规则格式应为 CLASS=IM",
};
pub const @"config.bad_monitor" = Text{
    .en = "The monitor rule format is not valid",
    .zh = "显示器配置格式无效",
};
pub const @"config.bad_pill_order" = Text{
    .en = "Unknown pill order",
    .zh = "不认识的胶囊排序",
};
pub const @"config.bad_widget" = Text{
    .en = "Use the widget format kind:x,y,w,h",
    .zh = "小组件格式应为 kind:x,y,w,h",
};
pub const @"config.bad_widget_order" = Text{
    .en = "Unknown widget order",
    .zh = "不认识的组件顺序",
};
pub const @"config.need_bool" = Text{
    .en = "Use true or false",
    .zh = "需要 true 或 false",
};
pub const @"config.need_color" = Text{
    .en = "Use a #RRGGBB color",
    .zh = "需要 #RRGGBB 颜色",
};
pub const @"config.need_ime_rules" = Text{
    .en = "Use an array of strings [\"firefox=rime\", …]",
    .zh = "需要字符串数组 [\"firefox=rime\", …]",
};
pub const @"config.need_int" = Text{ .en = "Use an integer", .zh = "需要整数" };
pub const @"config.need_monitors" = Text{
    .en = "Use an array of monitor rules",
    .zh = "需要显示器配置数组",
};
pub const @"config.need_pages" = Text{
    .en = "Use an array of launcher pages [\"@all\", \"Name|icon|categories|apps|excluded\"]",
    .zh = "需要启动器页面数组 [\"@all\", \"名称|图标|分类|应用|排除\"]",
};
pub const @"config.need_number" = Text{ .en = "Use a number", .zh = "需要数字" };
pub const @"config.need_pins" = Text{
    .en = "Use an array of strings [\"a.desktop\", …]",
    .zh = "需要字符串数组 [\"a.desktop\", …]",
};
pub const @"config.need_string" = Text{
    .en = "Use a quoted string",
    .zh = "需要带引号的字符串",
};
pub const @"config.need_widgets" = Text{
    .en = "Use an array of widgets [\"clock:...\"]",
    .zh = "需要小组件数组 [\"clock:...\"]",
};
pub const @"config.no_key" = Text{
    .en = "The key name is missing",
    .zh = "缺少键名",
};
pub const @"config.no_value" = Text{ .en = "The value is missing", .zh = "缺少值" };
pub const @"config.not_key_value" = Text{
    .en = "This line is not “key = value”",
    .zh = "这一行不是“键 = 值”",
};
pub const @"config.out_of_range" = Text{
    .en = "The value is out of range",
    .zh = "数值超出允许的范围",
};
pub const @"config.section_empty" = Text{
    .en = "The section name is empty",
    .zh = "节名是空的",
};
pub const @"config.section_extra" = Text{
    .en = "Extra text follows the section name",
    .zh = "节名后面有多余的文字",
};
pub const @"config.section_open" = Text{
    .en = "The section name has no ]",
    .zh = "节名缺少 ]",
};
pub const @"config.string_open" = Text{
    .en = "The string has no end",
    .zh = "字符串没有结束",
};
pub const @"config.string_too_long" = Text{
    .en = "The string is too long",
    .zh = "字符串太长",
};
pub const @"config.too_many_ime_rules" = Text{
    .en = "Too many input method rules (16 at most)",
    .zh = "输入法规则太多（最多 16 条）",
};
pub const @"config.too_many_pins" = Text{
    .en = "Too many pinned apps",
    .zh = "固定的应用太多",
};

// ---- launcher_store: launcher folders
pub const @"launcher_store.new_folder" = Text{
    .en = "New folder",
    .zh = "新建文件夹",
};

// ---- live_config: the notification for a bad shell.toml
pub const @"live_config.error_body" = Text{
    .en = "shell.toml line {d}: {s}. The shell keeps the last valid settings.",
    .zh = "shell.toml 第 {d} 行：{s}。外壳继续使用上一次有效的设置。",
};
pub const @"live_config.error_short" = Text{
    .en = "shell.toml has an error.",
    .zh = "shell.toml 有错误。",
};
pub const @"live_config.error_summary" = Text{
    .en = "The settings file has an error",
    .zh = "设置文件有错误",
};

// ---- net: Wi-Fi connection status
pub const @"net.connect_failed" = Text{
    .en = "Connection failed (a password may be necessary)",
    .zh = "连接失败（可能需要密码）",
};
pub const @"net.connecting" = Text{ .en = "Connecting…", .zh = "正在连接…" };
