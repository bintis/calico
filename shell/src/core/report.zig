// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The memory report of the shell process for the settings program
//! (design 2.9 "资源"): RSS, PSS (/proc/self/smaps_rollup) and the GPU
//! memory of the DRM clients of the process (/proc/self/fdinfo:
//! drm-memory-vram and drm-memory-gtt, each client id counted once).
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");

pub const Report = struct {
    rss_kib: u64 = 0,
    pss_kib: u64 = 0,
    pss_anon_kib: u64 = 0,
    pss_file_kib: u64 = 0,
    vram_kib: u64 = 0,
    gtt_kib: u64 = 0,
    threads: u64 = 0,

    pub fn write(r: Report, w: *std.Io.Writer) !void {
        try w.print("report rss_kib={d} pss_kib={d} pss_anon_kib={d} pss_file_kib={d} vram_kib={d} gtt_kib={d} threads={d}\n", .{
            r.rss_kib, r.pss_kib, r.pss_anon_kib, r.pss_file_kib, r.vram_kib, r.gtt_kib, r.threads,
        });
    }

    /// Read the answer of the "report" command (key=value words).
    pub fn parse(text: []const u8) ?Report {
        if (!std.mem.startsWith(u8, text, "report ")) return null;
        var r: Report = .{};
        var words = std.mem.tokenizeAny(u8, text[7..], " \n");
        while (words.next()) |word| {
            const eq = std.mem.indexOfScalar(u8, word, '=') orelse continue;
            const value = std.fmt.parseInt(u64, word[eq + 1 ..], 10) catch continue;
            inline for (.{ "rss_kib", "pss_kib", "pss_anon_kib", "pss_file_kib", "vram_kib", "gtt_kib", "threads" }) |name| {
                if (std.mem.eql(u8, word[0..eq], name)) @field(r, name) = value;
            }
        }
        return r;
    }
};

pub fn collect() Report {
    var r: Report = .{};
    var buffer: [4096]u8 = undefined;
    if (readSmall("/proc/self/status", &buffer)) |text| {
        r.rss_kib = field(text, "VmRSS:");
        r.threads = field(text, "Threads:");
    }
    if (readSmall("/proc/self/smaps_rollup", &buffer)) |text| {
        r.pss_kib = field(text, "Pss:");
        r.pss_anon_kib = field(text, "Pss_Anon:");
        r.pss_file_kib = field(text, "Pss_File:");
    }
    gpu(&r);
    return r;
}

fn gpu(r: *Report) void {
    const dir = c.opendir("/proc/self/fdinfo") orelse return;
    defer _ = c.closedir(dir);
    var seen: [16]u64 = undefined;
    var seen_n: usize = 0;
    while (c.readdir(dir)) |entry| {
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.*.d_name)), 0);
        if (name.len == 0 or name[0] == '.') continue;
        var path_buffer: [64]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&path_buffer, "/proc/self/fdinfo/{s}", .{name}, 0) catch continue;
        var buffer: [4096]u8 = undefined;
        const text = readSmall(path, &buffer) orelse continue;
        const client = drm(text) orelse continue;
        var known = false;
        for (seen[0..seen_n]) |id| if (id == client.id) {
            known = true;
        };
        if (known) continue;
        if (seen_n < seen.len) {
            seen[seen_n] = client.id;
            seen_n += 1;
        }
        r.vram_kib += client.vram_kib;
        r.gtt_kib += client.gtt_kib;
    }
}

pub const Client = struct { id: u64, vram_kib: u64, gtt_kib: u64 };

/// The DRM client of one fdinfo text, or null for other files.
pub fn drm(text: []const u8) ?Client {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var id: ?u64 = null;
    var client: Client = .{ .id = 0, .vram_kib = 0, .gtt_kib = 0 };
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "drm-client-id:")) id = number(line);
        if (std.mem.startsWith(u8, line, "drm-memory-vram:")) client.vram_kib = sizeKib(line);
        if (std.mem.startsWith(u8, line, "drm-memory-gtt:")) client.gtt_kib = sizeKib(line);
    }
    client.id = id orelse return null;
    return client;
}

fn number(line: []const u8) u64 {
    var words = std.mem.tokenizeAny(u8, line, " \t:");
    _ = words.next();
    return std.fmt.parseInt(u64, words.next() orelse "0", 10) catch 0;
}

/// "drm-memory-vram:  1234 KiB" (also MiB or plain bytes).
fn sizeKib(line: []const u8) u64 {
    var words = std.mem.tokenizeAny(u8, line, " \t:");
    _ = words.next();
    const n = std.fmt.parseInt(u64, words.next() orelse "0", 10) catch 0;
    const unit = words.next() orelse "";
    if (std.mem.eql(u8, unit, "MiB")) return n * 1024;
    if (std.mem.eql(u8, unit, "GiB")) return n * 1024 * 1024;
    if (std.mem.eql(u8, unit, "KiB")) return n;
    return n / 1024;
}

fn field(text: []const u8, name: []const u8) u64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, name)) return number(line);
    }
    return 0;
}

fn readSmall(path: [*:0]const u8, buffer: []u8) ?[]const u8 {
    const rc = linux.open(path, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var used: usize = 0;
    while (used < buffer.len) {
        const n = linux.read(fd, buffer[used..].ptr, buffer.len - used);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        used += n;
    }
    return buffer[0..used];
}

test "fdinfo of a DRM client" {
    const text = "pos:\t0\nflags:\t02100002\ndrm-driver:\tamdgpu\ndrm-client-id:\t42\ndrm-memory-vram:\t20480 KiB\ndrm-memory-gtt:\t2 MiB\n";
    const cl = drm(text).?;
    try std.testing.expectEqual(@as(u64, 42), cl.id);
    try std.testing.expectEqual(@as(u64, 20480), cl.vram_kib);
    try std.testing.expectEqual(@as(u64, 2048), cl.gtt_kib);
    try std.testing.expect(drm("pos:\t0\nflags:\t0\n") == null);
}

test "report text round trip" {
    var buffer: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try (Report{ .rss_kib = 1, .pss_kib = 2, .vram_kib = 3, .gtt_kib = 4, .threads = 5 }).write(&w);
    const r = Report.parse(w.buffered()).?;
    try std.testing.expectEqual(@as(u64, 2), r.pss_kib);
    try std.testing.expectEqual(@as(u64, 3), r.vram_kib);
    try std.testing.expectEqual(@as(u64, 5), r.threads);
    try std.testing.expect(Report.parse("unknown command") == null);
}

test "status fields" {
    try std.testing.expectEqual(@as(u64, 1234), field("Name:\tx\nVmRSS:\t    1234 kB\n", "VmRSS:"));
}
