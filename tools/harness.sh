#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Shared test harness of Calico: a private, headless Hyprland session with
# screenshots, injected input and memory samples. Source this file. Used by
# shell/tools/*.sh, tools/iface-check.sh and applets/center/tools/harness.sh.
#
# Parts (all MIT, in this directory; built with tools/flake.nix):
#   calico-test-host     old parent Wayland compositor (test_host.zig). The harness
#                     now uses headless sway as the parent instead.
#   calico-test-input    pointer and keyboard input (virtual pointer and virtual
#                     keyboard protocols). One server process per session.
#   fake-mpd          MPD protocol server on 127.0.0.1 (never port 6600).
#   calico-iface-check   interface checks (session lock, dmabuf, test window).
# External programs that are only run: sway (headless parent display; from
# CALICO_TEST_SWAY or test-sway of tools/flake.nix), bwrap, Hyprland (from PATH or
# CALICO_TEST_HYPRLAND; no plugin is loaded), hyprctl (only against the private instance), grim, jq.
#
# Use:
#   source tools/harness.sh
#   harness_base_init <binary> <output directory>   (checks, paths, tools, config)
#   harness_exec <seconds> <function>   run <function> of the calling script
#                                       in the isolated session environment
# The calling script must not run its main code when HARNESS_INNER=1.
#
# Settings (environment):
#   CALICO_TEST_RUN_NAME  name of the private runtime directory under
#                      XDG_RUNTIME_DIR (default rct; keep it short)
#   CALICO_TEST_MODE      headless output mode (default 3840x2160@160)
#   CALICO_TEST_SCALE     headless output scale (default 1.5)
#   CALICO_TEST_TOOLS     directory with the built tools (else they are built)
#
# Safety:
# - Only the render node CALICO_TEST_RENDER_NODE (default /dev/dri/renderD128)
#   of the host GPU CALICO_TEST_HOST_PCI (default 0000:03:00.0) is used. The
#   check stops when another DRM node exists, or when the VM GPU
#   CALICO_TEST_VM_PCI (default 0000:0f:00.0) has a DRM node.
# - Headless sway is the parent display (WLR_BACKENDS=headless, no input devices).
#   Hyprland runs nested in it with AQ_DRM_DEVICES=/dev/null and LIBSEAT_BACKEND=noop:
#   no KMS device, no mode setting, no seat session.
# - The whole session runs in bwrap: /dev/input is empty, and the sockets of the
#   user's desktop (Hyprland, Wayland, D-Bus, PipeWire, calico-shell) are hidden.
# - env -i, a private XDG_RUNTIME_DIR, a private D-Bus session and private
#   XDG_CONFIG_HOME, XDG_CACHE_HOME, XDG_DATA_HOME. The sockets of the user
#   session are not in the private runtime directory.
# - A runtime directory that a live harness uses (harness.pid) is never removed.
# - Everything runs under timeout. Every started process is stopped at the end.

HARNESS_SHARED_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
HARNESS_DIR=${HARNESS_DIR:-$HARNESS_SHARED_DIR}

