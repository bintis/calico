// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! calico-taskmgr: the task manager window of the Calico shell
//! (plugins/taskmgr, design: the layout of the Windows Task Manager, the look
//! of the Calico theme). The binary runs as a plugin applet of the shell:
//! plugin.toml starts run.sh, run.sh starts this binary. One instance at a
//! time per session; a second start activates the open window.
//!
//! Files of the plugin:
//! - monitor.zig: the deep module. Every read of /proc, /sys and the user
//!   database lives there. The view never opens a file.
//! - extras.zig: startup apps, services, app history accumulation.
//! - app.zig: the window state (page, sort, filter, selection).
//! - view.zig: the drawing of the window.
//! - scales.zig: nice-axis math of rate graphs, extracted from zui-kit.
//! - locales.zig: the UI text (English, Chinese).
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
const stats = shell.stats;
const monitor = @import("monitor.zig");
const extras = @import("extras.zig");
const scales = @import("scales.zig");
const app_mod = @import("app.zig");
const view = @import("view.zig");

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
    \\                       app_history, startup, users, details, services)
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
        } else if (std.mem.eql(u8, arg, "page") and i + 1 < args.len) {
            i += 1;
            var cmd: [96]u8 = undefined;
            const text = std.fmt.bufPrint(&cmd, "page {s}", .{args[i]}) catch return 2;
            return queryIpc(text);
        } else if (std.mem.eql(u8, arg, "state") or std.mem.eql(u8, arg, "close")) {
            return queryIpc(arg);
        } else {
            const msg = "error: unknown argument (run calico-taskmgr --help)\n";
            _ = linux.write(2, msg.ptr, msg.len);
            return 2;
        }
    }
    return run(std.heap.c_allocator, exit_after_ms);
}

/// The runtime of the window: the app state plus the loop, the sample timer,
/// the window and the single-instance socket.
const ServiceScan = struct {
    kind: extras.ServiceKind = .none,
    n: usize = 0,
    services: [extras.max_services]extras.Service = @splat(.{}),
};

