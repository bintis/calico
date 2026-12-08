// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Layout numbers of the volume page of the popup. The page code in pages.zig
//! draws with these numbers. This file imports only std, so a unit test can
//! check the content height without a compositor.
const std = @import("std");

/// Gap above each section of the page.
pub const gap: f32 = 12;
/// Advance of one device row or of one device list header row.
pub const dev_row: f32 = 38;

/// The values that set the content height.
pub const Layout = struct {
    /// The input (microphone) card is on the page.
    mic: bool = false,
    streams: usize = 0,
    sinks: usize = 0,
    sources: usize = 0,
    /// The output device list is open.
    out_open: bool = false,
    /// The input device list is open.
    in_open: bool = false,
};

/// Height of one device list: the gap, the header row, and the device rows of an open list.
fn listHeight(n: usize, open: bool) f32 {
    const rows: f32 = if (open) @floatFromInt(n) else 0;
    return gap + dev_row + rows * dev_row;
}

/// Height of the page content below the popup title. The caller adds its bottom padding.
pub fn contentHeight(l: Layout) f32 {
    var h: f32 = 46; // master output card
    if (l.mic) h += gap + 20 + 44; // input mic card
    if (l.streams > 0) h += gap + 20 + @as(f32, @floatFromInt(l.streams)) * 56;
    h += listHeight(l.sinks, l.out_open); // output devices
    if (l.sources > 0) h += listHeight(l.sources, l.in_open); // input devices
    return h;
}

test "volume content height follows the open state of the device lists" {
    var l: Layout = .{ .mic = true, .sinks = 3, .sources = 2 };
    // Closed lists: master card, mic card, and one header row for each list.
    const closed = contentHeight(l);
    try std.testing.expectEqual(@as(f32, 46 + 76 + 50 + 50), closed);
    l.out_open = true;
    try std.testing.expectEqual(closed + 3 * 38, contentHeight(l));
    l.in_open = true;
    try std.testing.expectEqual(closed + 5 * 38, contentHeight(l));
    l.out_open = false;
    try std.testing.expectEqual(closed + 2 * 38, contentHeight(l));
    // Each application stream adds one card below one section label.
    l.streams = 2;
    try std.testing.expectEqual(closed + 2 * 38 + 32 + 2 * 56, contentHeight(l));
}

test "volume content height with no device" {
    // The lists are closed by default.
    const none: Layout = .{};
    try std.testing.expect(!none.out_open and !none.in_open);
    // The output list always has its header row. The page has no input list.
    try std.testing.expectEqual(@as(f32, 46 + 50), contentHeight(none));
    // An open list with no device has no rows.
    const open: Layout = .{ .out_open = true, .in_open = true };
    try std.testing.expectEqual(contentHeight(none), contentHeight(open));
}
