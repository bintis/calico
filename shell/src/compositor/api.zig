// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Compositor SDK: the data types of the shell snapshot, the shared state
//! (`Header`) and the driver union. One driver is active at a time.
const std = @import("std");
pub const config = @import("../core/config.zig");
pub const loop_mod = @import("../core/loop.zig");
pub const files = @import("../core/files.zig");
pub const theme = @import("../theme.zig");
pub const sock = @import("sock.zig");
pub const jsonl = @import("jsonl.zig");
pub const hook = @import("hook.zig");
/// Window rules: the model, and the rule fields that a driver can render.
pub const rules = @import("../core/window_rules.zig");
pub const RuleCaps = rules.Caps;
pub const proc = @import("../core/proc.zig");
pub const built = @import("build_options");
pub const cimport = @import("c");
pub const dbus = @import("../core/dbus.zig");
pub const keybinds = @import("../core/keybinds.zig");
/// The connections that the shell lends to a driver that has no socket: the
/// Wayland display and the session bus. The shell sets them at its start.
pub var host: struct { display: ?*cimport.struct_wl_display = null, bus: ?*dbus.Bus = null } = .{};
/// A driver is a module in plugins/<id>/ (see shell/build.zig). The module of a
/// driver that the build option -Dcompositors does not select is an empty struct.
pub const hyprland = if (built.hyprland) @import("compositor_hyprland") else struct {};
pub const cosmic = if (built.cosmic) @import("compositor_cosmic") else struct {};
pub const niri = if (built.niri) @import("compositor_niri") else struct {};
pub const umbriel = if (built.umbriel) @import("compositor_umbriel") else struct {};

/// The root module of the driver `id` (plugins/<id>/driver.zig), or an empty
/// struct. A new driver adds its module here and its source in shell/build.zig.
pub fn Module(comptime id: DriverId) type {
    return switch (id) {
        .hyprland => hyprland,
        .cosmic => cosmic,
        .niri => niri,
        .umbriel => umbriel,
        .none => struct {},
    };
}

/// The driver type of `id`: the declaration `Driver` of its module, or void.
fn Of(comptime id: DriverId) type {
    return if (@hasDecl(Module(id), "Driver")) Module(id).Driver else void;
}

/// The snapshot convention for special workspaces. The name of a workspace
/// that is not a normal workspace starts with `special_ws`. The workspace
/// `minimized_ws` holds the minimized windows. Each driver writes these names
/// in `Client.workspace.name`. They are the names that Hyprland uses.
pub const special_ws = "special:";
pub const minimized_ws = special_ws ++ "minimized";

/// `jsonParse` for the row type `T`. One loop reads all fields. It calls the std.json parser
/// one time for each field type. A `null` value keeps the default of the field.
pub fn Row(comptime T: type) type {
    return struct {
        pub fn parse(a: std.mem.Allocator, src: *std.json.Scanner, o: std.json.ParseOptions) !T {
            var row: T = .{};
            const info = @typeInfo(T).@"struct";
            const kinds = .{ i64, f64, bool, []const u8, WorkspaceRef, [2]i64 };
            if (try src.next() != .object_begin) return error.UnexpectedToken;
            next: while (true) {
                const key = switch (try src.nextAlloc(a, .alloc_if_needed)) {
                    inline .string, .allocated_string => |s| s,
                    .object_end => return row,
                    else => return error.UnexpectedToken,
                };
                if (try src.peekNextTokenType() != .null) inline for (kinds) |K| {
                    var field: ?*K = null;
                    inline for (info.field_names, info.field_types) |n, F| {
                        if (F == K and std.mem.eql(u8, key, n)) field = &@field(row, n);
                    }
                    if (field) |f| {
                        f.* = try std.json.innerParse(K, a, src, o);
                        continue :next;
                    }
                };
                try src.skipValue();
            }
        }
    };
}

pub const WorkspaceRef = struct {
    id: i64 = 0,
    name: []const u8 = "",
    pub const jsonParse = Row(@This()).parse;
};

pub const Workspace = struct {
    id: i64 = 0,
    name: []const u8 = "",
    monitor: []const u8 = "",
    windows: i64 = 0,
    pub const jsonParse = Row(@This()).parse;
};

