// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! calico-shell: the Calico desktop shell (M0 skeleton).
const std = @import("std");

const log_mod = @import("core/log.zig");

/// No per-thread signal stack. glibc zero-fills the thread-local block of each
/// thread, so a 256 KiB signal stack costs 256 KiB of memory in every thread.
/// ReleaseFast installs no segfault handler, so nothing uses the stack.
pub const std_options: std.Options = .{
    .signal_stack_size = null,
    .logFn = log_mod.stdLog,
};
const linux = std.os.linux;
/// The compositor SDK. A driver module (plugins/<id>/driver.zig) reads it.
pub const sdk = @import("compositor/api.zig");
/// The settings SDK for the settings contributions of a driver.
pub const settings = @import("settings/caps_gate.zig");
const shell_mod = @import("shell.zig");
const memory = @import("core/memory.zig");
const legacy = @import("core/legacy.zig");
const control = @import("core/control.zig");
const ctl_client = @import("ctl/client.zig");
const launch = @import("ctl/launch.zig");
const settings_app = @import("settings/app.zig");

/// Write the panic message with a plain write(2) first (the log can show
/// "aborting due to recursive panic" when stderr is locked).
pub const panic = std.debug.FullPanic(panicHook);

fn panicHook(msg: []const u8, first: ?usize) noreturn {
    @branchHint(.cold);
    var buffer: [768]u8 = undefined;
    const line = std.fmt.bufPrint(
        &buffer,
        "calico-shell panic: {s} (address 0x{x})\n",
        .{ msg, first orelse @returnAddress() },
    ) catch "calico-shell panic\n";
    _ = linux.write(2, line.ptr, line.len);
    std.debug.defaultPanic(msg, first);
}

