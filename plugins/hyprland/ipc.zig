// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Hyprland IPC: the request socket (JSON queries, Lua dispatch and eval)
//! and the event socket (socket2) in the shell loop. After a batch of
//! events the snapshot (workspaces, monitors, clients, active window) is
//! queried again once, and the shell redraws the users of it.
const std = @import("std");
const linux = std.os.linux;
const api = @import("shell").sdk;
const loop_mod = api.loop_mod;
const config = api.config;
const files = api.files;
const hypr_lua = @import("lua.zig");
const sock = api.sock;
const request = sock.request;
const Client = api.Client;

/// The name prefix of a workspace that is not a normal workspace.
pub const special_ws = api.special_ws;
/// The special workspace that holds the minimized windows.
pub const minimized_ws = api.minimized_ws;
// Lua lines of the batch verbs. Each line is one statement of an eval request.
const lua_move = "hl.dispatch(hl.dsp.window.move({{ workspace = \"{d}\", follow = {}, " ++
    "window = \"address:{s}\" }}))\n";
const lua_minimize = "hl.dispatch(hl.dsp.window.move({{ workspace = \"" ++ minimized_ws ++
    "\", follow = false, window = \"address:{s}\" }}))\n";
const lua_focus = "hl.dispatch(hl.dsp.focus({{ window = \"address:{s}\" }}))\n";
const lua_float = "hl.dispatch(hl.dsp.window.float({{ action = \"{s}\", " ++
    "window = \"address:{s}\" }}))\n";

/// JSON options. `borrow`: a string without escapes points into the reply text,
/// which stays in the arena of the parsed value. `owned`: each string is a copy.
const borrow = std.json.ParseOptions{ .ignore_unknown_fields = true, .allocate = .alloc_if_needed };
const owned = std.json.ParseOptions{ .ignore_unknown_fields = true, .allocate = .alloc_always };

pub const HardwareDetails = api.HardwareDetails;
pub const Monitor = api.Monitor;

