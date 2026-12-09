// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! UI text of the taskmgr plugin (plugins/taskmgr/): English and Chinese side
//! by side. Keys are "taskmgr.<area>.<item>" in code: i18n.t("taskmgr.<area>.<item>").
//! Rules (shell/src/core/i18n.zig checks them when the code compiles):
//! - Every entry has en and zh.
//! - All languages use the same placeholders.
//! Keep the entries sorted by key inside each area.
const Text = @import("../core/i18n.zig").Text;

// ---- col: table column headers ------------------------------------------------
pub const @"col.cpu" = Text{ .en = "CPU", .zh = "CPU" };
pub const @"col.cpu_time" = Text{ .en = "CPU time", .zh = "CPU 时间" };
pub const @"col.disk" = Text{ .en = "Disk", .zh = "磁盘" };
pub const @"col.gpu" = Text{ .en = "GPU", .zh = "GPU" };
pub const @"col.impact" = Text{ .en = "Startup impact", .zh = "启动影响" };
pub const @"col.memory" = Text{ .en = "Memory", .zh = "内存" };
pub const @"col.name" = Text{ .en = "Name", .zh = "名称" };
pub const @"col.pid" = Text{ .en = "PID", .zh = "PID" };
pub const @"col.ppid" = Text{ .en = "Parent PID", .zh = "父进程 PID" };
pub const @"col.publisher" = Text{ .en = "Publisher", .zh = "发布者" };
pub const @"col.sessions" = Text{ .en = "Sessions", .zh = "会话" };
pub const @"col.state" = Text{ .en = "State", .zh = "状态" };
pub const @"col.status" = Text{ .en = "Status", .zh = "状态" };
pub const @"col.threads" = Text{ .en = "Threads", .zh = "线程" };
pub const @"col.type" = Text{ .en = "Type", .zh = "类型" };
pub const @"col.user" = Text{ .en = "User name", .zh = "用户名" };
pub const @"col.vram" = Text{ .en = "VRAM", .zh = "显存" };

// ---- detail: labels of the process information panel --------------------------
pub const @"detail.executable" = Text{ .en = "Executable", .zh = "可执行文件" };
pub const @"detail.io_read" = Text{ .en = "I/O read", .zh = "I/O 读取" };
pub const @"detail.io_write" = Text{ .en = "I/O write", .zh = "I/O 写入" };
pub const @"detail.nice" = Text{ .en = "Nice", .zh = "Nice 值" };
pub const @"detail.started" = Text{ .en = "Started", .zh = "启动时间" };
pub const @"detail.vmem" = Text{ .en = "Virtual memory", .zh = "虚拟内存" };

// ---- group: the sections of the Processes page --------------------------------
pub const @"group.apps" = Text{ .en = "Apps", .zh = "应用" };
pub const @"group.background" = Text{ .en = "Background processes", .zh = "后台进程" };

// ---- menu: the process context menu -------------------------------------------
pub const @"menu.copy" = Text{ .en = "Copy", .zh = "复制" };
pub const @"menu.end_task" = Text{ .en = "End task", .zh = "结束任务" };
pub const @"menu.end_tree" = Text{ .en = "End process tree", .zh = "结束进程树" };
pub const @"menu.go_details" = Text{ .en = "Go to details", .zh = "转到详细信息" };
pub const @"menu.open_location" = Text{ .en = "Open file location", .zh = "打开文件所在的位置" };
pub const @"menu.priority" = Text{ .en = "Set priority", .zh = "设置优先级" };
pub const @"svc.copy" = Text{ .en = "Copy name", .zh = "复制名称" };
pub const @"svc.restart" = Text{ .en = "Restart", .zh = "重新启动" };
pub const @"svc.start" = Text{ .en = "Start", .zh = "启动" };
pub const @"svc.stop" = Text{ .en = "Stop", .zh = "停止" };

// ---- prio: the priority submenu -----------------------------------------------
pub const @"prio.above" = Text{ .en = "Above normal", .zh = "高于正常" };
pub const @"prio.below" = Text{ .en = "Below normal", .zh = "低于正常" };
pub const @"prio.high" = Text{ .en = "High", .zh = "高" };
pub const @"prio.idle" = Text{ .en = "Idle", .zh = "空闲" };
pub const @"prio.normal" = Text{ .en = "Normal", .zh = "正常" };

// ---- history: app history page ------------------------------------------------
pub const @"history.hint" = Text{
    .en = "Resource use since this window opened",
    .zh = "自本窗口打开以来的资源占用",
};
pub const @"history.reset" = Text{ .en = "Delete usage history", .zh = "删除使用记录" };

// ---- misc: shared small texts -------------------------------------------------
pub const @"misc.end_task" = Text{ .en = "End task", .zh = "结束任务" };
pub const @"misc.end_task_arm" = Text{ .en = "Click again to end", .zh = "再次点击确认结束" };
pub const @"misc.na" = Text{ .en = "—", .zh = "—" };
pub const @"misc.processes" = Text{ .en = "Processes", .zh = "进程" };
pub const @"misc.prio_denied" = Text{
    .en = "Access denied: a lower nice value needs root",
    .zh = "访问被拒绝：更低的 nice 值需要 root",
};
pub const @"misc.run_task" = Text{ .en = "Run new task", .zh = "运行新任务" };
pub const @"misc.run_task_hint" = Text{
    .en = "Type a command, Enter runs it",
    .zh = "输入命令，回车运行",
};
pub const @"misc.search" = Text{ .en = "Type to filter", .zh = "输入以筛选" };
pub const @"misc.threads" = Text{ .en = "Threads", .zh = "线程" };
pub const @"misc.users" = Text{ .en = "Users", .zh = "用户" };

