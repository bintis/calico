// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The ext_foreign_toplevel_handle_v1 of each umbriel window, for the window
//! thumbnails of the shell (services/capture.zig). The window id of the
//! umbriel IPC is the "identifier" of the handle. The list uses the Wayland
//! display of the shell: no new descriptor, thread or timer. Memory grows
//! only when a window opens and the array is full.
const std = @import("std");
const api = @import("shell").sdk;
const c = api.cimport;

const Entry = struct {
    handle: *api.ToplevelHandle,
    /// wlroots makes identifiers of 32 characters.
    id: [64]u8 = undefined,
    id_len: u8 = 0,
};

pub const Toplevels = struct {
    gpa: std.mem.Allocator = std.heap.page_allocator,
    registry: ?*c.struct_wl_registry = null,
    list: ?*c.struct_ext_foreign_toplevel_list_v1 = null,
    entries: std.ArrayList(Entry) = .empty,

    /// Bind ext_foreign_toplevel_list_v1 in the usual dispatch of the shell.
    pub fn start(t: *Toplevels, gpa: std.mem.Allocator) void {
        t.* = .{ .gpa = gpa };
        const display = api.host.display orelse return;
        t.registry = c.wl_display_get_registry(display);
        _ = c.wl_registry_add_listener(t.registry, &registry_listener, t);
    }

    pub fn deinit(t: *Toplevels) void {
        for (t.entries.items) |e| c.ext_foreign_toplevel_handle_v1_destroy(e.handle);
        t.entries.deinit(t.gpa);
        if (t.list) |l| {
            c.ext_foreign_toplevel_list_v1_stop(l);
            c.ext_foreign_toplevel_list_v1_destroy(l);
        }
        if (t.registry) |r| c.wl_registry_destroy(r);
        t.* = .{};
    }

    /// The handle with the identifier `id` (an umbriel window id).
    pub fn find(t: *const Toplevels, id: []const u8) ?*api.ToplevelHandle {
        for (t.entries.items) |*e| {
            if (std.mem.eql(u8, e.id[0..e.id_len], id)) return e.handle;
        }
        return null;
    }

    fn entryOf(t: *Toplevels, handle: ?*api.ToplevelHandle) ?usize {
        for (t.entries.items, 0..) |e, i| if (e.handle == handle) return i;
        return null;
    }
};

fn as(data: ?*anyopaque) *Toplevels {
    return @ptrCast(@alignCast(data.?));
}

const Registry = ?*c.struct_wl_registry;

fn onGlobal(
    data: ?*anyopaque,
    r: Registry,
    name: u32,
    iface: [*c]const u8,
    _: u32,
) callconv(.c) void {
    const t = as(data);
    if (t.list != null) return;
    if (!std.mem.eql(u8, std.mem.span(iface), "ext_foreign_toplevel_list_v1")) return;
    t.list = @ptrCast(c.wl_registry_bind(r, name, &c.ext_foreign_toplevel_list_v1_interface, 1));
    _ = c.ext_foreign_toplevel_list_v1_add_listener(t.list, &list_listener, t);
}

fn onGlobalRemove(_: ?*anyopaque, _: Registry, _: u32) callconv(.c) void {}

const registry_listener: c.struct_wl_registry_listener = .{
    .global = onGlobal,
    .global_remove = onGlobalRemove,
};

const List = ?*c.struct_ext_foreign_toplevel_list_v1;
const Handle = ?*api.ToplevelHandle;

fn onToplevel(data: ?*anyopaque, _: List, handle: Handle) callconv(.c) void {
    const t = as(data);
    const h = handle orelse return;
    t.entries.append(t.gpa, .{ .handle = h }) catch
        return c.ext_foreign_toplevel_handle_v1_destroy(h);
    _ = c.ext_foreign_toplevel_handle_v1_add_listener(h, &handle_listener, t);
}

fn onFinished(_: ?*anyopaque, _: List) callconv(.c) void {}

const list_listener: c.struct_ext_foreign_toplevel_list_v1_listener = .{
    .toplevel = onToplevel,
    .finished = onFinished,
};

fn onClosed(data: ?*anyopaque, handle: Handle) callconv(.c) void {
    const t = as(data);
    const i = t.entryOf(handle) orelse return;
    c.ext_foreign_toplevel_handle_v1_destroy(t.entries.swapRemove(i).handle);
}

fn onIdentifier(data: ?*anyopaque, handle: Handle, text: [*c]const u8) callconv(.c) void {
    const t = as(data);
    const e = &t.entries.items[t.entryOf(handle) orelse return];
    const s = std.mem.span(text);
    e.id_len = @intCast(@min(s.len, e.id.len));
    @memcpy(e.id[0..e.id_len], s[0..e.id_len]);
}

fn onText(_: ?*anyopaque, _: Handle, _: [*c]const u8) callconv(.c) void {}

fn onDone(_: ?*anyopaque, _: Handle) callconv(.c) void {}

const handle_listener: c.struct_ext_foreign_toplevel_handle_v1_listener = .{
    .closed = onClosed,
    .done = onDone,
    .title = onText,
    .app_id = onText,
    .identifier = onIdentifier,
};
