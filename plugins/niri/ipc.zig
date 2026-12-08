// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! niri driver: the event stream, the model, the snapshot and the verbs.
//! The driver holds one resident descriptor: the event stream of $NIRI_SOCKET.
//! niri sends the full state at the start of the stream, then the changes.
//! The driver applies each event to its model. It sends no request for the
//! snapshot. An action uses one short connection. Protocol: niri 26.04, one
//! JSON line for each request, reply and event.
const std = @import("std");
const linux = std.os.linux;
const api = @import("shell").sdk;
const jsonl = api.jsonl;
const config = api.config;
const appearance = @import("appearance.zig");

const borrow = std.json.ParseOptions{ .ignore_unknown_fields = true, .allocate = .alloc_if_needed };
/// The compaction limit of the model strings (bytes).
const text_limit = 64 << 10;

const Ts = struct { secs: u64 = 0, nanos: u64 = 0 };

/// Position and size fields reported in `Window.layout` / `WindowLayoutsChanged`.
const WindowLayout = struct {
    window_size: [2]i64 = .{ 0, 0 },
    tile_pos_in_workspace_view: ?[2]f64 = null,
    window_offset_in_tile: [2]f64 = .{ 0, 0 },

    fn eql(a: WindowLayout, b: WindowLayout) bool {
        return std.meta.eql(a.window_size, b.window_size) and
            std.meta.eql(a.tile_pos_in_workspace_view, b.tile_pos_in_workspace_view) and
            std.meta.eql(a.window_offset_in_tile, b.window_offset_in_tile);
    }
};

/// One tuple element `(window_id, WindowLayout)` of `WindowLayoutsChanged`.
const LayoutChange = struct {
    id: u64 = 0,
    layout: WindowLayout = .{},

    pub fn jsonParse(a: std.mem.Allocator, src: anytype, o: std.json.ParseOptions) !LayoutChange {
        if (try src.next() != .array_begin) return error.UnexpectedToken;
        const id = try std.json.innerParse(u64, a, src, o);
        const layout = try std.json.innerParse(WindowLayout, a, src, o);
        if (try src.next() != .array_end) return error.UnexpectedToken;
        return .{ .id = id, .layout = layout };
    }
};

/// A window of niri. The fields have the names of the niri JSON.
const Window = struct {
    id: u64 = 0,
    title: ?[]const u8 = null,
    app_id: ?[]const u8 = null,
    pid: ?i64 = null,
    workspace_id: ?u64 = null,
    is_focused: bool = false,
    is_floating: bool = false,
    layout: WindowLayout = .{},
    focus_timestamp: ?Ts = null,

    fn stamp(w: Window) u64 {
        const t = w.focus_timestamp orelse return 0;
        return t.secs *% std.time.ns_per_s +% t.nanos;
    }
};

/// A workspace of niri. `idx` is the position on its output (from 1).
const Workspace = struct {
    id: u64 = 0,
    idx: i64 = 0,
    name: ?[]const u8 = null,
    output: ?[]const u8 = null,
    is_active: bool = false,
    is_focused: bool = false,
};

/// One line of the event stream. niri sends an object with one key: the
/// name of the event. The other event names are ignored.
const Event = struct {
    WorkspacesChanged: ?struct { workspaces: []const Workspace } = null,
    WorkspaceActivated: ?struct { id: u64, focused: bool = false } = null,
    WindowsChanged: ?struct { windows: []const Window } = null,
    WindowOpenedOrChanged: ?struct { window: Window } = null,
    WindowClosed: ?struct { id: u64 } = null,
    WindowFocusChanged: ?struct { id: ?u64 = null } = null,
    WindowFocusTimestampChanged: ?struct { id: u64, focus_timestamp: ?Ts = null } = null,
    WindowLayoutsChanged: ?struct { changes: []const LayoutChange } = null,
    KeyboardLayoutsChanged: ?struct {
        keyboard_layouts: struct { names: []const []const u8 },
    } = null,
    OverviewOpenedOrClosed: ?struct { is_open: bool } = null,
};

/// One output of the reply to the request "Outputs".
const OutputJson = struct {
    name: []const u8 = "",
    make: []const u8 = "",
    model: []const u8 = "",
    serial: ?[]const u8 = null,
    modes: []const struct { width: i64 = 0, height: i64 = 0, refresh_rate: f64 = 60000 } = &.{},
    current_mode: ?usize = null,
    logical: ?struct { x: i64 = 0, y: i64 = 0, scale: f64 = 1, transform: []const u8 = "" } = null,
};
const OutputsReply = struct {
    Ok: ?struct { Outputs: std.json.ArrayHashMap(OutputJson) } = null,
};

