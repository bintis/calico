// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The state of the task manager window: the current page, the last sample of
//! the monitor, the table of each page (sort, selection, scroll) and the
//! end-task confirmation. The view renders this state; events mutate it. This
//! file owns no file I/O beyond the smaller page scans of extras.zig.
//!
//! A row has a key that does not change with its place: the process, the
//! service name, the socket. The selection and the scroll anchor use the keys.
const std = @import("std");
const shell = @import("shell");
const i18n = shell.i18n;
const linux = std.os.linux;
const stats = shell.stats;
const monitor = @import("monitor.zig");
const extras = @import("extras.zig");
const names = @import("names.zig");
const table_mod = @import("table.zig");
const vlist = @import("vlist.zig");

const Column = vlist.Column;
const Table = vlist.Table;
const max_procs = monitor.max_procs;
const Proc = monitor.Proc;

pub const Page = enum(u8) {
    processes,
    performance,
    app_history,
    startup,
    users,
    details,
    services,
    connections,
    settings,

    pub const count = @typeInfo(Page).@"enum".field_names.len;

    /// The pages of the navigation list. The settings page is in its footer.
    pub fn mainCount() usize {
        return 8;
    }

    pub fn isProc(p: Page) bool {
        return p == .processes or p == .details;
    }

    pub fn hasTable(p: Page) bool {
        return p != .performance and p != .settings;
    }
};

/// The update speed of the scan worker. The worker reads the period.
pub const UpdateSpeed = enum(u8) {
    high,
    normal,
    low,
    paused,

    pub fn periodNs(s: UpdateSpeed) u64 {
        return switch (s) {
            .high => std.time.ns_per_s / 2,
            .normal => std.time.ns_per_s,
            .low => 2 * std.time.ns_per_s,
            .paused => std.time.ns_per_s,
        };
    }
};

pub const PerfResource = enum(u8) { cpu, memory, disk, network, gpu };

/// The graph of the CPU page: one for the total, or one for each logical
/// processor.
pub const CpuGraph = enum(u8) {
    overall,
    logical,

    pub const count = @typeInfo(CpuGraph).@"enum".field_names.len;
};

/// The target of the open context menu.
pub const MenuKind = enum { proc, service, graph };

/// The optional columns of the Processes page (bit positions of `show_cols`).
pub const ExtraCol = enum(u8) {
    pid = 0,
    user = 1,
    threads = 2,
    nice = 3,
    vram = 4,

    pub fn column(x: ExtraCol) Column {
        return switch (x) {
            .pid => .pid,
            .user => .user,
            .threads => .threads,
            .nice => .nice,
            .vram => .vram,
        };
    }
};
pub const extra_count = 5;
pub const default_show_cols: u8 = 0;

const Def = vlist.Def;
const name_def: Def = .{ .id = .name, .w = 260, .min = 180 };
const usage_defs = [_]Def{
    .{ .id = .cpu, .w = 88, .min = 66, .end = true },
    .{ .id = .memory, .w = 104, .min = 84, .end = true },
    .{ .id = .disk, .w = 104, .min = 84, .end = true },
    .{ .id = .gpu, .w = 80, .min = 66, .end = true },
};
const details_defs = [_]Def{
    name_def,
    .{ .id = .pid, .w = 84, .min = 60, .end = true },
    .{ .id = .status, .w = 96, .min = 70 },
    .{ .id = .user, .w = 96, .min = 60 },
    .{ .id = .cpu, .w = 76, .min = 62, .end = true },
    .{ .id = .memory, .w = 112, .min = 84, .end = true },
    .{ .id = .threads, .w = 76, .min = 62, .end = true },
    .{ .id = .ppid, .w = 104, .min = 70, .end = true },
};
const history_defs = [_]Def{
    name_def,
    .{ .id = .cpu_time, .w = 120, .min = 80, .end = true },
    .{ .id = .io_read, .w = 130, .min = 84, .end = true },
    .{ .id = .io_write, .w = 130, .min = 84, .end = true },
};
const startup_defs = [_]Def{
    name_def,
    .{ .id = .publisher, .w = 210, .min = 90 },
    .{ .id = .kind, .w = 110, .min = 70 },
    .{ .id = .status, .w = 130, .min = 110 },
};
const users_defs = [_]Def{
    name_def,
    .{ .id = .processes, .w = 110, .min = 84, .end = true },
    .{ .id = .cpu, .w = 88, .min = 66, .end = true },
    .{ .id = .memory, .w = 110, .min = 84, .end = true },
    .{ .id = .disk, .w = 110, .min = 84, .end = true },
};
const services_defs = [_]Def{
    name_def,
    .{ .id = .kind, .w = 140, .min = 70 },
    .{ .id = .status, .w = 160, .min = 90 },
};
const conn_defs = [_]Def{
    .{ .id = .name, .w = 190, .min = 150 },
    .{ .id = .pid, .w = 76, .min = 60, .end = true },
    .{ .id = .proto, .w = 80, .min = 64 },
    .{ .id = .local, .w = 180, .min = 110 },
    .{ .id = .remote, .w = 180, .min = 110 },
    .{ .id = .status, .w = 112, .min = 84 },
};

pub const max_filter = 48;

/// The sections of the Processes page.
pub const Group = enum(u8) { apps, background, system };
pub const group_count = 3;

/// One row of a process table: a section header or a process.
pub const Row = union(enum) {
    group: Group,
    proc: ProcRow,
};

pub const ProcRow = struct {
    idx: u16 = 0,
    depth: u8 = 0,
    has_children: bool = false,
    expanded: bool = false,
};

/// The use of a process, or the sum of a process and its children.
pub const Usage = struct {
    count: u32 = 0,
    cpu: f32 = 0,
    mem_kib: u64 = 0,
    disk_bps: u64 = 0,
    gpu: f32 = 0,
    vram_kib: u64 = 0,

    fn of(p: *const Proc) Usage {
        return .{
            .count = 1,
            .cpu = p.cpu_pct,
            .mem_kib = p.mem_kib,
            .disk_bps = p.disk_bps,
            .gpu = p.gpu_pct,
            .vram_kib = p.vram_kib,
        };
    }

    fn add(u: *Usage, v: Usage) void {
        u.count += v.count;
        u.cpu += v.cpu;
        u.mem_kib +|= v.mem_kib;
        u.disk_bps +|= v.disk_bps;
        u.gpu += v.gpu;
        u.vram_kib +|= v.vram_kib;
    }
};

pub const UserRow = struct {
    uid: u32 = 0,
    use: Usage = .{},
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
    properties,

    pub fn count() usize {
        return @typeInfo(MenuItem).@"enum".field_names.len;
    }

    pub fn isSep(item: MenuItem) bool {
        return item == .sep1 or item == .sep2;
    }
};

