# Compositors

This document records the measured numbers for the compositor driver work.
Each later stage adds its driver section below the baseline.
The text uses a Simplified Technical English style. No formal ASD-STE100 check was done.

## Baseline

- Date: 2026-12-08.
- Commit: `18404bc` on branch `plugin-management`. The tree had uncommitted changes.
- Binary: release build (`-Doptimize=ReleaseFast`) of `calico-shell`. Stage 0 did not rebuild it.
- Binary SHA-256: `7955edb42a676930e10d0147caacabcadd23fdb753c9b8afb5379634d5951136`.
- Compositor: Hyprland 0.57.2 (private headless session of `tools/harness.sh`).
- Tools: strace 7.3, Linux 7.3.6.

### Numbers

The unit of memory is KiB. "Run 2" is a second run of `measure.sh` on the same binary.

| Gate | Metric | Source | Baseline |
|---|---|---|---|
| G1 | Threads of the shell process | `measure.sh`, all samples | 7 |
| G1 | Threads of the process tree | `soak.sh` `samples.csv` | 10 (min 10, max 10) |
| G2 | Timer fds at idle | host fd sample (see Methods) | 49 timerfd of 79 fds |
| G3, G5 | Fds of the shell process at idle | host fd sample, 25 samples in 133 s | 79 (constant) |
| G3 | Fds of the process tree in the soak | `soak.sh` `samples.csv` | min 84, avg 87.3, max 90 |
| G4 | Resident child processes | not measured | - |
| G5 | PSS, `idle-95s` | `measure.sh` | 6 903 (run 2: 6 933) |
| G5 | RSS, `idle-95s` | `measure.sh` | 7 876 (run 2: 7 884) |
| G5 | PSS / RSS, `after-input` (highest sample) | `measure.sh` | 8 117 / 11 032 (run 2: 8 143 / 11 104) |
| G5 | VRAM, start / after trim | `measure.sh` | 92 976 / 91 824 |
| G5 | Context switches in 60 s idle | `measure.sh` `wakeups` line | 182 (run 2: 201) |
| G6 | Soak result line | `soak.sh`, 5 minutes, 28 cycles | `RESULT FAIL` (see the note) |
| G6 | Soak PSS min / avg / max | `summary.txt` | 9 826 / 10 849 / 11 755 |
| G6 | Soak RSS min / avg / max | `summary.txt` | 11 892 / 13 981 / 14 980 |
| G6 | Soak VRAM min / avg / max | `summary.txt` | 101 944 / 123 280 / 167 428 |
| G7 | Size of `calico-shell` | `stat -c %s` | 12 535 024 bytes |
| G7 | Size of `calicoctl` | `stat -c %s` | 4 122 560 bytes |
| G8 | Lint: first-party lines B | `zig build check` | 78 364 (`68500 -> 78364`) |
| G8 | Lint: first-party functions B | `zig build check` | 3 632 (`3067 -> 3632`) |
| G8 | Lint: Zig lines over 100 code points | `zig build check` | 23 |
| G8 | Lint: code files over 2000 lines | `zig build check` | 0 |
| R2, R5 | `connect()` calls in one `ws-check.sh` run | strace (see Methods) | 49 total |
| R2, R5 | `connect()` to Hyprland `.socket.sock` | strace | 18 |
| R2, R5 | `connect()` to Hyprland `.socket2.sock` | strace | 1 |

Notes:

- Soak: a 5-minute soak always prints `RESULT FAIL`. `soak.sh` line 141 needs a duration of 60 minutes or more for `RESULT PASS`. All three limits were met (PSS <= 15 625, RSS <= 16 384, VRAM <= 262 144). The shell was alive after 28 cycles and its exit code was 0. Stage 0 did not run a 65-minute soak.
- Lint: `zig build check` exits 1 at the baseline. Compare the printed B values, not the exit code. Stage 0 did not run the lint again. The numbers come from the run at the start of the work.
- `measure.sh` does not report an fd count. The fd number comes from the host fd sample.
- The context switch count changes from run to run (182 and 201). Compare with this spread in mind.

### Connections to Hyprland in `ws-check.sh`

The 18 `connect()` calls to `.socket.sock` occur at three times:

| Time after the first connect | Action | Calls |
|---|---|---|
| 0 s | Shell start | 5 |
| 2.6 s | Click on workspace 2 in the bar | 9 |
| 3.5 s | `hyprctl dispatch` focuses workspace 3 | 4 |

The other 31 calls are: 12 to `/var/run/nscd/socket` (ENOENT), 9 to the system D-Bus, 3 to the session D-Bus, 4 to PipeWire paths (ENOENT), 1 to `wayland-1`, 1 to `liuguang/control.sock` (ENOENT), 1 to `.socket2.sock`.
32 calls returned 0. 17 calls returned ENOENT.

### Check scripts

All eight scripts exit with code 0. The exit code does not show failed checks. Count the `PASS` and `FAIL` lines in `<out>/results.txt`.

| Script | Exit code | PASS | FAIL |
|---|---|---|---|
| `ctl-check.sh` | 0 | 66 | 1 |
| `desktop-check.sh` | 0 | 14 | 4 |
| `launcher-check.sh` | 0 | 24 | 11 |
| `lock-check.sh` | 0 | 41 | 0 |
| `lock-view-check.sh` | 0 | 37 | 0 |
| `settings-check.sh` | 0 | 19 | 2 |
| `switcher-check.sh` | 0 | 20 | 24 |
| `ws-check.sh` | 0 | 0 | 0 |

`ws-check.sh` prints no PASS or FAIL lines. Its output was: `before: 1`, `after click: 2`, `after hyprctl: 3`.

Checks that fail at the baseline (not fixed in stage 0):

- `ctl-check.sh`: config list has no unsupported value.
- `desktop-check.sh`: wallpaper tiles; wallpaper next changes the wallpaper; wallpaper setting written; double click opens the launcher.
- `launcher-check.sh`: frequent row from launcher.tsv; first frequent is the most launched; Right then Down selects the second column of the next row; search selects the first result; pinyin initials: zd finds COSMIC 终端; Enter launches the application; launch count is saved; launch closes the launcher; a click launches the cell; bar launcher button opens; bar launcher button closes.
- `settings-check.sh`: click wrote enabled = false; shell removed the dock after the click.
- `switcher-check.sh`: opens with the second card selected; desktop card is last; thumbnails are ready; next moves to card 2; prev wraps to the last card; prev moves back to card 1; commit focuses card 1 (); quick tap focuses the previous window (); three Alt+Tab presses move three steps; Alt+Shift+Tab steps back once; Alt release focuses card 2 (); minimized window is listed; restored window is on workspace 1; restored window is focused; one wheel step moves one card (to 2); the next wheel step moves one more (to 3); two wheel steps up move back to card 1; click on a back card focuses it (); grid style on request; hover selects card 2; click focuses card 2 (); prev opens with the desktop card; filter narrows matches; close-selected closes window and reflows.

### Commands

`<bin>` is the path of `calico-shell`. `<out>` is a new output directory. Run one script at a time.

```sh
# From the repository root:
shell/tools/measure.sh <bin> <out>
for n in ctl desktop launcher lock lock-view settings switcher ws; do
  shell/tools/$n-check.sh <bin> <out>/$n
done
# From shell/ (the flake is in shell/):
cd shell && SOAK_MIN=5 SOAK_PROBE=1 nix develop path:$PWD -c tools/soak.sh <bin> <out>
```

### Methods

Connect count. strace can trace the shell in the bwrap sandbox when strace starts the shell. Give `ws-check.sh` this wrapper as the binary. The wrapper must have the name `calico-shell`.

```sh
#!/usr/bin/env bash
REAL=<bin>
case " $* " in
  *" --trace "*) exec strace -f -ttt -e trace=connect -o <dir>/shell.strace "$REAL" "$@" ;;
  *) exec "$REAL" "$@" ;;
esac
```

```sh
shell/tools/ws-check.sh <wrapper dir>/calico-shell <out>
grep -c 'connect(' <dir>/shell.strace                # total
grep 'connect(' <dir>/shell.strace | grep -c -F '/.socket.sock"'   # Hyprland requests
```