/// One monitor in the shell snapshot: the 13 fields that the shell reads.
pub const MonitorRow = struct {
    id: i64 = 0,
    name: []const u8 = "",
    description: []const u8 = "",
    focused: bool = false,
    activeWorkspace: WorkspaceRef = .{},
    specialWorkspace: WorkspaceRef = .{},
    x: i64 = 0,
    y: i64 = 0,
    width: i64 = 0,
    height: i64 = 0,
    refreshRate: f64 = 60,
    scale: f64 = 1,
    transform: i64 = 0,
    pub const jsonParse = Row(@This()).parse;

    /// The scale of the monitor. A scale of 0 or less gives 1.
    pub fn scaleFactor(m: MonitorRow) f32 {
        return if (m.scale > 0) @floatCast(m.scale) else 1;
    }

    pub fn logicalSize(m: MonitorRow) [2]f32 {
        const sc = m.scaleFactor();
        const rot = @mod(m.transform, 2) == 1;
        const w: f32 = @floatFromInt(if (rot) m.height else m.width);
        const h: f32 = @floatFromInt(if (rot) m.width else m.height);
        return .{ w / sc, h / sc };
    }
};

/// One monitor with the modes and the hardware data: the display page of the
/// settings program. The field names are the names of the Hyprland JSON.
pub const HardwareDetails = struct {
    hdr: bool = false,
    bt2020: bool = false,
    vrrCapable: bool = false,
    maxLuminance: f64 = 0,
    minLuminance: f64 = 0,
};

pub const Monitor = struct {
    id: i64 = 0,
    name: []const u8 = "",
    description: []const u8 = "",
    make: []const u8 = "",
    model: []const u8 = "",
    serial: []const u8 = "",
    focused: bool = false,
    activeWorkspace: WorkspaceRef = .{},
    specialWorkspace: WorkspaceRef = .{},
    x: i64 = 0,
    y: i64 = 0,
    width: i64 = 0,
    height: i64 = 0,
    physicalWidth: i64 = 0,
    physicalHeight: i64 = 0,
    refreshRate: f64 = 60,
    scale: f64 = 1,
    transform: i64 = 0,
    vrr: bool = false,
    disabled: bool = false,
    currentFormat: []const u8 = "",
    mirrorOf: []const u8 = "",
    availableModes: []const []const u8 = &.{},
    colorManagementPreset: []const u8 = "",
    sdrBrightness: f64 = 1.0,
    sdrSaturation: f64 = 1.0,
    hardwareDetails: HardwareDetails = .{},
};

/// True for an output that only carries audio (it is not a display).
pub fn isAudioOnlyOutput(name_or_desc: []const u8) bool {
    return std.mem.indexOf(u8, name_or_desc, "HDMI-SEPARATE") != null;
}

pub const OpenedWindow = struct {
    addr: [32]u8 = @splat(0),
    addr_len: u8 = 0,
    ws_id: i64 = 0,

    pub fn slice(o: *const OpenedWindow) []const u8 {
        return o.addr[0..o.addr_len];
    }
};

pub const ImeCursor = struct {
    valid: bool = false,
    exact: bool = false,
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    seq: u64 = 0,
    changed: bool = false,
};

pub const Client = struct {
    address: []const u8 = "",
    class: []const u8 = "",
    initialClass: []const u8 = "",
    title: []const u8 = "",
    pid: i64 = 0,
    floating: bool = false,
    mapped: bool = true,
    hidden: bool = false,
    fullscreen: i64 = 0,
    monitor: i64 = 0,
    workspace: WorkspaceRef = .{},
    focusHistoryID: i64 = 0,
    at: [2]i64 = .{ 0, 0 },
    size: [2]i64 = .{ 0, 0 },
    pub const jsonParse = Row(@This()).parse;

    /// True when the window is minimized.
    pub fn minimized(cl: Client) bool {
        return std.mem.eql(u8, cl.workspace.name, minimized_ws);
    }

    /// True when the window is not on a normal workspace (minimized or scratchpad).
    pub fn special(cl: Client) bool {
        return std.mem.startsWith(u8, cl.workspace.name, special_ws);
    }
};

/// One window move of the `reserve` verb. `follow`: the view goes with the window.
pub const Move = struct { address: []const u8, workspace: i64, follow: bool = false };

pub const Snapshot = struct {
    workspaces: []const Workspace = &.{},
    monitors: []const MonitorRow = &.{},
    clients: []Client = &.{},
    active: []const u8 = "",
    serial: u64 = 0,

    pub fn monitor(s: Snapshot, name: []const u8) ?MonitorRow {
        for (s.monitors) |m| if (std.mem.eql(u8, m.name, name)) return m;
        return null;
    }

    pub fn activeClient(s: Snapshot) ?Client {
        for (s.clients) |cl| if (std.mem.eql(u8, cl.address, s.active)) return cl;
        return null;
    }

    pub fn workspace(s: Snapshot, id: i64) ?Workspace {
        for (s.workspaces) |w| if (w.id == id) return w;
        return null;
    }
};

pub const DriverId = enum { none, hyprland, niri, cosmic, umbriel };

