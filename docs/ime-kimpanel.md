# Fcitx5 Headless (Kimpanel) + Calico IME 候选框与九宫格展开指南

本文档说明 `calico-shell` 原生 Wayland 输入法候选框（Kimpanel 协议）的架构、Hyprland 光标锚定补丁、`fcitx5-calico-grid` 按键接管插件，以及在 NixOS / Calico 会话中的配置方法。

## 1. 架构概览

1. **D-Bus 服务 (`shell/src/services/kimpanel.zig`)**
   - 直接复用 `calico-shell` 现有的 Session D-Bus 异步连接（零新增线程或 D-Bus 连接）。
   - 注册 `org.kde.impanel`（路径 `/org/kde/impanel`），实现 `org.kde.impanel2` (`SetLookupTable`、`SetSpotRect`、`SetRelativeSpotRect`、`SetRelativeSpotRectV2`) 与扩展接口 `org.calico.impanel.Grid` (`Action`)。
   - 订阅 `org.kde.kimpanel.inputmethod` 信号（`UpdatePreeditText`、`UpdateAux`、`ShowPreedit`、`ShowLookupTable`、`ShowAux`、`UpdateLookupTableCursor` 等），并在取得总线名及 `fcitx5` 重启时发出 `PanelCreated2`。
2. **原生 Wayland 光标定位 (`patches/hyprland/hyprland-ime-cursor-rect.patch` / `addons/hypr-ime-cursor/` + `shell/src/services/hypr.zig`)**
   - 在原生 Wayland (`zwp_text_input_v3`) 下，`fcitx5` 通过 `SetSpotRect` 往往只上报 `(0, 0, 0, 0)`。
   - Hyprland 补丁（以及无需重启 Hyprland 的热加载插件 `hypr-ime-cursor` / `libhypr-ime-cursor.so`）计算当前激活的 `CTextInput` 的全局逻辑坐标 (`CWLSurface::getSurfaceBoxGlobal() + cursorBox()`)，在无法获取精确 caret 时降级为聚焦 surface 包围盒；通过 Socket2 推送 `imecursor>>state,x,y,w,h` 并提供 `hyprctl imecursor` / `hyprctl -j imecursor` 按需查询。
   - `calico-ime` 层（`layer = .overlay`, `namespace = "calico-ime"`）根据光标所在监视器定位，靠近底部/右侧屏幕边缘时自动翻转到光标上方并做四边防裁切钳位。
3. **macOS 风格候选条与 `Tab` 网格 (`shell/src/surfaces/ime.zig` + `addons/fcitx5-calico-grid/`)**
   - **默认折叠态**：单行紧凑玻璃候选条（最多展示 7 项窗口，支持页内滑动与 `Tab ▾` 指示）。
   - **展开态（按 `Tab`）**：`≤9` 项按 **3×3 九宫格**排布；`>9` 项按最多 **5×9** 多行网格排布。
   - `fcitx5-calico-grid` (`libcalicogrid.so`) 仅在 `candidateList()` 非空且 `org.kde.impanel` 在线时拦截：
     - `Tab`：展开 / 收起网格（不干扰未打字时的全局 `Tab`）。
     - 展开态内：`↑↓←→` 网格移动高亮、`Return` / `KP_Enter` / `Space` 上屏选中词、`Esc` / `Tab` 收回折叠态、`Page_Up`/`Page_Down`/`-`/`=` 翻页、`1..9` 选取当前行对应候选词。

## 2. NixOS / Fcitx5 启用配置

### 2.1 在系统 Fcitx5 中加入 `fcitx5-calico-grid`

在 NixOS 配置（或 overlay）中使用 `calico-shell` flake 提供的 `pkgs.fcitx5-calico-grid`：

```nix
i18n.inputMethod = {
  enable = true;
  type = "fcitx5";
  fcitx5 = {
    waylandFrontend = true;
    addons = with pkgs; [
      fcitx5-rime
      pkgs.fcitx5-calico-grid
    ];
  };
};
```

如果手动通过 `calicoSuite` 环境运行，可将插件路径加入 `FCITX_ADDON_DIRS`（与 `XDG_DATA_DIRS`）：

