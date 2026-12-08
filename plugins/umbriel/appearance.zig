// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Appearance of umbriel: the shell sends its gap, border, blur, shadow,
//! animation and input values as runtime overrides of umbriel
//! ("config-set", docs/user/ipc.md and configuration.md of umbriel 0.1.0).
//! Overrides live in memory only. umbriel never writes them to its file.
//! The driver sends a key only when its value changes. The first call
//! only records the values: the file of umbriel stays in effect until the
//! user changes a value in the shell.
const std = @import("std");
const api = @import("shell").sdk;
const config = api.config;
const jsonl = api.jsonl;

/// One umbriel key and the TOML text of its value. An empty text means
/// "no value": the driver removes the override ("config-unset").
pub const Pair = struct {
    key: []const u8 = "",
    value: config.FixedText(48) = .{},
};

/// The number of umbriel keys that the shell controls.
pub const count = 28;
pub const Values = [count]Pair;

/// The values that umbriel has now (sent or recorded at the first call).
pub const Sent = struct {
    values: Values = @splat(.{}),
};

/// The animation length in ms for each speed of the shell. "normal" is
/// the default of umbriel.
fn durationMs(speed: config.AnimSpeed) u16 {
    return switch (speed) {
        .fast => 180,
        .normal => 250,
        .calm => 350,
    };
}

/// The border color of the focused window as "#rrggbbaa". The colors are
/// the colors of the Hyprland driver (plugins/hyprland/lua.zig).
pub fn borderColor(cfg: config.Config, out: *config.FixedText(48)) void {
    const ap = cfg.appearance;
    switch (cfg.hyprland.border_preset) {
        .glass => out.set("\"#ffffff24\""),
        .accent => {
            const hex: u24 = if (ap.wallpaper_colors or ap.theme == .auto)
                api.theme.accent_hex
            else if (ap.theme == .custom)
                ap.custom_accent
            else
                api.theme.accentHex(ap.accent);
            out.fmt("\"#{x:0>6}cc\"", .{hex});
        },
        .blue => out.set("\"#6cb4eecc\""),
        .emerald => out.set("\"#6ccb8bcc\""),
        .amber => out.set("\"#f0b45acc\""),
    }
}

/// True for a text that can be a TOML basic string without escapes.
fn plain(text: []const u8) bool {
    for (text) |ch| if (ch < 0x20 or ch == '"' or ch == '\\' or ch == 0x7f) return false;
    return true;
}

