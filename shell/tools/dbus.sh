#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# D-Bus check of calico-shell in a private, headless Hyprland session
# (Calico/tools/harness.sh, private dbus-run-session bus): the
# notification server (notify-send, gdbus, action buttons, close reasons,
# --replace-notifications) and the tray (watcher, host-only mode, icons
# from IconThemePath, IconPixmap and the theme, duplicates, NewIcon,
# Activate, dbusmenu, item exit). Takes screenshots.
# Usage: shell/tools/dbus.sh <calico-shell binary> <calico-sni-test binary> <output directory>
# (calico-sni-test: nix develop -c zig build sni-test)
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

dbus_main() {
  session_start || return 1
  local pid pid2 a b c
  dbus-monitor --session "interface='org.freedesktop.Notifications'" "interface='org.kde.StatusNotifierWatcher'" >"$OUT/monitor.txt" 2>&1 &
  HARNESS_PIDS+=($!)
  [ -n "${CALICO_DBUS_MONITOR_ALL:-}" ] && { dbus-monitor --session >"$OUT/monitor-all.txt" 2>&1 & }
  HARNESS_PIDS+=($!)
  spawn "$BIN" --trace "$OUT/trace.txt" --exit-after 170000 >"$OUT/shell.log" 2>&1
  pid=$!
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; cat "$OUT/shell.log"; return 1; }
  sleep 2

  # --- notifications ---------------------------------------------------------
  gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
    --method org.freedesktop.Notifications.GetServerInformation | tee "$OUT/server.txt"
  check "server name is calico-shell" grep -q "'calico-shell'" "$OUT/server.txt"
  gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
    --method org.freedesktop.Notifications.GetCapabilities | tee "$OUT/caps.txt"
  check "capabilities: actions, body, persistence" grep -q "'actions'.*'persistence'" "$OUT/caps.txt"
  notify-send -a Firefox -i firefox "下载完成" "report.pdf 已保存到下载文件夹。"
  notify-send -a "构建" -u critical "构建失败" "calico-shell: 2 个错误"
  notify-send -a "Clip" -e "已复制" "临时通知（transient）" -t 1500
  ( notify-send -a Chat -A default=打开 -A reply=回复 -A later=稍后 "新消息" "今晚八点开会，请准时参加。" >"$OUT/action.txt" 2>&1 ) &
  sleep 1
  shot 01-toasts
  # Click the first action button of the newest toast ("回复").
  read -r nx ny nw nh < <(layer_rect calico-notifications)
  click "$((nx + 24 + 12 + 16))" "$((ny + 24 + 74 + 12))"
  sleep 0.8
  check "action button sends ActionInvoked (reply)" grep -q '^reply$' "$OUT/action.txt"
  gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
    --method org.freedesktop.Notifications.CloseNotification 1 >/dev/null
  sleep 2.5
  check "transient notification left the history" bash -c "! grep -q '临时通知' <(\"$BIN\" state; true) && grep -q 'uint32 3' \"$OUT/monitor.txt\""
  shot 02-after-action
  "$BIN" popup notifications >/dev/null; sleep 0.8
  shot 03-notification-list
  "$BIN" popup none >/dev/null; sleep 0.4

  # --- tray ------------------------------------------------------------------
  mkdir -p "$OUT/trayicons"
  cp /run/current-system/sw/share/icons/hicolor/48x48/apps/fcitx_mozc_tool.png "$OUT/trayicons/qq-tray-1.png"
  spawn "$SNI" --id qq-like --title QQ --theme-path "$OUT/trayicons" --icon-name qq-tray-1 --exit-after 160000 >"$OUT/item-a.log" 2>&1
  a=$!
  spawn "$SNI" --id pixmap --title Pixmap --pixmap --twice --change-after 5000 --exit-after 160000 >"$OUT/item-b.log" 2>&1
  b=$!
  spawn "$SNI" --id themed --title Firefox --icon-name firefox --by-path --exit-after 160000 >"$OUT/item-c.log" 2>&1
  c=$!
  spawn "$SNI" --id hidden --title Hidden --icon-name firefox --status Passive --exit-after 160000 >"$OUT/item-d.log" 2>&1
  sleep 2
  "$BIN" tray | tee "$OUT/tray1.txt"
  check "watcher owned by the shell" grep -q 'tray watcher=true' "$OUT/tray1.txt"
  check "4 items (duplicate registration shown once)" grep -q 'items=4' "$OUT/tray1.txt"
  check "IconThemePath icon resolved to a file" grep -q "file=$OUT/trayicons/qq-tray-1.png" "$OUT/tray1.txt"
  check "3 visible items on the bar (passive hidden)" test "$(grep -c '^bar .* item ' "$OUT/tray1.txt")" = 3
  shot 04-bar-tray "$((LAYOUT_W - 420)),0 420x36"
  # The bar rectangle of the qq-like item.
  local qi
  qi=$(sed -n 's/^item \([0-9]*\) .* id=qq-like .*/\1/p' "$OUT/tray1.txt")
  read -r ix iy iw ih < <(sed -n "s/^bar .* item $qi rect=\([0-9.]*\),\([0-9.]*\),\([0-9.]*\),\([0-9.]*\)/\1 \2 \3 \4/p" "$OUT/tray1.txt" | awk '{printf "%d %d %d %d\n", $1, $2, $3, $4}')
  local cx=$((ix + iw / 2)) cy=$((iy + ih / 2))
  click "$cx" "$cy" ; sleep 0.5
  check "left click: Activate" grep -q '^call Activate' "$OUT/item-a.log"
  click "$cx" "$cy" middle ; sleep 0.5
  check "middle click: SecondaryActivate" grep -q '^call SecondaryActivate' "$OUT/item-a.log"
  scroll "$cx" "$cy" 1 >/dev/null 2>&1; sleep 0.3
  click "$cx" "$cy" right ; sleep 0.8
  shot 05-tray-menu
  check "right click: GetLayout" grep -q '^menu GetLayout 0' "$OUT/item-a.log"
  read -r mx my mw mh < <(layer_rect calico-menu)
  check "menu surface open" test -n "$mx"
  # Rows: Open window (y 6..36), separator (9), Mute (45..75), More (75..105).
  click "$((mx + 24 + 60))" "$((my + 24 + 6 + 30 + 9 + 15))" ; sleep 0.6
  check "menu click: Event 3 clicked" grep -q '^menu Event 3 clicked' "$OUT/item-a.log"
  click "$cx" "$cy" right ; sleep 0.8
  read -r mx my mw mh < <(layer_rect calico-menu)
  shot 06-tray-menu-checked
  click "$((mx + 24 + 60))" "$((my + 24 + 6 + 30 + 9 + 30 + 15))" ; sleep 0.8
  check "submenu: GetLayout 4" grep -q '^menu GetLayout 4' "$OUT/item-a.log"
  shot 07-tray-submenu
  key Escape ; sleep 0.4
  key Escape ; sleep 0.6
  click 900 600 ; sleep 0.5
  sleep 3
  "$BIN" tray >"$OUT/tray2.txt"
  check "NewIcon re-read (pixmap item)" grep -q 'title=SNI test (changed)' "$OUT/tray2.txt"
  shot 08-bar-after-newicon "$((LAYOUT_W - 420)),0 420x36"
  kill "$c"; sleep 0.8
  "$BIN" tray | tee "$OUT/tray3.txt"
  check "item gone after its process exits" grep -q 'items=3' "$OUT/tray3.txt"

  # --- second shell: host-only tray, --replace-notifications ---------------
  mkdir -p "$RUN/second"
  XDG_RUNTIME_DIR="$RUN/second" WAYLAND_DISPLAY="$RUN/wayland-1" spawn "$BIN" --no-dock --replace-notifications --exit-after 60000 >"$OUT/shell2.log" 2>&1
  pid2=$!
  wait_for 50 test -S "$RUN/second/calico-shell.sock"
  sleep 2
  XDG_RUNTIME_DIR="$RUN/second" "$BIN" tray | tee "$OUT/tray-host.txt"
  check "second shell: host only, sees the items" grep -q 'tray watcher=false .* items=3' "$OUT/tray-host.txt"
  notify-send -a Test "替换" "第二个外壳接收这条通知"
  sleep 0.5
  check "second shell took org.freedesktop.Notifications" grep -q 'serving org.freedesktop.Notifications' "$OUT/shell2.log"
  check "first shell logged the lost name" grep -q 'lost org.freedesktop.Notifications' "$OUT/shell.log"
  XDG_RUNTIME_DIR="$RUN/second" "$BIN" quit >/dev/null; wait "$pid2"

  "$BIN" state >"$OUT/state.txt"
  mem_sample "$pid" end
  "$BIN" quit >/dev/null
  wait "$pid"; echo "shell exit $?"
  cat "$OUT/results.txt"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rdb} CALICO_TEST_MODE=${CALICO_TEST_MODE:-2560x1440@60} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-2}
SNI=$(realpath "$2")
harness_base_init "$1" "$3" || exit 1
export SNI
HARNESS_VARS=SNI
cat >>"$OUT/hyprland.lua" <<'EOF'
hl.config({ misc = { disable_watchdog_warning = true } })
for _, ns in ipairs({ "calico-bar", "calico-dock" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.12, no_anim = true })
end
for _, ns in ipairs({ "calico-popup", "calico-notifications", "calico-osd", "calico-menu" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.3, no_anim = true })
end
EOF
harness_exec "${CALICO_TEST_TIMEOUT:-240}" dbus_main 2>&1 | tee "$OUT/run.log"
