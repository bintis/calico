// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The capability gate of the settings program (docs/compositors.md). The
//! settings program has no driver instance. It reads the compositor of the
//! session (`detect`), the plugin switch of the driver and the capability
//! table (`caps`). A page or a row that the compositor does not support is
//! not shown. A driver contributes settings code in the declaration
//! `settings` of its module (plugins/<id>/driver.zig). This file calls a
//! contribution of the active driver by its name.
const std = @import("std");
const api = @import("../compositor/api.zig");
const provider = @import("../services/compositor_provider.zig");
const model_mod = @import("model.zig");
const app_mod = @import("app.zig");
const wlr = @import("wlr_outputs.zig");
const pages_display = @import("pages_display.zig");

const App = app_mod.App;
const Page = model_mod.Page;

/// The shell modules for a contribution: `@import("shell").settings`.
pub const app = app_mod;
pub const model = model_mod;
pub const widgets = @import("widgets.zig");
pub const pages_sys = @import("pages_sys.zig");
pub const theme = @import("../theme.zig");
pub const ui = @import("../ui/ui.zig");
pub const i18n = @import("../core/i18n.zig");
pub const config = api.config;
pub const files = api.files;
pub const proc = api.proc;
pub const c = @import("c");

/// The active driver. `.none`: the compositor has no driver in this build,
/// or the plugin of the driver is off.
pub var id: api.DriverId = .none;
/// The capabilities of the active driver.
pub var caps: api.Caps = .{};

/// Read the active driver again from the environment and the plugin list.
pub fn update(a: *App) void {
    const list = a.plugins_list[0..a.plugins_n];
    const old = id;
    id = active(provider.find(list, api.detect(api.proc.env)));
    caps = api.caps(id);
    model_mod.compositor_name.set("");
    for (list) |*p| {
        if (id != .none and p.driver == id) model_mod.compositor_name.set(p.name.slice());
    }
    if (id != old) call("start", .{a});
}

/// `want`, or `.none` when this build has no driver for `want`.
fn active(want: api.DriverId) api.DriverId {
    return switch (want) {
        inline else => |d| if (@hasDecl(api.Module(d), "Driver")) d else .none,
    };
}

/// False for a page that the active driver does not support.
pub fn shows(p: Page) bool {
    return switch (p) {
        .compositor => caps.layouts or caps.appearance or has("drawExtra"),
        .workspaces => caps.ws_fixed,
        .displays => caps.outputs_config,
        .shortcuts => has("drawShortcuts"),
        .window_rules => caps.rules and ruleCaps() != null,
        else => true,
    };
}

/// True when the active driver applies the appearance row `k`.
pub fn applies(k: api.AppearanceKey) bool {
    return caps.appearance_keys.contains(k);
}

/// Draw the caption `title` and a card for the rows of `keys` that the driver applies,
/// plus `extra` rows without a key. False and nothing drawn when no row is left.
pub fn card(f: *widgets.Form, title: []const u8, ks: []const api.AppearanceKey, n0: usize) bool {
    var n = n0;
    for (ks) |k| n += @intFromBool(applies(k));
    if (n == 0) return false;
    f.section(title);
    _ = f.card(@as(f32, @floatFromInt(n)) * widgets.row_h);
    return true;
}

/// The page with the name `name`, or null (no page, or the page is not shown).
pub fn page(name: []const u8) ?Page {
    const p = model_mod.parsePageArg(name) orelse return null;
    return if (shows(p)) p else null;
}

/// The settings contributions of the driver `d`, or an empty struct.
fn Settings(comptime d: api.DriverId) type {
    const M = api.Module(d);
    return if (@hasDecl(M, "settings")) M.settings else struct {};
}

/// The Window Rules page (pages_rules.zig). app.zig calls it through this file.
pub const rules = @import("pages_rules.zig");

/// The window rule module of the driver `d` (plugins/<id>/rules.zig), or an
/// empty struct (docs/compositors.md, "Window rules").
fn Rules(comptime d: api.DriverId) type {
    const M = api.Module(d);
    return if (@hasDecl(M, "rules")) M.rules else struct {};
}

/// The rule fields that the active driver renders, or null when the driver
/// has no rule renderer.
pub fn ruleCaps() ?api.RuleCaps {
    return switch (id) {
        inline else => |d| if (@hasDecl(Rules(d), "render")) Rules(d).caps else null,
    };
}

/// Render the window rules with the active driver. Write the result to the
/// rule file of the driver in one atomic step. Then call the contribution
/// `rulesWritten`. False when a step failed.
pub fn applyRules(a: *App, list: []const api.rules.Rule) bool {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = renderRules(id, a.gpa, a.config_home.slice(), list, &pbuf) orelse return false;
    switch (id) {
        inline else => |d| {
            const S = Settings(d);
            return if (@hasDecl(S, "rulesWritten")) S.rulesWritten(a, path) else true;
        },
    }
}

/// Render the rules with driver d into its rule file (also for calicoctl).
/// Returns the path of the file in pbuf, or null when a step failed.
pub fn renderRules(
    d: api.DriverId,
    gpa: std.mem.Allocator,
    home: []const u8,
    list: []const api.rules.Rule,
    pbuf: []u8,
) ?[]const u8 {
    switch (d) {
        inline else => |cd| {
            const R = Rules(cd);
            if (!@hasDecl(R, "render")) return null;
            var tmp: std.heap.ArenaAllocator = .init(gpa);
            defer tmp.deinit();
            const ta = tmp.allocator();
            const dir = api.files.joinZ(ta, &.{ home, api.config.dir_name }) orelse return null;
            const path = std.fmt.bufPrint(pbuf, "{s}/{s}", .{ dir, R.file_name }) catch return null;
            var buf: [api.rules.render_cap]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buf);
            R.render(list, &w) catch return null;
            if (!api.hook.sync(dir, path, w.buffered())) return null;
            return path;
        },
    }
}

