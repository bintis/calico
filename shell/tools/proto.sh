#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Prototype check of calico-shell in a private, headless Hyprland session
# (Calico/tools/harness.sh): starts two test windows, the shell, opens
# every popup page, the launcher, toasts and the OSD, and takes screenshots.
# Usage: shell/tools/proto.sh <calico-shell binary> <output directory>
# Results: <output>/shots/*.png, <output>/state.txt, <output>/shell.log
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

proto_main() {
  session_start || return 1
  local pid
  spawn cosmic-term >"$OUT/term1.log" 2>&1
  sleep 1.5
  spawn cosmic-term >"$OUT/term2.log" 2>&1
  sleep 1.5
  spawn "$BIN" --trace "$OUT/trace.txt" --exit-after 600000 >"$OUT/shell.log" 2>&1
  pid=$!
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; cat "$OUT/shell.log"; return 1; }
  sleep 3
  "$BIN" state | tee "$OUT/state.txt"
  "$HYPRCTL" -j layers >"$OUT/layers.json"
  mem_sample "$pid" start
  shot 01-desktop
  shot 02-bar "0,0 ${LAYOUT_W}x40"
  for page in center volume network notifications power launcher; do
    "$BIN" popup "$page" >/dev/null
    sleep 0.8
    shot "03-popup-$page"
  done
  typetext "term" ; sleep 0.5; shot 04-launcher-search
  key Escape; sleep 0.5
  "$BIN" popup none >/dev/null; sleep 0.5
  "$BIN" notify "构建完成|calico-shell 原型构建成功，用时 57 秒。|Nix" >/dev/null
  sleep 0.3
  "$BIN" notify "新消息|今晚八点开会，请准时参加。|Chat" >/dev/null
  sleep 0.8
  shot 05-toasts
  "$BIN" volume up >/dev/null; sleep 0.5
  shot 06-osd
  # Dock hover: magnification and tooltip.
  read -r dx dy dw dh < <(sed -n 's/^dock .* rect=\([0-9.]*\),\([0-9.]*\),\([0-9.]*\),\([0-9.]*\).*/\1 \2 \3 \4/p' "$OUT/state.txt" | head -1)
  if [ -n "${dx:-}" ]; then
    move "$(awk -v x="$dx" 'BEGIN{printf "%d", x + 40}')" "$(awk -v y="$dy" -v h="$dh" 'BEGIN{printf "%d", y + h / 2}')"
    sleep 0.6
    shot 07-dock-hover
  fi
  # Click the clock item.
  read -r cx cy < <(sed -n 's/.* pill=\([0-9.]*\),\([0-9.]*\),\([0-9.]*\),\([0-9.]*\).*/\1 \2 \3 \4/p' "$OUT/state.txt" | head -1 | awk '{ printf "%.0f %.0f\n", $1 + $3 / 2, $2 + $4 / 2 }')
  click "$cx" "$cy" ; sleep 0.8
  shot 08-click-clock
  click 900 700 ; sleep 0.8
  shot 09-click-outside
  "$BIN" state | tee -a "$OUT/state.txt"
  mem_sample "$pid" end
  "$BIN" quit >/dev/null
  wait "$pid"; echo "shell exit $?"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rpt} CALICO_TEST_MODE=${CALICO_TEST_MODE:-3840x2160@60} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-2}
harness_base_init "$1" "$2" || exit 1
cat >>"$OUT/hyprland.lua" <<'EOF'
hl.config({ misc = { disable_watchdog_warning = true } })
for _, ns in ipairs({ "calico-bar", "calico-dock" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.12, no_anim = true })
end
for _, ns in ipairs({ "calico-popup", "calico-notifications", "calico-osd" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.3, no_anim = true })
end
EOF
harness_exec "${CALICO_TEST_TIMEOUT:-180}" proto_main 2>&1 | tee "$OUT/run.log"
