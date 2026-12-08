// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Prerequisite and live-support checks for the custom Kimpanel IME overlay.
//! Shared by both calico-shell (runtime gating) and calico-settings (UI check).
const std = @import("std");
const linux = std.os.linux;
const api = @import("../compositor/api.zig");
const sock = @import("../compositor/sock.zig");
const jsonl = @import("../compositor/jsonl.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const kimpanel = @import("kimpanel.zig");

pub const Issue = enum {
    none,
    no_compositor_caret,
    missing_caret_patch,
    kimpanel_disabled,
    fcitx_offline,
};

pub const Report = struct {
    driver: api.DriverId = .none,
    compositor_supported: bool = false,
    caret_patch_ready: bool = false,
    kimpanel_disabled: bool = false,
    fcitx_online: bool = false,
    slimmed: bool = false,
    issue: Issue = .none,

    pub fn overlayAllowed(r: Report) bool {
        return r.compositor_supported and r.caret_patch_ready;
    }

    pub fn overlayRunnable(r: Report) bool {
        return !r.kimpanel_disabled;
    }

    pub fn canEnableManually(r: Report) bool {
        return !r.kimpanel_disabled;
    }
};

/// Resolve the live Hyprland socket1 path when `override_path` is empty.
fn hyprSocketPath(buf: *[512]u8, override_path: []const u8) ?[]const u8 {
    if (override_path.len > 0) return override_path;
    const sig = proc.env("HYPRLAND_INSTANCE_SIGNATURE", "");
    const rt = proc.env("XDG_RUNTIME_DIR", "");
    if (sig.len == 0 or rt.len == 0) return null;
    return std.fmt.bufPrint(buf, "{s}/hypr/{s}/.socket.sock", .{ rt, sig }) catch null;
}

/// Resolve the live umbriel socket path when `override_path` is empty.
fn umbrielSocketPath(override_path: []const u8) ?[]const u8 {
    if (override_path.len > 0) return override_path;
    const p = proc.env("UMBRIEL_SOCKET", "");
    return if (p.len > 0) p else null;
}

/// Validate a plain Hyprland `imecursor` reply (`"<0|1|2>,x,y,w,h[,monitor]"`).
pub fn isValidHyprImeCursorReply(raw: []const u8) bool {
    const line = std.mem.trim(u8, raw, " \t\r\n");
    if (line.len < 3) return false;
    if (line[0] != '0' and line[0] != '1' and line[0] != '2') return false;
    return line[1] == ',';
}

/// Validate an umbriel `{"cmd":"ime-cursor"}` JSON reply.
pub fn isValidUmbrielImeCursorReply(raw: []const u8) bool {
    const Ok = struct {
        ok: ?struct { valid: bool = false } = null,
    };
    var buf: [512]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const opts = std.json.ParseOptions{
        .ignore_unknown_fields = true,
        .allocate = .alloc_if_needed,
    };
    const parsed = std.json.parseFromSliceLeaky(Ok, fba.allocator(), raw, opts) catch return false;
    return parsed.ok != null;
}

/// Probe whether the running compositor exposes IME caret geometry over IPC.
pub fn probeCaretSupport(driver: api.DriverId, comp_sock: []const u8) bool {
    if (!api.imeCaretIpc(driver)) return false;
    var reply: [512]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&reply);
    switch (driver) {
        .hyprland => {
            var pbuf: [512]u8 = undefined;
            const p = hyprSocketPath(&pbuf, comp_sock) orelse return false;
            const raw = sock.request(fba.allocator(), p, .{ "imecursor", "" }) catch return false;
            return isValidHyprImeCursorReply(raw);
        },
        .umbriel => {
            const p = umbrielSocketPath(comp_sock) orelse return false;
            const raw = jsonl.request(
                fba.allocator(), p, "{\"cmd\":\"ime-cursor\"}",
            ) catch return false;
            return isValidUmbrielImeCursorReply(raw);
        },
        else => return false,
    }
}

/// True when `kimpanel` appears under `[Behavior/DisabledAddons]` in Fcitx5 config.
pub fn isKimpanelDisabled(dir_override: ?[]const u8) bool {
    var db: [512]u8 = undefined;
    const base = dir_override orelse (files.configSubdir(&db, "fcitx5") orelse return false);
    var cb: [540]u8 = undefined;
    const cfg_p = std.fmt.bufPrintSentinel(&cb, "{s}/config", .{base}, 0) catch return false;
    const rc = linux.open(cfg_p.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var buf: [4096]u8 = undefined;
    const n = linux.read(fd, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS or n == 0) return false;
    var in_disabled = false;
    var lines = std.mem.splitScalar(u8, buf[0..n], '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;
        if (line[0] == '[') {
            in_disabled = std.mem.eql(u8, line, "[Behavior/DisabledAddons]");
            continue;
        }
        if (!in_disabled) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const val = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.mem.eql(u8, val, "kimpanel")) return true;
    }
    return false;
}

/// Run the full prerequisite check before displaying state or enabling the overlay.
pub fn check(
    driver: api.DriverId,
    comp_sock: []const u8,
    fcitx_online: bool,
    fcitx_dir_override: ?[]const u8,
) Report {
    const supported = api.imeCaretIpc(driver);
    const patch_ready = if (supported) probeCaretSupport(driver, comp_sock) else false;
    const kp_disabled = isKimpanelDisabled(fcitx_dir_override);
    const slimmed = kimpanel.isFcitxConfigSlimmed(fcitx_dir_override);
    const issue: Issue = if (!supported)
        .no_compositor_caret
    else if (!patch_ready)
        .missing_caret_patch
    else if (kp_disabled)
        .kimpanel_disabled
    else if (!fcitx_online)
        .fcitx_offline
    else
        .none;

    return .{
        .driver = driver,
        .compositor_supported = supported,
        .caret_patch_ready = patch_ready,
        .kimpanel_disabled = kp_disabled,
        .fcitx_online = fcitx_online,
        .slimmed = slimmed,
        .issue = issue,
    };
}

test "caret reply validators distinguish patched compositors from unpatched ones" {
    try std.testing.expect(isValidHyprImeCursorReply("0,0,0,0,0,"));
    try std.testing.expect(isValidHyprImeCursorReply("1,640,420,2,18,DP-1\n"));
    try std.testing.expect(!isValidHyprImeCursorReply("unknown request"));
    try std.testing.expect(!isValidHyprImeCursorReply("9,0,0,0,0"));

    try std.testing.expect(isValidUmbrielImeCursorReply(
        "{\"ok\":{\"valid\":false,\"exact\":false," ++
            "\"x\":0,\"y\":0,\"w\":0,\"h\":0,\"output\":\"\"}}",
    ));
    try std.testing.expect(!isValidUmbrielImeCursorReply(
        "{\"err\":\"unknown command: ime-cursor\"}",
    ));
}

test "check detects unsupported compositors and disabled kimpanel config" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const base = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];

    const niri_rep = check(.niri, "", true, base);
    try std.testing.expectEqual(Issue.no_compositor_caret, niri_rep.issue);
    try std.testing.expect(!niri_rep.overlayAllowed());
    try std.testing.expect(niri_rep.overlayRunnable());
    try std.testing.expect(niri_rep.canEnableManually());

    const cosmic_rep = check(.cosmic, "", true, base);
    try std.testing.expectEqual(Issue.no_compositor_caret, cosmic_rep.issue);

    // DisabledAddons containing kimpanel is detected accurately.
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "config",
        .data = "[Behavior]\n[Behavior/DisabledAddons]\n0=kimpanel\n",
    });
    try std.testing.expect(isKimpanelDisabled(base));
}
