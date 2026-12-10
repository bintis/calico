// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! UI text of the shell surfaces (src/surfaces/): English and Chinese side by side.
//! Keys are "surfaces.<area>.<item>" in code: i18n.t("surfaces.<area>.<item>").
//! Rules (src/core/i18n.zig checks them when the code compiles):
//! - Every entry has en and zh.
//! - All languages use the same placeholders. Use argument indexes
//!   ("{1s} {0d}") when a language needs another word order.
//! Keep the entries sorted by key inside each area.
const Text = @import("../core/i18n.zig").Text;

// ---- bar menu ----------------------------------------------------------------

pub const @"bar_menu.bar_settings" = Text{ .en = "Bar Settings", .zh = "顶栏设置" };
pub const @"bar_menu.dock_settings" = Text{ .en = "Dock Settings", .zh = "程序坞设置" };
pub const @"bar_menu.edit" = Text{ .en = "Edit Bar", .zh = "编辑顶栏" };
pub const @"bar_menu.islands" = Text{ .en = "Island Capsules", .zh = "分段胶囊" };
pub const @"bar_menu.show_desktop" = Text{ .en = "Show Desktop", .zh = "显示桌面" };

// ---- clipboard -------------------------------------------------------------

pub const @"clipboard.clear" = Text{ .en = "Clear", .zh = "清空" };
pub const @"clipboard.count" = Text{ .en = "{d} items", .zh = "{d} 项" };
pub const @"clipboard.empty" = Text{
    .en = "No clipboard history\nCopied text, files and images appear here",
    .zh = "暂无剪贴板记录\n复制文本、文件或图片后将显示在这里",
};
pub const @"clipboard.footer" = Text{
    .en = "↑↓ Select · Enter Copy to clipboard · Del Delete · Esc Close",
    .zh = "↑↓ 选择 · Enter 恢复到剪贴板 · Del 删除 · Esc 关闭",
};
pub const @"clipboard.kind_copy" = Text{ .en = "Copied files", .zh = "文件复制" };
pub const @"clipboard.kind_cut" = Text{ .en = "Cut files", .zh = "文件剪切" };
pub const @"clipboard.kind_text" = Text{ .en = "Text", .zh = "文本" };
pub const @"clipboard.no_match" = Text{
    .en = "No matching clipboard items",
    .zh = "没有匹配的剪贴板条目",
};
pub const @"clipboard.preview_error" = Text{
    .en = "Cannot decode the image preview",
    .zh = "无法解码图片预览",
};
pub const @"clipboard.preview_loading" = Text{
    .en = "Loading image preview…",
    .zh = "加载图片预览…",
};
pub const @"clipboard.search" = Text{
    .en = "Search text, files or \"image\"…",
    .zh = "搜索文本、文件或“图片”…",
};
pub const @"clipboard.title" = Text{ .en = "Clipboard History", .zh = "剪贴板历史" };

// ---- common ----------------------------------------------------------------

pub const @"common.back" = Text{ .en = "Back", .zh = "返回" };
pub const @"common.cancel" = Text{ .en = "Cancel", .zh = "取消" };
pub const @"common.copy" = Text{ .en = "Copy", .zh = "复制" };
pub const @"common.new_folder" = Text{ .en = "New Folder", .zh = "新建文件夹" };
pub const @"common.ok" = Text{ .en = "OK", .zh = "确定" };
pub const @"common.open" = Text{ .en = "Open", .zh = "打开" };
pub const @"common.refresh" = Text{ .en = "Refresh", .zh = "刷新" };
pub const @"common.rename" = Text{ .en = "Rename", .zh = "重命名" };
pub const @"common.calico_settings" = Text{
    .en = "Calico Settings",
    .zh = "Calico 设置",
};
pub const @"common.task_manager" = Text{ .en = "Task Manager", .zh = "任务管理器" };

// ---- desktop ---------------------------------------------------------------

