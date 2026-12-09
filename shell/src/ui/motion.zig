// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Shared 200ms motion choreography helpers reused across shell surfaces,
//! popovers, overlays, and Settings pages.
const std = @import("std");
const zui = @import("zui");
const theme = @import("../theme.zig");

pub const duration_ms: f32 = 200;
pub const close_delay_ms: u64 = 200;

/// 200ms opacity + scale entrance for modal panels, overlays, and menus.
pub fn popIn(target: anytype, t: zui.Tag, scale_from: f32) void {
    target.animateAfterBuild(t, .{
        .property = .opacity,
        .from = .{ 0, 0 },
        .to = .{ 1, 1 },
        .duration_ms = duration_ms,
        .curve = theme.out,
    });
    target.animateAfterBuild(t, .{
        .property = .scale,
        .from = .{ scale_from, scale_from },
        .to = .{ 1, 1 },
        .duration_ms = duration_ms,
        .curve = theme.snappy,
    });
}

/// 200ms opacity + scale exit for modal panels and overlays.
pub fn popOut(target: anytype, t: zui.Tag, scale_to: f32) void {
    target.animate(t, .{
        .property = .opacity,
        .to = .{ 0, 0 },
        .duration_ms = duration_ms,
        .curve = theme.exit,
    });
    target.animate(t, .{
        .property = .scale,
        .to = .{ scale_to, scale_to },
        .duration_ms = duration_ms,
        .curve = theme.exit,
    });
}

/// 200ms opacity + translation entrance for bars, popovers, pages, and tabs.
pub fn slideIn(target: anytype, t: zui.Tag, dx: f32, dy: f32) void {
    target.animateAfterBuild(t, .{
        .property = .opacity,
        .from = .{ 0, 0 },
        .to = .{ 1, 1 },
        .duration_ms = duration_ms,
        .curve = theme.out,
    });
    target.animateAfterBuild(t, .{
        .property = .translation,
        .from = .{ dx, dy },
        .to = .{ 0, 0 },
        .duration_ms = duration_ms,
        .curve = theme.out,
    });
}

/// 200ms opacity + translation exit for bars and popovers.
pub fn slideOut(target: anytype, t: zui.Tag, dx: f32, dy: f32) void {
    target.animate(t, .{
        .property = .opacity,
        .to = .{ 0, 0 },
        .duration_ms = duration_ms,
        .curve = theme.exit,
    });
    target.animate(t, .{
        .property = .translation,
        .to = .{ dx, dy },
        .duration_ms = duration_ms,
        .curve = theme.exit,
    });
}

/// 200ms soft fade entrance for in-place content swaps.
pub fn fadeIn(target: anytype, t: zui.Tag, from_alpha: f32) void {
    target.animateAfterBuild(t, .{
        .property = .opacity,
        .from = .{ from_alpha, from_alpha },
        .to = .{ 1, 1 },
        .duration_ms = duration_ms,
        .curve = theme.out,
    });
}

/// 200ms soft fade exit.
pub fn fadeOut(target: anytype, t: zui.Tag) void {
    target.animate(t, .{
        .property = .opacity,
        .to = .{ 0, 0 },
        .duration_ms = duration_ms,
        .curve = theme.exit,
    });
}

test "motion helpers emit 200ms choreography" {
    const Rec = struct {
        n: usize = 0,
        last_dur: f32 = 0,
        pub fn animateAfterBuild(r: *@This(), _: zui.Tag, m: zui.Motion) void {
            r.n += 1;
            r.last_dur = m.duration_ms;
        }
        pub fn animate(r: *@This(), _: zui.Tag, m: zui.Motion) void {
            r.n += 1;
            r.last_dur = m.duration_ms;
        }
    };
    var rec: Rec = .{};
    popIn(&rec, 1, 0.95);
    try std.testing.expectEqual(@as(usize, 2), rec.n);
    try std.testing.expectEqual(@as(f32, 200), rec.last_dur);
    slideOut(&rec, 2, 0, -10);
    try std.testing.expectEqual(@as(usize, 4), rec.n);
    try std.testing.expectEqual(@as(f32, 200), rec.last_dur);
}
