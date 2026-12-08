// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Process memory rules (design 4.5 S1, R1, R2; own implementation).
//! - tune(): glibc keeps few arenas, returns large blocks with munmap, and trims
//!   the heap top early.
//! - trim(): after 30 s without frames: malloc_trim, then MADV_DONTNEED on every
//!   read-only, file-backed mapping that has no anonymous (copy-on-write)
//!   pages: program and library code, read-only data, font files, fontconfig
//!   caches. The pages stay in the page cache and come back on the next use.
//!   Mappings with anonymous pages (for example relocated RELRO data) are never
//!   touched, so no data is lost.
const std = @import("std");
const linux = std.os.linux;

extern "c" fn mallopt(param: c_int, value: c_int) c_int;
extern "c" fn malloc_trim(pad: usize) c_int;

const M_TRIM_THRESHOLD: c_int = -1;
const M_MMAP_THRESHOLD: c_int = -3;
const M_ARENA_MAX: c_int = -8;

pub fn tune() void {
    _ = mallopt(M_ARENA_MAX, 1);
    _ = mallopt(M_MMAP_THRESHOLD, 64 * 1024);
    _ = mallopt(M_TRIM_THRESHOLD, 64 * 1024);
}

pub const Result = struct { mappings: u32 = 0, released_kib: u64 = 0 };

/// One mapping of /proc/self/smaps that may be released.
pub const Mapping = struct { start: usize, end: usize, rss_kib: u64 };

/// Line-by-line /proc/self/smaps parser state.
pub const Scanner = struct {
    current: ?Mapping = null,
    candidate: bool = false,
    anonymous: u64 = 0,
    swap: u64 = 0,

    pub fn feedLine(sc: *Scanner, line: []const u8) ?Mapping {
        if (header(line)) |h| {
            sc.current = .{ .start = h.start, .end = h.end, .rss_kib = 0 };
            sc.candidate = h.candidate;
            sc.anonymous = 0;
            sc.swap = 0;
            return null;
        }
        if (sc.current == null) return null;
        if (std.mem.startsWith(u8, line, "Rss:")) sc.current.?.rss_kib = kib(line);
        if (std.mem.startsWith(u8, line, "Anonymous:")) sc.anonymous = kib(line);
        if (std.mem.startsWith(u8, line, "Swap:")) sc.swap = kib(line);
        if (std.mem.startsWith(u8, line, "VmFlags:")) {
            const clean = sc.anonymous == 0 and sc.swap == 0;
            const keep = sc.candidate and clean and sc.current.?.rss_kib > 0;
            const out = if (keep) sc.current else null;
            sc.current = null;
            return out;
        }
        return null;
    }
};

/// Chunk-oriented /proc/self/smaps scanner using only fixed stack storage.
pub const StreamScanner = struct {
    scanner: Scanner = .{},
    line_buf: [512]u8 = undefined,
    line_len: usize = 0,
    overflow: bool = false,

    pub fn feedChunk(ss: *StreamScanner, chunk: []const u8, context: anytype, comptime found: fn (@TypeOf(context), Mapping) void) void {
        for (chunk) |byte| {
            if (byte == '\n') {
                ss.flushLine(context, found);
            } else if (ss.line_len < ss.line_buf.len) {
                ss.line_buf[ss.line_len] = byte;
                ss.line_len += 1;
            } else {
                ss.overflow = true;
            }
        }
    }

    pub fn finish(ss: *StreamScanner, context: anytype, comptime found: fn (@TypeOf(context), Mapping) void) void {
        if (ss.line_len > 0 or ss.overflow) ss.flushLine(context, found);
    }

    fn flushLine(ss: *StreamScanner, context: anytype, comptime found: fn (@TypeOf(context), Mapping) void) void {
        const line = ss.line_buf[0..ss.line_len];
        const overflow = ss.overflow;
        ss.line_len = 0;
        ss.overflow = false;
        if (overflow) {
            if (header(line)) |h| {
                ss.scanner.current = .{ .start = h.start, .end = h.end, .rss_kib = 0 };
                ss.scanner.candidate = false;
                ss.scanner.anonymous = 0;
                ss.scanner.swap = 0;
            }
            return;
        }
        if (ss.scanner.feedLine(line)) |m| found(context, m);
    }
};

