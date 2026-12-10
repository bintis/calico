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
pub const @"col.memory" = Text{ .en = "Memory", .zh = "内存" };
pub const @"col.io_read" = Text{ .en = "Read", .zh = "读取量" };
pub const @"col.io_write" = Text{ .en = "Written", .zh = "写入量" };
pub const @"col.name" = Text{ .en = "Name", .zh = "名称" };
pub const @"col.pid" = Text{ .en = "PID", .zh = "PID" };
pub const @"col.ppid" = Text{ .en = "Parent PID", .zh = "父进程 PID" };
pub const @"col.processes" = Text{ .en = "Processes", .zh = "进程数" };
pub const @"col.publisher" = Text{ .en = "Publisher", .zh = "发布者" };
pub const @"col.status" = Text{ .en = "Status", .zh = "状态" };
pub const @"col.threads" = Text{ .en = "Threads", .zh = "线程" };
pub const @"col.type" = Text{ .en = "Type", .zh = "类型" };
pub const @"col.user" = Text{ .en = "User name", .zh = "用户名" };
pub const @"col.vram" = Text{ .en = "VRAM", .zh = "显存" };

// ---- detail: labels of the process information panel --------------------------

// ---- group: the sections of the Processes page --------------------------------
pub const @"group.apps" = Text{ .en = "Apps", .zh = "应用" };
pub const @"group.background" = Text{ .en = "Background processes", .zh = "后台进程" };
pub const @"group.system" = Text{ .en = "System processes", .zh = "系统进程" };

// ---- menu: the process context menu -------------------------------------------
pub const @"menu.copy" = Text{ .en = "Copy", .zh = "复制" };
pub const @"menu.end_task" = Text{ .en = "End task", .zh = "结束任务" };
pub const @"menu.end_tree" = Text{ .en = "End process tree", .zh = "结束进程树" };
pub const @"menu.go_details" = Text{ .en = "Go to details", .zh = "转到详细信息" };
pub const @"menu.graph_change" = Text{ .en = "Change graph to", .zh = "将图形更改为" };
pub const @"menu.graph_kernel" = Text{ .en = "Show kernel times", .zh = "显示内核时间" };
pub const @"menu.graph_overall" = Text{ .en = "Overall utilization", .zh = "总体利用率" };
pub const @"menu.open_location" = Text{ .en = "Open file location", .zh = "打开文件所在的位置" };
pub const @"menu.priority" = Text{ .en = "Set priority", .zh = "设置优先级" };
pub const @"col.nice" = Text{ .en = "Nice", .zh = "Nice" };
pub const @"col.choose" = Text{ .en = "Select columns", .zh = "选择列" };
pub const @"menu.properties" = Text{ .en = "Properties", .zh = "属性" };
pub const @"insp.pid" = Text{ .en = "PID", .zh = "PID" };
pub const @"insp.ppid" = Text{ .en = "Parent PID", .zh = "父进程 PID" };
pub const @"insp.user" = Text{ .en = "User", .zh = "用户" };
pub const @"insp.status" = Text{ .en = "Status", .zh = "状态" };
pub const @"insp.threads" = Text{ .en = "Threads", .zh = "线程" };
pub const @"insp.memory" = Text{ .en = "Memory", .zh = "内存" };
pub const @"insp.vmem" = Text{ .en = "Virtual memory", .zh = "虚拟内存" };
pub const @"insp.cpu" = Text{ .en = "CPU", .zh = "CPU" };
pub const @"insp.nice" = Text{ .en = "Nice", .zh = "Nice" };
pub const @"insp.started" = Text{ .en = "Started", .zh = "启动时间" };
pub const @"insp.cmdline" = Text{ .en = "Command line", .zh = "命令行" };
pub const @"insp.exe" = Text{ .en = "Executable", .zh = "可执行文件" };
pub const @"insp.none" = Text{ .en = "Select a process.", .zh = "选择一个进程。" };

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
pub const @"history.empty" = Text{ .en = "No usage yet", .zh = "暂无使用记录" };
pub const @"history.reset" = Text{ .en = "Delete usage history", .zh = "删除使用记录" };

