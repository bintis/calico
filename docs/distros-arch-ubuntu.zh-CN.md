# Arch Linux 与 Ubuntu 纯净稳定版完整示例配置指南

[English](distros-arch-ubuntu.md) | **简体中文** · [Hyprland 完整手动指南](hyprland-manual-setup.zh-CN.md) · [← 返回安装教程](install.zh-CN.md)

本文档面向**全新安装（或纯净桌面）的当前稳定版 Arch Linux 与 Ubuntu 26.04 LTS 用户**，给出可以直接复制使用的安装命令、显卡 Vulkan / Wayland 环境准备、Fcitx5 输入法配置、合成器配置与 `calico-shell` 示例配置文件。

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
  kitty noto-fonts noto-fonts-cjk noto-fonts-emoji inter-font

# 启用网络管理（只安装不启动的话，栏上的网络菜单是空的）
sudo systemctl enable --now NetworkManager

# （若偏爱滚动平铺 niri，把 hyprland xdg-desktop-portal-hyprland 替换为
#  niri xdg-desktop-portal-gnome xwayland-satellite。
#  Arch 的 niri 包自带 /usr/share/xdg-desktop-portal/niri-portals.conf，内容为 default=gnome;gtk;。
#  所以 niri 用 GNOME portal 录屏，不用 xdg-desktop-portal-wlr。xwayland-satellite 运行 X11 程序。）

# 3) Fcitx5 输入法（Rime / 中文拼音）
sudo pacman -S --needed fcitx5 fcitx5-rime fcitx5-chinese-addons
```

### 2. 安装 `calico-shell` 与可选 `addons/`

```bash
# 从 GitHub Releases 下载 Arch 预编译包并安装（自动拉取剩余共享库依赖）
cd ~/Downloads
sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst
```

（可选）如需在原版 Fcitx5 下开启 **`Tab` 展开 3×3 / 5×9 九宫格**，从同一个 Release 下载并安装 `calico-fcitx5-grid-*-x86_64.pkg.tar.zst`：

```bash
sudo pacman -U ./calico-fcitx5-grid-*-x86_64.pkg.tar.zst
```

该包安装 `/usr/lib/fcitx5/libcalicogrid.so` 和 `/usr/share/fcitx5/addon/calicogrid.conf`。安装后重启 Fcitx5（`fcitx5 -r -d`）。Fcitx5 日志会显示 `Loaded addon calicogrid`。

（可选）在原版 Hyprland 上，如需让原生 `text-input-v3` 程序的候选条跟随文字光标，安装 `calico-hypr-ime-cursor`。不安装时，候选条显示在当前窗口左下角：

```bash
sudo pacman -U ./calico-hypr-ime-cursor-*-x86_64.pkg.tar.zst
```

该包安装 `/usr/lib/libhypr-ime-cursor.so`。Calico 生成的 `~/.config/calico-shell/hyprland.lua`（第 5 步引入）在 Hyprland 没有光标补丁时自动加载它。v0.1.0 包按 Arch `hyprland 0.57.2-4` 编译。Hyprland 版本不同时，插件报 `hypr-ime-cursor ABI mismatch` 并停止加载。Hyprland 更新后，请换用匹配的包。

如需从本仓库源码编译九宫格插件：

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

### 5. Arch 示例 `~/.config/hypr/hyprland.lua`（原生 Hyprland 0.57+ 直接使用）

**Hyprland 0.57 起只读 Lua 配置**（`~/.config/hypr/hyprland.lua`）。旧的 `hyprland.conf` 格式会被完全忽略，不要再用。

关于快捷键：`calico-shell` 内置一套统一键位表（见下表）。规则是：

- **全新安装**（`~/.config/hypr/hyprland.lua` 还不存在）：`calico-shell` 首次运行时会自动写入下面这份完整配置，包括快捷键。**这一步只发生在文件不存在时。**
- **已有配置**：`calico-shell` 只读取、分析你的配置，并在新手引导里显示每个快捷键的实际绑定与冲突；**不会修改你的文件**。如果想改用官方键位，在引导界面点击「写入推荐键位」即可（写入前会自动备份为 `hyprland.lua.calico-backup`）。

```lua
-- ~/.config/hypr/hyprland.lua
hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })

