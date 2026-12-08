// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Users and sessions of the login screen. The lock screen is also the login
//! screen at boot.
//! - Users: regular accounts of /etc/passwd. The uid is in UID_MIN..UID_MAX
//!   of /etc/login.defs and the login shell is not nologin or false. When an
//!   AccountsService user file is readable, SystemAccount=true hides the user.
//! - Sessions: wayland-sessions/*.desktop in $XDG_DATA_DIRS and in
//!   /run/current-system/sw/share. The first file of an id wins.
//! - Handoff: the seat launcher writes /run/calico/login/current (owner root).
//!   Only then can the user pick another user or another session. The shell
//!   sends the choice and the password to the root login service
//!   (org.calico.Login in calico-login1-shim). The service checks the password
//!   with PAM, records the choice and ends this session. The launcher then
//!   starts the chosen session.
//! - TEST ONLY: CALICO_TEST_LOGIN_DIR replaces /run/calico/login (no owner
//!   check). The handoff then compares CALICO_TEST_LOCK_PASSWORD and writes
//!   <dir>/next instead of calling the service. A real session must never set it.
const std = @import("std");
const c = @import("c");
const config = @import("../core/config.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const dbus = @import("../core/dbus.zig");
const apps = @import("apps.zig");

pub const max_users = 8;
pub const max_sessions = 12;
pub const name_cap = 32;
pub const Name = config.FixedText(name_cap);
pub const Label = config.FixedText(64);
pub const Path = config.FixedText(160);

/// The fallback session id: the Calico session of the seat launcher.
pub const default_session = "calico";
const state_dir = "/run/calico/login";
const system_share = "/run/current-system/sw/share";

pub const User = struct {
    name: Name = .{},
    label: Label = .{},
    home: Path = .{},
};

pub const Session = struct {
    id: Name = .{},
    name: Label = .{},
};

/// One line of /etc/passwd. The slices borrow the line.
pub const Passwd = struct {
    name: []const u8,
    uid: u32,
    gecos: []const u8,
    home: []const u8,
    shell: []const u8,
};

pub fn parsePasswd(line: []const u8) ?Passwd {
    var it = std.mem.splitScalar(u8, line, ':');
    var f: [7][]const u8 = undefined;
    for (&f) |*field| field.* = it.next() orelse return null;
    if (f[0].len == 0 or f[0][0] == '+' or f[0][0] == '-') return null;
    const uid = std.fmt.parseInt(u32, f[2], 10) catch return null;
    return .{ .name = f[0], .uid = uid, .gecos = f[4], .home = f[5], .shell = f[6] };
}

/// A regular account with a login shell (no check of the shell file).
pub fn loginCapable(p: Passwd, range: [2]u32) bool {
    if (p.uid < range[0] or p.uid > range[1]) return false;
    if (p.shell.len == 0 or p.shell[0] != '/') return false;
    const base = std.fs.path.basename(p.shell);
    return !std.mem.eql(u8, base, "nologin") and !std.mem.eql(u8, base, "false");
}

/// UID_MIN and UID_MAX of /etc/login.defs (default 1000 and 60000).
pub fn uidRange(defs: []const u8) [2]u32 {
    var out: [2]u32 = .{ 1000, 60000 };
    var lines = std.mem.splitScalar(u8, defs, '\n');
    while (lines.next()) |raw| {
        var words = std.mem.tokenizeAny(u8, raw, " \t\r");
        const key = words.next() orelse continue;
        const value = words.next() orelse continue;
        const n = std.fmt.parseInt(u32, value, 10) catch continue;
        if (std.mem.eql(u8, key, "UID_MIN")) out[0] = n;
        if (std.mem.eql(u8, key, "UID_MAX")) out[1] = n;
    }
    return out;
}

/// The display name: the first GECOS field, else the login name.
pub fn gecosName(p: Passwd) []const u8 {
    const g = p.gecos[0 .. std.mem.indexOfScalar(u8, p.gecos, ',') orelse p.gecos.len];
    return if (std.mem.trim(u8, g, " ").len > 0) g else p.name;
}

/// The fields of a session desktop entry that the login screen uses.
pub const Entry = struct {
    name: []const u8 = "",
    exec: []const u8 = "",
    try_exec: []const u8 = "",
};

/// Parse a session desktop entry. Null: hidden or incomplete.
pub fn parseSession(text: []const u8, lang: []const u8) ?Entry {
    var e: Entry = .{};
    var rank: u8 = 0;
    var in_entry = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            in_entry = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (!in_entry) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " ");
        const value = std.mem.trim(u8, line[eq + 1 ..], " ");
        if (std.mem.startsWith(u8, key, "Name")) {
            const r = apps.localeRank(key, "Name", lang);
            if (r > rank) {
                rank = r;
                e.name = value;
            }
        } else if (std.mem.eql(u8, key, "Exec")) {
            e.exec = value;
        } else if (std.mem.eql(u8, key, "TryExec")) {
            e.try_exec = value;
        } else if (std.mem.eql(u8, key, "Hidden") or std.mem.eql(u8, key, "NoDisplay")) {
            if (std.mem.eql(u8, value, "true")) return null;
        }
    }
    if (e.name.len == 0 or e.exec.len == 0) return null;
    return e;
}

