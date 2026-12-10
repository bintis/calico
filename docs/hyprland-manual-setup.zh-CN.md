# Hyprland 完整手动复现与 NixOS User Flake（默认关闭）配置指南

[English](hyprland-manual-setup.md) | **简体中文** · [Arch / Ubuntu 纯净系统指南](distros-arch-ubuntu.zh-CN.md) · [← 返回 README](../README.zh-CN.md)

本文档基于当前 Calico + Hyprland 系统会话架构，详细列出**从零手动配置整套 Calico Hyprland 组合**所需的全部组件、补丁、Lua/CONF 配置、`shell.toml` 示例与环境脚本，并额外提供一份**面向普通 NixOS 用户的独立 `flake.nix` 模板（Calico 会话栈默认关闭、按需启用）**。

> **说明**：如果你只需要基础顶栏/程序坞/启动器/切换器，官方未打补丁的 Hyprland 即可直接运行 `calico-shell`（详见 [安装指南](install.zh-CN.md)）。本文档针对的是**完整复现“Calico 视觉与交互组合”**所需的全套细节。

---

## 一、完整 Hyprland 组合清单

当前 Hyprland 桌面组合由以下 7 个模块协同工作（源码与 Nix 定义均位于本仓库的 `config/`、`patches/`、`addons/`、`nix/calico-session.nix`）：

