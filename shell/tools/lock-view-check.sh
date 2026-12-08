#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# View check of the lock screen in a private,
# headless Hyprland session (tools/harness.sh). One run shows one
# combination of wallpaper, output size, language and wallpaper mode:
# idle stage, password stage, wrong password, wait time, Caps Lock, unlock.
# It checks the stage, the measured contrast and the memory limits.
# The password check uses the test-only variable CALICO_TEST_LOCK_PASSWORD
# (no PAM, no real password).
#
# Usage: shell/tools/lock-view-check.sh <calico-shell binary> <output directory>
# Settings (environment):
#   LOCK_WALL             wallpaper image file (default: no wallpaper)
#   LOCK_SHARP            1: lock.sharp_wallpaper = true (default 0: light blur)
#   LOCK_START_WAIT       seconds from the shell start to the lock (default 4)
#   CALICO_TEST_MODE      headless output mode (default 1920x1080@60)
#   CALICO_TEST_SCALE     output scale (default 1)
#   CALICO_TEST_LANG      locale (default zh_CN.UTF-8)
# Results: <output>/results.txt, <output>/shots/*.png, <output>/status.txt
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

status() { "$BIN" lock status; }
has() { status | grep -q -- "$1"; }
field_of() { status | tr ' ' '\n' | sed -n "s/^$1=//p"; }
at_least() { awk -v v="$(field_of "$1")" -v m="$2" 'BEGIN { exit !(v + 0 >= m) }'; }
mem_field() { tr ' ' '\n' <<<"$1" | sed -n "s/^$2=//p"; }
# mem_limit LABEL: PSS < 15625 KiB, RSS < 16384 KiB, VRAM < 256 MiB.
mem_limit() {
  local line
  line=$(mem_sample "$SHELL_PID" "$1")
  echo "$line"
  check "memory $1: PSS < 15625 KiB" test "$(mem_field "$line" pss_kib)" -lt 15625
  check "memory $1: RSS < 16384 KiB" test "$(mem_field "$line" rss_kib)" -lt 16384
  check "memory $1: VRAM < 256 MiB" test "$(mem_field "$line" vram_kib)" -lt 262144
}

view_main() {
  mkdir -p "$OUT/config/cosmic/com.system76.CosmicBackground/v1" "$OUT/config/calico-shell"
  if [ -n "${LOCK_WALL:-}" ]; then
    printf '(\n    output: "all",\n    source: Path("%s"),\n)\n' "$LOCK_WALL" \
      >"$OUT/config/cosmic/com.system76.CosmicBackground/v1/all"
  fi
  # The output directory can be used again: write the setting each time.
  local sharp=false
  [ "${LOCK_SHARP:-0}" = 1 ] && sharp=true
  printf '[lock]\nsharp_wallpaper = %s\n' "$sharp" >"$OUT/config/calico-shell/shell.toml"
  session_start || return 1
  CALICO_TEST_LOCK_PASSWORD=calico-test-pw spawn "$BIN" --exit-after 300000 --lock-after 0 \
    >"$OUT/shell.log" 2>&1
  SHELL_PID=$!
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; return 1; }
  sleep "$LOCK_START_WAIT"
  shot 01-desktop
  mem_limit before-lock
  "$BIN" idle state | tee -a "$OUT/status.txt"

  # Idle stage.
  check "lock --wait answers ok locked" sh -c '"$BIN" lock --wait | grep -q "ok locked"'
  sleep 2.0
  shot 02-idle
  status | tee -a "$OUT/status.txt"
  check "idle stage after lock" has "stage=idle"
  check "sharp mode as set" has "sharp=$([ "${LOCK_SHARP:-0}" = 1 ] && echo true || echo false)"
  check "idle: clock contrast >= 4.5" at_least contrast 4.5
  check "images are freed after the upload" has "images=false"
  mem_sample "$SHELL_PID" locked-idle-2s
  sleep 4
  mem_limit locked-idle

  # Password stage: the first key is the first character.
  typetext "wrong-pass"; sleep 0.9
  shot 03-password
  status | tee -a "$OUT/status.txt"
  check "password stage after a key" has "stage=auth"
  check "the first key is in the field" has "field=filled"
  check "password: text contrast >= 4.5" at_least contrast 4.5
  mem_limit locked-password

  # Wrong password.
  key Return; sleep 1.2
  shot 04-error
  check "message wrong" has "message=wrong"
  check "field empty after a wrong password" has "field=empty"

  # Wait time after 3 wrong passwords.
  typetext "x2"; key Return; sleep 0.9
  typetext "x3"; key Return; sleep 1.0
  shot 05-wait
  status | tee -a "$OUT/status.txt"
  check "3 wrong passwords: fails=3" has "fails=3"
  check "wait time is active" at_least wait_s 1
  typetext "calico-test-pw"; key Return; sleep 0.5
  check "no unlock during the wait time" has "state=locked"
  check "the field takes no text during the wait time" has "field=empty"
  sleep 5.2
  check "wait time ends" has "wait_s=0"

  # Caps Lock hint (the virtual keyboard may not set locked modifiers).
  key Caps_Lock; sleep 0.5
  shot 06-caps
  status | tee -a "$OUT/status.txt"
  key Caps_Lock; sleep 0.3

  # Esc with an empty field: back to the idle stage.
  key Escape; sleep 0.8
  check "Esc with an empty field goes to the idle stage" has "stage=idle"
  shot 07-idle-again

  # A pointer movement opens the password stage.
  move 300 300; sleep 0.2; move 420 380; sleep 0.9
  check "pointer movement opens the password stage" has "stage=auth"

  # Unlock.
  typetext "calico-test-pw"; sleep 0.2
  key Return; sleep 1.2
  check "unlocked with the right password" has "state=unlocked"
  check "no lock surfaces after unlock" has "screens=0"
  check "the password is not in the log" sh -c '! grep -q "calico-test-pw\|wrong-pass" "$OUT/shell.log"'
  sleep 4
  shot 08-unlocked
  mem_limit after-unlock
  check "no lock images after unlock" has "images=false"

  # The setting: control command, shell.toml, live state.
  local other=sharp
  [ "$LOCK_SHARP" = 1 ] && other=blur
  check "idle state shows the wallpaper mode" sh -c '"$BIN" idle state | grep -q "lock_wallpaper="'
  "$BIN" idle lock-wallpaper "$other" >/dev/null; sleep 0.8
  check "lock-wallpaper $other: live state" sh -c "\"\$BIN\" idle state | grep -q lock_wallpaper=$other"
  check "lock-wallpaper $other: shell.toml" grep -q '^sharp_wallpaper = ' "$OUT/config/calico-shell/shell.toml"
  check "lock-wallpaper rejects a wrong value" sh -c '"$BIN" idle lock-wallpaper x 2>&1 | grep -q "error"'
  cp "$OUT/config/calico-shell/shell.toml" "$OUT/shell-after.toml" 2>/dev/null

  "$BIN" quit >/dev/null 2>&1
  wait "$SHELL_PID" 2>/dev/null
  cat "$OUT/results.txt"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rlv}
export CALICO_TEST_MODE=${CALICO_TEST_MODE:-1920x1080@60} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-1}
export LOCK_WALL=${LOCK_WALL:-} LOCK_SHARP=${LOCK_SHARP:-0} LOCK_START_WAIT=${LOCK_START_WAIT:-4}
export HARNESS_VARS="LOCK_WALL LOCK_SHARP LOCK_START_WAIT"
harness_base_init "$1" "$2" || exit 1
harness_exec "${CALICO_TEST_TIMEOUT:-240}" view_main 2>&1 | tee "$OUT/run.log"