const help =
    \\usage: calico-shell [run] [options]      start the shell
    \\       calico-shell COMMAND               send a command to the running shell
    \\                                        (alias of calicoctl; see "calicoctl help")
    \\options:
    \\  --trace FILE        write one line per frame and event to FILE ("-": stderr)
    \\  --exit-after MS     exit after MS milliseconds (tests)
    \\  --exclude LIST      comma-separated output names or description parts
    \\                      without a bar (default: HDMI-SEPARATE)
    \\  --no-dock           no dock
    \\  --lock-after MIN    lock after MIN idle minutes (default 10; 0: never)
    \\  --screen-off-after MIN
    \\                      turn the outputs off MIN minutes after the idle
    \\                      lock (default 0: never)
    \\  --lock-on-start     lock at the first start in the session (D24)
    \\  --no-notifications  do not serve org.freedesktop.Notifications
    \\  --replace-notifications
    \\                      take org.freedesktop.Notifications from the
    \\                      running server
    \\  --no-desktop        no desktop (wallpaper and icons)
    \\  -h, --help          print this help and exit
    \\  -V, --version       print version information and exit
    \\       calico-shell settings              open the settings program (a window)
    \\commands:
    \\  state               print the surfaces, item rectangles and services
    \\  popup PAGE          open a popup page (center, volume, network,
    \\                      notifications, power, media; none closes;
    \\                      launcher opens the launcher)
    \\  launcher [open|close|state]  toggle, open or close the launcher (Win
    \\                      key), or print its state
    \\  launcher query TEXT set the search text of the open launcher
    \\  launcher view grid|list  change the launcher view (shell.toml)
    \\  volume up|down|mute change the volume and show the OSD
    \\  notify S|B|APP      add a notification (summary, body, application)
    \\  tray                print the tray items
    \\  tiling              toggle the floating desktop rule
    \\  focus state         print the focus switches ([hyprland] in shell.toml)
    \\  focus cursor-follows on|off|toggle  move the pointer to a newly focused window
    \\  focus follows-cursor on|off|toggle  focus the window under the pointer
    \\  focus delay MS      focus delay (Hyprland has none: only 0 is valid)
    \\  lock [--wait]       lock the session (--wait: answer when locked,
    \\                      at most 2 s; exit code 1 when not locked)
    \\  lock status         print the lock and idle state
    \\  wallpaper [PATH|next] show or change the wallpaper (600 ms cross-fade)
    \\  desktop [state|rescan|size S|sort S] desktop icons (S: large, medium,
    \\                      small; name, mtime, size)
    \\  clipboard [toggle|open|close|clear|state]
    \\                      toggle or inspect the Win+V clipboard history overlay
    \\  minimize [ADDRESS|state]
    \\                      minimize active or given window (with Genie effect if on)
    \\  edit [toggle|open|close|state]
    \\                      enter or leave KDE/Glumi interactive desktop edit mode
    \\  anim                start the test animation on every bar (speed gate)
    \\  tick                show the next minute now (clock update test)
    \\  trim                return free heap, code and font pages now
    \\  config [reload]     print the values of shell.toml (reload: read it now)
    \\  report              print the memory of the shell (RSS, PSS, GPU)
    \\  quit                stop the shell
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const env = init.environ_map;
    const runtime = env.get("XDG_RUNTIME_DIR") orelse "/tmp";
    const action = launch.parse(args[1..]);
    switch (action) {
        .help => {
            writeAll(1, help);
            return 0;
        },
        .version => {
            writeVersion();
            return 0;
        },
        .bad => |b| {
            var ebuf: [256]u8 = undefined;
            const msg = switch (b.kind) {
                .unknown_option => "error: unknown option",
                .missing_value => "error: missing value for",
                .unexpected_arg => "error: unexpected argument",
            };
            const out = std.fmt.bufPrint(
                &ebuf,
                "{s} \"{s}\"\nRun \"calico-shell --help\" for options.\n",
                .{ msg, b.arg },
            ) catch "error: invalid arguments\n";
            writeAll(2, out);
            return 2;
        },
        .ctl => return ctl_client.run(arena, "calico-shell", runtime, args[1..]),
        else => {},
    }
    _ = legacy.migrate(env);
    const drv = sdk.detect(sdk.proc.env);
    if ((drv == .niri or drv == .cosmic) and sdk.proc.env("RADV_DEBUG", "").len == 0) {
        _ = sdk.cimport.setenv("RADV_DEBUG", "nodcc", 0);
    }
    var socket_buf: [std.fs.max_path_bytes]u8 = undefined;
    const sep = if (runtime.len == 0 or std.fs.path.isSep(runtime[runtime.len - 1])) "" else "/";
    const socket_path = try std.fmt.bufPrint(
        &socket_buf,
        "{s}{s}calico-shell.sock",
        .{ runtime, sep },
    );
    switch (action) {
        .settings => |sargs| {
            if (sargs.ipc_sub) |sub| return settings_app.queryIpc(sub);
            if (sargs.ipc_page) |p| {
                var ibuf: [256]u8 = undefined;
                const cmd = std.fmt.bufPrint(&ibuf, "page {s}", .{p}) catch return 1;
                return settings_app.queryIpc(cmd);
            }
            memory.tune();
            return settings_app.run(std.heap.c_allocator, socket_path, sargs.page);
        },
        .run => |r| {
            var options: shell_mod.Options = .{
                .socket_path = socket_path,
                .io = std.Io.Threaded.global_single_threaded.io(),
                .dock = r.dock,
                .notifications = r.notifications,
                .replace_notifications = r.replace_notifications,
                .desktop = r.desktop,
            };
            if (r.exclude) |ex| options.exclude = ex;
            if (r.trace) |p| options.trace_fd = openTrace(p);
            if (r.exit_after) |v| {
                options.exit_after_ms = std.fmt.parseInt(u64, v, 10) catch 0;
            }
            if (r.lock_after) |v| {
                options.lock.lock_after_ms = minutesMs(v);
                options.lock.lock_after_cli = true;
            }
            if (r.screen_off_after) |v| {
                options.lock.screen_off_after_ms = minutesMs(v);
                options.lock.screen_off_cli = true;
            }
            options.lock.on_start = r.lock_on_start;
            memory.tune();
            const gpa = std.heap.c_allocator;
            const shell = try gpa.create(shell_mod.Shell);
            defer gpa.destroy(shell);
            shell.init(gpa, options) catch |err| {
                std.debug.print("calico-shell: cannot start: {s}\n", .{@errorName(err)});
                return 1;
            };
            defer shell.deinit();
            defer log_mod.deinit();
            shell.run();
            return 0;
        },
        else => unreachable,
    }
}

fn writeAll(fd: i32, bytes: []const u8) void {
    var off: usize = 0;
    while (off < bytes.len) {
        const n = linux.write(fd, bytes[off..].ptr, bytes.len - off);
        if (linux.errno(n) != .SUCCESS or n == 0) return;
        off += n;
    }
}

fn writeVersion() void {
    var vbuf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&vbuf);
    w.print("calico-shell {s}", .{ctl_client.version}) catch return;
    var first = true;
    inline for (std.enums.values(sdk.DriverId)) |d| {
        if (d != .none and @field(sdk.built, @tagName(d))) {
            w.writeAll(if (first) " (drivers: " else ", ") catch break;
            w.writeAll(@tagName(d)) catch break;
            first = false;
        }
    }
    if (!first) w.writeByte(')') catch {};
    w.writeByte('\n') catch {};
    writeAll(1, w.buffered());
}

/// Minutes (a fraction is allowed, e.g. 0.05 in tests) to milliseconds.
fn minutesMs(text: []const u8) u64 {
    const minutes = std.fmt.parseFloat(f64, text) catch return 0;
    if (!(minutes > 0)) return 0;
    return @intFromFloat(@min(minutes * 60_000, 4e9));
}

fn openTrace(path: []const u8) i32 {
    if (std.mem.eql(u8, path, "-")) return 2;
    var z: [std.fs.max_path_bytes:0]u8 = undefined;
    if (path.len >= z.len) return -1;
    @memcpy(z[0..path.len], path);
    z[path.len] = 0;
    const rc = linux.open(&z, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    if (linux.errno(rc) != .SUCCESS) return -1;
    return @intCast(rc);
}
