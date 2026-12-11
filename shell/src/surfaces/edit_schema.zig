// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Generic controls of the Desktop Studio (surfaces/editmode.zig) for the keys of
//! shell.toml. The list of keys comes from config.Config when the code compiles:
//! a new key of the configuration is in the Studio with no more code.
//! - bool: a toggle. ?bool and enums: a segmented control, or a stepper when
//!   there are more than 4 choices. Numbers with a range (config.num_ranges): a
//!   stepper. Colors: a palette and a hex field.
//! - Text, paths, lists (pins, monitors, widgets, orders) and optional numbers: a
//!   text field (settings/widgets.zig textFieldIn). The text is the value as in
//!   shell.toml. The parser of the file reads it (config.apply).
//! - Lists of tables (commands, IME rules, launcher pages) have no control.
//! The file holds no state. A click changes a Config; the Studio applies it.
const std = @import("std");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const ed_mod = @import("editmode.zig");
const edit_field = @import("edit_field.zig");
const texts = @import("../locales/surfaces.zig");

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Config = config.Config;

pub const id_base: u32 = 0x40000;
/// Ids of one key: 0.. are the choices or the colors, 14 is minus, 15 is plus.
pub const id_step: u32 = 16;
pub const row_h: f32 = 34;
pub const max_choices = 14;

pub const Kind = enum { toggle, tri, choice, opt_choice, int, float, color, text };

/// The text field that has the keyboard (edit_field.zig).
pub const Edit = edit_field.Field;

pub const Key = struct {
    sec: []const u8,
    name: []const u8,
    kind: Kind,
    min: f64 = 0,
    max: f64 = 0,
    /// Count of the choices. An optional value has "auto" as its first choice.
    n: u8 = 0,
};

/// Fields of Config that are not keys of the file.
const hidden = [_][]const u8{"bar.custom_layout"};

/// True for a value that a text field can edit.
fn textType(comptime T: type) bool {
    if (T == ?config.Pins or T == config.MonitorList or T == ?config.WidgetList) return true;
    return switch (@typeInfo(T)) {
        .@"struct" => @hasField(T, "bytes") and @hasDecl(T, "slice") and @hasDecl(T, "set"),
        .array => |arr| @typeInfo(arr.child) == .@"enum" or T == [16]?config.LayoutMode,
        .optional => |o| @typeInfo(o.child) == .int or @typeInfo(o.child) == .float,
        else => false,
    };
}

/// The name of a key in shell.toml. Some fields have another name.
pub fn fileKey(k: Key) []const u8 {
    if (std.mem.eql(u8, k.name, "ws_modes")) return "workspace_modes";
    return k.name;
}

fn asF64(comptime v: anytype) f64 {
    return switch (@typeInfo(@TypeOf(v))) {
        .int, .comptime_int => @floatFromInt(v),
        else => v,
    };
}

fn rangeOf(comptime sec: []const u8, comptime name: []const u8) ?[2]f64 {
    for (@typeInfo(@TypeOf(config.num_ranges)).@"struct".field_names) |sn| {
        if (!std.mem.eql(u8, sn, sec)) continue;
        for (@field(config.num_ranges, sn)) |r| {
            if (std.mem.eql(u8, r[0], name)) return .{ asF64(r[1]), asF64(r[2]) };
        }
    }
    return null;
}

