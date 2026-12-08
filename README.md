# Calico

**English** | [简体中文](README.zh-CN.md) | [日本語](README.ja.md)

**Calico** is a lightweight, frosted-glass pure-Wayland desktop shell (**`calico-shell`**) and optional session ecosystem.

Its core shell, `calico-shell`, is written from scratch in **Zig**, **Vulkan**, and the custom GPU UI library [**zui**](https://github.com/bintis/zui). A single resident process provides the bar, dock, desktop (wallpapers, icons, and widgets), app launcher, control center, 3D window switcher, lock screen, notifications, OSD, clipboard history, system tray, and IME candidate window. It natively supports **Hyprland**, **niri**, **COSMIC (`cosmic-comp`)**, and **umbriel** out of the box, and supports extending both desktop widgets/applets and additional Wayland compositors through plugins.

> **Quick Start**: For a beginner-friendly installation and setup guide (covering **Nix Flake**, **Arch Linux**, **Ubuntu `.deb`**, and **Generic Linux binary archives**), see **[Installation Guide (`docs/install.md`)](docs/install.md)**.

---

## Highlights

- **A True Desktop: Desktop Icons & Interactive Widgets**
  Unlike Wayland bars that leave the desktop blank, `calico-shell` ships a complete desktop layer where wallpaper, desktop icons, and desktop widgets are drawn onto the same canvas (zero extra Wayland surfaces or textures):
  - **Desktop Icons**: Watches your desktop folder live via `inotify`; supports rubber-band and `Ctrl` multi-selection, free grid drag-and-drop with persistent per-monitor coordinates, 3 icon sizes (large / medium / small), sorting by name / time / size, double-clicking files or `.desktop` launchers, and a full right-click context menu (new folder, open terminal, rename, move to trash, change wallpaper, etc.).
  - **Desktop Widgets & Live Wallpaper**: Built-in interactive frosted-glass desktop widgets (analog dial clock and interactive month calendar), arbitrary custom desktop cards via plugins (with subtitles, details, progress bars, and action buttons), and **live/dynamic video desktop backgrounds via the [`liuguang`](https://github.com/suluoMISS/liuguang) plugin**. Enter **interactive Desktop Edit Mode** (`calico-shell edit`, or click **Edit desktop** in Settings) to drag and resize widgets directly on the desktop.
- **Rich WYSIWYG DIY Customization (Live Hot-Reload)**
  No need to hand-edit hundreds of lines of CSS or complex scripts. Open the standalone graphical app `calico-shell settings` (saved to `shell.toml`) and every change applies live on the spot:
  - **Versatile Bar & Dock Shapes**: Dock to any edge (top / bottom / left / right) with adjustable height. Bar and island outlines support not only rectangle, rounded, and pill shapes, but also **parallelogram (slanted), diamond, chevron (arrow), notch (chamfered), and a custom polygon shape board**. Choose between floating separate islands, nested capsules inside a tray, or a DDE-style **bar-beside-dock fusion mode**. Every bar applet can be toggled and freely reordered.
  - **Global Materials, Themes & Motion**: Dark / light / auto modes, dynamic wallpaper palette extraction and custom accent colors, frosted-glass opacity slider, GTK color-scheme sync, icon theme switching (bundled NeoLine variants or any installed system icon theme), custom fonts and global font scaling, IME candidate skins, 4 Dock styles with overlap auto-hide, Genie minimize animation (to Dock or Bar), and **Flip 3D / Cover Flow / Grid** live-thumbnail `Alt+Tab` switchers.
- **Flexible Plugin Support (Script Plugins + Multi-Compositor Drivers)**
  - **Zero-Compile Script Plugins**: Drop a `plugin.toml` and any script/executable to add bar applets, desktop widgets, dropdown terminal drawers (such as terminal QQ `qqtui`), live video wallpaper providers (`liuguang`), terminal theme/opacity syncing (`ghostty`), or reserved application workspaces (`looking-glass`). Only `liuguang` (plus the built-in compositor drivers) is bundled by default; optional and third-party plugins can be installed on demand (or in one click from GitHub `OWNER/REPO` inside **Settings → Plugins**).
  - **Multi-Compositor Driver Plugins**: Built-in native drivers for **Hyprland**, **niri**, **COSMIC (`cosmic-comp`)**, and **umbriel**. The shell automatically detects the active compositor at startup and adapts Settings pages to its capabilities. Other Wayland compositors can be supported by writing a driver plugin.
- **Ultra-Low Resource Footprint (Single-Process Full Stack)**
  One resident daemon handles the bar, dock, desktop icons & widgets, launcher, control center, 3D switcher, lock screen, notifications, OSD, clipboard history, system tray, Polkit agent, and Fcitx5 Kimpanel IME. It performs zero idle polling, safely reclaims clean read-only code pages and CJK font pages via `/proc/self/pagemap` after frame bursts, exports fullscreen desktop/lock surfaces zero-copy over `dmabuf`, and shares one [zui](https://github.com/bintis/zui) (Zig + Vulkan) GPU atlas across surfaces (see [`docs/memory.md`](docs/memory.md)).

> **Benchmark Numbers & Author's Test Machine Note (Please Read)**
>
> - **Measured Numbers**: Resident idle **PSS ~7.2 MiB / RSS ~8.1 MiB**; 65-minute continuous soak test peak **PSS ~11.8 MiB / RSS ~15.3 MiB / VRAM ~163 MiB**.
> - **Dynamic Desktop Background (`liuguang` Plugin)**: Live/animated desktop wallpapers are powered through the **`liuguang`** plugin, which also maintains very low resource usage alongside `calico-shell`.
> - **Actual Test Machine Environment**: Measured on the author's machine — **NixOS (`nixos-unstable`, `seatd`) + Hyprland 0.57.2 (XWayland disabled) + 4K display (`3840×2160`, 1.5x scale) + AMD Radeon RX 9070 XT** — running a **custom-modified and stripped-down graphics driver (a tailored Mesa RADV Vulkan build, e.g., ACO-only without LLVM and trimmed implicit layers)**.
> - **Cross-Platform Caveat**: Because Linux process RSS / PSS and VRAM figures include resident pages and internal buffers mapped by the userspace Vulkan graphics driver, **actual memory and VRAM usage on other hardware, other GPU vendors, or stock unmodified distro drivers will typically be higher. We cannot guarantee similarly low numbers on every platform**.

---

## Installation & Quick Start

For a complete, step-by-step beginner guide (prerequisites, compositor autostart & keybindings, Fcitx5 setup, and troubleshooting), see **[`docs/install.md`](docs/install.md)**.

### One-Click Automated Installer (`install.sh`)

We provide [`install.sh`](install.sh), which automatically detects your Linux distro/package manager, installed software (terminal, notification daemon, Fcitx5, Vulkan), and Wayland compositor (`Hyprland`, `niri`, `COSMIC`, `umbriel`, `sway`), downloads and installs the right package, enables the default plugins (**`liuguang`** + **`hyprland`** / active WM driver), and configures a standard default keybinding preset — **always backing up your existing configs first** so everything can be rolled back cleanly:

```bash
# Run directly from GitHub
curl -fsSL https://raw.githubusercontent.com/bintis/calico/main/install.sh | bash

# Or from a local clone
./install.sh

# Inspect detected OS / software / WM without making changes
./install.sh --status

# Restore your original pre-install configs (optionally uninstalling too)
./install.sh --restore
./install.sh --restore --uninstall
```

### Manual Installation by Distribution

By default, packages bundle only **`liuguang`** and the built-in compositor drivers (**`hyprland`** / active WM enabled by default; other plugins are optional):

| Distribution / Method | Quick Install |
|---|---|
| **Nix / NixOS (Flake)** | Try without installing: `nix run github:bintis/calico#calico-shell`<br>User install: `nix profile add github:bintis/calico#calico-shell` (or add to NixOS `flake.nix`) |
| **Arch Linux** | Download the GitHub Actions `.pkg.tar.zst` package from [GitHub Releases](https://github.com/bintis/calico/releases) and run `sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst` |
| **Ubuntu / Debian** | Download the `.deb` package from [GitHub Releases](https://github.com/bintis/calico/releases) and run `sudo apt install ./calico-shell_*_amd64.deb` |
| **Generic Linux Archive** | Extract the archive and merge `bin/` and `share/` into `~/.local` (no `sudo`) or `/usr/local` |

Quick CLI cheat sheet:

```bash
calico-shell                     # Start the desktop shell
calico-shell settings            # Open the standalone Settings window
calico-shell launcher toggle     # Toggle the app launcher
calico-shell lock                # Lock the session immediately
calico-shell clipboard toggle    # Toggle clipboard history
calico-shell volume up           # Raise volume and show OSD
calicoctl state                  # Print surfaces, active driver, and service status
calicoctl plugins list           # List all loaded plugins
```

Run `calico-shell --help` or `calicoctl help` for all commands and options.

---

## Surfaces & Components

| Surface / Module | Capabilities |
|---|---|
| **Bar** | Launcher button, workspaces, running apps, center capsule (music, active window, weather, clock), system tray, resource monitor, tiling toggle, volume, network, notifications, power menu, show desktop; supports full-width bar, pill islands, custom polygon shapes, and dock-beside modes. |
| **Dock** | Pinned and running app icons, overlap auto-hide, Genie minimize animation. |
| **Desktop** | Cross-fading wallpapers, dynamic wallpaper accent colors, desktop icons & right-click menu, desktop widgets, interactive Desktop Edit Mode. |
| **Launcher** | Grid / list views, app search (fuzzy & pinyin initials), built-in calculator. |
| **Control Center** | Media controls (MPD / MPRIS / lyrics), calendar, weather, system stats. |
| **Window Switcher** | `Alt+Tab` switcher with Flip 3D (default), Cover Flow, and Grid styles plus live window thumbnails. |
| **Lock Screen** | `ext-session-lock-v1` + PAM authentication, idle auto-lock and screen power-off. |
| **IME Candidate Window** | Fcitx5 Kimpanel frosted-glass candidate bar, with `Tab`-expanded 3×3 / multi-row grid selection and cursor positioning. |
| **System Services** | Notification daemon (`org.freedesktop.Notifications`), volume/brightness OSD, clipboard history, tray menus, power animations (shutdown / reboot / logout / suspend), workspace hover preview. |

---

## Compositor Support & Capability Matrix

> **No Modified WM Required**: Every supported compositor works out of the box with its **official upstream package** — just install `calico-shell`. At startup, the shell detects the active compositor automatically and hides unsupported compositor knobs in `calico-shell settings`.
>
> Note: The optional `hyprland-calico` derivation in the Nix session stack only adds optional extras (`hypr-ime-cursor` for exact native `text-input-v3` caret coordinates and `hymission` overview integration). Unpatched upstream Hyprland runs all core features without it.

| Capability / Module | Hyprland (0.57+) | umbriel | COSMIC (`cosmic-comp`) | niri | Other `wlr-layer-shell` (Sway / River / Labwc, etc.) |
|---|---|---|---|---|---|
| **Modified WM Required?** | No (upstream works; optional patch only adds exact `text-input-v3` caret & `hymission`) | No (upstream) | No (upstream ≥ 1.12) | No (upstream) | No (upstream) |
| **Core Desktop Shell** (Bar, Dock, wallpaper/icons/widgets, Launcher, Control Center, notifications, OSD, clipboard, tray, `ext-session-lock-v1` lock) | ✅ | ✅ | ✅ | ✅ | ✅ |
| **True Backdrop Frosted Blur** | ✅ (`layerrule blur` + `ignore_alpha`) | ✅ (`ext-background-effect-v1` rounded regions) | ➖ Translucent tinted glass (`cosmic-comp` has no layer blur yet) | ✅ (`ext-background-effect-v1` rounded regions + `xray false`) | ➖ Depends on `ext-background-effect-v1` support |
| **Workspaces & Window List** (workspace switching, running apps, focus/close/move) | ✅ (fixed numbered workspaces, rename, reserved plugin workspace) | ✅ (dynamic workspaces) | ✅ (`ext-workspace-v1` + `zcosmic-toplevel`) | ✅ (dynamic workspaces) | ❌ (extensible via Plugin SDK) |
| **Window Minimize, Show Desktop & Genie Animation** | ✅ | ✅ (floating windows) | ✅ | ❌ (`niri` has no minimize state) | ❌ |
| **Dock Overlap Auto-Hide** (`autohide = "overlap"`) | ✅ | ✅ | ✅ | ❌ (no window screen coords; `always` / `never` work) | ❌ (`always` / `never` work) |
| **`Alt+Tab` Live Window Thumbnails** (Flip 3D / Cover Flow / Grid) | ✅ (`hyprland-toplevel-export-v1`) | ✅ (`ext-image-copy-capture-v1`) | ✅ (`ext-image-copy-capture-v1`) | ➖ App icon cards (no per-window capture handle) | ❌ |
| **IME Candidate Popup: Frosted Skin, Spring Motion & `Tab` Multi-Row Grid** | ✅ (`Tab` grid requires Fcitx5 addon `fcitx5-calico-grid`, WM-independent) | ✅ (same) | ✅ (same) | ✅ (same) | ✅ (same) |
| **IME Candidate Popup: Caret Cursor Following** | ✅ Exact on Fcitx5 immodules / XWayland; also exact on pure `text-input-v3` with optional `hypr-ime-cursor` (otherwise active window bottom-left) | ✅ Exact on Fcitx5 immodules / XWayland; active window bottom-left on pure `text-input-v3` | ✅ Exact on Fcitx5 immodules / XWayland; active window bottom-left on pure `text-input-v3` | ➖ Fixed fallback position (`niri` IPC does not expose window screen coordinates) | ➖ Fixed fallback unless Fcitx5 reports absolute screen coords |
| **Bar Applet Dropdown Windows** (`calico.drop.*`, e.g. `qqtui`) | ✅ (exact floating placement + slide animation) | ➖ Opens floating automatically | ➖ Opens as normal window | ✅ (auto-floating + exact placement under bar item) | ➖ Opens as normal window |
| **Layout Mode Switching** (Tile / Scroll / Float) | ✅ (global & per-workspace) | ✅ (active workspace) | ❌ | ❌ (native scrolling + window float toggle) | ❌ |
| **Settings: Graphical Display Configuration** | ✅ (`hyprland.lua`) | ✅ (`wlr-output-management`) | ✅ (`wlr-output-management`) | ✅ (`wlr-output-management` + `appearance.kdl` `output` blocks) | ➖ Depends on `wlr-output-management` |
| **Settings: Compositor Appearance & Input Sync** | ✅ Full sync (`hyprland.lua`) | ✅ Most keys live via IPC | ➖ Gaps, active hint, snap & input (`cosmic-config`) | ✅ Most keys via `appearance.kdl` live reload | ❌ |
| **Settings: Graphical Window Rules Page** | ✅ (`window-rules.lua`) | ✅ (`window-rules.umbriel.toml`) | ❌ | ❌ | ❌ |
| **Settings: Graphical Shortcuts Page** | ✅ | ❌ | ❌ | ❌ | ❌ |
| **Workspace Overview Integration** | ✅ (shell overview / `hymission`) | ✅ (native overview) | ❌ | ✅ (native overview) | ❌ |

---

## Plugin System & Developer Guide (Plugin API)

`calico-shell` includes a zero-idle-overhead declarative plugin engine supporting both **script / external program plugins** (no compilation required, written in any language) and **native compositor driver plugins** (Zig modules for integrating new Wayland compositors). Plugins are managed in `calico-shell settings` → **Plugins** (detailed internal specifications: [`docs/plugins.md`](docs/plugins.md) and [`docs/compositors.md`](docs/compositors.md)).

### 1. Built-in Plugins & Discovery Paths

#### Built-in Compositor Driver Plugins (`kind = "compositor"`)

Driver code is compiled into the `calico-shell` binary and toggled via its `plugin.toml`. At startup, the shell inspects the session environment and activates only the matching driver:

| Driver ID | Compositor | Supported Capabilities |
|---|---|---|
| `hyprland` | **Hyprland** (0.57+) | Full workspaces, windows, minimize, layout switching, window rules, appearance & shortcut sync, live thumbnails |
| `niri` | **niri** | Workspaces, window list, display config, appearance sync (`appearance.kdl`), dropdown placement, native overview |
| `cosmic` | **COSMIC** (`cosmic-comp`) | Workspaces, windows, minimize, display config, appearance sync (`cosmic-config`), live thumbnails |
| `umbriel` | **umbriel** | Workspaces, windows, minimize, layouts, window rules, display config, appearance sync, live thumbnails |

#### Official Extension Plugins

By default, **`calico-shell` bundles only `liuguang`** (dynamic desktop background) alongside the built-in compositor drivers; other plugins in `plugins/` are **not bundled by default** and can be installed on demand (into `~/.config/calico-shell/plugins/<id>/` or via **Settings → Plugins**):

| Plugin | Default Packaging | Description |
|---|---|---|
| `plugins/liuguang` | **Bundled & Enabled** | **Liuguang Live Wallpaper**: low-overhead video and image dynamic desktop background provider with a bar menu (requires [liuguang](https://github.com/suluoMISS/liuguang)). |
| `plugins/ghostty` | Optional (not bundled) | **Ghostty Theme Sync**: syncs Ghostty terminal background color, text color, and opacity with the shell panels or glass opacity slider. |
| `plugins/looking-glass` | Optional (not bundled) | **Looking Glass**: reserves a dedicated workspace labeled `LG` for `looking-glass-client` and keeps other windows off it. |
| `plugins/qqtui` | Optional (not bundled) | **Terminal QQ**: adds a bar button that toggles a dropdown terminal running [qqtui](https://github.com/bintis/qqtui) below the button (separate package `calico-plugin-qqtui` on Nix). |

#### Discovery Order & Runtime Rules

- **Directory & ID**: Each plugin is a directory `<id>/` containing `plugin.toml` plus scripts/assets. The directory name is the plugin ID (lowercase letters, digits, and `-` recommended). Up to **12** plugins can be loaded per session (compositor drivers for other sessions are not loaded and consume zero slots).
- **3-Tier Search Order** (first matching `<id>` wins):
  1. `$XDG_CONFIG_HOME/calico-shell/plugins/<id>/` (user-written or Settings-installed plugins; writable)
  2. `<dir>/calico-shell/plugins/<id>/` for each `<dir>` in `$XDG_DATA_DIRS`
  3. `<prefix>/share/calico-shell/plugins/<id>/` (read-only bundled plugins; their toggle, geometry, and option values are stored separately in `$XDG_CONFIG_HOME/calico-shell/plugin-state/<id>.toml`)
- **Zero Idle Overhead**: When `enabled = false`, the shell ignores all contributions from that plugin — no commands run, no polling timers, no file watches, and no option rows in Settings.
- **Execution Environment**: All commands run asynchronously and non-blockingly via `/bin/sh -c` with the plugin directory as the working directory (`~/.local/bin`, `~/.nix-profile/bin`, and `/etc/profiles/per-user/$USER/bin` are appended to `PATH`).

---

### 2. Six Contribution Kinds

A plugin directory can declare one or combine multiple contributions:

1. **Bar Applet**: Renders icon/text, badge, and accent color in the left, center, or right bar zone; handles left-click, right-click, wheel scroll, or a dynamic popup menu (up to 6 rows + 2 action buttons). Setting `zone = "off"` lets a plugin run silently in the background (like `ghostty`).
2. **Dropdown Terminal Window**: Setting `window` causes a bar click to open a floating terminal drawer (`ghostty`, `kitty`, or `foot`) anchored below the button with shell-matched colors and opacity; clicking again hides it (like `qqtui`).
3. **Desktop Widget**: Draws a frosted-glass card on the primary desktop showing title, subtitle, detail, 0–100 progress bar, and up to 2 action buttons, draggable and resizable in Desktop Edit Mode (`calico-shell edit`).
4. **Live Wallpaper Provider**: Declaring `wallpaper.*` keys drives a live video/animated wallpaper layer underneath the desktop (like `liuguang`); when the state file updates, the shell queries `wallpaper.media` and automatically refreshes dynamic accent colors.
5. **Reserved Workspace**: Declaring `workspace.*` locks workspaces `1..16` to a specific application window `class` (like `looking-glass`), routing matching windows there and moving foreign windows out.
6. **Compositor Driver**: Native Zig module connecting `calico-shell` to any Wayland compositor's workspaces, windows, thumbnails, layouts, and Settings pages.

---

### 3. `plugin.toml` Manifest API Reference

`plugin.toml` uses simple one-per-line `key = value` syntax (`#` for comments, text values wrapped in double quotes).

#### Common Keys

| Key | Type / Values | Default | Description |
|---|---|---|---|
| `name` | string | plugin ID | Display name in the bar menu and Settings |
| `description` | string | `""` | One-line description shown in Settings |
| `kind` | `"applet"` \| `"widget"` \| `"both"` \| `"compositor"` | `"both"` | Plugin kind |
| `enabled` | `true` \| `false` | `true` | Initial enabled state (toggled in Settings) |
| `exec` | command string | `""` | Status command whose stdout is parsed per the output protocol below |
| `interval_ms` | integer (ms) | `5000` | Polling interval for `exec`; `0` runs once at startup / on interaction; non-zero minimum `250` ms |
| `on_settings` | command string | `""` | Callback command run immediately after any `option` is changed in Settings |
| `option` | option spec | — | Declares a user-configurable setting (repeatable, up to **8** options; see Section 4) |

#### Bar Applet & Dropdown Window Keys

| Key | Type / Values | Default | Description |
|---|---|---|---|
| `zone` | `"left"` \| `"center"` \| `"right"` \| `"off"` | `"right"` | Bar zone; `"off"` hides the bar button while keeping `exec` active |
| `icon` | icon name or file | `""` | Built-in symbolic icon name (e.g. `"sparkle"`, `"image"`, `"monitor"`, `"window"`) or an icon file inside the plugin directory (e.g. `"qq.svg"`) |
| `icon_only` | `true` \| `false` | `false` | When `true`, shows only the icon in the bar |
| `on_click` / `on_right_click` | command string | `""` | Left-click / right-click commands (immediately re-runs `exec` afterward) |
| `on_scroll_up` / `on_scroll_down` | command string | `""` | Mouse wheel up / down commands (also refreshes `exec`) |
| `window` | command string | `""` | Command to run inside a dropdown terminal drawer toggled by clicking the applet |
| `terminal` | `"ghostty"` \| `"kitty"` \| `"foot"` | `"ghostty"` | Terminal emulator for the dropdown window |
| `window_w` / `window_h` | integer (`0..4000`) | `0` | Default dropdown window width / height in pixels |

> **Built-in Dropdown Window Options**: If your plugin defines `option` keys named `terminal`, `window_size` (format `WxH`, e.g. `980x640`), or `background` (`shell` to inherit shell colors/opacity, or `terminal` to keep the terminal's own theme), the user's choices in Settings automatically override the dropdown window behavior.

#### Desktop Widget Keys

| Key | Type / Range | Default | Description |
|---|---|---|---|
| `x` / `y` | integer (px) | `24` / `80` | Top-left position on the primary desktop (draggable in Edit Mode) |
| `w` / `h` | integer (`w: 140..800`, `h: 80..600`) | `260` / `132` | Card width and height (resizable in Edit Mode) |

#### Live Wallpaper Provider (`wallpaper.*`) & Reserved Workspace (`workspace.*`) Keys

| Key | Description |
|---|---|
| `wallpaper.start` / `wallpaper.stop` | Start the wallpaper backend / stop it and remove its surface when disabled |
| `wallpaper.ready` | Ready marker file or socket path (waits up to ~3 s on startup; declaring both `start` and `ready` activates the provider) |
| `wallpaper.apply` / `wallpaper.resume` | Display the media file passed as `$1` / resume the last media when none is configured |
| `wallpaper.media` / `wallpaper.state` | `media` prints one line with the active media path; the shell watches the directory of `state` and runs `media` to regenerate dynamic accent colors |
| `workspace.class` | Target application window `class` (e.g. `"looking-glass-client"`) |
| `workspace.name` | Fallback workspace label shown in the bar (e.g. `"LG"`) |
| `workspace.id` | Reserved workspace number `"1"`..`"16"` (if an `option` with key `workspace` is declared, its value takes precedence) |

> Paths in `wallpaper.ready` and `wallpaper.state` support `~/`, `$XDG_RUNTIME_DIR`, `$XDG_STATE_HOME`, `$XDG_CONFIG_HOME`, `$XDG_CACHE_HOME`, `$XDG_DATA_HOME`, and `$HOME` prefixes (falling back to standard XDG defaults when unset); relative paths resolve against the plugin directory.

---

### 4. Custom Options (`option`) Syntax

Declare up to **8** options per plugin (up to **8** choices per `choice` option). `calico-shell settings` automatically renders toggles and dropdown selectors on the **Plugins** page and persists user values as `opt.<key> = "<value>"`:

```toml
# Toggle: key|Label|toggle|default(true or false)
option = "mute|Mute playback|toggle|true"

# Choice: key|Label|choice|val1=Label 1,val2=Label 2 (defaults to the first value)
option = "fps|Frame limit|choice|30=30 fps,60=60 fps,120=120 fps"
```

Every time the user changes an option, the updated value is exported via `CALICO_OPT_<KEY>` and `on_settings` (if defined) runs immediately.

---

### 5. Runtime Environment Variables & `exec` Stdout Protocol

#### Exported Environment Variables (Available to Every Plugin Command)

| Variable | Description |
|---|---|
| `CALICO_PLUGIN_ID` | Plugin ID (directory name) |
| `CALICO_PLUGIN_DIR` | Absolute path to the plugin directory |
| `CALICO_OPT_<KEY>` | Current value of each `option` (`<KEY>` uppercased, non-alphanumeric chars mapped to `_`, e.g. `pause_fullscreen` → `CALICO_OPT_PAUSE_FULLSCREEN`) |
| `CALICO_THEME_BG` | Current shell background color (`#rrggbb`) |
| `CALICO_THEME_FG` | Current shell foreground/text color (`#rrggbb`) |
| `CALICO_THEME_ACCENT` | Current shell accent color (`#rrggbb`, including dynamic wallpaper accent) |
| `CALICO_THEME_OPACITY` | Shell window background opacity (`0.00` to `1.00`) |
| `CALICO_GLASS_OPACITY` | Appearance glass opacity slider value (`0.20` to `1.00`) |
| `CALICO_PANEL_OPACITY` | Opacity of glass panels such as the IME candidate window (`0.00` to `1.00`) |
| `CALICO_THEME_LIGHT` | `1` for light theme, `0` for dark theme |

#### `exec` Standard Output (`key=value`) Protocol

Print one `key=value` pair per line to stdout. Output is hash-checked so unchanged output never triggers a redraw. If stdout contains no recognized `key=` line, the first non-empty line is used as `text`:

| Output Key | Surface | Description |
|---|---|---|
| `text` | Bar / Widget | Primary text (bar label & desktop card title) |
| `sub` | Popup / Widget | Subtitle (second line) |
| `detail` | Popup / Widget | Detail text (third line / expanded info) |
| `badge` | Bar | Short badge shown on the bar applet |
| `icon` | Bar / Widget | Dynamically override the displayed icon name or plugin icon file |
| `accent` | Bar / Widget | Dynamic accent color (`#rrggbb`) |
| `progress` | Widget / Popup | Progress bar value (`0` to `100` integer) |
| `action1_label` / `action1_cmd` | Widget / Popup | First action button label and click command |
| `action2_label` / `action2_cmd` | Widget / Popup | Second action button label and click command |
| `menu` | Bar Dropdown | Menu row formatted as `Label\|command` (repeatable, up to **6** rows) |

---

### 6. Quickstart, CLI Debugging & GitHub Publishing

#### Create a Plugin in One Minute

Generate a working template in `~/.config/calico-shell/plugins/demo/` and hot-load it immediately:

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

Executable script (`chmod +x status.sh`):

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

#### `calicoctl plugins` CLI Reference

| Command | Action |
|---|---|
| `calicoctl plugins list` | List all loaded plugins with kind, zone, geometry, and current text |
| `calicoctl plugins reload` | Rescan plugin directories and hot-reload |
| `calicoctl plugins scaffold <id> [applet\|widget\|both]` | Create a starter plugin in the user directory and load it |
| `calicoctl plugins enable <id>` / `disable <id>` | Enable or disable a plugin (including hot-switching compositor drivers) |
| `calicoctl plugins zone <id> <left\|center\|right\|off>` | Move an applet to another bar zone |
| `calicoctl plugins move <id> <x> <y>` | Move a desktop widget card |
| `calicoctl plugins resize <id> <w> <h>` | Resize a desktop widget card (clamped to valid bounds) |
| `calicoctl plugins trigger <id> [click\|right\|up\|down\|action1\|action2\|window]` | Trigger an interaction or toggle the dropdown window for testing |
| `calicoctl plugins install <OWNER/REPO \| https://...>` | Install a remote plugin via `git clone --depth 1` |
| `calicoctl plugins remove <id>` | Remove a user-installed plugin (bundled package plugins stay untouched) |

#### Publishing to GitHub for 1-Click Install

Place `plugin.toml` and your scripts at the repository root (or inside a `calico-plugin/` subdirectory). Users can then type `YOUR_NAME/REPO` (or any `https://...` Git URL) in **Settings → Plugins** (or run `calicoctl plugins install YOUR_NAME/REPO`), and the shell automatically clones it into `~/.config/calico-shell/plugins/<lowercase-repo>/`.

---

### 7. Compositor Driver Plugin SDK (Adding New Wayland Compositors)

To integrate another Wayland compositor (such as Sway, River, or Labwc), create a native Zig driver module under `plugins/<id>/`. Drivers interact with the shell exclusively through `const sdk = @import("shell").sdk;` — neither the shell nor the settings app imports driver internals directly.

#### Hard Architectural & Resource Rules

- **Zero Extra Threads, Zero Polling**: Register the compositor IPC socket or Wayland fd on the shell's main `epoll` loop (`loop.add(fd, ...)`), or reuse `sdk.host.display` (`wl_display`) and `sdk.host.bus` (Session D-Bus). **Never spawn a thread, periodic polling timer, or busy reconnect loop.**
- **Repeatable Lifecycle**: Users can toggle compositor plugins live (`calicoctl plugins disable/enable <id>`), so `start()` and `deinit()` must cleanly support repeated init/teardown cycles without leaking descriptors or memory.

#### Core Contract (`plugins/<id>/driver.zig`)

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
   - Export `pub const rules` (`file_name`, `caps: sdk.RuleCaps`, `render(list, writer)`) to automatically enable the graphical **Window Rules** page in Settings.
   - Export `pub const settings` (using `@import("shell").settings`) with optional `start`, `refresh`, `apply`, `rulesWritten`, `monitors`, `clients`, `drawExtra`, and `keys` / `drawShortcuts`. If `monitors` is omitted while `caps.outputs_config = true`, Settings automatically falls back to generic `wlr-output-management` display configuration.

#### 5-Step Checklist to Add a New Compositor

1. Create `plugins/<id>/plugin.toml` (`kind = "compositor"`, `compositor.driver = "<id>"`) and `plugins/<id>/driver.zig`.
2. Register `<id>` in `shell/src/compositor/api.zig`: `DriverId`, `Module()`, `detect()` (environment detection), and `caps()` (declaring `Caps` and supported `AppearanceKeys` so Settings gates unsupported controls automatically).
3. Add `<id>` to `Driver` (and any compositor-specific Wayland protocol XMLs) in `shell/build.zig` (supports selective builds via `-Dcompositors=<id>`).
4. Run `zig build test` — comptime tests in `api.zig` automatically verify `start`/`deinit` and all `Verb` return types.
5. See [`plugins/niri/`](plugins/niri/), [`plugins/cosmic/`](plugins/cosmic/), [`plugins/umbriel/`](plugins/umbriel/), and [`docs/compositors.md`](docs/compositors.md) for reference implementations and resource gates.

---

## Default Shortcuts

Default (and recommended) bindings in official Calico sessions — customizable via `calico-shell settings` or your compositor config (full Hyprland session config in [`config/calico.lua`](config/calico.lua)):

| Shortcut | Action |
|---|---|
| `Super` (tap) / `Super+R` / `Super+/` | Toggle application launcher |
| `Alt+Tab` / `Alt+Shift+Tab` | Window switcher (Flip 3D / Grid / Cover Flow) |
| `Super+Tab` / `Super+A` | Workspace overview (hymission on Hyprland, native overview on niri) |
| `Super+L` | Lock screen |
| `Super+V` | Clipboard history |
| `Super+M` | Minimize active window (with Genie animation) |
| `Super+,` | Open `calico-shell settings` |
| `Print` / `Super+Print` | Full / region screenshot (file + clipboard) |

---

## Nix Flake & Full Session Stack

Beyond installing `calico-shell` standalone, the Nix Flake also provides an optional full Wayland session stack **`calico-suite`** (`nix/calico-session.nix` and `nix/calico-sessions.nix`) packaging four ready-to-use `wayland-sessions` entries (`Calico (Hyprland)`, `Calico (niri)`, `Calico (COSMIC)`, `Calico (umbriel)`), along with optional pure-Wayland patched Hyprland, `hyprbars`, `hymission`, `fcitx5-calico`, `fcitx5-calico-grid`, `neoline-icons`, translucent Materia GTK theme, screenshot helpers, and `calico-login1-shim`.

### Flake Outputs

| Output | Contents |
|---|---|
| `packages.x86_64-linux.default` | `calico-shell` (includes `calicoctl` and bundled plugins). |
| `packages.x86_64-linux.calico-suite` | Full session stack (Hyprland / niri / COSMIC / umbriel session entries and companions). |
| `packages.x86_64-linux.*` | Also exposes `hyprland-calico`, `niri`, `cosmic-comp`, `umbriel`, `hypr-ime-cursor`, `fcitx5-calico`, `fcitx5-calico-grid`, `neoline-icons`, `materia-dark-trans-compact-wal`, `cutefish-icons`, `calico-plugin-qqtui`, `cosmic-files`, `cosmic-settings`. |
| `overlays.default` | Combined overlay adding all packages above plus COSMIC patch overlays (`cosmic-text-scale`, `cosmic-files-desktop`). |
| `lib.mkCalicoSession { pkgs; }` | Builds the session stack using your own `pkgs`, returning `calicoSuite`, `hyprlandCalico`, `hyprbarsCalico`, `hymissionCalico`, `calicoSessions`, `calicoLogin1Shim`, etc. |

### Using the Full Session Stack in a NixOS Flake

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    calico = {
      url = "github:bintis/calico";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, calico, ... }:
    let
      pkgs = import nixpkgs {
        system = "x86_64-linux";
        overlays = [ calico.overlays.default ];
      };
      session = calico.lib.mkCalicoSession { inherit pkgs; };
    in {
      # Shell only: add pkgs.calico-shell to environment.systemPackages
      # Full session stack: also add session.calicoSuite
    };
}
```

### Local Builds

```bash
nix build .#calico-shell
nix build .#calico-suite
```

---

## Repository Layout

```text
flake.nix                    Nix Flake: packages, overlays, lib.mkCalicoSession
install.sh                   Automated installer, default keybind setup, config backup & restore script
shell/                       calico-shell & calicoctl source (Zig + zui)
plugins/                     Compositor drivers (hyprland / niri / cosmic / umbriel) & official plugins
addons/
  fcitx5-calico-grid/        Fcitx5 Tab 3x3 grid candidate addon
  hypr-ime-cursor/           Hyprland native Wayland IME cursor plugin
nix/                         Nix package definitions & session stack (calico-session.nix / calico-sessions.nix)
patches/                     Optional upstream patches (Hyprland / hyprbars / hymission / COSMIC)
config/                      Default official session configuration (calico.lua, etc.)
src/                         calico-login1-shim (optional login1 shim for seatd without elogind/logind)
icons/                       NeoLine symbolic icons, app icons & tray icon overrides (see icons/README.md)
tools/                       Automated test harnesses & acceptance checks
docs/                        Trilingual install guides (install*.md), plugins.md, compositors.md, memory.md, etc.
```

---

## FAQ

### Does it support X11?

**No.**

`calico-shell` is a pure native Wayland desktop shell built directly on Wayland protocols (`wlr-layer-shell`, `ext-session-lock-v1`, `linux-dmabuf-v1`, etc.). It links zero X11 libraries and does not (and will not) support X11 / Xorg sessions.

### Does it support XWayland?

**No.**

Calico targets a pure Wayland environment without legacy X11 baggage (the official Nix session stack also builds with XWayland disabled). Neither the shell nor official configs support or target XWayland.

### Can it support `<xxx>` compositor?

**Yes — by writing a compositor driver plugin.**

- **Hyprland**, **niri**, **COSMIC (`cosmic-comp`)**, and **umbriel** drivers are built in out of the box. On other `wlr-layer-shell` Wayland compositors (such as Sway, River, or Labwc), core surfaces like the bar, launcher, control center, notifications, OSD, and lock screen already run directly.
- For full workspace switching, window lists, layout control, and Settings integration on another compositor, write a native driver module (`driver.zig`) and manifest (`plugin.toml` with `kind = "compositor"`) under `plugins/<id>/` following [`docs/compositors.md`](docs/compositors.md) and [`docs/plugins.md`](docs/plugins.md).

### Do I need to download plugins separately?

**`liuguang` and the built-in compositor drivers (`hyprland`, `niri`, `cosmic`, `umbriel`) are bundled out of the box** (`<prefix>/share/calico-shell/plugins/`). Other optional or third-party plugins are not bundled by default so the base install stays clean — install any plugin on demand via **Settings → Plugins** (GitHub `OWNER/REPO` or Git URL) or by placing it in `~/.config/calico-shell/plugins/<id>/`.

### How do I enable Calico's frosted-glass candidate box with Fcitx5?

`calico-shell` includes a built-in Kimpanel D-Bus service. Run standard `fcitx5` and make sure the **Kimpanel** addon is enabled in `fcitx5-configtool`. For `Tab`-expanded 3×3 grid selection, pair it with `addons/fcitx5-calico-grid/` (see [`docs/ime-kimpanel.md`](docs/ime-kimpanel.md)).

---

## Contributing & PR Guidelines

This project maintains strict standards for code quality, simplicity, and resource efficiency. Please read the guidelines below before writing code or opening a pull request:

1. **Open an Issue to discuss first — not all PRs will be merged**
   - We **do not guarantee that every PR will be merged**.
   - Before implementing new features, architectural changes, or large refactors, **please open an Issue first** to discuss the idea and approach so your effort aligns with the project direction.
2. **Pass all tests and Lint checks before opening a PR**
   - Run the built-in checks from `shell/` before submitting (for offline environments, pass `-Dlint=false` and run `zig build i18n`):

     ```bash
     cd shell
     zig build check
     ```

   - The check enforces: all unit tests, `<= 2000` lines per source file, `<= 100` UTF-8 code points per added/changed Zig line, zero-copy AST & `zlinter` rules, i18n lint (no hardcoded CJK literals outside `shell/src/locales/`), `git diff --check` whitespace hygiene, and net first-party line/function count tracking.
3. **Requirements for AI-assisted code**
   - **Ensure strict code reuse**: Using AI tools is welcome, provided you review the output carefully and reuse existing modules (`shell/src/core/`, `shell/src/ui/`, the compositor SDK, etc.). Do not submit copy-pasted logic, duplicated helper functions, or unnecessary boilerplate wrappers.
   - **Respect all project resource gates**: Changes must never regress the resource gates documented in [`docs/memory.md`](docs/memory.md) and [`docs/compositors.md`](docs/compositors.md) (`Resource gates`) — no unjustified resident threads, periodic polling timers, busy reconnect loops, resident child processes, or fd leaks, and no regressions in PSS / RSS / VRAM, idle wakeups, or binary/code budgets measured by `shell/tools/measure.sh` and `shell/tools/soak.sh`.

---

## License

This repository uses the **Calico License (SPDX: `LicenseRef-Calico`)** — see [`LICENSE`](LICENSE) for the full text:

- **Condition**: You agree with the statement: *"A calico cat has three colors: white, orange, and black."* ("三花猫猫有白，橘，黑三种颜色。")
- **Grant**: When you agree, you may choose either **MIT** ([`LICENSE-MIT`](LICENSE-MIT)) or **Apache-2.0** ([`LICENSE-APACHE`](LICENSE-APACHE)).
- Because of this condition, the license is formally a custom license rather than standard MIT or Apache-2.0.

Exceptions outside the Calico License:

- `patches/`: Patches against third-party projects keep each upstream project's license (e.g. GPL-3.0 for COSMIC applications).
- NeoLine icons: MIT License, see [`icons/LICENSE-NeoLine`](icons/LICENSE-NeoLine).
- `icons/tray/comm-qq.svg` and `plugins/qqtui/qq.svg`: Third-party logos.

Plugins only launch or control external programs and do not bundle them:

- `plugins/qqtui` launches [qqtui](https://github.com/bintis/qqtui) (MPL-2.0).
- `plugins/liuguang` controls [liuguang](https://github.com/suluoMISS/liuguang) (MIT).
