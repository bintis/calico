// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Persistent launcher organization state (~/.config/calico-shell/launcher.toml):
//! custom app order, folders, tags, custom icons, hidden apps, and desktop
//! shortcut removal/masking. Stack-bounded, zero-copy compliant.
const std = @import("std");
const linux = std.os.linux;
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const apps_mod = @import("apps.zig");

pub const max_folders = 24;
pub const max_rules = 256;
pub const max_order = 256;
const file_name = "launcher.toml";

const Text = config.FixedText;

pub const Folder = struct {
    id: Text(32) = .{},
    name: Text(48) = .{},
};

pub const AppRule = struct {
    id: Text(96) = .{},
    hidden: bool = false,
    deleted: bool = false,
    folder: Text(32) = .{},
    tag: Text(32) = .{},
    icon: config.FixedPath = .{},

    pub fn isDefault(r: *const AppRule) bool {
        return !r.hidden and !r.deleted and r.folder.len == 0 and
            r.tag.len == 0 and r.icon.len == 0;
    }
};

pub const OrderKey = Text(104);

pub const Store = struct {
    gpa: std.mem.Allocator = undefined,
    loaded: bool = false,
    folders: [max_folders]Folder = @splat(.{}),
    folder_n: usize = 0,
    rules: [max_rules]AppRule = @splat(.{}),
    rule_n: usize = 0,
    order: [max_order]OrderKey = @splat(.{}),
    order_n: usize = 0,
    next_folder_seq: u32 = 1,
    path_override: [512]u8 = @splat(0),
    path_override_len: usize = 0,

    pub fn init(gpa: std.mem.Allocator) Store {
        return .{ .gpa = gpa };
    }

    pub fn load(s: *Store) void {
        if (s.loaded) return;
        s.loaded = true;
        var pbuf: [600]u8 = undefined;
        const p = s.storePath(&pbuf) orelse return;
        var tmp: std.heap.ArenaAllocator = .init(s.gpa);
        defer tmp.deinit();
        const text = files.read(tmp.allocator(), p, 512 << 10) orelse return;
        s.parse(text);
    }

    pub fn reload(s: *Store) void {
        s.loaded = false;
        s.folder_n = 0;
        s.rule_n = 0;
        s.order_n = 0;
        s.next_folder_seq = 1;
        s.load();
    }

    pub fn save(s: *const Store) void {
        var pbuf: [600]u8 = undefined;
        const p = s.storePath(&pbuf) orelse return;
        if (std.fs.path.dirname(p)) |dir| _ = files.makePath(dir);
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(s.gpa);
        s.serialize(&buf) catch return;
        _ = files.writeAtomic(p, buf.items);
    }

    fn storePath(s: *const Store, buf: []u8) ?[:0]const u8 {
        if (s.path_override_len > 0) {
            return std.fmt.bufPrintSentinel(
                buf, "{s}", .{s.path_override[0..s.path_override_len]}, 0,
            ) catch null;
        }
        var dbuf: [512]u8 = undefined;
        const dir = files.configSubdir(&dbuf, config.dir_name) orelse return null;
        return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ dir, file_name }, 0) catch null;
    }

    pub fn ruleOf(s: *const Store, app_id: []const u8) ?*const AppRule {
        for (s.rules[0..s.rule_n]) |*r| if (r.id.eqlStr(app_id)) return r;
        return null;
    }

    fn ensureRule(s: *Store, app_id: []const u8) ?*AppRule {
        for (s.rules[0..s.rule_n]) |*r| if (r.id.eqlStr(app_id)) return r;
        if (s.rule_n >= max_rules or app_id.len == 0) return null;
        s.rules[s.rule_n] = .{};
        s.rules[s.rule_n].id.set(app_id);
        s.rule_n += 1;
        return &s.rules[s.rule_n - 1];
    }

    pub fn folderIndex(s: *const Store, fid: []const u8) ?usize {
        if (fid.len == 0) return null;
        for (s.folders[0..s.folder_n], 0..) |*f, i| if (f.id.eqlStr(fid)) return i;
        return null;
    }

    pub fn folderOfApp(s: *const Store, app_id: []const u8) ?usize {
        const r = s.ruleOf(app_id) orelse return null;
        if (r.folder.len == 0) return null;
        return s.folderIndex(r.folder.slice());
    }

    pub fn effectiveIcon(s: *const Store, app_id: []const u8, fallback: []const u8) []const u8 {
        if (s.ruleOf(app_id)) |r| if (r.icon.len > 0) return r.icon.slice();
        return if (fallback.len > 0) fallback else "application-x-executable";
    }

    pub fn hasCustomIcon(s: *const Store, app_id: []const u8) bool {
        if (s.ruleOf(app_id)) |r| return r.icon.len > 0;
        return false;
    }

    pub fn effectiveTag(s: *const Store, app_id: []const u8, fallback: []const u8) []const u8 {
        if (s.ruleOf(app_id)) |r| if (r.tag.len > 0) return r.tag.slice();
        return fallback;
    }

    pub fn isHidden(s: *const Store, app_id: []const u8) bool {
        if (s.ruleOf(app_id)) |r| return r.hidden;
        return false;
    }

    pub fn isDeleted(s: *const Store, app_id: []const u8) bool {
        if (s.ruleOf(app_id)) |r| return r.deleted;
        return false;
    }

    pub fn hiddenCount(s: *const Store, apps: []const apps_mod.App) usize {
        var n: usize = 0;
        for (apps) |a| {
            if (s.isHidden(a.id) and !s.isDeleted(a.id)) n += 1;
        }
        return n;
    }

    pub fn setHidden(s: *Store, app_id: []const u8, hidden: bool) void {
        const r = s.ensureRule(app_id) orelse return;
        r.hidden = hidden;
        s.save();
    }

    pub fn setCustomIcon(s: *Store, app_id: []const u8, path: []const u8) void {
        const r = s.ensureRule(app_id) orelse return;
        r.icon.set(std.mem.trim(u8, path, " \t\r\n"));
        s.save();
    }

    pub fn setTag(s: *Store, app_id: []const u8, tag: []const u8) void {
        const r = s.ensureRule(app_id) orelse return;
        r.tag.set(std.mem.trim(u8, tag, " \t\r\n"));
        s.save();
    }

    pub fn createFolder(
        s: *Store,
        name: []const u8,
        app1: ?[]const u8,
        app2: ?[]const u8,
    ) ?usize {
        if (s.folder_n >= max_folders) return null;
        const clean = std.mem.trim(u8, name, " \t\r\n");
        var id_buf: [32]u8 = undefined;
        var fid: []const u8 = "";
        var guard: u32 = 0;
        while (guard < 64) : (guard += 1) {
            const cand = std.fmt.bufPrint(&id_buf, "f{d}", .{s.next_folder_seq}) catch break;
            s.next_folder_seq += 1;
            if (s.folderIndex(cand) == null) {
                fid = cand;
                break;
            }
        }
        if (fid.len == 0) return null;
        const idx = s.folder_n;
        s.folders[idx] = .{};
        s.folders[idx].id.set(fid);
        s.folders[idx].name.set(
            if (clean.len > 0) clean else i18n.t("services.launcher_store.new_folder"),
        );
        s.folder_n += 1;
        if (app1) |a1| if (s.ensureRule(a1)) |r1| r1.folder.set(fid);
        if (app2) |a2| if (s.ensureRule(a2)) |r2| r2.folder.set(fid);
        var kbuf: [104]u8 = undefined;
        const fkey = folderKey(&kbuf, fid);
        if (app2) |a2| {
            var abuf: [104]u8 = undefined;
            const akey = appKey(&abuf, a2);
            s.insertOrderAt(fkey, s.orderIndex(akey));
        } else {
            s.appendOrder(fkey);
        }
        s.save();
        return idx;
    }

    pub fn renameFolder(s: *Store, idx: usize, name: []const u8) void {
        if (idx >= s.folder_n) return;
        const clean = std.mem.trim(u8, name, " \t\r\n");
        if (clean.len == 0) return;
        s.folders[idx].name.set(clean);
        s.save();
    }

    pub fn dissolveFolder(s: *Store, idx: usize) void {
        if (idx >= s.folder_n) return;
        var fid_buf: [32]u8 = undefined;
        const fid = std.fmt.bufPrint(&fid_buf, "{s}", .{s.folders[idx].id.slice()}) catch "";
        for (s.rules[0..s.rule_n]) |*r| {
            if (r.folder.eqlStr(fid)) r.folder.len = 0;
        }
        var kbuf: [104]u8 = undefined;
        s.removeOrder(folderKey(&kbuf, fid));
        var i = idx;
        while (i + 1 < s.folder_n) : (i += 1) s.folders[i] = s.folders[i + 1];
        s.folder_n -= 1;
        s.save();
    }

    pub fn moveAppToFolder(s: *Store, app_id: []const u8, fid: []const u8) void {
        const r = s.ensureRule(app_id) orelse return;
        if (fid.len == 0) {
            r.folder.len = 0;
        } else if (s.folderIndex(fid) != null) {
            r.folder.set(fid);
        } else return;
        s.save();
    }

    /// Delete user `.desktop` file when present, or mask system `.desktop` via
    /// `$XDG_DATA_HOME/applications/<id>` (`Hidden=true; NoDisplay=true`), and
    /// mark deleted in launcher.toml.
    pub fn deleteShortcut(s: *Store, app_id: []const u8) bool {
        if (app_id.len == 0 or std.mem.indexOfScalar(u8, app_id, '/') != null) return false;
        if (std.mem.eql(u8, app_id, apps_mod.settings_id)) return false;
        var dir_buf: [512]u8 = undefined;
        const data_home = proc.env("XDG_DATA_HOME", "");
        const home = proc.env("HOME", "");
        const udir: []const u8 = if (data_home.len > 0)
            std.fmt.bufPrint(&dir_buf, "{s}/applications", .{data_home}) catch ""
        else if (home.len > 0)
            std.fmt.bufPrint(&dir_buf, "{s}/.local/share/applications", .{home}) catch ""
        else
            "";
        if (udir.len > 0) {
            var pbuf: [640]u8 = undefined;
            if (std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}", .{ udir, app_id }, 0)) |up| {
                const existed = files.exists(up);
                if (existed) _ = linux.unlink(up.ptr);
                if (existsInSystemDirs(app_id)) {
                    _ = files.makePath(udir);
                    const mask =
                        "[Desktop Entry]\nType=Application\nName=Removed\n" ++
                        "NoDisplay=true\nHidden=true\n";
                    _ = files.writeAtomic(up, mask);
                }
            } else |_| {}
        }
        if (s.ensureRule(app_id)) |r| {
            r.deleted = true;
            r.hidden = true;
            r.folder.len = 0;
        }
        var kbuf: [104]u8 = undefined;
        s.removeOrder(appKey(&kbuf, app_id));
        s.save();
        return true;
    }

    pub fn orderIndex(s: *const Store, key: []const u8) ?usize {
        for (s.order[0..s.order_n], 0..) |*k, i| if (k.eqlStr(key)) return i;
        return null;
    }

    pub fn hasCustomOrder(s: *const Store) bool {
        return s.order_n > 0;
    }

    pub fn resetOrder(s: *Store) void {
        s.order_n = 0;
        s.save();
    }

    fn appendOrder(s: *Store, key: []const u8) void {
        if (key.len == 0 or s.orderIndex(key) != null or s.order_n >= max_order) return;
        s.order[s.order_n].set(key);
        s.order_n += 1;
    }

    fn insertOrderAt(s: *Store, key: []const u8, pos_opt: ?usize) void {
        if (key.len == 0 or s.orderIndex(key) != null or s.order_n >= max_order) return;
        const pos = @min(pos_opt orelse s.order_n, s.order_n);
        var i = s.order_n;
        while (i > pos) : (i -= 1) s.order[i] = s.order[i - 1];
        s.order[pos].set(key);
        s.order_n += 1;
    }

    fn removeOrder(s: *Store, key: []const u8) void {
        const idx = s.orderIndex(key) orelse return;
        var i = idx;
        while (i + 1 < s.order_n) : (i += 1) s.order[i] = s.order[i + 1];
        s.order_n -= 1;
    }

    pub fn seedOrder(s: *Store, keys: []const OrderKey) void {
        for (keys) |*k| s.appendOrder(k.slice());
    }

    pub fn moveOrder(s: *Store, keys: []const OrderKey, key: []const u8, delta: i32) void {
        s.seedOrder(keys);
        const idx = s.orderIndex(key) orelse return;
        const target_i: isize = @as(isize, @intCast(idx)) + delta;
        if (target_i < 0 or target_i >= @as(isize, @intCast(s.order_n))) return;
        const ti: usize = @intCast(target_i);
        const tmp = s.order[idx];
        s.order[idx] = s.order[ti];
        s.order[ti] = tmp;
        s.save();
    }

    pub fn reorderBefore(
        s: *Store,
        keys: []const OrderKey,
        drag_key: []const u8,
        target_key: []const u8,
    ) void {
        if (std.mem.eql(u8, drag_key, target_key)) return;
        s.seedOrder(keys);
        const src = s.orderIndex(drag_key) orelse return;
        const dst = s.orderIndex(target_key) orelse return;
        if (src == dst) return;
        const saved = s.order[src];
        if (src < dst) {
            var i = src;
            while (i + 1 <= dst) : (i += 1) s.order[i] = s.order[i + 1];
            s.order[dst] = saved;
        } else {
            var i = src;
            while (i > dst) : (i -= 1) s.order[i] = s.order[i - 1];
            s.order[dst] = saved;
        }
        s.save();
    }

    fn parse(s: *Store, text: []const u8) void {
        const eql = std.mem.eql;
        const Sec = enum { none, folder, app, order };
        var sec: Sec = .none;
        var cur_f: ?usize = null;
        var cur_r: ?usize = null;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            if (eql(u8, line, "[folder]")) {
                sec = .folder;
                if (s.folder_n < max_folders) {
                    s.folders[s.folder_n] = .{};
                    cur_f = s.folder_n;
                    s.folder_n += 1;
                } else cur_f = null;
                continue;
            }
            if (eql(u8, line, "[app]")) {
                sec = .app;
                if (s.rule_n < max_rules) {
                    s.rules[s.rule_n] = .{};
                    cur_r = s.rule_n;
                    s.rule_n += 1;
                } else cur_r = null;
                continue;
            }
            if (eql(u8, line, "[order]")) {
                sec = .order;
                continue;
            }
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const k = std.mem.trim(u8, line[0..eq], " \t");
            const v = unquote(line[eq + 1 ..]);
            switch (sec) {
                .none => {
                    if (eql(u8, k, "next_folder")) {
                        s.next_folder_seq = std.fmt.parseInt(u32, v, 10) catch s.next_folder_seq;
                    }
                },
                .folder => if (cur_f) |fi| {
                    if (eql(u8, k, "id")) s.folders[fi].id.set(v);
                    if (eql(u8, k, "name")) s.folders[fi].name.set(v);
                },
                .app => if (cur_r) |ri| {
                    if (eql(u8, k, "id")) s.rules[ri].id.set(v);
                    if (eql(u8, k, "hidden")) s.rules[ri].hidden = eql(u8, v, "true");
                    if (eql(u8, k, "deleted")) s.rules[ri].deleted = eql(u8, v, "true");
                    if (eql(u8, k, "folder")) s.rules[ri].folder.set(v);
                    if (eql(u8, k, "tag")) s.rules[ri].tag.set(v);
                    if (eql(u8, k, "icon")) s.rules[ri].icon.set(v);
                },
                .order => if (eql(u8, k, "item")) s.appendOrder(v),
            }
        }
        // Drop incomplete records from malformed files.
        var fn_out: usize = 0;
        for (0..s.folder_n) |i| {
            if (s.folders[i].id.len > 0) {
                s.folders[fn_out] = s.folders[i];
                fn_out += 1;
            }
        }
        s.folder_n = fn_out;
        var rn_out: usize = 0;
        for (0..s.rule_n) |i| {
            if (s.rules[i].id.len > 0 and !s.rules[i].isDefault()) {
                s.rules[rn_out] = s.rules[i];
                rn_out += 1;
            }
        }
        s.rule_n = rn_out;
    }

    pub fn serialize(s: *const Store, out: *std.ArrayList(u8)) !void {
        const gpa = s.gpa;
        var line: [512]u8 = undefined;
        try appendFmt(gpa, out, &line, "version = 1\nnext_folder = {d}\n", .{
            s.next_folder_seq,
        });
        for (s.folders[0..s.folder_n]) |*f| {
            try appendStr(gpa, out, "\n[folder]\n");
            try appendKv(gpa, out, "id", f.id.slice());
            try appendKv(gpa, out, "name", f.name.slice());
        }
        for (s.rules[0..s.rule_n]) |*r| {
            if (r.id.len == 0 or r.isDefault()) continue;
            try appendStr(gpa, out, "\n[app]\n");
            try appendKv(gpa, out, "id", r.id.slice());
            if (r.hidden) try appendStr(gpa, out, "hidden = true\n");
            if (r.deleted) try appendStr(gpa, out, "deleted = true\n");
            if (r.folder.len > 0) try appendKv(gpa, out, "folder", r.folder.slice());
            if (r.tag.len > 0) try appendKv(gpa, out, "tag", r.tag.slice());
            if (r.icon.len > 0) try appendKv(gpa, out, "icon", r.icon.slice());
        }
        if (s.order_n > 0) {
            try appendStr(gpa, out, "\n[order]\n");
            for (s.order[0..s.order_n]) |*k| {
                if (k.len > 0) try appendKv(gpa, out, "item", k.slice());
            }
        }
    }
};

