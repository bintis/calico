// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! calico-taskmgr: the task manager window of the Calico shell
//! (plugins/taskmgr, design: the layout of the Windows Task Manager, the look
//! of the Calico theme). The binary runs as a plugin applet of the shell:
//! plugin.toml starts run.sh, run.sh starts this binary. One instance at a
//! time per session; a second start activates the open window.
//!
//! Files of the plugin:
//! - monitor.zig: every read of /proc, /sys and the user database.
//! - extras.zig: startup apps, services, app history accumulation.
//! - names.zig: the application name and icon of a process.
//! - windows.zig: the processes that own a window (the section "Apps").
//! - app.zig: the window state (pages, tables, tree, selection).
//! - saved.zig: the state that stays after the window closes.
//! - view.zig, table.zig, cells.zig, perf.zig, panels.zig, pages.zig: drawing.
//! - vlist.zig, fmt.zig, scales.zig: the math of the tables, texts and graphs.
//! - bulk.zig: the large tables that use memory only for their used part.
//! The UI text is in shell/src/locales/taskmgr.zig (English, Chinese).
const std = @import("std");
const shell = @import("shell");
const linux = std.os.linux;

const log_mod = shell.log;
const memory = shell.memory;
const loop_mod = shell.loop;
const timer_mod = shell.timer;
const config = shell.config;
const files = shell.files;
const proc = shell.proc;
const i18n = shell.i18n;
const theme = shell.theme;
const ui_mod = shell.ui;
const wallpaper = shell.wallpaper;
const window_mod = shell.window;
const monitor = @import("monitor.zig");
const extras = @import("extras.zig");
const bulk = @import("bulk.zig");
const cells = @import("cells.zig");
const names = @import("names.zig");
const windows = @import("windows.zig");
const pages = @import("pages.zig");
const panels = @import("panels.zig");
const perf = @import("perf.zig");
const saved = @import("saved.zig");
const app_mod = @import("app.zig");
const table = @import("table.zig");
const view = @import("view.zig");
const vlist = @import("vlist.zig");
const zui = @import("zui");

const Window = window_mod.Window;
const App = app_mod.App;

pub const std_options: std.Options = .{
    .signal_stack_size = null,
    .logFn = log_mod.stdLog,
};

const help =
    \\usage: calico-taskmgr [options]      open the task manager window
    \\       calico-taskmgr COMMAND         talk to the open window
    \\commands:
    \\  state               print the state of the open window
    \\  close               close the open window
    \\  page NAME           show the page NAME (processes, performance,
    \\                       app_history, startup, users, details, services,
    \\                       connections, settings)
    \\  run                 open the run-new-task dialog
    \\  type TEXT           feed TEXT into the focused input
    \\  enter / escape      the matching key of the focused input
    \\  refresh             force one sample now (F5)
    \\  pause               pause or resume the updates (Space)
    \\  set KEY VALUE       set one key of taskmgr.toml and apply it
    \\options:
    \\  --exit-after MS     exit after MS milliseconds (tests)
    \\  -h, --help          print this help and exit
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    memory.tune();
    var exit_after_ms: u64 = 0;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--exit-after") and i + 1 < args.len) {
            i += 1;
            exit_after_ms = std.fmt.parseInt(u64, args[i], 10) catch 0;
        } else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            _ = linux.write(1, help.ptr, help.len);
            return 0;
        } else if ((std.mem.eql(u8, arg, "page") or std.mem.eql(u8, arg, "type") or
            std.mem.eql(u8, arg, "filter")) and i + 1 < args.len)
        {
            i += 1;
            var cmd: [96]u8 = undefined;
            const text = std.fmt.bufPrint(&cmd, "{s} {s}", .{ arg, args[i] }) catch return 2;
            return queryIpc(text);
        } else if (std.mem.eql(u8, arg, "state") or std.mem.eql(u8, arg, "close") or
            std.mem.eql(u8, arg, "run") or std.mem.eql(u8, arg, "enter") or
            std.mem.eql(u8, arg, "escape") or std.mem.eql(u8, arg, "refresh") or
            std.mem.eql(u8, arg, "pause") or std.mem.eql(u8, arg, "inspect"))
        {
            return queryIpc(arg);
        } else if (std.mem.eql(u8, arg, "set") and i + 2 < args.len) {
            var cmd: [256]u8 = undefined;
            const text = std.fmt.bufPrint(&cmd, "set {s} {s}", .{ args[i + 1], args[i + 2] }) catch
                return 2;
            return queryIpc(text);
        } else {
            const msg = "error: unknown argument (run calico-taskmgr --help)\n";
            _ = linux.write(2, msg.ptr, msg.len);
            return 2;
        }
    }
    return run(std.heap.c_allocator, exit_after_ms);
}

/// The runtime of the window: the app state plus the loop, the window, the scan
/// worker and the single-instance socket.
const ServiceScan = struct {
    kind: extras.ServiceKind = .none,
    n: usize = 0,
    services: [extras.max_services]extras.Service = undefined,
};

const ConnScan = struct {
    n: usize = 0,
    conns: [monitor.max_conns]monitor.Conn = undefined,
};

const never = std.math.maxInt(u64);
const ms = std.time.ns_per_ms;
const Flag = std.atomic.Value(bool);

/// How often the worker reads the process list. The pages without processes
/// and a hidden window need only the totals.
const ProcScan = enum(u8) { each, slow, off };

