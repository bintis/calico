// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The cosmic-comp driver. It has no socket. It uses Wayland protocols on the
//! display connection of the shell (api.host.display):
//! - ext_workspace_manager_v1: the workspaces and the "activate" request.
//! - ext_foreign_toplevel_list_v1: the windows, titles and application IDs.
//! - zcosmic_toplevel_info_v1: state, geometry and workspace of each window.
//! - zcosmic_toplevel_manager_v1: the window requests.
//! - wl_output and wl_seat: the output names and the seat of "activate".
//! An event handler changes the model and copies text into fixed buffers. It
//! does not allocate. One object of the compositor has one record on the heap.
//! "refresh" writes the rows of the snapshot into an arena.
const std = @import("std");
const api = @import("shell").sdk;
const c = api.cimport;
const config = api.config;
const appearance = @import("appearance.zig");

/// The bits of Window.state: 1 << (a value of zcosmic_toplevel_handle_v1.state).
pub const maximized: u8 = 1 << c.ZCOSMIC_TOPLEVEL_HANDLE_V1_STATE_MAXIMIZED;
pub const minimized: u8 = 1 << c.ZCOSMIC_TOPLEVEL_HANDLE_V1_STATE_MINIMIZED;
pub const activated: u8 = 1 << c.ZCOSMIC_TOPLEVEL_HANDLE_V1_STATE_ACTIVATED;
pub const fullscreen: u8 = 1 << c.ZCOSMIC_TOPLEVEL_HANDLE_V1_STATE_FULLSCREEN;

/// Bits of Space.state: the values of ext_workspace_handle_v1.state.
const ws_active: u32 = c.EXT_WORKSPACE_HANDLE_V1_STATE_ACTIVE;
const ws_hidden: u32 = c.EXT_WORKSPACE_HANDLE_V1_STATE_HIDDEN;
const ws_float: u32 = c.ZCOSMIC_WORKSPACE_HANDLE_V2_TILING_STATE_FLOATING_ONLY;
const ws_tile: u32 = c.ZCOSMIC_WORKSPACE_HANDLE_V2_TILING_STATE_TILING_ENABLED;

/// The values of the capabilities event of zcosmic_toplevel_manager_v1.
const Cap = enum(u4) {
    close = 1,
    activate = 2,
    maximize = 3,
    minimize = 4,
    /// cosmic-comp 1.12.0 sends this value and not the value 8. It does the
    /// move_to_ext_workspace request and not the move_to_workspace request.
    move_to_workspace = 6,
    move_to_ext_workspace = 8,
};

/// The versions of the protocol files of the build. A bind uses the lower
/// version of the build and the compositor.
const info_version = 3;
const manager_version = 4;

pub const Output = struct {
    d: *Cosmic,
    proxy: *c.struct_wl_output,
    global: u32 = 0,
    version: u32 = 4,
    name: config.FixedText(64) = .{},
    description: config.FixedText(128) = .{},
    x: i32 = 0,
    y: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,
    refresh: i32 = 60000,
    scale: i32 = 1,
    transform: i32 = 0,
    /// The index of the monitor row. "rows" sets it.
    row: usize = 0,

    fn isAudio(o: *const Output) bool {
        return api.isAudioOnlyOutput(o.description.slice()) or
            api.isAudioOnlyOutput(o.name.slice());
    }
};

pub const Group = struct {
    d: *Cosmic,
    proxy: *c.struct_ext_workspace_group_handle_v1,
    out: ?*Output = null,
    order: u32 = 0,
};

pub const Space = struct {
    d: *Cosmic,
    proxy: *c.struct_ext_workspace_handle_v1,
    cosmic: ?*c.struct_zcosmic_workspace_handle_v2 = null,
    ws_caps: u32 = 0,
    tiling: ?bool = null,
    name: config.FixedText(32) = .{},
    coords: [2]u32 = .{ 0, 0 },
    state: u32 = 0,
    group: ?*Group = null,
    seq: u32 = 0,
    /// The workspace number of the snapshot (1 is the first). 0: not shown.
    id: i64 = 0,
    row: usize = 0,

    fn before(_: void, a: *Space, b: *Space) bool {
        const ga: u32 = if (a.group) |g| g.order else std.math.maxInt(u32);
        const gb: u32 = if (b.group) |g| g.order else std.math.maxInt(u32);
        const ka = [4]u32{ ga, a.coords[0], a.coords[1], a.seq };
        const kb = [4]u32{ gb, b.coords[0], b.coords[1], b.seq };
        return std.mem.order(u32, &ka, &kb) == .lt;
    }
};

pub const Window = struct {
    d: *Cosmic,
    ext: *c.struct_ext_foreign_toplevel_handle_v1,
    cosmic: ?*c.struct_zcosmic_toplevel_handle_v1 = null,
    id: u32 = 0,
    title: config.FixedText(192) = .{},
    class: config.FixedText(96) = .{},
    state: u8 = 0,
    space: ?*Space = null,
    out: ?*Output = null,
    /// x, y, width, height. The origin is the origin of "out".
    geo: [4]i32 = .{ 0, 0, 0, 0 },
    /// The value of Cosmic.focus_seq at the last activation.
    stamp: u32 = 0,
    /// The compositor sent a state for the cosmic handle. A handle without
    /// a window gets no state, and a request with it stops cosmic-comp.
    live: bool = false,

    /// The handle for a request of zcosmic_toplevel_manager_v1.
    fn handle(w: *const Window) ?*c.struct_zcosmic_toplevel_handle_v1 {
        return if (w.live) w.cosmic else null;
    }
};

fn as(comptime T: type, data: ?*anyopaque) *T {
    return @ptrCast(@alignCast(data.?));
}

/// Copy protocol text into a fixed buffer. A cut is at a code point border.
fn copy(to: anytype, text: [*c]const u8) void {
    const s: []const u8 = if (text == null) "" else std.mem.span(text);
    var len = @min(s.len, to.bytes.len);
    while (len < s.len and len > 0 and (s[len] & 0xC0) == 0x80) len -= 1;
    to.set(s[0..len]);
}