/// The nice values of the priority submenu in display order.
pub const prio_nice = [5]i8{ -10, -5, 0, 5, 15 };

/// A short message of the status bar after an action that failed.
pub const Notice = enum { none, prio_denied, end_denied };

/// The pointer drag in progress.
pub const Drag = union(enum) {
    none,
    /// The distance from the top of the thumb to the pointer.
    thumb: f32,
    column: struct { index: usize, x: f32, a: vlist.Placed, b: vlist.Placed },
    divider: struct { x: f32, w: f32 },
};

/// Supervisors and compositors start every program of the session. Their
/// children are rows of their own, not one large tree.
const transparent = [_][]const u8{
    "systemd",  "init",  "runsvdir", "runsv",          "Hyprland",     "niri",
    "sway",     "login", "greetd",   "start-hyprland", "bwrap",        "dbus-run-session",
    "kthreadd", "labwc", "river",    "kwin_wayland",   "s6-supervise",
};

const cmp = std.math.order;
const no_idx: u16 = std.math.maxInt(u16);
const group_key: u64 = 1 << 63;

pub fn procKey(p: *const Proc) u64 {
    return @as(u64, p.pid) << 32 | @as(u32, @truncate(p.start_epoch));
}

fn groupKey(g: Group) u64 {
    return group_key | @as(u64, @backingInt(g));
}

/// A key of text parts. It is never a process or group key (0: no row).
fn textKey(parts: []const []const u8, salt: u64) u64 {
    var h = std.hash.Wyhash.init(salt);
    for (parts) |p| {
        h.update(p);
        h.update("\x00");
    }
    return h.final() | 1;
}

