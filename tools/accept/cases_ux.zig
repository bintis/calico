// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! UX & ecosystem black-box acceptance cases: shapes/settings, edit mode,
//! icon sets, plugins, mascot SVG, and pure-Wayland Fcitx5 slimming.
const std = @import("std");
const linux = std.os.linux;
const harness = @import("harness.zig");
const ipc = @import("ipc.zig");
const core = @import("cases_core.zig");

const Session = harness.Session;

fn waitSettingsContains(s: *Session, needle: []const u8, timeout_ms: u64) !void {
    var buf: [2048]u8 = undefined;
    const deadline = ipc.nowMs() + @as(i64, @intCast(timeout_ms));
    var last: []const u8 = "";
    while (ipc.nowMs() < deadline) {
        if (s.settingsIpc("state", &buf)) |ans| {
            last = ans;
            if (std.mem.indexOf(u8, ans, needle) != null) return;
        } else |_| {}
        ipc.sleepMs(60);
    }
    std.debug.print("  [fail] settings state missing '{s}', last='{s}'\n", .{ needle, last });
    return error.SettingsStateTimeout;
}

pub fn c3_shape_and_settings_ux(s: *Session) !void {
    try core.expectOk(s, "anim off");
    const log = try std.fmt.allocPrint(s.gpa, "{s}/settings.log", .{s.out_dir});
    defer s.gpa.free(log);
    const pid = try s.spawnBg(&.{ s.calico_bin, "settings" }, &.{
        "WAYLAND_DISPLAY=wayland-1",
        "MESA_VK_DEVICE_SELECT=1002:7550",
        "CALICO_NO_FCITX_RESTART=1",
    }, log);
    defer {
        var b: [128]u8 = undefined;
        _ = s.settingsIpc("close", &b) catch {};
    }

    try waitSettingsContains(s, "settings open=true", 6000);
    try waitSettingsContains(s, "sidebar_edit_btn=false", 1000);
    try waitSettingsContains(s, "desktop_edit_btn=true", 1000);

    const shapes = [_]struct { val: []const u8, cute: []const u8 }{
        .{ .val = "rect", .cute = "cute=false" },
        .{ .val = "rounded", .cute = "cute=true" },
        .{ .val = "pill", .cute = "cute=true" },
    };
    var cbuf: [128]u8 = undefined;
    var nbuf: [64]u8 = undefined;
    for (shapes) |sh| {
        const cmd = try std.fmt.bufPrint(&cbuf, "config set appearance.shape {s}", .{sh.val});
        try core.expectOk(s, cmd);
        const want = try std.fmt.bufPrint(&nbuf, "shape={s}", .{sh.val});
        try waitSettingsContains(s, want, 2000);
        try waitSettingsContains(s, sh.cute, 1000);
    }

    var sbuf: [512]u8 = undefined;
    for ([_][]const u8{ "page appearance", "page desktop", "page about" }) |pcmd| {
        const ans = try s.settingsIpc(pcmd, &sbuf);
        if (!std.mem.startsWith(u8, ans, "ok")) return error.SettingsPageSwitchFailed;
        ipc.sleepMs(40);
    }
    try waitSettingsContains(s, "page=about", 1500);

    const closed = try s.settingsIpc("close", &sbuf);
    if (!std.mem.startsWith(u8, closed, "ok")) return error.SettingsCloseFailed;
    var i: usize = 0;
    while (i < 40) : (i += 1) {
        var st: i32 = 0;
        const w = linux.waitpid(pid, &st, linux.W.NOHANG);
        if (linux.errno(w) != .SUCCESS or w > 0) return;
        ipc.sleepMs(50);
    }
    _ = linux.kill(pid, linux.SIG.TERM);
}

pub fn c4_edit_mode_redesign(s: *Session) !void {
    try core.expectOk(s, "edit open");
    try core.expectContains(s, "edit state", "open=true");
    try core.expectContains(s, "edit state", "bar_h=52");
    ipc.sleepMs(80);
    var lbuf: [8192]u8 = undefined;
    const layers = try s.runCmd(&.{ s.hyprctl_bin, "layers" }, &.{}, &lbuf);
    if (std.mem.indexOf(u8, layers.text, "calico-edit") == null) return error.EditLayerMissing;
    try core.expectOk(s, "edit popover widgets");
    try core.expectContains(s, "edit state", "popover=widgets");
    try core.expectOk(s, "edit close");
    try core.expectContains(s, "edit state", "open=false");
}