pub const Hypr = struct {
    gpa: std.mem.Allocator,
    head: *api.Header,
    request_path: [108]u8 = @splat(0),
    request_len: usize = 0,
    events_fd: i32 = -1,
    handler: loop_mod.Handler = undefined,
    arenas: [3]std.heap.ArenaAllocator, // arena 2: the monitor rows
    current: u1 = 0,
    /// The next refresh() also queries the monitors. Window events do not set it.
    stale_monitors: bool = true,
    line: std.ArrayList(u8) = .empty,
    title_updates: u8 = 0,

    pub fn init(
        h: *Hypr,
        head: *api.Header,
        gpa: std.mem.Allocator,
        loop: *loop_mod.Loop,
        runtime: []const u8,
        signature: []const u8,
    ) void {
        h.* = .{ .gpa = gpa, .head = head, .arenas = @splat(.init(gpa)) };
        if (signature.len == 0 or std.mem.indexOfScalar(u8, signature, '/') != null) return;
        const req = std.fmt.bufPrint(&h.request_path, "{s}/hypr/{s}/.socket.sock", .{
            runtime,
            signature,
        }) catch return;
        h.request_len = req.len;
        var events_path: [108]u8 = @splat(0);
        _ = std.fmt.bufPrint(&events_path, "{s}/hypr/{s}/.socket2.sock", .{
            runtime,
            signature,
        }) catch return;
        const fd = sock.connect(std.mem.sliceTo(&events_path, 0)) orelse return;
        h.events_fd = fd;
        h.handler = .{ .context = h, .ready = onEvents };
        loop.add(fd, linux.EPOLL.IN, &h.handler) catch {
            _ = linux.close(fd);
            h.events_fd = -1;
            return;
        };
        h.head.available = true;
        h.refresh();
    }

    /// Driver contract: connect to the compositor of this session.
    pub fn start(h: *Hypr, head: *api.Header, gpa: std.mem.Allocator, loop: *loop_mod.Loop) void {
        const signature = api.proc.env("HYPRLAND_INSTANCE_SIGNATURE", "");
        h.init(head, gpa, loop, api.proc.env("XDG_RUNTIME_DIR", "/tmp"), signature);
    }

    pub fn deinit(h: *Hypr) void {
        if (h.events_fd >= 0) _ = linux.close(h.events_fd);
        for (&h.arenas) |*arena| arena.deinit();
        h.line.deinit(h.gpa);
    }

    fn path(h: *const Hypr) []const u8 {
        return h.request_path[0..h.request_len];
    }

    /// Query the snapshot again (after events) with one batch request.
    pub fn refresh(h: *Hypr) void {
        if (h.request_len == 0) return;
        const next: u1 = h.current ^ 1;
        _ = h.arenas[next].reset(.{ .retain_with_limit = 16 << 10 });
        const a = h.arenas[next].allocator();
        const batch = "[[BATCH]]j/workspaces;j/clients;j/activewindow";
        const monitors = if (h.stale_monitors) ";j/monitors" else "";
        const raw: []u8 = request(a, h.path(), .{ batch, monitors }) catch &.{};
        var parts = std.mem.splitSequence(u8, raw, "\n\n\n"); // Hyprland's batch delimiter
        var snap = h.head.snapshot;
        snap.serial += 1;
        const parse = std.json.parseFromSliceLeaky;
        snap.workspaces = parse([]const api.Workspace, a, parts.first(), borrow) catch &.{};
        snap.clients = parse([]Client, a, parts.next() orelse "", borrow) catch &.{};
        snap.active = (parse(Client, a, parts.next() orelse "", borrow) catch Client{}).address;
        if (h.stale_monitors) {
            // The rows stay when later replies replace this one. They own their strings.
            _ = h.arenas[2].reset(.retain_capacity);
            const m = h.arenas[2].allocator();
            snap.monitors = parse([]const api.MonitorRow, m, parts.rest(), owned) catch &.{};
        }
        h.head.snapshot = snap;
        h.current = next;
        _ = h.arenas[next ^ 1].reset(.{ .retain_with_limit = 8 << 10 });
        h.head.stale = false;
        h.stale_monitors = false;
        h.title_updates = 0;
        h.head.title_changed = false;
        h.head.changed = true;
    }

    /// Run a Lua dispatch expression, for example hl.dsp.focus({ workspace = 2 }).
    pub fn dispatch(h: *Hypr, lua: []const u8) void {
        h.command("dispatch ", lua);
    }

    /// Run a Lua chunk (hyprctl eval).
    pub fn eval(h: *Hypr, lua: []const u8) void {
        h.command("eval ", lua);
    }

    /// Set the XCursor theme and size of Hyprland (hyprctl setcursor).
    pub fn setCursor(h: *Hypr, theme: []const u8, size: u32) void {
        var buf: [96]u8 = undefined;
        h.command("setcursor ", std.fmt.bufPrint(&buf, "{s} {d}", .{ theme, size }) catch return);
    }

    /// `verb` ends with a space. The request and the reply use no heap memory.
    fn command(h: *Hypr, verb: []const u8, lua: []const u8) void {
        if (h.request_len == 0) return;
        var reply: [512]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&reply);
        const log = "calico-shell: hyprland {s}{s} -> {s}\n";
        const answer = request(fba.allocator(), h.path(), .{ verb, lua }) catch |err| {
            return std.debug.print(log, .{ verb, lua, @errorName(err) });
        };
        if (!std.mem.startsWith(u8, answer, "ok")) {
            std.debug.print(log, .{ verb, lua, answer[0..@min(answer.len, 200)] });
        }
        h.head.stale = true;
        h.stale_monitors = true;
    }

    pub fn focusWorkspace(h: *Hypr, id: i64) void {
        var buffer: [64]u8 = undefined;
        const lua_fmt = "hl.dsp.focus({{ workspace = {d} }})";
        h.dispatch(std.fmt.bufPrint(&buffer, lua_fmt, .{id}) catch return);
    }

    pub fn focusWindow(h: *Hypr, address: []const u8) void {
        var buffer: [128]u8 = undefined;
        const lua_fmt = "hl.dsp.focus({{ window = \"address:{s}\" }})";
        h.dispatch(std.fmt.bufPrint(&buffer, lua_fmt, .{address}) catch return);
    }

    pub fn moveWindow(h: *Hypr, address: []const u8, workspace: []const u8) void {
        var buffer: [192]u8 = undefined;
        const lua_fmt = "hl.dsp.window.move({{ workspace = \"{s}\", follow = false, " ++
            "window = \"address:{s}\" }})";
        h.dispatch(std.fmt.bufPrint(&buffer, lua_fmt, .{ workspace, address }) catch return);
    }

    pub fn closeWindow(h: *Hypr, address: []const u8) void {
        var buffer: [128]u8 = undefined;
        const lua_fmt = "hl.dsp.window.close({{ window = \"address:{s}\" }})";
        h.dispatch(std.fmt.bufPrint(&buffer, lua_fmt, .{address}) catch return);
    }

    pub fn exit(h: *Hypr) void {
        h.dispatch("hl.dsp.exit()");
    }

    /// True when the overview is open (hymission Mission Control).
    pub fn overviewActive(h: *const Hypr) bool {
        var arena: std.heap.ArenaAllocator = .init(h.gpa);
        defer arena.deinit();
        const state = .{ "hymission-overview-state", "" };
        const body = request(arena.allocator(), h.path(), state) catch return false;
        return std.mem.indexOf(u8, body, "\"active\":true") != null or
            std.mem.indexOf(u8, body, "\"active\": true") != null;
    }

    /// Open or close the overview. Without the hymission plugin, nothing changes.
    pub fn overviewToggle(h: *Hypr) void {
        h.eval("if hl.plugin and hl.plugin.hymission then " ++
            "hl.plugin.hymission.toggle(\"forceall\") end");
    }

    /// Minimize a window. Off: move it to workspace `ws` and focus it.
    pub fn setMinimized(h: *Hypr, address: []const u8, on: bool, ws: i64) void {
        h.moveInstant(address, on, ws, null);
    }

    /// The move of setMinimized for the genie effect. The compositor does not animate
    /// this move. `animations` is the configured animation state. Null or false: the
    /// request does not change the animations. Hyprland does the new layout after the
    /// request, so a timer turns the animations on again. Without the timer, the window
    /// and its neighbors move and fade under the genie effect.
    pub fn moveInstant(h: *Hypr, address: []const u8, on: bool, ws: i64, animations: ?bool) void {
        var buf: [512]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        const still = animations orelse false;
        if (still) w.writeAll("hl.config({ animations = { enabled = false } })\n") catch return;
        if (on) {
            w.print(lua_minimize, .{address}) catch return;
        } else w.print(lua_move ++ lua_focus, .{ ws, false, address, address }) catch return;
        if (still) w.writeAll("hl.timer(function() hl.config({ animations = { enabled = true } }) end, " ++
            "{ timeout = 80, type = \"oneshot\" })\n") catch return;
        h.eval(w.buffered());
    }

    /// Show the desktop of workspace `ws`: minimize each window of `windows`. Off: move
    /// each window of `windows` that is minimized back to `ws` and focus the last one.
    pub fn showDesktop(h: *Hypr, ws: i64, on: bool, windows: []const []const u8) void {
        var buf: [4096]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        var last: []const u8 = "";
        next: for (windows) |address| {
            if (on) {
                w.print(lua_minimize, .{address}) catch break;
                continue;
            }
            for (h.head.snapshot.clients) |cl| {
                if (cl.minimized() and std.mem.eql(u8, cl.address, address)) break;
            } else continue :next;
            w.print(lua_move, .{ ws, false, address }) catch break;
            last = address;
        }
        if (last.len > 0) w.print(lua_focus, .{last}) catch {};
        if (w.buffered().len > 0) h.eval(w.buffered());
    }

    /// Move each window of workspace `id` to workspace `dest`. When `id` is on a screen,
    /// show `dest` there. Hyprland removes a workspace that is empty and not on a screen.
    pub fn closeWorkspace(h: *Hypr, id: i64, dest: i64) void {
        var buf: [4096]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        for (h.head.snapshot.clients) |cl| {
            if (cl.workspace.id != id or cl.address.len == 0) continue;
            w.print(lua_move, .{ dest, false, cl.address }) catch break;
        }
        const show = "hl.dispatch(hl.dsp.focus({{ workspace = {d} }}))\n";
        for (h.head.snapshot.monitors) |m| {
            if (m.activeWorkspace.id == id) w.print(show, .{dest}) catch {};
        }
        if (w.buffered().len > 0) h.eval(w.buffered());
    }

    /// Move each window of `moves` to its workspace (the reserved workspaces).
    pub fn reserve(h: *Hypr, moves: []const api.Move) void {
        var buf: [4096]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        for (moves) |m| w.print(lua_move, .{ m.workspace, m.follow, m.address }) catch break;
        if (w.buffered().len > 0) h.eval(w.buffered());
    }

    /// Float the next window of the class `app_id` at `rect` (x, y, width, height in
    /// layout pixels). The window slides in from the screen edge `edge`.
    pub fn placeFloating(
        h: *Hypr,
        app_id: []const u8,
        rect: [4]f32,
        edge: config.BarPosition,
    ) void {
        var buf: [512]u8 = undefined;
        const rule = "hl.window_rule({{ name = \"{s}\", match = {{ class = \"^{s}$\" }}, " ++
            "float = true, size = \"{d} {d}\", move = \"{d} {d}\", animation = \"slide {s}\" }})";
        const r: [4]f32 = .{ @round(rect[0]), @round(rect[1]), @round(rect[2]), @round(rect[3]) };
        const args = .{ app_id, app_id, r[2], r[3], r[0], r[1], @tagName(edge) };
        h.eval(std.fmt.bufPrint(&buf, rule, args) catch return);
    }

    /// The policy for new windows. It handles the windows of `opened` and empties the list.
    /// `mode` is the default layout mode. `ws_modes` has the mode of each workspace that
    /// has its own mode. A window on such a workspace gets the float state of that mode.
    /// A new float window is made to fit the work area (see fitFloatingLua).
    /// `launched`: an app launch of the shell made the first window. It gets the focus.
    pub fn onOpened(
        h: *Hypr,
        mode: config.LayoutMode,
        ws_modes: *const [16]?config.LayoutMode,
        launched: bool,
    ) void {
        // Eight windows with the longest address fit. A test in hypr_test.zig checks this.
        var buf: [10 << 10]u8 = undefined;
        var n: usize = 0;
        const count = h.head.opened_n;
        h.head.opened_n = 0;
        for (h.head.opened[0..count]) |*ow| {
            if (ow.ws_id < 1 or ow.ws_id > 16) continue;
            const own = ws_modes[@intCast(ow.ws_id - 1)] orelse mode;
            const action = if (own == .float) "enable" else "disable";
            const args = .{ action, ow.slice() };
            if (own != mode) n += (std.fmt.bufPrint(buf[n..], lua_float, args) catch break).len;
            if (own != .float) continue;
            n += (fitFloatingLua(buf[n .. buf.len - 1], ow.slice()) orelse break).len + 1;
            buf[n - 1] = '\n';
        }
        if (launched and count > 0) {
            if (focusLaunchedLua(buf[n..], h.head.opened[0].slice())) |lua| n += lua.len;
        }
        if (n > 0) h.eval(buf[0..n]);
    }

    /// Write the Hyprland configuration of `cfg` and load it. `force` false: the verb
    /// sends the request only when the text of the file changes.
    pub fn applyConfig(h: *Hypr, cfg: config.Config, force: bool) void {
        var tmp: std.heap.ArenaAllocator = .init(h.gpa);
        defer tmp.deinit();
        const base = files.baseDir(tmp.allocator(), "XDG_CONFIG_HOME", ".config") orelse return;
        const primary = hypr_lua.primaryMonitor(h.head.snapshot.monitors);
        const sync = if (force) &hypr_lua.syncAndEval else &hypr_lua.syncIfChanged;
        _ = sync(h.gpa, base, h.path(), cfg, primary);
    }

    pub fn toggleFloat(h: *Hypr) void {
        h.dispatch("hl.dsp.window.float({ action = \"toggle\" })");
    }

    fn setWindowFloat(h: *Hypr, address: []const u8, enable: bool) void {
        var buffer: [192]u8 = undefined;
        const action = if (enable) "enable" else "disable";
        const lua = "hl.dsp.window.float({{ action = \"{s}\", window = \"address:{s}\" }})";
        h.dispatch(std.fmt.bufPrint(&buffer, lua, .{ action, address }) catch return);
    }

    pub fn toggleMaximize(h: *Hypr, address: []const u8) void {
        var buffer: [256]u8 = undefined;
        const lua = std.fmt.bufPrint(
            &buffer,
            "hl.dsp.focus({{ window = \"address:{s}\" }}); " ++
                "hl.dsp.window.fullscreen({{ mode = \"maximized\", action = \"toggle\" }})",
            .{address},
        ) catch return;
        h.eval(lua);
    }

    /// Apply a layout mode to one specific workspace (1..16) without changing the
    /// global default for newly opened workspaces.
    pub fn setWorkspaceLayout(
        h: *Hypr,
        ws_id: i64,
        mode: config.LayoutMode,
        hcfg: config.Config.Hyprland,
    ) void {
        if (ws_id <= 0) return;
        const is_float = mode == .float;
        const layout_name: []const u8 = switch (mode) {
            .scroll => "scrolling",
            .tile, .float => @tagName(hcfg.tile_layout),
        };
        // A float workspace needs its own float window rule. With the rule,
        // Hyprland floats a new window when it maps and uses its own floating
        // placement (preferred size, centered). Without the rule, the window
        // maps tiled and the later float toggle keeps a wrong geometry.
        var buffer: [768]u8 = undefined;
        const lua = std.fmt.bufPrint(
            &buffer,
            "hl.workspace_rule({{ workspace = '{d}', layout = '{s}' }}); " ++
                "CalicoWsFloat = CalicoWsFloat or {{}}; " ++
                "if CalicoWsFloat[{d}] == nil and {} then CalicoWsFloat[{d}] = " ++
                "hl.window_rule({{ name = 'calico-floating-ws-{d}', " ++
                "match = {{ workspace = '{d}' }}, float = true }}) end; " ++
                "if CalicoWsFloat[{d}] ~= nil then CalicoWsFloat[{d}]:set_enabled({}) end",
            .{ ws_id, layout_name, ws_id, is_float, ws_id, ws_id, ws_id, ws_id, ws_id, is_float },
        ) catch return;
        h.eval(lua);
        for (h.head.snapshot.clients) |cl| {
            if (cl.workspace.id != ws_id or cl.fullscreen != 0 or cl.floating == is_float) continue;
            if (isShellFloatWindow(cl.class) or isDropWindow(cl.initialClass)) continue;
            h.setWindowFloat(cl.address, is_float);
        }
    }

    /// Fit a new floating window into the work area of its monitor.
    /// Some apps ask for the full monitor size (or more). Hyprland then
    /// places the window under the bar or off the screen. When the window is
    /// larger than the work area (monitor minus reserved areas and gaps_out),
    /// this sets it to 85% of the work area and centers it.
    /// The client can set its size again shortly after the map and undo an
    /// early fit. For this reason the check runs now and again after 150,
    /// 400 and 1000 ms. A window that fits already is not changed.
    /// The result is a Lua chunk. Null when the buffer is too small.
    pub fn fitFloatingLua(buffer: []u8, address: []const u8) ?[]const u8 {
        return std.fmt.bufPrint(buffer,
            \\local A = "address:{s}"
            \\local function fit()
            \\  local w = hl.get_window(A)
            \\  if not (w and w.floating and w.monitor) then return end
            \\  local m = w.monitor
            \\  local sc = (m.scale and m.scale > 0) and m.scale or 1
            \\  local r = m.reserved or {{}}
            \\  local g = hl.get_config("general.gaps_out")
            \\
        ++ "  if type(g) ~= \"table\" then g = {{ top = g or 0, bottom = g or 0, left = g or " ++
            "0, right = g or 0 }} end\n" ++
            "  local aw = m.width / sc - (r.left or 0) - (r.right or 0) - (g.left or 0) - " ++
            "(g.right or 0)\n" ++
            "  local ah = m.height / sc - (r.top or 0) - (r.bottom or 0) - (g.top or 0) - " ++
            "(g.bottom or 0)\n" ++
            \\  if aw > 0 and ah > 0 and (w.size.x > aw or w.size.y > ah) then
            \\    local nw = math.floor(math.min(w.size.x, aw * 0.85))
            \\    local nh = math.floor(math.min(w.size.y, ah * 0.85))
            \\    hl.dispatch(hl.dsp.window.resize({{ x = nw, y = nh, window = A }}))
            \\    hl.dispatch(hl.dsp.window.center({{ window = A }}))
            \\  end
            \\end
            \\fit()
            \\
        ++ "for _, t in ipairs({{ 150, 400, 1000 }}) do hl.timer(fit, {{ timeout = t, type = " ++
            "\"oneshot\" }}) end", .{address}) catch null;
    }

    test "fitFloatingLua targets the window and schedules the delayed checks" {
        var buffer: [1536]u8 = undefined;
        const lua = fitFloatingLua(&buffer, "0x55aa").?;
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, lua, "address:0x55aa"));
        try std.testing.expect(std.mem.indexOf(
            u8,
            lua,
            "hl.timer(fit, { timeout = t, type = \"oneshot\" })",
        ) != null);
        try std.testing.expect(std.mem.indexOf(u8, lua, "m.reserved or {}") != null);
    }

    /// Focus a window that an applet launched. Hyprland moves the pointer
    /// to the window center when cursor.no_warps is false. The window can
    /// still animate in at this time, so a timer focuses it again after the
    /// open animation, but only when it still has the focus.
    /// The result is a Lua chunk. Null when the buffer is too small.
    pub fn focusLaunchedLua(buffer: []u8, address: []const u8) ?[]const u8 {
        return std.fmt.bufPrint(buffer,
            \\local A = "address:{s}"
            \\hl.dispatch(hl.dsp.focus({{ window = A }}))
            \\hl.timer(function()
            \\  local w = hl.get_window(A)
            \\  if w and w == hl.get_active_window() then
            \\    hl.dispatch(hl.dsp.focus({{ window = A }}))
            \\  end
            \\end, {{ timeout = 350, type = "oneshot" }})
        , .{address}) catch null;
    }

    test "focusLaunchedLua focuses now and again after the open animation" {
        var buffer: [512]u8 = undefined;
        const lua = focusLaunchedLua(&buffer, "0x55aa").?;
        try std.testing.expect(std.mem.startsWith(u8, lua, "local A = \"address:0x55aa\""));
        const focus_call = "hl.dsp.focus({ window = A })";
        try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, lua, focus_call));
        try std.testing.expect(std.mem.indexOf(u8, lua, "w == hl.get_active_window()") != null);
        var small: [16]u8 = undefined;
        try std.testing.expect(focusLaunchedLua(&small, "0x55aa") == null);
    }

    /// True for the dropdown window of a plugin applet (class "calico.drop.<id>").
    pub fn isDropWindow(class: []const u8) bool {
        return std.mem.startsWith(u8, class, "calico.drop.");
    }

    /// True for the small windows of the shell itself: the settings window
    /// and the task manager. Their own float rules apply in every layout
    /// mode; the tile/float sweep of a mode change never touches them.
    pub fn isShellFloatWindow(class: []const u8) bool {
        return std.mem.eql(u8, class, "com.calico.Settings") or
            std.mem.eql(u8, class, "com.calico.Taskmgr") or
            isDropWindow(class);
    }

    fn recordOpened(h: *Hypr, payload: []const u8) void {
        if (h.head.opened_n >= h.head.opened.len) return;
        var parts = std.mem.splitScalar(u8, payload, ',');
        const raw_addr = parts.next() orelse return;
        const ws_name = parts.next() orelse return;
        const ws_id = std.fmt.parseInt(i64, ws_name, 10) catch return;
        if (ws_id < 1 or ws_id > 16 or raw_addr.len == 0) return;
        // Plugin dropdown windows and the small windows of the shell keep
        // their own float rule. The layout mode of the workspace does not
        // apply to them.
        {
            const class = parts.next() orelse "";
            if (isDropWindow(class) or std.mem.eql(u8, class, "com.calico.Taskmgr")) return;
        }
        var slot: api.OpenedWindow = .{ .ws_id = ws_id };
        const formatted = if (std.ascii.startsWithIgnoreCase(raw_addr, "0x"))
            std.fmt.bufPrint(&slot.addr, "{s}", .{raw_addr}) catch return
        else
            std.fmt.bufPrint(&slot.addr, "0x{s}", .{raw_addr}) catch return;
        slot.addr_len = @intCast(formatted.len);
        h.head.opened[h.head.opened_n] = slot;
        h.head.opened_n += 1;
    }

    /// Apply tile / scroll / float layout mode live (NEVER hyprctl reload).
    pub fn setLayoutMode(h: *Hypr, mode: config.LayoutMode, hcfg: config.Config.Hyprland) void {
        const is_float = mode == .float;
        const layout_name: []const u8 = switch (mode) {
            .scroll => "scrolling",
            .tile, .float => @tagName(hcfg.tile_layout),
        };
        var buffer: [1024]u8 = undefined;
        const lua = std.fmt.bufPrint(
            &buffer,
            "hl.config({{ general = {{ layout = '{s}' }}, scrolling = {{ column_width = {d:.2}, " ++
                "follow_focus = {d}, fullscreen_on_one_column = {} }} }}); " ++
                "if calicoFloatingRule == nil then calicoFloatingRule = hl.window_rule({{ name " ++
                "= 'calico-floating-desktop', match = {{ class = '.*' }}, float = true }}) " ++
                "end; " ++
                "calicoFloatingRule:set_enabled({}); " ++
                "if hl.plugin and hl.plugin.hyprbars then " ++
                "hl.config({{ plugin = {{ hyprbars = {{ enabled = {} }} }} }}) end",
            .{
                layout_name,
                hcfg.scroll_column_width,
                hcfg.scroll_follow_focus,
                hcfg.scroll_single_full,
                is_float,
                is_float,
            },
        ) catch return;
        h.eval(lua);
        for (h.head.snapshot.clients) |cl| {
            if (cl.workspace.id <= 0 or cl.fullscreen != 0 or cl.floating == is_float) continue;
            if (isShellFloatWindow(cl.class) or isDropWindow(cl.initialClass)) continue;
            h.setWindowFloat(cl.address, is_float);
        }
    }

    fn updateTitle(h: *Hypr, payload: []const u8) bool {
        const comma = std.mem.indexOfScalar(u8, payload, ',') orelse return false;
        const raw_addr = payload[0..comma];
        const new_title = payload[comma + 1 ..];
        for (h.head.snapshot.clients) |*cl| {
            if (!addrEql(cl.address, raw_addr)) continue;
            if (std.mem.eql(u8, cl.title, new_title)) return true;
            if (h.title_updates >= 64) return false;
            cl.title = if (new_title.len == 0)
                ""
            else
                (h.arenas[h.current].allocator().dupe(u8, new_title) catch return false);
            h.title_updates += 1;
            h.head.title_changed = true;
            return true;
        }
        return false;
    }

    /// "activewindow>>CLASS,TITLE": keep the class of the focused window.
    pub fn applyActiveWindow(h: *Hypr, payload: []const u8) void {
        const comma = std.mem.indexOfScalar(u8, payload, ',') orelse payload.len;
        h.head.focus_class.set(payload[0..comma]);
        h.head.focus_changed = true;
    }

    /// "activewindowv2>>ADDRESS": move the focus and the focus history in the
    /// snapshot, as Hyprland does. False: the snapshot does not have the window.
    fn applyFocus(h: *Hypr, addr: []const u8) bool {
        const top: ?*Client = for (h.head.snapshot.clients) |*cl| {
            if (addrEql(cl.address, addr)) break cl;
        } else null;
        if (top == null and addr.len > 0) return false;
        const old = if (top) |t| t.focusHistoryID else 0;
        for (h.head.snapshot.clients) |*cl|
            cl.focusHistoryID += @intFromBool(cl.focusHistoryID < old);
        if (top) |t| t.focusHistoryID = 0;
        const active = if (top) |t| t.address else "";
        if (!std.mem.eql(u8, active, h.head.snapshot.active)) h.head.changed = true;
        h.head.snapshot.active = active;
        return true;
    }

    pub fn applyImeCursorEvent(h: *Hypr, payload: []const u8) bool {
        var p = parseImeCursor(payload) orelse return false;
        p.seq = h.head.ime_cursor.seq +% 1;
        p.changed = true;
        h.head.ime_cursor = p;
        return true;
    }

    /// Query the text-input cursor box of Hyprland (`imecursor`). The reply has the layout
    /// of the "imecursor" event. An unpatched Hyprland sends an error text: no change.
    pub fn queryCaret(h: *Hypr) void {
        var reply: [512]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&reply);
        const raw = request(fba.allocator(), h.path(), .{ "imecursor", "" }) catch return;
        _ = h.applyImeCursorEvent(raw);
    }

    /// The XKB layout list of the main keyboard (for example "us,de"), from
    /// "j/devices". Empty when Hyprland does not answer.
    pub fn keyboardLayouts(h: *const Hypr, out: *config.FixedText(64)) void {
        out.set("");
        if (!h.head.available or h.request_len == 0) return;
        var arena: std.heap.ArenaAllocator = .init(h.gpa);
        defer arena.deinit();
        const raw = request(arena.allocator(), h.path(), .{ "j/devices", "" }) catch return;
        out.set(layoutsOf(raw));
    }
};

