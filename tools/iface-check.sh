#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Read-only interface checks of design section 6.2 step 4, in a private,
# headless Hyprland session (tools/harness.sh; no plugin is loaded):
#   1 the Wayland globals and versions (wayland-info)
#   2 Hyprland IPC: Lua dispatch syntax (workspace, silent move to
#     special:minimized, move back, floating, exit) and event names
#   3 ext-session-lock-v1: lock surfaces with a subsurface (screenshot pixels)
#   4 dmabuf presentation: feedback, GBM buffers (tiled and LINEAR) on a layer
#     surface (screenshot pixels)
# Usage: tools/iface-check.sh <output directory>
# Results: <output>/results.txt (PASS/FAIL), <output>/report.txt, shots/.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/harness.sh"

note() { echo "$*" | tee -a "$OUT/report.txt"; }
d() { "$HYPRCTL" dispatch "$1" 2>&1 | tr '\n' ' '; }
client_field() { "$HYPRCTL" -j clients | "$JQ" -r --arg t "$1" ".[] | select(.title==\$t) | $2"; }
near_color() { # near_color RRGGBB RRGGBB [tolerance]
  awk -v a="$1" -v b="$2" -v t="${3:-24}" 'function h(s, i) { return strtonum("0x" substr(s, i, 2)) }
    BEGIN { for (i = 1; i <= 5; i += 2) { x = h(a, i) - h(b, i); if (x < 0) x = -x; if (x > t) exit 1 } exit 0 }'
}

globals_check() {
  wayland-info >"$OUT/wayland-info.txt" 2>&1
  grep -oE "interface: '[a-z0-9_]+',[ ]+version:[ ]+[0-9]+" "$OUT/wayland-info.txt" | sed -E "s/interface: '([a-z0-9_]+)',[ ]+version:[ ]+([0-9]+)/\1 \2/" | sort -u >"$OUT/globals.txt"
  note "globals: $(wc -l <"$OUT/globals.txt") interfaces (list: globals.txt)"
  local g
  for g in wl_compositor wl_subcompositor wl_shm wl_seat wl_output wp_viewporter wp_presentation wl_data_device_manager \
    wp_fractional_scale_manager_v1 zwlr_layer_shell_v1 ext_session_lock_manager_v1 zwp_linux_dmabuf_v1 \
    wp_linux_drm_syncobj_manager_v1 ext_idle_notifier_v1 zwlr_output_power_manager_v1 hyprland_focus_grab_manager_v1 \
    ext_background_effect_manager_v1 zwlr_foreign_toplevel_manager_v1 ext_foreign_toplevel_list_v1 ext_workspace_manager_v1 \
    xdg_activation_v1 zwp_text_input_manager_v3 wp_cursor_shape_manager_v1 wp_single_pixel_buffer_manager_v1 \
    zxdg_decoration_manager_v1 hyprland_toplevel_export_manager_v1 zwp_idle_inhibit_manager_v1; do
    check "global $g ($(awk -v g="$g" '$1==g {print "v" $2}' "$OUT/globals.txt"))" grep -q "^$g " "$OUT/globals.txt"
  done
  check "no COSMIC globals" sh -c '! grep -q "^zcosmic_\|^cosmic_" "$0"' "$OUT/globals.txt"
  note "option decoration:blur:acrylic:skip_layers: $("$HYPRCTL" getoption decoration:blur:acrylic:skip_layers 2>&1 | head -1)"
  note "option misc:allow_session_lock_restore: $("$HYPRCTL" getoption misc:allow_session_lock_restore 2>&1 | head -1)"
}