pub const @"desktop.auto_arrange" = Text{
    .en = "Auto-Arrange Icons",
    .zh = "自动排列图标",
};
pub const @"desktop.copy_path" = Text{ .en = "Copy Path", .zh = "复制路径" };
pub const @"desktop.cut" = Text{ .en = "Cut", .zh = "剪切" };
pub const @"desktop.default_note" = Text{ .en = "New Note", .zh = "新建笔记" };
pub const @"desktop.default_text" = Text{
    .en = "New Text Document",
    .zh = "新建文本文档",
};
pub const @"desktop.display" = Text{ .en = "Display Settings", .zh = "显示设置" };
pub const @"desktop.duplicate" = Text{ .en = "Duplicate", .zh = "创建副本" };
pub const @"desktop.edit" = Text{
    .en = "Edit Desktop and Widgets",
    .zh = "编辑桌面与组件",
};
pub const @"desktop.icons_large" = Text{ .en = "Large Icons", .zh = "大图标" };
pub const @"desktop.icons_medium" = Text{ .en = "Medium Icons", .zh = "中等图标" };
pub const @"desktop.icons_small" = Text{ .en = "Small Icons", .zh = "小图标" };
pub const @"desktop.new" = Text{ .en = "New", .zh = "新建" };
pub const @"desktop.new_folder" = Text{ .en = "Folder", .zh = "文件夹" };
pub const @"desktop.new_note" = Text{
    .en = "Markdown Note (.md)",
    .zh = "Markdown 笔记 (.md)",
};
pub const @"desktop.new_text" = Text{
    .en = "Text Document (.txt)",
    .zh = "文本文档 (.txt)",
};
pub const @"desktop.open_folder" = Text{
    .en = "Open Desktop Folder",
    .zh = "打开桌面文件夹",
};
pub const @"desktop.open_in_terminal" = Text{
    .en = "Open in Terminal",
    .zh = "在终端中打开",
};
pub const @"desktop.open_terminal_here" = Text{
    .en = "Open Terminal Here",
    .zh = "在此处打开终端",
};
pub const @"desktop.paste" = Text{ .en = "Paste", .zh = "粘贴" };
pub const @"desktop.personalize" = Text{ .en = "Personalize", .zh = "个性化" };
pub const @"desktop.run" = Text{ .en = "Run", .zh = "运行" };
pub const @"desktop.widget_disable" = Text{ .en = "Disable plugin", .zh = "停用插件" };
pub const @"desktop.widget_settings" = Text{ .en = "Plugin settings", .zh = "插件设置" };
pub const @"desktop.widget_remove" = Text{ .en = "Remove plugin", .zh = "删除插件" };
pub const @"desktop.widget_remove_confirm" = Text{ .en = "Confirm remove", .zh = "确认删除" };
pub const @"desktop.settings" = Text{ .en = "Settings", .zh = "设定" };
pub const @"desktop.show_icons" = Text{
    .en = "Show Desktop Icons",
    .zh = "显示桌面图标",
};
pub const @"desktop.show_in_files" = Text{
    .en = "Show in File Manager",
    .zh = "在文件管理器中显示",
};
pub const @"desktop.sort_by" = Text{ .en = "Sort By", .zh = "排序方式" };
pub const @"desktop.sort_mtime" = Text{ .en = "Date Modified", .zh = "修改时间" };
pub const @"desktop.sort_name" = Text{ .en = "Name", .zh = "名称" };
pub const @"desktop.sort_size" = Text{ .en = "Size", .zh = "大小" };
pub const @"desktop.trash" = Text{ .en = "Move to Trash", .zh = "移到回收站" };
pub const @"desktop.view" = Text{ .en = "View", .zh = "查看" };

// ---- dock ------------------------------------------------------------------

pub const @"dock.library" = Text{ .en = "App Library", .zh = "应用库" };

// ---- weather ---------------------------------------------------------------

pub const @"weather.no_data" = Text{ .en = "No data", .zh = "暂无数据" };
pub const @"weather.no_place" = Text{ .en = "Set location", .zh = "设置位置" };

// ---- edit ------------------------------------------------------------------

pub const @"edit.accept" = Text{ .en = "Done", .zh = "完成" };
pub const @"edit.add_hint" = Text{
    .en = "Click to add to the desktop",
    .zh = "点击添加到桌面",
};
pub const @"edit.auto_align" = Text{ .en = "Auto align", .zh = "自动对齐" };
pub const @"edit.bottom" = Text{ .en = "Bottom", .zh = "底部" };
pub const @"edit.dock_full" = Text{ .en = "Full Width", .zh = "通栏" };
pub const @"edit.dock_glass" = Text{ .en = "Glass", .zh = "玻璃" };
pub const @"edit.dock_minimal" = Text{ .en = "Frameless", .zh = "无框" };
pub const @"edit.dock_pill" = Text{ .en = "Pill", .zh = "胶囊" };
pub const @"edit.glass_rim" = Text{ .en = "Rim highlight", .zh = "玻璃边缘光" };
pub const @"edit.left" = Text{ .en = "Left", .zh = "左侧" };
pub const @"edit.open_settings" = Text{
    .en = "Open Full Settings",
    .zh = "打开完整设置",
};
pub const @"edit.osd_anchor" = Text{ .en = "OSD anchor", .zh = "OSD 位置" };
pub const @"edit.reset" = Text{ .en = "Reset", .zh = "重置" };
pub const @"edit.right" = Text{ .en = "Right", .zh = "右侧" };
pub const @"edit.shape_pill" = Text{ .en = "Oval", .zh = "椭圆形" };
pub const @"edit.shape_rect" = Text{ .en = "Rectangle", .zh = "矩形" };
pub const @"edit.shape_rounded" = Text{ .en = "Rounded", .zh = "圆角矩形" };
pub const @"edit.shape_style" = Text{
    .en = "Shape Style (Rectangle / Rounded / Oval)",
    .zh = "几何风格（矩形 / 圆角 / 椭圆）",
};
pub const @"edit.show_bar" = Text{ .en = "Show Status Bar", .zh = "显示状态栏" };
pub const @"edit.show_dock" = Text{ .en = "Show Dock", .zh = "显示程序坞 (Dock)" };
pub const @"edit.sub_dock" = Text{ .en = "Sizes & OSD", .zh = "尺寸与 OSD" };
pub const @"edit.sub_glass" = Text{ .en = "Glass", .zh = "毛玻璃" };
pub const @"edit.sub_motion" = Text{ .en = "Look & Motion", .zh = "样式与动画" };
pub const @"edit.sub_theme" = Text{ .en = "Theme & Colors", .zh = "主题配色" };
pub const @"edit.tab_appearance" = Text{ .en = "Appearance", .zh = "外观" };
pub const @"edit.tab_arrange" = Text{ .en = "Layout", .zh = "排列" };
pub const @"edit.tab_bar" = Text{ .en = "Bar", .zh = "顶栏" };
pub const @"edit.tab_widgets" = Text{ .en = "+ Widgets", .zh = "+ 小组件" };

