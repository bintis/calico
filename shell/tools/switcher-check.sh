#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Check of the Alt+Tab window switcher (src/surfaces/switcher.zig) in a
# private, headless Hyprland session (Calico/tools/harness.sh): three
# windows (one in special:minimized later). Flip 3D (default): order,
# steps, the motion (frames while opening, moving and closing; no frames
# when idle), commit, quick tap, the Hyprland ALT+Tab bindings with Alt
# held (needs "mods alt" of calico-test-input), wheel steps, click, Esc, the
# desktop card. Grid style: hover and click. Live
# thumbnails and screenshots.
# Usage: shell/tools/switcher-check.sh <calico-shell binary> <output directory>
# Results: <output>/results.txt, <output>/shots/*.png, <output>/state-*.txt
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

active() { "$HYPRCTL" -j activewindow | "$JQ" -r '.address'; }
sw_state() { "$BIN" switcher state; }
sw_field() { sw_state | head -1 | tr ' ' '\n' | sed -n "s/^$1=//p"; }
entry_addr() { sw_state | awk -v i="$1" '$1 == "entry" && $2 == i { for (k = 3; k <= NF; k++) if ($k ~ /^address=/) { sub("address=", "", $k); print $k } }'; }
mru() { "$HYPRCTL" -j clients | "$JQ" -r '[.[] | select(.mapped and ((.workspace.name | startswith("special") | not) or .workspace.name == "special:minimized"))] | sort_by(.focusHistoryID) | .[].address' | tr '\n' ' '; }
panel_geom() { printf '%.0f,%.0f %dx%d' "$ox" "$oy" "$sw" "$sh"; }
read_geom() {
  read -r ox oy < <(sw_state | head -1 | tr ' ' '\n' | sed -n 's/^origin=//p' | tr ',' ' ')
  read -r sw sh < <(sw_field surface | tr 'x' ' ')
}