The wrapper traces only the long-running shell process and its children. It does not trace the `calico-shell state` client call. `strace -c` is not used, because the harness stops the shell with a signal and the summary can be lost.

Host fd sample. Run `measure.sh`. At the same time, on the host, find the process whose `/proc/PID/exe` is `<bin>` and whose command line has `--trace`. Every 5 s, count the entries of `/proc/PID/fd` and `/proc/PID/task`.

## Driver contract

A driver is a Zig module that connects the shell to one compositor. The source
of a driver is in `plugins/<id>/`. The file `driver.zig` is the root of the
module. The SDK is in `shell/src/compositor/`. `api.zig` has the data types,
the capabilities, the verbs and the driver union. `sock.zig` has the socket
helpers. `hook.zig` writes the generated include file of a driver.

The SDK does not use the types of one driver. `Verb`, `Result`, `Monitor`,
`HardwareDetails`, `special_ws` and `minimized_ws` are declarations of
`api.zig`. The shell and the settings program import no driver module.

A new driver must supply these items:

1. `plugins/<id>/driver.zig` with `pub const Driver`. This is the driver type.
2. `Driver.start(*Driver, *api.Header, std.mem.Allocator, *api.loop_mod.Loop) void`.
   `start` reads the environment and connects to the compositor. It sets
   `Header.available`.
3. `Driver.deinit(*Driver) void`. `deinit` closes each descriptor and releases
   the memory.
4. One public method for each verb that the compositor supports. The method
   name is the name in `api.Verb`. The first parameter is `*Driver`. The result
   type is `api.Result(verb)`: `bool` for `overviewActive`, `void` for the
   other verbs.
5. One line in `Module` of `api.zig`, one line in `hasSource` of
   `shell/build.zig` and the row of the driver in `caps`.
6. `plugins/<id>/plugin.toml` with `kind = "compositor"` and
   `compositor.driver = "<id>"`.

A driver can also export `pub const settings` (see "Settings program").

These rules apply to each driver:

- One driver is active at a time. `Driver` in `api.zig` is a tagged union. The
  payload of the active driver is the only driver memory.
- The driver writes the shared state in `Header`: `snapshot`, `stale`,
  `changed`, `title_changed`, `focus_changed`, `focus_class`, `opened`,
  `ime_cursor` and `available`. The shell reads these fields directly.
- The shell sends a verb with `sh.comp.call(.verb, .{args})`. Without a driver,
  or when the driver has no method for the verb, nothing occurs. The result is
  then the zero value (`void` or `false`).
- The identifier of a window (`address`) is opaque text of 32 bytes at most.
  The shell compares it and gives it back to the driver. The shell does not
  parse it.
- A minimized window has the workspace name `api.minimized_ws`. A workspace
  that is not a normal workspace has a name that starts with `api.special_ws`.
  The driver writes these names in `Client.workspace.name`.
- The shell can call `start` and `deinit` more than one time in a session,
  because the user can change the plugin switch.
- A driver adds no thread, no periodic timer, no poll and no reconnect loop.

The verbs are:

- Windows: `refresh`, `focusWindow`, `closeWindow`, `moveWindow`,
  `setMinimized`, `toggleMaximize`, `toggleFloat`, `moveInstant`.
- Workspaces: `focusWorkspace`, `showDesktop`, `closeWorkspace`, `reserve`,
  `setLayoutMode`, `setWorkspaceLayout`.
- Other: `placeFloating`, `overviewActive`, `overviewToggle`, `queryCaret`,
  `keyboardLayouts`, `setCursor`, `applyConfig`, `exit`.
- Policy for a new window: `onOpened`.

The parameters of a verb are the parameters of the method of the Hyprland
driver (`plugins/hyprland/ipc.zig`). A test in `api.zig` compares the result
type of each driver method with `api.Result`. A test in
`plugins/hyprland/hypr_test.zig` makes sure that the Hyprland driver has each
verb.

## Driver build

`shell/build.zig` makes one module for each selected driver. The shell imports
this module as `compositor_<id>`. The driver imports the shell as `shell`. A
driver uses the shell only through `@import("shell").sdk`.

The build option `-Dcompositors` selects the drivers of the binary. The value
is a comma list of `hyprland`, `niri`, `cosmic` and `umbriel`. The default is
all drivers. An unknown name stops the build. All four drivers have
source (stage 7 added `niri`, stage 8 added `cosmic`, stage 9 added `umbriel`).

- The build scans the Hyprland protocols only when `hyprland` is selected.
  Then it reads `CALICO_HYPRLAND_PROTOCOLS`.
- `zig build test` runs the tests of a driver in a test program of that driver
  (`hyprland-test`).
- `zig build install` copies `plugins/<id>/plugin.toml` to
  `<prefix>/share/calico-shell/plugins/<id>/`. The shell scans this directory.
  It finds the directory from the path of its executable.
- The lint does not count the code in `plugins/`. The resource gates apply to
  this code.

A build without `hyprland` compiles and passes the tests:
`zig build -Dcompositors=niri` and `zig build test -Dcompositors=niri`. That
binary has no driver. Each verb does nothing.

Two package expressions build the shell. The source of each one has `shell/`
and `plugins/`.

- `nix/calico-shell.nix`: the package of the repository flake
  (`pkgs.calico-shell`).
- `shell/flake.nix`: `packages.default`. Use the flake reference
  `path:<repository>?dir=shell`. The reference `path:<repository>/shell` holds
  `shell/` only. With that reference the package stops with a message. That
  reference is sufficient for `nix develop`.

## Driver selection

`detect()` in `api.zig` reads only the environment. It uses the first variable
that is set, in this sequence:

1. `HYPRLAND_INSTANCE_SIGNATURE`: `hyprland`.
2. `UMBRIEL_SOCKET`: `umbriel`.
3. `NIRI_SOCKET`: `niri`.
4. `XDG_CURRENT_DESKTOP` contains `COSMIC`: `cosmic`.

If no variable agrees, the result is `none` and the shell starts no driver.

A plugin is the switch for the driver (see "Contribution: compositor" in
`docs/plugins.md`). `services/compositor_provider.zig` selects the driver:

- An enabled plugin declares the detected driver: the shell starts the driver.
- A disabled plugin declares the detected driver: the shell starts no driver.
- No plugin declares the detected driver: the shell starts no driver.
- A plugin declares a different driver: the scan does not load the plugin.

The shell selects the driver at start. It selects the driver again after the
batch of events in which the plugins changed. If the selection changed, the
shell calls `deinit` on the old driver and `init` on the new driver.

The package installs the plugin of the Hyprland driver. This plugin is enabled
by default. A binary that has no `share/calico-shell/plugins/hyprland/` next to
it starts no driver. The package installs the plugins of the niri,
cosmic and umbriel drivers also (see the section of each driver).

`calicoctl state` prints the active driver and its capabilities in the fields
`driver=` and `caps=` of the `surfaces=` line.

## Capabilities

`caps(DriverId)` in `api.zig` is a table that the compiler evaluates. The
settings program has no driver. It reads `detect()` and `caps()`.

| Capability | Meaning | hyprland | niri | cosmic | umbriel |
|---|---|---|---|---|---|
| `ws_fixed` | Fixed numbered workspaces: names, a layout for each one, reserved workspaces | yes | no | no | no |
| `windows` | Window list, focus, close, move to a workspace | yes | yes | yes | yes |
| `minimize` | Minimize and restore | yes | no | yes | yes |
| `geometry` | Window position and size | yes | no | yes | yes |
| `layouts` | The shell selects the layout mode | yes | no | no | yes |
| `rules` | Window rules | yes | no | no | yes |
| `outputs_config` | Display configuration | yes | yes | yes | yes |
| `appearance` | The driver applies the gaps, borders, blur, animations and input settings | yes | yes | yes | yes |
| `overview` | `shell`, `native` or `none` | shell | native | none | native |

The `niri` column is for niri 26.04. The `umbriel` column is for umbriel 0.1.0.

## Settings program

The settings program has no driver instance. The file
`shell/src/settings/caps_gate.zig` is the capability gate. It reads `detect()`,
the plugin list and `caps()`. It selects the active driver with the rule of the
shell (see "Driver selection").

