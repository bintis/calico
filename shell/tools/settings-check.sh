#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Settings check of calico-shell in a private, headless Hyprland session
# (tools/harness.sh): the settings file shell.toml and its live reload
# (inotify, 100 ms), the error notification with the line number, and the
# settings program ("calico-shell settings": every page, a click on a switch
# writes the file and the shell applies it).
# Usage: shell/tools/settings-check.sh <calico-shell binary> <output directory>
# Results: <output>/shots/*.png, <output>/config-*.txt, <output>/results.txt
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

conf() { "$BIN" config; }
generation() { "$BIN" config | sed -n 's/.*generation=\([0-9]*\).*/\1/p' | head -1; }
now_ms() { date +%s%3N; }

# Write shell.toml like the settings program (temporary file and rename).
put() {
  printf '%s\n' "$1" >"$CONF_DIR/shell.toml.tmp"
  mv "$CONF_DIR/shell.toml.tmp" "$CONF_DIR/shell.toml"
}

# Wait until the generation is above $1 (at most 2 s); print the delay
# from $2 (the write time, ms) to the apply time of the shell.
await_apply() {
  local before=$1 start=$2 i g applied
  for i in $(seq 200); do
    g=$(generation)
    [ "${g:-0}" -gt "$before" ] && break
    sleep 0.01
  done
  applied=$("$BIN" config | sed -n 's/.*applied_realtime_ms=\([0-9]*\).*/\1/p')
  echo $((applied - start))
}

win_geom() { # x y w h of the settings window
  "$HYPRCTL" -j clients | "$JQ" -r '.[] | select(.class=="com.calico.Settings") | "\(.at[0]) \(.at[1]) \(.size[0]) \(.size[1])"' | head -1
}

