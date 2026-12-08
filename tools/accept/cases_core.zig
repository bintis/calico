// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Core black-box acceptance cases: IPC, desktop folders, power anims, 4.12ms, 16MB+lock.
const std = @import("std");
const harness = @import("harness.zig");
const ipc = @import("ipc.zig");

const Session = harness.Session;

pub fn expectOk(s: *Session, cmd: []const u8) !void {
    var buf: [4096]u8 = undefined;
    const ans = try s.shellIpc(cmd, &buf);
    if (!std.mem.startsWith(u8, ans, "ok")) {
        std.debug.print("  [fail] cmd '{s}' -> '{s}'\n", .{ cmd, ans });
        return error.ExpectedOk;
    }
}

pub fn expectContains(s: *Session, cmd: []const u8, needle: []const u8) !void {
    var buf: [16384]u8 = undefined;
    const ans = try s.shellIpc(cmd, &buf);
    if (std.mem.indexOf(u8, ans, needle) == null) {
        std.debug.print("  [fail] cmd '{s}' missing '{s}', got:\n{s}\n", .{ cmd, needle, ans });
        return error.MissingExpected;
    }
}

pub fn waitContains(s: *Session, cmd: []const u8, needle: []const u8, timeout_ms: u64) !void {
    var buf: [16384]u8 = undefined;
    const deadline = ipc.nowMs() + @as(i64, @intCast(timeout_ms));
    var last: []const u8 = "";
    while (ipc.nowMs() < deadline) {
        if (s.shellIpc(cmd, &buf)) |ans| {
            last = ans;
            if (std.mem.indexOf(u8, ans, needle) != null) return;
        } else |_| {}
        ipc.sleepMs(40);
    }
    std.debug.print("  [fail] cmd '{s}' missing '{s}', got:\n{s}\n", .{ cmd, needle, last });
    return error.MissingExpected;
}

pub fn c1_ipc_completeness(s: *Session) !void {
    const domains = [_][]const u8{
        "state",    "status", "anim",          "bar",     "dock",    "desktop",
        "wallpaper", "widgets", "popup",       "center",  "launcher", "switcher",
        "clipboard", "edit",    "notifications", "osd",   "audio",   "media",
        "net",      "tiling", "plugins",       "iconset", "ime",     "power",
        "lock",     "config", "perf",          "trim",    "report",
    };
    var buf: [16384]u8 = undefined;
    const list_out = try s.shellIpc("list", &buf);
    for (domains) |dom| {
        if (std.mem.indexOf(u8, list_out, dom) == null) {
            std.debug.print("  [fail] list missing domain '{s}'\n", .{dom});
            return error.MissingDomain;
        }
    }

    try expectContains(s, "state", "bar 0");
    try expectContains(s, "status", "bar 0");
    try expectContains(s, "anim state", "anim enabled=");
    try expectContains(s, "bar state", "bar enabled=");
    try expectContains(s, "dock state", "dock enabled=");
    try expectContains(s, "desktop state", "desktop dir=");
    try expectContains(s, "wallpaper state", "\n");
    try expectContains(s, "widgets state", "widgets enabled=");
    try expectContains(s, "popup state", "popup page=");
    try expectContains(s, "center state", "center open=");
    try expectContains(s, "launcher state", "launcher");
    try expectContains(s, "switcher state", "switcher");
    try expectContains(s, "clipboard state", "clipboard open=");
    try expectContains(s, "edit state", "edit open=");
    try expectContains(s, "notifications state", "notifications count=");
    try expectContains(s, "osd state", "osd visible=");
    try expectContains(s, "audio state", "audio known=");
    try expectContains(s, "media state", "media present=");
    try expectContains(s, "net state", "net wifi=");
    try expectContains(s, "tiling state", "tiling mode=");
    try expectContains(s, "iconset list", "active=");
    try expectContains(s, "ime state", "ime");
    try expectContains(s, "power state", "power state=");
    try expectContains(s, "lock status", "ok state=");
    try expectContains(s, "config path", "shell.toml");
    try expectOk(s, "config set appearance.shape rounded");
    try expectContains(s, "config get appearance.shape", "rounded");
    try expectContains(s, "config reload", "config generation=");
    try expectContains(s, "perf", "budget_us=4120");
    try expectContains(s, "trim", "trim mappings=");
    try expectContains(s, "report", "report rss_kib=");

    // Verify CLI returns non-zero exit code on unknown command.
    var cbuf: [1024]u8 = undefined;
    const res = try s.runCmd(&.{ s.calico_bin, "no-such-command-xyz" }, &.{}, &cbuf);
    if (res.code == 0) {
        std.debug.print("  [fail] expected non-zero exit for unknown CLI command\n", .{});
        return error.UnexpectedZeroExit;
    }
}