/// An output that is on. Width and height are the pixels of the mode.
const Output = struct {
    name: ?[]const u8 = null,
    description: ?[]const u8 = null,
    x: i64 = 0,
    y: i64 = 0,
    width: i64 = 0,
    height: i64 = 0,
    refresh: f64 = 60,
    scale: f64 = 1,
    transform: i64 = 0,
};

/// The transform names of niri, in the order of the wl_output transform values.
const transforms = [_][]const u8{
    "Normal", "90", "180", "270", "Flipped", "Flipped90", "Flipped180", "Flipped270",
};

fn same(a: ?[]const u8, b: ?[]const u8) bool {
    return std.mem.eql(u8, a orelse "", b orelse "");
}

fn own(a: std.mem.Allocator, s: ?[]const u8) []const u8 {
    return a.dupe(u8, s orelse "") catch "";
}

/// The number in the opaque window identifier of the shell.
fn number(text: []const u8) ?u64 {
    return std.fmt.parseInt(u64, text, 10) catch null;
}

/// The request line of an action. `body` is the text of the action object.
fn actionLine(buffer: []u8, comptime body: []const u8, args: anytype) ?[]const u8 {
    return std.fmt.bufPrint(buffer, "{{\"Action\":{{" ++ body ++ "}}}}", args) catch null;
}

