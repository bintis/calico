// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! KDE Kimpanel D-Bus service (org.kde.impanel / org.kde.impanel2) plus the
//! Calico Grid extension interface (org.calico.impanel.Grid) on /org/kde/impanel.
//!
//! Zero-idle-memory design:
//! - Reuses the shell's single Session D-Bus connection (no second socket or thread).
//! - Candidate strings are stored in a single flat buffer with byte ranges so
//!   rapid updates reuse existing capacity without per-candidate allocations.
//! - Calling `releaseBuffers()` frees all dynamic buffers to zero capacity
//!   once the IME surface is hidden and torn down.
const std = @import("std");
const linux = std.os.linux;
const config = @import("../core/config.zig");
const dbus = @import("../core/dbus.zig");
const files = @import("../core/files.zig");
const iniedit = @import("iniedit.zig");

pub const slim_disabled_addons = [_][]const u8{
    "xcb",      "xim",       "classicui", "virtualkeyboard", "quickphrase",
    "spell",    "unicode",   "clipboard", "waylandegl",
};
pub const slim_disable_csv =
    "xcb,xim,classicui,virtualkeyboard,quickphrase,spell,unicode,clipboard,waylandegl";

pub const bus_name = "org.kde.impanel";
pub const object_path = "/org/kde/impanel";
pub const iface_v2 = "org.kde.impanel2";
pub const iface_v1 = "org.kde.impanel";
pub const iface_im = "org.kde.kimpanel.inputmethod";
pub const iface_grid = "org.calico.impanel.Grid";

pub const max_candidates: usize = 64;
pub const max_str_bytes: usize = 16 * 1024;
pub const max_line_bytes: usize = 2048;
pub const max_ims: usize = 12;

pub const ImEntry = struct {
    id: config.FixedText(64) = .{},
    name: config.FixedText(64) = .{},
    icon: config.FixedText(64) = .{},
    label: config.FixedText(16) = .{},
};

const xml =
    \\<interface name="org.kde.impanel2">
    \\<method name="SetLookupTable"><arg name="label" type="as" direction="in"/><arg name="text" type="as" direction="in"/><arg name="attr" type="as" direction="in"/><arg name="hasPrev" type="b" direction="in"/><arg name="hasNext" type="b" direction="in"/><arg name="cursor" type="i" direction="in"/><arg name="layout" type="i" direction="in"/></method>
    \\<method name="SetSpotRect"><arg name="x" type="i" direction="in"/><arg name="y" type="i" direction="in"/><arg name="w" type="i" direction="in"/><arg name="h" type="i" direction="in"/></method>
    \\<method name="SetRelativeSpotRect"><arg name="x" type="i" direction="in"/><arg name="y" type="i" direction="in"/><arg name="w" type="i" direction="in"/><arg name="h" type="i" direction="in"/></method>
    \\<method name="SetRelativeSpotRectV2"><arg name="x" type="i" direction="in"/><arg name="y" type="i" direction="in"/><arg name="w" type="i" direction="in"/><arg name="h" type="i" direction="in"/><arg name="scale" type="d" direction="in"/></method>
    \\</interface>
    \\<interface name="org.kde.impanel">
    \\<signal name="PanelCreated"/>
    \\<signal name="PanelCreated2"/>
    \\<signal name="SelectCandidate"><arg name="index" type="i"/></signal>
    \\<signal name="LookupTablePageUp"/>
    \\<signal name="LookupTablePageDown"/>
    \\<signal name="MovePreeditCaret"><arg name="position" type="i"/></signal>
    \\<signal name="Exit"/>
    \\<signal name="ReloadConfig"/>
    \\<signal name="Configure"/>
    \\</interface>
    \\<interface name="org.calico.impanel.Grid">
    \\<method name="Action"><arg name="action" type="s" direction="in"/><arg name="handled" type="b" direction="out"/></method>
    \\<signal name="GridStateChanged"><arg name="visible" type="b"/><arg name="expanded" type="b"/></signal>
    \\</interface>
    \\
;

pub const Candidate = struct {
    label_off: u32 = 0,
    label_len: u16 = 0,
    text_off: u32 = 0,
    text_len: u16 = 0,
};

pub const SpotRect = struct {
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    relative: bool = false,
    valid: bool = false,
};