pub const Cosmic = struct {
    gpa: std.mem.Allocator,
    head: *api.Header,
    registry: ?*c.struct_wl_registry = null,
    spaces_mgr: ?*c.struct_ext_workspace_manager_v1 = null,
    cosmic_ws_mgr: ?*c.struct_zcosmic_workspace_manager_v2 = null,
    list: ?*c.struct_ext_foreign_toplevel_list_v1 = null,
    info: ?*c.struct_zcosmic_toplevel_info_v1 = null,
    manager: ?*c.struct_zcosmic_toplevel_manager_v1 = null,
    manager_v: u32 = 0,
    /// Bit n: the compositor has the capability with the value n.
    caps: u16 = 0,
    seat: ?*c.struct_wl_seat = null,
    seat_v: u32 = 0,
    outputs: std.ArrayList(*Output) = .empty,
    groups: std.ArrayList(*Group) = .empty,
    spaces: std.ArrayList(*Space) = .empty,
    windows: std.ArrayList(*Window) = .empty,
    /// The rows of the snapshot. "refresh" writes into the arena that the
    /// snapshot does not use, then it resets the other one.
    arenas: [2]std.heap.ArenaAllocator,
    current: u1 = 0,
    /// The model changed after the last "refresh".
    dirty: bool = true,
    /// Only titles changed after the last "refresh".
    dirty_titles: bool = false,
    next_id: u32 = 1,
    space_seq: u32 = 0,
    focus_seq: u32 = 0,
    active: ?*Window = null,
    focus_out: ?*Output = null,

    /// Driver contract: use the display of the shell. The globals come later,
    /// in the usual dispatch of the shell. "available" becomes true when the
    /// compositor has zcosmic_toplevel_info_v1.
    pub fn start(
        d: *Cosmic,
        head: *api.Header,
        gpa: std.mem.Allocator,
        _: *api.loop_mod.Loop,
    ) void {
        d.* = .{ .gpa = gpa, .head = head, .arenas = .{ .init(gpa), .init(gpa) } };
        const display = api.host.display orelse return;
        d.registry = c.wl_display_get_registry(display);
        _ = c.wl_registry_add_listener(d.registry, &registry_listener, d);
    }

    pub fn deinit(d: *Cosmic) void {
        while (d.windows.items.len > 0) d.dropWindow(d.windows.items[d.windows.items.len - 1]);
        while (d.spaces.items.len > 0) d.dropSpace(d.spaces.items[d.spaces.items.len - 1]);
        while (d.groups.items.len > 0) d.dropGroup(d.groups.items[d.groups.items.len - 1]);
        while (d.outputs.items.len > 0) d.dropOutput(d.outputs.items[d.outputs.items.len - 1]);
        // No "destroy" request: cosmic-comp 1.12.0 stops at this request
        // (toplevel_management.rs, "unreachable"). Release only the proxy.
        if (d.manager) |m| c.wl_proxy_destroy(@ptrCast(m));
        // "stop" ends the events of the object. The protocol has no other
        // request for this (the file marks "stop" as deprecated).
        if (d.info) |i| {
            c.zcosmic_toplevel_info_v1_stop(i);
            c.zcosmic_toplevel_info_v1_destroy(i);
        }
        if (d.list) |l| {
            c.ext_foreign_toplevel_list_v1_stop(l);
            c.ext_foreign_toplevel_list_v1_destroy(l);
        }
        if (d.cosmic_ws_mgr) |m| c.zcosmic_workspace_manager_v2_destroy(m);
        if (d.spaces_mgr) |m| {
            c.ext_workspace_manager_v1_stop(m);
            c.ext_workspace_manager_v1_destroy(m);
        }
        if (d.seat) |s| if (d.seat_v >= 5) c.wl_seat_release(s) else c.wl_seat_destroy(s);
        if (d.registry) |r| c.wl_registry_destroy(r);
        d.windows.deinit(d.gpa);
        d.spaces.deinit(d.gpa);
        d.groups.deinit(d.gpa);
        d.outputs.deinit(d.gpa);
        for (&d.arenas) |*arena| arena.deinit();
        d.head.available = false;
        d.head.snapshot = .{};
        d.* = undefined;
    }

    // --- model ------------------------------------------------------------

    fn outputOf(d: *Cosmic, proxy: ?*c.struct_wl_output) ?*Output {
        for (d.outputs.items) |o| if (o.proxy == proxy) return o;
        return null;
    }

    fn groupOf(d: *Cosmic, proxy: ?*c.struct_ext_workspace_group_handle_v1) ?*Group {
        for (d.groups.items) |g| if (g.proxy == proxy) return g;
        return null;
    }

    fn spaceOf(d: *Cosmic, proxy: ?*c.struct_ext_workspace_handle_v1) ?*Space {
        for (d.spaces.items) |s| if (s.proxy == proxy) return s;
        return null;
    }

    /// The window with the identifier of the snapshot ("c" and a hex number).
    pub fn find(d: *Cosmic, address: []const u8) ?*Window {
        if (address.len < 2 or address[0] != 'c') return null;
        const id = std.fmt.parseInt(u32, address[1..], 16) catch return null;
        for (d.windows.items) |w| if (w.id == id) return w;
        return null;
    }

    /// Driver contract: the handle of a window for the window thumbnails.
    pub fn toplevelHandle(d: *Cosmic, address: []const u8) ?*api.ToplevelHandle {
        return if (d.find(address)) |w| w.ext else null;
    }

    /// The workspace with the number of the snapshot, as a number or as text.
    pub fn spaceById(d: *Cosmic, id: i64) ?*Space {
        if (id <= 0) return null;
        for (d.spaces.items) |s| if (s.id == id) return s;
        return null;
    }

    fn remove(comptime T: type, list: *std.ArrayList(*T), item: *T) void {
        for (list.items, 0..) |x, i| if (x == item) {
            _ = list.orderedRemove(i);
            return;
        };
    }

    fn dropWindow(d: *Cosmic, w: *Window) void {
        if (w.cosmic) |h| c.zcosmic_toplevel_handle_v1_destroy(h);
        c.ext_foreign_toplevel_handle_v1_destroy(w.ext);
        d.forgetWindow(w);
    }

    /// Remove the record of a window. The proxies are gone already.
    pub fn forgetWindow(d: *Cosmic, w: *Window) void {
        if (d.active == w) d.active = null;
        remove(Window, &d.windows, w);
        d.gpa.destroy(w);
        d.dirty = true;
    }

    fn dropSpace(d: *Cosmic, s: *Space) void {
        if (s.cosmic) |cw| {
            c.zcosmic_workspace_handle_v2_destroy(cw);
            s.cosmic = null;
        }
        c.ext_workspace_handle_v1_destroy(s.proxy);
        for (d.windows.items) |w| if (w.space == s) {
            w.space = null;
        };
        remove(Space, &d.spaces, s);
        d.gpa.destroy(s);
        d.dirty = true;
    }

    fn dropGroup(d: *Cosmic, g: *Group) void {
        c.ext_workspace_group_handle_v1_destroy(g.proxy);
        for (d.spaces.items) |s| if (s.group == g) {
            s.group = null;
        };
        remove(Group, &d.groups, g);
        d.gpa.destroy(g);
        d.dirty = true;
    }

    fn dropOutput(d: *Cosmic, o: *Output) void {
        if (o.version >= 3) c.wl_output_release(o.proxy) else c.wl_output_destroy(o.proxy);
        for (d.groups.items) |g| if (g.out == o) {
            g.out = null;
        };
        for (d.windows.items) |w| if (w.out == o) {
            w.out = null;
        };
        if (d.focus_out == o) d.focus_out = null;
        remove(Output, &d.outputs, o);
        d.gpa.destroy(o);
        d.dirty = true;
    }

    /// Ask for the cosmic handle of a window (state, geometry, workspace).
    fn attach(d: *Cosmic, w: *Window) void {
        const info = d.info orelse return;
        if (w.cosmic != null) return;
        w.cosmic = c.zcosmic_toplevel_info_v1_get_cosmic_toplevel(info, w.ext);
        _ = c.zcosmic_toplevel_handle_v1_add_listener(w.cosmic, &cosmic_handle_listener, w);
    }

    /// Ask for the cosmic v2 handle of a workspace (capabilities, tiling state).
    fn attachCosmicWorkspace(d: *Cosmic, s: *Space) void {
        if (s.cosmic != null) return;
        const mgr = d.cosmic_ws_mgr orelse return;
        const cw = c.zcosmic_workspace_manager_v2_get_cosmic_workspace(mgr, s.proxy);
        s.cosmic = cw orelse return;
        _ = c.zcosmic_workspace_handle_v2_add_listener(s.cosmic, &cosmic_ws_listener, s);
    }

    /// The end of a group of events. The shell calls "refresh" after the batch.
    fn settle(d: *Cosmic) void {
        if (d.dirty or d.dirty_titles) d.head.stale = true;
    }

    // --- snapshot ---------------------------------------------------------

    /// Write the rows again when the model changed. No request, no wait.
    pub fn refresh(d: *Cosmic) void {
        const head = d.head;
        head.stale = false;
        if (!d.dirty and !d.dirty_titles) return;
        const next = d.current ^ 1;
        var snap = d.rows(d.arenas[next].allocator()) catch {
            _ = d.arenas[next].reset(.retain_capacity);
            return;
        };
        snap.serial = head.snapshot.serial + 1;
        head.snapshot = snap;
        d.current = next;
        _ = d.arenas[next ^ 1].reset(.{ .retain_with_limit = 32 << 10 });
        if (d.dirty) head.changed = true else head.title_changed = true;
        d.dirty = false;
        d.dirty_titles = false;
    }

    /// The rows of the model. All text is a copy in "a": a record can go away
    /// before the next "refresh".
    pub fn rows(d: *Cosmic, a: std.mem.Allocator) !api.Snapshot {
        var focus = if (d.focus_out) |fo| (if (!fo.isAudio()) fo else null) else null;
        var mon_n: usize = 0;
        for (d.outputs.items) |o| if (!o.isAudio()) {
            if (focus == null) focus = o;
            mon_n += 1;
        };
        const mons = try a.alloc(api.MonitorRow, mon_n);
        var mi: usize = 0;
        for (d.outputs.items) |o| {
            if (o.isAudio()) {
                o.row = std.math.maxInt(usize);
                continue;
            }
            o.row = mi;
            mons[mi] = .{
                .id = @intCast(mi),
                .name = try a.dupe(u8, o.name.slice()),
                .description = try a.dupe(u8, o.description.slice()),
                .focused = o == focus,
                .x = o.x,
                .y = o.y,
                .width = o.width,
                .height = o.height,
                .refreshRate = @as(f64, @floatFromInt(o.refresh)) / 1000.0,
                .scale = @floatFromInt(o.scale),
                .transform = o.transform,
            };
            mi += 1;
        }
        for (d.groups.items, 0..) |g, i| g.order = @intCast(i);
        std.mem.sort(*Space, d.spaces.items, {}, Space.before);
        var shown: usize = 0;
        for (d.spaces.items) |s| {
            s.id = 0;
            if (s.group == null or s.state & ws_hidden != 0) continue;
            if (d.outputOfSpace(s)) |o| if (o.isAudio()) continue;
            shown += 1;
            s.id = @intCast(shown);
        }
        const spaces = try a.alloc(api.Workspace, shown);
        for (d.spaces.items) |s| if (s.id > 0) {
            s.row = @intCast(s.id - 1);
            const out = d.outputOfSpace(s);
            var count: i64 = 0;
            for (d.windows.items) |w| {
                if (w.space == s and w.state & minimized == 0) count += 1;
            }
            const ok_out = if (out) |o| o.row < mons.len else false;
            spaces[s.row] = .{
                .id = s.id,
                .name = try a.dupe(u8, s.name.slice()),
                .monitor = if (ok_out) mons[out.?.row].name else "",
                .windows = count,
            };
            if (ok_out and s.state & ws_active != 0)
                mons[out.?.row].activeWorkspace = .{ .id = s.id, .name = spaces[s.row].name };
        };
        const clients = try a.alloc(api.Client, d.windows.items.len);
        var active: []const u8 = "";
        for (d.windows.items, clients) |w, *cl| {
            const hidden = w.state & minimized != 0;
            const out = w.out orelse if (w.space) |s| d.outputOfSpace(s) else null;
            const origin: [2]i32 = if (out) |o| .{ o.x, o.y } else .{ 0, 0 };
            const class = try a.dupe(u8, w.class.slice());
            const full = w.state & fullscreen != 0;
            cl.* = .{
                .address = try std.fmt.allocPrint(a, "c{x}", .{w.id}),
                .class = class,
                .initialClass = class,
                .title = try a.dupe(u8, w.title.slice()),
                .fullscreen = if (full) 2 else @intFromBool(w.state & maximized != 0),
                .monitor = if (out) |o| (if (o.row < mons.len) @intCast(o.row) else 0) else 0,
                .focusHistoryID = d.focus_seq - w.stamp,
                .at = .{ origin[0] + w.geo[0], origin[1] + w.geo[1] },
                .size = .{ w.geo[2], w.geo[3] },
            };
            if (hidden) {
                cl.workspace = .{ .id = -99, .name = api.minimized_ws };
            } else if (w.space) |s| if (s.id > 0) {
                cl.workspace = .{ .id = s.id, .name = spaces[s.row].name };
            };
            // The last activated window stays the active one while its
            // workspace is visible (a popup of the shell can have the focus).
            const visible = if (w.space) |s| s.state & ws_active != 0 else false;
            const current = !hidden and (visible or w.state & activated != 0);
            if (w == d.active and current) active = cl.address;
        }
        return .{ .workspaces = spaces, .monitors = mons, .clients = clients, .active = active };
    }

    /// The output of a workspace: the output of its group, else the first one.
    fn outputOfSpace(d: *Cosmic, s: *Space) ?*Output {
        if (s.group) |g| if (g.out) |o| return o;
        return if (d.outputs.items.len > 0) d.outputs.items[0] else null;
    }

    // --- verbs ------------------------------------------------------------

    fn can(d: *const Cosmic, cap: Cap) bool {
        return d.manager != null and d.caps & (@as(u16, 1) << @backingInt(cap)) != 0;
    }

    // A verb only queues its requests. The loop of the shell flushes the
    // display before each wait (core/wire.zig).

    /// ext_workspace_handle_v1.activate and ext_workspace_manager_v1.commit.
    pub fn focusWorkspace(d: *Cosmic, id: i64) void {
        const s = d.spaceById(id) orelse return;
        const mgr = d.spaces_mgr orelse return;
        c.ext_workspace_handle_v1_activate(s.proxy);
        c.ext_workspace_manager_v1_commit(mgr);
    }

    /// zcosmic_toplevel_manager_v1.activate.
    pub fn focusWindow(d: *Cosmic, address: []const u8) void {
        const w = d.find(address) orelse return;
        const seat = d.seat orelse return;
        const handle = w.handle() orelse return;
        if (d.can(.activate)) c.zcosmic_toplevel_manager_v1_activate(d.manager, handle, seat);
    }

    /// zcosmic_toplevel_manager_v1.close.
    pub fn closeWindow(d: *Cosmic, address: []const u8) void {
        const w = d.find(address) orelse return;
        if (d.can(.close)) c.zcosmic_toplevel_manager_v1_close(d.manager, w.handle() orelse return);
    }

    /// zcosmic_toplevel_manager_v1.move_to_ext_workspace. "workspace" is the
    /// workspace number as text.
    pub fn moveWindow(d: *Cosmic, address: []const u8, workspace: []const u8) void {
        const w = d.find(address) orelse return;
        d.moveTo(w, std.fmt.parseInt(i64, workspace, 10) catch return);
    }

    fn moveTo(d: *Cosmic, w: *Window, id: i64) void {
        const s = d.spaceById(id) orelse return;
        const out = d.outputOfSpace(s) orelse return;
        if (w.space == s or d.manager_v < 4) return;
        if (!d.can(.move_to_workspace) and !d.can(.move_to_ext_workspace)) return;
        const handle = w.handle() orelse return;
        c.zcosmic_toplevel_manager_v1_move_to_ext_workspace(d.manager, handle, s.proxy, out.proxy);
    }

    /// set_minimized, or unset_minimized and activate. Off: the window goes
    /// to the workspace "ws" first (0: it stays on its workspace).
    pub fn setMinimized(d: *Cosmic, address: []const u8, on: bool, ws: i64) void {
        const w = d.find(address) orelse return;
        const handle = w.handle() orelse return;
        if (!d.can(.minimize)) return;
        if (on) return c.zcosmic_toplevel_manager_v1_set_minimized(d.manager, handle);
        d.moveTo(w, ws);
        c.zcosmic_toplevel_manager_v1_unset_minimized(d.manager, handle);
        const seat = d.seat orelse return;
        if (d.can(.activate)) c.zcosmic_toplevel_manager_v1_activate(d.manager, handle, seat);
    }

    /// The last step of the minimize effect of the shell. cosmic-comp has its
    /// own animation: "animations" has no use here.
    pub fn moveInstant(d: *Cosmic, address: []const u8, on: bool, ws: i64, _: ?bool) void {
        d.setMinimized(address, on, ws);
    }

    /// Minimize the windows of the "show desktop" button, or show them again.
    pub fn showDesktop(d: *Cosmic, _: i64, on: bool, windows: []const []const u8) void {
        if (!d.can(.minimize)) return;
        for (windows) |address| {
            const handle = (d.find(address) orelse continue).handle() orelse continue;
            if (on) {
                c.zcosmic_toplevel_manager_v1_set_minimized(d.manager, handle);
            } else c.zcosmic_toplevel_manager_v1_unset_minimized(d.manager, handle);
        }
    }

    /// set_maximized or unset_maximized.
    pub fn toggleMaximize(d: *Cosmic, address: []const u8) void {
        const w = d.find(address) orelse return;
        const handle = w.handle() orelse return;
        if (!d.can(.maximize)) return;
        if (w.state & maximized != 0) {
            c.zcosmic_toplevel_manager_v1_unset_maximized(d.manager, handle);
        } else c.zcosmic_toplevel_manager_v1_set_maximized(d.manager, handle);
    }

    /// set_fullscreen (on the output of the window) or unset_fullscreen. The
    /// SDK has no verb for this request: the shell does not call it.
    /// cosmic-comp 1.12.0 does the request but does not send the fullscreen
    /// capability. A compositor ignores a request that it does not support.
    pub fn toggleFullscreen(d: *Cosmic, address: []const u8) void {
        const w = d.find(address) orelse return;
        const handle = w.handle() orelse return;
        if (d.manager == null) return;
        if (w.state & fullscreen != 0) {
            c.zcosmic_toplevel_manager_v1_unset_fullscreen(d.manager, handle);
        } else c.zcosmic_toplevel_manager_v1_set_fullscreen(d.manager, handle, null);
    }

    /// End the session: the method Exit of com.system76.CosmicSession on the
    /// session bus of the shell. In Calico (COSMIC), cosmic-comp runs
    /// calico-shell-session as its kiosk child without cosmic-session, so an
    /// error reply (or no bus) stops this shell cleanly to end the session.
    pub fn exit(_: *Cosmic) void {
        const bus = api.host.bus orelse return stopKioskSession();
        if (!bus.connected()) return stopKioskSession();
        bus.call(.{
            .destination = "com.system76.CosmicSession",
            .path = "/com/system76/CosmicSession",
            .interface = "com.system76.CosmicSession",
            .member = "Exit",
        }, bus, onExitReply) catch stopKioskSession();
    }

    /// Write the appearance values of [hyprland] to the cosmic-config files
    /// of cosmic-comp (appearance.zig). The shell calls it after a change of
    /// shell.toml. A key is written only when its text changes.
    pub fn applyConfig(_: *Cosmic, cfg: config.Config, _: bool) void {
        _ = appearance.pushEnv(null, cfg.hyprland);
    }

    /// Per-workspace tiling state via zcosmic_workspace_handle_v2 and cosmic-config.
    pub fn setWorkspaceLayout(
        d: *Cosmic,
        ws_id: i64,
        mode: config.LayoutMode,
        _: config.Config.Hyprland,
    ) void {
        _ = appearance.pushTilingEnv(null, mode != .float, true);
        const s = d.spaceById(ws_id) orelse return;
        const cw = s.cosmic orelse return;
        const mgr = d.spaces_mgr orelse return;
        const st: u32 = if (mode == .float) ws_float else ws_tile;
        c.zcosmic_workspace_handle_v2_set_tiling_state(cw, st);
        c.ext_workspace_manager_v1_commit(mgr);
    }

    /// Global tiling mode via cosmic-config and all zcosmic_workspace_handle_v2 handles.
    pub fn setLayoutMode(
        d: *Cosmic,
        mode: config.LayoutMode,
        _: config.Config.Hyprland,
    ) void {
        _ = appearance.pushTilingEnv(null, mode != .float, false);
        const st: u32 = if (mode == .float) ws_float else ws_tile;
        var any = false;
        for (d.spaces.items) |s| if (s.cosmic) |cw| {
            c.zcosmic_workspace_handle_v2_set_tiling_state(cw, st);
            any = true;
        };
        if (any) if (d.spaces_mgr) |mgr| c.ext_workspace_manager_v1_commit(mgr);
    }

    /// The XKB layout list (for example "us,de") from the configuration file
    /// of cosmic-comp. Empty when the file has no layout.
    pub fn keyboardLayouts(_: *const Cosmic, out: *config.FixedText(64)) void {
        out.set("");
        var path_buf: [512]u8 = undefined;
        const rel = "cosmic/com.system76.CosmicComp/v1/xkb_config";
        const base = api.proc.env("XDG_CONFIG_HOME", "");
        const home = api.proc.env("HOME", "");
        const path = (if (base.len > 0)
            std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}", .{ base, rel }, 0)
        else
            std.fmt.bufPrintSentinel(&path_buf, "{s}/.config/{s}", .{ home, rel }, 0)) catch return;
        var buf: [1024]u8 = undefined;
        out.set(layoutOf(api.files.readStack(path, &buf) orelse return));
    }
};

