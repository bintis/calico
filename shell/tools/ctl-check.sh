#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Check of the control CLI (src/calicoctl.zig, src/ctl/*) in a private,
# headless Hyprland session (Calico/tools/harness.sh): help, usage errors,
# exit codes, JSON replies, generic config get/set/unset/list with live apply,
# the new namespaces and the "calico-shell COMMAND" alias. Screenshots of the bar.
#
# Usage: shell/tools/ctl-check.sh <calico-shell binary> <output directory>
# The calicoctl binary must be next to the calico-shell binary.
# Results: <output>/results.txt, <output>/shots/*.png, <output>/*.json.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

# Runs calicoctl, keeps stdout+stderr in $OUT/last.txt and returns its exit code.
ctl() { "$CTL" "$@" >"$OUT/last.txt" 2>&1; }
# check_code DESCRIPTION CODE COMMAND...: the command exits with CODE.
check_code() {
  local what=$1 want=$2 got
  shift 2
  ctl "$@"; got=$?
  check "$what (exit $got)" test "$got" = "$want"
}
has() { grep -q -- "$1" "$OUT/last.txt"; }

ctl_main() {
  session_start || return 1
  "$BIN" --exit-after 600000 >"$OUT/shell.log" 2>&1 &
  local pid=$!
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; cat "$OUT/shell.log"; return 1; }
  sleep 2

  # 1. Client-only paths (no shell needed): help, completions, usage errors.
  check_code "help" 0 help
  check "help lists brightness" has "brightness"
  check_code "help bar" 0 help bar
  check "help bar lists position" has "position POSITION"
  check_code "completions bash" 0 completions bash
  check "bash completion is valid" bash -n "$OUT/last.txt"
  check_code "unknown namespace" 2 brightnes up
  check "did you mean brightness" has 'Did you mean "brightness"?'
  check_code "unknown command" 2 net wfi
  check "valid words listed" has "Valid: state, wifi, rescan, disconnect."
  check_code "unknown option" 2 --bogus state
  check_code "bad socket" 1 --socket "$OUT/none.sock" state

  # 2. Existing verbs keep their replies.
  check_code "state" 0 state
  check "state has bar 0" has "bar 0"
  check_code "status alias" 0 status
  check_code "list" 0 list
  check "list has calendar" has "calendar"
  check_code "bar state" 0 bar state
  check "bar state text" has "bar enabled=true"
  check_code "lock status" 0 lock status
  check_code "notify send" 0 notify "Hello|Body|ctl-check"
  check_code "notifications dnd on" 0 notifications dnd on
  ctl notifications state
  check "dnd is on" has "dnd=true"
  "$CTL" notifications dnd off >/dev/null

  # 3. JSON mode.
  "$CTL" -j bar state >"$OUT/bar.json"; check "bar state JSON" "$JQ" -e '.enabled == true' "$OUT/bar.json"
  "$CTL" --json state >"$OUT/state.json"; check "state JSON is valid" "$JQ" -e . "$OUT/state.json"
  "$CTL" -j notifications list >"$OUT/notes.json"; check "notifications list JSON" "$JQ" -e . "$OUT/notes.json"
  "$CTL" -j config list bar >"$OUT/config-bar.json"; check "config list JSON" "$JQ" -e . "$OUT/config-bar.json"
  ctl -j bar foo; check "JSON errors stay plain" has '^error: unknown bar command'

  # 4. Generic config get/set/unset/list with validation and live apply.
  check_code "config get bar.height" 0 config get bar.height
  check_code "config set bar.height 40" 0 config set bar.height 40
  check "shell.toml has height = 40" grep -q '^height = 40' "$OUT/config/calico-shell/shell.toml"
  sleep 0.5
  ctl config get bar.height; check "live value 40" has '^40$'
  ctl bar state; check "bar state height=40" has "height=40"
  shot 01-bar-height-40
  check_code "config set out of range" 2 config set bar.height 999
  check "range error" has "invalid value"
  check_code "config set bad enum" 2 config set bar.position middle
  check "enum error names valid words" has "Valid: top, bottom, left, right"
  check_code "config unknown key" 2 config get bar.heigth
  check "key suggestion" has 'Did you mean "bar.height"?'
  check_code "config set bool" 0 config set dock.enabled false
  sleep 0.5
  ctl dock state; check "dock disabled live" has "dock enabled=false"
  shot 02-dock-off
  check_code "config unset" 0 config unset dock.enabled
  sleep 0.5
  ctl config get dock.enabled; check "dock back to default" has '^true$'
  check_code "config unset bar.height" 0 config unset bar.height
  check_code "config list" 0 config list
  check "config list has no unsupported value" sh -c '! grep -q unsupported "$1"' _ "$OUT/last.txt"
  check "config list has hyprland keys" has '^hyprland\.gaps_in='
  check_code "config keys" 0 config keys

  # 5. New namespaces.
  check_code "brightness state" 0 brightness state
  check_code "bluetooth state" 0 bluetooth state
  check_code "idle inhibit on" 0 idle inhibit on
  ctl idle state; check "idle inhibited" has "inhibited=true"
  "$CTL" idle inhibit off >/dev/null
  check_code "theme state" 0 theme state
  check_code "theme accent blue" 0 theme accent blue
  sleep 0.5
  ctl appearance get accent; check "accent is blue" has '^blue$'
  shot 03-accent-blue
  check_code "theme bad accent" 2 theme accent pink
  check_code "calendar month" 0 calendar month 2026-02
  check "february has 28 days" has "days=28"
  check_code "calendar bad month" 2 calendar month 2026-13
  check_code "sysmon state" 0 sysmon state
  check_code "tray state" 0 tray state
  check_code "settings state" 0 settings state
  check "settings closed" has "open=false"
  check_code "settings bad page" 2 settings page nope

  # 6. The calico-shell alias uses the same client code.
  "$BIN" bar state >"$OUT/last.txt" 2>&1; check "alias bar state" has "bar enabled=true"
  "$BIN" --json bar state >"$OUT/alias.json"; check "alias JSON" "$JQ" -e '.enabled == true' "$OUT/alias.json"
  "$BIN" bar foo >"$OUT/last.txt" 2>&1; local c=$?
  check "alias usage exit 2 ($c)" test "$c" = 2

  "$CTL" quit >/dev/null
  wait "$pid"; echo "shell exit $?"
  grep -c PASS "$OUT/results.txt" | sed 's/^/pass: /'
  grep FAIL "$OUT/results.txt" || echo "fail: 0"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rctl} CALICO_TEST_MODE=${CALICO_TEST_MODE:-1920x1080@60} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-1}
harness_base_init "$1" "$2" || exit 1
export CTL
CTL=$(dirname "$BIN")/calicoctl
[ -x "$CTL" ] || { echo "abort: $CTL missing"; exit 1; }
HARNESS_VARS="CTL"
harness_exec "${CALICO_TEST_TIMEOUT:-180}" ctl_main 2>&1 | tee "$OUT/run.log"
