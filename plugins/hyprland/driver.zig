// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The Hyprland compositor driver of calico-shell. This file is the root of
//! the module "compositor_hyprland" (see shell/build.zig). The driver uses
//! the shell only through the compositor SDK: `@import("shell").sdk`.
//! - ipc.zig: the two sockets, the snapshot and the verbs.
//! - lua.zig: the generated file hyprland.lua.
//! - binds.zig: the key bindings.
//! - rules.zig: the window rules (file window-rules.lua).
//! - settings_extra.zig, settings_keys.zig: the rows and the Shortcuts page of
//!   the settings program.
//! The file plugin.toml in this directory is the switch of the driver.

pub const ipc = @import("ipc.zig");
pub const lua = @import("lua.zig");
pub const binds = @import("binds.zig");
pub const keys = @import("keys.zig");
pub const rules = @import("rules.zig");
/// Driver contract: the settings contributions (see settings_extra.zig).
pub const settings = @import("settings_extra.zig");

/// Driver contract: the driver type in the `Driver` union of the SDK.
pub const Driver = ipc.Hypr;

test {
    _ = ipc;
    _ = lua;
    _ = binds;
    _ = keys;
    _ = rules;
    _ = settings;
    _ = settings.keys;
    _ = @import("hypr_test.zig");
}