/// True when this build has a driver with `outputs_config` and without the
/// contribution `monitors`. Without one, the build does not compile wlr_outputs.zig.
const wlr_built = for (std.enums.values(api.DriverId)) |d| {
    const built = @hasDecl(api.Module(d), "Driver");
    if (built and api.caps(d).outputs_config and !@hasDecl(Settings(d), "monitors")) break true;
} else false;

/// True when the settings program configures the outputs itself through
/// wlr-output-management (docs/compositors.md, "Display configuration").
pub fn wlrOutputs() bool {
    return wlr_built and caps.outputs_config and !has("monitors");
}

/// True when the active driver has the contribution `name`.
pub fn has(comptime name: []const u8) bool {
    return switch (id) {
        inline else => |d| @hasDecl(Settings(d), name),
    };
}

/// Call the contribution `name` of the active driver: `call("apply", .{a})`.
/// Without the contribution, nothing occurs.
pub fn call(comptime name: []const u8, args: anytype) void {
    switch (id) {
        inline else => |d| {
            const S = Settings(d);
            if (@hasDecl(S, name)) @call(.auto, @field(S, name), args);
        },
    }
    // The shared client applies the Displays page for a driver without own code.
    if (comptime wlr_built and std.mem.eql(u8, name, "apply")) {
        if (wlrOutputs()) pages_display.applyOutputs(args[0]);
    }
}

/// All monitors of the compositor (also the disabled ones), in the arena `a`.
pub fn monitors(a: std.mem.Allocator, sock: []const u8) []const api.Monitor {
    switch (id) {
        inline else => |d| {
            const S = Settings(d);
            if (@hasDecl(S, "monitors")) return S.monitors(a, sock);
        },
    }
    if (comptime wlr_built) if (wlrOutputs()) return wlr.monitors(a);
    return &.{};
}

/// The open windows of the compositor, in the arena `a`.
pub fn clients(a: std.mem.Allocator, sock: []const u8) []const api.Client {
    switch (id) {
        inline else => |d| {
            const S = Settings(d);
            if (@hasDecl(S, "clients")) return S.clients(a, sock);
        },
    }
    return &.{};
}

/// The Shortcuts page: the declaration `settings.keys` of the driver that
/// has one. The page is shown only when this driver is active (`shows`).
pub const keys = for (std.enums.values(api.DriverId)) |d| {
    if (@hasDecl(Settings(d), "keys")) break Settings(d).keys;
} else NoKeys;

/// The Shortcuts page of a build in which no driver contributes one.
const NoKeys = struct {
    pub const Mods = struct { ctrl: bool, shift: bool, alt: bool, logo: bool };
    pub const State = struct {
        pub fn load(_: *State, _: std.mem.Allocator, _: []const u8) void {}
        pub fn deinit(_: *State) void {}
    };
    pub fn fieldText(_: *App, _: pages_sys.Field) []const u8 {
        return "";
    }
    pub fn commitField(_: *App, _: pages_sys.Field, _: []const u8) void {}
    pub fn capture(_: *App, _: u32, _: Mods) bool {
        return false;
    }
    pub fn click(_: *App, _: u32) bool {
        return false;
    }
};

test "a page without its capability is not shown" {
    const old_id = id;
    const old_caps = caps;
    defer id = old_id;
    defer caps = old_caps;
    id = .none;
    caps = api.caps(.none);
    for ([_]Page{ .compositor, .workspaces, .displays, .shortcuts, .window_rules }) |p| {
        try std.testing.expect(!shows(p));
    }
    try std.testing.expect(shows(.appearance) and shows(.plugins));
    try std.testing.expect(page("hyprland") == null and page("plugins") == .plugins);
    caps = api.caps(.niri);
    try std.testing.expect(!shows(.workspaces) and shows(.displays));
    caps = api.caps(.hyprland);
    try std.testing.expect(shows(.compositor) and shows(.workspaces) and shows(.displays));
    try std.testing.expectEqual(Page.compositor, page("hyprland").?);
    try std.testing.expectEqual(api.DriverId.none, active(.none));
    try std.testing.expectEqual(api.built.hyprland, active(.hyprland) == .hyprland);
    // The Window Rules page needs the capability and a rule renderer.
    try std.testing.expect(!shows(.window_rules));
    id = active(.hyprland);
    try std.testing.expectEqual(api.built.hyprland, shows(.window_rules));
}

test "a row that the driver does not apply is hidden" {
    const old_caps = caps;
    defer caps = old_caps;
    caps = api.caps(.hyprland);
    for (std.enums.values(api.AppearanceKey)) |k| try std.testing.expect(applies(k));
    caps = api.caps(.cosmic);
    try std.testing.expect(applies(.gaps_in) and !applies(.blur) and !applies(.focus_on_click));
    caps = api.caps(.umbriel);
    try std.testing.expect(applies(.blur_noise) and !applies(.blur_vibrancy) and !applies(.snap));
    caps = api.caps(.none);
    try std.testing.expect(!applies(.gaps_in));
}
