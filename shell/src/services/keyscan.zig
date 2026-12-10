// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Keybinding scan and provisioning for the onboarding guide: the shell side.
//!
//! scan() calls the scan of the active compositor driver on the file that
//! the running compositor reads (read-only, never writes it): the path of
//! the command line (-c or --config), else the default user file.
//! provisionIfFresh() runs at the startup: it
//! writes the canonical configuration when the file is missing, and merges
//! the Calico keys into the stock file of a fresh compositor install (after a
//! backup). provisionOver() is the button of the guide: it merges the Calico
//! keys into the file of the user (after a backup). Both write only the
//! default user file. The scan result feeds the cards and the status banner
//! of the guide.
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
    /// The Calico keys were merged into the configuration file after a
    /// backup (*.calico-backup).
    merged,
    /// The compositor configuration exists; the shell only reads it.
    user_config,
    /// The driver of this session has no scan/provisioning support.
    unsupported,
};

/// The result of the startup provisioning of this session.
pub var startup: ProvisionState = .unknown;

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
    var root = userPath(a, drv, home);
    var explicit = false;
    if (compositor(a, drv)) |run| {
        if (run.config_path.len > 0) {
            root = run.config_path;
            explicit = true;
        }
    }
    if (root.len == 0) return .{};
    var result: Scan = .{};
    switch (drv) {
        .hyprland => {
            if (comp.built.hyprland) result = comp.hyprland.keys.scan(a, home, root);
        },
        .niri => {
            if (comp.built.niri) result = comp.niri.keys.scan(a, home, root);
        },
        else => {},
    }
    result.explicit_config = explicit;
    return result;
}

/// True when the driver has scan/provisioning support.
pub fn supported(drv: comp.DriverId) bool {
    return switch (drv) {
        .hyprland => comp.built.hyprland,
        .niri => comp.built.niri,
        else => false,
    };
}

/// Write the canonical configuration when the compositor has none yet, or
/// merge the Calico keys into the stock file of the running compositor.
/// Nothing is written when the compositor reads a configuration path from
/// its command line. Returns the provisioning state of the session.
pub fn provisionIfFresh(a: std.mem.Allocator, drv: comp.DriverId, exe: []const u8) ProvisionState {
    if (!supported(drv)) return .unsupported;
    const home = configHome(a);
    if (home.len == 0) return .unsupported;
    const rel = userRel(drv);
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&pbuf, "{s}/{s}", .{ home, rel }) catch return .unsupported;
    const running = compositor(a, drv);
    if (running) |run| if (run.config_path.len > 0) return .user_config;
    if (!keybinds.fileExists(path)) {
        const content = canonical(a, drv, exe);
        if (content.len == 0) return .unsupported;
        // The configuration directory may not exist yet on a fresh install.
        var dbuf: [std.fs.max_path_bytes]u8 = undefined;
        const dir = std.fmt.bufPrint(&dbuf, "{s}/{s}", .{ home, dirOf(rel) }) catch return .unsupported;
        _ = files.makePath(dir);
        return switch (keybinds.provisionIfFresh(path, content)) {
            .provisioned => .provisioned,
            .user_config => .user_config,
            .failed => .unsupported,
        };
    }
    const found = running orelse return .user_config;
    const text = files.readPath(a, path, 1 << 20) orelse return .user_config;
    if (!isStock(drv, text, found.program)) return .user_config;
    const merged = merge(a, drv, text, exe);
    if (merged.len == 0) return .user_config;
    return if (keybinds.provisionOver(path, merged)) .merged else .unsupported;
}

/// Merge the Calico keys into the user file after a backup. Only the explicit
/// button of the guide calls this function. Returns false when the
/// compositor reads another file (its command line has a configuration
/// path), when the file does not parse, or when the write fails.
pub fn provisionOver(a: std.mem.Allocator, drv: comp.DriverId, exe: []const u8) bool {
    if (!supported(drv)) return false;
    const found = scan(a, drv);
    if (found.explicit_config or found.parse_error) return false;
    const home = configHome(a);
    if (home.len == 0) return false;
    const rel = userRel(drv);
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&pbuf, "{s}/{s}", .{ home, rel }) catch return false;
    const content = if (files.readPath(a, path, 1 << 20)) |text| merge(a, drv, text, exe) else canonical(a, drv, exe);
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

/// The absolute path of the default user file of the driver, in `a`.
fn userPath(a: std.mem.Allocator, drv: comp.DriverId, home: []const u8) []const u8 {
    const rel = userRel(drv);
    if (rel.len == 0) return "";
    return std.fmt.allocPrint(a, "{s}/{s}", .{ home, rel }) catch "";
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

fn merge(a: std.mem.Allocator, drv: comp.DriverId, text: []const u8, exe: []const u8) []const u8 {
    switch (drv) {
        .hyprland => {
            if (comp.built.hyprland) return comp.hyprland.keys.mergeConfig(a, text, exe);
        },
        .niri => {
            if (comp.built.niri) return comp.niri.keys.mergeConfig(a, text, exe);
        },
        else => {},
    }
    return "";
}

fn compositor(a: std.mem.Allocator, drv: comp.DriverId) ?keybinds.Compositor {
    switch (drv) {
        .hyprland => {
            if (comp.built.hyprland) return comp.hyprland.keys.compositor(a);
        },
        .niri => {
            if (comp.built.niri) return comp.niri.keys.compositor(a);
        },
        else => {},
    }
    return null;
}

fn isStock(drv: comp.DriverId, text: []const u8, program: []const u8) bool {
    switch (drv) {
        .hyprland => {
            if (comp.built.hyprland) return comp.hyprland.keys.isStock(text, program);
        },
        .niri => {
            if (comp.built.niri) return comp.niri.keys.isStock(text, program);
        },
        else => {},
    }
    return false;
}