The settings program does not show a page or a group of rows that the
compositor does not support:

| Page or rows | Condition |
|---|---|
| Compositor page (page name `compositor`, alias `hyprland`) | `layouts`, `appearance`, `outputs_config` or the contribution `drawExtra` |
| Compositor page: layout rows | `layouts` |
| Compositor page: gaps, border, blur, shadow, animation and input rows | `appearance` |
| One row of the Compositor page or of the Glass card | `appearance_keys` contains the key of the row |
| Compositor page: display rows. Displays page | `outputs_config` |
| Workspaces page | `ws_fixed` |
| Workspaces page: layout rows | `layouts` |
| Shortcuts page | the contribution `drawShortcuts` |
| Open windows in the editor of the input method rules | `windows` |
| Window Rules page | `rules` and the declaration `rules.render` of the driver |
| Layout popup of the bar (rows below the title) | `layouts` |

`appearance_keys` is a set of `AppearanceKey` values in `caps()`.
Each key names one appearance row that the driver applies.
The settings program hides a row whose key is not in the set.
It hides a card when the card has no row left.
Hyprland has all keys.

The title of the compositor page is the `name` of the driver plugin.

When no driver is active, the sidebar does not show the Compositor,
Workspaces, Displays and Shortcuts pages. This occurs when the plugin of the
driver is off, and when the compositor has no driver in the binary. A request
for one of these pages opens the Appearance page at the start of the program.
The Plugins page stays. The user can set the plugin to on again there.

### Display configuration

The Displays page reads and changes the outputs of the compositor. It has two
paths:

- Hyprland: the driver contributes `monitors` and `apply`
  (`plugins/hyprland/settings_extra.zig`). The page saves the rules in
  `[hyprland] monitors`. The driver writes the rules to `hyprland.lua`.
- niri, cosmic and umbriel: these drivers have `outputs_config` and no
  contribution `monitors`. The settings program uses the shared client
  `shell/src/settings/wlr_outputs.zig`. The client uses the protocol
  wlr-output-management-unstable-v1 (`zwlr_output_manager_v1`, version 4 or
  lower). niri 26.04, cosmic-comp 1.12.0 and umbriel 0.1.0 advertise it.

The shared client works in this sequence:

1. It opens a new Wayland connection for each read and for each apply. It
   closes the connection before it returns. Only the settings program uses the
   client. The shell process does not use it.
2. It reads all heads up to the first `done` event: name, description, make,
   model, serial number, physical size, modes, current mode, position,
   transform, scale and the enabled state.
3. On Apply, it compares the page with the heads. When no head differs, it
   sends nothing.
4. It sends a configuration with all heads, because the protocol requires each
   head. A head that is not on the page keeps its state. It sends `test` first.
   It sends `apply` in a second configuration only when the test succeeds.
5. It selects the mode with the same size and the nearest refresh rate (less
   than 0.5 Hz difference). When no mode agrees, it sends a custom mode.

The client sets these fields: enabled, mode, position, scale and transform
(0, 90, 180 and 270 degrees). A flipped transform stays flipped when the
rotation does not change. The protocol has no request for mirror, bit depth,
color management, SDR and VRR. On this path, the page does not show the mirror
row and the color card.

On this path, the page shows the live state of the compositor. It does not show
the saved `[hyprland] monitors` rules. The compositor keeps its own output
configuration. The settings program does not apply the page again at the next
start of the compositor. A failed test or apply writes a warning to the log of
the settings program.

The Compositor page counts `outputs_config` only for a driver with the
contribution `monitors`. Limit: `pages_sys.zig` shows the display rows of
the Compositor page (global scale and VRR) for each driver with
`outputs_config`. Only the Hyprland driver applies these rows.

### Settings contributions

A driver can export `pub const settings` in `driver.zig`. Each declaration is
optional. The settings program calls a declaration by its name. The driver
gets the shell modules for this code from `@import("shell").settings`.

| Declaration | Use |
|---|---|
| `start(*App)` | The driver became active. Find the request address (`App.comp_sock`). |
| `refresh(*App)` | Read the state that the pages show. |
| `apply(*App)` | Apply the configuration to the compositor now. |
| `focusSelf(*App)` | Give the focus to the settings window. |
| `drawExtra(*App, *Form)` | Draw the rows that only this compositor has. The shell calls it at the end of the compositor page. |
| `control(*App, Control)` | A click on a control of these rows. |
| `monitors(Allocator, sock)` | All monitors as `[]const api.Monitor`. |
| `clients(Allocator, sock)` | The open windows as `[]const api.Client`. |
| `keys`, `drawShortcuts` | The Shortcuts page. |
| `rulesWritten(*App, path)` | The settings program wrote the rule file. Load it in the compositor now (see "Window rules"). |

The Hyprland driver has all declarations (`plugins/hyprland/settings_extra.zig`
and `settings_keys.zig`). Its extra rows are: tile algorithm, preserve split,
blur variant, genie effect, genie target, hymission, the Lua configuration
file and the startup hook.

Limits: the control identifiers and the texts of the Hyprland rows stay in the
shell (`settings/app.zig`, `locales/`). The `[hyprland]` section of
`shell.toml` and the `hypr.*` text keys keep their names.

## Window rules

The Window Rules page of the settings program edits a list of rules. A rule
matches a new window by its class and its title. A rule sets the layout, the
workspace, the size, the position, the opacity and the state of the window.

- The model is `shell/src/core/window_rules.zig` (`api.rules`). It has no
  compositor types. The list holds 32 rules at most.
- The settings program writes the rules to
  `$XDG_CONFIG_HOME/calico-shell/window-rules.toml`. The shell process does not
  read this file.
- A pattern is plain text. The character `*` matches any text. The driver
  changes the pattern into the syntax of its compositor.

One rule in `window-rules.toml`:

```toml
[[rule]]
class = "org.telegram.desktop"
title = "Media *"
place = "float"
workspace = "3"
width = 1280
height = 720
position = "center"
opacity = 90
pin = true
```

A field that is not in the file keeps its default value. The values of
`place` are `keep`, `float` and `tile`. The values of `position` are
`keep`, `center` and `at` (with `x` and `y`). The values of `state` are
`normal`, `maximize` and `fullscreen`.

### Renderer interface

A driver renders the rules in `plugins/<id>/rules.zig`. `driver.zig` exports
this file as `pub const rules`. The file has three declarations:

```zig
/// The rule fields that this compositor supports.
pub const caps: api.RuleCaps = .{ .place = true, .size = true };
/// The name of the rule file in $XDG_CONFIG_HOME/calico-shell/.
pub const file_name = "window-rules.kdl";
/// Write the full text of the rule file for the list.
pub fn render(list: []const api.rules.Rule, w: *std.Io.Writer) std.Io.Writer.Error!void
```

These rules apply:

- The page is shown when `caps(id).rules` is true and the driver has `render`.
  Set `.rules = true` in `caps` of `api.zig` when you add the renderer.
- The page shows the row of a field only when the field is true in
  `RuleCaps`. The fields are `title`, `place`, `workspace`, `size`, `position`,
  `center`, `opacity`, `maximize`, `fullscreen` and `pin`. A match by class is
  always available.
- `render` must skip a rule when `rule.valid()` is false. The text of a full
  list must fit in `api.rules.render_cap` bytes (64 KiB).
- `render` does not open a file or a socket. The settings program
  (`caps_gate.applyRules`) writes the text to `file_name` in one atomic step
  after each change of the list.
- Then the settings program calls the optional settings contribution
  `rulesWritten(*App, path: []const u8) bool`. The driver uses it to tell the
  compositor to load the file. A compositor that watches its configuration
  files does not need this contribution.
- The configuration that the driver generates must include the rule file.
  Thus the compositor loads the rules at its start without the shell.
- The renderer adds no thread, timer, descriptor or process to the shell
  (gates G1 to G4). It runs in the settings program only.

#### Window thumbnails

The window switcher shows a thumbnail of each window. The file
`shell/src/services/capture.zig` makes the thumbnails. It has two paths.

- Hyprland: the shell uses `hyprland-toplevel-export-v1`. The window handle
  is the low 32 bits of the Hyprland address. This path did not change.
