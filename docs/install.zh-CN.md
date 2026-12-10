# Calico Shell 安装教程

[English](install.md) | **简体中文** | [日本語](install.ja.md) · [← 返回 README](../README.zh-CN.md)

`calico-shell` 是一个轻量、磨砂玻璃风格的 Wayland 桌面外壳。只需安装一个程序包，就能获得一整套开箱即用的桌面界面：

- **界面组件**：顶栏 / 底栏（Bar）、程序坞（Dock）、桌面壁纸与图标、应用启动器（支持拼音/模糊搜索与计算器）、控制中心（媒体、日历、天气、系统监视）、3D 窗口切换器（`Alt+Tab`）、锁屏、通知弹窗、音量/亮度 OSD、剪贴板历史（`Super+V`）以及输入法候选框。
- **配套工具**：自带图形化设置程序（`calico-shell settings`）与轻量命令行控制工具（`calicoctl`）。
- **精简默认插件**：安装包默认仅自带并启用 **`liuguang`**（低资源占用的动态桌面背景插件）与内置合成器驱动（如 **`hyprland`**），不默认捆绑其他扩展插件，其余插件可在设置中按需安装。

---

## 一、安装前确认两件事

1. **你的桌面运行在 Wayland 下**（不支持传统 X11 / Xorg 会话）
   - **原生完整支持（内置驱动，自动识别）**：**Hyprland**（0.57+）、**niri**、**COSMIC**（`cosmic-comp`）、**umbriel**。
   - 其他支持 `wlr-layer-shell` 协议的 Wayland 合成器（如 Sway、River、Labwc）也可以正常运行栏、启动器、通知和锁屏，但不提供工作区和窗口列表联动。
   - **小白提示**：在系统登录界面输入密码前，记得在角落的「会话（Session）」菜单里确认选择的是 Wayland 桌面（例如 Hyprland、niri 或 COSMIC）。
2. **64 位 Linux（`x86_64`）且显卡支持 Vulkan**
   - `calico-shell` 使用 Vulkan 硬件加速渲染。近十年的 Intel 核显/独显、AMD 显卡、NVIDIA 显卡基本都支持，只要平时能正常开启硬件加速即可。

---

## 二、选择适合你的安装方式

请按下方对应发行版或方式安装：

