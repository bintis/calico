// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The niri compositor driver of calico-shell. This file is the root of
//! the module "compositor_niri" (see shell/build.zig). The driver uses
//! the shell only through the compositor SDK: `@import("shell").sdk`.
//! - ipc.zig: the event stream, the model, the snapshot and the verbs.
//! - appearance.zig: the appearance settings as a KDL file for niri.
//! - calico.kdl: a sample of niri configuration for the shell.
//! The file plugin.toml in this directory is the switch of the driver.
pub const ipc = @import("ipc.zig");
pub const appearance = @import("appearance.zig");
pub const keys = @import("keys.zig");

/// Driver contract: the driver type in the `Driver` union of the SDK.
pub const Driver = ipc.Niri;

test {
    _ = ipc;
    _ = appearance;
    _ = keys;
}