const Session = struct {
    gpa: std.mem.Allocator,
    loop: loop_mod.Loop,
    window: *Window,
    app: App = .{},
    exit_timer: timer_mod.Timer = .{},
    ipc_fd: i32 = -1,
    ipc_handler: loop_mod.Handler = undefined,
    /// The worker writes the inactive scan buffer, then publishes its index.
    /// The UI copies only the published buffer while the worker writes the
    /// other one, so neither side waits on a lock.
    scan_bufs: [2]monitor.Sample = @splat(.{}),
    scan_idx: std.atomic.Value(u8) = .init(0),
    scan_fd: i32 = -1,
    scan_handler: loop_mod.Handler = undefined,
    scan_thread: ?std.Thread = null,
    scan_stop: std.atomic.Value(bool) = .init(false),
    worker_failed: bool = false,
    services_due_ns: std.atomic.Value(u64) = .init(0),
    svc_bufs: [2]ServiceScan = @splat(.{}),
    svc_idx: std.atomic.Value(u8) = .init(0),
    last_header_click_ns: u64 = 0,

    fn of(context: *anyopaque) *Session {
        return @ptrCast(@alignCast(context));
    }

    fn isProcPage(s: *const Session) bool {
        return s.app.page == .processes or s.app.page == .details;
    }

    /// The height of the rows area of the current page (for scroll clamping).
    fn tableViewH(s: *const Session) f32 {
        const h: f32 = @floatFromInt(s.window.height);
        const top = view.header_h + switch (s.app.page) {
            .processes, .details => 40 + view.col_header_h,
            .startup => 8 + view.col_header_h,
            .users => 32 + view.col_header_h,
            .services => 8 + view.col_header_h,
            .app_history => 36 + view.col_header_h,
            .performance => return 0,
        };
        return @max(40, h - top - view.status_h - 8);
    }

    fn scrollLimit(s: *const Session) f32 {
        const rows: usize = switch (s.app.page) {
            .processes, .details => s.app.rows_n,
            .startup => s.app.startup_n,
            .users => s.app.user_n,
            .services => s.app.service_n,
            .app_history => s.app.history.n,
            .performance => return 0,
        };
        const content = @as(f32, @floatFromInt(rows)) * view.row_h;
        return @max(0, content - s.tableViewH());
    }

    fn clampScroll(s: *Session) void {
        s.app.scroll_pos = std.math.clamp(s.app.scroll_pos, 0, s.scrollLimit());
    }

    fn scrollBy(s: *Session, dy: f32) void {
        const next = std.math.clamp(s.app.scroll_pos + dy, 0, s.scrollLimit());
        if (next == s.app.scroll_pos) return;
        s.app.scroll_pos = next;
        s.window.invalidate();
    }

    fn scanStartup(s: *Session) void {
        s.app.startup_n = extras.scanStartupApps(&s.app.startups);
    }

    fn scheduleServicesScan(s: *Session, delay_ms: u64) void {
        s.services_due_ns.store(loop_mod.nowNs() + delay_ms * std.time.ns_per_ms, .release);
    }

    fn onPageEntered(s: *Session) void {
        s.app.scroll_pos = 0;
        switch (s.app.page) {
            .startup => s.scanStartup(),
            .services => s.scheduleServicesScan(0),
            else => {},
        }
    }

    /// Copy the newest worker sample and update every dependent state.
    fn useSample(s: *Session) void {
        const now = loop_mod.nowNs();
        s.app.sample = s.scan_bufs[s.scan_idx.load(.acquire)];
        s.app.history.accumulate(&s.app.sample);
        s.app.resort();
        s.app.rollupUsers();
        s.clampScroll();
        const a = &s.app;
        if (a.prio_denied_until_ns != 0 and now >= a.prio_denied_until_ns) {
            a.prio_denied_until_ns = 0;
        }
        a.cpu_hist.push(a.sample.cpu_pct);
        a.mem_hist.push(a.sample.mem.usedPercent());
        a.gpu_hist.push(a.sample.gpu.busy orelse 0);
        a.net_rx_hist.push(@floatFromInt(a.sample.net_rx_bps));
        a.net_tx_hist.push(@floatFromInt(a.sample.net_tx_bps));
        a.disk_r_hist.push(@floatFromInt(a.sample.disk_read_bps));
        a.disk_w_hist.push(@floatFromInt(a.sample.disk_write_bps));
        for (0..a.sample.core_n) |ci| a.core_hist[ci].push(a.sample.core_pct[ci]);
        s.window.invalidate();
    }

    /// Adopt the newest service scan. Like the sample handoff, the worker
    /// writes the inactive buffer and publishes its index atomically.
    fn useServices(s: *Session) void {
        const scan = s.svc_bufs[s.svc_idx.load(.acquire)];
        s.app.service_kind = scan.kind;
        s.app.service_n = scan.n;
        s.app.services = scan.services;
    }

    fn startFilterEdit(s: *Session) void {
        s.app.editing_filter = true;
        s.window.wantTextInput(true, .{
            .x = 40,
            .y = @intFromFloat(view.header_h + 12),
            .w = @intFromFloat(view.nav_w - 60),
            .h = 32,
        });
    }

    fn stopFilterEdit(s: *Session) void {
        if (!s.app.editing_filter) return;
        s.app.editing_filter = false;
        s.app.preedit_len = 0;
        s.window.wantTextInput(false, .{});
    }

    fn appendFilter(s: *Session, utf8: []const u8) void {
        const a = &s.app;
        const room = a.filter.len - @as(usize, a.filter_len);
        const n = @min(utf8.len, room);
        if (n == 0) return;
        @memcpy(a.filter[a.filter_len..][0..n], utf8[0..n]);
        a.filter_len += @intCast(n);
        a.scroll_pos = 0;
        a.resort();
        s.window.invalidate();
    }

    fn endTask(s: *Session) void {
        _ = s.app.endSelected(loop_mod.nowNs());
        s.window.invalidate();
    }

    /// Start the "Run new task" input of the command bar.
    fn startRunEdit(s: *Session) void {
        s.stopFilterEdit();
        s.app.editing_run = true;
        s.window.wantTextInput(true, .{
            .x = @intFromFloat(view.nav_w + 16),
            .y = @intFromFloat(view.header_h + 8),
            .w = 300,
            .h = 26,
        });
    }

    fn stopRunEdit(s: *Session) void {
        if (!s.app.editing_run) return;
        s.app.editing_run = false;
        s.window.wantTextInput(false, .{});
    }

    /// Run the command of the "Run new task" input detached (sh -c).
    fn submitRunTask(s: *Session) void {
        const cmd = s.app.run_buf[0..s.app.run_len];
        if (cmd.len > 0) {
            var buf: [128]u8 = undefined;
            if (cmd.len < buf.len) {
                @memcpy(buf[0..cmd.len], cmd);
                _ = proc.launchShell(buf[0..cmd.len]);
            }
        }
        s.app.run_len = 0;
        s.stopRunEdit();
        s.window.invalidate();
    }

    fn appendRun(s: *Session, utf8: []const u8) void {
        const a = &s.app;
        const room = a.run_buf.len - @as(usize, a.run_len);
        const n = @min(utf8.len, room);
        if (n == 0) return;
        @memcpy(a.run_buf[a.run_len..][0..n], utf8[0..n]);
        a.run_len += @intCast(n);
        s.window.invalidate();
    }

    /// The context menu actions. Every action closes the menu first.
    fn menuAction(s: *Session, item: app_mod.MenuItem) void {
        const a = &s.app;
        const p = a.menuProc();
        switch (item) {
            .priority => {
                a.menu_prio_open = !a.menu_prio_open;
                s.window.invalidate();
                return;
            },
            else => a.closeMenu(),
        }
        const t = p orelse {
            s.window.invalidate();
            return;
        };
        switch (item) {
            .end_task => {
                _ = monitor.Monitor.endTask(t.pid);
            },
            .end_tree => {
                _ = monitor.Monitor.endTree(a.sample.procs[0..a.sample.proc_n], t.pid);
            },
            .open_location => {
                var eb: [256]u8 = undefined;
                const exe = monitor.Monitor.exePath(t.pid, &eb);
                if (exe.len > 0) {
                    const dir = std.fs.path.dirname(exe) orelse "/";
                    _ = proc.launch(&.{ "xdg-open", dir });
                }
            },
            .copy => {
                var cb: [128]u8 = undefined;
                const text = std.fmt.bufPrint(&cb, "{d} {s}", .{ t.pid, t.nameSlice() }) catch "";
                if (text.len > 0) _ = proc.launch(&.{ "wl-copy", text });
            },
            .go_details => {
                a.sel_pid = t.pid;
                a.sel_start = t.start_epoch;
                a.page = .details;
                a.resort();
                // Scroll the selection into view.
                for (a.rows[0..a.rows_n], 0..) |row, i| {
                    const pr = switch (row) {
                        .proc => |x| x,
                        .group => continue,
                    };
                    if (a.sample.procs[pr.proc_idx].pid == t.pid) {
                        a.scroll_pos = @as(f32, @floatFromInt(i)) * view.row_h - s.tableViewH() / 2;
                        break;
                    }
                }
                s.clampScroll();
            },
            else => {},
        }
        s.window.invalidate();
    }

    /// One priority entry of the submenu: set the nice value of the menu
    /// process. A failure (not owner, or a lower nice without CAP_SYS_NICE)
    /// flashes the status bar.
    fn prioAction(s: *Session, idx: usize) void {
        const a = &s.app;
        a.closeMenu();
        if (idx >= app_mod.prio_nice.len) return;
        if (a.menuProc()) |p| {
            if (!monitor.Monitor.setPriority(p.pid, app_mod.prio_nice[idx])) {
                a.prio_denied_until_ns = loop_mod.nowNs() + 4 * std.time.ns_per_s;
            }
        }
        s.window.invalidate();
    }

    /// The actions of the service menu. The control command runs detached:
    /// `sv` for runit (the directory argument reaches the user tree), or
    /// `systemctl` for systemd. The service list rescans after the action, so
    /// a changed state shows without a manual refresh. The action of an
    /// unprivileged user on a system service fails inside the child process;
    /// the state simply does not change, like in the Windows Task Manager.
    fn svcAction(s: *Session, idx: usize) void {
        const a = &s.app;
        const svc = a.menuService() orelse {
            a.closeMenu();
            return;
        };
        a.closeMenu();
        const name = svc.nameSlice();
        if (idx == 3) { // copy name
            _ = proc.launch(&.{ "wl-copy", name });
            s.window.invalidate();
            return;
        }
        const verb: []const u8 = switch (idx) {
            0 => "start",
            1 => "stop",
            2 => "restart",
            else => return,
        };
        var cmd: [256]u8 = undefined;
        const text = switch (a.service_kind) {
            .runit => blk: {
                var db: [160]u8 = undefined;
                const dir = extras.runitSvcDir(svc.user_scope, &db);
                if (dir.len > 0) {
                    break :blk std.fmt.bufPrint(&cmd, "sv {s} '{s}/{s}'",
                        .{ verb, dir, name }) catch return;
                }
                break :blk std.fmt.bufPrint(&cmd, "sv {s} '{s}'",
                    .{ verb, name }) catch return;
            },
            .systemd => if (svc.user_scope)
                std.fmt.bufPrint(&cmd, "systemctl --user {s} '{s}.service'",
                    .{ verb, name }) catch return
            else
                std.fmt.bufPrint(&cmd, "systemctl {s} '{s}.service'",
                    .{ verb, name }) catch return,
            .none => return,
        };
        _ = proc.launchShell(text);
        // Rescan soon: the service changes its state asynchronously.
        s.scheduleServicesScan(1200);
        s.window.invalidate();
    }

    /// The worker half of scanServices: runit reads small supervise files,
    /// systemd runs one `systemctl list-units` child. This can take tens or
    /// hundreds of milliseconds, so it never runs on the UI thread.
    fn scanServicesWorker(s: *Session) void {
        var list: [extras.max_services]extras.Service = undefined;
        const kind = extras.serviceManager();
        var n: usize = 0;
        switch (kind) {
            .runit => n = extras.scanServicesRunit(&list),
            .systemd => {
                var tmp: std.heap.ArenaAllocator = .init(s.gpa);
                defer tmp.deinit();
                const argv = [_][]const u8{
                    "systemctl", "list-units", "--type=service", "--all",
                    "--no-legend", "--no-pager",
                };
                if (proc.runCapture(tmp.allocator(), &argv, 1 << 16)) |out| {
                    n = extras.scanServicesSystemd(out, &list);
                }
            },
            .none => {},
        }
        const idx: usize = 1 - @as(usize, s.svc_idx.load(.acquire));
        s.svc_bufs[idx] = .{ .kind = kind, .n = n, .services = list };
        s.svc_idx.store(@intCast(idx), .release);
    }

    /// The scan worker owns the Monitor and the service scans. It publishes a
    /// full sample about once a second into the inactive buffer, then wakes
    /// the UI loop. The UI thread never opens /proc for the process table.
    fn scanWorker(s: *Session) void {
        var mon: monitor.Monitor = .{};
        mon.init();
        s.scheduleServicesScan(0);
        var next_ns = loop_mod.nowNs();
        while (!s.scan_stop.load(.acquire)) {
            const now = loop_mod.nowNs();
            if (now < next_ns) {
                const rest = next_ns - now;
                var ts: linux.timespec = .{
                    .sec = @intCast(rest / std.time.ns_per_s),
                    .nsec = @intCast(rest % std.time.ns_per_s),
                };
                _ = linux.nanosleep(&ts, null);
                continue;
            }
            const scan_now = loop_mod.nowNs();
            const want_gpu = (mon.tick % 2) == 0;
            const idx: usize = 1 - @as(usize, s.scan_idx.load(.acquire));
            mon.sample(&s.scan_bufs[idx], scan_now, want_gpu);
            s.scan_idx.store(@intCast(idx), .release);
            const due = s.services_due_ns.load(.acquire);
            if (due != 0 and scan_now >= due) {
                s.services_due_ns.store(0, .release);
                s.scanServicesWorker();
            }
            var one: u64 = 1;
            _ = linux.write(s.scan_fd, std.mem.asBytes(&one).ptr, 8);
            next_ns = scan_now + std.time.ns_per_s;
        }
    }
};

