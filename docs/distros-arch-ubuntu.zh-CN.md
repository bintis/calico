# Arch Linux 与 Ubuntu 纯净稳定版完整示例配置指南

[English](distros-arch-ubuntu.md) | **简体中文** · [Hyprland 完整手动指南](hyprland-manual-setup.zh-CN.md) · [← 返回安装教程](install.zh-CN.md)

本文档面向**全新安装（或纯净桌面）的当前稳定版 Arch Linux 与 Ubuntu（24.04 LTS / 25.04）用户**，给出可以直接复制使用的安装命令、显卡 Vulkan / Wayland 环境准备、Fcitx5 输入法配置、合成器配置与 `calico-shell` 示例配置文件。

---

## 一、Arch Linux（当前稳定版 `[extra]` 官方仓库）

### 1. 安装基础依赖与合成器

在纯净 Arch Linux 下，建议安装原生 Wayland 字体、Vulkan 驱动、合成器（以 **Hyprland** 或 **niri** 为例）、输入法与基础工具：

```bash
# 1) 显卡 Vulkan 驱动（按自己的硬件三选一）
sudo pacman -S --needed vulkan-intel          # Intel 核显/独显
# sudo pacman -S --needed vulkan-radeon       # AMD 显卡
# sudo pacman -S --needed nvidia-utils        # NVIDIA 专有驱动

# 2) Wayland 合成器 + Portal + 截图/声音/亮度/网络工具
sudo pacman -S --needed \
  hyprland xdg-desktop-portal-hyprland xdg-desktop-portal-gtk \
  wl-clipboard grim slurp hyprpicker brightnessctl playerctl \
  networkmanager pipewire wireplumber polkit-gnome \
  noto-fonts noto-fonts-cjk noto-fonts-emoji ttf-inter

# （若偏爱滚动平铺 niri，可将 hyprland 替换为 niri xdg-desktop-portal-wlr）

# 3) Fcitx5 输入法（Rime / 中文拼音）
sudo pacman -S --needed fcitx5 fcitx5-rime fcitx5-chinese-addons
```

### 2. 安装 `calico-shell` 与可选 `addons/`

```bash
# 从 GitHub Releases 下载 Arch 预编译包并安装（自动拉取剩余共享库依赖）
cd ~/Downloads
sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst
```

（可选）如需在原版 Fcitx5 下开启 **`Tab` 展开 3×3 / 5×9 九宫格**，从本仓库源码编译 `fcitx5-calico-grid`：

```bash
sudo pacman -S --needed cmake ninja extra-cmake-modules base-devel fcitx5
git clone https://github.com/bintis/calico.git && cd calico
cmake -B build-grid addons/fcitx5-calico-grid -G Ninja -DCMAKE_INSTALL_PREFIX=/usr
cmake --build build-grid
sudo cmake --install build-grid
```

### 3. 开启 Fcitx5 无头 Kimpanel（禁用 `classicui`）

编辑 `~/.config/fcitx5/config`：

```ini
[Behavior/DisabledAddons]
0=classicui
```

如使用 Rime 并希望 `Tab` 展开时一页显示 5×9 = 45 个候选词，新建/编辑 `~/.local/share/fcitx5/rime/default.custom.yaml`：

```yaml
patch:
  menu/page_size: 45
```

### 4. 配置 Portal（`~/.config/xdg-desktop-portal/hyprland-portals.conf`）

```ini
[preferred]
default=hyprland;gtk
org.freedesktop.impl.portal.ScreenCast=hyprland
org.freedesktop.impl.portal.Screenshot=hyprland;gtk
org.freedesktop.impl.portal.GlobalShortcuts=hyprland
org.freedesktop.impl.portal.Settings=gtk
```

### 5. Arch 示例 `~/.config/hypr/hyprland.conf`（原生稳定版可直接使用）

> 若你使用的是官方原版 Hyprland 0.57+ 并且希望启用 Lua，可参考 [Hyprland 手动指南](hyprland-manual-setup.zh-CN.md)；下方是**不打任何内核/WM 补丁**的经典 `.conf` 纯净配置，复制即可登录使用：

