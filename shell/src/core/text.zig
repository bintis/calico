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
const loop = @import("loop.zig");
const fallback = @import("font_fallback.zig");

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
    /// The face index in the file (FreeType form, with the named instance).
    index: c_int,
    /// The font was read since the last park().
    used: bool = true,
    /// The auto hinter keeps approximately 0.15 MB for a face that loaded a
    /// glyph. park() makes the face new when no glyph loaded since its last call.
    glyphs: enum { none, new, old } = .none,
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
/// One cached shaped run: t.placed[start..][0..len] and its advance. `seen`:
/// a text used it since the last park().
const Run = struct { start: u32, size: RunSize, pen: i32 };
const RunSize = packed struct(u32) { len: u31, seen: bool = true };
/// A font that park() closed. Its file stays mapped, so it opens again without
/// a font search.
const Parked = struct { map_idx: u8, index: c_int, max_sizes: u8 };
const Shaped = struct { pen: i32, glyphs: []const Placed };
/// The run cache starts again when t.placed has more glyphs than this.
const max_placed = 8192;
/// The size cache bound of the CJK fonts (odd slots). See Font.max_sizes.
const cjk_sizes = 2;
/// The number of fonts that a search for a missing glyph can open. They use
/// the slots after `patterns`.
const extra_max = 8;
/// All extra fonts close when a new one finds no free slot, at most once in
/// this time.
const extra_reset_ns = 60 * std.time.ns_per_s;
/// The number of code points that one text can search for.
const batch_max = 16;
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
    "emoji:charset=1f600:color=true",
};

const slot_n = patterns.len + extra_max;

