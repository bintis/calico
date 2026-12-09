// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Text: fontconfig lookup, HarfBuzz shaping, FreeType rasterization into
//! zui glyph pages (per-canvas Glyphs; cached FT_Size handles per Font).
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const zui = @import("zui");
const memory = @import("memory.zig");
const i18n = @import("i18n.zig");
const config_mod = @import("config.zig");

pub const Weight = enum(u8) { regular, medium, bold, light };
pub const Align = enum(u8) { start, center, end };

const fl_hi: i32 = (1 << 2) | (1 << 1) | (1 << 15);
const fl_lo: i32 = (1 << 2) | (1 << 16);

const SharedMap = struct {
    hash: u64 = 0,
    len: u16 = 0,
    refs: u8 = 0,
    bytes: []align(std.heap.page_size_min) const u8 = &.{},
};

const Font = struct {
    map_idx: u8,
    face: c.FT_Face,
    hb: *c.hb_font_t,
    sizes: [24]c.FT_Size = @splat(null),
    size_px: [24]u16 = @splat(0),
    size_strike: [24]u16 = @splat(0),
    size_n: u8 = 0,
    max_sizes: u8 = 24,
    evict: u8 = 0,
    active_px: u16 = 0,
    strike_px: u16 = 0,

    fn activate(f: *Font, px: u16) bool {
        if (f.active_px == px) return true;
        for (0..f.size_n) |i| if (f.size_px[i] == px) {
            if (c.FT_Activate_Size(f.sizes[i]) != 0) return false;
            f.active_px = px;
            f.strike_px = f.size_strike[i];
            return true;
        };
        var idx: ?u8 = null;
        if (f.size_n < @min(f.max_sizes, f.sizes.len)) {
            var sz: c.FT_Size = null;
            if (c.FT_New_Size(f.face, &sz) == 0 and c.FT_Activate_Size(sz) == 0) {
                idx = f.size_n;
                f.sizes[f.size_n] = sz;
                f.size_n += 1;
            }
        } else if (f.size_n > 0) {
            const v = f.evict % f.size_n;
            f.evict +%= 1;
            if (c.FT_Activate_Size(f.sizes[v]) != 0) return false;
            idx = v;
        }
        const fixed_sz = (f.face.*.face_flags & c.FT_FACE_FLAG_FIXED_SIZES) != 0 and
            f.face.*.num_fixed_sizes > 0;
        var strike: u16 = px;
        if (fixed_sz) {
            const avail = f.face.*.available_sizes;
            const n: usize = @intCast(f.face.*.num_fixed_sizes);
            var best: usize = 0;
            var best_h: c.FT_Short = avail[0].height;
            for (1..n) |i| {
                const h = avail[i].height;
                const want: c.FT_Short = @intCast(@min(px, 512));
                if ((best_h < want and h > best_h) or (h >= want and h < best_h)) {
                    best = i;
                    best_h = h;
                }
            }
            if (c.FT_Select_Size(f.face, @intCast(best)) != 0) {
                if (idx) |i| f.size_px[i] = 0;
                f.active_px = 0;
                return false;
            }
            strike = @intCast(@max(1, best_h));
        } else if (c.FT_Set_Pixel_Sizes(f.face, 0, px) != 0) {
            if (idx) |i| f.size_px[i] = 0;
            f.active_px = 0;
            return false;
        }
        if (idx) |i| {
            f.size_px[i] = px;
            f.size_strike[i] = strike;
        }
        f.active_px = px;
        f.strike_px = strike;
        return true;
    }
};

const Placed = struct { font: u8, glyph: u32, x: i32, y: i32 };
/// One cached shaped run: t.placed[start..][0..len] and its advance.
const Run = struct { start: u32, len: u32, pen: i32 };
const Shaped = struct { pen: i32, glyphs: []const Placed };
/// The run cache starts again when t.placed has more glyphs than this.
const max_placed = 8192;
/// The size cache bound of the CJK fonts (odd slots). See Font.max_sizes.
const cjk_sizes = 2;
pub const Request = struct {
    rect: [4]f32, value: []const u8, size: f32,
    weight: Weight = .regular, alignment: Align = .start, color: zui.Color,
};

