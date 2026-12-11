// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Drawing routines for the Alt+Tab window switcher (Grid, 3D Cascade, Cover Flow).
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const zui = @import("zui");
const theme = @import("../theme.zig");
const config_mod = @import("../core/config.zig");
const ui_mod = @import("../ui/ui.zig");
const wallpaper = @import("../services/wallpaper.zig");
const flip = @import("flip.zig");
const sw_mod = @import("switcher.zig");

const Switcher = sw_mod.Switcher;
const Entry = sw_mod.Entry;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

const open_ms: f32 = 200;
const dying_ms: f32 = 200;
const dim_alpha_max: f32 = 0.58;

const tag_root = ui_mod.tag("switcher.root", 0);
const tag_dim = ui_mod.tag("switcher.dim", 0);
const tag_select = ui_mod.tag("switcher.select", 0);
const tag_glow = ui_mod.tag("switcher.glow", 0);

const Instance = struct { index: usize, offset: f32, ghost: bool };

const PreparedCard = struct {
    cols: []flip.Column,
    rest_q: [4][2]f32,
    q: [4][2]f32,
    lk: flip.Look,
    lift_y: f32,
    fade_k: f32,
};

pub fn toMs(ns: u64) f32 {
    return @as(f32, @floatFromInt(ns)) / std.time.ns_per_ms;
}

fn thumbKey(ui: *Ui, address: []const u8, slot: u1) []const u8 {
    return ui.fmt("thumb:{s}#{d}", .{ address, slot });
}

fn syncThumb(sw: *Switcher, ui: *Ui, e: *Entry) void {
    const cap = &sw.shell.capture;
    // A card with no thumbnail uses the cached one while the fresh capture loads.
    const new = e.shown == null and e.pending == null;
    if (cap.take(e.address) orelse if (new) cap.cached(e.address) else null) |t| {
        const slot: u1 = if (e.shown) |s| s ^ 1 else 0;
        const key = thumbKey(ui, e.address, slot);
        if (t.pixels) |px| {
            ui.canvas.atlas.picture(key, .{
                .format = .rgba8,
                .width = t.width,
                .height = t.height,
                .bytes = px,
            }) catch {};
        }
        if (ui.canvas.atlas.pictureSize(key) != null) {
            e.pending = slot;
            e.pending_size = .{ t.width, t.height };
        }
        cap.done(t);
    }
    if (e.pending) |p| {
        if (ui.canvas.pictureUse(thumbKey(ui, e.address, p)) != null) {
            e.shown = p;
            e.size = e.pending_size;
            e.pending = null;
        } else ui.retry = true;
    }
}

fn fitRect(box: Rect, size: [2]u32) Rect {
    const w: f32 = @floatFromInt(@max(1, size[0]));
    const h: f32 = @floatFromInt(@max(1, size[1]));
    const k = @min(box.w / w, box.h / h);
    return ui_mod.centered(box, w * k, h * k);
}

pub fn build(sw: *Switcher, ui: *Ui) void {
    sw.rects = @splat(.{});
    sw.quads = @splat(null);
    sw.rest_quads = @splat(null);
    switch (sw.style) {
        .grid => buildGrid(sw, ui),
        .niri => buildNiri(sw, ui),
        .umbriel => buildUmbriel(sw, ui),
        .flip, .cover_flow => buildFlip(sw, ui),
    }
}

fn drawPanelHeader(sw: *Switcher, ui: *Ui, panel: Rect) void {
    ui.glass(panel, .l3, theme.r_xl);
    const title_row: Rect = .{
        .x = panel.x + sw_mod.pad + 4,
        .y = panel.y + sw_mod.pad - 4,
        .w = panel.w - 2 * sw_mod.pad - 8,
        .h = sw_mod.title_h - 8,
    };
    if (sw.filter_len > 0) {
        const q = sw.filter_buf[0..sw.filter_len];
        const header = if (sw.active_n == 0)
            i18n.fmt(ui, "surfaces.switcher.search_none", .{q})
        else blk: {
            const raw = if (sw.selected < sw.n) sw.entries[sw.selected].title else "";
            const t = if (raw.len > 0) raw else i18n.t("surfaces.switcher.untitled");
            break :blk i18n.fmt(ui, "surfaces.switcher.search_title", .{ t, q, sw.active_n });
        };
        const col = if (sw.active_n == 0) theme.text_secondary else theme.text_primary;
        ui.fitted(title_row, header, theme.title3, col, .medium, .center);
    } else {
        const title = if (sw.selected < sw.n) sw.entries[sw.selected].title else "";
        const txt = if (title.len > 0) title else i18n.t("surfaces.switcher.untitled");
        ui.fitted(title_row, txt, theme.title3, theme.text_primary, .medium, .center);
    }
}