// ---- guide -----------------------------------------------------------------

pub const @"guide.banner_conflicts" = Text{
    .en = "Some keys are bound twice in your compositor config. Fix the duplicates in that file.",
    .zh = "窗口管理器配置中有按键被重复绑定。请在该配置文件中处理。",
};
pub const @"guide.banner_missing" = Text{
    .en = "No compositor config was found. Calico wrote a new one with its recommended keys.",
    .zh = "没有找到窗口管理器配置。Calico 已写入一个含推荐键位的新文件。",
};
pub const @"guide.banner_parse" = Text{
    .en = "Calico cannot parse your compositor config. It shows no keys and does not change it.",
    .zh = "无法解析窗口管理器配置。Calico 不显示其键位，也不修改它。",
};
pub const @"guide.banner_provisioned" = Text{
    .en = "Calico keys were added to your compositor config. Other keys stay. Backup: *.calico-backup",
    .zh = "已把 Calico 键位写入配置，其他键位不变。备份：*.calico-backup",
};
pub const @"guide.banner_session" = Text{
    .en = "The compositor uses the config file of its command line. The guide only reads that file.",
    .zh = "窗口管理器使用命令行指定的配置文件。引导只读取该文件。",
};
pub const @"guide.banner_unbound_all" = Text{
    .en = "No Calico keys are bound. Add them to your config (with a backup; other keys stay).",
    .zh = "配置中没有 Calico 快捷键。可以写入推荐键位（先备份，其他键位不变）。",
};
pub const @"guide.banner_write" = Text{ .en = "Write recommended keys", .zh = "写入推荐键位" };
pub const @"guide.btn_close" = Text{ .en = "Close", .zh = "暂不显示" };
pub const @"guide.btn_dont_show" = Text{ .en = "Don't show again", .zh = "不再显示" };
pub const @"guide.btn_settings" = Text{ .en = "Open Settings", .zh = "打开设置" };
pub const @"guide.btn_studio" = Text{ .en = "Desktop Studio", .zh = "桌面工坊" };
pub const @"guide.card_clip" = Text{ .en = "Clipboard History", .zh = "剪贴板历史" };
pub const @"guide.card_clip_sub" = Text{ .en = "Browse copied items & images", .zh = "查看与粘贴剪贴板历史" };
pub const @"guide.card_close" = Text{ .en = "Close Window", .zh = "关闭窗口" };
pub const @"guide.card_close_sub" = Text{ .en = "Close the active window", .zh = "关闭当前聚焦窗口" };
pub const @"guide.card_edit" = Text{ .en = "Desktop Studio", .zh = "桌面编辑模式" };
pub const @"guide.card_edit_sub" = Text{
    .en = "Live edit bar, theme & widgets",
    .zh = "实时编辑顶栏、外观与组件",
};
pub const @"guide.card_launcher" = Text{ .en = "App Launcher", .zh = "应用启动器" };
pub const @"guide.card_launcher_sub" = Text{
    .en = "Search apps, files & calculator",
    .zh = "搜索应用、图标与计算器",
};
pub const @"guide.card_overview" = Text{ .en = "Layout / Overview", .zh = "窗口总览 / 排布" };
pub const @"guide.card_overview_sub" = Text{
    .en = "Toggle scroll or tile overview",
    .zh = "切换滚动平铺或视图总览",
};
pub const @"guide.card_settings" = Text{ .en = "Calico Settings", .zh = "系统设置" };
pub const @"guide.card_settings_sub" = Text{
    .en = "Configure shell, IME & monitors",
    .zh = "打开设置中心配置全部选项",
};
pub const @"guide.card_switcher" = Text{ .en = "Window Switcher", .zh = "窗口切换 (Alt+Tab)" };
pub const @"guide.card_switcher_sub" = Text{
    .en = "Preview and switch open windows",
    .zh = "3D / Niri / Umbriel 风格切换",
};
pub const @"guide.card_term" = Text{ .en = "Terminal", .zh = "打开终端" };
pub const @"guide.card_term_sub" = Text{
    .en = "Launch your terminal emulator",
    .zh = "点击可直接启动终端程序",
};
pub const @"guide.key_unbound" = Text{ .en = "Not bound", .zh = "未绑定" };
pub const @"guide.pre_beside" = Text{ .en = "Split Taskbar", .zh = "分离式任务栏" };
pub const @"guide.pre_nested" = Text{ .en = "Nested Glass", .zh = "嵌套毛玻璃" };
pub const @"guide.pre_niri" = Text{ .en = "Niri Bento", .zh = "Niri 分岛流" };
pub const @"guide.pre_umbriel" = Text{ .en = "Umbriel Minimal", .zh = "Umbriel 极简" };
pub const @"guide.presets_hdr" = Text{
    .en = "Quick Style & Layout Presets (Live)",
    .zh = "风格预设与布局组合（点击即时切换）",
};
pub const @"guide.press_key" = Text{ .en = "Press key...", .zh = "请按下按键..." };
pub const @"guide.reset_keys" = Text{ .en = "Reset shortcuts", .zh = "恢复默认键位" };
pub const @"guide.subtitle" = Text{
    .en = "Click a card to launch, or click the key badge to customize shortcut",
    .zh = "点击卡片即可启动对应功能 · 点击右侧键位标签可自定义按键 · 可在设置「高级」中重新打开",
};
pub const @"guide.title" = Text{
    .en = "Welcome to Calico Desktop",
    .zh = "欢迎使用 Calico 桌面指南",
};
pub const @"edit.theme" = Text{ .en = "Theme", .zh = "外观主题" };
pub const @"edit.theme_auto" = Text{ .en = "Auto", .zh = "自动" };
pub const @"edit.theme_black" = Text{ .en = "Pure Black", .zh = "纯黑" };
pub const @"edit.theme_custom" = Text{ .en = "Custom", .zh = "自定义" };
pub const @"edit.theme_glass" = Text{ .en = "Transparent", .zh = "透明" };
pub const @"edit.theme_liquid" = Text{ .en = "Liquid Glass", .zh = "液态玻璃" };
pub const @"edit.theme_light" = Text{ .en = "Light", .zh = "浅色" };
pub const @"edit.title" = Text{ .en = "Desktop Studio", .zh = "桌面工坊" };
pub const @"edit.top" = Text{ .en = "Top", .zh = "顶部" };
pub const @"edit.undo" = Text{ .en = "Undo", .zh = "撤销" };
pub const @"edit.widget_remove" = Text{ .en = "Remove", .zh = "移除" };
pub const @"edit.widget_remove_confirm" = Text{
    .en = "Remove widget",
    .zh = "确认移除",
};
pub const @"edit.widget_reset_size" = Text{ .en = "Reset Size", .zh = "重置大小" };
pub const @"edit.widget_settings" = Text{ .en = "Widget Settings", .zh = "小组件设置" };
pub const @"edit.wallpaper_colors" = Text{
    .en = "Match Wallpaper Colors",
    .zh = "跟随壁纸配色",
};