// ---- nav: left navigation rail ------------------------------------------------
pub const @"nav.app_history" = Text{ .en = "App history", .zh = "应用历史记录" };
pub const @"nav.details" = Text{ .en = "Details", .zh = "详细信息" };
pub const @"nav.performance" = Text{ .en = "Performance", .zh = "性能" };
pub const @"nav.processes" = Text{ .en = "Processes", .zh = "进程" };
pub const @"nav.services" = Text{ .en = "Services", .zh = "服务" };
pub const @"nav.startup" = Text{ .en = "Startup apps", .zh = "启动应用" };
pub const @"nav.users" = Text{ .en = "Users", .zh = "用户" };

// ---- perf: performance page ----------------------------------------------------
pub const @"perf.cached" = Text{ .en = "Cached", .zh = "已缓存" };
pub const @"perf.cpu" = Text{ .en = "CPU", .zh = "CPU" };
pub const @"perf.disk" = Text{ .en = "Disk", .zh = "磁盘" };
pub const @"perf.gpu" = Text{ .en = "GPU", .zh = "GPU" };
pub const @"perf.handles" = Text{ .en = "Processes", .zh = "进程数" };
pub const @"perf.load_avg" = Text{ .en = "Load average", .zh = "平均负载" };
pub const @"perf.memory" = Text{ .en = "Memory", .zh = "内存" };
pub const @"perf.model" = Text{ .en = "Model", .zh = "型号" };
pub const @"perf.network" = Text{ .en = "Network", .zh = "网络" };
pub const @"perf.of_max" = Text{ .en = "of {s}", .zh = "共 {s}" };
pub const @"perf.read" = Text{ .en = "Read speed", .zh = "读取速度" };
pub const @"perf.receive" = Text{ .en = "Receive", .zh = "接收" };
pub const @"perf.root_full" = Text{ .en = "Root volume full", .zh = "根卷使用率" };
pub const @"perf.send" = Text{ .en = "Send", .zh = "发送" };
pub const @"perf.swap" = Text{ .en = "Swap", .zh = "交换空间" };
pub const @"perf.temp" = Text{ .en = "Temperature", .zh = "温度" };
pub const @"perf.up_time" = Text{ .en = "Up time", .zh = "正常运行时间" };
pub const @"perf.utilization" = Text{ .en = "% Utilization", .zh = "利用率 %" };
pub const @"perf.vram" = Text{ .en = "VRAM", .zh = "显存" };
pub const @"perf.write" = Text{ .en = "Write speed", .zh = "写入速度" };

// ---- services: services page ---------------------------------------------------
pub const @"services.empty" = Text{
    .en = "No service manager found (systemd or runit)",
    .zh = "未找到服务管理器（systemd 或 runit）",
};
pub const @"services.running" = Text{ .en = "Running", .zh = "正在运行" };
pub const @"services.stopped" = Text{ .en = "Stopped", .zh = "已停止" };

// ---- startup: startup apps page ------------------------------------------------
pub const @"startup.disabled" = Text{ .en = "Disabled", .zh = "已禁用" };
pub const @"startup.enabled" = Text{ .en = "Enabled", .zh = "已启用" };
pub const @"startup.empty" = Text{ .en = "No startup apps", .zh = "没有启动应用" };
pub const @"startup.high" = Text{ .en = "High", .zh = "高" };
pub const @"startup.low" = Text{ .en = "Low", .zh = "低" };
pub const @"startup.medium" = Text{ .en = "Medium", .zh = "中" };
pub const @"startup.toggle" = Text{ .en = "Disable", .zh = "禁用" };
pub const @"startup.toggle_on" = Text{ .en = "Enable", .zh = "启用" };
pub const @"startup.user_item" = Text{ .en = "User", .zh = "用户" };
pub const @"startup.system_item" = Text{ .en = "System", .zh = "系统" };

// ---- state: process states -----------------------------------------------------
pub const @"state.dead" = Text{ .en = "Dead", .zh = "已终止" };
pub const @"state.idle" = Text{ .en = "Idle", .zh = "空闲" };
pub const @"state.running" = Text{ .en = "Running", .zh = "正在运行" };
pub const @"state.sleeping" = Text{ .en = "Sleeping", .zh = "睡眠" };
pub const @"state.stopped" = Text{ .en = "Stopped", .zh = "已停止" };
pub const @"state.zombie" = Text{ .en = "Zombie", .zh = "僵尸" };

// ---- status: bottom status bar -------------------------------------------------
pub const @"status.uptime" = Text{ .en = "Up time {s}", .zh = "正常运行时间 {s}" };
pub const @"status.users" = Text{ .en = "{d} users", .zh = "{d} 个用户" };

// ---- users: users page ---------------------------------------------------------
pub const @"users.self" = Text{ .en = "This user", .zh = "当前用户" };
pub const @"users.signout_na" = Text{
    .en = "Resource use of the processes of each user",
    .zh = "每个用户的进程资源占用",
};

// ---- window: title -------------------------------------------------------------
pub const @"window.title" = Text{ .en = "Task Manager", .zh = "任务管理器" };