fn parseImeCursor(payload: []const u8) ?api.ImeCursor {
    var parts = std.mem.splitScalar(u8, std.mem.trim(u8, payload, " \t\r"), ',');
    const state_str = parts.next() orelse return null;
    const x_str = parts.next() orelse return null;
    const y_str = parts.next() orelse return null;
    const w_str = parts.next() orelse return null;
    const h_str = parts.next() orelse return null;
    const state = std.fmt.parseInt(u8, state_str, 10) catch return null;
    if (state > 2) return null;
    const x = std.fmt.parseInt(i32, x_str, 10) catch return null;
    const y = std.fmt.parseInt(i32, y_str, 10) catch return null;
    const w = @max(0, std.fmt.parseInt(i32, w_str, 10) catch return null);
    const h = @max(0, std.fmt.parseInt(i32, h_str, 10) catch return null);
    if (state == 0) return .{ .valid = false };
    return .{ .valid = true, .exact = state == 1, .x = x, .y = y, .w = w, .h = h };
}

fn stripHex(s: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, s, "0x") or std.mem.startsWith(u8, s, "0X")) s[2..] else s;
}

fn addrEql(a: []const u8, b: []const u8) bool {
    const sa = stripHex(a);
    const sb = stripHex(b);
    return sa.len > 0 and std.ascii.eqlIgnoreCase(sa, sb);
}

