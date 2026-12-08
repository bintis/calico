// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! umbriel driver: the event stream, the model, the snapshot and the verbs.
//! The driver holds one resident descriptor: a subscription on
//! $UMBRIEL_SOCKET. Each event line is the full state of one family. In one
//! read burst the driver parses only the newest line of each family, from
//! the read buffer. An action uses one short connection. Protocol: umbriel
//! 0.1.0 (commit a69b802), one JSON line for each request, reply and event.
const std = @import("std");
const linux = std.os.linux;
const api = @import("shell").sdk;
const jsonl = api.jsonl;
const config = api.config;
const appearance = @import("appearance.zig");

const borrow = std.json.ParseOptions{ .ignore_unknown_fields = true, .allocate = .alloc_if_needed };
/// The memory that a reset arena keeps for the next use.
const keep_bytes = 64 << 10;

/// The families of the subscription (docs/user/ipc.md, "Event stream").
pub const Family = enum { workspaces, windows, outputs, keyboard_layout, overview, ime_cursor };
const base_families = [_][]const u8{
    "workspaces", "windows", "outputs", "keyboard_layout", "overview",
};
const families = @typeInfo(Family).@"enum".field_names;

/// The request that changes the connection into the event stream.
pub const subscribe = blk: {
    var line: []const u8 = "{\"cmd\":\"subscribe\",\"events\":[";
    for (base_families, 0..) |name, i| {
        line = line ++ (if (i > 0) "," else "") ++ "\"" ++ name ++ "\"";
    }
    break :blk line ++ "]}";
};
const subscribe_ime = "{\"cmd\":\"subscribe\",\"events\":[\"ime_cursor\"]}\n";

const ImeCursorJson = struct {
    valid: bool = false,
    exact: bool = false,
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
};

/// A window of umbriel. The fields have the names of the umbriel JSON. The
/// parser ignores the other fields.
pub const Window = struct {
    id: []const u8 = "",
    app_id: []const u8 = "",
    title: []const u8 = "",
    /// The `id` of the workspace (for example "ws-1").
    workspace: []const u8 = "",
    output: []const u8 = "",
    scratchpad: []const u8 = "",
    pid: i64 = 0,
    floating: bool = false,
    fullscreen: bool = false,
    maximized: bool = false,
    minimized: bool = false,
    visible: bool = true,
    x: i64 = 0,
    y: i64 = 0,
    w: i64 = 0,
    h: i64 = 0,
    pub const jsonParse = api.Row(@This()).parse;
};

/// A workspace of umbriel. `index` is the position on its output (from 1).
pub const Workspace = struct {
    id: []const u8 = "",
    index: i64 = 0,
    name: []const u8 = "",
    output: []const u8 = "",
    focused_window: []const u8 = "",
    window_count: i64 = 0,
    focused: bool = false,
    pub const jsonParse = api.Row(@This()).parse;
};

/// One output of the event "outputs".
const OutputJson = struct {
    name: []const u8 = "",
    description: ?[]const u8 = null,
    enabled: bool = true,
    focused: bool = false,
    active_workspace: ?[]const u8 = null,
    position: struct { x: i64 = 0, y: i64 = 0 } = .{},
    modes: []const struct {
        width: i64 = 0,
        height: i64 = 0,
        refresh_mhz: i64 = 0,
        current: bool = false,
    } = &.{},
    scale: f64 = 1,
    transform: []const u8 = "normal",
};

/// An output that is on. Width and height are the pixels of the mode.
pub const Output = struct {
    name: []const u8 = "",
    description: []const u8 = "",
    active_workspace: []const u8 = "",
    focused: bool = false,
    x: i64 = 0,
    y: i64 = 0,
    width: i64 = 0,
    height: i64 = 0,
    refresh: f64 = 60,
    scale: f64 = 1,
    transform: i64 = 0,
};

/// The transform names of umbriel, in the order of the wl_output values.
const transforms = [_][]const u8{
    "normal", "90", "180", "270", "flipped", "flipped-90", "flipped-180", "flipped-270",
};

/// The workspace of the windows in a scratchpad that is hidden.
const scratchpad_ws = api.special_ws ++ "scratchpad";

