// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The internal modules of the shell for programs that compile beside the
//! shell binary (plugins/taskmgr). A plugin binary imports this file as the
//! module "shell" and uses the same module instances as the shell: types
//! (Ui, Window, Loop) stay identical in both. The compositor drivers are
//! not part of this surface; they speak through compositor/api.zig. A plugin
//! can send one request with the socket helpers `sock` and `jsonl`.
pub const log = @import("core/log.zig");
pub const memory = @import("core/memory.zig");
pub const loop = @import("core/loop.zig");
pub const timer = @import("core/timer.zig");
pub const config = @import("core/config.zig");
pub const files = @import("core/files.zig");
pub const proc = @import("core/proc.zig");
pub const i18n = @import("core/i18n.zig");
pub const clock = @import("core/clock.zig");
pub const textinput = @import("core/textinput.zig");
pub const sock = @import("compositor/sock.zig");
pub const jsonl = @import("compositor/jsonl.zig");
pub const theme = @import("theme.zig");
pub const ui = @import("ui/ui.zig");
pub const vlist = @import("ui/vlist.zig");
pub const apps = @import("services/apps.zig");
pub const appicons = @import("services/appicons.zig");
pub const wallpaper = @import("services/wallpaper.zig");
pub const window = @import("settings/window.zig");
pub const stats = @import("center/stats.zig");
pub const devices = @import("center/devices.zig");
pub const sysmon = @import("services/sysmon.zig");
