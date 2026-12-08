// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Launcher overlay (`calico-launcher`, L3 glass): search field, grid/list view
//! switch (`[launcher] view`), calculator row (`services/calc.zig`), tag &
//! folder organization (`services/launcher_store.zig`), zero-flash icon upload,
//! right-click management menu, drag-and-drop reordering/folders, and IME.
//! Control: "launcher [toggle|open|close|state]", "launcher query TEXT",
//! "launcher view grid|list".
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const c = @import("c");
const theme = @import("../theme.zig");
const surface_mod = @import("../core/surface.zig");
const loop = @import("../core/loop.zig");
const timer_mod = @import("../core/timer.zig");
const proc = @import("../core/proc.zig");
const memory = @import("../core/memory.zig");
const config = @import("../core/config.zig");
const ui_mod = @import("../ui/ui.zig");
const apps_mod = @import("../services/apps.zig");
const appsearch = @import("../services/appsearch.zig");
const appicons = @import("../services/appicons.zig");
const store_mod = @import("../services/launcher_store.zig");
const calc = @import("../services/calc.zig");
const textinput = @import("../core/textinput.zig");
const images = @import("../core/images.zig");
const lui = @import("launcher_ui.zig");
const launcher_layout = @import("launcher_layout.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const View = config.LauncherView;
pub const namespace = theme.launcher_namespace;

// Layout. The header row, the filter row, the section headers, and the
// visible edge of the tiles all start at the panel edge plus `pad`.
pub const grid_size = [2]f32{ 2 * pad + 7 * cell_w - 2 * tile_in, 640 };
pub const list_size = [2]f32{ 760, 560 };
const margin: f32 = 44;
const pad: f32 = 24;
const field_h: f32 = 44;
/// The view toggle: two square segments of field_h - 8 and a 4 px inset.
const seg_w: f32 = 2 * (field_h - 8) + 8;
/// The manage button is a square icon button as high as the search field.
const manage_w: f32 = field_h;
const head_gap: f32 = 10;
const calc_h: f32 = 58;
pub const head_h: f32 = 30;
/// Minimum width of a grid column. Columns stretch to fill the row.
pub const cell_w: f32 = 112;
pub const cell_h: f32 = 108;
/// Height of a tile in the compact frequent row.
pub const freq_h: f32 = 86;
/// Space between the frequent row and the next section.
pub const section_gap: f32 = 10;
/// Space between a cell edge and the visible tile.
const tile_in: f32 = 4;
const icon_grid: f32 = 56;
const icon_freq: f32 = 40;
/// Target size of the visible icon artwork, as a fraction of the icon box.
const icon_fill: f32 = 0.88;
pub const row_h: f32 = 52;
const icon_list: f32 = 32;
const name_size: f32 = 12;
const wheel_px: f32 = 64;
const keep_ms = 30_000;
/// After the close fade, the hidden launcher frees its GPU buffers.
const suspend_ms = 400;
/// Length of the close fade.
const close_ms = 130;
const toggle_guard_ns: u64 = 350 * std.time.ns_per_ms;
const max_query = 256;
const max_prompt = 64;

const id_field: u32 = 0x10;
const id_grid: u32 = 0x11;
const id_list: u32 = 0x12;
const id_calc: u32 = 0x13;
const id_entry: u32 = 0x1000;

const tag_root = ui_mod.tag("launcher.root", 0);
const tag_content = ui_mod.tag("launcher.content", 0);
const tag_body = ui_mod.tag("launcher.body", 0);
const tag_select = ui_mod.tag("launcher.select", 0);
const tag_seg = ui_mod.tag("launcher.seg", 0);

pub const Filter = enum(u8) { all, frequent, tag, hidden };
pub const EntryKind = enum(u8) { app, folder };

pub const Entry = struct {
    kind: EntryKind = .app,
    app: u16 = 0,
    folder_idx: u8 = 0,
    frequent: bool = false,
    rect: Rect = .{},
};

const Meta = struct {
    initials: [24]u8 = undefined,
    initials_len: u8 = 0,
    category: []const u8 = "",
    /// Larger side of the opaque icon area, as a fraction of the icon.
    /// The value 0 means: do not scale this icon.
    fill: f32 = 0,
    /// Center of the opaque icon area, as a fraction of the icon.
    fill_c: [2]f32 = .{ 0.5, 0.5 },
    /// Hash of the icon name and pack for the measured `fill`.
    fill_key: u64 = 0,

    fn initialsText(m: *const Meta) []const u8 {
        return m.initials[0..m.initials_len];
    }
};

pub const Placement = launcher_layout.Placement;
pub const placeGrid = launcher_layout.placeGrid;
pub const placeList = launcher_layout.placeList;
pub const Dir = launcher_layout.Dir;
pub const neighbor = launcher_layout.neighbor;

fn onPath(name: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, proc.env("PATH", "/usr/bin:/bin"), ':');
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    while (it.next()) |dir| {
        const p = std.fmt.bufPrintSentinel(&buffer, "{s}/{s}", .{ dir, name }, 0) catch continue;
        if (c.access(p.ptr, c.X_OK) == 0) return true;
    }
    return false;
}

