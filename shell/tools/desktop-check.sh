#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Desktop surface check of calico-shell in a private, headless Hyprland session
# (tools/harness.sh): wallpaper, icons, selection (click, Ctrl+click, rubber
# band), drag, context menu and submenu, new folder and rename, trash, and
# the wallpaper cross-fade. It makes its own desktop directory, wallpaper
# setting and state directory under the output directory.
# Needs calico-test-input with "down", "up" and "mods" (tools/test_input.zig).
# Usage: shell/tools/desktop-check.sh <calico-shell binary> <output directory>
# Results: <output>/shots/*.png, <output>/state-*.txt, <output>/results.txt
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

icon_xy() { # center of the icon with this name: icon_xy NAME
  "$BIN" desktop state | awk -v n="name=$1" '$1 == "icon" && $NF == n { split($2, r, ","); printf "%d %d\n", r[1] + r[3] / 2, r[2] + 32 }' | head -1
}
state() { "$BIN" desktop state >"$OUT/state-$1.txt"; }

desk_main() {
  session_start || return 1
  spawn "$BIN" --trace "$OUT/trace.txt" --exit-after 600000 >"$OUT/shell.log" 2>&1
  local pid=$! x y i
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; cat "$OUT/shell.log"; return 1; }
  wait_for 150 sh -c '"$BIN" desktop state | grep -q "wallpaper=tiles.*fading=false"'
  sleep 1
  state 01
  mem_sample "$pid" start
  shot 01-desktop
  check "icons placed" grep -q 'placed=1[0-9]' "$OUT/state-01.txt"
  check "wallpaper tiles" grep -q 'wallpaper=tiles tiles=[0-9]' "$OUT/state-01.txt"
  # Selection: click, Ctrl+click.
  read -r x y < <(icon_xy readme.txt); click "$x" "$y"; sleep 0.4
  read -r x y < <(icon_xy 照片); input mods ctrl; click "$x" "$y"; input mods none; sleep 0.4
  state 02; shot 02-select
  check "click and ctrl+click select two" test "$(grep -c 'sel=true' "$OUT/state-02.txt")" -eq 2
  # Rubber band from an empty place.
  move 700 300; input down; move 600 260; move 400 200; move 150 160; sleep 0.4
  shot 03-rubber
  input up; sleep 0.3; state 03
  check "rubber band selects" test "$(grep -c 'sel=true' "$OUT/state-03.txt")" -ge 2
  # Drag one icon to another place.
  click 900 600; sleep 0.3
  read -r x y < <(icon_xy notes.md); click "$x" "$y"; sleep 0.5
  move "$x" "$y"; input down
  for i in 1 2 3 4 5 6; do move $((x + i * 60)) $((y + i * 25)); done
  sleep 0.3; shot 04-dragging
  input up; sleep 0.5; state 04; shot 05-dropped
  cp "$XDG_STATE_HOME/calico-shell/desktop-HEADLESS-1.tsv" "$OUT/positions.tsv" 2>/dev/null
  check "drag saves positions" grep -q 'notes.md' "$OUT/positions.tsv"
  check "drag moved the icon" sh -c "grep 'name=notes.md' '$OUT/state-04.txt' | grep -qv 'cell=0,'"
  # Context menu on the empty desktop, then the sort submenu (row 1: y+5+30+15).
  click 1000 400 right; sleep 0.6
  shot 06-menu
  "$HYPRCTL" -j layers >"$OUT/layers-menu.json"
  move 1050 $((400 + 5 + 30 + 15)); sleep 0.6
  shot 07-submenu
  check "menu open" sh -c '"$BIN" desktop state | grep -q "menu=true"'
  # New -> Folder (row 7 "新建" at y+188, submenu row 0 "文件夹" at x+260, y+188), then rename by typing.
  move 1050 $((400 + 188)); sleep 0.4
  move 1260 $((400 + 188)); sleep 0.2; click 1260 $((400 + 188)); sleep 1
  shot 08-new-folder
  key BackSpace
  typetext "Work"; sleep 0.3; shot 09-rename
  key Return; sleep 1; state 05
  check "new folder renamed" test -d "$XDG_DESKTOP_DIR/新建文件Work"
  # Copy readme.txt from icon menu (row 5 "复制" at y+149), then Paste on empty desktop (row 4 "粘贴" at y+119).
  read -r x y < <(icon_xy readme.txt); click "$x" "$y" right; sleep 0.5
  click $((x + 40)) $((y + 149)); sleep 0.4
  check "clipboard holds copied file" sh -c '"$BIN" clipboard state | grep -q "has_files=true"'
  click 1200 400 right; sleep 0.5
  click 1250 $((400 + 119)); sleep 0.8
  check "paste duplicated readme.txt on desktop" test -f "$XDG_DESKTOP_DIR/readme - 副本.txt"
  # Trash from the icon menu (row 10 "移到回收站" at y+278).
  read -r x y < <(icon_xy archive.zip); click "$x" "$y" right; sleep 0.6
  shot 10-icon-menu
  click $((x + 40)) $((y + 278)); sleep 1
  check "trash moved archive.zip" test -f "$XDG_DATA_HOME/Trash/files/archive.zip"
  check "trash info written" test -f "$XDG_DATA_HOME/Trash/info/archive.zip.trashinfo"
  state 06
  # "wallpaper next" (IPC): the next image of the directory. The menu has no such item.
  before=$("$BIN" wallpaper)
  "$BIN" wallpaper next >/dev/null; sleep 0.5
  check "wallpaper next changes the wallpaper" test "$("$BIN" wallpaper)" != "$before"
  wait_for 150 sh -c '"$BIN" desktop state | grep -q "pending=false decoding=false"'; sleep 1
  # Wallpaper cross-fade.
  "$BIN" wallpaper /run/current-system/sw/share/backgrounds/cosmic/orion_nebula_nasa_heic0601a.jpg
  wait_for 150 sh -c '"$BIN" desktop state | grep -q "fading=true"'
  sleep 0.25; shot 11-fade-mid
  sleep 1; shot 12-fade-done; state 07
  check "wallpaper setting written" grep -q orion "$XDG_CONFIG_HOME/cosmic/com.system76.CosmicBackground/v1/all"
  # Pilot widgets (Clock + Calendar) and KDE/Glumi Desktop Edit Mode.
  check "pilot clock & calendar widgets active" sh -c '"$BIN" desktop state | grep -q "widgets=2"'
  "$BIN" edit open >/dev/null; sleep 0.5
  shot 15-edit-mode
  check "edit mode opens" sh -c '"$BIN" edit state | grep -q "open=true"'
  "$BIN" edit close >/dev/null; sleep 0.4
  check "edit mode closes cleanly" sh -c '"$BIN" edit state | grep -q "open=false"'
  # Icon size large.
  "$BIN" desktop size large >/dev/null; sleep 0.8; shot 14-large
  "$BIN" desktop size medium >/dev/null; sleep 0.5
  # Double click a .desktop launcher: the application starts.
  read -r x y < <(icon_xy terminal.desktop); click "$x" "$y"; click "$x" "$y"
  wait_for 50 sh -c '"$HYPRCTL" clients | grep -q CosmicTerm'
  check "double click opens the launcher" sh -c '"$HYPRCTL" clients | grep -q CosmicTerm'
  shot 13-opened
  "$HYPRCTL" dispatch killactive >/dev/null; sleep 0.5
  mem_sample "$pid" end
  "$BIN" state >"$OUT/state-shell.txt"
  "$BIN" quit >/dev/null
  wait "$pid"; echo "shell exit $?"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rdk} CALICO_TEST_MODE=${CALICO_TEST_MODE:-3840x2160@60} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-2}