- Other compositors: the shell uses `ext-image-copy-capture-v1` with
  `ext-foreign-toplevel-image-capture-source-v1`. These protocols need an
  `ext_foreign_toplevel_handle_v1` for the window.

A driver gives the handle through one optional method:

```zig
pub fn toplevelHandle(d: *Driver, address: []const u8) ?*api.ToplevelHandle
```

The shell calls it with `api.Header.toplevelHandle(address)`. A driver
without the method gives no handle. Then the window has no thumbnail and the
switcher shows the application icon.

- cosmic: the driver already binds `ext_foreign_toplevel_list_v1`. It returns
  the `ext` handle of the window.
- umbriel: the window id in the IPC is the `identifier` of the
  ext-foreign-toplevel handle. `plugins/umbriel/toplevels.zig` binds the list
  on the display of the shell and maps identifiers to handles.
- niri: the driver has no `toplevelHandle` method. Its windows get no
  thumbnail. This is not tested on niri.

The capture uses an shm buffer only. The shell creates the buffer after the
session sends `done`, then captures one frame. A failed or stopped session
keeps no thumbnail. The build includes the two protocols only when the cosmic
or umbriel driver is selected (`CALICO_EXT_CAPTURE`). The feature adds no
thread, timer or process. It uses the downscale worker that already exists.

Live check on Hyprland 0.57.2 (private headless session of
`tools/harness.sh`, release build with the default drivers, three weston
windows, `WAYLAND_DEBUG=client`):

- The switcher shows three window cards with `thumb=true`.
  `calico-shell switcher state` reports `captured=12 failed=0`.
- The protocol log has 12 `capture_toplevel` requests and 12 `ready`
  events on `hyprland_toplevel_export_frame_v1`. It has 0 `failed` events.
- The log has 0 `create_source` and 0 `create_session` requests. The shell
  binds the ext managers, but the Hyprland path runs first.

#### Popups without focus grab

On Hyprland, a popup, menu, launcher or clipboard surface uses
`hyprland-focus-grab-v1`. The compositor closes the surface when the user
clicks outside it. Other compositors do not have this protocol. Then
`FocusGrab` in `core/surface.zig` uses a fallback:

- `engage` records the surface as the newest grab (`Shell.grab_fallback`).
- A pointer press on another shell surface (desktop, dock, other popup) closes
  the grab. A press on a bar does not close it when `engage` included the bars.
- A keyboard leave from the grab surface closes the grab. A click on a client
  window moves the keyboard focus to the window, so this case closes the grab.
- The surface must use keyboard interactivity `on_demand` or `exclusive`.
  Without the keyboard focus, only a press on a shell surface closes it.

The fallback uses the pointer and keyboard events that the shell already
receives. It adds no thread, timer or descriptor.

Live check on Hyprland 0.57.2 (same session as the thumbnail check). Five
popup opens made five `create_grab` requests on
`hyprland_focus_grab_manager_v1`. Thus the shell used the focus grab, not
the fallback. The fallback starts only when the manager is absent.

- A click on the empty desktop closes the popup. Hyprland sends `cleared`.
- The popup stays open for 2 s without a click.
- A click inside the popup keeps it open, with and without client windows.
- A click on a client window closes the popup. Hyprland sends `cleared`.
  This is also true after a click inside the popup.
- A click on the bar closes the popup. The bar closes it, so no `cleared`
  event comes. The shell destroys the grab.
- At the end: 5 `create_grab`, 3 `cleared`, 5 `destroy`.

### Hyprland

`plugins/hyprland/rules.zig` renders one `hl.window_rule` call for each rule.
The file is `window-rules.lua`. The generated `hyprland.lua` loads it with
`pcall(dofile, ...)`. `rulesWritten` evaluates the file through the request
socket. The example rule gives this text:

```lua
CalicoRules[#CalicoRules + 1] = hl.window_rule({
    match = { class = "^org\\.telegram\\.desktop$", title = "^Media .*$", },
    float = true,
    workspace = "3",
    size = { 1280, 720 },
    center = true,
    opacity = "0.90",
    pin = true,
})
```

Hyprland keeps a rule until the next reload of its configuration. Thus the
file sets the rules of its last evaluation to disabled (`rule:set_enabled(false)`)
before it makes the new rules. The value `gen` is the hash of the rule text.
The file makes the rules again only when `gen` changed. The field names are
the names of Hyprland 0.57.2 (`WINDOW_RULE_EFFECT_DESCS`). The rules that the
shell uses for itself (`calicoFloatingRule`, `CalicoWsFloat`) are not in this
list.

## niri

The niri driver is in `plugins/niri/`. The driver is for niri 26.04.

- `driver.zig` is the root of the module `compositor_niri`.
- `ipc.zig` has the event stream, the model, the snapshot and the verbs.
- `plugin.toml` is the switch of the driver. It is enabled by default.
- `calico.kdl` is a sample of niri configuration for the shell. `niri validate`
  accepts it. The driver does not read it.

### Protocol

The socket is `$NIRI_SOCKET`. One request is one line of JSON text. One reply
is one line: `{"Ok":...}` or `{"Err":...}`. The request `"EventStream"` changes
the connection into an event stream. niri sends the full state first. Then it
sends one line for each change.

`shell/src/compositor/jsonl.zig` has the line framing (`open`, `request`,
`Reader`). It has no name of a compositor. A different driver can use it.

The framing was confirmed with `strace` on `niri msg` (2026-12-08). Each
action is one `sendto` of one line and one `recvfrom` of
`{"Ok":"Handled"}` and a newline.

### Model

- The driver holds one resident descriptor: the event stream.
- The driver applies each event to its model. It sends no request for the
  snapshot.
- `start` makes two connections: the event stream, and one short connection
  for the request `"Outputs"`. niri 26.04 sends no event for an output. The
  driver reads the outputs again only when a workspace names an output that
  the model does not have.
- `refresh` makes the snapshot rows from the model. Two arenas alternate. The
  rows of the snapshot before stay valid until the next `refresh`. Each reset
  keeps 64 KiB at most.
- The strings of the model are in a third arena. The driver moves them to a
  new arena when they use more than 64 KiB, or more than two times the bytes
  in use.
- An event that changes only a window title sets `title_changed`.
- When niri closes the socket, the driver closes the descriptor and sets
  `available` to false. It does not connect again. The shell continues.

### Snapshot

| Shell field | niri source |
|---|---|
| `Workspace.id` | `idx`: the position of the workspace on its output, from 1. It is not the `id` of niri. |
| `Workspace.monitor` | `output` |
| `Client.address` | The window `id` as decimal text |
| `Client.class` | `app_id` |
| `Client.floating` | `is_floating` |
| `Client.focusHistoryID` | The rank of `focus_timestamp` (0 is the most recent) |
| `Client.at`, `Client.size`, `Client.fullscreen` | None. The values stay 0. |
| `MonitorRow` | The reply to `"Outputs"`: logical position, mode size, refresh rate, scale, transform |

The workspaces of the focused output come first in the snapshot. A workspace
position occurs one time for each output. The session with two outputs was not
tested.

### Verbs

"Test program" means: the driver function ran against the live socket from a
test binary, because the shell has no caller that the sandbox can operate.

| Verb | niri request | Live result (2026-12-08) |
|---|---|---|
| `refresh` | None (the model) | Works |
| `focusWorkspace` | `{"Action":{"FocusWorkspace":{"reference":{"Index":N}}}}` | Works (click on the bar) |
| `focusWindow` | `{"Action":{"FocusWindow":{"id":N}}}` | Works (application icon of the bar, `calicoctl switcher next`) |
| `closeWindow` | `{"Action":{"CloseWindow":{"id":N}}}` | Works (window menu of the bar) |
| `moveWindow` | `{"Action":{"MoveWindowToWorkspace":{"window_id":N,"reference":{"Index":N},"focus":false}}}` | Works (window menu of the bar) |
| `toggleMaximize` | `{"Action":{"FullscreenWindow":{"id":N}}}` | Works (window menu of the bar). niri has no maximized state for one window. |
| `toggleFloat` | `{"Action":{"ToggleWindowFloating":{"id":null}}}` | Works (test program) |
| `overviewActive` | None (event `OverviewOpenedOrClosed`) | Works (the launcher does not open while the overview is open) |
| `overviewToggle` | `{"Action":{"ToggleOverview":{}}}` | Works (test program). The shell has no caller of this verb. |
| `keyboardLayouts` | None (event `KeyboardLayoutsChanged`) | Works (test program). The lock screen is the caller. It cannot start in the sandbox. |
| `exit` | `{"Action":{"Quit":{"skip_confirmation":true}}}` | Works (`calicoctl power logout`) |