pub const Launcher = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    output: ?*Output = null,
    closing: bool = false,
    /// Start of the last close (loop.nowNs).
    closed_ns: u64 = 0,
    focused: bool = false,
    timer: timer_mod.Timer = .{},
    grab: surface_mod.FocusGrab = .{},
    grab_closed_ns: u64 = 0,
    view: View = .grid,
    query: [max_query]u8 = undefined,
    query_len: usize = 0,
    entries: std.ArrayList(Entry) = .empty,
    rects: std.ArrayList(Rect) = .empty,
    n_frequent: usize = 0,
    place: Placement = .{},
    selected: usize = 0,
    calc_value: ?f64 = null,
    calc_zero: bool = false,
    calc_text: [64]u8 = undefined,
    calc_len: usize = 0,
    scroll: f32 = 0,
    scroll_target: f32 = 0,
    scroll_ns: u64 = 0,
    sbar: ui_mod.ScrollDrag = .{},
    out_size: [2]f32 = .{ 1920, 1080 },
    surf: [2]f32 = .{ grid_size[0] + 2 * margin, grid_size[1] + 2 * margin },
    usage: appsearch.Usage,
    store: store_mod.Store = .{},
    meta: std.ArrayList(Meta) = .empty,
    wl_copy: ?bool = null,
    glide: bool = false,
    searches: u32 = 0,
    preedit: [512]u8 = undefined,
    preedit_len: usize = 0,
    preedit_cursor: i32 = -1,
    // Organization: filter/tags, open folder, right-click menu, prompt, drag.
    filter: Filter = .all,
    /// The name of the active user page (filter .tag).
    active_tag: config.FixedText(config.launcher_pages.name_cap) = .{},
    /// The pages of the config, and the indexes of the visible tabs in order.
    pages: config.launcher_pages.List = .{},
    tabs: [lui.max_tags]u8 = @splat(0),
    tab_n: usize = 0,
    open_folder: ?usize = null,
    menu_kind: lui.MenuKind = .none,
    menu_at: [2]f32 = .{ 0, 0 },
    menu_app_id: config.FixedText(96) = .{},
    menu_folder_idx: usize = 0,
    menu_sub_folders: bool = false,
    menu_sub_pages: bool = false,
    menu_confirm_del: bool = false,
    manage_rect: Rect = .{},
    /// Frame time of the last icon decode for `fill` measurement.
    fill_ns: u64 = 0,
    menu_hid_lbl: config.FixedText(48) = .{},
    prompt: lui.PromptKind = .none,
    prompt_buf: [max_prompt]u8 = undefined,
    prompt_len: usize = 0,
    prompt_app_id: config.FixedText(96) = .{},
    prompt_folder_idx: usize = 0,
    pending_icon_app: config.FixedText(96) = .{},
    drag_idx: ?usize = null,
    drag_start: [2]f32 = .{ 0, 0 },
    drag_pos: [2]f32 = .{ 0, 0 },
    drag_active: bool = false,
    drag_over: ?usize = null,
    drag_merge: bool = false,

    pub fn init(l: *Launcher, shell: *Shell) !void {
        l.* = .{
            .shell = shell,
            .usage = .{ .gpa = shell.gpa },
            .store = store_mod.Store.init(shell.gpa),
        };
        try l.timer.init(&shell.loop, l, onTimer);
    }

    pub fn deinit(l: *Launcher) void {
        l.grab.release();
        if (l.surface) |s| s.destroy();
        l.surface = null;
        l.timer.deinit(&l.shell.loop);
        l.entries.deinit(l.shell.gpa);
        l.rects.deinit(l.shell.gpa);
        l.meta.deinit(l.shell.gpa);
        l.usage.deinit();
    }

    pub fn isOpen(l: *const Launcher) bool {
        return l.surface != null and !l.closing;
    }

    pub fn toggle(l: *Launcher, output: ?*Output) void {
        if (l.isOpen()) return l.close();
        if (l.grab_closed_ns != 0 and loop.nowNs() -| l.grab_closed_ns < toggle_guard_ns) return;
        if (l.shell.comp.call(.overviewActive, .{})) return;
        l.open(output);
    }

    pub fn open(l: *Launcher, output: ?*Output) void {
        const sh = l.shell;
        if (sh.lock.active() or sh.switcher.isOpen() or sh.comp.call(.overviewActive, .{})) return;
        if (sh.comp.stale and sh.comp.available) sh.comp.call(.refresh, .{});
        const o = output orelse sh.focusedOutput() orelse return;
        if (l.isOpen() and l.output == o) return;
        if (sh.popup.openPage() != .none) sh.popup.close();
        sh.context_menu.close();
        if (sh.desk) |d| d.menu.close();
        l.view = sh.config.current.launcher.view;
        sh.apps.load();
        sh.icons.scan();
        l.store.load();
        l.ensureMeta();
        l.usage.load();
        l.measure(o);
        l.query_len = 0;
        l.preedit_len = 0;
        l.focused = false;
        l.glide = false;
        l.open_folder = null;
        l.filter = .all;
        l.closeOverlays();
        l.clearDrag();
        l.search();
        const sc: f32 = if (o.bar) |b| b.surface.scale else @floatFromInt(@max(1, o.scale));
        const apps = sh.apps.list.items;
        const vp = l.viewport();
        for (l.entries.items) |*e| {
            if (e.rect.y > vp.h + cell_h) continue;
            if (e.kind == .app and e.app < apps.len) {
                const a = &apps[e.app];
                const sz = if (l.view == .list)
                    icon_list
                else if (e.frequent) icon_freq else icon_grid;
                sh.icons.preloadCache(l.store.effectiveIcon(a.id, a.icon), sz, sc);
            } else if (e.kind == .folder) {
                var cnt: usize = 0;
                for (apps) |app| {
                    if (cnt >= 4) break;
                    if (l.store.isDeleted(app.id) or l.store.isHidden(app.id)) continue;
                    if (l.store.folderOfApp(app.id) != e.folder_idx) continue;
                    sh.icons.preloadCache(l.store.effectiveIcon(app.id, app.icon), 22, sc);
                    cnt += 1;
                }
            }
        }
        l.timer.cancel();
        l.closing = false;
        if (l.surface != null and l.output == o) {
            const s = l.surface.?;
            s.reconfigure(l.surfaceConfig());
            s.setInput(&.{l.panelRect()});
            animateOpen(s);
            s.invalidate();
            l.output = o;
            if (!s.first_frame) l.grab.engage(l.shell, s.surface, false, l, cleared);
        } else {
            l.grab.release();
            if (l.surface) |s| s.destroy();
            l.surface = Surface.create(
                sh, o, l.surfaceConfig(), .{ .context = l, .build = build, .event = event },
            ) catch null;
            const s = l.surface orelse return;
            s.setInput(&.{l.panelRect()});
            animateOpen(s);
            l.output = o;
        }
        if (l.surface != null and sh.keyboard_surface == l.surface) {
            l.focused = true;
            l.imeStart();
        }
    }

    pub fn surfaceShown(l: *Launcher, s: *Surface) void {
        if (l.surface == s and !l.closing and !l.grab.active()) {
            l.grab.engage(l.shell, s.surface, false, l, cleared);
        }
    }

    fn animateOpen(s: *Surface) void {
        s.animateAfterBuild(tag_root, .{
            .property = .opacity, .from = .{ 0, 0 }, .to = .{ 1, 1 },
            .duration_ms = 140, .curve = theme.out,
        });
        s.animateAfterBuild(tag_root, .{
            .property = .scale, .from = .{ 0.96, 0.96 }, .to = .{ 1, 1 },
            .duration_ms = 180, .curve = theme.snappy,
        });
    }

    pub fn close(l: *Launcher) void {
        const s = l.surface orelse return;
        if (l.closing) return;
        l.closing = true;
        l.closed_ns = loop.nowNs();
        l.focused = false;
        l.closeOverlays();
        l.clearDrag();
        l.imeStop();
        l.grab.release();
        if (!ui_mod.animOn()) {
            l.destroySurface();
            return;
        }
        s.animate(tag_root, .{
            .property = .opacity, .to = .{ 0, 0 }, .duration_ms = close_ms, .curve = theme.in,
        });
        s.animate(tag_root, .{
            .property = .scale, .to = .{ 0.98, 0.98 }, .duration_ms = close_ms, .curve = theme.in,
        });
        s.setInput(&.{});
        var cfg = s.config;
        cfg.keyboard = .none;
        s.reconfigure(cfg);
        l.timer.after(suspend_ms);
    }

    /// Immediately release Launcher surface & buffers (used by Lock for 16MB cap).
    pub fn destroyNow(l: *Launcher) void {
        l.timer.cancel();
        l.destroySurface();
    }

    pub fn applyPickedIcon(l: *Launcher, path: []const u8) void {
        if (l.pending_icon_app.len == 0) return;
        l.store.load();
        l.store.setCustomIcon(l.pending_icon_app.slice(), path);
        l.pending_icon_app.len = 0;
        l.shell.icons.dropCache();
        for (l.shell.surfaces.items) |sf| {
            if (sf.canvas) |cv| cv.pictureTrim(0);
            sf.invalidate();
        }
    }

    pub fn closeOverlays(l: *Launcher) void {
        l.menu_kind = .none;
        l.menu_sub_folders = false;
        l.menu_sub_pages = false;
        l.menu_confirm_del = false;
        l.prompt = .none;
        l.prompt_len = 0;
        l.preedit_len = 0;
    }

    fn clearDrag(l: *Launcher) void {
        l.drag_idx = null;
        l.drag_active = false;
        l.drag_over = null;
        l.drag_merge = false;
    }

    fn destroySurface(l: *Launcher) void {
        l.closeOverlays();
        l.clearDrag();
        l.imeStop();
        l.grab.release();
        if (l.surface) |s| s.destroy();
        l.surface = null;
        l.output = null;
        l.closing = false;
        l.focused = false;
        l.entries.clearAndFree(l.shell.gpa);
        l.rects.clearAndFree(l.shell.gpa);
        l.meta.clearAndFree(l.shell.gpa);
        memory.trimHeap();
    }

    pub fn forgetOutput(l: *Launcher, o: *Output) void {
        if (l.output == o) l.destroySurface();
    }

    fn measure(l: *Launcher, o: *Output) void {
        l.out_size = o.logicalSize(l.shell);
        l.surf = .{
            @floor(@min(grid_size[0] + 2 * margin, l.out_size[0])),
            @floor(@min(grid_size[1] + 2 * margin, l.out_size[1])),
        };
    }

    fn surfaceConfig(l: *const Launcher) surface_mod.Config {
        return .{
            .namespace = namespace, .layer = .overlay, .anchor = 0,
            .width = @intFromFloat(l.surf[0]), .height = @intFromFloat(l.surf[1]),
            .exclusive = -1, .keyboard = .exclusive,
        };
    }

    pub fn panelRect(l: *const Launcher) Rect {
        const want = if (l.view == .grid) grid_size else list_size;
        const w = @min(want[0], l.surf[0] - 2 * margin);
        const h = @min(want[1], l.surf[1] - 2 * margin);
        return .{
            .x = @round((l.surf[0] - w) / 2), .y = @round((l.surf[1] - h) / 2), .w = w, .h = h,
        };
    }

    /// Header row, left to right: search field, view toggle, manage button.
    /// All three use the same top edge and height.
    fn fieldRect(l: *const Launcher) Rect {
        const p = l.panelRect();
        const w = p.w - 2 * pad - seg_w - manage_w - 2 * head_gap;
        return .{ .x = p.x + pad, .y = p.y + pad, .w = w, .h = field_h };
    }

    fn segRect(l: *const Launcher) Rect {
        const p = l.panelRect();
        const x = p.x + p.w - pad - manage_w - head_gap - seg_w;
        return .{ .x = x, .y = p.y + pad, .w = seg_w, .h = field_h };
    }

    fn manageRect(l: *const Launcher) Rect {
        const p = l.panelRect();
        return .{ .x = p.x + p.w - pad - manage_w, .y = p.y + pad, .w = manage_w, .h = field_h };
    }

    fn segHalf(l: *const Launcher, v: View) Rect {
        const r = l.segRect();
        const half = (r.w - 8) / 2;
        return .{
            .x = r.x + 4 + (if (v == .list) half else 0), .y = r.y + 4, .w = half, .h = r.h - 8,
        };
    }

    fn filterRect(l: *const Launcher) Rect {
        const p = l.panelRect();
        return .{
            .x = p.x + pad, .y = p.y + pad + field_h + 12,
            .w = p.w - 2 * pad, .h = lui.filter_h,
        };
    }

    fn calcRect(l: *const Launcher) Rect {
        const p = l.panelRect();
        return .{ .x = p.x + pad, .y = p.y + pad + field_h + 12, .w = p.w - 2 * pad, .h = calc_h };
    }

    pub fn hasCalc(l: *const Launcher) bool {
        return l.calc_value != null or l.calc_zero;
    }

    fn showFilterBar(l: *const Launcher) bool {
        return l.query_len == 0 or l.open_folder != null;
    }

    /// Scroll area. It is `tile_in` wider than the header row on each side,
    /// so the visible tiles align with the header row.
    pub fn viewport(l: *const Launcher) Rect {
        const p = l.panelRect();
        var y = p.y + pad + field_h + 12;
        if (l.hasCalc()) {
            y += calc_h + 10;
        } else if (l.showFilterBar()) {
            y += lui.filter_h + 8;
        }
        return .{
            .x = p.x + pad - tile_in, .y = y,
            .w = p.w - 2 * pad + 2 * tile_in, .h = @max(0, p.y + p.h - 12 - y),
        };
    }

    fn maxScroll(l: *const Launcher) f32 {
        return @max(0, l.place.content_h - l.viewport().h);
    }

    pub fn queryText(l: *const Launcher) []const u8 {
        return l.query[0..l.query_len];
    }

    pub fn promptText(l: *const Launcher) []const u8 {
        return l.prompt_buf[0..l.prompt_len];
    }

    pub fn preeditText(l: *const Launcher) []const u8 {
        return l.preedit[0..l.preedit_len];
    }

    fn base(l: *const Launcher) usize {
        return if (l.hasCalc()) 1 else 0;
    }

    fn total(l: *const Launcher) usize {
        return l.base() + l.entries.items.len;
    }

    fn entryOf(l: *const Launcher, flat: usize) ?usize {
        if (flat < l.base()) return null;
        const i = flat - l.base();
        return if (i < l.entries.items.len) i else null;
    }

    fn ensureMeta(l: *Launcher) void {
        const list = l.shell.apps.list.items;
        if (l.meta.items.len == list.len and list.len > 0) return;
        const gpa = l.shell.gpa;
        l.meta.resize(gpa, list.len) catch {
            l.meta.clearRetainingCapacity();
            return;
        };
        var pinyin = appsearch.Pinyin.open();
        defer if (pinyin) |*p| p.close();
        for (list, l.meta.items) |app, *m| {
            m.* = .{ .category = appsearch.category(app.categories) };
            const got = appsearch.initials(if (pinyin) |*p| p else null, app.name, &m.initials);
            m.initials_len = @intCast(got.len);
        }
    }

    fn rebuildTags(l: *Launcher) void {
        const cfg = &l.shell.config.current;
        l.pages = cfg.launcherPages();
        l.tab_n = 0;
        var freq = false;
        for (l.pages.slice(), 0..) |*p, i| {
            if (p.hidden or (p.kind == .frequent and !cfg.launcher.show_frequent)) continue;
            if (l.tab_n >= lui.max_tags) break;
            freq = freq or p.kind == .frequent;
            l.tabs[l.tab_n] = @intCast(i);
            l.tab_n += 1;
        }
        if (l.filter == .frequent and !freq) l.filter = .all;
        if (l.filter == .tag and l.pages.find(l.active_tag.slice()) == null) l.filter = .all;
    }

    /// The category or custom tag of the app at index i of the app list.
    pub fn appTag(l: *const Launcher, i: usize) []const u8 {
        const list = l.shell.apps.list.items;
        if (i >= list.len) return "";
        const cat = if (i < l.meta.items.len) l.meta.items[i].category else "";
        return l.store.effectiveTag(list[i].id, cat);
    }

    pub fn configChanged(l: *Launcher) void {
        if (!l.isOpen()) return;
        l.search();
        if (l.surface) |s| s.invalidate();
    }

    pub fn search(l: *Launcher) void {
        const sh = l.shell;
        const gpa = sh.gpa;
        const list = sh.apps.list.items;
        l.ensureMeta();
        l.rebuildTags();
        if (l.open_folder) |fi| if (fi >= l.store.folder_n) {
            l.open_folder = null;
        };
        l.searches += 1;
        const q = std.mem.trim(u8, l.queryText(), " ");
        l.calc_value = null;
        l.calc_zero = false;
        if (calc.evaluate(q)) |r| {
            if (r.operations > 0) {
                l.calc_value = r.value;
                const text = calc.format(&l.calc_text, r.value);
                l.calc_len = text.len;
                if (@intFromPtr(text.ptr) != @intFromPtr(&l.calc_text)) {
                    for (0..text.len) |ci| l.calc_text[ci] = text[ci];
                }
            }
        } else |err| if (err == error.DivisionByZero) {
            l.calc_zero = true;
        }
        l.entries.clearRetainingCapacity();
        l.n_frequent = 0;
        if (q.len > 0) {
            l.populateQuery(gpa, list, q);
        } else if (l.open_folder) |fi| {
            for (list, 0..) |app, i| {
                if (l.store.isDeleted(app.id) or l.store.isHidden(app.id)) continue;
                if (l.store.folderOfApp(app.id) == fi) {
                    l.entries.append(gpa, .{ .kind = .app, .app = @intCast(i) }) catch break;
                }
            }
        } else switch (l.filter) {
            .hidden => {
                for (list, 0..) |app, i| {
                    if (l.store.isHidden(app.id) and !l.store.isDeleted(app.id)) {
                        l.entries.append(gpa, .{ .kind = .app, .app = @intCast(i) }) catch break;
                    }
                }
            },
            .frequent => {
                var top: [24]u16 = undefined;
                for (appsearch.frequent(&l.usage, list, &top)) |idx| {
                    if (idx < list.len and !l.store.isDeleted(list[idx].id) and
                        !l.store.isHidden(list[idx].id))
                    {
                        l.entries.append(gpa, .{ .kind = .app, .app = idx }) catch break;
                    }
                }
            },
            .tag => if (l.pages.find(l.active_tag.slice())) |pi| {
                for (list, 0..) |app, i| {
                    if (l.store.isDeleted(app.id) or l.store.isHidden(app.id)) continue;
                    if (l.pages.items[pi].shows(app.id, l.appTag(i))) {
                        l.entries.append(gpa, .{ .kind = .app, .app = @intCast(i) }) catch break;
                    }
                }
            },
            .all => l.populateAll(gpa, list),
        }
        l.selected = 0;
        l.relayout();
        l.scroll = 0;
        l.scroll_target = 0;
    }

    fn populateQuery(
        l: *Launcher,
        gpa: std.mem.Allocator,
        list: []const apps_mod.App,
        q: []const u8,
    ) void {
        const Scored = struct { app: u16, score: i32, count: u32 };
        var scored: std.ArrayList(Scored) = .empty;
        defer scored.deinit(gpa);
        for (list, 0..) |app, i| {
            if (l.store.isDeleted(app.id) or l.store.isHidden(app.id)) continue;
            const m = if (i < l.meta.items.len) l.meta.items[i].initialsText() else "";
            var sc = appsearch.rank(app, m, q);
            const cat = if (i < l.meta.items.len) l.meta.items[i].category else "";
            const tag = l.store.effectiveTag(app.id, cat);
            if (sc == 0 and tag.len > 0 and (std.mem.indexOf(
                u8,
                tag,
                q,
            ) != null or appicons.containsIgnoreCase(lui.tagLabel(tag), q))) sc = 20;
            if (sc > 0) {
                scored.append(gpa, .{
                    .app = @intCast(i), .score = sc, .count = l.usage.count(app.id),
                }) catch break;
            }
        }
        std.mem.sort(Scored, scored.items, {}, struct {
            fn less(_: void, a: Scored, b: Scored) bool {
                if (a.score != b.score) return a.score > b.score;
                if (a.count != b.count) return a.count > b.count;
                return a.app < b.app;
            }
        }.less);
        for (scored.items) |s| l.entries.append(gpa, .{ .kind = .app, .app = s.app }) catch break;
    }

    fn populateAll(l: *Launcher, gpa: std.mem.Allocator, list: []const apps_mod.App) void {
        if (l.view == .grid and !l.store.hasCustomOrder()) {
            var top: [16]u16 = undefined;
            const cols = @min(top.len, l.gridCols());
            for (appsearch.frequent(&l.usage, list, top[0..cols])) |idx| {
                if (idx >= list.len) continue;
                if (l.store.isDeleted(list[idx].id) or l.store.isHidden(list[idx].id)) continue;
                l.entries.append(gpa, .{ .kind = .app, .app = idx, .frequent = true }) catch break;
                l.n_frequent += 1;
            }
        }
        const Ranked = struct { entry: Entry, ord: usize, seq: usize };
        var items: std.ArrayList(Ranked) = .empty;
        defer items.deinit(gpa);
        var kbuf: [104]u8 = undefined;
        var seq: usize = 0;
        for (0..l.store.folder_n) |fi| {
            const okey = store_mod.folderKey(&kbuf, l.store.folders[fi].id.slice());
            const ord = l.store.orderIndex(okey) orelse (0x10000 + seq);
            items.append(gpa, .{
                .entry = .{ .kind = .folder, .folder_idx = @intCast(fi) },
                .ord = ord, .seq = seq,
            }) catch break;
            seq += 1;
        }
        for (list, 0..) |app, i| {
            if (l.store.isDeleted(app.id) or l.store.isHidden(app.id)) continue;
            if (l.store.folderOfApp(app.id) != null) continue;
            const okey = store_mod.appKey(&kbuf, app.id);
            const ord = l.store.orderIndex(okey) orelse (0x20000 + seq);
            items.append(gpa, .{
                .entry = .{ .kind = .app, .app = @intCast(i) },
                .ord = ord, .seq = seq,
            }) catch break;
            seq += 1;
        }
        std.mem.sort(Ranked, items.items, {}, struct {
            fn less(_: void, a: Ranked, b: Ranked) bool {
                if (a.ord != b.ord) return a.ord < b.ord;
                return a.seq < b.seq;
            }
        }.less);
        for (items.items) |it| l.entries.append(gpa, it.entry) catch break;
    }

    pub fn collectOrderKeys(
        l: *const Launcher,
        out: *[store_mod.max_order]store_mod.OrderKey,
    ) usize {
        const list = l.shell.apps.list.items;
        var n: usize = 0;
        var kbuf: [104]u8 = undefined;
        for (l.entries.items) |e| {
            if (e.frequent or n >= out.len) continue;
            const okey = switch (e.kind) {
                .folder => if (e.folder_idx < l.store.folder_n)
                    store_mod.folderKey(&kbuf, l.store.folders[e.folder_idx].id.slice())
                else
                    "",
                .app => if (e.app < list.len) store_mod.appKey(&kbuf, list[e.app].id) else "",
            };
            if (okey.len > 0) {
                out[n].set(okey);
                n += 1;
            }
        }
        return n;
    }

    fn gridCols(l: *const Launcher) usize {
        const w = @min(grid_size[0], l.surf[0] - 2 * margin) - 2 * pad + 2 * tile_in;
        return @max(1, @as(usize, @intFromFloat(@floor(w / cell_w))));
    }

    fn relayout(l: *Launcher) void {
        const n = l.entries.items.len;
        l.rects.resize(l.shell.gpa, n) catch {
            l.entries.shrinkRetainingCapacity(l.rects.items.len);
        };
        const rects = l.rects.items[0..l.entries.items.len];
        const w = l.viewport().w;
        l.place = if (l.view == .grid) placeGrid(rects, l.n_frequent, w) else placeList(rects, w);
        for (l.entries.items, rects) |*e, r| e.rect = r;
    }

    pub fn setView(l: *Launcher, v: View, save: bool) void {
        if (save and l.shell.config.current.launcher.view != v) {
            l.shell.config.current.launcher.view = v;
            const literal = if (v == .grid) "\"grid\"" else "\"list\"";
            _ = l.shell.config.save("launcher", "view", literal);
        }
        if (l.view == v) return;
        const keep: ?u16 = if (l.entryOf(l.selected)) |i|
            if (l.entries.items[i].kind == .app) l.entries.items[i].app else null
        else
            null;
        l.view = v;
        if (!l.isOpen()) return;
        l.search();
        if (keep) |app| for (l.entries.items, 0..) |e, i| {
            if (e.kind == .app and e.app == app and !e.frequent) {
                l.selected = l.base() + i;
                break;
            }
        };
        l.ensureVisible(true);
        l.scroll = l.scroll_target;
        const s = l.surface.?;
        s.setInput(&.{l.panelRect()});
        s.animateAfterBuild(tag_content, .{
            .property = .opacity, .from = .{ 0, 0 }, .to = .{ 1, 1 },
            .duration_ms = theme.t_base_ms, .curve = theme.out,
        });
        s.invalidate();
    }

    fn imeStart(l: *Launcher) void {
        const s = l.surface orelse return;
        l.shell.textinput.want(.{
            .context = l, .surface = s.surface,
            .commit = imeCommit, .preedit = imePreedit, .delete = imeDelete,
        });
    }

    fn imeStop(l: *Launcher) void {
        l.shell.textinput.unwant(l);
        l.preedit_len = 0;
    }

    fn insert(l: *Launcher, text: []const u8) void {
        if (l.prompt != .none) {
            if (text.len == 0 or l.prompt_len + text.len > max_prompt) return;
            for (text, 0..) |ch, i| l.prompt_buf[l.prompt_len + i] = ch;
            l.prompt_len += text.len;
            if (l.surface) |s| s.invalidate();
            return;
        }
        if (text.len == 0 or l.query_len + text.len > max_query) return;
        var next: [max_query]u8 = undefined;
        for (0..l.query_len) |i| next[i] = l.query[i];
        for (0..text.len) |i| next[l.query_len + i] = text[i];
        l.setQuery(next[0 .. l.query_len + text.len]);
    }

    fn setQuery(l: *Launcher, text: []const u8) void {
        const n = @min(text.len, max_query);
        for (0..n) |i| l.query[i] = text[i];
        l.query_len = n;
        l.glide = false;
        l.closeOverlays();
        l.search();
        if (l.surface) |s| s.invalidate();
    }

    fn select(l: *Launcher, flat: usize) void {
        if (flat >= l.total()) return;
        l.selected = flat;
        l.glide = true;
        l.ensureVisible(false);
        if (l.surface) |s| s.invalidate();
    }

    fn move(l: *Launcher, dir: Dir) void {
        if (l.total() == 0) return;
        const e = l.entryOf(l.selected) orelse {
            if ((dir == .down or dir == .right) and l.entries.items.len > 0) l.select(l.base());
            return;
        };
        const d: Dir = if (l.view == .list and (dir == .left or dir == .right)) return else dir;
        if (neighbor(l.rects.items[0..l.entries.items.len], e, d)) |next| {
            l.select(l.base() + next);
        } else if ((d == .up or d == .left) and l.hasCalc()) l.select(0);
    }

    fn ensureVisible(l: *Launcher, now: bool) void {
        const i = l.entryOf(l.selected) orelse return l.scrollTo(0, now);
        const r = l.entries.items[i].rect;
        const vh = l.viewport().h;
        var top = r.y - 6;
        for (l.place.headers) |hy| if (hy >= 0 and @abs(r.y - (hy + head_h)) < 0.5) {
            top = hy;
        };
        if (i < l.place.cols or r.y < 1) top = 0;
        const bottom = r.y + r.h + 6;
        var goal = l.scroll_target;
        if (top < goal) goal = top else if (bottom > goal + vh) goal = bottom - vh;
        l.scrollTo(goal, now);
    }

    fn scrollTo(l: *Launcher, goal: f32, now: bool) void {
        const g = std.math.clamp(goal, 0, l.maxScroll());
        if (l.scroll == l.scroll_target) l.scroll_ns = loop.nowNs();
        l.scroll_target = g;
        if (now or config.reduce_motion) l.scroll = g;
        if (l.surface) |s| s.invalidate();
    }

    fn activate(l: *Launcher, flat: usize) void {
        if (flat >= l.total()) return;
        const i = l.entryOf(flat) orelse return l.copyResult();
        const e = l.entries.items[i];
        if (e.kind == .folder) {
            l.open_folder = e.folder_idx;
            l.closeOverlays();
            l.search();
            if (l.surface) |s| s.invalidate();
            return;
        }
        const sh = l.shell;
        if (e.app >= sh.apps.list.items.len) return;
        const app = sh.apps.list.items[e.app];
        l.usage.bump(app.id);
        sh.apps.launch(app);
        l.close();
    }

    fn hasWlCopy(l: *Launcher) bool {
        if (l.wl_copy == null) l.wl_copy = onPath("wl-copy");
        return l.wl_copy.?;
    }

    fn copyResult(l: *Launcher) void {
        if (l.calc_value == null or !l.hasWlCopy()) return;
        _ = proc.launch(&.{ "wl-copy", "--", l.calc_text[0..l.calc_len] });
        l.close();
    }

    pub fn openPrompt(l: *Launcher, kind: lui.PromptKind, initial: []const u8) void {
        l.menu_kind = .none;
        l.prompt = kind;
        const n = @min(initial.len, max_prompt);
        for (0..n) |i| l.prompt_buf[i] = initial[i];
        l.prompt_len = n;
        l.preedit_len = 0;
        if (l.surface) |s| s.invalidate();
    }

    fn commitPrompt(l: *Launcher) void {
        const txt = std.mem.trim(u8, l.promptText(), " \t\r\n");
        switch (l.prompt) {
            .none => {},
            .new_folder => {
                const aid: ?[]const u8 = if (l.prompt_app_id.len > 0)
                    l.prompt_app_id.slice()
                else
                    null;
                _ = l.store.createFolder(
                    if (txt.len > 0) txt else i18n.t("surfaces.common.new_folder"),
                    aid,
                    null,
                );
                l.prompt_app_id.len = 0;
            },
            .rename_folder => {
                if (txt.len > 0) l.store.renameFolder(l.prompt_folder_idx, txt);
            },
            .edit_tag => {
                if (l.prompt_app_id.len > 0) l.store.setTag(l.prompt_app_id.slice(), txt);
            },
        }
        l.prompt = .none;
        l.prompt_len = 0;
        l.preedit_len = 0;
        l.search();
        if (l.surface) |s| s.invalidate();
    }

    fn key(l: *Launcher, sym: u32, text: []const u8, ctrl: bool, shift: bool) void {
        if (l.prompt != .none) {
            switch (sym) {
                0xff1b => {
                    l.prompt = .none;
                    l.prompt_len = 0;
                    l.preedit_len = 0;
                },
                0xff0d, 0xff8d => l.commitPrompt(),
                0xff08 => {
                    if (l.prompt_len == 0) return;
                    if (ctrl) {
                        l.prompt_len = 0;
                    } else {
                        var n = l.prompt_len;
                        while (n > 0) {
                            n -= 1;
                            if (l.prompt_buf[n] & 0xC0 != 0x80) break;
                        }
                        l.prompt_len = n;
                    }
                },
                else => {
                    if (ctrl and sym == 'u') {
                        l.prompt_len = 0;
                    } else if (!ctrl and text.len > 0 and text[0] >= 0x20 and text[0] != 0x7f) {
                        l.insert(text);
                    }
                },
            }
            if (l.surface) |s| s.invalidate();
            return;
        }
        if (l.menu_kind != .none) {
            if (sym == 0xff1b) {
                l.menu_kind = .none;
                l.menu_sub_folders = false;
                l.menu_sub_pages = false;
                l.menu_confirm_del = false;
                if (l.surface) |s| s.invalidate();
            }
            return;
        }
        switch (sym) {
            0xff1b => {
                if (l.open_folder != null) {
                    l.open_folder = null;
                    l.search();
                    if (l.surface) |s| s.invalidate();
                    return;
                }
                return l.close();
            },
            0xff0d, 0xff8d => return l.activate(l.selected),
            0xff52 => return l.move(.up),
            0xff54 => return l.move(.down),
            0xff51 => return l.move(.left),
            0xff53 => return l.move(.right),
            0xff09, 0xfe20 => return l.setView(if (l.view == .grid) .list else .grid, true),
            0xff50 => return l.select(0),
            0xff57 => return l.select(l.total() -| 1),
            0xff55, 0xff56 => {
                const vh = l.viewport().h;
                l.scrollTo(l.scroll_target + (if (sym == 0xff55) -vh else vh), false);
                return;
            },
            0xff08 => {
                if (l.query_len == 0) return;
                var n = l.query_len;
                if (ctrl) n = 0 else {
                    while (n > 0) {
                        n -= 1;
                        if (l.query[n] & 0xC0 != 0x80) break;
                    }
                }
                return l.setQuery(l.query[0..n]);
            },
            else => {},
        }
        _ = shift;
        if (ctrl) {
            if (sym >= '1' and sym <= '9') {
                const i: usize = sym - '1';
                if (i < l.entries.items.len) l.activate(l.base() + i);
            } else if (sym == 'u') l.setQuery("");
            return;
        }
        if (text.len == 0 or text[0] < 0x20 or text[0] == 0x7f) return;
        l.insert(text);
    }

    pub fn command(l: *Launcher, rest: []const u8, w: *std.Io.Writer) void {
        const eql = std.mem.eql;
        var words = std.mem.tokenizeScalar(u8, rest, ' ');
        const verb = words.next() orelse "";
        if (verb.len == 0 or eql(u8, verb, "toggle")) {
            l.toggle(null);
        } else if (eql(u8, verb, "open")) {
            l.open(null);
        } else if (eql(u8, verb, "close")) {
            l.close();
        } else if (eql(u8, verb, "state")) {
            return l.describe(w);
        } else if (eql(u8, verb, "query")) {
            const at = std.mem.indexOf(u8, rest, "query").? + "query".len;
            const text = std.mem.trimStart(u8, rest[at..], " ");
            l.setQuery(text);
        } else if (eql(u8, verb, "view")) {
            const v = std.meta.stringToEnum(View, words.next() orelse "") orelse {
                w.writeAll("launcher view grid|list\n") catch {};
                return;
            };
            l.setView(v, true);
        } else {
            w.print("unknown launcher command: {s}\n", .{verb}) catch {};
            return;
        }
        w.writeAll("ok\n") catch {};
    }

    pub fn describe(l: *Launcher, w: *std.Io.Writer) void {
        const sh = l.shell;
        const p = l.panelRect();
        const vp = l.viewport();
        const ox = (l.out_size[0] - l.surf[0]) / 2;
        const oy = (l.out_size[1] - l.surf[1]) / 2;
        const calc_shown: []const u8 = if (l.calc_value != null)
            l.calc_text[0..l.calc_len]
        else if (l.calc_zero)
            "division-by-zero"
        else
            "-";
        w.print(
            "launcher open={} focused={} view={s} output={s} query=\"{s}\" " ++
                "selected={d} total={d} entries={d} frequent={d} calc={s} searches={d} " ++
                "surface={d:.0}x{d:.0} origin={d:.1},{d:.1} " ++
                "panel={d:.1},{d:.1},{d:.1},{d:.1} viewport={d:.1},{d:.1},{d:.1},{d:.1} " ++
                "scroll={d:.1} target={d:.1} content_h={d:.1} cols={d} wl_copy={}\n",
            .{
                l.isOpen(),       l.focused,        @tagName(l.view),
                if (l.output) |o| o.nameText() else "-",
                l.queryText(),    l.selected,       l.total(),
                l.entries.items.len, l.n_frequent,  calc_shown,
                l.searches,       l.surf[0],        l.surf[1],
                ox,               oy,               p.x,
                p.y,              p.w,              p.h,
                vp.x,             vp.y,             vp.w,
                vp.h,             l.scroll,         l.scroll_target,
                l.place.content_h, l.place.cols,    l.hasWlCopy(),
            },
        ) catch {};
        const t = &sh.textinput;
        w.print(
            "ime available={} enabled={} preedit=\"{s}\" commits={d} preedits={d} " ++
                "cursor={d},{d},{d},{d} key_repeat_rate={d} key_repeat_delay={d} " ++
                "key_repeats={d}\n",
            .{
                t.available(),  t.active(),      l.preeditText(),
                t.commits,      t.preedits,      t.cursor.x,
                t.cursor.y,     t.cursor.w,      t.cursor.h,
                sh.repeat.rate, sh.repeat.delay_ms, sh.repeat.count,
            },
        ) catch {};
        if (!l.isOpen()) return;
        const g = l.segHalf(.grid);
        const li = l.segHalf(.list);
        const fr = l.fieldRect();
        w.print(
            "control field={d:.1},{d:.1},{d:.1},{d:.1} " ++
                "grid={d:.1},{d:.1},{d:.1},{d:.1} list={d:.1},{d:.1},{d:.1},{d:.1}\n",
            .{ fr.x, fr.y, fr.w, fr.h, g.x, g.y, g.w, g.h, li.x, li.y, li.w, li.h },
        ) catch {};
        if (l.hasCalc()) {
            const r = l.calcRect();
            w.print(
                "item 0 kind=calc selected={} rect={d:.1},{d:.1},{d:.1},{d:.1} value={s}\n",
                .{ l.selected == 0, r.x, r.y, r.w, r.h, calc_shown },
            ) catch {};
        }
        const list = sh.apps.list.items;
        for (l.entries.items, 0..) |e, i| {
            const r = l.visibleRect(e.rect) orelse continue;
            const flat = l.base() + i;
            if (e.kind == .folder) {
                const nm = if (e.folder_idx < l.store.folder_n)
                    l.store.folders[e.folder_idx].name.slice()
                else
                    "folder";
                w.print(
                    "item {d} kind=folder selected={} rect={d:.1},{d:.1},{d:.1},{d:.1} name={s}\n",
                    .{ flat, flat == l.selected, r.x, r.y, r.w, r.h, nm },
                ) catch {};
                continue;
            }
            const app = if (e.app < list.len)
                list[e.app]
            else
                apps_mod.App{ .id = "-", .name = "-" };
            const sec = if (e.frequent) "frequent" else "all";
            w.print(
                "item {d} kind=app section={s} selected={} rect={d:.1},{d:.1},{d:.1},{d:.1} " ++
                    "id={s} name={s}\n",
                .{ flat, sec, flat == l.selected, r.x, r.y, r.w, r.h, app.id, app.name },
            ) catch {};
        }
    }

    fn visibleRect(l: *const Launcher, r: Rect) ?Rect {
        const vp = l.viewport();
        const y = vp.y + r.y - l.scroll;
        const top = @max(y, vp.y);
        const bottom = @min(y + r.h, vp.y + vp.h);
        if (bottom - top < 1) return null;
        return .{ .x = vp.x + r.x, .y = top, .w = r.w, .h = bottom - top };
    }
};