harness_base_init "$1" "$2" || exit 1
# Desktop directory, wallpaper setting and state of the test.
XDG_DESKTOP_DIR=$OUT/Desktop XDG_STATE_HOME=$OUT/state
rm -rf "$XDG_DESKTOP_DIR" "$XDG_STATE_HOME" "$OUT/data/Trash"
mkdir -p "$XDG_DESKTOP_DIR"/{项目,照片,一个名字很长的文件夹用来测试两行标签} "$XDG_STATE_HOME" "$OUT/config/cosmic/com.system76.CosmicBackground/v1"
printf 'hello\n' >"$XDG_DESKTOP_DIR/readme.txt"
printf '# notes\n' >"$XDG_DESKTOP_DIR/notes.md"
: >"$XDG_DESKTOP_DIR/report.pdf"; : >"$XDG_DESKTOP_DIR/music.mp3"; : >"$XDG_DESKTOP_DIR/archive.zip"; : >"$XDG_DESKTOP_DIR/movie.mkv"
printf '#!/bin/sh\n' >"$XDG_DESKTOP_DIR/build.sh"
cp /run/current-system/sw/share/backgrounds/cosmic/COSMIC-logo-White.png "$XDG_DESKTOP_DIR/photo.png" 2>/dev/null || : >"$XDG_DESKTOP_DIR/photo.png"
printf '[Desktop Entry]\nType=Application\nName=Terminal\nName[zh_CN]=终端\nExec=cosmic-term\nIcon=com.system76.CosmicTerm\n' >"$XDG_DESKTOP_DIR/terminal.desktop"
printf '(\n    output: "all",\n    source: Path("/run/current-system/sw/share/backgrounds/cosmic/round_moons_nasa.jpg"),\n    filter_by_theme: true,\n    rotation_frequency: 300,\n    filter_method: Lanczos,\n    scaling_mode: Zoom,\n    sampling_method: Alphanumeric,\n)' >"$OUT/config/cosmic/com.system76.CosmicBackground/v1/all"
export XDG_DESKTOP_DIR XDG_STATE_HOME
HARNESS_VARS="XDG_DESKTOP_DIR XDG_STATE_HOME" harness_exec "${CALICO_TEST_TIMEOUT:-240}" desk_main 2>&1 | tee "$OUT/run.log"