fn buildGrid(sw: *Switcher, ui: *Ui) void {
    const panel = sw.panelRect();
    ui.push(tag_root, .{});
    defer ui.pop();
    drawPanelHeader(sw, ui, panel);
    if (sw.active_n == 0) {
        ui.fitted(
            sw.cardRect(0),
            i18n.t("surfaces.switcher.no_match"),
            theme.body,
            theme.text_secondary,
            .regular,
            .center,
        );
        return;
    }
    if (sw.activePosOf(sw.selected)) |sel_pos| if (sel_pos < sw.grid.n) {
        const r = sw.cardRect(sel_pos);
        const ease = ui_mod.glide();
        ui.scene.item(tag_glow, .{ .shadow = .{
            .rect = r,
            .radii = @splat(theme.r_m),
            .shadow = .{
                .color = theme.rgb(0xBFE3FF, 0.30),
                .offset = .{ 0, 0 },
                .blur = 18,
                .spread = 0,
            },
            .ease = ease,
        } });
        ui.scene.item(tag_select, .{ .box = .{
            .rect = r,
            .radii = @splat(theme.r_m),
            .fill = .{ .color = theme.rgb(0xFFFFFF, 0.16) },
            .edge = .{ .color = theme.rgb(0xFFFFFF, 0.62), .width = 1 },
            .ease = ease,
        } });
    };
    for (sw.active_idx[0..sw.active_n], 0..) |entry_i, pos| {
        if (pos >= sw.grid.n) break;
        const e = &sw.entries[entry_i];
        const cell = sw.cardRect(pos);
        sw.rects[entry_i] = cell;
        ui.hit(cell, sw_mod.id_card + @as(u32, @intCast(pos)));
        const box = ui_mod.inset(cell, sw_mod.cell_pad);
        switch (e.kind) {
            .desktop => drawDesktop(sw, ui, box),
            .window => drawWindow(sw, ui, e, box),
        }
    }
}

fn drawSelHighlight(ui: *Ui, r: Rect, rad: f32) void {
    const ease = ui_mod.glide();
    ui.scene.item(tag_glow, .{ .shadow = .{
        .rect = r,
        .radii = @splat(rad),
        .shadow = .{
            .color = theme.alpha(theme.accent, 0.34),
            .offset = .{ 0, 0 },
            .blur = 18,
            .spread = 0,
        },
        .ease = ease,
    } });
    ui.scene.item(tag_select, .{ .box = .{
        .rect = r,
        .radii = @splat(rad),
        .fill = .{ .color = theme.rgb(0xFFFFFF, 0.14) },
        .edge = .{ .color = theme.alpha(theme.accent, 0.85), .width = 1.5 },
        .ease = ease,
    } });
}

fn buildNiri(sw: *Switcher, ui: *Ui) void {
    const panel = sw.panelRect();
    ui.push(tag_root, .{});
    defer ui.pop();
    drawPanelHeader(sw, ui, panel);
    if (sw.active_n == 0) {
        ui.fitted(
            ui_mod.inset(panel, sw_mod.pad),
            i18n.t("surfaces.switcher.no_match"),
            theme.body,
            theme.text_secondary,
            .regular,
            .center,
        );
        return;
    }
    const card_w: f32 = 224;
    const gap: f32 = 12;
    const inner_w = panel.w - 2 * sw_mod.pad;
    const fit = @as(usize, @intFromFloat(@floor((inner_w + gap) / (card_w + gap))));
    const vis_max = @max(@as(usize, 1), fit);
    const vis = @min(sw.active_n, vis_max);
    const sel_pos = sw.activePosOf(sw.selected) orelse 0;
    const first = if (sw.active_n <= vis)
        0
    else
        @min(sel_pos -| (vis / 2), sw.active_n - vis);
    const total_w = @as(f32, @floatFromInt(vis)) * card_w + @as(f32, @floatFromInt(vis - 1)) * gap;
    const x0 = panel.x + (panel.w - total_w) / 2;
    const y0 = panel.y + sw_mod.pad + sw_mod.title_h;
    const card_h: f32 = 176;
    if (sel_pos >= first and sel_pos < first + vis) {
        const sr: Rect = .{
            .x = x0 + @as(f32, @floatFromInt(sel_pos - first)) * (card_w + gap),
            .y = y0,
            .w = card_w,
            .h = card_h,
        };
        drawSelHighlight(ui, sr, theme.r_l);
    }
    for (0..vis) |k| {
        const pos = first + k;
        const entry_i = sw.active_idx[pos];
        const e = &sw.entries[entry_i];
        const cell: Rect = .{
            .x = x0 + @as(f32, @floatFromInt(k)) * (card_w + gap),
            .y = y0,
            .w = card_w,
            .h = card_h,
        };
        sw.rects[entry_i] = cell;
        ui.hit(cell, sw_mod.id_card + @as(u32, @intCast(pos)));
        const thumb_box: Rect = .{ .x = cell.x + 10, .y = cell.y + 10, .w = cell.w - 20, .h = 132 };
        switch (e.kind) {
            .desktop => drawDesktop(sw, ui, thumb_box),
            .window => drawWindow(sw, ui, e, thumb_box),
        }
        const foot: Rect = .{ .x = cell.x + 12, .y = cell.y + 148, .w = cell.w - 24, .h = 20 };
        const ws = e.workspace;
        const tag = if (e.kind == .desktop)
            i18n.t("surfaces.switcher.desktop")
        else if (ws.len > 0)
            ui.fmt("WS {s} · {s}", .{ ws, e.title })
        else
            e.title;
        ui.fitted(foot, tag, theme.caption, theme.text_secondary, .medium, .center);
    }
}

