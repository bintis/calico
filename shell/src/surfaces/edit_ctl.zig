// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The control socket of the Desktop Studio: the commands "calicoctl edit ..." that
//! select, add, place and align the objects of surfaces/edit_objects.zig, and the
//! lines of "edit state". Each command does the same action as the pointer does,
//! through the same functions. docs/ipc.md and docs/edit-mode.md list the commands.
const std = @import("std");
const config = @import("../core/config.zig");
const ui_mod = @import("../ui/ui.zig");
const widgets_desk = @import("widgets_desk.zig");
const schema = @import("edit_schema.zig");
const ed_mod = @import("editmode.zig");
const obj = @import("edit_objects.zig");
const wopt = @import("widgets/options.zig");

const EditMode = ed_mod.EditMode;
const Config = config.Config;
const Rect = ui_mod.Rect;

pub const Cmd = enum { unknown, ok, failed };

fn fail(w: *std.Io.Writer, msg: []const u8) Cmd {
    w.print("error: {s}\n", .{msg}) catch {};
    return .failed;
}

fn int(tok: ?[]const u8) ?i32 {
    return std.fmt.parseInt(i32, tok orelse return null, 10) catch null;
}

fn zoneOf(tok: ?[]const u8) ?config.BarZone {
    const name = tok orelse return null;
    if (std.mem.eql(u8, name, "float")) return .off;
    const z = std.meta.stringToEnum(config.BarZone, name) orelse return null;
    return if (z == .off) null else z;
}

fn islandArg(cfg: *const Config, tok: ?[]const u8) ?u8 {
    const n = int(tok) orelse return null;
    if (n < 0 or n >= cfg.bar.island_count) return null;
    return @intCast(n);
}

const select_usage =
    "usage: edit select none|all|bar|dock|widget N...|island N...|plugin N...";

