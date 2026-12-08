// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Reserved workspaces: the plugin contribution "workspace.*"
//! (docs/plugins.md). The windows of one application stay on the
//! reserved workspace. A different window cannot stay on it.
const std = @import("std");
const comp_mod = @import("../compositor/api.zig");
const plugins_mod = @import("plugins.zig");
const ws_menu = @import("../surfaces/ws_menu.zig");
const Shell = @import("../shell.zig").Shell;

pub const Reserved = struct { id: i64, class: []const u8, name: []const u8 };

/// The reservation of the workspace id by an enabled plugin.
pub fn of(sh: *const Shell, id: i64) ?Reserved {
    if (id < 1) return null;
    for (sh.plugins.slice()) |*p| {
        if (plugins_mod.reservedWs(p) != id) continue;
        return .{ .id = id, .class = p.workspace.class.slice(), .name = p.workspace.name.slice() };
    }
    return null;
}

fn isClass(cl: comp_mod.Client, class: []const u8) bool {
    const eql = std.ascii.eqlIgnoreCase;
    return eql(cl.class, class) or eql(cl.initialClass, class);
}

/// The workspace that the client must move to. Null: the client stays.
/// - A window of the class goes to the reserved workspace id. A window on
///   a special workspace (a minimized window) stays.
/// - A different window on the reserved workspace goes to other.
pub fn place(cl: comp_mod.Client, id: i64, class: []const u8, other: i64) ?i64 {
    if (isClass(cl, class)) return if (cl.workspace.id > 0 and cl.workspace.id != id) id else null;
    return if (cl.workspace.id == id) other else null;
}

/// Moves each window that is on the wrong side of a reservation. The
/// shell calls this after each change of the Hyprland state.
pub fn enforce(sh: *Shell) void {
    const snap = sh.comp.snapshot;
    var moves: [40]comp_mod.Move = undefined;
    var n: usize = 0;
    for (sh.plugins.slice()) |*p| {
        const id = plugins_mod.reservedWs(p);
        if (id == 0) continue;
        const other = ws_menu.closeTarget(snap, id);
        for (snap.clients) |cl| {
            if (!cl.mapped or cl.address.len == 0 or n == moves.len) continue;
            const dest = place(cl, id, p.workspace.class.slice(), other) orelse continue;
            // The focused window takes the user with it.
            const follow = std.mem.eql(u8, cl.address, snap.active);
            moves[n] = .{ .address = cl.address, .workspace = dest, .follow = follow };
            n += 1;
        }
    }
    sh.comp.call(.reserve, .{moves[0..n]});
}

test "place keeps one class on the reserved workspace" {
    const lg = "looking-glass-client";
    const on = struct {
        fn ws(class: []const u8, id: i64) comp_mod.Client {
            return .{ .class = class, .workspace = .{ .id = id } };
        }
    }.ws;
    // The window of the class goes to the reserved workspace.
    try std.testing.expectEqual(@as(?i64, 9), place(on(lg, 2), 9, lg, 8));
    try std.testing.expectEqual(@as(?i64, null), place(on(lg, 9), 9, lg, 8));
    try std.testing.expectEqual(@as(?i64, 9), place(on("Looking-Glass-Client", 1), 9, lg, 8));
    // A minimized window (special workspace) stays.
    try std.testing.expectEqual(@as(?i64, null), place(on(lg, -99), 9, lg, 8));
    // A different window leaves the reserved workspace.
    try std.testing.expectEqual(@as(?i64, 8), place(on("ghostty", 9), 9, lg, 8));
    try std.testing.expectEqual(@as(?i64, null), place(on("ghostty", 3), 9, lg, 8));
}