| 你的系统 | 推荐方式 |
|---|---|
| NixOS，或已安装 Nix 包管理器 | [方式一：NixOS 与 Nix（直接用 Flake）](#方式一nixos-与-nix直接用-flake) |
| Arch Linux / EndeavourOS / Manjaro 等 | [方式二：Arch Linux（GitHub Actions 预编译包）](#方式二arch-linuxgithub-actions-预编译包) |
| Ubuntu 26.04 LTS 及以上 / 基于 26.04 的 Pop!_OS 等 | [方式三：Ubuntu 与 Debian（.deb 安装包）](#方式三ubuntu-与-debiandeb-安装包) |
| Fedora / openSUSE / Gentoo / 无 `sudo` 权限机器 | [方式四：通用 Linux 二进制包（解压即用）](#方式四通用-linux-二进制包解压即用) |

---

## 三、安装步骤

### 方式一：NixOS 与 Nix（直接用 Flake）

如果你已经在用 NixOS 或 Nix，直接通过仓库的 Flake 即可安装，无需手动处理任何依赖库。

#### 准备工作：开启 Flake（如已开启可跳过）

- **普通 Nix 用户**（在 Ubuntu / Arch / Fedora 等系统上装了 Nix）：

  ```bash
  mkdir -p ~/.config/nix
  echo "experimental-features = nix-command flakes" >> ~/.config/nix/nix.conf
  ```

- **NixOS 用户**：确认 `/etc/nixos/configuration.nix` 中已包含：

  ```nix
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  ```

#### 用法 A：先不安装，一行命令直接试运行

想先看看效果，直接在当前 Wayland 桌面的终端里运行：

```bash
nix run github:bintis/calico#calico-shell
```

#### 用法 B：普通 Nix 用户安装到个人环境

```bash
nix profile add github:bintis/calico#calico-shell
```

> **提示**：如果你的 Nix 版本较旧，提示没有 `add` 子命令，请改用：
> `nix profile install github:bintis/calico#calico-shell`

- **升级**：`nix profile upgrade calico-shell`
- **卸载**：`nix profile remove calico-shell`

> **在 Arch、Ubuntu、Fedora 等发行版上使用独立 Nix**：Nix 构建的 `calico-shell` 不能使用发行版的 GPU 驱动。没有驱动时，Shell 输出 `zui canvas is not available for calico-bar`，不显示顶栏、程序坞和桌面。请通过 [nixGL](https://github.com/nix-community/nixGL) 启动 Shell。合成器的自启动命令也要加同样的前缀：
>
> ```bash
> nix run --impure github:nix-community/nixGL#nixGLIntel -- calico-shell   # Mesa 驱动（Intel、AMD）
> ```
>
> 在 NixOS 以外，Nix 构建也不能锁屏（见 [FAQ 4](#4-锁屏密码验证如何工作)）。需要锁屏时，请使用发行版软件包或 tarball。

#### 用法 C：NixOS 写入系统 `flake.nix`（长期使用推荐）

打开你的 NixOS 配置 `flake.nix`，添加 `calico` 输入，并将 `calico-shell` 加入系统软件包列表：

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    calico = {
      url = "github:bintis/calico";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, calico, ... }: {
    nixosConfigurations.my-pc = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./configuration.nix
        ({ pkgs, ... }: {
          environment.systemPackages = [
            calico.packages.${pkgs.stdenv.hostPlatform.system}.calico-shell
            # 可选：如果还想一并安装终端 QQ 插件及其本体 qqtui，取消下一行注释
            # calico.packages.${pkgs.stdenv.hostPlatform.system}.calico-plugin-qqtui
          ];
        })
      ];
    };
  };
}
```

保存后应用配置：

```bash
sudo nixos-rebuild switch
```

---

### 方式二：Arch Linux（GitHub Actions 预编译包）

我们通过 GitHub Actions 自动构建原生 Arch Linux 安装包（`.pkg.tar.zst`），包内已包含 `calico-shell`、`calicoctl`、桌面快捷方式、图标、四个合成器驱动和 `liuguang` 插件（见第四节）。

#### 第 1 步：下载安装包

前往项目的 [GitHub Releases 发布页](https://github.com/bintis/calico/releases)（或对应版本的 GitHub Actions 构建产物），下载最新版的 Arch 安装包，文件名形如：

```text
calico-shell-*-x86_64.pkg.tar.zst
```

#### 第 2 步：使用 `pacman` 一键安装

打开终端，进入下载目录（通常是 `~/Downloads`）并执行：

```bash
cd ~/Downloads
sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst
```

`pacman` 会自动从 Arch 官方仓库安装所需的运行依赖（Wayland、Vulkan Loader、字体与图像库等），按提示输入 `Y` 确认即可。

> **最小化 Arch 安装提示（显卡 Vulkan 驱动）**
>
> 如果你的 Arch 是刚装好的纯最小化系统，请确认已安装对应显卡的 Vulkan 驱动（装一个符合你显卡的即可）：
> - Intel 核显 / 独显：`sudo pacman -S vulkan-intel`
> - AMD 显卡：`sudo pacman -S vulkan-radeon`
> - NVIDIA 专有驱动：`sudo pacman -S nvidia-utils`

#### 升级与卸载

- **升级**：下载新版本的 `.pkg.tar.zst` 后，再执行一次 `sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst` 即可自动覆盖升级。
- **卸载**：`sudo pacman -R calico-shell`

---

### 方式三：Ubuntu 与 Debian（.deb 安装包）

适用于 **Ubuntu 26.04 LTS** 及更新版本，以及基于它的发行版。安装包在 Ubuntu 26.04 上构建：calico-shell 需要 libwayland 1.23+ 与较新的 Vulkan 头文件，因此 Ubuntu 24.04 / 25.x 与 Debian 13 无法运行（请改用 Nix Flake）。`.deb` 安装包同样内置了 `calico-shell`、`calicoctl`、应用图标、四个合成器驱动和 `liuguang` 插件。

#### 第 1 步：下载 `.deb` 安装包

前往项目的 [GitHub Releases 发布页](https://github.com/bintis/calico/releases)，下载对应版本的 `.deb` 文件，文件名形如：

```text
calico-shell_*_amd64.deb
```

#### 第 2 步：使用 `apt` 安装（自动补齐依赖）

打开终端，进入下载目录运行：

```bash
cd ~/Downloads
sudo apt update
sudo apt install ./calico-shell_*_amd64.deb
```

> **重要**：文件名前面的 `./` **一定不能省略**！用 `sudo apt install ./文件名.deb` 会自动帮你下载安装缺少的运行库，比直接用 `dpkg -i` 省心很多。
> 你也可以在文件管理器中右键点击 `.deb` 文件，选择「用软件安装打开」通过图形界面安装。

#### 升级与卸载

- **升级**：下载新版 `.deb` 后，再次执行 `sudo apt install ./calico-shell_*_amd64.deb` 即可升级。
- **卸载**：`sudo apt remove calico-shell`

---

### 方式四：通用 Linux 二进制包（解压即用）

适用于 **Fedora、openSUSE、Gentoo、Void Linux** 等其他发行版，也适用于没有管理员（`sudo`）权限的机器。

#### 压缩包内有什么？

解压后包含两个核心目录：

- `bin/`：主程序 `calico-shell` 和控制工具 `calicoctl`。
- `share/`：随包分发的插件（四个合成器驱动和 `liuguang`，位于 `share/calico-shell/plugins/`）、托盘图标（`share/calico-shell/tray-icons/`）、设置程序快捷方式、应用图标和许可证文件。

> **关键提示**：`calico-shell` 会根据自身程序的位置自动寻找旁边的 `../share/calico-shell/plugins` 目录。因此安装时**请务必把 `bin` 和 `share` 一起放到同一个目录下**（例如都放进 `~/.local` 或都放进 `/usr/local`），插件和图标就能自动生效，无需额外设置环境变量。

#### 第 1 步：下载通用二进制包

前往 [GitHub Releases 发布页](https://github.com/bintis/calico/releases)，下载通用的 Linux 压缩包（文件名形如 `calico-shell-*-x86_64-linux.tar.gz` 或 `.tar.zst`）。

#### 第 2 步：解压并安装

**方案 A：安装到个人目录 `~/.local`（推荐，不需要 `sudo` 密码）**

```bash
cd ~/Downloads
mkdir -p calico-unpack ~/.local
tar -xf calico-shell-*linux*.tar.* -C calico-unpack

if [ -d calico-unpack/bin ]; then
  cp -r calico-unpack/bin calico-unpack/share ~/.local/
else
  cp -r calico-unpack/*/bin calico-unpack/*/share ~/.local/
fi
rm -rf calico-unpack
```

确认 `~/.local/bin` 已经在命令搜索路径（`PATH`）中（若未加入会自动追加到 `~/.bashrc`）：

```bash
echo "$PATH" | grep -q "$HOME/.local/bin" || echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
export PATH="$HOME/.local/bin:$PATH"
```

*(如果你使用 `zsh` 或 `fish`，请对应将 `$HOME/.local/bin` 加入 `~/.zshrc` 或运行 `fish_add_path ~/.local/bin`。)*

**方案 B：安装到系统全局 `/usr/local`（所有用户与登录管理器均可见）**

```bash
cd ~/Downloads
mkdir -p calico-unpack
tar -xf calico-shell-*linux*.tar.* -C calico-unpack

if [ -d calico-unpack/bin ]; then
  sudo cp -r calico-unpack/bin calico-unpack/share /usr/local/
else
  sudo cp -r calico-unpack/*/bin calico-unpack/*/share /usr/local/
fi
rm -rf calico-unpack
```

#### 运行库自检（仅当启动报错缺库时需要）

通用包依赖桌面系统常见的基础运行库（Wayland、Vulkan Loader、FreeType、HarfBuzz、Fontconfig、`libxkbcommon`、`libpng`、`libjpeg-turbo`、`libwebp`、PAM；plutosvg 已静态链接进程序）。绝大多数主流桌面发行版已经预装了其中大部分库。

如果运行时提示找不到某个 `.so` 文件，运行下面这行命令即可一眼看出缺少哪个库，再用系统包管理器补装即可：

```bash
ldd "$(command -v calico-shell)" | grep "not found"
```

#### 卸载

如果装在 `~/.local`：

```bash
rm -f ~/.local/bin/calico-shell ~/.local/bin/calicoctl \
      ~/.local/share/applications/com.calico.Settings.desktop \
      ~/.local/share/icons/hicolor/scalable/apps/calico-shell.svg \
      ~/.local/share/pixmaps/calico-shell.svg
rm -rf ~/.local/share/calico-shell ~/.local/share/licenses/calico-shell
```

如果装在 `/usr/local`，把上面命令里的 `~/.local` 换成 `/usr/local` 并在前面加上 `sudo` 即可。

---

## 四、自带插件与插件管理

**安装包默认仅自带并启用 `liuguang`（流光动态桌面背景，资源占用很低）以及内置合成器驱动（`hyprland`、`niri`、`cosmic`、`umbriel`）**（位于 `<安装前缀>/share/calico-shell/plugins/`）。非当前会话的合成器驱动不加载、不占资源；其余扩展插件（`ghostty`、`looking-glass`、`qqtui`）**默认不随包捆绑**，保持开箱纯净，有需要时再按需安装即可。

Nix 包还自带 `taskmgr`。v0.1.0 的 Arch、`.deb` 和 tarball 包不包含它。

### 官方插件一览

| 插件 | 默认分发状态 | 说明 |
|---|---|---|
| **Hyprland 支持**（`hyprland`） | **默认自带并开启** | Hyprland 原生合成器驱动，提供工作区、窗口列表、布局切换、实时缩略图与设置联动。 |
| **流光动态桌面背景**（`liuguang`） | **默认自带并开启** | 低资源占用的动态视频/图片桌面背景插件与栏菜单（需安装 [流光 liuguang](https://github.com/suluoMISS/liuguang) 后端后生效）。 |
| **其他合成器驱动**（`niri`、`cosmic`、`umbriel`） | 默认自带（按会话启用） | 未运行对应合成器时不加载、不占内存；在 niri / COSMIC / umbriel 会话下自动生效。 |
| **Ghostty 终端联动**（`ghostty`） | 可选安装（默认不自带） | 让 Ghostty 终端的背景色、文字色和毛玻璃不透明度自动跟随外壳主题。 |
| **Looking Glass**（`looking-glass`） | 可选安装（默认不自带） | 为虚拟机画面客户端（`looking-glass-client`）独占保留一个显示为 `LG` 的专属工作区。 |
| **终端 QQ**（`qqtui`） | 可选安装（默认不自带） | 在栏上添加 QQ 按钮，点击即可下拉弹出或收起终端 QQ 窗口（需 `qqtui` 及 `ghostty` / `kitty` / `foot`；Nix 下为独立包 `calico-plugin-qqtui`）。 |
| **任务管理器**（`taskmgr`） | 仅 Nix 包自带并启用 | 右键点击栏、Dock 或桌面的空白处，选择**任务管理器**。窗口包含：进程、性能、应用历史、启动项、用户、详细信息和服务。 |

### 怎么开关插件、调参数、安装第三方插件？

#### 图形界面操作（最推荐，零门槛）

1. 打开设置窗口：在终端运行 `calico-shell settings`，或在应用启动器里搜索 **「Calico 设置」**。
2. 点击左侧菜单中的 **「插件」**。
3. **管理自带插件**：直接点击开关即可启用或关闭插件，下方还能调整插件参数（例如壁纸帧率、终端透明度、下拉窗口大小）。你的开关和设置会自动保存在个人目录 `~/.config/calico-shell/plugin-state/` 中，升级软件包不会丢失设置。
4. **安装第三方插件**：在页面中的 **「安装插件」** 输入框填上 GitHub 仓库的 `作者/仓库名`（或完整 Git 链接），按回车即可自动通过 `git` 下载到 `~/.config/calico-shell/plugins/`。
5. **删除第三方插件**：在对应插件上连续点击两次 **「移除」** 按钮即可删除（系统随包自带的插件不可删除，不需要直接关闭开关即可）。

#### 命令行操作（可选）

你也可以随时使用随包附带的 `calicoctl` 管理插件：

```bash
calicoctl plugins list              # 查看全部插件及开关状态
calicoctl plugins disable liuguang  # 停用指定插件
calicoctl plugins enable liuguang   # 启用指定插件
```

---

## 五、安装后第一步：启动与配置快捷键

### 1. 先在终端试运行，确认画面正常

在你当前的 Wayland 桌面中打开一个终端，直接输入：

```bash
calico-shell
```

几分之一秒内，屏幕上方就会出现磨砂玻璃顶栏，下方会出现 Dock。

> **小提示**：
> - 如果你桌面原本已经开着 `waybar`、`dunst`、`mako`、`swaync` 等状态栏或通知程序，建议先关掉它们，避免界面重叠。
> - 如果当前有其他通知服务占着通道，可以加上参数运行：`calico-shell --replace-notifications`。
> - 想调外观、换栏样式或管理插件，另开一个终端运行 `calico-shell settings` 即可。

### 2. 设置开机自启与常用快捷键

确认试运行没问题后，把启动命令和常用快捷键写进你所用合成器的配置文件里，以后登录桌面就会自动启动。

#### 如果你用 Hyprland

Hyprland 0.57 只读 Lua 配置 `~/.config/hypr/hyprland.lua`。旧的 `hyprland.conf` 格式不再读取。分三种情况：

- **全新安装**：Hyprland 首次启动时写入一份默认的 `hyprland.lua`。`calico-shell` 首次启动时识别这份默认文件。它先把文件复制为 `hyprland.lua.calico-backup`，再把 Calico 键位追加到文件末尾。其他键位保持不变。如果文件不存在，shell 写入一份带 Calico 键位的新文件。无需手工编辑。
- **已有配置**：`calico-shell` 只读取你的文件，不修改它。新手引导显示实际绑定和冲突。要加入键位，在引导里点击 **写入推荐键位**（shell 先做同样的备份），或手工加入下面的片段。如果原来有 waybar 自启动，先删掉。
- **Hyprland 用 `-c <文件>` 启动**：引导只读取该文件，不写入。把片段加入该文件。

```lua
-- 登录桌面时自动启动 calico-shell（Lua 里没有 exec-once，用 hyprland.start 事件）
hl.on("hyprland.start", function ()
    hl.exec_cmd("calico-shell")
end)

-- 常用快捷键（与新手引导的统一键位表一致）。
-- Hyprland 会执行同一个键的所有绑定。pcall(hl.unbind, ...) 先删除旧绑定。
pcall(hl.unbind, "SUPER + R")
hl.bind("SUPER + R",      hl.dsp.exec_cmd("calico-shell launcher toggle"))
pcall(hl.unbind, "SUPER + Return")
hl.bind("SUPER + Return", hl.dsp.exec_cmd("ghostty || kitty || foot || alacritty"))
pcall(hl.unbind, "SUPER + V")
hl.bind("SUPER + V",      hl.dsp.exec_cmd("calico-shell clipboard toggle"))
pcall(hl.unbind, "SUPER + I")
hl.bind("SUPER + I",      hl.dsp.exec_cmd("calico-shell settings"))
pcall(hl.unbind, "SUPER + E")
hl.bind("SUPER + E",      hl.dsp.exec_cmd("calico-shell edit toggle"))
pcall(hl.unbind, "SUPER + Q")
hl.bind("SUPER + Q",      hl.dsp.window.close())
pcall(hl.unbind, "ALT + Tab")
hl.bind("ALT + Tab",      hl.dsp.exec_cmd("calico-shell switcher next"))
pcall(hl.unbind, "ALT + SHIFT + Tab")
hl.bind("ALT + SHIFT + Tab", hl.dsp.exec_cmd("calico-shell switcher prev"))

-- 概览：Hyprland 没有原生概览。这个键需要 hymission 插件。
if hl.plugin and hl.plugin.hymission then
    pcall(hl.unbind, "SUPER + S")
    hl.bind("SUPER + S", function () hl.plugin.hymission.toggle("forceall") end)
end

-- 音量键（带屏幕 OSD 提示）
pcall(hl.unbind, "XF86AudioRaiseVolume")
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("calico-shell volume up"),   { locked = true, repeating = true })
pcall(hl.unbind, "XF86AudioLowerVolume")
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("calico-shell volume down"), { locked = true, repeating = true })
pcall(hl.unbind, "XF86AudioMute")
hl.bind("XF86AudioMute",        hl.dsp.exec_cmd("calico-shell volume mute"), { locked = true })
```

- 如果文件里有 `hl.config({ autogenerated = true })` 这一行，删掉它。这一行存在时，Hyprland 显示警告。
- 没有 hymission 时，引导把 **窗口总览 / 排布** 卡片显示为“未绑定”。
- 运行 `Hyprland --verify-config` 检查文件。

> **让设置中心的修改在重启后自动生效**：在 `~/.config/hypr/hyprland.lua` 文件末尾加入下面三行：
>
> ```lua
> local cfgDir = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/calico-shell"
> pcall(dofile, cfgDir .. "/hyprland.lua")
> pcall(dofile, cfgDir .. "/binds.lua")
> pcall(dofile, cfgDir .. "/window-rules.lua")
> ```
>
> 完整的视觉/输入法/权限配置示例见 [Arch 与 Ubuntu 纯净配置指南](distros-arch-ubuntu.zh-CN.md) 第 5 节。

#### 如果你用 niri

配置文件是 `~/.config/niri/config.kdl`。分两种情况：

- **全新安装**：niri 首次启动时写入一份默认的 `config.kdl`。`calico-shell` 首次启动时识别这份默认文件。它先把文件复制为 `config.kdl.calico-backup`，再加入 Calico 键位，并注释掉默认的 waybar 自启动。其他键位保持不变。如果文件不存在，shell 写入一份带 Calico 键位的新文件。
- **已有配置**：`calico-shell` 只读取你的文件，不修改它。在新手引导里点击 **写入推荐键位**（shell 先做同样的备份），或按下面的步骤手工配置。

一个 niri 文件只能有一个 `binds` 块，每个键在一个文件里也只能绑定一次。默认文件已经把 `Mod+Q`、`Mod+R`、`Mod+V`、`Mod+I` 绑定到其他动作。被 include 的文件里的绑定会替换 `config.kdl` 里同一个键的绑定。所以把 Calico 键位放进单独的文件：

1. 创建文件 `~/.config/niri/calico-binds.kdl`：

   ```kdl
   binds {
       Mod+R { spawn "calico-shell" "launcher" "toggle"; }
       Mod+Return { spawn "sh" "-c" "ghostty || kitty || foot || alacritty"; }
       Mod+V { spawn "calico-shell" "clipboard" "toggle"; }
       Mod+I { spawn "calico-shell" "settings"; }
       Mod+E { spawn "calico-shell" "edit" "toggle"; }
       Mod+Q { close-window; }
       Mod+S { toggle-overview; }
       Alt+Tab { spawn "calico-shell" "switcher" "next"; }
       Alt+Shift+Tab { spawn "calico-shell" "switcher" "prev"; }
   }
   ```

2. 在 `~/.config/niri/config.kdl` 里，如果有 `spawn-at-startup "waybar"`，先用 `//` 注释掉。然后在文件末尾加入：

   ```kdl
   // 登录时自动启动 calico-shell
   spawn-at-startup "calico-shell"
   // Calico 键位（替换上面同一个键的绑定）
   include "calico-binds.kdl"
   // 让设置程序修改的外观参数持久化生效（放在文件最后一行）
   include optional=true "~/.config/calico-shell/appearance.kdl"
   ```

3. 运行 `niri validate` 检查配置。

注意：`include` 需要 niri 25.11 以上版本，`optional=true` 需要 niri 26.04 以上版本。如果 niri 版本更旧，可以删掉 `optional=true`，并手动创建空文件 `~/.config/calico-shell/appearance.kdl`。

#### 如果你用 COSMIC

- 在登录界面选择 COSMIC 会话。命令 `cosmic-comp calico-shell` 会让 cosmic-comp 进入 kiosk 模式：它只运行这一个程序，没有 COSMIC 快捷键，也不设置 `XDG_CURRENT_DESKTOP`。这时 Calico 识别不到合成器。
- 要让 shell 随会话启动，创建文件 `~/.config/autostart/calico-shell.desktop`：

  ```ini
  [Desktop Entry]
  Type=Application
  Name=Calico Shell
  Exec=calico-shell
  ```

- 要把 COSMIC 系统快捷键接到 shell，创建文件 `~/.config/cosmic/com.system76.CosmicSettings.Shortcuts/v1/system_actions`（文件名没有扩展名）。有了这个文件，Super 打开启动器，Alt+Tab 打开窗口切换器：

  ```ron
  {
      Launcher: "calico-shell launcher toggle",
      AppLibrary: "calico-shell launcher toggle",
      WindowSwitcher: "calico-shell switcher next",
      WindowSwitcherPrevious: "calico-shell switcher prev",
      LockScreen: "calico-shell lock",
      LogOut: "calico-shell power logout",
  }
  ```

- 如果只想在另一个会话的窗口里短时间测试，运行 `XDG_CURRENT_DESKTOP=COSMIC cosmic-comp`，再在里面启动 `calico-shell`。

#### 如果你用 umbriel

umbriel 只读取它找到的第一个配置文件。`~/.config/umbriel/config.toml` 存在时，umbriel 不再读取软件包自带的配置。在 umbriel 0.1.0 中，没有 `[keybinds]` 表的文件没有任何快捷键：键盘无法启动程序，也无法退出 umbriel。所以先 include 软件包自带的配置。umbriel 最后应用 include 它的文件。表按键合并，所以你的文件里的键会替换软件包配置里同一个键。

写入 `~/.config/umbriel/config.toml`：

```toml
# 保留软件包自带的设置和快捷键。本文件最后应用。
[include]
files = ["/usr/share/umbriel/config.toml"]

[general]
autostart = ["calico-shell"]

[keybinds]
"Mod+R" = { action = "spawn calico-shell launcher toggle", repeat = false }
"Mod+Return" = { action = "spawn ghostty || kitty || foot || alacritty", repeat = false }
"Mod+V" = { action = "spawn calico-shell clipboard toggle", repeat = false }
"Mod+I" = { action = "spawn calico-shell settings", repeat = false }
"Mod+E" = { action = "spawn calico-shell edit toggle", repeat = false }
"Mod+S" = { action = "overview-toggle", repeat = false }
"Mod+Q" = { action = "window-close", repeat = false }
"Alt+Tab" = { action = "spawn calico-shell switcher next", repeat = false }
"Alt+Shift+Tab" = { action = "spawn calico-shell switcher prev", repeat = false }
"XF86AudioRaiseVolume" = { action = "spawn calico-shell volume up", allow_when_locked = true }
"XF86AudioLowerVolume" = { action = "spawn calico-shell volume down", allow_when_locked = true }
"XF86AudioMute" = { action = "spawn calico-shell volume mute", allow_when_locked = true, repeat = false }
```

- `/usr/share/umbriel/config.toml` 这个路径适用于 Arch（AUR `umbriel-git`）和 Debian/Ubuntu 软件包。
- 在 Nix 上，用 Nix 生成这个文件，路径写 `${pkgs.umbriel}/share/umbriel/config.toml`（Calico overlay 提供 `pkgs.umbriel`）。直接写 `/nix/store/...` 路径的话，更新后路径会失效。
- 软件包配置里的 `Mod+R` 用于调整列宽。本文件把它换成启动器。软件包配置还把单独的 `Mod` 键以及媒体键、亮度键绑定到 Noctalia 命令。没有 Noctalia 时，这些键没有作用。
- 运行 `umbriel config validate` 检查文件。保存文件后，umbriel 会重新加载。也可以运行 `umbriel msg config-reload` 重新加载。

---

## 六、常见问题（FAQ）

### 1. 运行 `calico-shell` 提示 `cannot start` 怎么办？

按下面顺序排查两项即可：

1. **确认当前在 Wayland 图形会话中**：运行 `echo "$XDG_SESSION_TYPE"`，应输出 `wayland`。不能在 X11 会话、SSH 终端或未启动图形界面的纯字符 TTY 中直接裸跑 `calico-shell`。
2. **确认 Vulkan 显卡驱动正常**：可以运行 `vulkaninfo --summary`（通常由 `vulkan-tools` 软件包提供），只要能列出你的显卡型号说明 Vulkan 正常；如果报错，请按发行版安装对应的显卡 Vulkan 驱动。

### 2. 中文输入法（Fcitx5）怎么用上 Calico 的毛玻璃候选框？

`calico-shell` 原生内置了 Kimpanel 输入法候选框协议。你只需要：

1. 确保系统安装了正常的 `fcitx5` 并随桌面启动。
2. 打开 Fcitx5 配置工具（`fcitx5-configtool`）-> **附加组件** -> 确认开启了 **Kimpanel**。
3. （可选）如需 `Tab` 展开九宫格，安装 `calico-fcitx5-grid` 附加组件。Arch 用 `calico-fcitx5-grid-*-x86_64.pkg.tar.zst`，Ubuntu/Debian 用 `calico-fcitx5-grid_*_amd64.deb`（都在 [GitHub Releases](https://github.com/bintis/calico/releases)），Nix 用 `pkgs.fcitx5-calico-grid`（见 [输入法文档](ime-kimpanel.md)）。安装后重启 Fcitx5。

开启后重新打字，输入法候选框就会自动变成 Calico 的磨砂玻璃样式。

### 3. 通知弹窗不显示，或者和其他通知软件打架？

Linux 同一时间只能有一个程序接管桌面通知。请关闭之前安装的 `dunst`、`mako`、`swaync` 等通知守护进程，或者把启动命令改成：

```bash
calico-shell --replace-notifications
```

### 4. 锁屏密码验证如何工作？

`calico-shell` 通过 Linux PAM 验证你的登录密码。如果 `/etc/pam.d/calico-lock` 或 `/etc/pam.d/calico-shell` 存在，就用它。否则用 `/etc/pam.d/login`。

`pam_unix` 模块需要辅助程序 `unix_chkpwd` 读取密码哈希。只有可用的辅助程序存在时，shell 才锁屏。没有辅助程序时，锁屏后无法解锁，所以 `calico-shell lock` 拒绝锁屏。辅助程序是：

- Arch：`/usr/bin/unix_chkpwd`（setuid root）。
- Ubuntu 和 Debian：`/usr/sbin/unix_chkpwd`（setgid，组 `shadow`）。
- NixOS：包装程序 `/run/wrappers/bin/unix_chkpwd`。

在 NixOS 以外的系统上，Nix 构建的 `calico-shell` 使用 Nix 的 PAM 库。这个库需要 NixOS 的包装程序，所以锁屏不可用。在这类系统上，请用 Arch 或 Ubuntu 软件包，或通用二进制压缩包。

注意：v0.1.0 版本只检查 NixOS 的包装程序。在 Arch 和 Ubuntu 上，v0.1.0 拒绝锁屏。v0.1.0 之后的构建也能找到 Arch 和 Ubuntu 的辅助程序。

### 5. 我的配置存在哪里？改乱了怎么恢复默认？

所有个人配置都存放在 `~/.config/calico-shell/` 目录下：

- `~/.config/calico-shell/shell.toml`：主配置文件（外观、顶栏、Dock、壁纸等设置）。
- `~/.config/calico-shell/plugin-state/`：插件开关和选项状态。
- `~/.config/calico-shell/plugins/`：你自己额外安装的第三方插件。

如果想一键恢复默认外观设置，删掉 `~/.config/calico-shell/shell.toml` 后重启 `calico-shell` 即可。