const Session = struct {
    gpa: std.mem.Allocator,
    loop: loop_mod.Loop,
    window: *Window,
    /// init() sets the parts with large tables: a copy of their default value
    /// writes every page.
    app: App = undefined,
    index: names.Index,
    mon: monitor.Monitor = undefined,
    exit_timer: timer_mod.Timer = .{},
    /// The next change of the picture that no event brings (a message ends).
    wake_timer: timer_mod.Timer = .{},
    /// Gives memory back after a burst of work (trim).
    trim_timer: timer_mod.Timer = .{},
    trims_left: u8 = 0,
    heap_start: usize,
    ipc_fd: i32 = -1,
    ipc_handler: loop_mod.Handler = undefined,

    /// The worker writes the inactive buffer, then publishes its index. The UI
    /// copies only the published buffer, so neither side waits on a lock.
    scan_bufs: [2]monitor.Sample = undefined,
    /// The last window list. Only the scan thread uses it.
    wins: windows.List = .{},
    scan_idx: std.atomic.Value(u8) = .init(0),
    scan_new: Flag = .init(false),
    svc_bufs: [2]ServiceScan = undefined,
    svc_idx: std.atomic.Value(u8) = .init(0),
    svc_new: Flag = .init(false),
    conn_bufs: [2]ConnScan = undefined,
    conn_idx: std.atomic.Value(u8) = .init(0),
    conn_new: Flag = .init(false),
    /// scan_fd wakes the UI, work_fd wakes the worker.
    scan_fd: i32 = -1,
    work_fd: i32 = -1,
    scan_handler: loop_mod.Handler = undefined,
    scan_thread: ?std.Thread = null,
    scan_stop: Flag = .init(false),
    scan_paused: Flag = .init(false),
    scan_force: Flag = .init(false),
    scan_procs: std.atomic.Value(ProcScan) = .init(.each),
    scan_period_ms: std.atomic.Value(u32) = .init(1000),
    /// The process of the inspector. The worker reads its command line.
    scan_sel_pid: std.atomic.Value(u32) = .init(0),
    services_due_ns: std.atomic.Value(u64) = .init(never),
    conns_due_ns: std.atomic.Value(u64) = .init(never),

    /// The last left press: a second press on the same target is a double
    /// click.
    press_key: u64 = 0,
    press_ns: u64 = 0,
    hover_row: ?usize = null,
    hidden: bool = false,
    /// The atlas of the lean canvas (see openCanvas).
    atlas: ?*zui.Atlas = null,

    fn of(context: *anyopaque) *Session {
        return @ptrCast(@alignCast(context));
    }

    fn init(s: *Session) void {
        bulk.reset(App, &s.app);
        bulk.reset(monitor.Monitor, &s.mon);
        for (&s.scan_bufs) |*b| bulk.reset(monitor.Sample, b);
        for (&s.svc_bufs) |*b| b.n = 0;
        for (&s.conn_bufs) |*b| b.n = 0;
    }

    // ---- memory --------------------------------------------------------------------

    /// New work can open fonts, decode icons and compile shaders. Give the
    /// memory back when the work ends.
    fn busy(s: *Session) void {
        s.trims_left = 3;
        s.trim_timer.after(1000);
    }

    /// The heap and the fonts that nobody uses, the decoded icons (the GPU has
    /// them) and the clean file pages. The third trim after the work finds the
    /// fonts idle. Then one trim each 30 s is enough.
    fn trim(s: *Session) void {
        const w = s.window;
        s.trims_left -|= 1;
        s.trim_timer.after(if (s.trims_left > 0) 1500 else 30_000);
        w.text.park();
        s.index.icons.dropCache();
        w.text.releasePages();
        _ = memory.trimCode();
        smallHeapPages(s.heap_start);
        memory.trimHeap();
        trimStack();
    }

    fn kick(s: *Session) void {
        const one: u64 = 1;
        _ = linux.write(s.work_fd, std.mem.asBytes(&one).ptr, 8);
    }

    fn forceSample(s: *Session) void {
        s.scan_force.store(true, .release);
        s.kick();
    }

    fn scheduleServices(s: *Session, delay_ms: u64) void {
        s.services_due_ns.store(loop_mod.nowNs() + delay_ms * ms, .release);
        s.kick();
    }

    fn scheduleConns(s: *Session, delay_ms: u64) void {
        s.conns_due_ns.store(loop_mod.nowNs() + delay_ms * ms, .release);
        s.kick();
    }

    // ---- worker ------------------------------------------------------------------

    /// The scan worker. It sleeps until the next sample or until a kick.
    fn scanWorker(s: *Session) void {
        s.index.load();
        s.mon.init();
        var next_ns: u64 = 0;
        var tick: u64 = 0;
        while (true) {
            const before = loop_mod.nowNs();
            const paused = s.scan_paused.load(.acquire);
            const due = @min(
                if (paused and tick >= 2) never else next_ns,
                @min(s.services_due_ns.load(.acquire), s.conns_due_ns.load(.acquire)),
            );
            if (due > before) s.workerSleep(due - before, due == never);
            if (s.scan_stop.load(.acquire)) return;
            const now = loop_mod.nowNs();
            const forced = s.scan_force.swap(false, .acq_rel);
            var fresh = false;
            if (forced or (now >= next_ns and (!paused or tick < 2))) {
                s.takeSample(now, tick, forced);
                fresh = true;
                tick += 1;
                // The first rates need two samples. The second one comes soon.
                const period = @as(u64, s.scan_period_ms.load(.acquire)) * ms;
                next_ns = now + if (tick == 1) 300 * ms else period;
            }
            if (now >= s.services_due_ns.load(.acquire)) {
                s.services_due_ns.store(never, .release);
                s.scanServices();
                fresh = true;
            }
            if (now >= s.conns_due_ns.load(.acquire)) {
                s.conns_due_ns.store(never, .release);
                s.scanConns();
                fresh = true;
            }
            if (!fresh) continue;
            const one: u64 = 1;
            _ = linux.write(s.scan_fd, std.mem.asBytes(&one).ptr, 8);
        }
    }

    fn workerSleep(s: *Session, ns: u64, forever: bool) void {
        var fds = [1]linux.pollfd{.{ .fd = s.work_fd, .events = linux.POLL.IN, .revents = 0 }};
        const wait: i32 = if (forever) -1 else @intCast(@min(ns / ms + 1, 60_000));
        _ = linux.poll(&fds, 1, wait);
        if (fds[0].revents != 0) _ = loop_mod.drain(s.work_fd);
    }

    fn takeSample(s: *Session, now: u64, tick: u64, forced: bool) void {
        const at: usize = 1 - @as(usize, s.scan_idx.load(.acquire));
        const out = &s.scan_bufs[at];
        out.sel_pid = s.scan_sel_pid.load(.acquire);
        const full = forced or tick < 2 or switch (s.scan_procs.load(.acquire)) {
            .each => true,
            .slow => tick % 5 == 0,
            .off => false,
        };
        if (full) {
            s.mon.sample(out, now, if (tick < 2 or tick % 5 == 0) .all else .known);
            windows.update(&s.wins);
            out.wins = s.wins;
        } else s.mon.totals(out, now);
        s.scan_idx.store(@intCast(at), .release);
        s.scan_new.store(true, .release);
    }

    /// Read the services. runit has small files; systemd needs one child.
    fn scanServices(s: *Session) void {
        const at: usize = 1 - @as(usize, s.svc_idx.load(.acquire));
        const out = &s.svc_bufs[at];
        out.kind = extras.serviceManager();
        out.n = 0;
        switch (out.kind) {
            .runit => out.n = extras.scanServicesRunit(&out.services),
            .systemd => {
                var tmp: std.heap.ArenaAllocator = .init(s.gpa);
                defer tmp.deinit();
                const argv = [_][]const u8{
                    "systemctl",   "list-units", "--type=service", "--all",
                    "--no-legend", "--no-pager", "--plain",
                };
                if (proc.runCapture(tmp.allocator(), &argv, 1 << 16)) |text| {
                    out.n = extras.scanServicesSystemd(text, &out.services);
                }
            },
            .none => {},
        }
        s.svc_idx.store(@intCast(at), .release);
        s.svc_new.store(true, .release);
    }

    /// Read the socket tables, then find the owners in /proc/<pid>/fd.
    fn scanConns(s: *Session) void {
        const at: usize = 1 - @as(usize, s.conn_idx.load(.acquire));
        const out = &s.conn_bufs[at];
        out.n = monitor.scanSocketTables(&out.conns);
        monitor.resolveConnOwners(out.conns[0..out.n]);
        s.conn_idx.store(@intCast(at), .release);
        s.conn_new.store(true, .release);
    }

    // ---- new data ------------------------------------------------------------------

    fn useSample(s: *Session) void {
        const a = &s.app;
        const in = &s.scan_bufs[s.scan_idx.load(.acquire)];
        if (a.apps == null) a.apps = &s.index;
        if (in.has_procs) {
            a.sample.copyFrom(in);
            a.history.accumulate(&a.sample);
            a.rollupUsers();
        } else inline for (@typeInfo(monitor.Sample).@"struct".field_names) |f| {
            // The totals only: the last process list stays.
            const keep = comptime for ([_][]const u8{
                "procs",     "proc_n",      "proc_total", "thread_total",    "overflow",
                "has_procs", "sel_cmdline", "sel_exe",    "sel_cmdline_len", "sel_exe_len",
                "sel_pid",   "wins",
            }) |k| {
                if (std.mem.eql(u8, k, f)) break true;
            } else false;
            if (!keep) @field(a.sample, f) = @field(in, f);
        }
        const p = &a.sample;
        // The first sample has no rates. It gives the rows but no graph point.
        if (a.ready) {
            a.cpu_hist.push(p.cpu_pct);
            a.cpu_sys_hist.push(p.cpu_sys_pct);
            a.mem_hist.push(p.mem.usedPercent());
            a.gpu_hist.push(p.gpu.busy orelse 0);
            a.net_rx_hist.push(@floatFromInt(p.net_rx_bps));
            a.net_tx_hist.push(@floatFromInt(p.net_tx_bps));
            a.disk_r_hist.push(@floatFromInt(p.disk_read_bps));
            a.disk_w_hist.push(@floatFromInt(p.disk_write_bps));
            for (0..p.core_n) |i| {
                a.core_hist[i].push(p.core_pct[i]);
                a.core_sys_hist[i].push(p.core_sys_pct[i]);
            }
        }
        a.ready = true;
    }

    fn onPageEntered(s: *Session) void {
        const a = &s.app;
        a.closeMenu();
        a.cols_menu_open = false;
        a.rebuild(false);
        switch (a.page) {
            .startup => s.scanStartup(),
            .services => s.scheduleServices(0),
            .connections => s.scheduleConns(0),
            else => {},
        }
        s.setScanMode();
        s.window.invalidate();
    }

    fn setPage(s: *Session, page: app_mod.Page) void {
        if (s.app.page == page) return;
        s.app.page = page;
        s.onPageEntered();
    }

    /// Tell the worker what the current page needs.
    fn setScanMode(s: *Session) void {
        const mode: ProcScan = if (s.hidden) .off else switch (s.app.page) {
            .processes, .details, .users, .app_history => .each,
            else => .slow,
        };
        const old = s.scan_procs.swap(mode, .acq_rel);
        if (mode == .each and old != .each and s.app.update_speed != .paused) s.forceSample();
    }

    fn scanStartup(s: *Session) void {
        s.app.startup_n = extras.scanStartupApps(&s.app.startups);
        s.app.rebuild(false);
    }

    fn setInspector(s: *Session, open: bool) void {
        s.app.inspector_open = open;
        s.syncInspector();
        s.window.invalidate();
    }

    /// The worker reads the command line of the selected process.
    fn syncInspector(s: *Session) void {
        const a = &s.app;
        const p = if (a.inspector_open) a.selectedProc() else null;
        const pid: u32 = if (p) |pp| pp.pid else 0;
        if (s.scan_sel_pid.swap(pid, .acq_rel) != pid and pid != 0) s.forceSample();
    }

    // ---- text inputs -----------------------------------------------------------------

    fn startFilter(s: *Session) void {
        s.app.editing_filter = true;
        s.app.preedit_len = 0;
        const r = view.searchRect(@floatFromInt(s.window.width));
        s.window.wantTextInput(true, .{
            .x = @intFromFloat(r.x + 34),
            .y = @intFromFloat(r.y),
            .w = @intFromFloat(r.w - 60),
            .h = @intFromFloat(r.h),
        });
        s.window.invalidate();
    }

    fn stopFilter(s: *Session) void {
        if (!s.app.editing_filter) return;
        s.app.editing_filter = false;
        s.app.preedit_len = 0;
        s.window.wantTextInput(false, .{});
        s.window.invalidate();
    }

    /// Append whole characters to an input buffer. Returns the new length.
    fn append(buf: []u8, len: usize, text: []const u8) usize {
        var n = @min(text.len, buf.len - len);
        while (n > 0 and n < text.len and text[n] & 0xC0 == 0x80) n -= 1;
        for (text[0..n], buf[len..][0..n]) |ch, *d| d.* = ch;
        return len + n;
    }

    fn appendFilter(s: *Session, text: []const u8) void {
        const a = &s.app;
        a.filter_len = @intCast(append(&a.filter, a.filter_len, text));
        a.restart();
        s.window.invalidate();
    }

    fn setFilter(s: *Session, text: []const u8) void {
        s.app.filter_len = 0;
        s.appendFilter(text);
    }

    fn appendRun(s: *Session, text: []const u8) void {
        const a = &s.app;
        a.run_len = @intCast(append(&a.run_buf, a.run_len, text));
        s.window.invalidate();
    }

    // ---- run dialog --------------------------------------------------------------------

    fn openRunDialog(s: *Session) void {
        s.stopFilter();
        const a = &s.app;
        a.closeMenu();
        a.cols_menu_open = false;
        a.run_open = true;
        a.editing_run = true;
        a.run_failed_until_ns = 0;
        const w: f32 = @floatFromInt(s.window.width);
        const h: f32 = @floatFromInt(s.window.height);
        s.window.wantTextInput(true, .{
            .x = @intFromFloat(@max(0, w / 2 - 190)),
            .y = @intFromFloat(h / 2 - 40),
            .w = 380,
            .h = 34,
        });
        s.window.invalidate();
    }

    fn closeRunDialog(s: *Session) void {
        const a = &s.app;
        if (!a.run_open) return;
        a.run_open = false;
        a.editing_run = false;
        a.run_len = 0;
        a.preedit_len = 0;
        s.window.wantTextInput(false, .{});
        s.window.invalidate();
    }

    /// Run the command of the dialog detached and remember it.
    fn submitRunTask(s: *Session) void {
        const a = &s.app;
        const cmd = std.mem.trim(u8, a.run_buf[0..a.run_len], " \t");
        if (cmd.len == 0) return s.closeRunDialog();
        // A simple command starts directly, so a wrong name gives an error.
        // A command with shell characters goes through the shell.
        const simple = std.mem.indexOfAny(u8, cmd, "|&;<>$`\\\"'(){}[]*?~#") == null;
        const ran = if (simple) blk: {
            var words: [16][]const u8 = undefined;
            var n: usize = 0;
            var it = std.mem.tokenizeAny(u8, cmd, " \t");
            while (it.next()) |w| {
                if (n >= words.len) break :blk proc.launchShell(cmd);
                words[n] = w;
                n += 1;
            }
            break :blk proc.launch(words[0..n]);
        } else proc.launchShell(cmd);
        if (ran) {
            a.pushRunHist(cmd);
            s.closeRunDialog();
        } else {
            a.run_failed_until_ns = loop_mod.nowNs() + 4 * std.time.ns_per_s;
            s.window.invalidate();
        }
    }

    // ---- actions -------------------------------------------------------------------------

    fn notice(s: *Session, n: app_mod.Notice) void {
        s.app.notice = n;
        s.app.notice_until_ns = loop_mod.nowNs() + 4 * std.time.ns_per_s;
    }

    fn endTask(s: *Session) void {
        switch (s.app.endSelected(loop_mod.nowNs())) {
            .denied => s.notice(.end_denied),
            .sent => s.forceSample(),
            else => {},
        }
        s.window.invalidate();
    }

    fn menuAction(s: *Session, item: app_mod.MenuItem) void {
        const a = &s.app;
        defer s.window.invalidate();
        if (item == .priority) {
            a.menu_sub_open = true;
            return;
        }
        const key = a.menu_key;
        const p = a.menuProc();
        a.closeMenu();
        const t = p orelse return;
        switch (item) {
            .end_task => {
                if (monitor.Monitor.endTask(t.pid)) s.forceSample() else s.notice(.end_denied);
            },
            .end_tree => {
                const list = a.sample.procs[0..a.sample.proc_n];
                const ended = monitor.Monitor.endTree(list, t.pid);
                if (ended > 0) s.forceSample() else s.notice(.end_denied);
            },
            .open_location => {
                var eb: [256]u8 = undefined;
                const exe = monitor.Monitor.exePath(t.pid, &eb);
                if (exe.len == 0) return;
                _ = proc.launch(&.{ "xdg-open", std.fs.path.dirname(exe) orelse "/" });
            },
            .copy => {
                var cb: [128]u8 = undefined;
                const args = .{ t.pid, t.nameSlice() };
                const text = std.fmt.bufPrint(&cb, "{d} {s}", args) catch return;
                _ = proc.launch(&.{ "wl-copy", text });
            },
            .go_details => {
                a.filter_len = 0;
                s.setPage(.details);
                a.table().sel = key;
                if (a.rowOf(key)) |row| a.table().show(row);
            },
            .properties => s.setInspector(true),
            .priority, .sep1, .sep2 => {},
        }
    }

    /// Set the nice value of the menu process. A lower value needs root.
    fn prioAction(s: *Session, i: usize) void {
        const a = &s.app;
        const p = a.menuProc();
        a.closeMenu();
        if (p) |pp| {
            if (monitor.Monitor.setPriority(pp.pid, app_mod.prio_nice[i])) {
                s.forceSample();
            } else s.notice(.prio_denied);
        }
        s.window.invalidate();
    }

    /// Control a service with the tool of its service manager. The list is read
    /// again after the action, so it shows what really happened.
    fn serviceAction(s: *Session, i: usize) void {
        const a = &s.app;
        const found = a.menuService();
        a.closeMenu();
        s.window.invalidate();
        const svc = found orelse return;
        const name = svc.nameSlice();
        const verb = switch (i) {
            0 => "start",
            1 => "stop",
            2 => "restart",
            else => {
                _ = proc.launch(&.{ "wl-copy", name });
                return;
            },
        };
        var buf: [256]u8 = undefined;
        switch (a.service_kind) {
            .runit => {
                var db: [160]u8 = undefined;
                const dir = extras.runitSvcDir(svc.user_scope, &db);
                const path = std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir, name }) catch return;
                _ = proc.launch(&.{ "sv", verb, path });
            },
            .systemd => {
                const unit = std.fmt.bufPrint(&buf, "{s}.service", .{name}) catch return;
                _ = proc.launch(&.{ "systemctl", verb, unit });
            },
            .none => return,
        }
        s.scheduleServices(1200);
    }

    fn setSpeed(s: *Session, sp: app_mod.UpdateSpeed) void {
        s.app.update_speed = sp;
        s.scan_period_ms.store(@intCast(sp.periodNs() / ms), .release);
        s.scan_paused.store(sp == .paused, .release);
        if (sp != .paused) s.forceSample();
        saved.save(&s.app);
        s.window.invalidate();
    }

    // ---- pointer -------------------------------------------------------------------------

    fn isDouble(s: *Session, key: u64) bool {
        const now = loop_mod.nowNs();
        const yes = s.press_key == key and now -| s.press_ns < 400 * ms;
        s.press_key = if (yes) 0 else key;
        s.press_ns = now;
        return yes;
    }

    /// The pointer or the keys are at work: the rows keep their order.
    fn hold(s: *Session) void {
        s.app.hold_until_ns = loop_mod.nowNs() + 2 * std.time.ns_per_s;
    }

    fn pressRow(s: *Session, at: [2]f32) void {
        const a = &s.app;
        const row = table.rowAt(a, at) orelse {
            a.table().sel = 0;
            s.syncInspector();
            return;
        };
        s.hold();
        const key = a.keyAt(row);
        if (table.onChevron(a, row, at)) {
            s.press_key = 0;
            _ = a.toggleOpen(row);
            return;
        }
        a.selectRow(row);
        if (s.isDouble(key) and a.page.isProc()) switch (a.rows[row]) {
            .group => _ = a.toggleOpen(row),
            .proc => a.inspector_open = true,
        };
        s.syncInspector();
    }

    fn rightPress(s: *Session, id: u32, at: [2]f32) void {
        const a = &s.app;
        defer s.window.invalidate();
        if (a.run_open) return;
        a.closeMenu();
        a.cols_menu_open = false;
        if (id >= table.id_col and id < table.id_resize and a.page == .processes) {
            a.cols_menu_open = true;
            a.cols_menu_xy = at;
            return;
        }
        // A press behind an open menu can be on the graph or on a row.
        if (id == perf.id_graph or id == panels.id_dismiss) {
            if (a.onCpuGraph(at)) return a.openMenu(0, at);
        }
        const row = table.rowAt(a, at) orelse return;
        if (id != table.id_rows and id != panels.id_dismiss) return;
        if (!a.page.isProc() and a.page != .services) return;
        if (a.page.isProc() and a.rows[row] == .group) return;
        a.selectRow(row);
        s.syncInspector();
        a.openMenu(a.keyAt(row), at);
    }

    fn pressBar(s: *Session, at: [2]f32) void {
        const a = &s.app;
        const t = a.table();
        const th = vlist.thumb(t.rows.h, t.scroll.extent, t.scroll.pos) orelse return;
        const y = at[1] - t.rows.y;
        if (y >= th.y and y < th.y + th.h) {
            a.drag = .{ .thumb = y - th.y };
        } else {
            // The track moves by one page to the pointer.
            const page = t.rows.h - vlist.row_h;
            _ = t.scroll.scrollBy(if (y < th.y) -page else page, t.viewH());
        }
    }

    fn pressColumn(s: *Session, i: usize, at: [2]f32) void {
        const a = &s.app;
        const t = a.table();
        if (i + 1 >= t.cols_n) return;
        if (s.isDouble(table.id_resize + i)) {
            for ([2]usize{ i, i + 1 }) |c| t.widths[@backingInt(t.cols[c].id)] = 0;
            saved.save(a);
            return;
        }
        // Keep the widths of the screen, so no other column moves in the drag.
        for (t.cols[1..t.cols_n]) |col| t.widths[@backingInt(col.id)] = col.w;
        a.drag = .{ .column = .{ .index = i, .x = at[0], .a = t.cols[i], .b = t.cols[i + 1] } };
    }

    fn press(s: *Session, id: u32, at: [2]f32) void {
        const a = &s.app;
        const w = s.window;
        defer w.invalidate();
        if (id > view.id_edge and id <= view.id_edge + 10) return w.startResize(id - view.id_edge);
        if (id != view.id_search and id != view.id_search_clear and !a.run_open) s.stopFilter();
        switch (id) {
            view.id_win_drag => {
                if (s.isDouble(id)) w.toggleMaximize() else w.startMove();
            },
            table.id_rows => s.pressRow(at),
            table.id_bar => s.pressBar(at),
            panels.id_divider => {
                if (s.isDouble(id)) {
                    a.inspector_w = App.default_inspector_w;
                    saved.save(a);
                    return;
                }
                a.drag = .{ .divider = .{
                    .x = at[0],
                    .w = panels.inspectorWidth(a, s.pageWidth()),
                } };
            },
            else => if (id >= table.id_resize and id < table.id_resize + vlist.max_cols) {
                s.pressColumn(id - table.id_resize, at);
            },
        }
    }

    fn pageWidth(s: *const Session) f32 {
        return @as(f32, @floatFromInt(s.window.width)) - view.nav_w;
    }

    fn motion(s: *Session, at: [2]f32) void {
        const a = &s.app;
        a.pointer = at;
        const t = a.table();
        switch (a.drag) {
            .none => {
                const row = a.hoverRow(at);
                if (row != null) s.hold();
                if (row != s.hover_row) {
                    s.hover_row = row;
                    s.window.invalidate();
                }
            },
            .thumb => |grab| {
                const top = at[1] - t.rows.y - grab;
                t.jump(vlist.posOfThumb(t.rows.h, t.scroll.extent, top));
                s.window.invalidate();
            },
            .column => |d| {
                const wide = vlist.resize(d.a, d.b, at[0] - d.x);
                if (d.index > 0) t.widths[@backingInt(d.a.id)] = wide[0];
                t.widths[@backingInt(d.b.id)] = wide[1];
                s.window.invalidate();
            },
            .divider => |d| {
                a.inspector_w = d.w - (at[0] - d.x);
                a.inspector_w = panels.inspectorWidth(a, s.pageWidth());
                s.window.invalidate();
            },
        }
    }

    fn updateCursor(s: *Session) void {
        const w = s.window;
        const id = w.hover;
        w.setCursor(switch (s.app.drag) {
            .column, .divider => .col_resize,
            .thumb => .default,
            .none => switch (id) {
                view.id_edge + 1, view.id_edge + 2 => .ns_resize,
                view.id_edge + 4, view.id_edge + 8 => .ew_resize,
                view.id_edge + 5, view.id_edge + 10 => .nwse_resize,
                view.id_edge + 6, view.id_edge + 9 => .nesw_resize,
                panels.id_divider => .col_resize,
                else => if (id >= table.id_resize and id < table.id_resize + vlist.max_cols)
                    .col_resize
                else
                    .default,
            },
        });
    }

    fn endDrag(s: *Session) bool {
        const a = &s.app;
        if (a.drag == .none) return false;
        if (a.drag != .thumb) saved.save(a);
        a.drag = .none;
        s.updateCursor();
        s.window.invalidate();
        return true;
    }

    fn scroll(s: *Session, dy: f32, finger: bool) void {
        const a = &s.app;
        if (!a.page.hasTable() or a.run_open) return;
        const t = a.table();
        if (a.menu_open or a.cols_menu_open) {
            a.closeMenu();
            a.cols_menu_open = false;
        }
        const now = loop_mod.nowNs();
        a.bar_until_ns = now + 1200 * ms;
        s.hold();
        // A touchpad gives many small steps: the rows follow the finger. A
        // wheel gives large steps: the rows ease to the new place.
        if (finger) t.jump(t.scroll.pos + dy * 0.4) else _ = t.scroll.scrollBy(dy * 1.5, t.viewH());
        s.window.invalidate();
    }
};