pub const App = struct {
    page: Page = .processes,
    perf: PerfResource = .cpu,
    sample: monitor.Sample = .{},
    /// False until the first sample: the tables show a loading text.
    ready: bool = false,
    users: monitor.UserNames = .{},
    apps: ?*names.Index = null,
    self_uid: u32 = 1000,

    cpu_hist: stats.History = .{},
    /// The kernel-time overlay of the CPU graph (system share of cpu).
    cpu_sys_hist: stats.History = .{},
    mem_hist: stats.History = .{},
    gpu_hist: stats.History = .{},
    net_rx_hist: stats.History = .{},
    net_tx_hist: stats.History = .{},
    disk_r_hist: stats.History = .{},
    disk_w_hist: stats.History = .{},
    core_hist: [stats.max_cores]stats.History = @splat(.{}),
    core_sys_hist: [stats.max_cores]stats.History = @splat(.{}),
    cpu_graph: CpuGraph = .overall,
    /// The CPU graphs show the kernel time as a second line.
    show_kernel: bool = true,
    /// The area of the CPU graph. A right click there opens its menu.
    cpu_area: shell.ui.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    tables: [Page.count]Table = defaultTables(),
    drag: Drag = .none,
    /// The pointer in window coordinates (null: outside the window).
    pointer: ?[2]f32 = null,
    /// Until this time the scrollbar is strong after a scroll.
    bar_until_ns: u64 = 0,
    /// Until this time the rows keep their order (the pointer is at work).
    hold_until_ns: u64 = 0,
    /// While the control key is down the order stays also.
    frozen: bool = false,

    // ---- process tables: rebuilt after each sample, sort, filter or fold
    rows: [max_procs + group_count]Row = undefined,
    rows_n: usize = 0,
    order: [max_procs]u16 = undefined,
    order_n: usize = 0,
    app_of: [max_procs]u16 = undefined,
    parent: [max_procs]u16 = undefined,
    group_of: [max_procs]Group = undefined,
    sum: [max_procs]Usage = undefined,
    first_child: [max_procs]u16 = undefined,
    last_child: [max_procs]u16 = undefined,
    sibling: [max_procs]u16 = undefined,
    group_sum: [group_count]Usage = @splat(.{}),
    /// The sections are open, the process trees are closed.
    group_open: [group_count]bool = .{ true, true, false },
    expanded: [256]u64 = undefined,
    expanded_n: usize = 0,
    /// The order of the last rebuild, in the order of the pids.
    rank_key: [max_procs]u64 = undefined,
    rank: [max_procs]u16 = undefined,
    rank_n: usize = 0,

    // ---- the other tables: indexes into their source list
    idx: [monitor.max_conns]u16 = undefined,
    idx_n: usize = 0,

    filter: [max_filter]u8 = @splat(0),
    filter_len: u8 = 0,
    editing_filter: bool = false,
    preedit: [64]u8 = @splat(0),
    preedit_len: u8 = 0,
    end_arm_pid: u32 = 0,
    end_arm_until_ns: u64 = 0,
    notice: Notice = .none,
    notice_until_ns: u64 = 0,

    startups: [extras.max_startups]extras.StartupApp = undefined,
    startup_n: usize = 0,
    services: [extras.max_services]extras.Service = undefined,
    service_n: usize = 0,
    services_ready: bool = false,
    service_kind: extras.ServiceKind = .none,
    history: extras.HistoryAccum = .{},
    user_rows: [64]UserRow = undefined,
    user_n: usize = 0,
    conns: [monitor.max_conns]monitor.Conn = undefined,
    conn_n: usize = 0,
    conns_ready: bool = false,

    /// The context menu: its position and the key of its row.
    menu_open: bool = false,
    menu_xy: [2]f32 = .{ 0, 0 },
    menu_key: u64 = 0,
    menu_kind: MenuKind = .proc,
    /// The list beside the menu: the priorities or the CPU graphs.
    menu_sub_open: bool = false,
    /// The "Create new task" dialog: the input and the session history of
    /// the commands that ran (newest first).
    run_open: bool = false,
    run_buf: [96]u8 = @splat(0),
    run_len: u8 = 0,
    editing_run: bool = false,
    run_hist: [8][96]u8 = @splat(@splat(0)),
    run_hist_len: [8]u8 = @splat(0),
    run_hist_n: u8 = 0,
    run_failed_until_ns: u64 = 0,
    update_speed: UpdateSpeed = .normal,
    show_cols: u8 = default_show_cols,
    cols_menu_open: bool = false,
    cols_menu_xy: [2]f32 = .{ 0, 0 },
    inspector_open: bool = false,
    inspector_w: f32 = default_inspector_w,

    /// The tables with a count (bulk.zig). Only their used part has values.
    pub const bulk = [_][]const u8{
        "rows",     "order",    "app_of", "parent",     "group_of",
        "sum",      "sibling",  "rank",   "last_child", "first_child",
        "rank_key", "startups", "idx",    "services",   "user_rows",
        "conns",    "expanded",
    };

    pub const default_inspector_w: f32 = 300;

    pub fn table(a: *App) *Table {
        return &a.tables[@backingInt(a.page)];
    }

    /// The columns of a page. `buf` holds the columns of the Processes page.
    pub fn defs(a: *const App, page: Page, buf: *[vlist.max_cols]Def) []const Def {
        return switch (page) {
            .processes => blk: {
                buf[0] = name_def;
                var n: usize = 1;
                for (0..extra_count) |bit| {
                    if (a.show_cols & (@as(u8, 1) << @intCast(bit)) == 0) continue;
                    const col = @as(ExtraCol, @fromBackingInt(@intCast(bit))).column();
                    buf[n] = .{ .id = col, .w = 80, .min = 60, .end = col != .user };
                    n += 1;
                }
                for (usage_defs) |d| {
                    buf[n] = d;
                    n += 1;
                }
                break :blk buf[0..n];
            },
            .details => &details_defs,
            .app_history => &history_defs,
            .startup => &startup_defs,
            .users => &users_defs,
            .services => &services_defs,
            .connections => &conn_defs,
            .performance, .settings => &.{},
        };
    }

    // ---- run dialog history ----------------------------------------------

    /// Remember a command of the run dialog (newest first, no duplicates).
    pub fn pushRunHist(a: *App, cmd: []const u8) void {
        if (cmd.len == 0) return;
        var at: usize = @min(a.run_hist_n, a.run_hist.len - 1);
        for (0..a.run_hist_n) |i| {
            if (std.mem.eql(u8, a.runHistAt(i), cmd)) at = i;
        }
        if (at == a.run_hist_n) a.run_hist_n += 1;
        while (at > 0) : (at -= 1) {
            a.run_hist[at] = a.run_hist[at - 1];
            a.run_hist_len[at] = a.run_hist_len[at - 1];
        }
        const n = @min(cmd.len, a.run_hist[0].len);
        for (cmd[0..n], a.run_hist[0][0..n]) |ch, *d| d.* = ch;
        a.run_hist_len[0] = @intCast(n);
    }

    pub fn runHistAt(a: *const App, i: usize) []const u8 {
        if (i >= a.run_hist_n) return "";
        return a.run_hist[i][0..a.run_hist_len[i]];
    }

    // ---- filter ------------------------------------------------------------

    pub fn filterSlice(a: *const App) []const u8 {
        return a.filter[0..a.filter_len];
    }

    pub fn filterHit(a: *const App, haystack: []const u8) bool {
        return containsFold(haystack, a.filterSlice());
    }

    fn matchesFilter(a: *const App, i: usize) bool {
        const want = a.filterSlice();
        if (want.len == 0) return true;
        const p = &a.sample.procs[i];
        if (containsFold(p.nameSlice(), want) or containsFold(a.procName(i), want)) return true;
        var nbuf: [16]u8 = undefined;
        const pid = std.fmt.bufPrint(&nbuf, "{d}", .{p.pid}) catch return false;
        return std.mem.startsWith(u8, pid, want);
    }

    // ---- the rows ----------------------------------------------------------

    /// The shown name: the application name of a desktop entry, or the
    /// process name.
    pub fn procName(a: *const App, i: usize) []const u8 {
        if (a.apps) |x| if (i < a.sample.proc_n and a.app_of[i] != names.none) {
            const n = x.nameOf(a.app_of[i]);
            if (n.len > 0) return n;
        };
        const p = &a.sample.procs[i];
        // The windows of Calico have no desktop entry with a program name.
        if (a.sample.wins.has(p.pid)) {
            const eql = std.mem.eql;
            const name = p.nameSlice();
            if (eql(u8, name, "calico-taskmgr")) return i18n.t("taskmgr.window.title");
            if (eql(u8, name, "calico-shell")) return i18n.t("taskmgr.nav.settings");
        }
        return p.nameSlice();
    }

    pub fn rowCount(a: *const App) usize {
        return if (a.page.isProc()) a.rows_n else a.idx_n;
    }

    /// The key of a row of the current page.
    pub fn keyAt(a: *const App, row: usize) u64 {
        if (row >= a.rowCount()) return 0;
        if (a.page.isProc()) return switch (a.rows[row]) {
            .group => |g| groupKey(g),
            .proc => |pr| procKey(&a.sample.procs[pr.idx]),
        };
        const i = a.idx[row];
        return switch (a.page) {
            .startup => textKey(&.{a.startups[i].idSlice()}, 1),
            .services => serviceKey(&a.services[i]),
            .app_history => textKey(&.{a.history.entries[i].nameSlice()}, 3),
            .users => @as(u64, a.user_rows[i].uid) << 1 | 1,
            .connections => blk: {
                const cn = &a.conns[i];
                const salt = cn.inode << 2 | @backingInt(cn.proto);
                break :blk textKey(&.{ cn.localSlice(), cn.remoteSlice() }, salt);
            },
            else => 0,
        };
    }

    fn serviceKey(s: *const extras.Service) u64 {
        return textKey(&.{s.nameSlice()}, if (s.user_scope) 5 else 4);
    }

    pub fn rowOf(a: *const App, key: u64) ?usize {
        if (key == 0) return null;
        for (0..a.rowCount()) |row| if (a.keyAt(row) == key) return row;
        return null;
    }

    pub fn selectRow(a: *App, row: usize) void {
        a.table().sel = a.keyAt(row);
    }

    /// The row below the pointer. A menu, a dialog or a drag hides it.
    pub fn hoverRow(a: *const App, at: [2]f32) ?usize {
        if (a.menu_open or a.cols_menu_open or a.run_open or a.drag != .none) return null;
        return table_mod.rowAt(a, at);
    }

    /// The process of a key, or null for a section or a process that ended.
    pub fn procOf(a: *const App, key: u64) ?*const Proc {
        if (key == 0 or key & group_key != 0) return null;
        for (a.sample.procs[0..a.sample.proc_n]) |*p| if (procKey(p) == key) return p;
        return null;
    }

    pub fn selectedProc(a: *App) ?*const Proc {
        if (!a.page.isProc()) return null;
        return a.procOf(a.table().sel);
    }

    pub fn indexOf(a: *const App, p: *const Proc) usize {
        return (@intFromPtr(p) - @intFromPtr(&a.sample.procs)) / @sizeOf(Proc);
    }

    /// New data arrived: rebuild the rows. The view stays on its rows, and the
    /// row below the pointer stays below the pointer.
    pub fn refresh(a: *App, now_ns: u64) void {
        const t = a.table();
        var anchor: vlist.Anchor = .{};
        const range = vlist.visible(a.rowCount(), t.scroll.pos, t.scroll.pos + t.viewH());
        anchor.first = range[0];
        for (range[0]..range[1]) |row| anchor.add(a.keyAt(row));
        const hover = if (a.pointer) |p| a.hoverRow(p) else null;
        const hover_key = if (hover) |row| a.keyAt(row) else 0;
        const hold = a.frozen or a.menu_open or a.drag != .none or now_ns < a.hold_until_ns;
        a.rebuild(hold);
        if (t.scroll.pos >= 1) t.moveRows(anchor.shift(a, a.rowCount()));
        if (hover_key == 0) return;
        // The pointer can be on another row number after the view moved.
        const want = table_mod.rowAt(a, a.pointer.?) orelse return;
        a.pinRow(hover_key, want);
    }

    /// Move one row to the place `want` among its siblings.
    pub fn pinRow(a: *App, key: u64, want: usize) void {
        // An open tree between the two places needs more than one step.
        for (0..3) |_| {
            const row = a.rowOf(key) orelse return;
            if (row == want) return;
            if (a.page.isProc()) {
                const i = switch (a.rows[row]) {
                    .group => return,
                    .proc => |pr| pr.idx,
                };
                const order = a.order[0..a.order_n];
                var left = if (row > want) row - want else want - row;
                var at = std.mem.indexOfScalar(u16, order, i) orelse return;
                while (left > 0) {
                    if (if (row > want) at == 0 else at + 1 == order.len) break;
                    const next = if (row > want) at - 1 else at + 1;
                    if (a.isSibling(i, order[next])) left -= 1;
                    std.mem.swap(u16, &order[at], &order[next]);
                    at = next;
                }
                a.saveOrder(order);
                a.emitAll(order);
            } else {
                const to = @min(want, a.idx_n - 1);
                const part = a.idx[@min(row, to) .. @max(row, to) + 1];
                std.mem.rotate(u16, part, if (row > to) part.len - 1 else 1);
            }
        }
    }

    fn isSibling(a: *const App, x: u16, y: u16) bool {
        if (a.isFlat()) return true;
        return a.parent[x] == a.parent[y] and a.group_of[x] == a.group_of[y];
    }

    fn isFlat(a: *const App) bool {
        return a.page == .details or a.filter_len > 0;
    }

    /// The user changed the sort or the filter: the list starts at the top.
    pub fn restart(a: *App) void {
        a.rebuild(false);
        a.table().toTop();
    }

    pub fn rebuild(a: *App, hold: bool) void {
        if (a.page.isProc()) a.buildProcs(hold) else a.buildList();
        const t = a.table();
        t.setTotal(a.rowCount());
        _ = t.scroll.clamp(t.viewH());
    }

    fn buildProcs(a: *App, hold: bool) void {
        const n = a.sample.proc_n;
        for (0..n) |i| {
            a.app_of[i] = if (a.apps) |x| x.find(a.sample.procs[i].nameSlice()) else names.none;
            a.sum[i] = .of(&a.sample.procs[i]);
            a.parent[i] = no_idx;
        }
        if (!a.isFlat()) a.link();
        a.order_n = 0;
        for (0..n) |i| {
            if (!a.matchesFilter(i)) continue;
            a.order[a.order_n] = @intCast(i);
            a.order_n += 1;
        }
        const order = a.order[0..a.order_n];
        std.sort.pdq(u16, order, @as(*const App, a), procLess);
        if (hold) a.holdOrder(order);
        a.saveOrder(order);
        a.emitAll(order);
    }

    fn emitAll(a: *App, order: []const u16) void {
        a.rows_n = 0;
        if (a.isFlat()) {
            for (order) |i| a.emit(.{ .proc = .{ .idx = i } });
        } else a.emitTree(order);
    }

    /// The index of a pid. The sample has the order of the pids.
    fn indexOfPid(a: *const App, pid: u32) u16 {
        const procs = a.sample.procs[0..a.sample.proc_n];
        var lo: usize = 0;
        var hi = procs.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (procs[mid].pid < pid) lo = mid + 1 else hi = mid;
        }
        return if (lo < procs.len and procs[lo].pid == pid) @intCast(lo) else no_idx;
    }

    /// Find the parent, the section and the tree sums of every process.
    fn link(a: *App) void {
        const n = a.sample.proc_n;
        const procs = a.sample.procs[0..n];
        for (procs, 0..) |*p, i| {
            if (p.pid <= 2 or p.ppid <= 2) continue;
            const up = a.indexOfPid(p.ppid);
            if (up == no_idx or up == i or isTransparent(&procs[up])) continue;
            a.parent[i] = up;
        }
        // An application starts its own tree, also below a terminal.
        var root: [max_procs]bool = undefined;
        if (a.sample.wins.known) {
            @memset(root[0..n], false);
            for (0..n) |i| if (a.windowRoot(i)) |at| {
                root[at] = true;
            };
        } else for (0..n) |i| {
            root[i] = a.isAppRoot(i);
        }
        for (0..n) |i| if (root[i]) {
            a.parent[i] = no_idx;
        };
        for (procs, 0..) |*p, i| {
            var at = i;
            for (0..64) |_| {
                if (a.parent[at] == no_idx) break;
                at = a.parent[at];
            }
            const own = p.uid == a.self_uid and !p.kernel;
            a.group_of[i] = if (root[at]) .apps else if (own) .background else .system;
        }
        for (0..n) |i| {
            const up = a.parent[i];
            if (up != no_idx and a.group_of[up] != a.group_of[i]) a.parent[i] = no_idx;
        }
        a.group_sum = @splat(.{});
        for (procs, 0..) |*p, i| {
            const own: Usage = .of(p);
            a.group_sum[@backingInt(a.group_of[i])].add(own);
            var at = a.parent[i];
            for (0..64) |_| {
                if (at == no_idx) break;
                a.sum[at].add(own);
                at = a.parent[at];
            }
        }
    }

    fn isTransparent(p: *const Proc) bool {
        for (transparent) |t| if (std.mem.eql(u8, t, p.nameSlice())) return true;
        return false;
    }

    /// The top process of the application that has its window in process
    /// `i`, or null when `i` has no window. A helper can own the window (the
    /// web process of Steam). Then the application is the process above it.
    fn windowRoot(a: *const App, i: usize) ?usize {
        const wins = &a.sample.wins;
        if (!wins.has(a.sample.procs[i].pid)) return null;
        const own = a.app_of[i];
        var top = i;
        var at = a.parent[i];
        for (0..64) |_| {
            if (at == no_idx or wins.has(a.sample.procs[at].pid)) break;
            const app = a.app_of[at];
            if (app != names.none and (app == own or own == names.none and !a.inTerminal(app))) {
                top = at;
            }
            at = a.parent[at];
        }
        return top;
    }

    fn inTerminal(a: *const App, app: u16) bool {
        return if (a.apps) |x| x.inTerminal(app) else false;
    }

    /// The rule without a window list.
    /// True for a process with a desktop entry, when no process above it
    /// belongs to the same application.
    fn isAppRoot(a: *const App, i: usize) bool {
        const x = a.apps orelse return false;
        const app = a.app_of[i];
        const p = &a.sample.procs[i];
        if (app == names.none or x.inTerminal(app) or p.uid != a.self_uid) return false;
        if (isTransparent(p)) return false;
        var at = a.parent[i];
        for (0..64) |_| {
            if (at == no_idx) return true;
            if (a.app_of[at] == app) return false;
            at = a.parent[at];
        }
        return true;
    }

    /// Emit the sections. Siblings keep the order of `order`.
    fn emitTree(a: *App, order: []const u16) void {
        for (order) |i| {
            a.first_child[i] = no_idx;
            a.last_child[i] = no_idx;
            a.sibling[i] = no_idx;
        }
        for (order) |i| {
            const up = a.parent[i];
            if (up == no_idx) continue;
            if (a.first_child[up] == no_idx) {
                a.first_child[up] = i;
            } else a.sibling[a.last_child[up]] = i;
            a.last_child[up] = i;
        }
        a.pruneExpanded();
        for (0..group_count) |gi| {
            const g: Group = @fromBackingInt(@intCast(gi));
            if (a.group_sum[gi].count == 0) continue;
            a.emit(.{ .group = g });
            if (!a.group_open[gi]) continue;
            for (order) |i| {
                if (a.parent[i] == no_idx and a.group_of[i] == g) a.emitBranch(i, 0);
            }
        }
    }

    fn emitBranch(a: *App, i: u16, depth: u8) void {
        const kids = a.first_child[i] != no_idx;
        const open = kids and a.isExpanded(procKey(&a.sample.procs[i]));
        a.emit(.{ .proc = .{
            .idx = i,
            .depth = depth,
            .has_children = kids,
            .expanded = open,
        } });
        if (!open or depth >= 32) return;
        var kid = a.first_child[i];
        while (kid != no_idx) : (kid = a.sibling[kid]) a.emitBranch(kid, depth + 1);
    }

    fn emit(a: *App, row: Row) void {
        if (a.rows_n >= a.rows.len) return;
        a.rows[a.rows_n] = row;
        a.rows_n += 1;
    }

    // ---- order hold --------------------------------------------------------

    fn saveOrder(a: *App, order: []const u16) void {
        var place: [max_procs]u16 = @splat(no_idx);
        for (order, 0..) |i, k| place[i] = @intCast(k);
        a.rank_n = 0;
        for (a.sample.procs[0..a.sample.proc_n], 0..) |*p, i| {
            if (place[i] == no_idx) continue;
            a.rank_key[a.rank_n] = procKey(p);
            a.rank[a.rank_n] = place[i];
            a.rank_n += 1;
        }
    }

    /// Give the processes their last order. New processes go to the end.
    fn holdOrder(a: *App, order: []u16) void {
        var want: [max_procs]u32 = undefined;
        for (order, 0..) |i, k| {
            const old = a.rankOf(procKey(&a.sample.procs[i]));
            want[i] = if (old) |r| r else max_procs + @as(u32, @intCast(k));
        }
        std.sort.pdq(u16, order, @as(*const [max_procs]u32, &want), struct {
            fn less(w: *const [max_procs]u32, x: u16, y: u16) bool {
                return w[x] < w[y];
            }
        }.less);
    }

    fn rankOf(a: *const App, key: u64) ?u16 {
        var lo: usize = 0;
        var hi = a.rank_n;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (a.rank_key[mid] < key) lo = mid + 1 else hi = mid;
        }
        return if (lo < a.rank_n and a.rank_key[lo] == key) a.rank[lo] else null;
    }

    // ---- folding -----------------------------------------------------------

    pub fn isExpanded(a: *const App, key: u64) bool {
        return std.mem.indexOfScalar(u64, a.expanded[0..a.expanded_n], key) != null;
    }

    /// Forget the trees of processes that ended.
    fn pruneExpanded(a: *App) void {
        var n: usize = 0;
        for (a.expanded[0..a.expanded_n]) |key| {
            if (a.procOf(key) == null) continue;
            a.expanded[n] = key;
            n += 1;
        }
        a.expanded_n = n;
    }

    /// Open or close a section or a process tree. Returns true on a change.
    pub fn setOpen(a: *App, row: usize, open: bool) bool {
        if (!a.page.isProc() or row >= a.rows_n) return false;
        switch (a.rows[row]) {
            .group => |g| {
                if (a.group_open[@backingInt(g)] == open) return false;
                a.group_open[@backingInt(g)] = open;
            },
            .proc => |pr| {
                if (!pr.has_children or pr.expanded == open) return false;
                const key = procKey(&a.sample.procs[pr.idx]);
                if (open) {
                    if (a.expanded_n >= a.expanded.len) return false;
                    a.expanded[a.expanded_n] = key;
                    a.expanded_n += 1;
                } else if (std.mem.indexOfScalar(u64, a.expanded[0..a.expanded_n], key)) |at| {
                    a.expanded_n -= 1;
                    a.expanded[at] = a.expanded[a.expanded_n];
                }
            },
        }
        a.rebuild(true);
        return true;
    }

    pub fn isOpen(a: *const App, row: usize) bool {
        if (row >= a.rows_n) return false;
        return switch (a.rows[row]) {
            .group => |g| a.group_open[@backingInt(g)],
            .proc => |pr| pr.expanded,
        };
    }

    pub fn toggleOpen(a: *App, row: usize) bool {
        return a.setOpen(row, !a.isOpen(row));
    }

    // ---- keyboard ----------------------------------------------------------

    /// Move the selection by `delta` rows and show it.
    pub fn moveSel(a: *App, delta: i32) void {
        const n = a.rowCount();
        if (n == 0) return;
        const t = a.table();
        const last: i32 = @intCast(n - 1);
        const next: i32 = if (a.rowOf(t.sel)) |row|
            std.math.clamp(@as(i32, @intCast(row)) + delta, 0, last)
        else blk: {
            const top: i32 = @intFromFloat(@ceil(t.scroll.pos / vlist.row_h));
            break :blk if (delta < -1) 0 else @min(top, last);
        };
        a.selectRow(@intCast(next));
        t.show(@intCast(next));
    }

    pub fn selectEnd(a: *App, last: bool) void {
        const n = a.rowCount();
        if (n == 0) return;
        const row = if (last) n - 1 else 0;
        a.selectRow(row);
        a.table().show(row);
    }

    /// Left closes the row or goes to its parent row. Right opens the row or
    /// goes to its first child.
    pub fn foldKey(a: *App, open: bool) void {
        if (a.page != .processes) return;
        const row = a.rowOf(a.table().sel) orelse return;
        if (a.setOpen(row, open)) return;
        if (open) {
            if (a.isOpen(row)) a.moveSel(1);
            return;
        }
        const depth: i32 = switch (a.rows[row]) {
            .group => return,
            .proc => |pr| pr.depth,
        };
        var up = row;
        while (up > 0) {
            up -= 1;
            const d: i32 = switch (a.rows[up]) {
                .group => -1,
                .proc => |pr| pr.depth,
            };
            if (d >= depth) continue;
            a.selectRow(up);
            a.table().show(up);
            return;
        }
    }

    // ---- actions -----------------------------------------------------------

    pub fn endArmed(a: *App, now_ns: u64) bool {
        const p = a.selectedProc() orelse return false;
        return a.end_arm_pid == p.pid and now_ns < a.end_arm_until_ns;
    }

    /// The process that "End task" ends, or null. A process that the filter
    /// or a closed section hides is not a target.
    pub fn endTarget(a: *App) ?*const Proc {
        const p = a.selectedProc() orelse return null;
        if (!p.state.endable() or p.kernel) return null;
        return if (a.rowOf(a.table().sel) != null) p else null;
    }

    /// End the selected process. The first call arms the confirmation for
    /// four seconds; the second call inside that window sends SIGTERM.
    pub fn endSelected(a: *App, now_ns: u64) enum { armed, sent, denied, none } {
        const p = a.endTarget() orelse return .none;
        if (a.endArmed(now_ns)) {
            a.end_arm_pid = 0;
            return if (monitor.Monitor.endTask(p.pid)) .sent else .denied;
        }
        a.end_arm_pid = p.pid;
        a.end_arm_until_ns = now_ns + 4 * std.time.ns_per_s;
        return .armed;
    }

    pub fn openMenu(a: *App, key: u64, at: [2]f32) void {
        a.menu_open = true;
        a.menu_kind = switch (a.page) {
            .services => .service,
            .performance => .graph,
            else => .proc,
        };
        a.menu_sub_open = false;
        a.menu_xy = at;
        a.menu_key = key;
        a.cols_menu_open = false;
    }

    pub fn closeMenu(a: *App) void {
        a.menu_open = false;
        a.menu_sub_open = false;
        a.menu_kind = .proc;
    }

    /// True when `at` is on the graph of the CPU page.
    pub fn onCpuGraph(a: *const App, at: [2]f32) bool {
        if (a.page != .performance or a.perf != .cpu) return false;
        return shell.ui.contains(a.cpu_area, at);
    }

    /// The service the context menu acts on.
    pub fn menuService(a: *const App) ?*const extras.Service {
        if (a.menu_kind != .service) return null;
        for (a.services[0..a.service_n]) |*s| if (serviceKey(s) == a.menu_key) return s;
        return null;
    }

    pub fn menuProc(a: *const App) ?*const Proc {
        if (a.menu_kind != .proc) return null;
        return a.procOf(a.menu_key);
    }

    // ---- the other tables --------------------------------------------------

    /// The use of each user.
    pub fn rollupUsers(a: *App) void {
        a.user_n = 0;
        for (a.sample.procs[0..a.sample.proc_n]) |*p| {
            const at = for (a.user_rows[0..a.user_n], 0..) |*r, i| {
                if (r.uid == p.uid) break i;
            } else blk: {
                if (a.user_n >= a.user_rows.len) continue;
                a.user_rows[a.user_n] = .{ .uid = p.uid };
                a.user_n += 1;
                break :blk a.user_n - 1;
            };
            a.user_rows[at].use.add(.of(p));
        }
    }

    fn buildList(a: *App) void {
        a.idx_n = 0;
        const total = switch (a.page) {
            .startup => a.startup_n,
            .services => a.service_n,
            .app_history => a.history.n,
            .users => a.user_n,
            .connections => a.conn_n,
            else => return,
        };
        for (0..total) |i| {
            if (!a.listHit(i)) continue;
            a.idx[a.idx_n] = @intCast(i);
            a.idx_n += 1;
        }
        std.sort.pdq(u16, a.idx[0..a.idx_n], @as(*const App, a), listLess);
    }

    fn listHit(a: *const App, i: usize) bool {
        if (a.filter_len == 0) return true;
        return switch (a.page) {
            .startup => a.filterHit(a.startups[i].nameSlice()) or
                a.filterHit(a.startups[i].publisherSlice()),
            .services => a.filterHit(a.services[i].nameSlice()),
            .app_history => a.filterHit(a.history.entries[i].nameSlice()),
            .users => a.filterHit(a.users.name(a.user_rows[i].uid)),
            .connections => blk: {
                const cn = &a.conns[i];
                var b: [16]u8 = undefined;
                const pid = std.fmt.bufPrint(&b, "{d}", .{cn.pid}) catch "";
                break :blk a.filterHit(cn.nameSlice()) or a.filterHit(cn.localSlice()) or
                    a.filterHit(cn.remoteSlice()) or
                    (cn.pid != 0 and std.mem.startsWith(u8, pid, a.filterSlice()));
            },
            else => true,
        };
    }
};