/// In Calico (COSMIC) without cosmic-session, stopping the shell ends the
/// kiosk child so cosmic-comp exits cleanly.
fn stopKioskSession() void {
    if (std.mem.eql(u8, api.proc.env("DESKTOP_SESSION", ""), "calico-cosmic")) {
        _ = std.os.linux.kill(std.os.linux.getpid(), std.os.linux.SIG.TERM);
    }
}

fn onExitReply(_: *anyopaque, _: *api.dbus.Bus, m: *const api.dbus.Message) void {
    if (m.kind == .err) stopKioskSession();
}

/// The value of "layout" in the xkb_config file of cosmic-comp (RON text).
pub fn layoutOf(raw: []const u8) []const u8 {
    const key = "layout:";
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, raw, at, key)) |i| : (at = i + key.len) {
        if (i > 0 and (std.ascii.isAlphanumeric(raw[i - 1]) or raw[i - 1] == '_')) continue;
        const open = std.mem.indexOfScalarPos(u8, raw, i + key.len, '"') orelse return "";
        const close = std.mem.indexOfScalarPos(u8, raw, open + 1, '"') orelse return "";
        return raw[open + 1 .. close];
    }
    return "";
}

// The parameter types of the event handlers.
const Data = ?*anyopaque;
const Text = [*c]const u8;
const Array = [*c]c.struct_wl_array;
const Registry = ?*c.struct_wl_registry;
const OutputProxy = ?*c.struct_wl_output;
const SpacesProxy = ?*c.struct_ext_workspace_manager_v1;
const GroupProxy = ?*c.struct_ext_workspace_group_handle_v1;
const SpaceProxy = ?*c.struct_ext_workspace_handle_v1;
const CosmicSpaceProxy = ?*c.struct_zcosmic_workspace_handle_v2;
const ListProxy = ?*c.struct_ext_foreign_toplevel_list_v1;
const ExtProxy = ?*c.struct_ext_foreign_toplevel_handle_v1;
const InfoProxy = ?*c.struct_zcosmic_toplevel_info_v1;
const CosmicProxy = ?*c.struct_zcosmic_toplevel_handle_v1;
const ManagerProxy = ?*c.struct_zcosmic_toplevel_manager_v1;