pub fn c5_iconsets_and_plugins(s: *Session) !void {
    const a = s.gpa;
    const pack_dir = try std.fmt.allocPrint(a, "{s}/pack", .{s.out_dir});
    defer a.free(pack_dir);
    try ipc.makePath(pack_dir);
    const svg_p = try std.fmt.allocPrint(a, "{s}/folder.svg", .{pack_dir});
    defer a.free(svg_p);
    try ipc.writeFile(
        svg_p,
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\">" ++
            "<rect width=\"24\" height=\"24\" rx=\"4\" fill=\"#89B4FA\"/></svg>\n",
    );

    const add_cmd = try std.fmt.allocPrint(a, "iconset add cute-pack {s}", .{pack_dir});
    defer a.free(add_cmd);
    try core.expectOk(s, add_cmd);
    try core.expectOk(s, "iconset use cute-pack");
    try core.expectContains(s, "iconset list", "active=cute-pack");
    try core.expectContains(s, "iconset list", "cute-pack");
    try core.expectOk(s, "iconset remove cute-pack");
    try core.expectContains(s, "iconset list", "active=none");

    try core.expectContains(s, "plugins scaffold demo-plug both", "ok demo-plug");
    try core.expectContains(s, "plugins list", "demo-plug");
    try core.expectContains(s, "plugins list", "enabled=true");
    try core.expectOk(s, "plugins disable demo-plug");
    try core.expectContains(s, "plugins list", "enabled=false");
    try core.expectOk(s, "plugins enable demo-plug");
    try core.expectContains(s, "plugins list", "enabled=true");
    try core.expectOk(s, "plugins zone demo-plug left");
    try core.expectOk(s, "plugins move demo-plug 40 80");
    try core.expectOk(s, "plugins resize demo-plug 260 140");
    try core.expectOk(s, "plugins trigger demo-plug click");
    ipc.sleepMs(80);
    const plug_dir = try std.fmt.allocPrint(a, "{s}/calico-shell/plugins/demo-plug", .{s.cfg_dir});
    defer a.free(plug_dir);
    ipc.removeTree(a, plug_dir);
    try core.expectContains(s, "plugins reload", "ok count=0");
}

fn findRepoRoot(a: std.mem.Allocator, start: []const u8) ?[]const u8 {
    var cur: []const u8 = start;
    var depth: usize = 0;
    while (depth < 6) : (depth += 1) {
        const probe = std.fmt.allocPrint(a, "{s}/icons/calico-shell.svg", .{cur}) catch return null;
        defer a.free(probe);
        if (ipc.pathExists(probe)) return a.dupe(u8, cur) catch null;
        cur = std.fs.path.dirname(cur) orelse return null;
    }
    return null;
}

pub fn c9_svg_icon_and_wayland_fcitx5(s: *Session) !void {
    const a = s.gpa;
    const root = findRepoRoot(a, s.calico_bin) orelse findRepoRoot(a, s.tools_dir) orelse
        return error.RepoRootNotFound;
    defer a.free(root);

    const svgs = [_][]const u8{
        "icons/calico-shell.svg",
        "shell/data/calico-shell.svg",
        "shell/src/assets/calico-shell.svg",
    };
    for (svgs) |rel| {
        const p = try std.fmt.allocPrint(a, "{s}/{s}", .{ root, rel });
        defer a.free(p);
        const bytes = ipc.readFileAlloc(a, p, 65536) orelse return error.MissingSvgAsset;
        defer a.free(bytes);
        if (std.mem.indexOf(u8, bytes, "<svg") == null or
            std.mem.indexOf(u8, bytes, "SPDX-License-Identifier: LicenseRef-Calico") == null)
        {
            return error.InvalidSvgAsset;
        }
    }

    const nix_p = try std.fmt.allocPrint(a, "{s}/nix/fcitx5-calico.nix", .{root});
    defer a.free(nix_p);
    const nix_src = ipc.readFileAlloc(a, nix_p, 65536) orelse return error.MissingFcitx5Nix;
    defer a.free(nix_src);
    if (std.mem.indexOf(u8, nix_src, "ENABLE_X11=OFF") == null)
        return error.Fcitx5NixNotPureWayland;

    try core.expectOk(s, "ime slim");
    const fc_p = try std.fmt.allocPrint(a, "{s}/fcitx5/config", .{s.cfg_dir});
    defer a.free(fc_p);
    const fc = ipc.readFileAlloc(a, fc_p, 16384) orelse return error.MissingFcitx5Config;
    defer a.free(fc);
    if (std.mem.indexOf(u8, fc, "[Behavior/DisabledAddons]") == null or
        std.mem.indexOf(u8, fc, "=xcb") == null or
        std.mem.indexOf(u8, fc, "=xim") == null or
        std.mem.indexOf(u8, fc, "=classicui") == null)
    {
        return error.Fcitx5ConfigNotSlimmed;
    }
}
