// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The layout rules of the Dock items. With the islands of the bar beside the Dock, the
//! Dock starts with the workspace indicator and the main capsule. The launcher button
//! is at the end, after a separator.
const std = @import("std");

/// The gap between two items.
pub const gap: f32 = 6;

pub const Kind = enum { app, minimized, library, capsule, workspaces, prev, next };

/// The room of the separator before an item, after the item `prev`. 0: no separator.
/// The Dock has two sides, as on a Mac, and one separator between them. The left side
/// holds the workspace indicator, the main capsule and the applications. The right side
/// holds the minimized windows and the library button at the end.
pub fn sepRoom(prev: ?Kind, kind: Kind) f32 {
    const p = prev orelse return 0;
    const left = p == .app or p == .capsule or p == .workspaces or p == .next;
    const right = kind == .minimized or kind == .library;
    return if (left and right) 2 * gap + 1 else 0;
}

/// The length of the main capsule (dock_capsule.zig). `want`: its length with the text.
/// `rest`: the length of the Dock without it. `axis`: the screen width. A long Dock has
/// only room for one icon, because the islands need the two sides.
pub fn capsuleLen(want: f32, icon: f32, rest: f32, axis: f32) f32 {
    return if (rest + want > 0.6 * axis) icon else want;
}

test "one separator divides the applications from the minimized windows" {
    const eq = std.testing.expectEqual;
    const sep = 2 * gap + 1;
    try eq(@as(f32, 0), sepRoom(null, .app));
    try eq(@as(f32, 0), sepRoom(null, .minimized));
    try eq(@as(f32, 0), sepRoom(.app, .app));
    try eq(sep, sepRoom(.app, .minimized));
    try eq(sep, sepRoom(.app, .library));
    // The right side has no separator inside it.
    try eq(@as(f32, 0), sepRoom(.minimized, .minimized));
    try eq(@as(f32, 0), sepRoom(.minimized, .library));
    // With no applications, the separator comes after the capsule or the indicator.
    try eq(sep, sepRoom(.capsule, .minimized));
    try eq(sep, sepRoom(.workspaces, .minimized));
    try eq(sep, sepRoom(.capsule, .library));
    try eq(sep, sepRoom(.workspaces, .library));
    // The workspace indicator and the main capsule at the start.
    try eq(@as(f32, 0), sepRoom(null, .workspaces));
    try eq(@as(f32, 0), sepRoom(.workspaces, .capsule));
    try eq(@as(f32, 0), sepRoom(.workspaces, .app));
    try eq(@as(f32, 0), sepRoom(.capsule, .app));
}

test "the launcher button is the last item, after the separator" {
    const order = [_]Kind{ .workspaces, .capsule, .app, .app, .minimized, .library };
    var seps: usize = 0;
    var prev: ?Kind = null;
    for (order) |k| {
        if (sepRoom(prev, k) > 0) seps += 1;
        prev = k;
    }
    try std.testing.expectEqual(@as(usize, 1), seps);
    // The separator is before the first minimized window.
    try std.testing.expectEqual(2 * gap + 1, sepRoom(.app, .minimized));
}

test "a long Dock has a small capsule" {
    const eq = std.testing.expectEqual;
    try eq(@as(f32, 224), capsuleLen(224, 52, 600, 1920));
    try eq(@as(f32, 52), capsuleLen(224, 52, 1100, 1920));
}

test {
    // The tests of the workspace indicator run with the layout tests.
    _ = @import("dock_ws.zig");
}