// --- wl_registry ------------------------------------------------------------

fn onGlobal(data: Data, reg: Registry, name: u32, iface: Text, version: u32) callconv(.c) void {
    const d = as(Cosmic, data);
    const id = std.mem.span(iface);
    const eql = std.mem.eql;
    const bind = c.wl_registry_bind;
    if (eql(u8, id, "zcosmic_toplevel_info_v1")) {
        // Version 1 has no get_cosmic_toplevel request.
        if (d.info != null or version < 2) return;
        const v = @min(version, info_version);
        d.info = @ptrCast(bind(reg, name, &c.zcosmic_toplevel_info_v1_interface, v));
        _ = c.zcosmic_toplevel_info_v1_add_listener(d.info, &info_listener, d);
        d.head.available = true;
        d.head.stale = true;
        for (d.windows.items) |w| d.attach(w);
    } else if (eql(u8, id, "zcosmic_toplevel_manager_v1")) {
        if (d.manager != null) return;
        d.manager_v = @min(version, manager_version);
        const iface_m = &c.zcosmic_toplevel_manager_v1_interface;
        d.manager = @ptrCast(bind(reg, name, iface_m, d.manager_v));
        _ = c.zcosmic_toplevel_manager_v1_add_listener(d.manager, &manager_listener, d);
    } else if (eql(u8, id, "ext_foreign_toplevel_list_v1")) {
        if (d.list != null) return;
        d.list = @ptrCast(bind(reg, name, &c.ext_foreign_toplevel_list_v1_interface, 1));
        _ = c.ext_foreign_toplevel_list_v1_add_listener(d.list, &list_listener, d);
    } else if (eql(u8, id, "ext_workspace_manager_v1")) {
        if (d.spaces_mgr != null) return;
        d.spaces_mgr = @ptrCast(bind(reg, name, &c.ext_workspace_manager_v1_interface, 1));
        _ = c.ext_workspace_manager_v1_add_listener(d.spaces_mgr, &spaces_listener, d);
    } else if (eql(u8, id, "zcosmic_workspace_manager_v2")) {
        if (d.cosmic_ws_mgr != null or version < 2) return;
        const v = @min(version, 2);
        const iface_w = &c.zcosmic_workspace_manager_v2_interface;
        d.cosmic_ws_mgr = @ptrCast(bind(reg, name, iface_w, v));
        for (d.spaces.items) |s| d.attachCosmicWorkspace(s);
    } else if (eql(u8, id, "wl_seat")) {
        if (d.seat != null) return;
        d.seat_v = @min(version, 5);
        d.seat = @ptrCast(bind(reg, name, &c.wl_seat_interface, d.seat_v));
    } else if (eql(u8, id, "wl_output")) {
        const v = @min(version, 4);
        const bound = bind(reg, name, &c.wl_output_interface, v) orelse return;
        const proxy: *c.struct_wl_output = @ptrCast(bound);
        const o = d.gpa.create(Output) catch return c.wl_output_destroy(proxy);
        o.* = .{ .d = d, .proxy = proxy, .global = name, .version = v };
        d.outputs.append(d.gpa, o) catch {
            d.gpa.destroy(o);
            return c.wl_output_destroy(proxy);
        };
        _ = c.wl_output_add_listener(proxy, &output_listener, o);
        d.dirty = true;
    }
}

