#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Measure the calico-shell skeleton in a private, headless Hyprland session
# (Calico/tools/harness.sh): memory (RSS, PSS, VRAM) at start, idle and
# after the idle trim; wakeups; frame times for the cases start, tick
# (clock update), hover (pointer on the clock) and anim (test animation);
# screenshots of the bar.
# Usage: shell/tools/measure.sh <calico-shell binary> <output directory>
# Defaults: output 3840x2160@240, scale 2 (design 4.9), runtime dir "rsh".
# Results: <output>/report.txt, <output>/trace.txt, <output>/shots/*.png.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

measure_main() {
  session_start || return 1
  local pid i x y
  spawn "$BIN" --trace "$OUT/trace.txt" --exit-after 600000
  pid=$!
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; return 1; }
  sleep 2
  "$BIN" state | tee "$OUT/state.txt"
  for i in /proc/"$pid"/task/*; do echo "thread $(basename "$i") $(cat "$i/comm")"; done
  "$HYPRCTL" -j layers >"$OUT/layers.json"
  mem_sample "$pid" start-2s
  shot bar-start "0,0 ${LAYOUT_W}x40"
  sleep 8
  mem_sample "$pid" idle-10s
  # The clock rectangle (logical) from "state": pill=x,y,w,h
  read -r x y < <(sed -n 's/.* pill=\([0-9.]*\),\([0-9.]*\),\([0-9.]*\),\([0-9.]*\).*/\1 \2 \3 \4/p' "$OUT/state.txt" | head -1 | awk '{ printf "%.0f %.0f\n", $1 + $3 / 2, $2 + $4 / 2 }')
  echo "clock center: $x $y"
  echo "== hover x10"
  move 200 600
  for i in $(seq 10); do move "$x" "$y"; sleep 0.4; [ "$i" = 1 ] && shot bar-hover "0,0 ${LAYOUT_W}x40"; move 200 600; sleep 0.4; done
  echo "== tick x10"
  for i in $(seq 10); do "$BIN" tick >/dev/null; sleep 0.3; done
  shot bar-tick "0,0 ${LAYOUT_W}x40"
  echo "== anim x3"
  for i in $(seq 3); do "$BIN" anim >/dev/null; sleep 1; [ "$i" = 1 ] && shot bar-anim "0,0 ${LAYOUT_W}x40"; sleep 3.5; done
  mem_sample "$pid" after-anim
  echo "== idle 70 s (trim after 30 s without frames)"
  local sw0 sw1
  sleep 35
  mem_sample "$pid" idle-35s-trimmed
  mem_top "$pid" 20 >"$OUT/pss-top.txt"
  sw0=$(cat /proc/"$pid"/task/*/status | awk '/ctxt_switches/ {s += $2} END {print s + 0}')
  for i in /proc/"$pid"/task/*; do awk -v t="$(cat "$i/comm")" '/ctxt_switches/ {s += $2} END {print t, s}' "$i/status"; done >"$OUT/ctx0.txt"
  sleep 60
  sw1=$(cat /proc/"$pid"/task/*/status | awk '/ctxt_switches/ {s += $2} END {print s + 0}')
  for i in /proc/"$pid"/task/*; do awk -v t="$(cat "$i/comm")" '/ctxt_switches/ {s += $2} END {print t, s}' "$i/status"; done >"$OUT/ctx1.txt"
  echo "wakeups: $((sw1 - sw0)) context switches in 60 s idle; per thread: $(paste "$OUT/ctx0.txt" "$OUT/ctx1.txt" | awk '{printf "%s:%d ", $1, $4 - $2}')"
  mem_sample "$pid" idle-95s
  echo "== first input after the trim"
  move "$x" "$y"; sleep 0.5; move 200 600; sleep 0.5
  mem_sample "$pid" after-input
  "$BIN" quit >/dev/null
  wait "$pid"; echo "shell exit $?"
  grep '^event' "$OUT/trace.txt"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rsh} CALICO_TEST_MODE=${CALICO_TEST_MODE:-3840x2160@240} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-2}
harness_base_init "$1" "$2" || exit 1
cat >>"$OUT/hyprland.lua" <<'EOF'
hl.layer_rule({ name = "calico-bar", match = { namespace = "^calico-bar$" }, blur = true, ignore_alpha = 0.12, no_anim = true })
EOF
harness_exec "${CALICO_TEST_TIMEOUT:-300}" measure_main 2>&1 | tee "$OUT/run.log"
{
  grep -E '^(mem|wakeups|clock center|shell exit|thread|event)' "$OUT/run.log"
  # The nested headless output reports refresh 0: use the mode's refresh.
  "$HARNESS_SHARED_DIR/frames.sh" "$OUT/trace.txt" 4.12 "$(awk -v m="$MODE" 'BEGIN { split(m, a, "@"); printf "%.4f", 1000 / a[2] }')"
} | tee "$OUT/report.txt"