/// One appearance row of the settings program (docs/compositors.md, "Settings program").
pub const AppearanceKey = enum {
    // zig fmt: off
    gaps_in, gaps_out, border_size, border_color, rounding, snap,
    blur, blur_size, blur_passes, blur_noise, blur_vibrancy,
    shadow, shadow_range, inactive_opacity, animations, anim_speed,
    follow_mouse, focus_on_click, cursor_follows_focus, mouse_natural_scroll,
    touchpad_natural_scroll, sensitivity, kb_repeat,
    monitor_scale, monitor_vrr, scroll_follow_focus, scroll_single_full,
    // zig fmt: on
};
pub const AppearanceKeys = std.EnumSet(AppearanceKey);

/// What a compositor can do. The settings program has no driver: it reads `caps`.
pub const Caps = struct {
    /// Fixed numbered workspaces: names, a layout for each one, reserved workspaces.
    ws_fixed: bool = false,
    /// Window list, focus, close, move to a workspace.
    windows: bool = false,
    minimize: bool = false,
    /// Window position and size.
    geometry: bool = false,
    /// The shell selects the layout mode.
    layouts: bool = false,
    /// The compositor supports a scrolling layout mode.
    layout_scroll: bool = false,
    /// The compositor can toggle floating on the focused window.
    window_float: bool = false,
    rules: bool = false,
    outputs_config: bool = false,
    /// The driver applies the gaps, borders, blur, animations and input settings.
    appearance: bool = false,
    /// The appearance rows that the driver applies. The settings program hides the others.
    appearance_keys: AppearanceKeys = .empty,
    overview: enum { none, native, shell } = .none,
    /// The driver can let the compositor blur the shell layers by alpha
    /// ([hyprland] native_blur); else the shell sends blur regions.
    native_layer_blur: bool = false,
};

pub fn caps(id: DriverId) Caps {
    const all: Caps = .{
        .ws_fixed = true,
        .windows = true,
        .minimize = true,
        .geometry = true,
        .layouts = true,
        .layout_scroll = true,
        .window_float = true,
        .rules = true,
        .outputs_config = true,
        .appearance = true,
        .appearance_keys = .full,
        .overview = .shell,
        .native_layer_blur = true,
    };
    return switch (id) {
        .none => .{},
        .hyprland => all,
        .niri => .{
            .windows = true,
            .appearance = true,
            .appearance_keys = AppearanceKeys.initMany(&.{
                .snap,          .blur_noise,  .blur_vibrancy,       .focus_on_click,
                .monitor_scale, .monitor_vrr, .scroll_follow_focus, .scroll_single_full,
            }).complement(),
            .outputs_config = true,
            .overview = .native,
        },
        .cosmic => .{
            .windows = true,
            .minimize = true,
            .geometry = true,
            .layouts = true,
            .layout_scroll = false,
            .window_float = false,
            .outputs_config = true,
            .appearance = true,
            .appearance_keys = AppearanceKeys.initMany(&.{
                .gaps_in,              .gaps_out,                .border_size, .border_color,
                .follow_mouse,         .cursor_follows_focus,    .snap,        .kb_repeat,
                .mouse_natural_scroll, .touchpad_natural_scroll, .sensitivity,
            }),
        },
        .umbriel => .{
            .windows = true,
            .minimize = true,
            .geometry = true,
            .layouts = true,
            .layout_scroll = true,
            .window_float = true,
            .outputs_config = true,
            .overview = .native,
            .rules = true,
            .appearance = true,
            .appearance_keys = AppearanceKeys.initMany(&.{
                .blur_vibrancy, .inactive_opacity,    .snap,               .focus_on_click,
                .monitor_scale, .scroll_follow_focus, .scroll_single_full, .monitor_vrr,
            }).complement(),
        },
    };
}

/// True when this compositor exports native Wayland IME caret geometry over IPC.
pub fn imeCaretIpc(id: DriverId) bool {
    return id == .hyprland or id == .umbriel;
}

/// The compositor of this session. It reads the environment only.
pub fn detect(env: *const fn ([*:0]const u8, []const u8) []const u8) DriverId {
    if (env("HYPRLAND_INSTANCE_SIGNATURE", "").len > 0) return .hyprland;
    if (env("UMBRIEL_SOCKET", "").len > 0) return .umbriel;
    if (env("NIRI_SOCKET", "").len > 0) return .niri;
    if (std.mem.indexOf(u8, env("XDG_CURRENT_DESKTOP", ""), "COSMIC") != null) return .cosmic;
    return .none;
}

/// The active driver. A compositor without a driver in this build has no payload.
pub const Driver = union(DriverId) {
    none,
    hyprland: Of(.hyprland),
    niri: Of(.niri),
    cosmic: Of(.cosmic),
    umbriel: Of(.umbriel),
};