pub const Kimpanel = struct {
    gpa: std.mem.Allocator,
    bus: ?*dbus.Bus = null,
    owned: bool = false,
    changed: bool = false,
    cursor_changed: bool = false,
    table_seq: u64 = 0,

    candidates: std.ArrayList(Candidate) = .empty,
    str_buf: std.ArrayList(u8) = .empty,
    preedit: std.ArrayList(u8) = .empty,
    aux: std.ArrayList(u8) = .empty,

    preedit_caret: i32 = -1,
    cursor: i32 = -1,
    layout: i32 = 0,
    has_prev: bool = false,
    has_next: bool = false,
    show_lookup: bool = false,
    show_preedit: bool = false,
    show_aux: bool = false,
    enabled: bool = true,
    overlay_enabled: bool = true,
    overlay_registered: bool = false,
    spot: SpotRect = .{},
    im_label: config.FixedText(32) = .{},
    im_icon: config.FixedText(64) = .{},
    im_tip: config.FixedText(64) = .{},
    current_im: config.FixedText(64) = .{},
    group_name: config.FixedText(64) = .{},
    ims: [max_ims]ImEntry = @splat(.{}),
    im_n: u8 = 0,
    fcitx_online: bool = false,
    im_changed: bool = false,

    action_ctx: ?*anyopaque = null,
    action_cb: ?*const fn (ctx: *anyopaque, action: []const u8) bool = null,

    pub fn init(gpa: std.mem.Allocator) Kimpanel {
        return .{ .gpa = gpa };
    }

    pub fn deinit(k: *Kimpanel) void {
        if (k.bus) |bus| {
            bus.unwatch(k);
            bus.cancel(k);
            if (k.overlay_registered) bus.unexport(object_path);
            if (k.owned and bus.connected()) bus.releaseName(bus_name);
        }
        k.bus = null;
        k.owned = false;
        k.overlay_registered = false;
        k.releaseBuffers();
    }

    pub fn start(k: *Kimpanel, bus: *dbus.Bus) void {
        k.bus = bus;
        bus.watch(.{ .sender = "org.freedesktop.DBus", .interface = "org.freedesktop.DBus" }, k, onDaemonSignal) catch {};
        bus.watch(.{ .interface = iface_im }, k, onImSignal) catch {};
        bus.addMatch("type='signal',interface='org.kde.kimpanel.inputmethod'") catch {};
        bus.addMatch("type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.kde.kimpanel.inputmethod'") catch {};
        bus.addMatch("type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.fcitx.Fcitx5'") catch {};
        k.syncOverlayRegistration();
        k.queryController();
    }

    /// Enable or disable the `org.kde.impanel` overlay claim while keeping
    /// Fcitx5 controller queries and bar indicator tracking active.
    pub fn setOverlayEnabled(k: *Kimpanel, enable: bool) bool {
        if (k.overlay_enabled == enable) return false;
        k.overlay_enabled = enable;
        k.syncOverlayRegistration();
        if (!enable) {
            k.show_lookup = false;
            k.show_preedit = false;
            k.show_aux = false;
            k.changed = true;
            k.releaseBuffers();
        }
        return true;
    }

    fn syncOverlayRegistration(k: *Kimpanel) void {
        const bus = k.bus orelse return;
        if (k.overlay_enabled) {
            if (!k.overlay_registered) {
                bus.exportObject(.{
                    .path = object_path,
                    .context = k,
                    .xml = xml,
                    .method = onMethod,
                }) catch return;
                k.overlay_registered = true;
            }
            if (!k.owned) {
                const flags = dbus.name_replace_existing | dbus.name_allow_replacement;
                bus.requestName(bus_name, flags, k, onRequestName) catch {};
            }
        } else {
            if (k.overlay_registered) {
                bus.unexport(object_path);
                k.overlay_registered = false;
            }
            if (k.owned and bus.connected()) bus.releaseName(bus_name);
            k.owned = false;
        }
    }

    /// Free all candidate/preedit/aux allocations when hidden at idle so RSS returns to zero growth.
    pub fn releaseBuffers(k: *Kimpanel) void {
        k.candidates.clearAndFree(k.gpa);
        k.str_buf.clearAndFree(k.gpa);
        k.preedit.clearAndFree(k.gpa);
        k.aux.clearAndFree(k.gpa);
        k.cursor = -1;
        k.preedit_caret = -1;
        k.has_prev = false;
        k.has_next = false;
        k.spot = .{};
    }

    pub fn hasVisibleLookup(k: *const Kimpanel) bool {
        return k.show_lookup and k.candidates.items.len > 0;
    }

    pub fn hasVisibleContent(k: *const Kimpanel) bool {
        return k.hasVisibleLookup() or
            (k.show_preedit and k.preedit.items.len > 0) or
            (k.show_aux and k.aux.items.len > 0);
    }

    pub fn candidateCount(k: *const Kimpanel) usize {
        return k.candidates.items.len;
    }

    pub fn candidateLabel(k: *const Kimpanel, idx: usize) []const u8 {
        if (idx >= k.candidates.items.len) return "";
        const item = k.candidates.items[idx];
        const end = @min(k.str_buf.items.len, @as(usize, item.label_off) + item.label_len);
        if (item.label_off > end) return "";
        return k.str_buf.items[item.label_off..end];
    }

    pub fn candidateText(k: *const Kimpanel, idx: usize) []const u8 {
        if (idx >= k.candidates.items.len) return "";
        const item = k.candidates.items[idx];
        const end = @min(k.str_buf.items.len, @as(usize, item.text_off) + item.text_len);
        if (item.text_off > end) return "";
        return k.str_buf.items[item.text_off..end];
    }

    pub fn preeditText(k: *const Kimpanel) []const u8 {
        return k.preedit.items;
    }

    pub fn auxText(k: *const Kimpanel) []const u8 {
        return k.aux.items;
    }

    pub fn emitPanelCreated(k: *Kimpanel) void {
        const bus = k.bus orelse return;
        if (!bus.connected()) return;
        bus.signal(object_path, iface_v1, "PanelCreated2", "", &.{}) catch {};
    }

    pub fn selectCandidate(k: *Kimpanel, idx: usize) void {
        const bus = k.bus orelse return;
        if (!bus.connected() or idx > std.math.maxInt(i32)) return;
        bus.signal(object_path, iface_v1, "SelectCandidate", "i", &.{.{ .int = @intCast(idx) }}) catch {};
    }

    pub fn pageUp(k: *Kimpanel) void {
        const bus = k.bus orelse return;
        if (!bus.connected()) return;
        bus.signal(object_path, iface_v1, "LookupTablePageUp", "", &.{}) catch {};
    }

    pub fn pageDown(k: *Kimpanel) void {
        const bus = k.bus orelse return;
        if (!bus.connected()) return;
        bus.signal(object_path, iface_v1, "LookupTablePageDown", "", &.{}) catch {};
    }

    pub fn emitGridState(k: *Kimpanel, visible: bool, expanded: bool) void {
        const bus = k.bus orelse return;
        if (!bus.connected()) return;
        bus.signal(object_path, iface_grid, "GridStateChanged", "bb", &.{
            .{ .boolean = visible },
            .{ .boolean = expanded },
        }) catch {};
    }

    pub fn queryController(k: *Kimpanel) void {
        const bus = k.bus orelse return;
        if (!bus.connected()) return;
        bus.call(.{
            .destination = "org.fcitx.Fcitx5",
            .path = "/controller",
            .interface = "org.fcitx.Fcitx.Controller1",
            .member = "CurrentInputMethod",
        }, k, onCurrentIm) catch {};
        bus.call(.{
            .destination = "org.fcitx.Fcitx5",
            .path = "/controller",
            .interface = "org.fcitx.Fcitx.Controller1",
            .member = "CurrentInputMethodGroup",
        }, k, onCurrentGroup) catch {};
    }

    pub fn toggle(k: *Kimpanel) void {
        const bus = k.bus orelse return;
        if (!bus.connected()) return;
        bus.call(.{
            .destination = "org.fcitx.Fcitx5",
            .path = "/controller",
            .interface = "org.fcitx.Fcitx.Controller1",
            .member = "Toggle",
        }, k, onControlDone) catch {};
    }

    /// Show `id` before fcitx5 answers. The label and the icon of the previous
    /// input method go away; fcitx5 sends the new ones.
    fn setPendingIm(k: *Kimpanel, id: []const u8) void {
        if (!k.current_im.eqlStr(id)) {
            k.im_label.set("");
            k.im_icon.set("");
            k.im_tip.set("");
        }
        k.current_im.set(id);
        k.im_changed = true;
    }

    /// The icon name of the current input method. The group list has priority,
    /// because its icon always belongs to the current id. "" when not known.
    pub fn imIcon(k: *const Kimpanel) []const u8 {
        for (k.ims[0..k.im_n]) |*ent| {
            if (ent.id.eql(k.current_im) and ent.icon.len > 0) return ent.icon.slice();
        }
        return k.im_icon.slice();
    }

    pub fn activateIm(k: *Kimpanel, id: []const u8) void {
        const bus = k.bus orelse return;
        if (!bus.connected() or id.len == 0) return;
        k.setPendingIm(id);
        bus.call(.{
            .destination = "org.fcitx.Fcitx5",
            .path = "/controller",
            .interface = "org.fcitx.Fcitx.Controller1",
            .member = "SetCurrentIM",
            .signature = "s",
            .args = &.{.{ .string = id }},
        }, k, onControlDone) catch {};
    }

    pub fn reloadFcitx(k: *Kimpanel) void {
        const bus = k.bus orelse return;
        if (!bus.connected()) return;
        bus.call(.{
            .destination = "org.fcitx.Fcitx5",
            .path = "/controller",
            .interface = "org.fcitx.Fcitx.Controller1",
            .member = "ReloadConfig",
        }, k, onControlDone) catch {};
    }

    /// The badge shows the script of the input method ("中", "あ", "한").
    /// The badge text does not follow the UI language. It is data, not a translation.
    pub fn shortBadge(k: *const Kimpanel) []const u8 {
        const cur = k.current_im.slice();
        if (std.mem.startsWith(u8, cur, "keyboard")) return "EN";
        const lbl = std.mem.trim(u8, k.im_label.slice(), " \t");
        if (lbl.len > 0 and lbl.len <= 6 and !std.mem.eql(u8, lbl, "abc")) return lbl;
        const has = std.mem.indexOf;
        if (has(u8, cur, "rime") != null) return "中"; // i18n: data
        if (has(u8, cur, "pinyin") != null or has(u8, cur, "shuangpin") != null or
            has(u8, cur, "wowtype") != null) return "拼"; // i18n: data
        if (has(u8, cur, "wb") != null or has(u8, cur, "wubi") != null) return "五"; // i18n: data
        if (has(u8, cur, "mozc") != null or has(u8, cur, "anthy") != null) return "あ"; // i18n: data
        if (has(u8, cur, "hangul") != null) return "한"; // i18n: data
        if (lbl.len > 0 and !std.mem.eql(u8, lbl, "abc")) return trimUtf8(lbl, 4);
        return "EN";
    }

    pub fn isCjkActive(k: *const Kimpanel) bool {
        const badge = k.shortBadge();
        const eql = std.mem.eql;
        if (eql(u8, badge, "EN") or eql(u8, badge, "en") or eql(u8, badge, "abc") or
            eql(
                u8,
                badge,
                "US",
            ) or eql(u8, badge, "英") or eql(u8, badge, "A")) return false; // i18n: data
        if (k.current_im.len > 0 and std.mem.startsWith(u8, k.current_im.slice(), "keyboard-")) {
            return false;
        }
        return k.im_label.len > 0 or k.current_im.len > 0;
    }

    pub fn applyProperty(k: *Kimpanel, prop: []const u8) void {
        var it = std.mem.splitScalar(u8, prop, ':');
        const key = it.next() orelse return;
        if (!std.mem.eql(u8, key, "/Fcitx/im") and !std.mem.endsWith(u8, key, "/im")) return;
        const lbl = it.next() orelse "";
        const ic = it.next() orelse "";
        const tip = it.next() orelse "";
        k.im_label.set(lbl);
        k.im_icon.set(ic);
        k.im_tip.set(tip);
        k.fcitx_online = true;
        k.im_changed = true;
        k.queryController();
    }

    /// Apply any Kimpanel protocol call or signal message (testable without a socket).
    pub fn handleMessage(k: *Kimpanel, m: *const dbus.Message) bool {
        const eql = std.mem.eql;
        const member = m.member;

        if (eql(u8, m.interface, iface_grid)) {
            if (eql(u8, member, "Action")) {
                const action = m.arg(0).str() orelse "";
                if (k.action_cb) |cb| if (k.action_ctx) |ctx| return cb(ctx, action);
                return false;
            }
            return false;
        }

        if (eql(u8, member, "RegisterProperties")) {
            for (m.arg(0).items()) |item| {
                if (item.str()) |prop| k.applyProperty(prop);
            }
            return true;
        } else if (eql(u8, member, "UpdateProperty")) {
            if (m.arg(0).str()) |prop| k.applyProperty(prop);
            return true;
        } else if (!k.overlay_enabled) {
            return false;
        }

        if (eql(u8, member, "SetLookupTable")) {
            const labels = m.arg(0).items();
            const texts = m.arg(1).items();
            const has_prev = m.arg(3).flag() orelse false;
            const has_next = m.arg(4).flag() orelse false;
            const cursor_i64 = m.arg(5).number() orelse -1;
            const layout_i64 = m.arg(6).number() orelse 0;
            k.applyLookupTable(labels, texts, has_prev, has_next, clampI32(cursor_i64), clampI32(layout_i64));
            return true;
        } else if (eql(u8, member, "SetSpotRect")) {
            k.applySpotRect(
                clampI32(m.arg(0).number() orelse 0),
                clampI32(m.arg(1).number() orelse 0),
                clampI32(m.arg(2).number() orelse 0),
                clampI32(m.arg(3).number() orelse 0),
                false,
            );
            return true;
        } else if (eql(u8, member, "SetRelativeSpotRect") or eql(u8, member, "SetRelativeSpotRectV2")) {
            k.applySpotRect(
                clampI32(m.arg(0).number() orelse 0),
                clampI32(m.arg(1).number() orelse 0),
                clampI32(m.arg(2).number() orelse 0),
                clampI32(m.arg(3).number() orelse 0),
                true,
            );
            return true;
        } else if (eql(u8, member, "UpdateSpotLocation")) {
            k.applySpotRect(
                clampI32(m.arg(0).number() orelse 0),
                clampI32(m.arg(1).number() orelse 0),
                0,
                0,
                false,
            );
            return true;
        } else if (eql(u8, member, "RemoveProperty")) {
            return true;
        } else if (eql(u8, member, "UpdatePreeditText")) {
            const text = m.arg(0).str() orelse "";
            setLineBuffer(k.gpa, &k.preedit, text);
            k.changed = true;
            return true;
        } else if (eql(u8, member, "UpdateAux")) {
            const text = m.arg(0).str() orelse "";
            setLineBuffer(k.gpa, &k.aux, text);
            k.changed = true;
            return true;
        } else if (eql(u8, member, "UpdatePreeditCaret")) {
            k.preedit_caret = clampI32(m.arg(0).number() orelse -1);
            k.changed = true;
            return true;
        } else if (eql(u8, member, "UpdateLookupTableCursor")) {
            k.cursor = clampI32(m.arg(0).number() orelse -1);
            k.cursor_changed = true;
            k.changed = true;
            return true;
        } else if (eql(u8, member, "ShowPreedit")) {
            k.show_preedit = m.arg(0).flag() orelse false;
            k.changed = true;
            return true;
        } else if (eql(u8, member, "ShowLookupTable")) {
            k.show_lookup = m.arg(0).flag() orelse false;
            k.changed = true;
            return true;
        } else if (eql(u8, member, "ShowAux")) {
            k.show_aux = m.arg(0).flag() orelse false;
            k.changed = true;
            return true;
        } else if (eql(u8, member, "Enable")) {
            k.enabled = m.arg(0).flag() orelse false;
            if (!k.enabled) {
                k.show_lookup = false;
                k.show_preedit = false;
                k.show_aux = false;
                k.spot = .{};
            }
            k.changed = true;
            return true;
        } else if (eql(u8, member, "ExecMenu") or
            eql(u8, member, "ExecDialog"))
        {
            return true;
        }

        return false;
    }

    fn applyLookupTable(
        k: *Kimpanel,
        labels: []const dbus.Value,
        texts: []const dbus.Value,
        has_prev: bool,
        has_next: bool,
        cursor: i32,
        layout: i32,
    ) void {
        k.candidates.clearRetainingCapacity();
        k.str_buf.clearRetainingCapacity();

        const n = @min(texts.len, max_candidates);
        for (0..n) |i| {
            const raw_label = if (i < labels.len) (labels[i].str() orelse "") else "";
            const raw_text = texts[i].str() orelse "";

            const label_clean = trimUtf8(raw_label, 16);
            const text_clean = trimUtf8(raw_text, 256);

            if (k.str_buf.items.len + label_clean.len + text_clean.len > max_str_bytes) break;

            const label_off: u32 = @intCast(k.str_buf.items.len);
            k.str_buf.appendSlice(k.gpa, label_clean) catch break;
            const text_off: u32 = @intCast(k.str_buf.items.len);
            k.str_buf.appendSlice(k.gpa, text_clean) catch {
                k.str_buf.shrinkRetainingCapacity(label_off);
                break;
            };

            k.candidates.append(k.gpa, .{
                .label_off = label_off,
                .label_len = @intCast(label_clean.len),
                .text_off = text_off,
                .text_len = @intCast(text_clean.len),
            }) catch break;
        }

        k.has_prev = has_prev;
        k.has_next = has_next;
        k.cursor = cursor;
        k.layout = layout;
        k.table_seq +%= 1;
        k.cursor_changed = true;
        k.changed = true;
    }

    fn applySpotRect(k: *Kimpanel, x: i32, y: i32, w: i32, h: i32, relative: bool) void {
        // Under native Wayland fcitx5 often reports (0, 0, 0, 0); treat all-zero
        // rects as unset so compositor-side text-input coordinates stay primary.
        if (x == 0 and y == 0 and w == 0 and h == 0) {
            if (!k.spot.valid) return;
            k.spot = .{};
        } else {
            k.spot = .{
                .x = x,
                .y = y,
                .w = @max(0, w),
                .h = @max(0, h),
                .relative = relative,
                .valid = true,
            };
        }
        k.changed = true;
    }
};

