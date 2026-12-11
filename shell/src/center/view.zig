// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The center page of the popup (the clock opens it): calico-center inside
//! the shell. 720 × 540, L2 glass from the
//! popup, seven tabs: overview, media, calendar, wallpapers, weather,
//! system, settings. center/layout.zig builds the drawing operations from
//! the App model; this view draws them with the shell Ui, keeps the hit
//! regions and routes pointer, wheel and key input to the App. The data
//! threads (center/worker.zig) wake the shell loop through an eventfd. A
//! 1 s timer runs only while the page is open (samples, media, progress).
const std = @import("std");
const linux = std.os.linux;
const zui = @import("zui");
const theme = @import("../theme.zig");
const bar_dock = @import("../surfaces/bar_dock.zig");
const loop_mod = @import("../core/loop.zig");
const memory = @import("../core/memory.zig");
const timer_mod = @import("../core/timer.zig");
const watch_mod = @import("../core/watch.zig");
const files_core = @import("../core/files.zig");
const images = @import("../core/images.zig");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const proc = @import("../core/proc.zig");
const live_config = @import("../core/live_config.zig");
const surface_mod = @import("../core/surface.zig");
const ui_mod = @import("../ui/ui.zig");
const layout = @import("layout.zig");
const app_mod = @import("app.zig");
const wall_service = @import("../services/wallpaper.zig");
const worker_mod = @import("worker.zig");
const Shell = @import("../shell.zig").Shell;

const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Surface = surface_mod.Surface;
const App = app_mod.App;

pub const size = layout.size;
pub const tag_content = ui_mod.tag("center.content", 0);
const tag_nav_pill = ui_mod.tag("center.nav_pill", 0);
const tag_nav_edge = ui_mod.tag("center.nav_edge", 0);
const avatar_picture_key = "center:avatar";

const id_prefix: u32 = 0x0C;

/// Hit id of an action: 0x0C kind index (never 0).
pub fn idOf(a: layout.Action) u32 {
    return (id_prefix << 24) | (@as(u32, @intFromEnum(a.kind)) << 16) | a.index;
}

pub fn actionOf(id: u32) ?layout.Action {
    if (id >> 24 != id_prefix) return null;
    const raw = (id >> 16) & 0xff;
    if (raw >= std.enums.values(layout.Kind).len) return null;
    const kind: layout.Kind = @enumFromInt(raw);
    if (kind == .none) return null;
    return .{ .kind = kind, .index = @truncate(id) };
}

/// Collision-free, tab-scoped zui tag for eased interactive boxes.
pub fn boxTag(tab: layout.Tab, a: layout.Action) zui.Tag {
    if (a.kind == .none or a.kind == .wallpaper or a.kind == .wall_scroll) return 0;
    if (a.kind == .tab) return (@as(u32, 0x7D) << 24) | (@as(u32, a.index) << 1) | 1;
    const t: u32 = @as(u32, @intFromEnum(tab)) + 1;
    const k: u32 = @intFromEnum(a.kind);
    return (t << 25) | (k << 17) | (@as(u32, a.index) << 1) | 1;
}

const Placed = struct { action: layout.Action, rect: layout.Rect };

