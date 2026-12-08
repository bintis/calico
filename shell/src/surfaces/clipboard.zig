// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! DMS / Windows Win+V style clipboard history overlay ("calico-clipboard").
//! Centered L3 glass overlay on the focused output with live search (IME),
//! keyboard navigation, pinning, deletion, file-copy badges, and on-demand
//! inline image thumbnail previews. The surface (and all decoded image
//! textures) is destroyed immediately on close so idle RSS stays 0 KiB.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const c = @import("c");
const theme = @import("../theme.zig");
const surface_mod = @import("../core/surface.zig");
const files = @import("../core/files.zig");
const loop = @import("../core/loop.zig");
const memory = @import("../core/memory.zig");
const timer_mod = @import("../core/timer.zig");
const images = @import("../core/images.zig");
const textinput = @import("../core/textinput.zig");
const ui_mod = @import("../ui/ui.zig");
const clip_mod = @import("../services/clipboard.zig");
const appicons = @import("../services/appicons.zig");
const pages = @import("pages.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const namespace = "calico-clipboard";

const panel_w: f32 = 440;
const panel_h: f32 = 540;
const margin: f32 = 36;
const pad: f32 = 16;
const head_h: f32 = 42;
const search_h: f32 = 36;
const footer_h: f32 = 30;
const card_gap: f32 = 8;
const text_card_h: f32 = 68;
const image_card_h: f32 = 146;
const wheel_px: f32 = 56;
const toggle_guard_ns: u64 = 350 * std.time.ns_per_ms;

const id_clear: u32 = 0x10;
const id_close: u32 = 0x11;
const id_card: u32 = 0x100;
const id_pin: u32 = 0x200;
const id_del: u32 = 0x300;

const tag_root = ui_mod.tag("clip.root", 0);
const tag_body = ui_mod.tag("clip.body", 0);

const ImgCache = struct {
    id: u64 = 0,
    w: u32 = 0,
    h: u32 = 0,
    failed: bool = false,
};

pub const ClipboardUi = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    output: ?*Output = null,
    closing: bool = false,
    focused: bool = false,
    timer: timer_mod.Timer = .{},
    grab: surface_mod.FocusGrab = .{},
    grab_closed_ns: u64 = 0,
    surf: [2]f32 = .{ panel_w + 2 * margin, panel_h + 2 * margin },

    query: [128]u8 = @splat(0),
    query_len: usize = 0,
    preedit: [256]u8 = @splat(0),
    preedit_len: usize = 0,

    filtered: [clip_mod.max_items]usize = @splat(0),
    filtered_n: usize = 0,
    selected: usize = 0,
    scroll: f32 = 0,
    content_h: f32 = 0,
    sbar: ui_mod.ScrollDrag = .{},

    img_cache: [clip_mod.max_items]ImgCache = @splat(.{}),
    img_cache_n: usize = 0,
    img_budget: u32 = 1,

    pub fn init(cu: *ClipboardUi, shell: *Shell) !void {
        cu.* = .{ .shell = shell };
        try cu.timer.init(&shell.loop, cu, onTimer);
    }

    fn destroySurface(cu: *ClipboardUi) void {
        cu.grab.release();
        cu.imeStop();
        if (cu.surface) |s| s.destroy();
        cu.surface = null;
        cu.closing = false;
        cu.img_cache_n = 0;
    }

    pub fn deinit(cu: *ClipboardUi) void {
        cu.destroySurface();
        cu.timer.deinit(&cu.shell.loop);
    }

    pub fn isOpen(cu: *const ClipboardUi) bool {
        return cu.surface != null and !cu.closing;
    }

    pub fn toggle(cu: *ClipboardUi, output: ?*Output) void {
        if (cu.isOpen()) return cu.close();
        if (cu.grab_closed_ns != 0 and loop.nowNs() -| cu.grab_closed_ns < toggle_guard_ns) return;
        cu.open(output);
    }

    pub fn open(cu: *ClipboardUi, output: ?*Output) void {
        const sh = cu.shell;
        if (sh.lock.active() or sh.switcher.isOpen()) return;
        if (sh.comp.stale and sh.comp.available) sh.comp.call(.refresh, .{});
        const o = output orelse sh.focusedOutput() orelse return;
        if (sh.popup.openPage() != .none) sh.popup.close();
        if (sh.launcher.isOpen()) sh.launcher.close();
        sh.context_menu.close();
        if (sh.desk) |d| d.menu.close();
        cu.grab.release();
        if (cu.surface) |s| s.destroy();
        cu.surface = null;
        cu.timer.cancel();
        cu.closing = false;
        cu.focused = false;
        cu.query_len = 0;
        cu.preedit_len = 0;
        cu.selected = 0;
        cu.scroll = 0;
        cu.sbar = .{};
        cu.img_cache_n = 0;
        cu.measure(o);
        cu.refilter();

        const cfg: surface_mod.Config = .{
            .namespace = namespace,
            .layer = .overlay,
            .anchor = 0,
            .width = @intFromFloat(cu.surf[0]),
            .height = @intFromFloat(cu.surf[1]),
            .exclusive = -1,
            .keyboard = .exclusive,
        };
        const s = Surface.create(sh, o, cfg, .{ .context = cu, .build = build, .event = event }) catch return;
        cu.surface = s;
        cu.output = o;
        s.setInput(&.{cu.panelRect()});
        s.animateAfterBuild(tag_root, .{ .property = .opacity, .from = .{ 0, 0 },
            .to = .{ 1, 1 }, .duration_ms = 120, .curve = theme.out });
        s.animateAfterBuild(tag_root, .{ .property = .scale, .from = .{ 0.96, 0.96 },
            .to = .{ 1, 1 }, .duration_ms = 180, .curve = theme.snappy });
        if (sh.keyboard_surface == s) {
            cu.focused = true;
            cu.imeStart();
        }
    }

    pub fn surfaceShown(cu: *ClipboardUi, s: *Surface) void {
        if (cu.surface == s and !cu.closing and !cu.grab.active()) {
            cu.grab.engage(cu.shell, s.surface, false, cu, onGrabCleared);
        }
    }

    pub fn close(cu: *ClipboardUi) void {
        const s = cu.surface orelse return;
        if (cu.closing) return;
        cu.closing = true;
        cu.focused = false;
        cu.imeStop();
        cu.grab.release();
        if (!ui_mod.animOn()) {
            cu.destroySurface();
            memory.trimHeap();
            return;
        }
        s.animate(tag_root, .{ .property = .opacity, .to = .{ 0, 0 }, .duration_ms = 110, .curve = theme.in });
        s.animate(tag_root, .{ .property = .scale, .to = .{ 0.98, 0.98 }, .duration_ms = 110, .curve = theme.in });
        s.setInput(&.{});
        var cfg = s.config;
        cfg.keyboard = .none;
        s.reconfigure(cfg);
        cu.timer.after(140);
    }

    pub fn forgetOutput(cu: *ClipboardUi, o: *Output) void {
        if (cu.output != o) return;
        cu.destroySurface();
        cu.output = null;
    }

    pub fn dataChanged(cu: *ClipboardUi) void {
        if (!cu.isOpen()) return;
        cu.refilter();
        if (cu.surface) |s| s.invalidate();
    }

    pub fn command(cu: *ClipboardUi, rest: []const u8, w: *std.Io.Writer) void {
        const eql = std.mem.eql;
        const cb = &cu.shell.clipboard;
        var it = std.mem.tokenizeScalar(u8, rest, ' ');
        const sub = it.next() orelse "toggle";
        const arg = std.mem.trim(u8, it.rest(), " ");
        if (eql(u8, sub, "toggle") or eql(u8, sub, "open") or eql(u8, sub, "close") or
            eql(u8, sub, "clear"))
        {
            if (eql(u8, sub, "toggle")) cu.toggle(null) else if (eql(u8, sub, "open"))
                cu.open(null)
            else if (eql(u8, sub, "close")) cu.close() else {
                cb.clearUnpinned();
                cu.dataChanged();
            }
            w.writeAll("ok\n") catch {};
        } else if (eql(u8, sub, "state")) {
            w.print("clipboard open={} count={d} has_files={} has_image={} available={}\n", .{
                cu.isOpen(), cb.item_n, cb.hasFiles(), cb.hasImage(), cb.device != null,
            }) catch {};
        } else if (eql(u8, sub, "list")) {
            for (cb.items[0..cb.item_n], 0..) |item, i| {
                const pin = if (item.pinned) "pinned" else "-";
                w.print("{d}\t{s}\t{s}\t{s}\n", .{
                    i, @tagName(item.kind), pin, item.previewText(),
                }) catch {};
            }
        } else if (eql(u8, sub, "pick") or eql(u8, sub, "delete") or eql(u8, sub, "pin")) {
            const idx = std.fmt.parseInt(usize, arg, 10) catch cb.item_n;
            if (idx >= cb.item_n) {
                w.writeAll("error: invalid clipboard index\n") catch {};
                return;
            }
            if (eql(u8, sub, "pick")) {
                _ = cb.activate(idx);
            } else if (eql(u8, sub, "delete")) cb.remove(idx) else cb.togglePin(idx);
            cu.dataChanged();
            w.writeAll("ok\n") catch {};
        } else if (eql(u8, sub, "copy-files") or eql(u8, sub, "cut-files")) {
            var list: [16][]const u8 = undefined;
            var n: usize = 0;
            var pit = std.mem.tokenizeAny(u8, arg, " \t");
            while (pit.next()) |p| if (n < list.len) {
                list[n] = p;
                n += 1;
            };
            if (n == 0) {
                w.writeAll("error: missing file paths\n") catch {};
                return;
            }
            cb.setFiles(list[0..n], eql(u8, sub, "cut-files"));
            cu.dataChanged();
            w.writeAll("ok\n") catch {};
        } else if (eql(u8, sub, "paste")) {
            if (arg.len == 0) {
                w.writeAll("error: missing dest dir\n") catch {};
                return;
            }
            const n = cb.pasteFilesToDir(arg, null, null);
            w.print("ok {d}\n", .{n}) catch {};
        } else w.print("unknown clipboard command: {s}\n", .{rest}) catch {};
    }

    fn measure(cu: *ClipboardUi, o: *Output) void {
        const out = o.logicalSize(cu.shell);
        cu.surf = .{
            @floor(@min(panel_w + 2 * margin, out[0])),
            @floor(@min(panel_h + 2 * margin, out[1])),
        };
    }

    fn panelRect(cu: *const ClipboardUi) Rect {
        const w = @min(panel_w, cu.surf[0] - 2 * margin);
        const h = @min(panel_h, cu.surf[1] - 2 * margin);
        return .{ .x = @round((cu.surf[0] - w) / 2), .y = @round((cu.surf[1] - h) / 2), .w = w, .h = h };
    }

    fn bodyRect(cu: *const ClipboardUi) Rect {
        const p = cu.panelRect();
        const top = p.y + pad + head_h + search_h + 12;
        const bot = p.y + p.h - footer_h - 6;
        return .{ .x = p.x + pad, .y = top, .w = p.w - 2 * pad, .h = @max(60, bot - top) };
    }

    fn refilter(cu: *ClipboardUi) void {
        const cb = &cu.shell.clipboard;
        const q = std.mem.trim(u8, cu.query[0..cu.query_len], " \t");
        cu.filtered_n = 0;
        // Pinned items first, then recent unpinned items.
        inline for ([2]bool{ true, false }) |want_pin| {
            for (0..cb.item_n) |i| {
                const it = cb.items[i];
                if (it.pinned != want_pin) continue;
                if (!matchesQuery(it, q)) continue;
                cu.filtered[cu.filtered_n] = i;
                cu.filtered_n += 1;
            }
        }
        if (cu.filtered_n == 0) {
            cu.selected = 0;
        } else if (cu.selected >= cu.filtered_n) {
            cu.selected = cu.filtered_n - 1;
        }
        cu.clampScroll();
    }

    fn cardHeight(it: clip_mod.Item) f32 {
        return if (it.kind == .image) image_card_h else text_card_h;
    }

    fn cardTop(cu: *const ClipboardUi, fi: usize) f32 {
        const cb = &cu.shell.clipboard;
        var y: f32 = 0;
        for (0..fi) |k| {
            y += cardHeight(cb.items[cu.filtered[k]]) + card_gap;
        }
        return y;
    }

    fn totalHeight(cu: *const ClipboardUi) f32 {
        const cb = &cu.shell.clipboard;
        var y: f32 = 0;
        for (0..cu.filtered_n) |k| {
            y += cardHeight(cb.items[cu.filtered[k]]);
            if (k + 1 < cu.filtered_n) y += card_gap;
        }
        return y + 6;
    }

    fn clampScroll(cu: *ClipboardUi) void {
        const body = cu.bodyRect();
        cu.content_h = cu.totalHeight();
        const max_s = @max(0, cu.content_h - body.h);
        cu.scroll = std.math.clamp(cu.scroll, 0, max_s);
    }

    fn ensureSelectedVisible(cu: *ClipboardUi) void {
        if (cu.filtered_n == 0) return;
        const body = cu.bodyRect();
        const top = cu.cardTop(cu.selected);
        const h = cardHeight(cu.shell.clipboard.items[cu.filtered[cu.selected]]);
        if (top < cu.scroll) cu.scroll = top;
        if (top + h > cu.scroll + body.h) cu.scroll = top + h - body.h;
        cu.clampScroll();
    }

    fn activateSelected(cu: *ClipboardUi, fi: usize) void {
        if (fi >= cu.filtered_n) return;
        _ = cu.shell.clipboard.activate(cu.filtered[fi]);
        cu.close();
    }

    fn findImg(cu: *ClipboardUi, id: u64) ?*ImgCache {
        for (cu.img_cache[0..cu.img_cache_n]) |*e| if (e.id == id) return e;
        return null;
    }

    fn ensureImage(cu: *ClipboardUi, ui: *Ui, it: clip_mod.Item) ?*ImgCache {
        if (cu.findImg(it.id)) |cached| return cached;
        if (cu.img_budget == 0) {
            ui.retry = true;
            return null;
        }
        cu.img_budget -= 1;
        var entry: ImgCache = .{ .id = it.id, .failed = true };
        const gpa = cu.shell.gpa;
        if (cu.shell.clipboard.readItemPayload(gpa, it)) |raw| {
            defer gpa.free(raw);
            const target_w: u32 = @max(120, @min(760, @as(u32, @intFromFloat(@round(380 * ui.scale)))));
            if (images.decode(gpa, raw, target_w)) |img| {
                defer img.deinit(gpa);
                var kbuf: [32]u8 = undefined;
                const key = std.fmt.bufPrint(&kbuf, "clip:{d}", .{it.id}) catch "clip:0";
                if (ui.canvas.atlas.picture(key, .{
                    .format = .rgba8,
                    .width = img.width,
                    .height = img.height,
                    .bytes = img.pixels,
                })) |_| {
                    entry = .{ .id = it.id, .w = img.width, .h = img.height, .failed = false };
                } else |_| {}
            } else |_| {}
        }
        if (cu.img_cache_n < cu.img_cache.len) {
            cu.img_cache[cu.img_cache_n] = entry;
            cu.img_cache_n += 1;
            return &cu.img_cache[cu.img_cache_n - 1];
        }
        return null;
    }

    fn imeStart(cu: *ClipboardUi) void {
        const s = cu.surface orelse return;
        cu.shell.textinput.want(.{
            .context = cu,
            .surface = s.surface,
            .commit = onImeCommit,
            .preedit = onImePreedit,
        });
    }

    fn imeStop(cu: *ClipboardUi) void {
        cu.shell.textinput.unwant(cu);
    }

    fn appendQuery(cu: *ClipboardUi, txt: []const u8) void {
        if (txt.len == 0) return;
        const room = cu.query.len - cu.query_len;
        const n = @min(txt.len, room);
        @memcpy(cu.query[cu.query_len..][0..n], txt[0..n]);
        cu.query_len += n;
        cu.selected = 0;
        cu.scroll = 0;
        cu.refilter();
        if (cu.surface) |s| s.invalidate();
    }
};