fn of(context: *anyopaque) *Kimpanel {
    return @ptrCast(@alignCast(context));
}

fn onRequestName(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const k = of(context);
    if (m.kind != .ret) {
        std.debug.print(
            "calico-shell: kimpanel: RequestName failed: {s} {s}\n",
            .{ m.error_name, m.errorText() },
        );
        return;
    }
    const code: u64 = @bitCast(m.arg(0).number() orelse 0);
    switch (code) {
        dbus.name_primary_owner, dbus.name_already_owner => {
            const was = k.owned;
            k.owned = true;
            if (!was) {
                std.debug.print("calico-shell: kimpanel: serving {s}\n", .{bus_name});
                k.emitPanelCreated();
                k.queryController();
            }
        },
        dbus.name_in_queue => std.debug.print(
            "calico-shell: kimpanel: queued for {s}\n",
            .{bus_name},
        ),
        else => std.debug.print(
            "calico-shell: kimpanel: {s} owned by another panel\n",
            .{bus_name},
        ),
    }
}

fn onDaemonSignal(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const k = of(context);
    const eql = std.mem.eql;
    const arg0 = m.arg(0).str() orelse return;
    if (eql(u8, m.member, "NameAcquired") and eql(u8, arg0, bus_name)) {
        if (!k.overlay_enabled) {
            if (k.bus) |bus| if (bus.connected()) bus.releaseName(bus_name);
            k.owned = false;
            return;
        }
        if (!k.owned) {
            k.owned = true;
            std.debug.print("calico-shell: kimpanel: acquired {s}\n", .{bus_name});
            k.emitPanelCreated();
            k.queryController();
        }
        return;
    }
    if (eql(u8, m.member, "NameLost") and eql(u8, arg0, bus_name)) {
        std.debug.print("calico-shell: kimpanel: lost {s}\n", .{bus_name});
        k.owned = false;
        return;
    }
    if (eql(u8, m.member, "NameOwnerChanged")) {
        if (eql(u8, arg0, iface_im) or eql(u8, arg0, "org.fcitx.Fcitx5")) {
            const new_owner = m.arg(2).str() orelse "";
            if (new_owner.len > 0) {
                if (k.owned) k.emitPanelCreated();
                k.queryController();
            } else if (eql(u8, arg0, iface_im)) {
                k.show_lookup = false;
                k.show_preedit = false;
                k.show_aux = false;
                k.changed = true;
            }
        }
    }
}