/// A session id that the launcher accepts: [A-Za-z0-9._-], no leading dot.
pub fn validId(id: []const u8) bool {
    if (id.len == 0 or id.len > name_cap or id[0] == '.') return false;
    for (id) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and ch != '.' and ch != '_' and ch != '-') return false;
    }
    return true;
}

/// The seat session that the launcher started (state file "current").
pub const Current = struct {
    user: Name = .{},
    uid: u32 = std.math.maxInt(u32),
    session: Name = .{},

    pub fn parse(text: []const u8) Current {
        var out: Current = .{};
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const key = line[0..eq];
            const value = line[eq + 1 ..];
            if (std.mem.eql(u8, key, "user")) out.user.set(value);
            if (std.mem.eql(u8, key, "session") and validId(value)) out.session.set(value);
            if (std.mem.eql(u8, key, "uid")) {
                out.uid = std.fmt.parseInt(u32, value, 10) catch out.uid;
            }
        }
        return out;
    }
};

pub const Login = struct {
    users: [max_users]User = @splat(.{}),
    user_count: u8 = 0,
    sessions: [max_sessions]Session = @splat(.{}),
    session_count: u8 = 0,
    /// The user and the session of this process.
    self_user: u8 = 0,
    self_session: u8 = 0,
    /// The choice on the login screen.
    user: u8 = 0,
    session: u8 = 0,
    /// The seat launcher can start another user or another session.
    can_switch: bool = false,
    menu_open: bool = false,

    /// Read users, sessions and the launcher state. Called at each lock.
    pub fn load(l: *Login, gpa: std.mem.Allocator, self_name: []const u8) void {
        l.* = .{};
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const cur = readCurrent(a);
        l.can_switch = if (cur) |cu| cu.uid == c.getuid() else false;
        l.loadUsers(a, self_name);
        const env_id = proc.env("CALICO_SESSION", proc.env("DESKTOP_SESSION", default_session));
        const cur_session = if (cur) |cu| cu.session.slice() else "";
        const cur_id = if (cur_session.len > 0) cur_session else env_id;
        l.loadSessions(a, cur_id);
    }

    pub fn userList(l: *const Login) []const User {
        return l.users[0..l.user_count];
    }

    pub fn sessionList(l: *const Login) []const Session {
        return l.sessions[0..l.session_count];
    }

    pub fn selectedUser(l: *const Login) *const User {
        return &l.users[l.user];
    }

    pub fn selectedSession(l: *const Login) ?*const Session {
        return if (l.session_count > 0) &l.sessions[l.session] else null;
    }

    /// The choice needs the launcher: another user or another session.
    pub fn differs(l: *const Login) bool {
        return l.user != l.self_user or l.session != l.self_session;
    }

    pub fn showUsers(l: *const Login) bool {
        return l.can_switch and l.user_count > 1;
    }

    pub fn showSessions(l: *const Login) bool {
        return l.can_switch and l.session_count > 1;
    }

    pub fn findUser(l: *const Login, name: []const u8) ?u8 {
        for (l.userList(), 0..) |u, i| if (u.name.eqlStr(name)) return @intCast(i);
        return null;
    }

    pub fn findSession(l: *const Login, id: []const u8) ?u8 {
        for (l.sessionList(), 0..) |s, i| if (s.id.eqlStr(id)) return @intCast(i);
        return null;
    }

    fn addUser(l: *Login, p: Passwd) void {
        if (l.user_count == max_users or l.findUser(p.name) != null) return;
        if (p.name.len > name_cap) return;
        const u = &l.users[l.user_count];
        u.name.set(p.name);
        u.label.set(gecosName(p));
        u.home.set(p.home);
        l.user_count += 1;
    }

    fn loadUsers(l: *Login, a: std.mem.Allocator, self_name: []const u8) void {
        const range = uidRange(files.read(a, "/etc/login.defs", 64 << 10) orelse "");
        const text = files.read(a, "/etc/passwd", 1 << 20) orelse "";
        // The current user is always first, also outside the uid range.
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const p = parsePasswd(line) orelse continue;
            if (std.mem.eql(u8, p.name, self_name)) l.addUser(p);
        }
        if (l.user_count == 0) {
            l.addUser(.{ .name = self_name, .uid = 0, .gecos = "", .home = "", .shell = "" });
        }
        lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const p = parsePasswd(line) orelse continue;
            if (!loginCapable(p, range) or !shellRuns(p.shell)) continue;
            if (systemAccount(a, p.name)) continue;
            l.addUser(p);
        }
    }

    fn loadSessions(l: *Login, a: std.mem.Allocator, cur_id: []const u8) void {
        const lang = apps.entryLocale();
        const data_dirs = proc.env("XDG_DATA_DIRS", "/usr/local/share:/usr/share");
        var dirs = std.mem.tokenizeScalar(u8, data_dirs, ':');
        while (dirs.next()) |d| l.scanSessions(a, d, lang);
        l.scanSessions(a, system_share, lang);
        // Sort by name (a few entries: insertion sort).
        var i: usize = 1;
        while (i < l.session_count) : (i += 1) {
            var j = i;
            while (j > 0 and lessName(&l.sessions[j], &l.sessions[j - 1])) : (j -= 1) {
                std.mem.swap(Session, &l.sessions[j], &l.sessions[j - 1]);
            }
        }
        // The running session stays a choice, also without a desktop entry.
        const id = if (validId(cur_id)) cur_id else default_session;
        if (l.findSession(id) == null and l.session_count < max_sessions) {
            const s = &l.sessions[l.session_count];
            s.id.set(id);
            s.name.set(if (std.mem.eql(u8, id, default_session)) "Calico" else id);
            l.session_count += 1;
        }
        l.self_session = l.findSession(id) orelse 0;
        l.session = l.self_session;
    }

    fn scanSessions(l: *Login, a: std.mem.Allocator, share: []const u8, lang: []const u8) void {
        var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
        const dir_fmt = "{s}/wayland-sessions";
        const dir_path = std.fmt.bufPrintSentinel(&dir_buf, dir_fmt, .{share}, 0) catch return;
        const dir = c.opendir(dir_path.ptr) orelse return;
        defer _ = c.closedir(dir);
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        while (c.readdir(dir)) |entry| {
            if (l.session_count == max_sessions) return;
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.*.d_name)), 0);
            if (!std.mem.endsWith(u8, name, ".desktop")) continue;
            const id = name[0 .. name.len - ".desktop".len];
            if (!validId(id) or l.findSession(id) != null) continue;
            const parts = .{ dir_path, name };
            const path = std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}", parts, 0) catch continue;
            const text = files.read(a, path, 64 << 10) orelse continue;
            const e = parseSession(text, lang) orelse continue;
            if (e.try_exec.len > 0 and !programExists(e.try_exec)) continue;
            const s = &l.sessions[l.session_count];
            s.id.set(id);
            s.name.set(e.name);
            l.session_count += 1;
        }
    }
};