fn matchesQuery(it: clip_mod.Item, q: []const u8) bool {
    if (q.len == 0) return true;
    if (appicons.containsIgnoreCase(it.previewText(), q)) return true;
    if (it.kind == .image and
        appicons.containsIgnoreCase("image png jpg webp 图片 画像", q)) return true; // i18n: data
    if (it.kind == .files and
        appicons.containsIgnoreCase("file 文件 ファイル", q)) return true; // i18n: data
    return false;
}

fn cuOf(ctx: *anyopaque) *ClipboardUi {
    return @ptrCast(@alignCast(ctx));
}

fn onTimer(ctx: *anyopaque) void {
    const cu = cuOf(ctx);
    if (!cu.closing) return;
    cu.destroySurface();
    memory.trimHeap();
}

fn onImeCommit(ctx: *anyopaque, txt: []const u8) void {
    const cu = cuOf(ctx);
    cu.preedit_len = 0;
    cu.appendQuery(txt);
}

fn onImePreedit(ctx: *anyopaque, txt: []const u8, _: i32, _: i32) void {
    const cu = cuOf(ctx);
    cu.preedit_len = @min(txt.len, cu.preedit.len);
    @memcpy(cu.preedit[0..cu.preedit_len], txt[0..cu.preedit_len]);
    if (cu.surface) |s| s.invalidate();
}