fn onScanReady(context: *anyopaque, _: u32) void {
    const s = Session.of(context);
    var count: u64 = 0;
    _ = linux.read(s.scan_fd, std.mem.asBytes(&count).ptr, 8);
    s.useSample();
    s.useServices();
    s.window.invalidate();
}

fn onExitTimer(context: *anyopaque) void {
    const s = Session.of(context);
    s.window.open = false;
}

/// True for a key event that inserts text (no control modifier, printable).
fn textKey(k: anytype) bool {
    return !k.ctrl and k.text.len > 0 and k.text[0] >= 0x20 and k.text[0] != 0x7f;
}

fn build(context: *anyopaque, ui: *ui_mod.Ui) void {
    const s = Session.of(context);
    view.build(&s.app, ui, loop_mod.nowNs());
}

fn event(context: *anyopaque, w: *Window, ev: window_mod.Event) void {
    const s = Session.of(context);
    const a = &s.app;
    switch (ev) {
        .press => |p| {
            if (p.button == .right) {
                if (s.isProcPage() and p.id >= view.id_row_base and
                    p.id < view.id_row_base + monitor.max_procs + 2)
                {
                    const row: usize = p.id - view.id_row_base;
                    a.selectProcRow(row);
                    if (a.rowProc(row)) |tp| {
                        a.openMenu(tp, p.at);
                    }
                    w.invalidate();
                } else if (a.page == .services and p.id >= view.id_service_base and
                    p.id < view.id_service_base + extras.max_services)
                {
                    // The service menu (start / stop / restart / copy name).
                    a.openServiceMenu(p.id - view.id_service_base, p.at);
                    w.invalidate();
                } else if (a.menu_open) {
                    a.closeMenu();
                    w.invalidate();
                }
                return;
            }
            if (p.button != .left) return;
            if (p.id == view.id_win_drag) {
                const now = loop_mod.nowNs();
                if (now -| s.last_header_click_ns < 350 * std.time.ns_per_ms) {
                    s.last_header_click_ns = 0;
                    w.toggleMaximize();
                    return;
                }
                s.last_header_click_ns = now;
                w.startMove();
                return;
            }
        },
        .release => |r| {
            if (r.button != .left) return;
            click(s, r.id);
        },
        .scroll => |sc| {
            if (sc.at[0] < view.nav_w) return;
            if (a.menu_open) {
                a.closeMenu();
                w.invalidate();
                return;
            }
            s.scrollBy(sc.dy);
        },
        .key => |k| {
            if (a.editing_run) {
                switch (k.sym) {
                    0xff1b => { // Escape
                        s.stopRunEdit();
                        w.invalidate();
                    },
                    0xff0d, 0xff8d => s.submitRunTask(), // Enter
                    0xff08 => { // BackSpace
                        a.run_len = @intCast(files.popUtf8(&a.run_buf, a.run_len));
                        w.invalidate();
                    },
                    else => {
                        if (textKey(k)) {
                            s.appendRun(k.text);
                        }
                    },
                }
                return;
            }
            if (a.editing_filter) {
                switch (k.sym) {
                    0xff1b => s.stopFilterEdit(), // Escape
                    0xff0d, 0xff8d => s.stopFilterEdit(), // Enter
                    0xff08 => { // BackSpace
                        a.filter_len = @intCast(files.popUtf8(&a.filter, a.filter_len));
                        a.scroll_pos = 0;
                        a.resort();
                        w.invalidate();
                    },
                    else => {
                        if (textKey(k)) {
                            s.appendFilter(k.text);
                        }
                    },
                }
                return;
            }
            switch (k.sym) {
                'q', 'w' => if (k.ctrl) { w.open = false; },
                0xffff => s.endTask(), // Delete
                0xff1b => { // Escape
                    if (a.menu_open) {
                        a.closeMenu();
                        w.invalidate();
                        return;
                    }
                    a.end_arm_pid = 0;
                    if (a.filter_len > 0) {
                        a.filter_len = 0;
                        a.resort();
                    }
                    w.invalidate();
                },
                0xff55 => s.scrollBy(-s.tableViewH()), // Page_Up
                0xff56 => s.scrollBy(s.tableViewH()), // Page_Down
                else => {},
            }
        },
        .commit => |txt| {
            if (a.editing_filter) s.appendFilter(txt);
            if (a.editing_run) s.appendRun(txt);
        },
        .preedit => |txt| {
            a.preedit_len = @intCast(@min(txt.len, a.preedit.len));
            @memcpy(a.preedit[0..a.preedit_len], txt[0..a.preedit_len]);
            w.invalidate();
        },
        else => {},
    }
}