fn launcherOf(context: *anyopaque) *Launcher {
    return @ptrCast(@alignCast(context));
}

fn onTimer(context: *anyopaque) void {
    const l = launcherOf(context);
    if (!l.closing) return;
    const s = l.surface orelse return;
    // First the hidden surface frees its buffers. The surface stays for a fast reopen.
    if (!s.hidden_shm) {
        s.suspendHidden();
        l.timer.after(if (s.hidden_shm) keep_ms - suspend_ms else 100);
        return;
    }
    l.destroySurface();
}

fn imeCommit(context: *anyopaque, text: []const u8) void {
    const l = launcherOf(context);
    if (!l.isOpen()) return;
    var buffer: [max_query]u8 = undefined;
    var n: usize = 0;
    for (text) |ch| if (ch >= 0x20 and ch != 0x7f and n < buffer.len) {
        buffer[n] = ch;
        n += 1;
    };
    l.insert(buffer[0..n]);
}

fn imePreedit(context: *anyopaque, text: []const u8, cursor_begin: i32, _: i32) void {
    const l = launcherOf(context);
    const n = @min(text.len, l.preedit.len);
    if (n == l.preedit_len and std.mem.eql(u8, l.preeditText(), text[0..n]) and
        cursor_begin == l.preedit_cursor) return;
    for (0..n) |i| l.preedit[i] = text[i];
    l.preedit_len = n;
    l.preedit_cursor = cursor_begin;
    if (l.surface) |s| s.invalidate();
}