// ---- ime -------------------------------------------------------------------

pub const @"ime.hint" = Text{
    .en = "{d} candidates · Arrow keys to select",
    .zh = "{d} 候选 · 方向键选择",
};

// ---- ime_page --------------------------------------------------------------

pub const @"ime_page.none" = Text{
    .en = "Fcitx5 not detected",
    .zh = "未检测到 Fcitx5 输入法",
};
pub const @"ime_page.switch" = Text{
    .en = "Switch Input Method",
    .zh = "切换输入法",
};
pub const @"ime_page.title" = Text{ .en = "Input Method", .zh = "输入法" };

// ---- launcher --------------------------------------------------------------

pub const @"launcher.all" = Text{ .en = "All", .zh = "全部" };
pub const @"launcher.apps_n" = Text{ .en = "{d} apps", .zh = "{d} 个应用" };
pub const @"launcher.back_all" = Text{
    .en = "Back to All Apps",
    .zh = "返回全部应用",
};
pub const @"launcher.categories" = Text{
    .en = "Categories and Launcher Settings…",
    .zh = "分类与启动器设置…",
};
pub const @"launcher.change_icon" = Text{ .en = "Change Icon…", .zh = "更换图标…" };
pub const @"launcher.choose_icon" = Text{
    .en = "Choose App Icon",
    .zh = "选择应用图标",
};
pub const @"launcher.clear_frequent" = Text{
    .en = "Clear Frequent Apps",
    .zh = "清空常用记录",
};
pub const @"launcher.clear_tag" = Text{ .en = "Clear Tag", .zh = "清除标签" };
pub const @"launcher.delete" = Text{ .en = "Delete Shortcut", .zh = "删除快捷方式" };
pub const @"launcher.delete_confirm" = Text{
    .en = "Click again to delete",
    .zh = "再次点击确认删除",
};
pub const @"launcher.dissolve" = Text{ .en = "Ungroup Folder", .zh = "解散文件夹" };
pub const @"launcher.div_zero" = Text{
    .en = "Cannot divide by zero",
    .zh = "不能除以零",
};
pub const @"launcher.empty_folder" = Text{ .en = "Empty folder", .zh = "空文件夹" };
pub const @"launcher.folder_name" = Text{
    .en = "Enter a folder name",
    .zh = "输入文件夹名称",
};
pub const @"launcher.frequent" = Text{ .en = "Frequent", .zh = "常用" };
pub const @"launcher.grid_view" = Text{
    .en = "Switch to Grid View",
    .zh = "切换为网格视图",
};
pub const @"launcher.hidden" = Text{ .en = "Hidden", .zh = "已隐藏" };
pub const @"launcher.hidden_n" = Text{ .en = "Hidden {d}", .zh = "已隐藏 {d}" };
pub const @"launcher.hide" = Text{ .en = "Hide App", .zh = "隐藏应用" };
pub const @"launcher.list_view" = Text{
    .en = "Switch to List View",
    .zh = "切换为列表视图",
};
pub const @"launcher.manage" = Text{ .en = "Manage", .zh = "管理" };
pub const @"launcher.add_to_page" = Text{ .en = "Add to Page", .zh = "添加到页面" };
pub const @"launcher.remove_from_page" = Text{
    .en = "Remove from This Page",
    .zh = "从此页面移除",
};
pub const @"launcher.no_pages" = Text{
    .en = "No custom pages",
    .zh = "没有自定义页面",
};
pub const @"launcher.move_into" = Text{ .en = "Move to Folder", .zh = "移入文件夹" };
pub const @"launcher.move_next" = Text{ .en = "Move Later", .zh = "后移" };
pub const @"launcher.move_out" = Text{
    .en = "Remove from Folder",
    .zh = "移出当前文件夹",
};
pub const @"launcher.move_prev" = Text{ .en = "Move Earlier", .zh = "前移" };
pub const @"launcher.new_folder_menu" = Text{
    .en = "New Folder…",
    .zh = "新建文件夹…",
};
pub const @"launcher.no_apps" = Text{ .en = "No apps found", .zh = "没有找到应用" };
pub const @"launcher.no_hidden" = Text{
    .en = "No hidden apps",
    .zh = "暂无隐藏的应用",
};
pub const @"launcher.no_match" = Text{
    .en = "No matching apps",
    .zh = "没有匹配的应用",
};
pub const @"launcher.open_folder" = Text{ .en = "Open Folder", .zh = "打开文件夹" };
pub const @"launcher.refresh_apps" = Text{
    .en = "Refresh App List",
    .zh = "刷新应用列表",
};
pub const @"launcher.rename_folder" = Text{
    .en = "Rename Folder",
    .zh = "重命名文件夹",
};
pub const @"launcher.rename_menu" = Text{ .en = "Rename…", .zh = "重命名…" };
pub const @"launcher.reset_icon" = Text{
    .en = "Restore Default Icon",
    .zh = "恢复默认图标",
};
pub const @"launcher.reset_order" = Text{
    .en = "Reset Custom Order",
    .zh = "重置自定义排序",
};
pub const @"launcher.search" = Text{ .en = "Search", .zh = "搜索" };
pub const @"launcher.set_tag" = Text{ .en = "Set App Tag", .zh = "设置应用标签" };
pub const @"launcher.set_tag_menu" = Text{ .en = "Set Tag…", .zh = "设置标签…" };
pub const @"launcher.show_hidden" = Text{
    .en = "Show Hidden Apps",
    .zh = "查看已隐藏应用",
};
pub const @"launcher.show_hidden_n" = Text{
    .en = "Show Hidden Apps ({d})",
    .zh = "查看已隐藏应用 ({d})",
};
pub const @"launcher.tag_hint" = Text{
    .en = "Enter a custom tag",
    .zh = "输入自定义标签",
};
pub const @"launcher.unhide" = Text{ .en = "Unhide", .zh = "取消隐藏" };
pub const @"launcher.unpin" = Text{ .en = "Remove from Dock", .zh = "从程序坞移除" };

