#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Check of the launcher (src/surfaces/launcher.zig) in a private, headless
# Hyprland session (Calico/tools/harness.sh): grid without a query (the
# frequent row from a seeded launcher.tsv), search, keyboard moves, Tab to
# the list view (written to shell.toml), wheel scroll, the calculator
# (Enter copies the result with wl-copy), Esc, toggle, a click outside,
# launching (the count grows), the bar launcher button and "popup
# launcher". Screenshots of the panel.
# Usage: shell/tools/launcher-check.sh <calico-shell binary> <output directory>
# Results: <output>/results.txt, <output>/shots/*.png, <output>/state-*.txt
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

ls_state() { "$BIN" launcher state; }
ls_field() { ls_state | head -1 | tr ' ' '\n' | sed -n "s/^$1=//p"; }
# Screen point of the center of an item (surface rect + origin).
item_point() {
  ls_state | awk -v i="$1" '
    $1 == "launcher" { for (k = 2; k <= NF; k++) if ($k ~ /^origin=/) { sub("origin=", "", $k); split($k, o, ",") } }
    $1 == "item" && $2 == i { for (k = 3; k <= NF; k++) if ($k ~ /^rect=/) { sub("rect=", "", $k); split($k, r, ","); printf "%d %d\n", o[1] + r[1] + r[3] / 2, o[2] + r[2] + r[4] / 2 } }'
}
panel_geom() {
  ls_state | head -1 | awk '{ for (k = 2; k <= NF; k++) { if ($k ~ /^origin=/) { sub("origin=", "", $k); split($k, o, ",") } if ($k ~ /^panel=/) { sub("panel=", "", $k); split($k, p, ",") } } printf "%d,%d %dx%d\n", o[1] + p[1] - 24, o[2] + p[2] - 24, p[3] + 48, p[4] + 48 }'
}
pshot() { shot "$1" "$(panel_geom)"; }
clients() { "$HYPRCTL" -j clients | "$JQ" 'length'; }
more_clients() { [ "$(clients)" -gt "$1" ]; }

