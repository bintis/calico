// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Search data of the launcher (surfaces/launcher.zig): the rank of an
//! application for a query (services/apps.zig score, plus the program
//! name and the initials of the name: "zd" finds 终端, "vsc" finds Visual
//! Studio Code), the pinyin initials of Chinese names (GB2312 level-1
//! characters through glibc iconv), the category label of a desktop entry,
//! and the launch counts ($XDG_STATE_HOME/calico-shell/launcher.tsv: one
//! "desktop-id<TAB>count" line per application).
const std = @import("std");
const c = @import("c");
const apps = @import("apps.zig");
const appicons = @import("appicons.zig");
const files = @import("../core/files.zig");
const config = @import("../core/config.zig");

pub const state_file = "launcher.tsv";

// --- rank -----------------------------------------------------------------------

fn lower(ch: u8) u8 {
    return std.ascii.toLower(ch);
}

fn startsWithIgnoreCase(hay: []const u8, needle: []const u8) bool {
    return needle.len <= hay.len and std.ascii.eqlIgnoreCase(hay[0..needle.len], needle);
}

const containsIgnoreCase = appicons.containsIgnoreCase;

/// The program of an Exec line: the first word that is not "env" or a
/// VAR=value assignment, without its directory ("/usr/bin/foo %U" -> "foo").
pub fn execName(exec: []const u8) []const u8 {
    var words = std.mem.tokenizeAny(u8, exec, " \t");
    while (words.next()) |raw| {
        const w = std.mem.trim(u8, raw, "\"'");
        if (std.mem.eql(u8, w, "env") or std.mem.endsWith(u8, w, "/env")) continue;
        if (std.mem.indexOfScalar(u8, w, '=') != null and w[0] != '/') continue;
        if (w.len > 0 and w[0] == '-') continue;
        return std.fs.path.basename(w);
    }
    return "";
}

fn letters(q: []const u8) bool {
    if (q.len == 0) return false;
    for (q) |ch| if (!std.ascii.isAlphabetic(ch)) return false;
    return true;
}

/// Search rank of an application (0: no match; higher is better). An
/// empty query matches every application.
pub fn rank(app: apps.App, inits: []const u8, q: []const u8) i32 {
    var best = apps.score(app, q);
    if (q.len == 0) return best;
    const exe = execName(app.exec);
    if (startsWithIgnoreCase(exe, q)) {
        best = @max(best, 40);
    } else if (containsIgnoreCase(exe, q)) best = @max(best, 28);
    if (inits.len > 0 and letters(q)) {
        if (startsWithIgnoreCase(inits, q)) {
            best = @max(best, @as(i32, if (q.len >= 2) 60 else 20));
        } else if (q.len >= 2 and containsIgnoreCase(inits, q)) best = @max(best, 35);
    }
    return best;
}

// --- pinyin initials ------------------------------------------------------------

/// GB2312 level-1 characters are ordered by pinyin: the first code of each
/// initial (a b c d e f g h j k l m n o p q r s t w x y z) and the end.
const gb_starts = [_]u16{ 0xB0A1, 0xB0C5, 0xB2C1, 0xB4EE, 0xB6EA, 0xB7A2, 0xB8C1, 0xB9FE, 0xBBF7, 0xBFA6, 0xC0AC, 0xC2E8, 0xC4C3, 0xC5B6, 0xC5BE, 0xC6DA, 0xC8BB, 0xC8F6, 0xCBFA, 0xCDDA, 0xCEF4, 0xD1B9, 0xD4D1, 0xD7FA };
const gb_letters = "abcdefghjklmnopqrstwxyz";

/// The pinyin initial of a GB2312 code (null: not a level-1 character).
pub fn initialOfGb(code: u16) ?u8 {
    if (code < gb_starts[0] or code >= gb_starts[gb_starts.len - 1]) return null;
    var i: usize = gb_letters.len;
    while (i > 0) {
        i -= 1;
        if (code >= gb_starts[i]) return gb_letters[i];
    }
    return null;
}