fn onScanReady(context: *anyopaque, _: u32) void {
    const s = Session.of(context);
    const a = &s.app;
    _ = loop_mod.drain(s.scan_fd);
    const now = loop_mod.nowNs();
    const sample = s.scan_new.swap(false, .acq_rel);
    if (sample) s.useSample();
    if (s.svc_new.swap(false, .acq_rel)) {
        const in = &s.svc_bufs[s.svc_idx.load(.acquire)];
        a.service_kind = in.kind;
        a.service_n = in.n;
        bulk.copy(extras.Service, a.services[0..in.n], in.services[0..in.n]);
        a.services_ready = true;
    }
    if (s.conn_new.swap(false, .acq_rel)) {
        const in = &s.conn_bufs[s.conn_idx.load(.acquire)];
        a.conn_n = in.n;
        bulk.copy(monitor.Conn, a.conns[0..in.n], in.conns[0..in.n]);
        a.conns_ready = true;
        // The page stays current. The owner search is costly, so it is slower.
        if (a.page == .connections and !s.hidden and a.update_speed != .paused) {
            s.scheduleConns(@max(2000, 2 * a.update_speed.periodNs() / ms));
        }
    }
    if (a.page.hasTable()) a.refresh(now);
    s.syncInspector();
    if (!s.hidden) s.window.invalidate();
}

