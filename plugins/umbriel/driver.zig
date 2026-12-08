// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The umbriel compositor driver of calico-shell. This file is the root of
//! the module "compositor_umbriel" (see shell/build.zig). The driver uses
//! the shell only through the compositor SDK: `@import("shell").sdk`.
//! - ipc.zig: the event stream, the model, the snapshot and the verbs.
//! - rules.zig: the window rules as a TOML file that umbriel includes.
//! - umbriel_test.zig: the tests.
//! The file plugin.toml in this directory is the switch of the driver.
pub const ipc = @import("ipc.zig");
pub const rules = @import("rules.zig");

/// Driver contract: the driver type in the `Driver` union of the SDK.
pub const Driver = ipc.Umbriel;

test {
    _ = ipc;
    _ = rules;
    _ = @import("appearance.zig");
    _ = @import("umbriel_test.zig");
}
