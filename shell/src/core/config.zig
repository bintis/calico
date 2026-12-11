// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The shell settings file $XDG_CONFIG_HOME/calico-shell/shell.toml (design
//! 2.8): the values, the defaults (a missing file or key keeps the
//! behavior of a shell without settings), a TOML subset parser with line
//! numbers in errors, and in-place edits of the file text for the settings
//! program (comments, order and unknown keys stay).
//!
//! TOML subset: "[section]" headers, "key = value" lines, "#" comments.
//! Values: "strings" (escapes \" \\ \n \t), true or false, integers,
//! decimal numbers, and arrays of strings (also over several lines).
//! Unknown sections and keys are ignored (later versions and the design
//! example add more). A wrong value of a known key is an error.
const std = @import("std");
const zui = @import("zui");
const theme = @import("../theme.zig");
const i18n = @import("i18n.zig");
const ime_rules = @import("ime_rules.zig");
const user_cmds = @import("user_cmds.zig");
pub const bar_cfg = @import("config_bar.zig");
pub const extra_cfg = @import("config_extra.zig");
pub const launcher_pages = @import("launcher_pages.zig");

pub const dir_name = "calico-shell";
pub const file_name = "shell.toml";
/// The first lines of a new shell.toml. The shell and the settings app write the same text.
/// This text is a file comment, not UI text, so it stays English in every language.
pub const file_header = "# Calico settings. The settings app (calico-shell settings) also " ++
    "writes this file.\nversion = 1\n";

pub const Autohide = enum { overlap, always, never };
pub const DockPosition = enum(u8) { bottom, left, right, top };
/// How the Dock shows an application: the icon, the icon and the name, or the name.
pub const DockLabels = enum { icon, icon_name, name };
pub const DockStyle = enum(u8) { glass, pill, full, minimal };
pub const WidgetKind = enum(u8) { clock, calendar };
pub const DeskSize = enum { large, medium, small };
pub const DeskSort = enum { name, mtime, size };
pub const ThemeMode = theme.ThemeMode;
/// [appearance] language: auto (LC_ALL, LC_MESSAGES, LANG), en or zh.
/// An old "ja" value loads as auto (the Japanese UI was removed).
pub const Language = @import("i18n.zig").Choice;
/// GTK color-scheme preference that the shell writes (org.gnome.desktop.interface color-scheme).
/// keep: the shell leaves the value unchanged. follow: dark or light from the shell theme.
pub const GtkScheme = enum(u8) { keep, follow, dark, light };
pub const ShapeStyle = theme.ShapeStyle;
pub const CapsuleMode = bar_cfg.CapsuleMode;
pub const IslandLook = bar_cfg.IslandLook;
pub const BarStyle = bar_cfg.BarStyle;
pub const ShapeEnd = bar_cfg.ShapeEnd;
pub const CapsuleItem = bar_cfg.CapsuleItem;
pub const GenieTarget = enum(u8) { dock, bar };
pub const ColorMgmt = enum(u8) { srgb, edid, wide, hdr, hdredid };
pub const PowerConfirmMode = enum(u8) { hold, confirm, instant };
pub const LauncherView = enum { grid, list };
pub const Accent = theme.AccentPreset;
pub const BarPosition = bar_cfg.BarPosition;
pub const EdgeSide = bar_cfg.EdgeSide;
pub const BarZone = bar_cfg.BarZone;
pub const BarApplet = bar_cfg.BarApplet;
pub const AppletOrder = bar_cfg.AppletOrder;
pub const default_applet_order = bar_cfg.default_applet_order;
pub const homeZone = bar_cfg.homeZone;
pub const AppletKind = bar_cfg.AppletKind;
pub const BarIsland = bar_cfg.BarIsland;
pub const BarSlot = bar_cfg.BarSlot;
pub const max_islands = bar_cfg.max_islands;
pub const max_island_h = bar_cfg.max_island_h;
pub const max_slots = bar_cfg.max_slots;
pub const GridAnchor = extra_cfg.GridAnchor;
pub const LogLevel = extra_cfg.LogLevel;
pub const LayoutMode = enum(u8) { tile, scroll, float };
pub const TileKind = enum(u8) { dwindle, master };
pub const SwitcherStyle = enum(u8) { flip, cover_flow, grid, niri, umbriel };
pub const BlurVariant = enum(u8) { acrylic, standard };
pub const BorderPreset = enum(u8) { glass, accent, blue, emerald, amber };
pub const AnimSpeed = enum(u8) { fast, normal, calm };
pub const SysMonOpener = enum(u8) { command, center };

/// The default icon theme is the NeoLine theme that Calico installs.
fn defaultIconTheme() SmallText {
    var t: SmallText = .{};
    t.set("NeoLine");
    return t;
}

/// The XDG icon theme for a value of the removed [appearance] icon_pack key.
/// The old drawn packs (aero, neon, mono_*) became NeoLine. Null: ignore it.
fn legacyPackTheme(value: []const u8) ?[]const u8 {
    const map = [_][2][]const u8{
        .{ "neoline", "NeoLine" },               .{ "neoline_white", "NeoLine-White" },
        .{ "neoline_yellow", "NeoLine-Yellow" }, .{ "system", "" },
        .{ "aero", "NeoLine" },                  .{ "neon", "NeoLine" },
        .{ "mono_white", "NeoLine" },            .{ "mono_black", "NeoLine" },
    };
    const name = std.mem.trim(u8, value, "\"");
    for (map) |m| if (std.mem.eql(u8, name, m[0])) return m[1];
    return null;
}

fn defaultSysMonCmd() FixedText(128) {
    var t: FixedText(128) = .{};
    const s = "ghostty -e htop";
    for (s, 0..) |ch, i| t.bytes[i] = ch;
    t.len = s.len;
    return t;
}

/// A launcher category. shell.toml stores the id of each category ([launcher] categories).
/// The ids are fixed words, so old files stay valid in every UI language.
/// categoryLabel gives the label in the UI language.
pub const Category = enum(u8) {
    dev, network, media, social, graphics, office,
    game, tool, system, settings, education, science,
    audio, video,
};

/// The shell.toml id of each category (index: Category).
const category_ids = [_][]const u8{
    "开发", "网络", "影音", "社交", "图形", "办公", // i18n: data
    "游戏", "工具", "系统", "设置", "教育", "科学", // i18n: data
    "音频", "视频", // i18n: data
};

/// The categories that the settings app shows as chips.
pub const launcher_preset_categories = category_ids[0..12];

/// The shell.toml id of a category.
pub fn categoryId(cat: Category) []const u8 {
    return category_ids[@backingInt(cat)];
}

/// The label of a category id in the UI language. Other text (a user tag) stays as it is.
pub fn categoryLabel(id: []const u8) []const u8 {
    // The fields of Category have the values 0, 1, 2, ... in order.
    inline for (@typeInfo(Category).@"enum".field_names, 0..) |name, i| {
        if (std.mem.eql(u8, id, category_ids[i])) return i18n.t("services.category." ++ name);
    }
    return id;
}

fn defaultLauncherCategories() FixedText(256) {
    var t: FixedText(256) = .{};
    const s = "开发,网络,影音,图形,办公,游戏,工具,系统,设置"; // i18n: data
    for (s, 0..) |ch, i| t.bytes[i] = ch;
    t.len = s.len;
    return t;
}

pub fn hasCategory(csv: []const u8, target: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, csv, ',');
    while (it.next()) |raw| {
        const tok = std.mem.trim(u8, raw, " \t\r\n");
        if (std.mem.eql(u8, tok, target)) return true;
    }
    return false;
}