-- 截图工具免每次弹权限框（Hyprland 0.57 起 grim/slurp 需要显式许可）
hl.permission("/usr/(bin|local/bin)/grim", "screencopy", "allow")
hl.permission("/usr/(lib|libexec|lib64)/xdg-desktop-portal-hyprland", "screencopy", "allow")

hl.env("XDG_CURRENT_DESKTOP", "Hyprland")
hl.env("XDG_SESSION_TYPE", "wayland")
hl.env("GDK_BACKEND", "wayland")
hl.env("QT_QPA_PLATFORM", "wayland")
hl.env("SDL_VIDEODRIVER", "wayland")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "wayland")
hl.env("FCITX_NO_X11", "1")

-- 自启动（Lua 配置里没有 exec-once，用 hyprland.start 事件）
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

-- calico-shell 图层标准模糊规则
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

-- calico-shell 统一键位（与新手引导、niri 版一致）
hl.bind("SUPER + Return", hl.dsp.exec_cmd("kitty"))
hl.bind("SUPER + R",      hl.dsp.exec_cmd("calico-shell launcher toggle"))
hl.bind("SUPER + V",      hl.dsp.exec_cmd("calico-shell clipboard toggle"))
hl.bind("SUPER + I",      hl.dsp.exec_cmd("calico-shell settings"))
hl.bind("SUPER + E",      hl.dsp.exec_cmd("calico-shell edit toggle"))
hl.bind("SUPER + Q",      hl.dsp.window.close())
hl.bind("ALT + Tab",      hl.dsp.exec_cmd("calico-shell switcher next"))
hl.bind("ALT + SHIFT + Tab", hl.dsp.exec_cmd("calico-shell switcher prev"))
hl.bind("SUPER + Space",  hl.dsp.exec_cmd("fcitx5-remote -t"))

-- 窗口总览需要 hymission 插件（可选）；装了插件才绑定 SUPER+S
if hl.plugin and hl.plugin.hymission then
    hl.bind("SUPER + S", function () hl.plugin.hymission.toggle("forceall") end)
end