const slot_emoji: u8 = 8;

const patterns = [_][:0]const u8{
    "Inter:weight=regular",  "sans-serif:charset=4e2d:weight=regular",
    "Inter:weight=medium",   "sans-serif:charset=4e2d:weight=medium",
    "Inter:weight=bold",     "sans-serif:charset=4e2d:weight=bold",
    // The lock clock (design 5.6 lock.clock: 96 px, weight 300).
    "Inter Display:weight=light", "sans-serif:charset=4e2d:weight=light",
    "emoji,Noto Color Emoji,sans-serif",
};

pub const Text = struct {
    gpa: std.mem.Allocator,
    library: c.FT_Library = null,
    maps: [patterns.len]SharedMap = @splat(.{}),
    fonts: [patterns.len]?Font = @splat(null),
    tried: [patterns.len]bool = @splat(false),
    /// The family name as the config gives it (setFont). familyName trims it.
    family: config_mod.SmallText = .{},
    font_scale: f32 = 1.0,
    /// The UI language of the open fonts. It selects the Han glyph shapes.
    lang: i18n.Lang = .en,
    placed: std.ArrayList(Placed) = .empty,
    runs: std.AutoHashMapUnmanaged(u64, Run) = .empty,
    /// True after a new run was shaped or a new glyph was rasterized. The shell
    /// then gives the HarfBuzz, FreeType and font pages back (Shell.frameSettled).
    touched: bool = false,
    buffer: ?*c.hb_buffer_t = null,
    tnum: c.hb_feature_t = undefined,

    pub fn init(gpa: std.mem.Allocator) !Text {
        var t: Text = .{ .gpa = gpa, .lang = i18n.lang };
        if (c.FT_Init_FreeType(&t.library) != 0) return error.FreeType;
        t.buffer = c.hb_buffer_create();
        _ = c.hb_feature_from_string("tnum", -1, &t.tnum);
        t.openSlots(&.{ 0, 1, 2, 3, 4, 5, 6, 7 });
        memory.trimHeap();
        return t;
    }

    /// Give the pages of the mapped font files back to the page cache. The
    /// files are mapped read-only, so no data is lost. A page comes back when
    /// a glyph or a shaping step reads it again.
    pub fn releasePages(t: *Text) void {
        for (t.maps) |m| if (m.refs > 0 and m.bytes.len > 0) {
            _ = linux.madvise(@constCast(m.bytes.ptr), m.bytes.len, linux.MADV.DONTNEED);
        };
    }

    pub fn trimIdle(t: *Text) void {
        // The run cache stays: it has a fixed bound (max_placed).
        if (t.placed.items.len == 0 and t.placed.capacity > 256) t.placed.clearAndFree(t.gpa);
    }

    pub fn deinit(t: *Text) void {
        for (0..t.fonts.len) |slot| t.releaseFont(slot);
        if (t.buffer) |b| c.hb_buffer_destroy(b);
        _ = c.FT_Done_FreeType(t.library);
        t.placed.deinit(t.gpa);
        t.runs.deinit(t.gpa);
    }

    fn dropMap(t: *Text, idx: u8) void {
        const m = &t.maps[idx];
        if (m.refs == 0) return;
        m.refs -= 1;
        if (m.refs == 0) { std.posix.munmap(m.bytes); m.* = .{}; }
    }

    fn releaseFont(t: *Text, slot: usize) void {
        t.forgetRuns();
        if (t.fonts[slot]) |*f| {
            c.hb_font_destroy(f.hb);
            _ = c.FT_Done_Face(f.face);
            t.dropMap(f.map_idx);
            t.fonts[slot] = null;
        }
    }

    /// Set the primary font family (empty = Inter default) and text scale
    /// (0.85..1.40). Returns true when callers should reset canvas glyph caches.
    /// A change of i18n.lang also opens the fonts again (Han glyph shapes of the language).
    pub fn setFont(t: *Text, family: config_mod.SmallText, scale: f32) bool {
        const clamped = std.math.clamp(scale, 0.85, 1.40);
        const fam_changed = !std.mem.eql(u8, t.familyName(), trimFamily(&family));
        const scale_changed = @abs(t.font_scale - clamped) > 0.001;
        const lang_changed = t.lang != i18n.lang;
        if (!fam_changed and !scale_changed and !lang_changed) return false;
        t.font_scale = clamped;
        if (lang_changed) {
            t.lang = i18n.lang;
            t.family = family;
            for (0..t.fonts.len) |slot| {
                t.releaseFont(slot);
                t.tried[slot] = false;
            }
            t.openSlots(&.{ 0, 1, 2, 3, 4, 5, 6, 7 });
            return true;
        }
        if (fam_changed) {
            t.family = family;
            for ([_]usize{ 0, 2, 4, 6 }) |slot| {
                t.releaseFont(slot);
                t.tried[slot] = false;
            }
            t.openSlots(&.{ 0, 2, 4, 6 });
        }
        return true;
    }

    /// The primary family name without spaces or tabs at the ends (empty = Inter default).
    fn familyName(t: *const Text) []const u8 {
        return trimFamily(&t.family);
    }

    fn trimFamily(family: *const config_mod.SmallText) []const u8 {
        return std.mem.trim(u8, family.slice(), " \t");
    }

    fn patternFor(t: *const Text, slot: u8, buf: *[96]u8) [:0]const u8 {
        const weights = [_][]const u8{ "regular", "medium", "bold", "light" };
        const w = weights[@min(slot / 2, weights.len - 1)];
        const fam = t.familyName();
        if (slot == slot_emoji) return patterns[slot_emoji];
        if (fam.len > 0 and slot % 2 == 0) {
            return std.fmt.bufPrintSentinel(
                buf,
                "{s}:weight={s}",
                .{ fam, w },
                0,
            ) catch patterns[slot];
        }
        // The fallback font for Han text. Its region gives the glyph shapes of the language.
        // fontconfig alone often ignores lang, so the pattern names the regional families first.
        if (slot % 2 == 1) {
            const lead: []const u8 = switch (t.lang) {
                .en => return patterns[slot],
                .zh => "Noto Sans CJK SC,Source Han Sans SC",
            };
            return std.fmt.bufPrintSentinel(
                buf,
                "{s},sans-serif:charset=4e2d:lang={s}:weight={s}",
                .{ lead, i18n.langTag(t.lang), w },
                0,
            ) catch patterns[slot];
        }
        return patterns[slot];
    }

    fn openSlots(t: *Text, wanted: []const u8) void {
        const Match = struct { slot: u8, index: c_int, len: u16, path: [512]u8 };
        var matches: [patterns.len]Match = undefined;
        var match_n: usize = 0;
        var config: ?*c.FcConfig = null;
        var pat_buf: [96]u8 = undefined;
        for (wanted) |slot| {
            if (t.tried[slot]) continue;
            t.tried[slot] = true;
            if (config == null) config = c.FcInitLoadConfigAndFonts();
            const p = c.FcNameParse(t.patternFor(slot, &pat_buf).ptr) orelse continue;
            defer c.FcPatternDestroy(p);
            _ = c.FcConfigSubstitute(config, p, c.FcMatchPattern);
            c.FcDefaultSubstitute(p);
            var res: c.FcResult = undefined;
            const m = c.FcFontMatch(config, p, &res) orelse continue;
            defer c.FcPatternDestroy(m);
            var file: [*c]c.FcChar8 = null;
            var index: c_int = 0;
            if (c.FcPatternGetString(m, "file", 0, &file) != c.FcResultMatch) continue;
            _ = c.FcPatternGetInteger(m, "index", 0, &index);
            if (match_n >= matches.len) continue;
            const span = std.mem.span(@as([*:0]const u8, @ptrCast(file)));
            const mt = &matches[match_n];
            const z = std.fmt.bufPrintSentinel(&mt.path, "{s}", .{span}, 0) catch continue;
            mt.slot = slot; mt.index = index; mt.len = @intCast(z.len);
            match_n += 1;
        }
        if (config) |cfg| {
            c.FcConfigDestroy(cfg);
            // FcDefaultSubstitute loads the default configuration. FcFini frees it.
            c.FcFini();
            memory.trimHeap();
        }
        for (matches[0..match_n]) |*mt| {
            t.fonts[mt.slot] = t.openPath(mt.path[0..mt.len :0], mt.index);
            if (mt.slot % 2 == 1) if (t.fonts[mt.slot]) |*f| {
                f.max_sizes = cjk_sizes;
            };
        }
    }

    fn openPath(t: *Text, path: [:0]const u8, index: c_int) ?Font {
        const h = std.hash.Wyhash.hash(0, path);
        const plen: u16 = @intCast(@min(path.len, std.math.maxInt(u16)));
        var midx: ?u8 = null;
        for (&t.maps, 0..) |*m, i| if (m.refs > 0 and m.hash == h and m.len == plen) {
            m.refs += 1; midx = @intCast(i); break;
        };
        if (midx == null) for (&t.maps, 0..) |*m, i| if (m.refs == 0) {
            const bytes = mapFileZ(path) orelse return null;
            m.* = .{ .hash = h, .len = plen, .refs = 1, .bytes = bytes };
            midx = @intCast(i); break;
        };
        const idx = midx orelse return null;
        const map = t.maps[idx].bytes;
        var face: c.FT_Face = null;
        if (c.FT_New_Memory_Face(t.library, map.ptr, @intCast(map.len), index, &face) != 0) {
            t.dropMap(idx); return null;
        }
        const ro = c.HB_MEMORY_MODE_READONLY;
        const blob = c.hb_blob_create(map.ptr, @intCast(map.len), ro, null, null);
        defer c.hb_blob_destroy(blob);
        const hb_face = c.hb_face_create(blob, @intCast(index & 0xffff));
        defer c.hb_face_destroy(hb_face);
        const hb_font = c.hb_font_create(hb_face) orelse {
            _ = c.FT_Done_Face(face); t.dropMap(idx); return null;
        };
        const inst = index >> 16;
        if (inst > 0) c.hb_font_set_var_named_instance(hb_font, @intCast(inst - 1));
        return .{ .map_idx = idx, .face = face, .hb = hb_font };
    }

    fn slotFor(weight: Weight, cjk: bool) u8 {
        return @intFromEnum(weight) * 2 + @intFromBool(cjk);
    }

    fn font(t: *Text, weight: Weight, cjk: bool) ?u8 {
        const want = slotFor(weight, cjk);
        t.openSlots(&.{want});
        if (t.fonts[want] != null) return want;
        const plain = slotFor(weight, false);
        t.openSlots(&.{plain});
        if (t.fonts[plain] != null) return plain;
        t.openSlots(&.{0});
        return if (t.fonts[0] != null) 0 else null;
    }

    fn fontEmoji(t: *Text) ?u8 {
        t.openSlots(&.{slot_emoji});
        return if (t.fonts[slot_emoji] != null) slot_emoji else null;
    }

    fn covered(t: *Text, slot: u8, codepoint: u21) bool {
        if (codepoint < 0x80) return true;
        return c.FT_Get_Char_Index(t.fonts[slot].?.face, codepoint) != 0;
    }

    fn shape(t: *Text, slot: u8, bytes: []const u8, px: u16, pen: *i32) !void {
        const f = t.fonts[slot].?;
        const b = t.buffer.?;
        c.hb_buffer_clear_contents(b);
        c.hb_buffer_add_utf8(b, bytes.ptr, @intCast(bytes.len), 0, @intCast(bytes.len));
        c.hb_buffer_guess_segment_properties(b);
        const scale: c_int = @as(c_int, px) * 64;
        c.hb_font_set_scale(f.hb, scale, scale);
        c.hb_shape(f.hb, b, &t.tnum, 1);
        var n: c_uint = 0;
        const infos = c.hb_buffer_get_glyph_infos(b, &n);
        const positions = c.hb_buffer_get_glyph_positions(b, &n);
        for (0..n) |i| {
            const p = positions[i];
            try t.placed.append(t.gpa, .{ .font = slot, .glyph = infos[i].codepoint, .x = pen.* + p.x_offset, .y = -p.y_offset });
            pen.* += p.x_advance;
        }
    }

    /// Shape value, or take the run from the run cache. The cache keeps each run
    /// in t.placed, so a steady frame does not call HarfBuzz and reads no font page.
    fn layout(t: *Text, value: []const u8, weight: Weight, px: u16) !Shaped {
        var hash = std.hash.Wyhash.init(px);
        hash.update(value);
        hash.update(&.{@intFromEnum(weight)});
        const key = hash.final();
        if (t.runs.get(key)) |r| {
            return .{ .pen = r.pen, .glyphs = t.placed.items[r.start..][0..r.len] };
        }
        if (t.placed.items.len > max_placed) t.forgetRuns();
        const first = t.placed.items.len;
        errdefer t.placed.shrinkRetainingCapacity(first);
        const pen = try t.shapeAll(value, weight, px);
        t.touched = true;
        const glyphs = t.placed.items[first..];
        const run: Run = .{ .start = @intCast(first), .len = @intCast(glyphs.len), .pen = pen };
        t.runs.put(t.gpa, key, run) catch {};
        return .{ .pen = pen, .glyphs = glyphs };
    }

    fn forgetRuns(t: *Text) void {
        t.placed.clearRetainingCapacity();
        t.runs.clearRetainingCapacity();
    }

    /// Shape value. The glyphs go to the end of t.placed. Returns the advance in 26.6 pixels.
    fn shapeAll(t: *Text, value: []const u8, weight: Weight, px: u16) !i32 {
        const primary = t.font(weight, false) orelse return error.NoFont;
        const cjk = t.font(weight, true) orelse primary;
        var pen: i32 = 0;
        var view = std.unicode.Utf8View.init(value) catch return 0;
        var it = view.iterator();
        var start: usize = 0;
        var current: ?u8 = null;
        while (true) {
            const at = it.i;
            const cp = it.nextCodepoint() orelse break;
            const keep_emoji = current == slot_emoji and
                (cp == 0x200D or cp == 0xFE0F or (cp >= 0x1F3FB and cp <= 0x1F3FF));
            const slot: u8 = if (keep_emoji)
                slot_emoji
            else if (t.covered(primary, cp))
                primary
            else if (t.covered(cjk, cp))
                cjk
            else if (cp >= 0x2000) blk: {
                const em = t.fontEmoji() orelse break :blk cjk;
                break :blk if (t.covered(em, cp)) em else cjk;
            } else cjk;
            if (current) |cur| if (cur != slot) {
                try t.shape(cur, value[start..at], px, &pen);
                start = at;
            };
            current = slot;
        }
        if (current) |cur| try t.shape(cur, value[start..], px, &pen);
        return pen;
    }

    pub fn width(t: *Text, value: []const u8, size: f32, weight: Weight, scale: f32) f32 {
        const px: u16 = @max(1, @as(u16, @intFromFloat(@round(size * t.font_scale * scale))));
        const pen = (t.layout(value, weight, px) catch return 0).pen;
        return @as(f32, @floatFromInt(pen)) / 64 / scale;
    }

    pub fn draw(t: *Text, g: *Glyphs, canvas: *zui.Canvas, scene: *zui.Scene, r: Request, scale: f32) void {
        if (r.value.len == 0) return;
        const px: u16 = @max(1, @as(u16, @intFromFloat(@round(r.size * t.font_scale * scale))));
        const shaped = t.layout(r.value, r.weight, px) catch return;
        const pen = shaped.pen;
        const pf = &(t.fonts[t.font(r.weight, false) orelse return].?);
        if (!pf.activate(px)) return;
        const metrics = pf.face.*.size.*.metrics;
        const ascent: f32 = @floatFromInt(metrics.ascender >> 6);
        const descent: f32 = @floatFromInt(-(metrics.descender >> 6));
        const box_h = r.rect[3] * scale;
        const baseline = @round(r.rect[1] * scale + (box_h - ascent - descent) / 2 + ascent);
        const text_w: f32 = @as(f32, @floatFromInt(pen)) / 64;
        const rem = r.rect[2] * scale - text_w;
        const dx: f32 = switch (r.alignment) { .start => 0, .center => rem / 2, .end => rem };
        const origin = @round(r.rect[0] * scale + dx);
        var page: ?u32 = null;
        g.quads.clearRetainingCapacity();
        for (shaped.glyphs) |p| {
            const s = g.slot(t, canvas, .{ .font = p.font, .glyph = p.glyph, .px = px }) orelse continue;
            if (s.w == 0) continue;
            if (page != null and page.? != s.page) g.flush(scene, page.?, r.color);
            page = s.page;
            const qs = s.qscale;
            const gx = origin + @round(@as(f32, @floatFromInt(p.x)) / 64) +
                @as(f32, @floatFromInt(s.left)) * qs;
            const gy = baseline + @round(@as(f32, @floatFromInt(p.y)) / 64) -
                @as(f32, @floatFromInt(s.top)) * qs;
            const fw: f32 = @floatFromInt(s.w);
            const fh: f32 = @floatFromInt(s.h);
            g.quads.append(t.gpa, .{
                .dest = .{
                    .x = gx / scale, .y = gy / scale,
                    .w = fw * qs / scale, .h = fh * qs / scale,
                },
                .source = .{ .x = @floatFromInt(s.x), .y = @floatFromInt(s.y), .w = fw, .h = fh },
            }) catch return;
        }
        if (page) |p| g.flush(scene, p, r.color);
    }
};