pub fn toggleCategoryCsv(buf: []u8, csv: []const u8, target: []const u8) []const u8 {
    const present = hasCategory(csv, target);
    var w: std.Io.Writer = .fixed(buf);
    var first = true;
    var it = std.mem.tokenizeScalar(u8, csv, ',');
    while (it.next()) |raw| {
        const tok = std.mem.trim(u8, raw, " \t\r\n");
        if (tok.len == 0) continue;
        if (present and std.mem.eql(u8, tok, target)) continue;
        if (!first) w.print(",", .{}) catch break;
        w.print("{s}", .{tok}) catch break;
        first = false;
    }
    if (!present and target.len > 0) {
        if (!first) w.print(",", .{}) catch {};
        w.print("{s}", .{target}) catch {};
    }
    return w.buffered();
}

pub const bar_height_min: u16 = bar_cfg.bar_height_min;
pub const bar_height_max: u16 = bar_cfg.bar_height_max;

pub const FixedText = extra_cfg.FixedText;
pub const SmallText = extra_cfg.SmallText;
pub const FixedPath = extra_cfg.FixedPath;

pub const max_monitor_rules = 4;

pub const MonitorRule = struct {
    output: SmallText = .{},
    mode: SmallText = .{},
    x: i32 = 0,
    y: i32 = 0,
    scale: f64 = 1.0,
    transform: u8 = 0,
    bitdepth: u8 = 8,
    cm: ColorMgmt = .srgb,
    vrr: u8 = 0,
    sdr_brightness: f64 = 1.0,
    sdr_saturation: f64 = 1.0,
    disabled: bool = false,
    mirror: SmallText = .{},
};

pub const MonitorList = struct {
    items: [max_monitor_rules]MonitorRule = @splat(.{}),
    n: usize = 0,

    pub fn slice(l: *const MonitorList) []const MonitorRule {
        return l.items[0..l.n];
    }

    pub fn find(l: *const MonitorList, output: []const u8) ?*const MonitorRule {
        for (l.items[0..l.n]) |*r| if (std.mem.eql(u8, r.output.slice(), output)) return r;
        return null;
    }

    pub fn upsert(l: *MonitorList, rule: MonitorRule) bool {
        for (l.items[0..l.n]) |*r| if (std.mem.eql(u8, r.output.slice(), rule.output.slice())) {
            r.* = rule;
            return true;
        };
        if (l.n >= max_monitor_rules) return false;
        l.items[l.n] = rule;
        l.n += 1;
        return true;
    }

    pub fn remove(l: *MonitorList, index: usize) void {
        if (index >= l.n) return;
        for (index..l.n - 1) |i| l.items[i] = l.items[i + 1];
        l.n -= 1;
    }

    pub fn eql(a: *const MonitorList, b: *const MonitorList) bool {
        if (a.n != b.n) return false;
        for (0..a.n) |i| if (!std.meta.eql(a.items[i], b.items[i])) return false;
        return true;
    }
};

/// The pinned applications of the dock without a "pins" key (the shell
/// before the settings file had these).
pub const default_pins = [_][]const u8{ "com.mitchellh.ghostty.desktop", "com.google.Chrome.desktop", "dev.noctalia.luciole.desktop" };

pub const max_pins = 24;
pub const max_widgets = 8;
pub const dock_icon_min: u16 = 32;
pub const dock_icon_max: u16 = 96;

pub const WidgetSpec = struct {
    kind: WidgetKind = .clock,
    /// Logical x on primary output; negative values anchor from the right edge (out_w - w + x).
    x: i16 = -74,
    y: i16 = 56,
    w: u16 = 216,
    h: u16 = 248,
};

pub const WidgetList = struct {
    items: [max_widgets]WidgetSpec = @splat(.{}),
    n: usize = 0,

    pub fn slice(l: *const WidgetList) []const WidgetSpec {
        return l.items[0..l.n];
    }

    pub fn contains(l: *const WidgetList, kind: WidgetKind) bool {
        for (l.items[0..l.n]) |w| if (w.kind == kind) return true;
        return false;
    }

    pub fn add(l: *WidgetList, spec: WidgetSpec) bool {
        if (l.n >= max_widgets) return false;
        l.items[l.n] = spec;
        l.n += 1;
        return true;
    }

    pub fn remove(l: *WidgetList, index: usize) void {
        if (index >= l.n) return;
        for (index..l.n - 1) |i| l.items[i] = l.items[i + 1];
        l.n -= 1;
    }

    pub fn eql(a: *const WidgetList, b: *const WidgetList) bool {
        if (a.n != b.n) return false;
        for (0..a.n) |i| if (!std.meta.eql(a.items[i], b.items[i])) return false;
        return true;
    }
};

pub fn defaultWidgets() WidgetList {
    var l: WidgetList = .{};
    // The clock dial sits centered above the calendar (316 - 216 = 2 * 50).
    _ = l.add(.{ .kind = .clock, .x = -74, .y = 56, .w = 216, .h = 248 });
    _ = l.add(.{ .kind = .calendar, .x = -24, .y = 320, .w = 316, .h = 268 });
    return l;
}

/// Process-wide "reduce motion" (design 5.8): set by the shell and the
/// settings program from [appearance] reduce_motion.
pub var reduce_motion: bool = false;
pub var animations: bool = true;

pub fn animOn() bool {
    return animations and !reduce_motion;
}

pub const Id = struct {
    bytes: [128]u8 = undefined,
    len: u8 = 0,

    pub fn slice(id: *const Id) []const u8 {
        return id.bytes[0..id.len];
    }
};

pub const Pins = struct {
    items: [max_pins]Id = undefined,
    n: usize = 0,

    pub fn get(p: *const Pins, i: usize) []const u8 {
        return p.items[i].slice();
    }

    pub fn contains(p: *const Pins, id: []const u8) bool {
        for (p.items[0..p.n]) |*it| if (std.mem.eql(u8, it.slice(), id)) return true;
        return false;
    }

    pub fn add(p: *Pins, id: []const u8) bool {
        if (p.n == max_pins or id.len == 0 or id.len > 128 or p.contains(id)) return false;
        p.items[p.n].len = @intCast(id.len);
        @memcpy(p.items[p.n].bytes[0..id.len], id);
        p.n += 1;
        return true;
    }

    pub fn remove(p: *Pins, index: usize) void {
        if (index >= p.n) return;
        for (index..p.n - 1) |i| p.items[i] = p.items[i + 1];
        p.n -= 1;
    }

    pub fn eql(a: *const Pins, b: *const Pins) bool {
        if (a.n != b.n) return false;
        for (0..a.n) |i| if (!std.mem.eql(u8, a.get(i), b.get(i))) return false;
        return true;
    }

    pub fn fromList(list: []const []const u8) Pins {
        var p: Pins = .{};
        for (list) |id| _ = p.add(id);
        return p;
    }
};