fn onImSignal(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const k = of(context);
    _ = k.handleMessage(m);
}

fn onCurrentIm(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const k = of(context);
    if (m.kind != .ret) return;
    if (m.arg(0).str()) |cur| {
        k.current_im.set(cur);
        k.fcitx_online = true;
        k.im_changed = true;
    }
}

fn onCurrentGroup(context: *anyopaque, bus: *dbus.Bus, m: *const dbus.Message) void {
    const k = of(context);
    if (m.kind != .ret) return;
    const grp = m.arg(0).str() orelse return;
    if (grp.len == 0) return;
    k.group_name.set(grp);
    k.fcitx_online = true;
    bus.call(.{
        .destination = "org.fcitx.Fcitx5",
        .path = "/controller",
        .interface = "org.fcitx.Fcitx.Controller1",
        .member = "FullInputMethodGroupInfo",
        .signature = "s",
        .args = &.{.{ .string = grp }},
    }, k, onFullGroup) catch {};
}

fn onFullGroup(context: *anyopaque, _: *dbus.Bus, m: *const dbus.Message) void {
    const k = of(context);
    if (m.kind != .ret) return;
    k.im_n = 0;
    for (m.arg(4).items()) |item| {
        if (k.im_n >= max_ims) break;
        const ent = parseImEntryRow(item) orelse continue;
        k.ims[k.im_n] = ent;
        k.im_n += 1;
    }
    k.fcitx_online = true;
    k.im_changed = true;
}