fn defaultTables() [Page.count]Table {
    var out: [Page.count]Table = @splat(.{});
    for ([_]Page{ .processes, .details, .users }) |p| {
        out[@backingInt(p)].sort = .cpu;
        out[@backingInt(p)].desc = true;
    }
    out[@backingInt(Page.app_history)].sort = .cpu_time;
    out[@backingInt(Page.app_history)].desc = true;
    return out;
}

fn procLess(a: *const App, x: u16, y: u16) bool {
    const t = &a.tables[@backingInt(a.page)];
    const p = &a.sample.procs[x];
    const q = &a.sample.procs[y];
    // A row with children sorts by the sum of its tree.
    const u = &a.sum[x];
    const v = &a.sum[y];
    const o: std.math.Order = switch (t.sort) {
        .status => cmp(@backingInt(p.state), @backingInt(q.state)),
        .cpu => cmp(tenths(u.cpu), tenths(v.cpu)),
        .memory => cmp(u.mem_kib / 100, v.mem_kib / 100),
        .disk => cmp(u.disk_bps / 1024, v.disk_bps / 1024),
        .gpu => cmp(tenths(u.gpu), tenths(v.gpu)),
        .vram => cmp(u.vram_kib, v.vram_kib),
        .pid => cmp(p.pid, q.pid),
        .user => std.ascii.orderIgnoreCase(a.users.name(p.uid), a.users.name(q.uid)),
        .threads => cmp(p.threads, q.threads),
        .ppid => cmp(p.ppid, q.ppid),
        .nice => cmp(p.nice, q.nice),
        else => std.ascii.orderIgnoreCase(a.procName(x), a.procName(y)),
    };
    if (o != .eq) return if (t.desc) o == .gt else o == .lt;
    // Equal rows have one fixed order: the name, then the pid.
    const by_name = std.ascii.orderIgnoreCase(a.procName(x), a.procName(y));
    return if (by_name != .eq) by_name == .lt else p.pid < q.pid;
}

