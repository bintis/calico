// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The compositor contribution: the "compositor.driver" key in plugin.toml (see
//! docs/plugins.md). It only selects the driver: no thread, timer, fd or process.
const std = @import("std");
const api = @import("../compositor/api.zig");
const keyscan = @import("keyscan.zig");

/// The driver that the shell runs when `id` is the compositor of the session. The
/// driver runs only when an enabled plugin declares it (plugins/<id>/plugin.toml).
pub fn find(list: []const @import("plugins.zig").Plugin, id: api.DriverId) api.DriverId {
    for (list) |*p| if (p.driver == id) return if (p.enabled) id else .none;
    return .none;
}

/// Start or stop the driver so that it agrees with the plugin switches. Call
/// it between event batches: a batch can hold an event of the old driver.
pub fn sync(sh: *@import("../shell.zig").Shell) void {
    sh.plugins.driver_dirty = false;
    const want = find(sh.plugins.slice(), api.detect(@import("../core/proc.zig").env));
    if (want == @as(api.DriverId, sh.comp.driver)) return;
    sh.comp.call(.deinit, .{});
    if (want == .none) sh.comp = .{} else sh.comp.init(sh.gpa, &sh.loop);
    sh.comp.changed = true;
    if (sh.bus.connected()) sh.syncImeOverlay();
    if (sh.comp.available and sh.options.exit_after_ms == 0) sh.config.syncHyprLua();
    if (want != .none and keyscan.startup == .unknown) {
        // Fresh compositor install (no configuration file, or the stock file
        // of the compositor): write the Calico keybindings once. A
        // configuration with own content of the user is never touched here;
        // the guide only reads it.
        var arena_st: std.heap.ArenaAllocator = .init(sh.gpa);
        defer arena_st.deinit();
        var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
        const exe = @import("../core/proc.zig").selfExe(&exe_buf);
        keyscan.startup = keyscan.provisionIfFresh(arena_st.allocator(), want, exe);
    }
}
