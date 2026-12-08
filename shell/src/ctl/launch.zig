// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Pure CLI argument parser for the `calico-shell` entrypoint.
//! Kept separate from Vulkan/Wayland initialization so `--help`, `--version`,
//! `-h`, `-V`, and invalid option errors never start the graphical shell.
const std = @import("std");

const eql = std.mem.eql;

pub const RunFlags = struct {
    trace: ?[]const u8 = null,
    exit_after: ?[]const u8 = null,
    exclude: ?[]const u8 = null,
    lock_after: ?[]const u8 = null,
    screen_off_after: ?[]const u8 = null,
    dock: bool = true,
    lock_on_start: bool = false,
    notifications: bool = true,
    replace_notifications: bool = false,
    desktop: bool = true,
};

pub const SettingsArgs = struct {
    ipc_sub: ?[]const u8 = null,
    ipc_page: ?[]const u8 = null,
    page: ?[]const u8 = null,
};

pub const BadKind = enum { unknown_option, missing_value, unexpected_arg };

pub const BadArg = struct {
    kind: BadKind,
    arg: []const u8,
};

pub const Action = union(enum) {
    help,
    version,
    bad: BadArg,
    ctl,
    settings: SettingsArgs,
    run: RunFlags,
};

pub fn isHelpFlag(a: []const u8) bool {
    return eql(u8, a, "-h") or eql(u8, a, "--help");
}

pub fn isVersionFlag(a: []const u8) bool {
    return eql(u8, a, "-V") or eql(u8, a, "-v") or eql(u8, a, "--version");
}

fn isCtlFlag(a: []const u8) bool {
    return eql(u8, a, "-j") or eql(u8, a, "--json") or
        eql(u8, a, "--socket") or std.mem.startsWith(u8, a, "--socket=");
}

fn valueOpt(args: []const []const u8, i: *usize, name: []const u8) union(enum) {
    none,
    missing,
    val: []const u8,
} {
    const a = args[i.*];
    if (eql(u8, a, name)) {
        if (i.* + 1 >= args.len) return .missing;
        i.* += 1;
        return .{ .val = args[i.*] };
    }
    if (a.len > name.len and std.mem.startsWith(u8, a, name) and a[name.len] == '=') {
        return .{ .val = a[name.len + 1 ..] };
    }
    return .none;
}

fn parseRun(args: []const []const u8) Action {
    var flags: RunFlags = .{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (isHelpFlag(a)) return .help;
        if (isVersionFlag(a)) return .version;
        switch (valueOpt(args, &i, "--trace")) {
            .val => |v| {
                flags.trace = v;
                continue;
            },
            .missing => return .{ .bad = .{ .kind = .missing_value, .arg = a } },
            .none => {},
        }
        switch (valueOpt(args, &i, "--exit-after")) {
            .val => |v| {
                flags.exit_after = v;
                continue;
            },
            .missing => return .{ .bad = .{ .kind = .missing_value, .arg = a } },
            .none => {},
        }
        switch (valueOpt(args, &i, "--exclude")) {
            .val => |v| {
                flags.exclude = v;
                continue;
            },
            .missing => return .{ .bad = .{ .kind = .missing_value, .arg = a } },
            .none => {},
        }
        switch (valueOpt(args, &i, "--lock-after")) {
            .val => |v| {
                flags.lock_after = v;
                continue;
            },
            .missing => return .{ .bad = .{ .kind = .missing_value, .arg = a } },
            .none => {},
        }
        switch (valueOpt(args, &i, "--screen-off-after")) {
            .val => |v| {
                flags.screen_off_after = v;
                continue;
            },
            .missing => return .{ .bad = .{ .kind = .missing_value, .arg = a } },
            .none => {},
        }
        if (eql(u8, a, "--no-dock")) {
            flags.dock = false;
        } else if (eql(u8, a, "--lock-on-start")) {
            flags.lock_on_start = true;
        } else if (eql(u8, a, "--no-notifications")) {
            flags.notifications = false;
        } else if (eql(u8, a, "--replace-notifications")) {
            flags.replace_notifications = true;
        } else if (eql(u8, a, "--no-desktop")) {
            flags.desktop = false;
        } else if (a.len > 0 and a[0] == '-') {
            return .{ .bad = .{ .kind = .unknown_option, .arg = a } };
        } else {
            return .{ .bad = .{ .kind = .unexpected_arg, .arg = a } };
        }
    }
    return .{ .run = flags };
}

