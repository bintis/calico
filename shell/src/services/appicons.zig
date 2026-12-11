// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Application icons from the icon themes (Cosmic, Pop, Adwaita, hicolor,
//! Cutefish, then pixmaps — or a user custom theme first) plus curated icon
//! pack rendering (Win7 Aero crystal glass, Rainbow Neon cyber line, Pure
//! White minimal line, Pure Black minimal line, and System). SVG through
//! plutosvg (MIT), PNG through libpng. Pixels go into the canvas of the
//! drawing surface as a zui picture "icon:<gen>:<name>@<px>".
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const zui = @import("zui");
const theme = @import("../theme.zig");
const images = @import("../core/images.zig");
const files = @import("../core/files.zig");
const config = @import("../core/config.zig");
const loop_mod = @import("../core/loop.zig");
const proc = @import("../core/proc.zig");
const memory = @import("../core/memory.zig");
const tray_mod = @import("tray.zig");
const ui_mod = @import("../ui/ui.zig");
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

const theme_names = [_][]const u8{ "Cosmic", "Pop", "Adwaita", "hicolor", "Cutefish" };
const max_cached_icons = 128;

const Dir = struct {
    path: [:0]const u8,
    size: u32,
    scalable: bool,
    symbolic: bool = false,
    theme: u16,
};
const Found = struct { path: [:0]const u8, svg: bool, size: u32 };

