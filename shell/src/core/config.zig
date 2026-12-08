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
pub const launcher_pages = @import("launcher_pages.zig");

pub const dir_name = "calico-shell";
pub const file_name = "shell.toml";
/// The first lines of a new shell.toml. The shell and the settings app write the same text.
/// This text is a file comment, not UI text, so it stays English in every language.
pub const file_header = "# Calico settings. The settings app (calico-shell settings) also " ++
    "writes this file.\nversion = 1\n";

pub const Autohide = enum { overlap, always, never };
pub const DockPosition = enum(u8) { bottom, left, right, top };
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
pub const CapsuleMode = enum(u8) { smart, combo };
/// Outline of the bar or of each bar island.
/// parallelogram: slanted ends. diamond: pointed ends. chevron: arrow (point right, notch left).
/// notch: cut top-left and bottom-right corners.
/// The look of the bar islands ([bar] island_look).
/// separate: each island floats alone.
/// nested: the islands of one bar zone are capsules in one tray.
pub const IslandLook = enum(u8) { separate, nested };

pub const BarStyle = enum(u8) {
    rect,
    rounded,
    pill,
    parallelogram,
    diamond,
    chevron,
    notch,
    custom,
};
/// The right end of the custom bar style (surfaces/bar_shape.zig).
pub const ShapeEnd = enum(u8) { mirror, rotate, shift };
pub const CapsuleItem = enum(u8) { music, window, weather, clock };
pub const GenieTarget = enum(u8) { dock, bar };
pub const ColorMgmt = enum(u8) { srgb, edid, wide, hdr, hdredid };
pub const PowerConfirmMode = enum(u8) { hold, confirm, instant };
pub const LauncherView = enum { grid, list };
pub const Accent = theme.AccentPreset;
pub const BarPosition = enum(u8) { top, bottom, left, right };
/// Which end of the bar holds the minimize (show desktop) nub.
pub const EdgeSide = enum(u8) { off, left, right };
pub const BarZone = enum(u8) { off, left, center, right };
/// Bar applets. The enum order is the default draw order inside a zone.
pub const BarApplet = enum(u8) {
    launcher, workspaces, apps, clock, media, tray, resources,
    ime, tiling, volume, network, notifications, power,
};
pub const AppletOrder = [std.enums.values(BarApplet).len]BarApplet;
pub const default_applet_order: AppletOrder = .{
    .launcher, .workspaces, .apps,   .clock,   .media,         .tray,  .resources,
    .ime,      .tiling,     .volume, .network, .notifications, .power,
};
pub const LayoutMode = enum(u8) { tile, scroll, float };
pub const TileKind = enum(u8) { dwindle, master };
pub const SwitcherStyle = enum(u8) { flip, cover_flow, grid };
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
    return category_ids[@intFromEnum(cat)];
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

pub const bar_height_min: u16 = 26;
pub const bar_height_max: u16 = 48;

pub fn FixedText(comptime cap: usize) type {
    return struct {
        const Self = @This();
        bytes: [cap]u8 = @splat(0),
        len: u16 = 0,

        pub fn slice(t: *const Self) []const u8 {
            return t.bytes[0..t.len];
        }

        pub fn set(t: *Self, value: []const u8) void {
            const s = std.fmt.bufPrint(&t.bytes, "{s}", .{value[0..@min(value.len, cap)]}) catch "";
            t.len = @intCast(s.len);
        }

        pub fn fmt(t: *Self, comptime f: []const u8, args: anytype) void {
            const s: []const u8 = std.fmt.bufPrint(&t.bytes, f, args) catch "";
            t.len = @intCast(s.len);
        }

        pub fn eql(a: Self, b: Self) bool {
            return std.mem.eql(u8, a.slice(), b.slice());
        }

        pub fn eqlStr(a: *const Self, s: []const u8) bool {
            return std.mem.eql(u8, a.slice(), s);
        }
    };
}