pub const Config = struct {
    version: u32 = 1,
    dock: Dock = .{},
    bar: Bar = .{},
    desktop: Desktop = .{},
    notifications: Notifications = .{},
    lock: Lock = .{},
    appearance: Appearance = .{},
    launcher: Launcher = .{},
    tiling: Tiling = .{},
    switcher: Switcher = .{},
    sound: Sound = .{},
    hyprland: Hyprland = .{},
    widgets: Widgets = .{},
    power: Power = .{},
    profile: Profile = .{},
    resources: Resources = .{},
    ime: Ime = .{},
    osd: Osd = .{},
    advanced: Advanced = .{},

    pub const Osd = extra_cfg.Osd;
    pub const Advanced = extra_cfg.Advanced;
    pub const Bar = bar_cfg.Bar;

    pub const Dock = struct {
        enabled: bool = true,
        /// null: no "pins" key (default_pins).
        pins: ?Pins = null,
        /// null: never when the islands of the bar are beside the Dock, else
        /// overlap (`hideMode`).
        autohide: ?Autohide = null,
        magnify: bool = true,
        /// false: the dock has no app library button.
        show_library: bool = true,
        /// Window previews on hover, for the Dock and the bar (preview.zig).
        previews: bool = true,
        /// true: with the islands of the bar beside the Dock, the body holds only the
        /// launcher button and the main capsule. The applications are in a second row
        /// that comes out while the pointer is on the Dock (dock_row.zig).
        collapse_apps: bool = false,
        icon_size: u16 = 52,
        position: DockPosition = .bottom,
        style: DockStyle = .glass,
        /// The labels of the applications. Only a Dock at the bottom or the top shows them.
        labels: DockLabels = .icon,
        radius: u16 = 22,
        margin: u16 = 8,
        opacity: u16 = 100,

        /// `beside`: the islands of the bar are beside the Dock. The Dock then
        /// stays in view, because it takes the clock and the status with it.
        pub fn hideMode(d: *const Dock, beside: bool) Autohide {
            return d.autohide orelse if (beside) .never else .overlap;
        }
    };
    pub const Desktop = struct {
        icons: bool = true,
        /// null: the choice of the desktop menu (the state file) stays.
        icon_size: ?DeskSize = null,
        sort: ?DeskSort = null,
        dynamic_wallpaper: bool = false,
        dynamic_path: FixedPath = .{},
        icon_set: SmallText = .{},
        /// The terminal for scripts that "Run" starts. Empty or "auto": the first
        /// installed known terminal. A known name (ghostty, kitty, foot, ...):
        /// that terminal. Other text: a command that runs the rest of its argv.
        terminal: SmallText = .{},
        /// The user commands of the right-click menus (user_cmds.zig).
        commands: user_cmds.List = .{},
    };
    pub const Notifications = struct {
        dnd: bool = false,
        timeout_ms: u32 = 5000,
    };
    pub const Lock = struct {
        lock_after_min: f64 = 10,
        screen_off_after_min: f64 = 0,
        /// The idle lock screen shows the wallpaper at full resolution
        /// (false: the light blur, design section 6).
        sharp_wallpaper: bool = false,
    };
    pub const Appearance = struct {
        reduce_motion: bool = false,
        animations: bool = true,
        language: Language = .auto,
        theme: ThemeMode = .auto,
        shape: ShapeStyle = .rounded,
        ime_skin: ShapeStyle = .rounded,
        accent: Accent = .sand,
        /// XDG icon theme for shell icons. Empty: the built-in fallback list.
        icon_theme: SmallText = defaultIconTheme(),
        /// XCursor theme for Hyprland, GTK and new apps. Empty: no change.
        cursor_theme: SmallText = .{},
        /// XCursor size in pixels. 0: no change.
        cursor_size: u8 = 0,
        /// GTK theme for applications (org.gnome.desktop.interface gtk-theme).
        /// Empty: the shell leaves the value unchanged.
        gtk_theme: SmallText = .{},
        gtk_scheme: GtkScheme = .keep,
        wallpaper_colors: bool = true,
        glass_opacity: u8 = 72,
        /// Strength of the light rim on glass edges, in percent of the theme
        /// default (0 = no rim, 200 = twice as bright).
        glass_rim: u8 = 100,
        /// Strength of the wallpaper color in the glass base, in percent of
        /// the theme default (0 = neutral glass, 200 = twice as strong).
        glass_tint: u8 = 100,
        custom_bg: u24 = 0x181A20,
        custom_card: u24 = 0x242832,
        custom_text: u24 = 0xF2F2F4,
        custom_accent: u24 = 0x6CB4EE,
        custom_auto_shade: bool = true,
        font_family: SmallText = .{},
        font_scale: f64 = 1.0,
    };
    pub const Launcher = struct {
        /// The view of the launcher (surfaces/launcher.zig); Tab and the
        /// view buttons of the launcher write it.
        view: LauncherView = .grid,
        show_frequent: bool = true,
        categories: FixedText(256) = defaultLauncherCategories(),
        /// The ordered tabs (core/launcher_pages.zig). Null: use categories.
        pages: ?launcher_pages.List = null,
    };
    pub const Tiling = struct {
        mode: LayoutMode = .tile,
        ws_modes: [16]?LayoutMode = @splat(null),
        /// The workspace names as "1:Web,2:Code" (core/ws_names.zig).
        workspace_names: FixedText(384) = .{},
    };
    pub const Switcher = struct {
        style: SwitcherStyle = .flip,
        reflections: bool = true,
        hover_lift: bool = true,
        morph: bool = true,
        search: bool = true,
        window_snap: bool = true,
    };
    pub const Sound = struct {
        osd_enabled: bool = true,
    };
    pub const Hyprland = struct {
        tile_layout: TileKind = .dwindle, preserve_split: bool = true,
        scroll_column_width: f64 = 0.55, scroll_follow_focus: u8 = 1,
        scroll_single_full: bool = true, gaps_in: u16 = 6, gaps_out: u16 = 10,
        border_size: u16 = 1, border_preset: BorderPreset = .glass, rounding: ?u16 = null,
        snap: bool = true, blur: bool = true, blur_variant: BlurVariant = .acrylic,
        blur_size: u16 = 6, blur_passes: u16 = 3, shadow: bool = true, shadow_range: u16 = 30,
        blur_vibrancy: f64 = 0.22, blur_noise: f64 = 0.012,
        inactive_opacity: f64 = 1.0, animations: bool = true, anim_speed: AnimSpeed = .normal,
        follow_mouse: u8 = 1, mouse_natural_scroll: bool = false,
        cursor_follows_focus: bool = true,
        touchpad_natural_scroll: bool = true, sensitivity: f64 = 0.0,
        kb_repeat_rate: u16 = 25, kb_repeat_delay: u16 = 600,
        monitor_scale: ?f64 = null, monitor_vrr: ?u8 = null,
        genie_effect: bool = true, genie_target: GenieTarget = .dock,
        hymission_enabled: bool = true, monitors: MonitorList = .{},
        /// Let the compositor blur the shell layers itself (per pixel, by alpha)
        /// instead of the shell's blur regions. Only when the driver supports it
        /// (compositor Caps.native_layer_blur).
        native_blur: bool = false,
    };
    pub const Widgets = struct {
        enabled: bool = true,
        opacity: u16 = 86,
        clock_seconds: bool = false,
        /// null: use defaultWidgets() (Clock + Calendar pilot widgets).
        items: ?WidgetList = null,
    };
    pub const Power = struct {
        mode: PowerConfirmMode = .hold,
        hold_ms: u16 = 2000,
    };
    pub const Profile = struct {
        display_name: SmallText = .{},
        avatar_path: FixedPath = .{},
        github: SmallText = .{},
    };
    pub const Resources = struct {
        opener: SysMonOpener = .command,
        command: FixedText(128) = defaultSysMonCmd(),
        /// Show the usage bars under the values of the Bar applet.
        usage_bars: bool = true,
        /// Show GPU metrics in the Bar, Resources popup, and Dashboard.
        show_gpu: bool = true,
        /// Show VRAM metrics inside GPU cards (hidden when false or unavailable).
        show_vram: bool = true,
        /// The Bar and the islands show amounts, not percents: the used memory and
        /// the used VRAM in GiB. The CPU has no amount and stays a percent.
        absolute_values: bool = false,
    };
    /// Per-app input methods (core/ime_rules.zig), overlay toggle, and switch OSD.
    pub const Ime = struct {
        /// Custom Calico candidate overlay (`null` = auto: enabled unless Kimpanel is disabled).
        overlay: ?bool = null,
        osd_enabled: bool = true,
        scale: f64 = 1.0,
        app_rules: ime_rules.List = .{},
    };

    /// The launcher tabs: the pages key, else the old categories list.
    pub fn launcherPages(cfg: *const Config) launcher_pages.List {
        if (cfg.launcher.pages) |p| return p;
        return launcher_pages.List.fromCsv(cfg.launcher.categories.slice());
    }

    /// The pinned applications (the explicit list or the defaults).
    pub fn pins(cfg: *const Config) Pins {
        return cfg.dock.pins orelse Pins.fromList(&default_pins);
    }

    pub fn widgetList(cfg: *const Config) WidgetList {
        return cfg.widgets.items orelse defaultWidgets();
    }

    /// Effective Hyprland window corner radius (explicit override or derived from shape).
    pub fn effectiveRounding(cfg: *const Config) u16 {
        return cfg.hyprland.rounding orelse switch (cfg.appearance.shape) {
            .rect => 0,
            .rounded => 12,
            .pill => 18,
        };
    }

    /// True when the bar draws segmented floating islands.
    pub fn barIslands(cfg: *const Config) bool {
        return cfg.bar.islands orelse (cfg.appearance.shape == .pill);
    }

    /// True when the islands are beside the Dock: the default of the islands.
    /// It needs a Dock at the bottom or the top with free sides. A layout of
    /// the user and a vertical bar need the beside_dock key.
    pub fn barBeside(cfg: *const Config) bool {
        const b = &cfg.bar;
        const d = &cfg.dock;
        if (!b.enabled or !cfg.barIslands()) return false;
        if (!d.enabled or d.style == .full) return false;
        if (d.position == .left or d.position == .right) return false;
        return cfg.besideWanted();
    }

    /// The choice of the user, with or without a Dock that has room.
    pub fn besideWanted(cfg: *const Config) bool {
        const b = &cfg.bar;
        const vertical = b.position == .left or b.position == .right;
        return b.beside_dock orelse (!b.custom_layout and !vertical);
    }

    /// The outline of each island. Only the islands use it: a continuous bar is flush.
    pub fn barStyle(cfg: *const Config) BarStyle {
        return cfg.bar.style orelse switch (cfg.appearance.shape) {
            .rect => .rect,
            // A rounded island at bar height is a pill.
            .rounded => .pill,
            .pill => .pill,
        };
    }

    /// True when the bar floats with a margin from the screen edge.
    /// Only the islands float. The style is a setting of the islands, so a
    /// continuous bar stays flush with any style key.
    pub fn barFloats(cfg: *const Config) bool {
        return cfg.barIslands();
    }
};