// ---- misc: shared small texts -------------------------------------------------
pub const @"misc.end_task" = Text{ .en = "End task", .zh = "结束任务" };
pub const @"misc.end_task_arm" = Text{ .en = "Click again to end", .zh = "再次点击确认结束" };
pub const @"misc.end_denied" = Text{
    .en = "Access denied: this process belongs to another user",
    .zh = "访问被拒绝：该进程属于其他用户",
};
pub const @"misc.loading" = Text{ .en = "Loading…", .zh = "正在加载…" };
pub const @"misc.na" = Text{ .en = "—", .zh = "—" };
pub const @"misc.processes" = Text{ .en = "Processes", .zh = "进程" };
pub const @"misc.prio_denied" = Text{
    .en = "Access denied: a higher priority needs root",
    .zh = "访问被拒绝：提高优先级需要 root 权限",
};
pub const @"misc.run_task_hint" = Text{
    .en = "Type a command, Enter runs it",
    .zh = "输入命令，回车运行",
};
pub const @"misc.threads" = Text{ .en = "Threads", .zh = "线程" };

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
pub const @"perf.available" = Text{ .en = "Available", .zh = "可用" };
pub const @"perf.cores" = Text{ .en = "Logical processors", .zh = "逻辑处理器" };
pub const @"perf.in_use" = Text{ .en = "In use", .zh = "已使用" };
pub const @"perf.memory_use" = Text{ .en = "Memory usage", .zh = "内存使用量" };
pub const @"perf.power" = Text{ .en = "Power", .zh = "功耗" };
pub const @"perf.seconds" = Text{ .en = "{d} seconds", .zh = "{d} 秒" };
pub const @"perf.throughput" = Text{ .en = "Throughput", .zh = "吞吐量" };
pub const @"perf.cpu" = Text{ .en = "CPU", .zh = "CPU" };
pub const @"perf.disk" = Text{ .en = "Disk", .zh = "磁盘" };
pub const @"perf.gpu" = Text{ .en = "GPU", .zh = "GPU" };
pub const @"perf.load_avg" = Text{ .en = "Load average", .zh = "平均负载" };
pub const @"perf.memory" = Text{ .en = "Memory", .zh = "内存" };
pub const @"perf.network" = Text{ .en = "Network", .zh = "网络" };
pub const @"perf.read" = Text{ .en = "Read", .zh = "读取" };
pub const @"perf.receive" = Text{ .en = "Receive", .zh = "接收" };
pub const @"perf.root_full" = Text{ .en = "Root volume", .zh = "根分区" };
pub const @"perf.send" = Text{ .en = "Send", .zh = "发送" };
pub const @"perf.swap" = Text{ .en = "Swap", .zh = "交换空间" };
pub const @"perf.temp" = Text{ .en = "Temperature", .zh = "温度" };
pub const @"perf.up_time" = Text{ .en = "Up time", .zh = "正常运行时间" };
pub const @"perf.utilization" = Text{ .en = "Utilization", .zh = "利用率" };
pub const @"perf.vram" = Text{ .en = "GPU memory", .zh = "显存" };
pub const @"perf.write" = Text{ .en = "Write", .zh = "写入" };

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
pub const @"startup.user_item" = Text{ .en = "User", .zh = "用户" };
pub const @"startup.system_item" = Text{ .en = "System", .zh = "系统" };

// ---- state: process states -----------------------------------------------------
pub const @"state.dead" = Text{ .en = "Dead", .zh = "已终止" };
pub const @"state.disk_sleep" = Text{ .en = "Waiting for disk", .zh = "等待磁盘" };
pub const @"state.idle" = Text{ .en = "Idle", .zh = "空闲" };
pub const @"state.running" = Text{ .en = "Running", .zh = "正在运行" };
pub const @"state.sleeping" = Text{ .en = "Sleeping", .zh = "休眠" };
pub const @"state.stopped" = Text{ .en = "Stopped", .zh = "已停止" };
pub const @"state.zombie" = Text{ .en = "Zombie", .zh = "僵尸" };

// ---- status: bottom status bar -------------------------------------------------
pub const @"status.uptime" = Text{ .en = "Up time {s}", .zh = "正常运行时间 {s}" };
pub const @"status.conns" = Text{ .en = "{d} connections", .zh = "{d} 个连接" };
pub const @"status.procs" = Text{
    .en = "{d} processes  ·  {d} threads",
    .zh = "{d} 个进程  ·  {d} 个线程",
};
pub const @"status.services" = Text{ .en = "{d} services", .zh = "{d} 个服务" };
pub const @"status.startups" = Text{ .en = "{d} startup apps", .zh = "{d} 个启动应用" };

// ---- users: users page ---------------------------------------------------------

// ---- window: title -------------------------------------------------------------
pub const @"window.title" = Text{ .en = "Task Manager", .zh = "任务管理器" };

// ---- nav footer: the pinned entries at the bottom of the rail -------------------
pub const @"nav.connections" = Text{ .en = "Connections", .zh = "连接" };
pub const @"nav.settings" = Text{ .en = "Settings", .zh = "设置" };
pub const @"nav.run_new_task" = Text{ .en = "Run new task", .zh = "运行新任务" };

// ---- search: the search box of the title bar ------------------------------------
pub const @"search.placeholder" = Text{
    .en = "Type a name, publisher, or PID",
    .zh = "键入名称、发布者或 PID 以搜索",
};
pub const @"search.none" = Text{ .en = "No match", .zh = "没有匹配项" };

