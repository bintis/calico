// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! calicoctl namespaces for the settings stores outside shell.toml: window
//! rules, Hyprland key binds, calico-center settings, launcher apps, desktop
//! icon positions and the task manager state. Each command calls the public
//! API of the module that owns the file. server.zig calls command().
const std = @import("std");
const shell_mod = @import("../shell.zig");
const api = @import("../compositor/api.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const config = @import("../core/config.zig");
const caps_gate = @import("../settings/caps_gate.zig");
const center = @import("../center/settings.zig");
const taskmgr = @import("../services/taskmgr.zig");
const wr = api.rules;

const Shell = shell_mod.Shell;
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const max_file = 1 << 20;

/// Serves one command of the stores namespaces. False: the namespace is not one of them.
pub fn command(s: *Shell, name: []const u8, sub: []const u8, arg: []const u8, w: *Writer) bool {
    var arena: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (eql(u8, name, "rules")) {
        rules(s, a, sub, arg, w);
    } else if (eql(u8, name, "binds")) {
        binds(s, a, sub, arg, w);
    } else if (eql(u8, name, "center-config")) {
        centerConfig(a, sub, arg, w);
    } else if (eql(u8, name, "apps")) {
        apps(s, a, sub, arg, w);
    } else if (eql(u8, name, "icons")) {
        icons(s, sub, arg, w);
    } else return false;
    return true;
}

fn fail(w: *Writer, comptime fmt: []const u8, args: anytype) void {
    w.print("error: " ++ fmt ++ "\n", args) catch {};
}

fn configHome(a: Allocator) []const u8 {
    return files.baseDir(a, "XDG_CONFIG_HOME", ".config") orelse "";
}

fn storePath(a: Allocator, name: []const u8) ?[:0]const u8 {
    return files.joinZ(a, &.{ configHome(a), config.dir_name, name });
}

/// The words after the command: an index or a name, then the rest.
fn split(arg: []const u8) struct { []const u8, []const u8 } {
    const sp = std.mem.indexOfScalar(u8, arg, ' ') orelse return .{ arg, "" };
    return .{ arg[0..sp], std.mem.trim(u8, arg[sp..], " ") };
}

fn index(text: []const u8, n: usize, w: *Writer) ?usize {
    const i = std.fmt.parseInt(usize, text, 10) catch n;
    if (i < n) return i;
    if (n == 0) {
        fail(w, "invalid index \"{s}\": the list is empty.\nusage: calicoctl help", .{text});
        return null;
    }
    fail(w, "invalid index \"{s}\". Valid: 0..{d}.\nusage: calicoctl help", .{ text, n -| 1 });
    return null;
}

// --- window rules ------------------------------------------------------------

fn rules(s: *Shell, a: Allocator, sub: []const u8, arg: []const u8, w: *Writer) void {
    const path = storePath(a, wr.file_name) orelse return fail(w, "no config folder", .{});
    var list = wr.parse(files.read(a, path, max_file) orelse "");
    if (eql(u8, sub, "list") or eql(u8, sub, "state")) {
        wr.write(list.slice(), w) catch {};
        return;
    }
    if (eql(u8, sub, "describe")) return describeRule(w);
    const idx_word, const fields = split(arg);
    const at: ?usize = if (eql(u8, sub, "add")) null else index(idx_word, list.n, w) orelse return;
    if (eql(u8, sub, "remove")) {
        list.remove(at.?);
    } else if (eql(u8, sub, "set") or eql(u8, sub, "add")) {
        var text: std.Io.Writer.Allocating = .init(a);
        if (at) |i| wr.write(list.slice()[i .. i + 1], &text.writer) catch {} else {
            text.writer.writeAll("[[rule]]\n") catch {};
        }
        const pairs = if (at == null) arg else fields;
        var it = std.mem.tokenizeScalar(u8, pairs, ' ');
        while (it.next()) |pair| {
            if (!ruleField(pair, w)) return;
            text.writer.print("{s}\n", .{pair}) catch {};
        }
        const one = wr.parse(text.written());
        if (one.n != 1) return fail(w, "a rule needs class= or title=", .{});
        if (!list.put(at, one.items[0])) return fail(w, "the list is full", .{});
    } else return fail(w, "unknown rules command \"{s}\"", .{sub});
    var buf: [wr.text_cap]u8 = undefined;
    var fw: Writer = .fixed(&buf);
    wr.write(list.slice(), &fw) catch return fail(w, "the rules are too long", .{});
    if (!files.writeAtomic(path, fw.buffered())) return fail(w, "cannot write {s}", .{path});
    w.print("ok live={}\n", .{applyRules(s, a, list.slice())}) catch {};
}

/// Checks one FIELD=VALUE word against the fields of a rule.
fn ruleField(pair: []const u8, w: *Writer) bool {
    const eq = std.mem.indexOfScalar(u8, pair, '=') orelse {
        fail(w, "expected FIELD=VALUE, got \"{s}\"", .{pair});
        return false;
    };
    const key = pair[0..eq];
    const val = std.mem.trim(u8, pair[eq + 1 ..], "\"");
    const info = @typeInfo(wr.Rule).@"struct";
    inline for (info.field_names, info.field_types) |fname, T| if (eql(u8, key, fname)) {
        const ok = switch (@typeInfo(T)) {
            .@"enum" => std.meta.stringToEnum(T, val) != null,
            .bool => eql(u8, val, "true") or eql(u8, val, "false"),
            .int => if (std.fmt.parseInt(T, val, 10)) |_| true else |_| false,
            else => wr.textOk(val),
        };
        const hint = "\nusage: calicoctl rules describe";
        if (!ok) fail(w, "invalid value \"{s}\" for {s}." ++ hint, .{ val, key });
        return ok;
    };
    fail(w, "unknown rule field \"{s}\".\nusage: calicoctl rules describe", .{key});
    return false;
}

fn describeRule(w: *Writer) void {
    const info = @typeInfo(wr.Rule).@"struct";
    inline for (info.field_names, info.field_types) |fname, T| {
        w.print("{s} type=", .{fname}) catch {};
        switch (@typeInfo(T)) {
            .@"enum" => |e| {
                w.writeAll("enum choices=") catch {};
                inline for (e.field_names, 0..) |en, i| {
                    w.print("{s}{s}", .{ if (i > 0) "," else "", en }) catch {};
                }
            },
            .bool => w.writeAll("bool") catch {},
            .int => w.print("int min={d} max={d}", .{
                std.math.minInt(T), std.math.maxInt(T),
            }) catch {},
            else => w.writeAll("text") catch {},
        }
        w.writeAll("\n") catch {};
    }
}

/// Renders the rules for the active driver. Hyprland evaluates the file live.
fn applyRules(s: *Shell, a: Allocator, list: []const wr.Rule) bool {
    const d = std.meta.stringToEnum(api.DriverId, @tagName(s.comp.driver)) orelse .none;
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const path = caps_gate.renderRules(d, s.gpa, configHome(a), list, &pbuf) orelse return false;
    if (comptime !@hasDecl(api.hyprland, "rules")) return false;
    if (d != .hyprland) return false;
    var sbuf: [std.fs.max_path_bytes]u8 = undefined;
    return api.hyprland.rules.eval(s.gpa, hyprSock(&sbuf) orelse return false, path);
}

fn hyprSock(buf: []u8) ?[]const u8 {
    if (comptime !@hasDecl(api.hyprland, "ipc")) return null;
    const sig = proc.env("HYPRLAND_INSTANCE_SIGNATURE", "");
    return api.hyprland.ipc.socketPath(buf, proc.env("XDG_RUNTIME_DIR", "/tmp"), sig);
}

// --- Hyprland key binds ------------------------------------------------------

const binds_usage = "\nusage: calicoctl binds describe";

fn binds(s: *Shell, a: Allocator, sub: []const u8, arg: []const u8, w: *Writer) void {
    if (comptime !@hasDecl(api.hyprland, "settings")) return fail(w, "no Hyprland driver", .{});
    const keys = api.hyprland.settings.keys;
    const hb = api.hyprland.binds;
    const home = configHome(a);
    var st: keys.State = .{};
    defer st.deinit();
    st.load(s.gpa, home);
    if (eql(u8, sub, "list") or eql(u8, sub, "state")) {
        for (st.set.binds.items) |*b| w.print("{s}\t{s}\t{s}\t{s}\n", .{
            b.combo,                              b.action,
            if (st.isUser(b)) "user" else "base", if (b.active) "on" else "off",
        }) catch {};
        return;
    }
    if (eql(u8, sub, "describe")) {
        w.writeAll("columns: COMBO TAB ACTION TAB user|base TAB on|off\n" ++
            "set COMBO = ACTION: ACTION is a dispatcher (\"exec foot\")" ++
            " or a Lua expression\n") catch {};
        return;
    }
    const sep = std.mem.indexOf(u8, arg, " = ");
    const raw = if (sep) |i| arg[0..i] else arg;
    const combo = hb.normalize(a, raw) catch
        return fail(w, "invalid combo \"{s}\"" ++ binds_usage, .{raw});
    const next: []const hb.Entry = blk: {
        if (eql(u8, sub, "set")) {
            const input = if (sep) |i| std.mem.trim(u8, arg[i + 3 ..], " ") else "";
            if (input.len == 0) return fail(w, "usage: calicoctl binds set COMBO = ACTION", .{});
            const act = hb.actionFromInput(a, input) catch
                return fail(w, "invalid action" ++ binds_usage, .{});
            break :blk hb.setEntry(a, st.entries, .{ .combo = combo, .action = act }) catch return;
        }
        const i = for (st.set.binds.items, 0..) |*b, i| {
            if (std.ascii.eqlIgnoreCase(b.combo, combo)) break i;
        } else return fail(w, "no bind \"{s}\". Run: calicoctl binds list", .{combo});
        const r = if (eql(u8, sub, "remove"))
            keys.removeBindEntries(&st, a, i)
        else if (eql(u8, sub, "toggle"))
            keys.toggleDisableEntries(&st, a, i)
        else
            return fail(w, "unknown binds command \"{s}\"", .{sub});
        break :blk (r catch return) orelse return fail(w, "no change", .{});
    };
    var sbuf: [std.fs.max_path_bytes]u8 = undefined;
    const live = keys.write(&st, s.gpa, home, hyprSock(&sbuf) orelse "", next) orelse
        return fail(w, "cannot write the shortcut file", .{});
    w.print("ok live={}\n", .{live}) catch {};
}

// --- calico-center settings --------------------------------------------------

const center_keys = [_][2][]const u8{
    .{ "weather.city", "text" },
    .{ "weather.place", "text" },
    .{ "weather.latitude", "float" },
    .{ "weather.longitude", "float" },
    .{ "weather.unit", "enum choices=celsius,fahrenheit" },
    .{ "system.gpu", "text" },
    .{ "wallpaper.directories", "strings" },
    .{ "mpd.host", "text" },
    .{ "mpd.port", "int min=1 max=65535" },
    .{ "mpd.enabled", "bool" },
    .{ "mpd.music_directory", "text" },
    .{ "tabs.hidden", "strings choices=media,calendar,wallpapers,weather,system" },
};

fn centerConfig(a: Allocator, sub: []const u8, arg: []const u8, w: *Writer) void {
    const path = files.joinZ(a, &.{ configHome(a), center.file_name }) orelse return;
    var cfg = center.parse(files.read(a, path, max_file) orelse "");
    if (eql(u8, sub, "list") or eql(u8, sub, "state")) {
        center.write(w, &cfg) catch {};
        return;
    }
    if (eql(u8, sub, "describe")) {
        for (center_keys) |k| w.print("{s} type={s}\n", .{ k[0], k[1] }) catch {};
        return;
    }
    if (!eql(u8, sub, "set")) return fail(w, "unknown center-config command \"{s}\"", .{sub});
    const key, const value = split(arg);
    for (center_keys) |k| {
        if (!eql(u8, k[0], key)) continue;
        const dot = std.mem.indexOfScalar(u8, key, '.').?;
        const raw = value.len > 0 and (value[0] == '"' or value[0] == '[');
        var qbuf: [512]u8 = undefined;
        var qw: Writer = .fixed(&qbuf);
        qw.print("\"{s}\"", .{value}) catch return fail(w, "the value is too long", .{});
        const quoted = if (raw or !eql(u8, k[1], "text")) value else qw.buffered();
        center.apply(&cfg, key[0..dot], key[dot + 1 ..], quoted);
        var out: std.Io.Writer.Allocating = .init(a);
        center.write(&out.writer, &cfg) catch return;
        if (std.fs.path.dirname(path)) |dir| _ = files.makePath(dir);
        if (!files.writeAtomic(path, out.written())) return fail(w, "cannot write {s}", .{path});
        w.writeAll("ok\n") catch {};
        return;
    }
    fail(w, "unknown key \"{s}\".\nusage: calicoctl center-config describe", .{key});
}

// --- launcher apps -----------------------------------------------------------

fn apps(s: *Shell, a: Allocator, sub: []const u8, arg: []const u8, w: *Writer) void {
    const store = &s.launcher.store;
    if (eql(u8, sub, "list") or eql(u8, sub, "state")) {
        var out: std.ArrayList(u8) = .empty;
        store.serialize(&out) catch {};
        w.writeAll(out.items) catch {};
        out.deinit(s.gpa);
        return;
    }
    const id, const rest = split(arg);
    if (id.len == 0) return fail(w, "missing APP_ID or folder", .{});
    if (eql(u8, sub, "hide") or eql(u8, sub, "show")) {
        store.setHidden(id, eql(u8, sub, "hide"));
    } else if (eql(u8, sub, "tag")) {
        store.setTag(id, rest);
    } else if (eql(u8, sub, "icon")) {
        store.setCustomIcon(id, rest);
    } else if (eql(u8, sub, "folder")) {
        _ = store.createFolder(arg, null, null) orelse return fail(w, "too many folders", .{});
    } else if (eql(u8, sub, "rename-folder")) {
        store.renameFolder(index(id, store.folder_n, w) orelse return, rest);
    } else if (eql(u8, sub, "remove-folder")) {
        store.dissolveFolder(index(id, store.folder_n, w) orelse return);
    } else if (eql(u8, sub, "move")) {
        store.moveAppToFolder(id, rest);
    } else return fail(w, "unknown apps command \"{s}\"", .{sub});
    _ = a;
    store.save();
    w.writeAll("ok\n") catch {};
}

// --- desktop icon positions --------------------------------------------------

fn icons(s: *Shell, sub: []const u8, arg: []const u8, w: *Writer) void {
    if (!eql(u8, sub, "move")) return fail(w, "unknown icons command \"{s}\"", .{sub});
    const sh = s.desk orelse return fail(w, "no desktop", .{});
    var words = std.mem.splitBackwardsScalar(u8, arg, ' ');
    const row = std.fmt.parseInt(u16, words.next() orelse "", 10) catch
        return fail(w, "usage: calicoctl icons move NAME COL ROW", .{});
    const col = std.fmt.parseInt(u16, words.next() orelse "", 10) catch
        return fail(w, "usage: calicoctl icons move NAME COL ROW", .{});
    const name = std.mem.trim(u8, words.rest(), " ");
    for (sh.entries.items) |e| {
        if (!eql(u8, e.name, name)) continue;
        var it = sh.eachDesktop();
        while (it.next()) |d| {
            const out = col >= d.grid.cols or row >= d.grid.rows;
            if (out) return fail(w, "cell out of the grid", .{});
            d.setPosition(name, .{ col, row });
            d.save();
            d.layout();
            d.surface.invalidate();
        }
        w.writeAll("ok\n") catch {};
        return;
    }
    fail(w, "no desktop icon \"{s}\". Run: calicoctl desktop list", .{name});
}

// --- task manager ------------------------------------------------------------

/// Sends "set KEY VALUE" to the open task manager window (calico-taskmgr set).
pub fn taskmgrSet(s: *Shell, arg: []const u8, w: *Writer) void {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const exe = taskmgr.find(&pbuf) orelse return fail(w, "calico-taskmgr is not installed", .{});
    const key, const value = split(arg);
    var arena: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena.deinit();
    const out = proc.runCapture(arena.allocator(), &.{ exe, "set", key, value }, 4096) orelse
        return fail(w, "cannot run calico-taskmgr", .{});
    const closed = "error: the task manager window is not open. Run: calicoctl taskmgr open\n";
    w.writeAll(if (out.len > 0) out else closed) catch {};
}