/// The value as the table shows it. Changes that nobody sees move no row.
fn tenths(v: f32) u32 {
    return @intFromFloat(@round(std.math.clamp(v, 0, 10000) * 10));
}

fn listLess(a: *const App, x: u16, y: u16) bool {
    const t = &a.tables[@backingInt(a.page)];
    const text = std.ascii.orderIgnoreCase;
    const o: std.math.Order = switch (a.page) {
        .startup => blk: {
            const p = &a.startups[x];
            const q = &a.startups[y];
            break :blk switch (t.sort) {
                .publisher => text(p.publisherSlice(), q.publisherSlice()),
                .kind => cmp(@intFromBool(p.user_entry), @intFromBool(q.user_entry)),
                .status => cmp(@intFromBool(p.enabled), @intFromBool(q.enabled)),
                else => text(p.nameSlice(), q.nameSlice()),
            };
        },
        .services => blk: {
            const p = &a.services[x];
            const q = &a.services[y];
            break :blk switch (t.sort) {
                .kind => cmp(@intFromBool(p.user_scope), @intFromBool(q.user_scope)),
                .status => cmp(@intFromBool(q.running), @intFromBool(p.running)),
                else => text(p.nameSlice(), q.nameSlice()),
            };
        },
        .app_history => blk: {
            const p = &a.history.entries[x];
            const q = &a.history.entries[y];
            break :blk switch (t.sort) {
                .cpu_time => cmp(p.cpu_ticks, q.cpu_ticks),
                .io_read => cmp(p.io_read_bytes, q.io_read_bytes),
                .io_write => cmp(p.io_write_bytes, q.io_write_bytes),
                else => text(p.nameSlice(), q.nameSlice()),
            };
        },
        .users => blk: {
            const p = &a.user_rows[x];
            const q = &a.user_rows[y];
            break :blk switch (t.sort) {
                .processes => cmp(p.use.count, q.use.count),
                .cpu => cmp(p.use.cpu, q.use.cpu),
                .memory => cmp(p.use.mem_kib, q.use.mem_kib),
                .disk => cmp(p.use.disk_bps, q.use.disk_bps),
                else => text(a.users.name(p.uid), a.users.name(q.uid)),
            };
        },
        .connections => blk: {
            const p = &a.conns[x];
            const q = &a.conns[y];
            break :blk switch (t.sort) {
                .pid => cmp(p.pid, q.pid),
                .proto => cmp(@backingInt(p.proto), @backingInt(q.proto)),
                .local => text(p.localSlice(), q.localSlice()),
                .remote => text(p.remoteSlice(), q.remoteSlice()),
                .status => cmp(@backingInt(p.state), @backingInt(q.state)),
                // Sockets with no known owner go to the end.
                else => if ((p.pid == 0) != (q.pid == 0))
                    (if ((p.pid == 0) != t.desc) .gt else .lt)
                else
                    text(p.nameSlice(), q.nameSlice()),
            };
        },
        else => .eq,
    };
    if (o != .eq) return if (t.desc) o == .gt else o == .lt;
    return x < y;
}

