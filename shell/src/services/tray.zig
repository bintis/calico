// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The system tray (design 2.x tray, protocol table: StatusNotifierItem).
//! The shell owns org.kde.StatusNotifierWatcher when the name is free and
//! is also the host (org.kde.StatusNotifierHost-<pid>). When another
//! watcher owns the name, the shell is only a host: it registers with that
//! watcher and follows its signals.
//! Items: the properties of org.kde.StatusNotifierItem (GetAll), read again
//! on the New* signals and 0.5 s, 2 s and 5 s after the item appears. One
//! item registered under two names (same connection, same path) shows once.
//! When a connection closes (NameOwnerChanged), its items go away.
const std = @import("std");
const dbus = @import("../core/dbus.zig");
const files = @import("../core/files.zig");
const images = @import("../core/images.zig");
const loop_mod = @import("../core/loop.zig");
const timer_mod = @import("../core/timer.zig");
const proc = @import("../core/proc.zig");

const c = @import("c");

pub const watcher_name = "org.kde.StatusNotifierWatcher";
const watcher_path = "/StatusNotifierWatcher";
const watcher_iface = "org.kde.StatusNotifierWatcher";
pub const item_iface = "org.kde.StatusNotifierItem";
const default_path = "/StatusNotifierItem";

/// Largest side of a stored IconPixmap (pixels).
const pixmap_px: u32 = 64;
/// Re-read times after an item appears (ms).
const rereads = [_]u64{ 500, 2000, 5000 };
pub const max_items = 32;

/// The most override folders in the search list.
pub const max_override_dirs = 8;
/// The most SVG files that the override cache keeps (all folders together).
pub const max_override_files = 512;
/// The subfolder of a data folder that holds the override icons.
const override_sub = "calico-shell/tray-icons";

/// The environment values that set the default override folders.
pub const OverrideEnv = struct {
    home: []const u8 = "",
    /// XDG_DATA_HOME. Empty: <home>/.local/share.
    data_home: []const u8 = "",
    /// The install prefix of the package (<exe>/../..). Empty: none.
    prefix: []const u8 = "",
    /// XDG_DATA_DIRS (folders with ':' between them).
    data_dirs: []const u8 = "",

    /// Read the environment of this process.
    fn current(prefix_buf: []u8) OverrideEnv {
        return .{
            .home = proc.env("HOME", ""),
            .data_home = proc.env("XDG_DATA_HOME", ""),
            .prefix = exePrefix(prefix_buf),
            .data_dirs = proc.env("XDG_DATA_DIRS", "/usr/local/share:/usr/share"),
        };
    }
};

/// The install prefix: the parent of the folder of the executable.
/// services/plugins.zig finds the bundled plugins in the same way.
fn exePrefix(buf: []u8) []const u8 {
    const linux = std.os.linux;
    const n = linux.readlink("/proc/self/exe", buf.ptr, buf.len);
    if (linux.errno(n) != .SUCCESS or n >= buf.len) return "";
    const bin = std.fs.path.dirname(buf[0..n]) orelse return "";
    return std.fs.path.dirname(bin) orelse "";
}

/// Replace a leading "~" with the home folder. Other paths do not change.
/// Returns null when there is no home folder or the result is too long.
pub fn expandTilde(buf: []u8, path: []const u8, home: []const u8) ?[]const u8 {
    if (path.len == 0 or path[0] != '~') return path;
    if (path.len > 1 and path[1] != '/') return path;
    if (home.len == 0) return null;
    return std.fmt.bufPrint(buf, "{s}{s}", .{ home, path[1..] }) catch null;
}

/// The user override folder: XDG_DATA_HOME (else ~/.local/share) plus the
/// subfolder. Returns null when no home folder is known or buf is too small.
pub fn userOverrideDir(buf: []u8, env: OverrideEnv) ?[]const u8 {
    if (env.data_home.len > 0) {
        return std.fmt.bufPrint(buf, "{s}/" ++ override_sub, .{env.data_home}) catch null;
    }
    if (env.home.len > 0) {
        return std.fmt.bufPrint(buf, "{s}/.local/share/" ++ override_sub, .{env.home}) catch null;
    }
    return null;
}

/// The folder that the override icons come from first, with "~" expanded.
/// This is the custom folder when it is set, else the user override folder.
pub fn effectiveOverrideDir(buf: []u8, custom: []const u8) ?[]const u8 {
    const env: OverrideEnv = .{
        .home = proc.env("HOME", ""),
        .data_home = proc.env("XDG_DATA_HOME", ""),
    };
    if (custom.len > 0) return expandTilde(buf, custom, env.home);
    return userOverrideDir(buf, env);
}

