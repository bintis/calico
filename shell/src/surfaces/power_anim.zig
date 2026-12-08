// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Graceful full-screen power transition overlay ("calico-power"):
//! - Supports poweroff, reboot, logout, sleep with Esc cancellation.
//! - Animates 420 ms glass medallion + progress arc when animations are on,
//!   or executes in 1 frame immediately when animations are off.
//! - Respects `--dry-run` and `CALICO_POWER_DRY_RUN=1` for safe black-box testing.
const std = @import("std");
const i18n = @import("../core/i18n.zig");
const c = @import("c");
const zui = @import("zui");
const theme = @import("../theme.zig");
const loop = @import("../core/loop.zig");
const memory = @import("../core/memory.zig");
const proc = @import("../core/proc.zig");
const surface_mod = @import("../core/surface.zig");
const timer_mod = @import("../core/timer.zig");
const ui_mod = @import("../ui/ui.zig");
const shell_mod = @import("../shell.zig");

const Shell = shell_mod.Shell;
const Output = shell_mod.Output;
const Surface = surface_mod.Surface;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

pub const namespace = "calico-power";
const dry_duration_ms: u64 = 360;
const live_duration_ms: u64 = 920;
const login1 = "org.freedesktop.login1";

pub const Action = enum(u8) { none, poweroff, reboot, logout, sleep };

pub const PowerAnim = struct {
    shell: *Shell = undefined,
    surface: ?*Surface = null,
    output: ?*Output = null,
    action: Action = .none,
    final_action: Action = .none,
    dry_run: bool = false,
    first_drawn: bool = false,
    holding_final: bool = false,
    start_ns: u64 = 0,
    completed_count: u32 = 0,
    last_completed: Action = .none,
    timer: timer_mod.Timer = .{},

    fn durationMs(pa: *const PowerAnim) u64 {
        return if (pa.dry_run) dry_duration_ms else live_duration_ms;
    }

    pub fn init(pa: *PowerAnim, sh: *Shell) !void {
        pa.* = .{ .shell = sh };
        try pa.timer.init(&sh.loop, pa, onTimer);
    }

    pub fn deinit(pa: *PowerAnim) void {
        pa.cancel();
        pa.timer.deinit(&pa.shell.loop);
    }

    pub fn active(pa: *const PowerAnim) bool {
        return pa.action != .none;
    }

    pub fn forgetOutput(pa: *PowerAnim, o: *Output) void {
        if (pa.output == o) pa.cancel();
    }

    pub fn start(pa: *PowerAnim, act: Action, dry_flag: bool) void {
        if (act == .none) return;
        pa.cancel();
        const env_dry = proc.env("CALICO_POWER_DRY_RUN", "");
        pa.dry_run = dry_flag or
            std.mem.eql(u8, env_dry, "1") or
            std.mem.eql(u8, env_dry, "true");
        pa.action = act;
        pa.final_action = act;
        const o = pa.shell.focusedOutput();
        if (!ui_mod.animOn() or o == null) {
            pa.complete();
            return;
        }
        pa.output = o;
        pa.start_ns = 0;
        pa.first_drawn = false;
        pa.holding_final = false;
        pa.surface = Surface.create(pa.shell, o.?, .{
            .namespace = namespace,
            .layer = .overlay,
            .anchor = surface_mod.anchor_all,
            .exclusive = -1,
            .keyboard = .exclusive,
        }, .{ .context = pa, .build = build, .event = event }) catch {
            pa.complete();
            return;
        };
        // Safety fallback if the compositor never presents a frame (e.g. DPMS/headless).
        pa.timer.after(pa.durationMs() + 220);
        if (pa.surface) |s| s.invalidate();
    }

    pub fn cancel(pa: *PowerAnim) void {
        pa.timer.cancel();
        if (pa.surface) |s| s.destroy();
        pa.surface = null;
        pa.output = null;
        pa.action = .none;
        pa.final_action = .none;
        pa.first_drawn = false;
        pa.holding_final = false;
        pa.start_ns = 0;
        memory.trimHeap();
    }

    fn complete(pa: *PowerAnim) void {
        const act = pa.action;
        const dry = pa.dry_run;
        if (act == .none) return;
        const sh = pa.shell;
        if (dry or act == .sleep) {
            pa.cancel();
        } else {
            pa.timer.cancel();
            pa.action = .none;
            pa.holding_final = true;
            if (pa.surface) |s| s.invalidate();
            _ = c.wl_display_flush(sh.display);
        }
        pa.completed_count += 1;
        pa.last_completed = act;
        if (dry) return;
        switch (act) {
            .none => {},
            .logout => sh.comp.call(.exit, .{}),
            .sleep => {
                sh.lockNow();
                runLogin1("Suspend");
            },
            .reboot => runLogin1("Reboot"),
            .poweroff => runLogin1("PowerOff"),
        }
    }

    pub fn command(pa: *PowerAnim, rest: []const u8, w: *std.Io.Writer) void {
        const eql = std.mem.eql;
        var it = std.mem.tokenizeScalar(u8, rest, ' ');
        const sub = it.next() orelse "state";
        if (eql(u8, sub, "state")) {
            w.print("power state={s} action={s} dry_run={} completed={d} last={s}\n", .{
                if (pa.active()) "animating" else "idle",
                @tagName(pa.action),
                pa.dry_run,
                pa.completed_count,
                @tagName(pa.last_completed),
            }) catch {};
            return;
        }
        if (eql(u8, sub, "cancel")) {
            pa.cancel();
            w.writeAll("ok\n") catch {};
            return;
        }
        if (std.meta.stringToEnum(Action, sub)) |act| if (act != .none) {
            var dry = false;
            while (it.next()) |arg| if (eql(u8, arg, "--dry-run")) {
                dry = true;
            };
            pa.start(act, dry);
            w.writeAll("ok\n") catch {};
            return;
        };
        w.print("error: unknown power command: {s}\n", .{rest}) catch {};
    }
};