pub fn parseImEntryRow(item: dbus.Value) ?ImEntry {
    const fields = item.items();
    if (fields.len < 5) return null;
    const id = fields[0].str() orelse return null;
    const nm = fields[1].str() orelse "";
    const nat = fields[2].str() orelse "";
    const ic = fields[3].str() orelse "";
    const lbl = fields[4].str() orelse "";
    var ent: ImEntry = .{};
    ent.id.set(id);
    ent.name.set(if (nat.len > 0) nat else if (nm.len > 0) nm else id);
    ent.icon.set(ic);
    ent.label.set(lbl);
    return ent;
}

fn onControlDone(context: *anyopaque, _: *dbus.Bus, _: *const dbus.Message) void {
    of(context).queryController();
}

fn onMethod(context: *anyopaque, bus: *dbus.Bus, m: *const dbus.Message) bool {
    const k = of(context);
    const eql = std.mem.eql;
    if (!eql(u8, m.interface, iface_v2) and
        !eql(u8, m.interface, iface_v1) and
        !eql(u8, m.interface, iface_grid) and
        m.interface.len != 0) return false;

    if (eql(u8, m.interface, iface_grid) or (m.interface.len == 0 and eql(u8, m.member, "Action"))) {
        if (eql(u8, m.member, "Action")) {
            const action = m.arg(0).str() orelse "";
            const handled = if (k.action_cb) |cb| if (k.action_ctx) |ctx| cb(ctx, action) else false else false;
            bus.reply(m, "b", &.{.{ .boolean = handled }});
            return true;
        }
        return false;
    }

    if (!k.handleMessage(m)) return false;
    bus.reply(m, "", &.{});
    return true;
}

fn clampI32(v: i64) i32 {
    return @intCast(std.math.clamp(v, std.math.minInt(i32), std.math.maxInt(i32)));
}

fn trimUtf8(s: []const u8, max_len: usize) []const u8 {
    if (s.len <= max_len) return s;
    var n = max_len;
    while (n > 0 and (s[n] & 0xC0) == 0x80) : (n -= 1) {}
    return s[0..n];
}

fn setLineBuffer(gpa: std.mem.Allocator, buf: *std.ArrayList(u8), text: []const u8) void {
    buf.clearRetainingCapacity();
    const clipped = trimUtf8(text, max_line_bytes);
    if (clipped.len == 0) return;
    buf.appendSlice(gpa, clipped) catch {};
}