pub const Icons = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    dirs: std.ArrayList(Dir) = .empty,
    pixmaps: std.ArrayList([:0]const u8) = .empty,
    scanned: bool = false,
    themes: u16 = 0,
    found: std.StringHashMapUnmanaged(?Found) = .empty,
    failed: std.StringHashMapUnmanaged(void) = .empty,
    cache: std.StringHashMapUnmanaged(images.Image) = .empty,
    cache_arena: std.heap.ArenaAllocator,
    /// Opaque area of cached icons (see opaqueBox). The key is the Wyhash of
    /// the cache key text, so the map keeps no key text. dropCache clears it.
    boxes: std.AutoHashMapUnmanaged(u64, [4]f32) = .empty,
    /// The chosen XDG icon theme ([appearance] icon_theme). Empty: Auto.
    theme_name: config.SmallText = (config.Config.Appearance{}).icon_theme,
    /// The generation of the icon theme. A theme change increments it.
    pack_gen: u32 = 1,
    decode_frame_ns: u64 = 0,
    loop: ?*loop_mod.Loop = null,
    efd: i32 = -1,
    handler: loop_mod.Handler = undefined,
    notify_ctx: ?*anyopaque = null,
    notify: ?*const fn (*anyopaque) void = null,
    thread: ?std.Thread = null,
    job_canvas: ?*zui.Canvas = null,
    job_key: [192]u8 = @splat(0),
    job_key_len: u8 = 0,
    job_path: [:0]const u8 = "",
    job_px: u32 = 0,
    job_gen: u32 = 0,
    job_img: ?images.Image = null,
    /// The icon name of the job. The result goes into the RAM cache, so the
    /// next canvas that shows the icon does not decode the file again.
    job_name: [160]u8 = @splat(0),
    job_name_len: u8 = 0,
    job_done: bool = false,
    /// An icon was decoded since the last trim. Shell.trimPages then gives
    /// back the pages of the decoder libraries.
    decoded: bool = false,

    pub fn init(gpa: std.mem.Allocator) Icons {
        return .{ .gpa = gpa, .arena = .init(gpa), .cache_arena = .init(gpa) };
    }

    pub fn dropCache(ic: *Icons) void {
        var it = ic.cache.valueIterator();
        while (it.next()) |img| img.deinit(ic.gpa);
        ic.cache.clearAndFree(ic.gpa);
        ic.boxes.clearAndFree(ic.gpa);
        _ = ic.cache_arena.reset(.free_all);
    }

    pub fn attachLoop(
        ic: *Icons,
        lp: *loop_mod.Loop,
        ctx: *anyopaque,
        cb: *const fn (*anyopaque) void,
    ) void {
        if (ic.efd >= 0) return;
        const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) return;
        ic.efd = @intCast(rc);
        ic.loop = lp;
        ic.notify_ctx = ctx;
        ic.notify = cb;
        ic.handler = .{ .context = ic, .ready = onJobReady };
        lp.add(ic.efd, linux.EPOLL.IN, &ic.handler) catch {
            _ = linux.close(ic.efd);
            ic.efd = -1;
            ic.loop = null;
        };
    }

    pub fn resetJob(ic: *Icons, join: bool) void {
        if (join) if (ic.thread) |th| {
            th.join();
            ic.thread = null;
        };
        if (ic.job_img) |img| img.deinit(ic.gpa);
        ic.job_img = null;
        ic.job_done = false;
        ic.job_key_len = 0;
        ic.job_canvas = null;
    }

    pub fn deinit(ic: *Icons) void {
        ic.resetJob(true);
        if (ic.efd >= 0) {
            if (ic.loop) |lp| lp.remove(ic.efd);
            _ = linux.close(ic.efd);
            ic.efd = -1;
        }
        ic.dropCache();
        ic.dirs.deinit(ic.gpa);
        ic.pixmaps.deinit(ic.gpa);
        ic.found.deinit(ic.gpa);
        ic.failed.deinit(ic.gpa);
        ic.cache_arena.deinit();
        ic.arena.deinit();
    }

    /// Choose the XDG icon theme. Empty: the built-in fallback list (Auto).
    pub fn setTheme(ic: *Icons, name: []const u8) void {
        const trimmed = std.mem.trim(u8, name, " \t\r\n");
        if (ic.theme_name.eqlStr(trimmed)) return;
        ic.theme_name.set(trimmed);
        ic.pack_gen +%= 1;
        if (ic.pack_gen == 0) ic.pack_gen = 1;
        ic.resetJob(true);
        ic.dropCache();
        ic.scanned = false;
        ic.themes = 0;
        ic.dirs.clearAndFree(ic.gpa);
        ic.pixmaps.clearAndFree(ic.gpa);
        ic.found.clearAndFree(ic.gpa);
        ic.failed.clearAndFree(ic.gpa);
        _ = ic.arena.reset(.free_all);
        memory.trimHeap();
    }

    fn scanTheme(
        ic: *Icons,
        bases: []const []const u8,
        name: []const u8,
        inh_out: ?*[8][48]u8,
        inh_len: ?*[8]u8,
        inh_n: ?*usize,
        theme_tmp: *std.heap.ArenaAllocator,
    ) void {
        var rbuf: [512]u8 = undefined;
        var ibuf: [544]u8 = undefined;
        for (bases) |base| {
            _ = theme_tmp.reset(.{ .retain_with_limit = 64 << 10 });
            const ts = theme_tmp.allocator();
            const root = std.fmt.bufPrint(&rbuf, "{s}/{s}", .{ base, name }) catch continue;
            const ip = std.fmt.bufPrintSentinel(
                &ibuf,
                "{s}/index.theme",
                .{root},
                0,
            ) catch continue;
            const text = files.read(ts, ip, 256 << 10) orelse {
                if (std.ascii.eqlIgnoreCase(name, "hicolor")) {
                    ic.scanLooseHicolor(root);
                    ic.themes += 1;
                }
                continue;
            };
            if (inh_out) |out| if (inh_len) |lens| if (inh_n) |cnt| {
                parseInherits(text, out, lens, cnt);
            };
            ic.addTheme(root, text);
            ic.themes += 1;
        }
    }

    fn scanLooseHicolor(ic: *Icons, root: []const u8) void {
        const arena = ic.arena.allocator();
        const specs = [_]struct { sub: []const u8, size: u32, scal: bool }{
            .{ .sub = "scalable/apps", .size = 128, .scal = true },
            .{ .sub = "512x512/apps", .size = 512, .scal = true },
            .{ .sub = "256x256/apps", .size = 256, .scal = true },
            .{ .sub = "192x192/apps", .size = 192, .scal = true },
            .{ .sub = "128x128/apps", .size = 128, .scal = true },
            .{ .sub = "96x96/apps", .size = 96, .scal = false },
            .{ .sub = "64x64/apps", .size = 64, .scal = false },
            .{ .sub = "48x48/apps", .size = 48, .scal = false },
            .{ .sub = "32x32/apps", .size = 32, .scal = false },
            .{ .sub = "24x24/apps", .size = 24, .scal = false },
            .{ .sub = "16x16/apps", .size = 16, .scal = false },
            .{ .sub = "apps", .size = 64, .scal = false },
        };
        for (specs) |sp| {
            const p = files.joinZ(arena, &.{ root, sp.sub }) orelse continue;
            if (c.access(p.ptr, c.R_OK) != 0) continue;
            ic.dirs.append(ic.gpa, .{
                .path = p,
                .size = sp.size,
                .scalable = sp.scal,
                .symbolic = false,
                .theme = ic.themes,
            }) catch {};
        }
    }

    pub fn scan(ic: *Icons) void {
        if (ic.scanned) return;
        ic.scanned = true;
        const arena = ic.arena.allocator();
        var tmp: std.heap.ArenaAllocator = .init(ic.gpa);
        defer tmp.deinit();
        const scratch = tmp.allocator();
        var bases: std.ArrayList([]const u8) = .empty;
        const xdg_home = proc.env("XDG_DATA_HOME", "");
        if (xdg_home.len > 0) {
            if (files.joinZ(scratch, &.{ xdg_home, "icons" })) |xp| {
                bases.append(scratch, xp) catch {};
                if (c.access(xp.ptr, c.R_OK) == 0) {
                    if (files.joinZ(arena, &.{ xdg_home, "icons" })) |ap| {
                        ic.pixmaps.append(ic.gpa, ap) catch {};
                    }
                }
            }
            if (files.joinZ(arena, &.{ xdg_home, "pixmaps" })) |pp| {
                if (c.access(pp.ptr, c.R_OK) == 0) ic.pixmaps.append(ic.gpa, pp) catch {};
            }
        }
        const home = proc.env("HOME", "");
        if (home.len > 0) {
            if (files.joinZ(scratch, &.{ home, ".local/share/icons" })) |hp| {
                bases.append(scratch, hp) catch {};
                if (c.access(hp.ptr, c.R_OK) == 0) {
                    if (files.joinZ(arena, &.{ home, ".local/share/icons" })) |ap| {
                        ic.pixmaps.append(ic.gpa, ap) catch {};
                    }
                }
            }
            if (files.joinZ(arena, &.{ home, ".local/share/pixmaps" })) |pp| {
                if (c.access(pp.ptr, c.R_OK) == 0) ic.pixmaps.append(ic.gpa, pp) catch {};
            }
        }
        const ddirs = proc.env("XDG_DATA_DIRS", "/usr/local/share:/usr/share");
        var it = std.mem.tokenizeScalar(u8, ddirs, ':');
        while (it.next()) |d| {
            if (files.joinZ(scratch, &.{ d, "icons" })) |ip| bases.append(scratch, ip) catch {};
            const pix = files.joinZ(arena, &.{ d, "pixmaps" }) orelse continue;
            if (c.access(pix.ptr, c.R_OK) == 0) ic.pixmaps.append(ic.gpa, pix) catch {};
        }
        ic.scanBases(bases.items);
    }

    /// Scan the theme chain in the icon dirs `bases`: the chosen theme, its
    /// Inherits, hicolor, then the built-in list. Auto uses the built-in list.
    fn scanBases(ic: *Icons, bases: []const []const u8) void {
        ic.scanned = true;
        var theme_tmp: std.heap.ArenaAllocator = .init(ic.gpa);
        defer theme_tmp.deinit();
        var inh_names: [8][48]u8 = @splat(@splat(0));
        var inh_lens: [8]u8 = @splat(0);
        var inh_n: usize = 0;
        const custom = ic.theme_name.slice();
        var hicolor_done = false;
        if (custom.len > 0) {
            ic.scanTheme(bases, custom, &inh_names, &inh_lens, &inh_n, &theme_tmp);
            for (0..inh_n) |i| {
                const nm = inh_names[i][0..inh_lens[i]];
                if (std.ascii.eqlIgnoreCase(nm, custom)) continue;
                ic.scanTheme(bases, nm, null, null, null, &theme_tmp);
            }
            if (!listed(inh_names[0..inh_n], inh_lens[0..inh_n], "hicolor")) {
                ic.scanTheme(bases, "hicolor", null, null, null, &theme_tmp);
                hicolor_done = true;
            }
        }
        for (theme_names) |name| {
            if (custom.len > 0 and std.ascii.eqlIgnoreCase(custom, name)) continue;
            if (hicolor_done and std.mem.eql(u8, name, "hicolor")) continue;
            if (listed(inh_names[0..inh_n], inh_lens[0..inh_n], name)) continue;
            ic.scanTheme(bases, name, null, null, null, &theme_tmp);
        }
    }

    fn listed(names: []const [48]u8, lens: []const u8, name: []const u8) bool {
        for (names, lens) |*n, len| if (std.ascii.eqlIgnoreCase(n[0..len], name)) return true;
        return false;
    }

    fn addTheme(ic: *Icons, root: []const u8, text: []const u8) void {
        const arena = ic.arena.allocator();
        var section: []const u8 = "";
        var size: u32 = 0;
        var max_size: u32 = 0;
        var scalable = false;
        var context_ok = false;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (true) {
            const next = lines.next();
            const line = std.mem.trim(u8, next orelse "[end]", " \r\t");
            if (line.len > 0 and line[0] == '[') {
                if (section.len > 0 and !std.mem.eql(u8, section, "Icon Theme") and
                    context_ok and size > 0)
                {
                    const is_sym = containsIgnoreCase(section, "symbolic");
                    const is_scal = scalable or max_size >= 128 or
                        containsIgnoreCase(section, "scalable");
                    const p = files.joinZ(arena, &.{ root, section }) orelse "";
                    if (p.len > 0 and c.access(p.ptr, c.R_OK) == 0)
                        ic.dirs.append(ic.gpa, .{
                            .path = p,
                            .size = size,
                            .scalable = is_scal,
                            .symbolic = is_sym,
                            .theme = ic.themes,
                        }) catch {};
                }
                section = line[1 .. line.len - 1];
                size = 0;
                max_size = 0;
                scalable = false;
                context_ok = false;
                if (next == null) break;
                continue;
            }
            if (next == null) break;
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const key = line[0..eq];
            const value = line[eq + 1 ..];
            if (std.mem.eql(u8, key, "Size")) size = std.fmt.parseInt(u32, value, 10) catch 0;
            if (std.mem.eql(u8, key, "MaxSize")) {
                max_size = std.fmt.parseInt(u32, value, 10) catch 0;
            }
            if (std.mem.eql(u8, key, "Type")) scalable = std.mem.eql(u8, value, "Scalable");
            if (std.mem.eql(u8, key, "Context")) context_ok = contextUsed(value);
        }
    }

    /// True when a theme has this icon (the desktop picks the first of a list).
    pub fn exists(ic: *Icons, name: []const u8) bool {
        return ic.resolve(name, 64) != null;
    }

    /// Resolve a theme name or absolute path to an icon file path (for tray icons).
    pub fn resolvePath(ic: *Icons, name: []const u8, px: u32) ?[:0]const u8 {
        const f = ic.resolve(name, px) orelse return null;
        return f.path;
    }

    fn resolve(ic: *Icons, name: []const u8, px: u32) ?Found {
        var kbuf: [256]u8 = undefined;
        const tag: u8 = if (px >= 48) 'L' else 'S';
        const lookup = std.fmt.bufPrint(&kbuf, "{c}:{s}", .{ tag, name }) catch name;
        if (ic.found.get(lookup)) |f| return f;
        ic.scan();
        const arena = ic.arena.allocator();
        const key_buf = arena.alloc(u8, lookup.len) catch return null;
        var kw = std.Io.Writer.fixed(key_buf);
        kw.writeAll(lookup) catch return null;
        var best: ?Found = null;
        if (name.len > 0 and (name[0] == '/' or std.mem.startsWith(u8, name, "~/"))) {
            const z = if (name[0] == '/')
                files.joinZ(arena, &.{name}) orelse return null
            else blk: {
                const hm = proc.env("HOME", "");
                if (hm.len == 0) return null;
                break :blk files.joinZ(arena, &.{ hm, name[2..] }) orelse return null;
            };
            if (c.access(z.ptr, c.R_OK) == 0) {
                best = .{ .path = z, .svg = std.mem.endsWith(u8, name, ".svg"), .size = 0 };
            }
        } else if (name.len > 0) {
            var buffer: [1024]u8 = undefined;
            var best_theme: u16 = 0;
            const want_sym = std.mem.endsWith(u8, name, "-symbolic");
            const has_ext = hasExt(name, "svg png webp jpg jpeg");
            passes: for ([_]bool{ px >= 48, false }) |strict| for (ic.dirs.items) |d| {
                if (!strict and best != null) break :passes;
                if (best != null and d.theme != best_theme) break;
                if (d.symbolic != want_sym) continue;
                if (strict and !d.scalable and d.size < 32) continue;
                if (has_ext) {
                    const p = std.fmt.bufPrintSentinel(
                        &buffer,
                        "{s}/{s}",
                        .{ d.path, name },
                        0,
                    ) catch continue;
                    if (c.access(p.ptr, c.R_OK) == 0) {
                        const z = files.joinZ(arena, &.{p}) orelse continue;
                        const cand: Found = .{
                            .path = z,
                            .svg = std.mem.endsWith(u8, name, ".svg"),
                            .size = if (d.scalable) 0 else d.size,
                        };
                        if (best == null) best_theme = d.theme;
                        if (best == null or better(cand, best.?, px)) best = cand;
                    }
                    continue;
                }
                for ([_][]const u8{ "svg", "png", "webp", "jpg" }) |ext| {
                    const p = std.fmt.bufPrintSentinel(
                        &buffer,
                        "{s}/{s}.{s}",
                        .{ d.path, name, ext },
                        0,
                    ) catch continue;
                    if (c.access(p.ptr, c.R_OK) != 0) continue;
                    const z = files.joinZ(arena, &.{p}) orelse continue;
                    const cand: Found = .{
                        .path = z,
                        .svg = ext[0] == 's',
                        .size = if (d.scalable) 0 else d.size,
                    };
                    if (best == null) best_theme = d.theme;
                    if (best == null or better(cand, best.?, px)) best = cand;
                }
            };
            if (best == null) for (ic.pixmaps.items) |dir| {
                if (has_ext) {
                    const p = std.fmt.bufPrintSentinel(
                        &buffer,
                        "{s}/{s}",
                        .{ dir, name },
                        0,
                    ) catch continue;
                    if (best == null and c.access(p.ptr, c.R_OK) == 0) {
                        const z = files.joinZ(arena, &.{p}) orelse continue;
                        best = .{ .path = z, .svg = std.mem.endsWith(u8, name, ".svg"), .size = 0 };
                    }
                    continue;
                }
                for ([_][]const u8{ "svg", "png", "webp", "jpg" }) |ext| {
                    const p = std.fmt.bufPrintSentinel(
                        &buffer,
                        "{s}/{s}.{s}",
                        .{ dir, name, ext },
                        0,
                    ) catch continue;
                    if (best == null and c.access(p.ptr, c.R_OK) == 0) {
                        const z = files.joinZ(arena, &.{p}) orelse continue;
                        best = .{ .path = z, .svg = ext[0] == 's', .size = 0 };
                    }
                }
            };
        }
        ic.found.put(ic.gpa, key_buf, best) catch {};
        return best;
    }

    pub fn draw(ic: *Icons, ui: *Ui, name: []const u8, r: Rect, label: []const u8) void {
        ic.drawAt(ui, name, r, r.w, label);
    }

    pub fn drawFirstExisting(
        ic: *Icons,
        ui: *Ui,
        names: []const []const u8,
        r: Rect,
        label: []const u8,
    ) bool {
        for (names) |nm| {
            if (ic.exists(nm)) {
                ic.draw(ui, nm, r, label);
                return true;
            }
        }
        return false;
    }

    /// Draw the folder icon of the theme in the square `r`. Many themes
    /// draw a wide, flat folder on a square grid with a large margin. The
    /// folder then fills 94% of the width and stands on the bottom edge of
    /// `r`, near its label (see drawFitted).
    pub fn drawSystemFolder(ic: *Icons, ui: *Ui, r: Rect, label: []const u8) bool {
        for ([_][]const u8{ "folder", "inode-directory" }) |nm| {
            if (!ic.exists(nm)) continue;
            ic.drawFitted(ui, nm, r, 0.94, label);
            return true;
        }
        return false;
    }

    /// Draw an icon so that the larger side of its opaque area is `fill` of
    /// the square `box`. The aspect ratio stays. The opaque area is centered
    /// horizontally, and its bottom edge is 3% above the bottom of `box`.
    /// The scale stays in 0.9 .. 1.4 of the box. The icon is rasterized at
    /// its drawn size, so it stays sharp. Before the first decode, the icon
    /// draws normally in `box`.
    pub fn drawFitted(
        ic: *Icons,
        ui: *Ui,
        name: []const u8,
        box: Rect,
        fill: f32,
        label: []const u8,
    ) void {
        const b = ic.opaqueBox(
            name,
            box.w,
            ui.scale,
        ) orelse return ic.drawAt(ui, name, box, box.w, label);
        const r = fittedRect(box, b, fill);
        ic.drawAt(ui, name, r, r.w, label);
    }

    /// Get the opaque area of an icon as fractions of the icon square:
    /// x0, y0, x1, y1. The value comes from the decoded icon in the RAM cache
    /// and is kept until dropCache. Return null when the icon cannot be
    /// decoded or has no opaque pixel.
    pub fn opaqueBox(ic: *Icons, name: []const u8, size: f32, scale: f32) ?[4]f32 {
        if (name.len == 0) return null;
        const px: u32 = @max(1, @as(u32, @intFromFloat(@round(size * scale))));
        var kbuf: [256]u8 = undefined;
        const ck = std.fmt.bufPrint(
            &kbuf,
            "{d}:{s}@{d}",
            .{ ic.pack_gen, name, @min(px, 96) },
        ) catch
            return null;
        const box_key = std.hash.Wyhash.hash(0, ck);
        if (ic.boxes.get(box_key)) |b| return if (b[2] > b[0]) b else null;
        if (ic.cache.get(ck) == null) ic.preloadCache(name, size, scale);
        // An empty box also marks a failed decode, so it is not tried again.
        const b: [4]f32 = if (ic.cache.get(ck)) |img| opaqueBounds(img) else @splat(0);
        ic.boxes.put(ic.gpa, box_key, b) catch {};
        return if (b[2] > b[0]) b else null;
    }

    pub fn drawSystemFile(
        ic: *Icons,
        ui: *Ui,
        filename: []const u8,
        r: Rect,
        label: []const u8,
    ) bool {
        return ic.drawFirstExisting(ui, fileMimeIcons(filename), r, label);
    }

    pub fn drawAt(
        ic: *Icons,
        ui: *Ui,
        name: []const u8,
        r: Rect,
        raster_w: f32,
        label: []const u8,
    ) void {
        if (r.w <= 0 or r.h <= 0) return;
        const rw = if (raster_w > 0) raster_w else r.w;
        const draw_r: Rect = .{ .x = 0, .y = 0, .w = rw, .h = rw };
        var pic_key: ?[]const u8 = null;
        if (name.len > 0) {
            const iw = rw;
            const px: u32 = @max(1, @as(u32, @intFromFloat(@round(iw * ui.scale))));
            const key = ui.fmt("icon:{d}:{s}@{d}", .{ ic.pack_gen, name, px });
            if (ui.canvas.atlas.pictureSize(key) == null and !ic.failed.contains(key))
                ic.load(ui, name, key, px);
            if (ui.canvas.atlas.pictureSize(key) != null) {
                if (ui.canvas.pictureUse(key) != null) pic_key = key else ui.retry = true;
                if (pic_key) |k| ui.picture(k, r, 0, 1);
                return;
            }
        }
        ui.push(0, .{ .transform = .{ r.w / rw, 0, 0, r.h / rw, r.x, r.y } });
        defer ui.pop();
        tile(ui, draw_r, label);
    }

    /// Draw an input method logo inside `r`, searching XDG themes first and
    /// falling back to tray-icon SVG overrides while recoloring monochrome art.
    /// Without a logo: a globe for a keyboard layout, else a letter tile.
    pub fn drawIm(
        ic: *Icons,
        overrides: ?*const tray_mod.Overrides,
        gpa: std.mem.Allocator,
        ui: *Ui,
        icon_name: []const u8,
        id: []const u8,
        r: Rect,
        label: []const u8,
        mono_ink: [4]f32,
    ) void {
        if (r.w <= 0 or r.h <= 0) return;
        if (ic.drawImLogo(overrides, gpa, ui, icon_name, id, r, mono_ink)) return;
        if (isKeyboardIm(icon_name, id)) return ui.icon(r, .globe, mono_ink);
        ic.draw(ui, if (icon_name.len > 0) icon_name else id, r, label);
    }

    /// Draw the logo as drawIm does, but without its fallback. The decode is
    /// synchronous, so the first frame has the logo. Return false when no
    /// file is found or the file does not decode; nothing is drawn then.
    pub fn drawImLogo(
        ic: *Icons,
        overrides: ?*const tray_mod.Overrides,
        gpa: std.mem.Allocator,
        ui: *Ui,
        icon_name: []const u8,
        id: []const u8,
        r: Rect,
        mono_ink: [4]f32,
    ) bool {
        if (r.w <= 0 or r.h <= 0) return false;
        var name_buf: [96]u8 = undefined;
        var cand_buf: [4][]const u8 = undefined;
        const cands = imCandidates(&name_buf, &cand_buf, icon_name, id);
        const px: u32 = @max(1, @as(u32, @intFromFloat(@round(@min(r.w, r.h) * ui.scale))));
        var obuf: [512]u8 = undefined;
        var resolved: ?[]const u8 = null;
        var tag: []const u8 = "";
        for (cands) |cand| {
            if (ic.resolvePath(cand, px)) |p| {
                resolved = p;
                tag = cand;
                break;
            }
        }
        if (resolved == null) if (overrides) |ov| {
            if (ov.lookup(&obuf, cands)) |p| {
                resolved = p;
                tag = std.fs.path.stem(p);
            }
        };
        if (resolved) |path| {
            const ink_id: u32 = @bitCast(mono_ink[0]);
            const key = ui.fmt("im:{d}:{d}:{x}:{s}@{d}", .{
                ic.pack_gen, @intFromBool(theme.is_light), ink_id, tag, px,
            });
            if (ui.canvas.atlas.pictureSize(key) == null and !ic.failed.contains(key)) {
                var tmp: std.heap.ArenaAllocator = .init(gpa);
                defer tmp.deinit();
                var loaded = false;
                ic.decoded = true;
                const a = tmp.allocator();
                if (files.joinZ(a, &.{path})) |pz| if (files.read(a, pz, 4 << 20)) |bytes| {
                    if (images.decode(gpa, bytes, @min(px, 96))) |img| {
                        defer img.deinit(gpa);
                        loaded = true;
                        const recol = if (images.needsTrayRecolor(img, theme.is_light))
                            images.recolorTray(gpa, img, mono_ink) catch null
                        else
                            null;
                        defer if (recol) |rc| rc.deinit(gpa);
                        const final = recol orelse img;
                        ui.canvas.atlas.picture(key, .{
                            .format = .rgba8,
                            .width = final.width,
                            .height = final.height,
                            .bytes = final.pixels,
                        }) catch {};
                    } else |_| {}
                };
                if (!loaded) ic.markFailed(key);
            }
            if (ui.canvas.atlas.pictureSize(key) != null) {
                if (ui.canvas.pictureUse(key) != null) {
                    ui.picture(key, r, 0, 1);
                } else ui.retry = true;
                return true;
            }
        }
        return false;
    }

    pub fn markFailed(ic: *Icons, key: []const u8) void {
        const stored = ic.arena.allocator().alloc(u8, key.len) catch return;
        var w = std.Io.Writer.fixed(stored);
        w.writeAll(key) catch return;
        ic.failed.put(ic.gpa, stored, {}) catch {};
    }

    fn cacheGet(ic: *const Icons, name: []const u8, rpx: u32) ?images.Image {
        var kbuf: [256]u8 = undefined;
        const ck = std.fmt.bufPrint(&kbuf, "{d}:{s}@{d}", .{
            ic.pack_gen, name, rpx,
        }) catch return null;
        return ic.cache.get(ck);
    }

    fn cachePut(ic: *Icons, name: []const u8, rpx: u32, img: images.Image) bool {
        if (ic.cache.count() >= max_cached_icons) return false;
        var kbuf: [256]u8 = undefined;
        const ck = std.fmt.bufPrint(&kbuf, "{d}:{s}@{d}", .{
            ic.pack_gen, name, rpx,
        }) catch return false;
        if (ic.cache.contains(ck)) return false;
        const dst = ic.cache_arena.allocator().alloc(u8, ck.len) catch return false;
        var w = std.Io.Writer.fixed(dst);
        w.writeAll(ck) catch return false;
        ic.cache.put(ic.gpa, dst, img) catch return false;
        return true;
    }

    /// Decode and store an icon in the RAM RGBA cache (no GPU canvas required).
    /// Call before presenting a surface (e.g. Launcher.open) so Frame 1 uploads
    /// instantaneously from RAM within the 4.12 ms frame budget with zero flash.
    pub fn preloadCache(ic: *Icons, name: []const u8, rw: f32, scale: f32) void {
        if (name.len == 0) return;
        const iw = rw;
        const px: u32 = @max(1, @as(u32, @intFromFloat(@round(iw * scale))));
        const rpx = @min(px, 96);
        if (ic.cacheGet(name, rpx) != null) return;
        var kbuf: [256]u8 = undefined;
        const key = std.fmt.bufPrint(&kbuf, "icon:{d}:{s}@{d}", .{
            ic.pack_gen, name, px,
        }) catch return;
        if (ic.failed.contains(key)) return;
        const f = ic.resolve(name, px) orelse return ic.markFailed(key);
        ic.decoded = true;
        const img = decodeFile(ic.gpa, f.path, rpx) orelse return ic.markFailed(key);
        if (!ic.cachePut(name, rpx, img)) img.deinit(ic.gpa);
    }

    fn load(ic: *Icons, ui: *Ui, name: []const u8, key: []const u8, px: u32) void {
        const rpx = @min(px, 96);
        if (ic.cacheGet(name, rpx)) |cached| {
            ui.canvas.atlas.picture(key, .{
                .format = .rgba8,
                .width = cached.width,
                .height = cached.height,
                .bytes = cached.pixels,
            }) catch {};
            return;
        }
        if (ic.efd >= 0) {
            if (ic.job_done and ic.thread == null) {
                if (ic.job_gen != ic.pack_gen) {
                    if (ic.job_img) |img| img.deinit(ic.gpa);
                    ic.job_img = null;
                    ic.job_done = false;
                    ic.job_key_len = 0;
                    ic.job_canvas = null;
                } else if (ic.job_canvas == ui.canvas) {
                    const jk = ic.job_key[0..ic.job_key_len];
                    ic.job_done = false;
                    ic.job_key_len = 0;
                    ic.job_canvas = null;
                    if (ic.job_img) |img| {
                        ic.job_img = null;
                        ui.canvas.atlas.picture(jk, .{
                            .format = .rgba8,
                            .width = img.width,
                            .height = img.height,
                            .bytes = img.pixels,
                        }) catch {};
                        const jn = ic.job_name[0..ic.job_name_len];
                        const kept = jn.len > 0 and ic.cachePut(jn, ic.job_px, img);
                        if (!kept) img.deinit(ic.gpa);
                    } else ic.markFailed(jk);
                    if (std.mem.eql(u8, jk, key)) return;
                } else {
                    // The canvas of the job can be closed, or it can show other
                    // icons now. Keep the image and do not wait for that canvas.
                    const jn = ic.job_name[0..ic.job_name_len];
                    if (ic.job_img) |img| {
                        if (jn.len > 0 and ic.cachePut(jn, ic.job_px, img)) ic.job_img = null;
                    } else ic.markFailed(ic.job_key[0..ic.job_key_len]);
                    ic.resetJob(false);
                    if (ic.cacheGet(name, rpx)) |kept| {
                        ui.canvas.atlas.picture(key, .{
                            .format = .rgba8,
                            .width = kept.width,
                            .height = kept.height,
                            .bytes = kept.pixels,
                        }) catch {};
                        return;
                    }
                }
            }
            if (ic.thread != null) {
                ui.retry = true;
                return;
            }
        }
        if (ui.now_ns != 0 and ic.decode_frame_ns == ui.now_ns) {
            ui.retry = true;
            return;
        }
        ic.decode_frame_ns = ui.now_ns;
        const f = ic.resolve(name, px) orelse return ic.markFailed(key);
        if (ic.efd >= 0) {
            const ks = std.fmt.bufPrint(&ic.job_key, "{s}", .{key}) catch return;
            ic.job_key_len = @intCast(ks.len);
            const ns = std.fmt.bufPrint(&ic.job_name, "{s}", .{name}) catch "";
            ic.job_name_len = @intCast(ns.len);
            ic.job_path = f.path;
            ic.job_px = rpx;
            ic.job_gen = ic.pack_gen;
            ic.job_canvas = ui.canvas;
            ic.job_img = null;
            ic.job_done = false;
            ic.thread = std.Thread.spawn(
                .{ .stack_size = 512 << 10 },
                workerMain,
                .{ic},
            ) catch null;
            if (ic.thread != null) return;
        }
        ic.decoded = true;
        const img = decodeFile(ic.gpa, f.path, rpx) orelse return ic.markFailed(key);
        ui.canvas.atlas.picture(key, .{
            .format = .rgba8,
            .width = img.width,
            .height = img.height,
            .bytes = img.pixels,
        }) catch {};
        if (!ic.cachePut(name, rpx, img)) img.deinit(ic.gpa);
    }
};