fn mapFileZ(path: [:0]const u8) ?[]align(std.heap.page_size_min) const u8 {
    const rc = linux.open(path.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const end = linux.lseek(fd, 0, linux.SEEK.END);
    if (linux.errno(end) != .SUCCESS or end == 0) return null;
    const size: usize = end;
    const addr = linux.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
    if (linux.errno(addr) != .SUCCESS) return null;
    const p: [*]align(std.heap.page_size_min) const u8 = @ptrFromInt(addr);
    return p[0..size];
}

const Key = struct { font: u8, glyph: u32, px: u16 };
const Slot = struct {
    page: u32, x: u16, y: u16, w: u16, h: u16, left: i16, top: i16, qscale: f32 = 1,
};
const Page = struct { id: u32, x: u16 = 1, y: u16 = 1, row: u16 = 0 };

/// The glyph cache of one canvas.
pub const Glyphs = struct {
    gpa: std.mem.Allocator,
    cache: std.AutoHashMapUnmanaged(Key, Slot) = .empty,
    pages: std.ArrayList(Page) = .empty,
    color_pages: std.ArrayList(Page) = .empty,
    quads: std.ArrayList(zui.Quad) = .empty,
    bitmap: std.ArrayList(u8) = .empty,

    pub fn deinit(g: *Glyphs) void {
        g.cache.deinit(g.gpa);
        inline for (.{ &g.pages, &g.color_pages, &g.quads, &g.bitmap }) |list| {
            list.deinit(g.gpa);
        }
    }

    pub fn reset(g: *Glyphs) void {
        g.cache.clearAndFree(g.gpa);
        inline for (.{ &g.pages, &g.color_pages, &g.quads, &g.bitmap }) |l| {
            l.clearAndFree(g.gpa);
        }
    }

    /// Reclaim bloated glyph pages and scratch buffers on idle persistent canvases.
    pub fn trimExcess(g: *Glyphs, canvas: *zui.Canvas) bool {
        if (g.pages.items.len > 2 or g.color_pages.items.len > 1 or g.cache.count() > 384) {
            for (g.pages.items) |p| canvas.atlas.glyphDrop(p.id);
            for (g.color_pages.items) |p| canvas.atlas.glyphDrop(p.id);
            g.reset();
            return true;
        }
        if (g.quads.capacity > 64) g.quads.clearAndFree(g.gpa);
        if (g.bitmap.capacity > 4096) g.bitmap.clearAndFree(g.gpa);
        return false;
    }

    fn slot(g: *Glyphs, t: *Text, canvas: *zui.Canvas, key: Key) ?Slot {
        if (g.cache.get(key)) |s| return s;
        t.touched = true;
        const f = &(t.fonts[key.font].?);
        if (!f.activate(key.px)) return null;
        var fl = if (key.px >= 20) fl_hi else fl_lo;
        if ((f.face.*.face_flags & c.FT_FACE_FLAG_COLOR) != 0) fl |= c.FT_LOAD_COLOR;
        if (c.FT_Load_Glyph(f.face, key.glyph, fl) != 0) return null;
        const glyph = f.face.*.glyph;
        const bm = &glyph.*.bitmap;
        const has_strike = (f.face.*.face_flags & c.FT_FACE_FLAG_FIXED_SIZES) != 0 and
            f.strike_px > 0;
        const qs: f32 = if (has_strike)
            @as(f32, @floatFromInt(key.px)) / @as(f32, @floatFromInt(f.strike_px))
        else
            1;
        var s: Slot = .{
            .page = 0, .x = 0, .y = 0, .w = @intCast(bm.width), .h = @intCast(bm.rows),
            .left = @intCast(glyph.*.bitmap_left), .top = @intCast(glyph.*.bitmap_top),
            .qscale = qs,
        };
        if (s.w > 0 and s.h > 0) {
            const colored = bm.pixel_mode == c.FT_PIXEL_MODE_BGRA;
            const place = g.reserve(canvas, s.w, s.h, colored) orelse return null;
            s.page = place.id;
            s.x = place.x;
            s.y = place.y;
            const pitch: usize = @intCast(@abs(bm.pitch));
            const bpp: usize = if (colored) 4 else 1;
            const row_bytes = @as(usize, s.w) * bpp;
            g.bitmap.resize(g.gpa, row_bytes * s.h) catch return null;
            if (colored) {
                swizzleBgraToRgba(g.bitmap.items, bm.buffer, s.w, s.h, pitch);
            } else {
                for (0..s.h) |row| {
                    const dst = g.bitmap.items[row * row_bytes ..][0..row_bytes];
                    const src = bm.buffer[row * pitch ..][0..row_bytes];
                    for (dst, src) |*d, v| d.* = v;
                }
            }
            canvas.atlas.glyphUpdate(
                s.page, s.x, s.y, s.w, s.h, g.bitmap.items, @intCast(row_bytes),
            );
            if (g.bitmap.capacity > 16384) g.bitmap.clearAndFree(g.gpa);
        }
        g.cache.put(g.gpa, key, s) catch return null;
        return s;
    }

    const Place = struct { id: u32, x: u16, y: u16 };

    fn reserve(g: *Glyphs, canvas: *zui.Canvas, w: u16, h: u16, colored: bool) ?Place {
        const list = if (colored) &g.color_pages else &g.pages;
        const side: u16 = @intCast(zui.glyph_side);
        if (list.items.len > 0) {
            const p = &list.items[list.items.len - 1];
            if (p.x + w + 1 > side) {
                p.y += p.row + 1;
                p.x = 1;
                p.row = 0;
            }
            if (p.y + h + 1 <= side) {
                const at: Place = .{ .id = p.id, .x = p.x, .y = p.y };
                p.x += w + 1;
                p.row = @max(p.row, h);
                return at;
            }
        }
        const id = canvas.atlas.glyphPage(colored) orelse return null;
        list.append(g.gpa, .{ .id = id }) catch return null;
        return g.reserve(canvas, w, h, colored);
    }

    fn flush(g: *Glyphs, scene: *zui.Scene, page: u32, color: zui.Color) void {
        if (g.quads.items.len == 0) return;
        scene.item(0, .{ .glyphs = .{ .page = page, .quads = g.quads.items, .color = color } });
        g.quads.clearRetainingCapacity();
    }
};

fn swizzleBgraToRgba(dst: []u8, src: [*]const u8, w: u16, h: u16, pitch: usize) void {
    const rb: usize = @as(usize, w) * 4;
    for (0..h) |row| {
        const drow = dst[row * rb ..][0..rb];
        const srow = src[row * pitch ..][0..rb];
        var x: usize = 0;
        while (x < rb) : (x += 4) {
            drow[x] = srow[x + 2];
            drow[x + 1] = srow[x + 1];
            drow[x + 2] = srow[x];
            drow[x + 3] = srow[x + 3];
        }
    }
}

test "a CJK font keeps a small size cache and correct sizes" {
    var t = try Text.init(std.testing.allocator);
    defer t.deinit();
    const slot = t.font(.regular, true) orelse return error.SkipZigTest;
    if (slot % 2 == 0) return error.SkipZigTest;
    const f = &(t.fonts[slot].?);
    try std.testing.expect(f.activate(26));
    const asc0 = f.face.*.size.*.metrics.ascender;
    for (0..20) |k| try std.testing.expect(f.activate(@intCast(12 + k * 2)));
    try std.testing.expect(f.size_n <= cjk_sizes);
    try std.testing.expect(f.activate(26));
    try std.testing.expectEqual(asc0, f.face.*.size.*.metrics.ascender);
}

test "Font.activate eviction preserves cached pixel sizes and deduplicates maps" {
    var t = try Text.init(std.testing.allocator);
    defer t.deinit();
    var map_count: usize = 0;
    for (t.maps) |m| if (m.refs > 0) {
        map_count += 1;
    };
    try std.testing.expect(map_count >= 1 and map_count <= 4);
    for ([_]Weight{ .medium, .bold }) |w| {
        const slot = t.font(w, false) orelse return error.NoFont;
        const f = &(t.fonts[slot].?);
        try std.testing.expect(f.activate(26));
        const asc0 = f.face.*.size.*.metrics.ascender;
        const desc0 = f.face.*.size.*.metrics.descender;
        const g2 = c.FT_Get_Char_Index(f.face, '2');
        try std.testing.expectEqual(@as(c.FT_Error, 0), c.FT_Load_Glyph(f.face, g2, fl_hi));
        const w0 = f.face.*.glyph.*.bitmap.width;
        const h0 = f.face.*.glyph.*.bitmap.rows;
        for (0..36) |k| {
            const px: u16 = @intCast(12 + k * 2);
            try std.testing.expect(f.activate(px));
        }
        try std.testing.expect(f.activate(26));
        try std.testing.expectEqual(asc0, f.face.*.size.*.metrics.ascender);
        try std.testing.expectEqual(desc0, f.face.*.size.*.metrics.descender);
        try std.testing.expectEqual(@as(c.FT_Error, 0), c.FT_Load_Glyph(f.face, g2, fl_hi));
        try std.testing.expectEqual(w0, f.face.*.glyph.*.bitmap.width);
        try std.testing.expectEqual(h0, f.face.*.glyph.*.bitmap.rows);
    }
}