/// The shared state of the shell and the active driver. The shell reads these
/// fields directly: a read does not go through the driver dispatch.
pub const Header = struct {
    snapshot: Snapshot = .{},
    stale: bool = true,
    /// Set when the snapshot changed; the shell clears it after redrawing.
    changed: bool = false,
    /// Set by events that only change titles (cheap redraw of the bar).
    title_changed: bool = false,
    opened: [8]OpenedWindow = @splat(.{}),
    opened_n: u8 = 0,
    ime_cursor: ImeCursor = .{},
    available: bool = false,
    /// The class of the focused window.
    focus_class: config.FixedText(128) = .{},
    /// Set at each change of the focused window; the shell clears it.
    focus_changed: bool = false,
    driver: Driver = .none,

    /// Start the driver of the compositor that runs this session.
    pub fn init(c: *Header, gpa: std.mem.Allocator, loop: *loop_mod.Loop) void {
        c.* = .{};
        switch (detect(proc.env)) {
            inline else => |id| if (Of(id) != void) {
                c.driver = @unionInit(Driver, @tagName(id), undefined);
                @field(c.driver, @tagName(id)).start(c, gpa, loop);
            },
        }
    }

    /// Run one verb of the active driver: `c.call(.focusWindow, .{address})`.
    /// Without a driver, or when the driver has no method for the verb, nothing
    /// occurs and the result is the zero value (void or false).
    pub fn call(c: *Header, comptime verb: Verb, args: anytype) Result(verb) {
        switch (c.driver) {
            inline else => |*d| {
                const D = @TypeOf(d.*);
                if (D != void and @hasDecl(D, @tagName(verb)))
                    return @call(.auto, @field(D, @tagName(verb)), .{d} ++ args);
            },
        }
        return std.mem.zeroes(Result(verb));
    }

    /// The handle of a window for the window thumbnails (services/capture.zig).
    /// Only a driver with the method "toplevelHandle" gives one.
    pub fn toplevelHandle(c: *Header, address: []const u8) ?*ToplevelHandle {
        switch (c.driver) {
            inline else => |*d| {
                const D = @TypeOf(d.*);
                if (D != void and @hasDecl(D, "toplevelHandle")) return d.toplevelHandle(address);
            },
        }
        return null;
    }
};

/// An ext_foreign_toplevel_handle_v1 (an opaque type without a cosmic or umbriel driver).
pub const ToplevelHandle = cimport.struct_ext_foreign_toplevel_handle_v1;

/// The verbs of a driver. A
/// verb is a public method of the driver type with the same name. The first
/// parameter is the driver. A driver has a method only for the verbs that its
/// compositor supports. docs/compositors.md has the parameters of each verb.
pub const Verb = enum {
    deinit,
    refresh,
    focusWindow,
    closeWindow,
    moveWindow,
    setMinimized,
    toggleMaximize,
    toggleFloat,
    moveInstant,
    focusWorkspace,
    showDesktop,
    closeWorkspace,
    reserve,
    setLayoutMode,
    setWorkspaceLayout,
    placeFloating,
    overviewActive,
    overviewToggle,
    queryCaret,
    keyboardLayouts,
    setCursor,
    applyConfig,
    exit,
    onOpened,
};

/// The result type of a verb. It is the same for all drivers.
pub fn Result(comptime verb: Verb) type {
    return if (verb == .overviewActive) bool else void;
}

test "a driver method has the result type of its verb" {
    inline for (@typeInfo(Driver).@"union".field_types) |D| {
        if (D == void) continue;
        try std.testing.expect(@hasDecl(D, "start") and @hasDecl(D, "deinit"));
        inline for (@typeInfo(Verb).@"enum".field_names) |v| {
            if (!@hasDecl(D, v)) continue;
            const R = @typeInfo(@TypeOf(@field(D, v))).@"fn".return_type.?;
            try std.testing.expect(R == Result(@field(Verb, v)));
        }
    }
}

test "detect reads the environment in the order of the plan" {
    const Env = struct {
        fn all(_: [*:0]const u8, _: []const u8) []const u8 {
            return "COSMIC";
        }
        fn desktop(name: [*:0]const u8, default: []const u8) []const u8 {
            const asked = std.mem.eql(u8, std.mem.span(name), "XDG_CURRENT_DESKTOP");
            return if (asked) "pop:COSMIC" else default;
        }
        fn none(_: [*:0]const u8, default: []const u8) []const u8 {
            return default;
        }
    };
    try std.testing.expectEqual(DriverId.hyprland, detect(Env.all));
    try std.testing.expectEqual(DriverId.cosmic, detect(Env.desktop));
    try std.testing.expectEqual(DriverId.none, detect(Env.none));
    try std.testing.expect(caps(.hyprland).overview == .shell and !caps(.niri).minimize);
}

test "call without a driver does nothing and returns the zero value" {
    var c: Header = .{};
    c.call(.refresh, .{});
    try std.testing.expect(!c.call(.overviewActive, .{}));
}