fn onGrabCleared(ctx: *anyopaque) void {
    const cu = cuOf(ctx);
    if (!cu.isOpen()) return;
    cu.grab_closed_ns = loop.nowNs();
    cu.close();
}

// --- drawing -----------------------------------------------------------------

fn build(ctx: *anyopaque, ui: *Ui) void {
    const cu = cuOf(ctx);
    const cb = &cu.shell.clipboard;
    cu.img_budget = 1;
    const p = cu.panelRect();
    ui.push(tag_root, .{});
    defer ui.pop();
    ui.glass(p, .l3, theme.r_l);

    // Header row
    const head: Rect = .{ .x = p.x + pad, .y = p.y + 12, .w = p.w - 2 * pad, .h = 30 };
    ui.icon(.{ .x = head.x, .y = head.y + 7, .w = 16, .h = 16 }, .paste, theme.accent);
    ui.label(
        .{ .x = head.x + 24, .y = head.y, .w = 120, .h = head.h },
        i18n.t("surfaces.clipboard.title"),
        theme.title3,
        theme.text_primary,
        .bold,
        .start,
    );
    const cnt_txt = i18n.fmt(ui, "surfaces.clipboard.count", .{cb.item_n});
    const cnt_w = ui.textWidth(cnt_txt, theme.caption, .medium) + 14;
    const cnt_r: Rect = .{ .x = head.x + 114, .y = head.y + 5, .w = cnt_w, .h = 20 };
    ui.box(0, cnt_r, 10, theme.rgb(0xFFFFFF, 0.08));
    ui.label(cnt_r, cnt_txt, theme.caption, theme.text_secondary, .medium, .center);

    const close_r: Rect = .{ .x = head.x + head.w - 28, .y = head.y + 1, .w = 28, .h = 28 };
    _ = ui.button(id_close, close_r, theme.r_s);
    ui.icon(ui_mod.centered(close_r, 14, 14), .close, theme.text_secondary);

    const clear_w: f32 = 52;
    const clear_r: Rect = .{ .x = close_r.x - clear_w - 6, .y = head.y + 2, .w = clear_w, .h = 26 };
    ui.boxEdge(0, clear_r, theme.r_s, theme.rgb(0xFFFFFF, 0.07), theme.rgb(0xFFFFFF, 0.06));
    _ = ui.button(id_clear, clear_r, theme.r_s);
    ui.label(
        clear_r,
        i18n.t("surfaces.clipboard.clear"),
        theme.footnote,
        theme.text_secondary,
        .medium,
        .center,
    );

    // Search bar
    const sr: Rect = .{ .x = p.x + pad, .y = p.y + pad + head_h, .w = p.w - 2 * pad, .h = search_h };
    ui.boxEdge(0, sr, theme.r_m, theme.rgb(0xFFFFFF, 0.07), theme.alpha(theme.accent, 0.36));
    ui.icon(.{ .x = sr.x + 11, .y = sr.y + (sr.h - 15) / 2, .w = 15, .h = 15 }, .search, theme.text_secondary);
    const q = cu.query[0..cu.query_len];
    const pre = cu.preedit[0..cu.preedit_len];
    const field_r: Rect = .{ .x = sr.x + 34, .y = sr.y, .w = sr.w - 46, .h = sr.h };
    if (q.len == 0 and pre.len == 0) {
        ui.fitted(
            field_r,
            i18n.t("surfaces.clipboard.search"),
            theme.body,
            theme.text_tertiary,
            .regular,
            .start,
        );
    } else {
        const shown = ui.fmt("{s}{s}", .{ q, pre });
        ui.fitted(field_r, shown, theme.body, theme.text_primary, .regular, .start);
        const cx = @min(field_r.x + ui.textWidth(shown, theme.body, .regular) + 1, field_r.x + field_r.w - 2);
        ui.box(0, .{ .x = cx, .y = sr.y + 9, .w = 1.5, .h = sr.h - 18 }, 0, theme.accent);
    }
    cu.shell.textinput.setCursor(cu, .{
        .x = @intFromFloat(field_r.x),
        .y = @intFromFloat(sr.y),
        .w = @intFromFloat(field_r.w),
        .h = @intFromFloat(sr.h),
    });

    // Body list
    const body = cu.bodyRect();
    ui.push(tag_body, .{ .clip = .{ .rect = body } });
    if (cu.filtered_n == 0) {
        const msg = if (cb.item_n == 0)
            i18n.t("surfaces.clipboard.empty")
        else
            i18n.t("surfaces.clipboard.no_match");
        ui.label(.{ .x = body.x, .y = body.y + body.h * 0.35, .w = body.w, .h = 44 }, msg, theme.body, theme.text_tertiary, .regular, .center);
    } else {
        const now_s = loop.realtimeS();
        const sy = ui.snap(cu.scroll);
        ui.push(0, .{ .transform = .{ 1, 0, 0, 1, 0, -sy } });
        var y = body.y;
        for (0..cu.filtered_n) |fi| {
            const idx = cu.filtered[fi];
            const it = cb.items[idx];
            const ch = ClipboardUi.cardHeight(it);
            const cr: Rect = .{ .x = body.x, .y = y, .w = body.w, .h = ch };
            y += ch + card_gap;
            if (cr.y + cr.h - sy < body.y - 4 or cr.y - sy > body.y + body.h + 4) continue;
            drawCard(cu, ui, fi, it, cr, now_s);
        }
        ui.pop();
    }
    ui.pop();

    ui.scrollbar(.{ .x = p.x, .y = body.y, .w = p.w - 3, .h = body.h }, cu.content_h, cu.scroll);

    // Footer hints
    const foot: Rect = .{ .x = p.x + pad, .y = p.y + p.h - footer_h, .w = p.w - 2 * pad, .h = footer_h };
    ui.separator(.{ .x = p.x + 14, .y = foot.y, .w = p.w - 28, .h = 1 });
    ui.label(
        foot,
        i18n.t("surfaces.clipboard.footer"),
        theme.caption,
        theme.text_tertiary,
        .regular,
        .center,
    );
}

