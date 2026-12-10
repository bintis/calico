// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The layout rules of the Dock items. With the islands of the bar beside the Dock, the
//! Dock starts with the launcher button and the main capsule. Else the launcher button
//! is at the end, after a separator.
const std = @import("std");

/// The gap between two items.
pub const gap: f32 = 6;

pub const Kind = enum { app, minimized, library, capsule };

/// The room of the separator before an item, after the item `prev`. 0: no separator.
/// The launcher button and the main capsule at the start have none after them.
pub fn sepRoom(prev: ?Kind, kind: Kind) f32 {
    const p = prev orelse return 0;
    if (p == kind or p == .library or p == .capsule) return 0;
    return 2 * gap + 1;
}

/// The length of the main capsule (dock_capsule.zig). `want`: its length with the text.
/// `rest`: the length of the Dock without it. `axis`: the screen width. A long Dock has
/// only room for one icon, because the islands need the two sides.
pub fn capsuleLen(want: f32, icon: f32, rest: f32, axis: f32) f32 {
    return if (rest + want > 0.6 * axis) icon else want;
}

test "separators are between applications, minimized windows and the last button" {
    const eq = std.testing.expectEqual;
    const sep = 2 * gap + 1;
    try eq(@as(f32, 0), sepRoom(null, .app));
    try eq(@as(f32, 0), sepRoom(.app, .app));
    try eq(sep, sepRoom(.app, .minimized));
    try eq(sep, sepRoom(.app, .library));
    // The launcher button and the main capsule at the start.
    try eq(@as(f32, 0), sepRoom(.library, .capsule));
    try eq(@as(f32, 0), sepRoom(.library, .app));
    try eq(@as(f32, 0), sepRoom(.capsule, .app));
}

test "a long Dock has a small capsule" {
    const eq = std.testing.expectEqual;
    try eq(@as(f32, 224), capsuleLen(224, 52, 600, 1920));
    try eq(@as(f32, 52), capsuleLen(224, 52, 1100, 1920));
}
