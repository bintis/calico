// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The progress items of long tasks ("calicoctl island push/done").
//! The store has a fixed size. It does not allocate memory.
//! The main capsule of the Dock shows one item (surfaces/dock_capsule.zig).
//! A finished item stays for hold_ms, then it fades out and goes away.
const std = @import("std");
const timer_mod = @import("../core/timer.zig");
const loop_mod = @import("../core/loop.zig");
const extra = @import("../core/config_extra.zig");
const FixedText = extra.FixedText;
const Shell = @import("../shell.zig").Shell;
const dock_capsule = @import("../surfaces/dock_capsule.zig");
const dock_peek = @import("../surfaces/dock_peek.zig");

pub const max_items = 8;
/// The time that a finished item shows its full ring.
pub const hold_ms: u64 = 1500;
/// The time of the fade before the store removes a finished item.
pub const fade_ms: u64 = 250;

pub const State = enum { running, ok, failed };

pub const Item = struct {
    id: FixedText(32) = .{},
    label: FixedText(64) = .{},
    /// The name of an icon of ui/icons.zig or of the icon theme. Empty: no icon name.
    icon: FixedText(48) = .{},
    /// The progress (0..1). Null: the task did not give a progress.
    progress: ?f32 = null,
    state: State = .running,
    /// The order of the last push or done. The largest number wins.
    seq: u64 = 0,
    /// The monotonic time (ms) of the last push or done.
    time_ms: u64 = 0,
    /// The fade started (finished items only).
    fading: bool = false,

    /// The progress in percent (0..100). A finished item is at 100.
    pub fn percent(it: *const Item) ?u8 {
        if (it.state != .running) return 100;
        const p = it.progress orelse return null;
        return @intFromFloat(@round(std.math.clamp(p, 0, 1) * 100));
    }
};

/// The words of one "island" command after the command name.
pub const Args = struct {
    id: []const u8 = "",
    label: []const u8 = "",
    icon: []const u8 = "",
    progress: ?f32 = null,
    status: i32 = 0,
};

/// The text of an argument error. The server writes it after "error: ".
pub const ArgError = struct { text: []const u8 = "" };

/// Reads "--id ID --label TEXT --progress P --icon NAME --status N".
/// A value continues to the next word that starts with "--", so a label can have spaces.
/// Null: the arguments are not valid. err.text tells why.
pub fn parseArgs(text: []const u8, err: *ArgError) ?Args {
    var out: Args = .{};
    var rest = std.mem.trim(u8, text, " ");
    while (rest.len > 0) {
        var it = std.mem.tokenizeScalar(u8, rest, ' ');
        const opt = it.next().?;
        const after = std.mem.trimStart(u8, rest[opt.len..], " ");
        const end = std.mem.indexOf(u8, after, " --") orelse after.len;
        const value = std.mem.trim(u8, after[0..end], " ");
        rest = std.mem.trimStart(u8, after[end..], " ");
        if (value.len == 0) {
            err.text = "invalid island option: a value is missing";
            return null;
        }
        if (std.mem.eql(u8, opt, "--id")) {
            out.id = value;
        } else if (std.mem.eql(u8, opt, "--label")) {
            out.label = value;
        } else if (std.mem.eql(u8, opt, "--icon")) {
            out.icon = value;
        } else if (std.mem.eql(u8, opt, "--progress")) {
            const p = std.fmt.parseFloat(f32, value) catch null;
            if (p == null or !(p.? >= 0 and p.? <= 1)) {
                err.text = "invalid progress: use a number from 0 to 1";
                return null;
            }
            out.progress = p;
        } else if (std.mem.eql(u8, opt, "--status")) {
            out.status = std.fmt.parseInt(i32, value, 10) catch {
                err.text = "invalid status: use an exit code (0 is success)";
                return null;
            };
        } else {
            err.text = "invalid island option: use --id, --label, --progress, --icon or --status";
            return null;
        }
    }
    if (std.mem.indexOfScalar(u8, out.id, ' ') != null) {
        err.text = "invalid id: an id has no spaces";
        return null;
    }
    return out;
}