/// Build the Hyprland request socket path from XDG_RUNTIME_DIR and
/// HYPRLAND_INSTANCE_SIGNATURE (usable from calico-shell settings without a Loop).
pub fn socketPath(buffer: []u8, runtime: []const u8, signature: []const u8) ?[]const u8 {
    if (signature.len == 0 or std.mem.indexOfScalar(u8, signature, '/') != null) return null;
    const sock_fmt = "{s}/hypr/{s}/.socket.sock";
    return std.fmt.bufPrint(buffer, sock_fmt, .{ runtime, signature }) catch null;
}

/// The "layout" value of the keyboard with "main": true (else the first one).
pub fn layoutsOf(raw: []const u8) []const u8 {
    const key = "\"layout\": \"";
    var best: []const u8 = "";
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, raw, at, key)) |i| {
        const start = i + key.len;
        const end = std.mem.indexOfScalarPos(u8, raw, start, '"') orelse break;
        const obj_end = std.mem.indexOfScalarPos(u8, raw, end, '}') orelse raw.len;
        const is_main = std.mem.indexOf(u8, raw[end..obj_end], "\"main\": true") != null;
        if (best.len == 0 or is_main) best = raw[start..end];
        if (is_main) break;
        at = end;
    }
    return best;
}

test "layoutsOf takes the main keyboard" {
    const raw =
        \\{"keyboards": [{"name": "a", "layout": "de", "main": false},
        \\{"name": "b", "layout": "us,cn", "active_layout_index": 0, "main": true}]}
    ;
    try std.testing.expectEqualStrings("us,cn", layoutsOf(raw));
    try std.testing.expectEqualStrings("", layoutsOf("{}"));
}