/// The override icons: a list of folders and the SVG names in each folder.
/// The tray reads each folder once when the configuration changes.
/// A lookup reads only this cache. It does not touch the file system.
pub const Overrides = struct {
    enabled: bool = true,
    dirs: [max_override_dirs]Path = @splat(.{}),
    n_dirs: usize = 0,
    /// The file names without ".svg", one after the other.
    names: [16 * 1024]u8 = undefined,
    names_len: usize = 0,
    files: [max_override_files]File = undefined,
    n_files: usize = 0,

    pub const Path = struct {
        bytes: [512]u8 = undefined,
        len: usize = 0,

        pub fn slice(p: *const Path) []const u8 {
            return p.bytes[0..p.len];
        }
    };

    /// One SVG file: its folder (index in dirs) and its name in names.
    const File = struct { dir: u8, start: u16, len: u16 };

    /// Set the folders and read them. enabled false clears the cache.
    pub fn configure(o: *Overrides, enabled: bool, custom: []const u8) void {
        o.n_dirs = 0;
        o.names_len = 0;
        o.n_files = 0;
        o.enabled = enabled;
        if (!enabled) return;
        var prefix_buf: [512]u8 = undefined;
        o.setDirs(custom, .current(&prefix_buf));
        for (0..o.n_dirs) |d| o.scan(d);
    }

    /// Make the search list. The order is: the custom folder, the user
    /// data folder, the folder of the package, each XDG_DATA_DIRS folder.
    /// The list keeps only the first copy of a folder.
    pub fn setDirs(o: *Overrides, custom: []const u8, env: OverrideEnv) void {
        var buf: [512]u8 = undefined;
        if (custom.len > 0) {
            if (expandTilde(&buf, custom, env.home)) |p| o.addDir("{s}", .{p});
        }
        var user_buf: [512]u8 = undefined;
        if (userOverrideDir(&user_buf, env)) |p| o.addDir("{s}", .{p});
        if (env.prefix.len > 0) o.addDir("{s}/share/" ++ override_sub, .{env.prefix});
        var it = std.mem.tokenizeScalar(u8, env.data_dirs, ':');
        while (it.next()) |d| o.addDir("{s}/" ++ override_sub, .{d});
    }

    fn addDir(o: *Overrides, comptime fmt: []const u8, args: anytype) void {
        if (o.n_dirs >= max_override_dirs) return;
        const p = &o.dirs[o.n_dirs];
        const s = std.fmt.bufPrint(&p.bytes, fmt, args) catch return;
        const path = std.mem.trimEnd(u8, s, "/");
        if (path.len == 0) return;
        for (o.dirs[0..o.n_dirs]) |*q| if (std.mem.eql(u8, q.slice(), path)) return;
        p.len = path.len;
        o.n_dirs += 1;
    }

    /// Read the SVG names of folder d into the cache.
    fn scan(o: *Overrides, d: usize) void {
        var bz: [520]u8 = undefined;
        const dir_z = std.fmt.bufPrintSentinel(&bz, "{s}", .{o.dirs[d].slice()}, 0) catch return;
        const dir = c.opendir(dir_z.ptr) orelse return;
        defer _ = c.closedir(dir);
        while (c.readdir(dir)) |ent| {
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
            if (name.len <= 4 or !std.mem.endsWith(u8, name, ".svg")) continue;
            o.addFile(d, name[0 .. name.len - 4]);
        }
    }

    fn addFile(o: *Overrides, d: usize, key: []const u8) void {
        if (o.n_files >= max_override_files) return;
        var w = std.Io.Writer.fixed(o.names[o.names_len..]);
        w.writeAll(key) catch return;
        o.files[o.n_files] = .{
            .dir = @intCast(d),
            .start = @intCast(o.names_len),
            .len = @intCast(key.len),
        };
        o.names_len += key.len;
        o.n_files += 1;
    }

    /// The path of the first override file for the keys. The key order
    /// has priority over the folder order. Returns null for no match.
    pub fn lookup(o: *const Overrides, buf: []u8, keys: []const []const u8) ?[]const u8 {
        if (!o.enabled) return null;
        for (keys) |key| {
            if (key.len == 0 or std.mem.indexOfScalar(u8, key, '/') != null) continue;
            for (o.files[0..o.n_files]) |f| {
                if (!std.mem.eql(u8, o.names[f.start..][0..f.len], key)) continue;
                const dir = o.dirs[f.dir].slice();
                return std.fmt.bufPrint(buf, "{s}/{s}.svg", .{ dir, key }) catch null;
            }
        }
        return null;
    }
};

pub const Status = enum { passive, active, attention };