pub const Niri = struct {
    gpa: std.mem.Allocator,
    head: *api.Header,
    path_buf: [108]u8 = @splat(0),
    path_len: usize = 0,
    stream: jsonl.Reader = .{},
    handler: api.loop_mod.Handler = undefined,
    // The model: the state that the events gave. `text` holds its strings.
    windows: std.ArrayList(Window) = .empty,
    workspaces: std.ArrayList(Workspace) = .empty,
    outputs: std.ArrayList(Output) = .empty,
    text: std.heap.ArenaAllocator,
    /// Bytes of strings in `text`, with the strings that no row uses now.
    used: usize = 0,
    limit: usize = text_limit,
    /// The rows of the snapshot and of the snapshot before it.
    rows: [2]std.heap.ArenaAllocator,
    current: u1 = 0,
    /// The parse memory of one batch of events.
    scratch: std.heap.ArenaAllocator,
    overview: bool = false,
    layouts: config.FixedText(64) = .{},
    /// False: the events since the last snapshot changed only titles.
    structure: bool = true,
    focus: u64 = 0,
    audio_out: config.FixedText(32) = .{},
    drop_app: config.FixedText(72) = .{},
    drop_rect: [4]f32 = .{ 0, 0, 0, 0 },
    drop_edge: config.BarPosition = .top,

    fn init(h: *Niri, head: *api.Header, gpa: std.mem.Allocator) void {
        h.* = .{
            .gpa = gpa,
            .head = head,
            .text = .init(gpa),
            .rows = @splat(.init(gpa)),
            .scratch = .init(gpa),
        };
    }

    /// Driver contract: connect to the compositor of this session.
    pub fn start(
        h: *Niri,
        head: *api.Header,
        gpa: std.mem.Allocator,
        loop: *api.loop_mod.Loop,
    ) void {
        h.init(head, gpa);
        const socket = api.proc.env("NIRI_SOCKET", "");
        if (socket.len == 0 or socket.len >= h.path_buf.len) return;
        @memcpy(h.path_buf[0..socket.len], socket);
        h.path_len = socket.len;
        const fd = jsonl.open(socket, "\"EventStream\"") orelse return;
        h.handler = .{ .context = h, .ready = onEvents };
        loop.add(fd, linux.EPOLL.IN, &h.handler) catch {
            _ = linux.close(fd);
            return;
        };
        h.stream.fd = fd;
        head.available = true;
        h.queryOutputs();
    }

    pub fn deinit(h: *Niri) void {
        h.stream.deinit(h.gpa);
        h.windows.deinit(h.gpa);
        h.workspaces.deinit(h.gpa);
        h.outputs.deinit(h.gpa);
        h.text.deinit();
        for (&h.rows) |*arena| arena.deinit();
        h.scratch.deinit();
    }

    fn path(h: *const Niri) []const u8 {
        return h.path_buf[0..h.path_len];
    }

    /// Copy a string into the model.
    fn keep(h: *Niri, s: ?[]const u8) ?[]const u8 {
        const value = s orelse return null;
        h.used += value.len;
        return h.text.allocator().dupe(u8, value) catch null;
    }

    /// Move the strings of the model to a new arena. This releases the
    /// strings that no row uses now.
    fn compact(h: *Niri) void {
        var old = h.text;
        h.text = .init(h.gpa);
        h.used = 0;
        for (h.windows.items) |*w| {
            w.title = h.keep(w.title);
            w.app_id = h.keep(w.app_id);
        }
        for (h.workspaces.items) |*w| {
            w.name = h.keep(w.name);
            w.output = h.keep(w.output);
        }
        for (h.outputs.items) |*o| {
            o.name = h.keep(o.name);
            o.description = h.keep(o.description);
        }
        old.deinit();
        h.limit = @max(text_limit, 2 * h.used);
    }

    fn window(h: *Niri, id: u64) ?*Window {
        for (h.windows.items) |*w| if (w.id == id) return w;
        return null;
    }

    fn workspace(h: *const Niri, id: ?u64) ?Workspace {
        for (h.workspaces.items) |w| if (w.id == id) return w;
        return null;
    }

    fn outputIndex(h: *const Niri, name: ?[]const u8) ?usize {
        for (h.outputs.items, 0..) |o, i| if (same(o.name, name)) return i;
        return null;
    }

    /// Write `new` to the model row `w`. A string that did not change stays.
    fn storeWindow(h: *Niri, w: *Window, new: Window) void {
        const old = w.*;
        w.* = new;
        w.title = if (same(old.title, new.title)) old.title else h.keep(new.title);
        w.app_id = if (same(old.app_id, new.app_id)) old.app_id else h.keep(new.app_id);
    }

    /// Apply one line of the event stream to the model.
    fn apply(h: *Niri, line: []const u8) void {
        const a = h.scratch.allocator();
        const ev = std.json.parseFromSliceLeaky(Event, a, line, borrow) catch return;
        if (ev.WorkspacesChanged) |e| {
            h.workspaces.clearRetainingCapacity();
            for (e.workspaces) |new| {
                var w = new;
                w.name = h.keep(new.name);
                w.output = h.keep(new.output);
                h.workspaces.append(h.gpa, w) catch {};
            }
            if (h.outputsDiffer()) h.queryOutputs();
        } else if (ev.WorkspaceActivated) |e| {
            const output = (h.workspace(e.id) orelse return).output;
            for (h.workspaces.items) |*w| {
                if (same(w.output, output)) w.is_active = w.id == e.id;
                if (e.focused) w.is_focused = w.id == e.id;
            }
        } else if (ev.WindowsChanged) |e| {
            h.windows.clearRetainingCapacity();
            for (e.windows) |new| {
                const w = h.windows.addOne(h.gpa) catch break;
                w.* = .{};
                h.storeWindow(w, new);
            }
        } else if (ev.WindowOpenedOrChanged) |e| {
            const new = e.window;
            const found = h.window(new.id);
            const before: Window = if (found) |w| w.* else .{};
            if (new.is_focused) for (h.windows.items) |*w| {
                w.is_focused = false;
            };
            const w = found orelse h.windows.addOne(h.gpa) catch return;
            if (found == null) w.* = .{};
            h.storeWindow(w, new);
            if (found == null and h.drop_app.len > 0 and same(new.app_id, h.drop_app.slice())) {
                h.placeDrop(new);
            }
            const title_only = found != null and before.stamp() == new.stamp() and
                before.pid == new.pid and before.workspace_id == new.workspace_id and
                before.is_focused == new.is_focused and before.is_floating == new.is_floating and
                before.layout.eql(new.layout) and same(before.app_id, new.app_id);
            if (title_only) {
                if (!same(before.title, new.title)) h.head.stale = true;
                return;
            }
        } else if (ev.WindowClosed) |e| {
            for (h.windows.items, 0..) |w, i| if (w.id == e.id) {
                _ = h.windows.orderedRemove(i);
                break;
            };
        } else if (ev.WindowFocusChanged) |e| {
            for (h.windows.items) |*w| w.is_focused = w.id == (e.id orelse 0);
        } else if (ev.WindowFocusTimestampChanged) |e| {
            (h.window(e.id) orelse return).focus_timestamp = e.focus_timestamp;
        } else if (ev.WindowLayoutsChanged) |e| {
            for (e.changes) |chg| if (h.window(chg.id)) |w| {
                w.layout = chg.layout;
            };
        } else if (ev.KeyboardLayoutsChanged) |e| {
            // The lock screen reads the first letters of each entry. A niri
            // name can contain a comma: the entry ends there.
            var w: std.Io.Writer = .fixed(&h.layouts.bytes);
            for (e.keyboard_layouts.names, 0..) |name, i| {
                if (i > 0) w.writeByte(',') catch break;
                w.writeAll(std.mem.sliceTo(name, ',')) catch break;
            }
            h.layouts.len = @intCast(w.buffered().len);
            return;
        } else if (ev.OverviewOpenedOrClosed) |e| {
            h.overview = e.is_open;
            return;
        } else return;
        h.structure = true;
        h.head.stale = true;
    }

    /// True when the workspaces name an output that the model does not
    /// have, or when an output of the model has no workspace.
    fn outputsDiffer(h: *const Niri) bool {
        for (h.workspaces.items) |w| {
            if (h.audio_out.len > 0 and same(w.output, h.audio_out.slice())) continue;
            if (w.output != null and h.outputIndex(w.output) == null) return true;
        }
        next: for (h.outputs.items) |o| {
            for (h.workspaces.items) |w| if (same(w.output, o.name)) continue :next;
            return true;
        }
        return false;
    }

    /// Read the outputs again with one short connection. niri 26.04 sends
    /// no event for an output.
    fn queryOutputs(h: *Niri) void {
        const raw = jsonl.request(h.scratch.allocator(), h.path(), "\"Outputs\"") catch return;
        h.setOutputs(raw);
    }

    fn setOutputs(h: *Niri, raw: []const u8) void {
        const a = h.scratch.allocator();
        const reply = std.json.parseFromSliceLeaky(OutputsReply, a, raw, borrow) catch return;
        const list = (reply.Ok orelse return).Outputs.map.values();
        h.outputs.clearRetainingCapacity();
        h.audio_out.set("");
        for (list) |o| {
            const logical = o.logical orelse continue;
            const index = o.current_mode orelse continue;
            if (index >= o.modes.len) continue;
            const mode = o.modes[index];
            const parts = .{ o.make, o.model, o.serial orelse "" };
            const description = std.fmt.allocPrint(a, "{s} {s} {s}", parts) catch "";
            if (api.isAudioOnlyOutput(description) or api.isAudioOnlyOutput(o.name)) {
                h.audio_out.set(o.name);
                continue;
            }
            var transform: i64 = 0;
            for (transforms, 0..) |name, i| {
                if (std.mem.eql(u8, name, logical.transform)) transform = @intCast(i);
            }
            h.outputs.append(h.gpa, .{
                .name = h.keep(o.name),
                .description = h.keep(std.mem.trim(u8, description, " ")),
                .x = logical.x,
                .y = logical.y,
                .width = mode.width,
                .height = mode.height,
                .refresh = mode.refresh_rate / 1000,
                .scale = logical.scale,
                .transform = transform,
            }) catch {};
        }
        h.structure = true;
        h.head.stale = true;
    }

    /// Make the snapshot of the shell from the model. This sends no request.
    /// The rows of the snapshot before this one stay until the next call.
    /// The `id` of a workspace row is the position of the workspace on its
    /// output: the bar shows numbered workspaces. The workspaces of the
    /// focused output are first.
    pub fn refresh(h: *Niri) void {
        if (!h.head.stale) return;
        if (h.used > h.limit) h.compact();
        const next: u1 = h.current ^ 1;
        _ = h.rows[next].reset(.{ .retain_with_limit = 64 << 10 });
        const a = h.rows[next].allocator();
        var snap: api.Snapshot = .{ .serial = h.head.snapshot.serial + 1 };

        var focus_output: ?[]const u8 = null;
        for (h.workspaces.items) |w| {
            if (w.is_focused) focus_output = w.output;
        }
        const workspaces = a.alloc(api.Workspace, h.workspaces.items.len) catch return;
        var n: usize = 0;
        for ([_]bool{ true, false }) |focused| for (h.workspaces.items) |w| {
            if (h.audio_out.len > 0 and same(w.output, h.audio_out.slice())) continue;
            if (same(w.output, focus_output) != focused) continue;
            var count: i64 = 0;
            for (h.windows.items) |c| count += @intFromBool(c.workspace_id == w.id);
            workspaces[n] = .{
                .id = w.idx,
                .name = own(a, w.name),
                .monitor = own(a, w.output),
                .windows = count,
            };
            n += 1;
        };
        snap.workspaces = workspaces[0..n];

        const monitors = a.alloc(api.MonitorRow, h.outputs.items.len) catch return;
        for (h.outputs.items, monitors, 0..) |o, *m, i| {
            m.* = .{
                .id = @intCast(i),
                .name = own(a, o.name),
                .description = own(a, o.description),
                .x = o.x,
                .y = o.y,
                .width = o.width,
                .height = o.height,
                .refreshRate = o.refresh,
                .scale = o.scale,
                .transform = o.transform,
            };
            for (h.workspaces.items) |w| if (w.is_active and same(w.output, o.name)) {
                m.activeWorkspace = .{ .id = w.idx, .name = own(a, w.name) };
                m.focused = w.is_focused;
            };
        }
        snap.monitors = monitors;

        const clients = a.alloc(api.Client, h.windows.items.len) catch return;
        var focus: u64 = 0;
        for (h.windows.items, clients) |w, *c| {
            var rank: i64 = 0;
            for (h.windows.items) |other| rank += @intFromBool(other.stamp() > w.stamp());
            const class = own(a, w.app_id);
            c.* = .{
                .address = std.fmt.allocPrint(a, "{d}", .{w.id}) catch "",
                .class = class,
                .initialClass = class,
                .title = own(a, w.title),
                .pid = w.pid orelse 0,
                .floating = w.is_floating,
                .focusHistoryID = rank,
            };
            if (h.workspace(w.workspace_id)) |s| {
                c.workspace = .{ .id = s.idx, .name = own(a, s.name) };
                const oi = h.outputIndex(s.output) orelse 0;
                c.monitor = @intCast(oi);
                if (w.layout.tile_pos_in_workspace_view) |tp| {
                    if (w.layout.window_size[0] > 0 and w.layout.window_size[1] > 0) {
                        var ox: f64 = 0;
                        var oy: f64 = 0;
                        if (oi < h.outputs.items.len and same(h.outputs.items[oi].name, s.output)) {
                            ox = @floatFromInt(h.outputs.items[oi].x);
                            oy = @floatFromInt(h.outputs.items[oi].y);
                        }
                        c.at = .{
                            @intFromFloat(@round(ox + tp[0] + w.layout.window_offset_in_tile[0])),
                            @intFromFloat(@round(oy + tp[1] + w.layout.window_offset_in_tile[1])),
                        };
                        c.size = w.layout.window_size;
                    }
                }
            }
            if (!w.is_focused) continue;
            focus = w.id;
            snap.active = c.address;
            if (focus != h.focus) h.head.focus_class.set(class);
        }
        snap.clients = clients;
        if (focus != h.focus) h.head.focus_changed = true;
        h.focus = focus;

        h.head.snapshot = snap;
        h.current = next;
        h.head.stale = false;
        if (h.structure) h.head.changed = true else h.head.title_changed = true;
        h.structure = false;
    }

    /// Send one action on a short connection. The request and the reply
    /// use no heap memory.
    fn act(h: *Niri, comptime body: []const u8, args: anytype) void {
        var buffer: [160]u8 = undefined;
        var reply: [512]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&reply);
        const line = actionLine(&buffer, body, args) orelse return;
        _ = jsonl.request(fba.allocator(), h.path(), line) catch {};
    }

    pub fn focusWindow(h: *Niri, address: []const u8) void {
        h.act("\"FocusWindow\":{{\"id\":{d}}}", .{number(address) orelse return});
    }

    pub fn closeWindow(h: *Niri, address: []const u8) void {
        h.act("\"CloseWindow\":{{\"id\":{d}}}", .{number(address) orelse return});
    }

    /// `workspace` is the text of a workspace position (the `id` of a
    /// workspace row). The focus does not go with the window.
    pub fn moveWindow(h: *Niri, address: []const u8, workspace_text: []const u8) void {
        const id = number(address) orelse return;
        const index = number(workspace_text) orelse return;
        const body = "\"MoveWindowToWorkspace\":{{\"window_id\":{d}," ++
            "\"reference\":{{\"Index\":{d}}},\"focus\":false}}";
        h.act(body, .{ id, index });
    }

    /// niri has no maximized state for one window. The verb sets the
    /// window to the full screen, or back.
    pub fn toggleMaximize(h: *Niri, address: []const u8) void {
        h.act("\"FullscreenWindow\":{{\"id\":{d}}}", .{number(address) orelse return});
    }

    /// Change the focused window between the floating and the tiled layout.
    pub fn toggleFloat(h: *Niri) void {
        h.act("\"ToggleWindowFloating\":{{\"id\":null}}", .{});
    }

    /// Remember the desired floating rect for the next applet dropdown window.
    pub fn placeFloating(
        h: *Niri,
        app_id: []const u8,
        rect: [4]f32,
        edge: config.BarPosition,
    ) void {
        h.drop_app.set(app_id);
        h.drop_rect = rect;
        h.drop_edge = edge;
    }

    fn placeDrop(h: *Niri, win: Window) void {
        h.drop_app.set("");
        if (h.path_len == 0) return;
        var ox: f32 = 0;
        var oy: f32 = 0;
        if (h.workspace(win.workspace_id)) |ws| {
            if (h.outputIndex(ws.output)) |oi| {
                ox = @floatFromInt(h.outputs.items[oi].x);
                oy = @floatFromInt(h.outputs.items[oi].y);
            }
        }
        const lx = h.drop_rect[0] - ox;
        const ly = h.drop_rect[1] - oy;
        const wx: f32 = if (h.drop_edge == .left) api.theme.popup_gap else @max(0, lx);
        const wy: f32 = if (h.drop_edge == .top) api.theme.popup_gap else @max(0, ly);
        const w: i32 = @max(1, @as(i32, @intFromFloat(@round(h.drop_rect[2]))));
        const ht: i32 = @max(1, @as(i32, @intFromFloat(@round(h.drop_rect[3]))));
        h.act("\"MoveWindowToFloating\":{{\"id\":{d}}}", .{win.id});
        h.act("\"SetWindowWidth\":{{\"id\":{d},\"change\":{{\"SetFixed\":{d}}}}}", .{ win.id, w });
        const sh = "\"SetWindowHeight\":{{\"id\":{d},\"change\":{{\"SetFixed\":{d}}}}}";
        h.act(sh, .{ win.id, ht });
        const mv = "\"MoveFloatingWindow\":{{\"id\":{d}," ++
            "\"x\":{{\"SetFixed\":{d:.1}}},\"y\":{{\"SetFixed\":{d:.1}}}}}";
        h.act(mv, .{ win.id, wx, wy });
    }

    /// `id` is a workspace position on the focused output.
    pub fn focusWorkspace(h: *Niri, id: i64) void {
        h.act("\"FocusWorkspace\":{{\"reference\":{{\"Index\":{d}}}}}", .{@max(id, 0)});
    }

    /// True when the overview of niri is open. The event stream gives it.
    pub fn overviewActive(h: *const Niri) bool {
        return h.overview;
    }

    pub fn overviewToggle(h: *Niri) void {
        h.act("\"ToggleOverview\":{{}}", .{});
    }

    /// The names of the keyboard layouts, with a comma between two names
    /// (for example "English (US),German"). The event stream gives them.
    pub fn keyboardLayouts(h: *const Niri, out: *config.FixedText(64)) void {
        out.set(h.layouts.slice());
    }

    pub fn exit(h: *Niri) void {
        h.act("\"Quit\":{{\"skip_confirmation\":true}}", .{});
    }

    /// Write the appearance file (appearance.zig) when its text changes.
    /// niri reloads its configuration when the included file changes.
    /// `force` changes nothing: niri has no live state outside the file.
    pub fn applyConfig(h: *Niri, cfg: config.Config, force: bool) void {
        _ = force;
        _ = appearance.sync(h.gpa, cfg);
    }

    fn onEvents(context: *anyopaque, _: u32) void {
        const h: *Niri = @ptrCast(@alignCast(context));
        _ = h.scratch.reset(.{ .retain_with_limit = 64 << 10 });
        while (h.stream.next(h.gpa)) |line| h.apply(line);
        if (!h.stream.closed) return;
        // niri closed the stream. The driver does not connect again.
        h.stream.deinit(h.gpa);
        h.head.available = false;
    }
};