pub fn minutesMs(minutes: f64) u64 {
    if (!(minutes > 0)) return 0;
    return @intFromFloat(@min(minutes * 60_000, 4e9));
}

/// A parse error: the 1-based line and a short message (static text).
pub const Error = struct {
    line: u32 = 0,
    /// The message in English (for logs and calicoctl replies).
    message: []const u8 = "",
    /// The message in each language (index: i18n.Lang).
    texts: [lang_count][]const u8 = @splat(""),

    const lang_count = @typeInfo(i18n.Lang).@"enum".field_names.len;

    /// The message in the current UI language.
    pub fn text(e: *const Error) []const u8 {
        return e.texts[@backingInt(i18n.lang)];
    }
};

pub fn parse(text: []const u8, err: *Error) error{Invalid}!Config {
    var cfg: Config = .{};
    var section: []const u8 = "";
    var number: u32 = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var joined: [4096]u8 = undefined;
    // Migration: an old icon_pack key sets icon_theme when icon_theme is absent.
    var legacy_theme: ?[]const u8 = null;
    var theme_set = false;
    while (lines.next()) |raw| {
        number += 1;
        const start = number;
        const line = std.mem.trim(u8, stripComment(raw), " \t\r");
        if (line.len == 0) continue;
        if (line[0] == '[') {
            const close = std.mem.indexOfScalar(
                u8,
                line,
                ']',
            ) orelse return fail(err, start, "section_open");
            if (std.mem.trim(
                u8,
                line[close + 1 ..],
                " \t",
            ).len != 0) return fail(err, start, "section_extra");
            section = std.mem.trim(u8, line[1..close], " \t");
            if (section.len == 0) return fail(err, start, "section_empty");
            continue;
        }
        const eq = std.mem.indexOfScalar(
            u8,
            line,
            '=',
        ) orelse return fail(err, start, "not_key_value");
        const key = std.mem.trim(u8, line[0..eq], " \t");
        if (key.len == 0) return fail(err, start, "no_key");
        var value = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (value.len == 0) return fail(err, start, "no_value");
        if (value[0] == '[' and !arrayClosed(value)) {
            // An array over several lines: join them.
            var n: usize = 0;
            if (value.len > joined.len) return fail(err, start, "array_too_long");
            @memcpy(joined[0..value.len], value);
            n = value.len;
            while (true) {
                const more = lines.next() orelse return fail(err, start, "array_open");
                number += 1;
                const part = std.mem.trim(u8, stripComment(more), " \t\r");
                if (n + part.len + 1 > joined.len) return fail(err, start, "array_too_long");
                joined[n] = ' ';
                @memcpy(joined[n + 1 ..][0..part.len], part);
                n += part.len + 1;
                if (arrayClosed(joined[0..n])) break;
            }
            value = joined[0..n];
        }
        if (std.mem.eql(u8, section, "appearance")) {
            if (std.mem.eql(u8, key, "icon_pack")) {
                legacy_theme = legacyPackTheme(value);
                continue;
            }
            if (std.mem.eql(u8, key, "icon_theme")) theme_set = true;
        }
        try apply(&cfg, section, key, value, start, err);
    }
    if (!theme_set) if (legacy_theme) |t| cfg.appearance.icon_theme.set(t);
    return cfg;
}

/// Record a parse error. key is a key of the "services.config" area.
fn fail(err: *Error, line: u32, comptime key: []const u8) error{Invalid} {
    const texts = comptime blk: {
        var all: [Error.lang_count][]const u8 = undefined;
        for (&all, 0..) |*s, i| s.* = i18n.tIn("services.config." ++ key, @fromBackingInt(@intCast(i)));
        break :blk all;
    };
    err.* = .{ .line = line, .message = texts[@backingInt(i18n.Lang.en)], .texts = texts };
    return error.Invalid;
}

fn scanUnquoted(s: []const u8, needle: u8) ?usize {
    var in_str = false;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (in_str and s[i] == '\\') {
            i += 1;
        } else if (s[i] == '"') {
            in_str = !in_str;
        } else if (s[i] == needle and !in_str) return i;
    }
    return null;
}

/// The line without a "#" comment (a "#" inside a string stays).
fn stripComment(line: []const u8) []const u8 {
    return if (scanUnquoted(line, '#')) |i| line[0..i] else line;
}

fn arrayClosed(value: []const u8) bool {
    return scanUnquoted(value, ']') != null;
}

