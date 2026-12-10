# Clean Stable Arch Linux & Ubuntu Example Setup Guide

**English** | [简体中文](distros-arch-ubuntu.zh-CN.md) · [Manual Hyprland Guide](hyprland-manual-setup.md) · [← Back to Install Guide](install.md)

This guide gives clean, reproducible example setups for **fresh current-stable Arch Linux** and **Ubuntu 26.04 LTS** installations—covering packages, Vulkan drivers, Fcitx5 Kimpanel IME, compositor starter configs, and a baseline `~/.config/calico-shell/shell.toml`.

---

## 1. Arch Linux (Current Stable `[extra]`)

### Step 1: Install Core Packages, Vulkan Driver & Compositor

```bash
# 1) Pick the Vulkan driver for your GPU
sudo pacman -S --needed vulkan-intel          # Intel
# sudo pacman -S --needed vulkan-radeon       # AMD
# sudo pacman -S --needed nvidia-utils        # NVIDIA

# 2) Compositor, portals, screenshot/audio/brightness helpers & fonts
sudo pacman -S --needed \
  hyprland xdg-desktop-portal-hyprland xdg-desktop-portal-gtk \
  wl-clipboard grim slurp hyprpicker brightnessctl playerctl \
  networkmanager pipewire wireplumber polkit-gnome \
  kitty noto-fonts noto-fonts-cjk noto-fonts-emoji inter-font

# Enable the network service (installing alone leaves the network menu empty)
sudo systemctl enable --now NetworkManager

# 3) Fcitx5 (optional, for CJK input + Kimpanel candidate bar)
sudo pacman -S --needed fcitx5 fcitx5-rime fcitx5-chinese-addons
```

*(Prefer **niri** instead of Hyprland? Swap `hyprland xdg-desktop-portal-hyprland` for `niri xdg-desktop-portal-gnome xwayland-satellite` and see the niri config snippet in the Ubuntu section below. The Arch `niri` package ships `/usr/share/xdg-desktop-portal/niri-portals.conf` with `default=gnome;gtk;`, so niri uses the GNOME portal for screencast, not `xdg-desktop-portal-wlr`. `xwayland-satellite` runs X11 apps.)*

### Step 2: Install `calico-shell` (+ Optional IME Addons)