// Lines that niri 26.04 sent in a nested session (tools/s7-probe.sh).
const ev_workspaces = "{\"WorkspacesChanged\":{\"workspaces\":[" ++
    "{\"id\":1,\"idx\":1,\"name\":null,\"output\":\"winit\",\"is_urgent\":false," ++
    "\"is_active\":true," ++
    "\"is_focused\":true,\"active_window_id\":2}," ++
    "{\"id\":3,\"idx\":2,\"name\":null,\"output\":\"winit\",\"is_urgent\":false," ++
    "\"is_active\":false," ++
    "\"is_focused\":false,\"active_window_id\":null}]}}";
fn evWindow(
    comptime title: []const u8,
    comptime workspace_id: []const u8,
    comptime floating: []const u8,
) []const u8 {
    return "{\"WindowOpenedOrChanged\":{\"window\":{\"id\":2,\"title\":\"" ++ title ++
        "\",\"app_id\":\"com.calico.Settings\",\"pid\":163,\"workspace_id\":" ++ workspace_id ++
        ",\"is_focused\":true,\"is_floating\":" ++ floating ++
        ",\"is_urgent\":false,\"layout\":{" ++
        "\"pos_in_scrolling_layout\":[1,1],\"tile_size\":[934.0,988.0]," ++
        "\"window_size\":[934,988]," ++
        "\"tile_pos_in_workspace_view\":null,\"window_offset_in_tile\":[0.0,0.0]}," ++
        "\"focus_timestamp\":{\"secs\":16000,\"nanos\":464317545}}}}";
}
const reply_outputs = "{\"Ok\":{\"Outputs\":{\"winit\":{\"name\":\"winit\",\"make\":\"Smithay\"," ++
    "\"model\":\"Winit\",\"serial\":null,\"physical_size\":null,\"modes\":[{\"width\":1916," ++
    "\"height\":1052,\"refresh_rate\":60000,\"is_preferred\":true}],\"current_mode\":0," ++
    "\"is_custom_mode\":true,\"vrr_supported\":false,\"vrr_enabled\":false,\"logical\":{\"x\":0," ++
    "\"y\":0,\"width\":1916,\"height\":1052,\"scale\":1.0,\"transform\":\"Flipped180\"}}}}}";