fn runLogin1(method: []const u8) void {
    var mb: [64]u8 = undefined;
    const m = std.fmt.bufPrint(&mb, "{s}.Manager.{s}", .{ login1, method }) catch return;
    _ = proc.launch(&.{
        "dbus-send", "--system", "--print-reply", "--dest=" ++ login1,
        "/org/freedesktop/login1", m, "boolean:true",
    });
}

fn paOf(ctx: *anyopaque) *PowerAnim {
    return @ptrCast(@alignCast(ctx));
}

fn onTimer(ctx: *anyopaque) void {
    const pa = paOf(ctx);
    if (pa.active()) pa.complete();
}

fn build(ctx: *anyopaque, ui: *Ui) void {
    const pa = paOf(ctx);
    const full = ui.bounds();
    const dur_ms = pa.durationMs();
    if (!pa.holding_final and !pa.first_drawn) {
        pa.first_drawn = true;
        pa.start_ns = loop.nowNs();
        pa.timer.after(dur_ms);
    }
    const el_ms: f32 = if (pa.holding_final)
        @floatFromInt(dur_ms)
    else
        @as(f32, @floatFromInt(loop.nowNs() -| pa.start_ns)) / std.time.ns_per_ms;
    const t = std.math.clamp(el_ms / @as(f32, @floatFromInt(dur_ms)), 0, 1);
    const inv = 1.0 - t;
    const ease = 1.0 - inv * inv * inv;
    const scrim_a: f32 = if (pa.holding_final) 0.98 else 0.92 * ease;
    ui.box(0, full, 0, theme.rgb(0x05070C, scrim_a));

    const side: f32 = 236;
    const card = ui_mod.centered(full, side, 174);
    const sc = 0.92 + 0.08 * ease;
    const cx = card.x + card.w / 2;
    const cy = card.y + card.h / 2;
    ui.push(0, .{ .transform = .{ sc, 0, 0, sc, cx * (1 - sc), cy * (1 - sc) } });
    defer ui.pop();
    ui.glass(card, .l3, theme.r_xxl);
    const shown_act = if (pa.action != .none) pa.action else pa.final_action;
    const meta: struct { ui_mod.Icon, []const u8 } = switch (shown_act) {
        .poweroff => .{ .power, i18n.t("surfaces.power_anim.poweroff") },
        .reboot => .{ .restart, i18n.t("surfaces.power_anim.reboot") },
        .logout => .{ .logout, i18n.t("surfaces.power_anim.logout") },
        .sleep => .{ .moon, i18n.t("surfaces.power_anim.sleep") },
        .none => .{ .power, "" },
    };
    const med: Rect = .{ .x = card.x + (card.w - 58) / 2, .y = card.y + 24, .w = 58, .h = 58 };
    const halo = ui_mod.inset(med, -5 * ease);
    ui.box(0, halo, halo.w / 2, theme.alpha(theme.accent, 0.14 * ease));
    ui.boxEdge(0, med, 29, theme.alpha(theme.accent, 0.22), theme.alpha(theme.accent, 0.72));
    ui.icon(ui_mod.centered(med, 26, 26), meta[0], theme.accent);
    const tr: Rect = .{ .x = card.x + 12, .y = card.y + 94, .w = card.w - 24, .h = 24 };
    ui.label(tr, meta[1], theme.title3, theme.text_primary, .bold, .center);
    const bar: Rect = .{ .x = card.x + 32, .y = card.y + 128, .w = card.w - 64, .h = 5 };
    ui.box(0, bar, 2.5, theme.track);
    const fw = @max(5, bar.w * ease);
    ui.box(0, .{ .x = bar.x, .y = bar.y, .w = fw, .h = bar.h }, 2.5, theme.accent);
    if (!pa.holding_final) {
        const hr: Rect = .{ .x = card.x + 12, .y = card.y + 144, .w = card.w - 24, .h = 16 };
        ui.label(
            hr,
            i18n.t("surfaces.power_anim.cancel_hint"),
            theme.caption,
            theme.text_tertiary,
            .regular,
            .center,
        );
    }
    if (pa.surface) |s| if (!pa.holding_final and t < 1.0) {
        s.more = true;
    };
}

fn event(ctx: *anyopaque, _: *Surface, ev: surface_mod.Event) void {
    const pa = paOf(ctx);
    switch (ev) {
        .key => |k| if (k.sym == 0xff1b) pa.cancel(),
        .closed => pa.cancel(),
        else => {},
    }
}