ipc_check() {
  local sock2 addr out
  sock2=$(ls "$RUN"/hypr/*/.socket2.sock | head -1)
  spawn socat -u "UNIX-CONNECT:$sock2" "OPEN:$OUT/events.txt,creat,append"
  sleep 0.3
  spawn "$TOOLS/calico-iface-check" window iface-test 40000 12000 >"$OUT/window.txt" 2>&1
  wait_for 25 grep -q '^openwindow>>' "$OUT/events.txt" || { note "ipc: the test window did not open"; return 1; }
  sleep 0.5
  addr=$(client_field iface-test .address)
  note "ipc: test window $addr on workspace $(client_field iface-test .workspace.name)"
  out=$(d 'hl.dsp.focus({ workspace = 2 })'); note "dispatch hl.dsp.focus({ workspace = 2 }) -> $out"
  check "ipc: hl.dsp.focus({ workspace = 2 }) switches to workspace 2" wait_for 10 sh -c '[ "$("$0" -j activeworkspace | "$1" .id)" = 2 ]' "$HYPRCTL" "$JQ"
  out=$(d 'hl.dsp.focus({ workspace = 1 })'); note "dispatch hl.dsp.focus({ workspace = 1 }) -> $out"
  check "ipc: back to workspace 1" wait_for 10 sh -c '[ "$("$0" -j activeworkspace | "$1" .id)" = 1 ]' "$HYPRCTL" "$JQ"
  local v moved=""
  for v in "follow = false" "silent = true"; do
    out=$(d "hl.dsp.window.move({ workspace = \"special:minimized\", $v, window = \"address:$addr\" })")
    note "dispatch hl.dsp.window.move({ workspace = \"special:minimized\", $v, window = \"address:...\" }) -> $out"
    sleep 0.5
    if [ "$(client_field iface-test .workspace.name)" = special:minimized ]; then moved=$v; break; fi
  done
  check "ipc: silent move to special:minimized works (with: ${moved:-none})" test -n "$moved"
  check "ipc: the active workspace stays 1 after the silent move" sh -c '[ "$("$0" -j activeworkspace | "$1" .id)" = 1 ]' "$HYPRCTL" "$JQ"
  out=$(d "hl.dsp.window.move({ workspace = 1, ${moved:-follow = false}, window = \"address:$addr\" })"); note "dispatch window.move back -> $out"
  check "ipc: move back to workspace 1" wait_for 10 sh -c '[ "$("$0" -j clients | "$1" -r ".[] | select(.title==\"iface-test\") | .workspace.id")" = 1 ]' "$HYPRCTL" "$JQ"
  out=$(d "hl.dsp.window.float({ action = \"toggle\", window = \"address:$addr\" })"); note "dispatch hl.dsp.window.float({ action = \"toggle\", window = ... }) -> $out"
  check "ipc: floating toggled" wait_for 10 sh -c '[ "$("$0" -j clients | "$1" -r ".[] | select(.title==\"iface-test\") | .floating")" = true ]' "$HYPRCTL" "$JQ"
  wait_for 75 grep -q 'window minimize requested' "$OUT/window.txt"
  sleep 1
  check "ipc: event minimized>> after xdg_toplevel.set_minimized" grep -q '^minimized>>' "$OUT/events.txt"
}

lock_check() {
  local px_sub px_bg px_after
  spawn "$TOOLS/calico-iface-check" lock 4000 >"$OUT/lock.txt" 2>&1
  wait_for 40 grep -q '^locked' "$OUT/lock.txt"
  check "lock: compositor sends locked (lock surface + subsurface)" grep -q '^locked' "$OUT/lock.txt"
  sleep 0.8
  shot lock-full
  px_sub=$(pixel 150 120); px_bg=$(pixel 40 40)
  note "lock: pixel in the subsurface (150,120) = $px_sub; background (40,40) = $px_bg"
  check "lock: subsurface is shown (red)" near_color "$px_sub" ff0000
  check "lock: lock surface background is shown (dark blue)" near_color "$px_bg" 000080
  wait_for 50 grep -q '^unlocked' "$OUT/lock.txt"
  check "lock: unlock_and_destroy" grep -q '^unlocked' "$OUT/lock.txt"
  sleep 0.8
  px_after=$(pixel 40 40)
  check "lock: the desktop is shown again after unlock ($px_after)" sh -c '! [ "$0" = 000080 ]' "$px_after"
  grep -E 'configure|locked' "$OUT/lock.txt" | tee -a "$OUT/report.txt"
}

dmabuf_check() {
  local px_tiled px_linear
  spawn "$TOOLS/calico-iface-check" dmabuf "$RENDER" 4000 >"$OUT/dmabuf.txt" 2>&1
  wait_for 50 grep -q '^ready' "$OUT/dmabuf.txt"
  sed 's/^/dmabuf: /' "$OUT/dmabuf.txt" | grep -v 'ARGB8888 modifier' | tee -a "$OUT/report.txt"
  note "dmabuf: ARGB8888 modifiers in the main tranche: $(grep -c 'ARGB8888 modifier' "$OUT/dmabuf.txt")"
  sleep 0.5
  shot dmabuf-full
  px_tiled=$(pixel 228 228); px_linear=$(pixel 228 528)
  note "dmabuf: pixel tiled (228,228) = $px_tiled; linear (228,528) = $px_linear"
  check "dmabuf: tiled buffer shown (20c040)" near_color "$px_tiled" 20c040
  check "dmabuf: LINEAR buffer shown (2040e0)" near_color "$px_linear" 2040e0
  wait_for 50 sh -c '! kill -0 "$0" 2>/dev/null' "${HARNESS_PIDS[-1]}"
}

iface_main() {
  session_start || return 1
  globals_check
  lock_check
  dmabuf_check
  ipc_check
  note "events seen: $(cut -d'>' -f1 "$OUT/events.txt" | sort | uniq -c | awk '{printf "%s(%s) ", $2, $1}')"
  local out
  out=$(d 'hl.dsp.exit()'); note "dispatch hl.dsp.exit() -> $out"
  check "ipc: hl.dsp.exit() ends Hyprland" wait_for 50 sh -c '! kill -0 "$0" 2>/dev/null' "$HYPR_PID"
  echo "== results: $(grep -c '^PASS' "$OUT/results.txt") PASS, $(grep -c '^FAIL' "$OUT/results.txt") FAIL"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rif} CALICO_TEST_MODE=${CALICO_TEST_MODE:-3840x2160@240} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-2}
harness_base_init "$(command -v true)" "$1" || exit 1
: >"$OUT/report.txt"
harness_exec "${CALICO_TEST_TIMEOUT:-240}" iface_main
grep -q '^FAIL' "$1/results.txt" && exit 1
exit 0