-- 音量与亮度（带 OSD）
hl.bind("XF86AudioRaiseVolume",  hl.dsp.exec_cmd("calico-shell volume up"),   { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume",  hl.dsp.exec_cmd("calico-shell volume down"), { locked = true, repeating = true })
hl.bind("XF86AudioMute",         hl.dsp.exec_cmd("calico-shell volume mute"), { locked = true })
hl.bind("XF86MonBrightnessUp",   hl.dsp.exec_cmd("brightnessctl set +5%"),    { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("brightnessctl set 5%-"),    { locked = true, repeating = true })

-- 窗口焦点与工作区 1..5
for _, d in ipairs({ "left", "right", "up", "down" }) do
    hl.bind("SUPER + " .. d, hl.dsp.focus({ direction = d }))
end
for i = 1, 5 do
    hl.bind("SUPER + " .. i,       hl.dsp.focus({ workspace = i }))
    hl.bind("SUPER + SHIFT + " .. i, hl.dsp.window.move({ workspace = i }))
end

hl.bind("SUPER + mouse:272", hl.dsp.window.drag(),   { mouse = true })
hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })

-- 让设置中心与快捷键编辑的结果自动生效（务必放在文件最末尾）
local cfgDir = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/calico-shell"
pcall(dofile, cfgDir .. "/hyprland.lua")
pcall(dofile, cfgDir .. "/binds.lua")
pcall(dofile, cfgDir .. "/window-rules.lua")
```

> **注意**：Hyprland 对拼错或未知的键报告 `unknown config key '…'`，并给出文件和行号。登录前运行 `Hyprland --verify-config`，列出这些错误。再对照官方示例 `/usr/share/hypr/hyprland.lua` 检查拼写。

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
# 分岛：天气在左侧，Dock 在中间，状态在右侧。
# 设置 "beside_dock = false" 可使用顶栏边缘的悬浮分岛。
islands = true

[dock]
# Dock 显示当前应用的名称，或正在播放的歌曲。
# 使用这种分岛时，Dock 保持显示。可用 autohide 修改。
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

> 首次启动后会弹出 **新手引导与快捷键 HUD**（支持点击卡片直接启动对应界面，也可在下方切换风格预设或点击“不再显示”关闭）。

---

## 二、Ubuntu（当前稳定版：26.04 LTS Resolute）

### 1. 安装基础依赖与 `.deb` 包

在纯净 Ubuntu 26.04 LTS 下安装 Vulkan、Wayland 字体、Emoji 字体、Fcitx5、音频控制及 `calico-shell`：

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

（可选）如需 `Tab` 展开九宫格，再安装同一个 Release 中的 `calico-fcitx5-grid_*_amd64.deb`：

```bash
sudo apt install ./calico-fcitx5-grid_*_amd64.deb
```

该包安装 `/usr/lib/x86_64-linux-gnu/fcitx5/libcalicogrid.so`，需要 Fcitx5 5.1.19 或更高版本（Ubuntu 26.04 自带版本）。安装后重启 Fcitx5。

> **提示**：检查 Vulkan 是否就绪：`vulkaninfo --summary` 应正常列出你的 GPU（NVIDIA 用户请确认已通过「附加驱动」安装闭源驱动并具备 `libnvidia-gl-*` / Vulkan ICD）。

### 2. Wayland 合成器选择（Ubuntu 稳定版注意事项）

**重要（已在 Ubuntu 26.04 LTS 实机核实）**：Ubuntu 26.04 官方 `apt` 仓库**完全没有** `niri` 和 `cosmic-comp`；`hyprland` 只有 **0.53** 版本，对 `calico-shell` 来说太旧（驱动需要 Hyprland 0.57+）。因此 Ubuntu 26.04 上**无法直接用 `apt install` 装出受支持的合成器**。请从下面两条可行路径中选一条。

- **方式 A（推荐）：通过 niri 官方文档指定的 PPA 安装 niri**

  niri 上游官方文档为 Ubuntu 25.10 及以上指定 `duxlabs/dux-repo` PPA（该 PPA 已为 resolute 发布 niri 26.04）：

  ```bash
  sudo add-apt-repository ppa:duxlabs/dux-repo
  sudo apt update
  sudo apt install -y niri xwayland-satellite xdg-desktop-portal-gnome
  ```

  注销后在显示管理器的会话列表里选择 **niri** 重新登录。全新安装时，`calico-shell` 首次运行会自动写入规范版 `~/.config/niri/config.kdl`（上游默认的 `spawn-at-startup "waybar"` 会被替换，无需额外安装任何组件）。如果你已有自己的 `config.kdl`，`calico-shell` 只读取分析、绝不修改；新手引导会列出每个快捷键的实际绑定和冲突。如需改用官方键位，在引导界面点击「写入推荐键位」即可（写入前自动备份为 `config.kdl.calico-backup`）。

  规范版 `~/.config/niri/config.kdl` 内容如下，仅供参考：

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

    // 保留 calico-shell 设置中心写入的圆角/间距/动画规则（放在最末尾）
    include optional=true "~/.config/calico-shell/appearance.kdl"
    ```

    `include` 需要 niri 25.11 以上，`optional=true` 需要 niri 26.04 以上。

- **方式 B（Ubuntu 上用 Hyprland）**：
  - Ubuntu 官方源中的 Hyprland 只有 0.53，上游也只发布源码包。如需在 Ubuntu 上运行 Hyprland 0.57+ 完整体验，可自行从源码编译 Hyprland 0.57+ 并复用上方 Arch Linux 第 5 节的 `hyprland.lua`；或者安装独立 **Nix 包管理器**（不影响 Ubuntu 原生系统），使用本仓库的 flake 包：
    ```bash
    # 一次性：安装 Nix（https://nixos.org/download/）并启用 flakes，然后：
    nix profile add github:bintis/calico#hyprland-calico
    ```
    `hyprland-calico` 是打了 Calico 补丁集的 Hyprland 0.57。可从 TTY 启动它，或将显示管理器指向 `~/.nix-profile/bin/Hyprland`。
  - 无论哪条路，与 Arch 相比有两处不同：
    - Ubuntu 的 polkit 认证代理来自 `policykit-1-gnome` 软件包，路径是 `/usr/lib/policykit-1-gnome/polkit-gnome-authentication-agent-1`（不是 `/usr/lib/polkit-gnome/...`，也不是 `/usr/libexec/...`）。
    - 终端示例 `kitty` 换成你实际安装的终端（`gnome-terminal`、`kitty`、`foot` 都在 Ubuntu 仓库中）。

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