switcher_main() {
  session_start || return 1
  local pid a b c want got i k cx cy
  spawn cosmic-term >"$OUT/app1.log" 2>&1
  sleep 2
  spawn cosmic-edit >"$OUT/app2.log" 2>&1
  sleep 2
  spawn cosmic-term >"$OUT/app3.log" 2>&1
  sleep 2.5
  spawn "$BIN" --trace "$OUT/trace.txt" --exit-after 600000 >"$OUT/shell.log" 2>&1
  pid=$!
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; cat "$OUT/shell.log"; return 1; }
  sleep 2
  "$HYPRCTL" -j clients >"$OUT/clients-start.json"
  echo "mru: $(mru)"

  # 1. Open (stay: no Alt held in the test) and the order.
  "$BIN" switcher next stay >/dev/null
  sleep 0.1
  shot 00-opening
  sleep 1.7
  sw_state | tee "$OUT/state-open.txt"
  want=$(mru)
  got=$(awk '$1 == "entry" && $3 == "kind=window" { sub("address=", "", $4); printf "%s ", $4 }' "$OUT/state-open.txt")
  check "order is most recently used first ($want)" test "$want" = "$got"
  check "opens with the second card selected" test "$(sw_field selected)" = 1
  check "desktop card is last" grep -q "^entry 3 kind=desktop" "$OUT/state-open.txt"
  check "thumbnails are ready" test "$(grep -c 'kind=window.*thumb=true' "$OUT/state-open.txt")" = 3
  check "flip 3D is the default style" test "$(sw_field style)" = flip
  shot 01-open
  # No frames while nothing moves.
  local f0 f1
  f0=$(grep -c '^frame' "$OUT/trace.txt")
  sleep 0.9
  f1=$(grep -c '^frame' "$OUT/trace.txt")
  echo "frames while idle (0.9 s, one thumbnail refresh): $((f1 - f0))"
  check "idle stack draws at most a few frames ($((f1 - f0)))" test $((f1 - f0)) -le 6

  # 2. Steps and wrap; a frame in the middle of the motion.
  "$BIN" switcher next >/dev/null; sleep 0.05
  check "the stack moves" test "$(sw_field moving)" = true
  shot 02-moving
  sleep 0.6
  check "next moves to card 2" test "$(sw_field selected)" = 2
  check "the motion ends" test "$(sw_field moving)" = false
  shot 03-next
  shot 03-next-edge "430,230 420x260"
  "$BIN" switcher next >/dev/null; "$BIN" switcher next >/dev/null; sleep 0.2
  check "next wraps to card 0" test "$(sw_field selected)" = 0
  "$BIN" switcher prev >/dev/null; sleep 0.2
  check "prev wraps to the last card" test "$(sw_field selected)" = 3
  "$BIN" switcher prev >/dev/null; "$BIN" switcher prev >/dev/null; sleep 0.6
  check "prev moves back to card 1" test "$(sw_field selected)" = 1

  # 3. Commit: Hyprland focuses the selected window.
  a=$(entry_addr 1)
  "$BIN" switcher commit >/dev/null; sleep 0.1
  check "commit starts the close motion" test "$(sw_field closing)" = true
  shot 04-closing
  sleep 0.7
  check "commit closes the switcher" test "$(sw_field open)" = false
  check "commit focuses card 1 ($a)" test "$(active)" = "$a"

  # 4. Quick tap: no modifier held when the surface gets the keyboard.
  b=$(mru | awk '{print $2}')
  "$BIN" switcher next >/dev/null; sleep 0.8
  check "quick tap switches at once" test "$(sw_field open)" = false
  check "quick tap focuses the previous window ($b)" test "$(active)" = "$b"

  # 5. Alt held, the Hyprland bindings (ALT+Tab -> switcher next): every
  # press is one step (the binding and the surface do not both step).
  input mods alt
  key Tab; sleep 0.7
  check "Alt+Tab opens and stays open while Alt is held" test "$(sw_field open)" = true
  key Tab; sleep 0.3; key Tab; sleep 0.6
  check "three Alt+Tab presses move three steps" test "$(sw_field selected)" = 3
  input mods alt+shift; key Tab; sleep 0.5; input mods alt; sleep 0.3
  check "Alt+Shift+Tab steps back once" test "$(sw_field selected)" = 2
  c=$(entry_addr 2)
  shot 05-alt-held
  input mods none; sleep 0.8
  check "Alt release closes" test "$(sw_field open)" = false
  check "Alt release focuses card 2 ($c)" test "$(active)" = "$c"

  # 6. Minimized window: it comes back to the active workspace.
  "$HYPRCTL" dispatch "hl.dsp.window.move({ workspace = \"special:minimized\", follow = false, window = \"address:$a\" })" >/dev/null
  sleep 0.8
  "$BIN" switcher next stay >/dev/null; sleep 1.5
  sw_state >"$OUT/state-minimized.txt"
  check "minimized window is listed" grep -q "address=$a workspace=special:minimized minimized=true" "$OUT/state-minimized.txt"
  shot 05-minimized
  i=$(awk -v a="address=$a" '$1 == "entry" && $4 == a { print $2 }' "$OUT/state-minimized.txt")
  k=1
  while [ "$k" -lt "${i:-0}" ]; do key Right; k=$((k + 1)); done
  sleep 0.3
  check "arrow keys select the minimized card $i" test "$(sw_field selected)" = "$i"
  key Return; sleep 0.8
  check "restored window is on workspace 1" test "$("$HYPRCTL" -j clients | "$JQ" -r --arg a "$a" '.[] | select(.address == $a) | .workspace.name')" = 1
  check "restored window is focused" test "$(active)" = "$a"

  # 7. Flip: wheel and a click on the card behind the front card.
  "$BIN" switcher next stay >/dev/null; sleep 1.2
  read -r cx cy < <(sw_state | awk '$1 == "entry" && $2 == 1 { for (k = 3; k <= NF; k++) if ($k ~ /^pick=/) { sub("pick=", "", $k); split($k, r, ","); print r[1], r[2] } }')
  [ "$cx" = -1 ] && { cx=900; cy=500; }
  move "$cx" "$cy"; sleep 0.2
  scroll "$cx" "$cy" 1; sleep 0.5
  check "one wheel step moves one card (to 2)" test "$(sw_field selected)" = 2
  scroll "$cx" "$cy" 1; sleep 0.5
  check "the next wheel step moves one more (to 3)" test "$(sw_field selected)" = 3
  scroll "$cx" "$cy" -2; sleep 0.6
  check "two wheel steps up move back to card 1" test "$(sw_field selected)" = 1
  want=$(entry_addr 2)
  read -r cx cy < <(sw_state | awk '$1 == "entry" && $2 == 2 { for (k = 3; k <= NF; k++) if ($k ~ /^pick=/) { sub("pick=", "", $k); split($k, r, ","); print r[1], r[2] } }')
  if [ "$cx" = -1 ]; then check "back card 2 has a visible point" false
  else click "$cx" "$cy"; sleep 1.2; fi
  check "click on a back card focuses it ($want)" test "$(active)" = "$want"
  move 20 600; sleep 0.2

  # 8. Grid style: hover and click on card 2.
  "$BIN" switcher next stay grid >/dev/null; sleep 1.2
  check "grid style on request" test "$(sw_field style)" = grid
  read_geom
  want=$(entry_addr 2)
  read -r cx cy < <(sw_state | awk -v ox="$ox" -v oy="$oy" '$1 == "entry" && $2 == 2 { for (k = 3; k <= NF; k++) if ($k ~ /^rect=/) { sub("rect=", "", $k); split($k, r, ","); printf "%d %d\n", ox + r[1] + r[3] / 2, oy + r[2] + r[4] / 2 } }')
  move "$((cx - 40))" "$cy"; sleep 0.2
  move "$cx" "$cy"; sleep 0.5
  check "hover selects card 2" test "$(sw_field selected)" = 2
  shot 06-grid-hover "$(panel_geom)"
  click "$cx" "$cy"; sleep 0.8
  check "click focuses card 2 ($want)" test "$(active)" = "$want"
  move 20 600; sleep 0.2

  # 9. Esc cancels.
  got=$(active)
  "$BIN" switcher next stay >/dev/null; sleep 0.8
  key Escape; sleep 0.5
  check "Esc closes" test "$(sw_field open)" = false
  check "Esc keeps the focus" test "$(active)" = "$got"

  # 10. Desktop card: the windows of the active workspace go to special:minimized.
  "$BIN" switcher prev stay >/dev/null; sleep 1.2
  check "prev opens with the desktop card" test "$(sw_field selected)" = 3
  shot 07-desktop
  "$BIN" switcher commit >/dev/null; sleep 1
  check "desktop card minimizes every window of workspace 1" test "$("$HYPRCTL" -j clients | "$JQ" '[.[] | select(.workspace.id == 1)] | length')" = 0
  shot 08-after-desktop
  "$BIN" switcher next stay >/dev/null; sleep 1.5
  sw_state >"$OUT/state-all-minimized.txt"
  shot 09-all-minimized
  "$BIN" switcher cancel >/dev/null
  "$BIN" switcher next stay grid >/dev/null; sleep 1.5
  read_geom
  shot 10-grid "$(panel_geom)"
  "$BIN" switcher cancel >/dev/null; sleep 0.4

  # 11. Cover Flow 3D preset (centered carousel + floor reflections).
  "$BIN" switcher next stay cover_flow >/dev/null; sleep 1.0
  check "cover_flow style on request" test "$(sw_field style)" = cover_flow
  sw_state >"$OUT/state-coverflow.txt"
  shot 11-coverflow
  "$BIN" switcher next >/dev/null; sleep 0.5
  "$BIN" switcher cancel >/dev/null; sleep 0.5

  # 12. Type-to-filter live search and Esc clears filter first.
  "$BIN" switcher next stay >/dev/null; sleep 0.8
  local all_n
  all_n=$(sw_field entries)
  "$BIN" switcher filter CosmicTerm >/dev/null; sleep 0.5
  check "filter narrows matches" test "$(sw_field matches)" -ge 1 -a "$(sw_field matches)" -lt "$all_n"
  shot 12-filter
  "$BIN" switcher filter nonexistent_xyz_999 >/dev/null; sleep 0.3
  check "empty filter match count is 0" test "$(sw_field matches)" -eq 0
  "$BIN" switcher commit >/dev/null; sleep 0.3
  check "commit refused when filter matches 0 windows" test "$(sw_field open)" = true
  key Escape; sleep 0.3
  check "first Esc clears filter instead of closing" test "$(sw_field open)" = true -a "$(sw_field matches)" -eq "$all_n"
  key Escape; sleep 0.5
  check "second Esc closes switcher" test "$(sw_field open)" = false

  # 13. Close selected window from switcher and reflow remaining cards.
  "$BIN" switcher next stay >/dev/null; sleep 0.8
  local before_w
  before_w=$(sw_field windows)
  "$BIN" switcher close-selected >/dev/null; sleep 0.9
  check "close-selected closes window and reflows" test "$(sw_field windows)" -eq $((before_w - 1))
  shot 13-after-close
  "$BIN" switcher cancel >/dev/null; sleep 0.6

  "$HYPRCTL" -j clients >"$OUT/clients-end.json"
  mem_sample "$pid" end
  "$BIN" report | tee "$OUT/report-end.txt"
  "$BIN" quit >/dev/null
  wait "$pid"; echo "shell exit $?"
  grep -c PASS "$OUT/results.txt" | sed 's/^/pass: /'
  grep FAIL "$OUT/results.txt" || echo "fail: 0"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rsw} CALICO_TEST_MODE=${CALICO_TEST_MODE:-3840x2160@60} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-2}
harness_base_init "$1" "$2" || exit 1
cat >>"$OUT/hyprland.lua" <<'EOF'
hl.config({ misc = { disable_watchdog_warning = true } })
for _, ns in ipairs({ "calico-bar", "calico-dock" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.12, no_anim = true })
end
for _, ns in ipairs({ "calico-popup", "calico-notifications", "calico-osd" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.3, no_anim = true })
end
hl.layer_rule({ name = "calico-switcher", match = { namespace = "^calico-switcher$" }, blur = true, ignore_alpha = 0.12, no_anim = true })
EOF
printf 'hl.bind("ALT + Tab", hl.dsp.exec_cmd("%s switcher next"))
hl.bind("ALT + SHIFT + Tab", hl.dsp.exec_cmd("%s switcher prev"))
' "$BIN" "$BIN" >>"$OUT/hyprland.lua"
harness_exec "${CALICO_TEST_TIMEOUT:-240}" switcher_main 2>&1 | tee "$OUT/run.log"