harness_base_init() {
  BIN=$(realpath "$1")
  OUT=$(realpath -m "$2")
  RENDER=${CALICO_TEST_RENDER_NODE:-/dev/dri/renderD128}
  HOST_PCI=${CALICO_TEST_HOST_PCI:-0000:03:00.0}
  VM_PCI=${CALICO_TEST_VM_PCI:-0000:0f:00.0}
  local node_pci n p
  node_pci=$(basename "$(readlink -f "/sys/class/drm/$(basename "$RENDER")/device")")
  [ "$node_pci" = "$HOST_PCI" ] || { echo "abort: $RENDER is $node_pci, not $HOST_PCI"; return 1; }
  for n in /sys/class/drm/renderD* /sys/class/drm/card[0-9]*; do
    [ -e "$n/dev" ] || continue
    p=$(basename "$(readlink -f "$n/device")")
    [ "$p" != "$VM_PCI" ] || { echo "abort: $VM_PCI has a DRM node ($n)"; return 1; }
    [ "$p" = "$HOST_PCI" ] || { echo "abort: unexpected DRM node $n ($p)"; return 1; }
  done
  echo "check: $RENDER -> $node_pci ($(cat "/sys/class/drm/$(basename "$RENDER")/device/vendor"):$(cat "/sys/class/drm/$(basename "$RENDER")/device/device")); $VM_PCI driver=$(basename "$(readlink -f "/sys/bus/pci/devices/$VM_PCI/driver")")"
  HYPR=${CALICO_TEST_HYPRLAND:-$(command -v Hyprland)}
  HYPRCTL=$(dirname "$HYPR")/hyprctl
  GRIM=$(command -v grim)
  JQ=$(command -v jq)
  [ -x "$HYPR" ] && [ -x "$GRIM" ] && [ -x "$JQ" ] || { echo "abort: Hyprland, grim or jq missing"; return 1; }
  # Parent display: headless sway (CALICO_TEST_SWAY, else test-sway of tools/flake.nix).
  # The sway of nixpkgs is too old for a nested Hyprland 0.57 (see tools/flake.nix).
  SWAY=${CALICO_TEST_SWAY:-}
  if [ -z "$SWAY" ]; then
    mkdir -p "$OUT"
    SWAY=$(nix build --no-link --print-out-paths "path:$HARNESS_SHARED_DIR#test-sway" 2>"$OUT/sway-build.log" | tail -1)/bin/sway
  fi
  BWRAP=$(command -v bwrap)
  [ -x "$SWAY" ] && [ -x "$BWRAP" ] || { echo "abort: sway or bwrap missing"; return 1; }
  TOOLS=${CALICO_TEST_TOOLS:-}
  if [ -z "$TOOLS" ]; then
    echo "build: test tools -> $OUT/tools"
    (cd "$HARNESS_SHARED_DIR" && nix develop "path:$PWD" -c zig build -Doptimize=ReleaseSafe -p "$OUT/tools") || { echo "abort: tool build failed"; return 1; }
    TOOLS=$OUT/tools/bin
  fi
  TOOLS=$(realpath "$TOOLS")
  for t in calico-test-host calico-test-input fake-mpd calico-iface-check; do [ -x "$TOOLS/$t" ] || { echo "abort: $TOOLS/$t missing"; return 1; }; done
  # A short path: the Hyprland IPC socket path must fit in sockaddr_un.
  RUN=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/${CALICO_TEST_RUN_NAME:-rct}
  if [ -f "$RUN/harness.pid" ] && kill -0 "$(cat "$RUN/harness.pid")" 2>/dev/null; then
    echo "abort: $RUN is in use by a running harness (pid $(cat "$RUN/harness.pid"))"; return 1
  fi
  rm -rf "$RUN" && mkdir -m 700 -p "$RUN"
  mkdir -p "$OUT"/{config,cache,data,shots,share/applications}
  MODE=${CALICO_TEST_MODE:-3840x2160@160}
  SCALE=${CALICO_TEST_SCALE:-1.5}
  cat >"$OUT/hyprland.lua" <<EOF
hl.monitor({ output = "WAYLAND-1", disabled = true })
hl.monitor({ output = "HEADLESS-1", mode = "$MODE", position = "0x0", scale = $SCALE })
hl.config({
    decoration = { rounding = 0, shadow = { enabled = false }, blur = { enabled = true, size = 6, passes = 3, noise = 0.012, vibrancy = 0.22, vibrancy_darkness = 0.12 } },
    animations = { enabled = true },
    debug = { suppress_errors = true },
    misc = { force_default_wallpaper = 1, disable_hyprland_logo = false, disable_splash_rendering = true, disable_hyprland_guiutils_check = true },
    ecosystem = { no_update_news = true, no_donation_nag = true },
})
EOF
  : >"$OUT/results.txt"
  export BIN OUT RUN RENDER HYPR HYPRCTL SWAY BWRAP GRIM JQ TOOLS HARNESS_DIR HARNESS_SHARED_DIR MODE SCALE
}