pub const Umbriel = struct {
    gpa: std.mem.Allocator,
    head: *api.Header,
    path_buf: [108]u8 = @splat(0),
    path_len: usize = 0,
    stream: jsonl.Reader = .{},
    handler: api.loop_mod.Handler = undefined,
    /// The model: the newest state of the first three families. The rows and
    /// their strings are in the arena of the family. A new state of a family
    /// resets only that arena.
    workspaces: []const Workspace = &.{},
    windows: []const Window = &.{},
    outputs: []const Output = &.{},
    family: [3]std.heap.ArenaAllocator,
    /// The rows of the snapshot and of the snapshot before it.
    rows: [2]std.heap.ArenaAllocator,
    current: u1 = 0,
    /// The parse memory of one read burst.
    scratch: std.heap.ArenaAllocator,
    overview: bool = false,
    layouts: config.FixedText(64) = .{},
    /// False: the events since the last snapshot changed only titles.
    structure: bool = true,
    focus: config.FixedText(32) = .{},
    /// The appearance values that umbriel has (appearance.zig). Null until
    /// the first `applyConfig`. On the heap: the union payload stays small.
    look: ?*appearance.Sent = null,
    /// The window handles for the window thumbnails (toplevels.zig).
    toplevels: @import("toplevels.zig").Toplevels = .{},

    pub fn init(h: *Umbriel, head: *api.Header, gpa: std.mem.Allocator) void {
        h.* = .{
            .gpa = gpa,
            .head = head,
            .family = @splat(.init(gpa)),
            .rows = @splat(.init(gpa)),
            .scratch = .init(gpa),
        };
    }

    /// Driver contract: connect to the compositor of this session.
    pub fn start(
        h: *Umbriel,
        head: *api.Header,
        gpa: std.mem.Allocator,
        loop: *api.loop_mod.Loop,
    ) void {
        h.init(head, gpa);
        const socket = api.proc.env("UMBRIEL_SOCKET", "");
        if (socket.len == 0 or socket.len >= h.path_buf.len) return;
        @memcpy(h.path_buf[0..socket.len], socket);
        h.path_len = socket.len;
        const fd = jsonl.open(socket, subscribe) orelse return;
        h.handler = .{ .context = h, .ready = onEvents };
        loop.add(fd, linux.EPOLL.IN, &h.handler) catch {
            _ = linux.close(fd);
            return;
        };
        h.stream.fd = fd;
        head.available = true;
        h.toplevels.start(gpa);
        if (probeImeCursor(socket)) _ = linux.write(fd, subscribe_ime.ptr, subscribe_ime.len);
    }

    pub fn deinit(h: *Umbriel) void {
        h.stream.deinit(h.gpa);
        for (&h.family) |*arena| arena.deinit();
        for (&h.rows) |*arena| arena.deinit();
        h.scratch.deinit();
        if (h.look) |l| h.gpa.destroy(l);
        h.toplevels.deinit();
    }

    /// Driver contract: the handle of a window for the window thumbnails.
    pub fn toplevelHandle(h: *Umbriel, address: []const u8) ?*api.ToplevelHandle {
        return h.toplevels.find(address);
    }

    fn path(h: *const Umbriel) []const u8 {
        return h.path_buf[0..h.path_len];
    }

    /// Apply the lines of one read burst: only the newest line of each family.
    pub fn applyBurst(h: *Umbriel, text: []const u8) void {
        var newest: [families.len]?[]const u8 = @splat(null);
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (familyOf(line)) |f| newest[@intFromEnum(f)] = line;
        }
        for (newest, 0..) |line, i| if (line) |l| h.apply(@enumFromInt(i), l);
        _ = h.scratch.reset(.{ .retain_with_limit = keep_bytes });
    }

    /// Apply one event line to the model.
    fn apply(h: *Umbriel, f: Family, line: []const u8) void {
        const a = h.scratch.allocator();
        switch (f) {
            .workspaces => {
                const new = data([]const Workspace, a, line) orelse return;
                h.workspaces = h.keepRows(.workspaces, Workspace, new);
            },
            .windows => {
                const new = data([]const Window, a, line) orelse return;
                if (!sameExceptTitle(h.windows, new)) h.structure = true;
                h.windows = h.keepRows(.windows, Window, new);
                h.head.stale = true;
                return;
            },
            .outputs => {
                const new = data([]const OutputJson, a, line) orelse return;
                h.outputs = h.keepRows(.outputs, Output, outputRows(a, new) orelse return);
            },
            .keyboard_layout => {
                const Layouts = struct { names: []const []const u8 = &.{} };
                const new = data(Layouts, a, line) orelse return;
                // The lock screen reads the first letters of each entry. A
                // name can contain a comma: the entry ends there.
                var w: std.Io.Writer = .fixed(&h.layouts.bytes);
                for (new.names, 0..) |name, i| {
                    if (i > 0) w.writeByte(',') catch break;
                    const end = std.mem.indexOfScalar(u8, name, ',') orelse name.len;
                    w.writeAll(name[0..end]) catch break;
                }
                h.layouts.len = @intCast(w.buffered().len);
                return;
            },
            .overview => {
                h.overview = (data(struct { open: bool = false }, a, line) orelse return).open;
                return;
            },
            .ime_cursor => {
                const new = data(ImeCursorJson, a, line) orelse return;
                h.setImeCursor(new);
                return;
            },
        }
        h.structure = true;
        h.head.stale = true;
    }

    fn setImeCursor(h: *Umbriel, new: ImeCursorJson) void {
        h.head.ime_cursor = .{
            .valid = new.valid,
            .exact = new.exact,
            .x = new.x,
            .y = new.y,
            .w = new.w,
            .h = new.h,
            .seq = h.head.ime_cursor.seq +% 1,
            .changed = true,
        };
    }

    pub fn queryCaret(h: *Umbriel) void {
        if (!h.head.available or h.path_len == 0) return;
        var reply: [512]u8 = undefined;
        var fba = std.heap.FixedBufferAllocator.init(&reply);
        const got = jsonl.request(
            fba.allocator(), h.path(), "{\"cmd\":\"ime-cursor\"}",
        ) catch return;
        const Ok = struct { ok: ?ImeCursorJson = null };
        const parsed = std.json.parseFromSliceLeaky(Ok, fba.allocator(), got, borrow) catch return;
        if (parsed.ok) |cur| h.setImeCursor(cur);
    }

    /// Copy the rows and their strings into the arena of the family `f`. The
    /// rows of the state before are then not valid.
    fn keepRows(h: *Umbriel, comptime f: Family, comptime T: type, new: []const T) []const T {
        const arena = &h.family[@intFromEnum(f)];
        _ = arena.reset(.{ .retain_with_limit = keep_bytes });
        const a = arena.allocator();
        const out = a.alloc(T, new.len) catch return &.{};
        for (new, out) |row, *o| {
            o.* = row;
            const info = @typeInfo(T).@"struct";
            inline for (info.field_names, info.field_types) |name, F| {
                if (F != []const u8) continue;
                @field(o, name) = a.dupe(u8, @field(row, name)) catch "";
            }
        }
        return out;
    }

    fn workspace(h: *const Umbriel, id: []const u8) ?Workspace {
        for (h.workspaces) |w| if (std.mem.eql(u8, w.id, id)) return w;
        return null;
    }

    fn outputIndex(h: *const Umbriel, name: []const u8) ?usize {
        for (h.outputs, 0..) |o, i| if (std.mem.eql(u8, o.name, name)) return i;
        return null;
    }

    /// Make the snapshot of the shell from the model. This sends no request.
    /// The rows of the snapshot before this one stay until the next call.
    pub fn refresh(h: *Umbriel) void {
        if (!h.head.stale) return;
        const next = h.current ^ 1;
        _ = h.rows[next].reset(.{ .retain_with_limit = keep_bytes });
        var snap = h.snapshot(h.rows[next].allocator()) catch return;
        snap.serial = h.head.snapshot.serial + 1;
        h.head.snapshot = snap;
        h.current = next;
        if (!h.focus.eqlStr(snap.active)) {
            h.focus.set(snap.active);
            const class = if (snap.activeClient()) |cl| cl.class else "";
            h.head.focus_class.set(class);
            h.head.focus_changed = true;
        }
        h.head.stale = false;
        if (h.structure) h.head.changed = true else h.head.title_changed = true;
        h.structure = false;
    }

    /// The rows of the snapshot. All text is a copy in `a`. The `id` of a
    /// workspace row is its position on its output: the bar shows numbered
    /// workspaces. The workspaces of the focused output are first.
    fn snapshot(h: *const Umbriel, a: std.mem.Allocator) !api.Snapshot {
        var focus_output: []const u8 = "";
        var active: []const u8 = "";
        for (h.outputs) |o| if (o.focused) {
            focus_output = o.name;
        };
        for (h.workspaces) |w| if (w.focused) {
            active = w.focused_window;
        };
        const workspaces = try a.alloc(api.Workspace, h.workspaces.len);
        var n: usize = 0;
        for ([_]bool{ true, false }) |first| for (h.workspaces) |w| {
            const missing = w.output.len > 0 and h.outputIndex(w.output) == null;
            if (h.outputs.len > 0 and missing) continue;
            if (std.mem.eql(u8, w.output, focus_output) != first) continue;
            workspaces[n] = .{
                .id = w.index,
                .name = try a.dupe(u8, w.name),
                .monitor = try a.dupe(u8, w.output),
                .windows = w.window_count,
            };
            n += 1;
        };
        const monitors = try a.alloc(api.MonitorRow, h.outputs.len);
        for (h.outputs, monitors, 0..) |o, *m, i| {
            const ws = h.workspace(o.active_workspace) orelse Workspace{};
            m.* = .{
                .id = @intCast(i),
                .name = try a.dupe(u8, o.name),
                .description = try a.dupe(u8, o.description),
                .focused = o.focused,
                .activeWorkspace = .{ .id = ws.index, .name = try a.dupe(u8, ws.name) },
                .x = o.x,
                .y = o.y,
                .width = o.width,
                .height = o.height,
                .refreshRate = o.refresh,
                .scale = o.scale,
                .transform = o.transform,
            };
        }
        const clients = try a.alloc(api.Client, h.windows.len);
        var snap: api.Snapshot = .{ .workspaces = workspaces[0..n], .monitors = monitors };
        for (h.windows, clients, 0..) |w, *c, i| {
            const class = try a.dupe(u8, w.app_id);
            const ws = h.workspace(w.workspace) orelse Workspace{};
            const focused = active.len > 0 and std.mem.eql(u8, w.id, active);
            c.* = .{
                .address = try a.dupe(u8, w.id),
                .class = class,
                .initialClass = class,
                .title = try a.dupe(u8, w.title),
                .pid = w.pid,
                .floating = w.floating,
                .hidden = w.minimized,
                .fullscreen = if (w.fullscreen) 2 else @intFromBool(w.maximized),
                .monitor = @intCast(h.outputIndex(w.output) orelse 0),
                .workspace = .{ .id = ws.index, .name = try a.dupe(u8, ws.name) },
                // umbriel sends no focus order: the focused window is first.
                .focusHistoryID = if (focused) 0 else @intCast(i + 1),
                .at = .{ w.x, w.y },
                .size = .{ w.w, w.h },
            };
            if (w.minimized) c.workspace = .{ .id = -99, .name = api.minimized_ws };
            if (w.scratchpad.len > 0 and !w.visible) {
                c.workspace = .{ .id = -98, .name = scratchpad_ws };
            }
            if (focused) snap.active = c.address;
        }
        snap.clients = clients;
        return snap;
    }

    // --- verbs ----------------------------------------------------------

    /// Send one action on a short connection. `fields` is the JSON text after
    /// "cmd". The request and the reply use no heap memory.
    fn act(h: *const Umbriel, comptime fields: []const u8, args: anytype) void {
        var buffer: [256]u8 = undefined;
        var reply: [512]u8 = undefined;
        var fba = std.heap.FixedBufferAllocator.init(&reply);
        const line = actionLine(&buffer, fields, args) orelse return;
        const got = jsonl.request(fba.allocator(), h.path(), line) catch return;
        if (!std.mem.startsWith(u8, got, "{\"err\"")) return;
        std.log.warn("umbriel: {s}: {s}", .{ line, got });
    }

    /// Send the action `name` for the window `address`.
    fn windowAct(h: *const Umbriel, comptime name: []const u8, address: []const u8) void {
        const id = windowId(address) orelse return;
        h.act("\"action\":\"" ++ name ++ "\",\"window\":\"{s}\"", .{id});
    }

    /// Send the action `name` that has no field. It acts on the focused window.
    fn plainAct(h: *const Umbriel, comptime name: []const u8) void {
        h.act("\"action\":\"" ++ name ++ "\"", .{});
    }

    /// `id` is a workspace position on the focused output (from 1 to 64).
    pub fn focusWorkspace(h: *Umbriel, id: i64) void {
        const fields = "\"action\":\"workspace-switch\",\"workspace\":{d}";
        h.act(fields, .{std.math.clamp(id, 1, 64)});
    }

    pub fn focusWindow(h: *Umbriel, address: []const u8) void {
        h.windowAct("window-focus", address);
    }

    pub fn closeWindow(h: *Umbriel, address: []const u8) void {
        h.windowAct("window-close", address);
    }

    /// `workspace` is the text of a workspace position. The view stays: the
    /// action moves the focused window, so the driver focuses the window first.
    pub fn moveWindow(h: *Umbriel, address: []const u8, workspace_text: []const u8) void {
        const n = std.fmt.parseInt(i64, workspace_text, 10) catch return;
        if (windowId(address) == null) return;
        h.windowAct("window-focus", address);
        const fields = "\"action\":\"window-move-to-workspace-silent\",\"workspace\":{d}";
        h.act(fields, .{std.math.clamp(n, 1, 64)});
    }

    /// Minimize a window, or show it again. umbriel minimizes only floating
    /// windows. A focus request shows one minimized window again
    /// (`window-restore-minimized` has no window field).
    pub fn setMinimized(h: *Umbriel, address: []const u8, on: bool, _: i64) void {
        if (on) h.windowAct("window-minimize", address) else h.windowAct("window-focus", address);
    }

    /// The minimize and restore move of the genie effect. umbriel has no
    /// animation switch for one move, so `animations` has no effect.
    pub fn moveInstant(h: *Umbriel, address: []const u8, on: bool, ws: i64, _: ?bool) void {
        h.setMinimized(address, on, ws);
    }

    /// The action acts on the focused window, so the driver focuses it first.
    pub fn toggleMaximize(h: *Umbriel, address: []const u8) void {
        if (windowId(address) == null) return;
        h.windowAct("window-focus", address);
        h.plainAct("window-toggle-maximize");
    }

    /// Not a verb of the shell. The live test program calls it.
    pub fn toggleFullscreen(h: *Umbriel, address: []const u8) void {
        if (windowId(address) == null) return;
        h.windowAct("window-focus", address);
        h.plainAct("window-toggle-fullscreen");
    }

    /// Change the focused window between the floating and the tiled layout.
    pub fn toggleFloat(h: *Umbriel) void {
        h.plainAct("window-toggle-floating");
    }

    /// Set the layout of the active workspace. umbriel has no layout for all
    /// workspaces at run time.
    pub fn setLayoutMode(h: *Umbriel, mode: config.LayoutMode, hcfg: config.Config.Hyprland) void {
        const name = switch (mode) {
            .scroll => "scrolling",
            .tile => @tagName(hcfg.tile_layout),
            .float => "stacking",
        };
        h.act("\"action\":\"workspace-set-layout\",\"layout\":\"{s}\"", .{name});
    }

    /// True when the overview of umbriel is open. The event stream gives it.
    pub fn overviewActive(h: *const Umbriel) bool {
        return h.overview;
    }

    pub fn overviewToggle(h: *Umbriel) void {
        h.plainAct("overview-toggle");
    }

    /// The names of the keyboard layouts, with a comma between two names.
    /// The event stream gives them.
    pub fn keyboardLayouts(h: *const Umbriel, out: *config.FixedText(64)) void {
        out.set(h.layouts.slice());
    }

    /// Not a verb of the shell. The live test program calls it.
    pub fn keyboardLayoutNext(h: *Umbriel) void {
        h.plainAct("keyboard-layout-next");
    }

    /// Send the changed appearance values of the shell (gaps, borders, blur,
    /// shadow, animations, input) as runtime overrides. The first call only
    /// records the values. `force` changes nothing: a request goes only
    /// for a changed value.
    pub fn applyConfig(h: *Umbriel, cfg: config.Config, _: bool) void {
        if (h.path_len == 0) return;
        const first = h.look == null;
        if (first) h.look = h.gpa.create(appearance.Sent) catch return;
        _ = appearance.sync(h.look.?, first, cfg, h.path());
    }

    pub fn exit(h: *Umbriel) void {
        h.act("\"action\":\"session-quit\",\"skip_confirmation\":true", .{});
    }
};