fn click(s: *Session, id: u32) void {
    const a = &s.app;
    const w = s.window;
    // The menu is modal: its entries first, any other click closes it.
    if (a.menu_open) {
        if (id >= view.id_prio_base and id < view.id_prio_base + app_mod.prio_nice.len) {
            s.prioAction(id - view.id_prio_base);
            return;
        }
        if (id >= view.id_svc_menu_base and id < view.id_svc_menu_base + 4) {
            s.svcAction(id - view.id_svc_menu_base);
            return;
        }
        if (id >= view.id_menu_base and id < view.id_menu_base + app_mod.MenuItem.count()) {
            const item: app_mod.MenuItem = @enumFromInt(id - view.id_menu_base);
            s.menuAction(item);
            return;
        }
        a.closeMenu();
        w.invalidate();
        return;
    }
    if (id == view.id_win_close) {
        w.open = false;
        return;
    }
    if (id == view.id_win_max) {
        w.toggleMaximize();
        return;
    }
    if (id == view.id_win_min) {
        w.minimize();
        return;
    }
    if (id == view.id_search) {
        s.startFilterEdit();
        return;
    }
    if (id == view.id_run_task) {
        s.startRunEdit();
        return;
    }
    if (a.editing_filter) s.stopFilterEdit();
    if (a.editing_run) s.stopRunEdit();
    if (id == view.id_end_task) {
        s.endTask();
        return;
    }
    if (id == view.id_history_reset) {
        a.history.reset();
        w.invalidate();
        return;
    }
    if (id >= view.id_nav_base and id < view.id_nav_base + app_mod.Page.count()) {
        const pi: u8 = @intCast(id - view.id_nav_base);
        const page: app_mod.Page = @enumFromInt(pi);
        if (page != a.page) {
            a.page = page;
            s.onPageEntered();
            w.invalidate();
        }
        return;
    }
    if (id >= view.id_perf_base and id < view.id_perf_base + 5) {
        a.perf = @enumFromInt(id - view.id_perf_base);
        w.invalidate();
        return;
    }
    if (id >= view.id_col_base and id < view.id_col_base + 32) {
        const idx: usize = id - view.id_col_base;
        if (s.isProcPage() and a.toggleSort(a.page == .details, idx)) {
            w.invalidate();
        }
        return;
    }
    if (id >= view.id_row_base and id < view.id_row_base + monitor.max_procs + 2) {
        a.selectProcRow(id - view.id_row_base);
        w.invalidate();
        return;
    }
    if (id >= view.id_collapse_base and id < view.id_collapse_base + monitor.max_procs + 2) {
        if (a.toggleCollapse(id - view.id_collapse_base)) w.invalidate();
        return;
    }
    if (id >= view.id_startup_toggle and id < view.id_startup_toggle + extras.max_startups) {
        const idx: usize = id - view.id_startup_toggle;
        if (idx < a.startup_n) {
            const sp = &a.startups[idx];
            _ = extras.setStartupEnabled(sp, !sp.enabled);
            s.scanStartup();
            w.invalidate();
        }
        return;
    }
    if (id >= view.id_startup_base and id < view.id_startup_base + extras.max_startups) {
        a.startup_sel = id - view.id_startup_base;
        w.invalidate();
        return;
    }
    if (id >= view.id_service_base and id < view.id_service_base + extras.max_services) {
        a.service_sel = id - view.id_service_base;
        w.invalidate();
        return;
    }
}

