// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! UI text of the Shortcuts page of the settings program (plugins/hyprland/settings_keys.zig):
//! English and Chinese side by side. Keys are "shortcuts.<item>" in code.
//! Rules (src/core/i18n.zig checks them when the code compiles):
//! - Every entry has en and zh.
//! - All languages use the same placeholders.
//! Keep the entries sorted by key.
const Text = @import("../core/i18n.zig").Text;

pub const action = Text{ .en = "Action", .zh = "动作" };
pub const action_hint = Text{
    .en = "A command, or a Lua action such as hl.dsp.window.close()",
    .zh = "命令，或 Lua 动作，例如 hl.dsp.window.close()",
};
pub const action_same = Text{
    .en = "Keep the current action",
    .zh = "保留当前动作",
};
pub const add = Text{ .en = "Add", .zh = "添加" };
pub const add_title = Text{ .en = "New shortcut", .zh = "新建快捷键" };
pub const applied = Text{
    .en = "Saved and applied to Hyprland",
    .zh = "已保存并应用到 Hyprland",
};
pub const cancel = Text{ .en = "Cancel", .zh = "取消" };
pub const changed = Text{ .en = "Changed", .zh = "已修改" };
pub const combo = Text{ .en = "Keys", .zh = "按键" };
pub const combo_hint = Text{
    .en = "Example: SUPER + SHIFT + T",
    .zh = "示例：SUPER + SHIFT + T",
};
pub const conflict = Text{ .en = "Conflict", .zh = "冲突" };
pub const count = Text{
    .en = "{d} shortcuts, {d} conflicts",
    .zh = "{d} 个快捷键，{d} 个冲突",
};
pub const delete = Text{ .en = "Delete", .zh = "删除" };
pub const delete_all = Text{ .en = "Delete all", .zh = "一键删除" };
pub const disable = Text{ .en = "Disable", .zh = "停用" };
pub const disabled = Text{ .en = "Disabled", .zh = "已停用" };
pub const edit = Text{ .en = "Edit", .zh = "编辑" };
pub const edit_title = Text{ .en = "Edit shortcut", .zh = "编辑快捷键" };
pub const enable = Text{ .en = "Enable", .zh = "启用" };
pub const file = Text{ .en = "Shortcut file", .zh = "快捷键文件" };
pub const local_action = Text{
    .en = "The action uses a local Lua function. Enter a new action to use other keys.",
    .zh = "此动作使用本地 Lua 函数。要换用其他按键，请输入新动作。",
};
pub const lua_function = Text{ .en = "Lua function", .zh = "Lua 函数" };
pub const need_action = Text{ .en = "Enter an action", .zh = "请输入动作" };
pub const need_combo = Text{ .en = "Enter the keys", .zh = "请输入按键" };
pub const no_config = Text{
    .en = "No Hyprland Lua configuration found",
    .zh = "未找到 Hyprland Lua 配置",
};
pub const no_socket = Text{
    .en = "Saved (no connection to the Hyprland socket)",
    .zh = "已保存（未连接 Hyprland 套接字）",
};
pub const none = Text{ .en = "No shortcuts found", .zh = "没有找到快捷键" };
pub const not_loaded = Text{
    .en = "The configuration does not load the shortcut file yet",
    .zh = "当前配置尚未加载快捷键文件",
};
pub const record = Text{ .en = "Record", .zh = "录制" };
pub const recording = Text{ .en = "Press keys", .zh = "请按键" };
pub const reload = Text{ .en = "Reload", .zh = "重新读取" };
pub const replaces = Text{
    .en = "Saving replaces the current bind: {s}",
    .zh = "保存后将替换现有快捷键：{s}",
};
pub const reset = Text{ .en = "Reset", .zh = "还原" };
pub const restore_all = Text{ .en = "Restore defaults", .zh = "恢复默认" };
pub const save = Text{ .en = "Save", .zh = "保存" };
pub const search = Text{ .en = "Search", .zh = "搜索" };
pub const search_hint = Text{
    .en = "Keys, action or file",
    .zh = "按键、动作或文件",
};
pub const title = Text{ .en = "Shortcuts", .zh = "快捷键" };
pub const write_failed = Text{
    .en = "Cannot write the shortcut file",
    .zh = "无法写入快捷键文件",
};