fn buildUmbriel(sw: *Switcher, ui: *Ui) void {
    const panel = sw.panelRect();
    ui.push(tag_root, .{});
    defer ui.pop();
    ui.glass(panel, .l3, theme.r_xl);
    if (sw.active_n == 0) {
        ui.fitted(
            ui_mod.inset(panel, sw_mod.pad),
            i18n.t("surfaces.switcher.no_match"),
            theme.body,
            theme.text_secondary,
            .regular,
            .center,
        );
        return;
    }
    const inner = ui_mod.inset(panel, sw_mod.pad);
    const left_w = @floor(inner.w * 0.54);
    const right_x = inner.x + left_w + 16;
    const right_w = inner.w - left_w - 16;
    const prev_box: Rect = .{ .x = inner.x, .y = inner.y + 6, .w = left_w, .h = inner.h - 46 };
    const sel_idx = sw.selected;
    if (sel_idx < sw.n) {
        const ep = &sw.entries[sel_idx];
        switch (ep.kind) {
            .desktop => drawDesktop(sw, ui, prev_box),
            .window => drawWindow(sw, ui, ep, prev_box),
        }
        const title_r: Rect = .{ .x = inner.x, .y = inner.y + inner.h - 32, .w = left_w, .h = 24 };
        const txt = if (ep.title.len > 0) ep.title else i18n.t("surfaces.switcher.untitled");
        ui.fitted(title_r, txt, theme.title3, theme.text_primary, .medium, .center);
    }
    ui.box(0, .{ .x = right_x - 8, .y = inner.y + 6, .w = 1, .h = inner.h - 12 }, 0, theme.outline);
    const row_h: f32 = 42;
    const vis_max = @max(@as(usize, 1), @as(usize, @intFromFloat(@floor(inner.h / row_h))));
    const vis = @min(sw.active_n, vis_max);
    const sel_pos = sw.activePosOf(sw.selected) orelse 0;
    const first = if (sw.active_n <= vis)
        0
    else
        @min(sel_pos -| (vis / 2), sw.active_n - vis);
    for (0..vis) |k| {
        const pos = first + k;
        const entry_i = sw.active_idx[pos];
        const e = &sw.entries[entry_i];
        const row_r: Rect = .{
            .x = right_x,
            .y = inner.y + @as(f32, @floatFromInt(k)) * row_h,
            .w = right_w,
            .h = row_h - 4,
        };
        sw.rects[entry_i] = row_r;
        ui.hit(row_r, sw_mod.id_card + @as(u32, @intCast(pos)));
        if (entry_i == sw.selected) {
            drawSelHighlight(ui, row_r, theme.r_m);
        } else if (ui.hover == sw_mod.id_card + @as(u32, @intCast(pos))) {
            ui.box(0, row_r, theme.r_m, theme.hover);
        }
        const app = sw.shell.apps.forClass(e.class);
        const icon_name = if (app) |a| (if (a.icon.len > 0) a.icon else e.class) else e.class;
        const ic: Rect = .{ .x = row_r.x + 8, .y = row_r.y + (row_r.h - 22) / 2, .w = 22, .h = 22 };
        if (e.kind == .desktop) {
            ui.icon(ic, .monitor, theme.text_primary);
        } else {
            sw.shell.icons.draw(ui, icon_name, ic, if (app) |a| a.name else e.class);
        }
        const lr: Rect = .{ .x = ic.x + 30, .y = row_r.y, .w = row_r.w - 42, .h = row_r.h };
        const label = if (e.kind == .desktop)
            i18n.t("surfaces.switcher.desktop")
        else if (e.title.len > 0)
            e.title
        else
            e.class;
        ui.fitted(lr, label, theme.body, theme.text_primary, .medium, .start);
    }
}