// ---- run: the "Create new task" dialog -----------------------------------------
pub const @"run.title" = Text{ .en = "Create new task", .zh = "创建新任务" };
pub const @"run.hint" = Text{
    .en = "Type the command line of a program, Enter runs it.",
    .zh = "键入程序的命令行，回车运行。",
};
pub const @"run.ok" = Text{ .en = "OK", .zh = "确定" };
pub const @"run.cancel" = Text{ .en = "Cancel", .zh = "取消" };
pub const @"run.failed" = Text{
    .en = "Could not start the command",
    .zh = "无法启动该命令",
};

// ---- settings: the settings page ------------------------------------------------
pub const @"settings.title" = Text{ .en = "Settings", .zh = "设置" };
pub const @"settings.speed" = Text{ .en = "Update speed", .zh = "更新速度" };
pub const @"settings.speed.high" = Text{ .en = "High (0.5 s)", .zh = "高 (0.5 秒)" };
pub const @"settings.speed.normal" = Text{ .en = "Normal (1 s)", .zh = "正常 (1 秒)" };
pub const @"settings.speed.low" = Text{ .en = "Low (2 s)", .zh = "低 (2 秒)" };
pub const @"settings.speed.paused" = Text{ .en = "Paused", .zh = "已暂停" };
pub const @"settings.theme_note" = Text{
    .en = "The theme and the language follow the shell settings.",
    .zh = "主题与语言跟随 shell 设置。",
};
pub const @"settings.keys" = Text{ .en = "Keyboard shortcuts", .zh = "键盘快捷键" };
pub const @"settings.key.refresh" = Text{ .en = "Refresh now", .zh = "立即刷新" };
pub const @"settings.key.search" = Text{ .en = "Focus the search box", .zh = "聚焦搜索框" };
pub const @"settings.key.run" = Text{ .en = "Run new task", .zh = "运行新任务" };
pub const @"settings.key.pause" = Text{ .en = "Pause / resume updates", .zh = "暂停 / 恢复更新" };
pub const @"settings.key.end" = Text{ .en = "End the selected task", .zh = "结束所选任务" };
pub const @"settings.key.fold" = Text{ .en = "Collapse / expand the row", .zh = "折叠 / 展开所选行" };
pub const @"settings.key.hold" = Text{
    .en = "Hold: keep the order of the rows",
    .zh = "按住：保持行的顺序",
};
pub const @"settings.key.inspect" = Text{ .en = "Show the properties", .zh = "显示属性" };
pub const @"settings.key.move" = Text{ .en = "Move the selection", .zh = "移动所选行" };

// ---- conn: connections page ------------------------------------------------------
pub const @"conn.proto" = Text{ .en = "Protocol", .zh = "协议" };
pub const @"conn.local" = Text{ .en = "Local address", .zh = "本地地址" };
pub const @"conn.remote" = Text{ .en = "Remote address", .zh = "远程地址" };
pub const @"conn.process" = Text{ .en = "Process", .zh = "进程" };
pub const @"conn.empty" = Text{
    .en = "No connections right now",
    .zh = "当前没有连接",
};
pub const @"conn.other_user" = Text{ .en = "Other user", .zh = "其他用户" };
pub const @"conn.established" = Text{ .en = "Established", .zh = "已建立" };
pub const @"conn.listen" = Text{ .en = "Listening", .zh = "监听" };
pub const @"conn.time_wait" = Text{ .en = "Time wait", .zh = "等待超时" };
pub const @"conn.close_wait" = Text{ .en = "Close wait", .zh = "等待关闭" };
pub const @"conn.syn_sent" = Text{ .en = "SYN sent", .zh = "已发送 SYN" };
pub const @"conn.syn_recv" = Text{ .en = "SYN received", .zh = "已收到 SYN" };
pub const @"conn.fin_wait" = Text{ .en = "FIN wait", .zh = "等待结束" };
pub const @"conn.last_ack" = Text{ .en = "Last ACK", .zh = "最后确认" };
pub const @"conn.closing" = Text{ .en = "Closing", .zh = "关闭中" };
pub const @"conn.unconnected" = Text{ .en = "Unconnected", .zh = "未连接" };

// ---- perf extras -----------------------------------------------------------------
pub const @"perf.total_util" = Text{ .en = "Total utilization", .zh = "总利用率" };
pub const @"perf.percent" = Text{ .en = "% Utilization", .zh = "% 利用率" };
pub const @"perf.percent_over" = Text{
    .en = "% Utilization over {d} seconds",
    .zh = "{d} 秒内的 % 利用率",
};
pub const @"perf.kernel_time" = Text{ .en = "Kernel time", .zh = "内核时间" };
pub const @"perf.speed" = Text{ .en = "Speed", .zh = "速度" };

// ---- misc extras ------------------------------------------------------------------
pub const @"misc.paused" = Text{ .en = "Updates paused", .zh = "更新已暂停" };
