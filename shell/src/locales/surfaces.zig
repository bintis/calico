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
pub const @"edit.add_bar_island" = Text{ .en = "Bar island", .zh = "顶栏岛" };
pub const @"edit.add_bar_island_sub" = Text{ .en = "A new capsule in the bar", .zh = "在顶栏中新增一个胶囊" };
pub const @"edit.add_float" = Text{ .en = "Floating island", .zh = "浮动岛" };
pub const @"edit.add_float_sub" = Text{
    .en = "A capsule at any place of the desktop",
    .zh = "可放在桌面任意位置的胶囊",
};
pub const @"edit.align" = Text{ .en = "Align", .zh = "对齐" };
pub const @"edit.applets" = Text{ .en = "Applets of this island", .zh = "此岛中的组件" };
pub const @"edit.auto_align" = Text{ .en = "Auto align", .zh = "自动对齐" };
pub const @"edit.distribute" = Text{ .en = "Distribute", .zh = "均分" };
pub const @"edit.floating" = Text{ .en = "Floating", .zh = "浮动" };
pub const @"edit.grid_step" = Text{ .en = "Grid step", .zh = "网格间距" };
pub const @"edit.hint_select" = Text{
    .en = "Click an item to edit it. Drag on the desktop to select several items.",
    .zh = "点按项目进行编辑。在桌面上拖动可框选多个项目。",
};
pub const @"edit.horizontal" = Text{ .en = "Horizontal", .zh = "横向" };
pub const @"edit.icon_size" = Text{ .en = "Icon size", .zh = "图标大小" };
pub const @"edit.island_n" = Text{ .en = "Island {d}", .zh = "岛 {d}" };
pub const @"edit.margin" = Text{ .en = "Margin", .zh = "边距" };
pub const @"edit.middle" = Text{ .en = "Middle", .zh = "居中" };
pub const @"edit.on" = Text{ .en = "On", .zh = "开" };
pub const @"edit.position" = Text{ .en = "Position", .zh = "位置" };
pub const @"edit.radius" = Text{ .en = "Corner radius", .zh = "圆角" };
pub const @"edit.redo" = Text{ .en = "Redo", .zh = "重做" };
pub const @"edit.selected_n" = Text{ .en = "{d} items selected", .zh = "已选 {d} 项" };
pub const @"edit.snap_grid" = Text{ .en = "Snap to grid", .zh = "吸附网格" };
pub const @"edit.style" = Text{ .en = "Style", .zh = "样式" };
pub const @"edit.tab_add" = Text{ .en = "+ Add", .zh = "+ 添加" };
pub const @"edit.tab_all" = Text{ .en = "All", .zh = "全部" };
pub const @"edit.tab_desktop" = Text{ .en = "Desktop", .zh = "桌面" };
pub const @"edit.tab_dock" = Text{ .en = "Dock", .zh = "程序坞" };
pub const @"edit.vertical" = Text{ .en = "Vertical", .zh = "纵向" };
pub const @"edit.width" = Text{ .en = "Width", .zh = "宽度" };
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

// ---- key: names of the keys of shell.toml (Desktop Studio, page "All") -----------