// ---- layout ----------------------------------------------------------------

pub const @"layout.active_border" = Text{
    .en = "Highlight Active Border",
    .zh = "活动边框高亮",
};
pub const @"layout.current_ws" = Text{
    .en = "This desktop · Workspace {d}",
    .zh = "当前桌面 · 工作区 {d}",
};
pub const @"layout.custom_rule" = Text{ .en = "Custom Rule", .zh = "独立规则" };
pub const @"layout.default" = Text{ .en = "Default Layout", .zh = "默认排布" };
pub const @"layout.float_window" = Text{
    .en = "Float Current Window",
    .zh = "浮动当前窗口",
};
pub const @"layout.floating" = Text{ .en = "Floating", .zh = "浮动" };
pub const @"layout.follow_default" = Text{ .en = "Use Default", .zh = "跟随默认" };
pub const @"layout.gaps" = Text{ .en = "Window Gaps", .zh = "窗口间距" };
pub const @"layout.scrolling" = Text{ .en = "Scrolling", .zh = "滚动" };
pub const @"layout.tiling" = Text{ .en = "Tiling", .zh = "平铺" };
pub const @"layout.title" = Text{ .en = "Window Layout", .zh = "窗口排布" };

// ---- lock ------------------------------------------------------------------

pub const @"lock.caps" = Text{ .en = "Caps Lock is on", .zh = "大写锁定已打开" };
pub const @"lock.date" = Text{
    .en = "{2s}, {0s} {1d}",
    .zh = "{0s}月{1d}日 {2s}",
};
pub const @"lock.failed" = Text{
    .en = "Cannot verify the password",
    .zh = "无法验证密码",
};
pub const @"lock.password" = Text{
    .en = "Enter password",
    .zh = "输入密码",
};
pub const @"lock.switch_user" = Text{ .en = "Switch User", .zh = "切换用户" };
pub const @"lock.switch_user_menu" = Text{
    .en = "Switch User…",
    .zh = "切换用户…",
};
pub const @"lock.session" = Text{ .en = "Session", .zh = "会话" };
pub const @"lock.session_ends" = Text{
    .en = "Signing in ends the current session",
    .zh = "登录会结束当前会话",
};
pub const @"lock.starting" = Text{
    .en = "Starting the session…",
    .zh = "正在启动会话…",
};
pub const @"lock.switch_failed" = Text{
    .en = "Cannot start the session",
    .zh = "无法启动会话",
};
pub const @"lock.hint_unlock" = Text{
    .en = "Press any key or click to unlock",
    .zh = "按任意键或点击解锁",
};
pub const @"lock.wait" = Text{
    .en = "Try again in {d} s",
    .zh = "请在 {d} 秒后重试",
};
pub const @"lock.too_many" = Text{
    .en = "Too many attempts",
    .zh = "尝试次数过多",
};
pub const @"lock.suspend" = Text{ .en = "Suspend", .zh = "挂起" };
pub const @"lock.restart" = Text{ .en = "Restart", .zh = "重启" };
pub const @"lock.power_off" = Text{ .en = "Power off", .zh = "关机" };
pub const @"lock.confirm_restart" = Text{
    .en = "Click again to restart",
    .zh = "再次点击以重启",
};
pub const @"lock.confirm_power_off" = Text{
    .en = "Click again to power off",
    .zh = "再次点击以关机",
};
pub const @"lock.notifications" = Text{
    .en = "{d} new notifications",
    .zh = "{d} 条新通知",
};
pub const @"lock.notifications_one" = Text{
    .en = "1 new notification",
    .zh = "1 条新通知",
};
pub const @"lock.user" = Text{ .en = "User", .zh = "用户" };
pub const @"lock.verifying" = Text{ .en = "Verifying…", .zh = "正在验证…" };
pub const @"lock.wrong" = Text{
    .en = "Incorrect password. Try again.",
    .zh = "密码不正确，请重试",
};