pub const Center = struct {
    shell: *Shell = undefined,
    app: ?*App = null,
    failed: bool = false,
    visible: bool = false,
    /// The tab of the next show (the bar media item opens the media tab).
    start_tab: layout.Tab = .overview,
    /// The next show has no tab bar (an island beside the Dock opens it).
    start_bare: bool = false,
    worker_handler: loop_mod.Handler = undefined,
    config_watch: watch_mod.Watch = .{},
    tick: timer_mod.Timer = .{},
    seconds: u64 = 0,
    canvas: ?*zui.Canvas = null,
    avatar_img: ?images.Image = null,
    avatar_source_hash: u64 = 0,
    avatar_uploaded: bool = false,
    uploaded_thumbs: u32 = 0,
    wall_grid: ?layout.Rect = null,
    scroll_anim_ns: u64 = 0,
    /// Action rectangles of the last build (popup-local logical pixels).
    placed: std.ArrayList(Placed) = .empty,
    /// The glass rectangle of the last build (popup surface coordinates).
    origin: [2]f32 = .{ 0, 0 },

    /// The center must not move after init (the timer points into it).
    pub fn init(c: *Center, shell: *Shell) void {
        c.* = .{ .shell = shell };
        c.tick.init(&shell.loop, c, onTick) catch {};
    }

    pub fn trimIdle(c: *Center) void {
        c.hide(); c.canvas = null;
        if (c.app) |app| app.canvasLost();
        if (c.avatar_img) |img| img.deinit(c.shell.gpa);
        c.avatar_img = null; c.avatar_source_hash = 0; c.avatar_uploaded = false;
        c.placed.clearAndFree(c.shell.gpa); memory.trimHeap();
    }

    /// Tear down the center App and its worker threads on shell shutdown.
    pub fn release(c: *Center) void {
        c.trimIdle();
        c.config_watch.deinit();
        if (c.app) |app| {
            c.shell.loop.remove(app.eventFd());
            app.deinit();
        }
        c.app = null;
        c.uploaded_thumbs = 0;
        c.wall_grid = null;
        memory.trimHeap();
    }

    pub fn deinit(c: *Center) void {
        c.release();
        c.tick.deinit(&c.shell.loop);
        c.placed.deinit(c.shell.gpa);
    }

    fn io(c: *Center) std.Io {
        return c.shell.options.io orelse std.Io.Threaded.global_single_threaded.io();
    }

    /// The App and its data threads start when the page is first opened.
    fn ensure(c: *Center) ?*App {
        if (c.app) |app| return app;
        if (c.failed) return null;
        const app = App.init(c.shell.gpa, c.io()) catch |err| {
            std.debug.print(
                "calico-shell: center page is not available: {s}\n",
                .{@errorName(err)},
            );
            c.failed = true;
            return null;
        };
        c.worker_handler = .{ .context = c, .ready = onWorker };
        c.shell.loop.add(app.eventFd(), std.os.linux.EPOLL.IN, &c.worker_handler) catch {
            app.deinit();
            c.failed = true;
            return null;
        };
        c.app = app;
        c.watchConfig(app);
        return app;
    }

    fn watchConfig(c: *Center, app: *App) void {
        if (c.config_watch.fd >= 0) return;
        const dir = std.fs.path.dirname(app.settings_path) orelse return;
        _ = files_core.makePath(dir);
        var buf: [512]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{dir}, 0) catch return;
        c.config_watch.init(&c.shell.loop, c, onConfigChange) catch return;
        c.config_watch.delay_ms = 120;
        _ = c.config_watch.add(z, linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.DELETE);
    }

    /// Set the page of the next show. `bare`: the page shows without the tab
    /// bar. An open popup changes to the page at once.
    pub fn aim(c: *Center, tab: layout.Tab, bare: bool) void {
        c.start_tab = tab;
        c.start_bare = bare;
        if (!c.visible) return;
        const app = c.app orelse return;
        app.tab = tab;
        app.bare = bare;
    }

    /// The popup shows the center page.
    pub fn show(c: *Center) void {
        const app = c.ensure() orelse return;
        if (!c.visible) {
            app.tab = c.start_tab;
            app.bare = c.start_bare;
        }
        c.start_tab = .overview;
        c.start_bare = false;
        c.visible = true;
        app.show_gpu = c.shell.config.current.resources.show_gpu;
        app.show_vram = c.shell.config.current.resources.show_vram;
        app.show();
        c.seconds = 0;
        c.tick.after(1000);
    }

    /// The popup closes or shows another page.
    pub fn hide(c: *Center) void {
        if (!c.visible) return;
        c.visible = false;
        c.tick.cancel();
        if (c.app) |app| app.hide();
    }

    fn surface(c: *Center) ?*Surface {
        return c.shell.popup.surface;
    }

    fn apply(c: *Center, effect: app_mod.Effect) void {
        if (effect.open_github) {
            var url_buf: [160]u8 = undefined;
            if (config.githubUrl(&url_buf, c.shell.config.current.profile.github.slice())) |url| {
                c.shell.popup.close();
                _ = proc.launch(&.{ "xdg-open", url });
            }
            return;
        }
        if (effect.open_settings) |idx| {
            c.shell.popup.close();
            _ = live_config.openSettingsPage(if (idx == 2) "center" else null);
            return;
        }
        if (effect.close) return c.shell.popup.close();
        const s = c.surface() orelse return;
        if (effect.fade and effect.slide == 0) {
            s.animateAfterBuild(tag_content, .{
                .property = .opacity,
                .from = .{ 0.42, 0.42 },
                .to = .{ 1, 1 },
                .duration_ms = theme.t_fast_ms,
                .curve = theme.out,
            });
        }
        if (effect.slide != 0) {
            const from: f32 = 14 * @as(f32, @floatFromInt(effect.slide));
            s.animateAfterBuild(tag_content, .{
                .property = .translation,
                .from = .{ from, 0 },
                .to = .{ 0, 0 },
                .duration_ms = 160,
                .curve = theme.out,
            });
        }
        if (effect.rebuild) s.invalidate();
    }

    // --- drawing ---------------------------------------------------------

    pub fn build(c: *Center, ui: *Ui, r: Rect) void {
        c.origin = .{ r.x, r.y };
        c.placed.clearRetainingCapacity();
        const app = c.app orelse {
            const text = if (c.failed)
                i18n.t("center.status.unavailable")
            else
                i18n.t("center.status.starting");
            ui.label(r, text, theme.body, theme.text_tertiary, .regular, .center);
            return;
        };
        if (c.canvas != ui.canvas) {
            app.canvasLost();
            c.canvas = ui.canvas;
            c.avatar_uploaded = false;
            c.uploaded_thumbs = 0;
        }
        if (!ui.scrolling and c.uploaded_thumbs > 180) {
            ui.canvas.pictureTrim(48 << 20);
            c.uploaded_thumbs = 96;
        }
        c.stepWallScroll(app, ui);
        c.ensureAvatar(ui.canvas);
        c.primeCover(app, ui);
        c.upload(app, ui);
        var model = app.model(ui.arena);
        model.hover = if (ui.scrolling) null else actionOf(ui.hover);
        model.nav_top = bar_dock.edge(c.shell) == .bottom;
        const prof = &c.shell.config.current.profile;
        const disp = std.mem.trim(u8, prof.display_name.slice(), " \t");
        model.profile_name = if (disp.len > 0) disp else model.user;
        const avatar_ready = ui.canvas.atlas.pictureSize(avatar_picture_key) != null;
        model.avatar_key = if (c.avatar_img != null and avatar_ready) avatar_picture_key else null;
        model.github_handle = config.githubHandle(prof.github.slice());
        const built = layout.buildSplit(ui.arena, model, app.tab) catch return;
        c.wall_grid = built.wall_grid;
        const ops = built.ops;
        const area = c.offset(built.area);
        ui.push(0, .{ .clip = .{ .rect = area, .radius = layout.theme.radiusCard() } });
        ui.push(tag_content, .{});
        if (built.wall_grid) |wg| {
            const cut = @min(built.wall_body_start, built.nav_start);
            if (cut > 1) for (ops[1..cut]) |op| c.draw(ui, app, op);
            ui.push(0, .{ .clip = .{
                .rect = c.offset(wg), .radius = layout.theme.radiusButton(),
            } });
            if (cut < built.nav_start) for (ops[cut..built.nav_start]) |op| c.draw(ui, app, op);
            ui.pop();
        } else if (ops.len > 1) {
            for (ops[1..built.nav_start]) |op| c.draw(ui, app, op);
        }
        ui.pop();
        ui.pop();
        if (built.nav_start < ops.len) {
            c.draw(ui, app, ops[built.nav_start]);
            if (built.active_tab_rect) |tr| {
                const pill = c.offset(tr);
                const rad = theme.controlRadius(pill.h);
                const pill_fill = if (theme.is_light)
                    theme.rgb(0xFFFFFF, 0.92)
                else
                    theme.alpha(theme.accent, 0.22);
                const edge_col = if (theme.is_light)
                    theme.alpha(theme.accent, 0.36)
                else
                    theme.alpha(theme.accent, 0.50);
                ui.glide(tag_nav_pill, pill, rad, pill_fill);
                ui.scene.item(tag_nav_edge, .{ .box = .{
                    .rect = pill,
                    .radii = @splat(rad),
                    .fill = .{ .color = theme.clear },
                    .edge = .{ .color = edge_col, .width = 1 },
                    .ease = ui_mod.glide(),
                } });
            }
            for (ops[built.nav_start + 1 ..]) |op| c.draw(ui, app, op);
        }
    }

    fn ensureAvatar(c: *Center, canvas: *zui.Canvas) void {
        const raw_path = std.mem.trim(u8, c.shell.config.current.profile.avatar_path.slice(), " \t");
        const home = proc.env("HOME", "");
        var h = std.hash.Wyhash.init(0xA7A7);
        h.update(raw_path);
        h.update(home);
        const key_hash = h.final();
        if (key_hash != c.avatar_source_hash) {
            if (c.avatar_img) |img| img.deinit(c.shell.gpa);
            c.avatar_img = null;
            c.avatar_source_hash = key_hash;
            c.avatar_uploaded = false;
            c.avatar_img = images.loadUserAvatar(c.shell.gpa, raw_path, "", home, 96);
        }
        if (c.avatar_img) |img| {
            if (!c.avatar_uploaded or canvas.atlas.pictureSize(avatar_picture_key) == null) {
                canvas.atlas.picture(avatar_picture_key, .{
                    .format = .rgba8,
                    .width = img.width,
                    .height = img.height,
                    .bytes = img.pixels,
                }) catch {};
                c.avatar_uploaded = true;
            }
        }
    }

    fn offset(c: *const Center, r: layout.Rect) Rect {
        return .{ .x = r.x + c.origin[0], .y = r.y + c.origin[1], .w = r.w, .h = r.h };
    }

    fn stepWallScroll(c: *Center, app: *App, ui: *Ui) void {
        const diff = app.wallpaper_scroll_target - app.wallpaper_scroll;
        if (@abs(diff) <= 0.35) {
            app.wallpaper_scroll = app.wallpaper_scroll_target;
            c.scroll_anim_ns = ui.now_ns;
            return;
        }
        const dt_ms = std.math.clamp(
            @as(f32, @floatFromInt(ui.now_ns -| c.scroll_anim_ns)) / std.time.ns_per_ms,
            1,
            32,
        );
        c.scroll_anim_ns = ui.now_ns;
        const k = 1 - @exp(-dt_ms / 34.0);
        app.wallpaper_scroll += diff * k;
        if (@abs(app.wallpaper_scroll_target - app.wallpaper_scroll) <= 0.35) {
            app.wallpaper_scroll = app.wallpaper_scroll_target;
        } else {
            ui.scrolling = true;
            ui.retry = true;
        }
    }

    /// Upload and GPU-warm up to 2-3 decoded pictures per frame so off-screen
    /// wallpaper thumbnails are `ready = true` before they scroll into view.
    /// Decode and upload the kept cover of the current track before the frame
    /// is built (a new canvas after the popup opens, or a trimmed texture).
    /// So the first frame shows the cover and not the placeholder.
    fn primeCover(c: *Center, app: *App, ui: *Ui) void {
        const key = app.art_key.slice();
        if (key.len > 0 and app.ready.contains(key) and ui.canvas.atlas.pictureSize(key) == null) {
            app.forgetPicture(key);
        }
        const bytes = app.coverToPrime() orelse return;
        const img = images.decode(c.shell.gpa, bytes, 512) catch return;
        defer img.deinit(c.shell.gpa);
        ui.canvas.atlas.picture(key, .{
            .format = .rgba8, .width = img.width,
            .height = img.height, .bytes = img.pixels,
        }) catch return;
        _ = ui.canvas.pictureUse(key);
        app.markCoverReady();
    }

    fn upload(c: *Center, app: *App, ui: *Ui) void {
        const limit: usize = if (ui.scrolling) 2 else 3;
        var done: usize = 0;
        while (done < limit) : (done += 1) {
            const r = app.popPicture() orelse break;
            const p = r.value.picture;
            ui.canvas.atlas.picture(p.key, .{
                .format = .rgba8, .width = p.image.width,
                .height = p.image.height, .bytes = p.image.pixels,
            }) catch {};
            _ = ui.canvas.pictureUse(p.key);
            app.markPictureUploaded(r);
            c.uploaded_thumbs +|= 1;
        }
        if (app.pictures.items.len > 0) ui.retry = true;
    }

    fn draw(c: *Center, ui: *Ui, app: *App, op: layout.Op) void {
        switch (op) {
            .box => |b| {
                const r = c.offset(b.rect);
                const id: u32 = if (b.action.kind != .none) idOf(b.action) else 0;
                const active_tab = b.action.kind == .tab and
                    b.action.index == @intFromEnum(app.tab);
                const pressed = id != 0 and !active_tab and ui.pressed == id;
                const tag = boxTag(app.tab, b.action);
                    const edge: ?zui.Edge = if (b.outline) |col|
                        .{ .color = col, .width = b.outline_width }
                    else
                        null;
                    const use_ease = tag != 0 and !(ui.scrolling and b.action.kind == .wallpaper);
                    ui.scene.item(tag, .{ .box = .{
                        .rect = r,
                        .radii = @splat(b.radius),
                        .fill = .{
                            .color = if (pressed) mix(b.fill, theme.pressed) else b.fill,
                        },
                        .edge = edge,
                        .ease = if (use_ease) theme.fast else null,
                    } });
                if (id != 0) {
                    ui.hit(r, id);
                    c.placed.append(c.shell.gpa, .{ .action = b.action, .rect = b.rect }) catch {};
                }
            },
            .text => |t| {
                const r = c.offset(t.rect);
                const weight: ui_mod.Weight = @enumFromInt(@intFromEnum(t.weight));
                const alignment: ui_mod.Align = @enumFromInt(@intFromEnum(t.alignment));
                ui.fitted(r, t.value, t.size, t.color, weight, alignment);
            },
            .picture => |p| {
                const r = c.offset(p.rect);
                if (ui.canvas.atlas.pictureSize(p.key) == null) {
                    // Ready on a canvas that is gone (or trimmed): ask again.
                    app.forgetPicture(p.key);
                    return;
                }
                if (ui.canvas.pictureUse(p.key) == null) {
                    ui.retry = true;
                    return;
                }
                const blurred = p.blur > 0;
                if (blurred) ui.push(0, .{ .clip = .{ .rect = r, .radius = p.radius }, .blur = p.blur });
                ui.scene.item(0, .{ .picture = .{ .key = p.key, .rect = r, .fit = .cover, .radii = @splat(p.radius), .alpha = p.alpha } });
                if (blurred) ui.pop();
            },
            .line => |l| ui.sparkline(c.offset(l.rect), l.values, l.color, 1.5, 0.1),
            .icon => |i| ui.icon(c.offset(i.rect), i.icon, i.color),
        }
    }

    // --- input -----------------------------------------------------------

    fn local(c: *const Center, at: [2]f32) [2]f32 {
        return .{ at[0] - c.origin[0], at[1] - c.origin[1] };
    }

    /// Sub-pixel vertical scrolling for the virtual wallpaper grid (240Hz smooth).
    pub fn axis(c: *Center, dy: f32) bool {
        const app = c.app orelse return false;
        if (!c.visible or app.tab != .wallpapers) return false;
        c.shell.popup.state.scroll_until_ns = loop_mod.nowNs() + 160 * std.time.ns_per_ms;
        const nav_top = bar_dock.edge(c.shell) == .bottom;
        c.apply(app.onWallpaperScrollPx(dy * 4.0, nav_top));
        return true;
    }

    pub fn event(c: *Center, s: *Surface, ev: surface_mod.Event) void {
        const app = c.app orelse return;
        switch (ev) {
            .press => |pr| {
                if (pr.button != .left) return;
                const action = actionOf(pr.id) orelse {
                    if (app.sys_proc_menu) {
                        app.sys_proc_menu = false;
                        s.invalidate();
                    }
                    return;
                };
                for (c.placed.items) |p| if (p.action.eql(action)) {
                    c.apply(app.onAction(.{ .action = action, .rect = p.rect }, c.local(pr.at)));
                    return;
                };
            },
            .motion => |at| {
                if (s.pressed == idOf(.{ .kind = .wall_scroll })) {
                    if (c.wall_grid) |wg| {
                        const pt = c.local(at);
                        const frac = std.math.clamp((pt[1] - wg.y) / @max(1, wg.h), 0, 1);
                        c.shell.popup.state.scroll_until_ns =
                            loop_mod.nowNs() + 160 * std.time.ns_per_ms;
                        const nav_top = bar_dock.edge(c.shell) == .bottom;
                        c.apply(app.setWallpaperScrollFrac(frac, nav_top));
                    }
                }
            },
            .scroll => |sc| {
                if (app.tab == .wallpapers) {
                    c.shell.popup.state.scroll_until_ns =
                        loop_mod.nowNs() + 160 * std.time.ns_per_ms;
                }
                c.apply(app.onScroll(c.local(sc.at), if (sc.dy > 0) 1 else -1));
            },
            .key => |k| {
                const kind: App.Key = switch (k.sym) {
                    0xff1b => .escape,
                    0xff0d, 0xff8d => .enter,
                    0xff08 => .backspace,
                    0xff51 => .left,
                    0xff53 => .right,
                    else => .other,
                };
                c.apply(app.onKey(kind, k.text));
            },
            else => {},
        }
    }

    /// Test hook ("state" command): the tab and the action rectangles in
    /// popup surface coordinates.
    pub fn describe(c: *const Center, w: *std.Io.Writer) void {
        const app = c.app orelse return;
        const tab_n = @tagName(app.tab);
        w.print("center tab={s} visible={} editing=-\n", .{ tab_n, c.visible }) catch {};
        for (c.placed.items) |p| {
            const r = c.offset(p.rect);
            w.print("action {s} {d} {d:.1},{d:.1},{d:.1},{d:.1}\n", .{ @tagName(p.action.kind), p.action.index, r.x, r.y, r.w, r.h }) catch return;
        }
    }
};

