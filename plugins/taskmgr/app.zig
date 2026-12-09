// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The state of the task manager window: the current page, the last sample
//! of the monitor, the sort and filter of each table, the selection, and the
//! end-task confirmation. The view (view.zig) renders this state; events
//! mutate it. Data collection is monitor.zig; this file owns no file I/O
//! beyond the smaller page scans of extras.zig.
const std = @import("std");
const shell = @import("shell");
const linux = std.os.linux;
const stats = shell.stats;
const monitor = @import("monitor.zig");
const extras = @import("extras.zig");

pub const Page = enum(u8) {
    processes,
    performance,
    app_history,
    startup,
    users,
    details,
    services,

    pub fn count() usize {
        return @typeInfo(Page).@"enum".field_names.len;
    }
};

pub const PerfResource = enum(u8) { cpu, memory, disk, network, gpu };

/// The sort keys of the two process tables (Processes and Details). The column
/// index of a table row maps to a key of this enum; see sortKeyOf.
pub const SortKey = enum(u8) { name, status, cpu, memory, disk, gpu, pid, user, threads, ppid };

/// The sort key of the column at index `idx` of the Processes table or the
/// Details table. A column without sorting (the end-task cell) has no key.
pub fn sortKeyOf(details: bool, idx: usize) ?SortKey {
    if (details) return switch (idx) {
        0 => .name,
        1 => .pid,
        2 => .status,
        3 => .user,
        4 => .cpu,
        5 => .memory,
        6 => .threads,
        7 => .ppid,
        else => null,
    };
    return switch (idx) {
        0 => .name,
        1 => .cpu,
        2 => .memory,
        3 => .disk,
        4 => .gpu,
        else => null,
    };
}

pub const StartupCol = enum(u8) { name, publisher, status, type };
pub const ServiceCol = enum(u8) { name, state };
pub const HistoryCol = enum(u8) { name, cpu_time, io_read, io_write };
pub const UserCol = enum(u8) { name, processes, cpu, memory };

pub const max_filter = 48;

/// One row of the process table. The Processes page groups rows into the
/// "Apps" section (a parent/child tree) and the "Background processes"
/// section (flat), like the Windows Task Manager; the Details page and the
/// filtered view are flat rows.
pub const Row = union(enum) {
    group: Group,
    proc: ProcRow,
};

pub const Group = enum(u8) { apps, background };

pub const ProcRow = struct {
    proc_idx: u16 = 0,
    depth: u8 = 0,
    has_children: bool = false,
};

/// The rollup of one group header (sums of the group processes).
pub const GroupStats = struct {
    count: u16 = 0,
    cpu: f32 = 0,
    mem_kib: u64 = 0,
    disk_bps: u64 = 0,
    gpu: f32 = 0,
};

/// The menu entries of the process context menu (fixed order, fixed ids).
pub const MenuItem = enum(u8) {
    end_task,
    end_tree,
    sep1,
    priority,
    sep2,
    open_location,
    copy,
    go_details,

    pub fn count() usize {
        return @typeInfo(MenuItem).@"enum".field_names.len;
    }
};

/// The nice values of the priority submenu in display order.
pub const prio_nice = [5]i8{ -10, -5, 0, 5, 15 };