fn drawCard(cu: *ClipboardUi, ui: *Ui, fi: usize, it: clip_mod.Item, r: Rect, now_s: i64) void {
    const sel = fi == cu.selected;
    const cid = id_card + @as(u32, @intCast(fi));
    const pid = id_pin + @as(u32, @intCast(fi));
    const did = id_del + @as(u32, @intCast(fi));

    const bg = if (sel) theme.selection else theme.card;
    const edge = if (sel) theme.alpha(theme.accent, 0.55) else theme.rgb(0xFFFFFF, 0.06);
    ui.boxEdge(0, r, theme.r_m, bg, edge);
    _ = ui.button(cid, r, theme.r_m);

    // Top-right action buttons (pin + delete)
    const del_r: Rect = .{ .x = r.x + r.w - 30, .y = r.y + 6, .w = 24, .h = 24 };
    const pin_r: Rect = .{ .x = del_r.x - 26, .y = r.y + 6, .w = 24, .h = 24 };
    _ = ui.button(pid, pin_r, theme.r_xs);
    ui.icon(ui_mod.centered(pin_r, 13, 13), .pin, if (it.pinned) theme.accent else theme.text_tertiary);
    _ = ui.button(did, del_r, theme.r_xs);
    ui.icon(ui_mod.centered(del_r, 13, 13), .close, theme.text_tertiary);

    _ = now_s;
    const rel = pages.ago(ui, it.time_s);
    const kind_icon: ui_mod.Icon = switch (it.kind) {
        .text => .file,
        .files => .folder,
        .image => .image,
    };
    ui.icon(.{ .x = r.x + 12, .y = r.y + 10, .w = 15, .h = 15 }, kind_icon, if (it.pinned) theme.accent else theme.text_secondary);

    if (it.kind == .image) {
        const title = it.previewText();
        ui.fitted(.{ .x = r.x + 34, .y = r.y + 8, .w = pin_r.x - r.x - 92, .h = 18 }, title, theme.footnote, theme.text_primary, .medium, .start);
        ui.label(.{ .x = pin_r.x - 56, .y = r.y + 8, .w = 50, .h = 18 }, rel, theme.caption, theme.text_tertiary, .regular, .end);

        const box: Rect = .{ .x = r.x + 12, .y = r.y + 32, .w = r.w - 24, .h = r.h - 42 };
        ui.boxEdge(0, box, theme.r_s, theme.rgb(0x0D0D0F, 0.65), theme.rgb(0xFFFFFF, 0.08));
        if (cu.ensureImage(ui, it)) |img| {
            if (!img.failed and img.w > 0 and img.h > 0) {
                var kbuf: [32]u8 = undefined;
                const key = std.fmt.bufPrint(&kbuf, "clip:{d}", .{it.id}) catch "clip:0";
                if (ui.canvas.pictureUse(key) != null) {
                    const inner = ui_mod.inset(box, 4);
                    const iw: f32 = @floatFromInt(img.w);
                    const ih: f32 = @floatFromInt(img.h);
                    const scale = @min(inner.w / iw, inner.h / ih);
                    const dw = @max(1, iw * scale);
                    const dh = @max(1, ih * scale);
                    const dest: Rect = .{
                        .x = inner.x + (inner.w - dw) / 2,
                        .y = inner.y + (inner.h - dh) / 2,
                        .w = dw,
                        .h = dh,
                    };
                    ui.scene.item(0, .{ .picture = .{ .key = key, .rect = dest, .fit = .fill } });
                } else {
                    ui.retry = true;
                }
            } else {
                ui.label(
                    box,
                    i18n.t("surfaces.clipboard.preview_error"),
                    theme.caption,
                    theme.text_tertiary,
                    .regular,
                    .center,
                );
            }
        } else {
            ui.label(
                box,
                i18n.t("surfaces.clipboard.preview_loading"),
                theme.caption,
                theme.text_tertiary,
                .regular,
                .center,
            );
        }
        return;
    }

    // Text or Files card
    const text_w = pin_r.x - r.x - 42;
    const prev = it.previewText();
    const head_tag: []const u8 = if (it.kind == .files)
        (if (it.cut)
            i18n.t("surfaces.clipboard.kind_cut")
        else
            i18n.t("surfaces.clipboard.kind_copy"))
    else
        i18n.t("surfaces.clipboard.kind_text");
    const meta = ui.fmt("{s} · {s}", .{ head_tag, rel });
    ui.fitted(.{ .x = r.x + 34, .y = r.y + 8, .w = text_w, .h = 18 }, meta, theme.caption, if (it.kind == .files) theme.accent else theme.text_tertiary, .medium, .start);
    ui.fitted(
        .{ .x = r.x + 12, .y = r.y + 32, .w = r.w - 24, .h = 24 },
        prev, theme.body, theme.text_primary, .regular, .start,
    );
}