The driver has no method for the other verbs. The shell call does nothing for
them. Their capabilities are `no` in the table of "Capabilities".

The held window switcher (Alt+Tab from a niri key binding) was not tested.

### Gate numbers of stage 7

The session was niri 26.04 nested in headless sway (2026-12-08). The binary
was a `ReleaseFast` build with `-Dcompositors=niri,hyprland`.

| Gate | Metric | Driver on | Driver off (plugin switch) |
|---|---|---|---|
| G1 | Threads of the shell | 7 | 7 |
| G1 | Thread `clone3` calls after 5 off and on cycles | 46 | 46 (before the cycles) |
| G2 | Timer descriptors | 45 | 45 |
| G3 | Descriptors | 72 | 71 |
| G3 | Sockets | 4 | 3 |
| G3 | Descriptors after 5 off and on cycles | 72 | - |

- `connect()` to the niri socket: 2 for each start of the driver, 1 for each
  action, 0 in the 5 seconds after the socket closed.
- G4: the driver starts no process.
- Closed socket (a `socat` relay was stopped): one `recvfrom` gave 0, the
  descriptor count went from 72 to 71, and the wake rate did not change (about
  4 `epoll` wakes in a second before and after).
- `niri msg action quit` and the verb `exit`: niri stops and the shell stops
  with "the compositor connection failed". The shell is a Wayland client of
  niri.
- G7: `-Dcompositors=hyprland` is 12 521 056 bytes (baseline 12 535 024).
  `-Dcompositors=niri,hyprland` is 12 740 296 bytes.
- G8: lint B values 76 986 lines and 3 561 functions for the whole tree with
  the work of stages 6 and 8 at that time. 23 Zig lines over 100 code points.
  0 code files over 2000 lines.
- `zig build test -Dcompositors=niri`: 323 tests pass (318 of the shell, 5 of
  `niri-test`).
- Stage 7 did not run `measure.sh`, `soak.sh` or the check scripts.

### Appearance

The file `appearance.zig` writes the appearance settings of the shell as KDL.
niri has no IPC request that changes the configuration.
The driver writes `$XDG_CONFIG_HOME/calico-shell/appearance.kdl`.
The user includes this file at the end of the niri configuration:

```kdl
include optional=true "~/.config/calico-shell/appearance.kdl"
```

niri watches included files and reloads the configuration when one changes.
A value in the file replaces the same value above the include line.
A section can occur only one time in one file.
niri 26.04 expands `~`.
A relative path starts at the directory of the including file.

The verb `applyConfig` calls `appearance.sync`.
The driver writes the file in one atomic step (a temporary file and a rename).
The driver writes only when the text changes.
The shell calls the verb at start and after each change of a setting.
At the first start, the driver creates the file.

| Shell key | niri node |
|---|---|
| `hyprland.gaps_in` | `layout { gaps }` = 2 × `gaps_in` |
| `hyprland.gaps_out` | `layout { struts }` = `gaps_out` − 2 × `gaps_in` on each edge |
| `hyprland.border_size` | `layout { border { width } }`, `off` at 0; `focus-ring` is `off` |
| `hyprland.border_preset`, `appearance.accent` | `border { active-color }` (the colors of the Hyprland driver) |
| `hyprland.shadow`, `shadow_range` | `layout { shadow { on/off; softness } }` |
| `hyprland.blur`, `blur_passes`, `blur_size` | `blur { passes; offset }` and a `layer-rule` with `background-effect { blur true }` for the layers of the shell |
| `hyprland.animations`, `anim_speed` | `animations { off }` or `slowdown` (fast 0.75, normal 1.0, calm 1.25) |
| `hyprland.kb_repeat_rate`, `kb_repeat_delay` | `input { keyboard { repeat-rate; repeat-delay } }` |
| `hyprland.touchpad_natural_scroll`, `mouse_natural_scroll`, `sensitivity` | `touchpad` / `mouse { natural-scroll; accel-speed }` |
| `hyprland.follow_mouse` = 1 | `input { focus-follows-mouse }` |
| `hyprland.cursor_follows_focus` | `input { warp-mouse-to-focus }` |
| `appearance.cursor_theme`, `cursor_size` | `cursor { xcursor-theme; xcursor-size }` |
| rounding (`hyprland.rounding` or the shape) | `window-rule { geometry-corner-radius; clip-to-geometry true }` |
| `hyprland.inactive_opacity` < 1 | `window-rule { match is-active=false; opacity }` |

niri has no node for these keys. The driver ignores them:
`tile_layout`, `preserve_split`, `scroll_column_width`, `scroll_follow_focus`,
`scroll_single_full`, `snap`, `blur_variant`, `blur_noise`, `blur_vibrancy`,
`follow_mouse` = 2 (niri focuses on click without a setting),
`monitor_scale`, `monitor_vrr`, `monitors`, `genie_effect`, `genie_target`
and `hymission_enabled`.

The settings program shows the Hyprland rows of the Compositor page.
These rows need finer gates on niri (the gates are not done):
tile algorithm, preserve split, snap, blur variant, noise, vibrancy,
the "on click" choice of the mouse focus, genie and hymission.

#### Live test of the appearance (2026-12-08)

The session was niri 26.04 nested in headless sway.
The binary was a ReleaseFast build with `-Dcompositors=niri,hyprland`.
The niri configuration set `gaps 30` and `repeat-rate 40`.
Its last line included the appearance file.
One `weston-terminal` window was open.
Each step ran `calicoctl config set KEY VALUE` and waited 2 s.

| Step | File | niri result |
|---|---|---|
| Shell start | Created (997 bytes) | Repeat rate 40 → 25 (the shell value) |
| `gaps_in` 6 → 10 | New inode | Tile 913 × 997 → 942 × 999 |
| `gaps_out` 10 → 40 | New inode | Tile 942 × 999 → 906 × 945 |
| `border_size` 1 → 4 | New inode | Tile 912 × 933, window 904 × 925 (4 px each edge) |
| `kb_repeat_rate` 25 → 50 | New inode | `wayland-info`: repeat rate 50 |
| `snap` false | Not written | No niri node |
| `blur`, `animations`, `rounding`, `shadow` off | New inode each | `niri validate` exit 0; not checked on screen |
| `follow_mouse` 1 | Not written | Same text as before |

After each step, `niri validate` of the including configuration exited 0.
The shell process had 78 descriptors, 8 threads, 4 sockets and 48 timerfd
before and after the 10 steps. The shell holds no descriptor of the file.

## cosmic

The cosmic driver is in `plugins/cosmic/`. The driver is for cosmic-comp
1.12.0.

- `driver.zig` is the root of the module `compositor_cosmic`.
- `wl.zig` has the protocol listeners, the model, the snapshot and the verbs.
- `cosmic_test.zig` has the tests.
- `plugin.toml` is the switch of the driver. It is enabled by default.
- `system_actions.ron` is a sample of COSMIC shortcuts for the shell.

### Protocol

The driver has no socket. It uses the Wayland display connection of the shell
(`api.host.display`). It adds no descriptor.

- `ext_workspace_manager_v1`: the workspaces and the request `activate`.
- `ext_foreign_toplevel_list_v1`: the windows, titles and application IDs.
- `zcosmic_toplevel_info_v1`: the state, geometry and workspace of each window.
- `zcosmic_toplevel_manager_v1`: the window requests.
- `wl_output` and `wl_seat`: the output names and the seat of `activate`.

The build scans these protocol files only when `cosmic` is selected. Then it
reads `CALICO_COSMIC_PROTOCOLS`. The nix package and the dev shell set this
variable from `pkgs.cosmic-protocols`.