settings_main() {
  session_start || return 1
  CONF_DIR=$XDG_CONFIG_HOME/calico-shell
  spawn "$BIN" --trace "$OUT/trace.txt" --exit-after 600000 >"$OUT/shell.log" 2>&1
  local pid=$! g t delay sx sy sw sh i page spid
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; cat "$OUT/shell.log"; return 1; }
  sleep 2
  conf >"$OUT/config-01-defaults.txt"; "$BIN" state >"$OUT/state-01.txt"
  check "no file: defaults" grep -q 'found=false errors=0' "$OUT/config-01-defaults.txt"
  check "no file: dock shown" grep -q '^dock ' "$OUT/state-01.txt"
  check "no file: watching the directory" grep -q 'watching=true' "$OUT/config-01-defaults.txt"
  mem_sample "$pid" shell-start | tee -a "$OUT/results.txt"

  # 1. dock enabled = false: the dock surface goes away.
  g=$(generation); t=$(now_ms)
  put $'# test\n[dock]\nenabled = false'
  delay=$(await_apply "$g" "$t")
  "$BIN" state >"$OUT/state-02.txt"; conf >"$OUT/config-02-nodock.txt"
  echo "apply delay 1 (write to applied): ${delay} ms" | tee -a "$OUT/results.txt"
  check "dock disabled by the file" sh -c "! grep -q '^dock ' '$OUT/state-02.txt'"
  check "applied within 150 ms of the write" test "$delay" -le 150
  shot 02-no-dock

  # 2. A broken file: the old values stay, a notification names the line.
  put $'[dock]\nenabled = false\n[bar]\nclock_seconds = maybe'
  sleep 0.4
  conf >"$OUT/config-03-error.txt"; "$BIN" state >"$OUT/state-03.txt"
  check "error counted with line 4" grep -q 'errors=1 error_line=4' "$OUT/config-03-error.txt"
  check "old values kept (still no dock)" sh -c "! grep -q '^dock ' '$OUT/state-03.txt'"
  check "error notification posted" grep -q 'notes=1' "$OUT/state-03.txt"
  sleep 0.3; shot 03-error-toast

  # 3. Seconds in the clock, the dock back with other options.
  g=$(generation); t=$(now_ms)
  put $'[bar]\nclock_seconds = true\n[dock]\nenabled = true\nautohide = "never"\nicon_size = 64\nmagnify = false\npins = []\n[notifications]\ntimeout_ms = 8000\n[lock]\nlock_after_min = 5\nscreen_off_after_min = 1\n[desktop]\nicons = false\n[appearance]\nreduce_motion = true'
  delay=$(await_apply "$g" "$t")
  echo "apply delay 2: ${delay} ms" | tee -a "$OUT/results.txt"
  sleep 0.5
  conf >"$OUT/config-04-options.txt"; "$BIN" state >"$OUT/state-04.txt"; "$BIN" lock status >"$OUT/lock-04.txt"
  check "dock back" grep -q '^dock ' "$OUT/state-04.txt"
  check "dock options" grep -q 'dock.autohide=never dock.magnify=false dock.icon_size=64 dock.pins=0 bar.clock_seconds=true' "$OUT/config-04-options.txt"
  check "idle timeouts from the file" grep -q 'idle_lock_ms=300000 idle_off_ms=60000' "$OUT/lock-04.txt"
  check "toast time from the file" grep -q 'notifications.timeout_ms=8000' "$OUT/config-04-options.txt"
  check "reduce motion from the file" grep -q 'reduce_motion=true' "$OUT/config-04-options.txt"
  "$BIN" desktop state >"$OUT/desktop-04.txt"
  check "desktop icons off" grep -q 'icons=false placed=0' "$OUT/desktop-04.txt"
  shot 04-bar-seconds "0,0 ${LAYOUT_W}x40"
  shot 04-desktop

  # 4. The settings program: every page.
  rm -f "$CONF_DIR/shell.toml"; sleep 0.4
  spawn "$BIN" settings >"$OUT/settings.log" 2>&1
  spid=$!
  for i in $(seq 50); do [ -n "$(win_geom)" ] && break; sleep 0.1; done
  sleep 1
  read -r sx sy sw sh < <(win_geom)
  echo "settings window: $sx,$sy ${sw}x$sh" | tee -a "$OUT/results.txt"
  check "settings window mapped" test -n "$sx"
  "$HYPRCTL" -j clients >"$OUT/clients.json"
  i=0
  for page in appearance bar dock desktop center hyprland sound network notifications lock resources about; do
    click $((sx + 110)) $((sy + 72 + 38 * i + 18)); sleep 0.5
    shot "10-page-$i-$page" "$sx,$sy ${sw}x$sh"
    i=$((i + 1))
  done
  mem_sample "$spid" settings | tee -a "$OUT/results.txt"
  # Dock page: click the "显示程序坞" switch; the file and the shell follow.
  click $((sx + 110)) $((sy + 72 + 38 * 2 + 18)); sleep 0.5
  click $((sx + sw - 36 - 16 - 22)) $((sy + 32 + 48 + 24 + 28)); sleep 0.6
  cp "$CONF_DIR/shell.toml" "$OUT/shell-after-click.toml" 2>/dev/null
  "$BIN" state >"$OUT/state-05.txt"; conf >"$OUT/config-05-click.txt"
  check "click wrote enabled = false" grep -q 'enabled = false' "$OUT/shell-after-click.toml"
  check "shell removed the dock after the click" sh -c "! grep -q '^dock ' '$OUT/state-05.txt'"
  shot 11-dock-page-after-click "$sx,$sy ${sw}x$sh"
  # The picker of applications.
  click $((sx + sw - 36 - 50)) $((sy + 32 + 48 + 24 + 4 * 56 + 28 + 14)); sleep 0.6
  shot 12-dock-picker "$sx,$sy ${sw}x$sh"
  scroll $((sx + 600)) $((sy + 400)) 8; sleep 0.6
  shot 12b-dock-picker-scrolled "$sx,$sy ${sw}x$sh"
  # A broken file shows the banner in the program.
  put $'[dock]\nenabled = maybe'
  sleep 0.5
  click $((sx + 110)) $((sy + 72 + 18)); sleep 0.5
  shot 13-error-banner "$sx,$sy ${sw}x$sh"
  # A second start ends at once (one window).
  "$BIN" settings >"$OUT/settings-2.log" 2>&1
  check "second start ends at once" grep -q 'already open' "$OUT/settings-2.log"
  # Close the window like the compositor does (xdg_toplevel.close).
  click $((sx + sw / 2)) $((sy + sh - 40)); sleep 0.2
  "$HYPRCTL" dispatch 'hl.dsp.window.close()' >"$OUT/close.log" 2>&1
  sleep 0.8
  check "settings process ends with its window" sh -c "! kill -0 $spid 2>/dev/null"

  # 5. The power popup entry starts the program.
  rm -f "$CONF_DIR/shell.toml"; sleep 6
  "$BIN" popup power >/dev/null; sleep 0.8
  shot 20-power-popup
  read -r px py pw ph < <(layer_rect calico-popup)
  echo "popup layer: $px $py $pw $ph" >>"$OUT/results.txt"
  click $((px + 24 + 300 - 14 - 16)) $((py + 24 + 14 - 4 + 16)); sleep 2
  read -r sx sy sw sh < <(win_geom)
  check "power popup gear opens the settings window" test -n "$sx"
  shot 21-opened-from-power
  "$HYPRCTL" dispatch 'hl.dsp.window.close()' >/dev/null 2>&1; sleep 0.5
  "$BIN" state >"$OUT/state-06.txt"
  mem_sample "$pid" shell-end | tee -a "$OUT/results.txt"
  "$BIN" report | tee "$OUT/report.txt"
  check "report answers" grep -q '^report rss_kib=[1-9]' "$OUT/report.txt"
  "$BIN" quit >/dev/null
  wait "$pid"; echo "shell exit $?"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rst} CALICO_TEST_MODE=${CALICO_TEST_MODE:-3840x2160@60} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-2}
harness_base_init "$1" "$2" || exit 1
cat >>"$OUT/hyprland.lua" <<'EOF'
hl.config({ misc = { disable_watchdog_warning = true } })
for _, ns in ipairs({ "calico-bar", "calico-dock" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.12, no_anim = true })
end
for _, ns in ipairs({ "calico-popup", "calico-notifications", "calico-osd" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.3, no_anim = true })
end
hl.window_rule({ name = "calico-settings", match = { class = "^com\\.calico\\.Settings$" }, float = true, center = true })
EOF
harness_exec "${CALICO_TEST_TIMEOUT:-180}" settings_main 2>&1 | tee "$OUT/run.log"