pub fn containsFold(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    for (0..haystack.len - needle.len + 1) |i| {
        if (std.ascii.eqlIgnoreCase(haystack[i..][0..needle.len], needle)) return true;
    }
    return false;
}

// ---- tests -----------------------------------------------------------------

const testing = std.testing;

const TestProc = struct {
    pid: u32,
    ppid: u32 = 1,
    name: []const u8,
    cpu: f32 = 0,
    uid: u32 = 1000,
};

fn testApp(list: []const TestProc) !*App {
    const a = try testing.allocator.create(App);
    a.* = .{};
    fill(a, list);
    a.rebuild(false);
    return a;
}

fn fill(a: *App, list: []const TestProc) void {
    for (list, 0..) |t, i| {
        var p: Proc = .{
            .pid = t.pid,
            .ppid = t.ppid,
            .uid = t.uid,
            .cpu_pct = t.cpu,
            .state = .running,
            .start_epoch = 9,
            .name_len = @intCast(t.name.len),
        };
        for (t.name, 0..) |ch, k| p.name[k] = ch;
        a.sample.procs[i] = p;
    }
    a.sample.proc_n = list.len;
}

fn expectRows(a: *const App, want: []const i32) !void {
    var got: [32]i32 = undefined;
    for (a.rows[0..a.rows_n], got[0..a.rows_n]) |row, *g| g.* = switch (row) {
        .group => |gr| -1 - @as(i32, @backingInt(gr)),
        .proc => |pr| @intCast(a.sample.procs[pr.idx].pid),
    };
    try testing.expectEqualSlices(i32, want, got[0..a.rows_n]);
}

