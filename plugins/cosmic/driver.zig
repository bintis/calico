// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The cosmic-comp compositor driver of calico-shell. This file is the root of
//! the module "compositor_cosmic" (see shell/build.zig). The driver uses the
//! shell only through the compositor SDK: `@import("shell").sdk`.
//! - wl.zig: the Wayland protocols, the snapshot and the verbs.
//! - appearance.zig, ron.zig: the appearance push to cosmic-config.
//! - cosmic_test.zig: the tests.
//! The file plugin.toml in this directory is the switch of the driver.
//! The file system_actions.ron is an example for the shortcuts of COSMIC.

pub const wl = @import("wl.zig");

/// Driver contract: the driver type in the `Driver` union of the SDK.
pub const Driver = wl.Cosmic;

/// The settings contributions (docs/compositors.md, "Settings contributions").
pub const settings = struct {
    const App = @import("shell").settings.app.App;

    /// Write the appearance and tiling values of the Compositor page to cosmic-config.
    pub fn apply(a: *App) void {
        const home = a.config_home.slice();
        _ = appearance.pushEnv(home, a.model.cfg.hyprland);
        _ = appearance.pushTilingEnv(home, a.model.cfg.tiling.mode != .float, false);
    }
};

const appearance = @import("appearance.zig");

test {
    _ = wl;
    _ = appearance;
    _ = @import("ron.zig");
    _ = @import("cosmic_test.zig");
}