/// Focus the window with the application ID `app_id`, on a Hyprland socket path.
/// A program without a Hypr value (calico-shell settings) uses this verb.
pub fn focusByAppId(sock_path: []const u8, app_id: []const u8) void {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.writeAll("hl.dispatch(hl.dsp.focus({ window = 'class:^") catch return;
    for (app_id) |*ch| {
        // The class is a regular expression. A dot of the ID is a literal dot.
        w.writeAll(if (ch.* == '.') "\\\\." else ch[0..1]) catch return;
    }
    w.writeAll("$' }))") catch return;
    _ = evalSocket(std.heap.page_allocator, sock_path, w.buffered());
}

/// Evaluate a Lua chunk directly on a Hyprland socket path.
pub fn evalSocket(_: std.mem.Allocator, sock_path: []const u8, lua: []const u8) bool {
    var reply: [512]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&reply);
    return if (request(fba.allocator(), sock_path, .{ "eval ", lua })) |_| true else |_| false;
}

/// Query monitors from a Hyprland socket path (allocated in arena a).
pub fn queryMonitors(a: std.mem.Allocator, sock_path: []const u8) []const Monitor {
    const raw = request(a, sock_path, .{ "j/monitors", "" }) catch return &.{};
    return std.json.parseFromSliceLeaky([]const Monitor, a, raw, borrow) catch &.{};
}