test "trees are closed, and an open tree stays open after a refresh" {
    const list = [_]TestProc{
        .{ .pid = 10, .name = "shell", .cpu = 1 },
        .{ .pid = 11, .ppid = 10, .name = "kid", .cpu = 30 },
        .{ .pid = 12, .ppid = 11, .name = "leaf", .cpu = 5 },
        .{ .pid = 20, .name = "solo", .cpu = 20 },
        .{ .pid = 30, .name = "root-service", .uid = 0 },
    };
    const a = try testApp(&list);
    defer testing.allocator.destroy(a);
    // The tree 10 sorts by its sum (36), before solo (20).
    try expectRows(a, &.{ -2, 10, 20, -3 });
    try testing.expectEqual(@as(f32, 36), a.sum[0].cpu);
    try testing.expectEqual(@as(u32, 4), a.group_sum[1].count);
    try testing.expect(a.toggleOpen(1));
    try expectRows(a, &.{ -2, 10, 11, 20, -3 });
    a.refresh(0);
    try expectRows(a, &.{ -2, 10, 11, 20, -3 });
    try testing.expectEqual(@as(u8, 1), a.rows[2].proc.depth);
    try testing.expect(a.toggleOpen(1));
    try expectRows(a, &.{ -2, 10, 20, -3 });
}

test "a supervisor does not hold the session in one tree" {
    const list = [_]TestProc{
        .{ .pid = 10, .name = "Hyprland" },
        .{ .pid = 11, .ppid = 10, .name = "calico-shell" },
    };
    const a = try testApp(&list);
    defer testing.allocator.destroy(a);
    try expectRows(a, &.{ -2, 11, 10 });
}