fn lessName(a: *const Session, b: *const Session) bool {
    return std.ascii.lessThanIgnoreCase(a.name.slice(), b.name.slice());
}

fn shellRuns(shell: []const u8) bool {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{shell}, 0) catch return false;
    return c.access(z.ptr, c.X_OK) == 0;
}

/// AccountsService marks system accounts. Its user files are often
/// readable only by root: then the passwd rules alone decide.
fn systemAccount(a: std.mem.Allocator, name: []const u8) bool {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = "/var/lib/AccountsService/users";
    const path = std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ dir, name }, 0) catch return false;
    const text = files.read(a, path, 64 << 10) orelse return false;
    return std.mem.indexOf(u8, text, "SystemAccount=true") != null;
}

/// TryExec: an absolute path, or a program name in $PATH.
fn programExists(prog: []const u8) bool {
    if (std.mem.indexOfScalar(u8, prog, '/') != null) return shellRuns(prog);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    var dirs = std.mem.tokenizeScalar(u8, proc.env("PATH", "/run/current-system/sw/bin"), ':');
    while (dirs.next()) |d| {
        const z = std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ d, prog }, 0) catch continue;
        if (c.access(z.ptr, c.X_OK) == 0) return true;
    }
    return false;
}

fn testDir() ?[]const u8 {
    const d = proc.env("CALICO_TEST_LOGIN_DIR", "");
    return if (d.len > 0) d else null;
}

