# Compositor Driver Plugin SDK

To integrate another Wayland compositor (such as Sway, River, or Labwc), create a native Zig driver module under `plugins/<id>/`. Drivers interact with the shell exclusively through `const sdk = @import("shell").sdk;` — neither the shell nor the settings app imports driver internals directly.

See [`compositors.md`](compositors.md) for measured performance baselines and [`plugins.md`](plugins.md) for how `kind = "compositor"` plugins are toggled at runtime.

## Architectural & Resource Rules

- **Zero Extra Threads, Zero Polling**: Register the compositor IPC socket or Wayland fd on the shell's main `epoll` loop (`loop.add(fd, ...)`), or reuse `sdk.host.display` (`wl_display`) and `sdk.host.bus` (Session D-Bus). Avoid spawning extra threads, periodic polling timers, or busy reconnect loops.
- **Repeatable Lifecycle**: Users can toggle compositor plugins live (`calicoctl plugins disable/enable <id>`), so `start()` and `deinit()` must cleanly support repeated init/teardown cycles without leaking descriptors or memory.

## Core Contract (`plugins/<id>/driver.zig`)

1. **Required Exports**:
   - `pub const Driver = ...;`
   - `pub fn start(self: *Driver, head: *sdk.Header, gpa: std.mem.Allocator, loop: *sdk.loop_mod.Loop) void` — read environment, connect to compositor, set `head.available = true`, and populate the initial snapshot.
   - `pub fn deinit(self: *Driver) void` — detach fds, close connections, and free memory.
2. **Writing Shared State (`sdk.Header`)**:
   - `head.snapshot`: `workspaces`, `monitors`, `clients`, `active` (opaque window `address` string, max 32 bytes), `serial`. Minimized windows use workspace name `sdk.minimized_ws` (`"special:minimized"`); other special workspaces use prefix `sdk.special_ws` (`"special:"`).
   - Change flags: `head.changed`, `head.title_changed`, `head.focus_changed`, `head.focus_class`, `head.opened`, `head.ime_cursor`.
   - **Optional Live Thumbnails**: Implement `pub fn toplevelHandle(self: *Driver, address: []const u8) ?*sdk.ToplevelHandle` to hook into the shell's `ext-image-copy-capture-v1` window thumbnail pipeline.
3. **Action Verbs (`sdk.Verb`)**: Implement only the `pub fn` methods your compositor supports (missing verbs safely no-op; every verb returns `void` except `overviewActive`, which returns `bool`):

| Category | `sdk.Verb` Methods |
|---|---|
| **Windows** | `refresh()`, `focusWindow(addr)`, `closeWindow(addr)`, `moveWindow(addr, ws_name)`, `setMinimized(addr, on, ws_id)`, `toggleMaximize(addr)`, `toggleFloat()`, `moveInstant(addr, on, ws_id, animations)`, `placeFloating(app_id, rect, edge)`, `onOpened(mode, ws_modes, launched)` |
| **Workspaces & Layouts** | `focusWorkspace(id)`, `showDesktop(ws_id, on, windows)`, `closeWorkspace(id, dest)`, `reserve(moves)`, `setLayoutMode(mode, hcfg)`, `setWorkspaceLayout(ws_id, mode, hcfg)` |
| **Overview, Input & Session** | `overviewActive() bool`, `overviewToggle()`, `queryCaret()`, `keyboardLayouts(out)`, `setCursor(theme, size)`, `applyConfig(cfg, force)`, `exit()` |

4. **Optional Settings & Window Rules Hooks**:
   - Export `pub const rules` (`file_name`, `caps: sdk.RuleCaps`, `render(list, writer)`) to enable the graphical **Window Rules** page in Settings.
   - Export `pub const settings` (using `@import("shell").settings`) with optional `start`, `refresh`, `apply`, `rulesWritten`, `monitors`, `clients`, `drawExtra`, and `keys` / `drawShortcuts`. If `monitors` is omitted while `caps.outputs_config = true`, Settings automatically falls back to generic `wlr-output-management` display configuration.

## 5-Step Checklist to Add a New Compositor

1. Create `plugins/<id>/plugin.toml` (`kind = "compositor"`, `compositor.driver = "<id>"`) and `plugins/<id>/driver.zig`.
2. Register `<id>` in `shell/src/compositor/api.zig`: `DriverId`, `Module()`, `detect()` (environment detection), and `caps()` (declaring `Caps` and supported `AppearanceKeys` so Settings hides unsupported controls automatically).
3. Add `<id>` to `Driver` (and any compositor-specific Wayland protocol XMLs) in `shell/build.zig` (supports selective builds via `-Dcompositors=<id>`).
4. Run `zig build test` — comptime tests in `api.zig` automatically verify `start`/`deinit` and all `Verb` return types.
5. Reference existing drivers: [`plugins/niri/`](../plugins/niri/), [`plugins/cosmic/`](../plugins/cosmic/), [`plugins/umbriel/`](../plugins/umbriel/), and [`docs/compositors.md`](compositors.md).
