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

*(Prefer **niri** instead of Hyprland? Swap `hyprland xdg-desktop-portal-hyprland` for `niri xdg-desktop-portal-wlr` and see the niri config snippet in the Ubuntu section below.)*

### Step 2: Install `calico-shell` (+ Optional `fcitx5-calico-grid`)

Download `calico-shell-*-x86_64.pkg.tar.zst` from [GitHub Releases](https://github.com/bintis/calico/releases):

```bash
cd ~/Downloads
sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst
```

*(Optional)* Build `fcitx5-calico-grid` for `Tab`-expanded 3×3 / 5×9 candidate grids:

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

> **Note**: `hl.config` **silently ignores** misspelled keys; there is no error. When a setting does not apply, compare the spelling with the stock example `/usr/share/hypr/hyprland.lua`.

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
position = "top"
style = "pill"
islands = true
island_look = "separate"
capsule_mode = "smart"
height = 32

[dock]
enabled = true
style = "glass"
autohide = "auto"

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

Verify Vulkan works inside a graphical session with `vulkaninfo --summary`.

### Step 2: Wayland Compositor Options on Stable Ubuntu

- **Option A (Recommended on Ubuntu): `niri` or `cosmic-comp`**
  Example `~/.config/niri/config.kdl`:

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
  Ubuntu stock `apt` repos do not carry Hyprland 0.57+. Either install a current Hyprland PPA / build from source and reuse the Arch `hyprland.lua` above (replacing `/usr/lib/polkit-gnome/...` with `/usr/libexec/polkit-gnome-authentication-agent-1`), or install standalone Nix and run `nix run github:bintis/calico#hyprland-calico`.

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
