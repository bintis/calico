# Calico

[English](README.md) | **简体中文** | [日本語](README.ja.md)

**Calico** 是一个面向纯原生 Wayland 桌面的轻量磨砂玻璃外壳（**`calico-shell`**）与配套会话生态。

核心外壳 `calico-shell` 使用 **Zig**、**Vulkan** 与自研 GPU 界面库 [**zui**](https://github.com/bintis/zui) 从零编写——单个常驻进程即可提供顶栏/底栏、程序坞、桌面、启动器、控制中心、3D 窗口切换器、锁屏、通知、OSD、剪贴板历史、托盘与输入法候选框；原生支持 **Hyprland**、**niri**、**COSMIC（`cosmic-comp`）** 与 **umbriel** 四大 Wayland 合成器，并支持通过插件扩展更多合成器与桌面组件。

> **快速上手**：面向普通用户的安装与配置指南（包含 **Nix Flake**、**Arch Linux**、**Ubuntu `.deb`** 与 **通用 Linux 二进制包**）请直接查看 **[安装教程（`docs/install.zh-CN.md`）](docs/install.zh-CN.md)**。

---

## 项目特色

- **真·完整桌面：桌面能放图标，也能摆小组件（Icons & Widgets）**
  不同于只提供一条顶栏的 Wayland 工具，`calico-shell` 原生自带完整桌面层，小组件与壁纸、图标直接绘制在同一张桌面画布上（零额外 Wayland 表面与纹理开销）：
  - **桌面图标**：实时监听桌面目录，支持框选与 `Ctrl` 多选、任意网格自由拖拽摆放（坐标自动持久化）、大/中/小三档尺寸、按名称/时间/大小排序、双击打开文件或 `.desktop` 应用，以及完整的桌面右键菜单（新建文件夹、打开终端、重命名、移入回收站、更换壁纸等）。
  - **桌面小组件与动态桌面背景**：内置交互式磨砂玻璃桌面组件（模拟表盘时钟、可翻月交互日历），可通过插件自由添加自定义桌面卡片（含副标题、详情、进度条与交互按钮），并且**通过 [`liuguang`](https://github.com/suluoMISS/liuguang) 插件实现动态视频桌面背景**；进入**交互式桌面编辑模式**（`calico-shell edit` 或在设置页点击「编辑桌面」）即可直接在桌面上拖拽和缩放小组件。
- **丰富的 DIY 设定（所见即所得，实时热生效）**
  无需手搓几百行 CSS 或复杂脚本，打开独立图形设置 `calico-shell settings`（配置保存在 `shell.toml`）即可所见即所得地定制几乎所有外观与交互细节，修改即刻热生效：
  - **百变顶栏与 Dock 形态**：支持顶/底/左/右四边停靠与自由高度；栏与悬浮岛轮廓除直角、圆角、胶囊（Pill）外，还支持**平行四边形斜切、菱形、箭头（Chevron）、切角（Notch）以及自定义多边形端点画板**；支持独立悬浮岛（Separate）或托盘内嵌胶囊（Nested），甚至支持类似 DDE 风格的**栏面板与 Dock 并排融合模式**；栏上所有组件均可自由开关与重排顺序。
  - **全局材质、主题与动效**：深浅色/自动模式、壁纸动态提取主题色与自定义强调色、磨砂玻璃不透明度滑块、GTK 配色同步、图标包切换（内置 NeoLine 多色系或任意系统图标主题）、自定义字体与全局字号缩放、输入法候选框皮肤、Dock 四种样式与重叠自动隐藏、窗口最小化神灯（Genie）动画，以及 **Flip 3D / Cover Flow / 网格**三种实时缩略图 `Alt+Tab` 切换器。
- **灵活的插件支持（脚本插件 + 多合成器驱动插件）**
  - **零编译脚本插件**：只需一个 `plugin.toml` + 任意脚本即可扩展栏按钮、桌面小组件、下拉终端抽屉窗（如终端 QQ `qqtui`）、动态视频壁纸（如流光 `liuguang`）、终端配色透明度同步（`ghostty`）或应用独占工作区（`looking-glass`）。安装包默认仅附带 `liuguang`（及内置合成器驱动），其余可选与第三方插件均可按需安装（或在设置页填 GitHub `作者/仓库名` 一键安装）。
  - **多合成器驱动插件**：原生内置 **Hyprland**、**niri**、**COSMIC（`cosmic-comp`）** 与 **umbriel** 四大合成器驱动，启动时自动识别当前会话并按合成器能力动态裁剪设置页；其他 Wayland 合成器同样可以通过编写驱动插件扩展支持。
- **超级低的资源占用（单进程全栈）**
  一个常驻进程包揽顶栏、Dock、桌面图标与小组件、启动器、控制中心、3D 窗口切换器、锁屏、通知、OSD、剪贴板历史、系统托盘、Polkit 与 Fcitx5 Kimpanel 输入法候选窗；空闲零轮询，渲染帧后通过 `/proc/self/pagemap` 安全归还只读代码页与 CJK 字体映射页，全屏桌面与锁屏采用 `dmabuf` 零拷贝直出，多画布共享同一个 [zui](https://github.com/bintis/zui)（Zig + Vulkan）GPU 图集（详见 [`docs/memory.md`](docs/memory.md)）。

> **实测数据与测试机说明（请务必注意）**
>
> - **实测数值**：常驻空闲 **PSS ~7.2 MiB / RSS ~8.1 MiB**；65 分钟连续压力测试 **PSS 峰值 ~11.8 MiB / RSS 峰值 ~15.3 MiB / 显存峰值 ~163 MiB**。
> - **动态桌面背景（`liuguang` 插件）**：通过 **`liuguang`** 插件实现动态视频/动画桌面背景，该插件后端本身的资源占用同样非常低。
> - **测试机器实际情况**：上述数字测自作者个人主机——**NixOS（`nixos-unstable`，`seatd`）+ Hyprland 0.57.2（关闭 XWayland）+ 4K 显示器（`3840×2160`，1.5x 缩放）+ AMD Radeon RX 9070 XT**，并且**该测试机使用了作者自行修改与精简编译过的显卡驱动（定制裁剪的 Mesa RADV Vulkan 驱动，如去除 LLVM 仅保留 ACO、裁剪隐式层等）**。
> - **跨平台提示**：由于 Linux 进程的 RSS / PSS 与显存统计包含用户态显卡 Vulkan 驱动映射到进程内的驻留页与内部缓冲，**在其他硬件平台、不同显卡品牌或发行版默认未修改的显卡驱动上，实际内存和显存占用通常会高于上述实测值，不能保证所有平台都能达到同样低的数字**。

---

## 安装与快速开始

完整的面向普通用户的保姆级教程（含环境检查、快捷键配置、Fcitx5 输入法设置与排错）见 **[`docs/install.zh-CN.md`](docs/install.zh-CN.md)**。

### 一键自动安装脚本（`install.sh`）

我们提供了自动安装脚本 [`install.sh`](install.sh)，可自动判断你的 Linux 发行版与包管理器、已安装软件（终端、通知服务、Fcitx5、Vulkan）以及正在使用/已安装的 Wayland 合成器（`Hyprland`、`niri`、`COSMIC`、`umbriel`、`sway`），自动选择并下载安装对应包、启用默认插件（**`liuguang`** 与 **`hyprland`** / 检测到的合成器驱动）并写入一套标准默认按键配置——**修改任何用户配置前都会自动备份**，随时可一键还原：

```bash
# 直接在线运行
curl -fsSL https://raw.githubusercontent.com/bintis/calico/main/install.sh | bash

# 或在本地仓库中运行
./install.sh

# 仅检测当前系统、软件和 WM，不修改任何文件
./install.sh --status

# 还原被脚本备份的原始用户配置（可选同时卸载）
./install.sh --restore
./install.sh --restore --uninstall
```

### 各发行版手动安装

安装包默认仅自带 **`liuguang`** 动态背景插件与内置合成器驱动（如 **`hyprland`**），不默认捆绑其他扩展插件：

| 发行版 / 方式 | 快速安装 |
|---|---|
| **Nix / NixOS（Flake）** | 试运行：`nix run github:bintis/calico#calico-shell`<br>个人安装：`nix profile add github:bintis/calico#calico-shell`（NixOS 写入 `flake.nix`） |
| **Arch Linux** | 从 [GitHub Releases](https://github.com/bintis/calico/releases) 下载 GitHub Actions 构建的 `.pkg.tar.zst`，运行 `sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst` |
| **Ubuntu / Debian** | 从 [GitHub Releases](https://github.com/bintis/calico/releases) 下载 `.deb`，运行 `sudo apt install ./calico-shell_*_amd64.deb` |
| **通用 Linux 二进制包** | 解压压缩包并将 `bin/` 与 `share/` 合并至 `~/.local`（免 `sudo`）或 `/usr/local` 即可运行 |

常用命令速查：

```bash
calico-shell                     # 启动桌面外壳
calico-shell settings            # 打开图形化设置窗口
calico-shell launcher toggle     # 打开或关闭应用启动器
calico-shell lock                # 立即锁屏
calico-shell clipboard toggle    # 打开或关闭剪贴板历史
calico-shell volume up           # 调大音量并显示 OSD
calicoctl state                  # 查看当前界面、活跃驱动与服务状态
calicoctl plugins list           # 列出全部已加载插件
```

运行 `calico-shell --help` 或 `calicoctl help` 查看全部子命令与选项。

---

## 界面一览

| 界面 / 模块 | 主要功能 |
|---|---|
| **栏（Bar）** | 启动器按钮、工作区、运行中应用、中央胶囊（音乐、窗口、天气、时钟）、系统托盘、资源监视、平铺开关、音量、网络、通知、电源、显示桌面；支持整条栏、分段胶囊（Pill）等多种形态。 |
| **程序坞（Dock）** | 固定与运行中应用图标、窗口重叠自动隐藏、最小化神灯（Genie）动画。 |
| **桌面（Desktop）** | 淡入淡出壁纸切换、壁纸动态取色、桌面图标与右键菜单、交互式桌面编辑模式。 |
| **启动器（Launcher）** | 网格 / 列表双视图、应用搜索（支持拼音首字母与模糊匹配）、内置计算器。 |
| **控制中心（Center）** | 媒体控制（MPD / MPRIS / 歌词）、日历、天气、系统资源监视。 |
| **窗口切换器（Switcher）** | `Alt+Tab` 切换，支持 Flip 3D（默认）、Cover Flow、网格等样式与实时窗口缩略图。 |
| **锁屏（Lock）** | 基于 `ext-session-lock-v1` + PAM 认证，支持空闲自动锁屏与熄屏。 |
| **输入法候选窗（IME）** | Fcitx5 Kimpanel 毛玻璃候选条，支持 `Tab` 展开 3×3 九宫格 / 多行网格选词与光标定位。 |
| **系统服务** | 通知守护进程（`org.freedesktop.Notifications`）、音量/亮度 OSD、剪贴板历史、托盘菜单、电源过场动画（关机/重启/注销/睡眠）、工作区悬停预览。 |

---

## 合成器支持与能力矩阵

> **无需修改版 WM**：所有支持的合成器均可直接使用**发行版官方原版**，只需安装 `calico-shell` 即可。外壳启动时会自动识别当前合成器，并在 `calico-shell settings` 中按能力动态隐藏当前合成器不支持的选项。
>
> 注：仓库 Nix 会话栈中可选提供的 `hyprland-calico` 仅额外包含 `hypr-ime-cursor`（原生 `text-input-v3` 精确光标坐标导出）与 `hymission` 总览插件适配，**并非必需**；在官方原版 Hyprland 上不装补丁也能正常运行全部核心功能。

| 功能 / 模块 | Hyprland (0.57+) | umbriel | COSMIC (`cosmic-comp`) | niri | 其他 `wlr-layer-shell`（Sway / River / Labwc 等） |
|---|---|---|---|---|---|
| **是否需要修改版 WM** | 否（官方原版即可；可选补丁仅增强纯 `text-input-v3` 光标跟随与 `hymission`） | 否（官方原版） | 否（官方原版 ≥ 1.12） | 否（官方原版） | 否（官方原版） |
| **基础桌面外壳**（顶栏/底栏、Dock、壁纸/图标/小组件、启动器、控制中心、通知、OSD、剪贴板、托盘、`ext-session-lock-v1` 锁屏） | ✅ | ✅ | ✅ | ✅ | ✅ |
| **面板真背景毛玻璃模糊** | ✅（`layerrule blur` + `ignore_alpha`） | ✅（`ext-background-effect-v1` 精确圆角区域） | ➖ 半透明着色玻璃（`cosmic-comp` 暂无层模糊） | ✅（`ext-background-effect-v1` 精确圆角区域 + `xray false`） | ➖ 视是否支持 `ext-background-effect-v1` |
| **工作区与窗口列表联动**（工作区切换、运行中应用、激活/关闭/跨工作区移动） | ✅（固定编号工作区、重命名与插件独占工作区） | ✅（动态工作区） | ✅（`ext-workspace-v1` + `zcosmic-toplevel`） | ✅（动态工作区） | ❌（可通过插件 SDK 扩展） |
| **窗口最小化、显示桌面 & 神灯（Genie）动画** | ✅ | ✅（浮动窗口最小化） | ✅ | ❌（`niri` 无最小化概念） | ❌ |
| **Dock「窗口重叠时自动隐藏」**（`overlap`） | ✅ | ✅ | ✅ | ❌（无窗口屏幕坐标；支持 `always` / `never`） | ❌（支持 `always` / `never`） |
| **`Alt+Tab` 切换器实时窗口缩略图**（Flip 3D / Cover Flow / 网格） | ✅（`hyprland-toplevel-export-v1`） | ✅（`ext-image-copy-capture-v1`） | ✅（`ext-image-copy-capture-v1`） | ➖ 应用图标卡片（无单窗口帧捕获句柄） | ❌ |
| **输入法候选窗：毛玻璃皮肤、弹簧动效 & `Tab` 多行九宫格** | ✅（键盘 `Tab` 需 Fcitx5 插件 `fcitx5-calico-grid`，与 WM 无关） | ✅（同左） | ✅（同左） | ✅（同左） | ✅（同左） |
| **输入法候选窗：打字光标跟随定位** | ✅ Fcitx5 前端 / XWayland 精确跟随；装可选 `hypr-ime-cursor` 后纯 `text-input-v3` 也精确跟随（否则停靠焦点窗口左下角） | ✅ Fcitx5 前端 / XWayland 精确跟随；纯 `text-input-v3` 停靠焦点窗口左下角 | ✅ Fcitx5 前端 / XWayland 精确跟随；纯 `text-input-v3` 停靠焦点窗口左下角 | ➖ 固定回退位置（`niri` IPC 不暴露窗口屏幕坐标） | ➖ 固定回退位置（除非 Fcitx5 上报屏幕绝对坐标） |
| **栏插件下拉终端抽屉窗**（`calico.drop.*`，如 `qqtui`） | ✅（精确浮动定位 + 滑入动画） | ➖ 自动浮动打开 | ➖ 普通窗口打开 | ✅（自动浮动 + 栏按钮正下方精确定位） | ➖ 普通窗口打开 |
| **布局模式切换**（平铺 / 滚动 / 浮动） | ✅（全局 & 单工作区） | ✅（当前工作区） | ❌ | ❌（原生滚动平铺 + 单窗口浮动） | ❌ |
| **设置页：图形化「显示器」配置** | ✅（`hyprland.lua`） | ✅（`wlr-output-management`） | ✅（`wlr-output-management`） | ✅（`wlr-output-management` + `appearance.kdl` `output` 块） | ➖ 视是否支持 `wlr-output-management` |
| **设置页：合成器外观与输入热同步** | ✅ 全量同步（`hyprland.lua`） | ✅ 绝大多数项实时 IPC 同步 | ➖ 间距、活动边框提示、吸附与键鼠（`cosmic-config`） | ✅ 绝大多数项热重载同步（`appearance.kdl`） | ❌ |
| **设置页：图形化「窗口规则」页** | ✅（`window-rules.lua`） | ✅（`window-rules.umbriel.toml`） | ❌ | ❌ | ❌ |
| **设置页：图形化「快捷键」页** | ✅ | ❌ | ❌ | ❌ | ❌ |
| **工作区总览（Overview）联动** | ✅（外壳总览 / `hymission`） | ✅（原生总览） | ❌ | ✅（原生总览） | ❌ |

---

## 插件系统与开发指南（Plugin API）

`calico-shell` 内置了一套零闲置开销的声明式插件引擎，支持**脚本/外部程序插件**（零编译，任意语言编写）与**原生合成器驱动插件**（Zig 模块，接入新 Wayland 合成器）。所有已安装插件可在 `calico-shell settings` → **插件** 中统一管理（完整英文规格见 [`docs/plugins.md`](docs/plugins.md) 与 [`docs/compositors.md`](docs/compositors.md)）。

### 1. 官方内置插件与扫描路径

#### 内置合成器驱动插件（`kind = "compositor"`）

驱动代码编译在 `calico-shell` 主二进制内，通过对应的 `plugin.toml` 控制开关。外壳启动时根据会话环境变量自动激活当前合成器的驱动：

| 驱动 ID | 对应合成器 | 接入能力 |
|---|---|---|
| `hyprland` | **Hyprland**（0.57+） | 完整工作区、窗口、最小化、布局切换、窗口规则、外观与快捷键联动、实时缩略图 |
| `niri` | **niri** | 工作区、窗口列表、显示器配置、外观同步（`appearance.kdl`）、下拉抽屉窗定位、原生总览 |
| `cosmic` | **COSMIC**（`cosmic-comp`） | 工作区、窗口、最小化、显示器配置、外观同步（`cosmic-config`）、实时缩略图 |
| `umbriel` | **umbriel** | 工作区、窗口、最小化、布局、窗口规则、显示器配置、外观同步、实时缩略图 |

#### 官方功能扩展插件

`calico-shell` 默认仅随包内置并启用 **`liuguang`**（流光动态桌面背景）以及内置合成器驱动；仓库 `plugins/` 下的其余扩展插件**默认不随包捆绑**，可按需复制到 `~/.config/calico-shell/plugins/<id>/` 或在 **「设置 → 插件」** 中安装：

| 插件 | 默认分发状态 | 说明 |
|---|---|---|
| `plugins/liuguang` | **默认自带并开启** | **流光动态壁纸**：低资源占用的视频和图片动态桌面背景提供者，点击栏图标打开控制菜单（配合 [liuguang](https://github.com/suluoMISS/liuguang) 使用）。 |
| `plugins/ghostty` | 可选安装（默认不自带） | **Ghostty 终端联动**：让 Ghostty 的背景色、文字色和背景不透明度自动跟随外壳面板或外观滑块。 |
| `plugins/looking-glass` | 可选安装（默认不自带） | **Looking Glass**：为虚拟机画面客户端保留专属工作区（栏上显示为 `LG`），阻止其他窗口滞留。 |
| `plugins/qqtui` | 可选安装（默认不自带） | **终端 QQ**：在栏上添加按钮，点击在按钮下方弹出或收起终端 QQ（[qqtui](https://github.com/bintis/qqtui)）窗口（Nix 下为独立包 `calico-plugin-qqtui`）。 |

#### 扫描优先级与运行规则

- **目录与 ID**：每个插件是一个以 `<id>` 命名的文件夹，内含 `plugin.toml` 与脚本/资源文件；目录名即为插件 ID（建议使用小写字母、数字、`-`）。单会话最多同时加载 **12 个**插件（未在运行的合成器驱动插件不加载、不占槽位）。
- **三级加载顺序**（同名 `<id>` 先命中的优先）：
  1. `$XDG_CONFIG_HOME/calico-shell/plugins/<id>/`（用户自写或从设置页一键安装的插件，目录可写）
  2. `$XDG_DATA_DIRS` 各目录下的 `calico-shell/plugins/<id>/`
  3. `<安装前缀>/share/calico-shell/plugins/<id>/`（随安装包分发的只读内置插件；其开关、坐标与选项值自动保存在 `$XDG_CONFIG_HOME/calico-shell/plugin-state/<id>.toml`）
- **停用零开销**：当 `enabled = false` 时，外壳完全忽略该插件，不会运行脚本、不设轮询定时器、不监听文件，也不在设置页显示其选项。
- **执行环境**：所有命令均以插件目录为工作目录，通过 `/bin/sh -c` 异步非阻塞执行（自动将 `~/.local/bin`、`~/.nix-profile/bin`、`/etc/profiles/per-user/$USER/bin` 追加到 `PATH`）。

---

### 2. 插件支持的 6 类能力（Contributions）

一个插件目录可以单独或组合声明以下任意能力：

1. **栏按钮（Bar Applet）**：在顶栏/底栏左、中、右区域显示图标/文字、角标、强调色，响应左键、右键、滚轮事件，或展开动态菜单（最多 6 项 + 2 个快捷按钮）；也可将 `zone = "off"` 用作纯后台联动插件（如 `ghostty`）。
2. **下拉终端抽屉窗（Dropdown Window）**：配置 `window` 命令后，点击栏按钮会在按钮正下方弹出跟随外壳主题配色与毛玻璃透明度的浮动终端窗口（支持 `ghostty`、`kitty`、`foot`），再点一次收起（如 `qqtui`）。
3. **桌面小组件（Desktop Widget）**：在主屏幕桌面绘制磨砂玻璃卡片，显示主标题、副标题、详情、0–100 进度条和 2 个交互按钮，支持桌面编辑模式（`calico-shell edit`）拖拽与缩放。
4. **动态壁纸提供者（Wallpaper Provider）**：声明 `wallpaper.*` 键值接管桌面底层视频/动画壁纸（如 `liuguang`）；壁纸切换时外壳自动读取当前媒体并提取动态主题强调色。
5. **应用独占工作区（Reserved Workspace）**：声明 `workspace.*` 键值，将指定窗口 `class` 锁定到 `1..16` 号专属工作区（如 `looking-glass`），自动迁入匹配窗口并弹开其他窗口。
6. **合成器驱动（Compositor Driver）**：通过原生 Zig 模块为新 Wayland 合成器提供工作区、窗口、缩略图、布局与设置页联动。

---

### 3. `plugin.toml` 清单字段 API

`plugin.toml` 采用简洁的 `key = value` 逐行格式（`#` 开头为注释，文本值用双引号包裹）。

#### 基础与通用字段

| 字段 | 类型 / 取值 | 默认值 | 说明 |
|---|---|---|---|
| `name` | 字符串 | 插件 ID | 在栏菜单与设置程序中显示的名称 |
| `description` | 字符串 | `""` | 设置程序中显示的单行功能简介 |
| `kind` | `"applet"` \| `"widget"` \| `"both"` \| `"compositor"` | `"both"` | 插件形态 |
| `enabled` | `true` \| `false` | `true` | 默认启用状态（用户可在设置页切换） |
| `exec` | 命令字符串 | `""` | 状态采集脚本/命令，标准输出按下方协议解析 |
| `interval_ms` | 整数（毫秒） | `5000` | `exec` 轮询周期；`0` 表示仅启动或交互触发后执行一次；非 0 最小 `250` ms |
| `on_settings` | 命令字符串 | `""` | 用户在「设置 → 插件」修改任意 `option` 后立即执行的回调命令 |
| `option` | 选项定义串 | — | 声明设置项（可重复多行，最多 **8 项**，详见第 4 节） |

#### 栏按钮（Applet）与下拉终端窗口字段

| 字段 | 类型 / 取值 | 默认值 | 说明 |
|---|---|---|---|
| `zone` | `"left"` \| `"center"` \| `"right"` \| `"off"` | `"right"` | 在栏上的区域；`"off"` 隐藏按钮但仍按周期执行 `exec` |
| `icon` | 图标名或文件名 | `""` | 内置符号图标名（如 `"sparkle"`、`"image"`、`"monitor"`、`"window"`）或插件目录内图标文件（如 `"qq.svg"`） |
| `icon_only` | `true` \| `false` | `false` | 设为 `true` 时在栏上仅显示图标、隐藏文字 |
| `on_click` / `on_right_click` | 命令字符串 | `""` | 鼠标左键 / 右键点击命令（触发后立即重跑一次 `exec` 刷新界面） |
| `on_scroll_up` / `on_scroll_down` | 命令字符串 | `""` | 鼠标滚轮上滑 / 下滑命令（触发后同样自动刷新 `exec`） |
| `window` | 命令字符串 | `""` | 下拉终端窗口内执行的命令；设置后点击栏按钮自动展开/收起 |
| `terminal` | `"ghostty"` \| `"kitty"` \| `"foot"` | `"ghostty"` | 下拉窗口使用的终端程序 |
| `window_w` / `window_h` | 整数（`0..4000`） | `0` | 下拉窗口默认宽度 / 高度（像素） |

> **下拉窗口内置联动选项**：如果插件同时定义了 `key` 为 `terminal`、`window_size`（格式如 `980x640`）或 `background`（`shell` 跟随外壳配色与不透明度 / `terminal` 保留终端自身配置）的 `option`，用户在设置页的选择会自动覆盖下拉窗口参数。

#### 桌面小组件（Widget）字段

| 字段 | 类型 / 范围 | 默认值 | 说明 |
|---|---|---|---|
| `x` / `y` | 整数（像素） | `24` / `80` | 桌面卡片左上角坐标（支持桌面编辑模式拖拽修改） |
| `w` / `h` | 整数（`w: 140..800`，`h: 80..600`） | `260` / `132` | 桌面卡片宽高（支持桌面编辑模式缩放） |

#### 动态壁纸提供者（`wallpaper.*`）与独占工作区（`workspace.*`）字段

| 字段 | 说明 |
|---|---|
| `wallpaper.start` / `wallpaper.stop` | 启动动态壁纸后端 / 关闭动态壁纸或停用插件时停止后端并移除表面 |
| `wallpaper.ready` | 就绪标记文件或 Socket 路径（存在即表示可接收命令，启动时最长等待约 3 秒；同时声明 `start` 与 `ready` 即生效） |
| `wallpaper.apply` / `wallpaper.resume` | 切换媒体（媒体路径作为 `$1` 传入）/ 未配置指定媒体时恢复上次播放 |
| `wallpaper.media` / `wallpaper.state` | `media` 输出一行当前正在显示的媒体路径；外壳监听 `state` 所在目录，变化时调用 `media` 提取动态主题强调色 |
| `workspace.class` | 需要独占工作区的应用窗口 `class`（如 `"looking-glass-client"`） |
| `workspace.name` | 该工作区在栏上显示的名称（用户未自定义工作区名时生效，如 `"LG"`） |
| `workspace.id` | 保留的工作区编号 `"1"` ~ `"16"`（若插件声明了 `key` 为 `workspace` 的 `option`，优先取用户选项值） |

> `wallpaper.ready` 与 `wallpaper.state` 路径支持 `~/`、`$XDG_RUNTIME_DIR`、`$XDG_STATE_HOME`、`$XDG_CONFIG_HOME`、`$XDG_CACHE_HOME`、`$XDG_DATA_HOME`、`$HOME` 前缀，未设置 XDG 变量时自动按标准默认值展开；相对路径相对于插件目录解析。

---

### 4. 自定义设置项（`option`）语法

插件可在 `plugin.toml` 中声明最多 **8 个**自定义设置项（每个单选项最多 **8 个**候选值），`calico-shell settings` 会自动在「插件」页面生成对应开关或下拉菜单，并将当前值写入 `opt.<key> = "<value>"`：

```toml
# 开关（toggle）：key|显示标签|toggle|默认值（true 或 false）
option = "mute|静音播放|toggle|true"

# 单选（choice）：key|显示标签|choice|值1=标签1,值2=标签2（默认选中第一项）
option = "fps|视频帧率上限|choice|30=30 帧,60=60 帧,120=120 帧"
```

用户每次修改选项时，外壳都会把新值通过 `CALICO_OPT_<KEY>` 传入脚本，并在声明了 `on_settings` 时立即触发同步回调。

---

### 5. 运行时环境变量与标准输出协议

#### 注入环境变量（所有插件命令均可直接读取）

| 环境变量 | 说明 |
|---|---|
| `CALICO_PLUGIN_ID` | 当前插件 ID（目录名） |
| `CALICO_PLUGIN_DIR` | 当前插件目录的绝对路径 |
| `CALICO_OPT_<KEY>` | 每个 `option` 的当前值（`<KEY>` 转大写，非字母数字字符转为 `_`，如 `pause_fullscreen` → `CALICO_OPT_PAUSE_FULLSCREEN`） |
| `CALICO_THEME_BG` | 外壳当前背景色（`#rrggbb`） |
| `CALICO_THEME_FG` | 外壳当前文字前景色（`#rrggbb`） |
| `CALICO_THEME_ACCENT` | 外壳当前强调色（`#rrggbb`，含壁纸动态取色结果） |
| `CALICO_THEME_OPACITY` | 外壳窗口背景不透明度（`0.00` ~ `1.00`） |
| `CALICO_GLASS_OPACITY` | 外观设置中的毛玻璃不透明度滑块值（`0.20` ~ `1.00`） |
| `CALICO_PANEL_OPACITY` | 外壳玻璃面板（如输入法候选框）的不透明度（`0.00` ~ `1.00`） |
| `CALICO_THEME_LIGHT` | 当前是否为浅色主题（`1` 为浅色，`0` 为深色） |

#### `exec` 标准输出（stdout）渲染协议

`exec` 命令向标准输出逐行打印 `key=value`（外壳会对输出做哈希去重，内容未变化时不触发重绘；若输出中没有任何已识别的 `key=` 行，则直接取首行非空文本作为 `text`）：

| 输出键 | 适用界面 | 说明 |
|---|---|---|
| `text` | 栏 / 小组件 | 主文本（栏按钮文字 & 桌面卡片标题） |
| `sub` | 栏弹窗 / 小组件 | 副标题（第二行文字） |
| `detail` | 栏弹窗 / 小组件 | 详情说明（第三行 / 展开描述） |
| `badge` | 栏按钮 | 栏按钮上的短角标文字 |
| `icon` | 栏 / 小组件 | 运行时动态切换图标名或插件目录内图标文件 |
| `accent` | 栏 / 小组件 | 动态强调色（`#rrggbb`） |
| `progress` | 小组件 / 弹窗 | 进度条数值（`0` ~ `100` 整数） |
| `action1_label` / `action1_cmd` | 小组件 / 弹窗 | 第 1 个快捷动作按钮的文字与点击命令 |
| `action2_label` / `action2_cmd` | 小组件 / 弹窗 | 第 2 个快捷动作按钮的文字与点击命令 |
| `menu` | 栏下拉菜单 | 菜单行，格式为 `显示文字\|执行命令`（可重复输出，最多 **6 行**） |

---

### 6. 快速上手、调试命令与 GitHub 发布

#### 一分钟新建插件

运行一行命令即可在 `~/.config/calico-shell/plugins/demo/` 自动生成可运行的完整脚手架并立即热加载：

```bash
calicoctl plugins scaffold demo both
```

最小示例（`~/.config/calico-shell/plugins/my-pomodoro/plugin.toml`）：

```toml
name = "番茄钟"
description = "栏按钮 + 桌面卡片示例插件"
kind = "both"
zone = "right"
enabled = true
interval_ms = 5000
icon = "sparkle"
exec = "./status.sh"
on_click = "./status.sh toggle"
on_settings = "./status.sh sync"
option = "focus_min|专注时长|choice|25=25 分钟,45=45 分钟"
option = "notify|结束提醒|toggle|true"
```

对应的可执行脚本（`chmod +x status.sh`）：

```sh
#!/bin/sh
echo "text=专注 ${CALICO_OPT_FOCUS_MIN}m"
echo "sub=主题色 $CALICO_THEME_ACCENT"
echo "badge=ON"
echo "progress=60"
echo "action1_label=重置"
echo "action1_cmd=./status.sh reset"
echo "menu=开始专注|./status.sh start"
echo "menu=暂停计时|./status.sh pause"
```

#### `calicoctl plugins` 管理与调试命令

| 命令 | 作用 |
|---|---|
| `calicoctl plugins list` | 列出所有已加载插件及其类型、区域、坐标和当前文本 |
| `calicoctl plugins reload` | 重新扫描插件目录并立即热重载 |
| `calicoctl plugins scaffold <id> [applet\|widget\|both]` | 在用户插件目录生成模板插件并热加载 |
| `calicoctl plugins enable <id>` / `disable <id>` | 启用或停用指定插件（包含合成器驱动热切换） |
| `calicoctl plugins zone <id> <left\|center\|right\|off>` | 修改插件在栏中的区域位置 |
| `calicoctl plugins move <id> <x> <y>` | 修改桌面小组件坐标 |
| `calicoctl plugins resize <id> <w> <h>` | 修改桌面小组件尺寸（自动限幅） |
| `calicoctl plugins trigger <id> [click\|right\|up\|down\|action1\|action2\|window]` | 手动触发交互动作或切换下拉终端窗口，方便调试 |
| `calicoctl plugins install <OWNER/REPO \| https://...>` | 通过 `git clone --depth 1` 安装远程插件 |
| `calicoctl plugins remove <id>` | 卸载用户目录中的自装插件（不影响随包内置插件） |

#### 发布到 GitHub 供他人一键安装

只需把 `plugin.toml` 和脚本放在仓库根目录（或放在仓库内的 `calico-plugin/` 子目录中）。其他用户在 **「设置 → 插件」** 输入 `你的用户名/仓库名`（或执行 `calicoctl plugins install 你的用户名/仓库名`），外壳会自动浅克隆仓库、将插件复制到 `~/.config/calico-shell/plugins/<仓库名小写>/` 并立即生效。

---

### 7. 合成器驱动插件 SDK（适配新 Wayland 合成器）

如果想让 `calico-shell` 原生支持其他 Wayland 合成器（例如 Sway、River、Labwc 等），可以在 `plugins/<id>/` 下编写一个原生 Zig 合成器驱动模块（驱动仅通过 `const sdk = @import("shell").sdk;` 与外壳交互，外壳和设置程序不直接依赖任何具体合成器实现）。

#### 必须遵守的架构与资源约束

- **零额外线程、零后台轮询**：驱动必须把合成器 IPC Socket 或 Wayland fd 注册到外壳主 `epoll` 循环（`loop.add(fd, ...)`），或直接复用 `sdk.host.display`（`wl_display`）与 `sdk.host.bus`（Session D-Bus）；**严禁创建线程、严禁周期轮询定时器或重连死循环**。
- **可重复启停**：用户可在运行中通过 `calicoctl plugins disable/enable <id>` 切换开关，驱动的 `start()` 与 `deinit()` 必须支持在同一进程生命周期内被反复调用且无资源泄漏。

#### 核心接口（`plugins/<id>/driver.zig`）

1. **必需导出**：
   - `pub const Driver = ...;`
   - `pub fn start(self: *Driver, head: *sdk.Header, gpa: std.mem.Allocator, loop: *sdk.loop_mod.Loop) void`：读取环境变量并连接合成器，连接成功后置 `head.available = true` 并更新快照。
   - `pub fn deinit(self: *Driver) void`：移除监听 fd、关闭连接并释放内存。
2. **向共享状态 `sdk.Header` 写入数据**：
   - `head.snapshot`：`workspaces`、`monitors`、`clients`、`active`（当前聚焦窗口的不透明字符串 `address`，最长 32 字节）、`serial`。最小化窗口的工作区名统一写 `sdk.minimized_ws`（`"special:minimized"`），特殊工作区名前缀统一写 `sdk.special_ws`（`"special:"`）。
   - 变化标记：`head.changed`、`head.title_changed`、`head.focus_changed`、`head.focus_class`、`head.opened`、`head.ime_cursor`。
   - **可选窗口缩略图**：实现 `pub fn toplevelHandle(self: *Driver, address: []const u8) ?*sdk.ToplevelHandle` 即可直接接入外壳内置的 `ext-image-copy-capture-v1` 实时缩略图捕获管线。
3. **动作方法（`sdk.Verb`）**：只需实现合成器实际支持的同名 `pub fn`（未实现的 Verb 外壳会自动安全忽略；除 `overviewActive` 返回 `bool` 外其余均返回 `void`）：

| 类别 | `sdk.Verb` 方法列表 |
|---|---|
| **窗口控制** | `refresh()`、`focusWindow(addr)`、`closeWindow(addr)`、`moveWindow(addr, ws_name)`、`setMinimized(addr, on, ws_id)`、`toggleMaximize(addr)`、`toggleFloat()`、`moveInstant(addr, on, ws_id, animations)`、`placeFloating(app_id, rect, edge)`、`onOpened(mode, ws_modes, launched)` |
| **工作区与布局** | `focusWorkspace(id)`、`showDesktop(ws_id, on, windows)`、`closeWorkspace(id, dest)`、`reserve(moves)`、`setLayoutMode(mode, hcfg)`、`setWorkspaceLayout(ws_id, mode, hcfg)` |
| **总览、输入与会话** | `overviewActive() bool`、`overviewToggle()`、`queryCaret()`、`keyboardLayouts(out)`、`setCursor(theme, size)`、`applyConfig(cfg, force)`、`exit()` |

4. **可选设置页与窗口规则贡献**：
   - 导出 `pub const rules`（包含 `file_name`、`caps: sdk.RuleCaps`、`render(list, writer)`）：自动点亮设置程序的图形化「窗口规则」页。
   - 导出 `pub const settings`（通过 `@import("shell").settings` 访问界面工具）：按需提供 `start`、`refresh`、`apply`、`rulesWritten`、`monitors`、`clients`、`drawExtra`（合成器专属设置项）、`keys` / `drawShortcuts`（快捷键编辑页）。若不提供 `monitors` 且声明 `caps.outputs_config = true`，设置程序会自动回退到通用的 `wlr-output-management` 协议来配置显示器。

#### 接入一个新合成器的 5 步清单

1. 新建 `plugins/<id>/plugin.toml`（包含 `kind = "compositor"` 与 `compositor.driver = "<id>"`）与 `plugins/<id>/driver.zig`。
2. 在 `shell/src/compositor/api.zig` 中将 `<id>` 加入 `DriverId`、`Module()`、`detect()`（环境变量识别）以及 `caps()`（声明 `Caps` 与支持的 `AppearanceKeys`，设置程序会据此自动显示/隐藏无关选项）。
3. 在 `shell/build.zig` 的 `Driver` 枚举（及按需扫描的专属 Wayland 协议 XML）中登记 `<id>`，支持 `-Dcompositors=<id>` 按需裁剪编译。
4. 运行 `zig build test`——`api.zig` 的编译期契约测试会自动校验 `start`/`deinit` 与所有 `Verb` 方法的返回类型签名。
5. 参考现有实现 [`plugins/niri/`](plugins/niri/)、[`plugins/cosmic/`](plugins/cosmic/)、[`plugins/umbriel/`](plugins/umbriel/) 与完整规格文档 [`docs/compositors.md`](docs/compositors.md)。

---

## 常用快捷键

以下为官方会话默认（及推荐）快捷键，可在 `calico-shell settings` 或合成器配置文件中自由修改（完整 Hyprland 会话配置见 [`config/calico.lua`](config/calico.lua)）：

| 按键 | 动作 |
|---|---|
| `Super`（单按）/ `Super+R` / `Super+/` | 打开或关闭应用启动器 |
| `Alt+Tab` / `Alt+Shift+Tab` | 窗口切换器（Flip 3D / 网格 / Cover Flow） |
| `Super+Tab` / `Super+A` | 窗口总览（Hyprland 下为 hymission，niri 下为原生总览） |
| `Super+L` | 锁屏 |
| `Super+V` | 剪贴板历史 |
| `Super+M` | 最小化当前窗口（带神灯动画） |
| `Super+,` | 打开 `calico-shell settings` 设置程序 |
| `Print` / `Super+Print` | 全屏截图 / 区域截图（文件 + 剪贴板） |

---

## Nix Flake 与完整会话栈

除独立安装 `calico-shell` 外，本仓库的 Nix Flake 还提供可选的完整 Wayland 会话栈 **`calico-suite`**（`nix/calico-session.nix` 与 `nix/calico-sessions.nix`），一次性组装四个开箱即用的 `wayland-sessions` 入口（`Calico (Hyprland)`、`Calico (niri)`、`Calico (COSMIC)`、`Calico (umbriel)`），以及可选的纯 Wayland 补丁版 Hyprland、`hyprbars`、`hymission`、`fcitx5-calico`、`fcitx5-calico-grid`、`neoline-icons`、半透明 Materia GTK 主题、截图脚本与 `calico-login1-shim`。

### Flake 输出

| 输出 | 内容 |
|---|---|
| `packages.x86_64-linux.default` | `calico-shell`（含 `calicoctl` 与内置插件）。 |
| `packages.x86_64-linux.calico-suite` | 完整会话栈（Hyprland / niri / COSMIC / umbriel 四会话入口与配套程序）。 |
| `packages.x86_64-linux.*` | 另提供 `hyprland-calico`、`niri`、`cosmic-comp`、`umbriel`、`hypr-ime-cursor`、`fcitx5-calico`、`fcitx5-calico-grid`、`neoline-icons`、`materia-dark-trans-compact-wal`、`cutefish-icons`、`calico-plugin-qqtui`、`cosmic-files`、`cosmic-settings`。 |
| `overlays.default` | 全部 overlay 的组合，向 `pkgs` 注入上述软件包及 COSMIC 补丁 overlay（`cosmic-text-scale`、`cosmic-files-desktop`）。 |
| `lib.mkCalicoSession { pkgs; }` | 使用调用者自己的 `pkgs` 构建会话栈，返回 `calicoSuite`、`hyprlandCalico`、`hyprbarsCalico`、`hymissionCalico`、`calicoSessions`、`calicoLogin1Shim` 等。 |

### 在 NixOS Flake 中引入完整会话栈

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
      # 仅需要外壳：将 pkgs.calico-shell 加入 environment.systemPackages
      # 需要完整会话栈：同时加入 session.calicoSuite
    };
}
```

### 本地单独构建

```bash
nix build .#calico-shell
nix build .#calico-suite
```

---

## 目录结构

```text
flake.nix                    Nix Flake：packages、overlays、lib.mkCalicoSession
install.sh                   自动检测系统/软件/WM 的安装、标准快捷键配置与备份还原脚本
shell/                       calico-shell 与 calicoctl 源码（Zig + zui）
plugins/                     合成器驱动（hyprland / niri / cosmic / umbriel）与官方扩展插件
addons/
  fcitx5-calico-grid/        Fcitx5 Tab 九宫格候选词插件
  hypr-ime-cursor/           Hyprland 原生 Wayland 输入光标定位插件
nix/                         Nix 软件包定义与完整会话栈（calico-session.nix / calico-sessions.nix）
patches/                     按上游项目分类的可选补丁（Hyprland / hyprbars / hymission / COSMIC）
config/                      官方会话默认配置（calico.lua 等）
src/                         calico-login1-shim（无 logind/elogind 环境下的可选 login1 兼容层）
icons/                       NeoLine 符号图标、应用图标与托盘图标替换（见 icons/README.md）
tools/                       自动化测试与验收工具
docs/                        三语安装教程（install*.md）、插件文档（plugins.md）、合成器契约（compositors.md）、内存预算（memory.md）等
```

---

## FAQ

### 是否支持 X11？

**No。**

`calico-shell` 是纯原生 Wayland 桌面外壳，完全构建在 Wayland 协议（如 `wlr-layer-shell`、`ext-session-lock-v1`、`linux-dmabuf-v1`）之上，不链接任何 X11 库，不支持也不会适配 X11 / Xorg 会话。

### 能否支持 XWayland？

**No。**

Calico 的定位是彻底告别 X11 历史包袱的纯 Wayland 环境（官方 Nix 会话栈也默认关闭 XWayland 构建），外壳与官方配置均不支持、不针对 XWayland 做适配。

### 能否支持 xxx 合成器？

**可以通过自己编写插件支持。**

- 目前官方已内置 **Hyprland**、**niri**、**COSMIC（`cosmic-comp`）** 和 **umbriel** 四个合成器驱动插件；在其他支持 `wlr-layer-shell` 的 Wayland 合成器（如 Sway、River、Labwc 等）上，顶栏、启动器、控制中心、通知、OSD、锁屏等基础界面原本就可以直接运行。
- 如果希望为其他合成器接入完整的工作区切换、窗口列表、布局控制和设置联动，只需按照合成器驱动契约（详见 [`docs/compositors.md`](docs/compositors.md) 与 [`docs/plugins.md`](docs/plugins.md)），在 `plugins/<id>/` 目录下编写对应的驱动模块（`driver.zig`）与清单（`plugin.toml`，设置 `kind = "compositor"`）即可扩展支持。

### 插件需要单独下载安装吗？

**`liuguang` 动态背景插件与内置合成器驱动（`hyprland`、`niri`、`cosmic`、`umbriel`）已随安装包默认自带**（位于 `<安装前缀>/share/calico-shell/plugins/`），装完即用；为保持纯净，其他可选插件与第三方脚本插件默认不捆绑，可随时放入 `~/.config/calico-shell/plugins/<id>/` 或在 `calico-shell settings` → **插件** 中输入 GitHub `作者/仓库名`（或完整 Git 链接）按回车一键安装。

### Fcitx5 输入法怎么用上 Calico 的毛玻璃候选框？

`calico-shell` 内置了 Kimpanel D-Bus 服务。只要系统运行着标准 `fcitx5` 并在 `fcitx5-configtool`（附加组件）中开启了 **Kimpanel**，打字时候选词就会自动由 `calico-shell` 绘制。若想体验按 `Tab` 展开 3×3 九宫格选词，可搭配本仓库的 `addons/fcitx5-calico-grid/` 插件（详见 [`docs/ime-kimpanel.md`](docs/ime-kimpanel.md)）。

---

## 贡献与 PR 要求

本项目对代码质量、架构简洁度与资源占用有较高要求。在投入编码与提交 PR 前，请务必阅读以下规则：

1. **建议优先提 Issue 讨论，不承诺所有 PR 都会被 Merge**
   - 本项目**不承诺所有提交的 PR 都会被合并**。
   - 在开发新功能、调整架构或提交较大改动前，**强烈建议先提 Issue 讨论需求与设计方案**，确认方向符合项目目标后再动手实现，避免白费精力。
2. **PR 前请自觉通过全部测试与 Lint 检查**
   - 请在 `shell/` 目录下运行内置检查（离线环境可附加 `-Dlint=false` 并单独运行 `zig build i18n`）：

     ```bash
     cd shell
     zig build check
     ```

   - 检查内容涵盖：全部单元测试、单代码文件不超过 2000 行、新增/修改的 Zig 代码行不超过 100 个 UTF-8 码点、零拷贝（Zero-Copy）AST 与 `zlinter` 检查、i18n 检查（`shell/src/locales/` 之外禁止硬编码中日文文本）、`git diff --check` 空白格式检查，以及第一方代码净行数与函数数对比。
3. **使用 AI 辅助编写代码的特别要求**
   - **必须确保代码复用**：欢迎合理使用 AI 提效，但提交前请人工审阅并充分复用项目已有的核心模块（`shell/src/core/`、`shell/src/ui/`、合成器 SDK 等）。严禁直接提交 AI 生成的复制粘贴代码、重复辅助函数或无意义的冗余抽象层。
   - **不得影响项目的资源占用 Gate**：改动必须严格遵守项目的资源门禁（详见 [`docs/memory.md`](docs/memory.md) 与 [`docs/compositors.md`](docs/compositors.md) 的 `Resource gates`）——不得无故新增常驻线程、周期性轮询定时器、后台重连死循环、常驻子进程或泄漏文件描述符，且不得劣化空闲与压力测试（`shell/tools/measure.sh`、`shell/tools/soak.sh`）下的 PSS / RSS / VRAM、空闲唤醒次数与代码体积预算。

---

## 许可

本仓库使用 **三花许可证（Calico License，SPDX 标识符 `LicenseRef-Calico`）**，全文见 [`LICENSE`](LICENSE)：

- **前提条件**：你认同“三花猫猫有白，橘，黑三种颜色。”（`A calico cat has three colors: white, orange, and black.`）
- **授权方式**：认同时，你可以任选 **MIT**（[`LICENSE-MIT`](LICENSE-MIT)）或 **Apache-2.0**（[`LICENSE-APACHE`](LICENSE-APACHE)）协议使用、修改和分发本软件。
- 由于包含该附加条件，本许可证在形式上属于自定义许可证，而非标准 MIT 或 Apache-2.0。

以下文件不适用三花许可证：

- `patches/`：修改第三方项目的补丁，沿用对应上游项目的许可证（例如 COSMIC 程序为 GPL-3.0）。
- NeoLine 图标：采用 MIT 许可证，见 [`icons/LICENSE-NeoLine`](icons/LICENSE-NeoLine)。
- `icons/tray/comm-qq.svg` 和 `plugins/qqtui/qq.svg`：第三方标志文件。

插件仅负责启动或控制外部程序，不包含外部程序本身：

- `plugins/qqtui` 启动 [qqtui](https://github.com/bintis/qqtui)（MPL-2.0）。
- `plugins/liuguang` 控制 [liuguang](https://github.com/suluoMISS/liuguang)（MIT）。