The verb `exit` calls the method `Exit` of `com.system76.CosmicSession` on
the session D-Bus (`core/dbus.zig`).

### Model

- An event handler changes the model and copies text into fixed buffers. It
  does not allocate. One object of the compositor has one record on the heap.
- `refresh` writes the rows of the snapshot into an arena. Two arenas
  alternate, as in the niri driver.
- cosmic-comp 1.12.0 sends the move request value 6 (`move_to_workspace`) and
  not the value 8. The driver uses the request that the compositor declares.

### Acceptance run of stage 8

The session was cosmic-comp 1.12.0 nested in headless sway (2026-12-08). The
binary was a `ReleaseFast` build with `-Dcompositors=cosmic,hyprland`. The
clients were `weston-flower`, `weston-smoke` and `weston-eventdemo`.

| Step | Result |
|---|---|
| Workspace switch (click on the pill of workspace 2, then 1) | Works. The active workspace went to 2, then to 1. |
| Focus (application icon of the bar) | Works. The active window went to the clicked window. |
| Focus (window switcher, next and commit) | Works. |
| Minimize, then restore | Works. The minimized window is listed. The restore focuses it. |
| Maximize and unmaximize | Works. Size 1920x1048 when maximized. |
| Fullscreen and back | Works. Size 1920x1080 when fullscreen. |
| Move to workspace 2 and back | Works. cosmic-comp made workspace 3 (a new empty workspace). |
| Close (window switcher, close-selected) | Works. Clients went from 3 to 2. |
| Keyboard layouts | Works. The driver read `us,de`. |
| Exit (D-Bus) | Works. The D-Bus monitor recorded the call of `Exit`. |
| Plugin off and on, three cycles | Works. `deinit` and `init` each time. |

### Gate numbers of stage 8

| Gate | Metric | Driver on | Driver off (plugin switch) |
|---|---|---|---|
| G1 | Threads of the shell at idle | 7 | 7 |
| G2 | `timerfd_create` calls at idle | 45 | 45 |
| G3 | Descriptors at idle | 71 | 71 |
| G3 | `connect()` calls at idle | 36 | 36 |
| G3 | Descriptors after 3 off and on cycles | 73 | 73 |

- The full run started at 71 descriptors and was at 73 after the first steps.
  The 3 off and on cycles did not change the count. The cause of the 2 extra
  descriptors was not examined.
- G4: the driver starts no process.
- G7: the `calico-shell` binary of `-Dcompositors=cosmic,hyprland` is
  12 692 864 bytes. The binary of `-Dcompositors=hyprland` was 12 521 056
  bytes at stage 7.
- G8: lint B values 76 986 lines and 3 561 functions for the whole tree. 23 Zig
  lines over 100 code points. 0 code files over 2000 lines. The driver is in
  `plugins/` and the lint does not count it.
- `zig build test` and `zig build test -Dcompositors=cosmic` pass.
- Stage 8 did not run `measure.sh`, `soak.sh` or the check scripts.

### Appearance

The driver writes the appearance values of the shell to cosmic-config.
cosmic-comp reads these files and applies them live. The code is in
`appearance.zig` and `ron.zig` (a small RON editor).

- cosmic-config has one file for each key:
  `$XDG_CONFIG_HOME/cosmic/<id>/v1/<key>`. The value is RON text.
- The shell calls the verb `applyConfig` after a change of the `[hyprland]`
  section of shell.toml. The settings program calls the contribution `apply`.
  Both write the same text.
- The driver writes a key only when its text changes. It writes a temporary
  file and renames it.
- For a key with a struct value, the driver changes only the mapped fields.
  The other fields stay (for example the keyboard layout). Without a file,
  the start is the default value of cosmic-comp 1.12.0.
- cosmic-comp 1.12.0 reads the theme again only when
  `com.system76.CosmicTheme.Mode/v1/is_dark` changes. After a change of a
  theme key, the driver writes `is_dark` again with the same value.
- The theme keys go to `CosmicTheme.Dark` and `CosmicTheme.Light`.

| Shell value | Key (`CosmicComp` or `CosmicTheme`) | Value |
|---|---|---|
| `gaps_in`, `gaps_out` | theme `gaps` | `(gaps_out - 2 * gaps_in, 2 * gaps_in)`, not below 0 |
| `border_size` | theme `active_hint` | the size in pixels |
| `border_size` | comp `active_hint` | `true` when the size is not 0 |
| `border_preset` | theme `window_hint` | blue, emerald, amber: the color. glass, accent: `None` (the COSMIC accent) |
| `follow_mouse` | comp `focus_follows_cursor` | `true` only for "always" (1) |
| `cursor_follows_focus` | comp `cursor_follows_focus` | the same value |
| `snap` | comp `edge_snap_threshold` | `10` or `0` |
| `kb_repeat_rate`, `kb_repeat_delay` | comp `xkb_config` | `repeat_rate`, `repeat_delay` |
| `sensitivity` | comp `input_default`, `input_touchpad` | `acceleration.speed`, -1 to 1 |
| `mouse_natural_scroll` | comp `input_default` | `scroll_config.natural_scroll` |
| `touchpad_natural_scroll` | comp `input_touchpad` | `scroll_config.natural_scroll` |

The gap between two windows is the second number of `gaps`. The gap at the
screen edge is the sum of the two numbers. cosmic-comp also adds the size of
the active hint to the gaps.

The driver ignores these values. cosmic-comp has no key for them, or the key
changes more than the windows: `rounding` (`corner_radii` also changes all
COSMIC applications), `blur*`, `shadow*`, `inactive_opacity`, `animations`,
`anim_speed`, `genie_*`, `hymission_enabled`, `tile_layout`, `preserve_split`
and `scroll_*` (the `layouts` capability), `monitor_*` and `monitors` (display
configuration).

#### Live test of the appearance push

The session was cosmic-comp 1.12.0 nested in headless sway, with `autotile`
on (2026-12-08). The binary was a `ReleaseFast` build with
`-Dcompositors=cosmic,hyprland`. Each value was changed with
`calicoctl config set`.

| Step | Result |
|---|---|
| `gaps_in 10`, `gaps_out 30` | Works. Theme `gaps` became `(10, 20)`. The windows moved from x=8 and x=964 to x=30 and x=970. The edge gap is 30, the window gap is 20. |
| `gaps_in 4` | Works. `gaps` became `(22, 8)`. The window gap became 8. |
| `border_size 4`, `border_preset blue` | Works. 4 pixels of `#6cb4ee` at the edge of the active window. |
| `border_size 0` | Works. No hint pixels. |
| `kb_repeat_rate 40` | The field changed. `layout: "us,de"` stayed. Not measured in cosmic-comp. |
| `sensitivity 0.5`, natural scroll | Written. cosmic-comp logged no read error. The effect was not measured (no input device). |
| The same value again | No write. The modification time of `gaps` did not change. |

Gate numbers of the run: 7 threads and 71 descriptors at the start and at the
end. 41 `connect()`, 69 `clone` and 45 `timerfd_create` calls in the full
run. The push adds no thread, timer, descriptor or process. It uses no heap.

## umbriel

The umbriel driver is in `plugins/umbriel/`. The driver is for umbriel 0.1.0
(upstream `github.com/noctalia-dev/umbriel`, commit `a69b802`).

- `driver.zig` is the root of the module `compositor_umbriel`.
- `ipc.zig` has the event stream, the model, the snapshot and the verbs.
- `rules.zig` renders the window rules.
- `umbriel_test.zig` has the tests.
- `plugin.toml` is the switch of the driver. It is enabled by default.

### Protocol

The socket is `$UMBRIEL_SOCKET`. One request is one line of JSON text. One
reply is one line: `{"ok":...}` or `{"err":"..."}`. The driver uses the line
framing of `shell/src/compositor/jsonl.zig`. The framing was confirmed with
`strace` and with a `socat -v` relay (2026-12-08).

- The driver holds one resident descriptor: a subscription to the families
  `workspaces`, `windows`, `outputs`, `keyboard_layout` and `overview`.
- Each event line is the full state of one family. In one read burst the
  driver parses only the newest line of each family. `jsonl.Reader.burst`
  reads all waiting lines at once.
