#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Island check of calico-shell in a private, headless Hyprland session
# (tools/harness.sh): the islands beside a long Dock (many pins), the system
# monitor cell closed and open, and the liquid bridge to the Dock.
# Usage: shell/tools/island-check.sh <calico-shell binary> <output directory> [pins]
# ISLAND_CONFIG=<shell.toml>: use this configuration instead of the default one.
# BURST=<n>: n more shots, 40 ms apart, while the cell opens (motion check).
# Results: <output>/shots/*.png, <output>/state-*.txt
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

isl_main() {
  session_start || return 1
  spawn "$BIN" --exit-after 600000 >"$OUT/shell.log" 2>&1
  local pid=$! x y
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; cat "$OUT/shell.log"; return 1; }
  sleep 2
  "$BIN" dock autohide never >/dev/null; sleep 1.5
  "$BIN" state >"$OUT/state-01.txt"
  shot 01-closed
  x=${HOVER_X:-200}; y=${HOVER_Y:-1040}
  move $((x - 5)) "$y"; move "$x" "$y"
  for ((i = 0; i < ${BURST:-0}; i++)); do shot "burst-$(printf %02d "$i")"; sleep 0.04; done
  sleep 0.08; shot 02-opening
  sleep 0.15; shot 03-opening
  sleep 1; shot 04-open
  "$BIN" state >"$OUT/state-02.txt"
  move 960 400; sleep 1.2; shot 05-closed-again
  "$BIN" quit >/dev/null
  wait "$pid"; echo "shell exit $?"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-risl} CALICO_TEST_MODE=${CALICO_TEST_MODE:-3840x2160@60} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-2}
harness_base_init "$1" "$2" || exit 1
pins=${3:-16}
apps=(com.google.Chrome com.mitchellh.ghostty com.obsproject.Studio md.obsidian.Obsidian io.missioncenter.MissionCenter qq mpv gvim htop kephal magpie osu winc animeflow uta-studio looking-glass-client com.anthropic.Claude org.gnome.Zenity)
list=""
for a in "${apps[@]:0:$pins}"; do list="$list\"$a.desktop\", "; done
mkdir -p "$OUT/config/calico-shell"
if [ -n "${ISLAND_CONFIG:-}" ]; then
  cp "$ISLAND_CONFIG" "$OUT/config/calico-shell/shell.toml"
else
cat >"$OUT/config/calico-shell/shell.toml" <<EOF
version = 1
[appearance]
theme = "dark"
shape = "pill"
[dock]
style = "glass"
autohide = "never"
enabled = true
icon_size = ${ICON_SIZE:-52}
pins = [${list%, }]
[bar]
islands = true
island_look = "nested"
beside_dock = true
layout = "L:weather,resources | R:tray,ime,network,volume,battery,notifications,clock"
EOF
fi
export HOVER_X HOVER_Y BURST
HARNESS_VARS="HOVER_X HOVER_Y BURST" harness_exec "${CALICO_TEST_TIMEOUT:-120}" isl_main 2>&1 | tee "$OUT/run.log"
