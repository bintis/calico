// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The popup of the bar items (design 2.5): one popup at a time. It is a
//! layer surface (namespace "calico-popup") under the bar item, with L2 glass
//! and a drop shadow. A Hyprland focus grab (bar and popup whitelisted)
//! closes it on a click elsewhere; Esc closes it too. A click on another
//! bar item moves the popup and changes the page. After the close
//! animation the surface stays 600 ms (fast reopen), then it is destroyed
//! and heap memory is trimmed.
const std = @import("std");
const c = @import("c");
const zui = @import("zui");
const theme = @import("../theme.zig");
const images = @import("../core/images.zig");
const loop = @import("../core/loop.zig");
const memory = @import("../core/memory.zig");
const proc = @import("../core/proc.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const pages = @import("pages.zig");
const ws_page = @import("ws_page.zig");
const center_view = @import("../center/view.zig");
const shell_mod = @import("../shell.zig");
const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const bar_mod = @import("bar.zig");
const bar_dock = @import("bar_dock.zig");
const Bar = bar_mod.Bar;
const BarId = @import("bar.zig").Id;

const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const Page = enum {
    none,
    center,
    resources,
    volume,
    network,
    notifications,
    power,
    media,
    tiling,
    ime,
    /// The rename page of a workspace (ws_page.zig).
    workspace,

    pub fn barItem(p: Page) ?u32 {
        return switch (p) {
            .center => @intFromEnum(BarId.clock),
            .resources => @intFromEnum(BarId.resources),
            .volume => @intFromEnum(BarId.volume),
            .network => @intFromEnum(BarId.network),
            .notifications => @intFromEnum(BarId.notifications),
            .power => @intFromEnum(BarId.power),
            .media => @intFromEnum(BarId.media),
            .tiling => @intFromEnum(BarId.tiling),
            .ime => @intFromEnum(BarId.ime),
            .none, .workspace => null,
        };
    }
};

pub const tag_root = ui_mod.tag("popup.root", 0);
pub const tag_content = ui_mod.tag("popup.content", 0);

pub const Popup = struct {
    shell: *Shell,
    surface: ?*Surface = null,
    page: Page = .none,
    closing: bool = false,
    output: ?*Output = null,
    bar: ?*Bar = null,
    anchor_x: f32 = 0,
    anchor_y: f32 = 0,
    /// The next open() uses this rectangle of the bar, not the rectangle of a bar item.
    anchor_override: ?Rect = null,
    /// The page that closed last, and the time (justClosed).
    closed_page: Page = .none,
    closed_ns: u64 = 0,
    timer: timer_mod.Timer = .{},
    hold_timer: timer_mod.Timer = .{},
    net_timer: timer_mod.Timer = .{},
    grab: surface_mod.FocusGrab = .{},
    size: [2]f32 = .{ 0, 0 },
    state: pages.State = .{},
    /// Decoded circular user avatar cached only while the power popup is open.
    avatar: ?images.Image = null,
    avatar_gen: u32 = 0,
    avatar_hash: u64 = 0,
    /// The center page (calico-center): its data lives while the shell runs.
    center: center_view.Center = .{},

    pub fn init(p: *Popup, shell: *Shell) !void {
        p.* = .{ .shell = shell };
        try p.timer.init(&shell.loop, p, onTimer);
        try p.hold_timer.init(&shell.loop, p, onHoldTimer);
        try p.net_timer.init(&shell.loop, p, onNetTimer);
        p.center.init(shell);
    }

    pub fn deinit(p: *Popup) void {
        p.clearAvatar();
        p.grab.release();
        if (p.surface) |s| s.destroy();
        p.surface = null;
        p.timer.deinit(&p.shell.loop);
        p.hold_timer.deinit(&p.shell.loop);
        p.net_timer.deinit(&p.shell.loop);
        p.center.deinit();
    }

    pub fn openPage(p: *const Popup) Page {
        return if (p.closing or p.surface == null) .none else p.page;
    }

    /// The page closed a moment ago on the output `o`: the press that is under
    /// way was outside the popup and closed it.
    pub fn justClosed(p: *const Popup, page: Page, o: *const Output) bool {
        if (p.closed_page != page or p.output != o or p.openPage() != .none) return false;
        return loop.nowNs() -| p.closed_ns < 100 * std.time.ns_per_ms;
    }

    pub fn centerAxis(p: *Popup, sf: ?*Surface, dy: f32) bool {
        if (p.closing or p.page != .center or p.surface == null or p.surface != sf) return false;
        return p.center.axis(dy);
    }

    pub fn toggle(p: *Popup, page: Page, bar: *Bar) void {
        if (p.openPage() == page and p.bar == bar) {
            p.close();
            return;
        }
        p.open(page, bar);
    }

    pub fn open(p: *Popup, page: Page, bar: *Bar) void {
        p.shell.ws_hover.close();
        p.shell.preview.destroyNow();
        const was_open = p.openPage() != .none;
        const same_output = p.output == bar.output;
        p.hold_timer.cancel();
        p.net_timer.cancel();
        if (p.page == .center and page != .center) p.center.trimIdle();
        if (p.page == .power and page != .power) p.clearAvatar();
        if (p.page == .workspace and page != .workspace) ws_page.stop(p);
        p.page = page;
        p.bar = bar;
        p.output = bar.output;
        p.state.reset(page);
        p.closing = false;
        pages.opened(p);
        const item = p.anchor_override orelse bar.anchor(@enumFromInt(page.barItem() orelse 0));
        p.anchor_override = null;
        p.anchor_x = item.x + item.w / 2;
        p.anchor_y = item.y + item.h / 2;
        p.timer.cancel();
        const cfg = p.config();
        const can_reuse = was_open and same_output and p.surface != null and
            p.surface.?.width == cfg.width and p.surface.?.height == cfg.height;
        if (can_reuse) {
            const s = p.surface.?;
            s.setMargin(cfg.margin, false);
            s.setInput(&.{p.glassRect()});
            ui_mod.motion.fadeIn(s, tag_content, 0.42);
            s.invalidate();
        } else {
            if (p.page != .center) p.center.trimIdle();
            if (p.surface) |s| s.destroy();
            p.grab.release();
            const v: surface_mod.View = .{ .context = p, .build = build, .event = event };
            p.surface = Surface.create(p.shell, bar.output, cfg, v) catch null;
            if (p.surface) |s| {
                s.setInput(&.{p.glassRect()});
                p.animateOpen(s);
            }
        }
        const prim = if (p.surface) |sv| sv.surface else null;
        p.grab.engage(p.shell, prim, true, p, cleared);
        p.syncSysmon();
        p.shell.invalidateBars();
    }

    fn animateOpen(p: *Popup, s: *Surface) void {
        const dy = bar_mod.slideToBar(bar_dock.edge(p.shell), 12);
        ui_mod.motion.slideIn(s, tag_root, dy[0], dy[1]);
        s.animateAfterBuild(tag_root, .{
            .property = .scale,
            .from = .{ 0.98, 0.98 },
            .to = .{ 1, 1 },
            .duration_ms = ui_mod.motion.duration_ms,
            .curve = theme.snappy,
        });
    }

    /// Size changed (data arrived, or a list opened or closed).
    /// A popup that gets larger reconfigures the surface. A popup that gets
    /// smaller keeps the surface and draws a smaller glass in it (glassRect).
    /// A smaller surface needs a configure round trip: for some frames the
    /// compositor has the new size and the old, larger buffer, and the popup
    /// flashes. The spare area is transparent and takes no input. The surface
    /// is destroyed when the popup closes.
    pub fn relayout(p: *Popup) void {
        const s = p.surface orelse return;
        if (p.closing) return;
        const next = pages.size(p);
        if (next[0] == p.size[0] and next[1] == p.size[1]) {
            s.invalidate();
            return;
        }
        var cfg = p.config();
        cfg.width = @max(cfg.width, s.config.width);
        cfg.height = @max(cfg.height, s.config.height);
        if (cfg.width == s.config.width and cfg.height == s.config.height) {
            // The margin applies together with the next frame.
            s.setMargin(cfg.margin, false);
        } else s.reconfigure(cfg);
        s.setInput(&.{p.glassRect()});
        s.invalidate();
    }

    fn config(p: *Popup) surface_mod.Config {
        const sz = pages.size(p);
        p.size = sz;
        const m = theme.shadow_margin;
        const out_w: f32 = if (p.bar) |b| @floatFromInt(b.surface.width) else 1920;
        const left = std.math.clamp(p.anchor_x - sz[0] / 2, 8, @max(8, out_w - sz[0] - 8));
        const bottom = bar_dock.edge(p.shell) == .bottom;
        const edge_m: i32 = @intFromFloat(@as(f32, @floatFromInt(theme.bar_height)) + theme.popup_gap - m);
        const place: ?bar_mod.Placement = if (p.bar) |b| bar_mod.placeNear(
            b,
            .{ p.anchor_x, p.anchor_y },
            sz,
            m,
        ) else null;
        const native = surface_mod.hasNativeFocusGrab(p.shell);
        return .{
            .namespace = theme.popup_namespace,
            .layer = if (native) .top else .overlay,
            .anchor = if (place) |pl|
                pl.anchor
            else
                (if (bottom) surface_mod.anchor_bottom else surface_mod.anchor_top) |
                    surface_mod.anchor_left,
            .width = @intFromFloat(sz[0] + 2 * m),
            .height = @intFromFloat(sz[1] + 2 * m),
            .exclusive = -1,
            .margin = if (place) |pl| pl.margin else .{
                if (bottom) 0 else edge_m,
                0,
                if (bottom) edge_m else 0,
                @intFromFloat(left - m),
            },
            .keyboard = if (native) .on_demand else .exclusive,
        };
    }

    pub fn close(p: *Popup) void {
        const s = p.surface orelse return;
        if (p.closing) return;
        if (p.page == .workspace) ws_page.stop(p);
        p.closed_page = p.page;
        p.closed_ns = loop.nowNs();
        p.closing = true;
        p.hold_timer.cancel();
        p.net_timer.cancel();
        p.state.hold_action = .none;
        p.state.drag_id = 0;
        p.center.hide();
        p.grab.release();
        if (!ui_mod.animOn()) {
            p.timer.cancel();
            p.clearAvatar();
            p.center.trimIdle();
            s.destroy();
            p.surface = null;
            p.closing = false;
            p.page = .none;
            p.syncSysmon();
            memory.trimHeap();
            p.shell.invalidateBars();
            return;
        }
        const dy = bar_mod.slideToBar(bar_dock.edge(p.shell), 8);
        ui_mod.motion.slideOut(s, tag_root, dy[0], dy[1]);
        s.setInput(&.{});
        if (s.config.keyboard != .none) {
            var cfg = s.config;
            cfg.keyboard = .none;
            s.reconfigure(cfg);
        }
        p.timer.after(ui_mod.motion.close_delay_ms);
        p.syncSysmon();
        p.shell.invalidateBars();
    }

    pub fn loadAvatar(p: *Popup) void {
        const raw = std.mem.trim(u8, p.shell.config.current.profile.avatar_path.slice(), " \t");
        const home = proc.env("HOME", "");
        const h = std.hash.Wyhash.hash(0, if (raw.len > 0) raw else home);
        if (p.avatar != null and p.avatar_hash == h) return;
        p.clearAvatar();
        p.avatar = images.loadUserAvatar(p.shell.gpa, raw, "", home, 128);
        if (p.avatar != null) {
            p.avatar_gen +%= 1;
            p.avatar_hash = h;
        }
        memory.trimHeap();
    }

    pub fn clearAvatar(p: *Popup) void {
        if (p.avatar) |img| {
            img.deinit(p.shell.gpa);
            p.avatar = null;
            p.avatar_hash = 0;
        }
    }

    fn syncSysmon(p: *Popup) void {
        p.shell.sysmon.syncActive();
    }

    /// A bar or output went away.
    pub fn forgetOutput(p: *Popup, o: *Output) void {
        if (p.output != o) return;
        p.timer.cancel();
        p.hold_timer.cancel();
        p.net_timer.cancel();
        p.clearAvatar();
        p.center.trimIdle();
        p.grab.release();
        if (p.surface) |s| s.destroy();
        p.surface = null;
        p.output = null;
        p.bar = null;
        p.closing = false;
        p.page = .none;
        p.syncSysmon();
    }

    /// The glass in the surface. The surface can be larger than the popup
    /// (relayout). The surface is anchored at the bar edge, thus the glass
    /// stays at the bar side of the surface and the spare area is on the far side.
    pub fn glassRect(p: *const Popup) Rect {
        const m = theme.shadow_margin;
        var r: Rect = .{ .x = m, .y = m, .w = p.size[0], .h = p.size[1] };
        const s = p.surface orelse return r;
        const spare_w = @as(f32, @floatFromInt(s.config.width)) - (r.w + 2 * m);
        const spare_h = @as(f32, @floatFromInt(s.config.height)) - (r.h + 2 * m);
        switch (bar_dock.edge(p.shell)) {
            .bottom => r.y += @max(0, @floor(spare_h)),
            .right => r.x += @max(0, @floor(spare_w)),
            .top, .left => {},
        }
        return r;
    }
};

fn popupOf(context: *anyopaque) *Popup {
    return @ptrCast(@alignCast(context));
}

fn onTimer(context: *anyopaque) void {
    const p = popupOf(context);
    if (!p.closing) return;
    p.hold_timer.cancel();
    p.net_timer.cancel();
    p.clearAvatar();
    p.center.trimIdle();
    if (p.surface) |s| s.destroy();
    p.surface = null;
    p.closing = false;
    p.page = .none;
    p.syncSysmon();
    memory.trimHeap();
}

fn onHoldTimer(context: *anyopaque) void {
    const p = popupOf(context);
    pages.onHoldTick(p);
}

fn onNetTimer(context: *anyopaque) void {
    const p = popupOf(context);
    if (p.openPage() != .network) return;
    p.shell.net.sampleRates(loop.nowNs());
    if (p.surface) |s| {
        if (s.case == .none) s.case = .tick;
        s.invalidate();
    }
    p.net_timer.after(1000);
}

fn build(context: *anyopaque, ui: *Ui) void {
    const p = popupOf(context);
    const r = p.glassRect();
    ui.scrolling = loop.nowNs() < p.state.scroll_until_ns;
    ui.push(tag_root, .{});
    ui.glass(r, .l2, theme.r_l);
    ui.push(tag_content, .{ .clip = .{ .rect = r, .radius = theme.r_l } });
    pages.build(p, ui, r);
    ui.pop();
    ui.pop();
}

fn event(context: *anyopaque, s: *Surface, ev: surface_mod.Event) void {
    const p = popupOf(context);
    if (p.closing) return;
    if (p.page == .center and ev != .closed) return p.center.event(s, ev);
    switch (ev) {
        .key => |k| if (k.sym == 0xff1b) {
            p.close();
        } else if (p.page == .workspace) {
            ws_page.key(p, k.sym, k.text, k.ctrl);
            s.invalidate();
        },
        .press => |pr| {
            pages.press(p, pr.id, pr.button == .right, pr.at);
            s.invalidate();
        },
        .motion => |at| if (s.pressed != 0) pages.drag(p, s.pressed, at),
        .release => |rel| {
            pages.release(p, rel.id, rel.button == .right);
            s.invalidate();
        },
        .leave => if (s.pressed == 0) {
            pages.cancel(p);
            s.invalidate();
        },
        .scroll => |sc| {
            pages.scroll(p, sc.id, sc.dy);
            s.invalidate();
        },
        .closed => p.forgetOutput(p.output orelse return),
        else => {},
    }
}

fn cleared(ctx: *anyopaque) void {
    popupOf(ctx).close();
}