fn keyOf(comptime sec: []const u8, comptime name: []const u8, comptime T: type) ?Key {
    for (hidden) |h| {
        if (std.mem.eql(u8, h, sec ++ "." ++ name)) return null;
    }
    if (T == bool) return .{ .sec = sec, .name = name, .kind = .toggle };
    if (T == ?bool) return .{ .sec = sec, .name = name, .kind = .tri, .n = 3 };
    if (T == u24) return .{ .sec = sec, .name = name, .kind = .color };
    const as_text: ?Key = if (textType(T)) .{ .sec = sec, .name = name, .kind = .text } else null;
    switch (@typeInfo(T)) {
        .@"enum" => |e| {
            if (e.field_names.len > max_choices) return null;
            return .{ .sec = sec, .name = name, .kind = .choice, .n = e.field_names.len };
        },
        .optional => |o| {
            if (@typeInfo(o.child) != .@"enum") return as_text;
            const n = @typeInfo(o.child).@"enum".field_names.len + 1;
            if (n > max_choices) return null;
            return .{ .sec = sec, .name = name, .kind = .opt_choice, .n = n };
        },
        .int, .float => {
            const r = rangeOf(sec, name) orelse return as_text;
            const kind: Kind = if (@typeInfo(T) == .int) .int else .float;
            return .{ .sec = sec, .name = name, .kind = kind, .min = r[0], .max = r[1] };
        },
        else => return as_text,
    }
}

/// All keys that have a control, in the order of config.Config.
pub const keys: []const Key = blk: {
    @setEvalBranchQuota(400_000);
    var acc: []const Key = &.{};
    const root = @typeInfo(Config).@"struct";
    for (root.field_names, root.field_types) |sn, ST| {
        if (@typeInfo(ST) != .@"struct") continue;
        const st = @typeInfo(ST).@"struct";
        for (st.field_names, st.field_types) |fname, FT| {
            if (keyOf(sn, fname, FT)) |k| acc = acc ++ &[_]Key{k};
        }
    }
    break :blk acc;
};

/// The sections that have keys, and the range of their keys in `keys`.
pub const Section = struct { name: []const u8, first: u16, end: u16 };
pub const sections: []const Section = blk: {
    var acc: []const Section = &.{};
    var first: usize = 0;
    for (keys, 0..) |k, i| {
        const last = i + 1 == keys.len or !std.mem.eql(u8, keys[i + 1].sec, k.sec);
        if (!last) continue;
        acc = acc ++ &[_]Section{.{ .name = k.sec, .first = first, .end = i + 1 }};
        first = i + 1;
    }
    break :blk acc;
};

/// The name of section `i` in the language of the user ("sec.<name>" of
/// locales/surfaces.zig). A section with no text shows its name.
pub fn sectionLabel(i: usize) []const u8 {
    inline for (sections, 0..) |sec, si| {
        if (si == i) {
            if (comptime @hasDecl(texts, "sec." ++ sec.name)) {
                return i18n.t("surfaces.sec." ++ sec.name);
            }
            return sec.name;
        }
    }
    return "";
}

/// The indexes of the keys "section.name". An unknown key does not compile.
pub fn list(comptime paths: []const []const u8) [paths.len]u16 {
    @setEvalBranchQuota(400_000);
    var out: [paths.len]u16 = undefined;
    for (paths, 0..) |p, pi| {
        out[pi] = for (keys, 0..) |k, i| {
            if (std.mem.eql(u8, p, k.sec ++ "." ++ k.name)) break i;
        } else @compileError("no control for the key " ++ p);
    }
    return out;
}

/// True when a section of shell.toml has this key.
pub fn hasKey(sec: []const u8, name: []const u8) bool {
    const eql = std.mem.eql;
    // The layout of the bar is a key of the file with no field of this name.
    if (eql(u8, sec, "bar") and eql(u8, name, "layout")) return true;
    if (eql(u8, sec, "tiling") and eql(u8, name, "workspace_modes")) return true;
    const root = @typeInfo(Config).@"struct";
    inline for (root.field_names, root.field_types) |sn, ST| {
        if (@typeInfo(ST) == .@"struct" and eql(u8, sn, sec)) {
            inline for (@typeInfo(ST).@"struct".field_names) |fname| {
                if (eql(u8, fname, name)) return true;
            }
        }
    }
    return false;
}

pub const Value = union(enum) { none, flag: bool, choice: u8, num: f64, color: u24 };

fn tagIndex(comptime E: type, v: E) u8 {
    inline for (@typeInfo(E).@"enum".field_names, 0..) |n, i| {
        if (v == @field(E, n)) return i;
    }
    return 0;
}