pub const App = struct {
    page: Page = .processes,
    perf: PerfResource = .cpu,
    sample: monitor.Sample = .{},
    users: monitor.UserNames = .{},
    cpu_hist: stats.History = .{},
    mem_hist: stats.History = .{},
    gpu_hist: stats.History = .{},
    vram_hist: stats.History = .{},
    net_rx_hist: stats.History = .{},
    net_tx_hist: stats.History = .{},
    disk_r_hist: stats.History = .{},
    disk_w_hist: stats.History = .{},
    core_hist: [stats.max_cores]stats.History = @splat(.{}),
    /// Scratch index order of the last sort; the emitted rows are in `rows`.
    order: [monitor.max_procs]u16 = undefined,
    order_n: usize = 0,
    /// The rows of the process table in display order, rebuilt after each
    /// sample and after a sort, filter or collapse change.
    rows: [monitor.max_procs + 2]Row = undefined,
    rows_n: usize = 0,
    group_stats: [2]GroupStats = .{ .{}, .{} },
    /// Collapse state: the group headers and the pids of collapsed parents.
    group_collapsed: [2]bool = .{ false, false },
    collapse_pid: [128]u32 = @splat(0),
    collapse_n: usize = 0,
    sort_key: SortKey = .cpu,
    sort_desc: bool = true,
    filter: [max_filter]u8 = @splat(0),
    filter_len: u8 = 0,
    editing_filter: bool = false,
    preedit: [64]u8 = @splat(0),
    preedit_len: u8 = 0,
    /// The selected process (pid + start time, stable across reorders).
    sel_pid: u32 = 0,
    sel_start: u64 = 0,
    sel_row: usize = 0,
    end_arm_pid: u32 = 0,
    end_arm_until_ns: u64 = 0,
    scroll_pos: f32 = 0,
    scroll_target: f32 = 0,
    startups: [extras.max_startups]extras.StartupApp = undefined,
    startup_n: usize = 0,
    startup_sel: usize = 0,
    services: [extras.max_services]extras.Service = undefined,
    service_n: usize = 0,
    service_sel: usize = 0,
    service_kind: extras.ServiceKind = .none,
    history: extras.HistoryAccum = .{},
    /// User rollups, rebuilt with the order after each sample.
    user_rows: [64]UserRow = undefined,
    user_n: usize = 0,
    /// The process context menu: open state, position and target process.
    menu_open: bool = false,
    menu_xy: [2]f32 = .{ 0, 0 },
    menu_pid: u32 = 0,
    menu_start: u64 = 0,
    /// The service index when the menu is the service menu (no process then:
    /// menu_pid is 0).
    menu_svc: i32 = -1,
    /// True when the priority submenu is open beside the menu.
    menu_prio_open: bool = false,
    /// The time until which the "permission denied" flash of the priority
    /// action shows in the status bar.
    prio_denied_until_ns: u64 = 0,
    /// The "Run new task" input of the command bar.
    run_buf: [96]u8 = @splat(0),
    run_len: u8 = 0,
    editing_run: bool = false,

    pub fn filterSlice(a: *const App) []const u8 {
        return a.filter[0..a.filter_len];
    }

    pub fn endArmActive(a: *const App, now_ns: u64) bool {
        return a.end_arm_pid != 0 and now_ns < a.end_arm_until_ns;
    }

    /// Select the process of a table row (the row of the sorted order).
    pub fn selectProcRow(a: *App, row: usize) void {
        if (row >= a.rows_n) return;
        const idx = switch (a.rows[row]) {
            .proc => |pr| pr.proc_idx,
            .group => return,
        };
        const p = a.sample.procs[idx];
        a.sel_pid = p.pid;
        a.sel_start = p.start_epoch;
        a.sel_row = row;
    }

    /// The process of a table row, or null for a group row or a bad index.
    pub fn rowProc(a: *App, row: usize) ?*const monitor.Proc {
        if (row >= a.rows_n) return null;
        return switch (a.rows[row]) {
            .proc => |pr| &a.sample.procs[pr.proc_idx],
            .group => null,
        };
    }

    pub fn selectedProc(a: *App) ?*const monitor.Proc {
        if (a.sel_pid == 0) return null;
        for (a.sample.procs[0..a.sample.proc_n]) |*p| {
            if (p.pid == a.sel_pid and p.start_epoch == a.sel_start) return p;
        }
        return null;
    }

    /// End the selected process. The first call arms the confirmation for
    /// four seconds; the second call inside that window sends SIGTERM.
    pub fn endSelected(a: *App, now_ns: u64) enum { armed, sent, none } {
        const p = a.selectedProc() orelse return .none;
        if (!p.state.endable()) return .none;
        if (a.end_arm_pid == p.pid and now_ns < a.end_arm_until_ns) {
            if (monitor.Monitor.endTask(p.pid)) {
                a.end_arm_pid = 0;
                return .sent;
            }
            return .none;
        }
        a.end_arm_pid = p.pid;
        a.end_arm_until_ns = now_ns + 4 * std.time.ns_per_s;
        return .armed;
    }

    /// Rebuild the rows of the process table. A filter or the Details page
    /// gives a flat, sorted list. The plain Processes page groups processes:
    /// user processes (uid >= 1000) go to "Apps" as a parent/child tree, the
    /// rest goes to "Background processes" as a flat list.
    pub fn resort(a: *App) void {
        const s = &a.sample;
        a.order_n = 0;
        const want = a.filterSlice();
        for (s.procs[0..s.proc_n], 0..) |*p, i| {
            if (!a.matchesFilter(p, want)) continue;
            if (a.order_n >= a.order.len) break;
            a.order[a.order_n] = @intCast(i);
            a.order_n += 1;
        }
        sortRows(a, a.order[0..a.order_n], procLess);
        a.rows_n = 0;
        a.group_stats = .{ .{}, .{} };
        if (want.len > 0 or a.page == .details) {
            for (a.order[0..a.order_n]) |i| {
                a.emitRow(.{ .proc = .{ .proc_idx = i } });
            }
            return;
        }
        // Split the sorted order into the two sections.
        var apps: [monitor.max_procs]u16 = undefined;
        var back: [monitor.max_procs]u16 = undefined;
        var apps_n: usize = 0;
        var back_n: usize = 0;
        for (a.order[0..a.order_n]) |i| {
            const p = a.sample.procs[i];
            if (isAppProc(&p) and apps_n < apps.len) {
                apps[apps_n] = i;
                apps_n += 1;
            } else if (back_n < back.len) {
                back[back_n] = i;
                back_n += 1;
            }
            const group: Group = if (isAppProc(&p)) .apps else .background;
            const gs = &a.group_stats[@intFromEnum(group)];
            gs.count += 1;
            gs.cpu += p.cpu_pct;
            gs.mem_kib += p.mem_kib;
            gs.disk_bps += p.disk_bps;
            gs.gpu += p.gpu_pct;
        }
        a.emitGroup(.apps);
        if (!a.group_collapsed[@intFromEnum(Group.apps)]) {
            var depth: usize = 0;
            a.emitTree(apps[0..apps_n], 0, 0, 0, &depth);
        }
        a.emitGroup(.background);
        if (!a.group_collapsed[@intFromEnum(Group.background)]) {
            for (back[0..back_n]) |i| a.emitRow(.{ .proc = .{ .proc_idx = i } });
        }
    }

    fn isAppProc(p: *const monitor.Proc) bool {
        return p.uid >= 1000;
    }

    fn emitRow(a: *App, row: Row) void {
        if (a.rows_n >= a.rows.len) return;
        a.rows[a.rows_n] = row;
        a.rows_n += 1;
    }

    fn emitGroup(a: *App, group: Group) void {
        a.emitRow(.{ .group = group });
    }

    /// Depth-first emit of the process tree. `parent_pid` selects the
    /// children of one parent; pid 0 selects the roots (parent missing or in
    /// the other section). Siblings keep the sort order of `idxs`. The tree
    /// shows the real parent-child nesting, like the Windows Task Manager.
    fn emitTree(a: *App, idxs: []const u16, parent_idx: u16, parent_pid: u32,
        depth: u8, guard: *usize) void
    {
        guard.* += 1;
        defer guard.* -= 1;
        if (guard.* > 24) return;
        for (idxs) |i| {
            const p = a.sample.procs[i];
            const mine = if (parent_pid == 0)
                !a.parentInSection(p, idxs)
            else
                p.ppid == parent_pid and i != parent_idx;
            if (!mine) continue;
            const collapsed = a.isPidCollapsed(p.pid);
            const kids = a.childCountIn(p.pid, idxs);
            a.emitRow(.{ .proc = .{
                .proc_idx = i,
                .depth = depth,
                .has_children = kids > 0,
            } });
            if (!collapsed) {
                a.emitTree(idxs, i, p.pid, depth + 1, guard);
            }
        }
    }

    fn parentInSection(a: *App, p: monitor.Proc, idxs: []const u16) bool {
        if (p.ppid == 0) return false;
        for (idxs) |i| {
            if (a.sample.procs[i].pid == p.ppid) return true;
        }
        return false;
    }

    fn childCountIn(a: *App, pid: u32, idxs: []const u16) usize {
        var n: usize = 0;
        for (idxs) |i| {
            if (a.sample.procs[i].ppid == pid) n += 1;
        }
        return n;
    }

    /// Toggle the collapse of the row: a group row flips its section, a
    /// process row with children flips its pid. Returns true on a change.
    pub fn toggleCollapse(a: *App, row: usize) bool {
        if (row >= a.rows_n) return false;
        switch (a.rows[row]) {
            .group => |g| {
                const gi = @intFromEnum(g);
                a.group_collapsed[gi] = !a.group_collapsed[gi];
            },
            .proc => |pr| {
                if (!pr.has_children) return false;
                const pid = a.sample.procs[pr.proc_idx].pid;
                if (a.isPidCollapsed(pid)) {
                    a.unCollapse(pid);
                } else if (a.collapse_n < a.collapse_pid.len) {
                    a.collapse_pid[a.collapse_n] = pid;
                    a.collapse_n += 1;
                }
            },
        }
        a.resort();
        return true;
    }

    pub fn isPidCollapsed(a: *const App, pid: u32) bool {
        for (a.collapse_pid[0..a.collapse_n]) |c| {
            if (c == pid) return true;
        }
        return false;
    }

    fn unCollapse(a: *App, pid: u32) void {
        for (a.collapse_pid[0..a.collapse_n], 0..) |c, i| {
            if (c == pid) {
                a.collapse_n -= 1;
                a.collapse_pid[i] = a.collapse_pid[a.collapse_n];
                a.collapse_pid[a.collapse_n] = 0;
                return;
            }
        }
    }

    /// Open the context menu of the process at `at`.
    pub fn openMenu(a: *App, p: *const monitor.Proc, at: [2]f32) void {
        a.menu_open = true;
        a.menu_prio_open = false;
        a.menu_xy = at;
        a.menu_pid = p.pid;
        a.menu_start = p.start_epoch;
        a.menu_svc = -1;
    }

    /// Open the context menu of the service `svc` at `at`.
    pub fn openServiceMenu(a: *App, svc: usize, at: [2]f32) void {
        a.menu_open = true;
        a.menu_prio_open = false;
        a.menu_xy = at;
        a.menu_pid = 0;
        a.menu_svc = @intCast(svc);
    }

    /// The service the context menu acts on.
    pub fn menuService(a: *App) ?*const extras.Service {
        if (a.menu_svc < 0) return null;
        const idx: usize = @intCast(a.menu_svc);
        if (idx >= a.service_n) return null;
        return &a.services[idx];
    }

    pub fn closeMenu(a: *App) void {
        a.menu_open = false;
        a.menu_prio_open = false;
        a.menu_svc = -1;
    }

    /// The process the context menu acts on.
    pub fn menuProc(a: *App) ?*const monitor.Proc {
        if (a.menu_pid == 0) return null;
        for (a.sample.procs[0..a.sample.proc_n]) |*p| {
            if (p.pid == a.menu_pid and p.start_epoch == a.menu_start) return p;
        }
        return null;
    }

    /// Sort by the column at index `idx` of the table (details: the Details
    /// columns). The same key again flips the direction. Returns false for a
    /// column without sorting.
    pub fn toggleSort(a: *App, details: bool, idx: usize) bool {
        const key = sortKeyOf(details, idx) orelse return false;
        if (a.sort_key == key) {
            a.sort_desc = !a.sort_desc;
        } else {
            a.sort_key = key;
            a.sort_desc = key != .name and key != .user and key != .status;
        }
        a.resort();
        return true;
    }

    /// The column index of the current sort key of the table, or null when the
    /// table has no such column (the header arrow uses this).
    pub fn sortColIndex(a: *const App, details: bool) ?usize {
        const n: usize = if (details) 8 else 5;
        for (0..n) |i| {
            if (sortKeyOf(details, i) == a.sort_key) return i;
        }
        return null;
    }

    fn matchesFilter(a: *const App, p: *const monitor.Proc, want: []const u8) bool {
        _ = a;
        if (want.len == 0) return true;
        if (containsFold(p.nameSlice(), want)) return true;
        var nbuf: [16]u8 = undefined;
        const pid_text = std.fmt.bufPrint(&nbuf, "{d}", .{p.pid}) catch return false;
        return std.mem.startsWith(u8, pid_text, want);
    }

    /// Rebuild the per-user rollup of the process table.
    pub fn rollupUsers(a: *App) void {
        a.user_n = 0;
        for (a.sample.procs[0..a.sample.proc_n]) |*p| {
            var row: ?*UserRow = null;
            for (a.user_rows[0..a.user_n]) |*r| {
                if (r.uid == p.uid) {
                    row = r;
                    break;
                }
            }
            if (row == null) {
                if (a.user_n >= a.user_rows.len) continue;
                a.user_rows[a.user_n] = .{ .uid = p.uid };
                row = &a.user_rows[a.user_n];
                a.user_n += 1;
            }
            const ur = row.?;
            ur.procs += 1;
            ur.cpu += p.cpu_pct;
            ur.mem_kib += p.mem_kib;
            ur.disk_bps += p.disk_bps;
        }
    }
};