fn workerMain(ic: *Icons) void {
    ic.job_img = decodeFile(ic.gpa, ic.job_path, ic.job_px);
    const one: u64 = 1;
    _ = linux.write(ic.efd, std.mem.asBytes(&one), 8);
}

fn onJobReady(ctx: *anyopaque, _: u32) void {
    const ic: *Icons = @ptrCast(@alignCast(ctx));
    _ = loop_mod.drain(ic.efd);
    if (ic.thread) |th| th.join();
    ic.thread = null;
    ic.job_done = true;
    ic.decoded = true;
    if (ic.notify) |cb| if (ic.notify_ctx) |nc| cb(nc);
}

const fcitx_prefix = "org.fcitx.Fcitx5.";

fn isKeyboardIm(icon_name: []const u8, id: []const u8) bool {
    return std.mem.startsWith(u8, id, "keyboard") or std.mem.eql(u8, icon_name, "input-keyboard");
}

/// The icon names to try for an input method, best first. fcitx5 installs its
/// icons with and without its application prefix, so both names are tried.
fn imCandidates(
    name_buf: *[96]u8,
    out: *[4][]const u8,
    icon_name: []const u8,
    id: []const u8,
) []const []const u8 {
    var n: usize = 0;
    if (icon_name.len > 0) {
        out[n] = icon_name;
        n += 1;
        if (std.mem.startsWith(u8, icon_name, fcitx_prefix)) {
            out[n] = icon_name[fcitx_prefix.len..];
            n += 1;
        } else if (std.fmt.bufPrint(name_buf, fcitx_prefix ++ "{s}", .{icon_name})) |s| {
            out[n] = s;
            n += 1;
        } else |_| {}
        if (std.mem.eql(u8, icon_name, "fcitx-rime")) {
            out[n] = "fcitx_rime_im";
            n += 1;
        }
    }
    if (isKeyboardIm(icon_name, id) and !std.mem.eql(u8, icon_name, "input-keyboard")) {
        out[n] = "input-keyboard";
        n += 1;
    }
    return out[0..n];
}