pub const Item = struct {
    tray: *Tray,
    /// The bus name for calls (as registered), the object path, and the
    /// unique name of its connection ("" until known).
    service: []u8,
    path: []u8,
    owner: []u8 = &.{},
    /// Property strings and pixels, replaced on every read.
    arena: std.heap.ArenaAllocator,
    id: []const u8 = "",
    title: []const u8 = "",
    tooltip: []const u8 = "",
    status: Status = .active,
    icon_name: []const u8 = "",
    attention_name: []const u8 = "",
    theme_path: []const u8 = "",
    menu: []const u8 = "",
    item_is_menu: bool = false,
    pixmap: ?images.Image = null,
    attention_pixmap: ?images.Image = null,
    /// A file for the icon (IconThemePath, absolute IconName, override
    /// directories); "" when the theme or the pixmap is used.
    icon_file: []const u8 = "",
    /// Stable item identifier (per tray instance) and pixmap content hash.
    uid: u32 = 0,
    /// Changes when the pixmap pixels actually change (picture key revision).
    gen: u32 = 0,
    pixmap_hash: u64 = 0,
    /// Unix PID of the D-Bus connection owning this tray item (0 until resolved).
    pid: i64 = 0,
    comm: [32]u8 = @splat(0),
    comm_len: u8 = 0,
    window_id: i64 = 0,
    /// Properties were read at least once.
    known: bool = false,
    loading: bool = false,
    again: bool = false,
    born_ns: u64 = 0,
    reread: u8 = 0,

    /// The name for Icons.draw (file path or theme name), "" for none.
    pub fn iconName(it: *const Item) []const u8 {
        if (it.icon_file.len > 0) return it.icon_file;
        if (it.status == .attention and it.attention_name.len > 0) return it.attention_name;
        if (it.pixmap != null) return "";
        return it.icon_name;
    }

    pub fn picture(it: *const Item) ?images.Image {
        if (it.status == .attention and it.attention_pixmap != null) return it.attention_pixmap;
        return it.pixmap;
    }

    pub fn label(it: *const Item) []const u8 {
        if (it.title.len > 0) return it.title;
        if (it.tooltip.len > 0) return it.tooltip;
        return it.id;
    }

    pub fn commSlice(it: *const Item) []const u8 {
        return it.comm[0..it.comm_len];
    }

    fn destroy(it: *Item, gpa: std.mem.Allocator) void {
        gpa.free(it.service);
        gpa.free(it.path);
        gpa.free(it.owner);
        it.arena.deinit();
        gpa.destroy(it);
    }
};

