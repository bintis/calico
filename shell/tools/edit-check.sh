#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Check of the Desktop Studio (edit mode) of calico-shell in a private, headless
# Hyprland session (tools/harness.sh). The check drives the studio through the control
# socket ("calico-shell edit ...") and with the pointer. It takes a screenshot after
# each step.
# Usage: shell/tools/edit-check.sh <calico-shell binary> <output directory>
#   EDIT_CONFIG=<shell.toml>: use this configuration instead of the default one.
# Results: <output>/shots/*.png, <output>/state-*.txt, <output>/results.txt
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

edit() { "$BIN" edit "$@"; }
# step NAME: wait for the frame, then write the state and take a screenshot.
step() { sleep 0.7; edit state >"$OUT/state-$1.txt"; shot "$1"; }
# isl STATE INDEX KEY: one number of an "island" line of a state file.
isl() { sed -n "s/^island $2 .* $3=\\([-0-9]*\\).*/\\1/p" "$OUT/state-$1.txt"; }
# zone STATE INDEX: the zone of an island in a state file.
zone() { sed -n "s/^island $2 zone=\\([a-z]*\\).*/\\1/p" "$OUT/state-$1.txt"; }
# lay STATE: the kind of the bar layout in a state file (preset or user).
lay() { sed -n 's/.* layout=\([a-z]*\) .*/\1/p' "$OUT/state-$1.txt"; }
# layer_xy NAMESPACE: one "x,y" line for each layer surface of the namespace.
layer_xy() {
  "$HYPRCTL" -j layers | "$JQ" -r --arg ns "$1" \
    '.[].levels[][] | select(.namespace==$ns) | "\(.x),\(.y)"'
}
# drag X0 Y0 X1 Y1: press at the first point, move in steps to the second point.
# The button stays down: "input up" ends the drag.
drag() {
  local p
  move "$1" "$2"; sleep 0.2; input down; sleep 0.1
  for p in 1 2 3 4 5 6; do move $(($1 + ($3 - $1) * p / 6)) $(($2 + ($4 - $2) * p / 6)); sleep 0.05; done
}
same() { [ "$1" = "$2" ]; }
differ() { [ "$1" != "$2" ]; }