// ---- single instance ------------------------------------------------------------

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
        linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0,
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
        var buf: [128]u8 = undefined;
        const n = linux.read(cfd, &buf, buf.len);
        const cmd = if (linux.errno(n) == .SUCCESS and n > 0)
            std.mem.trim(u8, buf[0..n], " \r\n\t")
        else
            "";
        if (std.mem.eql(u8, cmd, "close")) {
            s.window.open = false;
            _ = linux.write(cfd, "ok\n", 3);
            continue;
        }
        if (std.mem.startsWith(u8, cmd, "page ")) {
            const name = cmd["page ".len..];
            const page = std.meta.stringToEnum(app_mod.Page, name);
            if (page) |p| {
                if (p != s.app.page) {
                    s.app.page = p;
                    s.onPageEntered();
                }
                s.window.invalidate();
            }
            const reply = if (page != null) "ok\n" else "error: unknown page\n";
            _ = linux.write(cfd, reply.ptr, reply.len);
            continue;
        }
        if (std.mem.eql(u8, cmd, "state")) {
            var out: [512]u8 = undefined;
            const text = std.fmt.bufPrint(
                &out,
                "taskmgr open=true page={s} procs={d} sort={s} filter_len={d} " ++
                    "services={d} startups={d} rss_kib={d} last_frame_us={d}\n",
                .{
                    @tagName(s.app.page),     s.app.sample.proc_n,
                    @tagName(s.app.sort_key), s.app.filter_len,
                    s.app.service_n,          s.app.startup_n,
                    memory.rssKib(),          s.window.last_frame_us,
                },
            ) catch "taskmgr open=true\n";
            _ = linux.write(cfd, text.ptr, text.len);
            continue;
        }
        _ = linux.write(cfd, "ok\n", 3);
    }
}