pub const Tray = struct {
    gpa: std.mem.Allocator,
    bus: *dbus.Bus,
    items: std.ArrayList(*Item) = .empty,
    /// The shell owns org.kde.StatusNotifierWatcher.
    watcher: bool = false,
    host_name: [64]u8 = undefined,
    host_len: usize = 0,
    /// The override icons (config [bar] icon_override, icon_override_dir).
    overrides: Overrides = .{},
    changed: bool = false,
    timer: timer_mod.Timer = .{},
    next_uid: u32 = 0,
    gen: u32 = 0,
    started: bool = false,

    /// Start the watcher or the host. The tray must not move after start.
    pub fn start(t: *Tray, gpa: std.mem.Allocator, bus: *dbus.Bus, loop: *loop_mod.Loop) void {
        // The configuration can set the override folders before the start. Keep them.
    const kept = t.overrides;
    t.* = .{ .gpa = gpa, .bus = bus, .overrides = kept };
        t.timer.init(loop, t, onTimer) catch {};
        const host = std.fmt.bufPrint(&t.host_name, "org.kde.StatusNotifierHost-{d}", .{std.os.linux.getpid()}) catch "";
        t.host_len = host.len;
        bus.exportObject(.{
            .path = watcher_path,
            .context = t,
            .xml = watcher_xml,
            .method = onWatcherMethod,
            .get = watcherProperty,
            .props = &.{
                .{ .interface = watcher_iface, .name = "RegisteredStatusNotifierItems" },
                .{ .interface = watcher_iface, .name = "IsStatusNotifierHostRegistered" },
                .{ .interface = watcher_iface, .name = "ProtocolVersion" },
            },
        }) catch return;
        bus.addMatch("type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged'") catch {};
        bus.addMatch("type='signal',interface='org.kde.StatusNotifierItem'") catch {};
        bus.watch(.{ .sender = "org.freedesktop.DBus", .interface = "org.freedesktop.DBus", .member = "NameOwnerChanged" }, t, onOwnerChanged) catch {};
        bus.watch(.{ .interface = item_iface }, t, onItemSignal) catch {};
        bus.watch(.{ .interface = watcher_iface }, t, onWatcherSignal) catch {};
        bus.requestName(host, dbus.name_do_not_queue, t, onHostName) catch {};
        t.started = true;
        t.claim();
    }

    pub fn deinit(t: *Tray) void {
        for (t.items.items) |it| {
            t.bus.cancel(it);
            it.destroy(t.gpa);
        }
        t.items.deinit(t.gpa);
        if (t.started) t.timer.deinit(t.bus.loop);
    }

    /// Set the override icons. The tray reads the folders now and finds
    /// the icon file of each item again.
    pub fn setOverride(t: *Tray, enabled: bool, dir: []const u8) void {
        t.overrides.configure(enabled, dir);
        for (t.items.items) |it| resolveIcon(it);
    }

    fn hostName(t: *const Tray) []const u8 {
        return t.host_name[0..t.host_len];
    }

    fn claim(t: *Tray) void {
        t.bus.requestName(watcher_name, dbus.name_do_not_queue, t, onWatcherName) catch {};
    }

    pub fn find(t: *Tray, owner: []const u8, path: []const u8) ?*Item {
        for (t.items.items) |it| if (std.mem.eql(u8, it.owner, owner) and std.mem.eql(u8, it.path, path)) return it;
        return null;
    }

    /// Visible items (not passive, properties known) in order.
    pub fn visible(t: *Tray, out: []*Item) []*Item {
        var n: usize = 0;
        for (t.items.items) |it| {
            if (!it.known or it.status == .passive or n == out.len) continue;
            out[n] = it;
            n += 1;
        }
        return out[0..n];
    }

    /// Add an item by its registration text: a bus name, a bus name with
    /// a path ("name/path"), or a path (then sender is the bus name).
    pub fn add(t: *Tray, text: []const u8, sender: []const u8) void {
        var service: []const u8 = text;
        var path: []const u8 = default_path;
        if (text.len > 0 and text[0] == '/') {
            service = sender;
            path = text;
        } else if (std.mem.indexOfScalar(u8, text, '/')) |slash| {
            service = text[0..slash];
            path = text[slash..];
        }
        if (service.len == 0) return;
        for (t.items.items) |it| {
            if (std.mem.eql(u8, it.path, path) and (std.mem.eql(u8, it.service, service) or std.mem.eql(u8, it.owner, service))) return;
        }
        if (t.items.items.len >= max_items) return;
        const it = t.gpa.create(Item) catch return;
        t.next_uid +%= 1;
        if (t.next_uid == 0) t.next_uid = 1;
        it.* = .{
            .tray = t,
            .uid = t.next_uid,
            .service = t.gpa.dupe(u8, service) catch return t.gpa.destroy(it),
            .path = t.gpa.dupe(u8, path) catch return t.gpa.destroy(it),
            .arena = .init(t.gpa),
            .born_ns = loop_mod.nowNs(),
        };
        t.items.append(t.gpa, it) catch return it.destroy(t.gpa);
        if (service[0] == ':') {
            it.owner = t.gpa.dupe(u8, service) catch &.{};
            t.ready(it);
        } else {
            t.bus.daemon("GetNameOwner", "s", &.{.{ .string = service }}, it, onNameOwner) catch {};
        }
    }

    /// The owner of the item is known: drop a duplicate, announce, read.
    fn ready(t: *Tray, it: *Item) void {
        for (t.items.items) |other| {
            if (other == it or !std.mem.eql(u8, other.owner, it.owner) or !std.mem.eql(u8, other.path, it.path)) continue;
            // A second name of a shown item: drop it without a signal.
            t.gpa.free(it.owner);
            it.owner = &.{};
            t.remove(it);
            return;
        }
        if (t.watcher) t.announce("StatusNotifierItemRegistered", it);
        if (it.owner.len > 0) {
            t.bus.daemon("GetConnectionUnixProcessID", "s", &.{.{ .string = it.owner }}, it, onOwnerPid) catch {};
        }
        t.refresh(it);
        t.schedule();
    }

    fn announce(t: *Tray, member: []const u8, it: *const Item) void {
        var buffer: [512]u8 = undefined;
        const key = std.fmt.bufPrint(&buffer, "{s}{s}", .{ it.service, it.path }) catch return;
        t.bus.signal(watcher_path, watcher_iface, member, "s", &.{.{ .string = key }}) catch {};
    }

    fn remove(t: *Tray, it: *Item) void {
        for (t.items.items, 0..) |x, i| if (x == it) {
            _ = t.items.orderedRemove(i);
            break;
        };
        if (t.watcher and it.owner.len > 0) t.announce("StatusNotifierItemUnregistered", it);
        t.bus.cancel(it);
        it.destroy(t.gpa);
        t.changed = true;
    }

    /// Read all properties of the item again.
    pub fn refresh(t: *Tray, it: *Item) void {
        if (it.loading) {
            it.again = true;
            return;
        }
        it.loading = true;
        t.bus.call(.{
            .destination = it.service,
            .path = it.path,
            .interface = "org.freedesktop.DBus.Properties",
            .member = "GetAll",
            .signature = "s",
            .args = &.{.{ .string = item_iface }},
        }, it, onProperties) catch {
            it.loading = false;
        };
    }

    fn schedule(t: *Tray) void {
        const now = loop_mod.nowNs();
        var next: u64 = 0;
        for (t.items.items) |it| {
            if (it.reread >= rereads.len) continue;
            const due = it.born_ns + rereads[it.reread] * std.time.ns_per_ms;
            next = if (next == 0) due else @min(next, due);
        }
        if (next == 0) return;
        t.timer.after(if (next > now) (next - now) / std.time.ns_per_ms + 1 else 1);
    }

    // --- actions of the user --------------------------------------------

    /// Left click: Activate (x, y: screen position).
    pub fn activate(t: *Tray, it: *Item, x: i32, y: i32, context: *anyopaque, failed: ?dbus.ReplyFn) void {
        t.itemCall(it, "Activate", x, y, context, failed);
    }

    pub fn secondaryActivate(t: *Tray, it: *Item, x: i32, y: i32) void {
        t.itemCall(it, "SecondaryActivate", x, y, t, null);
    }

    pub fn contextMenu(t: *Tray, it: *Item, x: i32, y: i32) void {
        t.itemCall(it, "ContextMenu", x, y, t, null);
    }

    pub fn scroll(t: *Tray, it: *Item, delta: i32) void {
        t.bus.call(.{
            .destination = it.service,
            .path = it.path,
            .interface = item_iface,
            .member = "Scroll",
            .signature = "is",
            .args = &.{ .{ .int = delta }, .{ .string = "vertical" } },
        }, t, null) catch {};
    }

    fn itemCall(t: *Tray, it: *Item, member: []const u8, x: i32, y: i32, context: *anyopaque, done: ?dbus.ReplyFn) void {
        t.bus.call(.{
            .destination = it.service,
            .path = it.path,
            .interface = item_iface,
            .member = member,
            .signature = "ii",
            .args = &.{ .{ .int = x }, .{ .int = y } },
        }, context, done) catch {};
    }

    /// One line per item (control command "tray").
    pub fn describe(t: *Tray, w: *std.Io.Writer) void {
        w.print("tray watcher={} host={s} items={d}\n", .{ t.watcher, t.hostName(), t.items.items.len }) catch {};
        for (t.items.items, 0..) |it, i| {
            w.print("item {d} service={s} path={s} owner={s} id={s} title={s} status={s} icon={s} file={s} pixmap={d} menu={s} is_menu={}\n", .{
                i,                           it.service,     it.path,              it.owner,                      it.id, it.title, @tagName(it.status),
                it.icon_name,                it.icon_file,   if (it.pixmap) |p| p.width else 0, it.menu, it.item_is_menu,
            }) catch {};
        }
    }
};

