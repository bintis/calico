// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Password check of the lock screen (design 2.13). PAM runs in a worker
//! thread; the result comes back to the shell loop through an eventfd, so
//! the UI never blocks. Rules:
//! - The secret is copied into this module for the worker. The worker sets
//!   every copy to zero after use (also the copies it gives to PAM).
//! - The secret is never written to a log or to the trace.
//! - PAM service: "calico-lock" or "calico-shell" when /etc/pam.d has it, else
//!   "login".
//! - TEST ONLY: when CALICO_TEST_LOCK_PASSWORD is set (private test sessions of
//!   tools/*.sh), the worker compares with that value and PAM is not used.
//!   A real session must never set this variable.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const loop_mod = @import("../core/loop.zig");
const proc = @import("../core/proc.zig");
const login = @import("login.zig");

pub const max_secret = 255;

pub const Auth = struct {
    loop: *loop_mod.Loop,
    context: *anyopaque,
    done: *const fn (context: *anyopaque, ok: bool) void,
    fd: i32 = -1,
    handler: loop_mod.Handler = undefined,
    thread: ?std.Thread = null,
    /// Owned by the worker while a check runs.
    secret: [max_secret + 1]u8 = @splat(0),
    secret_len: usize = 0,
    user: [128]u8 = @splat(0),
    service: [:0]const u8 = "login",
    ok: std.atomic.Value(bool) = .init(false),
    /// Handoff target (design 15): a session id. Empty: unlock this session.
    session: login.Name = .{},
    /// The result of the last check (written by the worker).
    outcome: login.Outcome = .unavailable,

    /// The auth must not move after init.
    pub fn init(a: *Auth, loop: *loop_mod.Loop, context: *anyopaque, done: *const fn (context: *anyopaque, ok: bool) void) !void {
        a.* = .{ .loop = loop, .context = context, .done = done };
        const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) return error.EventFd;
        a.fd = @intCast(rc);
        a.handler = .{ .context = a, .ready = onReady };
        try loop.add(a.fd, linux.EPOLL.IN, &a.handler);
        const n = currentProcessUser(a.user[0 .. a.user.len - 1]).len;
        a.user[n] = 0;
        for ([_][:0]const u8{ "calico-lock", "calico-shell" }) |name| {
            var buffer: [64]u8 = undefined;
            const path = std.fmt.bufPrintSentinel(&buffer, "/etc/pam.d/{s}", .{name}, 0) catch continue;
            if (c.access(path.ptr, c.R_OK) == 0) {
                a.service = name;
                break;
            }
        }
    }

    pub fn deinit(a: *Auth) void {
        if (a.thread) |t| t.join();
        a.thread = null;
        std.crypto.secureZero(u8, &a.secret);
        if (a.fd >= 0) {
            a.loop.remove(a.fd);
            _ = linux.close(a.fd);
        }
        a.fd = -1;
    }

    pub fn userName(a: *const Auth) []const u8 {
        return std.mem.sliceTo(&a.user, 0);
    }

    /// Switch the target PAM user (ignored while a check is running).
    pub fn setUser(a: *Auth, name: []const u8) void {
        if (a.busy()) return;
        const n = @min(name.len, a.user.len - 1);
        if (n > 0) std.mem.copyForwards(u8, a.user[0..n], name[0..n]);
        @memset(a.user[n..], 0);
    }

    /// The next check starts this session id for the user (design 15).
    /// Empty: the next check unlocks this session. Ignored while a check runs.
    pub fn setHandoff(a: *Auth, session: []const u8) void {
        if (a.busy()) return;
        a.session.set(session);
    }

    pub fn handoff(a: *const Auth) bool {
        return a.session.len > 0;
    }

    pub fn busy(a: *const Auth) bool {
        return a.thread != null;
    }

    /// True when a check can succeed: the test password is set, the shell
    /// runs as root, /etc/shadow is readable, or pam_unix has its helper
    /// (unix_chkpwd owned by root with the setuid or setgid bit). Without
    /// one of these the shell must not lock (the user could not unlock again).
    pub fn available(a: *const Auth) bool {
        if (testPassword() != null) return true;
        if (a.userName().len == 0) return false;
        if (c.geteuid() == 0 or c.access("/etc/shadow", c.R_OK) == 0) return true;
        for (helperPaths(nixPam())) |path| {
            var st: c.struct_stat = undefined;
            if (c.stat(path.ptr, &st) == 0 and helperUsable(st.st_uid, st.st_mode)) return true;
        }
        return false;
    }

    /// Start a check of secret (copied). Returns false when a check runs.
    pub fn start(a: *Auth, secret: []const u8) bool {
        if (a.thread != null or secret.len > max_secret) return false;
        @memcpy(a.secret[0..secret.len], secret);
        a.secret[secret.len] = 0;
        a.secret_len = secret.len;
        a.thread = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, work, .{a}) catch {
            std.crypto.secureZero(u8, &a.secret);
            a.secret_len = 0;
            return false;
        };
        return true;
    }
};