const Value = struct {
    text: []const u8,
    line: u32,
    err: *Error,

    fn boolean(v: Value) !bool {
        if (std.mem.eql(u8, v.text, "true")) return true;
        if (std.mem.eql(u8, v.text, "false")) return false;
        return fail(v.err, v.line, "need_bool");
    }

    fn integer(v: Value, comptime T: type, min: T, max: T) !T {
        const n = std.fmt.parseInt(i64, v.text, 10) catch return fail(v.err, v.line, "need_int");
        if (n < min or n > max) return fail(v.err, v.line, "out_of_range");
        return @intCast(n);
    }

    fn number(v: Value, min: f64, max: f64) !f64 {
        const n = std.fmt.parseFloat(f64, v.text) catch return fail(v.err, v.line, "need_number");
        if (!(n >= min and n <= max)) return fail(v.err, v.line, "out_of_range");
        return n;
    }

    fn string(v: Value, buffer: []u8) ![]const u8 {
        const s = unquote(v.text, buffer) orelse return fail(v.err, v.line, "need_string");
        return s;
    }

    fn choice(v: Value, comptime E: type) !E {
        var buffer: [32]u8 = undefined;
        const s = try v.string(&buffer);
        if (E == Language and std.mem.eql(u8, s, "ja")) return .auto;
        // At bar height the old rounded style looked the same as pill.
        if (E == BarStyle and std.mem.eql(u8, s, "rounded")) return .pill;
        return std.meta.stringToEnum(E, s) orelse fail(v.err, v.line, "bad_enum");
    }
    fn hexColor(v: Value) !u24 {
        var buf: [16]u8 = undefined;
        return parseHexColor(try v.string(&buf)) orelse fail(v.err, v.line, "need_color");
    }
};

fn applyAuto(s: anytype, key: []const u8, v: Value) !bool {
    const st = @typeInfo(@TypeOf(s.*)).@"struct";
    inline for (st.field_names, st.field_types) |fname, ftype| {
        if (std.mem.eql(u8, key, fname)) {
            const ti = @typeInfo(ftype);
            if (ftype == bool) {
                @field(s, fname) = try v.boolean();
                return true;
            } else if (ftype == ?bool) {
                @field(s, fname) = try v.boolean();
                return true;
            } else if (ti == .@"enum") {
                @field(s, fname) = try v.choice(ftype);
                return true;
            } else if (ti == .optional and @typeInfo(ti.optional.child) == .@"enum") {
                @field(s, fname) = try v.choice(ti.optional.child);
                return true;
            } else if (ti == .@"struct" and @hasDecl(ftype, "set") and
                @hasField(ftype, "bytes"))
            {
                var buf: [@sizeOf(@FieldType(ftype, "bytes"))]u8 = undefined;
                @field(s, fname).set(try v.string(&buf));
                return true;
            }
        }
    }
    return false;
}

fn applyNum(s: anytype, key: []const u8, v: Value, comptime specs: anytype) !bool {
    inline for (specs) |sp| if (std.mem.eql(u8, key, sp[0])) {
        const T = @FieldType(@TypeOf(s.*), sp[0]);
        const B = if (@typeInfo(T) == .optional) @typeInfo(T).optional.child else T;
        @field(s, sp[0]) = if (B == f64)
            try v.number(sp[1], sp[2])
        else
            try v.integer(B, sp[1], sp[2]);
        return true;
    };
    return false;
}

/// The range of each number key: .{ key, min, max } in each section.
/// apply() checks the values with it. "config describe" prints it.
pub const num_ranges = .{
    .bar = .{.{ "height", bar_height_min, bar_height_max }},
    .dock = .{
        .{ "icon_size", dock_icon_min, dock_icon_max }, .{ "radius", 0, 36 },
        .{ "margin", 0, 32 },                           .{ "opacity", 30, 100 },
    },
    .notifications = .{.{ "timeout_ms", 1000, 120_000 }},
    .lock = .{ .{ "lock_after_min", 0, 1440 }, .{ "screen_off_after_min", 0, 1440 } },
    .appearance = .{
        .{ "glass_opacity", 20, 100 }, .{ "font_scale", 0.85, 1.40 }, .{ "glass_rim", 0, 200 },
        .{ "glass_tint", 0, 200 },     .{ "cursor_size", 0, 128 },
    },
    .hyprland = .{
        .{ "scroll_column_width", 0.30, 1.0 }, .{ "scroll_follow_focus", 0, 2 },
        .{ "gaps_in", 0, 32 },                 .{ "gaps_out", 0, 48 },
        .{ "border_size", 0, 6 },              .{ "rounding", 0, 24 },
        .{ "blur_size", 1, 20 },               .{ "blur_passes", 1, 5 },
        .{ "blur_vibrancy", 0.0, 1.0 },        .{ "blur_noise", 0.0, 0.2 },
        .{ "shadow_range", 4, 80 },            .{ "inactive_opacity", 0.60, 1.0 },
        .{ "follow_mouse", 0, 2 },             .{ "sensitivity", -1.0, 1.0 },
        .{ "kb_repeat_rate", 10, 100 },        .{ "kb_repeat_delay", 150, 1000 },
        .{ "monitor_scale", 1.0, 3.0 },        .{ "monitor_vrr", 0, 2 },
    },
    .widgets = .{.{ "opacity", 30, 100 }},
    .ime = .{.{ "scale", 0.85, 1.60 }},
    .power = .{.{ "hold_ms", 500, 5000 }},
    .osd = .{ .{ "margin_x", 0, 200 }, .{ "margin_y", 0, 200 } },
};