// ---- notes -----------------------------------------------------------------

pub const @"notes.clear_all" = Text{ .en = "Clear All", .zh = "全部清除" };
pub const @"notes.empty" = Text{ .en = "No new notifications", .zh = "没有新通知" };
pub const @"notes.title" = Text{ .en = "Notifications", .zh = "通知" };

// ---- pages -----------------------------------------------------------------

pub const @"pages.ago_days" = Text{ .en = "{d} d ago", .zh = "{d} 天前" };
pub const @"pages.ago_hours" = Text{ .en = "{d} h ago", .zh = "{d} 小时前" };
pub const @"pages.ago_minutes" = Text{ .en = "{d} min ago", .zh = "{d} 分钟前" };
pub const @"pages.app_volume" = Text{ .en = "App Volume", .zh = "应用音量" };
pub const @"pages.copied" = Text{ .en = "Copied", .zh = "已复制" };
pub const @"pages.dashboard" = Text{ .en = "Dashboard", .zh = "仪表盘" };
pub const @"pages.disconnect" = Text{ .en = "Disconnect", .zh = "断开" };
pub const @"pages.dnd" = Text{ .en = "Do Not Disturb", .zh = "勿扰" };
pub const @"pages.gateway_dns" = Text{
    .en = "Gateway / DNS",
    .zh = "网关 / DNS",
};
pub const @"pages.input" = Text{ .en = "Input (Microphone)", .zh = "输入（麦克风）" };
pub const @"pages.input_devices" = Text{ .en = "Input Devices", .zh = "输入设备" };
pub const @"pages.interface_mac" = Text{
    .en = "Interface / MAC",
    .zh = "接口 / MAC",
};
pub const @"pages.just_now" = Text{ .en = "Just now", .zh = "刚刚" };
pub const @"pages.local_ipv4" = Text{ .en = "Local IPv4", .zh = "内网 IPv4" };
pub const @"pages.memory" = Text{ .en = "Memory", .zh = "内存" };
pub const @"pages.muted" = Text{ .en = "Muted", .zh = "静音" };
pub const @"pages.network" = Text{ .en = "Network", .zh = "网络" };
pub const @"pages.no_device" = Text{ .en = "No device", .zh = "无设备" };
pub const @"pages.no_media" = Text{
    .en = "No media playing",
    .zh = "没有播放的媒体",
};
pub const @"pages.no_nm" = Text{
    .en = "NetworkManager not available",
    .zh = "没有 NetworkManager",
};
pub const @"pages.not_connected" = Text{ .en = "Not connected", .zh = "未连接" };
pub const @"pages.now_playing" = Text{ .en = "Now Playing", .zh = "正在播放" };
pub const @"pages.offline" = Text{ .en = "Offline", .zh = "离线状态" };
pub const @"pages.output_devices" = Text{ .en = "Output Devices", .zh = "输出设备" };
pub const @"pages.public_ip" = Text{ .en = "Public IP", .zh = "公网 IP" };
pub const @"pages.public_ip_hint" = Text{
    .en = "Click refresh to load",
    .zh = "点击刷新获取",
};
pub const @"pages.public_ip_loading" = Text{ .en = "Looking up…", .zh = "查询中…" };
pub const @"pages.resources" = Text{ .en = "System Resources", .zh = "系统资源" };
pub const @"pages.sound" = Text{ .en = "Sound", .zh = "声音" };
pub const @"pages.storage" = Text{ .en = "Storage /", .zh = "存储 /" };
pub const @"pages.system_running" = Text{ .en = "System running", .zh = "系统运行中" };
pub const @"pages.uptime_dh" = Text{
    .en = "Up {d} d {d} h",
    .zh = "已运行 {d} 天 {d} 小时",
};
pub const @"pages.uptime_hm" = Text{
    .en = "Up {d} h {d} min",
    .zh = "已运行 {d} 小时 {d} 分钟",
};
pub const @"pages.uptime_m" = Text{ .en = "Up {d} min", .zh = "已运行 {d} 分钟" };
pub const @"pages.vpn" = Text{ .en = "VPN / Tunnel", .zh = "VPN / 隧道" };
pub const @"pages.vram" = Text{ .en = "VRAM", .zh = "显存" };
pub const @"pages.wifi_none" = Text{
    .en = "No wireless networks found",
    .zh = "未发现可用的无线网络",
};
pub const @"pages.wifi_scanning" = Text{
    .en = "Scanning Wi-Fi…",
    .zh = "正在扫描 Wi-Fi…",
};
pub const @"pages.wifi_scanning_short" = Text{ .en = "Scanning", .zh = "扫描中" };
pub const @"pages.wifi_searching" = Text{
    .en = "Searching for nearby networks…",
    .zh = "正在搜索附近的网络…",
};
pub const @"pages.wifi_title" = Text{
    .en = "Wireless (Wi-Fi)",
    .zh = "无线网络 (Wi-Fi)",
};
pub const @"pages.wired" = Text{ .en = "Wired", .zh = "有线网络" };
pub const @"pages.wired_dev" = Text{ .en = "Wired · {s}", .zh = "有线网络 · {s}" };
pub const @"pages.wired_dev_speed" = Text{
    .en = "Wired · {s} · {s}",
    .zh = "有线网络 · {s} · {s}",
};
pub const @"pages.wired_in_use" = Text{
    .en = "Using a wired connection",
    .zh = "当前使用有线连接",
};
pub const @"pages.wireless_dev" = Text{
    .en = "Wi-Fi · {s} · Signal {d}%",
    .zh = "无线网络 · {s} · 信号 {d}%",
};
pub const @"pages.wireless_signal" = Text{
    .en = "Wi-Fi · Signal {d}%",
    .zh = "无线网络 · 信号 {d}%",
};