fn imeDelete(context: *anyopaque, before: u32, _: u32) void {
    const l = launcherOf(context);
    if (!l.isOpen()) return;
    if (l.prompt != .none) {
        l.prompt_len = textinput.deleteBefore(l.promptText(), before);
        if (l.surface) |s| s.invalidate();
        return;
    }
    l.setQuery(l.query[0..textinput.deleteBefore(l.queryText(), before)]);
}

fn cleared(ctx: *anyopaque) void {
    const l = launcherOf(ctx);
    if (!l.isOpen()) return;
    l.grab_closed_ns = loop.nowNs();
    l.close();
}

// --- drawing ---------------------------------------------------------------------

fn stepScroll(l: *Launcher, ui: *Ui) void {
    if (l.scroll == l.scroll_target) return;
    const now = ui.now_ns;
    const dt_ms = std.math.clamp(
        @as(f32, @floatFromInt(now -| l.scroll_ns)) / std.time.ns_per_ms, 0, 50,
    );
    l.scroll_ns = now;
    const k = 1 - @exp(-dt_ms / 70);
    l.scroll += (l.scroll_target - l.scroll) * k;
    if (@abs(l.scroll_target - l.scroll) < 0.5) l.scroll = l.scroll_target;
    if (l.scroll != l.scroll_target) ui.retry = true;
}