fn tagAt(comptime E: type, idx: usize) E {
    const names = @typeInfo(E).@"enum".field_names;
    inline for (names, 0..) |n, i| {
        if (i == idx) return @field(E, n);
    }
    return @field(E, names[0]);
}

fn read(v: anytype) Value {
    const T = @TypeOf(v);
    if (T == bool) return .{ .flag = v };
    if (T == ?bool) return .{ .choice = if (v) |on| (if (on) 1 else 2) else 0 };
    if (T == u24) return .{ .color = v };
    return switch (@typeInfo(T)) {
        .@"enum" => .{ .choice = tagIndex(T, v) },
        .optional => |o| .{ .choice = if (v) |x| tagIndex(o.child, x) + 1 else 0 },
        .int => .{ .num = @floatFromInt(v) },
        .float => .{ .num = v },
        else => .none,
    };
}

fn writeTo(p: anytype, v: Value) void {
    const T = @typeInfo(@TypeOf(p)).pointer.child;
    if (T == bool) {
        if (v == .flag) p.* = v.flag;
    } else if (T == ?bool) {
        if (v == .choice) p.* = switch (v.choice) {
            1 => true,
            2 => false,
            else => null,
        };
    } else if (T == u24) {
        if (v == .color) p.* = v.color;
    } else switch (@typeInfo(T)) {
        .@"enum" => if (v == .choice) {
            p.* = tagAt(T, v.choice);
        },
        .optional => |o| if (v == .choice) {
            p.* = if (v.choice == 0) null else tagAt(o.child, v.choice - 1);
        },
        .int => if (v == .num) {
            p.* = @intFromFloat(@round(v.num));
        },
        .float => if (v == .num) {
            p.* = @floatCast(v.num);
        },
        else => {},
    }
}

pub fn get(cfg: *const Config, i: usize) Value {
    @setEvalBranchQuota(400_000);
    inline for (keys, 0..) |k, ki| {
        if (comptime k.kind != .text) {
            if (ki == i) return read(@field(@field(cfg, k.sec), k.name));
        }
    }
    return .none;
}

pub fn set(cfg: *Config, i: usize, v: Value) void {
    @setEvalBranchQuota(400_000);
    inline for (keys, 0..) |k, ki| {
        if (comptime k.kind != .text) {
            if (ki == i) writeTo(&@field(@field(cfg, k.sec), k.name), v);
        }
    }
}