pub const Store = struct {
    items: [max_items]Item = @splat(.{}),
    n: usize = 0,
    seq: u64 = 0,

    pub fn slice(st: *const Store) []const Item {
        return st.items[0..st.n];
    }

    pub fn find(st: *Store, id: []const u8) ?*Item {
        for (st.items[0..st.n]) |*it| if (it.id.eqlStr(id)) return it;
        return null;
    }

    /// Adds or updates the item with the id of a. A full store replaces its
    /// oldest finished item, else its oldest item.
    pub fn push(st: *Store, a: Args, now_ms: u64) *Item {
        const it = st.find(extra.utf8Cut(a.id, 32)) orelse st.slot();
        if (it.id.len == 0) it.id.set(a.id);
        if (a.label.len > 0 or it.label.len == 0)
            it.label.set(if (a.label.len > 0) a.label else a.id);
        if (a.icon.len > 0) it.icon.set(a.icon);
        if (a.progress != null or it.state != .running) it.progress = a.progress;
        it.state = .running;
        it.fading = false;
        st.touch(it, now_ms);
        return it;
    }

    /// Marks the item as finished. Status 0 is success. Null: no item has the id.
    pub fn done(st: *Store, id: []const u8, status: i32, now_ms: u64) ?*Item {
        const it = st.find(id) orelse return null;
        it.state = if (status == 0) .ok else .failed;
        it.fading = false;
        st.touch(it, now_ms);
        return it;
    }

    /// Removes the item. False: no item has the id.
    pub fn remove(st: *Store, id: []const u8) bool {
        const it = st.find(id) orelse return false;
        const i = (@intFromPtr(it) - @intFromPtr(&st.items[0])) / @sizeOf(Item);
        st.items[i] = st.items[st.n - 1];
        st.n -= 1;
        return true;
    }

    pub fn clear(st: *Store) void {
        st.n = 0;
    }

    /// The item that the Dock shows: the item of the last push or done.
    pub fn shown(st: *const Store) ?*const Item {
        var best: ?*const Item = null;
        for (st.items[0..st.n]) |*it| {
            if (best == null or it.seq > best.?.seq) best = it;
        }
        return best;
    }

    /// Starts the fade of the finished items after hold_ms, and removes them
    /// after hold_ms + fade_ms. Returns the time to the next step (ms), or null.
    pub fn expire(st: *Store, now_ms: u64) ?u64 {
        var next: ?u64 = null;
        var i: usize = 0;
        while (i < st.n) {
            const it = &st.items[i];
            if (it.state == .running) {
                i += 1;
                continue;
            }
            const age = now_ms -| it.time_ms;
            if (age >= hold_ms + fade_ms) {
                st.items[i] = st.items[st.n - 1];
                st.n -= 1;
                continue;
            }
            if (age >= hold_ms) it.fading = true;
            const step = if (age < hold_ms) hold_ms - age else hold_ms + fade_ms - age;
            next = if (next) |n| @min(n, step) else step;
            i += 1;
        }
        return next;
    }

    fn slot(st: *Store) *Item {
        if (st.n < max_items) {
            st.items[st.n] = .{};
            st.n += 1;
            return &st.items[st.n - 1];
        }
        var old: *Item = &st.items[0];
        for (&st.items) |*it| {
            const better = (it.state != .running and old.state == .running) or
                ((it.state == .running) == (old.state == .running) and it.seq < old.seq);
            if (better) old = it;
        }
        old.* = .{};
        return old;
    }

    fn touch(st: *Store, it: *Item, now_ms: u64) void {
        st.seq += 1;
        it.seq = st.seq;
        it.time_ms = now_ms;
    }
};

/// The store of the shell with its timer for the end of finished items.
pub const Islands = struct {
    shell: *Shell = undefined,
    store: Store = .{},
    timer: timer_mod.Timer = .{},

    /// The islands must not move after init (the timer points into them).
    pub fn init(s: *Islands, shell: *Shell) !void {
        s.* = .{ .shell = shell };
        try s.timer.init(&shell.loop, s, onTimer);
    }

    pub fn deinit(s: *Islands) void {
        s.timer.deinit(&s.shell.loop);
    }

    /// Serves "island SUB ARGS" of the control socket.
    pub fn command(s: *Islands, sub: []const u8, arg: []const u8, w: *std.Io.Writer) void {
        const eql = std.mem.eql;
        if (eql(u8, sub, "list") or eql(u8, sub, "state")) return s.list(w);
        var err: ArgError = .{};
        const a = parseArgs(arg, &err) orelse {
            w.print("error: {s}\n", .{err.text}) catch {};
            return;
        };
        const now = nowMs();
        if (eql(u8, sub, "clear")) {
            if (a.id.len == 0) s.store.clear() else if (!s.store.remove(a.id)) {
                return w.print("error: no island item \"{s}\"\n", .{a.id}) catch {};
            }
        } else if (a.id.len == 0) {
            return w.writeAll("error: invalid island command: --id ID is necessary\n") catch {};
        } else if (eql(u8, sub, "push")) {
            _ = s.store.push(a, now);
            dock_peek.peekAll(s.shell);
        } else if (eql(u8, sub, "done")) {
            _ = s.store.done(a.id, a.status, now) orelse
                return w.print("error: no island item \"{s}\"\n", .{a.id}) catch {};
            dock_peek.peekAll(s.shell);
        } else {
            return w.writeAll("error: unknown island command\n") catch {};
        }
        s.schedule(now);
        s.shell.invalidateDocks();
        w.writeAll("ok\n") catch {};
    }

    fn list(s: *Islands, w: *std.Io.Writer) void {
        const now = nowMs();
        w.print("count={d}\n", .{s.store.n}) catch {};
        for (s.store.slice()) |*it| {
            const state = @tagName(it.state);
            w.print("item id={s} state={s} progress=", .{ it.id.slice(), state }) catch {};
            if (it.progress) |p| w.print("{d:.2}", .{p}) catch {} else w.writeAll("null") catch {};
            w.print(" age_ms={d} icon={s} label={s}\n", .{
                now -| it.time_ms, it.icon.slice(), it.label.slice(),
            }) catch {};
        }
    }

    fn schedule(s: *Islands, now_ms: u64) void {
        const next = s.store.expire(now_ms) orelse return s.timer.cancel();
        s.timer.after(@max(next, 1));
    }

    fn onTimer(context: *anyopaque) void {
        const s: *Islands = @ptrCast(@alignCast(context));
        const before = if (s.store.shown()) |it| it.fading else false;
        const n = s.store.n;
        s.schedule(nowMs());
        const fades = if (s.store.shown()) |it| it.fading and !before else false;
        if (fades) dock_capsule.fadeIsland(s.shell);
        if (n != s.store.n) s.shell.invalidateDocks();
    }
};

