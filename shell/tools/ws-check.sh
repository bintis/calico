#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
# Debug check: click workspace 2 on the bar; print the active workspace.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"
ws_main() {
  session_start || return 1
  spawn "$BIN" --trace "$OUT/trace.txt" --no-dock >"$OUT/shell.log" 2>&1
  wait_for 50 test -S "$RUN/calico-shell.sock" || return 1
  sleep 2
  echo "before: $("$HYPRCTL" -j activeworkspace | "$JQ" .id)"
  # Batch fixture: the shell reads its snapshot with this request on one
  # connection. The reply has 4 JSON values with "\n\n\n" between them.
  batch=$("$HYPRCTL" -j --batch "workspaces;clients;activewindow;monitors")
  rest=${batch//$'\n\n\n'/}
  check "batch reply has 3 delimiters" test $(( (${#batch} - ${#rest}) / 3 )) = 3
  check "batch reply has 4 JSON values" test \
    "$(printf '%s' "$batch" | "$JQ" -sc 'map(type)')" = '["array","array","object","array"]'
  move 84 16; sleep 0.3; click 84 16; sleep 0.8
  echo "after click: $("$HYPRCTL" -j activeworkspace | "$JQ" .id)"; shot ws-after-click "0,0 600x32"; "$BIN" state | grep monitor
  "$HYPRCTL" dispatch 'hl.dsp.focus({ workspace = 3 })'; sleep 0.5
  echo "after hyprctl: $("$HYPRCTL" -j activeworkspace | "$JQ" .id)"
  grep -v '^W ' "$OUT/shell.log" | head
}
[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=rws CALICO_TEST_MODE=3840x2160@60 CALICO_TEST_SCALE=2
harness_base_init "$1" "$2" || exit 1
harness_exec 60 ws_main 2>&1 | tee "$OUT/run.log"