/// Runs after each batch of events. A hidden window stops its process scans.
fn afterEvents(context: *anyopaque, w: *Window) void {
    const s = Session.of(context);
    openCanvas(s, w);
    if (w.suspended == s.hidden) return;
    s.hidden = w.suspended;
    s.setScanMode();
    // A hidden window shows nothing. Give back the canvas image, the layers
    // and the staging memory of the GPU. The next frame makes them again.
    if (s.hidden) {
        if (w.canvas) |cv| cv.trim();
        return;
    }
    if (s.app.page == .connections) s.scheduleConns(0);
    w.invalidate();
}

/// Open the canvas before the window does. The default canvas of the window
/// uses mailbox present with four swapchain images. It also keeps spare
/// atlas pages and up to 4 MB of staging memory in each frame slot. This
/// canvas uses FIFO present, the fewest swapchain images and lean buffers,
/// like the surfaces of the shell. It needs about 30 MB less GPU memory.
/// If this fails, the window opens its default canvas.
fn openCanvas(s: *Session, w: *Window) void {
    if (w.canvas != null or w.canvas_failed or !w.configured) return;
    if (w.width == 0 or w.height == 0) return;
    const surface = w.surface orelse return;
    const atlas = s.atlas orelse zui.Atlas.open(s.gpa, w.display) catch return;
    s.atlas = atlas;
    const sf: zui.Surface = .{ .display = w.display, .window = surface };
    const options: zui.Options = .{ .present = .fifo };
    w.canvas = zui.Canvas.openShared(s.gpa, atlas, sf, w.size(), options) catch null;
}

