# Compositor Support, Surfaces & Default Shortcuts

All supported compositors work out of the box with their **official upstream packages** — just install `calico-shell`. At startup, the shell detects the active compositor automatically and hides unsupported compositor knobs in `calico-shell settings`.

> Note: The optional `hyprland-calico` derivation in the Nix session stack ([Nix documentation](nix.md)) only adds optional extras (`hypr-ime-cursor` for exact native `text-input-v3` caret coordinates and `hymission` overview integration). Unpatched upstream Hyprland runs all core features without it.

## Surfaces & Modules

| Surface / Module | Capabilities |
|---|---|
| **Bar** | Launcher button, workspaces, running apps, center capsule (music, active window, weather, clock), system tray, resource monitor, tiling toggle, volume, network, weather, battery, notifications, power menu, show desktop; supports a full-width bar, islands, and custom polygon shapes. The default of the islands is a split taskbar: weather at the left, the Dock at the center, status at the right. `[bar] beside_dock = false` gives floating islands at the bar edge. |
| **Dock** | Pinned and running app icons, launcher button, the application name and the song (islands beside the Dock), overlap auto-hide, Genie minimize animation. |
| **Desktop** | Cross-fading wallpapers, dynamic wallpaper accent colors, desktop icons & right-click menu, desktop widgets, interactive Desktop Edit Mode. |
| **Launcher** | Grid / list views, app search (fuzzy & pinyin initials), built-in calculator. |
| **Control Center** | Media controls (MPD / MPRIS / lyrics), calendar, weather, system stats. |
| **Window Switcher** | `Alt+Tab` switcher with Flip 3D (default), Cover Flow, and Grid styles plus live window thumbnails. |
| **Lock Screen** | `ext-session-lock-v1` + PAM authentication, idle auto-lock and screen power-off. |
| **IME Candidate Window** | Fcitx5 Kimpanel frosted-glass candidate bar, with `Tab`-expanded 3×3 / multi-row grid selection and cursor positioning (see [IME docs](ime-kimpanel.md)). |
| **System Services** | Notification daemon (`org.freedesktop.Notifications`), volume/brightness OSD, clipboard history, tray menus, power animations (shutdown / reboot / logout / suspend), workspace hover preview. |

## Capability Matrix

| Capability / Module | Hyprland (0.57+) | umbriel | COSMIC (`cosmic-comp`) | niri | Other `wlr-layer-shell` (Sway / River / Labwc, etc.) |
|---|---|---|---|---|---|
| **Modified WM Required?** | No (upstream works; optional patch only adds exact `text-input-v3` caret & `hymission`) | No (upstream) | No (upstream ≥ 1.12) | No (upstream) | No (upstream) |
| **Core Desktop Shell** (Bar, Dock, wallpaper/icons/widgets, Launcher, Control Center, notifications, OSD, clipboard, tray, `ext-session-lock-v1` lock) | ✅ | ✅ | ✅ | ✅ | ✅ |
| **True Backdrop Frosted Blur** | ✅ (`layerrule blur` + `ignore_alpha`) | ✅ (`ext-background-effect-v1` rounded regions) | ➖ Translucent tinted glass (`cosmic-comp` has no layer blur yet) | ✅ (`ext-background-effect-v1` rounded regions + `xray false`) | ➖ Depends on `ext-background-effect-v1` support |
| **Workspaces & Window List** (workspace switching, running apps, focus/close/move) | ✅ (fixed numbered workspaces, rename, reserved plugin workspace) | ✅ (dynamic workspaces) | ✅ (`ext-workspace-v1` + `zcosmic-toplevel`) | ✅ (dynamic workspaces) | ❌ (extensible via [Plugin SDK](compositor-sdk.md)) |
| **Window Minimize, Show Desktop & Genie Animation** | ✅ | ✅ (floating windows) | ✅ | ❌ (`niri` has no minimize state) | ❌ |
| **Dock Overlap Auto-Hide** (`autohide = "overlap"`) | ✅ | ✅ | ✅ | ❌ (no window screen coords; `always` / `never` work) | ❌ (`always` / `never` work) |
| **`Alt+Tab` Live Window Thumbnails** (Flip 3D / Cover Flow / Grid) | ✅ (`hyprland-toplevel-export-v1`) | ✅ (`ext-image-copy-capture-v1`) | ✅ (`ext-image-copy-capture-v1`) | ➖ App icon cards (no per-window capture handle) | ❌ |
| **IME Candidate Popup: Frosted Skin, Spring Motion & `Tab` Multi-Row Grid** | ✅ (`Tab` grid requires Fcitx5 addon `fcitx5-calico-grid`, WM-independent) | ✅ (same) | ✅ (same) | ✅ (same) | ✅ (same) |
| **IME Candidate Popup: Caret Cursor Following** | ✅ Exact on Fcitx5 immodules / XWayland; also exact on pure `text-input-v3` with optional `hypr-ime-cursor` (otherwise active window bottom-left) | ✅ Exact on Fcitx5 immodules / XWayland; active window bottom-left on pure `text-input-v3` | ✅ Exact on Fcitx5 immodules / XWayland; active window bottom-left on pure `text-input-v3` | ➖ Fixed fallback position (`niri` IPC does not expose window screen coordinates) | ➖ Fixed fallback unless Fcitx5 reports absolute screen coords |
| **Bar Applet Dropdown Windows** (`calico.drop.*`, e.g. `qqtui`) | ✅ (exact floating placement + slide animation) | ➖ Opens floating automatically | ➖ Opens as normal window | ✅ (auto-floating + exact placement under bar item) | ➖ Opens as normal window |
| **Layout Mode Switching** (Tile / Scroll / Float) | ✅ (global & per-workspace) | ✅ (active workspace) | ❌ | ❌ (native scrolling + window float toggle) | ❌ |
| **Settings: Graphical Display Configuration** | ✅ (`hyprland.lua`) | ✅ (`wlr-output-management`) | ✅ (`wlr-output-management`) | ✅ (`wlr-output-management` + `appearance.kdl` `output` blocks) | ❌ (driver `none` has no `outputs_config`, so the Displays page is hidden) |
| **Settings: Compositor Appearance & Input Sync** | ✅ Full sync (`hyprland.lua`) | ✅ Most keys live via IPC | ➖ Gaps, active hint, snap & input (`cosmic-config`) | ✅ Most keys via `appearance.kdl` live reload | ❌ |
| **Settings: Graphical Window Rules Page** | ✅ (`window-rules.lua`) | ✅ (`window-rules.umbriel.toml`) | ❌ | ❌ | ❌ |
| **Settings: Graphical Shortcuts Page** | ✅ | ❌ | ❌ | ❌ | ❌ |
| **Workspace Overview Integration** | ✅ (shell overview / `hymission`) | ✅ (native overview) | ❌ | ✅ (native overview) | ❌ |