/// The text of a key in the language of the user: "section.name", text key.
/// A key with no entry shows its name.
const label_map = [_][2][]const u8{
    .{ "appearance.theme", "settings.appearance.theme" },
    .{ "appearance.shape", "settings.appearance.shape" },
    .{ "appearance.accent", "settings.appearance.accent" },
    .{ "appearance.wallpaper_colors", "settings.appearance.wallpaper_colors" },
    .{ "appearance.glass_opacity", "settings.appearance.opacity" },
    .{ "appearance.glass_rim", "settings.appearance.rim" },
    .{ "appearance.glass_tint", "settings.appearance.tint" },
    .{ "appearance.font_scale", "settings.appearance.font_scale" },
    .{ "appearance.animations", "settings.appearance.animations" },
    .{ "appearance.reduce_motion", "settings.appearance.reduce_motion" },
    .{ "appearance.cursor_size", "settings.appearance.cursor_size" },
    .{ "appearance.custom_auto_shade", "settings.appearance.auto_shade" },
    .{ "appearance.language", "settings.appearance.language" },
    .{ "appearance.gtk_scheme", "settings.appearance.gtk_scheme" },
    .{ "bar.enabled", "settings.bar.show" },
    .{ "bar.position", "surfaces.edit.position" },
    .{ "bar.height", "settings.bar.height" },
    .{ "bar.islands", "settings.bar.islands" },
    .{ "bar.island_look", "settings.bar.island_look" },
    .{ "bar.beside_dock", "settings.bar.beside_dock" },
    .{ "bar.style", "settings.bar.shape" },
    .{ "bar.capsule_mode", "settings.bar.capsule_mode" },
    .{ "bar.clock_seconds", "settings.bar.clock_seconds" },
    .{ "bar.clock_date", "settings.bar.clock_date" },
    .{ "bar.clock_24h", "settings.bar.clock_24h" },
    .{ "bar.hover_hud", "settings.bar.hover_hud" },
    .{ "bar.hover_expand", "settings.bar.hover_expand" },
    .{ "bar.tray_mono", "settings.bar.tray_mono" },
    .{ "bar.ime_icon", "settings.bar.ime_icon" },
    .{ "bar.icon_override", "settings.bar.icon_override" },
    .{ "dock.enabled", "settings.dock.show" },
    .{ "dock.position", "surfaces.edit.position" },
    .{ "dock.style", "surfaces.edit.style" },
    .{ "dock.icon_size", "surfaces.edit.icon_size" },
    .{ "dock.radius", "surfaces.edit.radius" },
    .{ "dock.margin", "surfaces.edit.margin" },
    .{ "dock.opacity", "settings.appearance.opacity" },
    .{ "dock.autohide", "settings.dock.autohide" },
    .{ "dock.magnify", "settings.dock.magnify" },
    .{ "dock.show_library", "settings.dock.library" },
    .{ "dock.previews", "settings.dock.previews" },
    .{ "dock.collapse_apps", "settings.dock.collapse_apps" },
    .{ "dock.labels", "settings.dock.labels" },
    .{ "desktop.icons", "settings.desktop.icons_show" },
    .{ "desktop.icon_size", "surfaces.edit.icon_size" },
    .{ "desktop.sort", "settings.desktop.sort" },
    .{ "widgets.enabled", "settings.desktop.widgets_show" },
    .{ "widgets.opacity", "settings.desktop.widgets_opacity" },
    .{ "widgets.clock_seconds", "settings.desktop.clock_seconds" },
    .{ "hyprland.blur", "settings.appearance.blur" },
    .{ "hyprland.blur_size", "settings.appearance.blur_size" },
    .{ "hyprland.blur_passes", "settings.appearance.blur_passes" },
    .{ "hyprland.blur_vibrancy", "settings.appearance.vibrancy" },
    .{ "hyprland.blur_noise", "settings.appearance.noise" },
    .{ "hyprland.native_blur", "settings.appearance.native_blur" },
    .{ "hyprland.genie_effect", "settings.dock.genie" },
    .{ "switcher.style", "settings.appearance.switcher" },
    .{ "switcher.reflections", "settings.appearance.reflections" },
    .{ "switcher.hover_lift", "settings.appearance.hover_lift" },
    .{ "switcher.morph", "settings.appearance.morph" },
    .{ "appearance.cursor_theme", "settings.appearance.cursor_theme" },
    .{ "appearance.font_family", "settings.appearance.font" },
    .{ "appearance.gtk_theme", "settings.appearance.gtk_theme" },
    .{ "appearance.icon_theme", "settings.appearance.icon_theme" },
    .{ "bar.capsule_order", "settings.bar.capsule_order" },
    .{ "bar.custom_end", "settings.bar.end" },
    .{ "bar.icon_override_dir", "settings.bar.icon_override_dir" },
    .{ "bar.item_apps", "settings.bar.applet_apps" },
    .{ "bar.item_battery", "settings.bar.applet_battery" },
    .{ "bar.item_clock", "settings.bar.applet_clock" },
    .{ "bar.item_ime", "settings.bar.applet_ime" },
    .{ "bar.item_launcher", "settings.bar.applet_launcher" },
    .{ "bar.item_media", "settings.bar.applet_media" },
    .{ "bar.item_network", "settings.bar.applet_network" },
    .{ "bar.item_notifications", "settings.bar.applet_notifications" },
    .{ "bar.item_power", "settings.bar.applet_power" },
    .{ "bar.item_resources", "settings.bar.applet_resources" },
    .{ "bar.item_tiling", "settings.bar.applet_tiling" },
    .{ "bar.item_tray", "settings.bar.applet_tray" },
    .{ "bar.item_volume", "settings.bar.applet_volume" },
    .{ "bar.item_weather", "settings.bar.applet_weather" },
    .{ "bar.item_workspaces", "settings.bar.applet_workspaces" },
    .{ "dock.pins", "settings.dock.pins" },
    .{ "desktop.dynamic_path", "settings.desktop.video_path" },
    .{ "osd.anchor", "surfaces.edit.osd_anchor" },
    .{ "profile.avatar_path", "settings.appearance.avatar" },
    .{ "profile.display_name", "settings.appearance.display_name" },
};