/// True when the panel must be drawn: while open and during the close fade.
/// After the fade the closed launcher is a hidden cache surface without
/// keyboard and input. A redraw of all surfaces (config reload, wallpaper
/// palette) gives it a new canvas without the fade track, so it must draw
/// nothing. Else it shows a panel that Esc and clicks cannot close.
fn drawsPanel(closing: bool, closed_ns: u64, now_ns: u64) bool {
    return !closing or now_ns -| closed_ns < close_ms * std.time.ns_per_ms;
}

fn build(context: *anyopaque, ui: *Ui) void {
    const l = launcherOf(context);
    if (!drawsPanel(l.closing, l.closed_ns, ui.now_ns)) return;
    stepScroll(l, ui);
    const panel = l.panelRect();
    ui.push(tag_root, .{});
    ui.glass(panel, .l3, theme.r_xl);
    // Make the panel almost opaque. Text then has good contrast on any
    // wallpaper. The 1 px inset keeps the glass rim visible.
    const fill = theme.rgb(theme.base_bg_hex, 0.80);
    ui.box(0, ui_mod.inset(panel, 1), @max(0, theme.r_xl - 1), fill);
    ui.hit(panel, lui.id_panel_bg);
    ui.push(tag_content, .{});
    drawField(l, ui);
    if (l.hasCalc()) {
        drawCalc(l, ui);
    } else if (l.showFilterBar()) {
        lui.drawFilterBar(l, ui, l.filterRect());
    }
    drawBody(l, ui);
    if (ui.hover == lui.id_manage and l.menu_kind == .none) lui.drawManageTip(ui, l.manage_rect);
    if (l.menu_kind != .none) lui.drawContextMenu(l, ui, panel);
    if (l.prompt != .none) lui.drawPrompt(l, ui, panel);
    ui.pop();
    ui.pop();
}

fn tail(ui: *Ui, value: []const u8, w: f32, size: f32) []const u8 {
    if (ui.textWidth(value, size, .regular) <= w) return value;
    var start: usize = 0;
    while (start < value.len) {
        start += 1;
        while (start < value.len and value[start] & 0xC0 == 0x80) start += 1;
        if (ui.textWidth(value[start..], size, .regular) <= w) return value[start..];
    }
    return "";
}

fn drawField(l: *Launcher, ui: *Ui) void {
    const field = l.fieldRect();
    const edge = if (l.query_len > 0) theme.alpha(theme.accent, 0.55) else theme.outline;
    ui.boxEdge(0, field, theme.r_m, theme.card, edge);
    ui.hit(field, id_field);
    ui.icon(
        .{ .x = field.x + 15, .y = field.y + (field.h - 18) / 2, .w = 18, .h = 18 },
        .search,
        if (l.query_len > 0) theme.accent else theme.text_secondary,
    );
    const tx = field.x + 44;
    const clear_w: f32 = if (l.query_len > 0) 32 else 0;
    const tw = field.w - 58 - clear_w;
    const size = theme.title2;
    const q = l.queryText();
    const pre = if (l.prompt == .none) l.preeditText() else "";
    const full = if (pre.len > 0) ui.fmt("{s}{s}", .{ q, pre }) else q;
    const shown = tail(ui, full, tw, size);
    const cut = full.len - shown.len;
    if (full.len == 0) {
        ui.label(
            .{ .x = tx, .y = field.y, .w = tw, .h = field.h },
            i18n.t("surfaces.launcher.search"), size, theme.text_tertiary, .regular, .start,
        );
    } else {
        ui.label(
            .{ .x = tx, .y = field.y, .w = tw, .h = field.h },
            shown, size, theme.text_primary, .regular, .start,
        );
    }
    if (l.prompt == .none) {
        var caret_at = full.len;
        if (pre.len > 0) {
            const p0 = tx + if (cut < q.len)
                ui.textWidth(full[cut..q.len], size, .regular)
            else
                0;
            const p1 = tx + ui.textWidth(shown, size, .regular);
            const uy = field.y + field.h / 2 + 12;
            ui.box(0, .{ .x = p0, .y = uy, .w = @max(1, p1 - p0), .h = 1.5 }, 0,
                theme.text_secondary);
            if (l.preedit_cursor >= 0) {
                caret_at = q.len + @min(pre.len, @as(usize, @intCast(l.preedit_cursor)));
            }
        }
        const cw = if (caret_at > cut) ui.textWidth(full[cut..caret_at], size, .regular) else 0;
        const cy = field.y + (field.h - 22) / 2;
        const caret: Rect = .{ .x = tx + cw + 1, .y = cy, .w = 1.5, .h = 22 };
        ui.box(0, caret, 0, theme.accent);
        l.shell.textinput.setCursor(l, .{
            .x = @intFromFloat(caret.x), .y = @intFromFloat(caret.y),
            .w = 2, .h = @intFromFloat(caret.h),
        });
    }
    if (l.query_len > 0) {
        const cy = field.y + (field.h - 26) / 2;
        const cr: Rect = .{ .x = field.x + field.w - 34, .y = cy, .w = 26, .h = 26 };
        _ = ui.button(lui.id_clear_query, cr, 13);
        ui.icon(ui_mod.centered(cr, 12, 12), .close, theme.text_secondary);
    }
    // View toggle: a track with a sliding thumb under the selected view,
    // the same parts as the segmented choice of the settings program.
    const seg = l.segRect();
    const track_fill = if (theme.is_light) theme.track else theme.inner_shadow;
    const thumb_fill = if (theme.is_light)
        theme.rgb(0xFFFFFF, 0.94)
    else
        theme.alpha(theme.rim_top, 0.24);
    const in_rad = theme.controlRadius(seg.h - 8);
    ui.boxEdge(0, seg, theme.trackRadius(seg.h), track_fill, theme.outline);
    ui.glide(tag_seg, l.segHalf(l.view), in_rad, thumb_fill);
    for ([_]View{ .grid, .list }) |v| {
        const r = l.segHalf(v);
        const id = if (v == .grid) id_grid else id_list;
        if (ui.hover == id and l.view != v) ui.box(0, r, in_rad, theme.hover);
        ui.hit(r, id);
        const ic_col = if (l.view == v) theme.accent else theme.text_secondary;
        ui.icon(ui_mod.centered(r, 18, 18), if (v == .grid) .grid else .list, ic_col);
    }
    lui.drawManage(l, ui, l.manageRect());
}

