// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Per-frame trace for the speed gate (design 4.9). One text line per event,
//! written with one write(2) to a file descriptor. tools/frames.sh in the
//! Calico tools directory reads the lines.
//!   frame t=NS seq=N bar=I cpu_ns=N gpu_ns=N damage_px=N full_px=N inst=N draws=N input_ns=N case=NAME
//!   present seq=N bar=I t=NS refresh_ns=N flags=N
//!   discard seq=N bar=I
//!   event t=NS name=NAME [text]
//! Times are CLOCK_MONOTONIC nanoseconds. gpu_ns is the GPU time of the frames
//! that completed since the previous frame (zui reads Vulkan timestamps).
const std = @import("std");
const linux = std.os.linux;

/// cold: the first hover or animation frame after the idle trim (code pages
/// come back from the page cache; design 6.4: reported on its own).
pub const Case = enum { none, start, tick, hover, anim, resize, cold };

pub const Frame = struct {
    t: u64,
    seq: u32,
    bar: u32,
    cpu_ns: u64,
    gpu_ns: u64,
    damage_px: u64,
    full_px: u64,
    instances: u32,
    draws: u32,
    input_ns: u64,
    case: Case,
};

pub const Trace = struct {
    fd: i32 = -1,

    pub fn on(t: Trace) bool {
        return t.fd >= 0;
    }

    fn put(t: Trace, comptime fmt: []const u8, args: anytype) void {
        if (t.fd < 0) return;
        var buffer: [512]u8 = undefined;
        const line = std.fmt.bufPrint(&buffer, fmt ++ "\n", args) catch return;
        _ = linux.write(t.fd, line.ptr, line.len);
    }

    pub fn frame(t: Trace, f: Frame) void {
        t.put("frame t={d} seq={d} bar={d} cpu_ns={d} gpu_ns={d} damage_px={d} full_px={d} inst={d} draws={d} input_ns={d} case={s}", .{
            f.t, f.seq, f.bar, f.cpu_ns, f.gpu_ns, f.damage_px, f.full_px, f.instances, f.draws, f.input_ns, @tagName(f.case),
        });
    }

    pub fn present(t: Trace, seq: u32, bar: u32, ns: u64, refresh_ns: u32, flags: u32) void {
        t.put("present seq={d} bar={d} t={d} refresh_ns={d} flags={d}", .{ seq, bar, ns, refresh_ns, flags });
    }

    pub fn discard(t: Trace, seq: u32, bar: u32) void {
        t.put("discard seq={d} bar={d}", .{ seq, bar });
    }

    pub fn event(t: Trace, ns: u64, name: []const u8, text: []const u8) void {
        t.put("event t={d} name={s} {s}", .{ ns, name, text });
    }
};

test "frame line format" {
    var fds: [2]i32 = undefined;
    try std.testing.expect(linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) == .SUCCESS);
    defer _ = linux.close(fds[0]);
    defer _ = linux.close(fds[1]);
    const t: Trace = .{ .fd = fds[1] };
    t.frame(.{ .t = 5, .seq = 1, .bar = 0, .cpu_ns = 100, .gpu_ns = 20, .damage_px = 30, .full_px = 40, .instances = 3, .draws = 2, .input_ns = 0, .case = .anim });
    var buffer: [256]u8 = undefined;
    const n = linux.read(fds[0], &buffer, buffer.len);
    try std.testing.expectEqualStrings("frame t=5 seq=1 bar=0 cpu_ns=100 gpu_ns=20 damage_px=30 full_px=40 inst=3 draws=2 input_ns=0 case=anim\n", buffer[0..n]);
}