pub const Pinyin = struct {
    cd: c.iconv_t,

    pub fn open() ?Pinyin {
        const cd = c.iconv_open("GB2312", "UTF-8");
        if (@intFromPtr(cd) == std.math.maxInt(usize) or cd == null) return null;
        return .{ .cd = cd };
    }

    pub fn close(p: *Pinyin) void {
        _ = c.iconv_close(p.cd);
    }

    /// The initial of one UTF-8 character (null: no pinyin).
    pub fn initial(p: *Pinyin, char: []const u8) ?u8 {
        var in_buf: [4]u8 = undefined;
        @memcpy(in_buf[0..char.len], char);
        var out_buf: [4]u8 = undefined;
        var in_ptr: [*c]u8 = &in_buf;
        var in_left: usize = char.len;
        var out_ptr: [*c]u8 = &out_buf;
        var out_left: usize = out_buf.len;
        _ = c.iconv(p.cd, null, null, null, null);
        const rc = c.iconv(p.cd, &in_ptr, &in_left, &out_ptr, &out_left);
        if (rc == std.math.maxInt(usize) or out_buf.len - out_left != 2) return null;
        return initialOfGb(@as(u16, out_buf[0]) << 8 | out_buf[1]);
    }
};

/// The initials of a name: the first letter of every word (also at a
/// lower-to-upper case change: "LibreOffice" -> "lo") and the pinyin
/// initial of every Chinese character ("终端" -> "zd").
pub fn initials(pinyin: ?*Pinyin, name: []const u8, out: []u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    var prev: u8 = ' ';
    while (i < name.len and n < out.len) {
        const ch = name[i];
        const len = std.unicode.utf8ByteSequenceLength(ch) catch 1;
        if (len == 1) {
            if (std.ascii.isAlphanumeric(ch)) {
                const start = !std.ascii.isAlphanumeric(prev) or (std.ascii.isLower(prev) and std.ascii.isUpper(ch));
                if (start) {
                    out[n] = lower(ch);
                    n += 1;
                }
            }
            prev = ch;
            i += 1;
            continue;
        }
        if (i + len > name.len) break;
        if (pinyin) |p| if (p.initial(name[i .. i + len])) |letter| {
            out[n] = letter;
            n += 1;
        };
        prev = ' ';
        i += len;
    }
    return out[0..n];
}

// --- categories -------------------------------------------------------------------

/// The category id (config.categoryId) of the first main category of a Categories value.
/// config.categoryLabel gives the label in the UI language.
pub fn category(categories: []const u8) []const u8 {
    const table = [_]struct { key: []const u8, cat: config.Category }{
        .{ .key = "InstantMessaging", .cat = .social },
        .{ .key = "Chat", .cat = .social },
        .{ .key = "AudioVideo", .cat = .media },
        .{ .key = "Audio", .cat = .audio },
        .{ .key = "Video", .cat = .video },
        .{ .key = "Development", .cat = .dev },
        .{ .key = "Education", .cat = .education },
        .{ .key = "Game", .cat = .game },
        .{ .key = "Graphics", .cat = .graphics },
        .{ .key = "Network", .cat = .network },
        .{ .key = "Office", .cat = .office },
        .{ .key = "Science", .cat = .science },
        .{ .key = "Settings", .cat = .settings },
        .{ .key = "System", .cat = .system },
        .{ .key = "Utility", .cat = .tool },
    };
    var parts = std.mem.tokenizeScalar(u8, categories, ';');
    while (parts.next()) |part| for (table) |t| if (std.mem.eql(
        u8,
        part,
        t.key,
    )) return config.categoryId(t.cat);
    return "";
}

// --- launch counts ----------------------------------------------------------------