```sh
export FCITX_ADDON_DIRS="<calicoSuite>/lib/fcitx5:${FCITX_ADDON_DIRS:-}"
export XDG_DATA_DIRS="<calicoSuite>/share:${XDG_DATA_DIRS:-}"
```

### 2.2 Fcitx5 配置（禁用 `classicui`，启用无头 `kimpanel` + `calicogrid`）

1. 将全局主题 / UI 插件切为 **无窗口前端（Kimpanel）** —— 编辑 `~/.config/fcitx5/config`：
   ```ini
   [Behavior/DisabledAddons]
   0=classicui
   ```
   > 说明：禁用 `classicui` 后，`fcitx5` 会自动使用优先级为 `50` 的 `kimpanel` 作为 UI 后端，不再自绘 Wayland popup 窗口。请勿把 `kimpanel` 或 `calicogrid` 放进 `DisabledAddons`。

2. 增大输入法单页候选数量以喂满 5×9 展开网格：
   - **Rime**（推荐，编辑 `~/.local/share/fcitx5/rime/default.custom.yaml`）：
     ```yaml
     patch:
       menu/page_size: 45
     ```
     部署 Rime 后每次选词可直接预拉取 45 项（展开态 5×9 一页显示；未按 `Tab` 时 `calico-ime` 仅以单行 7 项紧凑条呈现）。
   - **Fcitx5 内置引擎（如 Pinyin / Table）**（可选，`~/.config/fcitx5/conf/pinyin.conf`）：
     ```ini
     PageSize=45
     ```

3. 重启 `fcitx5` 使配置生效：
   ```sh
   fcitx5 -r -d
   ```

## 3. 实机验证与排查命令

```sh
# 1. 验证 calico-shell 已接管 org.kde.impanel
busctl --user list | grep impanel
busctl --user introspect org.kde.impanel /org/kde/impanel

# 2. 验证 Hyprland 光标导出（未重启应用 patch 时可先热加载插件）
# nix build --offline path:.#hypr-ime-cursor --no-link --print-out-paths
# hyprctl plugin load <out>/lib/libhypr-ime-cursor.so
hyprctl -j imecursor

# 3. 检查 calico-shell IME 运行状态（含纯净 Wayland 精简状态）
calico-shell ime state
calico-shell ime slim
calico-shell ime toggle-grid
```

## 4. 纯净 Wayland 精简版 Fcitx5 (`fcitx5-calico`)

由于 `calico-shell` 仅面向纯 Wayland 会话并通过 Kimpanel 完整接管输入法 UI，仓库提供了编译期与运行期双重精简方案：

- **Nix 编译期精简 (`nix/fcitx5-calico.nix` / `packages.fcitx5-calico`)**：关闭 `ENABLE_X11`、`ENABLE_ENCHANT`、`ENABLE_EMOJI` 与 `BUILD_SPELL_DICT`，移除 `classicui`（Cairo/Pango/GdkPixbuf/RSVG/Yoga）与 `virtualkeyboard` 依赖，并裁剪 `xcb`、`xim`、`quickphrase`、`spell`、`unicode`、`clipboard`、`waylandegl`、`fcitx4frontend` 插件，仅保留 `wayland`、`waylandim`、`dbus`、`dbusfrontend`、`kimpanel`、`keyboard`、`imselector`。
- **运行期一键精简 (`calico-shell ime slim [--restart]`)**：向 `$XDG_CONFIG_HOME/fcitx5/config` 写入 `DisabledAddons` 并在 `设置 -> 资源` 中提供“Wayland 纯净输入法精简 (Fcitx5)”入口。

## 5. 零驻留内存约定

- `calico-shell` 启动后完全不创建 IME Wayland surface、Vulkan/SHM swapchain 或字形图集。
- `Kimpanel` 所有候选词与 preedit 缓存以零容量 `.empty` 启动；候选框关闭 2000 ms 后销毁 `Surface` 并调用 `clearAndFree` + `memory.trimHeap()` 归还全部内存与显存。