- An action uses one short connection: `{"cmd":"action","action":"..."}`.
- The largest event line in the acceptance run was 1513 bytes.

### Verbs

| Verb | umbriel request | Live result (2026-12-08) |
|---|---|---|
| `focusWorkspace` | `workspace-switch` | Works (click on the bar) |
| `focusWindow` | `window-focus` | Works (window switcher, commit) |
| `closeWindow` | `window-close` | Works (window switcher, test program) |
| `setMinimized`, `moveInstant` | `window-minimize`, then `window-focus` to restore | Works |
| `toggleMaximize` | `window-focus`, then `window-toggle-maximize` | Works |
| `toggleFullscreen` | `window-toggle-fullscreen` | Works (test program) |
| `toggleFloat` | `window-toggle-floating` | Works (test program, dwindle layout). In the stacking layout all windows float, so the state does not change. |
| `moveWindow` | `window-move-to-workspace-silent` | Works (test program: workspace 1 to 2, then back to 1) |
| `setLayoutMode` | `workspace-set-layout` | Works (scrolling, dwindle, stacking) |
| `overviewToggle`, `overviewActive` | `overview-toggle`, event `overview` | Works |
| `keyboardLayouts`, `keyboardLayoutNext` | event `keyboard_layout`, `keyboard-layout-next` | Works (2026-12-08). The probe started a virtual keyboard (`wtype`) on the host sway before umbriel, with `XKB_DEFAULT_LAYOUT=us,de`. Two `kbnext` calls switched the layout to German and back. Three `keyboard_layout` events came (index 0, 1, 0). |
| `exit` | `session-quit` | Works. umbriel stopped. |

The genie effect of the shell minimizes through `moveInstant`, so the driver
has this verb. The shell has no verb for `keyboard-layout-next`.

### Window rules

`rules.zig` writes each rule as one `[[window_rule]]` table to
`$XDG_CONFIG_HOME/calico-shell/window-rules.umbriel.toml`. The umbriel
configuration must include this file:

```toml
[include.optional]
files = ["~/.config/calico-shell/window-rules.umbriel.toml"]
```

umbriel watches the files that it includes and applies a changed file itself.
The driver sends no `config-reload`.

### Appearance

The shell sends its appearance values to umbriel as runtime overrides.
The source is `plugins/umbriel/appearance.zig`.
The request is `{"cmd":"config-set","args":["<key>","<value>"]}`.
The value is a TOML value (docs/user/configuration.md of umbriel, "Runtime overrides").
An empty cursor theme sends `config-unset` for `input.cursor.theme`.

- At its start, the driver records the values and sends nothing.
  The configuration file of umbriel stays in effect until the user changes a value.
- The shell calls `applyConfig` after a change of the `[hyprland]` section or of the cursor.
  The driver sends only the keys whose value changed.
  Each key uses one short connection.
- The driver does no periodic work.
- Overrides live in the memory of umbriel only. The driver never writes the file of umbriel.
- When umbriel refuses a key, the driver keeps the old value. The next change sends the key again.

| Shell value | umbriel key |
|---|---|
| `gaps_in` | `layout.gap` |
| `gaps_out` | `layout.struts.left`, `.right`, `.top`, `.bottom` (the value is `gaps_out - gaps_in`) |
| `border_size` | `appearance.border_width` |
| `border_preset`, accent | `colors.border.focused` (the same colors as the Hyprland driver) |
| `rounding` or the shape | `appearance.corner_radius` |
| `blur`, `blur_size`, `blur_passes`, `blur_noise` | `appearance.blur.enabled`, `.radius`, `.passes`, `.noise` |
| `shadow`, `shadow_range` | `appearance.shadow.enabled`, `.softness` |
| `animations` | `animation.enabled` |
| `anim_speed` | `animation.duration_ms` (fast 180, normal 250, calm 350) |
| `follow_mouse` | `input.focus.follows_mouse` (1 is `"sloppy"`, 0 and 2 are `"off"`) |
| `cursor_follows_focus` | `input.cursor.follows_focus` |
| `mouse_natural_scroll` | `input.mouse.natural_scroll` |
| `touchpad_natural_scroll` | `input.touchpad.natural_scroll` |
| `sensitivity` | `input.mouse.sensitivity`, `input.touchpad.sensitivity` |
| `kb_repeat_rate`, `kb_repeat_delay` | `input.keyboard.repeat_rate`, `.repeat_delay` |
| `preserve_split` | `layout.dwindle.preserve_split` |
| `scroll_column_width` | `layout.scrolling.default_extent_fraction` |
| `[appearance] cursor_theme`, `cursor_size` | `input.cursor.theme`, `input.cursor.size` |

umbriel has no key for these shell values. The driver ignores them:
`blur_variant`, `blur_vibrancy`, `inactive_opacity`, `snap`, `scroll_follow_focus`,
`scroll_single_full`, `genie_effect`, `genie_target`, `hymission_enabled`.
The settings program still shows their rows (see the report of stage 10).

Live test (2026-12-08, umbriel 0.1.0 nested in headless sway, `-Dcompositors=umbriel,hyprland`):
`calico-shell config set` changed 15 values.
`umbriel config get <key> --json` showed each new value with `"override":true`.
Before the first change, no key had an override.
The shell opened 29 connections to the umbriel socket: 1 event stream and 28 `config-set` requests.
This is one request for each changed key, and no request at idle.

### Gate numbers of stage 9

The session was umbriel 0.1.0 nested in headless sway (2026-12-08). The binary
was a `ReleaseFast` build with `-Dcompositors=umbriel,hyprland`.

| Gate | Metric | Driver on | Driver off (plugin switch) |
|---|---|---|---|
| G1 | Threads of the shell (sandbox count) | 3 | 3 |
| G3 | Descriptors at idle | 78 | 77 |
| G3 | Messages on the umbriel socket in 30 s at idle | 0 | 0 |
| G5 | Context switches in 30 s at idle | 12 289, then 4 609 | 12 985 |

- The nested umbriel session causes a high wake rate in the shell. The rate is
  the same with the driver off, so the driver does not cause it. The number
  cannot be compared with the Hyprland baseline (182 in 60 s), which comes
  from `measure.sh`.
- `connect()` to umbriel in the acceptance run: 11 (1 event stream and 10
  actions).
- After the socket closed, the descriptor count went down by 1 and the wake
  rate went down. The driver has no busy loop.
- G4: the driver starts no process.
- G7: the `calico-shell` binary of `-Dcompositors=umbriel,hyprland` is
  12 693 832 bytes.
- G8: lint B values 77 011 lines and 3 563 functions for the whole tree. 23 Zig
  lines over 100 code points. 0 code files over 2000 lines.
- `zig build test` passes: 384 tests (8 in `umbriel-test`).
- Stage 9 did not run `measure.sh`, `soak.sh` or the check scripts.

## Final check after stage 9

The date was 2026-12-08. The binary was a `ReleaseFast` build with all drivers
(the default). Its size is 13 074 208 bytes. The session was the private
headless Hyprland session of `tools/harness.sh`.

| Gate | Metric | Baseline | Final |
|---|---|---|---|
| G1 | Threads of the shell process | 7 | 7 |
| G5 | PSS, `idle-95s` (KiB) | 6 903 | 7 220 |
| G5 | RSS, `idle-95s` (KiB) | 7 876 | 8 120 |
| G5 | PSS / RSS, `after-input` (KiB) | 8 117 / 11 032 | 8 633 / 11 064 |
| G5 | VRAM after trim (KiB) | 91 824 | 91 824 |
| G5 | Context switches in 60 s idle | 182 (run 2: 201) | 189 |
| G8 | Lint: first-party lines B | 78 364 | 77 011 |
| G8 | Lint: first-party functions B | 3 632 | 3 563 |
| G8 | Zig lines over 100 code points | 23 | 23 |
| G8 | Code files over 2000 lines | 0 | 0 |

- The PSS and RSS are in the budget (PSS 16 000 000 bytes, RSS 16 MiB). They
  are higher than the baseline. The binary has four drivers now, and it is
  larger than the baseline binary (12 535 024 bytes). The file part of the PSS
  went up. The anonymous part stayed at about 5 000 KiB.