fn onGlobalRemove(data: Data, _: Registry, name: u32) callconv(.c) void {
    const d = as(Cosmic, data);
    for (d.outputs.items) |o| if (o.global == name) {
        d.dropOutput(o);
        d.settle();
        return;
    };
}

const registry_listener: c.struct_wl_registry_listener = .{
    .global = onGlobal,
    .global_remove = onGlobalRemove,
};

// --- wl_output --------------------------------------------------------------

fn outGeometry(
    data: Data,
    _: OutputProxy,
    x: i32,
    y: i32,
    _: i32,
    _: i32,
    _: i32,
    _: Text,
    _: Text,
    transform: i32,
) callconv(.c) void {
    const o = as(Output, data);
    o.x = x;
    o.y = y;
    o.transform = transform;
    o.d.dirty = true;
}

fn outMode(data: Data, _: OutputProxy, flags: u32, w: i32, h: i32, refresh: i32) callconv(.c) void {
    if (flags & c.WL_OUTPUT_MODE_CURRENT == 0) return;
    const o = as(Output, data);
    o.width = w;
    o.height = h;
    o.refresh = refresh;
    o.d.dirty = true;
}

fn outDone(data: Data, _: OutputProxy) callconv(.c) void {
    as(Output, data).d.settle();
}

fn outScale(data: Data, _: OutputProxy, factor: i32) callconv(.c) void {
    const o = as(Output, data);
    o.scale = factor;
    o.d.dirty = true;
}