```ini
# ~/.config/hypr/hyprland.conf
monitor=,preferred,auto,auto

env = XDG_CURRENT_DESKTOP,Hyprland
env = XDG_SESSION_TYPE,wayland
env = GDK_BACKEND,wayland
env = QT_QPA_PLATFORM,wayland
env = SDL_VIDEODRIVER,wayland
env = ELECTRON_OZONE_PLATFORM_HINT,wayland
env = FCITX_NO_X11,1

# 自启动服务与 calico-shell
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

# calico-shell 图层标准模糊规则
layerrule = blur on, ignore_alpha 0.12, no_anim on, match:namespace ^(calico-bar|calico-dock)$
layerrule = blur on, ignore_alpha 0.25, no_anim on, match:namespace ^calico-(popup|menu|notifications|osd|launcher|clipboard|ime|guide)$
layerrule = blur on, ignore_alpha 0.50, no_anim on, match:namespace ^calico-switcher$
layerrule = no_anim on, match:namespace ^calico-(genie|edit|power)$
windowrule = float on, center on, match:class ^com\.calico\.Settings$

# 基础快捷键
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

# 音量与亮度（带 OSD）
bindel = , XF86AudioRaiseVolume, exec, calico-shell volume up
bindel = , XF86AudioLowerVolume, exec, calico-shell volume down
bindl  = , XF86AudioMute, exec, calico-shell volume mute
bindel = , XF86MonBrightnessUp, exec, brightnessctl set +5%
bindel = , XF86MonBrightnessDown, exec, brightnessctl set 5%-

# 窗口焦点与工作区 1..9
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

### 6. 示例 `~/.config/calico-shell/shell.toml`（Arch / Ubuntu 通用纯净默认增强版）

```toml
version = 1

[appearance]
language = "zh"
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

> 首次启动后会弹出 **新手引导与快捷键 HUD**（支持点击卡片直接启动对应界面，也可在下方切换风格预设或点击“不再显示”关闭）。

---

## 二、Ubuntu（当前稳定版：24.04 LTS Noble / 25.04）

### 1. 安装基础依赖与 `.deb` 包

在纯净 Ubuntu 24.04 LTS / 25.04 下安装 Vulkan、Wayland 字体、Emoji 字体、Fcitx5、音频控制及 `calico-shell`：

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

下载并安装 Calico `.deb` 包：

```bash
cd ~/Downloads
sudo apt install ./calico-shell_*_amd64.deb
```

> **提示**：检查 Vulkan 是否就绪：`vulkaninfo --summary` 应正常列出你的 GPU（NVIDIA 用户请确认已通过「附加驱动」安装闭源驱动并具备 `libnvidia-gl-*` / Vulkan ICD）。

### 2. Wayland 合成器选择（Ubuntu 稳定版注意事项）

Ubuntu 官方 `apt` 仓库中是否自带新版 Hyprland / niri 取决于具体版本与 PPA/Backports：

- **方式 A（推荐，开箱即用）：使用 **niri** 或 **COSMIC (`cosmic-comp`)****：
  - 若已安装 `niri`，直接编辑 `~/.config/niri/config.kdl`：

    ```kdl
    // ~/.config/niri/config.kdl
    spawn-at-startup "fcitx5" "-d"
    spawn-at-startup "calico-shell"

    environment {
        XDG_CURRENT_DESKTOP "niri"
        GDK_BACKEND "wayland"
        QT_QPA_PLATFORM "wayland"
        ELECTRON_OZONE_PLATFORM_HINT "wayland"
    }

    binds {
        Mod+Return { spawn "gnome-terminal"; } // 或 kitty / foot / ghostty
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

    // 保留 calico-shell 设置中心写入的圆角/间距/动画规则（放在最末尾）
    include optional=true "~/.config/calico-shell/appearance.kdl"
    ```

- **方式 B（Ubuntu 上用 Hyprland）**：
  - Ubuntu 24.04 官方源中的 Hyprland 版本较旧或未收录最新 0.57+；如需在 Ubuntu 上运行 Hyprland 0.57+ 完整体验，可通过第三方/自编译新版 Hyprland，或直接安装独立 **Nix 包管理器**（不影响 Ubuntu 原生系统）一键拉起 `calico-suite`：
    ```bash
    nix run github:bintis/calico#hyprland-calico
    ```
  - 如使用标准 Hyprland，`hyprland.conf` 与上方 Arch Linux 第 5 节完全通用（仅将终端示例 `kitty` 换为你安装的终端，并将 Polkit Agent 路径改为 Ubuntu 的 `/usr/libexec/polkit-gnome-authentication-agent-1`）。

### 3. Ubuntu 下 Fcitx5（禁用 `classicui` + Kimpanel）

1. 编辑 `~/.config/fcitx5/config` 禁用自带弹窗前端：
   ```ini
   [Behavior/DisabledAddons]
   0=classicui
   ```
2. 确认 Ubuntu 会话不使用 `ibus` 抢占输入法：
   ```bash
   im-config -n fcitx5
   ```
3. 重启后运行 `busctl --user list | grep impanel`，看到 `org.kde.impanel` 即表示 `calico-shell` 已正常接管 Fcitx5 候选框（支持彩色 Emoji 显示）。

### 4. 日志与排障命令

如在纯净系统遇到界面或驱动问题，可直接通过 CLI 或在 **设置 → 高级** 开启文件日志排查：

```bash
calicoctl state                 # 查看当前激活合成器驱动与面状态
calicoctl log on                # 开启运行日志
calicoctl log level debug       # 调到 debug 级别
calicoctl log path              # 输出日志文件路径（默认 ~/.local/state/calico-shell/calico-shell.log）
calicoctl guide open            # 手动重新打开新手引导与快捷键 HUD
```