test "the events of niri make the snapshot" {
    var head: api.Header = .{};
    var h: Niri = undefined;
    h.init(&head, std.testing.allocator);
    defer h.deinit();
    h.setOutputs(reply_outputs);
    for ([_][]const u8{
        "{\"Ok\":\"Handled\"}",
        ev_workspaces,
        "{\"WindowsChanged\":{\"windows\":[]}}",
        "{\"KeyboardLayoutsChanged\":{\"keyboard_layouts\":{" ++
            "\"names\":[\"English (US)\",\"German\"],\"current_idx\":0}}}",
        "{\"OverviewOpenedOrClosed\":{\"is_open\":true}}",
        "{\"ConfigLoaded\":{\"failed\":true}}",
        evWindow("Calico", "1", "false"),
    }) |line| h.apply(line);
    h.refresh();
    const snap = head.snapshot;
    try std.testing.expect(!head.stale and head.changed and head.focus_changed);
    try std.testing.expectEqual(2, snap.workspaces.len);
    try std.testing.expectEqual(2, snap.workspaces[1].id);
    try std.testing.expectEqual(1, snap.workspaces[0].windows);
    try std.testing.expectEqualStrings("winit", snap.workspaces[0].monitor);
    try std.testing.expectEqual(1, snap.clients.len);
    try std.testing.expectEqualStrings("2", snap.clients[0].address);
    try std.testing.expectEqualStrings("2", snap.active);
    try std.testing.expectEqualStrings("com.calico.Settings", snap.clients[0].class);
    try std.testing.expectEqualStrings("com.calico.Settings", head.focus_class.slice());
    try std.testing.expectEqual(1, snap.clients[0].workspace.id);
    const monitor = snap.monitor("winit").?;
    try std.testing.expect(monitor.focused and monitor.activeWorkspace.id == 1);
    try std.testing.expectEqualStrings("Smithay Winit", monitor.description);
    try std.testing.expectEqual(6, monitor.transform);
    try std.testing.expectEqual([2]f32{ 1916, 1052 }, monitor.logicalSize());
    try std.testing.expect(h.overviewActive());
    var layouts: config.FixedText(64) = .{};
    h.keyboardLayouts(&layouts);
    try std.testing.expectEqualStrings("English (US),German", layouts.slice());

    // A new title is a cheap change. The same window again is no change.
    head.changed = false;
    h.apply(evWindow("Calico 2", "1", "false"));
    try std.testing.expect(head.stale);
    h.refresh();
    try std.testing.expect(head.title_changed and !head.changed);
    try std.testing.expectEqualStrings("Calico 2", head.snapshot.clients[0].title);
    try std.testing.expectEqualStrings("Calico", snap.clients[0].title); // the rows before stay
    h.apply(evWindow("Calico 2", "1", "false"));
    try std.testing.expect(!head.stale);

    // Workspace 3 (position 2) becomes active. The window moves to it and floats.
    h.apply("{\"WorkspaceActivated\":{\"id\":3,\"focused\":true}}");
    h.apply(evWindow("Calico 2", "3", "true"));
    h.refresh();
    try std.testing.expect(head.changed);
    try std.testing.expectEqual(2, head.snapshot.monitor("winit").?.activeWorkspace.id);
    try std.testing.expectEqual(2, head.snapshot.clients[0].workspace.id);
    try std.testing.expect(head.snapshot.clients[0].floating);
    try std.testing.expectEqual(1, head.snapshot.workspace(2).?.windows);

    // WindowLayoutsChanged updates global window geometry for caret/anchor placement.
    h.apply(
        "{\"WindowLayoutsChanged\":{\"changes\":[[2,{" ++
            "\"pos_in_scrolling_layout\":[1,1]," ++
            "\"tile_size\":[934.0,988.0],\"window_size\":[934,988]," ++
            "\"tile_pos_in_workspace_view\":[100.0,40.0]," ++
            "\"window_offset_in_tile\":[2.0,2.0]}]]}}",
    );
    h.refresh();
    try std.testing.expectEqual([2]i64{ 102, 42 }, head.snapshot.clients[0].at);
    try std.testing.expectEqual([2]i64{ 934, 988 }, head.snapshot.clients[0].size);

    h.apply("{\"WindowFocusChanged\":{\"id\":null}}");
    h.apply("{\"WindowClosed\":{\"id\":2}}");
    h.refresh();
    try std.testing.expectEqual(0, head.snapshot.clients.len);
    try std.testing.expectEqualStrings("", head.snapshot.active);
}