/// Query the open windows from a Hyprland socket path.
pub fn queryClients(a: std.mem.Allocator, sock_path: []const u8) []const Client {
    const raw = request(a, sock_path, .{ "j/clients", "" }) catch return &.{};
    return std.json.parseFromSliceLeaky([]const Client, a, raw, borrow) catch &.{};
}

/// Query all monitors (including disabled ones) from a Hyprland socket path.
pub fn queryMonitorsAll(a: std.mem.Allocator, sock_path: []const u8) []const Monitor {
    const raw = request(a, sock_path, .{ "j/monitors all", "" }) catch return &.{};
    return std.json.parseFromSliceLeaky([]const Monitor, a, raw, borrow) catch &.{};
}

fn onEvents(context: *anyopaque, _: u32) void {
    const h: *Hypr = @ptrCast(@alignCast(context));
    var lines: sock.Lines = .{ .fd = h.events_fd, .gpa = h.gpa, .line = &h.line };
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "windowtitlev2>>")) {
            if (!h.updateTitle(line["windowtitlev2>>".len..])) h.head.stale = true;
        } else if (std.mem.startsWith(u8, line, "activewindowv2>>")) {
            if (!h.applyFocus(line["activewindowv2>>".len..])) h.head.stale = true;
        } else if (std.mem.startsWith(u8, line, "activewindow>>")) {
            h.applyActiveWindow(line["activewindow>>".len..]);
        } else if (std.mem.startsWith(u8, line, "imecursor>>")) {
            _ = h.applyImeCursorEvent(line["imecursor>>".len..]);
        } else if (std.mem.startsWith(u8, line, "openwindow>>")) {
            h.recordOpened(line["openwindow>>".len..]);
            h.head.stale = true;
        } else if (relevant(line)) |monitors| {
            h.head.stale = true;
            h.stale_monitors = h.stale_monitors or monitors;
        }
    }
    if (!lines.closed) return;
    _ = linux.close(h.events_fd);
    h.events_fd = -1;
    h.head.available = false;
}