fn outName(data: Data, _: OutputProxy, name: Text) callconv(.c) void {
    const o = as(Output, data);
    copy(&o.name, name);
    o.d.dirty = true;
}

fn outDescription(data: Data, _: OutputProxy, desc: Text) callconv(.c) void {
    const o = as(Output, data);
    copy(&o.description, desc);
    o.d.dirty = true;
}

const output_listener: c.struct_wl_output_listener = .{
    .geometry = outGeometry,
    .mode = outMode,
    .done = outDone,
    .scale = outScale,
    .name = outName,
    .description = outDescription,
};

// --- ext_workspace_manager_v1 -------------------------------------------------

fn onGroup(data: Data, _: SpacesProxy, handle: GroupProxy) callconv(.c) void {
    const d = as(Cosmic, data);
    const proxy = handle orelse return;
    const g = d.gpa.create(Group) catch return c.ext_workspace_group_handle_v1_destroy(proxy);
    g.* = .{ .d = d, .proxy = proxy };
    d.groups.append(d.gpa, g) catch {
        d.gpa.destroy(g);
        return c.ext_workspace_group_handle_v1_destroy(proxy);
    };
    _ = c.ext_workspace_group_handle_v1_add_listener(proxy, &group_listener, g);
    d.dirty = true;
}