fn drawWindow(sw: *Switcher, ui: *Ui, e: *Entry, box: Rect) void {
    const sh = sw.shell;
    syncThumb(sw, ui, e);
    const app = sh.apps.forClass(e.class);
    const icon_name = if (app) |a| (if (a.icon.len > 0) a.icon else e.class) else e.class;
    const label = if (app) |a| a.name else e.class;
    const alpha: f32 = if (e.minimized) 0.8 else 1;
    if (e.shown) |slot| {
        const key = thumbKey(ui, e.address, slot);
        if (ui.canvas.pictureUse(key) != null) {
            const r = fitRect(box, e.size);
            ui.shadow(r, 4, theme.rgb(0, 0.40), 10, 3);
            ui.scene.item(0, .{ .picture = .{
                .key = key,
                .rect = r,
                .fit = .fill,
                .radii = @splat(4),
                .alpha = alpha,
            } });
            ui.boxEdge(0, r, 4, theme.rgb(0, 0), theme.rgb(0xFFFFFF, 0.14));
            const badge: Rect = .{ .x = r.x - 4, .y = r.y + r.h - 30, .w = 34, .h = 34 };
            ui.shadow(badge, 8, theme.rgb(0, 0.45), 8, 2);
            sh.icons.draw(ui, icon_name, badge, label);
            return;
        }
        ui.retry = true;
    }
    ui.boxEdge(0, box, 6, theme.rgb(0, 0.22), theme.rgb(0xFFFFFF, 0.08));
    sh.icons.draw(ui, icon_name, ui_mod.centered(box, 56, 56), label);
    if (e.minimized) {
        const mr: Rect = .{ .x = box.x, .y = box.y + box.h - 22, .w = box.w, .h = 18 };
        ui.fitted(
            mr,
            i18n.t("surfaces.switcher.minimized"),
            theme.caption,
            theme.text_secondary,
            .regular,
            .center,
        );
    }
}

fn drawDesktop(sw: *Switcher, ui: *Ui, box: Rect) void {
    if (!sw.desk_pic_tried) {
        sw.desk_pic_tried = true;
        if (wallpaper.readThumb(sw.shell.gpa)) |img| {
            defer img.deinit(sw.shell.gpa);
            ui.canvas.atlas.picture("sw:desk", .{
                .format = .rgba8,
                .width = img.width,
                .height = img.height,
                .bytes = img.pixels,
            }) catch {};
            sw.desk_pic_ready = ui.canvas.atlas.pictureSize("sw:desk") != null;
        }
    }
    const r = ui_mod.centered(box, box.h * 16 / 10, box.h);
    ui.shadow(r, 4, theme.rgb(0, 0.40), 10, 3);
    if (sw.desk_pic_ready and ui.canvas.pictureUse("sw:desk") != null) {
        ui.scene.item(0, .{ .picture = .{
            .key = "sw:desk",
            .rect = r,
            .fit = .cover,
            .radii = @splat(4),
        } });
    } else {
        if (sw.desk_pic_ready) ui.retry = true;
        if (sw.wall_color) |rgb| {
            ui.box(0, r, 4, .{ rgb[0], rgb[1], rgb[2], 1 });
        } else {
            ui.gradient(r, 4, 160, &.{
                .{ .color = theme.rgb(0x1E4C8F, 1), .position = 0 },
                .{ .color = theme.rgb(0x3D7CC9, 1), .position = 0.55 },
                .{ .color = theme.rgb(0x7FB6E6, 1), .position = 1 },
            });
        }
    }
    ui.boxEdge(0, r, 4, theme.rgb(0, 0), theme.rgb(0xFFFFFF, 0.22));
    ui.box(0, .{ .x = r.x, .y = r.y + r.h - 14, .w = r.w, .h = 14 }, 0, theme.rgb(0x0B101A, 0.48));
    ui.icon(ui_mod.centered(r, 30, 30), .monitor, theme.rgb(0xFFFFFF, 0.88));
}