/// The fill of a pressed action: the press tint over the fill.
fn mix(fill: zui.Color, over: zui.Color) zui.Color {
    const a = over[3];
    const out_a = a + fill[3] * (1 - a);
    if (out_a <= 0) return fill;
    var out: zui.Color = undefined;
    for (0..3) |i| out[i] = (over[i] * a + fill[i] * fill[3] * (1 - a)) / out_a;
    out[3] = out_a;
    return out;
}

fn centerOf(context: *anyopaque) *Center {
    return @ptrCast(@alignCast(context));
}

fn onWorker(context: *anyopaque, _: u32) void {
    const c = centerOf(context);
    const app = c.app orelse return;
    const effect = app.onWorker();
    if (c.visible) c.apply(effect);
}

fn onConfigChange(context: *anyopaque) void {
    const c = centerOf(context);
    const app = c.app orelse return;
    app.reloadSettings();
    if (c.visible) if (c.surface()) |s| s.invalidate();
}

fn onTick(context: *anyopaque) void {
    const c = centerOf(context);
    if (!c.visible) return;
    const app = c.app orelse return;
    c.seconds += 1;
    c.apply(app.tick(c.seconds));
    c.tick.after(1000);
}

test "action ids round trip" {
    const a: layout.Action = .{ .kind = .wallpaper, .index = 37 };
    const back = actionOf(idOf(a)).?;
    try std.testing.expect(back.eql(a));
    const cal: layout.Action = .{ .kind = .cal_day, .index = 41 };
    try std.testing.expect(actionOf(idOf(cal)).?.eql(cal));
    const gh: layout.Action = .{ .kind = .open_github, .index = 0 };
    try std.testing.expect(actionOf(idOf(gh)).?.eql(gh));
    try std.testing.expect(actionOf(0) == null);
    try std.testing.expect(actionOf(0x1001) == null);
}