/// The text of an enum value: value name, text key. Other values show their name.
const tag_map = [_][2][]const u8{
    .{ "auto", "surfaces.edit.theme_auto" },
    .{ "top", "surfaces.edit.top" },
    .{ "bottom", "surfaces.edit.bottom" },
    .{ "left", "surfaces.edit.left" },
    .{ "right", "surfaces.edit.right" },
    .{ "center", "settings.common.center" },
    .{ "off", "settings.common.off" },
    .{ "never", "settings.common.never" },
    .{ "always", "settings.common.always" },
    .{ "light", "settings.common.light" },
    .{ "dark", "settings.common.dark" },
    .{ "glass", "surfaces.edit.dock_glass" },
    .{ "full", "surfaces.edit.dock_full" },
    .{ "minimal", "surfaces.edit.dock_minimal" },
    .{ "pill", "settings.common.pill" },
    .{ "rounded", "settings.common.rounded" },
    .{ "rect", "settings.common.square" },
    .{ "separate", "settings.bar.look_separate" },
    .{ "nested", "settings.bar.look_nested" },
    .{ "grid", "settings.common.grid" },
    .{ "list", "settings.common.list" },
    .{ "liquid", "surfaces.edit.theme_liquid" },
    .{ "custom", "surfaces.edit.theme_custom" },
};

fn mapped(comptime map: []const [2][]const u8, comptime name: []const u8) ?[]const u8 {
    for (map) |m| {
        if (std.mem.eql(u8, m[0], name)) return m[1];
    }
    return null;
}

fn pretty(comptime name: []const u8) []const u8 {
    comptime {
        var buf: [name.len]u8 = undefined;
        for (name, 0..) |ch, i| buf[i] = if (ch == '_') ' ' else ch;
        const out = buf;
        return &out;
    }
}

/// The texts "key.<section>.<name>" and "val.<value>" of locales/surfaces.zig
/// name the keys and the enum values that have no text in the maps above.
fn tagText(comptime tag: []const u8) []const u8 {
    if (comptime mapped(&tag_map, tag)) |tk| return i18n.t(tk);
    if (comptime @hasDecl(texts, "val." ++ tag)) return i18n.t("surfaces.val." ++ tag);
    return comptime pretty(tag);
}

pub fn label(i: usize) []const u8 {
    @setEvalBranchQuota(400_000);
    inline for (keys, 0..) |k, ki| {
        if (ki == i) {
            const path = k.sec ++ "." ++ k.name;
            if (comptime mapped(&label_map, path)) |lk| return i18n.t(lk);
            if (comptime @hasDecl(texts, "key." ++ path)) return i18n.t("surfaces.key." ++ path);
            return comptime pretty(k.name);
        }
    }
    return "";
}

fn fillChoices(comptime T: type, buf: *[max_choices][]const u8) []const []const u8 {
    if (T == ?bool) {
        buf[0] = tagText("auto");
        buf[1] = i18n.t("surfaces.edit.on");
        buf[2] = tagText("off");
        return buf[0..3];
    }
    const opt = @typeInfo(T) == .optional;
    const E = if (opt) @typeInfo(T).optional.child else T;
    var n: usize = 0;
    if (opt) {
        buf[0] = tagText("auto");
        n = 1;
    }
    inline for (@typeInfo(E).@"enum".field_names) |name| {
        buf[n] = tagText(name);
        n += 1;
    }
    return buf[0..n];
}