const watcher_xml =
    \\<interface name="org.kde.StatusNotifierWatcher">
    \\<method name="RegisterStatusNotifierItem"><arg name="service" type="s" direction="in"/></method>
    \\<method name="RegisterStatusNotifierHost"><arg name="service" type="s" direction="in"/></method>
    \\<property name="RegisteredStatusNotifierItems" type="as" access="read"/>
    \\<property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
    \\<property name="ProtocolVersion" type="i" access="read"/>
    \\<signal name="StatusNotifierItemRegistered"><arg type="s"/></signal>
    \\<signal name="StatusNotifierItemUnregistered"><arg type="s"/></signal>
    \\<signal name="StatusNotifierHostRegistered"/>
    \\<signal name="StatusNotifierHostUnregistered"/>
    \\</interface>
    \\
;

fn trayOf(context: *anyopaque) *Tray {
    return @ptrCast(@alignCast(context));
}

fn itemOf(context: *anyopaque) *Item {
    return @ptrCast(@alignCast(context));
}

fn onHostName(_: *anyopaque, _: *dbus.Bus, _: *const dbus.Message) void {}

fn onWatcherName(context: *anyopaque, bus: *dbus.Bus, m: *const dbus.Message) void {
    const t = trayOf(context);
    const code: u64 = if (m.kind == .ret) @bitCast(m.arg(0).number() orelse 0) else 0;
    if (code == dbus.name_primary_owner or code == dbus.name_already_owner) {
        t.watcher = true;
        std.debug.print("calico-shell: tray: serving {s}\n", .{watcher_name});
        bus.signal(watcher_path, watcher_iface, "StatusNotifierHostRegistered", "", &.{}) catch {};
        return;
    }
    // Another watcher: register as a host and read its items.
    std.debug.print(
        "calico-shell: tray: {s} is owned by another process; host only\n",
        .{watcher_name},
    );
    t.watcher = false;
    bus.addMatch("type='signal',sender='org.kde.StatusNotifierWatcher',interface='org.kde.StatusNotifierWatcher'") catch {};
    bus.call(.{
        .destination = watcher_name,
        .path = watcher_path,
        .interface = watcher_iface,
        .member = "RegisterStatusNotifierHost",
        .signature = "s",
        .args = &.{.{ .string = t.hostName() }},
    }, t, null) catch {};
    bus.call(.{
        .destination = watcher_name,
        .path = watcher_path,
        .interface = "org.freedesktop.DBus.Properties",
        .member = "Get",
        .signature = "ss",
        .args = &.{ .{ .string = watcher_iface }, .{ .string = "RegisteredStatusNotifierItems" } },
    }, t, onRegisteredItems) catch {};
}

fn onRegisteredItems(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const t = trayOf(context);
    if (m.kind != .ret) return;
    for (m.arg(0).items()) |v| if (v.str()) |s| t.add(s, "");
}

fn onWatcherSignal(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const t = trayOf(context);
    if (t.watcher) return;
    const text = m.arg(0).str() orelse return;
    if (std.mem.eql(u8, m.member, "StatusNotifierItemRegistered")) {
        t.add(text, "");
    } else if (std.mem.eql(u8, m.member, "StatusNotifierItemUnregistered")) {
        const slash = std.mem.indexOfScalar(u8, text, '/') orelse text.len;
        const service = text[0..slash];
        const path = if (slash < text.len) text[slash..] else default_path;
        for (t.items.items) |it| if (std.mem.eql(u8, it.path, path) and (std.mem.eql(u8, it.service, service) or std.mem.eql(u8, it.owner, service))) {
            t.remove(it);
            break;
        };
    }
}