test "imCandidates tries both fcitx5 names and the keyboard icon" {
    var nb: [96]u8 = undefined;
    var out: [4][]const u8 = undefined;
    const rime = imCandidates(&nb, &out, "fcitx-rime", "rime");
    try std.testing.expectEqual(@as(usize, 3), rime.len);
    try std.testing.expectEqualStrings("fcitx-rime", rime[0]);
    try std.testing.expectEqualStrings("org.fcitx.Fcitx5.fcitx-rime", rime[1]);
    try std.testing.expectEqualStrings("fcitx_rime_im", rime[2]);
    const mozc = imCandidates(&nb, &out, "org.fcitx.Fcitx5.fcitx_mozc", "mozc");
    try std.testing.expectEqual(@as(usize, 2), mozc.len);
    try std.testing.expectEqualStrings("fcitx_mozc", mozc[1]);
    const kbd = imCandidates(&nb, &out, "", "keyboard-us");
    try std.testing.expectEqual(@as(usize, 1), kbd.len);
    try std.testing.expectEqualStrings("input-keyboard", kbd[0]);
    try std.testing.expectEqual(@as(usize, 0), imCandidates(&nb, &out, "", "rime").len);
}

fn parseInherits(text: []const u8, out: *[8][48]u8, lens: *[8]u8, cnt: *usize) void {
    var in_main = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len > 0 and line[0] == '[') {
            in_main = std.mem.eql(u8, line, "[Icon Theme]");
            continue;
        }
        if (!in_main or !std.mem.startsWith(u8, line, "Inherits=")) continue;
        var it = std.mem.splitScalar(u8, line["Inherits=".len..], ',');
        while (it.next()) |part| {
            if (cnt.* >= out.len) break;
            const nm = std.mem.trim(u8, part, " \r\t");
            if (nm.len == 0 or nm.len > out[0].len) continue;
            var dup = false;
            for (0..cnt.*) |i| if (std.ascii.eqlIgnoreCase(out[i][0..lens[i]], nm)) {
                dup = true;
            };
            if (dup) continue;
            for (nm, 0..) |ch, k| out[cnt.*][k] = ch;
            lens[cnt.*] = @intCast(nm.len);
            cnt.* += 1;
        }
        return;
    }
}