/// Parse smaps text; call found() for every releasable mapping.
pub fn scan(text: []const u8, context: anytype, comptime found: fn (@TypeOf(context), Mapping) void) void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var sc: Scanner = .{};
    while (lines.next()) |line| {
        if (sc.feedLine(line)) |m| found(context, m);
    }
}

const Header = struct { start: usize, end: usize, candidate: bool };

fn header(line: []const u8) ?Header {
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    const range = words.next() orelse return null;
    const dash = std.mem.indexOfScalar(u8, range, '-') orelse return null;
    const start = std.fmt.parseInt(usize, range[0..dash], 16) catch return null;
    const end = std.fmt.parseInt(usize, range[dash + 1 ..], 16) catch return null;
    const perms = words.next() orelse return null;
    if (perms.len != 4) return null;
    _ = words.next() orelse return null;
    _ = words.next() orelse return null;
    _ = words.next() orelse return null;
    const path = words.rest();
    const candidate = perms[0] == 'r' and perms[1] == '-' and path.len > 0 and path[0] == '/' and
        !std.mem.startsWith(u8, path, "/dev/") and !std.mem.startsWith(u8, path, "/memfd:") and
        std.mem.indexOf(u8, path, "(deleted)") == null;
    return .{ .start = start, .end = end, .candidate = candidate };
}

fn kib(line: []const u8) u64 {
    var words = std.mem.tokenizeAny(u8, line, " \t:");
    _ = words.next();
    return std.fmt.parseInt(u64, words.next() orelse "0", 10) catch 0;
}

/// Release one mapping. With /proc/self/pagemap, only its present clean file
/// pages go. MADV_DONTNEED on a copy-on-write page of a private file mapping
/// loads the file page again: relocated data (for example .fini_array) then
/// holds unrelocated values and the next call through it crashes. The smaps
/// line can miss such pages (a swapped page is not in "Anonymous:"), so the
/// pagemap check is the main guard.
fn release(result: *Result, pagemap: i32, m: Mapping) void {
    if (pagemap >= 0) {
        trimFilePages(pagemap, m.start, m.end);
    } else {
        const rc = linux.madvise(@ptrFromInt(m.start), m.end - m.start, linux.MADV.DONTNEED);
        if (linux.errno(rc) != .SUCCESS) return;
    }
    result.mappings += 1;
    result.released_kib += m.rss_kib;
}

/// Return free heap memory only (after start-up and other bursts).
pub fn trimHeap() void {
    _ = malloc_trim(0);
}