The lock screen does not depend on the compositor. It needs the PAM helper `unix_chkpwd` on Arch, Ubuntu, and the tarball install. Release v0.1.0 cannot find this helper outside NixOS. See [Installation Guide FAQ 4](install.md#4-how-does-lock-screen-password-authentication-work).

## Default Session Shortcuts

The official Calico sessions of the Nix flake (`nix/calico-session.nix` and `nix/calico-sessions.nix`) bind the keys in this table. Each session starts from the default configuration of its compositor. Thus the keys are different on each compositor. `Mod` is `Super` in a normal session. niri and umbriel use `Alt` as `Mod` when they run nested in another compositor.

For a manual deployment, use the canonical keys of the onboarding guide. See [Installation Guide §5.2](install.md#2-autostart--useful-keybindings).

| Action | Hyprland ([`config/calico.lua`](../config/calico.lua)) | niri | umbriel | COSMIC (`cosmic-comp` 1.12 defaults + [`system_actions.ron`](../plugins/cosmic/system_actions.ron)) |
|---|---|---|---|---|
| Application launcher | `Super` (tap) / `Super+R` / `Super+/` | `Mod+R` / `Mod+/` | `Mod` (tap) / `Mod+/` | `Super` (tap) / `Super+/` / `Super+A` |
| Window switcher (next / previous) | `Alt+Tab` / `Alt+Shift+Tab` | `Alt+Tab` / `Alt+Shift+Tab` | `Alt+Tab` / `Alt+Shift+Tab` | `Alt+Tab` / `Alt+Shift+Tab`, `Super+Tab` / `Super+Shift+Tab` |
| Workspace overview | `Super+A` (all) / `Super+Tab` (current), only with `hymission` | `Mod+A` / `Mod+O` (native overview) | `Mod+O` (native overview) | ➖ Not from `calico-shell` |
| Lock screen | `Super+L` | `Mod+L` / `Super+Alt+L` | `Mod+Alt+L` (`Mod+L` moves the focus) | `Super+Escape` |
| Clipboard history | `Super+V` | `Mod+V` | `Mod+V` | ➖ Not bound |
| Minimize active window (Genie) | `Super+M` | ➖ niri has no minimize state | ➖ Not bound | ➖ Not bound |
| `calico-shell settings` | `Super+,` | `Mod+,` | `Mod+,` | ➖ Not bound |
| Screenshot | `Print` / `Super+Print` (file + clipboard) | `Print` / `Ctrl+Print` / `Alt+Print` (niri screenshot) | ➖ Not bound | `Print` (COSMIC screenshot) |