fn hasExt(name: []const u8, list: []const u8) bool {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return false;
    const ext = name[dot + 1 ..];
    if (ext.len == 0) return false;
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |e| if (std.ascii.eqlIgnoreCase(ext, e)) return true;
    return false;
}

pub fn fileMimeIcons(filename: []const u8) []const []const u8 {
    if (hasExt(filename, "png jpg jpeg webp gif svg bmp avif"))
        return &.{ "image-x-generic", "image" };
    if (hasExt(filename, "mp4 mkv webm mov avi flv"))
        return &.{ "video-x-generic", "video" };
    if (hasExt(filename, "mp3 flac wav ogg opus m4a"))
        return &.{ "audio-x-generic", "audio-x-mp3" };
    if (hasExt(filename, "pdf"))
        return &.{ "application-pdf", "x-office-document", "text-x-generic" };
    if (hasExt(filename, "zip tar gz xz 7z rar zst bz2"))
        return &.{ "package-x-generic", "application-x-archive" };
    if (hasExt(filename, "sh bash zsh py js ts zig rs c h cpp go lua"))
        return &.{ "text-x-script", "text-x-generic" };
    return &.{ "text-x-generic", "text-plain", "empty" };
}

/// Theme directory contexts in use: applications, and places and file types
/// for the desktop icons.
fn contextUsed(value: []const u8) bool {
    const used = [_][]const u8{
        "Applications", "Apps",  "Places",  "MimeTypes",  "Mimetypes",
        "Status",       "Panel", "Devices", "Categories",
    };
    for (used) |u| if (std.mem.eql(u8, value, u)) return true;
    return false;
}

fn better(a: Found, b: Found, px: u32) bool {
    if (a.svg != b.svg) return a.svg;
    const da = if (a.size >= px) a.size - px else (px - a.size) * 4;
    const db = if (b.size >= px) b.size - px else (px - b.size) * 4;
    return da < db;
}

/// Opaque area (alpha 24 or more) of an RGBA image as fractions of its
/// size: x0, y0, x1, y1. An image without opaque pixels gives all zeros.
pub fn opaqueBounds(img: images.Image) [4]f32 {
    const b = images.opaqueBox(img, 24) orelse return @splat(0);
    const w: f32 = @floatFromInt(img.width);
    const h: f32 = @floatFromInt(img.height);
    return .{
        @as(f32, @floatFromInt(b[0])) / w, @as(f32, @floatFromInt(b[1])) / h,
        @as(f32, @floatFromInt(b[2])) / w, @as(f32, @floatFromInt(b[3])) / h,
    };
}