/// The family of an event line. A string value cannot hold the key text,
/// because JSON escapes the quotes in a string.
pub fn familyOf(line: []const u8) ?Family {
    const key = "\"event\":\"";
    const at = std.mem.lastIndexOf(u8, line, key) orelse return null;
    const rest = line[at + key.len ..];
    return std.meta.stringToEnum(Family, rest[0 .. std.mem.indexOfScalar(u8, rest, '"') orelse 0]);
}

/// The value of "data" in an event line. Strings point into `line` when
/// they have no escapes.
fn data(comptime T: type, a: std.mem.Allocator, line: []const u8) ?T {
    const Event = struct { data: T };
    const ev = std.json.parseFromSliceLeaky(Event, a, line, borrow) catch return null;
    return ev.data;
}

/// The outputs that are on, with the current mode.
fn outputRows(a: std.mem.Allocator, list: []const OutputJson) ?[]const Output {
    var out: std.ArrayList(Output) = .empty;
    for (list) |o| {
        if (!o.enabled) continue;
        if (api.isAudioOnlyOutput(o.description orelse "") or api.isAudioOnlyOutput(o.name)) {
            continue;
        }
        var row: Output = .{
            .name = o.name,
            .description = o.description orelse "",
            .active_workspace = o.active_workspace orelse "",
            .focused = o.focused,
            .x = o.position.x,
            .y = o.position.y,
            .scale = o.scale,
        };
        for (o.modes) |m| if (m.current) {
            row.width = m.width;
            row.height = m.height;
            if (m.refresh_mhz > 0) row.refresh = @as(f64, @floatFromInt(m.refresh_mhz)) / 1000;
        };
        for (transforms, 0..) |name, i| {
            if (std.mem.eql(u8, name, o.transform)) row.transform = @intCast(i);
        }
        out.append(a, row) catch return null;
    }
    return out.items;
}