- `zig build test` passes: 384 tests.
- The check scripts give the same PASS and FAIL counts as the baseline:

| Script | PASS | FAIL |
|---|---|---|
| `ctl-check.sh` | 66 | 1 |
| `desktop-check.sh` | 14 | 4 |
| `launcher-check.sh` | 24 | 11 |
| `lock-check.sh` | 41 | 0 |
| `lock-view-check.sh` | 37 | 0 |
| `settings-check.sh` | 19 | 2 |
| `switcher-check.sh` | 20 | 24 |
| `ws-check.sh` | 2 | 0 |

- The failed checks have the same names as at the baseline. The work did not
  add a failed check. `ws-check.sh` now prints the two batch checks of R6.
- `soak.sh` (G6) did not run. A soak of 60 minutes or more is necessary for
  `RESULT PASS`.

## Final check after stage 10

The date was 2026-12-08. The binary was a `ReleaseFast` build with all drivers (the default). Its size is 13 253 664 bytes. The session was the private headless Hyprland session of `tools/harness.sh`.

| Gate | Metric | Baseline | After stage 10 |
|---|---|---|---|
| G1 | Threads of the shell process | 7 | 7 |
| G5 | PSS, `idle-95s` (KiB) | 6 903 | 7 168 |
| G5 | RSS, `idle-95s` (KiB) | 7 876 | 8 128 |
| G5 | Context switches in 60 s idle | 182 (run 2: 201) | 187 |
| G6 | `soak.sh`, 64.9 min, 359 cycles | `RESULT FAIL` (5 min only) | `RESULT PASS` |
| G6 | Soak PSS min / avg / max (KiB) | 9 826 / 10 849 / 11 755 | 8 000 / 10 487 / 11 807 |
| G6 | Soak RSS max (KiB) | 14 980 | 15 336 |
| G6 | Soak VRAM max (KiB) | 167 428 | 166 904 |
| G8 | Lint: first-party lines B | 78 364 | 77 691 |
| G8 | Lint: first-party functions B | 3 632 | 3 619 |
| G8 | Zig lines over 100 code points | 23 | 23 |
| G8 | Code files over 2000 lines | 0 | 0 |

- The user allowed the growth of stage 10 (thumbnails and display configuration). The B values are still below the baseline.
- `zig build test` passes (64/64 steps).
- The check scripts give the same PASS and FAIL counts as the baseline.
- A soak of the stage 9 binary also printed `RESULT PASS` (65.2 min, PSS max 13 769 KiB, RSS max 15 428 KiB).
- In the first `measure.sh` run, the frame case `none` dropped 2 frames. Two more runs did not reproduce this.
- The lint reports 3 copies on changed lines. Two are in `settings/wlr_outputs.zig`: libwayland frees the event strings after the callback, so the client must copy them. The third is the old queue shift in `services/capture.zig`.

## Sessions

`calicoSuite` (`nix/calico-session.nix` and `nix/calico-sessions.nix`) installs four entries in `share/wayland-sessions`:

| Entry | Name | Compositor |
|---|---|---|
| `calico.desktop` | `Calico (Hyprland)` | Patched Hyprland 0.57.2 |
| `calico-niri.desktop` | `Calico (niri)` | niri 26.04 |
| `calico-cosmic.desktop` | `Calico (COSMIC)` | cosmic-comp 1.12.0 (`nix/cosmic-comp.nix`) |
| `calico-umbriel.desktop` | `Calico (umbriel)` | umbriel 0.1.0 (`nix/umbriel.nix`) |

Each non-Hyprland entry runs a generated `calico-<id>-session` script:

- It removes foreign compositor environment variables so `detect()` in `shell/src/compositor/api.zig` picks the running compositor.
- It removes stale `session-started` and `locked` markers in `$XDG_RUNTIME_DIR/calico-shell`.
- It starts the compositor with its Calico configuration and runs `calico-shell-session`.
- `calico-cosmic-session` seeds `$XDG_CONFIG_HOME/cosmic/com.system76.CosmicSettings.Shortcuts/v1/system_actions` when the file does not exist.

`calico-shell-session` starts `calico-shell run` with `--lock-on-start` when `CALICO_LOGIN_LOCK=1`. After an unexpected exit while the compositor socket still exists, it restarts `calico-shell` after 1 s. It stops after 5 crashes in 120 s when unlocked. Crashes while locked do not count toward the limit.

In `calico-cosmic`, `cosmic-comp` runs `calico-shell-session` directly without `cosmic-session`. When `com.system76.CosmicSession` has no owner on the session bus, `Cosmic.exit` (`plugins/cosmic/wl.zig`) sends `SIGTERM` to `calico-shell`. That ends `calico-shell-session` with exit code 0 and stops `cosmic-comp`.

Live nested checks (2026-12-08, headless sway inside `bwrap`):

- `niri validate` and `umbriel config validate --json` accepted the generated session files.
- `calico-niri-session`, `calico-cosmic-session`, and `calico-umbriel-session` started cleanly and connected `calico-shell` with `driver=niri`, `driver=cosmic`, and `driver=umbriel`.
- `calico-cosmic-session` created the COSMIC `system_actions` file.
- `calico-shell power logout` stopped all three sessions cleanly.

## Resource gates

Each stage of the plan must pass these gates. The budget is PSS 16 000 000
bytes, RSS 16 MiB and VRAM 256 MiB. The Hyprland driver holds 1 resident
descriptor. It has no thread, no timer and no poll.

| Gate | Rule |
|---|---|
| G1 | No new thread. |
| G2 | No new periodic timer, no new poll, no new reconnect loop. |
| G3 | The resident descriptors do not exceed the baseline. Hyprland: +0. niri and umbriel: 1 each. cosmic: 0 (it uses the `wl_display` descriptor). |
| G4 | No new resident child process. |
| G5 | On Hyprland, `measure.sh` shows PSS, RSS, threads, descriptors and context switches in 60 s at idle that do not exceed the baseline. |
| G6 | `soak.sh` prints `RESULT PASS`. The thresholds do not change. |
| G7 | The binary of a `-Dcompositors=hyprland` build is not larger than the baseline. Record the size of the build with all drivers. |
| G8 | In the lint output, the B values of "first-party lines A -> B" and "first-party functions A -> B" do not exceed the B values at the start of the stage. |

The lint exit code does not show growth, because the branch has net growth
already. Compare the printed B values.

The compositor contribution of stage 3 adds no thread, timer, descriptor or
process. It adds two functions that select the driver.

Stage 4 moved the Hyprland driver to `plugins/hyprland/`. It adds no thread,
timer, descriptor or process. The numbers of stage 4 (2026-12-08):

| Gate | Metric | Baseline | Stage 4 |
|---|---|---|---|
| G7 | Size of `calico-shell`, `-Dcompositors=hyprland` | 12 535 024 bytes | 12 522 560 bytes |
| G7 | Size of `calico-shell`, all drivers | - | 12 522 560 bytes |
| G8 | Lint: first-party lines B | 78 364 | 76 463 |
| G8 | Lint: first-party functions B | 3 632 | 3 522 |
| G8 | Lint: Zig lines over 100 code points | 23 | 23 |
| G8 | Lint: code files over 2000 lines | 0 | 0 |

Stage 4 did not run `measure.sh`, `soak.sh` or the check scripts.

The numbers of stage 5 (2026-12-08):

| Gate | Metric | Stage 4 | Stage 5 |
|---|---|---|---|
| G7 | Size of `calico-shell`, `-Dcompositors=hyprland` | 12 522 560 bytes | 12 529 088 bytes |
| G8 | Lint: first-party lines B | 76 463 | 76 191 |
| G8 | Lint: first-party functions B | 3 522 | 3 518 |
| G8 | Lint: Zig lines over 100 code points | 23 | 23 |
| G8 | Lint: code files over 2000 lines | 0 | 0 |

The size of stage 5 is 6 528 bytes more than stage 4. It is 5 936 bytes less
than the baseline (12 535 024 bytes). `zig build test`: 345 tests pass (307 of
the shell, 38 of `hyprland-test`). `zig build test -Dcompositors=niri`: 307
tests pass. Stage 5 did not run `measure.sh`, `soak.sh` or the check scripts.