fn onExitTimer(context: *anyopaque) void {
    Session.of(context).window.open = false;
}

fn onTrim(context: *anyopaque) void {
    Session.of(context).trim();
}

extern "c" fn sbrk(increment: isize) *anyopaque;

/// Exclude the heap from huge pages. The heap has holes after the start, and
/// the kernel otherwise fills each hole again: one page of 2 MB replaces the
/// few small pages in use. Child processes do not inherit this setting.
fn smallHeapPages(start: usize) void {
    const end = std.mem.alignBackward(usize, @intFromPtr(sbrk(0)), std.heap.pageSize());
    if (end <= start) return;
    _ = linux.madvise(@ptrFromInt(start), end - start, linux.MADV.NOHUGEPAGE);
}

/// Give back the stack pages of deep calls that ended (the shader compiler,
/// the configuration). The kernel keeps them until the process ends. Nothing
/// lives below the frame of this function except the signal red zone.
noinline fn trimStack() void {
    const page = std.heap.pageSize();
    const keep = 32 << 10;
    const size = 1 << 20;
    const top = std.mem.alignBackward(usize, @frameAddress() - keep, page);
    _ = linux.madvise(@ptrFromInt(top - size), size, linux.MADV.DONTNEED);
}

fn onWake(context: *anyopaque) void {
    Session.of(context).window.invalidate();
}