/// The texts of the choices of key `i`.
pub fn choices(i: usize, buf: *[max_choices][]const u8) []const []const u8 {
    @setEvalBranchQuota(400_000);
    inline for (keys, 0..) |k, ki| {
        if (ki == i) {
            const T = @FieldType(@FieldType(Config, k.sec), k.name);
            if (comptime (k.kind == .tri or k.kind == .choice or k.kind == .opt_choice)) {
                return fillChoices(T, buf);
            }
        }
    }
    return buf[0..0];
}

const palette = [_]u24{
    0x101116, 0x242832, 0xF2F2F4, 0x6CB4EE, 0x7D7AFF, 0x34C759, 0xFF9F0A, 0xFF453A,
};
/// The id of the hex field of a color, and of the field of a text key.
const sub_hex: u32 = 11;
const sub_text: u32 = 0;

fn baseId(i: usize) u32 {
    return id_base + @as(u32, @intCast(i)) * id_step;
}

/// The key of a text field or a hex field with this id.
pub fn fieldOf(id: u32) ?usize {
    if (id < id_base or id >= baseId(keys.len)) return null;
    const i = (id - id_base) / id_step;
    const sub = (id - id_base) % id_step;
    return switch (keys[i].kind) {
        .text => if (sub == sub_text) i else null,
        .color => if (sub == sub_hex) i else null,
        else => null,
    };
}

fn textOf(cfg: *const Config, p: anytype, a: std.mem.Allocator, buf: *[256]u8) []const u8 {
    const T = @typeInfo(@TypeOf(p)).pointer.child;
    if (T == u24) return std.fmt.bufPrint(buf, "#{X:0>6}", .{p.*}) catch "";
    if (T == ?config.Pins) {
        const pins = cfg.pins();
        return config.stringArray(a, &pins) catch "";
    }
    if (T == ?config.WidgetList) {
        const wl = cfg.widgetList();
        return config.widgetArrayLiteral(a, &wl) catch "";
    }
    if (T == config.MonitorList) return config.monitorArrayLiteral(a, p) catch "";
    if (T == [16]?config.LayoutMode) return config.formatWsModes(buf, p.*);
    return switch (@typeInfo(T)) {
        .@"struct" => p.slice(),
        .array => |arr| config.formatOrder(arr.child, buf, p),
        .optional => if (p.*) |x| (std.fmt.bufPrint(buf, "{d}", .{x}) catch "") else "",
        else => "",
    };
}

/// The value of a text key or a color as text. `a` holds the text of a list.
pub fn text(cfg: *const Config, i: usize, a: std.mem.Allocator, buf: *[256]u8) []const u8 {
    @setEvalBranchQuota(400_000);
    inline for (keys, 0..) |k, ki| {
        if (comptime (k.kind == .text or k.kind == .color)) {
            if (ki == i) return textOf(cfg, &@field(@field(cfg, k.sec), k.name), a, buf);
        }
    }
    return "";
}

/// True for a text key that is one string in the file. Lists and numbers are
/// literals: the parser reads the text as it is.
fn quotedText(i: usize) bool {
    @setEvalBranchQuota(400_000);
    inline for (keys, 0..) |k, ki| {
        if (comptime k.kind == .text) {
            const T = @FieldType(@FieldType(Config, k.sec), k.name);
            const info = @typeInfo(T);
            const one_string = comptime (info == .array or
                (info == .@"struct" and @hasField(T, "bytes")));
            if (ki == i) return one_string;
        }
    }
    return false;
}