/// The square to draw an icon in, so that its opaque area `b` (see
/// opaqueBounds) fills `fill` of `box` (larger side), is centered
/// horizontally and ends 3% above the bottom of `box`.
pub fn fittedRect(box: Rect, b: [4]f32, fill: f32) Rect {
    const side = @max(b[2] - b[0], b[3] - b[1]);
    if (side <= 0) return box;
    const s = box.w * std.math.clamp(fill / side, 0.9, 1.4);
    return .{
        .x = box.x + box.w / 2 - (b[0] + b[2]) / 2 * s,
        .y = box.y + box.h * 0.97 - b[3] * s,
        .w = s,
        .h = s,
    };
}

test "fittedRect fills a wide flat icon and puts it on the bottom edge" {
    // NeoLine folder: x 2.15..21.85, y 4.15..19.85 on a 24 grid.
    const b: [4]f32 = .{ 2.15 / 24.0, 4.15 / 24.0, 21.85 / 24.0, 19.85 / 24.0 };
    const box: Rect = .{ .x = 10, .y = 20, .w = 64, .h = 64 };
    const r = fittedRect(box, b, 0.94);
    const cw = (b[2] - b[0]) * r.w;
    try std.testing.expectApproxEqAbs(@as(f32, 64 * 0.94), cw, 0.01);
    try std.testing.expectApproxEqAbs(box.x + box.w / 2, r.x + (b[0] + b[2]) / 2 * r.w, 0.01);
    try std.testing.expectApproxEqAbs(box.y + box.h * 0.97, r.y + b[3] * r.w, 0.01);
    // An empty box keeps the rect; a full icon only shrinks to 0.94.
    try std.testing.expectEqual(box, fittedRect(box, @splat(0), 0.94));
    try std.testing.expectApproxEqAbs(
        @as(f32, 64 * 0.94),
        fittedRect(box, .{ 0, 0, 1, 1 }, 0.94).w,
        0.01,
    );
}

test "opaqueBounds finds the opaque pixels" {
    var px: [4 * 4 * 4]u8 = @splat(0);
    px[(1 * 4 + 2) * 4 + 3] = 255; // x 2, y 1
    px[(2 * 4 + 1) * 4 + 3] = 200; // x 1, y 2
    px[(3 * 4 + 3) * 4 + 3] = 10; // too faint
    const b = opaqueBounds(.{ .width = 4, .height = 4, .pixels = &px });
    try std.testing.expectEqual([4]f32{ 0.25, 0.25, 0.75, 0.75 }, b);
    var clear: [64]u8 = @splat(0);
    const none = opaqueBounds(.{ .width = 4, .height = 4, .pixels = &clear });
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, none);
}

fn decodeFile(gpa: std.mem.Allocator, path: [:0]const u8, px: u32) ?images.Image {
    // A PNG streams from the file: no copy of the whole file in memory.
    if (images.decodePngPath(gpa, path, px)) |img| return img else |_| {}
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const bytes = files.read(arena.allocator(), path, 8 << 20) orelse return null;
    return images.decode(gpa, bytes, px) catch null;
}

// --- curated icon packs & styling -------------------------------------------

const Jewel = struct { top: u24, mid: u24, bot: u24, glow: u24 };
const aero_jewels = [_]Jewel{
    .{ .top = 0x5CC8FF, .mid = 0x257BE8, .bot = 0x10439C, .glow = 0x8CE0FF },
    .{ .top = 0x62E8A2, .mid = 0x1FB66F, .bot = 0x0C6E42, .glow = 0x94FAD0 },
    .{ .top = 0xB88CFF, .mid = 0x7B46E6, .bot = 0x451D96, .glow = 0xDAC2FF },
    .{ .top = 0xFFE074, .mid = 0xF29F24, .bot = 0xB85C0B, .glow = 0xFFF0B3 },
    .{ .top = 0xFF8CA8, .mid = 0xE6406E, .bot = 0x991843, .glow = 0xFFBED0 },
    .{ .top = 0x6AF2FA, .mid = 0x19B5D6, .bot = 0x0B6987, .glow = 0xA8FAFF },
    .{ .top = 0x8AA6FF, .mid = 0x4A63E6, .bot = 0x223294, .glow = 0xBACBFF },
    .{ .top = 0x5CEAD6, .mid = 0x18A899, .bot = 0x0A5E58, .glow = 0x99FAF0 },
};

const NeonPair = struct { accent: u24, core: u24 };
const neon_colors = [_]NeonPair{
    .{ .accent = 0x00F5FF, .core = 0xCCF9FF }, // Cyber Cyan
    .{ .accent = 0xA855F7, .core = 0xEFE0FF }, // Neon Violet
    .{ .accent = 0xFF4BA8, .core = 0xFFD6EB }, // Laser Magenta
    .{ .accent = 0xFFB020, .core = 0xFFEDBF }, // Cyber Amber
    .{ .accent = 0x34F5A4, .core = 0xCCFFE9 }, // Matrix Emerald
    .{ .accent = 0x529BFF, .core = 0xD6E8FF }, // Electric Azure
};

pub fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0 or needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

fn matchesAny(a: []const u8, b: []const u8, keywords: []const []const u8) bool {
    for (keywords) |kw| {
        if (containsIgnoreCase(a, kw) or containsIgnoreCase(b, kw)) return true;
    }
    return false;
}

/// Map common application names/icons to crisp geometric vector icons.
pub fn categoryIcon(name: []const u8, label: []const u8) ?ui_mod.Icon {
    if (matchesAny(name, label, &.{ "ghostty", "terminal", "kitty", "alacritty", "wezterm", "foot", "konsole", "xterm", "console", "shell" })) return .terminal;
    if (matchesAny(name, label, &.{ "chrome", "chromium", "firefox", "browser", "web", "brave", "edge", "vivaldi", "zen", "opera", "safari" })) return .globe;
    if (matchesAny(name, label, &.{ "luciole", "files", "nautilus", "dolphin", "thunar", "nemo", "pcmanfm", "folder", "directory", "file-manager" })) return .folder;
    if (matchesAny(name, label, &.{ "code", "vscode", "vim", "nvim", "neovim", "emacs", "zed", "sublime", "editor", "cursor", "helix", "kate", "studio" })) return .sliders;
    if (matchesAny(name, label, &.{ "music", "mpd", "spotify", "rhythmbox", "audacious", "netease", "audio", "sound" })) return .music;
    if (matchesAny(
        name,
        label,
        &.{ "settings", "preferences", "config", "control", "tweak", "calico" },
    )) return .settings;
    if (matchesAny(name, label, &.{ "obsidian", "notes", "notion", "logseq", "markdown", "document", "text-", "writer", "pdf", "office" })) return .file;
    if (matchesAny(name, label, &.{ "qq", "chat", "discord", "telegram", "wechat", "slack", "signal", "element", "matrix", "mail", "thunderbird" })) return .bell;
    if (matchesAny(name, label, &.{ "trash", "recycle" })) return .trash;
    if (matchesAny(name, label, &.{"calc"})) return .calculator;
    if (matchesAny(name, label, &.{ "image", "photo", "gimp", "inkscape", "blender", "gallery", "loupe", "viewnior" })) return .image;
    if (matchesAny(name, label, &.{ "video", "mpv", "vlc", "obs", "kdenlive", "media" })) return .play;
    if (matchesAny(name, label, &.{ "calendar", "date" })) return .calendar;
    if (matchesAny(name, label, &.{ "monitor", "display", "btop", "htop", "system-monitor" })) return .monitor;
    if (matchesAny(name, label, &.{ "network", "wifi", "vpn", "clash", "mihomo" })) return .wifi;
    if (matchesAny(name, label, &.{ "archive", "zip", "package" })) return .grid;
    return null;
}

fn jewelFor(name: []const u8, label: []const u8, cat: ?ui_mod.Icon) Jewel {
    const idx: ?usize = if (cat) |ic| switch (ic) {
        .terminal => 5,
        .globe => 0,
        .folder => 3,
        .sliders => 6,
        .music, .play => 4,
        .settings => 2,
        .file => 7,
        .bell => 1,
        .trash => 4,
        .calculator => 6,
        else => null,
    } else null;
    if (idx) |i| return aero_jewels[i];
    const h = std.hash.Wyhash.hash(11, if (label.len > 0) label else name);
    return aero_jewels[h % aero_jewels.len];
}

