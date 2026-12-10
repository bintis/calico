# Calico

[English](README.md) | **简体中文** | [日本語](README.ja.md)

**Calico** 是一个面向纯原生 Wayland 桌面的轻量磨砂玻璃外壳（**`calico-shell`**）与配套会话生态。

核心外壳 `calico-shell` 使用 **Zig**、**Vulkan** 与自研 GPU 界面库 [**zui**](https://github.com/bintis/zui) 从零编写——单个常驻进程即可提供顶栏/底栏、程序坞、桌面（壁纸、图标与小组件）、启动器、控制中心、3D 窗口切换器、锁屏、通知、OSD、剪贴板历史、托盘与输入法候选框；原生支持 **Hyprland**、**niri**、**COSMIC（`cosmic-comp`）** 与 **umbriel** 四大 Wayland 合成器，并支持通过插件扩展更多组件与合成器。

> **快速上手**：面向普通用户的安装与配置指南（覆盖 **Nix Flake**、**Arch Linux**、**Ubuntu `.deb`** 与 **通用 Linux 二进制包**）请直接查看 **[安装教程（`docs/install.zh-CN.md`）](docs/install.zh-CN.md)**。

---

## 项目特色

- **真·完整桌面（图标、小组件与动态壁纸）**：不同于只有顶栏的工具，`calico-shell` 原生自带完整桌面层，将壁纸、桌面图标（`inotify` 监听、框选/拖拽网格、排序、完整右键菜单）、磨砂玻璃小组件（表盘时钟、交互日历、插件卡片）与 [`liuguang`](https://github.com/suluoMISS/liuguang) 动态视频壁纸绘制在同一画布上，并可在**桌面编辑模式**（`calico-shell edit`）中直接拖拽缩放。
- **丰富的 DIY 设定（实时热生效）**：通过独立图形设置 `calico-shell settings`（`shell.toml`）实时定制停靠边缘、栏/悬浮岛几何轮廓（直角/圆角/Pill/斜切/菱形/箭头/切角/多边形画板；分岛默认与 Dock 组成分离式任务栏）、壁纸动态取色、玻璃不透明度、图标包、输入法皮肤、Dock 样式与神灯动画，以及 **Flip 3D / Cover Flow / 网格**实时缩略图 `Alt+Tab` 切换器。
- **灵活的插件生态（脚本插件 + 多合成器驱动）**：支持零编译脚本扩展栏按钮、桌面小组件、下拉终端（`qqtui`）、终端配色同步（`ghostty`）、独占工作区（`looking-glass`）、动态壁纸（`liuguang`）以及新合成器驱动。默认安装包仅附带 `liuguang` 与内置合成器驱动，其余插件可在**设置 → 插件**中填 `作者/仓库` 一键安装。
- **单进程全栈与极低占用**：空闲零轮询，渲染后通过 `/proc/self/pagemap` 归还只读代码与字体页，全屏页面走 `dmabuf` 零拷贝，多画布共享同一个 `zui` GPU 图集（详见 [`docs/memory.md`](docs/memory.md)）。

> **实测数据与测试机说明**：在作者主机（**NixOS unstable、`seatd`、Hyprland 0.57.2 无 XWayland、4K 1.5x、AMD RX 9070 XT + 作者自行精简编译的无 LLVM 定制版 Mesa RADV 驱动**）上测得常驻空闲 **PSS ~7.2 MiB / RSS ~8.1 MiB**，65 分钟压测峰值 **PSS ~11.8 MiB / RSS ~15.3 MiB / 显存 ~163 MiB**。在发行版默认显卡驱动或其他硬件上用户态映射缓冲通常更大，实际占用一般会高于此数字。

---

## 安装与常用命令

安装包默认仅自带 **`liuguang`** 与内置合成器驱动（**`hyprland`**、**`niri`**、**`cosmic`**、**`umbriel`**）：

| 发行版 / 方式 | 快速安装 |
|---|---|
| **Nix / NixOS（Flake）** | 试运行：`nix run github:bintis/calico#calico-shell` · 安装：`nix profile add github:bintis/calico#calico-shell`（[Nix 完整说明](docs/nix.md)） |
| **Arch Linux** | 从 [GitHub Releases](https://github.com/bintis/calico/releases) 下载 `.pkg.tar.zst` · `sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst` |
| **Ubuntu / Debian** | 从 [GitHub Releases](https://github.com/bintis/calico/releases) 下载 `.deb` · `sudo apt install ./calico-shell_*_amd64.deb` |
| **通用 Linux 二进制包** | 解压后将 `bin/` 与 `share/` 合并到 `~/.local` 或 `/usr/local` |

```bash
calico-shell                     # 启动桌面外壳
calico-shell settings            # 打开图形化设置
calico-shell launcher toggle     # 打开或关闭启动器
calico-shell lock                # 立即锁屏
calicoctl state                  # 查看界面、活跃驱动与服务状态
calicoctl plugins list           # 列出已加载插件
```

更多命令见 `calico-shell --help` / `calicoctl help`，完整起步配置见 **[`docs/install.zh-CN.md`](docs/install.zh-CN.md)**。

---

## 文档导航

各模块详细说明、兼容矩阵与开发文档已按主题拆分至 [`docs/`](docs/)：

| 文档 | 内容 |
|---|---|
| [`docs/install.zh-CN.md`](docs/install.zh-CN.md) | 详细安装指南、合成器自启与快捷键配置、Fcitx5 设置与排错（[EN](docs/install.md) · [日本語](docs/install.ja.md)） |
| [`docs/hyprland-manual-setup.zh-CN.md`](docs/hyprland-manual-setup.zh-CN.md) | 完整 Calico Hyprland 组合手动配置（`hyprland.lua` / 分层 Acrylic / `hyprbars` / `hymission`）与 NixOS User Flake（默认关闭）模板（[EN](docs/hyprland-manual-setup.md)） |
| [`docs/distros-arch-ubuntu.zh-CN.md`](docs/distros-arch-ubuntu.zh-CN.md) | Arch Linux 与 Ubuntu（当前稳定版）纯净系统完整示例配置（[EN](docs/distros-arch-ubuntu.md)） |
| [`docs/compositor-support.md`](docs/compositor-support.md) | 各模块功能一览、Hyprland / niri / COSMIC / umbriel 详细能力矩阵与默认快捷键（英文） |
| [`docs/plugins.md`](docs/plugins.md) | 脚本插件 API（`plugin.toml` 字段、选项、环境变量、`exec` 输出协议、示例与 `calicoctl` 命令） |
| [`docs/compositor-sdk.md`](docs/compositor-sdk.md) | 合成器驱动 SDK（`driver.zig`、`sdk.Header`、`sdk.Verb` 与接入 5 步清单） |
| [`docs/nix.md`](docs/nix.md) | Nix Flake 输出说明、`calico-suite` 完整会话栈与 `lib.mkCalicoSession` 配置示例 |
| [`docs/ime-kimpanel.md`](docs/ime-kimpanel.md) | Fcitx5 Kimpanel 候选窗、`Tab` 九宫格（`fcitx5-calico-grid`）与光标跟随说明 |
| [`docs/ipc.md`](docs/ipc.md) | `calicoctl` 套接字 IPC 协议与状态命令 |
| [`docs/memory.md`](docs/memory.md) | 内存与显存预算、页面回收与 `dmabuf` 架构设计 |
| [`docs/compositors.md`](docs/compositors.md) | 各合成器驱动实测性能基线与资源门禁指标 |

所有支持的合成器均可直接使用**发行版官方原版**，无需任何修改版 WM。

---

## 目录结构

```text
flake.nix                    Nix Flake：packages、overlays、lib.mkCalicoSession
shell/                       calico-shell 与 calicoctl 源码（Zig + zui）
plugins/                     合成器驱动（hyprland / niri / cosmic / umbriel）与官方扩展插件
addons/                      fcitx5-calico-grid 与 hypr-ime-cursor 可选附加组件
nix/                         Nix 软件包定义与完整会话栈（calico-session.nix / calico-sessions.nix）
patches/                     按上游项目分类的可选补丁（Hyprland / hyprbars / hymission / COSMIC）
config/                      官方会话默认配置（calico.lua 等）
src/                         calico-login1-shim（无 logind/elogind 环境下的可选 login1 兼容层）
icons/                       NeoLine 符号图标、应用图标与托盘图标替换（见 icons/README.md）
tools/                       自动化测试与验收工具
docs/                        安装教程、功能矩阵、插件与合成器开发文档及性能记录
```

---

## 常见问题

- **支持 X11 或 XWayland 吗？** 不支持。`calico-shell` 完全构建于纯原生 Wayland 协议之上，不链接 X11 库，也不针对 XWayland 做适配。
- **想适配其他合成器（如 Sway / River / Labwc）怎么办？** 支持 `wlr-layer-shell` 的合成器原生即可运行基础桌面界面；如需完整工作区、窗口、布局与设置同步，可参考 [`docs/compositor-sdk.md`](docs/compositor-sdk.md) 编写驱动插件。
- **扩展插件需要另外安装吗？** 默认仅自带 `liuguang` 与内置合成器驱动；其余可选或第三方插件放入 `~/.config/calico-shell/plugins/` 或在**设置 → 插件**填写 GitHub `作者/仓库名` 即可安装。
- **Fcitx5 怎么用上磨砂玻璃候选框？** 在 `fcitx5-configtool` 中启用 **Kimpanel** 附加组件即可；搭配 `addons/fcitx5-calico-grid/` 还支持 `Tab` 展开多行九宫格（见 [`docs/ime-kimpanel.md`](docs/ime-kimpanel.md)）。

---

## 贡献与 PR 指南

欢迎提交 Issue 和 Pull Request。为提高协作与评审效率，提交代码前建议留意以下几点：

1. **大改动先开 Issue 讨论**
   - 新增较大功能或调整架构前，建议先通过 Issue 对齐需求与设计方向（大型 PR 可能会根据项目规划评估是否合入）。
2. **运行本地检查**
   - 提交前请在 `shell/` 目录下执行内置检查（离线环境可附加 `-Dlint=false` 并单独运行 `zig build i18n`）：

     ```bash
     cd shell
     zig build check
     ```

   - 检查涵盖单元测试、文件与行长限制、零拷贝/`zlinter` 规则、i18n 文本检查（`shell/src/locales/` 外避免硬编码中日文字符）及 `git diff --check`。
3. **保持代码复用与资源意识**
   - 可以使用 AI 辅助开发，但提交前请人工确认已复用现有模块（`shell/src/core/`、`shell/src/ui/`、合成器 SDK 等），并遵守 [`docs/memory.md`](docs/memory.md) 与 [`docs/compositors.md`](docs/compositors.md) 中的资源门禁（避免多余常驻线程、轮询定时器或内存/fd 泄漏）。

---

## 许可

本仓库使用 **三花许可证（Calico License，SPDX 标识符 `LicenseRef-Calico`）**，全文见 [`LICENSE`](LICENSE)：

- **前提条件**：你认同“三花猫猫有白，橘，黑三种颜色。”（*"A calico cat has three colors: white, orange, and black."*）
- **授权方式**：认同时，你可以任选 **MIT**（[`LICENSE-MIT`](LICENSE-MIT)）或 **Apache-2.0**（[`LICENSE-APACHE`](LICENSE-APACHE)）使用、修改和分发本软件。（因含前置条件，形式上属于自定义许可证而非标准 MIT / Apache-2.0。）

例外：`patches/` 沿用对应上游许可证；NeoLine 图标使用 MIT（[`icons/LICENSE-NeoLine`](icons/LICENSE-NeoLine)）；`icons/tray/comm-qq.svg` 与 `plugins/qqtui/qq.svg` 为第三方标志；插件仅启动或控制外部程序（`plugins/qqtui` → [qqtui](https://github.com/bintis/qqtui)，MPL-2.0；`plugins/liuguang` → [liuguang](https://github.com/suluoMISS/liuguang)，MIT）。