fn selectionBox(l: *const Launcher, ui: *Ui, r: Rect) void {
    const moving = l.scroll != l.scroll_target;
    const edge_a: f32 = if (theme.is_light) 0.36 else 0.30;
    ui.scene.item(tag_select, .{ .box = .{
        .rect = r,
        .radii = @splat(theme.r_m),
        .fill = .{ .color = theme.selection },
        .edge = .{ .color = theme.alpha(theme.accent, edge_a), .width = 1 },
        .ease = if (l.glide and !moving and !config.reduce_motion) theme.glide else null,
    } });
}

fn drawCalc(l: *Launcher, ui: *Ui) void {
    const r = l.calcRect();
    const selected = l.selected == 0;
    ui.boxEdge(0, r, theme.r_m, theme.card, theme.outline);
    if (selected) selectionBox(l, ui, r);
    if (ui.hover == id_calc and !selected) ui.box(0, r, theme.r_m, theme.hover);
    ui.hit(r, id_calc);
    ui.icon(.{ .x = r.x + 18, .y = r.y + (r.h - 22) / 2, .w = 22, .h = 22 }, .calculator, theme.accent);
    const tx = r.x + 56;
    if (l.calc_zero) {
        ui.label(.{
            .x = tx,
            .y = r.y,
            .w = r.w - 72,
            .h = r.h,
        }, i18n.t("surfaces.launcher.div_zero"), theme.title2, theme.warning, .medium, .start);
        return;
    }
    var hint_w: f32 = 0;
    if (l.hasWlCopy()) {
        const hint = i18n.t("surfaces.common.copy");
        hint_w = ui.textWidth(hint, theme.footnote, .medium) + 18;
        const hr: Rect = .{
            .x = r.x + r.w - 16 - hint_w, .y = r.y + (r.h - 24) / 2, .w = hint_w, .h = 24,
        };
        ui.boxEdge(0, hr, 12, theme.card, theme.outline);
        ui.label(hr, hint, theme.footnote, theme.text_secondary, .medium, .center);
    }
    const value = ui.fmt("= {s}", .{l.calc_text[0..l.calc_len]});
    ui.fitted(.{ .x = tx, .y = r.y, .w = r.w - (tx - r.x) - hint_w - 30, .h = r.h },
        value, 24, theme.text_primary, .bold, .start);
}

fn drawBody(l: *Launcher, ui: *Ui) void {
    const sh = l.shell;
    const vp = l.viewport();
    const list = sh.apps.list.items;
    const fade_b: f32 = if (l.scroll > 0.5 and l.scroll < l.maxScroll() - 0.5) 20 else 0;
    const fade: ?[4]f32 = if (l.scroll > 0.5) .{ 16, 0, fade_b, 0 } else null;
    ui.push(tag_body, .{ .clip = .{ .rect = vp, .radius = 0 }, .fade = fade });
    if (l.entries.items.len == 0) {
        if (!l.hasCalc()) {
            const text: []const u8 = if (l.filter == .hidden)
                i18n.t("surfaces.launcher.no_hidden")
            else if (l.open_folder != null)
                i18n.t("surfaces.launcher.empty_folder")
            else if (list.len == 0)
                i18n.t("surfaces.launcher.no_apps")
            else
                i18n.t("surfaces.launcher.no_match");
            ui.label(.{ .x = vp.x, .y = vp.y + 44, .w = vp.w, .h = 24 }, text,
                theme.body, theme.text_tertiary, .regular, .center);
        }
        ui.pop();
        return;
    }
    // The frequent row sits on a shelf. The shelf is a card behind the
    // compact tiles, so the row looks different from the main grid.
    if (l.view == .grid and l.n_frequent > 0 and l.place.headers[0] >= 0) {
        const sy = vp.y + l.place.headers[0] + head_h - l.scroll;
        const shelf: Rect = .{ .x = vp.x, .y = sy, .w = vp.w, .h = freq_h };
        ui.boxEdge(0, shelf, theme.r_l, theme.card, theme.outline);
    }
    const names = [2][]const u8{
        i18n.t("surfaces.launcher.frequent"),
        i18n.t("surfaces.launcher.all"),
    };
    for (l.place.headers, names) |hy, name| {
        if (hy < 0) continue;
        const y = vp.y + hy - l.scroll;
        if (y + head_h < vp.y or y > vp.y + vp.h) continue;
        const hr: Rect = .{ .x = vp.x + tile_in + 2, .y = y + 2, .w = vp.w - 16, .h = head_h - 6 };
        ui.label(hr, name, theme.footnote, theme.text_secondary, .bold, .start);
    }
    const quiet = l.menu_kind == .none and l.prompt == .none and !l.drag_active;
    const hover_entry = ui.hover >= id_entry and ui.hover < id_entry + 0xF000;
    var tip: ?struct { r: Rect, name: []const u8 } = null;
    for (l.entries.items, 0..) |e, i| {
        const y = vp.y + e.rect.y - l.scroll;
        if (y + e.rect.h < vp.y or y > vp.y + vp.h) continue;
        const r: Rect = .{ .x = vp.x + e.rect.x, .y = y, .w = e.rect.w, .h = e.rect.h };
        const flat = l.base() + i;
        const id = id_entry + @as(u32, @intCast(@min(i, 0xEFFF)));
        const cell: Rect = if (l.view == .grid)
            ui_mod.inset(r, tile_in)
        else
            .{ .x = r.x + tile_in, .y = r.y + 1, .w = r.w - 2 * tile_in, .h = r.h - 2 };
        const is_drag_src = l.drag_active and l.drag_idx == i;
        const is_drag_dst = l.drag_active and l.drag_over == i and l.drag_idx != i;
        if (flat == l.selected and !l.drag_active) {
            selectionBox(l, ui, cell);
        } else if (ui.hover == id and quiet) {
            ui.box(0, cell, theme.r_m, theme.hover);
        }
        if (is_drag_dst) {
            if (l.drag_merge) {
                ui.boxEdge(0, cell, theme.r_m, theme.alpha(theme.accent, 0.16), theme.accent);
            } else {
                const bar: Rect = .{ .x = cell.x - 2, .y = cell.y + 10, .w = 3, .h = cell.h - 20 };
                ui.box(0, bar, 1.5, theme.accent);
            }
        }
        if (l.visibleRect(e.rect)) |hit| ui.hit(hit, id);
        if (is_drag_src) ui.push(0, .{ .alpha = 0.42 });
        if (e.kind == .folder) {
            switch (l.view) {
                .grid => lui.drawFolderCell(l, ui, e.folder_idx, cell),
                .list => lui.drawFolderRow(l, ui, e.folder_idx, cell),
            }
        } else if (e.app < list.len) {
            const app = list[e.app];
            switch (l.view) {
                .grid => {
                    const lr = drawCell(l, ui, e, app, cell);
                    const hot = ui.hover == id or (flat == l.selected and !hover_entry);
                    const inside = lr.y >= vp.y and lr.y + lr.h <= vp.y + vp.h;
                    const cut = ui.textWidth(app.name, name_size, .regular) > lr.w;
                    if (hot and quiet and inside and cut) tip = .{ .r = lr, .name = app.name };
                },
                .list => drawRow(l, ui, e.app, app, cell),
            }
        }
        if (is_drag_src) ui.pop();
    }
    ui.pop();
    // The scroll bar sits in the right padding, outside the tiles.
    const sb: Rect = .{ .x = vp.x, .y = vp.y + 4, .w = vp.w + 12, .h = vp.h - 8 };
    ui.scrollbar(sb, l.place.content_h, l.scroll);
    if (tip) |t| drawNameTip(l, ui, t.r, t.name);
}

/// Show the full app name over a label that is cut with an ellipsis.
fn drawNameTip(l: *const Launcher, ui: *Ui, lr: Rect, name: []const u8) void {
    const p = l.panelRect();
    const max_w = p.w - 2 * pad;
    const w = @min(@ceil(ui.textWidth(name, name_size, .regular)) + 20, max_w);
    const x = std.math.clamp(lr.x + (lr.w - w) / 2, p.x + pad, p.x + p.w - pad - w);
    const r: Rect = .{ .x = @round(x), .y = lr.y - 4, .w = w, .h = lr.h + 8 };
    const rad = @min(theme.r_s, r.h / 2);
    ui.shadow(r, rad, theme.rgb(0, 0.28), 14, 4);
    ui.boxEdge(0, r, rad, theme.rgb(theme.base_bg_hex, 0.98), theme.outline);
    const tr: Rect = .{ .x = r.x + 10, .y = r.y, .w = r.w - 20, .h = r.h };
    ui.fitted(tr, name, name_size, theme.text_primary, .regular, .center);
}