# Run function $2 of the calling script in the isolated environment.
# HARNESS_VARS: names of more variables to pass into the environment.
harness_exec() {
  local seconds=$1 fn=$2 script v extra=()
  script=$(realpath "${BASH_SOURCE[1]}")
  for v in ${HARNESS_VARS:-}; do extra+=("$v=${!v}"); done
  echo $$ >"$RUN/harness.pid"
  # Sandbox (bwrap): /dev/input is empty, so no process of the session reads the real
  # mouse or keyboard. The sockets of the user's desktop (Hyprland, Wayland, D-Bus,
  # PipeWire, calico-shell) are hidden, so a wrong command cannot reach the desktop.
  local ur=${XDG_RUNTIME_DIR:-/run/user/$(id -u)} s
  local box=(--dev-bind / / --tmpfs /dev/input --unshare-pid --proc /proc --die-with-parent)
  [ -d "$ur/hypr" ] && box+=(--tmpfs "$ur/hypr")
  [ -d "$ur/pulse" ] && box+=(--tmpfs "$ur/pulse")
  for s in "$ur"/wayland-* "$ur"/calico-shell.sock "$ur"/bus "$ur"/pipewire-*; do
    [ -S "$s" ] && box+=(--ro-bind /dev/null "$s")
  done
  env -i HOME="$HOME" USER="$USER" PATH="$PATH" LANG=C.UTF-8 LC_MESSAGES="${CALICO_TEST_LANG:-zh_CN.UTF-8}" TERM=dumb \
    XDG_RUNTIME_DIR="$RUN" XDG_CONFIG_HOME="$OUT/config" XDG_CACHE_HOME="$OUT/cache" XDG_DATA_HOME="$OUT/data" \
    XDG_DATA_DIRS="$OUT/share:/run/current-system/sw/share" \
    BIN="$BIN" OUT="$OUT" RUN="$RUN" RENDER="$RENDER" HYPR="$HYPR" HYPRCTL="$HYPRCTL" SWAY="$SWAY" PANEL="${PANEL:-}" GRIM="$GRIM" JQ="$JQ" \
    TOOLS="$TOOLS" HARNESS_DIR="$HARNESS_DIR" HARNESS_INNER=1 MODE="$MODE" SCALE="$SCALE" "${extra[@]}" \
    timeout -k 5 "$seconds" "$BWRAP" "${box[@]}" -- dbus-run-session -- bash -c 'source "$HARNESS_DIR/harness.sh"; source "$1"; harness_trap; "$2"' bash "$script" "$fn"
  local status=$?
  rm -rf "$RUN"
  return $status
}

# --- inside the session -------------------------------------------------------

HARNESS_PIDS=()
harness_cleanup() {
  local p
  for p in "${HARNESS_PIDS[@]}"; do kill "$p" 2>/dev/null; done
  sleep 0.5
  for p in "${HARNESS_PIDS[@]}"; do kill -9 "$p" 2>/dev/null; done
  HARNESS_PIDS=()
}
harness_trap() { trap harness_cleanup EXIT; }
spawn() { "$@" & HARNESS_PIDS+=($!); }

session_start() {
  # Parent display: headless sway in its own runtime directory, with no input devices.
  local srun="$RUN/sway" host= i
  mkdir -m 700 -p "$srun"
  printf 'xwayland disable\noutput HEADLESS-1 mode 1920x1080\n' >"$OUT/sway.conf"
  XDG_RUNTIME_DIR="$srun" WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDER_DRM_DEVICE="$RENDER" LIBSEAT_BACKEND=noop \
    spawn "$SWAY" -c "$OUT/sway.conf" >"$OUT/host.log" 2>&1
  for i in $(seq 100); do
    host=$(ls "$srun"/wayland-[0-9] 2>/dev/null | head -1)
    [ -n "$host" ] && [ -S "$host" ] && break
    sleep 0.1
  done
  [ -n "$host" ] && [ -S "$host" ] || { echo "abort: headless sway did not start"; tail -5 "$OUT/host.log"; return 1; }
  WAYLAND_DISPLAY="$host" AQ_DRM_DEVICES=/dev/null LIBSEAT_BACKEND=noop spawn "$HYPR" -c "$OUT/hyprland.lua" >"$OUT/hyprland.log" 2>&1
  HYPR_PID=$!
  for i in $(seq 100); do ls "$RUN"/hypr/*/.socket.sock >/dev/null 2>&1 && [ -S "$RUN/wayland-1" ] && break; sleep 0.1; done
  [ -S "$RUN/wayland-1" ] || { echo "abort: Hyprland did not start"; tail -20 "$OUT/hyprland.log"; return 1; }
  HYPRLAND_INSTANCE_SIGNATURE=$(basename "$(dirname "$(ls "$RUN"/hypr/*/.socket.sock | head -1)")")
  export HYPRLAND_INSTANCE_SIGNATURE HYPR_PID
  "$HYPRCTL" output create headless HEADLESS-1 >"$OUT/hyprctl.log" 2>&1
  sleep 1.5
  "$HYPRCTL" monitors >>"$OUT/hyprctl.log" 2>&1
  export WAYLAND_DISPLAY=wayland-1 MESA_VK_DEVICE_SELECT=1002:7550
  read -r LAYOUT_W LAYOUT_H < <("$HYPRCTL" -j monitors | "$JQ" -r '.[] | select(.name=="HEADLESS-1") | "\(.width / .scale | floor) \(.height / .scale | floor)"')
  export LAYOUT_W LAYOUT_H
  # One virtual pointer and one virtual keyboard for the whole session, so the
  # seat capabilities do not change (cosmic-panel mirrors the seat).
  INPUT_CMD=$RUN/input.cmd
  INPUT_ACK=$RUN/input.ack
  mkfifo "$INPUT_CMD" "$INPUT_ACK"
  spawn "$TOOLS/calico-test-input" --size "${LAYOUT_W}x${LAYOUT_H}" --serve "$INPUT_CMD" "$INPUT_ACK" >"$OUT/input.log" 2>&1
  input wait 1 || { echo "abort: calico-test-input does not answer"; return 1; }
  export INPUT_CMD INPUT_ACK
  echo "session: Hyprland $HYPRLAND_INSTANCE_SIGNATURE, HEADLESS-1 ${LAYOUT_W}x${LAYOUT_H} (logical), mode $MODE, scale $SCALE"
}