/// The commands "calicoctl edit ..." of this file. The reply "ok" comes from
/// the caller.
pub fn command(em: *EditMode, sub: []const u8, rest: []const u8, w: *std.Io.Writer) Cmd {
    const eql = std.mem.eql;
    var it = std.mem.tokenizeScalar(u8, rest, ' ');
    const verbs = [_][]const u8{
        "redo",   "grid",  "set",   "select", "island",
        "widget", "align", "nudge", "remove", "section",
    };
    const known = for (verbs) |v| {
        if (eql(u8, v, sub)) break true;
    } else false;
    if (!known) return .unknown;
    if (!em.isOpen()) return fail(w, "the edit mode is not open");
    const st = &em.obj;
    var next = em.shell.config.current;
    const size = obj.outSize(em);
    if (eql(u8, sub, "redo")) {
        em.redo();
        return .ok;
    } else if (eql(u8, sub, "grid")) {
        const arg = it.next() orelse return fail(w, "usage: edit grid on|off|STEP");
        if (eql(u8, arg, "on") or eql(u8, arg, "off")) {
            st.grid_on = eql(u8, arg, "on");
        } else {
            const n = int(arg) orelse return fail(w, "usage: edit grid on|off|STEP");
            st.grid_step = @intCast(std.math.clamp(n, 4, 128));
            st.grid_on = true;
        }
        _ = obj.redraw(em);
        return .ok;
    } else if (eql(u8, sub, "set")) {
        const path = it.next() orelse return fail(w, "usage: edit set SECTION.KEY VALUE");
        const dot = std.mem.indexOfScalar(u8, path, '.') orelse
            return fail(w, "expected SECTION.KEY");
        if (!schema.hasKey(path[0..dot], path[dot + 1 ..])) return fail(w, "unknown key");
        const value = std.mem.trim(u8, it.rest(), " ");
        var err: config.Error = .{};
        config.apply(&next, path[0..dot], path[dot + 1 ..], value, 0, &err) catch {
            // A word with no quotes is a text value.
            var buf: [256]u8 = undefined;
            const quoted = std.fmt.bufPrint(&buf, "\"{s}\"", .{value}) catch
                return fail(w, "bad value");
            next = em.shell.config.current;
            config.apply(&next, path[0..dot], path[dot + 1 ..], quoted, 0, &err) catch
                return fail(w, "bad value");
        };
        em.applyMut(next, true);
        return .ok;
    } else if (eql(u8, sub, "section")) {
        const name = it.next() orelse return fail(w, "usage: edit section NAME");
        for (schema.sections, 0..) |sec, i| {
            if (!eql(u8, sec.name, name)) continue;
            st.section = @intCast(i);
            em.popover = .all;
            em.pop_vscroll.reset();
            _ = obj.redraw(em);
            return .ok;
        }
        return fail(w, "no section has this name");
    } else if (eql(u8, sub, "select")) {
        const what = it.next() orelse
            return fail(w, select_usage);
        if (eql(u8, what, "none")) {
            st.clear();
            em.selected = null;
            em.popover = .none;
        } else if (eql(u8, what, "all")) {
            obj.selectAll(em);
        } else if (eql(u8, what, "bar")) {
            obj.pickMain(em, .bar);
        } else if (eql(u8, what, "dock")) {
            obj.pickMain(em, .dock);
        } else if (eql(u8, what, "widget")) {
            const n = int(it.next()) orelse return fail(w, "expected a widget index");
            if (n < 0 or n >= next.widgetList().n) return fail(w, "no widget has this index");
            em.selected = @intCast(n);
            obj.pickWidget(em, @intCast(n), true);
            // More indexes add widgets to the selection.
            while (int(it.next())) |more| {
                if (more < 0 or more >= next.widgetList().n) continue;
                st.widgets |= @intCast(obj.bit(@intCast(more)));
            }
            obj.captureOrig(em);
        } else if (eql(u8, what, "plugin")) {
            const n = int(it.next()) orelse return fail(w, "expected a plugin index");
            const pls = &em.shell.plugins;
            if (n < 0 or n >= pls.n or !pls.items[@intCast(n)].isWidget()) {
                return fail(w, "no plugin widget has this index");
            }
            obj.pickPlugin(em, @intCast(n), true);
            // More indexes add plugin widgets to the selection.
            while (int(it.next())) |more| {
                if (more < 0 or more >= pls.n or !pls.items[@intCast(more)].isWidget()) continue;
                st.plugins |= @intCast(obj.bit(@intCast(more)));
            }
            obj.captureOrig(em);
        } else if (eql(u8, what, "island")) {
            const isl_i = islandArg(&next, it.next()) orelse
                return fail(w, "no island has this index");
            obj.pickIsland(em, isl_i);
            // More indexes add islands to the selection.
            while (islandArg(&next, it.next())) |more| st.islands |= obj.bit(more);
            obj.captureOrig(em);
        } else return fail(w, select_usage);
        _ = obj.redraw(em);
        return .ok;
    } else if (eql(u8, sub, "island")) {
        const usage = "usage: edit island add ZONE [X Y] | remove N | place N X Y [H] | " ++
            "zone N ZONE | " ++
            "slot N KIND [ARG] | accent N on|off (ZONE: float, left, center, right)";
        const verb = it.next() orelse return fail(w, usage);
        if (eql(u8, verb, "add")) {
            const zone = zoneOf(it.next()) orelse return fail(w, usage);
            const x = int(it.next());
            const y = int(it.next());
            const at: ?[2]i32 = if (x != null and y != null) .{ x.?, y.? } else null;
            const idx = if (zone == .off) obj.addFloat(em, &next, at) else blk: {
                next.bar.ensureCustom(next.barBeside());
                break :blk next.bar.addIsland(zone, false, "");
            };
            const new = idx orelse return fail(w, "the layout has no room for one more island");
            em.applyMut(next, true);
            w.print("island {d}\n", .{new}) catch {};
            return .ok;
        }
        const idx = islandArg(&next, it.next()) orelse return fail(w, "no island has this index");
        if (eql(u8, verb, "remove")) {
            next.bar.removeIsland(idx);
            st.clear();
        } else if (eql(u8, verb, "place")) {
            const x = int(it.next()) orelse return fail(w, usage);
            const y = int(it.next()) orelse return fail(w, usage);
            next.bar.islands_def[idx].zone = .off;
            obj.placeIsland(&next, idx, .{ .x = @floatFromInt(x), .y = @floatFromInt(y) }, size);
            if (int(it.next())) |h| {
                next.bar.islands_def[idx].h = @intCast(std.math.clamp(h, 0, config.max_island_h));
            }
        } else if (eql(u8, verb, "zone")) {
            obj.setZone(&next, idx, zoneOf(it.next()) orelse return fail(w, usage));
        } else if (eql(u8, verb, "slot")) {
            const kind_name = it.next() orelse return fail(w, usage);
            const kind = std.meta.stringToEnum(config.AppletKind, kind_name) orelse
                return fail(w, "unknown applet kind");
            if (next.bar.addSlot(idx, kind, it.next() orelse "") == null) {
                return fail(w, "the layout has no room for one more applet");
            }
        } else if (eql(u8, verb, "accent")) {
            const arg = it.next() orelse return fail(w, usage);
            next.bar.islands_def[idx].accent = eql(u8, arg, "on");
        } else return fail(w, usage);
        em.applyMut(next, true);
        return .ok;
    } else if (eql(u8, sub, "widget")) {
        const usage = "usage: edit widget place N X Y [W H]";
        const verb = it.next() orelse return fail(w, usage);
        if (!eql(u8, verb, "place")) return fail(w, usage);
        const n = int(it.next()) orelse return fail(w, usage);
        const wl = wopt.list(&next);
        if (n < 0 or n >= wl.n) return fail(w, "no widget has this index");
        const wi: usize = @intCast(n);
        const x = int(it.next()) orelse return fail(w, usage);
        const y = int(it.next()) orelse return fail(w, usage);
        const item = &wl.items[wi];
        const mins = widgets_desk.minSize(item.kind);
        if (int(it.next())) |nw| item.w = @intFromFloat(@max(mins[0], @as(f32, @floatFromInt(nw))));
        if (int(it.next())) |nh| item.h = @intFromFloat(@max(mins[1], @as(f32, @floatFromInt(nh))));
        var r = obj.widgetRect(&next, wi, size);
        r.x = @floatFromInt(x);
        r.y = @floatFromInt(y);
        obj.placeWidget(&next, wi, r, size);
        em.applyMut(next, true);
        return .ok;
    } else if (eql(u8, sub, "align")) {
        const modes = [_][]const u8{
            "left",   "center", "right",        "top",
            "middle", "bottom", "distribute-h", "distribute-v",
        };
        const usage = "usage: edit align left|center|right|top|middle|bottom|" ++
            "distribute-h|distribute-v";
        const arg = it.next() orelse return fail(w, usage);
        const mode = for (modes, 0..) |m, i| {
            if (eql(u8, m, arg)) break i;
        } else return fail(w, "unknown align mode");
        if (!obj.alignSel(em, &next, @intCast(mode)))
            return fail(w, "the selection has too few items");
        em.applyMut(next, true);
        return .ok;
    } else if (eql(u8, sub, "nudge")) {
        const dx = int(it.next()) orelse return fail(w, "usage: edit nudge DX DY");
        const dy = int(it.next()) orelse return fail(w, "usage: edit nudge DX DY");
        if (obj.count(em) == 0) return fail(w, "nothing is selected");
        obj.nudge(em, &next, .{ @floatFromInt(dx), @floatFromInt(dy) });
        em.applyMut(next, true);
        return .ok;
    } else {
        if (!obj.removeSel(em, &next)) return fail(w, "nothing is selected");
        em.applyMut(next, true);
        return .ok;
    }
}