pub const UserRow = struct {
    uid: u32 = 0,
    procs: u16 = 0,
    cpu: f32 = 0,
    mem_kib: u64 = 0,
    disk_bps: u64 = 0,
};

fn eqProc(x: monitor.Proc, y: monitor.Proc, key: SortKey) bool {
    return switch (key) {
        .name => std.mem.eql(u8, x.nameSlice(), y.nameSlice()),
        .status => x.state == y.state,
        .cpu => x.cpu_pct == y.cpu_pct,
        .memory => x.mem_kib == y.mem_kib,
        .disk => x.disk_bps == y.disk_bps,
        .gpu => x.gpu_pct == y.gpu_pct,
        .pid => x.pid == y.pid,
        .user => x.uid == y.uid,
        .threads => x.threads == y.threads,
        .ppid => x.ppid == y.ppid,
    };
}

fn cmpText(x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn cmpInt(x: u8, y: u8) bool {
    return x < y;
}

fn cmpNum(x: anytype, y: anytype) bool {
    return x < y;
}

/// Less-than of two processes by the column of the app.
fn procLess(a: *App, x: u16, y: u16) bool {
    const px = a.sample.procs[x];
    const py = a.sample.procs[y];
    const asc = switch (a.sort_key) {
        .name => cmpText(px.nameSlice(), py.nameSlice()),
        .status => cmpInt(@intFromEnum(px.state), @intFromEnum(py.state)),
        .cpu => cmpNum(px.cpu_pct, py.cpu_pct),
        .memory => cmpNum(px.mem_kib, py.mem_kib),
        .disk => cmpNum(px.disk_bps, py.disk_bps),
        .gpu => cmpNum(px.gpu_pct, py.gpu_pct),
        .pid => cmpNum(px.pid, py.pid),
        .user => cmpNum(px.uid, py.uid),
        .threads => cmpNum(px.threads, py.threads),
        .ppid => cmpNum(px.ppid, py.ppid),
    };
    const equal = eqProc(px, py, a.sort_key);
    if (equal) return px.pid < py.pid;
    return if (a.sort_desc) !asc else asc;
}

/// Quicksort of the row order (at most 1024 rows, no allocation).
fn sortRows(a: *App, rows: []u16, less: *const fn (a: *App, x: u16, y: u16) bool) void {
    const Ctx = struct {
        app: *App,
        less: *const fn (app: *App, x: u16, y: u16) bool,
    };
    const ctx: Ctx = .{ .app = a, .less = less };
    std.sort.pdq(u16, rows, ctx, struct {
        fn f(cx: Ctx, x: u16, y: u16) bool {
            return cx.less(cx.app, x, y);
        }
    }.f);
}

pub fn containsFold(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        var ok = true;
        for (needle, 0..) |ch, k| {
            if (std.ascii.toLower(haystack[i + k]) != std.ascii.toLower(ch)) {
                ok = false;
                break;
            }
        }
        if (ok) return true;
    }
    return false;
}

