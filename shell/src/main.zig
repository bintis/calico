// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! calico-shell: the Calico desktop shell (M0 skeleton).
const std = @import("std");

/// No per-thread signal stack. glibc zero-fills the thread-local block of each
/// thread, so a 256 KiB signal stack costs 256 KiB of memory in every thread.
/// ReleaseFast installs no segfault handler, so nothing uses the stack.
pub const std_options: std.Options = .{ .signal_stack_size = null };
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
    var socket_buf: [std.fs.max_path_bytes]u8 = undefined;
    const sep = if (runtime.len == 0 or std.fs.path.isSep(runtime[runtime.len - 1])) "" else "/";
    const socket_path = try std.fmt.bufPrint(
        &socket_buf,
        "{s}{s}calico-shell.sock",
        .{ runtime, sep },
    );
    const eql = std.mem.eql;
    const command: []const u8 = if (args.len > 1) args[1] else "run";
    // The shell and the settings program move the files of the old name once.
    if (eql(u8, command, "run") or eql(u8, command, "settings") or
        std.mem.startsWith(u8, command, "--"))
    {
        _ = legacy.migrate(env);
        const drv = sdk.detect(sdk.proc.env);
        if ((drv == .niri or drv == .cosmic) and sdk.proc.env("RADV_DEBUG", "").len == 0) {
            _ = sdk.cimport.setenv("RADV_DEBUG", "nodcc", 0);
        }
    }
    if ((eql(u8, command, "help") or eql(u8, command, "--help")) and args.len <= 2) {
        _ = linux.write(1, help.ptr, help.len);
        return 0;
    }
    if (eql(u8, command, "settings")) {
        if (args.len >= 3) {
            const sub = args[2];
            if (eql(u8, sub, "state") or eql(u8, sub, "close"))
                return settings_app.queryIpc(sub);
            if (eql(u8, sub, "page") and args.len >= 4) {
                var ibuf: [256]u8 = undefined;
                const cmd = std.fmt.bufPrint(&ibuf, "page {s}", .{args[3]}) catch return 1;
                return settings_app.queryIpc(cmd);
            }
        }
        var page_arg: ?[]const u8 = null;
        var k: usize = 2;
        while (k < args.len) : (k += 1) {
            if (eql(u8, args[k], "--page") and k + 1 < args.len) {
                k += 1;
                page_arg = args[k];
            } else if (!std.mem.startsWith(u8, args[k], "--") and page_arg == null) {
                page_arg = args[k];
            }
        }
        memory.tune();
        return settings_app.run(std.heap.c_allocator, socket_path, page_arg);
    }
    // "calico-shell COMMAND" is an alias of calicoctl (same client code).
    const ctl_flag = eql(u8, command, "--json") or eql(u8, command, "--socket");
    if (ctl_flag or (!eql(u8, command, "run") and !std.mem.startsWith(u8, command, "--"))) {
        return ctl_client.run(arena, "calico-shell", runtime, args[1..]);
    }
    var options: shell_mod.Options = .{ .socket_path = socket_path, .io = std.Io.Threaded.global_single_threaded.io() };
    var i: usize = if (eql(u8, command, "run")) 2 else 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (eql(u8, a, "--trace") and i + 1 < args.len) {
            i += 1;
            options.trace_fd = openTrace(args[i]);
        } else if (eql(u8, a, "--exit-after") and i + 1 < args.len) {
            i += 1;
            options.exit_after_ms = std.fmt.parseInt(u64, args[i], 10) catch 0;
        } else if (eql(u8, a, "--no-dock")) {
            options.dock = false;
        } else if (eql(u8, a, "--lock-after") and i + 1 < args.len) {
            i += 1;
            options.lock.lock_after_ms = minutesMs(args[i]);
            options.lock.lock_after_cli = true;
        } else if (eql(u8, a, "--screen-off-after") and i + 1 < args.len) {
            i += 1;
            options.lock.screen_off_after_ms = minutesMs(args[i]);
            options.lock.screen_off_cli = true;
        } else if (eql(u8, a, "--lock-on-start")) {
            options.lock.on_start = true;
        } else if (eql(u8, a, "--no-notifications")) {
            options.notifications = false;
        } else if (eql(u8, a, "--replace-notifications")) {
            options.replace_notifications = true;
        } else if (eql(u8, a, "--no-desktop")) {
            options.desktop = false;
        } else if (eql(u8, a, "--exclude") and i + 1 < args.len) {
            i += 1;
            options.exclude = args[i];
        }
    }
    memory.tune();
    const gpa = std.heap.c_allocator;
    const shell = try gpa.create(shell_mod.Shell);
    defer gpa.destroy(shell);
    shell.init(gpa, options) catch |err| {
        std.debug.print("calico-shell: cannot start: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer shell.deinit();
    shell.run();
    return 0;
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