/// Puts the text of a field into `next`. False: the parser refused the text.
pub fn setText(next: *Config, i: usize, a: std.mem.Allocator, value: []const u8) bool {
    const k = keys[i];
    const trimmed = std.mem.trim(u8, value, " \t");
    var lit: []const u8 = trimmed;
    var hex_buf: [16]u8 = undefined;
    if (k.kind == .color) {
        const hex = if (trimmed.len > 0 and trimmed[0] == '#') trimmed[1..] else trimmed;
        if (hex.len != 6) return false;
        lit = std.fmt.bufPrint(&hex_buf, "\"#{s}\"", .{hex}) catch return false;
    } else if (quotedText(i)) {
        lit = config.quote(a, trimmed) catch return false;
    } else if (trimmed.len == 0) {
        return false;
    }
    var err: config.Error = .{};
    config.apply(next, k.sec, fileKey(k), lit, 0, &err) catch return false;
    return true;
}

/// Draws the control of key `i` in a row of `row_h`.
pub fn row(ui: *Ui, cfg: *const Config, i: usize, ix: f32, y: f32, iw: f32, ed: ?*Edit) void {
    const k = keys[i];
    const base = baseId(i);
    const lbl = label(i);
    const v = get(cfg, i);
    const lw = @min(@round(iw * 0.36), 150);
    const lr: Rect = .{ .x = ix, .y = y, .w = lw - 8, .h = 28 };
    switch (k.kind) {
        .toggle => ed_mod.popToggle(ui, base, ix, y, iw, lbl, v.flag),
        .tri, .choice, .opt_choice => {
            var buf: [max_choices][]const u8 = undefined;
            const ch = choices(i, &buf);
            if (ch.len <= 4) {
                ui.fitted(lr, lbl, theme.body, theme.text_primary, .medium, .start);
                const sr: Rect = .{ .x = ix + lw, .y = y, .w = iw - lw, .h = 28 };
                ed_mod.drawSeg(ui, base, sr, ch, v.choice);
            } else {
                const now = ch[@min(v.choice, ch.len - 1)];
                ed_mod.popStepper(ui, base + 14, ix, y, iw, lbl, now);
            }
        },
        .int => ed_mod.popStepper(ui, base + 14, ix, y, iw, lbl, ui.fmt("{d:.0}", .{v.num})),
        .float => ed_mod.popStepper(ui, base + 14, ix, y, iw, lbl, ui.fmt("{d:.2}", .{v.num})),
        .color => {
            ui.fitted(lr, lbl, theme.body, theme.text_primary, .medium, .start);
            var buf: [256]u8 = undefined;
            const hex_r: Rect = .{ .x = ix + iw - 84, .y = y, .w = 84, .h = 28 };
            edit_field.draw(ui, base + sub_hex, hex_r, text(cfg, i, ui.arena, &buf), ed, i);
            var x = hex_r.x - 28;
            const now_r: Rect = .{ .x = x, .y = y + 3, .w = 22, .h = 22 };
            ui.boxEdge(0, now_r, 11, theme.rgb(v.color, 1), theme.accent);
            for (0..palette.len) |n| {
                const j = palette.len - 1 - n;
                x -= if (n == 0) 24 else 20;
                const r: Rect = .{ .x = x, .y = y + 5, .w = 18, .h = 18 };
                ui.boxEdge(0, r, 5, theme.rgb(palette[j], 1), theme.outline);
                _ = ui.button(base + @as(u32, @intCast(j)), r, 5);
            }
        },
        .text => {
            ui.fitted(lr, lbl, theme.body, theme.text_primary, .medium, .start);
            var buf: [256]u8 = undefined;
            const box: Rect = .{ .x = ix + lw, .y = y, .w = iw - lw, .h = 28 };
            edit_field.draw(ui, base + sub_text, box, text(cfg, i, ui.arena, &buf), ed, i);
        },
    }
}

/// Draws the rows of the keys `idxs`. Returns the y after the last row.
pub fn rows(
    ui: *Ui,
    cfg: *const Config,
    idxs: []const u16,
    ix: f32,
    y0: f32,
    iw: f32,
    ed: ?*Edit,
) f32 {
    var y = y0;
    for (idxs) |i| {
        row(ui, cfg, i, ix, y, iw, ed);
        y += row_h;
    }
    return y;
}