pub fn trim() Result {
    _ = malloc_trim(0);
    var result: Result = .{};
    const rc = linux.open("/proc/self/smaps", .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return result;
    const fd: i32 = @intCast(rc);

    const Batch = struct {
        items: [512]Mapping = undefined,
        len: usize = 0,
        result: *Result,
        pagemap: i32,

        fn push(b: *@This(), m: Mapping) void {
            if (b.len == b.items.len) b.flush();
            b.items[b.len] = m;
            b.len += 1;
        }

        fn flush(b: *@This()) void {
            for (b.items[0..b.len]) |m| release(b.result, b.pagemap, m);
            b.len = 0;
        }
    };

    const map_rc = linux.open("/proc/self/pagemap", .{ .CLOEXEC = true }, 0);
    const pagemap: i32 = if (linux.errno(map_rc) == .SUCCESS) @intCast(map_rc) else -1;
    defer if (pagemap >= 0) {
        _ = linux.close(pagemap);
    };
    var batch: Batch = .{ .result = &result, .pagemap = pagemap };
    var stream: StreamScanner = .{};
    var chunk: [8192]u8 = undefined;
    while (true) {
        const n = linux.read(fd, &chunk, chunk.len);
        const e = linux.errno(n);
        if (e == .INTR) continue;
        if (e != .SUCCESS or n == 0) break;
        stream.feedChunk(chunk[0..n], &batch, Batch.push);
    }
    _ = linux.close(fd);
    stream.finish(&batch, Batch.push);
    batch.flush();
    return result;
}

/// VmRSS of this process in KiB (cheap: /proc/self/statm).
/// True when a /proc/self/maps line names a clean file mapping that nothing
/// writes: program code (r-xp) or a read-only font file. These pages can go
/// without the smaps scan, because they hold no private (copy-on-write) data.
pub fn codeLine(line: []const u8) ?[2]usize {
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    const range = words.next() orelse return null;
    const perms = words.next() orelse return null;
    inline for (0..3) |_| _ = words.next() orelse return null;
    const path = words.rest();
    if (path.len == 0 or path[0] != '/' or std.mem.startsWith(u8, path, "/dev/")) return null;
    if (std.mem.endsWith(u8, path, "(deleted)")) return null;
    const font = std.mem.endsWith(u8, path, ".ttf") or std.mem.endsWith(u8, path, ".ttc") or
        std.mem.endsWith(u8, path, ".otf");
    const code = std.mem.eql(u8, perms, "r-xp");
    if (!code and !(font and std.mem.eql(u8, perms, "r--p"))) return null;
    const dash = std.mem.indexOfScalar(u8, range, '-') orelse return null;
    const start = std.fmt.parseInt(usize, range[0..dash], 16) catch return null;
    const end = std.fmt.parseInt(usize, range[dash + 1 ..], 16) catch return null;
    return .{ start, end };
}

/// True when a /proc/self/maps line names a read-only private file mapping
/// (r--p). Such a mapping can hold changed (copy-on-write) pages, for example
/// relocated data. trimFilePages releases only its clean file pages.
pub fn readOnlyLine(line: []const u8) ?[2]usize {
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    const range = words.next() orelse return null;
    const perms = words.next() orelse return null;
    inline for (0..3) |_| _ = words.next() orelse return null;
    const path = words.rest();
    if (!std.mem.eql(u8, perms, "r--p")) return null;
    if (path.len == 0 or path[0] != '/' or std.mem.startsWith(u8, path, "/dev/")) return null;
    if (std.mem.endsWith(u8, path, "(deleted)")) return null;
    const dash = std.mem.indexOfScalar(u8, range, '-') orelse return null;
    const start = std.fmt.parseInt(usize, range[0..dash], 16) catch return null;
    const end = std.fmt.parseInt(usize, range[dash + 1 ..], 16) catch return null;
    return .{ start, end };
}

/// A pagemap entry of a clean file page: present (bit 63) and file-backed (bit 61).
/// A copy-on-write page is anonymous, so bit 61 is clear for it.
pub fn cleanFilePage(entry: u64) bool {
    return entry >> 63 & 1 == 1 and entry >> 61 & 1 == 1;
}

/// Release the clean file pages of one mapping. Changed pages stay.
fn trimFilePages(pagemap: i32, start: usize, end: usize) void {
    const page = std.heap.pageSize();
    var entries: [512]u64 = undefined;
    var at = start;
    while (at < end) {
        const count = @min(entries.len, (end - at) / page);
        const bytes = std.mem.sliceAsBytes(entries[0..count]);
        const n = linux.pread(pagemap, bytes.ptr, bytes.len, @intCast(at / page * 8));
        if (linux.errno(n) != .SUCCESS or n != bytes.len) return;
        var run: usize = 0;
        for (entries[0..count], 0..) |entry, i| {
            if (cleanFilePage(entry)) {
                run += 1;
                if (i + 1 < count) continue;
            }
            const last = if (cleanFilePage(entry)) i + 1 else i;
            if (run > 0) {
                const from = at + (last - run) * page;
                _ = linux.madvise(@ptrFromInt(from), run * page, linux.MADV.DONTNEED);
            }
            run = 0;
        }
        at += count * page;
    }
}

/// Return the pages of program code and font files to the page cache.
/// The cost is small (one /proc/self/maps read), so it can run after each
/// burst of frames. The pages come back from the page cache on the next use.
pub fn trimCode() Result {
    return trimCodeOf(null);
}

/// Like trimCode, but only for the files whose path contains one of the names.
pub fn trimCodeOf(names: ?[]const []const u8) Result {
    var result: Result = .{};
    const rc = linux.open("/proc/self/maps", .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return result;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const map_rc = linux.open("/proc/self/pagemap", .{ .CLOEXEC = true }, 0);
    const pagemap: i32 = if (linux.errno(map_rc) == .SUCCESS) @intCast(map_rc) else -1;
    defer if (pagemap >= 0) {
        _ = linux.close(pagemap);
    };
    var line_buf: [512]u8 = undefined;
    var line_len: usize = 0;
    var chunk: [4096]u8 = undefined;
    while (true) {
        const n = linux.read(fd, &chunk, chunk.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        for (chunk[0..n]) |byte| {
            if (byte != '\n') {
                if (line_len < line_buf.len) line_buf[line_len] = byte;
                line_len += 1;
                continue;
            }
            const whole = line_len <= line_buf.len;
            const named = whole and named: {
                const wanted = names orelse break :named true;
                const text = line_buf[0..line_len];
                for (wanted) |name| if (std.mem.indexOf(u8, text, name) != null) break :named true;
                break :named false;
            };
            if (named) if (codeLine(line_buf[0..line_len])) |r| {
                // Code and font pages are clean file pages. The pagemap
                // check still keeps a changed page (text relocation).
                if (pagemap >= 0) {
                    trimFilePages(pagemap, r[0], r[1]);
                    result.mappings += 1;
                } else {
                    const len = r[1] - r[0];
                    const done = linux.madvise(@ptrFromInt(r[0]), len, linux.MADV.DONTNEED);
                    if (linux.errno(done) == .SUCCESS) result.mappings += 1;
                }
            } else if (readOnlyLine(line_buf[0..line_len])) |r| if (pagemap >= 0) {
                trimFilePages(pagemap, r[0], r[1]);
                result.mappings += 1;
            };
            line_len = 0;
        }
    }
    return result;
}

test "read-only trim takes r--p file mappings and only clean file pages" {
    const lib = "7f00-8f00 r--p 00000000 00:1f 9 /nix/store/x/lib/libc.so.6";
    try std.testing.expectEqual([2]usize{ 0x7f00, 0x8f00 }, readOnlyLine(lib).?);
    try std.testing.expect(readOnlyLine("7f00-8f00 rw-p 00000000 00:1f 9 /nix/x/lib/a.so") == null);
    try std.testing.expect(readOnlyLine("7f00-8f00 r--p 00000000 00:00 0 [vvar]") == null);
    try std.testing.expect(cleanFilePage(1 << 63 | 1 << 61 | 5));
    try std.testing.expect(!cleanFilePage(1 << 63 | 5));
    try std.testing.expect(!cleanFilePage(1 << 61));
}

test "code trim takes only code and read-only font mappings" {
    const code = "00400000-00500000 r-xp 00000000 00:1f 123 /nix/store/x/bin/calico-shell";
    try std.testing.expectEqual([2]usize{ 0x400000, 0x500000 }, codeLine(code).?);
    const font = "7f00-8f00 r--p 00000000 00:1f 9 /nix/store/f/share/fonts/Inter.ttc";
    try std.testing.expect(codeLine(font) != null);
    const lib = "7f00-8f00 r--p 00000000 00:1f 9 /nix/store/x/lib/libc.so.6";
    try std.testing.expect(codeLine(lib) == null);
    try std.testing.expect(codeLine("7f00-8f00 rw-p 00000000 00:00 0 [heap]") == null);
    try std.testing.expect(codeLine("7f00-8f00 r-xp 00000000 00:00 0 [vdso]") == null);
    try std.testing.expect(codeLine("7f00-8f00 r-xp 00000000 00:06 5 /dev/dri/renderD128") == null);
    const gone = "7f00-8f00 r--p 00000000 00:01 7 /memfd:x.ttf (deleted)";
    try std.testing.expect(codeLine(gone) == null);
}

pub fn rssKib() u64 {
    var buffer: [128]u8 = undefined;
    const rc = linux.open("/proc/self/statm", .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return 0;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const n = linux.read(fd, &buffer, buffer.len);
    if (linux.errno(n) != .SUCCESS) return 0;
    var words = std.mem.tokenizeScalar(u8, buffer[0..n], ' ');
    _ = words.next();
    const pages = std.fmt.parseInt(u64, words.next() orelse "0", 10) catch 0;
    return pages * (std.heap.pageSize() / 1024);
}

pub fn pssKib() u64 {
    var buffer: [1024]u8 = undefined;
    const rc = linux.open("/proc/self/smaps_rollup", .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return rssKib();
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const n = linux.read(fd, &buffer, buffer.len);
    if (linux.errno(n) != .SUCCESS or n == 0) return rssKib();
    var lines = std.mem.splitScalar(u8, buffer[0..n], '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "Pss:")) return kib(line);
    return rssKib();
}

test "file page trim keeps changed (copy-on-write) pages" {
    // The crash on quit after a long soak: a trim dropped a relocated page of
    // a library (.fini_array), and exit() called an unrelocated address.
    const page = std.heap.pageSize();
    const fd_rc = linux.memfd_create("calico-trim-test", linux.MFD.CLOEXEC);
    if (linux.errno(fd_rc) != .SUCCESS) return error.SkipZigTest;
    const fd: i32 = @intCast(fd_rc);
    defer _ = linux.close(fd);
    const map_rc = linux.open("/proc/self/pagemap", .{ .CLOEXEC = true }, 0);
    if (linux.errno(map_rc) != .SUCCESS) return error.SkipZigTest;
    const pagemap: i32 = @intCast(map_rc);
    defer _ = linux.close(pagemap);
    var fill: [4096]u8 = @splat('f');
    var off: usize = 0;
    while (off < 2 * page) : (off += fill.len) {
        const n = linux.pwrite(fd, &fill, fill.len, @intCast(off));
        try std.testing.expect(linux.errno(n) == .SUCCESS and n == fill.len);
    }
    const size = 2 * page;
    const rw: linux.PROT = .{ .READ = true, .WRITE = true };
    const addr = linux.mmap(null, size, rw, .{ .TYPE = .PRIVATE }, fd, 0);
    if (linux.errno(addr) != .SUCCESS) return error.SkipZigTest;
    defer _ = linux.munmap(@ptrFromInt(addr), size);
    const bytes: [*]volatile u8 = @ptrFromInt(addr);
    bytes[0] = 'r'; // copy-on-write: page 0 is now anonymous
    try std.testing.expectEqual(@as(u8, 'f'), bytes[page]); // page 1 stays a clean file page
    trimFilePages(pagemap, addr, addr + size);
    try std.testing.expectEqual(@as(u8, 'r'), bytes[0]);
    try std.testing.expectEqual(@as(u8, 'f'), bytes[page]);
}

test "trim keeps a swapped copy-on-write page of a read-only file mapping" {
    // RELRO data (for example .fini_array) is r--p after relocation. When its
    // page is in swap, smaps shows "Anonymous: 0" and "Swap: 4 kB". A plain
    // MADV_DONTNEED then loads the unrelocated file page again.
    const page = std.heap.pageSize();
    var name_buf: [64]u8 = @splat(0);
    const pid = linux.getpid();
    const path = "/tmp/calico-trim-test-{d}";
    const text = std.fmt.bufPrint(name_buf[0..63], path, .{pid}) catch unreachable;
    const name: [*:0]const u8 = @ptrCast(text.ptr);
    const flags: linux.O = .{ .ACCMODE = .RDWR, .CREAT = true, .TRUNC = true, .CLOEXEC = true };
    const fd_rc = linux.open(name, flags, 0o600);
    if (linux.errno(fd_rc) != .SUCCESS) return error.SkipZigTest;
    const fd: i32 = @intCast(fd_rc);
    defer _ = linux.close(fd);
    defer _ = linux.unlink(name);
    var fill: [4096]u8 = @splat('f');
    var off: usize = 0;
    while (off < 2 * page) : (off += fill.len) {
        const n = linux.pwrite(fd, &fill, fill.len, @intCast(off));
        try std.testing.expect(linux.errno(n) == .SUCCESS and n == fill.len);
    }
    // Page 0: changed and then in swap. Page 1: a clean file page (so Rss > 0).
    const size = 2 * page;
    const rw: linux.PROT = .{ .READ = true, .WRITE = true };
    const addr = linux.mmap(null, size, rw, .{ .TYPE = .PRIVATE }, fd, 0);
    if (linux.errno(addr) != .SUCCESS) return error.SkipZigTest;
    defer _ = linux.munmap(@ptrFromInt(addr), size);
    const bytes: [*]volatile u8 = @ptrFromInt(addr);
    bytes[0] = 'r';
    try std.testing.expectEqual(@as(u8, 'f'), bytes[page]);
    _ = linux.mprotect(@ptrFromInt(addr), size, .{ .READ = true });
    _ = linux.madvise(@ptrFromInt(addr), page, linux.MADV.PAGEOUT);
    _ = trim();
    try std.testing.expectEqual(@as(u8, 'r'), bytes[0]);
}

test "smaps scan skips mappings with swapped pages" {
    const text =
        \\00600000-00602000 r--p 00100000 00:1f 123 /nix/store/x/lib/libfontconfig.so.1
        \\Rss:                   4 kB
        \\Anonymous:             0 kB
        \\Swap:                  4 kB
        \\SwapPss:               4 kB
        \\VmFlags: rd mr mw me ac
        \\00700000-00702000 r--p 00100000 00:1f 124 /nix/store/x/lib/libz.so.1
        \\Rss:                   8 kB
        \\Anonymous:             0 kB
        \\Swap:                  0 kB
        \\SwapPss:               0 kB
        \\VmFlags: rd mr mw me ac
        \\
    ;
    var found: std.ArrayList(Mapping) = .empty;
    defer found.deinit(std.testing.allocator);
    const Ctx = struct {
        list: *std.ArrayList(Mapping),
        fn add(ctx: @This(), m: Mapping) void {
            ctx.list.append(std.testing.allocator, m) catch unreachable;
        }
    };
    scan(text, Ctx{ .list = &found }, Ctx.add);
    try std.testing.expectEqual(@as(usize, 1), found.items.len);
    try std.testing.expectEqual(@as(usize, 0x700000), found.items[0].start);
}

test "smaps scan keeps only clean read-only file mappings" {
    const text =
        \\00400000-00500000 r-xp 00000000 00:1f 123 /nix/store/x/bin/calico-shell
        \\Rss:                 512 kB
        \\Anonymous:             0 kB
        \\VmFlags: rd ex mr mw me
        \\00600000-00601000 r--p 00100000 00:1f 123 /nix/store/x/lib/libfoo.so
        \\Rss:                   4 kB
        \\Anonymous:             4 kB
        \\VmFlags: rd mr mw me ac
        \\00700000-00710000 rw-p 00000000 00:00 0 [heap]
        \\Rss:                  64 kB
        \\Anonymous:            64 kB
        \\VmFlags: rd wr mr mw me ac
        \\00800000-00900000 r--s 00000000 00:1f 9 /nix/store/f/share/fonts/Inter.ttf
        \\Rss:                 128 kB
        \\Anonymous:             0 kB
        \\VmFlags: rd sh mr mw me ms
        \\00a00000-00b00000 rw-s 00000000 00:06 5 /dev/dri/renderD128
        \\Rss:                  16 kB
        \\Anonymous:             0 kB
        \\VmFlags: rd wr sh mr mw me ms
        \\00c00000-00d00000 r--p 00000000 00:01 7 /memfd:x (deleted)
        \\Rss:                  16 kB
        \\Anonymous:             0 kB
        \\VmFlags: rd mr mw me
        \\
    ;
    var found: std.ArrayList(Mapping) = .empty;
    defer found.deinit(std.testing.allocator);
    const Ctx = struct {
        list: *std.ArrayList(Mapping),
        fn add(ctx: @This(), m: Mapping) void {
            ctx.list.append(std.testing.allocator, m) catch unreachable;
        }
    };
    scan(text, Ctx{ .list = &found }, Ctx.add);
    try std.testing.expectEqual(@as(usize, 2), found.items.len);
    try std.testing.expectEqual(@as(usize, 0x400000), found.items[0].start);
    try std.testing.expectEqual(@as(u64, 128), found.items[1].rss_kib);
}

test "stream scanner handles small chunks and skips overlong deleted headers" {
    const pad: [520]u8 = @splat('a');
    const text =
        "00400000-00500000 r-xp 00000000 00:1f 123 /nix/store/x/bin/calico-shell\n" ++
        "Rss:                 512 kB\n" ++
        "Anonymous:             0 kB\n" ++
        "VmFlags: rd ex mr mw me\n" ++
        "00500000-00600000 r--p 00000000 00:1f 124 /nix/store/" ++ pad ++ " (deleted)\n" ++
        "Rss:                 256 kB\n" ++
        "Anonymous:             0 kB\n" ++
        "VmFlags: rd mr mw me\n" ++
        "00800000-00900000 r--s 00000000 00:1f 9 /nix/store/f/share/fonts/Inter.ttf\n" ++
        "Rss:                 128 kB\n" ++
        "Anonymous:             0 kB\n" ++
        "VmFlags: rd sh mr mw me ms\n";
    var found: std.ArrayList(Mapping) = .empty;
    defer found.deinit(std.testing.allocator);
    const Ctx = struct {
        list: *std.ArrayList(Mapping),
        fn add(ctx: @This(), m: Mapping) void {
            ctx.list.append(std.testing.allocator, m) catch unreachable;
        }
    };
    var stream: StreamScanner = .{};
    var pos: usize = 0;
    while (pos < text.len) {
        const end = @min(pos + 7, text.len);
        stream.feedChunk(text[pos..end], Ctx{ .list = &found }, Ctx.add);
        pos = end;
    }
    stream.finish(Ctx{ .list = &found }, Ctx.add);
    try std.testing.expectEqual(@as(usize, 2), found.items.len);
    try std.testing.expectEqual(@as(usize, 0x400000), found.items[0].start);
    try std.testing.expectEqual(@as(usize, 0x800000), found.items[1].start);
}

fn countAnonVmas() usize {
    const rc = linux.open("/proc/self/maps", .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return 0;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var count: usize = 0;
    var line_buf: [512]u8 = undefined;
    var line_len: usize = 0;
    var chunk: [4096]u8 = undefined;
    while (true) {
        const n = linux.read(fd, &chunk, chunk.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        for (chunk[0..n]) |byte| {
            if (byte == '\n') {
                const line = line_buf[0..line_len];
                line_len = 0;
                var words = std.mem.tokenizeScalar(u8, line, ' ');
                _ = words.next() orelse continue;
                _ = words.next() orelse continue;
                _ = words.next() orelse continue;
                _ = words.next() orelse continue;
                _ = words.next() orelse continue;
                if (words.rest().len == 0) count += 1;
            } else if (line_len < line_buf.len) {
                line_buf[line_len] = byte;
                line_len += 1;
            }
        }
    }
    return count;
}

test "repeated trim does not leak anonymous VMAs" {
    _ = trim();
    const before = countAnonVmas();
    for (0..15) |_| _ = trim();
    const after = countAnonVmas();
    try std.testing.expect(after <= before);
    try std.testing.expect(pssKib() > 0);
}
