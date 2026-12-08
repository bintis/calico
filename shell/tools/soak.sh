#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Black-box soak test of calico-shell in the sandboxed headless session
# (tools/harness.sh: bwrap, headless sway, nested Hyprland). A workload loop
# opens and closes every surface many times. A sampler records the memory of
# the shell every SOAK_SAMPLE_S seconds.
# Usage: shell/tools/soak.sh <calico-shell binary> <output directory>
# Settings (environment):
#   SOAK_MIN          test length in minutes (default 65)
#   SOAK_SAMPLE_S     sample interval in seconds (default 15)
#   SOAK_WARMUP_MIN   minutes before the trend window starts (default 5)
#   SOAK_PSS_KIB      PSS limit (default 15625 = 16 000 000 bytes)
#   SOAK_RSS_KIB      RSS limit (default 16384 = 16 MiB)
#   SOAK_VRAM_KIB     VRAM limit (default 262144 = 256 MiB)
# Results: <out>/samples.csv, <out>/summary.txt, <out>/results.txt
# The memory counts all processes of the shell: the shell and its children
# that run the same binary. VRAM and GTT come from the DRM fdinfo of each
# client (counted once per drm-client-id).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

# Sum of the memory of PID and its descendants: pss rss anon vram gtt threads fds.
tree_mem() {
  local root=$1 p pids=("$1") changed=1 ppid
  while [ $changed = 1 ]; do
    changed=0
    for p in /proc/[0-9]*; do
      p=${p#/proc/}
      [[ " ${pids[*]} " == *" $p "* ]] && continue
      ppid=$(awk '{print $4}' "/proc/$p/stat" 2>/dev/null) || continue
      [[ " ${pids[*]} " == *" $ppid "* ]] || continue
      [ "$(readlink "/proc/$p/exe" 2>/dev/null)" = "$(readlink "/proc/$root/exe")" ] || continue
      pids+=("$p"); changed=1
    done
  done
  local pss=0 rss=0 anon=0 thr=0 fds=0 a b c t
  for p in "${pids[@]}"; do
    read -r a b c < <(awk '/^Pss:/ {p=$2} /^Rss:/ {r=$2} /^Pss_Anon:/ {n=$2} END {print p+0, r+0, n+0}' "/proc/$p/smaps_rollup" 2>/dev/null)
    t=$(awk '/^Threads:/ {print $2}' "/proc/$p/status" 2>/dev/null)
    pss=$((pss + ${a:-0})); rss=$((rss + ${b:-0})); anon=$((anon + ${c:-0})); thr=$((thr + ${t:-0}))
    fds=$((fds + $(ls "/proc/$p/fd" 2>/dev/null | wc -l)))
  done
  local vg
  vg=$(for p in "${pids[@]}"; do for f in /proc/"$p"/fdinfo/*; do awk '/^drm-client-id:/ {id=$2} /^drm-memory-vram:/ {v=$2} /^drm-memory-gtt:/ {g=$2} END {if (id != "") print id, v + 0, g + 0}' "$f" 2>/dev/null; done; done | sort -u -k1,1 | awk '{v += $2; g += $3} END {print v + 0, g + 0}')
  echo "$pss $rss $anon $vg $thr $fds"
}

sampler() {
  local pid=$1 start=$2 now
  echo "t_s,pss_kib,rss_kib,pss_anon_kib,vram_kib,gtt_kib,threads,fds" >"$OUT/samples.csv"
  while kill -0 "$pid" 2>/dev/null; do
    now=$(date +%s)
    read -r pss rss anon vram gtt thr fds < <(tree_mem "$pid")
    echo "$((now - start)),$pss,$rss,$anon,$vram,$gtt,$thr,$fds" >>"$OUT/samples.csv"
    sleep "${SOAK_SAMPLE_S:-15}"
  done
}

# One workload cycle: every surface opens and closes.
cycle() {
  local n=$1 p
  for p in center media weather volume network notifications power; do
    "$BIN" popup "$p" >/dev/null 2>&1; sleep 0.6
  done
  "$BIN" popup none >/dev/null 2>&1; sleep 0.3
  "$BIN" launcher open >/dev/null 2>&1; sleep 0.5
  typetext "term"; sleep 0.4; key BackSpace; key BackSpace; sleep 0.2
  "$BIN" launcher view list >/dev/null 2>&1; sleep 0.3
  "$BIN" launcher view grid >/dev/null 2>&1; sleep 0.3
  "$BIN" launcher close >/dev/null 2>&1; sleep 0.3
  "$BIN" clipboard open >/dev/null 2>&1; sleep 0.5
  "$BIN" clipboard close >/dev/null 2>&1; sleep 0.2
  "$BIN" notify "soak $n" "cycle $n of the soak test" soak >/dev/null 2>&1; sleep 0.3
  "$BIN" volume up >/dev/null 2>&1; sleep 0.2
  "$BIN" volume down >/dev/null 2>&1; sleep 0.3
  "$BIN" switcher open >/dev/null 2>&1; sleep 0.5
  "$BIN" switcher close >/dev/null 2>&1; sleep 0.2
  "$BIN" edit open >/dev/null 2>&1; sleep 0.6
  "$BIN" edit close >/dev/null 2>&1; sleep 0.3
  if [ $((n % 3)) = 0 ]; then
    "$BIN" desktop size large >/dev/null 2>&1; sleep 0.4
    "$BIN" desktop size medium >/dev/null 2>&1; sleep 0.3
  fi
  if [ $((n % 5)) = 0 ]; then
    "$BIN" wallpaper next >/dev/null 2>&1; sleep 1.2
  fi
  # Pointer over the bar, the desktop and the dock.
  move 40 10; sleep 0.1; move 600 400; sleep 0.1; move "$((LAYOUT_W / 2))" "$((LAYOUT_H - 20))"; sleep 0.2
  "$BIN" notify dismiss >/dev/null 2>&1
  "$BIN" trim >/dev/null 2>&1 || true
}

soak_main() {
  session_start || return 1
  local minutes=${SOAK_MIN:-65} start pid n=0 end
  spawn "$BIN" --exit-after $(((minutes + 3) * 60000)) >"$OUT/shell.log" 2>&1
  pid=$!
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; tail -20 "$OUT/shell.log"; return 1; }
  sleep 2
  start=$(date +%s)
  sampler "$pid" "$start" &
  local spid=$!
  end=$((start + minutes * 60))
  while [ "$(date +%s)" -lt "$end" ] && kill -0 "$pid" 2>/dev/null; do
    n=$((n + 1)); cycle "$n"
    [ $((n % 20)) = 0 ] && echo "cycle $n at $(( $(date +%s) - start )) s"
  done
  check "shell alive after $n cycles" kill -0 "$pid"
  if [ -n "${SOAK_PROBE:-}" ]; then
    "$BIN" report >"$OUT/probe-report.txt" 2>&1
    "$BIN" perf >"$OUT/probe-perf.txt" 2>&1
    "$BIN" state >"$OUT/probe-state.txt" 2>&1
    mem_top "$pid" 30 >"$OUT/probe-top.txt"
    cat "/proc/$pid/smaps_rollup" >"$OUT/probe-rollup.txt"
    for f in /proc/"$pid"/fdinfo/*; do grep -q drm-client-id "$f" 2>/dev/null && { echo "== $f"; grep -E "^drm-" "$f"; }; done >"$OUT/probe-drm.txt"
  fi
  "$BIN" report >"$OUT/report.txt" 2>&1
  kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
  "$BIN" quit >/dev/null 2>&1
  wait "$pid"; echo "shell exit $?"
  echo "cycles=$n" >"$OUT/cycles.txt"
}

summarize() {
  awk -F, -v warm=$(( ${SOAK_WARMUP_MIN:-5} * 60 )) -v lp="${SOAK_PSS_KIB:-15625}" -v lr="${SOAK_RSS_KIB:-16384}" -v lv="${SOAK_VRAM_KIB:-262144}" '
    NR == 1 { next }
    { n++; t[n] = $1; for (i = 2; i <= 6; i++) { v = $i + 0; if (n == 1 || v > mx[i]) mx[i] = v; if (n == 1 || v < mn[i]) mn[i] = v; sum[i] += v } }
    $1 >= warm { m++; sx += $1; sp += $2; sv += $5; sxx += $1 * $1; sxp += $1 * $2; sxv += $1 * $5 }
    END {
      if (n == 0) { print "no samples"; exit 1 }
      dur = t[n] / 60
      printf "duration_min=%.1f samples=%d\n", dur, n
      split("x pss rss pss_anon vram gtt", name, " ")
      for (i = 2; i <= 6; i++) printf "%s_kib min=%d avg=%d max=%d\n", name[i], mn[i], sum[i] / n, mx[i]
      if (m > 2) {
        d = m * sxx - sx * sx
        bp = (m * sxp - sx * sp) / d * 3600; bv = (m * sxv - sx * sv) / d * 3600
        printf "trend_after_warmup pss_kib_per_hour=%.1f vram_kib_per_hour=%.1f\n", bp, bv
      }
      ok = (mx[2] <= lp && mx[3] <= lr && mx[5] <= lv && dur >= 60)
      printf "limits pss<=%d rss<=%d vram<=%d duration>=60min\n", lp, lr, lv
      printf "RESULT %s\n", ok ? "PASS" : "FAIL"
    }' "$OUT/samples.csv"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rsk}
harness_base_init "$1" "$2" || exit 1
mkdir -p "$OUT/config/cosmic/com.system76.CosmicBackground/v1"
printf '(\n    output: "all",\n    source: Path("/run/current-system/sw/share/backgrounds/cosmic"),\n    filter_by_theme: true,\n    rotation_frequency: 300,\n    filter_method: Lanczos,\n    scaling_mode: Zoom,\n    sampling_method: Alphanumeric,\n)' >"$OUT/config/cosmic/com.system76.CosmicBackground/v1/all"
export SOAK_MIN=${SOAK_MIN:-65} SOAK_SAMPLE_S=${SOAK_SAMPLE_S:-15}
HARNESS_VARS="SOAK_MIN SOAK_SAMPLE_S SOAK_PROBE" harness_exec $(( (SOAK_MIN + 6) * 60 )) soak_main 2>&1 | tee "$OUT/run.log"
summarize | tee "$OUT/summary.txt"
grep -q "RESULT PASS" "$OUT/summary.txt"