# Screenshot of HEADLESS-1 (half size), or of a logical region "x,y wxh".
shot() {
  if [ $# -gt 1 ]; then "$GRIM" -g "$2" "$OUT/shots/$1.png" 2>>"$OUT/grim.log"
  else "$GRIM" -o HEADLESS-1 -s 0.5 "$OUT/shots/$1.png" 2>>"$OUT/grim.log"; fi
}

# Color of one logical pixel as "RRGGBB" (grim PPM of a 1x1 region, scale 1).
pixel() {
  "$GRIM" -t ppm -s 1 -g "$1,$2 1x1" - 2>>"$OUT/grim.log" | tail -c 3 | od -An -tx1 | tr -d ' \n'
}

# Send one input command to the calico-test-input server and wait for its answer.
input() {
  local answer
  printf '%s\n' "$*" >"$INPUT_CMD"
  read -r answer <"$INPUT_ACK"
  [ "$answer" = ok ] || { echo "input: $* -> $answer"; return 1; }
}
move() { input move "$@"; }
click() { input click "$@"; }
scroll() { input scroll "$@"; }
key() { input key "$@"; }
typetext() { input type "$@"; }

# Logical rectangle "x y w h" of the first layer surface with this namespace.
layer_rect() {
  "$HYPRCTL" -j layers | "$JQ" -r --arg ns "$1" '[.[].levels[][] | select(.namespace==$ns)][0] | select(.) | "\(.x) \(.y) \(.w) \(.h)"'
}

# Record a check: check "description" command...
check() {
  local what=$1
  shift
  if "$@"; then echo "PASS $what" | tee -a "$OUT/results.txt"
  else echo "FAIL $what" | tee -a "$OUT/results.txt"; fi
}

wait_for() {
  local tries=$1 i
  shift
  for i in $(seq "$tries"); do "$@" && return 0; sleep 0.2; done
  return 1
}

# Memory sample of a process, read from /proc only (the process is not woken):
# mem_sample PID LABEL -> one "mem" line (KiB; vram and gtt summed over the
# distinct DRM clients of the process; ctxsw = context switches of all threads).
mem_sample() {
  local pid=$1 label=$2 rss hwm threads pss anon filep shmem dirty vram gtt sw
  rss=$(awk '/^VmRSS:/ {print $2}' "/proc/$pid/status")
  hwm=$(awk '/^VmHWM:/ {print $2}' "/proc/$pid/status")
  threads=$(awk '/^Threads:/ {print $2}' "/proc/$pid/status")
  read -r pss anon filep shmem dirty < <(awk '/^Pss:/ {p=$2} /^Pss_Anon:/ {a=$2} /^Pss_File:/ {f=$2} /^Pss_Shmem:/ {s=$2} /^Private_Dirty:/ {d=$2} END {print p, a, f, s, d}' "/proc/$pid/smaps_rollup")
  read -r vram gtt < <(for f in /proc/"$pid"/fdinfo/*; do awk '/^drm-client-id:/ {id=$2} /^drm-memory-vram:/ {v=$2} /^drm-memory-gtt:/ {g=$2} END {if (id != "") print id, v + 0, g + 0}' "$f" 2>/dev/null; done | sort -u -k1,1 | awk '{v += $2; g += $3} END {print v + 0, g + 0}')
  sw=$(cat /proc/"$pid"/task/*/status 2>/dev/null | awk '/ctxt_switches/ {s += $2} END {print s + 0}')
  echo "mem $label pid=$pid rss_kib=$rss pss_kib=$pss pss_anon_kib=$anon pss_file_kib=$filep pss_shmem_kib=$shmem private_dirty_kib=$dirty hwm_kib=$hwm threads=$threads vram_kib=$vram gtt_kib=$gtt ctxsw=$sw"
}

# Largest PSS mappings of a process: mem_top PID [N]
mem_top() {
  awk '/^[0-9a-f]+-[0-9a-f]+ / {name = (NF >= 6 ? $6 : "[anon]")} /^Pss:/ {pss[name] += $2} END {for (n in pss) if (pss[n] > 0) print pss[n], n}' "/proc/$1/smaps" | sort -rn | head -"${2:-15}"
}