/// True for a key event that inserts text (no control modifier, printable).
fn textKey(k: anytype) bool {
    return !k.ctrl and !k.alt and !k.logo and k.text.len > 0 and
        k.text[0] >= 0x20 and k.text[0] != 0x7f;
}

fn build(context: *anyopaque, ui: *ui_mod.Ui) void {
    const s = Session.of(context);
    const a = &s.app;
    const now = loop_mod.nowNs();
    view.build(a, ui, now);
    // Draw again when the next message or state ends.
    var next: u64 = never;
    const ends = [_]u64{
        a.bar_until_ns,    a.end_arm_until_ns,
        a.notice_until_ns, a.run_failed_until_ns,
    };
    for (ends) |t| {
        if (t > now) next = @min(next, t);
    }
    if (next != never) s.wake_timer.after((next - now) / ms + 10);
}

const key_backspace = 0xff08;
const key_enter = 0xff0d;
const key_kp_enter = 0xff8d;
const key_escape = 0xff1b;
const key_home = 0xff50;
const key_left = 0xff51;
const key_up = 0xff52;
const key_right = 0xff53;
const key_down = 0xff54;
const key_page_up = 0xff55;
const key_page_down = 0xff56;
const key_end = 0xff57;
const key_menu = 0xff67;
const key_f5 = 0xffc2;
const key_delete = 0xffff;

fn onKey(s: *Session, k: anytype) void {
    const a = &s.app;
    const w = s.window;
    defer w.invalidate();
    // While the control key is down the rows keep their order, like in the
    // Windows Task Manager. A modifier release is the only release event.
    if (k.sym == 0xffe3 or k.sym == 0xffe4) {
        a.frozen = k.pressed;
        return;
    }
    if (!k.pressed) return;
    if (!k.ctrl) a.frozen = false;
    if (a.run_open) {
        switch (k.sym) {
            key_escape => s.closeRunDialog(),
            key_enter, key_kp_enter => s.submitRunTask(),
            key_backspace => a.run_len = @intCast(files.popUtf8(&a.run_buf, a.run_len)),
            else => if (textKey(k)) s.appendRun(k.text),
        }
        return;
    }
    if (a.menu_open or a.cols_menu_open) {
        if (k.sym == key_escape) {
            a.closeMenu();
            a.cols_menu_open = false;
        }
        return;
    }
    if (k.ctrl and (k.sym == 'f' or k.sym == 'F')) return s.startFilter();
    if (k.alt and (k.sym == 'n' or k.sym == 'N')) return s.openRunDialog();
    if (k.ctrl and (k.sym == 'q' or k.sym == 'w')) {
        w.open = false;
        return;
    }
    if (k.sym == key_f5) return s.forceSample();

    const lists = a.page.hasTable();
    const page: i32 = @intCast(a.table().rowsPerPage());
    switch (k.sym) {
        key_up, key_down, key_page_up, key_page_down => if (lists) {
            s.hold();
            a.moveSel(switch (k.sym) {
                key_up => -1,
                key_down => 1,
                key_page_up => -page,
                else => page,
            });
            return s.syncInspector();
        },
        else => {},
    }
    if (a.editing_filter) {
        switch (k.sym) {
            key_escape => if (a.filter_len > 0) s.setFilter("") else s.stopFilter(),
            key_enter, key_kp_enter => s.stopFilter(),
            key_backspace => {
                a.filter_len = if (k.ctrl) 0 else @intCast(files.popUtf8(&a.filter, a.filter_len));
                a.restart();
            },
            else => if (textKey(k)) s.appendFilter(k.text),
        }
        return;
    }
    switch (k.sym) {
        ' ' => s.setSpeed(if (a.update_speed == .paused) .normal else .paused),
        key_home, key_end => if (lists) {
            s.hold();
            a.selectEnd(k.sym == key_end);
            s.syncInspector();
        },
        key_left, key_right => {
            s.hold();
            a.foldKey(k.sym == key_right);
            s.syncInspector();
        },
        key_enter, key_kp_enter => if (a.page.isProc()) {
            if (a.selectedProc() != null) {
                s.setInspector(!a.inspector_open);
            } else if (a.rowOf(a.table().sel)) |row| _ = a.toggleOpen(row);
        },
        key_menu => if (a.page == .performance and a.perf == .cpu) {
            a.openMenu(0, .{ a.cpu_area.x + 60, a.cpu_area.y + 60 });
        } else if (a.rowOf(a.table().sel)) |row| {
            const t = a.table();
            const y = @as(f32, @floatFromInt(row + 1)) * vlist.row_h - t.scroll.pos;
            const at = [2]f32{ t.rows.x + 60, t.rows.y + std.math.clamp(y, 0, t.rows.h) };
            const menu = if (a.page.isProc()) a.selectedProc() != null else a.page == .services;
            if (menu) a.openMenu(a.table().sel, at);
        },
        key_delete => s.endTask(),
        key_escape => if (a.end_arm_until_ns > loop_mod.nowNs() and a.end_arm_pid != 0) {
            a.end_arm_pid = 0;
        } else if (a.filter_len > 0) {
            s.setFilter("");
        } else if (a.inspector_open) s.setInspector(false),
        // Type to search.
        else => if (lists and textKey(k)) {
            s.startFilter();
            s.appendFilter(k.text);
        },
    }
}

fn event(context: *anyopaque, w: *Window, ev: window_mod.Event) void {
    const s = Session.of(context);
    const a = &s.app;
    switch (ev) {
        .motion, .leave => {},
        else => s.busy(),
    }
    switch (ev) {
        .press => |p| switch (p.button) {
            .left => s.press(p.id, p.at),
            .right => s.rightPress(p.id, p.at),
            else => {},
        },
        .release => |r| if (r.button == .left) {
            if (!s.endDrag()) click(s, r.id);
        },
        .motion => |at| s.motion(at),
        .leave => {
            a.pointer = null;
            a.frozen = false;
            s.hover_row = null;
            a.hold_until_ns = 0;
            w.invalidate();
        },
        .hover => |id| {
            s.updateCursor();
            // The entry with an arrow opens its list, another entry closes it.
            if (a.menu_open and id >= panels.id_menu and id < panels.id_prio) {
                const item: app_mod.MenuItem = @fromBackingInt(@intCast(id - panels.id_menu));
                a.menu_sub_open = item == .priority;
            }
            if (id == panels.id_graph_change) a.menu_sub_open = true;
            if (id == panels.id_graph_kernel) a.menu_sub_open = false;
        },
        .scroll => |sc| if (sc.at[0] >= view.nav_w) s.scroll(sc.dy, sc.finger),
        .key => |k| onKey(s, k),
        .commit => |text| {
            a.preedit_len = 0;
            if (a.editing_run) s.appendRun(text) else if (a.editing_filter) s.appendFilter(text);
        },
        .preedit => |text| {
            a.preedit_len = @intCast(Session.append(&a.preedit, 0, text));
            w.invalidate();
        },
        .resized => {},
    }
}