pub fn c2_desktop_folders(s: *Session) !void {
    const a = s.gpa;
    // 1. Dotted folder name preserved verbatim.
    try expectOk(s, "desktop new-folder proj.v2.d");
    ipc.sleepMs(80);
    const p1 = try std.fmt.allocPrint(a, "{s}/proj.v2.d", .{s.desktop_dir});
    defer a.free(p1);
    if (!ipc.isDir(p1)) return error.DottedFolderNotCreated;
    try waitContains(s, "desktop state", "name=proj.v2.d", 1500);
    try expectContains(s, "desktop list", "proj.v2.d");

    // 2. Recursive folder drop preserves nested files & dotted folder names.
    const src_sub = try std.fmt.allocPrint(a, "{s}/src_drop/a.b.dir/sub", .{s.out_dir});
    defer a.free(src_sub);
    try ipc.makePath(src_sub);
    const src_file = try std.fmt.allocPrint(a, "{s}/hello.txt", .{src_sub});
    defer a.free(src_file);
    try ipc.writeFile(src_file, "hello-folder");
    const drop_cmd = try std.fmt.allocPrint(a, "desktop drop {s}/src_drop/a.b.dir", .{s.out_dir});
    defer a.free(drop_cmd);
    try expectOk(s, drop_cmd);
    ipc.sleepMs(100);
    const dst_file = try std.fmt.allocPrint(a, "{s}/a.b.dir/sub/hello.txt", .{s.desktop_dir});
    defer a.free(dst_file);
    const body = ipc.readFileAlloc(a, dst_file, 1024) orelse return error.DropTreeMissing;
    defer a.free(body);
    if (!std.mem.eql(u8, body, "hello-folder")) return error.DropTreeContentMismatch;
    try waitContains(s, "desktop state", "name=a.b.dir", 1500);

    // 3. Clipboard copy-files + desktop paste of a folder.
    const c_sub = try std.fmt.allocPrint(a, "{s}/src_clip/clip.dir", .{s.out_dir});
    defer a.free(c_sub);
    try ipc.makePath(c_sub);
    const c_file = try std.fmt.allocPrint(a, "{s}/inner.txt", .{c_sub});
    defer a.free(c_file);
    try ipc.writeFile(c_file, "via-clip");
    const cp_cmd = try std.fmt.allocPrint(a, "clipboard copy-files {s}", .{c_sub});
    defer a.free(cp_cmd);
    try expectOk(s, cp_cmd);
    try expectOk(s, "desktop paste");
    ipc.sleepMs(100);
    const pasted = try std.fmt.allocPrint(a, "{s}/clip.dir/inner.txt", .{s.desktop_dir});
    defer a.free(pasted);
    if (!ipc.pathExists(pasted)) return error.ClipboardPasteFolderFailed;

    // 4. Rename & delete (trash).
    try expectOk(s, "desktop rename proj.v2.d proj.v3.d");
    const p3 = try std.fmt.allocPrint(a, "{s}/proj.v3.d", .{s.desktop_dir});
    defer a.free(p3);
    if (!ipc.isDir(p3) or ipc.isDir(p1)) return error.RenameFolderFailed;
    try expectOk(s, "desktop delete proj.v3.d");
    ipc.sleepMs(80);
    if (ipc.isDir(p3)) return error.DeleteFolderFailed;
}

pub fn c6_power_animations(s: *Session) !void {
    try expectOk(s, "anim on");
    try expectOk(s, "power logout --dry-run");
    try expectContains(s, "power state", "state=animating");
    try expectContains(s, "power state", "action=logout");
    try expectOk(s, "power cancel");
    try expectContains(s, "power state", "state=idle");

    try expectOk(s, "power poweroff --dry-run");
    try expectContains(s, "power state", "state=animating");
    ipc.sleepMs(540);
    try expectContains(s, "power state", "state=idle");
    try expectContains(s, "power state", "last=poweroff");

    // With animations off, power action settles immediately in 1 frame.
    try expectOk(s, "anim off");
    const t0 = ipc.nowMs();
    try expectOk(s, "power reboot --dry-run");
    const dt = ipc.nowMs() - t0;
    try expectContains(s, "power state", "state=idle");
    try expectContains(s, "power state", "last=reboot");
    if (dt > 150) {
        std.debug.print("  [fail] anim-off power reboot took {d}ms (>150ms)\n", .{dt});
        return error.PowerAnimOffSlow;
    }
}