fn neonFor(name: []const u8, label: []const u8, cat: ?ui_mod.Icon) NeonPair {
    const idx: ?usize = if (cat) |ic| switch (ic) {
        .terminal, .settings => 0,
        .globe => 5,
        .folder => 3,
        .sliders => 1,
        .music, .play => 2,
        .file, .bell => 4,
        else => null,
    } else null;
    if (idx) |i| return neon_colors[i];
    const h = std.hash.Wyhash.hash(29, if (label.len > 0) label else name);
    return neon_colors[h % neon_colors.len];
}

fn firstGlyph(buf: *[4]u8, label: []const u8, name: []const u8) []const u8 {
    var src = if (label.len > 0) label else name;
    while (src.len > 0 and (src[0] == ' ' or src[0] == '.' or src[0] == '/')) src = src[1..];
    if (src.len == 0) {
        buf[0] = '?';
        return buf[0..1];
    }
    var end: usize = std.unicode.utf8ByteSequenceLength(src[0]) catch 1;
    end = @min(end, src.len);
    @memcpy(buf[0..end], src[0..end]);
    if (end == 1) buf[0] = std.ascii.toUpper(buf[0]);
    return buf[0..end];
}

pub fn ringAngle(
    ui: *Ui,
    r: Rect,
    radius: f32,
    w: f32,
    angle: f32,
    stops: []const zui.Stop,
) void {
    var commands: [24]zui.Command = undefined;
    var n: usize = 0;
    ui_mod.rounded(&commands, &n, r, radius);
    ui_mod.rounded(&commands, &n, ui_mod.inset(r, w), @max(@as(f32, 0), radius - w));
    ui.scene.item(0, .{ .path = .{
        .commands = commands[0..n],
        .rule = .even_odd,
        .fill = .{ .gradient = .{ .linear = .{ .angle_degrees = angle, .stops = stops } } },
    } });
}

fn neonStops(a: f32) [4]zui.Stop {
    return .{
        .{ .color = theme.rgb(0x00F5FF, a), .position = 0 },
        .{ .color = theme.rgb(0x8B5CF6, a), .position = 0.34 },
        .{ .color = theme.rgb(0xF43F9E, a), .position = 0.68 },
        .{ .color = theme.rgb(0xFFB020, a), .position = 1 },
    };
}

pub fn drawNeonSquircle(ui: *Ui, r: Rect, rad: f32, glow_hex: u24, soft_bloom: bool) void {
    if (r.w >= 22) {
        ui.shadow(r, rad, theme.rgb(glow_hex, 0.40), r.w * 0.22, 0);
        ui.shadow(r, rad, theme.rgb(0x000000, 0.48), r.w * 0.14, r.w * 0.05);
    }
    ui.gradient(r, rad, 160, &.{
        .{ .color = theme.rgb(0x141726, 0.96), .position = 0 },
        .{ .color = theme.rgb(0x0D0F18, 0.98), .position = 0.65 },
        .{ .color = theme.rgb(0x090A12, 0.98), .position = 1 },
    });
    const ring_w = @max(1.3, r.w * 0.042);
    ringAngle(ui, r, rad, ring_w, 135, &neonStops(0.96));
    if (soft_bloom and r.w >= 26) {
        const ir = ui_mod.inset(r, ring_w * 0.6);
        const irad = @max(@as(f32, 0), rad - ring_w * 0.6);
        ringAngle(ui, ir, irad, @max(1.5, r.w * 0.045), 135, &neonStops(0.22));
    }
}

pub fn drawMonoSquircle(ui: *Ui, r: Rect, rad: f32, light_surface: bool) void {
    if (r.w >= 22) {
        const sh_a: f32 = if (light_surface) 0.18 else 0.26;
        ui.shadow(r, rad, theme.rgb(0x000000, sh_a), r.w * 0.14, r.w * 0.04);
    }
    const inner_rad = @max(@as(f32, 0), rad - 0.5);
    if (light_surface) {
        ui.scene.item(0, .{ .box = .{
            .rect = r,
            .radii = @splat(rad),
            .fill = .{ .gradient = .{ .linear = .{ .angle_degrees = 180, .stops = &.{
                .{ .color = theme.rgb(0xF8FAFD, 0.91), .position = 0 },
                .{ .color = theme.rgb(0xECEFF6, 0.87), .position = 1 },
            } } } },
            .edge = .{ .color = theme.rgb(0x000000, 0.16), .width = 1 },
        } });
    } else ui.boxEdge(0, r, rad, theme.rgb(0x14161C, 0.52), theme.rgb(0xFFFFFF, 0.22));
    ui.ring(ui_mod.inset(r, 0.5), inner_rad, 1, &.{
        .{ .color = theme.rgb(0xFFFFFF, if (light_surface) 0.75 else 0.28), .position = 0 },
        .{ .color = theme.rgb(0xFFFFFF, if (light_surface) 0.10 else 0.06), .position = 1 },
    });
}

fn drawAeroGlaze(ui: *Ui, r: Rect, rad: f32, top_a: f32, bot_a: f32) void {
    if (r.w <= 0 or r.h <= 0) return;
    const pi = std.math.pi;
    const k = @min(rad, @min(r.w, r.h) / 2.0);
    const cmds = [_]zui.Command{
        .{ .move = .{ r.x, r.y + k } },
        .{ .arc = .{ .center = .{ r.x + k, r.y + k }, .radius = k, .from = pi, .to = pi * 1.5, .clockwise = true } },
        .{ .line = .{ r.x + r.w - k, r.y } },
        .{ .arc = .{ .center = .{ r.x + r.w - k, r.y + k }, .radius = k, .from = -pi / 2.0, .to = 0, .clockwise = true } },
        .{ .line = .{ r.x + r.w, r.y + r.h * 0.44 } },
        .{ .cubic = .{
            .{ r.x + r.w * 0.68, r.y + r.h * 0.56 }, .{ r.x + r.w * 0.32, r.y + r.h * 0.50 },
            .{ r.x, r.y + r.h * 0.48 },
        } },
        .close,
    };
    ui.scene.item(0, .{ .path = .{
        .commands = &cmds,
        .fill = .{ .gradient = .{ .linear = .{ .angle_degrees = 180, .stops = &.{
            .{ .color = theme.rgb(0xFFFFFF, top_a), .position = 0 },
            .{ .color = theme.rgb(0xFFFFFF, bot_a), .position = 1 },
        } } } },
    } });
}

fn drawJewelBody(ui: *Ui, r: Rect, rad: f32, jewel: Jewel, mid_pos: f32, edge: zui.Color) void {
    ui.scene.item(0, .{ .box = .{
        .rect = r,
        .radii = @splat(rad),
        .fill = .{ .gradient = .{ .linear = .{ .angle_degrees = 180, .stops = &.{
            .{ .color = theme.rgb(jewel.top, 0.96), .position = 0 },
            .{ .color = theme.rgb(jewel.mid, 0.94), .position = mid_pos },
            .{ .color = theme.rgb(jewel.bot, 0.98), .position = 1 },
        } } } },
        .edge = .{ .color = edge, .width = 1 },
    } });
}

fn drawShadowGlyph(
    ui: *Ui,
    r: Rect,
    label: []const u8,
    name: []const u8,
    sz: f32,
    dy: f32,
    sh: zui.Color,
    fg: zui.Color,
) void {
    var gbuf: [4]u8 = undefined;
    const g = firstGlyph(&gbuf, label, name);
    ui.label(.{ .x = r.x, .y = r.y + dy, .w = r.w, .h = r.h }, g, sz, sh, .bold, .center);
    ui.label(r, g, sz, fg, .bold, .center);
}

fn drawRadialGlow(
    ui: *Ui,
    r: Rect,
    rad: f32,
    pad_px: f32,
    ctr: [2]f32,
    gr: [2]f32,
    hex: u24,
    a: f32,
) void {
    ui.scene.item(0, .{ .box = .{
        .rect = ui_mod.inset(r, pad_px),
        .radii = @splat(@max(@as(f32, 0), rad - pad_px)),
        .fill = .{ .gradient = .{ .radial = .{ .center = ctr, .radius = gr, .stops = &.{
            .{ .color = theme.rgb(hex, a), .position = 0 },
            .{ .color = theme.rgb(hex, 0), .position = 1 },
        } } } },
    } });
}