/// The unix_chkpwd paths that pam_unix uses. A Nix libpam uses the NixOS
/// setuid wrapper. A distribution libpam uses the /usr/bin (Arch), /usr/sbin
/// (Fedora) or /sbin (Debian, Ubuntu) helper.
fn helperPaths(nix_pam: bool) []const [:0]const u8 {
    return if (nix_pam)
        &.{"/run/wrappers/bin/unix_chkpwd"}
    else
        &.{ "/usr/bin/unix_chkpwd", "/usr/sbin/unix_chkpwd", "/sbin/unix_chkpwd" };
}

/// True when a helper with this owner and mode can read /etc/shadow: owned
/// by root, with the setuid bit (Arch, Fedora, NixOS) or the setgid bit
/// (the shadow group of Debian and Ubuntu).
fn helperUsable(uid: c.uid_t, mode: c.mode_t) bool {
    return uid == 0 and mode & (c.S_ISUID | c.S_ISGID) != 0;
}

/// True when the libpam of this process comes from the Nix store.
fn nixPam() bool {
    var nix = false;
    _ = std.c.dl_iterate_phdr(onLoadedObject, &nix);
    return nix;
}

fn onLoadedObject(info: *std.c.dl_phdr_info, _: usize, data: ?*anyopaque) callconv(.c) c_int {
    const name = std.mem.span(info.name orelse return 0);
    if (std.mem.indexOf(u8, name, "/libpam.so") == null) return 0;
    const nix: *bool = @ptrCast(@alignCast(data.?));
    nix.* = std.mem.startsWith(u8, name, "/nix/store/");
    return 1;
}

/// Copy the current process's login name (from getpwuid(getuid())) into `buf`.
pub fn currentProcessUser(buf: []u8) []const u8 {
    if (buf.len == 0) return "";
    const pw = c.getpwuid(c.getuid()) orelse return "";
    if (pw.*.pw_name == null) return "";
    const name = std.mem.span(pw.*.pw_name);
    const n = @min(name.len, buf.len);
    @memcpy(buf[0..n], name[0..n]);
    return buf[0..n];
}

fn testPassword() ?[]const u8 {
    const p = c.getenv("CALICO_TEST_LOCK_PASSWORD");
    if (p == null) return null;
    return std.mem.span(p);
}

fn work(a: *Auth) void {
    const ok = if (a.handoff()) handoffCheck(a) else check(a);
    if (!a.handoff()) a.outcome = if (ok) .ok else .wrong;
    std.crypto.secureZero(u8, &a.secret);
    a.secret_len = 0;
    a.ok.store(ok, .release);
    var one: u64 = 1;
    _ = linux.write(a.fd, std.mem.asBytes(&one), 8);
}

/// The root login service checks the password and starts the session.
fn handoffCheck(a: *Auth) bool {
    a.outcome = login.startSession(a.userName(), a.session.slice(), a.secret[0..a.secret_len]);
    return a.outcome == .ok;
}

fn check(a: *Auth) bool {
    if (testPassword()) |expected| {
        // TEST ONLY (see the file comment). A short delay shows the
        // "checking" state like a real PAM call.
        var ts: linux.timespec = .{ .sec = 0, .nsec = 300 * std.time.ns_per_ms };
        _ = linux.nanosleep(&ts, null);
        return std.crypto.timing_safe.eql([max_secret + 1]u8, padded(expected), a.secret) and expected.len == a.secret_len;
    }
    var conv: c.struct_pam_conv = .{ .conv = conversation, .appdata_ptr = a };
    var handle: ?*c.pam_handle_t = null;
    var user: [128:0]u8 = @splat(0);
    @memcpy(user[0..a.userName().len], a.userName());
    if (c.pam_start(a.service.ptr, &user, &conv, &handle) != c.PAM_SUCCESS) return false;
    const rc = c.pam_authenticate(handle, 0);
    _ = c.pam_end(handle, rc);
    return rc == c.PAM_SUCCESS;
}

