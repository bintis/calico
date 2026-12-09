# Clean Stable Arch Linux & Ubuntu Example Setup Guide

**English** | [简体中文](distros-arch-ubuntu.zh-CN.md) · [Manual Hyprland Guide](hyprland-manual-setup.md) · [← Back to Install Guide](install.md)

This guide gives clean, reproducible example setups for **fresh current-stable Arch Linux** and **Ubuntu (24.04 LTS / 25.04)** installations—covering packages, Vulkan drivers, Fcitx5 Kimpanel IME, compositor starter configs, and a baseline `~/.config/calico-shell/shell.toml`.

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
  noto-fonts noto-fonts-cjk noto-fonts-emoji ttf-inter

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

### Step 5: Starter `~/.config/hypr/hyprland.conf` (Stock Upstream Arch Hyprland)

```ini
monitor=,preferred,auto,auto

env = XDG_CURRENT_DESKTOP,Hyprland
env = XDG_SESSION_TYPE,wayland
env = GDK_BACKEND,wayland
env = QT_QPA_PLATFORM,wayland
env = SDL_VIDEODRIVER,wayland
env = ELECTRON_OZONE_PLATFORM_HINT,wayland
env = FCITX_NO_X11,1

exec-once = dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP
exec-once = /usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1
exec-once = fcitx5 -d
exec-once = calico-shell

general {
    border_size = 1
    gaps_in = 6
    gaps_out = 10
    layout = dwindle
    col.active_border = rgba(ffffff24)
    col.inactive_border = rgba(ffffff0d)
    resize_on_border = true
}

decoration {
    rounding = 16
    blur {
        enabled = true
        size = 6
        passes = 3
        vibrancy = 0.17
        popups = true
        input_methods = true
    }
}

layerrule = blur on, ignore_alpha 0.12, no_anim on, match:namespace ^(calico-bar|calico-dock)$
layerrule = blur on, ignore_alpha 0.25, no_anim on, match:namespace ^calico-(popup|menu|notifications|osd|launcher|clipboard|ime|guide)$
layerrule = blur on, ignore_alpha 0.50, no_anim on, match:namespace ^calico-switcher$
layerrule = no_anim on, match:namespace ^calico-(genie|edit|power)$
windowrule = float on, center on, match:class ^com\.calico\.Settings$

$mainMod = SUPER
bind = $mainMod, Return, exec, kitty
bind = $mainMod, R, exec, calico-shell launcher toggle
bind = $mainMod, slash, exec, calico-shell launcher toggle
bind = $mainMod, V, exec, calico-shell clipboard toggle
bind = $mainMod, comma, exec, calico-shell settings
bind = $mainMod, L, exec, calico-shell lock
bind = $mainMod, M, exec, calico-shell minimize
bind = $mainMod, Q, killactive
bind = $mainMod, G, togglefloating
bind = $mainMod, F, fullscreen, 0
bind = $mainMod, Space, exec, fcitx5-remote -t
bind = ALT, Tab, exec, calico-shell switcher next
bind = ALT SHIFT, Tab, exec, calico-shell switcher prev

bindel = , XF86AudioRaiseVolume, exec, calico-shell volume up
bindel = , XF86AudioLowerVolume, exec, calico-shell volume down
bindl  = , XF86AudioMute, exec, calico-shell volume mute
bindel = , XF86MonBrightnessUp, exec, brightnessctl set +5%
bindel = , XF86MonBrightnessDown, exec, brightnessctl set 5%-

bind = $mainMod, left,  movefocus, l
bind = $mainMod, right, movefocus, r
bind = $mainMod, up,    movefocus, u
bind = $mainMod, down,  movefocus, d
bind = $mainMod, 1, workspace, 1
bind = $mainMod, 2, workspace, 2
bind = $mainMod, 3, workspace, 3
bind = $mainMod, 4, workspace, 4
bind = $mainMod, 5, workspace, 5
bind = $mainMod SHIFT, 1, movetoworkspace, 1
bind = $mainMod SHIFT, 2, movetoworkspace, 2
bind = $mainMod SHIFT, 3, movetoworkspace, 3
bind = $mainMod SHIFT, 4, movetoworkspace, 4
bind = $mainMod SHIFT, 5, movetoworkspace, 5

bindm = $mainMod, mouse:272, movewindow
bindm = $mainMod, mouse:273, resizewindow
```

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

## 2. Ubuntu Current Stable (24.04 LTS Noble / 25.04)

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
      Mod+Slash { spawn "calico-shell" "launcher" "toggle"; }
      Mod+V { spawn "calico-shell" "clipboard" "toggle"; }
      Mod+Comma { spawn "calico-shell" "settings"; }
      Mod+L { spawn "calico-shell" "lock"; }
      Alt+Tab { spawn "calico-shell" "switcher" "next"; }
      Alt+Shift+Tab { spawn "calico-shell" "switcher" "prev"; }
      XF86AudioRaiseVolume allow-when-locked=true { spawn "calico-shell" "volume" "up"; }
      XF86AudioLowerVolume allow-when-locked=true { spawn "calico-shell" "volume" "down"; }
      XF86AudioMute allow-when-locked=true { spawn "calico-shell" "volume" "mute"; }
  }

  include optional=true "~/.config/calico-shell/appearance.kdl"
  ```

- **Option B (Hyprland on Ubuntu)**:
  Ubuntu 24.04 stock `apt` repos do not carry Hyprland 0.57+. Either install a current Hyprland PPA / build from source and reuse the Arch `hyprland.conf` above (replacing `/usr/lib/polkit-gnome/...` with `/usr/libexec/polkit-gnome-authentication-agent-1`), or install standalone Nix and run `nix run github:bintis/calico#hyprland-calico`.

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