test "boxTag is unique across even/odd indices and scoped per tab" {
    const t0 = boxTag(.overview, .{ .kind = .tab, .index = 0 });
    const t1 = boxTag(.overview, .{ .kind = .tab, .index = 1 });
    const t2 = boxTag(.overview, .{ .kind = .tab, .index = 2 });
    const t3 = boxTag(.overview, .{ .kind = .tab, .index = 3 });
    try std.testing.expect(t0 != 0 and t0 != t1 and t2 != t3);
    try std.testing.expectEqual(t0, boxTag(.media, .{ .kind = .tab, .index = 0 }));
    const p_ov = boxTag(.overview, .{ .kind = .play_pause, .index = 0 });
    const p_md = boxTag(.media, .{ .kind = .play_pause, .index = 0 });
    try std.testing.expect(p_ov != p_md);
    const d0 = boxTag(.calendar, .{ .kind = .cal_day, .index = 0 });
    const d1 = boxTag(.calendar, .{ .kind = .cal_day, .index = 1 });
    try std.testing.expect(d0 != d1);
}

test "wallpaper service recognizes static images and dynamic video wallpapers" {
    try std.testing.expect(wall_service.isImage("scene.JPG"));
    try std.testing.expect(wall_service.isImage("wall.webp"));
    try std.testing.expect(!wall_service.isImage("clip.mp4"));
    try std.testing.expect(wall_service.isVideoPath("loop.MP4"));
    try std.testing.expect(wall_service.isVideoPath("aurora.webm"));
    try std.testing.expect(wall_service.isVideoPath("rain.mkv"));
    try std.testing.expect(wall_service.isVideoPath("wave.MOV"));
    try std.testing.expect(!wall_service.isVideoPath(".mp4"));
    try std.testing.expect(!wall_service.isVideoPath("notes.txt"));
    try std.testing.expect(wall_service.isWallpaperMedia("scene.png"));
    try std.testing.expect(wall_service.isWallpaperMedia("loop.mp4"));
    try std.testing.expect(!wall_service.isWallpaperMedia("readme.md"));
}