// ---- power -----------------------------------------------------------------

pub const @"power.confirm" = Text{ .en = "Confirm", .zh = "确认" };
pub const @"power.confirm_q" = Text{ .en = "{s}?", .zh = "确认{s}？" };
pub const @"power.hold_hint" = Text{
    .en = "Hold for {d:.1} s to run the power action",
    .zh = "长按 {d:.1} 秒执行电源操作",
};
pub const @"power.lock" = Text{ .en = "Lock Screen", .zh = "锁定屏幕" };
pub const @"power.logout" = Text{ .en = "Log Out", .zh = "注销" };
pub const @"power.poweroff" = Text{ .en = "Shut Down", .zh = "关机" };
pub const @"power.reboot" = Text{ .en = "Restart", .zh = "重新启动" };
pub const @"power.sleep" = Text{ .en = "Sleep", .zh = "睡眠" };

// ---- power_anim ------------------------------------------------------------

pub const @"power_anim.cancel_hint" = Text{
    .en = "Press Esc to cancel",
    .zh = "按 Esc 取消",
};
pub const @"power_anim.logout" = Text{ .en = "Logging out…", .zh = "正在登出…" };
pub const @"power_anim.poweroff" = Text{
    .en = "Shutting down…",
    .zh = "正在关机…",
};
pub const @"power_anim.reboot" = Text{ .en = "Restarting…", .zh = "正在重启…" };
pub const @"power_anim.sleep" = Text{ .en = "Going to sleep…", .zh = "正在睡眠…" };