pub fn apply(
    cfg: *Config,
    sec: []const u8,
    key: []const u8,
    text: []const u8,
    line: u32,
    err: *Error,
) !void {
    const eql = std.mem.eql;
    const v: Value = .{ .text = text, .line = line, .err = err };
    if (sec.len == 0) {
        if (eql(u8, key, "version")) cfg.version = try v.integer(u32, 1, 1000);
    } else if (eql(u8, sec, "dock")) {
        const d = &cfg.dock;
        if (try applyAuto(d, key, v)) return;
        if (try applyNum(d, key, v, num_ranges.dock)) return;
        if (eql(u8, key, "pins") or eql(u8, key, "pinned")) d.pins = try pinList(v);
        if (eql(u8, key, "genie_effect")) cfg.hyprland.genie_effect = try v.boolean();
        if (eql(u8, key, "genie_target")) cfg.hyprland.genie_target = try v.choice(GenieTarget);
    } else if (eql(u8, sec, "bar")) {
        const b = &cfg.bar;
        // Older files store show_desktop as a bool: true means the right end.
        if (eql(
            u8,
            key,
            "show_desktop",
        ) and (eql(u8, v.text, "true") or eql(u8, v.text, "false"))) {
            b.show_desktop = if (eql(u8, v.text, "true")) .right else .off;
            return;
        }
        if (eql(u8, key, "islands")) {
            b.islands = try v.boolean();
            return;
        }
        if (try applyAuto(b, key, v)) return;
        if (try applyNum(b, key, v, num_ranges.bar)) return;
        if (eql(u8, key, "capsule_order")) {
            var buf: [64]u8 = undefined;
            b.capsule_order = parseCapsuleOrder(try v.string(&buf)) orelse
                return fail(err, line, "bad_pill_order");
        }
        if (eql(u8, key, "item_order")) {
            var buf: [256]u8 = undefined;
            b.item_order = parseOrder(BarApplet, try v.string(&buf)) orelse
                return fail(err, line, "bad_widget_order");
        }
        if (eql(u8, key, "layout")) {
            var buf: [1024]u8 = undefined;
            if (!bar_cfg.parseLayout(b, try v.string(&buf))) {
                return fail(err, line, "bad_widget_order");
            }
        }
    } else if (eql(u8, sec, "notifications")) {
        if (try applyAuto(&cfg.notifications, key, v)) return;
        _ = try applyNum(&cfg.notifications, key, v, num_ranges.notifications);
    } else if (eql(u8, sec, "lock")) {
        if (try applyAuto(&cfg.lock, key, v)) return;
        _ = try applyNum(&cfg.lock, key, v, num_ranges.lock);
    } else if (eql(u8, sec, "appearance")) {
        const ap = &cfg.appearance;
        if (try applyAuto(ap, key, v)) return;
        if (try applyNum(ap, key, v, num_ranges.appearance)) return;
        inline for (.{ "custom_bg", "custom_card", "custom_text", "custom_accent" }) |cf|
            if (eql(u8, key, cf)) {
                @field(ap, cf) = try v.hexColor();
            };
    } else if (eql(u8, sec, "tiling")) {
        if (try applyAuto(&cfg.tiling, key, v)) return;
        if (eql(u8, key, "workspace_modes")) {
            var buf: [256]u8 = undefined;
            cfg.tiling.ws_modes = parseWsModes(try v.string(&buf));
        }
    } else if (eql(u8, sec, "switcher")) {
        const sw = &cfg.switcher;
        if (eql(u8, key, "style")) {
            var buf: [32]u8 = undefined;
            const s = try v.string(&buf);
            if (eql(u8, s, "flip") or eql(u8, s, "cascade")) {
                sw.style = .flip;
            } else if (eql(u8, s, "cover_flow") or eql(u8, s, "coverflow")) {
                sw.style = .cover_flow;
            } else if (eql(u8, s, "grid")) {
                sw.style = .grid;
            } else if (eql(u8, s, "niri")) {
                sw.style = .niri;
            } else if (eql(u8, s, "umbriel")) {
                sw.style = .umbriel;
            } else return fail(err, line, "bad_enum");
        } else _ = try applyAuto(sw, key, v);
    } else if (eql(u8, sec, "hyprland")) {
        const h = &cfg.hyprland;
        if (try applyAuto(h, key, v)) return;
        if (try applyNum(h, key, v, num_ranges.hyprland)) return;
        if (eql(u8, key, "monitors")) h.monitors = try parseMonitorList(v);
    } else if (eql(u8, sec, "widgets")) {
        const wg = &cfg.widgets;
        if (try applyAuto(wg, key, v)) return;
        if (try applyNum(wg, key, v, num_ranges.widgets)) return;
        if (eql(u8, key, "items")) wg.items = try parseWidgetList(v);
    } else if (eql(u8, sec, "ime")) {
        if (try applyAuto(&cfg.ime, key, v)) return;
        if (try applyNum(&cfg.ime, key, v, num_ranges.ime)) return;
        if (eql(u8, key, "app_rules")) cfg.ime.app_rules = try imeRuleList(v);
    } else if (eql(u8, sec, "power")) {
        if (try applyAuto(&cfg.power, key, v)) return;
        _ = try applyNum(&cfg.power, key, v, num_ranges.power);
    } else if (eql(u8, sec, "desktop") and eql(u8, key, "commands")) {
        cfg.desktop.commands = userCommands(text, line);
    } else if (eql(u8, sec, "launcher") and eql(u8, key, "pages")) {
        cfg.launcher.pages = try pageList(v);
    } else if (eql(u8, sec, "osd")) {
        if (try applyAuto(&cfg.osd, key, v)) return;
        _ = try applyNum(&cfg.osd, key, v, num_ranges.osd);
    } else inline for (.{
        "desktop", "launcher", "sound", "profile", "resources", "advanced",
    }) |sn| {
        if (eql(u8, sec, sn)) _ = try applyAuto(&@field(cfg, sn), key, v);
    }
}

/// The user command list. Broken entries and a broken array are ignored:
/// the entries read before the problem stay, and the file is still valid.
fn userCommands(text: []const u8, line: u32) user_cmds.List {
    var list: user_cmds.List = .{};
    var scratch: Error = .{};
    const add = struct {
        fn f(l: *user_cmds.List, _: Value, item: []const u8) !void {
            if (user_cmds.parseEntry(item)) |c| _ = l.add(c);
        }
    }.f;
    const v: Value = .{ .text = text, .line = line, .err = &scratch };
    // The message key is not shown: the error is dropped.
    parseStrArray(v, "need_string", &list, add) catch {};
    return list;
}

fn parseStrArray(
    v: Value,
    comptime bad_arr: []const u8,
    ctx: anytype,
    comptime on_item: anytype,
) !void {
    const t = v.text;
    if (t.len < 2 or t[0] != '[' or t[t.len - 1] != ']') return fail(v.err, v.line, bad_arr);
    var rest = std.mem.trim(u8, t[1 .. t.len - 1], " \t");
    while (rest.len > 0) {
        if (rest[0] != '"') return fail(v.err, v.line, "array_quoted");
        var end: usize = 1;
        while (end < rest.len and rest[end] != '"') : (end += 1) {
            if (rest[end] == '\\') end += 1;
        }
        if (end >= rest.len) return fail(v.err, v.line, "string_open");
        var buffer: [launcher_pages.item_cap + 64]u8 = undefined;
        const item = unquote(rest[0 .. end + 1], &buffer) orelse
            return fail(v.err, v.line, "string_too_long");
        try on_item(ctx, v, item);
        rest = std.mem.trim(u8, rest[end + 1 ..], " \t");
        if (rest.len == 0) break;
        if (rest[0] != ',') return fail(v.err, v.line, "array_comma");
        rest = std.mem.trim(u8, rest[1..], " \t");
    }
}

fn pinList(v: Value) !Pins {
    var pins: Pins = .{};
    const add = struct {
        fn f(p: *Pins, val: Value, item: []const u8) !void {
            if (!p.add(item) and p.n == max_pins) return fail(val.err, val.line, "too_many_pins");
        }
    }.f;
    try parseStrArray(v, "need_pins", &pins, add);
    return pins;
}

/// Launcher pages. An item that is not valid is ignored (later versions add kinds).
fn pageList(v: Value) !launcher_pages.List {
    var list: launcher_pages.List = .{};
    const add = struct {
        fn f(l: *launcher_pages.List, _: Value, item: []const u8) !void {
            if (launcher_pages.Page.parse(item)) |p| _ = l.append(p);
        }
    }.f;
    try parseStrArray(v, "need_pages", &list, add);
    list.ensureBuiltins();
    return list;
}

fn imeRuleList(v: Value) !ime_rules.List {
    var list: ime_rules.List = .{};
    const add = struct {
        fn f(l: *ime_rules.List, val: Value, item: []const u8) !void {
            const rule = ime_rules.Rule.parse(item) orelse
                return fail(val.err, val.line, "bad_ime_rule");
            if (!l.put(rule)) return fail(val.err, val.line, "too_many_ime_rules");
        }
    }.f;
    try parseStrArray(v, "need_ime_rules", &list, add);
    return list;
}