test "resort sorts by cpu descending and applies the filter" {
    var a: App = .{};
    a.sample.procs[0] = .{ .pid = 1, .cpu_pct = 5, .name_len = 1, .name = @splat(0) };
    a.sample.procs[0].name[0] = 'a';
    a.sample.procs[1] = .{ .pid = 2, .cpu_pct = 50 };
    a.sample.procs[1].name[0] = 'b';
    a.sample.procs[1].name_len = 1;
    a.sample.procs[2] = .{ .pid = 3, .cpu_pct = 20 };
    a.sample.procs[2].name[0] = 'c';
    a.sample.procs[2].name_len = 1;
    a.sample.proc_n = 3;
    a.sort_key = .cpu;
    a.sort_desc = true;
    a.resort();
    try std.testing.expectEqual(@as(usize, 3), a.order_n);
    try std.testing.expectEqual(@as(u16, 1), a.order[0]);
    try std.testing.expectEqual(@as(u16, 2), a.order[1]);
    try std.testing.expectEqual(@as(u16, 0), a.order[2]);
    a.filter[0] = 'B';
    a.filter_len = 1;
    a.resort();
    try std.testing.expectEqual(@as(usize, 1), a.order_n);
    try std.testing.expectEqual(@as(u16, 1), a.order[0]);
}