fn nowMs() u64 {
    return loop_mod.nowNs() / std.time.ns_per_ms;
}

test "island arguments" {
    var err: ArgError = .{};
    const a = parseArgs("--id build --label my rebuild --progress 0.3 --icon terminal", &err).?;
    try std.testing.expectEqualStrings("build", a.id);
    try std.testing.expectEqualStrings("my rebuild", a.label);
    try std.testing.expectEqualStrings("terminal", a.icon);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), a.progress.?, 0.0001);
    const d = parseArgs("--id build --status 2", &err).?;
    try std.testing.expectEqual(@as(i32, 2), d.status);
    try std.testing.expectEqual(@as(?f32, null), d.progress);
    try std.testing.expectEqualStrings("", parseArgs("", &err).?.id);
    try std.testing.expect(parseArgs("--id build --progress 1.5", &err) == null);
    try std.testing.expect(std.mem.startsWith(u8, err.text, "invalid progress"));
    try std.testing.expect(parseArgs("--id build --progress", &err) == null);
    try std.testing.expect(parseArgs("--id build --status ok", &err) == null);
    try std.testing.expect(parseArgs("--name x", &err) == null);
    try std.testing.expect(parseArgs("build", &err) == null);
}

test "the last push wins and a finished item goes away" {
    var st: Store = .{};
    _ = st.push(.{ .id = "a", .label = "first", .progress = 0.5 }, 0);
    _ = st.push(.{ .id = "b" }, 10);
    try std.testing.expectEqualStrings("b", st.shown().?.id.slice());
    try std.testing.expectEqualStrings("b", st.shown().?.label.slice());
    try std.testing.expectEqual(@as(?u8, null), st.shown().?.percent());
    _ = st.push(.{ .id = "a", .progress = 0.25 }, 20);
    try std.testing.expectEqual(@as(usize, 2), st.n);
    try std.testing.expectEqualStrings("first", st.shown().?.label.slice());
    try std.testing.expectEqual(@as(?u8, 25), st.shown().?.percent());
    try std.testing.expect(st.done("nope", 0, 30) == null);
    try std.testing.expectEqual(State.failed, st.done("a", 1, 30).?.state);
    try std.testing.expectEqual(@as(?u8, 100), st.shown().?.percent());
    try std.testing.expectEqual(@as(?u64, hold_ms), st.expire(30));
    try std.testing.expectEqual(@as(?u64, fade_ms), st.expire(30 + hold_ms));
    try std.testing.expect(st.find("a").?.fading);
    try std.testing.expectEqual(@as(?u64, null), st.expire(30 + hold_ms + fade_ms));
    try std.testing.expectEqual(@as(usize, 1), st.n);
    try std.testing.expectEqualStrings("b", st.shown().?.id.slice());
    try std.testing.expect(st.remove("b"));
    try std.testing.expect(!st.remove("b"));
    try std.testing.expect(st.shown() == null);
}

test "a full store replaces a finished item first" {
    var st: Store = .{};
    var buf: [max_items][2]u8 = undefined;
    for (0..max_items) |i| {
        buf[i] = .{ 'i', @intCast('0' + i) };
        _ = st.push(.{ .id = &buf[i] }, i);
    }
    _ = st.done("i3", 0, 100);
    _ = st.push(.{ .id = "new" }, 200);
    try std.testing.expectEqual(@as(usize, max_items), st.n);
    try std.testing.expect(st.find("i3") == null);
    _ = st.push(.{ .id = "next" }, 300);
    try std.testing.expect(st.find("i0") == null);
    try std.testing.expect(st.find("i1") != null);
}