/// A finished click (press and release on one id).
fn click(s: *Session, id: u32) void {
    const a = &s.app;
    const w = s.window;
    if (id == 0) return;
    defer w.invalidate();
    switch (id) {
        pages.id_run_ok => return s.submitRunTask(),
        pages.id_run_cancel, pages.id_run_dismiss => return s.closeRunDialog(),
        panels.id_dismiss => {
            a.closeMenu();
            a.cols_menu_open = false;
        },
        panels.id_graph_change => a.menu_sub_open = true,
        panels.id_graph_kernel => {
            a.show_kernel = !a.show_kernel;
            a.closeMenu();
            return saved.save(a);
        },
        panels.id_inspector_close => s.setInspector(false),
        view.id_win_close => w.open = false,
        view.id_win_max => w.toggleMaximize(),
        view.id_win_min => w.minimize(),
        view.id_search => s.startFilter(),
        view.id_search_clear => s.setFilter(""),
        view.id_nav_run => s.openRunDialog(),
        view.id_nav_settings => s.setPage(.settings),
        view.id_end_task => s.endTask(),
        view.id_history_reset => {
            a.history.reset();
            a.restart();
        },
        else => {},
    }
    if (inRange(id, pages.id_run_hist, pages.run_hist_shown)) |i| {
        a.run_len = 0;
        return s.appendRun(a.runHistAt(i));
    }
    if (inRange(id, panels.id_prio, app_mod.prio_nice.len)) |i| return s.prioAction(i);
    if (inRange(id, panels.id_service, panels.service_items)) |i| return s.serviceAction(i);
    if (inRange(id, panels.id_menu, app_mod.MenuItem.count())) |i| {
        return s.menuAction(@fromBackingInt(@intCast(i)));
    }
    if (inRange(id, panels.id_graph_kind, app_mod.CpuGraph.count)) |i| {
        a.cpu_graph = @fromBackingInt(@intCast(i));
        a.closeMenu();
        return saved.save(a);
    }
    if (inRange(id, panels.id_column, app_mod.extra_count)) |i| {
        a.show_cols ^= @as(u8, 1) << @intCast(i);
        // A hidden column cannot be the sort column.
        const t = a.table();
        const col = @as(app_mod.ExtraCol, @fromBackingInt(@intCast(i))).column();
        if (t.sort == col) t.sortBy(.cpu);
        a.rebuild(false);
        return saved.save(a);
    }
    if (inRange(id, view.id_nav, app_mod.Page.mainCount())) |i| {
        return s.setPage(@fromBackingInt(@intCast(i)));
    }
    if (inRange(id, view.id_chip, 4)) |i| {
        a.perf = @fromBackingInt(@intCast(i));
        return s.setPage(.performance);
    }
    if (inRange(id, perf.id_res, 5)) |i| a.perf = @fromBackingInt(@intCast(i));
    if (inRange(id, pages.id_speed, 4)) |i| return s.setSpeed(@fromBackingInt(@intCast(i)));
    if (inRange(id, table.id_col, vlist.max_cols)) |i| {
        const t = a.table();
        if (i >= t.cols_n) return;
        t.sortBy(t.cols[i].id);
        a.hold_until_ns = 0;
        a.restart();
        return saved.save(a);
    }
    if (inRange(id, cells.id_toggle, extras.max_startups)) |i| {
        if (i >= a.startup_n) return;
        const sp = &a.startups[i];
        _ = extras.setStartupEnabled(sp, !sp.enabled);
        s.scanStartup();
    }
}

fn inRange(id: u32, base: u32, n: usize) ?usize {
    return if (id >= base and id < base + n) id - base else null;
}

// ---- single instance ----------------------------------------------------------

fn taskmgrAddr(addr: *linux.sockaddr.un) ?u32 {
    addr.* = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    const rt = proc.env("XDG_RUNTIME_DIR", "/tmp");
    const pfx = "calico-taskmgr:";
    const name = std.fmt.bufPrint(addr.path[1..], "{s}{s}", .{ pfx, rt }) catch return null;
    return @intCast(@offsetOf(linux.sockaddr.un, "path") + 1 + name.len);
}

pub fn queryIpc(cmd: []const u8) u8 {
    var addr: linux.sockaddr.un = undefined;
    const len = taskmgrAddr(&addr) orelse return 1;
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return 1;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    if (linux.errno(linux.connect(fd, @ptrCast(&addr), len)) != .SUCCESS) {
        const msg = "error: task manager not open\n";
        _ = linux.write(2, msg.ptr, msg.len);
        return 1;
    }
    _ = linux.write(fd, cmd.ptr, cmd.len);
    _ = linux.shutdown(fd, linux.SHUT.WR);
    var buf: [1024]u8 = undefined;
    var used: usize = 0;
    while (used < buf.len) {
        const n = linux.read(fd, buf[used..].ptr, buf.len - used);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        used += n;
    }
    const ans = buf[0..used];
    _ = linux.write(1, ans.ptr, ans.len);
    if (std.mem.startsWith(u8, ans, "ok") or std.mem.startsWith(u8, ans, "taskmgr ")) return 0;
    return 1;
}

fn singleInstance() ?i32 {
    var addr: linux.sockaddr.un = undefined;
    const len = taskmgrAddr(&addr) orelse return null;
    const rc = linux.socket(
        linux.AF.UNIX,
        linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK,
        0,
    );
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    if (linux.errno(linux.bind(fd, @ptrCast(&addr), len)) != .SUCCESS) {
        _ = linux.close(fd);
        return null;
    }
    _ = linux.listen(fd, 4);
    return fd;
}

fn onIpc(context: *anyopaque, _: u32) void {
    const s = Session.of(context);
    while (true) {
        const rc = linux.accept4(s.ipc_fd, null, null, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) break;
        const cfd: i32 = @intCast(rc);
        defer _ = linux.close(cfd);
        // The text of the client can come a moment after its connection.
        var fds = [1]linux.pollfd{.{ .fd = cfd, .events = linux.POLL.IN, .revents = 0 }};
        _ = linux.poll(&fds, 1, 100);
        var buf: [128]u8 = undefined;
        const n = linux.read(cfd, &buf, buf.len);
        const cmd = if (linux.errno(n) == .SUCCESS and n > 0)
            std.mem.trim(u8, buf[0..n], " \r\n\t")
        else
            "";
        var out: [512]u8 = undefined;
        const reply = runIpc(s, cmd, &out);
        _ = linux.write(cfd, reply.ptr, reply.len);
    }
}