/// True when the two window lists differ only in titles.
fn sameExceptTitle(old: []const Window, new: []const Window) bool {
    if (old.len != new.len) return false;
    const info = @typeInfo(Window).@"struct";
    for (old, new) |o, n| inline for (info.field_names, info.field_types) |name, F| {
        const x = @field(o, name);
        const y = @field(n, name);
        const same = if (F == []const u8) std.mem.eql(u8, x, y) else x == y;
        if (!same and !comptime std.mem.eql(u8, name, "title")) return false;
    };
    return true;
}

/// The window identifier of umbriel: 32 hexadecimal digits. The check keeps
/// other text out of the request.
pub fn windowId(address: []const u8) ?[]const u8 {
    if (address.len == 0 or address.len > 32) return null;
    for (address) |ch| if (!std.ascii.isHex(ch)) return null;
    return address;
}

/// Returns true when the running umbriel supports the `ime-cursor` IPC command.
pub fn probeImeCursor(socket: []const u8) bool {
    if (socket.len == 0) return false;
    var reply: [512]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&reply);
    const got = jsonl.request(
        fba.allocator(), socket, "{\"cmd\":\"ime-cursor\"}",
    ) catch return false;
    const Ok = struct { ok: ?ImeCursorJson = null };
    const parsed = std.json.parseFromSliceLeaky(
        Ok, fba.allocator(), got, borrow,
    ) catch return false;
    return parsed.ok != null;
}

/// The request line of an action. `fields` is the JSON text after "cmd".
pub fn actionLine(buffer: []u8, comptime fields: []const u8, args: anytype) ?[]const u8 {
    return std.fmt.bufPrint(buffer, "{{\"cmd\":\"action\"," ++ fields ++ "}}", args) catch null;
}

fn onEvents(context: *anyopaque, _: u32) void {
    const h: *Umbriel = @ptrCast(@alignCast(context));
    if (h.stream.burst(h.gpa)) |text| h.applyBurst(text);
    if (!h.stream.closed) return;
    // umbriel closed the stream. The driver does not connect again.
    h.stream.deinit(h.gpa);
    h.head.available = false;
}
