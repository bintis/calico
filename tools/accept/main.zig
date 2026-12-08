// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! calico-shell-accept: standalone black-box acceptance runner for Calico.
//! Usage: calico-shell-accept run <calico-shell-bin> <out-dir> [--preset full] [--filter <sub-str>]
const std = @import("std");
const linux = std.os.linux;
const harness = @import("harness.zig");
const ipc = @import("ipc.zig");
const core = @import("cases_core.zig");
const ux = @import("cases_ux.zig");

const Case = struct {
    name: []const u8,
    run: *const fn (*harness.Session) anyerror!void,
};

const all_cases = [_]Case{
    .{ .name = "c1_ipc_completeness", .run = core.c1_ipc_completeness },
    .{ .name = "c2_desktop_folders", .run = core.c2_desktop_folders },
    .{ .name = "c3_shape_and_settings_ux", .run = ux.c3_shape_and_settings_ux },
    .{ .name = "c4_edit_mode_redesign", .run = ux.c4_edit_mode_redesign },
    .{ .name = "c5_iconsets_and_plugins", .run = ux.c5_iconsets_and_plugins },
    .{ .name = "c6_power_animations", .run = core.c6_power_animations },
    .{ .name = "c7_anim_off_frame_budget", .run = core.c7_anim_off_frame_budget },
    .{ .name = "c8_memory_budget_16mb_with_lock", .run = core.c8_memory_budget_16mb_with_lock },
    .{ .name = "c9_svg_icon_and_wayland_fcitx5", .run = ux.c9_svg_icon_and_wayland_fcitx5 },
};

fn absPath(a: std.mem.Allocator, p: []const u8) ![]const u8 {
    if (p.len > 0 and p[0] == '/') return a.dupe(u8, p);
    var cwd_buf: [std.fs.max_path_bytes]u8 = undefined;
    const rc = linux.getcwd(&cwd_buf, cwd_buf.len);
    if (linux.errno(rc) != .SUCCESS) return error.GetcwdFailed;
    const cwd = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&cwd_buf)), 0);
    return std.fmt.allocPrint(a, "{s}/{s}", .{ cwd, p });
}

pub fn main(init: std.process.Init) !u8 {
    const gpa = std.heap.c_allocator;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const eql = std.mem.eql;

    if (args.len < 4 or !eql(u8, args[1], "run")) {
        std.debug.print(
            "usage: calico-shell-accept run <calico-shell-bin> <out-dir> " ++
                "[--preset full] [--filter <substr>]\n",
            .{},
        );
        return 2;
    }

    const calico_bin = try absPath(arena, args[2]);
    const out_dir = try absPath(arena, args[3]);
    var filter: ?[]const u8 = null;
    var i: usize = 4;
    while (i < args.len) : (i += 1) {
        if (eql(u8, args[i], "--filter") and i + 1 < args.len) {
            i += 1;
            filter = args[i];
        } else if (eql(u8, args[i], "--preset") and i + 1 < args.len) {
            i += 1;
        }
    }

    const orig_path = init.environ_map.get("PATH") orelse
        "/run/current-system/sw/bin:/usr/bin:/bin";
    const orig_user = init.environ_map.get("USER") orelse "user";
    const orig_ld = init.environ_map.get("LD_LIBRARY_PATH") orelse "";

    const s = harness.Session.init(
        gpa, calico_bin, out_dir, orig_path, orig_user, orig_ld,
    ) catch |err| {
        std.debug.print("calico-shell-accept: harness init failed: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer s.deinit();

    var passed: u32 = 0;
    var failed: u32 = 0;
    var report: std.ArrayList(u8) = .empty;
    defer report.deinit(gpa);

    for (all_cases) |tc| {
        if (filter) |flt| if (std.mem.indexOf(u8, tc.name, flt) == null) continue;
        const t0 = ipc.nowMs();
        if (tc.run(s)) |_| {
            const dt = ipc.nowMs() - t0;
            std.debug.print("PASS {s} ({d} ms)\n", .{ tc.name, dt });
            const line = try std.fmt.allocPrint(gpa, "PASS {s} ({d} ms)\n", .{ tc.name, dt });
            defer gpa.free(line);
            try report.appendSlice(gpa, line);
            passed += 1;
        } else |err| {
            const dt = ipc.nowMs() - t0;
            std.debug.print("FAIL {s} ({d} ms): {s}\n", .{ tc.name, dt, @errorName(err) });
            const line = try std.fmt.allocPrint(
                gpa, "FAIL {s} ({d} ms): {s}\n", .{ tc.name, dt, @errorName(err) },
            );
            defer gpa.free(line);
            try report.appendSlice(gpa, line);
            failed += 1;
        }
    }

    const res_p = try std.fmt.allocPrint(arena, "{s}/results.txt", .{out_dir});
    ipc.writeFile(res_p, report.items) catch {};
    std.debug.print("SUMMARY passed={d} failed={d}\n", .{ passed, failed });
    return if (failed == 0 and passed > 0) 0 else 1;
}
