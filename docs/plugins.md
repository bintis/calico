# Calico shell plugins

This document describes the plugin format of calico-shell. A plugin is a
directory with a `plugin.toml` file and scripts. A plugin declares
*contributions*. A contribution is a feature that the plugin gives to the
shell. The shell knows only the contribution kinds. The shell does not know
a plugin by name.

When a plugin is disabled, the shell ignores all its contributions. The shell
does not run, poll, or watch a disabled plugin. It does not show settings rows
for a disabled plugin.

## Locations

The shell reads plugins from these directories, in this order. The first
plugin with a given id is used.

1. `$XDG_CONFIG_HOME/calico-shell/plugins/<id>/` (user plugins).
2. `<dir>/calico-shell/plugins/<id>/` for each `<dir>` in `$XDG_DATA_DIRS`.
3. `<prefix>/share/calico-shell/plugins/<id>/`, next to the shell binary
   (plugins bundled with the package).

The directory name is the plugin id. Use lowercase letters, digits and `-`.

A bundled plugin is read-only. The shell writes its switch, position and
option values to `$XDG_CONFIG_HOME/calico-shell/plugin-state/<id>.toml`.

## Manifest

`plugin.toml` has one `key = value` per line. Lines that start with `#` are
comments. Put text values in double quotes.

### Common keys

| Key | Value |
| --- | --- |
| `name` | The name in the bar menu and in the settings program. |
| `description` | One line in the settings program. |
| `kind` | `applet`, `widget`, `both` or `compositor`. |
| `enabled` | `true` or `false`. The user changes it in the settings program. |
| `exec` | The command that prints the state (see "Script output"). |
| `interval_ms` | The time between two runs of `exec`. `0` runs it once. Minimum 250. |
| `on_settings` | The command that runs after the user changes an option. |
| `option` | One plugin option (see "Options"). Repeat the key for more options. |

All commands run with `/bin/sh -c` in the plugin directory.

## Contribution: bar applet

Set `kind = "applet"` or `kind = "both"`.

| Key | Value |
| --- | --- |
| `zone` | `left`, `center`, `right` or `off`. With `off` the bar does not show the applet. Its commands still work. A custom bar layout shows the applet where the user puts it, also with `off`. |
| `zone_was` | Optional. The default `zone` of an earlier release of the plugin. The shell ignores this zone in a state file of an earlier shell release. |
| `icon` | An icon name or a file in the plugin directory. |
| `icon_only` | `true` shows only the icon. Beside the Dock the tray chevron shows and hides this icon while it has no badge. |
| `on_click`, `on_right_click` | Commands for the mouse buttons. |
| `on_scroll_up`, `on_scroll_down` | Commands for the scroll wheel. |
| `window` | A command for a dropdown window. A click on the applet opens it in a terminal. The next click closes it. |
| `terminal` | The terminal of the dropdown window: `ghostty` (default), `kitty` or `foot`. |
| `window_w`, `window_h` | The size of the dropdown window, in pixels. |

The dropdown window uses the shell appearance by default: the background
color, the text color and the window opacity. These options of the plugin
change the dropdown window:

- `terminal`: the terminal (overrides the manifest key).
- `window_size`: the size as `WxH`.
- `background`: `shell` (default) uses the shell colors. `terminal` keeps
  the colors of the terminal configuration.

## Contribution: desktop widget

Set `kind = "widget"` or `kind = "both"`. The shell draws a card on the
primary desktop. The card shows the script output.

| Key | Value |
| --- | --- |
| `x`, `y` | The position on the desktop, in pixels. |
| `w`, `h` | The size. Width 140 to 800. Height 80 to 600. |

The user can move and resize the card in the desktop edit mode.

## Contribution: wallpaper provider

A wallpaper provider draws a live wallpaper (for example a video) below the
desktop surface. A plugin declares it with `wallpaper.*` keys. The shell
uses the first enabled plugin that declares `wallpaper.start` and
`wallpaper.ready`.

| Key | Value |
| --- | --- |
| `wallpaper.start` | Starts the provider. |
| `wallpaper.stop` | Stops the provider. The provider must remove its surface. |
| `wallpaper.apply` | Shows the media file in `$1`. |
| `wallpaper.resume` | Shows the last media again. |
| `wallpaper.media` | Prints the path of the media on screen, on one line. |
| `wallpaper.ready` | A path. It exists when the provider accepts commands. |
| `wallpaper.state` | A file. It changes when the media changes. |

A path can start with `~/` or with `$XDG_RUNTIME_DIR`, `$XDG_STATE_HOME`,
`$XDG_CONFIG_HOME`, `$XDG_CACHE_HOME`, `$XDG_DATA_HOME` or `$HOME`. The shell
uses the standard default when a variable is not set. A relative path is
relative to the plugin directory.