pub const @"key.advanced.guide_on_start" = Text{ .en = "Show the guide at start", .zh = "启动时显示指南" };
pub const @"key.advanced.log_enabled" = Text{ .en = "Write a log", .zh = "写入日志" };
pub const @"key.advanced.log_level" = Text{ .en = "Log level", .zh = "日志级别" };
pub const @"key.advanced.log_trace" = Text{ .en = "Trace log", .zh = "跟踪日志" };
pub const @"key.appearance.custom_accent" = Text{ .en = "Custom accent", .zh = "自定义强调色" };
pub const @"key.appearance.custom_bg" = Text{ .en = "Custom background", .zh = "自定义背景色" };
pub const @"key.appearance.custom_card" = Text{ .en = "Custom card color", .zh = "自定义卡片色" };
pub const @"key.appearance.custom_text" = Text{ .en = "Custom text color", .zh = "自定义文字色" };
pub const @"key.appearance.ime_skin" = Text{ .en = "Input method shape", .zh = "输入法外形" };
pub const @"key.bar.capsule_clock" = Text{ .en = "Capsule: clock", .zh = "主胶囊：时钟" };
pub const @"key.bar.capsule_music" = Text{ .en = "Capsule: music", .zh = "主胶囊：音乐" };
pub const @"key.bar.capsule_weather" = Text{ .en = "Capsule: weather", .zh = "主胶囊：天气" };
pub const @"key.bar.capsule_window" = Text{ .en = "Capsule: window title", .zh = "主胶囊：窗口标题" };
pub const @"key.bar.custom_shape" = Text{
    .en = "Custom outline (SVG path)",
    .zh = "自定义轮廓（SVG 路径）",
};
pub const @"key.bar.item_order" = Text{ .en = "Applet order", .zh = "组件顺序" };
pub const @"key.bar.show_desktop" = Text{ .en = "Show Desktop strip", .zh = "显示桌面条" };
pub const @"key.desktop.dynamic_wallpaper" = Text{ .en = "Live wallpaper", .zh = "动态壁纸" };
pub const @"key.desktop.icon_set" = Text{ .en = "Icon set", .zh = "图标集" };
pub const @"key.desktop.terminal" = Text{ .en = "Terminal", .zh = "终端" };
pub const @"key.hyprland.anim_speed" = Text{ .en = "Animation speed", .zh = "动画速度" };
pub const @"key.hyprland.animations" = Text{ .en = "Window animations", .zh = "窗口动画" };
pub const @"key.hyprland.blur_variant" = Text{ .en = "Blur variant", .zh = "模糊类型" };
pub const @"key.hyprland.border_preset" = Text{ .en = "Border color", .zh = "边框配色" };
pub const @"key.hyprland.border_size" = Text{ .en = "Border width", .zh = "边框宽度" };
pub const @"key.hyprland.cursor_follows_focus" = Text{
    .en = "Cursor follows focus",
    .zh = "光标跟随焦点",
};
pub const @"key.hyprland.follow_mouse" = Text{ .en = "Focus follows mouse", .zh = "焦点跟随鼠标" };
pub const @"key.hyprland.gaps_in" = Text{ .en = "Inner gaps", .zh = "窗口间距" };
pub const @"key.hyprland.gaps_out" = Text{ .en = "Outer gaps", .zh = "屏幕边距" };
pub const @"key.hyprland.genie_target" = Text{ .en = "Minimize target", .zh = "最小化目标" };
pub const @"key.hyprland.hymission_enabled" = Text{
    .en = "Hymission overview",
    .zh = "Hymission 总览",
};
pub const @"key.hyprland.inactive_opacity" = Text{
    .en = "Inactive window opacity",
    .zh = "非活动窗口不透明度",
};
pub const @"key.hyprland.kb_repeat_delay" = Text{ .en = "Key repeat delay", .zh = "按键重复延迟" };
pub const @"key.hyprland.kb_repeat_rate" = Text{ .en = "Key repeat rate", .zh = "按键重复速率" };
pub const @"key.hyprland.monitor_scale" = Text{ .en = "Monitor scale", .zh = "显示器缩放" };
pub const @"key.hyprland.monitor_vrr" = Text{ .en = "Variable refresh rate", .zh = "可变刷新率" };
pub const @"key.hyprland.monitors" = Text{ .en = "Monitors", .zh = "显示器" };
pub const @"key.hyprland.mouse_natural_scroll" = Text{
    .en = "Natural scroll (mouse)",
    .zh = "自然滚动（鼠标）",
};
pub const @"key.hyprland.preserve_split" = Text{ .en = "Keep split direction", .zh = "保持分割方向" };
pub const @"key.hyprland.rounding" = Text{ .en = "Window rounding", .zh = "窗口圆角" };
pub const @"key.hyprland.scroll_column_width" = Text{ .en = "Scroll column width", .zh = "滚动列宽" };
pub const @"key.hyprland.scroll_follow_focus" = Text{
    .en = "Scroll follows focus",
    .zh = "滚动跟随焦点",
};
pub const @"key.hyprland.scroll_single_full" = Text{
    .en = "Single window fills the screen",
    .zh = "单窗口铺满屏幕",
};
pub const @"key.hyprland.sensitivity" = Text{ .en = "Pointer sensitivity", .zh = "指针灵敏度" };
pub const @"key.hyprland.shadow" = Text{ .en = "Window shadow", .zh = "窗口阴影" };
pub const @"key.hyprland.shadow_range" = Text{ .en = "Shadow range", .zh = "阴影范围" };
pub const @"key.hyprland.snap" = Text{ .en = "Window snap", .zh = "窗口吸附" };
pub const @"key.hyprland.tile_layout" = Text{ .en = "Tile layout", .zh = "平铺布局" };
pub const @"key.hyprland.touchpad_natural_scroll" = Text{
    .en = "Natural scroll (touchpad)",
    .zh = "自然滚动（触控板）",
};
pub const @"key.ime.osd_enabled" = Text{ .en = "Input method OSD", .zh = "输入法 OSD" };
pub const @"key.ime.overlay" = Text{ .en = "Candidate overlay", .zh = "候选窗覆盖层" };
pub const @"key.ime.scale" = Text{ .en = "Input method scale", .zh = "输入法缩放" };
pub const @"key.launcher.categories" = Text{ .en = "Categories", .zh = "分类" };
pub const @"key.launcher.show_frequent" = Text{ .en = "Show frequent apps", .zh = "显示常用应用" };
pub const @"key.launcher.view" = Text{ .en = "Launcher view", .zh = "启动器视图" };
pub const @"key.lock.lock_after_min" = Text{ .en = "Lock after (minutes)", .zh = "自动锁定（分钟）" };
pub const @"key.lock.screen_off_after_min" = Text{
    .en = "Screen off after (minutes)",
    .zh = "自动熄屏（分钟）",
};
pub const @"key.lock.sharp_wallpaper" = Text{ .en = "Sharp wallpaper", .zh = "清晰壁纸" };
pub const @"key.notifications.dnd" = Text{ .en = "Do not disturb", .zh = "勿扰模式" };
pub const @"key.notifications.timeout_ms" = Text{ .en = "Timeout (ms)", .zh = "显示时长（毫秒）" };
pub const @"key.osd.margin_x" = Text{ .en = "OSD margin X", .zh = "OSD 横向边距" };
pub const @"key.osd.margin_y" = Text{ .en = "OSD margin Y", .zh = "OSD 纵向边距" };
pub const @"key.power.hold_ms" = Text{ .en = "Hold time (ms)", .zh = "长按时长（毫秒）" };
pub const @"key.power.mode" = Text{ .en = "Power confirmation", .zh = "电源确认方式" };
pub const @"key.profile.github" = Text{ .en = "GitHub", .zh = "GitHub" };
pub const @"key.resources.absolute_values" = Text{ .en = "Absolute values", .zh = "显示绝对值" };
pub const @"key.resources.command" = Text{ .en = "Monitor command", .zh = "系统监视器命令" };
pub const @"key.resources.opener" = Text{ .en = "Open with", .zh = "打开方式" };
pub const @"key.resources.show_gpu" = Text{ .en = "Show GPU", .zh = "显示 GPU" };
pub const @"key.resources.show_vram" = Text{ .en = "Show VRAM", .zh = "显示显存" };
pub const @"key.resources.usage_bars" = Text{ .en = "Usage bars", .zh = "用量条" };
pub const @"key.sound.osd_enabled" = Text{ .en = "Volume OSD", .zh = "音量 OSD" };
pub const @"key.switcher.search" = Text{ .en = "Search in the switcher", .zh = "切换器搜索" };
pub const @"key.switcher.window_snap" = Text{ .en = "Snap to window", .zh = "吸附到窗口" };
pub const @"key.tiling.mode" = Text{ .en = "Layout mode", .zh = "布局模式" };
pub const @"key.tiling.workspace_names" = Text{ .en = "Workspace names", .zh = "工作区名称" };
pub const @"key.tiling.ws_modes" = Text{ .en = "Workspace modes", .zh = "工作区模式" };
pub const @"key.widgets.items" = Text{ .en = "Widgets", .zh = "小组件" };

