// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Floating islands of the bar. An island of the layout with zone `F`
//! ([bar] layout = "F@x,y,h:clock,volume") is not in the bar. It has its own small
//! layer surface at (x, y) of the output.
//! - The bar measures the islands in its build (`measure`). The applets and their
//!   state are those of the bar (bar_pill.drawFloat). There is no second applet code.
//! - A timer applies a new size or position after the build (`sync`).
//! - A click goes to the event code of the bar. A popup opens at the edge of the
//!   bar, at the x position of the island.
//! - The Desktop Studio moves and sizes the islands (surfaces/edit_objects.zig).
const std = @import("std");
const config = @import("../core/config.zig");
const timer_mod = @import("../core/timer.zig");
const surface_mod = @import("../core/surface.zig");
const ui_mod = @import("../ui/ui.zig");
const bar_mod = @import("bar.zig");
const bar_pill = @import("bar_pill.zig");
const shell_mod = @import("../shell.zig");

const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;
const Bar = bar_mod.Bar;

pub const namespace = "calico-island";
/// Largest number of island surfaces (all outputs).
pub const max = 8;
/// Width of an island with no applet.
pub const empty_w: f32 = 72;

const Geo = struct { x: i32 = 0, y: i32 = 0, w: u32 = 0, h: u32 = 0 };

const Item = struct {
    store: *Store = undefined,
    output: ?*Output = null,
    surface: ?*Surface = null,
    island: u8 = 0,
    /// The last build of the bar found this island in the layout.
    seen: bool = false,
    geo: Geo = .{},
    seg: ?bar_pill.Segment = null,
    /// The rects of the applets of this island, local to its surface.
    anchors: @FieldType(Bar, "anchors") = @splat(.{}),
    slot_rects: @FieldType(Bar, "slot_rects") = @splat(.{}),

    fn release(it: *Item) void {
        if (it.surface) |s| s.destroy();
        it.* = .{ .store = it.store };
    }

    fn surfaceConfig(it: *const Item) surface_mod.Config {
        return .{
            .namespace = namespace,
            .layer = .top,
            .anchor = surface_mod.anchor_top | surface_mod.anchor_left,
            .width = it.geo.w,
            .height = it.geo.h,
            // -1: (x, y) are positions on the output, not in the work area.
            .exclusive = -1,
            .margin = .{ it.geo.y, 0, 0, it.geo.x },
        };
    }
};

