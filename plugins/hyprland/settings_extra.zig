// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The settings contributions of the Hyprland driver (docs/compositors.md,
//! "Settings contributions"). The settings program calls a function of this
//! file by its name when Hyprland is the active driver. The settings program
//! has no driver instance: each function uses the request socket directly.
const std = @import("std");
const st = @import("shell").settings;
const ipc = @import("ipc.zig");
const lua = @import("lua.zig");
const rules = @import("rules.zig");

const i18n = st.i18n;
const widgets = st.widgets;
const App = st.app.App;
const Form = st.widgets.Form;
const Rect = st.ui.Rect;
const cid = st.app.controlId;
const chb = st.app.choiceBase;

/// The Shortcuts page: the editor of the Lua key bindings.
pub const keys = @import("settings_keys.zig");
pub const drawShortcuts = keys.draw;

/// All monitors (also the disabled ones) and the open windows.
pub const monitors = ipc.queryMonitorsAll;
pub const clients = ipc.queryClients;

/// Find the request socket of the session. Called when the driver becomes active.
pub fn start(a: *App) void {
    const runtime = st.proc.env("XDG_RUNTIME_DIR", "/tmp");
    const signature = st.proc.env("HYPRLAND_INSTANCE_SIGNATURE", "");
    if (ipc.socketPath(&a.comp_sock.bytes, runtime, signature)) |path| {
        a.comp_sock.len = @intCast(path.len);
    }
}

/// Read the primary monitor and the state of the startup hook.
pub fn refresh(a: *App) void {
    _ = a.mon_arena.reset(.retain_capacity);
    const list = ipc.queryMonitors(a.mon_arena.allocator(), a.comp_sock.slice());
    a.primary_mon = lua.primaryMonitor(list);
    a.hypr_hooked = lua.isHooked(a.gpa, a.config_home.slice());
}

/// Write hyprland.lua and evaluate it in the running Hyprland.
pub fn apply(a: *App) void {
    refresh(a);
    const ch = a.config_home.slice();
    const ok = lua.syncAndEval(a.gpa, ch, a.comp_sock.slice(), a.model.cfg, a.primary_mon);
    a.hypr_hooked = lua.isHooked(a.gpa, ch);
    a.hypr_status.set(if (ok)
        i18n.t("settings.app.hypr_applied")
    else
        i18n.t("settings.app.hypr_no_socket"));
}

/// Window rules: the settings program wrote window-rules.lua at path.
/// Evaluate the file in the running Hyprland. False when that failed.
pub fn rulesWritten(a: *App, path: []const u8) bool {
    var tmp: std.heap.ArenaAllocator = .init(a.gpa);
    defer tmp.deinit();
    // A hyprland.lua from an older version does not load the rule file.
    if (!rules.included(tmp.allocator(), a.config_home.slice())) apply(a);
    return rules.eval(a.gpa, a.comp_sock.slice(), path);
}

/// Focus the window of the settings program.
pub fn focusSelf(a: *App) void {
    ipc.focusByAppId(a.comp_sock.slice(), "com.calico.Settings");
}

/// A click on a control of the rows of `drawExtra`.
pub fn control(a: *App, ctrl: st.app.Control) void {
    switch (ctrl) {
        .hypr_hook => {
            a.hypr_hooked = lua.ensureHook(a.gpa, a.config_home.slice());
            a.hypr_status.set(if (a.hypr_hooked)
                i18n.t("settings.app.hypr_hooked")
            else
                i18n.t("settings.app.hypr_not_found"));
        },
        .hypr_open => {
            apply(a);
            var tmp: std.heap.ArenaAllocator = .init(a.gpa);
            defer tmp.deinit();
            if (lua.luaPath(tmp.allocator(), a.config_home.slice())) |lp| {
                _ = st.proc.launch(&.{ "xdg-open", lp });
            }
        },
        else => {},
    }
}

/// The rows that only Hyprland has. The shell draws them at the end of the
/// compositor page: the tile algorithm, the blur variant, the genie effect,
/// hymission and the Lua configuration file.
pub fn drawExtra(a: *App, f: *Form) void {
    const ui = f.ui;
    const hc = a.model.cfg.hyprland;
    f.section("Hyprland");
    _ = f.card(8 * widgets.row_h);
    const tk = [_][]const u8{ "Dwindle", "Master" };
    f.segRow(
        chb(.tile_kind),
        i18n.t("system.hypr.tile_algorithm"),
        "",
        &tk,
        @intFromEnum(hc.tile_layout),
    );
    f.toggleRow(
        cid(.hypr_preserve_split),
        i18n.t("system.hypr.preserve_split"),
        "",
        hc.preserve_split,
    );
    const bv = [_][]const u8{
        i18n.t("system.hypr.blur_acrylic"),
        i18n.t("system.hypr.blur_standard"),
    };
    f.segRow(
        chb(.blur_variant),
        i18n.t("system.hypr.blur_variant"),
        "",
        &bv,
        @intFromEnum(hc.blur_variant),
    );
    f.toggleRow(cid(.hypr_genie), i18n.t("system.hypr.genie"), "", hc.genie_effect);
    const gt = [_][]const u8{ i18n.t("system.hypr.genie_dock"), i18n.t("system.hypr.genie_bar") };
    f.segRowR(
        chb(.genie_target),
        i18n.t("system.hypr.genie_target"),
        "",
        200,
        &gt,
        @intFromEnum(hc.genie_target),
    );
    f.toggleRow(cid(.hypr_hymission), i18n.t("system.hypr.hymission"), "", hc.hymission_enabled);
    var pbuf: [256]u8 = undefined;
    const lp = std.fmt.bufPrint(&pbuf, "~/.config/{s}/{s}", .{
        st.config.dir_name, lua.lua_file_name,
    }) catch "hyprland.lua";
    const lsub = if (a.hypr_status.len > 0) a.hypr_status.slice() else lp;
    const lr = f.rowR(i18n.t("system.hypr.lua_config"), lsub, 190);
    const open_b = widgets.pill(ui, cid(.hypr_open), lr, i18n.t("system.common.open"), false);
    const ar: Rect = .{ .x = lr.x, .y = lr.y, .w = lr.w - open_b.w - 8, .h = lr.h };
    _ = widgets.pill(ui, cid(.hypr_apply), ar, i18n.t("system.hypr.apply"), true);
    const hsub = if (a.hypr_hooked)
        i18n.t("system.hypr.hooked")
    else
        i18n.t("system.hypr.not_hooked");
    const hr = f.rowR(i18n.t("system.hypr.autoload"), hsub, 108);
    const hlbl = if (a.hypr_hooked) i18n.t("system.hypr.hooked") else i18n.t("system.hypr.hook");
    _ = widgets.pill(ui, cid(.hypr_hook), hr, hlbl, !a.hypr_hooked);
}