test "compaction keeps the strings of the model" {
    var head: api.Header = .{};
    var h: Niri = undefined;
    h.init(&head, std.testing.allocator);
    defer h.deinit();
    h.setOutputs(reply_outputs);
    h.apply(ev_workspaces);
    h.limit = 0;
    for (0..40) |i| {
        h.apply(if (i % 2 == 0) evWindow("a", "1", "false") else evWindow("bb", "1", "false"));
    }
    const before = h.used;
    h.refresh();
    try std.testing.expect(h.used < before and h.limit == text_limit);
    try std.testing.expectEqualStrings("bb", head.snapshot.clients[0].title);
    try std.testing.expectEqualStrings("winit", head.snapshot.monitors[0].name);
}

test "an action is one JSON line of niri" {
    var buffer: [160]u8 = undefined;
    try std.testing.expectEqualStrings(
        "{\"Action\":{\"FocusWorkspace\":{\"reference\":{\"Index\":2}}}}",
        actionLine(&buffer, "\"FocusWorkspace\":{{\"reference\":{{\"Index\":{d}}}}}", .{2}).?,
    );
    try std.testing.expectEqualStrings(
        "{\"Action\":{\"ToggleOverview\":{}}}",
        actionLine(&buffer, "\"ToggleOverview\":{{}}", .{}).?,
    );
    try std.testing.expectEqual(null, number("0x55d161e7b0"));
    try std.testing.expectEqual(null, number("2}}}"));
}

test "the driver has the verbs of the niri column" {
    const verbs = [_]api.Verb{
        .deinit,         .refresh,        .focusWindow,     .closeWindow,
        .moveWindow,     .toggleMaximize, .toggleFloat,     .focusWorkspace,
        .placeFloating,  .overviewActive, .overviewToggle,  .keyboardLayouts,
        .exit,           .applyConfig,
    };
    inline for (@typeInfo(api.Verb).@"enum".field_names) |name| {
        const listed = std.mem.indexOfScalar(api.Verb, &verbs, @field(api.Verb, name)) != null;
        try std.testing.expectEqual(listed, @hasDecl(Niri, name));
    }
    try std.testing.expect(api.caps(.niri).windows and api.caps(.niri).overview == .native);
    try std.testing.expect(!api.caps(.niri).minimize and !api.caps(.niri).ws_fixed);
}