pub const Text = struct {
    gpa: std.mem.Allocator,
    library: c.FT_Library = null,
    maps: [slot_n]SharedMap = @splat(.{}),
    fonts: [slot_n]?Font = @splat(null),
    parked: [slot_n]?Parked = @splat(null),
    tried: [patterns.len]bool = @splat(false),
    /// Incremented when the extra fonts close. It makes the old glyphs of
    /// their slots invalid in each glyph cache (Key.epoch).
    epoch: u16 = 0,
    extra_reset_at: u64 = 0,
    /// Code points that no font has, the newest at missing_i - 1. They cost
    /// no second search.
    missing: [256]u21 = @splat(0),
    missing_i: u8 = 0,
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

    /// Close the fonts and forget the runs that nothing used since the last
    /// call. A closed font opens again for its next new text. Drawn glyphs and
    /// kept runs do not need it. A Han font holds approximately 0.3 MB of heap.
    /// Optional: only a program that calls this has parked fonts.
    pub fn park(t: *Text) void {
        for (&t.fonts, &t.parked) |*slot, *parked| if (slot.*) |*f| {
            if (f.used) {
                f.used = false;
                if (f.glyphs == .old) t.renewFace(f);
                if (f.glyphs == .new) f.glyphs = .old;
                continue;
            }
            parked.* = .{ .map_idx = f.map_idx, .index = f.index, .max_sizes = f.max_sizes };
            c.hb_font_destroy(f.hb);
            _ = c.FT_Done_Face(f.face);
            slot.* = null;
        };
        t.dropOldRuns() catch t.forgetRuns();
    }

    /// Open the face again without its glyph data and its sizes.
    fn renewFace(t: *Text, f: *Font) void {
        const map = t.maps[f.map_idx].bytes;
        var face: c.FT_Face = null;
        const size: c_long = @intCast(map.len);
        if (c.FT_New_Memory_Face(t.library, map.ptr, size, f.index, &face) != 0) return;
        _ = c.FT_Done_Face(f.face);
        f.face = face;
        f.glyphs = .none;
        f.size_n = 0;
        f.evict = 0;
        f.active_px = 0;
    }

    fn dropOldRuns(t: *Text) !void {
        var placed: std.ArrayList(Placed) = .empty;
        errdefer placed.deinit(t.gpa);
        var runs: std.AutoHashMapUnmanaged(u64, Run) = .empty;
        errdefer runs.deinit(t.gpa);
        var glyphs: usize = 0;
        var count: u32 = 0;
        var sizes = t.runs.valueIterator();
        while (sizes.next()) |r| if (r.size.seen) {
            glyphs += r.size.len;
            count += 1;
        };
        try placed.ensureTotalCapacityPrecise(t.gpa, glyphs);
        try runs.ensureTotalCapacity(t.gpa, count);
        var it = t.runs.iterator();
        while (it.next()) |e| {
            const r = e.value_ptr;
            if (!r.size.seen) continue;
            const start: u32 = @intCast(placed.items.len);
            for (t.placed.items[r.start..][0..r.size.len]) |p| placed.appendAssumeCapacity(p);
            runs.putAssumeCapacity(e.key_ptr.*, .{
                .start = start,
                .size = .{ .len = r.size.len, .seen = false },
                .pen = r.pen,
            });
        }
        t.placed.deinit(t.gpa);
        t.runs.deinit(t.gpa);
        t.placed = placed;
        t.runs = runs;
    }

    /// The font of a slot. A parked font opens again.
    fn open(t: *Text, slot: usize) ?*Font {
        if (t.parked[slot]) |p| {
            t.parked[slot] = null;
            t.fonts[slot] = t.openFace(p.map_idx, p.index);
            if (t.fonts[slot]) |*f| f.max_sizes = p.max_sizes;
        }
        const f = &(t.fonts[slot] orelse return null);
        f.used = true;
        return f;
    }

    fn has(t: *const Text, slot: usize) bool {
        return t.fonts[slot] != null or t.parked[slot] != null;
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
        if (t.parked[slot]) |p| {
            t.dropMap(p.map_idx);
            t.parked[slot] = null;
        }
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
            for (0..patterns.len) |slot| {
                t.releaseFont(slot);
                t.tried[slot] = false;
            }
            t.closeExtras();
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
        var matches: [patterns.len]fallback.Match = undefined;
        var match_n: usize = 0;
        var search: ?fallback.Search = null;
        var pat_buf: [96]u8 = undefined;
        for (wanted) |slot| {
            if (t.tried[slot]) continue;
            t.tried[slot] = true;
            if (search == null) search = .init();
            const p = c.FcNameParse(t.patternFor(slot, &pat_buf).ptr) orelse continue;
            defer c.FcPatternDestroy(p);
            // Without an emoji font, fontconfig gives the default text font.
            const need: ?u21 = if (slot == slot_emoji) 0x1f600 else null;
            if (!search.?.match(p, need, &matches[match_n])) continue;
            matches[match_n].tag = slot;
            match_n += 1;
        }
        if (search) |s| s.deinit();
        for (matches[0..match_n]) |*mt| {
            t.fonts[mt.tag] = t.openPath(mt.file(), mt.index);
            if (mt.tag % 2 == 1) if (t.fonts[mt.tag]) |*f| {
                f.max_sizes = cjk_sizes;
            };
        }
    }

    fn closeExtras(t: *Text) void {
        for (patterns.len..slot_n) |slot| t.releaseFont(slot);
        t.epoch +%= 1;
        t.missing = @splat(0);
        t.extra_reset_at = loop.nowNs();
    }

    /// Search for a font for each code point of `value` that no open font
    /// has. One fontconfig session finds all of them. This runs before the
    /// first glyph of the text is placed, because it can close extra fonts.
    fn openMissing(t: *Text, value: []const u8, primary: u8, cjk: u8) void {
        var cps: [batch_max]u21 = undefined;
        var n: usize = 0;
        var it: fallback.Iterator = .{ .bytes = value };
        while (it.next()) |item| {
            if (item.class != .base and item.class != .mark) continue;
            if (n == cps.len) break;
            if (item.emoji and t.emojiCovers(item.cp)) continue;
            if (t.textSlot(item.cp, primary, cjk) != null) continue;
            if (std.mem.findScalar(u21, &t.missing, item.cp) != null) continue;
            if (std.mem.findScalar(u21, cps[0..n], item.cp) != null) continue;
            cps[n] = item.cp;
            n += 1;
        }
        if (n == 0) return;
        if (t.freeExtra() == null) {
            if (loop.nowNs() -| t.extra_reset_at < extra_reset_ns) return;
            t.closeExtras();
        }
        var buf: [batch_max]fallback.Match = undefined;
        for (fallback.find(cps[0..n], &buf)) |*m| {
            // The emoji font is the last choice of slotOf: no second face.
            if (t.emojiCovers(m.tag) and t.sameFile(slot_emoji, m.file())) continue;
            const slot = t.freeExtra() orelse return;
            t.fonts[slot] = t.openPath(m.file(), m.index);
            if (t.fonts[slot]) |*f| f.max_sizes = cjk_sizes;
        }
        for (cps[0..n]) |cp| if (t.textSlot(cp, primary, cjk) == null) {
            t.missing[t.missing_i] = cp;
            t.missing_i +%= 1;
        };
    }

    fn freeExtra(t: *const Text) ?u8 {
        for (patterns.len..slot_n) |slot| if (!t.has(slot)) return @intCast(slot);
        return null;
    }

    fn sameFile(t: *const Text, slot: u8, path: []const u8) bool {
        const map_idx = if (t.parked[slot]) |p|
            p.map_idx
        else
            (t.fonts[slot] orelse return false).map_idx;
        return t.maps[map_idx].hash == std.hash.Wyhash.hash(0, path);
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
        return t.openFace(midx orelse return null, index);
    }

    /// Open one face of a mapped file. Without a font the file loses its user.
    fn openFace(t: *Text, idx: u8, index: c_int) ?Font {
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
        return .{ .map_idx = idx, .index = index, .face = face, .hb = hb_font };
    }

    fn slotFor(weight: Weight, cjk: bool) u8 {
        return @intFromEnum(weight) * 2 + @intFromBool(cjk);
    }

    fn font(t: *Text, weight: Weight, cjk: bool) ?u8 {
        const want = slotFor(weight, cjk);
        t.openSlots(&.{want});
        if (t.has(want)) return want;
        const plain = slotFor(weight, false);
        t.openSlots(&.{plain});
        if (t.has(plain)) return plain;
        t.openSlots(&.{0});
        return if (t.has(0)) 0 else null;
    }

    fn fontEmoji(t: *Text) ?u8 {
        t.openSlots(&.{slot_emoji});
        return if (t.has(slot_emoji)) slot_emoji else null;
    }

    fn emojiCovers(t: *Text, cp: u21) bool {
        const slot = t.fontEmoji() orelse return false;
        const f = t.open(slot) orelse return false;
        return c.FT_Get_Char_Index(f.face, cp) != 0;
    }

    /// The open text font that has `cp`: primary, CJK, then the extra fonts.
    fn textSlot(t: *Text, cp: u21, primary: u8, cjk: u8) ?u8 {
        if (t.covered(primary, cp)) return primary;
        if (t.covered(cjk, cp)) return cjk;
        for (patterns.len..slot_n) |slot| {
            if (t.has(slot) and t.covered(@intCast(slot), cp)) return @intCast(slot);
        }
        return null;
    }

    /// The font of one code point. Null: no font has it, it draws nothing.
    fn slotOf(t: *Text, cp: u21, emoji: bool, primary: u8, cjk: u8) ?u8 {
        if (emoji and t.emojiCovers(cp)) return slot_emoji;
        if (t.textSlot(cp, primary, cjk)) |slot| return slot;
        return if (t.emojiCovers(cp)) slot_emoji else null;
    }

    fn covered(t: *Text, slot: u8, codepoint: u21) bool {
        if (codepoint < 0x80) return true;
        const f = t.open(slot) orelse return false;
        return c.FT_Get_Char_Index(f.face, codepoint) != 0;
    }

    fn shape(t: *Text, slot: u8, bytes: []const u8, px: u16, pen: *i32) !void {
        const f = t.open(slot) orelse return error.NoFont;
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
            // Glyph 0 is the box of a missing character.
            if (infos[i].codepoint == 0) continue;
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
        if (t.runs.getPtr(key)) |r| {
            r.size.seen = true;
            return .{ .pen = r.pen, .glyphs = t.placed.items[r.start..][0..r.size.len] };
        }
        if (t.placed.items.len > max_placed) t.forgetRuns();
        const primary = t.font(weight, false) orelse return error.NoFont;
        const cjk = t.font(weight, true) orelse primary;
        t.openMissing(value, primary, cjk);
        const first = t.placed.items.len;
        errdefer t.placed.shrinkRetainingCapacity(first);
        const pen = try t.shapeAll(value, primary, cjk, px);
        t.touched = true;
        const glyphs = t.placed.items[first..];
        const size: RunSize = .{ .len = @intCast(glyphs.len) };
        const run: Run = .{ .start = @intCast(first), .size = size, .pen = pen };
        t.runs.put(t.gpa, key, run) catch {};
        return .{ .pen = pen, .glyphs = glyphs };
    }

    fn forgetRuns(t: *Text) void {
        t.placed.clearRetainingCapacity();
        t.runs.clearRetainingCapacity();
    }

    /// Shape value. The glyphs go to the end of t.placed. Returns the advance
    /// in 26.6 pixels. `width`, `draw` and Ui.fit all use this font choice.
    fn shapeAll(t: *Text, value: []const u8, primary: u8, cjk: u8, px: u16) !i32 {
        var pen: i32 = 0;
        var start: usize = 0;
        var current: ?u8 = null;
        // The font of the last character. Null: the character has no glyph.
        var last: ?u8 = primary;
        var joined = false;
        var it: fallback.Iterator = .{ .bytes = value };
        while (it.next()) |item| {
            const slot: ?u8 = switch (item.class) {
                .drop, .space => null,
                .hidden => last,
                .mark => if (last == null)
                    null
                else if (t.covered(last.?, item.cp))
                    last
                else
                    t.slotOf(item.cp, item.emoji, primary, cjk),
                // After a joiner, a symbol is a part of the emoji before it.
                .base => t.slotOf(
                    item.cp,
                    item.emoji or (joined and last == slot_emoji),
                    primary,
                    cjk,
                ),
            };
            joined = item.cp == fallback.zwj;
            if (item.class == .base) last = slot;
            if (slot != current) {
                if (current) |cur| try t.shape(cur, value[start..item.at], px, &pen);
                start = item.at;
                current = slot;
            }
            if (item.class == .space) try t.shape(primary, " ", px, &pen);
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
        const pf = t.open(t.font(r.weight, false) orelse return) orelse return;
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
            const s = g.slot(t, canvas, .{
                .font = p.font,
                .epoch = if (p.font < patterns.len) 0 else t.epoch,
                .glyph = p.glyph,
                .px = px,
            }) orelse continue;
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

const Key = struct { font: u8, epoch: u16, glyph: u32, px: u16 };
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
        const f = t.open(key.font) orelse return null;
        f.glyphs = .new;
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

test "a parked font opens again for a new text and keeps its runs" {
    var t = try Text.init(std.testing.allocator);
    defer t.deinit();
    const cjk = t.font(.regular, true) orelse return error.SkipZigTest;
    if (cjk == 0 or !t.covered(cjk, 0x4e2d)) return error.SkipZigTest;
    const before = t.width("\u{4e2d}1", 13, .regular, 1);
    _ = t.width("old", 13, .regular, 1);
    t.park();
    // A kept run does not need the font. The unused run goes.
    try std.testing.expectEqual(before, t.width("\u{4e2d}1", 13, .regular, 1));
    t.park();
    try std.testing.expect(t.fonts[cjk] == null and t.has(cjk));
    try std.testing.expectEqual(@as(u32, 1), t.runs.count());
    try std.testing.expectEqual(before, t.width("\u{4e2d}1", 13, .regular, 1));
    try std.testing.expect(t.fonts[cjk] == null);
    // A face without its glyph data has the same metrics.
    const main = t.open(0).?;
    try std.testing.expect(main.activate(26));
    const ascender = main.face.*.size.*.metrics.ascender;
    t.renewFace(main);
    try std.testing.expect(main.size_n == 0 and main.activate(26));
    try std.testing.expectEqual(ascender, main.face.*.size.*.metrics.ascender);
    // A number in the main font does not open the Han font.
    _ = t.width("42%", 13, .regular, 1);
    try std.testing.expect(t.fonts[cjk] == null);
    _ = t.width("\u{56fd}", 13, .regular, 1);
    try std.testing.expect(t.fonts[cjk] != null);
    try std.testing.expectEqual(cjk_sizes, t.fonts[cjk].?.max_sizes);
}

/// The fonts of the glyphs of one text, for the tests.
fn testSlots(t: *Text, value: []const u8, out: []u8) ![]u8 {
    const run = try t.layout(value, .regular, 26);
    for (run.glyphs, out[0..run.glyphs.len]) |g, *o| {
        try std.testing.expect(g.glyph != 0);
        o.* = g.font;
    }
    return out[0..run.glyphs.len];
}

test "a symbol that the main fonts do not have gets its own font" {
    var t = try Text.init(std.testing.allocator);
    defer t.deinit();
    var buf: [32]u8 = undefined;
    const plain = t.width("Claude Code", 13, .regular, 1);
    // The titles of a terminal: an eight spoked asterisk, a braille spinner.
    for ([_]u21{ 0x2733, 0x2802, 0x2810, 0x280b }) |cp| {
        var title: [32]u8 = undefined;
        const value = try std.fmt.bufPrint(&title, "{u} Claude Code", .{cp});
        const slots = try testSlots(&t, value, &buf);
        const w = t.width(value, 13, .regular, 1);
        if (t.slotOf(cp, false, 0, 1) == null) {
            // No font of this system has it: only the text stays.
            try std.testing.expectEqual(@as(usize, 12), slots.len);
        } else {
            try std.testing.expectEqual(@as(usize, 13), slots.len);
            try std.testing.expect(w > plain + 4);
        }
    }
}

test "a missing character draws nothing and costs one search" {
    var t = try Text.init(std.testing.allocator);
    defer t.deinit();
    var buf: [8]u8 = undefined;
    const ab = t.width("ab", 13, .regular, 1);
    // A noncharacter: no font has it.
    try std.testing.expectEqual(ab, t.width("a\u{10fffe}b", 13, .regular, 1));
    try std.testing.expectEqual(@as(usize, 2), (try testSlots(&t, "a\u{10fffe}b", &buf)).len);
    try std.testing.expectEqual(@as(u8, 1), t.missing_i);
    _ = t.width("b\u{10fffe}a", 13, .regular, 1);
    try std.testing.expectEqual(@as(u8, 1), t.missing_i);
}

test "control and zero-width characters have no width" {
    var t = try Text.init(std.testing.allocator);
    defer t.deinit();
    const ab = t.width("ab", 13, .regular, 1);
    for ([_][]const u8{
        "a\x07b", "\x1bab", "a\u{200b}b", "\u{feff}ab", "a\u{2060}b", "ab\u{200d}", "ab\xe4\xb8",
    }) |v| try std.testing.expectEqual(ab, t.width(v, 13, .regular, 1));
    const spaced = t.width("a b", 13, .regular, 1);
    try std.testing.expectEqual(spaced, t.width("a\nb", 13, .regular, 1));
    try std.testing.expectEqual(spaced, t.width("a\tb", 13, .regular, 1));
}

test "Han text and emoji keep their fonts" {
    var t = try Text.init(std.testing.allocator);
    defer t.deinit();
    var buf: [16]u8 = undefined;
    const cjk = t.font(.regular, true) orelse return error.SkipZigTest;
    if (cjk == 0 or !t.covered(cjk, 0x4e2d)) return error.SkipZigTest;
    // A letter, a Han character, a letter.
    try std.testing.expectEqualSlices(u8, &.{ 0, cjk, 0 }, try testSlots(&t, "a\u{4e2d}b", &buf));
    // Han text alone opens no other font.
    try std.testing.expectEqual(null, t.fonts[patterns.len]);
    if (!t.emojiCovers(0x1f600)) return error.SkipZigTest;
    const want = [_]u8{ 0, slot_emoji };
    try std.testing.expectEqualSlices(u8, &want, try testSlots(&t, "a\u{1f600}", &buf));
}

test "the extra fonts are bounded and close together" {
    var t = try Text.init(std.testing.allocator);
    defer t.deinit();
    _ = t.width("\u{2733}", 13, .regular, 1);
    const epoch = t.epoch;
    t.closeExtras();
    try std.testing.expectEqual(epoch +% 1, t.epoch);
    try std.testing.expectEqual(@as(?u8, patterns.len), t.freeExtra());
    try std.testing.expectEqual(@as(u32, 0), t.runs.count());
}