fn onSpace(data: Data, _: SpacesProxy, handle: SpaceProxy) callconv(.c) void {
    const d = as(Cosmic, data);
    const proxy = handle orelse return;
    const s = d.gpa.create(Space) catch return c.ext_workspace_handle_v1_destroy(proxy);
    d.space_seq += 1;
    s.* = .{ .d = d, .proxy = proxy, .seq = d.space_seq };
    d.spaces.append(d.gpa, s) catch {
        d.gpa.destroy(s);
        return c.ext_workspace_handle_v1_destroy(proxy);
    };
    _ = c.ext_workspace_handle_v1_add_listener(proxy, &space_listener, s);
    d.attachCosmicWorkspace(s);
    d.dirty = true;
}

fn onSpacesDone(data: Data, _: SpacesProxy) callconv(.c) void {
    as(Cosmic, data).settle();
}

/// The compositor destroyed the manager object.
fn onSpacesFinished(data: Data, mgr: SpacesProxy) callconv(.c) void {
    c.ext_workspace_manager_v1_destroy(mgr);
    as(Cosmic, data).spaces_mgr = null;
}

const spaces_listener: c.struct_ext_workspace_manager_v1_listener = .{
    .workspace_group = onGroup,
    .workspace = onSpace,
    .done = onSpacesDone,
    .finished = onSpacesFinished,
};

// --- ext_workspace_group_handle_v1 ---------------------------------------------

fn groupCaps(_: Data, _: GroupProxy, _: u32) callconv(.c) void {}

/// The compositor sends this event one time for each wl_output object of the
/// client. The driver uses only its own wl_output objects.
fn groupOutputEnter(data: Data, _: GroupProxy, output: OutputProxy) callconv(.c) void {
    const g = as(Group, data);
    const o = g.d.outputOf(output) orelse return;
    if (g.out == null) g.out = o;
    g.d.dirty = true;
}

fn groupOutputLeave(data: Data, _: GroupProxy, output: OutputProxy) callconv(.c) void {
    const g = as(Group, data);
    const o = g.d.outputOf(output) orelse return;
    if (g.out == o) g.out = null;
    g.d.dirty = true;
}

fn groupSpaceEnter(data: Data, _: GroupProxy, space: SpaceProxy) callconv(.c) void {
    const g = as(Group, data);
    const s = g.d.spaceOf(space) orelse return;
    s.group = g;
    g.d.dirty = true;
}

fn groupSpaceLeave(data: Data, _: GroupProxy, space: SpaceProxy) callconv(.c) void {
    const g = as(Group, data);
    const s = g.d.spaceOf(space) orelse return;
    if (s.group == g) s.group = null;
    g.d.dirty = true;
}

fn groupRemoved(data: Data, _: GroupProxy) callconv(.c) void {
    const g = as(Group, data);
    g.d.dropGroup(g);
}

const group_listener: c.struct_ext_workspace_group_handle_v1_listener = .{
    .capabilities = groupCaps,
    .output_enter = groupOutputEnter,
    .output_leave = groupOutputLeave,
    .workspace_enter = groupSpaceEnter,
    .workspace_leave = groupSpaceLeave,
    .removed = groupRemoved,
};

// --- ext_workspace_handle_v1 ---------------------------------------------------

fn spaceId(_: Data, _: SpaceProxy, _: Text) callconv(.c) void {}

pub fn spaceName(data: Data, _: SpaceProxy, name: Text) callconv(.c) void {
    const s = as(Space, data);
    copy(&s.name, name);
    s.d.dirty = true;
}

fn spaceCoords(data: Data, _: SpaceProxy, array: Array) callconv(.c) void {
    const s = as(Space, data);
    s.coords = .{ 0, 0 };
    if (array == null or array.*.size < 4) return;
    const values: [*]const u32 = @ptrCast(@alignCast(array.*.data.?));
    const n = @min(array.*.size / 4, s.coords.len);
    @memcpy(s.coords[0..n], values[0..n]);
    s.d.dirty = true;
}

pub fn spaceState(data: Data, _: SpaceProxy, state: u32) callconv(.c) void {
    const s = as(Space, data);
    s.state = state;
    s.d.dirty = true;
}

fn spaceCaps(_: Data, _: SpaceProxy, _: u32) callconv(.c) void {}

fn spaceRemoved(data: Data, _: SpaceProxy) callconv(.c) void {
    const s = as(Space, data);
    s.d.dropSpace(s);
}

const space_listener: c.struct_ext_workspace_handle_v1_listener = .{
    .id = spaceId,
    .name = spaceName,
    .coordinates = spaceCoords,
    .state = spaceState,
    .capabilities = spaceCaps,
    .removed = spaceRemoved,
};

// --- zcosmic_workspace_handle_v2 -----------------------------------------------

fn cosmicWsCaps(data: Data, _: CosmicSpaceProxy, caps: u32) callconv(.c) void {
    as(Space, data).ws_caps = caps;
}

fn cosmicWsTiling(data: Data, _: CosmicSpaceProxy, state: u32) callconv(.c) void {
    const s = as(Space, data);
    s.tiling = state == ws_tile;
    s.d.dirty = true;
}

fn cosmicWsState(_: Data, _: CosmicSpaceProxy, _: u32) callconv(.c) void {}

const cosmic_ws_listener: c.struct_zcosmic_workspace_handle_v2_listener = .{
    .capabilities = cosmicWsCaps,
    .tiling_state = cosmicWsTiling,
    .state = cosmicWsState,
};

// --- ext_foreign_toplevel_list_v1 and its handle -------------------------------

fn onToplevel(data: Data, _: ListProxy, handle: ExtProxy) callconv(.c) void {
    const d = as(Cosmic, data);
    const proxy = handle orelse return;
    const w = d.gpa.create(Window) catch return c.ext_foreign_toplevel_handle_v1_destroy(proxy);
    w.* = .{ .d = d, .ext = proxy, .id = d.next_id };
    d.windows.append(d.gpa, w) catch {
        d.gpa.destroy(w);
        return c.ext_foreign_toplevel_handle_v1_destroy(proxy);
    };
    d.next_id +%= 1;
    _ = c.ext_foreign_toplevel_handle_v1_add_listener(proxy, &ext_handle_listener, w);
    d.attach(w);
    d.dirty = true;
}