pub fn tile(ui: *Ui, r: Rect, label: []const u8) void {
    const moved = r.x != 0 or r.y != 0;
    if (moved) ui.push(0, .{ .transform = .{ 1, 0, 0, 1, r.x, r.y } });
    defer if (moved) ui.pop();
    const lr: Rect = .{ .w = r.w, .h = r.h };
    const rad = lr.w * 0.24;
    const jewel = aero_jewels[std.hash.Wyhash.hash(7, label) % aero_jewels.len];
    if (lr.w >= 22) ui.shadow(lr, rad, theme.rgb(0x000000, 0.26), lr.w * 0.14, lr.w * 0.04);
    drawJewelBody(ui, lr, rad, jewel, 0.55, theme.rgb(0xFFFFFF, 0.26));
    drawAeroGlaze(ui, ui_mod.inset(lr, 1), @max(@as(f32, 0), rad - 1), 0.30, 0.02);
    drawShadowGlyph(
        ui,
        lr,
        label,
        "",
        lr.w * 0.46,
        1,
        theme.rgb(0, 0.30),
        theme.rgb(0xFFFFFF, 0.96),
    );
}

test "icon theme switching, theme priority, and category mapping" {
    const gpa = std.testing.allocator;
    try std.testing.expectEqualStrings("Cosmic", theme_names[0]);
    try std.testing.expectEqualStrings("Cutefish", theme_names[theme_names.len - 1]);
    var ic = Icons.init(gpa);
    defer ic.deinit();
    try std.testing.expectEqualStrings("NeoLine", ic.theme_name.slice());
    ic.setTheme("NeoLine");
    try std.testing.expectEqual(@as(u32, 1), ic.pack_gen);
    ic.setTheme(" Papirus-Dark ");
    try std.testing.expectEqual(@as(u32, 2), ic.pack_gen);
    try std.testing.expectEqualStrings("Papirus-Dark", ic.theme_name.slice());
    try std.testing.expect(!ic.scanned);
    ic.setTheme("");
    try std.testing.expectEqual(@as(u32, 3), ic.pack_gen);
    try std.testing.expectEqualStrings("", ic.theme_name.slice());
    const cases = [_]struct { []const u8, []const u8, ?ui_mod.Icon }{
        .{ "com.mitchellh.ghostty", "Ghostty", .terminal }, .{ "google-chrome", "Chrome", .globe },
        .{ "dev.noctalia.luciole", "Files", .folder },      .{ "code", "VS Code", .sliders },
        .{ "spotify", "Spotify", .music },                  .{ "obsidian", "Notes", .file },
        .{ "preferences-system", "Settings", .settings },   .{ "user-trash", "Trash", .trash },
        .{ "telegram-desktop", "Telegram", .bell },         .{ "unknown-xyz", "Zebra", null },
        .{ "org.gnome.Calculator", "Calc", .calculator },
    };
    for (cases) |tc| try std.testing.expectEqual(tc[2], categoryIcon(tc[0], tc[1]));
}

test "parseInherits and Cutefish scalable/symbolic index.theme detection" {
    const idx =
        \\[Icon Theme]
        \\Name=Cutefish
        \\Inherits=Cosmic,Pop,Adwaita,hicolor
        \\[apps/scalable]
        \\Size=64
        \\Context=Applications
        \\MinSize=16
        \\MaxSize=512
        \\[apps/symbolic]
        \\Size=16
        \\Context=Applications
        \\MinSize=16
        \\MaxSize=512
        \\
    ;
    var names: [8][48]u8 = @splat(@splat(0));
    var lens: [8]u8 = @splat(0);
    var n: usize = 0;
    parseInherits(idx, &names, &lens, &n);
    try std.testing.expectEqual(@as(usize, 4), n);
    try std.testing.expectEqualStrings("Cosmic", names[0][0..lens[0]]);
    try std.testing.expectEqualStrings("hicolor", names[3][0..lens[3]]);
    try std.testing.expectEqualStrings("image-x-generic", fileMimeIcons("photo.png")[0]);
    try std.testing.expectEqualStrings("application-pdf", fileMimeIcons("spec.pdf")[0]);
}

test "icon theme fallback: chosen theme, Inherits, hicolor, built-in list" {
    const testTheme = struct {
        fn make(
            base: []const u8,
            name: []const u8,
            inherits: []const u8,
            icons: []const []const u8,
        ) !void {
            var buf: [512]u8 = undefined;
            const dir = try std.fmt.bufPrint(&buf, "{s}/{s}/apps/48", .{ base, name });
            try std.testing.expect(files.makePath(dir));
            var ibuf: [512]u8 = undefined;
            const ip = try std.fmt.bufPrint(&ibuf, "{s}/{s}/index.theme", .{ base, name });
            var tbuf: [256]u8 = undefined;
            const text = try std.fmt.bufPrint(
                &tbuf,
                "[Icon Theme]\nName={s}\nInherits={s}\nDirectories=apps/48\n" ++
                    "[apps/48]\nSize=48\nContext=Applications\n",
                .{ name, inherits },
            );
            try std.testing.expect(files.writeAtomic(ip, text));
            for (icons) |icon| {
                var fbuf: [512]u8 = undefined;
                const fp = try std.fmt.bufPrint(&fbuf, "{s}/{s}.svg", .{ dir, icon });
                try std.testing.expect(files.writeAtomic(fp, "<svg/>"));
            }
        }
    }.make;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const base = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    try testTheme(base, "Foo", "Bar", &.{"a"});
    try testTheme(base, "Bar", "", &.{ "a", "b" });
    try testTheme(base, "hicolor", "", &.{ "a", "b", "c" });
    try testTheme(base, "Adwaita", "hicolor", &.{ "a", "b", "c", "d" });
    var ic = Icons.init(std.testing.allocator);
    defer ic.deinit();
    const want = [_][2][]const u8{
        .{ "a", "/Foo/" }, .{ "b", "/Bar/" }, .{ "c", "/hicolor/" }, .{ "d", "/Adwaita/" },
    };
    ic.setTheme("Foo");
    ic.scanBases(&.{base});
    for (want) |w| {
        const f = ic.resolve(w[0], 48) orelse return error.TestUnexpectedResult;
        try std.testing.expect(std.mem.indexOf(u8, f.path, w[1]) != null);
    }
    // No theme has the icon: draw falls back to the label tile.
    try std.testing.expect(ic.resolve("e", 48) == null);
    // Auto uses the built-in list: Adwaita comes before hicolor.
    ic.setTheme("");
    ic.scanBases(&.{base});
    const f = ic.resolve("a", 48) orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.indexOf(u8, f.path, "/Adwaita/") != null);
}

test "user hicolor without index.theme and loose icon files resolve" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const base = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    var dbuf: [512]u8 = undefined;
    const hdir = try std.fmt.bufPrint(&dbuf, "{s}/hicolor/256x256/apps", .{base});
    try std.testing.expect(files.makePath(hdir));
    var fbuf: [512]u8 = undefined;
    const hp = try std.fmt.bufPrint(&fbuf, "{s}/mhxy.png", .{hdir});
    try std.testing.expect(files.writeAtomic(hp, "png"));
    const lp = try std.fmt.bufPrint(&fbuf, "{s}/loose.png", .{base});
    try std.testing.expect(files.writeAtomic(lp, "png"));

    var ic = Icons.init(std.testing.allocator);
    defer ic.deinit();
    ic.setTheme("");
    const zbase = try ic.arena.allocator().alloc(u8, base.len + 1);
    for (base, 0..) |ch, idx| zbase[idx] = ch;
    zbase[base.len] = 0;
    try ic.pixmaps.append(ic.gpa, zbase[0..base.len :0]);
    ic.scanBases(&.{base});
    const r1 = ic.resolve("mhxy", 64) orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.endsWith(u8, r1.path, "/256x256/apps/mhxy.png"));
    const r2 = ic.resolve("loose", 64) orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.endsWith(u8, r2.path, "/loose.png"));
    const r3 = ic.resolve("loose.png", 64) orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.endsWith(u8, r3.path, "/loose.png"));
}