pub const Usage = struct {
    gpa: std.mem.Allocator,
    counts: std.StringHashMapUnmanaged(u32) = .empty,
    loaded: bool = false,
    /// The state file ("": no file, as in tests).
    path: [512]u8 = undefined,
    path_len: usize = 0,

    pub fn deinit(u: *Usage) void {
        var it = u.counts.keyIterator();
        while (it.next()) |k| u.gpa.free(k.*);
        u.counts.deinit(u.gpa);
    }

    /// Read the state file once.
    pub fn load(u: *Usage) void {
        if (u.loaded) return;
        u.loaded = true;
        var tmp: std.heap.ArenaAllocator = .init(u.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const base = files.baseDir(a, "XDG_STATE_HOME", ".local/state") orelse return;
        const p = std.fmt.bufPrint(
            &u.path,
            "{s}/calico-shell/{s}",
            .{ base, state_file },
        ) catch return;
        u.path_len = p.len;
        const z = a.dupeSentinel(u8, p, 0) catch return;
        const text = files.read(a, z, 1 << 20) orelse return;
        u.parse(text);
    }

    pub fn parse(u: *Usage, text: []const u8) void {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \r");
            if (line.len == 0 or line[0] == '#') continue;
            const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
            const id = line[0..tab];
            const n = std.fmt.parseInt(u32, std.mem.trim(u8, line[tab + 1 ..], " \t"), 10) catch continue;
            if (id.len == 0 or n == 0) continue;
            u.set(id, n);
        }
    }

    fn set(u: *Usage, id: []const u8, n: u32) void {
        if (u.counts.getPtr(id)) |v| {
            v.* = n;
            return;
        }
        const key = u.gpa.dupe(u8, id) catch return;
        u.counts.put(u.gpa, key, n) catch u.gpa.free(key);
    }

    pub fn count(u: *const Usage, id: []const u8) u32 {
        return u.counts.get(id) orelse 0;
    }

    /// One more launch of id; the file is written at once.
    pub fn bump(u: *Usage, id: []const u8) void {
        u.set(id, u.count(id) +| 1);
        u.save();
    }

    pub fn clear(u: *Usage) void {
        var it = u.counts.keyIterator();
        while (it.next()) |k| u.gpa.free(k.*);
        u.counts.clearRetainingCapacity();
        u.save();
    }

    /// The file text: most launched first, then by id.
    pub fn serialize(u: *const Usage, a: std.mem.Allocator) ![]u8 {
        const Pair = struct { id: []const u8, n: u32 };
        var list: std.ArrayList(Pair) = .empty;
        var it = u.counts.iterator();
        while (it.next()) |e| try list.append(a, .{ .id = e.key_ptr.*, .n = e.value_ptr.* });
        std.mem.sort(Pair, list.items, {}, struct {
            fn less(_: void, x: Pair, y: Pair) bool {
                if (x.n != y.n) return x.n > y.n;
                return std.mem.lessThan(u8, x.id, y.id);
            }
        }.less);
        var out: std.ArrayList(u8) = .empty;
        try out.print(a, "# calico-shell launcher: launch counts (desktop id, count)\n", .{});
        for (list.items) |p| try out.print(a, "{s}\t{d}\n", .{ p.id, p.n });
        return out.toOwnedSlice(a);
    }

    fn save(u: *Usage) void {
        if (u.path_len == 0) return;
        var tmp: std.heap.ArenaAllocator = .init(u.gpa);
        defer tmp.deinit();
        const text = u.serialize(tmp.allocator()) catch return;
        const p = u.path[0..u.path_len];
        if (std.fs.path.dirname(p)) |dir| _ = files.makePath(dir);
        _ = files.writeAtomic(p, text);
    }
};

/// The most launched applications (indices into list), at most out.len,
/// most launched first; ties keep the list order.
pub fn frequent(u: *const Usage, list: []const apps.App, out: []u16) []u16 {
    var n: usize = 0;
    var counts: [32]u32 = undefined;
    const cap = @min(out.len, counts.len);
    for (list, 0..) |app, i| {
        const k = u.count(app.id);
        if (k == 0) continue;
        var at = n;
        while (at > 0 and counts[at - 1] < k) : (at -= 1) {}
        if (at >= cap) continue;
        var j = @min(n, cap - 1);
        while (j > at) : (j -= 1) {
            out[j] = out[j - 1];
            counts[j] = counts[j - 1];
        }
        out[at] = @intCast(i);
        counts[at] = k;
        n = @min(n + 1, cap);
    }
    return out[0..n];
}

// --- tests ------------------------------------------------------------------------

test "program names of Exec lines" {
    try std.testing.expectEqualStrings("foo", execName("/usr/bin/foo %U"));
    try std.testing.expectEqualStrings("bar", execName("env GDK_BACKEND=x11 bar --new-window"));
    try std.testing.expectEqualStrings("cosmic-term", execName("\"cosmic-term\""));
    try std.testing.expectEqualStrings("", execName(""));
}