/// One command of calico-taskmgr (scripts and tests). Returns the answer.
fn runIpc(s: *Session, cmd: []const u8, out: []u8) []const u8 {
    const a = &s.app;
    const eql = std.mem.eql;
    const space = std.mem.indexOfScalar(u8, cmd, ' ') orelse cmd.len;
    const verb = cmd[0..space];
    const arg = std.mem.trim(u8, cmd[space..], " ");
    if (eql(u8, verb, "state")) return stateText(s, out);
    if (eql(u8, verb, "close")) {
        s.window.open = false;
    } else if (eql(u8, verb, "page")) {
        s.setPage(std.meta.stringToEnum(app_mod.Page, arg) orelse return "error: unknown page\n");
    } else if (eql(u8, verb, "inspect")) {
        // The selected process, or the first process row of the page.
        if (!a.page.isProc()) s.setPage(.processes);
        if (a.selectedProc() == null) for (a.rows[0..a.rows_n], 0..) |row, i| if (row == .proc) {
            a.selectRow(i);
            break;
        };
        s.setInspector(true);
    } else if (eql(u8, verb, "run")) {
        s.openRunDialog();
    } else if (eql(u8, verb, "filter")) {
        s.setFilter(arg);
    } else if (eql(u8, verb, "type")) {
        if (a.editing_run) s.appendRun(arg) else if (a.editing_filter) s.appendFilter(arg);
    } else if (eql(u8, verb, "enter")) {
        if (a.editing_run) s.submitRunTask() else s.stopFilter();
    } else if (eql(u8, verb, "escape")) {
        s.closeRunDialog();
        s.stopFilter();
    } else if (eql(u8, verb, "refresh")) {
        s.forceSample();
    } else if (eql(u8, verb, "pause")) {
        s.setSpeed(if (a.update_speed == .paused) .normal else .paused);
    } else if (eql(u8, verb, "set")) {
        const usage = "error: usage: set KEY VALUE\n";
        const sp = std.mem.indexOfScalar(u8, arg, ' ') orelse return usage;
        var text: [4096]u8 = undefined;
        const line = saved.setKey(a, arg[0..sp], std.mem.trim(u8, arg[sp..], " "), &text) orelse
            return "error: bad key or value of taskmgr.toml\n" ++
                "usage: calicoctl taskmgr set KEY VALUE\n";
        s.setSpeed(a.update_speed);
        return std.fmt.bufPrint(out, "ok {s}\n", .{line}) catch "ok\n";
    } else return "error: unknown command\n";
    s.busy();
    s.window.invalidate();
    return "ok\n";
}

fn stateText(s: *Session, out: []u8) []const u8 {
    const a = &s.app;
    const t = a.table();
    const sel: u32 = if (a.selectedProc()) |p| p.pid else 0;
    return std.fmt.bufPrint(
        out,
        "taskmgr open=true page={s} procs={d} sort={s} filter_len={d} " ++
            "services={d} startups={d} rss_kib={d} last_frame_us={d} " ++
            "run_open={} run_len={d} paused={} conns={d} " ++
            "cols={d} frozen={} inspector={} " ++
            "rows={d} scroll={d:.0} sel_pid={d} expanded={d} hidden={} menu={}\n",
        .{
            @tagName(a.page), a.sample.proc_n,           @tagName(t.sort),
            a.filter_len,     a.service_n,               a.startup_n,
            memory.rssKib(),  s.window.last_frame_us,    a.run_open,
            a.run_len,        a.update_speed == .paused, a.conn_n,
            a.show_cols,      a.frozen,                  a.inspector_open,
            a.rowCount(),     t.scroll.pos,              sel,
            a.expanded_n,     s.hidden,                  a.menu_open,
        },
    ) catch "taskmgr open=true\n";
}

// ---- startup --------------------------------------------------------------------

fn eventFd() i32 {
    const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
    return if (linux.errno(rc) == .SUCCESS) @intCast(rc) else -1;
}

fn run(gpa: std.mem.Allocator, exit_after_ms: u64) u8 {
    const guard = singleInstance() orelse {
        std.debug.print("calico-taskmgr: a task manager window is already open\n", .{});
        return 0;
    };
    defer _ = linux.close(guard);
    const s = gpa.create(Session) catch return 1;
    defer gpa.destroy(s);
    s.* = .{
        .gpa = gpa,
        .loop = loop_mod.Loop.init() catch return 1,
        .window = undefined,
        .index = .init(gpa),
        .heap_start = std.mem.alignForward(usize, @intFromPtr(sbrk(0)), std.heap.pageSize()),
    };
    s.init();
    s.ipc_fd = guard;
    defer s.loop.deinit();

    // The look and the language come from [appearance] of shell.toml, the same
    // values as the shell and the settings program.
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    const ta = tmp.allocator();
    var cfg: config.Config = .{};
    if (files.baseDir(ta, "XDG_CONFIG_HOME", ".config")) |base| {
        if (files.joinZ(ta, &.{ base, config.dir_name, config.file_name })) |path| {
            if (files.read(ta, path, 1 << 20)) |text| {
                var err: config.Error = .{};
                if (config.parse(text, &err)) |got| cfg = got else |_| {}
            }
        }
    }
    const ap = cfg.appearance;
    config.reduce_motion = ap.reduce_motion;
    config.animations = ap.animations;
    theme.applyAppearance(ap, wallpaper.loadCachedPalette(gpa));
    _ = i18n.apply(ap.language);
    saved.load(&s.app);
    s.scan_paused.store(s.app.update_speed == .paused, .release);
    s.scan_period_ms.store(@intCast(s.app.update_speed.periodNs() / ms), .release);
    s.app.users.load();
    s.app.self_uid = linux.getuid();

    // The window closes the canvas. The atlas closes after it.
    defer if (s.atlas) |atlas| atlas.close();
    s.window = Window.create(gpa, &s.loop, .{
        .title = i18n.tZ("taskmgr.window.title"),
        .app_id = "com.calico.Taskmgr",
        .width = 1060,
        .height = 700,
        .min_width = 820,
        .min_height = 520,
        .background = theme.window_bg,
    }, .{ .context = s, .build = build, .event = event, .after_events = afterEvents }) catch |err| {
        std.debug.print("calico-taskmgr: no window: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer s.window.destroy();
    s.window.setFont(ap.font_family, @floatCast(ap.font_scale));
    defer s.index.deinit();
    s.index.icons.setTheme(ap.icon_theme.slice());
    s.index.icons.attachLoop(&s.loop, s, onWake);

    s.ipc_handler = .{ .context = s, .ready = onIpc };
    s.loop.add(guard, linux.EPOLL.IN, &s.ipc_handler) catch {};
    defer s.loop.remove(guard);
    s.wake_timer.init(&s.loop, s, onWake) catch return 1;
    defer s.wake_timer.deinit(&s.loop);
    s.trim_timer.init(&s.loop, s, onTrim) catch return 1;
    defer s.trim_timer.deinit(&s.loop);
    s.busy();

    // The process scan is slow enough to disturb the scrolling, so a worker
    // thread does it. Its eventfd says only "new data".
    s.scan_fd = eventFd();
    s.work_fd = eventFd();
    if (s.scan_fd < 0 or s.work_fd < 0) return 1;
    s.scan_handler = .{ .context = s, .ready = onScanReady };
    s.loop.add(s.scan_fd, linux.EPOLL.IN, &s.scan_handler) catch return 1;
    const stack: std.Thread.SpawnConfig = .{ .stack_size = 1024 * 1024 };
    s.scan_thread = std.Thread.spawn(stack, Session.scanWorker, .{s}) catch null;
    defer {
        s.scan_stop.store(true, .release);
        s.kick();
        if (s.scan_thread) |t| t.join();
        s.loop.remove(s.scan_fd);
        _ = linux.close(s.scan_fd);
        _ = linux.close(s.work_fd);
    }
    if (exit_after_ms > 0) {
        s.exit_timer.init(&s.loop, s, onExitTimer) catch {};
        s.exit_timer.after(exit_after_ms);
    }
    defer s.exit_timer.deinit(&s.loop);
    s.window.run();
    return 0;
}

test {
    _ = bulk;
    _ = view;
    _ = monitor;
    _ = extras;
    _ = app_mod;
    _ = cells;
    _ = names;
    _ = windows;
    _ = panels;
    _ = perf;
    _ = saved;
    _ = vlist;
    _ = @import("fmt.zig");
    _ = @import("scales.zig");
}