pub const SmallText = FixedText(64);
pub const FixedPath = FixedText(256);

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

    pub const Dock = struct {
        enabled: bool = true,
        /// null: no "pins" key (default_pins).
        pins: ?Pins = null,
        autohide: Autohide = .overlap,
        magnify: bool = true,
        /// false: the dock has no app library button.
        show_library: bool = true,
        icon_size: u16 = 52,
        position: DockPosition = .bottom,
        style: DockStyle = .glass,
        radius: u16 = 22,
        margin: u16 = 8,
        opacity: u16 = 100,
    };
    pub const Bar = struct {
        enabled: bool = true,
        position: BarPosition = .top,
        height: u16 = 32,
        clock_seconds: bool = false,
        clock_date: bool = true,
        clock_24h: bool = true,
        item_launcher: BarZone = .left,
        item_workspaces: BarZone = .left,
        item_apps: BarZone = .left,
        item_clock: BarZone = .center,
        item_media: BarZone = .right,
        item_tray: BarZone = .right,
        item_ime: BarZone = .right,
        item_tiling: BarZone = .right,
        item_volume: BarZone = .right,
        item_network: BarZone = .right,
        item_notifications: BarZone = .right,
        item_power: BarZone = .right,
        item_resources: BarZone = .right,
        /// Draw order of the applets. A zone draws its applets in this order.
        item_order: AppletOrder = default_applet_order,
        show_desktop: EdgeSide = .right,
        capsule_mode: CapsuleMode = .smart,
        capsule_order: [4]CapsuleItem = .{ .music, .window, .weather, .clock },
        capsule_music: bool = true,
        capsule_window: bool = true,
        capsule_weather: bool = false,
        capsule_clock: bool = true,
        /// true: each region floats in its own island. false: one continuous bar.
        /// null: follow the appearance shape (pill gives islands).
        islands: ?bool = null,
        island_look: IslandLook = .separate,
        /// true: the islands are at the two sides of the Dock. The bar has
        /// no strip of its own at a screen edge.
        beside_dock: bool = false,
        /// The outline of the bar or of each island. null: follow the appearance shape.
        style: ?BarStyle = null,
        /// The custom style: the left end as "x,y x,y ..." (surfaces/bar_shape.zig).
        custom_shape: FixedText(96) = .{},
        custom_end: ShapeEnd = .mirror,
        /// true: replace tray icons with SVG files from the override folders.
        icon_override: bool = true,
        /// The first override folder. "~" means the home folder.
        /// Empty: use only the default folders.
        icon_override_dir: FixedPath = .{},

        /// The zone of applet a (the item_<applet> key).
        pub fn zoneOf(b: Bar, a: BarApplet) BarZone {
            return switch (a) {
                inline else => |tag| @field(b, "item_" ++ @tagName(tag)),
            };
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

    /// The outline of each island. Only the islands use it: a continuous bar is flush.
    pub fn barStyle(cfg: *const Config) BarStyle {
        return cfg.bar.style orelse switch (cfg.appearance.shape) {
            .rect => .rect,
            .rounded => .rounded,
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
        return e.texts[@intFromEnum(i18n.lang)];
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
        for (&all, 0..) |*s, i| s.* = i18n.tIn("services.config." ++ key, @enumFromInt(i));
        break :blk all;
    };
    err.* = .{ .line = line, .message = texts[@intFromEnum(i18n.Lang.en)], .texts = texts };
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

fn apply(cfg: *Config, sec: []const u8, key: []const u8, text: []const u8,
    line: u32, err: *Error) !void {
    const eql = std.mem.eql;
    const v: Value = .{ .text = text, .line = line, .err = err };
    if (sec.len == 0) {
        if (eql(u8, key, "version")) cfg.version = try v.integer(u32, 1, 1000);
    } else if (eql(u8, sec, "dock")) {
        const d = &cfg.dock;
        if (try applyAuto(d, key, v)) return;
        if (try applyNum(d, key, v, .{
            .{ "icon_size", dock_icon_min, dock_icon_max },
            .{ "radius", 0, 36 }, .{ "margin", 0, 32 }, .{ "opacity", 30, 100 },
        })) return;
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
        if (eql(u8, key, "height")) b.height = try v.integer(u16, bar_height_min, bar_height_max);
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
    } else if (eql(u8, sec, "notifications")) {
        if (try applyAuto(&cfg.notifications, key, v)) return;
        _ = try applyNum(&cfg.notifications, key, v, .{.{ "timeout_ms", 1000, 120_000 }});
    } else if (eql(u8, sec, "lock")) {
        if (try applyAuto(&cfg.lock, key, v)) return;
        _ = try applyNum(&cfg.lock, key, v, .{
            .{ "lock_after_min", 0, 1440 }, .{ "screen_off_after_min", 0, 1440 },
        });
    } else if (eql(u8, sec, "appearance")) {
        const ap = &cfg.appearance;
        if (try applyAuto(ap, key, v)) return;
        if (try applyNum(ap, key, v, .{
            .{ "glass_opacity", 20, 100 }, .{ "font_scale", 0.85, 1.40 },
            .{ "glass_rim", 0, 200 },      .{ "glass_tint", 0, 200 },
            .{ "cursor_size", 0, 128 },
        })) return;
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
            } else return fail(err, line, "bad_enum");
        } else _ = try applyAuto(sw, key, v);
    } else if (eql(u8, sec, "hyprland")) {
        const h = &cfg.hyprland;
        if (try applyAuto(h, key, v)) return;
        if (try applyNum(h, key, v, .{
            .{ "scroll_column_width", 0.30, 1.0 }, .{ "scroll_follow_focus", 0, 2 },
            .{ "gaps_in", 0, 32 },                 .{ "gaps_out", 0, 48 },
            .{ "border_size", 0, 6 },              .{ "rounding", 0, 24 },
            .{ "blur_size", 1, 20 },               .{ "blur_passes", 1, 5 },
            .{ "blur_vibrancy", 0.0, 1.0 },        .{ "blur_noise", 0.0, 0.2 },
            .{ "shadow_range", 4, 80 },            .{ "inactive_opacity", 0.60, 1.0 },
            .{ "follow_mouse", 0, 2 },             .{ "sensitivity", -1.0, 1.0 },
            .{ "kb_repeat_rate", 10, 100 },        .{ "kb_repeat_delay", 150, 1000 },
            .{ "monitor_scale", 1.0, 3.0 },        .{ "monitor_vrr", 0, 2 },
        })) return;
        if (eql(u8, key, "monitors")) h.monitors = try parseMonitorList(v);
    } else if (eql(u8, sec, "widgets")) {
        const wg = &cfg.widgets;
        if (try applyAuto(wg, key, v)) return;
        if (try applyNum(wg, key, v, .{.{ "opacity", 30, 100 }})) return;
        if (eql(u8, key, "items")) wg.items = try parseWidgetList(v);
    } else if (eql(u8, sec, "ime")) {
        if (try applyAuto(&cfg.ime, key, v)) return;
        if (try applyNum(&cfg.ime, key, v, .{.{ "scale", 0.85, 1.60 }})) return;
        if (eql(u8, key, "app_rules")) cfg.ime.app_rules = try imeRuleList(v);
    } else if (eql(u8, sec, "power")) {
        if (try applyAuto(&cfg.power, key, v)) return;
        _ = try applyNum(&cfg.power, key, v, .{.{ "hold_ms", 500, 5000 }});
    } else if (eql(u8, sec, "desktop") and eql(u8, key, "commands")) {
        cfg.desktop.commands = userCommands(text, line);
    } else if (eql(u8, sec, "launcher") and eql(u8, key, "pages")) {
        cfg.launcher.pages = try pageList(v);
    } else inline for (.{ "desktop", "launcher", "sound", "profile", "resources" }) |sn| {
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

// --- tests ------------------------------------------------------------------

test "defaults: an empty or missing file" {
    var err: Error = .{};
    const cfg = try parse("", &err);
    try std.testing.expect(cfg.dock.enabled);
    try std.testing.expectEqual(Autohide.overlap, cfg.dock.autohide);
    try std.testing.expect(cfg.dock.magnify);
    try std.testing.expect(cfg.dock.show_library);
    try std.testing.expectEqual(@as(u16, 52), cfg.dock.icon_size);
    try std.testing.expect(cfg.dock.pins == null);
    try std.testing.expectEqual(default_pins.len, cfg.pins().n);
    try std.testing.expect(!cfg.bar.clock_seconds);
    try std.testing.expect(!cfg.widgets.clock_seconds);
    try std.testing.expectEqual(SwitcherStyle.flip, cfg.switcher.style);
    try std.testing.expect(cfg.switcher.reflections and cfg.switcher.hover_lift and cfg.switcher.morph and cfg.switcher.search and cfg.switcher.window_snap);
    try std.testing.expect(cfg.desktop.icons);
    try std.testing.expect(cfg.desktop.icon_size == null and cfg.desktop.sort == null);
    try std.testing.expect(!cfg.notifications.dnd);
    try std.testing.expectEqual(@as(u32, 5000), cfg.notifications.timeout_ms);
    try std.testing.expectEqual(@as(u64, 600_000), minutesMs(cfg.lock.lock_after_min));
    try std.testing.expectEqual(@as(u64, 0), minutesMs(cfg.lock.screen_off_after_min));
    try std.testing.expect(!cfg.appearance.reduce_motion);
    try std.testing.expectEqual(LauncherView.grid, cfg.launcher.view);
}

test "parse every option" {
    const text =
        \\version = 1
        \\# comment
        \\[dock]
        \\enabled = false   # trailing comment
        \\pins = ["a.desktop", "b#c.desktop"]
        \\autohide = "always"
        \\magnify = false
        \\show_library = false
        \\icon_size = 64
        \\[bar]
        \\clock_seconds = true
        \\left = ["workspaces"]
        \\[desktop]
        \\icons = false
        \\icon_size = "large"
        \\sort = "mtime"
        \\[notifications]
        \\dnd = true
        \\timeout_ms = 8000
        \\[lock]
        \\lock_after_min = 0.5
        \\screen_off_after_min = 3
        \\[appearance]
        \\reduce_motion = true
        \\[launcher]
        \\view = "list"
        \\[future]
        \\anything = whatever
        \\
    ;
    var err: Error = .{};
    const cfg = try parse(text, &err);
    try std.testing.expect(!cfg.dock.enabled);
    try std.testing.expectEqual(@as(usize, 2), cfg.dock.pins.?.n);
    try std.testing.expectEqualStrings("b#c.desktop", cfg.dock.pins.?.get(1));
    try std.testing.expectEqual(Autohide.always, cfg.dock.autohide);
    try std.testing.expect(!cfg.dock.magnify);
    try std.testing.expect(!cfg.dock.show_library);
    try std.testing.expectEqual(@as(u16, 64), cfg.dock.icon_size);
    try std.testing.expect(cfg.bar.clock_seconds);
    try std.testing.expect(!cfg.desktop.icons);
    try std.testing.expectEqual(DeskSize.large, cfg.desktop.icon_size.?);
    try std.testing.expectEqual(DeskSort.mtime, cfg.desktop.sort.?);
    try std.testing.expect(cfg.notifications.dnd);
    try std.testing.expectEqual(@as(u32, 8000), cfg.notifications.timeout_ms);
    try std.testing.expectEqual(@as(u64, 30_000), minutesMs(cfg.lock.lock_after_min));
    try std.testing.expectEqual(@as(u64, 180_000), minutesMs(cfg.lock.screen_off_after_min));
    try std.testing.expect(cfg.appearance.reduce_motion);
    try std.testing.expectEqual(LauncherView.list, cfg.launcher.view);
    try std.testing.expectEqual(@as(?bool, null), cfg.ime.overlay);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), cfg.ime.scale, 0.001);
    const ime_off = try parse("[ime]\noverlay = false\nscale = 1.3\n", &err);
    try std.testing.expectEqual(@as(?bool, false), ime_off.ime.overlay);
    try std.testing.expectApproxEqAbs(@as(f64, 1.3), ime_off.ime.scale, 0.001);
}

test "an empty pin list and a list over several lines" {
    var err: Error = .{};
    const empty = try parse("[dock]\npins = []\n", &err);
    try std.testing.expectEqual(@as(usize, 0), empty.dock.pins.?.n);
    try std.testing.expectEqual(@as(usize, 0), empty.pins().n);
    const multi = try parse("[dock]\npins = [\n  \"x.desktop\", # one\n  \"y.desktop\",\n]\nmagnify = false\n", &err);
    try std.testing.expectEqual(@as(usize, 2), multi.dock.pins.?.n);
    try std.testing.expect(!multi.dock.magnify);
}

test "errors carry the line number" {
    const cases = [_]struct { text: []const u8, line: u32 }{
        .{ .text = "[dock]\nenabled = yes\n", .line = 2 },
        .{ .text = "\n\n[dock\n", .line = 3 },
        .{ .text = "[bar]\nclock_seconds\n", .line = 2 },
        .{ .text = "[dock]\nicon_size = 500\n", .line = 2 },
        .{ .text = "[dock]\nautohide = \"sometimes\"\n", .line = 2 },
        .{ .text = "[dock]\nautohide = overlap\n", .line = 2 },
        .{ .text = "[notifications]\ntimeout_ms = 5s\n", .line = 2 },
        .{ .text = "[lock]\nlock_after_min = -1\n", .line = 2 },
        .{ .text = "# x\n[dock]\npins = [\"a\",\n\"b\"\n", .line = 3 },
        .{ .text = "[dock]\npins = [\"a\" \"b\"]\n", .line = 2 },
        .{ .text = "[desktop]\nsort = \"name\nicons = true\n", .line = 2 },
        .{ .text = "[launcher]\nview = \"tiles\"\n", .line = 2 },
    };
    for (cases) |case| {
        var err: Error = .{};
        try std.testing.expectError(error.Invalid, parse(case.text, &err));
        try std.testing.expectEqual(case.line, err.line);
        try std.testing.expect(err.message.len > 0);
    }
}

test "setValue keeps comments and unknown keys" {
    const a = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = "# my settings\n[bar]\nleft = [\"workspaces\"] # mine\n\n[dock]\nenabled = true\npins = [\n  \"a.desktop\",\n]\nmagnify = true\n";
    var t = try setValue(arena, text, "dock", "enabled", "false");
    try std.testing.expect(std.mem.indexOf(u8, t, "enabled = false\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, t, "left = [\"workspaces\"] # mine") != null);
    t = try setValue(arena, t, "dock", "pins", "[\"b.desktop\"]");
    try std.testing.expect(std.mem.indexOf(u8, t, "pins = [\"b.desktop\"]\nmagnify = true") != null);
    try std.testing.expect(std.mem.indexOf(u8, t, "a.desktop") == null);
    t = try setValue(arena, t, "bar", "clock_seconds", "true");
    try std.testing.expect(std.mem.indexOf(u8, t, "left = [\"workspaces\"] # mine\nclock_seconds = true\n") != null);
    t = try setValue(arena, t, "lock", "lock_after_min", "5");
    try std.testing.expect(std.mem.endsWith(u8, t, "[lock]\nlock_after_min = 5\n"));
    t = try setValue(arena, t, "dock", "pins", null);
    try std.testing.expect(std.mem.indexOf(u8, t, "pins") == null);
    var err: Error = .{};
    const cfg = try parse(t, &err);
    try std.testing.expect(!cfg.dock.enabled);
    try std.testing.expect(cfg.bar.clock_seconds);
    try std.testing.expectEqual(@as(u64, 300_000), minutesMs(cfg.lock.lock_after_min));
    try std.testing.expect(cfg.dock.pins == null);
    // A new file and a top-level key.
    t = try setValue(arena, "", "appearance", "reduce_motion", "true");
    try std.testing.expectEqualStrings("[appearance]\nreduce_motion = true\n", t);
    t = try setValue(arena, t, "", "version", "1");
    try std.testing.expectEqualStrings("version = 1\n[appearance]\nreduce_motion = true\n", t);
}

test "string arrays round trip" {
    const a = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var pins: Pins = .{};
    _ = pins.add("a \"q\".desktop");
    _ = pins.add("b\\c.desktop");
    const lit = try stringArray(arena, &pins);
    const text = try setValue(arena, "", "dock", "pins", lit);
    var err: Error = .{};
    const cfg = try parse(text, &err);
    try std.testing.expect(cfg.dock.pins.?.eql(&pins));
}

test "parse extended bar, tiling and hyprland options" {
    const text =
        \\[appearance]
        \\accent = "blue"
        \\font_family = "Noto Sans CJK SC"
        \\font_scale = 1.15
        \\[bar]
        \\position = "bottom"
        \\height = 38
        \\clock_date = false
        \\clock_24h = false
        \\item_tray = "off"
        \\item_tiling = "left"
        \\show_desktop = false
        \\[tiling]
        \\mode = "scroll"
        \\[switcher]
        \\style = "grid"
        \\[sound]
        \\osd_enabled = false
        \\[hyprland]
        \\gaps_in = 8
        \\gaps_out = 14
        \\border_size = 2
        \\border_preset = "accent"
        \\rounding = 10
        \\blur_variant = "standard"
        \\sensitivity = -0.25
        \\monitor_scale = 1.5
        \\monitor_vrr = 2
        \\genie_effect = false
        \\[dock]
        \\position = "left"
        \\style = "pill"
        \\radius = 18
        \\margin = 12
        \\opacity = 85
        \\[widgets]
        \\enabled = true
        \\opacity = 90
        \\clock_seconds = false
        \\items = ["clock:80,70,340,150", "calendar:80,240,340,280"]
        \\
    ;
    var err: Error = .{};
    const cfg = try parse(text, &err);
    try std.testing.expectEqual(Accent.blue, cfg.appearance.accent);
    try std.testing.expectEqualStrings("Noto Sans CJK SC", cfg.appearance.font_family.slice());
    try std.testing.expectApproxEqAbs(@as(f64, 1.15), cfg.appearance.font_scale, 0.001);
    try std.testing.expectEqual(BarPosition.bottom, cfg.bar.position);
    try std.testing.expectEqual(@as(u16, 38), cfg.bar.height);
    try std.testing.expect(!cfg.bar.clock_date and !cfg.bar.clock_24h);
    try std.testing.expectEqual(BarZone.off, cfg.bar.item_tray);
    try std.testing.expectEqual(BarZone.left, cfg.bar.item_tiling);
    try std.testing.expectEqual(EdgeSide.off, cfg.bar.show_desktop);
    try std.testing.expectEqual(LayoutMode.scroll, cfg.tiling.mode);
    try std.testing.expectEqual(SwitcherStyle.grid, cfg.switcher.style);
    try std.testing.expect(!cfg.sound.osd_enabled);
    try std.testing.expectEqual(@as(u16, 8), cfg.hyprland.gaps_in);
    try std.testing.expectEqual(@as(?u16, 10), cfg.hyprland.rounding);
    try std.testing.expectEqual(@as(u16, 10), cfg.effectiveRounding());
    try std.testing.expectApproxEqAbs(@as(f64, -0.25), cfg.hyprland.sensitivity, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 1.5), cfg.hyprland.monitor_scale.?, 0.001);
    try std.testing.expectEqual(@as(u8, 2), cfg.hyprland.monitor_vrr.?);
    try std.testing.expect(!cfg.hyprland.genie_effect);
    try std.testing.expectEqual(DockPosition.left, cfg.dock.position);
    try std.testing.expectEqual(DockStyle.pill, cfg.dock.style);
    try std.testing.expectEqual(@as(u16, 18), cfg.dock.radius);
    try std.testing.expectEqual(@as(u16, 12), cfg.dock.margin);
    try std.testing.expectEqual(@as(u16, 85), cfg.dock.opacity);
    try std.testing.expect(cfg.widgets.enabled and !cfg.widgets.clock_seconds);
    try std.testing.expectEqual(@as(u16, 90), cfg.widgets.opacity);
    const wl = cfg.widgetList();
    try std.testing.expectEqual(@as(usize, 2), wl.n);
    try std.testing.expectEqual(WidgetKind.clock, wl.items[0].kind);
    try std.testing.expectEqual(@as(i16, 80), wl.items[0].x);
    const lit = try widgetArrayLiteral(std.testing.allocator, &wl);
    defer std.testing.allocator.free(lit);
    try std.testing.expectEqualStrings("[\"clock:80,70,340,150\", \"calendar:80,240,340,280\"]", lit);
}

test "old widget kinds load and are skipped" {
    var err: Error = .{};
    const text = "[widgets]\nitems = [\"clock:1,2,216,248\", \"system:1,2,316,162\", " ++
        "\"quick:9,7,304,152\", \"calendar:1,2,316,268\"]\n";
    const cfg = try parse(text, &err);
    const wl = cfg.widgetList();
    try std.testing.expectEqual(@as(usize, 2), wl.n);
    try std.testing.expectEqual(WidgetKind.clock, wl.items[0].kind);
    try std.testing.expectEqual(WidgetKind.calendar, wl.items[1].kind);
    // A malformed item is still an error.
    try std.testing.expectError(error.Invalid, parse("[widgets]\nitems = [\"clock:1,2\"]", &err));
}

test "an old language = \"ja\" loads as auto" {
    var err: Error = .{};
    const cfg = try parse("[appearance]\nlanguage = \"ja\"\n", &err);
    try std.testing.expectEqual(Language.auto, cfg.appearance.language);
}

test "calm motion" {
    reduce_motion = true;
    defer reduce_motion = false;
    const m = calm(.{ .property = .translation, .to = .{ 0, 10 }, .duration_ms = 300, .curve = theme.snappy, .repeat = 6, .alternate = true });
    try std.testing.expectEqual(@as(u16, 1), m.repeat);
    try std.testing.expectEqual(@as(f32, 10), m.from.?[1]);
    const o = calm(.{ .property = .opacity, .to = .{ 1, 1 }, .duration_ms = 600, .curve = theme.snappy });
    try std.testing.expectEqual(theme.t_fast_ms, o.duration_ms);
}

test "parse switcher styles and flags" {
    var err: Error = .{};
    const cf = try parse(
        \\[switcher]
        \\style = "cover_flow"
        \\reflections = false
        \\hover_lift = false
        \\morph = false
        \\search = false
        \\window_snap = false
        \\
    , &err);
    try std.testing.expectEqual(SwitcherStyle.cover_flow, cf.switcher.style);
    try std.testing.expect(!cf.switcher.reflections);
    try std.testing.expect(!cf.switcher.hover_lift);
    try std.testing.expect(!cf.switcher.morph);
    try std.testing.expect(!cf.switcher.search);
    try std.testing.expect(!cf.switcher.window_snap);

    const cf_alias = try parse("[switcher]\nstyle = \"coverflow\"\n", &err);
    try std.testing.expectEqual(SwitcherStyle.cover_flow, cf_alias.switcher.style);

    const cas = try parse("[switcher]\nstyle = \"cascade\"\n", &err);
    try std.testing.expectEqual(SwitcherStyle.flip, cas.switcher.style);

    try std.testing.expectError(error.Invalid, parse("[switcher]\nstyle = \"carousel\"\n", &err));
}

test "applet order: parse, fill, reject unknown tags, format round trip" {
    const o = parseOrder(BarApplet, "power, clock,power").?;
    try std.testing.expectEqual(BarApplet.power, o[0]);
    try std.testing.expectEqual(BarApplet.clock, o[1]);
    try std.testing.expectEqual(BarApplet.launcher, o[2]);
    try std.testing.expectEqual(BarApplet.notifications, o[o.len - 1]);
    try std.testing.expect(parseOrder(BarApplet, "clock,dock") == null);
    try std.testing.expect(parseOrder(BarApplet, " ") == null);
    var buf: [256]u8 = undefined;
    try std.testing.expectEqual(o, parseOrder(BarApplet, formatOrder(BarApplet, &buf, &o)).?);
    var err: Error = .{};
    const old = try parse("[bar]\nitem_clock = \"right\"\n", &err);
    try std.testing.expectEqual(default_applet_order, old.bar.item_order);
    try std.testing.expectError(error.Invalid, parse("[bar]\nitem_order = \"x\"\n", &err));
}

test "icon_pack migration maps old packs to XDG icon themes" {
    var err: Error = .{};
    const cases = [_][2][]const u8{
        .{ "[appearance]\nicon_pack = \"neoline_white\"\n", "NeoLine-White" },
        .{ "[appearance]\nicon_pack = \"neoline_yellow\"\n", "NeoLine-Yellow" },
        .{ "[appearance]\nicon_pack = \"aero\"\n", "NeoLine" },
        .{ "[appearance]\nicon_pack = \"system\"\n", "" },
        .{ "[appearance]\nicon_pack = \"bogus\"\n", "NeoLine" },
        .{ "[appearance]\nicon_theme = \"Adwaita\"\nicon_pack = \"neoline\"\n", "Adwaita" },
        .{ "[appearance]\nicon_pack = \"neoline_white\"\nicon_theme = \"\"\n", "" },
        .{ "[bar]\nicon_pack = \"system\"\n", "NeoLine" },
        .{ "", "NeoLine" },
    };
    for (cases) |cs| {
        const cfg = try parse(cs[0], &err);
        try std.testing.expectEqualStrings(cs[1], cfg.appearance.icon_theme.slice());
    }
}

test "parse cursor theme and size" {
    var err: Error = .{};
    const cfg = try parse("[appearance]\ncursor_theme = \"Bibata\"\ncursor_size = 32\n", &err);
    try std.testing.expectEqualStrings("Bibata", cfg.appearance.cursor_theme.slice());
    try std.testing.expectEqual(@as(u8, 32), cfg.appearance.cursor_size);
    const def: Config = .{};
    try std.testing.expectEqual(@as(usize, 0), def.appearance.cursor_theme.len);
    try std.testing.expectEqual(@as(u8, 0), def.appearance.cursor_size);
    const big = "[appearance]\ncursor_size = 300\n";
    try std.testing.expectError(error.Invalid, parse(big, &err));
}

test "parse v2 appearance, capsule, tiling ws_modes, desktop dynamic and monitors" {
    const text =
        \\[appearance]
        \\theme = "custom"
        \\icon_pack = "neoline_white"
        \\icon_theme = "Cosmic"
        \\wallpaper_colors = true
        \\glass_opacity = 80
        \\custom_bg = "#12151C"
        \\custom_card = "#1F2430"
        \\custom_text = "#F0F2F5"
        \\custom_accent = "#55AAFF"
        \\[bar]
        \\item_resources = "left"
        \\capsule_mode = "combo"
        \\capsule_order = "window,music,clock,weather"
        \\item_order = "clock,power,launcher"
        \\capsule_music = true
        \\capsule_window = true
        \\capsule_weather = true
        \\capsule_clock = false
        \\[desktop]
        \\dynamic_wallpaper = true
        \\dynamic_path = "/home/user/Videos/bg.mp4"
        \\[tiling]
        \\mode = "tile"
        \\workspace_modes = "1:tile,2:scroll,3:float"
        \\[hyprland]
        \\genie_target = "bar"
        \\monitors = ["DP-2|3840x2160@159.97|0,0|1.50|0|10|edid|1|1.00|1.05|0|"]
        \\
    ;
    var err: Error = .{};
    const cfg = try parse(text, &err);
    try std.testing.expectEqual(ThemeMode.custom, cfg.appearance.theme);
    // An explicit icon_theme wins over the removed icon_pack key.
    try std.testing.expectEqualStrings("Cosmic", cfg.appearance.icon_theme.slice());
    try std.testing.expect(cfg.appearance.wallpaper_colors);
    try std.testing.expectEqual(@as(u8, 80), cfg.appearance.glass_opacity);
    try std.testing.expectEqual(@as(u24, 0x12151C), cfg.appearance.custom_bg);
    try std.testing.expectEqual(@as(u24, 0x55AAFF), cfg.appearance.custom_accent);
    try std.testing.expectEqual(BarZone.left, cfg.bar.item_resources);
    try std.testing.expectEqual(CapsuleMode.combo, cfg.bar.capsule_mode);
    try std.testing.expectEqual(CapsuleItem.window, cfg.bar.capsule_order[0]);
    try std.testing.expectEqual(CapsuleItem.weather, cfg.bar.capsule_order[3]);
    const ord = cfg.bar.item_order;
    try std.testing.expectEqual(BarApplet.clock, ord[0]);
    try std.testing.expectEqual(BarApplet.power, ord[1]);
    try std.testing.expectEqual(BarApplet.workspaces, ord[3]);
    try std.testing.expectEqual(BarZone.left, cfg.bar.zoneOf(.resources));
    try std.testing.expect(cfg.bar.capsule_weather and !cfg.bar.capsule_clock);
    try std.testing.expect(cfg.desktop.dynamic_wallpaper);
    try std.testing.expectEqualStrings("/home/user/Videos/bg.mp4", cfg.desktop.dynamic_path.slice());
    try std.testing.expectEqual(LayoutMode.tile, cfg.tiling.ws_modes[0].?);
    try std.testing.expectEqual(LayoutMode.scroll, cfg.tiling.ws_modes[1].?);
    try std.testing.expectEqual(LayoutMode.float, cfg.tiling.ws_modes[2].?);
    try std.testing.expect(cfg.tiling.ws_modes[3] == null);
    try std.testing.expectEqual(GenieTarget.bar, cfg.hyprland.genie_target);
    try std.testing.expectEqual(@as(usize, 1), cfg.hyprland.monitors.n);
    const mr = cfg.hyprland.monitors.items[0];
    try std.testing.expectEqualStrings("DP-2", mr.output.slice());
    try std.testing.expectEqual(@as(u8, 10), mr.bitdepth);
    try std.testing.expectEqual(ColorMgmt.edid, mr.cm);
    try std.testing.expectEqual(@as(u8, 1), mr.vrr);
    const lit = try monitorArrayLiteral(std.testing.allocator, &cfg.hyprland.monitors);
    defer std.testing.allocator.free(lit);
    try std.testing.expect(std.mem.indexOf(u8, lit, "DP-2|3840x2160@159.97") != null);
}

test "parse power and profile sections" {
    const text =
        \\[power]
        \\mode = "confirm"
        \\hold_ms = 2500
        \\[profile]
        \\display_name = "Alice"
        \\avatar_path = "/home/alice/.face"
        \\github = "@alice"
        \\[hyprland]
        \\hymission_enabled = false
        \\
    ;
    var err: Error = .{};
    const cfg = try parse(text, &err);
    try std.testing.expectEqual(PowerConfirmMode.confirm, cfg.power.mode);
    try std.testing.expectEqual(@as(u16, 2500), cfg.power.hold_ms);
    try std.testing.expectEqualStrings("Alice", cfg.profile.display_name.slice());
    try std.testing.expectEqualStrings("/home/alice/.face", cfg.profile.avatar_path.slice());
    try std.testing.expectEqualStrings("alice", githubHandle(cfg.profile.github.slice()));
    var ubuf: [160]u8 = undefined;
    const url = githubUrl(&ubuf, cfg.profile.github.slice()).?;
    try std.testing.expectEqualStrings("https://github.com/alice", url);
    try std.testing.expect(!cfg.hyprland.hymission_enabled);
}

test "effectiveRounding derives from shape and parse resources section" {
    var cfg: Config = .{};
    cfg.appearance.shape = .rect;
    try std.testing.expectEqual(@as(u16, 0), cfg.effectiveRounding());
    cfg.appearance.shape = .rounded;
    try std.testing.expectEqual(@as(u16, 12), cfg.effectiveRounding());
    cfg.appearance.shape = .pill;
    try std.testing.expectEqual(@as(u16, 18), cfg.effectiveRounding());
    cfg.hyprland.rounding = 6;
    try std.testing.expectEqual(@as(u16, 6), cfg.effectiveRounding());

    const text =
        \\[bar]
        \\item_ime = "left"
        \\[resources]
        \\opener = "command"
        \\command = "ghostty -e htop"
        \\
    ;
    var err: Error = .{};
    const parsed = try parse(text, &err);
    try std.testing.expectEqual(BarZone.left, parsed.bar.item_ime);
    try std.testing.expectEqual(SysMonOpener.command, parsed.resources.opener);
    try std.testing.expectEqualStrings("ghostty -e htop", parsed.resources.command.slice());
}

test "resources usage_bars: default on, and the writer and parser agree" {
    // An old file without the key keeps the bars.
    var err: Error = .{};
    const src = "[resources]\nopener = \"center\"\n";
    const old = try parse(src, &err);
    try std.testing.expect(old.resources.usage_bars);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const off = try setValue(a, src, "resources", "usage_bars", "false");
    const p_off = try parse(off, &err);
    try std.testing.expect(!p_off.resources.usage_bars);
    try std.testing.expectEqual(SysMonOpener.center, p_off.resources.opener);
    const on = try setValue(a, off, "resources", "usage_bars", "true");
    try std.testing.expect((try parse(on, &err)).resources.usage_bars);
    // A file without a [resources] section gets one.
    const fresh = try setValue(a, "version = 1\n", "resources", "usage_bars", "false");
    try std.testing.expect(!(try parse(fresh, &err)).resources.usage_bars);
    try std.testing.expect(old.resources.show_gpu and old.resources.show_vram);
    const gpu_off = try setValue(a, src, "resources", "show_gpu", "false");
    const vram_off = try setValue(a, gpu_off, "resources", "show_vram", "false");
    const pv = try parse(vram_off, &err);
    try std.testing.expect(!pv.resources.show_gpu and !pv.resources.show_vram);
}

test "bar islands and style: keys, defaults and old files" {
    // Defaults: the rounded shape gives one flush continuous bar.
    var cfg: Config = .{};
    try std.testing.expect(cfg.bar.islands == null and cfg.bar.style == null);
    try std.testing.expect(!cfg.barIslands() and !cfg.barFloats());
    try std.testing.expectEqual(BarStyle.rounded, cfg.barStyle());
    // An old file with shape = "pill" and no bar keys keeps the islands.
    cfg.appearance.shape = .pill;
    try std.testing.expect(cfg.barIslands() and cfg.barFloats());
    try std.testing.expectEqual(BarStyle.pill, cfg.barStyle());
    // A continuous bar stays flush with every style: the style is for the islands.
    cfg.bar.islands = false;
    for (std.enums.values(BarStyle)) |s| {
        cfg.bar.style = s;
        try std.testing.expect(!cfg.barIslands() and !cfg.barFloats());
    }

    const text =
        \\[appearance]
        \\shape = "pill"
        \\[bar]
        \\islands = false
        \\style = "parallelogram"
        \\
    ;
    var err: Error = .{};
    const parsed = try parse(text, &err);
    try std.testing.expectEqual(@as(?bool, false), parsed.bar.islands);
    try std.testing.expectEqual(@as(?BarStyle, .parallelogram), parsed.bar.style);
    try std.testing.expect(!parsed.barIslands() and !parsed.barFloats());
    try std.testing.expectEqual(BarStyle.parallelogram, parsed.barStyle());

    const on = try parse(
        "[appearance]\nshape = \"rect\"\n[bar]\nislands = true\nstyle = \"chevron\"\n",
        &err,
    );
    try std.testing.expect(on.barIslands());
    try std.testing.expectEqual(BarStyle.chevron, on.barStyle());

    try std.testing.expectError(error.Invalid, parse("[bar]\nislands = 1\n", &err));
    try std.testing.expectError(error.Invalid, parse("[bar]\nstyle = \"star\"\n", &err));
}

test "parse the focus keys of the hyprland section" {
    var err: Error = .{};
    const def = try parse("", &err);
    try std.testing.expect(def.hyprland.cursor_follows_focus);
    try std.testing.expectEqual(@as(u8, 1), def.hyprland.follow_mouse);
    const cfg = try parse("[hyprland]\ncursor_follows_focus = false\nfollow_mouse = 0\n", &err);
    try std.testing.expect(!cfg.hyprland.cursor_follows_focus);
    try std.testing.expectEqual(@as(u8, 0), cfg.hyprland.follow_mouse);
    const bad_bool = "[hyprland]\ncursor_follows_focus = 3\n";
    try std.testing.expectError(error.Invalid, parse(bad_bool, &err));
    try std.testing.expectError(error.Invalid, parse("[hyprland]\nfollow_mouse = 3\n", &err));
}

test "launcher category csv helpers toggle cleanly" {
    var buf: [256]u8 = undefined;
    try std.testing.expect(hasCategory("开发,网络,影音", "网络"));
    try std.testing.expect(!hasCategory("开发,网络,影音", "游戏"));
    const rm = toggleCategoryCsv(&buf, "开发, 网络, 影音", "网络");
    try std.testing.expectEqualStrings("开发,影音", rm);
    var buf2: [256]u8 = undefined;
    const add = toggleCategoryCsv(&buf2, "开发,影音", "游戏");
    try std.testing.expectEqualStrings("开发,影音,游戏", add);
}

test "bar icon override keys parse with defaults" {
    var err: Error = .{};
    const def = try parse("", &err);
    try std.testing.expect(def.bar.icon_override);
    try std.testing.expectEqualStrings("", def.bar.icon_override_dir.slice());
    const text =
        \\[bar]
        \\icon_override = false
        \\icon_override_dir = "~/my-icons"
        \\
    ;
    const cfg = try parse(text, &err);
    try std.testing.expect(!cfg.bar.icon_override);
    try std.testing.expectEqualStrings("~/my-icons", cfg.bar.icon_override_dir.slice());
}