test "kimpanel SetLookupTable, preedit, aux signals and releaseBuffers" {
    var k = Kimpanel.init(std.testing.allocator);
    defer k.deinit();

    // Idle state starts with zero capacity.
    try std.testing.expectEqual(@as(usize, 0), k.candidates.capacity);
    try std.testing.expectEqual(@as(usize, 0), k.str_buf.capacity);
    try std.testing.expectEqual(@as(usize, 0), k.preedit.capacity);
    try std.testing.expectEqual(@as(usize, 0), k.aux.capacity);
    try std.testing.expect(!k.hasVisibleContent());

    const labels = [_]dbus.Value{ .{ .string = "1." }, .{ .string = "2." }, .{ .string = "3." } };
    const texts = [_]dbus.Value{ .{ .string = "你好" }, .{ .string = "拟好" }, .{ .string = "霓虹" } };
    const attrs = [_]dbus.Value{ .{ .string = "" }, .{ .string = "" }, .{ .string = "" } };
    const table_args = [_]dbus.Value{
        .{ .array = &labels },
        .{ .array = &texts },
        .{ .array = &attrs },
        .{ .boolean = false },
        .{ .boolean = true },
        .{ .int = 1 },
        .{ .int = 2 },
    };
    const m_table: dbus.Message = .{
        .kind = .call,
        .interface = iface_v2,
        .member = "SetLookupTable",
        .signature = "asasasbbii",
        .body = &table_args,
    };
    try std.testing.expect(k.handleMessage(&m_table));
    try std.testing.expectEqual(@as(usize, 3), k.candidateCount());
    try std.testing.expectEqualStrings("1.", k.candidateLabel(0));
    try std.testing.expectEqualStrings("你好", k.candidateText(0));
    try std.testing.expectEqualStrings("拟好", k.candidateText(1));
    try std.testing.expectEqual(@as(i32, 1), k.cursor);
    try std.testing.expect(!k.has_prev);
    try std.testing.expect(k.has_next);

    // ShowLookupTable(true) signal from fcitx5.
    const show_t = [_]dbus.Value{.{ .boolean = true }};
    const m_show: dbus.Message = .{
        .kind = .signal,
        .interface = iface_im,
        .member = "ShowLookupTable",
        .signature = "b",
        .body = &show_t,
    };
    try std.testing.expect(k.handleMessage(&m_show));
    try std.testing.expect(k.hasVisibleLookup());
    try std.testing.expect(k.hasVisibleContent());

    // Preedit & aux signals.
    const preedit_args = [_]dbus.Value{ .{ .string = "ni hao" }, .{ .string = "" } };
    try std.testing.expect(k.handleMessage(&.{
        .kind = .signal,
        .interface = iface_im,
        .member = "UpdatePreeditText",
        .signature = "ss",
        .body = &preedit_args,
    }));
    try std.testing.expect(k.handleMessage(&.{
        .kind = .signal,
        .interface = iface_im,
        .member = "ShowPreedit",
        .signature = "b",
        .body = &show_t,
    }));
    try std.testing.expectEqualStrings("ni hao", k.preeditText());

    // Zero SetSpotRect is ignored/treated as unset under native Wayland.
    const zero_spot = [_]dbus.Value{ .{ .int = 0 }, .{ .int = 0 }, .{ .int = 0 }, .{ .int = 0 } };
    try std.testing.expect(k.handleMessage(&.{
        .kind = .call,
        .interface = iface_v2,
        .member = "SetSpotRect",
        .signature = "iiii",
        .body = &zero_spot,
    }));
    try std.testing.expect(!k.spot.valid);

    // Relative SetSpotRect sets spot, and Enable(false) clears stale spot across focus changes.
    const rel_spot = [_]dbus.Value{ .{ .int = 42 }, .{ .int = 84 }, .{ .int = 2 }, .{ .int = 18 } };
    try std.testing.expect(k.handleMessage(&.{
        .kind = .call,
        .interface = iface_v2,
        .member = "SetRelativeSpotRectV2",
        .signature = "iiiid",
        .body = &(rel_spot ++ [_]dbus.Value{.{ .float = 1.0 }}),
    }));
    try std.testing.expect(k.spot.valid and k.spot.relative);
    const dis_args = [_]dbus.Value{.{ .boolean = false }};
    try std.testing.expect(k.handleMessage(&.{
        .kind = .signal,
        .interface = iface_im,
        .member = "Enable",
        .signature = "b",
        .body = &dis_args,
    }));
    try std.testing.expect(!k.spot.valid);

    // Release frees all buffers back to 0 capacity.
    k.releaseBuffers();
    try std.testing.expectEqual(@as(usize, 0), k.candidates.capacity);
    try std.testing.expectEqual(@as(usize, 0), k.str_buf.capacity);
    try std.testing.expectEqual(@as(usize, 0), k.preedit.capacity);
    try std.testing.expectEqual(@as(usize, 0), k.aux.capacity);
}

// The slim edits use iniedit merges: only the touched keys change, user values
// of other keys, comments and unknown sections stay byte-identical.

/// True when the DisabledAddons lines already carry the addon.
fn addonDisabled(text: []const u8, addon: []const u8) bool {
    var in_disabled = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len > 0 and line[0] == '[') {
            const close = std.mem.indexOfScalar(u8, line, ']') orelse line.len;
            in_disabled = std.mem.eql(u8, line[1..close], "Behavior/DisabledAddons");
            continue;
        }
        if (!in_disabled) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (std.mem.eql(u8, std.mem.trim(u8, line[eq + 1 ..], " \t"), addon)) return true;
    }
    return false;
}

/// The next free numeric index of the [Behavior/DisabledAddons] keys.
fn nextDisabledIndex(text: []const u8) usize {
    var max: usize = 0;
    var in_disabled = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len > 0 and line[0] == '[') {
            const close = std.mem.indexOfScalar(u8, line, ']') orelse line.len;
            in_disabled = std.mem.eql(u8, line[1..close], "Behavior/DisabledAddons");
            continue;
        }
        if (!in_disabled) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const idx = std.fmt.parseInt(usize, std.mem.trim(u8, line[0..eq], " \t"), 10) catch continue;
        if (idx >= max) max = idx + 1;
    }
    return max;
}