fn parseWidgetSpec(item: []const u8) ?WidgetSpec {
    const colon = std.mem.indexOfScalar(u8, item, ':') orelse return null;
    const kind = std.meta.stringToEnum(WidgetKind, item[0..colon]) orelse return null;
    var parts = std.mem.splitScalar(u8, item[colon + 1 ..], ',');
    const x = std.fmt.parseInt(i16, parts.next() orelse return null, 10) catch return null;
    const y = std.fmt.parseInt(i16, parts.next() orelse return null, 10) catch return null;
    const w = std.fmt.parseInt(u16, parts.next() orelse return null, 10) catch return null;
    const h = std.fmt.parseInt(u16, parts.next() orelse return null, 10) catch return null;
    if (w < 120 or w > 1200 or h < 80 or h > 900) return null;
    return .{ .kind = kind, .x = x, .y = y, .w = w, .h = h };
}

fn parseWidgetList(v: Value) !WidgetList {
    var list: WidgetList = .{};
    const add = struct {
        fn f(l: *WidgetList, val: Value, item: []const u8) !void {
            // Skip kinds that the shell no longer has (for example the old
            // "system" and "quick" widgets), so that old files still load.
            if (unknownWidgetKind(item)) return;
            const spec = parseWidgetSpec(item) orelse
                return fail(val.err, val.line, "bad_widget");
            _ = l.add(spec);
        }
    }.f;
    try parseStrArray(v, "need_widgets", &list, add);
    return list;
}

/// True when the item names a well-formed kind that is not a WidgetKind.
fn unknownWidgetKind(item: []const u8) bool {
    const end = std.mem.indexOfScalar(u8, item, ':') orelse item.len;
    const name = item[0..end];
    if (name.len == 0) return false;
    for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return false;
    return std.meta.stringToEnum(WidgetKind, name) == null;
}

pub fn parseHexColor(text: []const u8) ?u24 {
    const raw = std.mem.trim(u8, text, " \t");
    const hex = if (std.mem.startsWith(u8, raw, "#")) raw[1..] else raw;
    if (hex.len != 6) return null;
    return std.fmt.parseInt(u24, hex, 16) catch null;
}

pub fn formatHexColor(buf: *[7]u8, hex: u24) []const u8 {
    return std.fmt.bufPrint(buf, "#{X:0>6}", .{hex}) catch "#000000";
}

pub fn githubHandle(raw: []const u8) []const u8 {
    var s = std.mem.trim(u8, raw, " \t/");
    for ([_][]const u8{ "https://github.com/", "http://github.com/", "github.com/" }) |prefix| {
        if (std.mem.startsWith(u8, s, prefix)) {
            s = s[prefix.len..];
            break;
        }
    }
    if (std.mem.startsWith(u8, s, "@")) s = s[1..];
    if (std.mem.indexOfScalar(u8, s, '/')) |slash| s = s[0..slash];
    return std.mem.trim(u8, s, " \t");
}

pub fn githubUrl(buf: *[160]u8, raw: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, raw, " \t");
    if (trimmed.len == 0) return null;
    if (std.mem.startsWith(u8, trimmed, "https://") or std.mem.startsWith(u8, trimmed, "http://")) {
        return std.fmt.bufPrint(buf, "{s}", .{trimmed}) catch null;
    }
    const handle = githubHandle(trimmed);
    if (handle.len == 0) return null;
    return std.fmt.bufPrint(buf, "https://github.com/{s}", .{handle}) catch null;
}

/// Reads a comma-separated list of E tags as a full order of E.
/// The listed tags come first. The missing tags follow in enum order.
/// The result is null for an unknown tag or an empty list.
pub fn parseOrder(comptime E: type, text: []const u8) ?[std.enums.values(E).len]E {
    const all = std.enums.values(E);
    var out: [all.len]E = undefined;
    var n: usize = 0;
    var it = std.mem.tokenizeAny(u8, text, ", \t");
    while (it.next()) |tok| {
        const item = std.meta.stringToEnum(E, tok) orelse return null;
        if (std.mem.indexOfScalar(E, out[0..n], item) != null) continue;
        out[n] = item;
        n += 1;
    }
    if (n == 0) return null;
    for (all) |item| {
        if (std.mem.indexOfScalar(E, out[0..n], item) != null) continue;
        out[n] = item;
        n += 1;
    }
    return out;
}

/// Writes an order as comma-separated tags (the parseOrder format).
pub fn formatOrder(comptime E: type, buf: []u8, order: []const E) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (order, 0..) |item, i| {
        w.print("{s}{s}", .{ if (i > 0) "," else "", @tagName(item) }) catch return "";
    }
    return w.buffered();
}

pub fn parseCapsuleOrder(text: []const u8) ?[4]CapsuleItem {
    return parseOrder(CapsuleItem, text);
}

pub fn formatCapsuleOrder(buf: *[64]u8, order: [4]CapsuleItem) []const u8 {
    return formatOrder(CapsuleItem, buf, &order);
}

pub fn parseWsModes(text: []const u8) [16]?LayoutMode {
    var out: [16]?LayoutMode = @splat(null);
    var it = std.mem.tokenizeAny(u8, text, ", \t");
    while (it.next()) |tok| {
        const colon = std.mem.indexOfScalar(u8, tok, ':') orelse continue;
        const id = std.fmt.parseInt(u8, tok[0..colon], 10) catch continue;
        if (id < 1 or id > 16) continue;
        const mode = std.meta.stringToEnum(LayoutMode, tok[colon + 1 ..]) orelse continue;
        out[id - 1] = mode;
    }
    return out;
}

pub fn formatWsModes(buf: *[256]u8, modes: [16]?LayoutMode) []const u8 {
    var pos: usize = 0;
    for (modes, 0..) |m_opt, i| {
        const m = m_opt orelse continue;
        const part = std.fmt.bufPrint(buf[pos..], "{s}{d}:{s}", .{ if (pos > 0) "," else "", i + 1, @tagName(m) }) catch break;
        pos += part.len;
    }
    return buf[0..pos];
}

fn parseMonitorRule(item: []const u8) ?MonitorRule {
    var parts = std.mem.splitScalar(u8, item, '|');
    var r: MonitorRule = .{};
    const out = std.mem.trim(u8, parts.next() orelse return null, " \t");
    if (out.len == 0) return null;
    r.output.set(out);
    if (parts.next()) |mode| r.mode.set(std.mem.trim(u8, mode, " \t"));
    if (parts.next()) |pos| {
        if (std.mem.indexOfScalar(u8, pos, ',')) |comma| {
            r.x = std.fmt.parseInt(i32, pos[0..comma], 10) catch 0;
            r.y = std.fmt.parseInt(i32, pos[comma + 1 ..], 10) catch 0;
        }
    }
    if (parts.next()) |sc| r.scale = std.math.clamp(std.fmt.parseFloat(f64, sc) catch 1.0, 0.5, 4.0);
    if (parts.next()) |tr| r.transform = @min(@as(u8, 7), std.fmt.parseInt(u8, tr, 10) catch 0);
    if (parts.next()) |bd| {
        const b = std.fmt.parseInt(u8, bd, 10) catch 8;
        r.bitdepth = if (b == 10) 10 else 8;
    }
    if (parts.next()) |cm_s| r.cm = std.meta.stringToEnum(ColorMgmt, cm_s) orelse .srgb;
    if (parts.next()) |vrr_s| r.vrr = @min(@as(u8, 2), std.fmt.parseInt(u8, vrr_s, 10) catch 0);
    if (parts.next()) |sb| r.sdr_brightness = std.math.clamp(std.fmt.parseFloat(f64, sb) catch 1.0, 0.5, 2.0);
    if (parts.next()) |ss| r.sdr_saturation = std.math.clamp(std.fmt.parseFloat(f64, ss) catch 1.0, 0.5, 1.5);
    if (parts.next()) |dis| r.disabled = std.mem.eql(u8, dis, "1") or std.mem.eql(u8, dis, "true");
    if (parts.next()) |mir| r.mirror.set(std.mem.trim(u8, mir, " \t"));
    return r;
}

