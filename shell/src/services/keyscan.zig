// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Keybinding scan and provisioning for the onboarding guide: the shell side.
//!
//! scan() calls the scan of the active compositor driver (read-only, never
//! writes the user configuration). provision() writes the canonical
//! configuration through keybinds.provisionIfFresh / provisionOver. The scan
//! result feeds the cards and the status banner of the guide.
const std = @import("std");
const keybinds = @import("../core/keybinds.zig");
const comp = @import("../compositor/api.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");

pub const Scan = keybinds.Scan;
pub const Action = keybinds.Action;

/// The provisioning state of the session.
pub const ProvisionState = enum {
    /// The scan has not run yet.
    unknown,
    /// No compositor configuration: the canonical one was written.
    provisioned,
    /// The compositor configuration exists; the shell only reads it.
    user_config,
    /// The driver of this session has no scan/provisioning support.
    unsupported,
};

/// The absolute path of $XDG_CONFIG_HOME (or $HOME/.config), in `a`.
pub fn configHome(a: std.mem.Allocator) []const u8 {
    const xdg = proc.env("XDG_CONFIG_HOME", "");
    if (xdg.len > 0) return a.dupe(u8, xdg) catch "";
    const home = proc.env("HOME", "");
    if (home.len == 0) return "";
    return std.fmt.allocPrint(a, "{s}/.config", .{home}) catch "";
}

/// Scan the keybindings of the active compositor. All memory lives in `a`
/// (use an arena). An unsupported driver gives an empty Scan.
pub fn scan(a: std.mem.Allocator, drv: comp.DriverId) Scan {
    const home = configHome(a);
    if (home.len == 0) return .{};
    switch (drv) {
        .hyprland => {
            if (comp.built.hyprland) return comp.hyprland.keys.scan(a, home);
        },
        .niri => {
            if (comp.built.niri) return comp.niri.keys.scan(a, home);
        },
        else => {},
    }
    return .{};
}

/// True when the driver has scan/provisioning support.
pub fn supported(drv: comp.DriverId) bool {
    return switch (drv) {
        .hyprland => comp.built.hyprland,
        .niri => comp.built.niri,
        else => false,
    };
}

/// Write the canonical configuration when the compositor has none yet.
/// Returns the provisioning state of the session after the call.
pub fn provisionIfFresh(a: std.mem.Allocator, drv: comp.DriverId, exe: []const u8) ProvisionState {
    if (!supported(drv)) return .unsupported;
    const home = configHome(a);
    if (home.len == 0) return .unsupported;
    const rel = userRel(drv);
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&pbuf, "{s}/{s}", .{ home, rel }) catch return .unsupported;
    const content = canonical(a, drv, exe);
    if (content.len == 0) return .unsupported;
    // The configuration directory may not exist yet on a fresh install.
    var dbuf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = std.fmt.bufPrint(&dbuf, "{s}/{s}", .{ home, dirOf(rel) }) catch return .unsupported;
    if (!keybinds.fileExists(path)) _ = files.makePath(dir);
    return switch (keybinds.provisionIfFresh(path, content)) {
        .provisioned => .provisioned,
        .user_config => .user_config,
        .failed => .unsupported,
    };
}

/// Write the canonical configuration over the user file after a backup. Only
/// the explicit button of the guide calls this function.
pub fn provisionOver(a: std.mem.Allocator, drv: comp.DriverId, exe: []const u8) bool {
    if (!supported(drv)) return false;
    const home = configHome(a);
    if (home.len == 0) return false;
    const rel = userRel(drv);
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&pbuf, "{s}/{s}", .{ home, rel }) catch return false;
    const content = canonical(a, drv, exe);
    if (content.len == 0) return false;
    var dbuf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = std.fmt.bufPrint(&dbuf, "{s}/{s}", .{ home, dirOf(rel) }) catch return false;
    if (!keybinds.fileExists(path)) _ = files.makePath(dir);
    return keybinds.provisionOver(path, content);
}

fn dirOf(rel: []const u8) []const u8 {
    const slash = std.mem.lastIndexOfScalar(u8, rel, '/') orelse return rel;
    return rel[0..slash];
}

fn userRel(drv: comp.DriverId) []const u8 {
    switch (drv) {
        .hyprland => {
            if (comp.built.hyprland) return comp.hyprland.keys.user_rel;
        },
        .niri => {
            if (comp.built.niri) return comp.niri.keys.user_rel;
        },
        else => {},
    }
    return "";
}

fn canonical(a: std.mem.Allocator, drv: comp.DriverId, exe: []const u8) []const u8 {
    switch (drv) {
        .hyprland => {
            if (comp.built.hyprland) return comp.hyprland.keys.canonicalConfig(a, exe);
        },
        .niri => {
            if (comp.built.niri) return comp.niri.keys.canonicalConfig(a, exe);
        },
        else => {},
    }
    return "";
}