fn onWatcherMethod(context: *anyopaque, bus: *dbus.Bus, m: *const dbus.Message) bool {
    const t = trayOf(context);
    if (!std.mem.eql(u8, m.interface, watcher_iface) and m.interface.len != 0) return false;
    if (std.mem.eql(u8, m.member, "RegisterStatusNotifierItem")) {
        const text = m.arg(0).str() orelse "";
        bus.reply(m, "", &.{});
        t.add(text, m.sender);
        return true;
    }
    if (std.mem.eql(u8, m.member, "RegisterStatusNotifierHost")) {
        bus.reply(m, "", &.{});
        bus.signal(watcher_path, watcher_iface, "StatusNotifierHostRegistered", "", &.{}) catch {};
        return true;
    }
    return false;
}

fn watcherProperty(context: *anyopaque, a: std.mem.Allocator, iface: []const u8, prop: []const u8) ?dbus.Prop {
    const t = trayOf(context);
    if (!std.mem.eql(u8, iface, watcher_iface)) return null;
    if (std.mem.eql(u8, prop, "RegisteredStatusNotifierItems")) {
        var list: std.ArrayList(dbus.Value) = .empty;
        for (t.items.items) |it| {
            if (it.owner.len == 0) continue;
            const key = std.fmt.allocPrint(a, "{s}{s}", .{ it.service, it.path }) catch continue;
            list.append(a, .{ .string = key }) catch {};
        }
        return .{ .signature = "as", .value = .{ .array = list.items } };
    }
    if (std.mem.eql(u8, prop, "IsStatusNotifierHostRegistered")) return .{ .signature = "b", .value = .{ .boolean = true } };
    if (std.mem.eql(u8, prop, "ProtocolVersion")) return .{ .signature = "i", .value = .{ .int = 0 } };
    return null;
}

fn onNameOwner(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const it = itemOf(context);
    const t = it.tray;
    if (m.kind != .ret) {
        t.remove(it);
        return;
    }
    const owner = m.arg(0).str() orelse "";
    t.gpa.free(it.owner);
    it.owner = t.gpa.dupe(u8, owner) catch &.{};
    t.ready(it);
}

fn onOwnerPid(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const it = itemOf(context);
    if (m.kind != .ret) return;
    it.pid = m.arg(0).number() orelse 0;
    if (it.pid <= 0) return;
    var pbuf: [64]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&pbuf, "/proc/{d}/comm", .{it.pid}, 0) catch return;
    var cbuf: [64]u8 = undefined;
    const raw = files.readStack(p, &cbuf) orelse return;
    const trimmed = std.mem.trim(u8, raw, " \r\n\t");
    const clipped = trimmed[0..@min(trimmed.len, it.comm.len)];
    var w = std.Io.Writer.fixed(&it.comm);
    w.writeAll(clipped) catch return;
    it.comm_len = @intCast(clipped.len);
    if (it.comm_len > 0) resolveIcon(it);
}

/// Find the icon file of a known item again. The process name or the
/// override folders changed.
fn resolveIcon(it: *Item) void {
    if (!it.known) return;
    const a = it.arena.allocator();
    const next = iconFile(
        a,
        &it.tray.overrides,
        it.icon_name,
        it.theme_path,
        it.id,
        it.commSlice(),
    );
    if (!std.mem.eql(u8, it.icon_file, next)) {
        it.icon_file = next;
        it.tray.changed = true;
    }
}

fn onOwnerChanged(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const t = trayOf(context);
    const name = m.arg(0).str() orelse return;
    const old = m.arg(1).str() orelse "";
    const new = m.arg(2).str() orelse "";
    if (std.mem.eql(u8, name, watcher_name)) {
        if (new.len == 0 and !t.watcher) t.claim();
        return;
    }
    if (new.len > 0 or old.len == 0) return;
    var i: usize = 0;
    while (i < t.items.items.len) {
        const it = t.items.items[i];
        if (std.mem.eql(u8, it.owner, old) or std.mem.eql(u8, it.service, name)) {
            t.remove(it);
        } else i += 1;
    }
}

fn onItemSignal(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const t = trayOf(context);
    for (t.items.items) |it| {
        if (!std.mem.eql(u8, it.owner, m.sender) or !std.mem.eql(u8, it.path, m.path)) continue;
        t.refresh(it);
    }
}

fn onTimer(context: *anyopaque) void {
    const t = trayOf(context);
    const now = loop_mod.nowNs();
    for (t.items.items) |it| {
        if (it.reread >= rereads.len or it.owner.len == 0) continue;
        if (it.born_ns + rereads[it.reread] * std.time.ns_per_ms > now) continue;
        while (it.reread < rereads.len and it.born_ns + rereads[it.reread] * std.time.ns_per_ms <= now) it.reread += 1;
        t.refresh(it);
    }
    t.schedule();
}