/// Measure the opaque area of an RGBA image. Return the larger side and the
/// center, as fractions of the image size.
fn alphaBounds(img: images.Image) struct { fill: f32, c: [2]f32 } {
    var x0: u32 = img.width;
    var y0: u32 = img.height;
    var x1: u32 = 0;
    var y1: u32 = 0;
    var y: u32 = 0;
    while (y < img.height) : (y += 1) {
        const row = img.pixels[@as(usize, y) * img.width * 4 ..][0 .. @as(usize, img.width) * 4];
        var x: u32 = 0;
        while (x < img.width) : (x += 1) {
            if (row[@as(usize, x) * 4 + 3] < 24) continue;
            x0 = @min(x0, x);
            x1 = @max(x1, x);
            y0 = @min(y0, y);
            y1 = @max(y1, y);
        }
    }
    if (x1 < x0 or y1 < y0) return .{ .fill = 0, .c = .{ 0.5, 0.5 } };
    const w: f32 = @floatFromInt(img.width);
    const h: f32 = @floatFromInt(img.height);
    const bw = @as(f32, @floatFromInt(x1 - x0 + 1)) / w;
    const bh = @as(f32, @floatFromInt(y1 - y0 + 1)) / h;
    const cx = @as(f32, @floatFromInt(x0 + x1 + 1)) / 2 / w;
    const cy = @as(f32, @floatFromInt(y0 + y1 + 1)) / 2 / h;
    return .{ .fill = @max(bw, bh), .c = .{ cx, cy } };
}

/// Get the measured opaque area of an app icon. The value comes from the
/// decoded icon in the RAM cache. The function decodes at most one missing
/// icon in each frame.
fn iconFill(l: *Launcher, ui: *Ui, index: u16, name: []const u8, size: f32) ?Meta {
    if (index >= l.meta.items.len or name.len == 0) return null;
    const m = &l.meta.items[index];
    const ic = &l.shell.icons;
    const key = std.hash.Wyhash.hash(ic.pack_gen, name);
    if (m.fill_key == key) return if (m.fill > 0) m.* else null;
    const px: u32 = @max(1, @as(u32, @intFromFloat(@round(size * ui.scale))));
    var kbuf: [256]u8 = undefined;
    const ck = std.fmt.bufPrint(&kbuf, "{d}:{s}@{d}", .{ ic.pack_gen, name, @min(px, 96) }) catch
        return null;
    if (ic.cache.get(ck) == null) {
        if (ui.now_ns != 0 and l.fill_ns == ui.now_ns) {
            ui.retry = true;
            return null;
        }
        l.fill_ns = ui.now_ns;
        ic.preloadCache(name, size, ui.scale);
    }
    m.fill_key = key;
    m.fill = 0;
    const img = ic.cache.get(ck) orelse return null;
    const b = alphaBounds(img);
    m.fill = b.fill;
    m.fill_c = b.c;
    return if (m.fill > 0) m.* else null;
}

/// Draw an app icon in a square box. Icons with much empty space grow, and
/// icons that fill the whole box shrink a little. All icons then show a
/// similar visual size. The raster size stays the box size, so the icon
/// cache keys do not change.
fn drawAppIcon(l: *Launcher, ui: *Ui, index: u16, app: apps_mod.App, box: Rect) void {
    const ic = l.store.effectiveIcon(app.id, app.icon);
    var r = box;
    if (iconFill(l, ui, index, ic, box.w)) |m| {
        const s = box.w * std.math.clamp(icon_fill / m.fill, 0.9, 1.3);
        r = .{
            .x = box.x + box.w / 2 - m.fill_c[0] * s,
            .y = box.y + box.h / 2 - m.fill_c[1] * s,
            .w = s, .h = s,
        };
    }
    l.shell.icons.drawAt(ui, ic, r, box.w, app.name);
}

/// Draw one grid tile: the icon and one line of name. Return the name rect.
fn drawCell(l: *Launcher, ui: *Ui, e: Entry, app: apps_mod.App, r: Rect) Rect {
    const isz: f32 = if (e.frequent) icon_freq else icon_grid;
    const top: f32 = if (e.frequent) 9 else 12;
    const icon: Rect = .{ .x = @round(r.x + (r.w - isz) / 2), .y = r.y + top, .w = isz, .h = isz };
    drawAppIcon(l, ui, e.app, app, icon);
    if (l.store.isHidden(app.id)) {
        const br: Rect = .{ .x = icon.x + icon.w - 14, .y = icon.y - 2, .w = 16, .h = 16 };
        ui.boxEdge(0, br, 8, theme.card, theme.outline);
        ui.icon(ui_mod.centered(br, 10, 10), .eye_off, theme.text_secondary);
    }
    const gap: f32 = if (e.frequent) 6 else 8;
    const lr: Rect = .{ .x = r.x + 6, .y = icon.y + isz + gap, .w = r.w - 12, .h = 16 };
    ui.fitted(lr, app.name, name_size, theme.text_primary, .regular, .center);
    return lr;
}


fn drawRow(l: *Launcher, ui: *Ui, index: u16, app: apps_mod.App, r: Rect) void {
    const ir: Rect = .{
        .x = r.x + 10, .y = r.y + (r.h - icon_list) / 2, .w = icon_list, .h = icon_list,
    };
    drawAppIcon(l, ui, index, app, ir);
    var right = r.x + r.w - 12;
    const cat = if (index < l.meta.items.len) l.meta.items[index].category else "";
    const tag = lui.tagLabel(l.store.effectiveTag(app.id, cat));
    if (tag.len > 0) {
        const cw = ui.textWidth(tag, theme.caption, .medium) + 16;
        const pill: Rect = .{ .x = right - cw, .y = r.y + (r.h - 22) / 2, .w = cw, .h = 22 };
        ui.boxEdge(0, pill, 11, theme.card, theme.outline);
        ui.label(pill, tag, theme.caption, theme.text_secondary, .medium, .center);
        right -= cw + 10;
    }
    const tx = r.x + 54;
    const tw = @max(40, right - tx - 8);
    const comment = if (app.comment.len > 0) app.comment else appsearch.execName(app.exec);
    ui.fitted(.{ .x = tx, .y = r.y + 5, .w = tw, .h = 20 }, app.name,
        theme.body, theme.text_primary, .medium, .start);
    ui.fitted(.{ .x = tx, .y = r.y + 25, .w = tw, .h = 16 }, comment,
        theme.caption, theme.text_tertiary, .regular, .start);
}

// --- input -----------------------------------------------------------------------

fn hitEntryAt(l: *const Launcher, at: [2]f32) ?struct { idx: usize, center: bool } {
    const vp = l.viewport();
    if (at[0] < vp.x or at[0] > vp.x + vp.w or at[1] < vp.y or at[1] > vp.y + vp.h) return null;
    for (l.entries.items, 0..) |e, i| {
        const r = l.visibleRect(e.rect) orelse continue;
        if (at[0] >= r.x and at[0] <= r.x + r.w and at[1] >= r.y and at[1] <= r.y + r.h) {
            const rel_x = (at[0] - r.x) / @max(1, r.w);
            const center = rel_x >= 0.25 and rel_x <= 0.75;
            return .{ .idx = i, .center = center };
        }
    }
    return null;
}

fn finishDrag(l: *Launcher) void {
    const src_i = l.drag_idx orelse return;
    const dst_i = l.drag_over orelse return;
    if (src_i == dst_i or src_i >= l.entries.items.len or dst_i >= l.entries.items.len) return;
    const list = l.shell.apps.list.items;
    const src = l.entries.items[src_i];
    const dst = l.entries.items[dst_i];
    if (l.drag_merge and src.kind == .app and src.app < list.len and l.open_folder == null) {
        const src_id = list[src.app].id;
        if (dst.kind == .folder and dst.folder_idx < l.store.folder_n) {
            l.store.moveAppToFolder(src_id, l.store.folders[dst.folder_idx].id.slice());
            l.search();
            return;
        }
        if (dst.kind == .app and dst.app < list.len) {
            _ = l.store.createFolder(
                i18n.t("surfaces.common.new_folder"),
                src_id,
                list[dst.app].id,
            );
            l.search();
            return;
        }
    }
    var keys: [store_mod.max_order]store_mod.OrderKey = @splat(.{});
    const kn = l.collectOrderKeys(&keys);
    var sb: [104]u8 = undefined;
    var db: [104]u8 = undefined;
    const sk = entryKey(l, src, &sb);
    const dk = entryKey(l, dst, &db);
    if (sk.len > 0 and dk.len > 0) {
        l.store.reorderBefore(keys[0..kn], sk, dk);
        l.search();
    }
}

fn entryKey(l: *const Launcher, e: Entry, buf: []u8) []const u8 {
    const list = l.shell.apps.list.items;
    return switch (e.kind) {
        .folder => if (e.folder_idx < l.store.folder_n)
            store_mod.folderKey(buf, l.store.folders[e.folder_idx].id.slice())
        else
            "",
        .app => if (e.app < list.len) store_mod.appKey(buf, list[e.app].id) else "",
    };
}