// ---- startup --------------------------------------------------------------------

fn run(gpa: std.mem.Allocator, exit_after_ms: u64) u8 {
    const guard = singleInstance() orelse {
        std.debug.print("calico-taskmgr: a task manager window is already open\n", .{});
        return 0;
    };
    defer _ = linux.close(guard);
    const s = gpa.create(Session) catch return 1;
    defer gpa.destroy(s);
    s.* = .{ .gpa = gpa, .loop = loop_mod.Loop.init() catch return 1, .window = undefined };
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
    s.app.users.load();

    const win_title: [:0]const u8 = i18n.tZ("taskmgr.window.title");
    s.window = Window.create(gpa, &s.loop, .{
        .title = win_title,
        .app_id = "com.calico.Taskmgr",
        .width = 1080,
        .height = 700,
        .min_width = 860,
        .min_height = 520,
        .background = theme.window_bg,
    }, .{ .context = s, .build = build, .event = event }) catch |err| {
        std.debug.print("calico-taskmgr: no window: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer s.window.destroy();
    s.window.setFont(ap.font_family, @floatCast(ap.font_scale));

    s.ipc_handler = .{ .context = s, .ready = onIpc };
    s.loop.add(guard, linux.EPOLL.IN, &s.ipc_handler) catch {};
    defer s.loop.remove(guard);

    // The process scan is heavy enough to hitch input and scrolling, so a
    // worker thread owns it. Its eventfd only carries "new sample ready".
    const efd_rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
    if (linux.errno(efd_rc) == .SUCCESS) {
        s.scan_fd = @intCast(efd_rc);
        s.scan_handler = .{ .context = s, .ready = onScanReady };
        s.loop.add(s.scan_fd, linux.EPOLL.IN, &s.scan_handler) catch {
            _ = linux.close(s.scan_fd);
            s.scan_fd = -1;
        };
    }
    if (s.scan_fd >= 0) {
        s.scan_thread = std.Thread.spawn(
            .{ .stack_size = 1024 * 1024 }, Session.scanWorker, .{s},
        ) catch null;
    }
    if (s.scan_thread == null) s.worker_failed = true;
    defer {
        s.scan_stop.store(true, .release);
        if (s.scan_thread) |t| t.join();
        if (s.scan_fd >= 0) {
            s.loop.remove(s.scan_fd);
            _ = linux.close(s.scan_fd);
        }
    }

    if (exit_after_ms > 0) {
        s.exit_timer.init(&s.loop, s, onExitTimer) catch {};
        defer s.exit_timer.deinit(&s.loop);
        s.exit_timer.after(exit_after_ms);
    }
    // The startup scan is a handful of small desktop files, so it stays on
    // the UI thread. Services come from the worker thread with the samples.
    s.scanStartup();
    s.window.run();
    return 0;
}

test {
    _ = monitor;
    _ = extras;
    _ = scales;
    _ = app_mod;
    _ = view;

}