fn onProperties(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const it = itemOf(context);
    const t = it.tray;
    it.loading = false;
    if (m.kind == .ret) apply(it, m.arg(0));
    if (it.again) {
        it.again = false;
        t.refresh(it);
    }
}

fn apply(it: *Item, props: dbus.Value) void {
    const t = it.tray;
    var arena: std.heap.ArenaAllocator = .init(t.gpa);
    const a = arena.allocator();
    const text = struct {
        fn get(al: std.mem.Allocator, d: dbus.Value, key: []const u8) []const u8 {
            const v = d.get(key) orelse return "";
            return al.dupe(u8, v.str() orelse "") catch "";
        }
    }.get;
    it.id = text(a, props, "Id");
    it.title = text(a, props, "Title");
    it.icon_name = text(a, props, "IconName");
    it.attention_name = text(a, props, "AttentionIconName");
    it.theme_path = text(a, props, "IconThemePath");
    it.menu = text(a, props, "Menu");
    it.item_is_menu = if (props.get("ItemIsMenu")) |v| v.flag() orelse false else false;
    if (props.get("WindowId")) |v| it.window_id = v.number() orelse 0;
    const status = if (props.get("Status")) |v| v.str() orelse "" else "";
    it.status = if (std.mem.eql(u8, status, "Passive")) .passive else if (std.mem.eql(u8, status, "NeedsAttention")) .attention else .active;
    // ToolTip: (s icon, a(iiay) pixmaps, s title, s text)
    it.tooltip = "";
    if (props.get("ToolTip")) |tip| {
        const fields = tip.items();
        if (fields.len >= 3) it.tooltip = a.dupe(u8, fields[2].str() orelse "") catch "";
    }
    it.pixmap = if (props.get("IconPixmap")) |v| pixmap(a, v) else null;
    it.attention_pixmap = if (props.get("AttentionIconPixmap")) |v| pixmap(a, v) else null;
    it.icon_file = iconFile(a, &t.overrides, it.icon_name, it.theme_path, it.id, it.commSlice());
    if (it.pixmap != null or it.attention_pixmap != null) {
        const h = hashPixmaps(it.pixmap, it.attention_pixmap);
        if (it.gen == 0 or h != it.pixmap_hash) {
            it.gen +%= 1;
            if (it.gen == 0) it.gen = 1;
            it.pixmap_hash = h;
        }
    } else {
        it.pixmap_hash = 0;
    }
    it.arena.deinit();
    it.arena = arena;
    it.known = true;
    t.changed = true;
}

fn hashPixmaps(a: ?images.Image, b: ?images.Image) u64 {
    var h = std.hash.Wyhash.init(0x72796e5f74726179);
    inline for (.{ a, b }) |maybe| {
        if (maybe) |img| {
            const tag = [1]u8{1};
            h.update(&tag);
            h.update(std.mem.asBytes(&img.width));
            h.update(std.mem.asBytes(&img.height));
            h.update(img.pixels);
        } else {
            const tag = [1]u8{0};
            h.update(&tag);
        }
    }
    return h.final();
}

/// The best IconPixmap entry (a(iiay), ARGB32 in network byte order) as
/// premultiplied RGBA, at most pixmap_px wide.
pub fn pixmap(a: std.mem.Allocator, v: dbus.Value) ?images.Image {
    var best: ?[]const dbus.Value = null;
    var best_w: i64 = 0;
    for (v.items()) |entry| {
        const f = entry.items();
        if (f.len < 3) continue;
        const w = f[0].number() orelse continue;
        const h = f[1].number() orelse continue;
        const data = f[2].str() orelse continue;
        if (w <= 0 or h <= 0 or w > 1024 or h > 1024 or data.len < @as(usize, @intCast(w * h * 4))) continue;
        // The smallest one that is at least pixmap_px wide, else the largest.
        const better = if (best == null) true else if (best_w < pixmap_px) w > best_w else (w >= pixmap_px and w < best_w);
        if (better) {
            best = f;
            best_w = w;
        }
    }
    const f = best orelse return null;
    const w: u32 = @intCast(f[0].number().?);
    const h: u32 = @intCast(f[1].number().?);
    const data = f[2].str().?;
    const full = a.alloc(u8, @as(usize, w) * h * 4) catch return null;
    for (0..@as(usize, w) * h) |i| {
        const s = data[i * 4 ..][0..4];
        full[i * 4 ..][0..4].* = .{ s[1], s[2], s[3], s[0] };
    }
    const src: images.Image = .{ .width = w, .height = h, .pixels = full };
    const side = @max(w, h);
    return images.shrink(a, src, if (side > pixmap_px) @max(1, w * pixmap_px / side) else w) catch null;
}

fn storeStr(a: std.mem.Allocator, s: []const u8) []const u8 {
    const dst = a.alloc(u8, s.len) catch return "";
    var w = std.Io.Writer.fixed(dst);
    w.writeAll(s) catch return "";
    return dst;
}