fn prepareCard(
    sw: *const Switcher,
    st: flip.Stage,
    it: Instance,
    opened: f32,
    ck: f32,
    fly: bool,
    buf: *[flip.max_strips + 1]flip.Column,
) ?PreparedCard {
    const e = sw.entries[it.index];
    const use_morph = sw.shell.config.current.switcher.morph and config_mod.animOn();
    const m_eased = flip.easeOut(sw.morph);
    var lk = flip.lookFor(st, it.offset, sw.active_n);
    if (!use_morph and opened < 1 and st.preset == .cascade and it.offset < 0 and !it.ghost) {
        return null;
    }
    const lift_y: f32 = if (!it.ghost and !fly and sw.closing == null and sw.morph >= 0.99)
        sw.hover_state.liftFor(it.index)
    else
        0.0;
    const cols = st.columnsFor(it.offset, sw.shape(st, e), 0, buf);
    const rest_q = flip.corners(cols);
    if (lift_y != 0) for (cols) |*col| {
        col.top -= lift_y;
        col.bot -= lift_y;
    };

    var fade_k: f32 = ck;
    if (use_morph) {
        if (fly) {
            const k = 1.0 - m_eased;
            flip.toward(cols, sw.closing.?.target, k);
            lk = .{ .alpha = 1.0, .tone = lk.tone + (1.0 - lk.tone) * k };
            fade_k = k;
        } else if (sw.closing != null) {
            const k = 1.0 - m_eased;
            // The desktop card only fades. Its origin is the full output, so a
            // move toward it would cover all window cards with one large box.
            if (e.kind == .window) flip.toward(cols, e.origin_rect, k * 0.65);
            lk.alpha *= m_eased;
            fade_k = k;
        } else if (sw.morph < 1.0) {
            if (e.kind == .window) flip.toward(cols, e.origin_rect, 1.0 - m_eased);
            lk.alpha *= std.math.clamp(m_eased * 1.4, 0.0, 1.0);
            fade_k = 0;
        } else fade_k = 0;
    } else {
        lk.alpha *= opened;
        if (fly) {
            flip.toward(cols, sw.closing.?.target, ck);
            lk = .{ .alpha = 1.0, .tone = lk.tone + (1.0 - lk.tone) * ck };
        } else if (sw.closing != null) lk.alpha *= 1.0 - ck;
    }
    if (lk.alpha < 0.01) return null;
    return .{
        .cols = cols,
        .rest_q = rest_q,
        .q = flip.corners(cols),
        .lk = lk,
        .lift_y = lift_y,
        .fade_k = fade_k,
    };
}

