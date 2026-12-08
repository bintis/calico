#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# End-to-end test of the center page of calico-shell (calico-center in the shell
# popup) in a private, headless Hyprland session (Calico/tools/harness.sh):
# click on the clock, the seven tabs, clicks, wheel, keys, settings edit,
# wallpaper choice, and the media tab with lyrics against fake-mpd.
# Usage: shell/tools/center-e2e.sh <calico-shell binary> <output directory>
# Results: <output>/results.txt (PASS/FAIL lines), <output>/shots/*.png.
# Network: only Open-Meteo (forecast for the configured city).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

calc() { awk "BEGIN { printf \"%.1f\", $1 }"; }
center_line() { "$BIN" state | grep '^center ' | head -1; }
tab_now() { center_line | sed -n 's/.* tab=\([a-z]*\) .*/\1/p'; }
page_now() { "$BIN" state | sed -n 's/^popup page=\([a-z]*\) .*/\1/p'; }
center_open() { [ "$(page_now)" = center ] && [ -n "$(layer_rect calico-popup)" ]; }
center_closed() { [ "$(page_now)" = none ]; }
setting() { grep -E "^$1 = " "$OUT/config/calico-center/config.toml" | head -1 | cut -d= -f2- | sed 's/^ //'; }
wallpaper_now() { sed -n 's/.*source: Path("\(.*\)").*/\1/p' "$OUT/config/cosmic/com.system76.CosmicBackground/v1/all"; }
mpd_mark() { MPD_MARK=$(wc -l <"$OUT/fake-mpd.log"); }
mpd_since() { tail -n +"$((MPD_MARK + 1))" "$OUT/fake-mpd.log" | grep -qE "$1"; }

# Click an action of the center page: act KIND [INDEX [FRACTION]]
act() {
  local kind=$1 index=${2:-0} fraction=${3:-0.5} rect origin x y w h ox oy
  rect=$("$BIN" state | awk -v k="$kind" -v i="$index" '$1=="action" && $2==k && $3==i {print $4; exit}' | tr ',' ' ')
  [ -n "$rect" ] || { echo "act: no action $kind $index"; return 1; }
  origin=$(layer_rect calico-popup)
  [ -n "$origin" ] || { echo "act: popup not mapped"; return 1; }
  read -r x y w h <<<"$rect"
  read -r ox oy _ _ <<<"$origin"
  click "$(calc "$ox + $x + $w * $fraction")" "$(calc "$oy + $y + $h / 2")"
}

# A point of the glass (popup-local logical, 0..720 x 0..540) on the output.
glass_point() {
  local ox oy
  read -r ox oy _ _ < <(layer_rect calico-popup)
  awk -v ox="$ox" -v oy="$oy" -v x="$1" -v y="$2" 'BEGIN { printf "%.1f %.1f\n", ox + 24 + x, oy + 24 + y }'
}

crop() {
  local r x y w h
  r=$(layer_rect calico-popup)
  [ -n "$r" ] || return 0
  read -r x y w h <<<"$r"
  shot "$1" "$x,$y ${w}x${h}"
}