/// A file for the icon. The search order is:
/// 1. The override folders (when override is on). The keys are the icon
///    name, id-<Id>, comm-<process> and Id, in this order.
/// 2. An absolute IconName.
/// 3. IconThemePath.
fn iconFile(
    a: std.mem.Allocator,
    o: *const Overrides,
    name: []const u8,
    theme_path: []const u8,
    id: []const u8,
    comm: []const u8,
) []const u8 {
    var buffer: [1024]u8 = undefined;
    if (o.enabled) {
        var id_buf: [160]u8 = undefined;
        var comm_buf: [64]u8 = undefined;
        const id_key = if (id.len > 0) std.fmt.bufPrint(&id_buf, "id-{s}", .{id}) catch "" else "";
        const cm_key = if (comm.len > 0)
            std.fmt.bufPrint(&comm_buf, "comm-{s}", .{comm}) catch ""
        else
            "";
        if (o.lookup(&buffer, &.{ name, id_key, cm_key, id })) |p| return storeStr(a, p);
    }
    if (name.len == 0) return "";
    if (name[0] == '/') {
        if (exists(&buffer, "{s}", .{name})) |p| return storeStr(a, p);
        return "";
    }
    if (theme_path.len == 0) return "";
    for ([_][]const u8{ "png", "svg" }) |ext| {
        if (exists(&buffer, "{s}/{s}.{s}", .{ theme_path, name, ext })) |p|
            return storeStr(a, p);
    }
    const sizes = [_][]const u8{
        "scalable", "256x256", "128x128", "96x96", "64x64",
        "48x48",    "32x32",   "24x24",   "22x22", "16x16",
    };
    const ctxs = [_][]const u8{ "apps", "status", "panel" };
    for (sizes) |size| for (ctxs) |ctx| for ([_][]const u8{ "svg", "png" }) |ext| {
        const pat = "{s}/hicolor/{s}/{s}/{s}.{s}";
        if (exists(&buffer, pat, .{ theme_path, size, ctx, name, ext })) |p|
            return storeStr(a, p);
    };
    return "";
}

fn exists(buffer: []u8, comptime format: []const u8, args: anytype) ?[]const u8 {
    const p = std.fmt.bufPrintSentinel(buffer, format, args, 0) catch return null;
    if (c.access(p.ptr, c.R_OK) != 0) return null;
    return p;
}

test "override folders keep the search order and expand ~" {
    var o: Overrides = .{};
    o.setDirs("~/icons/", .{
        .home = "/h",
        .prefix = "/nix/store/p",
        .data_dirs = "/nix/store/p/share:/usr/share",
    });
    const want = [_][]const u8{
        "/h/icons",
        "/h/.local/share/calico-shell/tray-icons",
        "/nix/store/p/share/calico-shell/tray-icons",
        "/usr/share/calico-shell/tray-icons",
    };
    try std.testing.expectEqual(want.len, o.n_dirs);
    for (want, 0..) |w, i| try std.testing.expectEqualStrings(w, o.dirs[i].slice());

    var o2: Overrides = .{};
    o2.setDirs("", .{ .home = "/h", .data_home = "/d" });
    try std.testing.expectEqual(@as(usize, 1), o2.n_dirs);
    try std.testing.expectEqualStrings("/d/calico-shell/tray-icons", o2.dirs[0].slice());

    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("/h", expandTilde(&buf, "~", "/h").?);
    try std.testing.expectEqualStrings("/h/a", expandTilde(&buf, "~/a", "/h").?);
    try std.testing.expectEqualStrings("/abs", expandTilde(&buf, "/abs", "/h").?);
    try std.testing.expectEqualStrings("~user/x", expandTilde(&buf, "~user/x", "/h").?);
    try std.testing.expect(expandTilde(&buf, "~/a", "") == null);
}

test "override lookup puts the key order before the folder order" {
    var o: Overrides = .{};
    o.setDirs("/a", .{ .data_dirs = "/b" });
    o.addFile(0, "id-x");
    o.addFile(1, "fcitx");
    o.addFile(1, "id-x");
    var buf: [128]u8 = undefined;
    const first = o.lookup(&buf, &.{ "fcitx", "id-x" }).?;
    try std.testing.expectEqualStrings("/b/calico-shell/tray-icons/fcitx.svg", first);
    try std.testing.expectEqualStrings("/a/id-x.svg", o.lookup(&buf, &.{ "", "id-x" }).?);
    try std.testing.expect(o.lookup(&buf, &.{"../id-x"}) == null);
    o.enabled = false;
    try std.testing.expect(o.lookup(&buf, &.{"fcitx"}) == null);
}

test "IconPixmap picks a size and converts ARGB" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const small = [_]u8{ 255, 10, 20, 30 };
    const entries = [_]dbus.Value{.{ .tuple = &.{ .{ .int = 1 }, .{ .int = 1 }, .{ .bytes = &small } } }};
    const img = pixmap(a, .{ .array = &entries }).?;
    try std.testing.expectEqual(@as(u32, 1), img.width);
    try std.testing.expectEqualSlices(u8, &.{ 10, 20, 30, 255 }, img.pixels);
}