edit_main() {
  session_start || return 1
  spawn "$BIN" --exit-after 600000 >"$OUT/shell.log" 2>&1
  local pid=$! toml="$OUT/config/calico-shell/shell.toml" before a b x y w h p n row d e mode0
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; cat "$OUT/shell.log"; return 1; }
  sleep 2
  before=$(md5sum <"$toml")
  shot 00-desktop

  edit open >/dev/null; step 01-open
  check "the edit mode opens" grep -q "open=true" "$OUT/state-01-open.txt"
  for p in widgets appearance bar dock arrange all; do
    edit popover "$p" >/dev/null; step "02-page-$p"
    check "the page $p opens" grep -q "popover=$p" "$OUT/state-02-page-$p.txt"
  done
  edit popover none >/dev/null

  # Two floating islands. The reply of "island add" names the index.
  a=$(edit island add float 300 300 | sed -n 's/^island //p')
  b=$(edit island add float 900 420 | sed -n 's/^island //p')
  edit island slot "$a" media >/dev/null
  edit island slot "$b" volume >/dev/null
  edit select none >/dev/null; step 03-two-islands
  check "two floating islands are in the layout" same "$(grep -c 'zone=float' "$OUT/state-03-two-islands.txt")" 2
  # A floating island does not change the kind of the layout (a preset stays
  # a preset).
  mode0=$(lay 01-open)
  check "a floating island keeps the layout kind ($mode0)" same "$(lay 03-two-islands)" "${mode0:-none}"
  check "island $a is at 300,300" same "$(isl 03-two-islands "$a" x),$(isl 03-two-islands "$a" y)" "300,300"
  check "a floating island has a surface" test -n "$(layer_rect calico-island)"
  layer_rect calico-island >"$OUT/layer-island.txt"

  # Position and height from the control socket; the inspector shows them.
  edit island place "$a" 400 560 64 >/dev/null
  edit select island "$a" >/dev/null; step 04-inspect-island
  check "island $a moved to 400,560 with height 64" same \
    "$(isl 04-inspect-island "$a" x),$(isl 04-inspect-island "$a" y),$(isl 04-inspect-island "$a" h)" "400,560,64"
  check "the inspector is open" grep -q "popover=inspect" "$OUT/state-04-inspect-island.txt"

  # Drag island b with the pointer. The grid is on: the new place is on a 32 px step.
  edit grid 32 >/dev/null; edit grid on >/dev/null
  x=$(isl 04-inspect-island "$b" x); y=$(isl 04-inspect-island "$b" y)
  w=$(isl 04-inspect-island "$b" w); h=$(isl 04-inspect-island "$b" h)
  move $((x + w / 2)) $((y + h / 2)); sleep 0.2; input down; sleep 0.1
  for p in 1 2 3 4 5 6; do move $((x + w / 2 + p * 40)) $((y + h / 2 + p * 25)); sleep 0.05; done
  shot 05-drag-guides
  # The button is down. The surface is at the place of the frame.
  layer_xy calico-island >"$OUT/layer-drag.txt"; edit state >"$OUT/state-05-drag.txt"
  check "the surface of the island is at its frame during the drag" grep -qx \
    "$(isl 05-drag "$b" x),$(isl 05-drag "$b" y)" "$OUT/layer-drag.txt"
  input up; step 05-dragged
  check "the pointer drag moved island $b" differ \
    "$(isl 05-dragged "$b" x),$(isl 05-dragged "$b" y)" "$x,$y"
  check "the grid is on" grep -q "grid=on grid_step=32" "$OUT/state-05-dragged.txt"

  # Selection of two islands, alignment, undo and redo.
  edit select island "$a" "$b" >/dev/null; edit align top >/dev/null; step 06-align-top
  check "two islands are in the selection" grep -q "selected=2" "$OUT/state-06-align-top.txt"
  check "align top gives the islands one y" same "$(isl 06-align-top "$a" y)" "$(isl 06-align-top "$b" y)"
  edit undo >/dev/null; step 07-undo
  check "undo restores the y of island $a" same "$(isl 07-undo "$a" y)" 560
  edit redo >/dev/null; step 08-redo
  check "redo aligns again" same "$(isl 08-redo "$a" y)" "$(isl 08-redo "$b" y)"

  # A drag on the empty desktop selects the items in its band.
  edit select none >/dev/null; edit grid off >/dev/null
  drag 250 480 1400 690; shot 08-band; input up; step 08-band-selected
  check "the band selects the two floating islands" grep -q \
    "selected=2 .*islands_mask=$(((1 << a) | (1 << b)))\$" "$OUT/state-08-band-selected.txt"

  # Ctrl+A selects all widgets and floating islands. Delete removes them.
  input mods ctrl; key a; input mods none; step 08-select-all
  check "Ctrl+A selects 2 widgets and 2 islands" grep -q "selected=4 " "$OUT/state-08-select-all.txt"
  key Delete; step 08-delete
  check "Delete removes the selected islands" same "$(grep -c 'zone=float' "$OUT/state-08-delete.txt")" 0
  check "Delete removes the selected widgets" grep -q "widgets=0 " "$OUT/state-08-delete.txt"
  edit undo >/dev/null; step 08-delete-undo
  check "undo restores the removed items" same "$(grep -c 'zone=float' "$OUT/state-08-delete-undo.txt")" 2

  # An island in the bar is an object. A press selects it. A drag out of the bar
  # makes it a floating island. A drop on the bar puts it back.
  # An island in the bar starts a layout of the user. The floating islands
  # keep their index.
  edit select none >/dev/null
  d=$(edit island add left | sed -n 's/^island //p'); edit island slot "$d" clock >/dev/null
  step 09-docked
  check "an island in the bar starts a layout of the user" same "$(lay 09-docked)" user
  check "the floating islands keep their index" same \
    "$(zone 09-docked "$a"),$(zone 09-docked "$b")" "float,float"
  l0=$(grep -c 'zone=left' "$OUT/state-09-docked.txt")
  x=$(isl 09-docked "$d" x); y=$(isl 09-docked "$d" y); w=$(isl 09-docked "$d" w); h=$(isl 09-docked "$d" h)
  check "an island in the bar has a rectangle" test "${w:-0}" -gt 0
  click $((x + w / 2)) $((y + h / 2)); step 09-docked-pick
  check "a press selects the island in the bar" grep -q "selected=1 main=island .*islands_mask=$((1 << d))\$" \
    "$OUT/state-09-docked-pick.txt"
  drag $((x + w / 2)) $((y + h / 2)) $((x + w / 2 + 360)) $((y - 760)); input up; step 09-undocked
  check "a drag out of the bar makes the island float" same "$(zone 09-undocked "$d")" float
  x=$(isl 09-undocked "$d" x); y=$(isl 09-undocked "$d" y); w=$(isl 09-undocked "$d" w); h=$(isl 09-undocked "$d" h)
  drag $((x + w / 2)) $((y + h / 2)) 220 $((LAYOUT_H - 30)); shot 09-drop-indicator; input up; step 09-docked-again
  check "a drop on the bar puts the island into the left zone" same \
    "$(grep -c 'zone=left' "$OUT/state-09-docked-again.txt"),$(grep -c 'zone=float' "$OUT/state-09-docked-again.txt")" "$l0,2"
  # The island is now the last island of the layout. Undo gives the first order again.
  edit undo >/dev/null; edit undo >/dev/null; step 09-order-restored
  check "undo restores the order of the islands" same "$(zone 09-order-restored "$d")" left

  # A text field of the page "All": a click starts the edit, Enter applies the text.
  edit section profile >/dev/null; step 10-section-profile
  click 1000 256; sleep 0.3; typetext calico; sleep 0.3; shot 10-field-typing; key Return; sleep 0.5
  "$BIN" config get profile.display_name >"$OUT/field.txt"
  check "a text field changes a text key" grep -q calico "$OUT/field.txt"
  edit set dock.pins '["mpv.desktop"]' >/dev/null; sleep 0.5; "$BIN" config get dock.pins >"$OUT/pins.txt"
  check "edit set changes a list key" grep -q '^\["mpv.desktop"\]' "$OUT/pins.txt"
  edit undo >/dev/null

  # The cursor of the text field: Home puts it at the start, Left moves it by a character.
  click 1000 256; sleep 0.3; key End; key Left; key Left; typetext X; key Home; typetext Z; sleep 0.2
  shot 10-field-cursor; key Return; sleep 0.5
  "$BIN" config get profile.display_name >"$OUT/field-cursor.txt"
  check "the cursor of the text field moves" grep -q ZcaliXco "$OUT/field-cursor.txt"

  # The hex field of a color with the pointer. The row is that of the key in the section.
  edit section appearance >/dev/null; sleep 0.6
  row=$("$BIN" config list appearance | grep -n '^appearance.custom_bg=' | cut -d: -f1)
  click 1124 $((256 + (row - 1) * 34)); sleep 0.3
  input mods ctrl; key u; input mods none; typetext 3366CC; sleep 0.2; shot 10-hex-field; key Return; sleep 0.5
  "$BIN" config get appearance.custom_bg >"$OUT/hex.txt"
  check "the hex field changes a color" grep -qi 3366cc "$OUT/hex.txt"
  edit undo >/dev/null; edit popover none >/dev/null

  # Islands in the bar are part of a multiple selection.
  e=$(sed -n 's/^island \([0-9]*\) zone=[lcr].*/\1/p' "$OUT/state-09-order-restored.txt" | head -1)
  edit select island "$d" "$e" >/dev/null; step 10-docked-multi
  check "two islands in the bar are in the selection" grep -q "selected=2 .*islands_mask=$(((1 << d) | (1 << e)))\$" \
    "$OUT/state-10-docked-multi.txt"
  edit select none >/dev/null

  # An island in the bar with no applet has a placeholder. A press selects it.
  n=$(edit island add left | sed -n 's/^island //p'); step 10-empty-island
  x=$(isl 10-empty-island "$n" x); y=$(isl 10-empty-island "$n" y)
  w=$(isl 10-empty-island "$n" w); h=$(isl 10-empty-island "$n" h)
  check "an island with no applet has a rectangle" test "${w:-0}" -gt 0
  edit select none >/dev/null; sleep 0.3
  click $((x + w / 2)) $((y + h / 2)); step 10-empty-pick
  check "a press selects the island with no applet" grep -q \
    "selected=1 main=island .*islands_mask=$((1 << n))\$" "$OUT/state-10-empty-pick.txt"
  edit undo >/dev/null; edit select none >/dev/null; edit popover none >/dev/null

  # Keys: an arrow key moves the selection, G sets the grid.
  edit grid off >/dev/null; edit select island "$a" >/dev/null
  x=$(isl 08-redo "$a" x); key Right; key Right; step 08-keys
  check "the arrow key moves the selected island" same "$(isl 08-keys "$a" x)" "$((x + 2))"
  key g; sleep 0.3; edit state >"$OUT/state-08-key-g.txt"
  check "the key G sets the grid on" grep -q "grid=on" "$OUT/state-08-key-g.txt"

  # Drag the Dock to the left edge of the screen. Undo puts it back.
  move $((LAYOUT_W / 2)) $((LAYOUT_H - 36)); sleep 0.2; input down; sleep 0.1
  for p in 1 2 3 4 5; do
    move $((LAYOUT_W / 2 - p * LAYOUT_W / 11)) $((LAYOUT_H - 36 - p * LAYOUT_H / 12)); sleep 0.05
  done
  input up; sleep 1; "$BIN" config get dock.position >"$OUT/dock-pos.txt"; shot 08-dock-left
  check "a drag moves the Dock to the left edge" grep -q left "$OUT/dock-pos.txt"
  edit undo >/dev/null; sleep 0.8

  # Keys of shell.toml through the studio: theme, bar look, Dock.
  edit select none >/dev/null; edit grid off >/dev/null
  edit set appearance.theme light >/dev/null; step 09-theme-light
  check "the theme is light" grep -q "theme=light" "$OUT/state-09-theme-light.txt"
  edit set appearance.theme dark >/dev/null
  edit set bar.beside_dock false >/dev/null; edit set bar.height 40 >/dev/null; step 10-bar-own-strip

  # The grip of the selected bar changes its height.
  edit select bar >/dev/null; sleep 0.8
  read -r x y w h <<<"$(layer_rect calico-bar)"
  drag $((x + 160)) $((y + h + 2)) $((x + 160)) $((y + h + 2 + 6)); input up; sleep 1
  "$BIN" config get bar.height >"$OUT/bar-height.txt"; shot 10-bar-grip
  check "the grip of the bar changes its height" grep -q 46 "$OUT/bar-height.txt"
  # A drag of the bar moves it to the bottom edge. Undo puts it back.
  edit popover none >/dev/null; sleep 0.5
  read -r x y w h <<<"$(layer_rect calico-bar)"
  drag $((LAYOUT_W * 3 / 10)) $((y + h / 2)) $((LAYOUT_W * 3 / 10)) $((LAYOUT_H - 80)); input up; sleep 1
  "$BIN" config get bar.position >"$OUT/bar-pos.txt"; shot 10-bar-bottom
  check "a drag moves the bar to the bottom edge" grep -q bottom "$OUT/bar-pos.txt"
  edit undo >/dev/null; sleep 0.8
  edit set bar.islands false >/dev/null; step 11-bar-plain
  edit set dock.style full >/dev/null; edit set dock.icon_size 40 >/dev/null; step 12-dock-full
  edit set bogus.key 1 >"$OUT/set-bad.txt" 2>&1
  check "a wrong key gives an error" grep -q "error" "$OUT/set-bad.txt"
  edit reset >/dev/null; step 12-reset
  check "reset discards the islands of the session" same "$(grep -c 'zone=float' "$OUT/state-12-reset.txt")" 0
  edit undo >/dev/null; step 12-reset-undo
  check "undo restores the session after a reset" same "$(grep -c 'zone=float' "$OUT/state-12-reset-undo.txt")" 2

  # Cancel discards all changes: no file write, no island.
  edit cancel >/dev/null; sleep 1; edit state >"$OUT/state-13-cancel.txt"; shot 13-cancel
  check "cancel leaves the edit mode" grep -q "open=false" "$OUT/state-13-cancel.txt"
  check "cancel does not change shell.toml" same "$(md5sum <"$toml")" "$before"

  # Done writes the layout with the floating island.
  edit open >/dev/null; sleep 0.5
  a=$(edit island add float 520 300 | sed -n 's/^island //p')
  edit island slot "$a" weather >/dev/null
  edit island slot "$a" workspaces >/dev/null
  edit set notifications.timeout_ms 4000 >/dev/null
  edit set appearance.custom_bg '#202030' >/dev/null
  edit close >/dev/null; sleep 1.2; shot 14-done
  grep -n "layout" "$toml" >"$OUT/layout-after.txt"
  check "done writes the floating island to shell.toml" grep -q 'F@520,300' "$toml"
  if [ "$mode0" = preset ]; then
    check "done keeps the preset layout" grep -q 'layout = "\* | F@520,300' "$toml"
  fi
  check "done writes a key of another section" grep -q 'timeout_ms = 4000' "$toml"
  check "done writes a color" grep -qi 'custom_bg = "#202030"' "$toml"
  check "done writes no field of the layout as a key" same "$(grep -cE '^(custom_layout|island_count|slot_count)' "$toml")" 0
  "$BIN" config reload >/dev/null; sleep 1; shot 15-reload
  check "the island has a surface after a reload" test -n "$(layer_rect calico-island)"
  # A scroll on the workspaces of the floating island goes to the next workspace.
  read -r x y w h <<<"$(layer_rect calico-island)"
  before=$("$HYPRCTL" activeworkspace -j | "$JQ" .id)
  scroll $((x + w - 30)) $((y + h / 2)) 1; sleep 0.8
  check "a scroll on a floating island changes the workspace" differ \
    "$("$HYPRCTL" activeworkspace -j | "$JQ" .id)" "$before"
  # A click on the clock of the floating island opens the popup of the bar.
  click $((x + 30)) $((y + h / 2)); sleep 1; shot 16-island-click

  "$BIN" quit >/dev/null
  wait "$pid"; echo "shell exit $?"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-redt} CALICO_TEST_MODE=${CALICO_TEST_MODE:-3840x2160@60} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-2}
harness_base_init "$1" "$2" || exit 1
mkdir -p "$OUT/config/calico-shell"
if [ -n "${EDIT_CONFIG:-}" ]; then
  cp "$EDIT_CONFIG" "$OUT/config/calico-shell/shell.toml"
else
  cat >"$OUT/config/calico-shell/shell.toml" <<EOF
version = 1
[appearance]
theme = "dark"
shape = "pill"
[dock]
style = "glass"
autohide = "never"
pins = ["com.mitchellh.ghostty.desktop", "com.google.Chrome.desktop", "mpv.desktop"]
[bar]
islands = true
[widgets]
enabled = true
[advanced]
guide_on_start = false
EOF
fi
harness_exec "${CALICO_TEST_TIMEOUT:-180}" edit_main 2>&1 | tee "$OUT/run.log"