center_main() {
  session_start || return 1
  rm -f "$OUT/fake-mpd.port"
  spawn "$TOOLS/fake-mpd" --port 0 --port-file "$OUT/fake-mpd.port" --log "$OUT/fake-mpd.log" >"$OUT/fake-mpd.out" 2>&1
  wait_for 25 test -s "$OUT/fake-mpd.port" || { echo "abort: fake-mpd did not start"; return 1; }
  local port
  port=$(tr -d '\n' <"$OUT/fake-mpd.port")
  [ "$port" != 6600 ] || { echo "abort: fake-mpd port is 6600"; return 1; }
  export CALICO_CENTER_MPD_HOST=127.0.0.1 CALICO_CENTER_MPD_PORT=$port
  echo "fake-mpd: 127.0.0.1:$port"
  spawn "$BIN" --trace "$OUT/trace.txt" --exit-after 600000 >"$OUT/shell.log" 2>&1
  local pid=$! cx cy
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; cat "$OUT/shell.log"; return 1; }
  sleep 3
  "$BIN" state >"$OUT/state-0.txt"
  read -r cx cy < <(sed -n 's/.* pill=\([0-9.]*\),\([0-9.]*\),\([0-9.]*\),\([0-9.]*\).*/\1 \2 \3 \4/p' "$OUT/state-0.txt" | head -1 | awk '{ printf "%.0f %.0f\n", $1 + $3 / 2, $2 + $4 / 2 }')
  mem_sample "$pid" before-open
  click "$cx" "$cy"
  check "click on the clock opens the center page" wait_for 25 center_open
  sleep 3
  "$BIN" state >"$OUT/state-1.txt"
  check "the page is 720x540" grep -q 'popup page=center rect=720.0x540.0' "$OUT/state-1.txt"
  check "six tab buttons" test "$(grep -c '^action tab ' "$OUT/state-1.txt")" = 6
  check "overview has settings gear button" grep -q '^action open_settings 1 ' "$OUT/state-1.txt"
  shot 00-desktop
  crop 01-overview
  mem_sample "$pid" open

  echo "-- media"
  act tab 1
  check "media tab is active" wait_for 15 test "$(tab_now)" = media
  check "lyrics read (readcomments)" wait_for 25 grep -q 'readcomments "Test Ensemble/Glass Harbour/01' "$OUT/fake-mpd.log"
  check "cover read (albumart, several chunks)" wait_for 25 grep -q 'albumart "Test Ensemble/Glass Harbour/01 Glass Harbour.flac" 8192' "$OUT/fake-mpd.log"
  sleep 2; crop 02-media-synced
  mpd_mark; act play_pause
  check "play/pause sends pause 1" wait_for 15 mpd_since ' pause 1$'
  sleep 1.2; crop 03-media-paused
  mpd_mark; act play_pause
  check "play/pause sends play" wait_for 15 mpd_since ' play$'
  mpd_mark; act next
  check "next sends next" wait_for 15 mpd_since ' next$'
  check "song 2 lyrics read" wait_for 25 grep -q 'readcomments "Test Ensemble/Glass Harbour/02' "$OUT/fake-mpd.log"
  sleep 2; crop 04-media-plain-lyrics
  local p
  p=$(glass_point 360 200)
  mpd_mark; scroll $p 2
  check "wheel down on the media page sends setvol 40" wait_for 15 mpd_since ' setvol 40$'
  mpd_mark; scroll $p -1
  check "wheel up sends setvol 45" wait_for 15 mpd_since ' setvol 45$'
  mpd_mark; act seek 0 0.5
  check "click on the progress bar sends seekcur" wait_for 15 mpd_since ' seekcur [0-9]+\.[0-9]{3}$'
  mpd_mark; act shuffle
  check "shuffle sends random 1" wait_for 15 mpd_since ' random 1$'
  mpd_mark; act repeat
  check "repeat sends repeat 1" wait_for 15 mpd_since ' repeat 1$'
  sleep 1.5; crop 05-media-volume-shuffle
  mpd_mark; act previous
  check "previous sends previous" wait_for 15 mpd_since ' previous$'

  echo "-- keys and calendar"
  key Right
  check "Right key: next tab (calendar)" wait_for 15 test "$(tab_now)" = calendar
  sleep 0.6; crop 06-calendar
  scroll $(glass_point 470 250) 1
  sleep 0.6; crop 07-calendar-next-month
  act month_today
  key Left
  check "Left key: previous tab (media)" wait_for 15 test "$(tab_now)" = media

  echo "-- wallpapers"
  act tab 3
  check "wallpaper tab is active" wait_for 15 test "$(tab_now)" = wallpapers
  sleep 3; crop 08-wallpapers
  local before target
  before=$(wallpaper_now)
  target=$("$BIN" state | awk '$1=="action" && $2=="wallpaper" {print $3}' | sed -n 2p)
  act wallpaper "$target"
  check "click on a thumbnail changes the cosmic-bg config" wait_for 15 test "$(wallpaper_now)" != "$before"
  echo "wallpaper: $before -> $(wallpaper_now)"
  sleep 1; crop 09-wallpaper-chosen

  echo "-- weather and system"
  act tab 4
  check "weather tab is active" wait_for 15 test "$(tab_now)" = weather
  sleep 4; crop 10-weather
  act tab 5
  check "system tab is active" wait_for 15 test "$(tab_now)" = system
  sleep 3; crop 11-system

  echo "-- settings reload and launcher"
  printf '[weather]\ncity = "Berlin"\n[tabs]\nhidden = ["system"]\n' >"$OUT/config/calico-center/config.toml.tmp"
  mv "$OUT/config/calico-center/config.toml.tmp" "$OUT/config/calico-center/config.toml"
  check "five tab buttons after hiding system via config.toml" wait_for 20 sh -c 'test "$("$0" state | grep -c "^action tab ")" = 5' "$BIN"
  printf '[weather]\ncity = "Berlin"\n[tabs]\nhidden = []\n' >"$OUT/config/calico-center/config.toml.tmp"
  mv "$OUT/config/calico-center/config.toml.tmp" "$OUT/config/calico-center/config.toml"
  check "six tab buttons restored via config.toml" wait_for 20 sh -c 'test "$("$0" state | grep -c "^action tab ")" = 6' "$BIN"
  act tab 0
  sleep 1.5; crop 15-overview-again
  key Escape
  check "Escape closes the popup" wait_for 25 center_closed
  sleep 2.5
  mem_sample "$pid" closed
  click "$cx" "$cy"
  check "the clock opens the page again (new canvas)" wait_for 25 center_open
  sleep 3; crop 16-reopen
  click 200 900
  check "click outside closes the popup" wait_for 25 center_closed
  "$BIN" quit >/dev/null
  wait "$pid"; echo "shell exit $?"
  echo "== results: $(grep -c '^PASS' "$OUT/results.txt") PASS, $(grep -c '^FAIL' "$OUT/results.txt") FAIL"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rce}
harness_base_init "$1" "$2" || exit 1
mkdir -p "$OUT"/config/calico-center "$OUT"/config/cosmic/com.system76.CosmicBackground/v1
printf '(\n    output: "all",\n    source: Path("/run/current-system/sw/share/backgrounds/cosmic/orion_nebula_nasa_heic0601a.jpg"),\n    filter_by_theme: true,\n    rotation_frequency: 300,\n    filter_method: Lanczos,\n    scaling_mode: Zoom,\n    sampling_method: Alphanumeric,\n)\n' \
  >"$OUT/config/cosmic/com.system76.CosmicBackground/v1/all"
printf '[weather]\ncity = "Berlin"\n' >"$OUT/config/calico-center/config.toml"
cat >>"$OUT/hyprland.lua" <<'EOF'
hl.config({ misc = { disable_watchdog_warning = true } })
for _, ns in ipairs({ "calico-bar", "calico-dock" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.12, no_anim = true })
end
for _, ns in ipairs({ "calico-popup", "calico-notifications", "calico-osd" }) do
  hl.layer_rule({ name = ns, match = { namespace = "^" .. ns .. "$" }, blur = true, ignore_alpha = 0.3, no_anim = true })
end
EOF
harness_exec "${CALICO_TEST_TIMEOUT:-300}" center_main 2>&1 | tee "$OUT/run.log"
grep -q '^FAIL' "$OUT/results.txt" && exit 1
exit 0