// ---- switcher --------------------------------------------------------------

pub const @"switcher.desktop" = Text{ .en = "Desktop", .zh = "桌面" };
pub const @"switcher.matches" = Text{ .en = "{d} matches", .zh = "{d} 个匹配" };
pub const @"switcher.minimized" = Text{ .en = "Minimized", .zh = "已最小化" };
pub const @"switcher.no_match" = Text{
    .en = "No matching windows",
    .zh = "无匹配窗口",
};
pub const @"switcher.search_none" = Text{
    .en = "Search: {s} · No matching windows",
    .zh = "搜索: {s} · 无匹配窗口",
};
pub const @"switcher.search_title" = Text{
    .en = "{s} · Search: {s} ({d})",
    .zh = "{s} · 搜索: {s} ({d})",
};
pub const @"switcher.untitled" = Text{ .en = "(Untitled)", .zh = "(无标题)" };

// ---- traymenu --------------------------------------------------------------

pub const @"traymenu.empty" = Text{ .en = "(Empty)", .zh = "(空)" };

// ---- widgets ---------------------------------------------------------------

pub const @"widgets.calendar" = Text{ .en = "Calendar", .zh = "日历" };
pub const @"widgets.calendar_sub" = Text{
    .en = "Month view, today highlight and quick month paging",
    .zh = "月历视图、今日高亮与上下月快速翻阅",
};
pub const @"widgets.clock" = Text{ .en = "Clock", .zh = "时钟" };
pub const @"widgets.clock_sub" = Text{
    .en = "Analog clock face with the date",
    .zh = "带日期的指针时钟",
};
pub const @"widgets.date" = Text{
    .en = "{0s}, {1s} {2d}",
    .zh = "{1s}月{2d}日 {0s}",
};
pub const @"widgets.month_title" = Text{
    .en = "{1s} {0d}",
    .zh = "{0d}年 {1s}月",
};
pub const @"widgets.today" = Text{ .en = "Today", .zh = "今" };

// ---- window ----------------------------------------------------------------

pub const @"window.close" = Text{ .en = "Close Window", .zh = "关闭窗口" };
pub const @"window.launch" = Text{
    .en = "Launch / New Window",
    .zh = "启动 / 新建窗口",
};
pub const @"window.maximize" = Text{ .en = "Maximize Window", .zh = "最大化窗口" };
pub const @"window.maximize_toggle" = Text{
    .en = "Maximize / Restore",
    .zh = "最大化 / 还原",
};
pub const @"window.minimize" = Text{ .en = "Minimize", .zh = "最小化" };
pub const @"window.minimize_window" = Text{
    .en = "Minimize Window",
    .zh = "最小化窗口",
};
pub const @"window.move_to_ws" = Text{
    .en = "Move to Workspace",
    .zh = "移动到工作区",
};
pub const @"window.new" = Text{ .en = "Open New Window", .zh = "打开新窗口" };
pub const @"window.pin" = Text{ .en = "Pin to Dock", .zh = "固定到程序坞" };
pub const @"window.restore" = Text{ .en = "Restore Window", .zh = "恢复窗口" };
pub const @"window.unmaximize" = Text{ .en = "Unmaximize Window", .zh = "还原窗口" };
pub const @"window.unpin" = Text{ .en = "Unpin from Dock", .zh = "从程序坞取消固定" };

// ---- ws --------------------------------------------------------------------

pub const @"ws.close" = Text{ .en = "Close Workspace", .zh = "关闭工作区" };
pub const @"ws.empty" = Text{ .en = "No windows", .zh = "没有窗口" };
pub const @"ws.follow_default" = Text{ .en = "Follow Default", .zh = "跟随默认" };
pub const @"ws.layout" = Text{ .en = "Layout", .zh = "窗口排布" };
pub const @"ws.more" = Text{ .en = "{d} more", .zh = "还有 {d} 个窗口" };
pub const @"ws.name_placeholder" = Text{ .en = "Workspace name", .zh = "工作区名称" };
pub const @"ws.rename" = Text{ .en = "Rename…", .zh = "改名…" };
pub const @"ws.rename_hint" = Text{
    .en = "Enter: save. Esc: cancel. Empty: number.",
    .zh = "Enter 保存，Esc 取消。留空时显示编号。",
};
pub const @"ws.name" = Text{ .en = "Workspace {d}", .zh = "工作区 {d}" };
pub const @"ws.tip" = Text{ .en = "Workspace ", .zh = "工作区 " };
pub const @"ws.tip_app" = Text{
    .en = "{s} · Workspace ",
    .zh = "{s} · 工作区 ",
};