fn buildFlip(sw: *Switcher, ui: *Ui) void {
    const now = ui.now_ns;
    const dt = sw.advance(now);
    if (ui.width > 0 and ui.height > 0) sw.out_size = .{ ui.width, ui.height };
    const settled = @abs(sw.spring.p - sw.spring.target) < 0.04;
    if (sw.spin_commit and sw.closing == null and !sw.fling.active and settled) {
        sw.spin_commit = false;
        sw.commit();
    }

    const use_morph = sw.shell.config.current.switcher.morph and config_mod.animOn();
    const opened: f32 = if (!config_mod.animOn()) 1.0 else flip.easeOut(
        toMs(now -| sw.open_ns) / open_ms,
    );
    const ck: f32 = if (sw.closing) |cl| flip.easeOut(toMs(now -| cl.start) / cl.ms) else 0;
    const backdrop_alpha: f32 = if (use_morph) flip.easeOut(sw.morph) else opened * (1.0 - ck);

    ui.push(tag_dim, .{});
    ui.box(0, ui.bounds(), 0, theme.rgb(0x0A0D14, dim_alpha_max * backdrop_alpha));
    ui.hit(ui.bounds(), sw_mod.id_background);
    ui.pop();

    const stack_moving = !sw.spring.settled() or sw.fling.active or sw.dragging or
        sw.right_drag or sw.closing != null or sw.morph_dir != 0;
    const want_lift = sw.shell.config.current.switcher.hover_lift and config_mod.animOn();
    sw.hover_animating = sw.hover_state.advance(dt, sw.hover_target, stack_moving, want_lift);

    const active_n = sw.active_n;
    var deferred = false;
    if (active_n > 0) {
        const st = sw.stage();
        var list: [2 * sw_mod.max_entries]Instance = undefined;
        var count: usize = 0;
        const nf: f32 = @floatFromInt(active_n);
        for (sw.active_idx[0..active_n], 0..) |entry_i, k| {
            const off = sw.offsetForActive(k, sw.spring.p);
            sw.offsets[entry_i] = off;
            if (sw.style == .cover_flow) {
                if (@abs(off) < 5.0) {
                    list[count] = .{ .index = entry_i, .offset = off, .ghost = false };
                    count += 1;
                }
                if (active_n >= 9 and off > 0 and off - nf > -5.0) {
                    list[count] = .{ .index = entry_i, .offset = off - nf, .ghost = true };
                    count += 1;
                }
            } else {
                if (off < flip.visible) {
                    list[count] = .{ .index = entry_i, .offset = off, .ghost = false };
                    count += 1;
                }
                if (off < 0 and off + nf < flip.visible) {
                    list[count] = .{ .index = entry_i, .offset = off + nf, .ghost = true };
                    count += 1;
                }
            }
        }
        if (sw.style == .cover_flow) {
            std.mem.sort(Instance, list[0..count], {}, struct {
                fn deeper(_: void, a: Instance, b: Instance) bool {
                    const da = @abs(a.offset);
                    const db = @abs(b.offset);
                    return if (@abs(da - db) > 1e-4) da > db else a.offset > b.offset;
                }
            }.deeper);
        } else {
            std.mem.sort(Instance, list[0..count], {}, struct {
                fn deeper(_: void, a: Instance, b: Instance) bool {
                    return a.offset > b.offset;
                }
            }.deeper);
        }

        var uploads: usize = 0;
        if (sw.selected < sw.n and sw.entries[sw.selected].kind == .window) {
            const st_sel = sw_mod.syncPage(
                sw,
                ui,
                &sw.entries[sw.selected],
                sw.selected,
                true,
            );
            if (st_sel == .uploaded) uploads += 1;
        }
        for (list[0..count]) |it| {
            if (it.ghost or it.index == sw.selected) continue;
            if (sw.entries[it.index].kind != .window) continue;
            const allow = !stack_moving or uploads < 1;
            switch (sw_mod.syncPage(sw, ui, &sw.entries[it.index], it.index, allow)) {
                .uploaded => uploads += 1,
                .deferred => deferred = true,
                .none => {},
            }
        }

        // Only Cover Flow has a floor. Flip 3D cards float at different heights,
        // so a mirror under each card shows as a stray block.
        if (sw.shell.config.current.switcher.reflections and st.preset == .cover_flow) {
            const refl_gate: f32 = if (use_morph) flip.easeOut(sw.morph) else opened * (1.0 - ck);
            if (refl_gate > 0.02) {
                for (list[0..count]) |it| {
                    if (sw.closing) |cl| if (cl.index == it.index and !it.ghost) continue;
                    drawFlipItem(sw, ui, st, it, opened, ck, false, refl_gate);
                }
            }
        }

        var flying: ?Instance = null;
        for (list[0..count]) |it| {
            if (sw.closing) |cl| if (cl.index == it.index and !it.ghost) {
                flying = it;
                continue;
            };
            drawFlipItem(sw, ui, st, it, opened, ck, false, null);
        }
        drawDyingCards(sw, ui, now);
        if (flying) |it| drawFlipItem(sw, ui, st, it, 1, ck, true, null);

        if (sw.closing == null and sw.selected < sw.n) {
            drawCaption(sw, ui, sw.entries[sw.selected], dt, backdrop_alpha);
        } else sw.label_animating = false;
    } else {
        drawDyingCards(sw, ui, now);
        sw.label_animating = false;
    }

    if (sw.filter_len > 0 and sw.closing == null) drawSearchPill(sw, ui, backdrop_alpha);
    if (sw.moving(now) or deferred) ui.retry = true;
}