/// The launcher state. A real state file must belong to root.
fn readCurrent(a: std.mem.Allocator) ?Current {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = testDir() orelse state_dir;
    const path = std.fmt.bufPrintSentinel(&buf, "{s}/current", .{dir}, 0) catch return null;
    if (testDir() == null) {
        var st: c.struct_stat = undefined;
        if (c.stat(path.ptr, &st) != 0 or st.st_uid != 0) return null;
    }
    const text = files.read(a, path, 4096) orelse return null;
    return Current.parse(text);
}

pub const Outcome = enum { ok, wrong, unavailable };

/// Ask the root login service to start session id of user. Blocking: runs
/// in the auth worker thread. All message bytes stay in one stack buffer,
/// which is set to zero after the call.
pub fn startSession(user: []const u8, session: []const u8, secret: []const u8) Outcome {
    if (testDir()) |dir| return testHandoff(dir, user, session, secret);
    var mem: [16 * 1024]u8 = undefined;
    defer std.crypto.secureZero(u8, &mem);
    var fba = std.heap.FixedBufferAllocator.init(&mem);
    const a = fba.allocator();
    const address = proc.env("DBUS_SYSTEM_BUS_ADDRESS", "unix:path=/run/dbus/system_bus_socket");
    var bus = dbus.SyncBus.open(a, address) catch return .unavailable;
    defer bus.close();
    // PAM can wait some seconds after a wrong password.
    bus.setTimeoutSec(30);
    const reply = bus.call(a, .{
        .destination = "org.calico.Login",
        .path = "/org/calico/Login",
        .interface = "org.calico.Login",
        .member = "StartSession",
        .signature = "ssay",
        .args = &.{ .{ .string = user }, .{ .string = session }, .{ .bytes = secret } },
    }) catch return .unavailable;
    return outcomeOf(reply.arg(0).str() orelse "");
}

/// The result word of org.calico.Login.StartSession.
pub fn outcomeOf(word: []const u8) Outcome {
    if (std.mem.eql(u8, word, "ok")) return .ok;
    if (std.mem.eql(u8, word, "wrong")) return .wrong;
    return .unavailable;
}

/// TEST ONLY (see the file comment).
fn testHandoff(dir: []const u8, user: []const u8, session: []const u8, secret: []const u8) Outcome {
    const expected = proc.env("CALICO_TEST_LOCK_PASSWORD", "");
    if (expected.len == 0) return .unavailable;
    var ts: std.os.linux.timespec = .{ .sec = 0, .nsec = 300 * std.time.ns_per_ms };
    _ = std.os.linux.nanosleep(&ts, null);
    if (!std.mem.eql(u8, expected, secret)) return .wrong;
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/next", .{dir}) catch return .unavailable;
    var text_buf: [192]u8 = undefined;
    const now: i64 = @intCast(c.time(null));
    const text = std.fmt.bufPrint(&text_buf, "user={s}\nsession={s}\ntime={d}\n", .{
        user, session, now,
    }) catch return .unavailable;
    return if (files.writeAtomic(path, text)) .ok else .unavailable;
}