// ---- val: names of the values of the keys of shell.toml ---------------------------

pub const @"val.accent" = Text{ .en = "Accent", .zh = "强调色" };
pub const @"val.acrylic" = Text{ .en = "Acrylic", .zh = "亚克力" };
pub const @"val.amber" = Text{ .en = "Amber", .zh = "琥珀" };
pub const @"val.bar" = Text{ .en = "Bar", .zh = "顶栏" };
pub const @"val.blue" = Text{ .en = "Blue", .zh = "蓝色" };
pub const @"val.calm" = Text{ .en = "Calm", .zh = "舒缓" };
pub const @"val.chevron" = Text{ .en = "Chevron", .zh = "箭头" };
pub const @"val.combo" = Text{ .en = "Combo", .zh = "组合" };
pub const @"val.command" = Text{ .en = "Command", .zh = "命令" };
pub const @"val.confirm" = Text{ .en = "Confirm", .zh = "确认" };
pub const @"val.cover_flow" = Text{ .en = "Cover Flow", .zh = "封面流" };
pub const @"val.cyan" = Text{ .en = "Cyan", .zh = "青色" };
pub const @"val.diamond" = Text{ .en = "Diamond", .zh = "菱形" };
pub const @"val.dock" = Text{ .en = "Dock", .zh = "程序坞" };
pub const @"val.dwindle" = Text{ .en = "Dwindle", .zh = "螺旋" };
pub const @"val.emerald" = Text{ .en = "Emerald", .zh = "翠绿" };
pub const @"val.en" = Text{ .en = "English", .zh = "English" };
pub const @"val.fast" = Text{ .en = "Fast", .zh = "快速" };
pub const @"val.flip" = Text{ .en = "Flip", .zh = "翻转" };
pub const @"val.float" = Text{ .en = "Float", .zh = "浮动" };
pub const @"val.follow" = Text{ .en = "Follow", .zh = "跟随" };
pub const @"val.hold" = Text{ .en = "Hold", .zh = "长按" };
pub const @"val.indigo" = Text{ .en = "Indigo", .zh = "靛蓝" };
pub const @"val.instant" = Text{ .en = "Instant", .zh = "立即" };
pub const @"val.keep" = Text{ .en = "Keep", .zh = "保持" };
pub const @"val.large" = Text{ .en = "Large", .zh = "大" };
pub const @"val.master" = Text{ .en = "Master", .zh = "主从" };
pub const @"val.medium" = Text{ .en = "Medium", .zh = "中" };
pub const @"val.mirror" = Text{ .en = "Mirror", .zh = "镜像" };
pub const @"val.mtime" = Text{ .en = "Date", .zh = "修改时间" };
pub const @"val.name" = Text{ .en = "Name", .zh = "名称" };
pub const @"val.niri" = Text{ .en = "Niri", .zh = "Niri" };
pub const @"val.normal" = Text{ .en = "Normal", .zh = "标准" };
pub const @"val.notch" = Text{ .en = "Notch", .zh = "切角" };
pub const @"val.overlap" = Text{ .en = "When covered", .zh = "被遮挡时" };
pub const @"val.parallelogram" = Text{ .en = "Parallelogram", .zh = "平行四边形" };
pub const @"val.purple" = Text{ .en = "Purple", .zh = "紫色" };
pub const @"val.rose" = Text{ .en = "Rose", .zh = "玫瑰" };
pub const @"val.rotate" = Text{ .en = "Rotate", .zh = "旋转" };
pub const @"val.sand" = Text{ .en = "Sand", .zh = "沙色" };
pub const @"val.scroll" = Text{ .en = "Scroll", .zh = "滚动" };
pub const @"val.shift" = Text{ .en = "Shift", .zh = "平移" };
pub const @"val.size" = Text{ .en = "Size", .zh = "大小" };
pub const @"val.small" = Text{ .en = "Small", .zh = "小" };
pub const @"val.smart" = Text{ .en = "Smart", .zh = "智能" };
pub const @"val.standard" = Text{ .en = "Standard", .zh = "标准" };
pub const @"val.tile" = Text{ .en = "Tile", .zh = "平铺" };
pub const @"val.umbriel" = Text{ .en = "Umbriel", .zh = "Umbriel" };
pub const @"val.zh" = Text{ .en = "中文", .zh = "中文" };