fn relevant(line: []const u8) ?bool {
    const sep = std.mem.indexOf(u8, line, ">>") orelse return null;
    const name = line[0..sep];
    const names = [_][]const u8{
        "openwindow",         "closewindow",     "movewindowv2",      "windowtitlev2",
        "workspacev2",        "focusedmonv2",    "createworkspacev2", "destroyworkspacev2",
        "changefloatingmode", "activespecialv2", "monitoraddedv2",    "monitorremovedv2",
        "renameworkspace",    "fullscreen",      "minimized",
    };
    for (names, 0..) |n, i| if (std.mem.eql(u8, name, n)) return i >= 4;
    return null;
}

test "relevant events" {
    try std.testing.expectEqual(@as(?bool, true), relevant("workspacev2>>2,2"));
    try std.testing.expectEqual(@as(?bool, true), relevant("monitoraddedv2>>1,DP-2,desc"));
    try std.testing.expectEqual(@as(?bool, false), relevant("openwindow>>55d161e7b0,1,kitty,zsh"));
    try std.testing.expectEqual(@as(?bool, false), relevant("closewindow>>55d161e7b0"));
    try std.testing.expectEqual(@as(?bool, false), relevant("movewindowv2>>55d161e7b0,2,2"));
    try std.testing.expectEqual(@as(?bool, null), relevant("activewindowv2>>55d161e7b0"));
    try std.testing.expectEqual(@as(?bool, null), relevant("activelayout>>kb,us"));
    try std.testing.expectEqual(@as(?bool, null), relevant("garbage"));
}