Download `calico-shell-*-x86_64.pkg.tar.zst` from [GitHub Releases](https://github.com/bintis/calico/releases):

```bash
cd ~/Downloads
sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst
```

*(Optional)* Install `calico-fcitx5-grid` for `Tab`-expanded 3×3 / 5×9 candidate grids. Download `calico-fcitx5-grid-*-x86_64.pkg.tar.zst` from the same release:

```bash
sudo pacman -U ./calico-fcitx5-grid-*-x86_64.pkg.tar.zst
```

The package installs `/usr/lib/fcitx5/libcalicogrid.so` and `/usr/share/fcitx5/addon/calicogrid.conf`. Restart Fcitx5 (`fcitx5 -r -d`) after you install it. The Fcitx5 log then shows `Loaded addon calicogrid`.

*(Optional)* Install `calico-hypr-ime-cursor` to put the candidate bar at the text caret for native `text-input-v3` apps on stock Hyprland. Without it, the bar opens at the bottom-left corner of the active window:

```bash
sudo pacman -U ./calico-hypr-ime-cursor-*-x86_64.pkg.tar.zst
```

The package installs `/usr/lib/libhypr-ime-cursor.so`. The Calico-generated `~/.config/calico-shell/hyprland.lua` (included in Step 5) loads it automatically when Hyprland does not have the IME cursor patch. The v0.1.0 package is built against Arch `hyprland 0.57.2-4`. The plugin stops with `hypr-ime-cursor ABI mismatch` on a different Hyprland build, so use a matching package after a Hyprland update.

To build the grid addon from source instead:

```bash
sudo pacman -S --needed cmake ninja extra-cmake-modules base-devel fcitx5
git clone https://github.com/bintis/calico.git && cd calico
cmake -B build-grid addons/fcitx5-calico-grid -G Ninja -DCMAKE_INSTALL_PREFIX=/usr
cmake --build build-grid
sudo cmake --install build-grid
```

### Step 3: Headless Fcitx5 (`classicui` Off, Kimpanel On)

Edit `~/.config/fcitx5/config`:

```ini
[Behavior/DisabledAddons]
0=classicui
```

### Step 4: Portal Routing (`~/.config/xdg-desktop-portal/hyprland-portals.conf`)

```ini
[preferred]
default=hyprland;gtk
org.freedesktop.impl.portal.ScreenCast=hyprland
org.freedesktop.impl.portal.Screenshot=hyprland;gtk
org.freedesktop.impl.portal.GlobalShortcuts=hyprland
org.freedesktop.impl.portal.Settings=gtk
```

### Step 5: Starter `~/.config/hypr/hyprland.lua` (Stock Hyprland 0.57+)

**Hyprland 0.57 reads Lua only** (`~/.config/hypr/hyprland.lua`). The old `hyprland.conf` format is fully ignored. Do not use it.

About the key bindings: `calico-shell` ships one canonical key table (see below). The rules are:

- **Fresh install** (`~/.config/hypr/hyprland.lua` does not exist): the first run of `calico-shell` writes this full configuration, keys included. **This happens only when the file does not exist.**
- **Existing configuration**: `calico-shell` only reads it, and the onboarding guide shows the real binding and the conflicts of each key. **It never modifies your file.** If you want the canonical keys, click "Write recommended keys" in the guide. The write first backs the file up as `hyprland.lua.calico-backup`.

```lua
-- ~/.config/hypr/hyprland.lua
hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })

-- Screenshot tools without a permission dialog on each use (Hyprland 0.57+)
hl.permission("/usr/(bin|local/bin)/grim", "screencopy", "allow")
hl.permission("/usr/(lib|libexec|lib64)/xdg-desktop-portal-hyprland", "screencopy", "allow")

hl.env("XDG_CURRENT_DESKTOP", "Hyprland")
hl.env("XDG_SESSION_TYPE", "wayland")
hl.env("GDK_BACKEND", "wayland")
hl.env("QT_QPA_PLATFORM", "wayland")
hl.env("SDL_VIDEODRIVER", "wayland")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "wayland")
hl.env("FCITX_NO_X11", "1")

-- Autostart (Lua has no exec-once; use the hyprland.start event)
hl.on("hyprland.start", function ()
    hl.exec_cmd("fcitx5 -d")
    hl.exec_cmd("calico-shell")
    hl.exec_cmd("/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1")
end)

hl.config({
    general = {
        border_size = 1,
        gaps_in  = 6,
        gaps_out = 10,
        layout   = "dwindle",
        col = {
            active_border   = "rgba(ffffff24)",
            inactive_border = "rgba(ffffff0d)",
        },
        resize_on_border = true,
    },
    decoration = {
        rounding = 16,
        blur = {
            enabled       = true,
            size          = 6,
            passes        = 3,
            vibrancy      = 0.17,
            popups        = true,
            input_methods = true,
        },
    },
})

-- Standard blur rules of the calico-shell layers
for _, ns in ipairs({ "calico-bar", "calico-dock" }) do
    hl.layer_rule({
        name = ns, match = { namespace = "^" .. ns .. "$" },
        blur = true, ignore_alpha = 0.12, no_anim = true,
    })
end
for _, ns in ipairs({
    "calico-popup", "calico-menu", "calico-notifications",
    "calico-osd", "calico-launcher", "calico-clipboard",
    "calico-ime", "calico-guide",
}) do
    hl.layer_rule({
        name = ns, match = { namespace = "^" .. ns .. "$" },
        blur = true, ignore_alpha = 0.25, no_anim = true,
    })
end
hl.layer_rule({
    name = "calico-switcher", match = { namespace = "^calico-switcher$" },
    blur = true, ignore_alpha = 0.50, no_anim = true,
})
for _, ns in ipairs({ "calico-genie", "calico-edit", "calico-power" }) do
    hl.layer_rule({
        name = ns, match = { namespace = "^" .. ns .. "$" }, no_anim = true,
    })
end
hl.window_rule({
    name = "calico-settings", match = { class = "^com\\.calico\\.Settings$" },
    float = true, center = true,
})

-- Canonical calico-shell keys (same as the onboarding guide and the niri table)
hl.bind("SUPER + Return", hl.dsp.exec_cmd("kitty"))
hl.bind("SUPER + R",      hl.dsp.exec_cmd("calico-shell launcher toggle"))
hl.bind("SUPER + V",      hl.dsp.exec_cmd("calico-shell clipboard toggle"))
hl.bind("SUPER + I",      hl.dsp.exec_cmd("calico-shell settings"))
hl.bind("SUPER + E",      hl.dsp.exec_cmd("calico-shell edit toggle"))
hl.bind("SUPER + Q",      hl.dsp.window.close())
hl.bind("ALT + Tab",      hl.dsp.exec_cmd("calico-shell switcher next"))
hl.bind("ALT + SHIFT + Tab", hl.dsp.exec_cmd("calico-shell switcher prev"))
hl.bind("SUPER + Space",  hl.dsp.exec_cmd("fcitx5-remote -t"))

-- The window overview needs the hymission plugin (optional); SUPER+S binds only with it
if hl.plugin and hl.plugin.hymission then
    hl.bind("SUPER + S", function () hl.plugin.hymission.toggle("forceall") end)
end

-- Volume and brightness (with OSD)
hl.bind("XF86AudioRaiseVolume",  hl.dsp.exec_cmd("calico-shell volume up"),   { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume",  hl.dsp.exec_cmd("calico-shell volume down"), { locked = true, repeating = true })
hl.bind("XF86AudioMute",         hl.dsp.exec_cmd("calico-shell volume mute"), { locked = true })
hl.bind("XF86MonBrightnessUp",   hl.dsp.exec_cmd("brightnessctl set +5%"),    { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("brightnessctl set 5%-"),    { locked = true, repeating = true })

-- Focus and workspaces 1..5
for _, d in ipairs({ "left", "right", "up", "down" }) do
    hl.bind("SUPER + " .. d, hl.dsp.focus({ direction = d }))
end
for i = 1, 5 do
    hl.bind("SUPER + " .. i,         hl.dsp.focus({ workspace = i }))
    hl.bind("SUPER + SHIFT + " .. i, hl.dsp.window.move({ workspace = i }))
end

hl.bind("SUPER + mouse:272", hl.dsp.window.drag(),   { mouse = true })
hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })

-- Apply the settings-center and key editor output on reload (keep at the end of the file)
local cfgDir = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/calico-shell"
pcall(dofile, cfgDir .. "/hyprland.lua")
pcall(dofile, cfgDir .. "/binds.lua")
pcall(dofile, cfgDir .. "/window-rules.lua")
```

> **Note**: Hyprland reports each misspelled or unknown key as `unknown config key '…'`, with the file and line. Run `Hyprland --verify-config` before you log in to list these errors. Compare the spelling with the stock example `/usr/share/hypr/hyprland.lua`.

### Step 6: Clean Starter `~/.config/calico-shell/shell.toml`

```toml
version = 1

[appearance]
language = "en"
theme = "dark"
accent = "purple"
shape = "pill"
ime_skin = "rect"
animations = true
glass_opacity = 32
glass_tint = 70
wallpaper_colors = true

[bar]
# Islands: weather at the left, the Dock at the center, status at the right.
# "beside_dock = false" gives the floating islands at the bar edge.
islands = true

[dock]
# The Dock shows the application with the focus, or the song that plays.
# With these islands the Dock stays in view. Set autohide to change this.
enabled = true
style = "glass"

[switcher]
style = "niri"

[osd]
anchor = "bottom_center"

[advanced]
guide_on_start = true
log_enabled = false
log_level = "info"
```

---

## 2. Ubuntu Current Stable (26.04 LTS Resolute)

### Step 1: Install Base Packages & `.deb`

```bash
sudo apt update
sudo apt install -y \
  mesa-vulkan-drivers vulkan-tools \
  wl-clipboard grim slurp brightnessctl playerctl \
  network-manager pipewire wireplumber libnotify-bin \
  fcitx5 fcitx5-rime fcitx5-chinese-addons \
  fonts-inter fonts-noto-cjk fonts-noto-color-emoji \
  xdg-desktop-portal xdg-desktop-portal-gtk
```

Install `calico-shell_*_amd64.deb` downloaded from [GitHub Releases](https://github.com/bintis/calico/releases):

```bash
cd ~/Downloads
sudo apt install ./calico-shell_*_amd64.deb
```

*(Optional)* For `Tab`-expanded candidate grids, also install `calico-fcitx5-grid_*_amd64.deb` from the same release:

```bash
sudo apt install ./calico-fcitx5-grid_*_amd64.deb
```

The package installs `/usr/lib/x86_64-linux-gnu/fcitx5/libcalicogrid.so` and needs Fcitx5 5.1.19 or later (the Ubuntu 26.04 version). Restart Fcitx5 after you install it.

Verify Vulkan works inside a graphical session with `vulkaninfo --summary`.

### Step 2: Wayland Compositor Options on Stable Ubuntu

**Important (verified on Ubuntu 26.04 LTS)**: The stock Ubuntu 26.04 `apt` repositories do **not** carry `niri` or `cosmic-comp` at all, and they carry only **Hyprland 0.53**, which is too old for `calico-shell` (the driver needs Hyprland 0.57+). You cannot `apt install` a supported compositor on Ubuntu 26.04. Pick one of the two working paths below.

- **Option A (Recommended on Ubuntu): `niri` from the niri official PPA**

  The niri upstream documents the `duxlabs/dux-repo` PPA for Ubuntu 25.10 and newer (it publishes niri 26.04 for resolute):

  ```bash
  sudo add-apt-repository ppa:duxlabs/dux-repo
  sudo apt update
  sudo apt install -y niri xwayland-satellite xdg-desktop-portal-gnome
  ```

  Log out, choose **niri** in the display manager session list, and log back in. On a fresh niri install, the first run of `calico-shell` writes the canonical `~/.config/niri/config.kdl` automatically (the upstream default `spawn-at-startup "waybar"` line is replaced; install nothing extra). If you already have your own `config.kdl`, `calico-shell` only reads and analyzes it, and the onboarding guide shows the real binding and the conflicts of each key. It never modifies your file. If you want the canonical keys, click "Write recommended keys" in the guide. The write first backs the file up as `config.kdl.calico-backup`.

  For reference, the canonical keys in `~/.config/niri/config.kdl` look like this:

  ```kdl
  spawn-at-startup "fcitx5" "-d"
  spawn-at-startup "calico-shell"

  environment {
      XDG_CURRENT_DESKTOP "niri"
      GDK_BACKEND "wayland"
      QT_QPA_PLATFORM "wayland"
      ELECTRON_OZONE_PLATFORM_HINT "wayland"
  }

  binds {
      Mod+Return { spawn "gnome-terminal"; }
      Mod+R { spawn "calico-shell" "launcher" "toggle"; }
      Mod+V { spawn "calico-shell" "clipboard" "toggle"; }
      Mod+I { spawn "calico-shell" "settings"; }
      Mod+E { spawn "calico-shell" "edit" "toggle"; }
      Mod+Q { close-window; }
      Mod+S { toggle-overview; }
      Alt+Tab { spawn "calico-shell" "switcher" "next"; }
      Alt+Shift+Tab { spawn "calico-shell" "switcher" "prev"; }
      XF86AudioRaiseVolume allow-when-locked=true { spawn "calico-shell" "volume" "up"; }
      XF86AudioLowerVolume allow-when-locked=true { spawn "calico-shell" "volume" "down"; }
      XF86AudioMute allow-when-locked=true { spawn "calico-shell" "volume" "mute"; }
  }

  include optional=true "~/.config/calico-shell/appearance.kdl"
  ```

  `include` needs niri 25.11 or newer, `optional=true` needs niri 26.04 or newer.

- **Option B (Hyprland on Ubuntu)**:
  Ubuntu stock `apt` repos carry only Hyprland 0.53, and upstream Hyprland publishes source archives only. For the full Hyprland 0.57+ experience on Ubuntu, either build Hyprland 0.57+ from source yourself and reuse the Arch `hyprland.lua` above, or install the standalone Nix package manager (it does not touch the Ubuntu system) and use the flake packages of this repository:

  ```bash
  # one-time: install Nix (https://nixos.org/download/) and enable flakes, then:
  nix profile add github:bintis/calico#hyprland-calico
  ```

  `hyprland-calico` is Hyprland 0.57 built with the Calico patch set. Start it from a TTY or point your display manager at `~/.nix-profile/bin/Hyprland`.

  Either way, two details differ from Arch:
  - The polkit authentication agent on Ubuntu comes from the `policykit-1-gnome` package and lives at `/usr/lib/policykit-1-gnome/polkit-gnome-authentication-agent-1` (not `/usr/lib/polkit-gnome/...` and not `/usr/libexec/...`).
  - Replace the terminal example `kitty` with the terminal you actually installed (`gnome-terminal`, `kitty`, or `foot` are all in the Ubuntu repos).

### Step 3: Set Fcitx5 as Default on Ubuntu

1. Set `~/.config/fcitx5/config`:
   ```ini
   [Behavior/DisabledAddons]
   0=classicui
   ```
2. Select Fcitx5 over IBus and re-login:
   ```bash
   im-config -n fcitx5
   ```

### Step 4: Diagnostics & Onboarding HUD Controls

```bash
calicoctl state                 # Active compositor driver & running surfaces
calicoctl log on                # Enable rotated file log (~/.local/state/calico-shell/calico-shell.log)
calicoctl log level debug       # Set runtime verbosity
calicoctl log path              # Print log file location
calicoctl guide open            # Re-open the Onboarding & Keybindings HUD
```