test "rank: name, program and initials" {
    const term: apps.App = .{ .id = "com.system76.CosmicTerm.desktop", .name = "终端", .exec = "cosmic-term", .keywords = "shell;" };
    const code: apps.App = .{ .id = "code.desktop", .name = "Visual Studio Code", .exec = "/run/bin/code %F" };
    try std.testing.expect(rank(term, "zd", "zd") >= 60);
    try std.testing.expect(rank(term, "zd", "cosmic") >= 30);
    try std.testing.expect(rank(term, "zd", "term") > 0);
    try std.testing.expect(rank(term, "zd", "shell") > 0);
    try std.testing.expectEqual(@as(i32, 0), rank(term, "zd", "zx"));
    try std.testing.expectEqual(@as(i32, 100), rank(code, "vsc", "vis"));
    try std.testing.expect(rank(code, "vsc", "vsc") >= 60);
    try std.testing.expect(rank(code, "vsc", "code") >= 40);
    try std.testing.expectEqual(@as(i32, 1), rank(code, "vsc", ""));
}

test "initials" {
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("vsc", initials(null, "Visual Studio Code", &b));
    try std.testing.expectEqualStrings("lo", initials(null, "LibreOffice", &b));
    try std.testing.expectEqualStrings("gc", initials(null, "gnome-calculator", &b));
    try std.testing.expectEqual(@as(?u8, 'a'), initialOfGb(0xB0A1));
    try std.testing.expectEqual(@as(?u8, 'z'), initialOfGb(0xD7F9));
    try std.testing.expectEqual(@as(?u8, null), initialOfGb(0xD7FA));
    try std.testing.expectEqual(@as(?u8, null), initialOfGb(0xA1A1));
    var p = Pinyin.open() orelse return error.SkipZigTest;
    defer p.close();
    try std.testing.expectEqualStrings("zd", initials(&p, "终端", &b));
    try std.testing.expectEqualStrings("xtsz", initials(&p, "系统设置", &b));
    try std.testing.expectEqualStrings("wjgl", initials(&p, "文件管理", &b));
    try std.testing.expectEqualStrings("qyl", initials(&p, "QQ音乐", &b));
}

test "category labels" {
    try std.testing.expectEqualStrings("工具", category("GTK;Utility;TerminalEmulator;"));
    try std.testing.expectEqualStrings("开发", category("Development;IDE;"));
    try std.testing.expectEqualStrings("", category("X-Custom;"));
}

test "launch counts round trip and the frequent row" {
    var u: Usage = .{ .gpa = std.testing.allocator };
    defer u.deinit();
    u.parse("# comment\na.desktop\t3\nb.desktop\t7\nbad line\nc.desktop\tx\nd.desktop\t0\n");
    try std.testing.expectEqual(@as(u32, 3), u.count("a.desktop"));
    try std.testing.expectEqual(@as(u32, 7), u.count("b.desktop"));
    try std.testing.expectEqual(@as(u32, 0), u.count("c.desktop"));
    u.bump("a.desktop");
    u.bump("e.desktop");
    try std.testing.expectEqual(@as(u32, 4), u.count("a.desktop"));
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = try u.serialize(arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, text, "b.desktop\t7\na.desktop\t4\ne.desktop\t1\n") != null);
    var v: Usage = .{ .gpa = std.testing.allocator };
    defer v.deinit();
    v.parse(text);
    try std.testing.expectEqual(@as(u32, 4), v.count("a.desktop"));
    const list = [_]apps.App{
        .{ .id = "a.desktop", .name = "A" },
        .{ .id = "b.desktop", .name = "B" },
        .{ .id = "x.desktop", .name = "X" },
        .{ .id = "e.desktop", .name = "E" },
    };
    var out: [2]u16 = undefined;
    try std.testing.expectEqualSlices(u16, &.{ 1, 0 }, frequent(&u, &list, &out));
    var wide: [8]u16 = undefined;
    try std.testing.expectEqualSlices(u16, &.{ 1, 0, 3 }, frequent(&u, &list, &wide));
}