fn event(context: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const l = launcherOf(context);
    if (l.closing) return;
    switch (ev) {
        .focus => |f| if (f) {
            l.focused = true;
            l.imeStart();
        } else if (l.focused) l.close(),
        .key => |k| l.key(k.sym, k.text, k.ctrl, k.shift),
        .scroll => |sc| {
            if (l.menu_kind != .none or l.prompt != .none) return;
            l.glide = false;
            l.scrollTo(l.scroll_target + sc.dy * wheel_px, false);
        },
        .press => |p| {
            if (p.button != .left) return;
            if (p.id == ui_mod.id_scrollbar) {
                const vp = l.viewport();
                l.glide = false;
                const y = l.sbar.drag(
                    true, vp.y + 4, vp.h - 8, l.place.content_h, l.scroll, p.at[1],
                );
                l.scrollTo(y, true);
                s.invalidate();
                return;
            }
            const can_drag = l.view == .grid and l.query_len == 0 and l.filter == .all and
                l.menu_kind == .none and l.prompt == .none and p.id >= id_entry;
            if (can_drag) {
                const idx = p.id - id_entry;
                if (idx < l.entries.items.len and !l.entries.items[idx].frequent) {
                    l.drag_idx = idx;
                    l.drag_start = p.at;
                    l.drag_pos = p.at;
                    l.drag_active = false;
                    l.drag_over = null;
                    l.drag_merge = false;
                }
            }
        },
        .motion => |at| {
            if (l.sbar.active) {
                const vp = l.viewport();
                l.glide = false;
                const y = l.sbar.drag(
                    false, vp.y + 4, vp.h - 8, l.place.content_h, l.scroll, at[1],
                );
                l.scrollTo(y, true);
                s.invalidate();
                return;
            }
            if (l.drag_idx) |src_i| {
                l.drag_pos = at;
                const dx = at[0] - l.drag_start[0];
                const dy = at[1] - l.drag_start[1];
                if (!l.drag_active and (dx * dx + dy * dy) > 64) l.drag_active = true;
                if (l.drag_active) {
                    if (hitEntryAt(l, at)) |hit| {
                        l.drag_over = hit.idx;
                        const src = l.entries.items[src_i];
                        const dst = l.entries.items[hit.idx];
                        l.drag_merge = src_i != hit.idx and src.kind == .app and
                            l.open_folder == null and
                            (dst.kind == .folder or hit.center);
                    } else {
                        l.drag_over = null;
                        l.drag_merge = false;
                    }
                    s.invalidate();
                }
            }
        },
        .leave => {
            l.sbar.active = false;
            l.clearDrag();
        },
        .release => |r| {
            if (l.sbar.active) {
                l.sbar.active = false;
                s.invalidate();
                return;
            }
            if (l.drag_active) {
                finishDrag(l);
                l.clearDrag();
                s.invalidate();
                return;
            }
            l.clearDrag();
            if (r.button == .right) {
                if (l.prompt != .none) return;
                l.menu_sub_folders = false;
                l.menu_sub_pages = false;
                l.menu_confirm_del = false;
                l.menu_at = r.at;
                if (r.id >= id_entry) {
                    const idx = r.id - id_entry;
                    if (idx < l.entries.items.len) {
                        const e = l.entries.items[idx];
                        if (e.kind == .folder) {
                            l.menu_kind = .folder;
                            l.menu_folder_idx = e.folder_idx;
                        } else if (e.app < l.shell.apps.list.items.len) {
                            l.menu_kind = .app;
                            l.menu_app_id.set(l.shell.apps.list.items[e.app].id);
                        }
                        s.invalidate();
                        return;
                    }
                }
                l.menu_kind = .bg;
                s.invalidate();
                return;
            }
            if (r.button != .left) return;
            if (l.prompt != .none) {
                if (r.id == lui.id_prompt_ok) {
                    l.commitPrompt();
                } else if (r.id == lui.id_prompt_cancel or r.id == lui.id_menu_bg) {
                    l.prompt = .none;
                    l.prompt_len = 0;
                    l.preedit_len = 0;
                } else if (r.id == lui.id_prompt_clear) {
                    l.prompt_len = 0;
                    l.commitPrompt();
                } else if (r.id >= lui.id_prompt_chip and
                    r.id < lui.id_prompt_chip + lui.promptTagCount(l))
                {
                    const pt = lui.promptTagAt(l, r.id - lui.id_prompt_chip);
                    const n = @min(pt.len, max_prompt);
                    for (0..n) |i| l.prompt_buf[i] = pt[i];
                    l.prompt_len = n;
                    l.commitPrompt();
                }
                s.invalidate();
                return;
            }
            if (l.menu_kind != .none) {
                if (r.id >= lui.id_menu_item and r.id < lui.id_menu_item + 32) {
                    lui.handleMenuClick(l, r.id - lui.id_menu_item);
                } else {
                    l.closeOverlays();
                }
                s.invalidate();
                return;
            }
            switch (r.id) {
                id_grid => l.setView(.grid, true),
                id_list => l.setView(.list, true),
                id_calc => l.copyResult(),
                lui.id_clear_query => l.setQuery(""),
                lui.id_folder_back => {
                    l.open_folder = null;
                    l.search();
                },
                lui.id_folder_rename => if (l.open_folder) |fi| {
                    l.prompt_folder_idx = fi;
                    const nm = if (fi < l.store.folder_n) l.store.folders[fi].name.slice() else "";
                    l.openPrompt(.rename_folder, nm);
                },
                lui.id_folder_dissolve => if (l.open_folder) |fi| {
                    l.open_folder = null;
                    l.store.dissolveFolder(fi);
                    l.search();
                },
                lui.id_filter_all => {
                    l.filter = .all;
                    l.search();
                },
                lui.id_filter_freq => {
                    l.filter = .frequent;
                    l.search();
                },
                lui.id_filter_hidden => {
                    l.filter = if (l.filter == .hidden) .all else .hidden;
                    l.search();
                },
                lui.id_manage => {
                    l.menu_sub_folders = false;
                    l.menu_sub_pages = false;
                    l.menu_confirm_del = false;
                    l.menu_at = .{
                        l.manage_rect.x + l.manage_rect.w - 196,
                        l.manage_rect.y + l.manage_rect.h + 6,
                    };
                    l.menu_kind = .manage;
                },
                else => if (r.id >= lui.id_filter_tag and r.id < lui.id_filter_tag + l.tab_n) {
                    const p = &l.pages.items[l.tabs[r.id - lui.id_filter_tag]];
                    l.filter = switch (p.kind) {
                        .all => .all,
                        .frequent => .frequent,
                        .page => .tag,
                    };
                    l.active_tag.set(p.name.slice());
                    l.search();
                } else if (r.id >= id_entry) {
                    const flat = l.base() + (r.id - id_entry);
                    l.selected = flat;
                    l.activate(flat);
                },
            }
            s.invalidate();
        },
        .closed => l.destroySurface(),
        else => {},
    }
}

// --- tests -----------------------------------------------------------------------

test "closed launcher draws nothing after the close fade" {
    const ms = std.time.ns_per_ms;
    try std.testing.expect(drawsPanel(false, 0, 99_000 * ms));
    try std.testing.expect(drawsPanel(true, 1_000 * ms, 1_000 * ms));
    try std.testing.expect(drawsPanel(true, 1_000 * ms, (1_000 + close_ms - 1) * ms));
    try std.testing.expect(!drawsPanel(true, 1_000 * ms, (1_000 + close_ms) * ms));
    try std.testing.expect(!drawsPanel(true, 1_000 * ms, 31_000 * ms));
}

test "grid places: compact frequent row, headers, stretched columns" {
    var rects: [20]Rect = undefined;
    const p = placeGrid(&rects, 3, 840);
    try std.testing.expectEqual(@as(usize, 7), p.cols);
    try std.testing.expectEqual(@as(f32, 0), p.headers[0]);
    try std.testing.expectEqual(@as(f32, head_h), rects[0].y);
    try std.testing.expectEqual(rects[0].y, rects[2].y);
    try std.testing.expectEqual(freq_h, rects[0].h);
    try std.testing.expectEqual(cell_h, rects[3].h);
    try std.testing.expect(p.headers[1] > rects[0].y + freq_h - 1);
    try std.testing.expectEqual(p.headers[1] + head_h, rects[3].y);
    try std.testing.expectEqual(rects[0].x, rects[3].x);
    try std.testing.expectEqual(rects[3].y + 2 * cell_h, rects[19].y);
    try std.testing.expectEqual(@as(f32, 0), rects[3].x);
    try std.testing.expectApproxEqAbs(@as(f32, 840), rects[9].x + rects[9].w, 0.01);
    try std.testing.expect(p.content_h >= rects[19].y + cell_h);
    const q = placeGrid(rects[0..5], 0, 840);
    try std.testing.expectEqual(@as(f32, -1), q.headers[0]);
    try std.testing.expectEqual(@as(f32, -1), q.headers[1]);
    try std.testing.expectEqual(@as(f32, 0), rects[0].y);
}

test "list places" {
    var rects: [4]Rect = undefined;
    const p = placeList(&rects, 700);
    try std.testing.expectEqual(@as(f32, 3 * row_h), rects[3].y);
    try std.testing.expectEqual(@as(f32, 700), rects[1].w);
    try std.testing.expectEqual(4 * row_h + 8, p.content_h);
}

test "grid neighbors" {
    var rects: [12]Rect = undefined;
    _ = placeGrid(&rects, 2, 4 * cell_w);
    try std.testing.expectEqual(@as(?usize, 2), neighbor(&rects, 0, .down));
    try std.testing.expectEqual(@as(?usize, 3), neighbor(&rects, 1, .down));
    try std.testing.expectEqual(@as(?usize, 1), neighbor(&rects, 5, .up));
    try std.testing.expectEqual(@as(?usize, 7), neighbor(&rects, 3, .down));
    try std.testing.expectEqual(@as(?usize, 11), neighbor(&rects, 9, .down));
    try std.testing.expectEqual(@as(?usize, null), neighbor(&rects, 10, .down));
    try std.testing.expectEqual(@as(?usize, null), neighbor(&rects, 0, .up));
    try std.testing.expectEqual(@as(?usize, 4), neighbor(&rects, 3, .right));
    try std.testing.expectEqual(@as(?usize, null), neighbor(&rects, 0, .left));
    try std.testing.expectEqual(@as(?usize, null), neighbor(&rects, 11, .right));
    var rows: [3]Rect = undefined;
    _ = placeList(&rows, 500);
    try std.testing.expectEqual(@as(?usize, 1), neighbor(&rows, 0, .down));
    try std.testing.expectEqual(@as(?usize, 1), neighbor(&rows, 2, .up));
}

test "icon alpha bounds" {
    var px: [8 * 8 * 4]u8 = @splat(0);
    for (2..6) |y| for (3..5) |x| {
        px[(y * 8 + x) * 4 + 3] = 255;
    };
    const b = alphaBounds(.{ .width = 8, .height = 8, .pixels = &px });
    try std.testing.expectEqual(@as(f32, 0.5), b.fill);
    try std.testing.expectEqual(@as(f32, 0.5), b.c[0]);
    try std.testing.expectEqual(@as(f32, 0.5), b.c[1]);
    var empty: [4 * 4 * 4]u8 = @splat(0);
    const e = alphaBounds(.{ .width = 4, .height = 4, .pixels = &empty });
    try std.testing.expectEqual(@as(f32, 0), e.fill);
}