pub fn writeSlimFcitxConfig(dir_override: ?[]const u8) bool {
    var db: [512]u8 = undefined;
    const base = dir_override orelse (files.configSubdir(&db, "fcitx5") orelse return false);
    if (!files.makePath(base)) return false;
    var cb: [540]u8 = undefined;
    const cfg_p = std.fmt.bufPrintSentinel(&cb, "{s}/config", .{base}, 0) catch return false;
    var arena_st: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena_st.deinit();
    const a = arena_st.allocator();
    // Merge into the existing file: only the slim keys change, user values of
    // other keys, comments and unknown sections stay byte-identical.
    const existing = files.read(a, cfg_p, 1 << 20) orelse "";
    const behavior_keys = [_][2][]const u8{
        .{ "ActiveByDefault", "True" },
        .{ "ShareInputState", "All" },
        .{ "PreeditEnabledByDefault", "True" },
    };
    var text: []const u8 = existing;
    for (behavior_keys) |kv| {
        var merged: std.ArrayList(u8) = .empty;
        iniedit.upsert(&merged, a, text, "Behavior", kv[0], kv[1]) catch return false;
        text = merged.items;
    }
    // Add the slim addons to [Behavior/DisabledAddons], one numeric line each.
    var idx = nextDisabledIndex(text);
    for (slim_disabled_addons) |name| {
        if (addonDisabled(text, name)) continue;
        var kb: [16]u8 = undefined;
        const key = std.fmt.bufPrint(&kb, "{d}", .{idx}) catch return false;
        idx += 1;
        var merged: std.ArrayList(u8) = .empty;
        iniedit.upsert(&merged, a, text, "Behavior/DisabledAddons", key, name) catch return false;
        text = merged.items;
    }
    if (!files.writeAtomic(cfg_p, text)) return false;
    var cdir_b: [540]u8 = undefined;
    const cdir = std.fmt.bufPrint(&cdir_b, "{s}/conf", .{base}) catch return false;
    if (!files.makePath(cdir)) return false;
    var kp_b: [560]u8 = undefined;
    const kp = std.fmt.bufPrintSentinel(&kp_b, "{s}/kimpanel.conf", .{cdir}, 0) catch return false;
    const kp_existing = files.read(a, kp, 64 << 10) orelse "";
    if (iniedit.get(kp_existing, "", "PreferTextIcon") != null or
        iniedit.get(kp_existing, "Behavior", "PreferTextIcon") != null)
    {
        // The key exists already (any value): leave the user file untouched.
        return true;
    }
    var kp_out: std.ArrayList(u8) = .empty;
    iniedit.upsert(&kp_out, a, kp_existing, "", "PreferTextIcon", "True") catch return false;
    return files.writeAtomic(kp, kp_out.items);
}

pub fn clearSlimFcitxConfig(dir_override: ?[]const u8) bool {
    var db: [512]u8 = undefined;
    const base = dir_override orelse (files.configSubdir(&db, "fcitx5") orelse return false);
    var cb: [540]u8 = undefined;
    const cfg_p = std.fmt.bufPrintSentinel(&cb, "{s}/config", .{base}, 0) catch return false;
    var arena_st: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena_st.deinit();
    const a = arena_st.allocator();
    const existing = files.read(a, cfg_p, 1 << 20) orelse return true;
    // Remove only the slim addons from [Behavior/DisabledAddons] and renumber
    // the surviving entries. Entries the user added stay, with fresh indices.
    var out: std.ArrayList(u8) = .empty;
    iniedit.removeIndexedValues(&out, a, existing, "Behavior/DisabledAddons", &slim_disabled_addons) catch return false;
    return files.writeAtomic(cfg_p, out.items);
}

pub fn isFcitxConfigSlimmed(dir_override: ?[]const u8) bool {
    var db: [512]u8 = undefined;
    const base = dir_override orelse (files.configSubdir(&db, "fcitx5") orelse return false);
    var cb: [540]u8 = undefined;
    const cfg_p = std.fmt.bufPrintSentinel(&cb, "{s}/config", .{base}, 0) catch return false;
    const rc = linux.open(cfg_p.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var buf: [4096]u8 = undefined;
    const n = linux.read(fd, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS or n == 0) return false;
    const text = buf[0..n];
    return std.mem.indexOf(u8, text, "DisabledAddons") != null and
        std.mem.indexOf(u8, text, "=xcb") != null and
        std.mem.indexOf(u8, text, "=xim") != null and
        std.mem.indexOf(u8, text, "=classicui") != null;
}

test "slim fcitx5 pure-wayland config write and detect" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const base = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    try std.testing.expect(!isFcitxConfigSlimmed(base));
    try std.testing.expect(writeSlimFcitxConfig(base));
    try std.testing.expect(isFcitxConfigSlimmed(base));
    try std.testing.expect(clearSlimFcitxConfig(base));
    try std.testing.expect(!isFcitxConfigSlimmed(base));
}

fn tmpConfigPath(buf: []u8, base: []const u8) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/config", .{base}, 0) catch unreachable;
}