/// The value of each umbriel key for cfg, in a fixed order.
pub fn render(cfg: config.Config, out: *Values) void {
    const h = cfg.hyprland;
    const ap = cfg.appearance;
    var n: usize = 0;
    const W = struct {
        out: *Values,
        n: *usize,
        fn put(w: @This(), key: []const u8, comptime f: []const u8, args: anytype) void {
            w.out[w.n.*] = .{ .key = key };
            w.out[w.n.*].value.fmt(f, args);
            w.n.* += 1;
        }
    };
    const w: W = .{ .out = out, .n = &n };
    // Gaps: "layout.gap" is the gap between windows and at the output edges.
    // The struts add the rest of the outer gap of the shell at each edge.
    const outer = @as(i32, h.gaps_out) - @as(i32, h.gaps_in);
    w.put("layout.gap", "{d}", .{h.gaps_in});
    w.put("layout.struts.left", "{d}", .{outer});
    w.put("layout.struts.right", "{d}", .{outer});
    w.put("layout.struts.top", "{d}", .{outer});
    w.put("layout.struts.bottom", "{d}", .{outer});
    w.put("appearance.border_width", "{d}", .{h.border_size});
    out[n] = .{ .key = "colors.border.focused" };
    borderColor(cfg, &out[n].value);
    n += 1;
    w.put("appearance.corner_radius", "{d}", .{cfg.effectiveRounding()});
    w.put("appearance.blur.enabled", "{}", .{h.blur});
    w.put("appearance.blur.radius", "{d}", .{@min(h.blur_size, 100)});
    w.put("appearance.blur.passes", "{d}", .{@min(h.blur_passes, 8)});
    w.put("appearance.blur.noise", "{d:.3}", .{std.math.clamp(h.blur_noise, 0, 1)});
    w.put("appearance.shadow.enabled", "{}", .{h.shadow});
    w.put("appearance.shadow.softness", "{d}", .{@min(h.shadow_range, 200)});
    w.put("animation.enabled", "{}", .{h.animations});
    w.put("animation.duration_ms", "{d}", .{durationMs(h.anim_speed)});
    // follow_mouse of the shell: 0 off, 1 focus on hover, 2 focus on click.
    const follow = if (h.follow_mouse == 1) "sloppy" else "off";
    w.put("input.focus.follows_mouse", "\"{s}\"", .{follow});
    w.put("input.cursor.follows_focus", "{}", .{h.cursor_follows_focus});
    w.put("input.mouse.natural_scroll", "{}", .{h.mouse_natural_scroll});
    w.put("input.touchpad.natural_scroll", "{}", .{h.touchpad_natural_scroll});
    const sens = std.math.clamp(h.sensitivity, -1, 1);
    w.put("input.mouse.sensitivity", "{d:.2}", .{sens});
    w.put("input.touchpad.sensitivity", "{d:.2}", .{sens});
    w.put("input.keyboard.repeat_rate", "{d}", .{@min(h.kb_repeat_rate, 1000)});
    w.put("input.keyboard.repeat_delay", "{d}", .{@min(h.kb_repeat_delay, 10000)});
    w.put("layout.dwindle.preserve_split", "{}", .{h.preserve_split});
    const column = std.math.clamp(h.scroll_column_width, 0.1, 4);
    w.put("layout.scrolling.default_extent_fraction", "{d:.2}", .{column});
    // Cursor: no value (theme "" or size 0) removes the override.
    const cursor = ap.cursor_theme.slice();
    const theme_ok = cursor.len > 0 and cursor.len <= 40 and plain(cursor);
    w.put("input.cursor.theme", "{s}{s}{s}", .{
        if (theme_ok) "\"" else "",
        if (theme_ok) cursor else "",
        if (theme_ok) "\"" else "",
    });
    out[n] = .{ .key = "input.cursor.size" };
    if (ap.cursor_size > 0) out[n].value.fmt("{d}", .{ap.cursor_size});
    n += 1;
    std.debug.assert(n == count);
}

/// The request line that gives key the TOML value (or removes the
/// override for an empty value). The value goes as a JSON string.
pub fn requestLine(buf: []u8, p: Pair) ?[]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    const v = p.value.slice();
    if (v.len == 0) {
        w.print("{{\"cmd\":\"config-unset\",\"args\":[\"{s}\"]}}", .{p.key}) catch return null;
        return w.buffered();
    }
    w.print("{{\"cmd\":\"config-set\",\"args\":[\"{s}\",\"", .{p.key}) catch return null;
    for (v) |ch| {
        if (ch == '"' or ch == '\\') w.writeByte('\\') catch return null;
        w.writeByte(ch) catch return null;
    }
    w.writeAll("\"]}") catch return null;
    return w.buffered();
}

/// Record the values of cfg (first call) or send the changed values to
/// the socket at path. A key that umbriel refuses keeps its old value in
/// sent, so the next change tries again. Returns the number of requests.
pub fn sync(sent: *Sent, first: bool, cfg: config.Config, path: []const u8) usize {
    var now: Values = undefined;
    render(cfg, &now);
    if (first) {
        sent.values = now;
        return 0;
    }
    var n: usize = 0;
    for (&sent.values, now) |*old, new| {
        if (old.value.eql(new.value)) continue;
        n += 1;
        if (send(path, new)) old.* = new;
    }
    return n;
}

/// Send one key. True when umbriel accepted the value.
fn send(path: []const u8, p: Pair) bool {
    var buffer: [256]u8 = undefined;
    var reply: [2048]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&reply);
    const line = requestLine(&buffer, p) orelse return false;
    const got = jsonl.request(fba.allocator(), path, line) catch |e| {
        std.log.warn("umbriel: {s}: {s}", .{ p.key, @errorName(e) });
        return false;
    };
    if (!std.mem.startsWith(u8, got, "{\"err\"")) return true;
    std.log.warn("umbriel: {s}: {s}", .{ line, got });
    return false;
}