pub fn c7_anim_off_frame_budget(s: *Session) !void {
    try expectOk(s, "anim off");
    ipc.sleepMs(80);
    try expectOk(s, "perf reset");

    const ops = [_][]const u8{
        "tick",                      "popup open volume",
        "popup open network",        "popup open notifications",
        "popup open power",          "popup open tiling",
        "popup open center",         "center tab media",
        "center tab calendar",       "center tab system",
        "popup close",               "launcher open",
        "launcher query term",       "launcher close",
        "clipboard open",            "clipboard close",
        "edit open",                 "edit popover theme",
        "edit popover widgets",      "edit close",
        "desktop rescan",            "osd brightness 0.6",
        "osd hide",                  "power sleep --dry-run",
        "tick",                      "tick",
        "tick",                      "tick",
    };
    var buf: [4096]u8 = undefined;
    var pbuf: [512]u8 = undefined;
    var prev_over: u64 = 0;
    for (ops) |op| {
        _ = try s.shellIpc(op, &buf);
        ipc.sleepMs(18);
        if (s.shellIpc("perf", &pbuf)) |ps| {
            const ov = ipc.parseKeyU64(ps, "over_4120us") orelse 0;
            if (ov > prev_over) {
                std.debug.print("  [slow-op] '{s}' -> {s}", .{ op, ps });
                prev_over = ov;
            }
        } else |_| {}
    }
    ipc.sleepMs(150);

    const perf = try s.shellIpc("perf", &buf);
    std.debug.print("  [perf] {s}", .{perf});
    const frames = ipc.parseKeyU64(perf, "frames") orelse 0;
    const max_us = ipc.parseKeyU64(perf, "max_us") orelse 999999;
    const over = ipc.parseKeyU64(perf, "over_4120us") orelse 999;
    if (std.mem.indexOf(u8, perf, "anim=off") == null) return error.AnimNotOff;
    if (frames < 10) return error.TooFewPerfSamples;
    if (max_us > 4120 or over > 0) {
        std.debug.print("  [fail] frame budget exceeded: max_us={d} over={d}\n", .{ max_us, over });
        return error.FrameBudgetExceeded;
    }
}

pub fn c8_memory_budget_16mb_with_lock(s: *Session) !void {
    // Restart ReleaseFast calico-shell cleanly so transient test state is cleared.
    try s.restartShell();
    ipc.sleepMs(500);

    try expectContains(s, "lock --wait", "ok locked");
    try expectContains(s, "lock status", "state=locked");
    // Wait for lock fade-in + automatic post-lock settled memory trim.
    ipc.sleepMs(650);

    var rbuf: [1024]u8 = undefined;
    const rep = try s.shellIpc("report", &rbuf);
    const mem = s.sumSuiteMemory();
    const pss_bytes = mem.pss_kib * 1024;
    const rss_bytes = mem.rss_kib * 1024;
    std.debug.print(
        "  [mem] procs={d} pss={d}KiB ({d}B) rss={d}KiB ({d}B) | {s}",
        .{ mem.procs, mem.pss_kib, pss_bytes, mem.rss_kib, rss_bytes, rep },
    );

    if (mem.procs == 0) return error.NoSuiteProcessFound;
    if (pss_bytes > 16_000_000 or rss_bytes > 16_777_216) {
        var sp: [64]u8 = undefined;
        const rp = std.fmt.bufPrint(&sp, "/proc/{d}/smaps_rollup", .{s.shell_pid}) catch "";
        if (ipc.readFileAlloc(s.gpa, rp, 8192)) |sm| {
            defer s.gpa.free(sm);
            std.debug.print("  [smaps_rollup]\n{s}\n", .{sm});
        }
        std.debug.print("  [fail] memory budget exceeded (limit PSS<=16MB RSS<=16MiB)\n", .{});
        return error.MemoryBudgetExceeded;
    }

    try expectContains(s, "lock test-unlock " ++ harness.lock_pw, "ok unlocked");
    ipc.sleepMs(100);
    try expectContains(s, "lock status", "state=unlocked");
}