test "parse clients" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const body =
        \\[{"address": "0x55", "mapped": true, "hidden": false, "at": [0, 0],
        \\  "workspace": {"id": 2, "name": "2"},
        \\  "floating": false, "monitor": 0, "class": "kitty", "title": "zsh",
        \\  "pid": 9, "focusHistoryID": 0}]
    ;
    const opts: std.json.ParseOptions = .{ .ignore_unknown_fields = true };
    const list = try std.json.parseFromSliceLeaky([]Client, arena.allocator(), body, opts);
    try std.testing.expectEqual(@as(i64, 2), list[0].workspace.id);
    try std.testing.expectEqualStrings("kitty", list[0].class);
}

test "windowtitlev2 updates client title without full refresh" {
    var head: api.Header = .{ .stale = false };
    var h: Hypr = .{
        .gpa = std.testing.allocator,
        .arenas = @splat(.init(std.testing.allocator)),
        .head = &head,
    };
    defer h.deinit();
    var clients = [_]Client{.{ .address = "0x55d161e7b0", .class = "kitty", .title = "zsh" }};
    h.head.snapshot.clients = &clients;
    try std.testing.expect(h.updateTitle("55d161e7b0,vim, main.zig"));
    try std.testing.expectEqualStrings("vim, main.zig", h.head.snapshot.clients[0].title);
    try std.testing.expect(h.head.title_changed);
    try std.testing.expectEqual(@as(u8, 1), h.title_updates);
    try std.testing.expect(!h.head.stale);
    try std.testing.expect(!h.updateTitle("deadbeef,other"));
}

test "imecursor>> event parsing updates caret without triggering stale refresh" {
    var head: api.Header = .{ .stale = false };
    var h: Hypr = .{
        .gpa = std.testing.allocator,
        .arenas = @splat(.init(std.testing.allocator)),
        .head = &head,
    };
    defer h.deinit();

    try std.testing.expect(h.applyImeCursorEvent("1,640,420,2,18"));
    try std.testing.expect(h.head.ime_cursor.valid);
    try std.testing.expect(h.head.ime_cursor.exact);
    try std.testing.expectEqual(@as(i32, 640), h.head.ime_cursor.x);
    try std.testing.expectEqual(@as(i32, 420), h.head.ime_cursor.y);
    try std.testing.expectEqual(@as(i32, 2), h.head.ime_cursor.w);
    try std.testing.expectEqual(@as(i32, 18), h.head.ime_cursor.h);
    try std.testing.expect(h.head.ime_cursor.changed);
    try std.testing.expect(!h.head.stale);

    // Fallback surface box (state = 2 -> exact = false)
    try std.testing.expect(h.applyImeCursorEvent("2,100,200,800,600,DP-1"));
    try std.testing.expect(h.head.ime_cursor.valid);
    try std.testing.expect(!h.head.ime_cursor.exact);
    try std.testing.expectEqual(@as(i32, 800), h.head.ime_cursor.w);

    // Deactivated (state = 0 -> valid = false)
    try std.testing.expect(h.applyImeCursorEvent("0,0,0,0,0"));
    try std.testing.expect(!h.head.ime_cursor.valid);
    try std.testing.expect(!h.head.ime_cursor.exact);

    // Malformed payloads are ignored cleanly
    try std.testing.expect(!h.applyImeCursorEvent("9,1,2,3,4"));
    try std.testing.expect(!h.applyImeCursorEvent("1,2,3"));
    try std.testing.expect(!h.applyImeCursorEvent("bad,1,2,3,4"));
}

test "dropdown windows skip the workspace layout mode" {
    var head: api.Header = .{};
    var h: Hypr = undefined;
    h.head = &head;
    h.recordOpened("55c94f4657b0,1,calico.drop.qqtui,QQ");
    try std.testing.expectEqual(0, h.head.opened_n);
    h.recordOpened("55c94f4657b0,1,kitty,shell");
    try std.testing.expectEqual(1, h.head.opened_n);
    try std.testing.expect(Hypr.isDropWindow("calico.drop.demo"));
    try std.testing.expect(!Hypr.isDropWindow("calico-drop-qqtui"));
}

test "activewindow event keeps the class of the focused window" {
    var head: api.Header = .{ .stale = false };
    var h: Hypr = .{
        .gpa = std.testing.allocator,
        .arenas = @splat(.init(std.testing.allocator)),
        .head = &head,
    };
    defer h.deinit();
    h.applyActiveWindow("org.telegram.desktop,Chat, with a comma");
    try std.testing.expectEqualStrings("org.telegram.desktop", h.head.focus_class.slice());
    try std.testing.expect(h.head.focus_changed);
    h.applyActiveWindow(",");
    try std.testing.expectEqual(@as(u16, 0), h.head.focus_class.len);
    try std.testing.expect(!h.head.stale);
}