| 层级 | 组件 / 源码位置 | 作用 | 是否必需 |
|---|---|---|---|
| **1. 合成器** | Hyprland 0.57+（推荐启用 Lua 配置、关闭 XWayland） | 主窗口管理器；通过 `hyprland.lua` 与 `calico-shell` 联动 | 必需 |
| **2. 合成器补丁** | `patches/hyprland/*.patch` | ① `hyprland-ime-popup-motion.patch`（IME 弹窗动画速度）<br>② `hyprland-acrylic-skip-layers.patch`（`skip_layers = "^calico-"` 让 Shell 层走干净标准高斯模糊而窗口走 Acrylic）<br>③ `hyprland-ime-cursor-rect.patch`（向 Socket2 推送 `imecursor>>` 原生光标矩形） | 强烈建议（stock Hyprland 0.57 不打补丁也可运行；未打补丁时删去 `skip_layers` 和 `ime_popup_ms` 两行） |
| **3. 标题栏插件** | `hyprbars` + `patches/hyprbars/hyprbars-direct-actions.patch` | 仅在**浮动桌面模式**自动开启红绿灯标题栏（左对齐：`calico:close` / `calico-shell minimize` / `calico:maximize`），平铺模式自动隐藏 | 可选 |
| **4. 概览插件** | [`hymission`](https://github.com/gfhdhytghd/hymission) + `patches/hymission/*.patch` | Mission Control 式窗口总览（`Super+A` 全部工作区、`Super+Tab` 当前工作区、三指上滑手势） | 可选 |
| **5. 输入法组合** | 无头 Fcitx5 + Kimpanel + [`addons/fcitx5-calico-grid`](../addons/fcitx5-calico-grid) + [`addons/hypr-ime-cursor`](../addons/hypr-ime-cursor) | 禁用 `classicui`，由 `calico-shell` 原生接管 `org.kde.impanel`；`Tab` 展开 3×3 / 5×9 九宫格（含彩色 Emoji 渲染） | 推荐（中文输入法必需） |
| **6. 视觉资产与主题** | `neoline-icons` / `Cutefish` 图标 + `Materia-dark-trans-compact-wal` GTK 主题 + `Bibata-Modern-Ice` 光标 | 统一系统托盘、Shell 图标与半透明 GTK 程序配色 | 推荐 |
| **7. 外壳与热重载联动** | `calico-shell` + `grim` / `slurp` / `hyprpicker` + `xdg-desktop-portal-hyprland` + `xdg-desktop-portal-gtk` | Shell 自动生成 `~/.config/calico-shell/{hyprland,binds,window-rules}.lua`，实时应用设置与 Desktop Studio 编辑结果 | 必需 |

---

## 二、手动配置整套 Hyprland 组合

### 1. 纯 Wayland 与 Fcitx5 环境变量

在 Hyprland 启动前或 Lua 配置顶部写入以下环境变量（纯 Wayland 无 XWayland 模式；如果日常需要运行依赖 XWayland 的游戏或 Wine 软件，可删除 `xwayland.enabled = false` 并将 `FCITX_NO_X11` 改为允许 XWayland）：

```lua
-- ~/.config/hypr/hyprland.lua 顶部（或按需拆分为独立文件）
hl.env("XCURSOR_THEME", "Bibata-Modern-Ice")
hl.env("XCURSOR_SIZE", "32")
hl.env("HYPRCURSOR_SIZE", "32")

-- 纯 Wayland 会话与无头 Fcitx5
hl.env("GDK_BACKEND", "wayland")
hl.env("QT_QPA_PLATFORM", "wayland")
hl.env("SDL_VIDEODRIVER", "wayland")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "wayland")
hl.env("FCITX_NO_X11", "1")
```

### 2. 加载 Hyprland 插件（`hyprbars` / `hymission` / `hypr-ime-cursor`）

如果使用自己编译或发行版安装的 `.so` 插件，按实际路径在顶部加载（`calico-shell` 的热重载配置文件会自动识别 `hl.plugin.hyprbars` 与 `hl.plugin.hymission`）：

```lua
-- 按发行版/手动编译实际路径填写
pcall(hl.plugin.load, "/usr/lib/hyprland/libhyprbars.so")
pcall(hl.plugin.load, "/usr/lib/hyprland/libhymission.so")
-- addons/hypr-ime-cursor（仅用于未打 hyprland-ime-cursor-rect.patch 的 Hyprland）：
-- 第 5 步引入的 Calico 生成文件 hyprland.lua 会自动加载以下任一路径：
-- /usr/lib/libhypr-ime-cursor.so（Arch Release 包路径）、
-- /usr/lib/hyprland/libhypr-ime-cursor.so、/usr/local/lib/libhypr-ime-cursor.so。
-- 只有安装到其他路径时，才需要在这里手动加载：
-- pcall(hl.plugin.load, "/path/to/libhypr-ime-cursor.so")
```

### 3. 核心视觉、Acrylic 模糊、ColorSync 色彩管线与动画

以下参数完整复现当前组合中的：
- **1px 镜面边框**与**直角/自适应圆角**；
- **Acrylic 分层模糊**（窗户走 Acrylic + Refraction，而 `^calico-` 图层由 `skip_layers` 跳过 Acrylic，只保留干净的双层高斯模糊 + zui 自绘边框，避免底部锯齿与边缘发灰）；
- **FP16 + sRGB EOTF + EDID P3 + Auto-HDR + VRR** 色彩同步与渲染调度：

```lua
hl.config({
    xwayland = { enabled = false }, -- 如需 Wine / Steam / X11 应用请改为 true

    general = {
        border_size = 1,
        gaps_in     = 6,
        gaps_out    = 10,
        layout      = "scrolling", -- 与 calico-shell [tiling] mode = "scroll" 对齐
        col = {
            active_border   = "rgba(ffffff24)",
            inactive_border = "rgba(ffffff0d)",
        },
        resize_on_border        = true,
        hover_icon_on_border    = true,
        extend_border_grab_area = 15,
        snap = {
            enabled      = true,
            monitor_gap  = 10,
            window_gap   = 10,
            respect_gaps = true,
        },
    },

    dwindle   = { preserve_split = true },
    master    = { new_status = "master" },
    scrolling = {
        column_width             = 0.55,
        follow_focus             = 1,
        fullscreen_on_one_column = true,
    },

    decoration = {
        rounding         = 18,
        rounding_power   = 2.0,
        active_opacity   = 1.0,
        inactive_opacity = 1.0,
        shadow = {
            enabled        = true,
            range          = 30,
            render_power   = 3,
            offset         = { 0, 8 },
            scale          = 0.99,
            color          = "rgba(00000047)",
            color_inactive = "rgba(0000002b)",
        },
        blur = {
            enabled                   = true,
            variant                   = "acrylic", -- stock Hyprland 0.57 已支持 acrylic；只有 skip_layers 需要补丁
            size                      = 6,
            passes                    = 3,
            contrast                  = 1.04,
            brightness                = 0.96,
            noise                     = 0.025,
            vibrancy                  = 0.17,
            vibrancy_darkness         = 0.12,
            popups                    = true,
            popups_ignorealpha        = 0.15,
            input_methods             = true,
            input_methods_ignorealpha = 0.15,
            acrylic = {
                refraction  = 2,
                bulb        = 6,
                clarity     = 0.03,
                aberration  = 0.0,
                tint        = "rgba(1c1c1e16)",
                skip_layers = "^calico-", -- 需 hyprland-acrylic-skip-layers.patch；未打补丁可删除此行
            },
        },
    },

    render = {
        cm_enabled            = true,
        cm_sdr_eotf           = "srgb",
        cm_auto_hdr           = 2,
        use_fp16              = 1,
        fp16_sdr_tf           = 1,
        non_shader_cm         = 2,
        async_commit          = true,
        new_render_scheduling = true,
    },

    animations = {
        enabled      = true,
        ime_popup_ms = 180, -- 需 hyprland-ime-popup-motion.patch；未打补丁可删除此行
    },

    input = {
        kb_layout      = "us",
        follow_mouse   = 1,
        natural_scroll = false,
        touchpad       = { natural_scroll = true },
    },

    cursor = { no_warps = false },
    layers = { allow_new_top_layers_over_existing_fullscreen = true },

    misc = {
        force_default_wallpaper    = 0,
        disable_hyprland_logo      = true,
        disable_splash_rendering   = true,
        disable_watchdog_warning   = true,
        allow_session_lock_restore = true,
        background_color           = 0x141416,
        vrr                        = 1,
    },
})
```

### 4. Layer Rules 与 `hyprbars` / `hymission` 集成规则

为了让 `calico-shell` 各个表面拥有正确的模糊、忽略低 Alpha 阈值及禁用开关闪烁动画：

```lua
-- 栏与程序坞：low ignore_alpha 让薄玻璃同样通透
for _, ns in ipairs({ "calico-bar", "calico-dock" }) do
    hl.layer_rule({
        name = ns, match = { namespace = "^" .. ns .. "$" },
        blur = true, ignore_alpha = 0.12, no_anim = true,
    })
end

-- 弹窗、菜单、通知、OSD、启动器、剪贴板、输入法、引导 HUD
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

-- 冻结截图助手（先冻结再框选）
hl.layer_rule({
    name = "screenshot-helpers", match = { namespace = "^(hyprpicker|selection)$" },
    no_anim = true,
})

-- 设置窗口默认居中浮动
hl.window_rule({
    name = "calico-settings", match = { class = "^com\\.calico\\.Settings$" },
    float = true, center = true,
})

-- 桌面编辑模式与全局浮动开关共用的动态规则（calico-shell 运行时自动启用/停用）
calicoFloatingRule = hl.window_rule({
    name = "calico-floating-desktop", match = { class = ".*" }, float = true,
})
calicoFloatingRule:set_enabled(false)
```

左对齐红绿灯 `hyprbars` 配置（含自动排除原生 CSD 应用）：

```lua
if hl.plugin and hl.plugin.hyprbars then
    hl.window_rule({
        name = "calico-native-csd",
        match = {
            class = "^(com\\.calico\\.Settings|org\\.gnome\\..*|google-chrome|xdg-desktop-portal-.*)$",
        },
        ["hyprbars:no_bar"] = true,
    })

    hl.config({
        plugin = {
            hyprbars = {
                enabled                    = false, -- 切换到浮动桌面时由 calico-shell 自动打开
                bar_height                 = 30,
                bar_color                  = "rgba(1e1e20bf)",
                bar_blur                   = true,
                ["col.text"]               = "rgba(f5f5f7e6)",
                inactive_button_color      = "rgba(8e8e9359)",
                bar_text_size              = 12,
                bar_text_weight            = 500,
                bar_text_font              = "Inter",
                bar_text_align             = "center",
                bar_buttons_alignment      = "left",
                bar_padding                = 12,
                bar_button_padding         = 8,
                bar_part_of_window         = true,
                bar_precedence_over_border = true,
                icon_on_hover              = true,
                on_double_click            = "calico:maximize",
            },
        },
    })

    hl.plugin.hyprbars.add_button({ bg_color = "rgba(ff5f57ff)", fg_color = "rgba(4c0002d9)", size = 13, icon = "×", action = "calico:close" })
    hl.plugin.hyprbars.add_button({ bg_color = "rgba(febc2eff)", fg_color = "rgba(5c3c00d9)", size = 13, icon = "−", action = "calico-shell minimize" })
    hl.plugin.hyprbars.add_button({ bg_color = "rgba(28c840ff)", fg_color = "rgba(004d0dd9)", size = 13, icon = "+", action = "calico:maximize" })
end
```

### 5. 快捷键、手势、冻结截图与自启动收尾

在 `hyprland.lua` 末尾务必加载 `calico-shell` 生成的 3 个 Lua 片段，并启动后台常驻进程（`calico-shell`、无头 `fcitx5`、音频/媒体等）：

```lua
-- 动画曲线与速度（略，可按需调整 easeOutQuint / quick / almostLinear）
hl.curve("easeOutQuint", { type = "bezier", points = { {0.23, 1}, {0.32, 1} } })
hl.curve("almostLinear", { type = "bezier", points = { {0.5, 0.5}, {0.75, 1} } })
hl.curve("quick",        { type = "bezier", points = { {0.15, 0}, {0.1, 1} } })
hl.curve("linear",       { type = "bezier", points = { {0, 0}, {1, 1} } })

-- 核心交互快捷键
hl.bind("SUPER + Return",    hl.dsp.exec_cmd("ghostty"))
hl.bind("SUPER + R",         hl.dsp.exec_cmd("calico-shell launcher toggle"))
hl.bind("SUPER + slash",     hl.dsp.exec_cmd("calico-shell launcher toggle"))
hl.bind("SUPER + Super_L",   hl.dsp.exec_cmd("calico-shell launcher toggle"), { release = true })
hl.bind("SUPER + V",         hl.dsp.exec_cmd("calico-shell clipboard toggle"))
hl.bind("SUPER + comma",     hl.dsp.exec_cmd("calico-shell settings"))
hl.bind("SUPER + L",         hl.dsp.exec_cmd("calico-shell lock"))
hl.bind("SUPER + M",         hl.dsp.exec_cmd("calico-shell minimize"))
hl.bind("SUPER + Q",         hl.dsp.window.close())
hl.bind("SUPER + K",         hl.dsp.window.close())
hl.bind("SUPER + G",         hl.dsp.window.float({ action = "toggle" }))
hl.bind("SUPER + F",         hl.dsp.window.fullscreen({ mode = "fullscreen" }))
hl.bind("SUPER + W",         hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" }))
hl.bind("ALT + Tab",         hl.dsp.exec_cmd("calico-shell switcher next"))
hl.bind("ALT + SHIFT + Tab", hl.dsp.exec_cmd("calico-shell switcher prev"))
hl.bind("SUPER + Space",     hl.dsp.exec_cmd("fcitx5-remote -t"))

-- 方向焦点与交换、1-9 工作区、2% 缩放
for _, d in ipairs({ "left", "right", "up", "down" }) do
    hl.bind("SUPER + " .. d,           hl.dsp.focus({ direction = d }))
    hl.bind("SUPER + SHIFT + " .. d,   hl.dsp.window.swap({ direction = d }))
end
for i = 1, 9 do
    hl.bind("SUPER + " .. i,           hl.dsp.focus({ workspace = i, on_current_monitor = true }))
    hl.bind("SUPER + SHIFT + " .. i,   hl.dsp.window.move({ workspace = i }))
end

-- hymission 总览与触控板手势
if hl.plugin and hl.plugin.hymission then
    hl.config({
        plugin = {
            hymission = {
                selected_expand_scale = 1.04,
                hover_expand_scale    = 1.04,
                hover_relayout_animation = "windowsMove",
                show_focus_indicator  = 0,
            },
        },
    })
    hl.bind("SUPER + A",   function() hl.plugin.hymission.toggle("forceall") end)
    hl.bind("SUPER + Tab", function() hl.plugin.hymission.toggle() end)
    hl.gesture({ fingers = 3, direction = "up", action = function() hl.plugin.hymission.toggle("forceall") end })
end
hl.gesture({ fingers = 3, direction = "down", action = function() hl.exec_cmd("calico-shell launcher toggle") end })
hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })

-- 音量/亮度 OSD
hl.bind("XF86AudioRaiseVolume",  hl.dsp.exec_cmd("calico-shell volume up"),   { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume",  hl.dsp.exec_cmd("calico-shell volume down"), { locked = true, repeating = true })
hl.bind("XF86AudioMute",         hl.dsp.exec_cmd("calico-shell volume mute"), { locked = true })
hl.bind("XF86MonBrightnessUp",   hl.dsp.exec_cmd("brightnessctl set +5%"),     { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("brightnessctl set 5%-"),     { locked = true, repeating = true })

-- 自启动（如非 NixOS Calico 会话，需手动加上；Lua 配置没有 exec-once，用 hyprland.start 事件）
hl.on("hyprland.start", function ()
    hl.exec_cmd("calico-shell")
    hl.exec_cmd("fcitx5 -d")
end)

-- 让 calico-shell 设置中心与快捷键编辑器的结果自动生效（务必放在文件最末尾）
local cfgDir = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/calico-shell"
pcall(dofile, cfgDir .. "/hyprland.lua")
pcall(dofile, cfgDir .. "/binds.lua")
pcall(dofile, cfgDir .. "/window-rules.lua")
```

### 6. 配套 `~/.config/calico-shell/shell.toml` 示例（复刻当前紫色悬浮岛与滚动布局）

将以下内容保存为 `~/.config/calico-shell/shell.toml`，可立即复刻你当前的紫色主题、通透玻璃、独立悬浮岛顶栏、透明底栏与滚动/平铺混合工作区：

```toml
version = 1

[appearance]
language = "zh"
theme = "dark"
accent = "purple"
wallpaper_colors = true
icon_pack = "system"
icon_theme = "Cutefish"
gtk_theme = "Materia-dark-trans-compact-wal"
gtk_scheme = "follow"
cursor_theme = "Bibata-Modern-Ice"
shape = "pill"
ime_skin = "rect"
animations = true
reduce_motion = false
font_scale = 1
glass_opacity = 21
glass_tint = 83
glass_rim = 0
custom_bg = "#348EBB"
custom_card = "#2C2540"
custom_text = "#F5F2FF"
custom_accent = "#BD93F9"
custom_auto_shade = false

[bar]
position = "top"
style = "pill"
islands = true
island_look = "separate"
capsule_mode = "smart"
height = 31
beside_dock = false
show_desktop = "off"
item_media = "off"

[dock]
enabled = true
style = "glass"
autohide = "always"

[tiling]
mode = "scroll"
workspace_modes = "1:scroll,2:tile,5:scroll"

[widgets]
enabled = true
clock_seconds = false
items = ["calendar:-24,212,316,268", "clock:-24,56,316,142"]

[hyprland]
blur_variant = "acrylic"
blur_size = 6
blur_passes = 3
blur_vibrancy = 0.17
blur_noise = 0.025
monitor_vrr = 1

[switcher]
style = "flip"
reflections = false

[desktop]
dynamic_wallpaper = false
# dynamic_path = "/home/youruser/Pictures/Wallpapers/wallpaper.mp4"
```

---

## 三、NixOS User `flake.nix` 完整模板（默认关闭、开关即用）

本模板为需要把 Calico 接入自己系统 Flake 的 NixOS 用户设计：**所有 Calico 会话、Overlay 与服务开关默认全部关闭（`enable = false`）**，不会影响你现有的桌面配置；随时把 `programs.calicoDesktop.enable = true;` 打开即可切入完整 Calico + Hyprland + Niri/COSMIC/Umbriel 会话栈。

### 1. `flake.nix`（放在你的 `/etc/nixos/flake.nix`）

```nix
{
  description = "My NixOS Configuration (with optional Calico Desktop stack, disabled by default)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    calico = {
      url = "github:bintis/calico";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      calico,
      ...
    }:
    let
      system = "x86_64-linux";
    in
    {
      nixosConfigurations.my-pc = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit calico; };
        modules = [
          ./configuration.nix
          ./calico-option.nix

          ({ pkgs, ... }: {
            # 按需开关：默认 false（不安装也不修改任何会话）
            # 若想启用完整 Calico Hyprland + Fcitx5 + Neoline + Portal 会话，改为 true 后重建即可
            programs.calicoDesktop = {
              enable = false;
              # 可选：如果只想装 calico-shell 客户端而沿用自己的 Hyprland，保持 enable = false
              # 然后设置 installShellOnly = true;
              installShellOnly = false;
            };
          })
        ];
      };
    };
}
```

### 2. `./calico-option.nix`（同一目录下的模块文件）

```nix
{
  config,
  lib,
  pkgs,
  calico,
  ...
}:
let
  cfg = config.programs.calicoDesktop;
  calicoPkgs = import pkgs.path {
    inherit (pkgs.stdenv.hostPlatform) system;
    overlays = [ calico.overlays.default ];
  };
  session = calico.lib.mkCalicoSession { pkgs = calicoPkgs; };
in
{
  options.programs.calicoDesktop = {
    enable = lib.mkEnableOption "the full Calico Wayland session stack (Hyprland/niri/umbriel + Fcitx5 Kimpanel + Portals)";

    installShellOnly = lib.mkEnableOption "only install calico-shell & calicoctl without replacing compositor or session configs";
  };

  config = lib.mkMerge [
    # 轻量模式：仅装 shell + calicoctl，不改系统会话
    (lib.mkIf (cfg.installShellOnly && !cfg.enable) {
      environment.systemPackages = [
        calicoPkgs.calico-shell
      ];
    })

    # 完整会话栈模式（仅当 enable = true 时生效）
    (lib.mkIf cfg.enable {
      nixpkgs.overlays = [ calico.overlays.default ];

      # 完整会话包（内含打补丁的 Hyprland、hyprbars、hymission、fcitx5-calico-grid 等）
      environment.systemPackages = with pkgs; [
        calico-shell
        session.calicoSuite
        bibata-cursors
        wl-clipboard
        brightnessctl
        playerctl
        networkmanager
      ];

      # 原生 Wayland Fcitx5 + Tab 九宫格插件
      i18n.inputMethod = {
        enable = true;
        type = "fcitx5";
        fcitx5 = {
          waylandFrontend = true;
          addons = with pkgs; [
            fcitx5-rime
            qt6Packages.fcitx5-chinese-addons
            fcitx5-calico-grid
          ];
        };
      };

      # 注册 Calico Wayland 会话入口并配置 Portal
      services.displayManager.sessionPackages = [ session.calicoSuite ];
      xdg.portal = {
        enable = true;
        config.common.default = [ "gtk" ];
        extraPortals = [
          pkgs.xdg-desktop-portal-hyprland
          pkgs.xdg-desktop-portal-gtk
        ];
      };

      # 确保锁屏可用 PAM
      security.pam.services.calico-lock = { };
    })
  ];
}
```

重建系统：

```bash
sudo nixos-rebuild switch --flake /etc/nixos#my-pc
```