fn drawFlipItem(
    sw: *Switcher,
    ui: *Ui,
    st: flip.Stage,
    it: Instance,
    opened: f32,
    ck: f32,
    fly: bool,
    refl_gate: ?f32,
) void {
    var buf: [flip.max_strips + 1]flip.Column = undefined;
    const prep = prepareCard(sw, st, it, opened, ck, fly, &buf) orelse return;
    const e = &sw.entries[it.index];
    // A window card without its thumbnail stays hidden while the switcher
    // opens or while its capture is on the way. The card comes in when the
    // thumbnail arrives. The app icon placeholder shows only for a window
    // with no capture (a failed capture).
    if (e.kind == .window and !e.hasPages()) {
        const use_morph = sw.shell.config.current.switcher.morph and config_mod.animOn();
        const opening = sw.closing == null and (if (use_morph) sw.morph < 1.0 else opened < 1.0);
        const cap = &sw.shell.capture;
        if (opening or cap.busy(e.address) or cap.take(e.address) != null) return;
    }
    const is_refl = refl_gate != null;
    const alpha = if (refl_gate) |g| prep.lk.alpha * g else prep.lk.alpha;
    if (is_refl and alpha < 0.01) return;
    if (!is_refl and (!fly or prep.fade_k < 0.9)) {
        flip.shadowCols(ui, prep.cols, prep.lk.alpha * (1.0 - prep.fade_k));
    }
    const misc = sw_mod.miscPage(sw, ui);
    if (e.kind == .window and e.hasPages()) {
        if (e.page_cols > 1 or e.page_rows > 1) {
            if (is_refl) {
                flip.drawReflectionTiled(
                    ui,
                    e.pages,
                    e.page_cols,
                    e.page_rows,
                    e.page_size,
                    e.page_tile,
                    prep.cols,
                    alpha,
                    prep.lk.tone,
                    prep.lift_y,
                );
            } else {
                flip.drawStripsTiled(
                    ui,
                    e.pages,
                    e.page_cols,
                    e.page_rows,
                    e.page_size,
                    e.page_tile,
                    prep.cols,
                    alpha,
                    prep.lk.tone,
                );
            }
        } else if (e.pages[0]) |pg| {
            const ar = e.atlas_rect;
            if (is_refl) {
                flip.drawReflection(ui, pg, ar, prep.cols, alpha, prep.lk.tone, prep.lift_y);
            } else {
                flip.drawStrips(ui, pg, ar, prep.cols, alpha, prep.lk.tone);
            }
        }
    } else if (misc) |pg| {
        const src: Rect = if (e.kind == .desktop)
            .{ .w = @floatFromInt(sw.desk_tex_size[0]), .h = @floatFromInt(sw.desk_tex_size[1]) }
        else
            .{ .x = 1, .y = sw_mod.placeholder_y + 1, .w = 6, .h = 6 };
        if (is_refl) {
            flip.drawReflection(ui, pg, src, prep.cols, alpha, prep.lk.tone, prep.lift_y);
        } else {
            flip.drawStrips(ui, pg, src, prep.cols, alpha, prep.lk.tone);
            if (e.kind == .window) {
                const app = sw.shell.apps.forClass(e.class);
                const ico = if (app) |a| (if (a.icon.len > 0) a.icon else e.class) else e.class;
                const b = flip.boundsOf(prep.q);
                const side = @min(b.w, b.h) * 0.3;
                ui.push(0, .{ .alpha = alpha, .tone = .{ 1, prep.lk.tone } });
                const nm = if (app) |a| a.name else e.class;
                sw.shell.icons.draw(ui, ico, ui_mod.centered(b, side, side), nm);
                ui.pop();
            }
        }
    }
    if (is_refl) return;
    flip.outline(ui, prep.q, prep.lk.alpha * (1.0 - prep.fade_k * 0.7));
    if (!it.ghost and !fly and (st.preset == .cover_flow or it.offset > -0.5)) {
        sw.rest_quads[it.index] = prep.rest_q;
        sw.quads[it.index] = prep.q;
        sw.rects[it.index] = flip.boundsOf(prep.q);
    }
}

fn drawDyingCards(sw: *const Switcher, ui: *Ui, now: u64) void {
    for (sw.dying[0..sw.dying_n]) |dc| {
        const u = std.math.clamp(toMs(now -| dc.start_ns) / dying_ms, 0.0, 1.0);
        const e = flip.easeOut(u);
        const alpha = 1.0 - e;
        if (alpha < 0.01) continue;
        const drop = 160.0 * e;
        var q = dc.quad;
        for (&q) |*pt| pt[1] += drop;
        const cols = [2]flip.Column{
            .{ .x = q[0][0], .top = q[0][1], .bot = q[3][1] },
            .{ .x = q[1][0], .top = q[1][1], .bot = q[2][1] },
        };
        const w = @max(1.0, @abs(cols[1].x - cols[0].x));
        const h = @max(1.0, ((cols[0].bot - cols[0].top) + (cols[1].bot - cols[1].top)) * 0.5);
        ui.push(0, .{ .transform = flip.cardAffine(&cols, w, h), .alpha = alpha });
        ui.box(0, .{ .x = 0, .y = 0, .w = w, .h = h }, 6, theme.rgb(0x1C202A, 0.72));
        ui.pop();
        flip.outline(ui, q, alpha * 0.8);
    }
}

