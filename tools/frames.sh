#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Speed gate analysis (design 4.9, F1-F5) of a calico-shell trace file.
# Usage: frames.sh TRACE [BUDGET_MS [REFRESH_MS]]
#   BUDGET_MS default 4.12. REFRESH_MS: the refresh interval to use when the
#   compositor reports refresh 0 in wp_presentation feedback (the nested,
#   headless Hyprland does); default: the median presentation interval.
# Input lines (shell/src/core/trace.zig):
#   frame t=NS seq=N bar=I cpu_ns=N gpu_ns=N damage_px=N full_px=N inst=N draws=N input_ns=N case=NAME
#   present seq=N bar=I t=NS refresh_ns=N flags=N
#   discard seq=N bar=I
# Per case (start, tick, hover, anim, resize, cold = first hover or animation
# frame after the idle trim):
#   F1  p99 and worst of cpu+gpu per frame <= BUDGET_MS
#   F2  dropped frames = 0: for two frames in a row on one bar, where the
#       second frame started less than one refresh after the first was
#       presented (a continuous animation), the presentation interval must be
#       <= 1.5 x refresh; a discarded frame is also a drop
#   F3  input to presentation <= BUDGET_MS + one refresh (frames with input_ns)
#   F4  damage: mean and largest share of the surface
#   F5  median presentation interval of continuous pairs (expected: refresh)
set -euo pipefail
trace=$1
budget=${2:-4.12}
fallback_ms=${3:-0}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
awk -v dir="$tmp" -v fallback="$fallback_ms" '
function kv(s,   n, i, p, a) { delete f; n = split(s, a, " "); for (i = 2; i <= n; i++) { p = index(a[i], "="); if (p) f[substr(a[i], 1, p - 1)] = substr(a[i], p + 1) } }
$1 == "frame" { kv($0); s = f["seq"]; fcase[s] = f["case"]; fbar[s] = f["bar"]; ft[s] = f["t"]; cpu[s] = f["cpu_ns"]; gpu[s] = f["gpu_ns"]; dmg[s] = f["damage_px"]; full[s] = f["full_px"]; inp[s] = f["input_ns"]; order[++n] = s }
$1 == "present" { kv($0); pt[f["seq"]] = f["t"]; rf[f["seq"]] = f["refresh_ns"] }
$1 == "discard" { kv($0); disc[f["seq"]] = 1 }
END {
  for (i = 1; i <= n; i++) {
    s = order[i]; c = fcase[s]; cases[c] = 1; frames[c]++
    print (cpu[s] + gpu[s]) / 1000 > (dir "/" c ".sum")
    print cpu[s] / 1000 > (dir "/" c ".cpu")
    print gpu[s] / 1000 > (dir "/" c ".gpu")
    share = (full[s] > 0) ? dmg[s] / full[s] : 0; dsum[c] += share; if (share > dmax[c]) dmax[c] = share
    if (disc[s]) drops[c]++
    if (inp[s] > 0 && (s in pt)) { print (pt[s] - inp[s]) / 1e6 > (dir "/" c ".lat") }
    b = fbar[s]
    if ((b in last) && (last[b] in pt) && (s in pt) && fcase[last[b]] == c) {
      p = last[b]; r = rf[s] + 0; if (r == 0) r = fallback * 1e6
      if (r > 0 && ft[s] - pt[p] < r) {
        pairs[c]++; d = pt[s] - pt[p]
        print d / 1e6 > (dir "/" c ".int")
        if (d > 1.5 * r) drops[c]++
      }
    }
    last[b] = s; if (rf[s] > 0) refresh = rf[s]; else if (refresh == 0) refresh = fallback * 1e6
  }
  for (c in cases) printf "%s %d %d %d %.6f %.6f %d\n", c, frames[c], pairs[c] + 0, drops[c] + 0, dsum[c] / frames[c], dmax[c] + 0, refresh + 0 > (dir "/cases")
}' "$trace"
pct() { # pct FILE P -> value at percentile P (nearest rank), or "-"
  [ -s "$1" ] || { echo "-"; return; }
  sort -g "$1" | awk -v p="$2" '{ v[NR] = $1 } END { i = int(NR * p / 100 + 0.999999); if (i < 1) i = 1; if (i > NR) i = NR; printf "%.3f", v[i] }'
}
fail=0
[ -s "$tmp/cases" ] || { echo "frames: no frames in $trace"; exit 1; }
while read -r c frames pairs drops dmean dmax refresh; do
  r_ms=$(awk -v r="$refresh" 'BEGIN { printf "%.3f", r / 1e6 }')
  p99=$(pct "$tmp/$c.sum" 99); worst=$(pct "$tmp/$c.sum" 100)
  f2=$([ "$drops" = 0 ] && echo PASS || echo FAIL)
  lat=$(pct "$tmp/$c.lat" 100)
  if [ "$lat" = "-" ]; then f3="n/a"; else f3=$(awk -v a="$lat" -v b="$budget" -v r="$r_ms" 'BEGIN { print (a + 0 <= b + r) ? "PASS" : "FAIL" }'); fi
  med=$(pct "$tmp/$c.int" 50)
  if [ "$med" = "-" ]; then f5="n/a"; else f5=$(awk -v a="$med" -v r="$r_ms" 'BEGIN { d = a - r; if (d < 0) d = -d; print (d <= 0.1 * r) ? "PASS" : "FAIL" }'); fi
  printf 'case=%s frames=%d cpu_us p50=%s p99=%s max=%s gpu_us p50=%s p99=%s max=%s cpu+gpu_ms p50=%s p99=%s max=%s F1=%s | pairs=%d drops=%d F2=%s | input_to_present_ms p50=%s max=%s F3=%s | damage mean=%.1f%% max=%.1f%% | interval_ms median=%s refresh_ms=%s F5=%s\n' \
    "$c" "$frames" \
    "$(pct "$tmp/$c.cpu" 50)" "$(pct "$tmp/$c.cpu" 99)" "$(pct "$tmp/$c.cpu" 100)" \
    "$(pct "$tmp/$c.gpu" 50)" "$(pct "$tmp/$c.gpu" 99)" "$(pct "$tmp/$c.gpu" 100)" \
    "$(awk -v v="$(pct "$tmp/$c.sum" 50)" 'BEGIN { printf "%.3f", v / 1000 }')" \
    "$(awk -v v="$p99" 'BEGIN { printf "%.3f", v / 1000 }')" "$(awk -v v="$worst" 'BEGIN { printf "%.3f", v / 1000 }')" \
    "$(awk -v v="$p99" -v b="$budget" 'BEGIN { print (v / 1000 <= b) ? "PASS" : "FAIL" }')" \
    "$pairs" "$drops" "$f2" "$(pct "$tmp/$c.lat" 50)" "$lat" "$f3" \
    "$(awk -v v="$dmean" 'BEGIN { print v * 100 }')" "$(awk -v v="$dmax" 'BEGIN { print v * 100 }')" "$med" "$r_ms" "$f5"
done < <(sort "$tmp/cases")