The shell uses the provider when the desktop setting "dynamic wallpaper" is
on. The sequence is:

1. The shell runs `wallpaper.start` if `wallpaper.ready` does not exist.
2. The shell waits for `wallpaper.ready` (about 3 seconds at most).
3. The shell runs `wallpaper.apply` with the configured media, or
   `wallpaper.resume` when no media is configured.
4. The shell watches the directory of `wallpaper.state`. When the file
   changes, the shell runs `wallpaper.media` and makes the accent colors
   from that media.

The shell runs `wallpaper.stop` when the user turns off the dynamic
wallpaper. It also runs `wallpaper.stop` one time when the user disables the
plugin. After that, the shell does not use the plugin again.

The settings program shows the video wallpaper rows only when an enabled
plugin declares a wallpaper provider.

## Contribution: reserved workspace

A plugin can reserve one workspace for the windows of one application.
The shell applies these rules while the plugin is enabled:

- A window of the application always goes to the reserved workspace.
- A different window cannot stay on the reserved workspace. The shell
  moves it to the nearest other workspace.
- The bar shows `workspace.name` for the workspace when the user gave the
  workspace no name.
- The workspace menu of the bar cannot close the reserved workspace.

| Key | Value |
| --- | --- |
| `workspace.class` | The window class of the application. |
| `workspace.name` | The name of the workspace in the bar. |
| `workspace.id` | The workspace number, `1` to `16`. |

When the plugin has an option with the key `workspace`, the value of the
option is the workspace number (see "Options"). Then `workspace.id` is not
necessary.

## Contribution: compositor

A compositor plugin is the switch for one compositor driver. A driver is native
code in the shell binary. It connects the shell to one compositor (see
`docs/compositors.md`).

| Key | Value |
| --- | --- |
| `kind` | `compositor`. The plugin shows no applet and no widget. |
| `compositor.driver` | `hyprland`, `niri`, `cosmic` or `umbriel`. |

The shell finds the compositor of the session from the environment. Then the
shell applies these rules:

- The shell loads a compositor plugin only when its driver is the driver for
  the compositor of the session. A different compositor plugin uses no plugin
  slot. The settings program does not show it.
- When the plugin is enabled, the shell starts the driver.
- When the plugin is disabled, the shell stops the driver. The bar, the dock
  and the switcher then show no workspaces and no windows.
- When no plugin declares the driver, the shell starts no driver.

`calicoctl plugins enable <id>`, `disable <id>` and `reload` apply the switch
without a restart. The shell changes the driver after the current batch of
events.

A compositor plugin is part of the package. Its directory `plugins/<id>/` has
the `plugin.toml` and the Zig source of the driver. The package installs only
the `plugin.toml`. `calicoctl plugins install` cannot add a driver, because a
driver is compiled code.

## Options

An option has four fields separated by `|`:

```
option = "key|Label|toggle|true"
option = "fps|Frame limit|choice|30=30 fps,60=60 fps,0=No limit"
```

- A `toggle` has the values `true` and `false`. The fourth field is the
  default.
- A `choice` has the values before `=`. The default is the first value.
- The shell stores the value as `opt.<key> = "<value>"`.

## Environment

Every plugin command gets these variables:

| Variable | Value |
| --- | --- |
| `CALICO_PLUGIN_ID` | The plugin id. |
| `CALICO_PLUGIN_DIR` | The plugin directory. |
| `CALICO_OPT_<KEY>` | The current value of each option. The key is in upper case. |
| `CALICO_THEME_BG` | The shell background color, `#rrggbb`. |
| `CALICO_THEME_FG` | The shell text color, `#rrggbb`. |
| `CALICO_THEME_ACCENT` | The shell accent color, `#rrggbb`. |
| `CALICO_THEME_OPACITY` | The window opacity, `0.00` to `1.00`. |
| `CALICO_GLASS_OPACITY` | The opacity slider of the appearance settings, `0.20` to `1.00`. |
| `CALICO_PANEL_OPACITY` | The opacity of the shell panels (for example the input method candidate window), `0.00` to `1.00`. |
| `CALICO_THEME_LIGHT` | `1` for a light theme, `0` for a dark theme. |

## Script output

`exec` prints `key=value` lines. The shell reads these keys:

| Key | Use |
| --- | --- |
| `text` | The main text. A line without `=` is also the text. |
| `sub`, `detail` | The second line and the detail line. |
| `badge` | A short badge on the applet. |
| `icon` | A new icon. |
| `accent` | A color, `#rrggbb`. |
| `progress` | A value from 0 to 100. |
| `action1_label`, `action1_cmd` | The first button and its command. |
| `action2_label`, `action2_cmd` | The second button and its command. |
| `menu` | A menu row as `Label\|command`. Repeat it for up to 6 rows. |

## Install and remove