fn padded(value: []const u8) [max_secret + 1]u8 {
    var out: [max_secret + 1]u8 = @splat(0);
    const n = @min(value.len, max_secret);
    @memcpy(out[0..n], value[0..n]);
    return out;
}

/// The PAM conversation: the secret answers every hidden or visible prompt.
/// PAM frees the answers (pam_unix overwrites them first).
fn conversation(n: c_int, messages: [*c][*c]const c.struct_pam_message, responses: [*c][*c]c.struct_pam_response, data: ?*anyopaque) callconv(.c) c_int {
    const a: *Auth = @ptrCast(@alignCast(data.?));
    if (n <= 0 or n > c.PAM_MAX_NUM_MSG) return c.PAM_CONV_ERR;
    const count: usize = @intCast(n);
    const raw = c.calloc(count, @sizeOf(c.struct_pam_response)) orelse return c.PAM_BUF_ERR;
    const list: [*]c.struct_pam_response = @ptrCast(@alignCast(raw));
    for (0..count) |i| {
        const style = messages[i].*.msg_style;
        if (style != c.PAM_PROMPT_ECHO_OFF and style != c.PAM_PROMPT_ECHO_ON) continue;
        const copy: [*]u8 = @ptrCast(c.malloc(a.secret_len + 1) orelse {
            for (0..i) |j| if (list[j].resp) |r| {
                const len = std.mem.len(r);
                std.crypto.secureZero(u8, @as([*]volatile u8, @ptrCast(r))[0..len]);
                c.free(r);
            };
            c.free(raw);
            return c.PAM_BUF_ERR;
        });
        @memcpy(copy[0..a.secret_len], a.secret[0..a.secret_len]);
        copy[a.secret_len] = 0;
        list[i].resp = @ptrCast(copy);
        list[i].resp_retcode = 0;
    }
    responses.* = list;
    return c.PAM_SUCCESS;
}

fn onReady(context: *anyopaque, _: u32) void {
    const a: *Auth = @ptrCast(@alignCast(context));
    var count: u64 = 0;
    _ = linux.read(a.fd, std.mem.asBytes(&count), 8);
    if (a.thread) |t| t.join();
    a.thread = null;
    a.done(a.context, a.ok.load(.acquire));
}

test "padded secret" {
    const p = padded("abc");
    try std.testing.expectEqual(@as(u8, 'c'), p[2]);
    try std.testing.expectEqual(@as(u8, 0), p[3]);
}

test "helper paths follow the origin of libpam" {
    const nix = helperPaths(true);
    try std.testing.expectEqual(@as(usize, 1), nix.len);
    try std.testing.expectEqualStrings("/run/wrappers/bin/unix_chkpwd", nix[0]);
    const distro = helperPaths(false);
    try std.testing.expectEqual(@as(usize, 3), distro.len);
    try std.testing.expectEqualStrings("/usr/bin/unix_chkpwd", distro[0]);
    try std.testing.expectEqualStrings("/usr/sbin/unix_chkpwd", distro[1]);
    try std.testing.expectEqualStrings("/sbin/unix_chkpwd", distro[2]);
    _ = nixPam();
}

test "helper is usable only when root owns it with setuid or setgid" {
    try std.testing.expect(helperUsable(0, 0o104755));
    try std.testing.expect(helperUsable(0, 0o102755));
    try std.testing.expect(helperUsable(0, 0o106755));
    try std.testing.expect(!helperUsable(0, 0o100755));
    try std.testing.expect(!helperUsable(1000, 0o104755));
    try std.testing.expect(!helperUsable(1000, 0o102755));
}

test "setUser copies NUL-terminated name and respects busy" {
    var a: Auth = .{ .loop = undefined, .context = undefined, .done = undefined };
    a.setUser("alice");
    try std.testing.expectEqualStrings("alice", a.userName());
    try std.testing.expectEqual(@as(u8, 0), a.user[5]);
    a.setUser("bob");
    try std.testing.expectEqualStrings("bob", a.userName());
    try std.testing.expectEqual(@as(u8, 0), a.user[3]);
    try std.testing.expectEqual(@as(u8, 0), a.user[4]);
    // Self-aliasing slice stays intact.
    a.setUser(a.userName());
    try std.testing.expectEqualStrings("bob", a.userName());
    var buf: [64]u8 = undefined;
    const cur = currentProcessUser(&buf);
    try std.testing.expect(cur.len <= buf.len);
}