pub fn appKey(buf: []u8, app_id: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "app:{s}", .{app_id}) catch "";
}

pub fn folderKey(buf: []u8, fid: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "folder:{s}", .{fid}) catch "";
}

fn existsInSystemDirs(app_id: []const u8) bool {
    const dirs = proc.env("XDG_DATA_DIRS", "/usr/local/share:/usr/share");
    var it = std.mem.tokenizeScalar(u8, dirs, ':');
    var buf: [640]u8 = undefined;
    while (it.next()) |d| {
        const p = std.fmt.bufPrintSentinel(
            &buf, "{s}/applications/{s}", .{ d, app_id }, 0,
        ) catch continue;
        if (files.exists(p)) return true;
    }
    return false;
}

fn unquote(raw: []const u8) []const u8 {
    const t = std.mem.trim(u8, raw, " \t\r");
    if (t.len >= 2 and t[0] == '"' and t[t.len - 1] == '"') return t[1 .. t.len - 1];
    return t;
}

fn appendStr(gpa: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    for (text) |ch| try out.append(gpa, ch);
}

fn appendFmt(
    gpa: std.mem.Allocator,
    out: *std.ArrayList(u8),
    buf: []u8,
    comptime fmt: []const u8,
    args: anytype,
) !void {
    const s = std.fmt.bufPrint(buf, fmt, args) catch return;
    try appendStr(gpa, out, s);
}