The settings program installs a plugin from a git repository.
Open **Settings > Plugins**.
Type a git URL or `OWNER/REPO` (a GitHub repository) in the **Install plugin** row.
Push **Install** or the Enter key.

The shell runs `git clone --depth 1`.
The plugin is the repository root when the root has `plugin.toml`.
Otherwise, the plugin is the `calico-plugin/` folder of the repository.
The plugin id is the repository name in lowercase.
The shell copies the plugin to `$XDG_CONFIG_HOME/calico-shell/plugins/<id>/`.
The file `.source` in that folder keeps the URL.
The install stops when a plugin with the same id is installed.

Each plugin in the user plugin folder has a **Remove** button.
Push it two times to delete the plugin folder.
A plugin from a package (`$XDG_DATA_DIRS`) has no **Remove** button.

The **Open** button opens the user plugin folder in the file manager.

## Built-in Plugins

### Compositor Driver Plugins

| Driver ID | Compositor | Capabilities Summary |
|---|---|---|
| `hyprland` | **Hyprland** (0.57+) | Workspaces, windows, minimize, layouts, rules, appearance & shortcut sync, live thumbnails |
| `niri` | **niri** | Workspaces, window list, display config, `appearance.kdl` sync, dropdown placement, overview |
| `cosmic` | **COSMIC** (`cosmic-comp`) | Workspaces, windows, minimize, display config, `cosmic-config` sync, live thumbnails |
| `umbriel` | **umbriel** | Workspaces, windows, minimize, layouts, rules, display config, appearance sync, live thumbnails |

For building drivers for additional compositors, see [Compositor Driver SDK](compositor-sdk.md).

### Official Extension Plugins

By default, **`calico-shell` bundles `liuguang` and `taskmgr`** alongside the built-in compositor drivers; other plugins in `plugins/` are **not bundled by default** and can be installed on demand into `~/.config/calico-shell/plugins/<id>/` or via **Settings → Plugins**:

| Plugin | Default Packaging | Description |
|---|---|---|
| `plugins/taskmgr` | **Bundled & Enabled** (bar icon off) | **Task Manager**: the task manager window (`calico-taskmgr`). Right-click an empty part of the bar, the Dock or the desktop and select **Task Manager**, or run `calicoctl taskmgr open`. The keys that the onboarding guide writes include `Ctrl+Shift+Escape` for it. To show the bar icon, set **Bar position** of the plugin in **Settings → Plugins**. The window follows the Windows Task Manager layout: a process tree (Apps and Background processes), performance, app history, startup apps, users, details and services (systemd and runit). A right click on a process opens the action menu: end task, end process tree, priority, open file location, copy, go to details. The window uses the shell theme; it has no hardcoded colors. |
| `plugins/liuguang` | **Bundled & Enabled** | **Liuguang Live Wallpaper**: low-overhead video and animated desktop background provider with a bar menu (requires [liuguang](https://github.com/suluoMISS/liuguang)). |
| `plugins/ghostty` | Optional (not bundled) | **Ghostty Theme Sync**: syncs Ghostty background, text color, and opacity with the shell. |
| `plugins/looking-glass` | Optional (not bundled) | **Looking Glass**: reserves a dedicated workspace labeled `LG` for `looking-glass-client`. |
| `plugins/qqtui` | Optional (not bundled) | **Terminal QQ**: bar button toggling a dropdown terminal running [qqtui](https://github.com/bintis/qqtui). |

## Control commands

`calicoctl plugins <command>` controls the plugins:
`list`, `reload`, `scaffold <id> [kind]`, `enable <id>`, `disable <id>`,
`zone <id> <zone>`, `move <id> <x> <y>`, `resize <id> <w> <h>` and
`trigger <id> [click|right|up|down|action1|action2|window]`,
`install <url|OWNER/REPO>` and `remove <id>`.

## Quickstart Example

Generate a starter plugin immediately:

```bash
calicoctl plugins scaffold demo both
```

Minimal example (`~/.config/calico-shell/plugins/my-pomodoro/plugin.toml`):

```toml
name = "Pomodoro"
description = "Bar applet + desktop widget example"
kind = "both"
zone = "right"
enabled = true
interval_ms = 5000
icon = "sparkle"
exec = "./status.sh"
on_click = "./status.sh toggle"
on_settings = "./status.sh sync"
option = "focus_min|Focus length|choice|25=25 min,45=45 min"
option = "notify|End notification|toggle|true"
```

Executable `status.sh`:

```sh
#!/bin/sh
echo "text=Focus ${CALICO_OPT_FOCUS_MIN}m"
echo "sub=Accent $CALICO_THEME_ACCENT"
echo "badge=ON"
echo "progress=60"
echo "action1_label=Reset"
echo "action1_cmd=./status.sh reset"
echo "menu=Start focus|./status.sh start"
echo "menu=Pause timer|./status.sh pause"
```