fn stepOf(k: Key) f64 {
    const span = k.max - k.min;
    if (k.kind == .float) {
        return if (span <= 1.0) 0.05 else if (span <= 4.0) 0.1 else if (span <= 20) 1 else 5;
    }
    if (span <= 40) return 1;
    if (span <= 72) return 4;
    if (span <= 400) return 5;
    return if (span <= 2000) 50 else 500;
}

/// Changes `next` for a click on a control of `row`. True: `next` has a new value.
pub fn handleClick(id: u32, next: *Config) bool {
    if (id < id_base or id >= baseId(keys.len)) return false;
    const i = (id - id_base) / id_step;
    const sub = (id - id_base) % id_step;
    const k = keys[i];
    const v = get(next, i);
    switch (k.kind) {
        .toggle => set(next, i, .{ .flag = !v.flag }),
        .tri, .choice, .opt_choice => {
            const c: u8 = if (sub == 14)
                (v.choice + k.n - 1) % k.n
            else if (sub == 15)
                (v.choice + 1) % k.n
            else
                @intCast(@min(sub, k.n - 1));
            set(next, i, .{ .choice = c });
        },
        .int, .float => {
            if (sub < 14) return false;
            const st = stepOf(k);
            const moved = v.num + (if (sub == 15) st else -st);
            const nv = std.math.clamp(@round(moved * 100) / 100, k.min, k.max);
            if (nv == v.num) return false;
            set(next, i, .{ .num = nv });
        },
        .color => {
            if (sub >= palette.len) return false;
            set(next, i, .{ .color = palette[sub] });
        },
        .text => return false,
    }
    return true;
}

test "the schema has the main keys, and a click changes the value" {
    const idx = comptime list(&.{
        "dock.icon_size",
        "bar.beside_dock",
        "dock.style",
        "bar.enabled",
    });
    var cfg: Config = .{};
    const before = cfg.dock.icon_size;
    try std.testing.expect(handleClick(baseId(idx[0]) + 15, &cfg));
    try std.testing.expect(cfg.dock.icon_size > before);
    try std.testing.expect(handleClick(baseId(idx[1]) + 2, &cfg));
    try std.testing.expectEqual(@as(?bool, false), cfg.bar.beside_dock);
    try std.testing.expect(handleClick(baseId(idx[2]) + 1, &cfg));
    try std.testing.expectEqual(config.DockStyle.pill, cfg.dock.style);
    try std.testing.expect(handleClick(baseId(idx[3]), &cfg));
    try std.testing.expect(!cfg.bar.enabled);
    try std.testing.expect(sections.len > 8);
    try std.testing.expect(hasKey("bar", "layout") and hasKey("dock", "style"));
    try std.testing.expect(!hasKey("bogus", "key") and !hasKey("dock", "bogus"));
    // Text keys and colors take the text of the file.
    const tk = comptime list(&.{ "appearance.font_family", "dock.pins", "appearance.custom_bg" });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var buf: [256]u8 = undefined;
    try std.testing.expect(setText(&cfg, tk[0], a, "Inter"));
    try std.testing.expectEqualStrings("Inter", text(&cfg, tk[0], a, &buf));
    try std.testing.expect(setText(&cfg, tk[1], a, "[\"a.desktop\", \"b.desktop\"]"));
    try std.testing.expectEqual(@as(usize, 2), cfg.pins().n);
    try std.testing.expect(!setText(&cfg, tk[1], a, "not a list"));
    try std.testing.expect(setText(&cfg, tk[2], a, "#20AAFF"));
    try std.testing.expectEqual(@as(u24, 0x20AAFF), cfg.appearance.custom_bg);
    try std.testing.expectEqualStrings("#20AAFF", text(&cfg, tk[2], a, &buf));
    try std.testing.expect(!setText(&cfg, tk[2], a, "blue"));
}