fn parseSettings(args: []const []const u8) Action {
    for (args) |a| {
        if (isHelpFlag(a)) return .help;
        if (isVersionFlag(a)) return .version;
    }
    if (args.len >= 1) {
        const sub = args[0];
        if (eql(u8, sub, "state") or eql(u8, sub, "close")) {
            if (args.len > 1) return .{ .bad = .{ .kind = .unexpected_arg, .arg = args[1] } };
            return .{ .settings = .{ .ipc_sub = sub } };
        }
        if (eql(u8, sub, "page")) {
            if (args.len < 2) return .{ .bad = .{ .kind = .missing_value, .arg = sub } };
            if (args.len > 2) return .{ .bad = .{ .kind = .unexpected_arg, .arg = args[2] } };
            return .{ .settings = .{ .ipc_page = args[1] } };
        }
    }
    var page: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        switch (valueOpt(args, &i, "--page")) {
            .val => |v| {
                page = v;
                continue;
            },
            .missing => return .{ .bad = .{ .kind = .missing_value, .arg = a } },
            .none => {},
        }
        if (a.len > 0 and a[0] == '-') {
            return .{ .bad = .{ .kind = .unknown_option, .arg = a } };
        }
        if (page != null) return .{ .bad = .{ .kind = .unexpected_arg, .arg = a } };
        page = a;
    }
    return .{ .settings = .{ .page = page } };
}

/// Parse `args[1..]` passed to `calico-shell`.
pub fn parse(args: []const []const u8) Action {
    if (args.len == 0) return .{ .run = .{} };
    const first = args[0];
    if (isHelpFlag(first) or (eql(u8, first, "help") and args.len == 1)) return .help;
    if (isVersionFlag(first) or (eql(u8, first, "version") and args.len == 1)) return .version;
    if (eql(u8, first, "run")) return parseRun(args[1..]);
    if (eql(u8, first, "settings")) return parseSettings(args[1..]);
    if (isCtlFlag(first) or first.len == 0 or first[0] != '-') {
        return .ctl;
    }
    return parseRun(args);
}

test "version and help flags never fall through to run" {
    try std.testing.expectEqual(Action.version, parse(&.{"--version"}));
    try std.testing.expectEqual(Action.version, parse(&.{"-V"}));
    try std.testing.expectEqual(Action.version, parse(&.{"-v"}));
    try std.testing.expectEqual(Action.version, parse(&.{"version"}));
    try std.testing.expectEqual(Action.version, parse(&.{ "run", "--version" }));
    try std.testing.expectEqual(Action.version, parse(&.{ "settings", "--version" }));
    try std.testing.expectEqual(Action.help, parse(&.{"--help"}));
    try std.testing.expectEqual(Action.help, parse(&.{"-h"}));
    try std.testing.expectEqual(Action.help, parse(&.{"help"}));
    try std.testing.expectEqual(Action.help, parse(&.{ "run", "-h" }));
    try std.testing.expectEqual(Action.help, parse(&.{ "settings", "-h" }));
}

test "bad shell flags fail with usage error instead of launching" {
    const bad1 = parse(&.{"--bogus"});
    try std.testing.expect(bad1 == .bad and bad1.bad.kind == .unknown_option);
    const bad2 = parse(&.{"-x"});
    try std.testing.expect(bad2 == .bad and bad2.bad.kind == .unknown_option);
    const m1 = parse(&.{"--trace"});
    try std.testing.expect(m1 == .bad and m1.bad.kind == .missing_value);
    const e1 = parse(&.{ "run", "extra" });
    try std.testing.expect(e1 == .bad and e1.bad.kind == .unexpected_arg);
    const s1 = parse(&.{ "settings", "--bogus" });
    try std.testing.expect(s1 == .bad and s1.bad.kind == .unknown_option);
}

test "valid run, settings, and ctl invocations route properly" {
    const r = parse(&.{ "run", "--no-dock", "--exit-after=500", "--trace", "-" });
    try std.testing.expect(!r.run.dock);
    try std.testing.expectEqualStrings("500", r.run.exit_after.?);
    try std.testing.expectEqualStrings("-", r.run.trace.?);
    try std.testing.expectEqual(Action.ctl, parse(&.{"state"}));
    try std.testing.expectEqual(Action.ctl, parse(&.{ "help", "bar" }));
    try std.testing.expectEqual(Action.ctl, parse(&.{ "-j", "state" }));
    try std.testing.expectEqual(Action.ctl, parse(&.{ "--socket", "/tmp/x", "state" }));
    const st = parse(&.{ "settings", "--page", "ime" });
    try std.testing.expectEqualStrings("ime", st.settings.page.?);
    const sp = parse(&.{ "settings", "page", "audio" });
    try std.testing.expectEqualStrings("audio", sp.settings.ipc_page.?);
}
