# Calico

**English** | [简体中文](README.zh-CN.md) | [日本語](README.ja.md)

**Calico** is a lightweight, frosted-glass pure-Wayland desktop shell (**`calico-shell`**) and optional session ecosystem.

Its core shell, `calico-shell`, is written from scratch in **Zig**, **Vulkan**, and the custom GPU UI library [**zui**](https://github.com/bintis/zui). A single resident process provides the bar, dock, desktop (wallpapers, icons, and widgets), app launcher, control center, 3D window switcher, lock screen, notifications, OSD, clipboard history, system tray, and IME candidate window — supporting **Hyprland**, **niri**, **COSMIC (`cosmic-comp`)**, and **umbriel** out of the box, with extensible plugin and compositor support.

> **Quick Start**: For a step-by-step beginner guide covering **Nix Flake**, **Arch Linux**, **Ubuntu `.deb`**, and **Generic Linux archives**, see **[Installation Guide (`docs/install.md`)](docs/install.md)**.

---

## Highlights

- **A True Desktop (Icons, Widgets & Live Wallpaper)**: Unlike bars that leave the desktop blank, `calico-shell` renders wallpaper, desktop icons (`inotify` updates, grid drag, sorting, context menu), frosted-glass desktop widgets (analog clock, interactive calendar, custom plugin cards), and dynamic video wallpapers via [`liuguang`](https://github.com/suluoMISS/liuguang) onto a single canvas — editable directly in **Desktop Edit Mode** (`calico-shell edit`).
- **Live WYSIWYG Customization**: Customize edges, bar/island silhouettes (rectangle, pill, slanted, diamond, chevron, notch, custom polygon board; by default the islands form a split taskbar with the Dock), themes, dynamic wallpaper palette colors, glass opacity, icon packs, IME skins, Dock styles, Genie minimize, and **Flip 3D / Cover Flow / Grid** `Alt+Tab` switchers in `calico-shell settings` (`shell.toml`) with instant hot-reload.
- **Script & Multi-Compositor Plugins**: Extend bar applets, desktop widgets, dropdown terminals (`qqtui`), terminal theme sync (`ghostty`), reserved workspaces (`looking-glass`), live wallpapers (`liuguang`), or additional Wayland compositors (`plugins/`). Only `liuguang` and built-in compositor drivers are bundled by default; install more via **Settings → Plugins** (`OWNER/REPO`).
- **Single-Process Full Stack & Low Footprint**: One resident daemon handles the entire desktop UX with zero idle polling, `/proc/self/pagemap` clean page trimming, zero-copy `dmabuf` fullscreen surfaces, and a shared `zui` GPU atlas (see [`docs/memory.md`](docs/memory.md)).

> **Benchmark Numbers & Author's Test Machine Note**: Measured resident idle **PSS ~7.2 MiB / RSS ~8.1 MiB** and 65-minute soak peak **PSS ~11.8 MiB / RSS ~15.3 MiB / VRAM ~163 MiB** on the author's setup (**NixOS unstable, `seatd`, Hyprland 0.57.2 without XWayland, 4K@1.5x, AMD RX 9070 XT** running a **stripped custom Mesa RADV driver without LLVM / unnecessary implicit layers**). Stock distro GPU drivers map more userspace buffers, so real-world RSS / VRAM on other hardware will typically be higher.

---

## Installation & Quick CLI

Packages bundle only **`liuguang`** and the built-in compositor drivers (**`hyprland`**, **`niri`**, **`cosmic`**, **`umbriel`**):

| Distribution / Method | Quick Install |
|---|---|
| **Nix / NixOS (Flake)** | Try: `nix run github:bintis/calico#calico-shell` · Install: `nix profile add github:bintis/calico#calico-shell` ([Full Nix guide](docs/nix.md)) |
| **Arch Linux** | Download `.pkg.tar.zst` from [GitHub Releases](https://github.com/bintis/calico/releases) · `sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst` |
| **Ubuntu / Debian** | Download `.deb` from [GitHub Releases](https://github.com/bintis/calico/releases) · `sudo apt install ./calico-shell_*_amd64.deb` |
| **Generic Linux Archive** | Extract and merge `bin/` + `share/` into `~/.local` or `/usr/local` |

```bash
calico-shell                     # Start the desktop shell
calico-shell settings            # Open Settings GUI
calico-shell launcher toggle     # Toggle launcher
calico-shell lock                # Lock session
calicoctl state                  # Show surfaces, driver & service state
calicoctl plugins list           # List loaded plugins
```

Run `calico-shell --help` or `calicoctl help` for all commands, or follow **[`docs/install.md`](docs/install.md)** for autostart and compositor setup.

---

## Documentation

Detailed guides, reference tables, and developer docs live in [`docs/`](docs/):

| Document | Topic |
|---|---|
| [`docs/install.md`](docs/install.md) | Step-by-step installation, compositor autostart, Fcitx5 setup & troubleshooting ([中文](docs/install.zh-CN.md) · [日本語](docs/install.ja.md)) |
| [`docs/hyprland-manual-setup.md`](docs/hyprland-manual-setup.md) | Manual full Calico Hyprland stack config (`hyprland.lua`, blur, `hyprbars`, `hymission`) + User NixOS Flake template (default off) ([中文](docs/hyprland-manual-setup.zh-CN.md)) |
| [`docs/distros-arch-ubuntu.md`](docs/distros-arch-ubuntu.md) | Clean current-stable Arch Linux & Ubuntu 26.04 LTS starter examples ([中文](docs/distros-arch-ubuntu.zh-CN.md)) |
| [`docs/compositor-support.md`](docs/compositor-support.md) | Surface overview, full Hyprland / niri / COSMIC / umbriel capability matrix & default shortcuts |
| [`docs/plugins.md`](docs/plugins.md) | Script & extension plugin API (`plugin.toml`, options, env vars, `exec` stdout protocol, quickstart, `calicoctl`) |
| [`docs/compositor-sdk.md`](docs/compositor-sdk.md) | Compositor Driver Plugin SDK (`driver.zig`, `sdk.Header`, `sdk.Verb`, 5-step integration checklist) |
| [`docs/nix.md`](docs/nix.md) | Nix Flake outputs, `calico-suite` multi-session stack & NixOS `lib.mkCalicoSession` example |
| [`docs/ime-kimpanel.md`](docs/ime-kimpanel.md) | Fcitx5 Kimpanel IME candidate bar, `Tab` grid expansion (`fcitx5-calico-grid`) & cursor positioning |
| [`docs/ipc.md`](docs/ipc.md) | `calicoctl` socket IPC protocol & state commands |
| [`docs/memory.md`](docs/memory.md) | Memory & VRAM budget, page trimming & `dmabuf` design |
| [`docs/compositors.md`](docs/compositors.md) | Measured compositor benchmarks & resource gate baselines |

All supported compositors work with their **official upstream packages** — no modified WM is required.

---

## Repository Layout

```text
flake.nix                    Nix Flake: packages, overlays, lib.mkCalicoSession
shell/                       calico-shell & calicoctl source (Zig + zui)
plugins/                     Compositor drivers (hyprland / niri / cosmic / umbriel) & official plugins
addons/                      fcitx5-calico-grid & hypr-ime-cursor optional addons
nix/                         Nix package definitions & session stack (calico-session.nix / calico-sessions.nix)
patches/                     Optional upstream patches (Hyprland / hyprbars / hymission / COSMIC)
config/                      Default official session configuration (calico.lua, etc.)
src/                         calico-login1-shim (optional login1 shim for seatd)
icons/                       NeoLine symbolic icons, app icons & tray overrides (see icons/README.md)
tools/                       Automated test harnesses & acceptance checks
docs/                        Guides, capability matrix, plugin/compositor specs & benchmarks
```

---

## FAQ

- **Does Calico support X11 or XWayland?** No — `calico-shell` is built purely on native Wayland protocols without X11 dependencies or XWayland tailoring.
- **How do I add another compositor (e.g. Sway, River, Labwc)?** Basic `wlr-layer-shell` surfaces work out of the box; full workspace, window, layout, and Settings integration can be added via a native driver following [`docs/compositor-sdk.md`](docs/compositor-sdk.md).
- **Which plugins are preinstalled?** Only `liuguang` and built-in compositor drivers are bundled; other plugins install cleanly into `~/.config/calico-shell/plugins/` or via **Settings → Plugins**.
- **How do I enable the frosted-glass Fcitx5 popup?** Enable **Kimpanel** in `fcitx5-configtool` (and optionally `fcitx5-calico-grid` for `Tab` grid mode — see [`docs/ime-kimpanel.md`](docs/ime-kimpanel.md)).

---

## Contributing & Pull Requests

Issues and pull requests are welcome. To keep reviews smooth and aligned with the project, please keep the following in mind:

1. **Discuss major changes in an Issue first**
   - Before implementing large features or architectural changes, open an Issue to align on scope and design (not every large PR will necessarily be merged).
2. **Run local checks**
   - From `shell/`, run the built-in test and lint suite before submitting (pass `-Dlint=false` and run `zig build i18n` when offline):

     ```bash
     cd shell
     zig build check
     ```

   - This covers unit tests, file/line length limits, zero-copy & `zlinter` rules, i18n checks (`shell/src/locales/`), and `git diff --check`.
3. **Maintain code reuse and resource discipline**
   - AI-assisted coding is fine — review generated changes to reuse existing helpers (`shell/src/core/`, `shell/src/ui/`, compositor SDK) and stay within the resource gates in [`docs/memory.md`](docs/memory.md) and [`docs/compositors.md`](docs/compositors.md) (no unnecessary background threads, polling timers, or leaks).

---

## License

This repository uses the **Calico License (SPDX: `LicenseRef-Calico`)** — see [`LICENSE`](LICENSE) for full details:

- **Condition**: You agree with the statement: *"A calico cat has three colors: white, orange, and black."* ("三花猫猫有白，橘，黑三种颜色。")
- **Grant**: When you agree, you may choose either **MIT** ([`LICENSE-MIT`](LICENSE-MIT)) or **Apache-2.0** ([`LICENSE-APACHE`](LICENSE-APACHE)). (Because of the extra condition, it is formally a custom license rather than standard MIT / Apache-2.0.)

Exceptions: `patches/` keep each upstream license; NeoLine icons use MIT ([`icons/LICENSE-NeoLine`](icons/LICENSE-NeoLine)); `icons/tray/comm-qq.svg` and `plugins/qqtui/qq.svg` are third-party logos; plugins only launch/control external programs (`plugins/qqtui` → [qqtui](https://github.com/bintis/qqtui), MPL-2.0; `plugins/liuguang` → [liuguang](https://github.com/suluoMISS/liuguang), MIT).
