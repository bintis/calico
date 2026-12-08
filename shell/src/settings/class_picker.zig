// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The class picker of the rule pages (pages_ime_rules.zig, pages_rules.zig).
//! It shows the classes of the open windows and the names of the installed
//! apps as chips. A click on a chip gives the window class.
const std = @import("std");
const theme = @import("../theme.zig");
const config = @import("../core/config.zig");
const apps_mod = @import("../services/apps.zig");
const caps_gate = @import("caps_gate.zig");
const ui_mod = @import("../ui/ui.zig");
const widgets = @import("widgets.zig");
const app_mod = @import("app.zig");

const App = app_mod.App;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const class_cap = 96;
pub const Class = config.FixedText(class_cap);
pub const max_windows = 16;
pub const max_hits = 12;
/// One chip for each window and each hit. The hit id of chip i is base + i.
pub const max_chips = max_windows + max_hits;

/// The class suggestions.
pub const Picker = struct {
    windows: [max_windows]Class = @splat(.{}),
    window_n: usize = 0,
    /// Indexes into App.apps.list of the installed apps that match the query.
    hits: [max_hits]u16 = @splat(0),
    hit_n: usize = 0,

    /// Read the classes of the open windows from the compositor (capability `windows`).
    pub fn loadWindows(d: *Picker, gpa: std.mem.Allocator, sock: []const u8) void {
        d.window_n = 0;
        if (!caps_gate.caps.windows) return;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        for (caps_gate.clients(arena.allocator(), sock)) |cl| {
            if (d.window_n >= max_windows) break;
            if (cl.class.len == 0 or cl.class.len > class_cap) continue;
            if (d.hasWindow(cl.class)) continue;
            d.windows[d.window_n].set(cl.class);
            d.window_n += 1;
        }
    }

    fn hasWindow(d: *const Picker, class: []const u8) bool {
        for (d.windows[0..d.window_n]) |*c| {
            if (std.ascii.eqlIgnoreCase(c.slice(), class)) return true;
        }
        return false;
    }

    /// Find the installed apps that match the query text.
    pub fn find(d: *Picker, a: *App, query: []const u8) void {
        d.hit_n = 0;
        const q = std.mem.trim(u8, query, " ");
        if (q.len == 0) return;
        for (a.apps.list.items, 0..) |*app, i| {
            if (d.hit_n >= max_hits or i > std.math.maxInt(u16)) break;
            if (apps_mod.score(app.*, q) <= 0 and !containsIgnoreCase(appClass(app), q)) continue;
            if (d.hasWindow(appClass(app))) continue;
            d.hits[d.hit_n] = @intCast(i);
            d.hit_n += 1;
        }
    }

    /// The chip labels: the window classes, then the names of the apps.
    pub fn labels(d: *const Picker, a: *const App, out: *[max_chips][]const u8) []const []const u8 {
        for (d.windows[0..d.window_n], 0..) |*c, i| out[i] = c.slice();
        for (d.hits[0..d.hit_n], d.window_n..) |hi, i| out[i] = a.apps.list.items[hi].name;
        return out[0 .. d.window_n + d.hit_n];
    }

    /// The window class of chip i.
    fn classAt(d: *const Picker, a: *const App, i: usize) []const u8 {
        if (i < d.window_n) return d.windows[i].slice();
        return appClass(&a.apps.list.items[d.hits[i - d.window_n]]);
    }

    /// Draw the chips below the caption of r. The hit id of chip i is id + i.
    /// The chip of the class `sel` is on.
    pub fn draw(d: *const Picker, a: *const App, ui: *Ui, r: Rect, id: u32, sel: []const u8) void {
        var buf: [max_chips][]const u8 = undefined;
        var fl: Flow = .init(r.x, r.y + 34, r.w);
        for (d.labels(a, &buf), 0..) |l, i| {
            const on = std.ascii.eqlIgnoreCase(d.classAt(a, i), sel);
            widgets.chip(ui, id + @as(u32, @intCast(i)), fl.place(ui, l), l, on);
        }
    }

    /// The window class of the chip with the hit id, or null.
    pub fn clicked(d: *const Picker, a: *const App, id: u32, base: u32) ?[]const u8 {
        if (id < base or id >= base + d.window_n + d.hit_n) return null;
        return d.classAt(a, id - base);
    }
};

/// The window class of an installed app: StartupWMClass, else the id
/// without ".desktop" (Wayland apps use the desktop id as app id).
pub fn appClass(app: *const apps_mod.App) []const u8 {
    if (app.wm_class.len > 0) return app.wm_class;
    const sfx = ".desktop";
    const id = app.id;
    return if (std.mem.endsWith(u8, id, sfx)) id[0 .. id.len - sfx.len] else id;
}

/// Chip positions that wrap at the row width (the layout of pages_ime).
pub const Flow = struct {
    x0: f32,
    w: f32,
    x: f32,
    y: f32,

    pub fn init(x: f32, y: f32, w: f32) Flow {
        return .{ .x0 = x, .w = w, .x = x, .y = y };
    }

    pub fn place(fl: *Flow, ui: *Ui, label: []const u8) Rect {
        const tw = ui.textWidth(label, theme.footnote, .medium) + 22;
        const pw = @min(fl.w, @max(@as(f32, 64), tw));
        if (fl.x > fl.x0 and fl.x + pw > fl.x0 + fl.w) {
            fl.x = fl.x0;
            fl.y += 34;
        }
        const r: Rect = .{ .x = fl.x, .y = fl.y, .w = pw, .h = 28 };
        fl.x += pw + 6;
        return r;
    }
};

fn containsIgnoreCase(hay: []const u8, needle: []const u8) bool {
    if (needle.len > hay.len) return false;
    for (0..hay.len - needle.len + 1) |i| {
        if (std.ascii.eqlIgnoreCase(hay[i..][0..needle.len], needle)) return true;
    }
    return false;
}

/// Height of a caption and a block of chips with these labels.
pub fn chipBlockH(ui: *Ui, w: f32, labels: anytype) f32 {
    var fl: Flow = .init(0, 0, w);
    var any = false;
    for (labels) |l| {
        _ = fl.place(ui, l);
        any = true;
    }
    return 34 + (if (any) fl.y + 28 else 16) + 12;
}

pub fn caption(ui: *Ui, r: Rect, label: []const u8, hint: []const u8) void {
    const lr: Rect = .{ .x = r.x, .y = r.y + 10, .w = r.w, .h = 18 };
    ui.fitted(lr, label, theme.body, theme.text_primary, .medium, .start);
    if (hint.len == 0) return;
    const hr: Rect = .{ .x = r.x, .y = r.y + 34, .w = r.w, .h = 16 };
    ui.fitted(hr, hint, theme.footnote, theme.text_secondary, .regular, .start);
}

test "appClass prefers StartupWMClass and drops .desktop" {
    const a: apps_mod.App = .{ .id = "org.telegram.desktop.desktop", .name = "Telegram" };
    try std.testing.expectEqualStrings("org.telegram.desktop", appClass(&a));
    const b: apps_mod.App = .{
        .id = "firefox.desktop",
        .name = "Firefox",
        .wm_class = "firefox-esr",
    };
    try std.testing.expectEqualStrings("firefox-esr", appClass(&b));
}