fn stepSelect(cu: *ClipboardUi, s: *Surface, next: usize) void {
    cu.selected = next;
    cu.ensureSelectedVisible();
    s.invalidate();
}

fn refreshList(cu: *ClipboardUi, s: *Surface) void {
    cu.refilter();
    s.invalidate();
}

// --- input -------------------------------------------------------------------

fn event(ctx: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const cu = cuOf(ctx);
    if (cu.closing) return;
    switch (ev) {
        .focus => |f| if (f) {
            cu.focused = true;
            cu.imeStart();
        } else if (cu.focused) cu.close(),
        .scroll => |sc| {
            cu.scroll += sc.dy * wheel_px;
            cu.clampScroll();
            s.invalidate();
        },
        .press => |p| if (p.button == .left and p.id == ui_mod.id_scrollbar) {
            const b = cu.bodyRect();
            cu.scroll = cu.sbar.drag(true, b.y, b.h, cu.content_h, cu.scroll, p.at[1]);
            s.invalidate();
        },
        .motion => |at| if (cu.sbar.active) {
            const b = cu.bodyRect();
            cu.scroll = cu.sbar.drag(false, b.y, b.h, cu.content_h, cu.scroll, at[1]);
            s.invalidate();
        },
        .leave => cu.sbar.active = false,
        .release => |r| {
            if (cu.sbar.active) { cu.sbar.active = false; s.invalidate(); return; }
            if (r.button != .left) return;
            if (r.id == id_close) return cu.close();
            if (r.id == id_clear) {
                cu.shell.clipboard.clearUnpinned();
                return refreshList(cu, s);
            }
            if (r.id >= id_del and r.id < id_del + cu.filtered_n) {
                cu.shell.clipboard.remove(cu.filtered[r.id - id_del]);
                return refreshList(cu, s);
            }
            if (r.id >= id_pin and r.id < id_pin + cu.filtered_n) {
                cu.shell.clipboard.togglePin(cu.filtered[r.id - id_pin]);
                return refreshList(cu, s);
            }
            if (r.id >= id_card and r.id < id_card + cu.filtered_n)
                cu.activateSelected(r.id - id_card);
        },
        .key => |k| switch (k.sym) {
            0xff1b => if (cu.query_len > 0) {
                cu.query_len = 0;
                cu.selected = 0;
                cu.scroll = 0;
                refreshList(cu, s);
            } else cu.close(),
            0xff52 => if (cu.selected > 0) stepSelect(cu, s, cu.selected - 1),
            0xff54 => if (cu.selected + 1 < cu.filtered_n) stepSelect(cu, s, cu.selected + 1),
            0xff55 => stepSelect(cu, s, cu.selected -| 4),
            0xff56 => if (cu.filtered_n > 0)
                stepSelect(cu, s, @min(cu.filtered_n - 1, cu.selected + 4)),
            0xff0d, 0xff8d => cu.activateSelected(cu.selected),
            0xffff => if (cu.selected < cu.filtered_n) {
                cu.shell.clipboard.remove(cu.filtered[cu.selected]);
                refreshList(cu, s);
            },
            0xff08 => if (cu.query_len > 0) {
                cu.query_len = files.popUtf8(&cu.query, cu.query_len);
                cu.selected = 0;
                cu.scroll = 0;
                refreshList(cu, s);
            },
            else => if (!k.ctrl and k.text.len > 0 and k.text[0] >= 0x20 and k.text[0] != 0x7f)
                cu.appendQuery(k.text),
        },
        .closed => cu.forgetOutput(cu.output orelse return),
        else => {},
    }
}