fn drawCaption(sw: *Switcher, ui: *Ui, e: Entry, dt: f32, open_alpha: f32) void {
    const sh = sw.shell;
    const title = if (e.title.len > 0) e.title else i18n.t("surfaces.switcher.untitled");
    const tw = @ceil(@min(ui.textWidth(title, theme.title3, .medium), ui.width * 0.45));
    const has_icon = e.kind == .window;
    const min_w = ui.textWidth(
        i18n.t("surfaces.switcher.minimized"),
        theme.caption,
        .medium,
    ) + 22.0;
    const pill_w: f32 = if (e.minimized) min_w else 0;
    const target_w = tw + 36.0 + @as(f32, if (has_icon) 36.0 else 0.0) + pill_w;

    var target_x = ui.width * 0.5;
    var target_y = ui.height * 0.90 - 22.0;
    if (sw.quads[sw.selected]) |q| {
        const bot_y = @max(q[2][1], q[3][1]);
        const cx = (q[2][0] + q[3][0]) * 0.5;
        const max_y = @max(48.0, ui.height - 64.0);
        const min_x = target_w * 0.5 + 16.0;
        const max_x = @max(min_x, ui.width - target_w * 0.5 - 16.0);
        target_y = std.math.clamp(bot_y + 18.0, 48.0, max_y);
        target_x = std.math.clamp(cx, min_x, max_x);
    }

    const fast = @abs(sw.spring.v) > 4.5 or (sw.fling.active and @abs(sw.fling.v) > 4.5);
    sw.label_animating = sw.label_glide.advance(dt, target_x, target_y, target_w, fast);
    const lg = sw.label_glide;
    const r: Rect = .{ .x = lg.x - lg.w * 0.5, .y = lg.y, .w = lg.w, .h = 44.0 };
    ui.push(ui_mod.tag("switcher.caption", 0), .{ .alpha = lg.alpha * open_alpha });
    if (theme.is_liquid) {
        ui.drawLiquidGlass(r, .l2, 22);
    } else {
        ui.blur(r, 22);
        ui.shadow(r, 22, theme.rgb(0, 0.38), 24, 8);
        ui.boxEdge(0, r, 22, theme.glass_l2, theme.rgb(0xFFFFFF, 0.18));
    }
    var x = r.x + 18.0;
    if (has_icon) {
        const app = sh.apps.forClass(e.class);
        const ico = if (app) |a| (if (a.icon.len > 0) a.icon else e.class) else e.class;
        const ir: Rect = .{ .x = x, .y = r.y + 8.0, .w = 28.0, .h = 28.0 };
        sh.icons.draw(ui, ico, ir, if (app) |a| a.name else e.class);
        x += 36.0;
    }
    // 2 px of slack: the plate x is not on a whole pixel, and a title that
    // fits exactly must not be cut to "...".
    const text_room = @max(24.0, r.x + r.w - 16.0 - x - pill_w);
    const tr: Rect = .{ .x = x, .y = r.y, .w = text_room, .h = r.h };
    ui.fitted(tr, title, theme.title3, theme.text_primary, .medium, .start);
    if (e.minimized) {
        const pr: Rect = .{
            .x = r.x + r.w - 14.0 - (pill_w - 8.0),
            .y = r.y + 11.0,
            .w = pill_w - 8.0,
            .h = 22.0,
        };
        ui.boxEdge(0, pr, 11, theme.rgb(0xFFFFFF, 0.10), theme.rgb(0xFFFFFF, 0.16));
        ui.label(
            pr,
            i18n.t("surfaces.switcher.minimized"),
            theme.caption,
            theme.text_secondary,
            .medium,
            .center,
        );
    }
    ui.pop();
}

fn drawSearchPill(sw: *const Switcher, ui: *Ui, alpha: f32) void {
    const q = sw.filter_buf[0..sw.filter_len];
    const badge = if (sw.active_n == 0) i18n.t("surfaces.switcher.no_match") else i18n.fmt(
        ui,
        "surfaces.switcher.matches",
        .{sw.active_n},
    );
    const qw = @min(ui.textWidth(q, theme.body, .medium), ui.width * 0.35);
    const bw = ui.textWidth(badge, theme.caption, .medium) + 18.0;
    const max_pill_w = @max(240.0, ui.width * 0.55);
    const w = std.math.clamp(44.0 + qw + 14.0 + bw + 14.0, 240.0, max_pill_w);
    const r: Rect = .{ .x = (ui.width - w) * 0.5, .y = 44.0, .w = w, .h = 40.0 };
    ui.push(ui_mod.tag("switcher.search", 0), .{ .alpha = alpha });
    if (theme.is_liquid) {
        ui.drawLiquidGlass(r, .l3, 20);
    } else {
        ui.blur(r, 20);
        ui.shadow(r, 20, theme.rgb(0, 0.38), 24, 8);
        ui.boxEdge(0, r, 20, theme.glass_l3, theme.rgb(0xFFFFFF, 0.22));
    }
    const sr: Rect = .{ .x = r.x + 14.0, .y = r.y + 11.0, .w = 18.0, .h = 18.0 };
    ui.icon(sr, .search, theme.text_secondary);
    const qw_room = @max(24.0, r.w - 42.0 - bw - 18.0);
    const qr: Rect = .{ .x = r.x + 40.0, .y = r.y, .w = qw_room, .h = r.h };
    ui.fitted(qr, q, theme.body, theme.text_primary, .medium, .start);
    const br: Rect = .{ .x = r.x + r.w - bw - 10.0, .y = r.y + 9.0, .w = bw, .h = 22.0 };
    const badge_col = if (sw.active_n == 0) theme.warning else theme.text_secondary;
    ui.box(0, br, 11, theme.rgb(0xFFFFFF, 0.08));
    ui.label(br, badge, theme.caption, badge_col, .medium, .center);
    ui.pop();
}