fn parseMonitorList(v: Value) !MonitorList {
    var list: MonitorList = .{};
    const add = struct {
        fn f(l: *MonitorList, val: Value, item: []const u8) !void {
            const rule = parseMonitorRule(item) orelse
                return fail(val.err, val.line, "bad_monitor");
            _ = l.upsert(rule);
        }
    }.f;
    try parseStrArray(v, "need_monitors", &list, add);
    return list;
}

pub fn monitorArrayLiteral(a: std.mem.Allocator, list: *const MonitorList) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(a, '[');
    for (list.slice(), 0..) |r, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        var buf: [320]u8 = undefined;
        const fmt = "{s}|{s}|{d},{d}|{d:.2}|{d}|{d}|{s}|{d}|{d:.2}|{d:.2}|{d}|{s}";
        const raw = std.fmt.bufPrint(&buf, fmt, .{
            r.output.slice(), r.mode.slice(), r.x, r.y, r.scale, r.transform, r.bitdepth,
            @tagName(r.cm), r.vrr, r.sdr_brightness, r.sdr_saturation,
            @as(u8, if (r.disabled) 1 else 0), r.mirror.slice(),
        }) catch continue;
        const q = try quote(a, raw);
        defer a.free(q);
        try out.appendSlice(a, q);
    }
    try out.append(a, ']');
    return out.toOwnedSlice(a);
}

/// The content of a "quoted" string with escapes, or null.
pub fn unquote(value: []const u8, buffer: []u8) ?[]const u8 {
    if (value.len < 2 or value[0] != '"' or value[value.len - 1] != '"') return null;
    var n: usize = 0;
    var i: usize = 1;
    while (i < value.len - 1) : (i += 1) {
        var byte = value[i];
        if (byte == '"') return null;
        if (byte == '\\') {
            i += 1;
            if (i >= value.len - 1) return null;
            byte = switch (value[i]) {
                'n' => '\n',
                't' => '\t',
                '"', '\\' => value[i],
                else => return null,
            };
        }
        if (n == buffer.len) return null;
        buffer[n] = byte;
        n += 1;
    }
    return buffer[0..n];
}

// --- values as TOML text ------------------------------------------------------

pub fn quote(a: std.mem.Allocator, value: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(a, '"');
    for (value) |byte| switch (byte) {
        '"', '\\' => {
            try out.append(a, '\\');
            try out.append(a, byte);
        },
        '\n' => try out.appendSlice(a, "\\n"),
        '\t' => try out.appendSlice(a, "\\t"),
        else => try out.append(a, byte),
    };
    try out.append(a, '"');
    return out.toOwnedSlice(a);
}

pub fn stringArray(a: std.mem.Allocator, pins: *const Pins) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(a, '[');
    for (0..pins.n) |i| {
        if (i > 0) try out.appendSlice(a, ", ");
        try out.appendSlice(a, try quote(a, pins.get(i)));
    }
    try out.append(a, ']');
    return out.toOwnedSlice(a);
}

pub fn widgetArrayLiteral(a: std.mem.Allocator, list: *const WidgetList) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(a, '[');
    for (list.slice(), 0..) |w, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        var buf: [96]u8 = undefined;
        const spec = std.fmt.bufPrint(&buf, "\"{s}:{d},{d},{d},{d}\"", .{ @tagName(w.kind), w.x, w.y, w.w, w.h }) catch continue;
        try out.appendSlice(a, spec);
    }
    try out.append(a, ']');
    return out.toOwnedSlice(a);
}

/// The file text with "key = literal" in [section] ("" for the top), or
/// without the key when literal is null. An existing line is replaced in
/// place (also an array over several lines); a new key goes to the end of
/// its section; a new section goes to the end of the file.
pub fn setValue(a: std.mem.Allocator, text: []const u8, section: []const u8, key: []const u8, literal: ?[]const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var current: []const u8 = "";
    var seen_section = section.len == 0;
    var done = false;
    // End of the last non-empty line of the wanted section in out.
    var insert_at: ?usize = if (section.len == 0) 0 else null;
    var top_content = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (lines.next()) |raw| {
        if (!first) try out.append(a, '\n');
        first = false;
        const line = std.mem.trim(u8, stripComment(raw), " \t\r");
        if (line.len > 0 and line[0] == '[') {
            const close = std.mem.indexOfScalar(u8, line, ']') orelse line.len;
            current = std.mem.trim(u8, line[1..close], " \t");
            if (std.mem.eql(u8, current, section)) {
                seen_section = true;
                try out.appendSlice(a, raw);
                insert_at = out.items.len;
                continue;
            }
        } else if (!done and std.mem.eql(u8, current, section) and line.len > 0) {
            if (std.mem.indexOfScalar(u8, line, '=')) |eq| {
                if (std.mem.eql(u8, std.mem.trim(u8, line[0..eq], " \t"), key)) {
                    done = true;
                    const value = std.mem.trim(u8, line[eq + 1 ..], " \t");
                    if (value.len > 0 and value[0] == '[' and !arrayClosed(value)) {
                        // Skip the continuation lines of an old array.
                        var tail: std.ArrayList(u8) = .empty;
                        try tail.appendSlice(a, value);
                        while (lines.next()) |more| {
                            try tail.appendSlice(a, std.mem.trim(u8, stripComment(more), " \t\r"));
                            if (arrayClosed(tail.items)) break;
                        }
                    }
                    if (literal) |lit| {
                        try out.print(a, "{s} = {s}", .{ key, lit });
                    } else if (out.items.len > 0 and out.items[out.items.len - 1] == '\n') {
                        out.items.len -= 1;
                    }
                    insert_at = out.items.len;
                    continue;
                }
            }
            if (section.len == 0) top_content = true;
        }
        try out.appendSlice(a, raw);
        if (line.len > 0 and std.mem.eql(u8, current, section) and !(line[0] == '[')) insert_at = out.items.len;
    }
    if (done or literal == null) return out.toOwnedSlice(a);
    const lit = literal.?;
    if (seen_section and insert_at != null) {
        const at = insert_at.?;
        const piece = if (section.len == 0 and !top_content and at == 0)
            try std.fmt.allocPrint(a, "{s} = {s}\n", .{ key, lit })
        else
            try std.fmt.allocPrint(a, "\n{s} = {s}", .{ key, lit });
        try out.insertSlice(a, at, piece);
        return out.toOwnedSlice(a);
    }
    if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') try out.append(a, '\n');
    if (out.items.len > 0) try out.append(a, '\n');
    try out.print(a, "[{s}]\n{s} = {s}\n", .{ section, key, lit });
    return out.toOwnedSlice(a);
}

/// "Reduce motion" (design 5.8): springs and long moves become a t.fast
/// fade; translation and scale jump to their end.
pub fn calm(m: zui.Motion) zui.Motion {
    if (!reduce_motion) return m;
    var out = m;
    out.repeat = 1;
    out.alternate = false;
    out.delay_ms = 0;
    switch (m.property) {
        .translation, .scale => {
            out.from = m.to;
            out.duration_ms = 1;
            out.curve = theme.out;
        },
        .opacity, .tone => {
            out.duration_ms = @min(m.duration_ms, theme.t_fast_ms);
            out.curve = theme.out;
        },
    }
    return out;
}