fn onListFinished(_: Data, _: ListProxy) callconv(.c) void {}

const list_listener: c.struct_ext_foreign_toplevel_list_v1_listener = .{
    .toplevel = onToplevel,
    .finished = onListFinished,
};

fn extClosed(data: Data, _: ExtProxy) callconv(.c) void {
    const w = as(Window, data);
    const d = w.d;
    d.dropWindow(w);
    d.settle();
}

fn extDone(data: Data, _: ExtProxy) callconv(.c) void {
    as(Window, data).d.settle();
}

pub fn extTitle(data: Data, _: ExtProxy, title: Text) callconv(.c) void {
    const w = as(Window, data);
    copy(&w.title, title);
    w.d.dirty_titles = true;
}

pub fn extAppId(data: Data, _: ExtProxy, app_id: Text) callconv(.c) void {
    const w = as(Window, data);
    copy(&w.class, app_id);
    w.d.dirty = true;
}

fn extIdentifier(_: Data, _: ExtProxy, _: Text) callconv(.c) void {}

const ext_handle_listener: c.struct_ext_foreign_toplevel_handle_v1_listener = .{
    .closed = extClosed,
    .done = extDone,
    .title = extTitle,
    .app_id = extAppId,
    .identifier = extIdentifier,
};

// --- zcosmic_toplevel_info_v1 and its handle -----------------------------------

/// Version 1 only. The driver binds version 2 or 3: the event does not come.
fn infoToplevel(_: Data, _: InfoProxy, handle: CosmicProxy) callconv(.c) void {
    if (handle) |h| c.zcosmic_toplevel_handle_v1_destroy(h);
}

fn infoFinished(_: Data, _: InfoProxy) callconv(.c) void {}

fn infoDone(data: Data, _: InfoProxy) callconv(.c) void {
    as(Cosmic, data).settle();
}

const info_listener: c.struct_zcosmic_toplevel_info_v1_listener = .{
    .toplevel = infoToplevel,
    .finished = infoFinished,
    .done = infoDone,
};

fn cosmicIgnore(_: Data, _: CosmicProxy) callconv(.c) void {}
fn cosmicText(_: Data, _: CosmicProxy, _: Text) callconv(.c) void {}
const OldSpaceProxy = ?*c.struct_zcosmic_workspace_handle_v1;
fn cosmicOldSpace(_: Data, _: CosmicProxy, _: OldSpaceProxy) callconv(.c) void {}

fn cosmicOutputEnter(data: Data, _: CosmicProxy, output: OutputProxy) callconv(.c) void {
    const w = as(Window, data);
    w.out = w.d.outputOf(output) orelse return;
    w.d.dirty = true;
}

fn cosmicOutputLeave(data: Data, _: CosmicProxy, output: OutputProxy) callconv(.c) void {
    const w = as(Window, data);
    const o = w.d.outputOf(output) orelse return;
    if (w.out == o) w.out = null;
    w.d.dirty = true;
}

pub fn cosmicState(data: Data, _: CosmicProxy, array: Array) callconv(.c) void {
    const w = as(Window, data);
    w.live = true;
    const d = w.d;
    var bits: u8 = 0;
    if (array != null and array.*.size >= 4) {
        const values: [*]const u32 = @ptrCast(@alignCast(array.*.data.?));
        for (values[0 .. array.*.size / 4]) |v| {
            if (v < 8) bits |= @as(u8, 1) << @intCast(v);
        }
    }
    const was_active = w.state & activated != 0;
    w.state = bits;
    d.dirty = true;
    if (bits & activated == 0 or was_active) return;
    d.focus_seq += 1;
    w.stamp = d.focus_seq;
    if (w.out) |o| d.focus_out = o;
    if (d.active == w) return;
    d.active = w;
    d.head.focus_class.set(w.class.slice());
    d.head.focus_changed = true;
}

pub fn cosmicGeometry(
    data: Data,
    _: CosmicProxy,
    output: OutputProxy,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
) callconv(.c) void {
    const w = as(Window, data);
    w.out = w.d.outputOf(output) orelse return;
    w.geo = .{ x, y, width, height };
    w.d.dirty = true;
}

pub fn cosmicSpaceEnter(data: Data, _: CosmicProxy, space: SpaceProxy) callconv(.c) void {
    const w = as(Window, data);
    w.space = w.d.spaceOf(space) orelse return;
    w.d.dirty = true;
}

fn cosmicSpaceLeave(data: Data, _: CosmicProxy, space: SpaceProxy) callconv(.c) void {
    const w = as(Window, data);
    const s = w.d.spaceOf(space) orelse return;
    if (w.space == s) w.space = null;
    w.d.dirty = true;
}

const cosmic_handle_listener: c.struct_zcosmic_toplevel_handle_v1_listener = .{
    .closed = cosmicIgnore,
    .done = cosmicIgnore,
    .title = cosmicText,
    .app_id = cosmicText,
    .output_enter = cosmicOutputEnter,
    .output_leave = cosmicOutputLeave,
    .workspace_enter = cosmicOldSpace,
    .workspace_leave = cosmicOldSpace,
    .state = cosmicState,
    .geometry = cosmicGeometry,
    .ext_workspace_enter = cosmicSpaceEnter,
    .ext_workspace_leave = cosmicSpaceLeave,
};

// --- zcosmic_toplevel_manager_v1 -----------------------------------------------

fn managerCaps(data: Data, _: ManagerProxy, array: Array) callconv(.c) void {
    const d = as(Cosmic, data);
    d.caps = 0;
    if (array == null or array.*.size < 4) return;
    const values: [*]const u32 = @ptrCast(@alignCast(array.*.data.?));
    for (values[0 .. array.*.size / 4]) |v| {
        if (v < 16) d.caps |= @as(u16, 1) << @intCast(v);
    }
}

const manager_listener: c.struct_zcosmic_toplevel_manager_v1_listener = .{
    .capabilities = managerCaps,
};