test "passwd lines and login-capable users" {
    const range = uidRange("# defs\nUID_MIN   1000\nUID_MAX\t60000\nGID_MIN 100\n");
    try std.testing.expectEqual([2]u32{ 1000, 60000 }, range);
    const p = parsePasswd("alice:x:1001:100:Alice Liddell,,,:/home/alice:/bin/zsh").?;
    try std.testing.expectEqualStrings("alice", p.name);
    try std.testing.expectEqual(@as(u32, 1001), p.uid);
    try std.testing.expectEqualStrings("Alice Liddell", gecosName(p));
    try std.testing.expect(loginCapable(p, range));
    const nologin = parsePasswd("nixbld1:x:1100:30000:Nix:/var/empty:/sw/bin/nologin").?;
    try std.testing.expect(!loginCapable(nologin, range));
    const sys = parsePasswd("messagebus:x:4:4::/run/dbus:/bin/sh").?;
    try std.testing.expect(!loginCapable(sys, range));
    const f = parsePasswd("bob:x:1002:100::/home/bob:/bin/false").?;
    try std.testing.expect(!loginCapable(f, range));
    try std.testing.expectEqualStrings("bob", gecosName(f));
    try std.testing.expect(parsePasswd("+nis::0:0:::") == null);
    try std.testing.expect(parsePasswd("short:x:1") == null);
    try std.testing.expectEqual([2]u32{ 500, 60000 }, uidRange("UID_MIN 500\n"));
}

test "session desktop entries" {
    const text =
        \\[Desktop Entry]
        \\Name=Hyprland
        \\Name[zh_CN]=Hyprland zh
        \\Comment=An intelligent dynamic tiling Wayland compositor
        \\Exec=Hyprland
        \\Type=Application
        \\[Desktop Action Other]
        \\Name=Ignored
    ;
    const e = parseSession(text, "en_US").?;
    try std.testing.expectEqualStrings("Hyprland", e.name);
    try std.testing.expectEqualStrings("Hyprland", e.exec);
    try std.testing.expectEqualStrings("Hyprland zh", parseSession(text, "zh_CN").?.name);
    const hidden = "[Desktop Entry]\nName=X\nExec=x\nHidden=true\n";
    try std.testing.expect(parseSession(hidden, "en_US") == null);
    try std.testing.expect(parseSession("[Desktop Entry]\nName=X\n", "en_US") == null);
    try std.testing.expect(validId("gnome-wayland"));
    try std.testing.expect(validId("org.kde.plasma_x11"));
    try std.testing.expect(!validId("../x"));
    try std.testing.expect(!validId(".hidden"));
    try std.testing.expect(!validId("a b"));
    try std.testing.expect(!validId(""));
}

test "launcher state and outcome words" {
    const cur = Current.parse("user=alice\nuid=1001\nsession=hyprland\npid=42\n");
    try std.testing.expectEqualStrings("alice", cur.user.slice());
    try std.testing.expectEqual(@as(u32, 1001), cur.uid);
    try std.testing.expectEqualStrings("hyprland", cur.session.slice());
    const bad = Current.parse("session=../evil\nuid=x\n");
    try std.testing.expectEqual(@as(usize, 0), bad.session.slice().len);
    try std.testing.expectEqual(std.math.maxInt(u32), bad.uid);
    try std.testing.expectEqual(Outcome.ok, outcomeOf("ok"));
    try std.testing.expectEqual(Outcome.wrong, outcomeOf("wrong"));
    try std.testing.expectEqual(Outcome.unavailable, outcomeOf("denied"));
}

test "selection differs from the running session" {
    var l: Login = .{};
    l.user_count = 2;
    l.session_count = 2;
    l.users[0].name.set("bob");
    l.users[1].name.set("alice");
    l.sessions[0].id.set("calico");
    l.sessions[1].id.set("hyprland");
    try std.testing.expect(!l.differs());
    try std.testing.expect(!l.showUsers());
    l.can_switch = true;
    try std.testing.expect(l.showUsers() and l.showSessions());
    l.user = l.findUser("alice").?;
    try std.testing.expect(l.differs());
    l.user = 0;
    l.session = l.findSession("hyprland").?;
    try std.testing.expect(l.differs());
    try std.testing.expect(l.findUser("carol") == null);
}