/// The second part of the "edit state" reply: the selection, the grid and the
/// islands of the layout.
pub fn writeState(em: *const EditMode, w: *std.Io.Writer) void {
    const cfg = &em.shell.config.current;
    const st = &em.obj;
    const can_redo = if (em.hist) |h| h.cur + 1 < h.len else false;
    const layout = if (cfg.bar.custom_layout) "user" else "preset";
    const fmt = "edit redo={} layout={s} grid={s} grid_step={d} selected={d} main={s} " ++
        "plugins_mask={d} widgets_mask={d} islands_mask={d}\n";
    w.print(fmt, .{
        can_redo,     layout,        if (st.grid_on) "on" else "off",
        st.grid_step, obj.count(em), @tagName(st.main),
        st.plugins,   obj.wMask(em), obj.iMask(em),
    }) catch {};
    const size = obj.outSize(em);
    const strip = obj.barStrip(em, size);
    for (cfg.bar.islands_def[0..cfg.bar.island_count], 0..) |*isl, i| {
        const zone = if (isl.floating()) "float" else @tagName(isl.zone);
        // An island in the bar: the bounds of its applets on the output.
        var r = obj.islandRect(em, cfg, i);
        if (!isl.floating()) {
            const docked: ?Rect = if (strip) |sr| obj.dockedRect(em, cfg, i, sr) else null;
            r = docked orelse .{};
        }
        const row_fmt = "island {d} zone={s} x={d:.0} y={d:.0} h={d:.0} w={d:.0} " ++
            "accent={} applets={d}\n";
        const n = obj.slotCount(cfg, i);
        w.print(row_fmt, .{ i, zone, r.x, r.y, r.h, r.w, isl.accent, n }) catch {};
    }
}