test "Apps holds the processes with a window, and the rest is in Background" {
    const list = [_]TestProc{
        .{ .pid = 10, .name = "sway" },
        .{ .pid = 11, .ppid = 10, .name = "bwrap" },
        .{ .pid = 12, .ppid = 11, .name = "bash" },
        .{ .pid = 13, .ppid = 12, .name = "dbus-daemon" },
        .{ .pid = 20, .ppid = 12, .name = "kitty", .cpu = 1 },
        .{ .pid = 21, .ppid = 20, .name = "zsh" },
        .{ .pid = 22, .ppid = 21, .name = "viewer", .cpu = 2 },
    };
    const a = try testApp(&.{});
    defer testing.allocator.destroy(a);
    fill(a, &list);
    a.sample.wins.parse("[{\"pid\": 20}, {\"pid\": 22}]");
    a.rebuild(false);
    for (a.group_of[0..4]) |g| try testing.expectEqual(Group.background, g);
    for (a.group_of[4..7]) |g| try testing.expectEqual(Group.apps, g);
    // The trees are closed. A program with a window is not below its terminal.
    try testing.expectEqual(@as(u32, 3), a.group_sum[0].count);
    try testing.expectEqual(Row{ .group = .apps }, a.rows[0]);
    try testing.expectEqual(@as(u16, 6), a.rows[1].proc.idx);
    try testing.expectEqual(@as(u16, 4), a.rows[2].proc.idx);
    try testing.expectEqual(Row{ .group = .background }, a.rows[3]);
}

test "the selection follows the process and a hold keeps the order" {
    var list = [_]TestProc{
        .{ .pid = 10, .name = "a", .cpu = 30 },
        .{ .pid = 11, .name = "b", .cpu = 20 },
        .{ .pid = 12, .name = "c", .cpu = 10 },
    };
    const a = try testApp(&list);
    defer testing.allocator.destroy(a);
    a.selectRow(3);
    list[2].cpu = 90;
    fill(a, &list);
    a.hold_until_ns = 100;
    a.refresh(50);
    try expectRows(a, &.{ -2, 10, 11, 12 });
    a.refresh(200);
    try expectRows(a, &.{ -2, 12, 10, 11 });
    try testing.expectEqual(@as(?usize, 1), a.rowOf(a.table().sel));
}

test "a pinned row keeps its place while the others sort" {
    const list = [_]TestProc{
        .{ .pid = 10, .name = "a", .cpu = 40 },
        .{ .pid = 11, .name = "b", .cpu = 30 },
        .{ .pid = 12, .name = "c", .cpu = 20 },
        .{ .pid = 13, .name = "d", .cpu = 10 },
    };
    const a = try testApp(&list);
    defer testing.allocator.destroy(a);
    const key = a.keyAt(4);
    a.pinRow(key, 2);
    try expectRows(a, &.{ -2, 10, 13, 11, 12 });
    a.pinRow(key, 4);
    try expectRows(a, &.{ -2, 10, 11, 12, 13 });
    // No place outside the section.
    a.pinRow(key, 0);
    try expectRows(a, &.{ -2, 13, 10, 11, 12 });
}

test "the filter gives a flat list" {
    const list = [_]TestProc{
        .{ .pid = 10, .name = "shell" },
        .{ .pid = 11, .ppid = 10, .name = "Bash" },
    };
    const a = try testApp(&list);
    defer testing.allocator.destroy(a);
    a.filter[0] = 'B';
    a.filter_len = 1;
    a.restart();
    try expectRows(a, &.{11});
}

test "the arrow keys open, close and walk the tree" {
    const list = [_]TestProc{
        .{ .pid = 10, .name = "shell" },
        .{ .pid = 11, .ppid = 10, .name = "kid" },
    };
    const a = try testApp(&list);
    defer testing.allocator.destroy(a);
    a.selectRow(1);
    a.foldKey(true);
    try expectRows(a, &.{ -2, 10, 11 });
    a.foldKey(true);
    try testing.expectEqual(@as(u32, 11), a.selectedProc().?.pid);
    a.foldKey(false);
    try testing.expectEqual(@as(u32, 10), a.selectedProc().?.pid);
    a.foldKey(false);
    try expectRows(a, &.{ -2, 10 });
    a.selectEnd(false);
    try testing.expect(a.selectedProc() == null);
    a.foldKey(false);
    try expectRows(a, &.{-2});
}

test "containsFold ignores the case" {
    try testing.expect(containsFold("calico-shell", "SHELL"));
    try testing.expect(!containsFold("ab", "abc"));
    try testing.expect(containsFold("x", ""));
}

test "endSelected arms first, and another selection disarms" {
    // Pids above the kernel limit: no signal can reach a process.
    const list = [_]TestProc{
        .{ .pid = 4194400, .name = "x" },
        .{ .pid = 4194401, .name = "y" },
    };
    const a = try testApp(&list);
    defer testing.allocator.destroy(a);
    a.selectRow(1);
    try testing.expect(a.endSelected(1000) == .armed);
    a.selectRow(2);
    try testing.expect(!a.endArmed(1001));
    a.selectRow(1);
    try testing.expect(a.endSelected(1002) == .denied);
}

test "the CPU graph has its own context menu" {
    const gpa = std.testing.allocator;
    const a = try gpa.create(App);
    defer gpa.destroy(a);
    a.* = .{ .page = .performance };
    a.cpu_area = .{ .x = 100, .y = 100, .w = 400, .h = 200 };
    try std.testing.expectEqual(CpuGraph.overall, a.cpu_graph);
    try std.testing.expect(a.onCpuGraph(.{ 200, 150 }));
    try std.testing.expect(!a.onCpuGraph(.{ 200, 350 }));
    a.openMenu(0, .{ 200, 150 });
    try std.testing.expectEqual(MenuKind.graph, a.menu_kind);
    try std.testing.expect(a.menuProc() == null and a.menuService() == null);
    a.closeMenu();
    a.perf = .memory;
    try std.testing.expect(!a.onCpuGraph(.{ 200, 150 }));
}

test "rollupUsers groups processes by uid" {
    const list = [_]TestProc{
        .{ .pid = 10, .name = "a", .uid = 0, .cpu = 3 },
        .{ .pid = 11, .name = "b", .uid = 0, .cpu = 4 },
        .{ .pid = 12, .name = "c", .cpu = 1 },
    };
    const a = try testApp(&list);
    defer testing.allocator.destroy(a);
    a.rollupUsers();
    try testing.expectEqual(@as(usize, 2), a.user_n);
    try testing.expectEqual(@as(u32, 2), a.user_rows[0].use.count);
    try testing.expectEqual(@as(f32, 7), a.user_rows[0].use.cpu);
}

test "the run history has the newest command first and no duplicates" {
    const a = try testing.allocator.create(App);
    defer testing.allocator.destroy(a);
    a.* = .{};
    for ([_][]const u8{ "one", "two", "one" }) |cmd| a.pushRunHist(cmd);
    try testing.expectEqual(@as(u8, 2), a.run_hist_n);
    try testing.expectEqualStrings("one", a.runHistAt(0));
    try testing.expectEqualStrings("two", a.runHistAt(1));
}