test "containsFold matches case insensitively" {
    try std.testing.expect(containsFold("calico-shell", "SHELL"));
    try std.testing.expect(!containsFold("ab", "abc"));
    try std.testing.expect(containsFold("x", ""));
}

test "endSelected arms then sends" {
    var a: App = .{};
    a.sample.procs[0] = .{ .pid = 4194300, .state = .running, .start_epoch = 9 };
    a.sample.proc_n = 1;
    // The pid does not exist, so the armed confirm never reaches "sent".
    a.sel_pid = 4194300;
    a.sel_start = 9;
    const r1 = a.endSelected(1000);
    try std.testing.expect(r1 == .armed);
    const r2 = a.endSelected(1001);
    try std.testing.expect(r2 == .none);
}

test "rollupUsers groups processes by uid" {
    var a: App = .{};
    a.sample.procs[0] = .{ .pid = 1, .uid = 0, .cpu_pct = 3, .mem_kib = 100 };
    a.sample.procs[1] = .{ .pid = 2, .uid = 0, .cpu_pct = 4, .mem_kib = 200 };
    a.sample.procs[2] = .{ .pid = 3, .uid = 1000, .cpu_pct = 1, .mem_kib = 50 };
    a.sample.proc_n = 3;
    a.rollupUsers();
    try std.testing.expectEqual(@as(usize, 2), a.user_n);
    try std.testing.expectEqual(@as(u16, 2), a.user_rows[0].procs);
    try std.testing.expectEqual(@as(u64, 300), a.user_rows[0].mem_kib);
}