test "slim write merges into an existing user config without data loss" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    const base = pbuf[0..try tmp.dir.realPath(std.testing.io, &pbuf)];
    // A user config with custom keys, a comment, another addon and extra sections.
    const user = "# my fcitx5 notes\n" ++
        "[Behavior]\n" ++
        "ShareInputState=No\n" ++
        "CustomKey=keep-me\n" ++
        "\n" ++
        "[Behavior/DisabledAddons]\n" ++
        "0=notificationitem\n" ++
        "\n" ++
        "[Hotkey]\n" ++
        "TriggerKeys=CTRL_SHIFT_SPACE\n";
    var cbuf: [std.fs.max_path_bytes]u8 = undefined;
    try std.testing.expect(files.writeAtomic(tmpConfigPath(&cbuf, base), user));
    try std.testing.expect(writeSlimFcitxConfig(base));
    try std.testing.expect(isFcitxConfigSlimmed(base));

    var arena_st: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena_st.deinit();
    const after = files.read(arena_st.allocator(), tmpConfigPath(&cbuf, base), 1 << 20).?;
    // User content survives byte-identical.
    try std.testing.expect(std.mem.indexOf(u8, after, "# my fcitx5 notes") != null);
    try std.testing.expect(std.mem.indexOf(u8, after, "CustomKey=keep-me") != null);
    try std.testing.expect(std.mem.indexOf(u8, after, "0=notificationitem") != null);
    try std.testing.expect(std.mem.indexOf(u8, after, "TriggerKeys=CTRL_SHIFT_SPACE") != null);
    // The slim keys land with the slim values.
    try std.testing.expectEqualStrings("All", iniedit.get(after, "Behavior", "ShareInputState").?);
    // A second write is idempotent: no duplicated disabled entries.
    try std.testing.expect(writeSlimFcitxConfig(base));
    const again = files.read(arena_st.allocator(), tmpConfigPath(&cbuf, base), 1 << 20).?;
    var count: usize = 0;
    var rest: []const u8 = again;
    while (std.mem.indexOf(u8, rest, "=classicui")) |pos| {
        count += 1;
        rest = rest[pos + 10 ..];
    }
    try std.testing.expectEqual(@as(usize, 1), count);

    // Clear removes only the slim addons; the user addon survives, renumbered.
    try std.testing.expect(clearSlimFcitxConfig(base));
    try std.testing.expect(!isFcitxConfigSlimmed(base));
    const cleared = files.read(arena_st.allocator(), tmpConfigPath(&cbuf, base), 1 << 20).?;
    try std.testing.expect(std.mem.indexOf(u8, cleared, "0=notificationitem") != null);
    try std.testing.expect(std.mem.indexOf(u8, cleared, "CustomKey=keep-me") != null);
    try std.testing.expect(std.mem.indexOf(u8, cleared, "TriggerKeys=CTRL_SHIFT_SPACE") != null);
}

test "kimpanel org.calico.impanel.Grid Action dispatches callback cleanly" {
    const State = struct {
        last: [32]u8 = @splat(0),
        len: usize = 0,
        fn cb(ctx: *anyopaque, action: []const u8) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (std.mem.eql(u8, action, "noop")) return false;
            self.len = @min(action.len, self.last.len);
            @memcpy(self.last[0..self.len], action[0..self.len]);
            return true;
        }
    };
    var st: State = .{};
    var k = Kimpanel.init(std.testing.allocator);
    defer k.deinit();
    k.action_ctx = &st;
    k.action_cb = State.cb;

    const expand_arg = [_]dbus.Value{.{ .string = "expand" }};
    try std.testing.expect(k.handleMessage(&.{
        .kind = .call,
        .interface = iface_grid,
        .member = "Action",
        .signature = "s",
        .body = &expand_arg,
    }));
    try std.testing.expectEqualStrings("expand", st.last[0..st.len]);

    const noop_arg = [_]dbus.Value{.{ .string = "noop" }};
    try std.testing.expect(!k.handleMessage(&.{
        .kind = .call,
        .interface = iface_grid,
        .member = "Action",
        .signature = "s",
        .body = &noop_arg,
    }));
}

test "kimpanel parses /Fcitx/im property and computes shortBadge" {
    var k = Kimpanel.init(std.testing.allocator);
    defer k.deinit();
    const p1 = [_]dbus.Value{.{ .string = "/Fcitx/im:中:fcitx-rime:中州韵:" }};
    try std.testing.expect(k.handleMessage(&.{
        .kind = .signal,
        .interface = iface_im,
        .member = "UpdateProperty",
        .signature = "s",
        .body = &p1,
    }));
    try std.testing.expect(k.im_changed);
    try std.testing.expectEqualStrings("中", k.shortBadge());
    try std.testing.expect(k.isCjkActive());

    k.im_label.set("EN");
    k.current_im.set("keyboard-us");
    try std.testing.expectEqualStrings("EN", k.shortBadge());
    try std.testing.expect(!k.isCjkActive());
}

test "imIcon follows the current input method without a stale icon" {
    var k = Kimpanel.init(std.testing.allocator);
    defer k.deinit();
    for ([_][2][]const u8{ .{ "rime", "fcitx-rime" }, .{ "mozc", "fcitx_mozc" } }, 0..) |row, i| {
        k.ims[i].id.set(row[0]);
        k.ims[i].icon.set(row[1]);
    }
    k.im_n = 2;
    k.current_im.set("rime");
    k.im_label.set("中"); // i18n: data
    k.im_icon.set("fcitx_rime_im");
    try std.testing.expectEqualStrings("fcitx-rime", k.imIcon());
    k.setPendingIm("mozc");
    try std.testing.expectEqualStrings("fcitx_mozc", k.imIcon());
    try std.testing.expectEqualStrings("あ", k.shortBadge()); // i18n: data
    // An input method outside the group: only the icon that fcitx5 sends.
    k.im_icon.set("fcitx_mozc_hiragana");
    k.setPendingIm("hangul");
    try std.testing.expectEqualStrings("", k.imIcon());
    k.im_icon.set("fcitx-hangul");
    try std.testing.expectEqualStrings("fcitx-hangul", k.imIcon());
}

test "parseImEntryRow extracts icon name alongside display name and badge" {
    const row_vals = [_]dbus.Value{
        .{ .string = "wowtype" },
        .{ .string = "WowType" },
        .{ .string = "WowType 拼音" },
        .{ .string = "wowtype" },
        .{ .string = "" },
    };
    const ent = parseImEntryRow(.{ .array = &row_vals }).?;
    try std.testing.expectEqualStrings("wowtype", ent.id.slice());
    try std.testing.expectEqualStrings("WowType 拼音", ent.name.slice());
    try std.testing.expectEqualStrings("wowtype", ent.icon.slice());
}
