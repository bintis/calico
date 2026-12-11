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
# The task manager window: open it, read one field of its client, close it.
tm_client() {
  "$HYPRCTL" -j clients | "$JQ" -r ".[] | select(.class == \"com.calico.Taskmgr\") | .$1"
}
tm_open() { "$CTL" taskmgr open >/dev/null; wait_for 50 bash -c '[ -n "$(tm_client class)" ]'; sleep 0.5; }
tm_close() { "$TASKMGR" close >/dev/null; wait_for 50 bash -c '[ -z "$(tm_client class)" ]'; }
export -f tm_client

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
  check_code "config describe" 0 config describe
  check "describe has every key" test "$(wc -l <"$OUT/last.txt")" -ge "$("$CTL" config keys | wc -l)"
  check_code "describe one key" 0 config describe dock.position
  check "describe lists choices" has "type=enum choices=bottom,left,right,top default=bottom"
  check_code "describe range" 0 config describe bar.height
  check "describe has range" has "min="
  check_code "describe bad key" 2 config describe bar.heigth
  check "describe suggests key" has 'Did you mean "bar.height"?'
  check_code "config set bar.layout" 0 config set bar.layout '"L:workspaces | R:clock"'
  sleep 0.5
  ctl config get bar.layout; check "layout live" has '^L:workspaces | R:clock$'
  # 7. Stores outside shell.toml.
  check_code "describe resources key" 0 config describe resources.absolute_values
  check_code "rules add" 0 rules add class=foot place=float
  ctl rules list; check "rule written" has 'class = "foot"'
  check_code "rules set" 0 rules set 0 opacity=90
  ctl rules list; check "rule changed" has 'opacity = 90'
  check_code "rules bad enum" 2 rules set 0 place=sideways
  check "rules bad enum text" sh -c '! grep -q "Valid: list" "$OUT/last.txt"'
  check_code "rules describe" 0 rules describe
  check "rules describe choices" has 'place type=enum choices=keep,float,tile'
  check_code "rules remove" 0 rules remove 0
  check_code "rules empty index" 2 rules remove 0
  # Live apply: a float rule for the task manager window, then without it.
  check_code "rules add live" 0 rules add class=com.calico.Taskmgr place=float
  check "rules live reply" has 'live=true'
  tm_open; check "rule floats the window" test "$(tm_client floating)" = true
  check_code "taskmgr set open" 0 taskmgr set update_speed low
  check "taskmgr set reply" has 'update_speed = "low"'
  check "taskmgr.toml written" grep -q 'update_speed = "low"' "$XDG_CONFIG_HOME/calico-shell/taskmgr.toml"
  check_code "taskmgr set bad value" 2 taskmgr set update_speed warp
  tm_close
  check_code "rules remove live" 0 rules remove 0
  tm_open; check "no rule, the window tiles" test "$(tm_client floating)" = false
  tm_close
  check_code "binds list" 0 binds list
  check_code "binds set" 0 binds set SUPER + F9 = exec foot
  check "binds live reply" has 'live=true'
  ctl binds list; check "bind written" has 'SUPER + F9'
  check "bind active in Hyprland" sh -c '"$HYPRCTL" -j binds | "$JQ" -e "any(.[]; .key == \"F9\" and .modmask == 64)"'
  check_code "binds remove" 0 binds remove SUPER + F9
  check "bind gone from Hyprland" sh -c '! "$HYPRCTL" -j binds | "$JQ" -e "any(.[]; .key == \"F9\")"'
  check_code "binds no action" 2 binds set SUPER + F9 =
  check_code "binds shell text" 0 binds set SUPER + F9 = ")("
  check "shell text is quoted" grep -qF 'hl.dsp.exec_cmd(")(")' "$XDG_CONFIG_HOME/calico-shell/binds.lua"
  "$CTL" binds remove SUPER + F9 >/dev/null
  check_code "center-config set" 0 center-config set weather.city Paris
  ctl center-config list; check "center city" has 'city = "Paris"'
  check_code "center-config bad key" 2 center-config set weather.nope 1
  # calico-center runs in the shell: a hidden tab moves the open center to the overview.
  "$CTL" center open >/dev/null; "$CTL" center tab weather >/dev/null; sleep 0.5
  check_code "center-config hide tab" 0 center-config set tabs.hidden '["weather"]'
  check "center reloads the file" wait_for 30 sh -c '"$CTL" state | grep -q "^center tab=overview"'
  "$CTL" center-config set tabs.hidden '[]' >/dev/null; "$CTL" center close >/dev/null
  check_code "apps hide" 0 apps hide org.gnome.Zenity
  ctl apps list; check "app hidden" has 'org.gnome.Zenity'
  check_code "apps show" 0 apps show org.gnome.Zenity
  check_code "apps folder" 0 apps folder Work
  ctl apps list; check "folder made" has 'name = "Work"'
  check_code "apps move" 0 apps move org.gnome.Zenity f1
  ctl apps list; check "app in folder" has 'folder = "f1"'
  check_code "apps rename-folder" 0 apps rename-folder 0 Jobs
  ctl apps list; check "folder renamed" has 'name = "Jobs"'
  check_code "apps remove-folder" 0 apps remove-folder 0
  ctl apps list; check "folder removed" sh -c '! grep -q "^\[folder\]" "$OUT/last.txt"'
  check_code "plugins options" 0 plugins options ctltest
  check "plugin option listed" has 'mode	choice	a	'
  check_code "plugins option" 0 plugins option ctltest mode b
  ctl plugins options ctltest; check "plugin option set" has 'mode	choice	b	'
  check "plugin.toml written" grep -rq 'b' "$XDG_CONFIG_HOME/calico-shell/plugins/ctltest/plugin.toml"
  check_code "plugin option bad value" 2 plugins option ctltest mode z
  check_code "plugin option bad id" 1 plugins option nope key value
  check_code "guide keys" 0 guide keys
  check_code "guide key" 0 guide key 0.0 Super + Space
  ctl guide keys; check "guide key label" has 'Super + Space'
  check_code "icons move" 0 icons move readme.txt 3 2
  ctl desktop state; check "icon in cell 3,2" has 'cell=3,2 .*name=readme.txt'
  check "icon position saved" grep -q 'readme.txt' "$XDG_STATE_HOME/calico-shell/desktop-HEADLESS-1.tsv"
  check_code "icons move bad name" 1 icons move nope 0 0
  check_code "taskmgr set closed" 1 taskmgr set update_speed fast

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
export TASKMGR XDG_DESKTOP_DIR XDG_STATE_HOME
TASKMGR=$(dirname "$BIN")/calico-taskmgr
# A private desktop folder and state folder, and a test plugin with options.
XDG_DESKTOP_DIR=$OUT/desktop XDG_STATE_HOME=$OUT/state
mkdir -p "$XDG_DESKTOP_DIR" "$XDG_STATE_HOME" "$OUT/config/calico-shell/plugins/ctltest"
printf 'hello\n' >"$XDG_DESKTOP_DIR/readme.txt"
printf 'name = "ctltest"\nkind = "applet"\nzone = "off"\nenabled = false\n%s\n' \
  'option = "mode|Mode|choice|a=A,b=B"' >"$OUT/config/calico-shell/plugins/ctltest/plugin.toml"
HARNESS_VARS="CTL TASKMGR XDG_DESKTOP_DIR XDG_STATE_HOME"
harness_exec "${CALICO_TEST_TIMEOUT:-180}" ctl_main 2>&1 | tee "$OUT/run.log"