launcher_main() {
  session_start || return 1
  local pid x y before k
  mkdir -p "$XDG_STATE_HOME/calico-shell"
  printf 'com.system76.CosmicTerm.desktop\t9\ncom.system76.CosmicEdit.desktop\t6\nmpv.desktop\t4\nmd.obsidian.Obsidian.desktop\t3\n' >"$XDG_STATE_HOME/calico-shell/launcher.tsv"
  spawn "$BIN" --trace "$OUT/trace.txt" --exit-after 600000 >"$OUT/shell.log" 2>&1
  pid=$!
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; cat "$OUT/shell.log"; return 1; }
  sleep 2
  mem_sample "$pid" start

  # 1. Grid without a query: the frequent row and every application.
  "$BIN" launcher open >/dev/null; sleep 1.5
  ls_state >"$OUT/state-grid.txt"
  check "opens" test "$(ls_field open)" = true
  check "keyboard focus" test "$(ls_field focused)" = true
  check "grid is the default view" test "$(ls_field view)" = grid
  check "frequent row from launcher.tsv" test "$(ls_field frequent)" = 4
  check "first frequent is the most launched" grep -q "^item 0 kind=app section=frequent selected=true .*id=com.system76.CosmicTerm.desktop" "$OUT/state-grid.txt"
  pshot 01-grid
  "$HYPRCTL" -j layers >"$OUT/layers.json"
  check "overlay layer calico-launcher" "$JQ" -e '[.[].levels["3"][]? | select(.namespace == "calico-launcher")] | length == 1' "$OUT/layers.json"

  # 2. Keyboard moves in the grid.
  key Right; key Down; sleep 0.5
  ls_state >"$OUT/state-grid-keys.txt"
  check "Right then Down selects the second column of the next row" grep -q "^item 5 kind=app section=all selected=true" "$OUT/state-grid-keys.txt"
  pshot 02-grid-keys
  for k in 1 2 3 4 5; do key Down; done; sleep 0.8
  check "Down scrolls to the selection" test "$(ls_field target | cut -d. -f1)" -gt 0
  pshot 03-grid-scrolled

  # 3. Search.
  typetext term; sleep 0.6
  ls_state >"$OUT/state-search.txt"
  check "query is typed" test "$(ls_field query)" = '"term"'
  check "search selects the first result" grep -q "^item 0 kind=app section=all selected=true .*CosmicTerm" "$OUT/state-search.txt"
  pshot 04-grid-search
  input mods ctrl; key u; input mods none; sleep 0.3
  check "Ctrl+U clears the query" test "$(ls_field query)" = '""'
  typetext zd; sleep 0.5
  check "pinyin initials: zd finds COSMIC 终端" grep -q "^item 0 .*name=COSMIC 终端" <(ls_state)
  pshot 05-grid-pinyin
  input mods ctrl; key u; input mods none

  # 4. Tab: list view, written to shell.toml.
  key Tab; sleep 0.8
  ls_state >"$OUT/state-list.txt"
  check "Tab switches to the list" test "$(ls_field view)" = list
  check "shell.toml has view = list" grep -q '^view = "list"' "$OUT/config/calico-shell/shell.toml"
  sleep 0.5
  check "the shell reads the file back" grep -q "launcher.view=list" <("$BIN" config)
  pshot 06-list
  read -r x y < <(item_point 3)
  scroll "$x" "$y" 4; sleep 0.8
  check "wheel scrolls the list" test "$(ls_field scroll | cut -d. -f1)" -gt 100
  pshot 07-list-scrolled
  move 5 900; sleep 0.2
  key Down; key Down; sleep 0.5
  pshot 08-list-keys

  # 5. Calculator.
  typetext '2+3*4^2'; sleep 0.6
  ls_state >"$OUT/state-calc.txt"
  check "calculator: 2+3*4^2 = 50" test "$(ls_field calc)" = 50
  check "calculator line is selected" grep -q "^item 0 kind=calc selected=true" "$OUT/state-calc.txt"
  pshot 09-calc-list
  key Tab; sleep 0.8
  pshot 10-calc-grid
  key Return; sleep 0.8
  check "Enter closes after the copy" test "$(ls_field open)" = false
  check "clipboard has 50" test "$(timeout 3 wl-paste -n 2>/dev/null)" = 50
  "$BIN" launcher open >/dev/null; sleep 0.8
  typetext 'sqrt(2)*10'; sleep 0.5
  check "calculator: sqrt(2)*10" test "$(ls_field calc)" = 14.1421356237
  pshot 11-calc-sqrt
  input mods ctrl; key BackSpace; input mods none
  typetext '1/0'; sleep 0.4
  check "division by zero" test "$(ls_field calc)" = division-by-zero
  pshot 12-calc-zero
  input mods ctrl; key BackSpace; input mods none
  typetext '2*('; sleep 0.4
  check "incomplete expression: no result" test "$(ls_field calc)" = -

  # 6. Esc, toggle, click outside.
  key Escape; sleep 0.5
  check "Esc closes" test "$(ls_field open)" = false
  "$BIN" launcher >/dev/null; sleep 0.6
  check "launcher toggles open" test "$(ls_field open)" = true
  check "the query is empty again" test "$(ls_field query)" = '""'
  "$BIN" launcher >/dev/null; sleep 0.6
  check "launcher toggles closed" test "$(ls_field open)" = false
  "$BIN" launcher open >/dev/null; sleep 0.8
  click 60 "$((LAYOUT_H - 60))"; sleep 0.6
  check "a click outside closes" test "$(ls_field open)" = false

  # 7. Launch from the list: the window appears, the count grows.
  before=$(clients)
  "$BIN" launcher open >/dev/null; sleep 0.8
  typetext cosmic-term; sleep 0.4
  key Return
  wait_for 40 more_clients "$before"
  check "Enter launches the application" more_clients "$before"
  check "launch count is saved" grep -q "^com.system76.CosmicTerm.desktop	10$" "$XDG_STATE_HOME/calico-shell/launcher.tsv"
  check "launch closes the launcher" test "$(ls_field open)" = false
  sleep 1

  # 8. Click on a grid cell; the bar button; popup launcher.
  "$BIN" launcher view grid >/dev/null
  "$BIN" launcher open >/dev/null; sleep 0.8
  typetext edit; sleep 0.4
  read -r x y < <(item_point 0)
  before=$(clients)
  click "$x" "$y"
  wait_for 40 more_clients "$before"
  check "a click launches the cell" more_clients "$before"
  sleep 1
  read -r x y < <("$BIN" state | awk '$1 == "item" && $2 == 1 { split($3, r, ","); printf "%d %d\n", r[1] + r[3] / 2, r[2] + r[4] / 2 }')
  click "$x" "$y"; sleep 0.8
  check "bar launcher button opens" test "$(ls_field open)" = true
  click "$x" "$y"; sleep 0.8
  check "bar launcher button closes" test "$(ls_field open)" = false
  "$BIN" popup launcher >/dev/null; sleep 0.8
  check "popup launcher opens the launcher" test "$(ls_field open)" = true
  shot 13-desktop-grid
  ls_state >"$OUT/state-end.txt"
  "$BIN" launcher close >/dev/null; sleep 0.4
  mem_sample "$pid" end
  "$BIN" quit >/dev/null
  wait "$pid"; echo "shell exit $?"
  grep -c PASS "$OUT/results.txt" | sed 's/^/pass: /'
  grep FAIL "$OUT/results.txt" || echo "fail: 0"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rla} CALICO_TEST_MODE=${CALICO_TEST_MODE:-3840x2160@60} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-2}
harness_base_init "$1" "$2" || exit 1
# A private state directory (launch counts) and Chinese application names.
export XDG_STATE_HOME=$OUT/state LC_MESSAGES=zh_CN.UTF-8
HARNESS_VARS="XDG_STATE_HOME LC_MESSAGES"
cat >>"$OUT/hyprland.lua" <<'EOF'
hl.config({ misc = { disable_watchdog_warning = true } })
for _, ns in ipairs({ "calico-bar", "calico-dock" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.12, no_anim = true })
end
for _, ns in ipairs({ "calico-popup", "calico-notifications", "calico-osd", "calico-launcher" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.3, no_anim = true })
end
EOF
harness_exec "${CALICO_TEST_TIMEOUT:-240}" launcher_main 2>&1 | tee "$OUT/run.log"