pub const Store = struct {
    shell: *Shell = undefined,
    items: [max]Item = @splat(.{}),
    timer: timer_mod.Timer = .{},
    clock: config.FixedText(64) = .{},

    pub fn init(st: *Store, shell: *Shell) void {
        st.* = .{ .shell = shell };
        for (&st.items) |*it| it.store = st;
        st.timer.init(&shell.loop, st, onTimer) catch {};
    }

    pub fn deinit(st: *Store) void {
        for (&st.items) |*it| it.release();
        st.timer.deinit(&st.shell.loop);
    }

    /// Removes the islands of an output: the output or its bar goes away.
    pub fn forget(st: *Store, o: *Output) void {
        for (&st.items) |*it| {
            if (it.output == o) it.release();
        }
    }

    fn find(st: *Store, o: *Output, island: u8) ?*Item {
        for (&st.items) |*it| {
            if (it.output == o and it.island == island) return it;
        }
        return null;
    }

    fn alloc(st: *Store, o: *Output, island: u8) ?*Item {
        for (&st.items) |*it| {
            if (it.output != null) continue;
            it.* = .{ .store = st, .output = o, .island = island };
            return it;
        }
        return null;
    }

    /// The rectangle of a floating island on its output. Null: the island has no
    /// surface (the bar is off, or there are more than `max` islands).
    pub fn rectOf(st: *Store, o: *Output, island: u8) ?Rect {
        const it = st.find(o, island) orelse return null;
        return .{
            .x = @floatFromInt(it.geo.x),
            .y = @floatFromInt(it.geo.y),
            .w = @floatFromInt(it.geo.w),
            .h = @floatFromInt(it.geo.h),
        };
    }

    /// Moves the surface of an island now. The Desktop Studio calls this when it
    /// draws the frame of the island: the surface and the frame move in the same
    /// frame. The next build of the bar measures the same place.
    pub fn moveTo(st: *Store, o: *Output, island: u8, x: i32, y: i32) void {
        const it = st.find(o, island) orelse return;
        if (it.geo.x == x and it.geo.y == y) return;
        it.geo.x = x;
        it.geo.y = y;
        if (it.surface) |s| s.setMargin(it.surfaceConfig().margin, true);
    }

    /// The bar calls this in each build, with its own Ui: the text widths are
    /// those of the bar. A change of the geometry starts `sync` after the build.
    pub fn measure(st: *Store, ui: *Ui, b: *Bar, clock_text: []const u8) void {
        const bar_cfg = &st.shell.config.current.bar;
        var segs: [16]bar_pill.Segment = undefined;
        var n: usize = 0;
        if (bar_cfg.island_count > 0) n = bar_pill.floatSegments(ui, b, clock_text, &segs);
        st.clock.set(clock_text);
        var dirty = false;
        for (&st.items) |*it| {
            if (it.output == b.output) it.seen = false;
        }
        const count = bar_cfg.island_count;
        for (bar_cfg.islands_def[0..count], 0..) |*isl, ii| {
            if (!isl.floating()) continue;
            const idx: u8 = @intCast(ii);
            const it = st.find(b.output, idx) orelse st.alloc(b.output, idx) orelse continue;
            it.seen = true;
            it.seg = null;
            for (segs[0..n]) |s| {
                if (s.island == idx) it.seg = s;
            }
            const w = if (it.seg) |s| s.island_w else empty_w;
            const geo: Geo = .{
                .x = isl.x,
                .y = isl.y,
                .w = @intFromFloat(@ceil(w)),
                .h = @intFromFloat(@ceil(bar_pill.floatHeight(isl))),
            };
            if (!std.meta.eql(it.geo, geo)) {
                it.geo = geo;
                dirty = true;
            }
            if (it.surface) |s| s.invalidate() else dirty = true;
        }
        for (&st.items) |*it| {
            if (it.output == b.output and !it.seen) dirty = true;
        }
        if (dirty) st.timer.after(1);
    }

    /// Makes the surfaces equal to the measured islands.
    pub fn sync(st: *Store) void {
        for (&st.items) |*it| {
            const o = it.output orelse continue;
            if (!o.used or o.bar == null or !it.seen) {
                it.release();
                continue;
            }
            const cfg = it.surfaceConfig();
            if (it.surface) |s| {
                if (cfg.width != s.config.width or cfg.height != s.config.height) {
                    s.reconfigure(cfg);
                } else s.setMargin(cfg.margin, true);
                s.invalidate();
            } else {
                const view: surface_mod.View = .{ .context = it, .build = build, .event = event };
                it.surface = Surface.create(st.shell, o, cfg, view) catch null;
            }
        }
    }
};

fn onTimer(ctx: *anyopaque) void {
    const st: *Store = @ptrCast(@alignCast(ctx));
    st.sync();
}

fn itemOf(ctx: *anyopaque) *Item {
    return @ptrCast(@alignCast(ctx));
}

fn build(ctx: *anyopaque, ui: *Ui) void {
    const it = itemOf(ctx);
    const o = it.output orelse return;
    const b = o.bar orelse return;
    // The applets write their rects into the Bar. Keep the rects of the bar, and
    // keep the rects of this island for `event`.
    const bar_anchors = b.anchors;
    const bar_slots = b.slot_rects;
    b.anchors = @splat(.{});
    b.slot_rects = @splat(.{});
    bar_pill.drawFloat(ui, b, it.seg, it.store.clock.slice());
    it.anchors = b.anchors;
    it.slot_rects = b.slot_rects;
    b.anchors = bar_anchors;
    b.slot_rects = bar_slots;
}

fn event(ctx: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const it = itemOf(ctx);
    const o = it.output orelse return;
    var fwd = ev;
    const dx: f32 = @floatFromInt(it.geo.x);
    switch (fwd) {
        .closed => return it.release(),
        .release => |*r| r.at[0] += dx,
        .scroll => |*sc| sc.at[0] += dx,
        else => return,
    }
    const b = o.bar orelse return;
    // The bar code reads the rect of the pressed applet from the Bar. The bar
    // surface is as wide as the output: only x changes.
    for (it.anchors, 0..) |r, i| {
        if (r.w > 0) b.anchors[i] = .{ .x = r.x + dx, .y = r.y, .w = r.w, .h = r.h };
    }
    for (it.slot_rects, 0..) |r, i| {
        if (r.w > 0) b.slot_rects[i] = .{ .x = r.x + dx, .y = r.y, .w = r.w, .h = r.h };
    }
    bar_mod.event(b, s, fwd);
}