pub const @"val.err" = Text{ .en = "Errors", .zh = "错误" };
pub const @"val.warn" = Text{ .en = "Warnings", .zh = "警告" };
pub const @"val.info" = Text{ .en = "Info", .zh = "信息" };
pub const @"val.debug" = Text{ .en = "Debug", .zh = "调试" };
pub const @"val.top_left" = Text{ .en = "Top Left", .zh = "上左" };
pub const @"val.top_center" = Text{ .en = "Top Center", .zh = "上中" };
pub const @"val.top_right" = Text{ .en = "Top Right", .zh = "上右" };
pub const @"val.center_left" = Text{ .en = "Center Left", .zh = "中左" };
pub const @"val.center_right" = Text{ .en = "Center Right", .zh = "中右" };
pub const @"val.bottom_left" = Text{ .en = "Bottom Left", .zh = "下左" };
pub const @"val.bottom_center" = Text{ .en = "Bottom Center", .zh = "下中" };
pub const @"val.bottom_right" = Text{ .en = "Bottom Right", .zh = "下右" };

// ---- sec: names of the sections of shell.toml -------------------------------------

pub const @"sec.advanced" = Text{ .en = "Advanced", .zh = "高级" };
pub const @"sec.appearance" = Text{ .en = "Appearance", .zh = "外观" };
pub const @"sec.bar" = Text{ .en = "Bar", .zh = "顶栏" };
pub const @"sec.desktop" = Text{ .en = "Desktop", .zh = "桌面" };
pub const @"sec.dock" = Text{ .en = "Dock", .zh = "程序坞" };
pub const @"sec.hyprland" = Text{ .en = "Windows", .zh = "窗口" };
pub const @"sec.ime" = Text{ .en = "Input method", .zh = "输入法" };
pub const @"sec.launcher" = Text{ .en = "Launcher", .zh = "启动器" };
pub const @"sec.lock" = Text{ .en = "Lock", .zh = "锁屏" };
pub const @"sec.notifications" = Text{ .en = "Notifications", .zh = "通知" };
pub const @"sec.osd" = Text{ .en = "OSD", .zh = "OSD" };
pub const @"sec.power" = Text{ .en = "Power", .zh = "电源" };
pub const @"sec.profile" = Text{ .en = "Profile", .zh = "个人资料" };
pub const @"sec.resources" = Text{ .en = "Resources", .zh = "系统资源" };
pub const @"sec.sound" = Text{ .en = "Sound", .zh = "声音" };
pub const @"sec.switcher" = Text{ .en = "Switcher", .zh = "切换器" };
pub const @"sec.tiling" = Text{ .en = "Tiling", .zh = "平铺" };
pub const @"sec.widgets" = Text{ .en = "Widgets", .zh = "小组件" };