fn appendKv(gpa: std.mem.Allocator, out: *std.ArrayList(u8), k: []const u8, v: []const u8) !void {
    try appendStr(gpa, out, k);
    try appendStr(gpa, out, " = \"");
    for (v) |ch| {
        if (ch == '"' or ch == '\n' or ch == '\r') continue;
        try out.append(gpa, ch);
    }
    try appendStr(gpa, out, "\"\n");
}

test "launcher store persists folders, tags, custom icon, hidden, and order" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const base = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    var s = Store.init(std.testing.allocator);
    const full = try std.fmt.bufPrint(&s.path_override, "{s}/launcher.toml", .{base});
    s.path_override_len = full.len;
    s.loaded = true;

    const fi = s.createFolder("社交", "qq.desktop", "wechat.desktop").?;
    s.renameFolder(fi, "通讯");
    s.setTag("code.desktop", "开发");
    s.setCustomIcon("code.desktop", "/tmp/my-code.svg");
    s.setHidden("secret.desktop", true);

    var keys: [2]OrderKey = @splat(.{});
    keys[0].set("folder:f1");
    keys[1].set("app:code.desktop");
    s.reorderBefore(&keys, "app:code.desktop", "folder:f1");

    var s2 = Store.init(std.testing.allocator);
    const f2 = try std.fmt.bufPrint(&s2.path_override, "{s}/launcher.toml", .{base});
    s2.path_override_len = f2.len;
    s2.load();
    try std.testing.expectEqual(@as(usize, 1), s2.folder_n);
    try std.testing.expectEqualStrings("通讯", s2.folders[0].name.slice());
    try std.testing.expectEqual(@as(?usize, 0), s2.folderOfApp("qq.desktop"));
    try std.testing.expectEqualStrings("开发", s2.effectiveTag("code.desktop", "其他"));
    try std.testing.expectEqualStrings("/tmp/my-code.svg", s2.effectiveIcon("code.desktop", "x"));
    try std.testing.expect(s2.isHidden("secret.desktop"));
    try std.testing.expectEqual(@as(?usize, 0), s2.orderIndex("app:code.desktop"));
    s2.dissolveFolder(0);
    try std.testing.expectEqual(@as(usize, 0), s2.folder_n);
    try std.testing.expectEqual(@as(?usize, null), s2.folderOfApp("qq.desktop"));
}
