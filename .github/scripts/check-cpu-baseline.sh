#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Fail if a released binary uses instructions above the x86-64-v2 baseline
# (AVX/AVX2 ymm or AVX-512 zmm registers): a package built for the CI host CPU
# dies with SIGILL on older user machines.
#
# libjpeg-turbo's SIMD (functions jsimd_*) picks AVX2 at run time only when the
# CPU has it, so those functions are skipped. Without symbols every function
# counts: a stripped binary can only fail closed.
# Usage: check-cpu-baseline.sh <binary>...
set -euo pipefail

[ "$#" -gt 0 ] || { echo "usage: check-cpu-baseline.sh <binary>..." >&2; exit 2; }

bad=0
for bin in "$@"; do
  if ! objdump -d --no-show-raw-insn "$bin" >/dev/null 2>&1; then
    echo "::error::$(basename "$bin"): objdump cannot read the file (not an ELF binary?)" >&2
    bad=1
    continue
  fi
  read -r zmm ymm < <(
    objdump -d --no-show-raw-insn "$bin" | awk '
      /^[0-9a-f]+ <[^>]+>:$/ { skip = ($2 ~ /^<jsimd_/) ; next }
      skip { next }
      /%zmm/ { z++ }
      /%ymm/ { y++ }
      END { print z + 0, y + 0 }'
  )
  echo "$(basename "$bin"): zmm=${zmm} ymm=${ymm} (outside runtime-dispatched jsimd_*)"
  if [ "$zmm" -ne 0 ] || [ "$ymm" -ne 0 ]; then
    echo "::error::$(basename "$bin") uses AVX/AVX-512 instructions; build it with -Dcpu=x86_64_v2" >&2
    echo "Functions with the most ymm/zmm instructions:" >&2
    objdump -d --no-show-raw-insn "$bin" | awk '
      /^[0-9a-f]+ <[^>]+>:$/ { fn = $2; next }
      /%[yz]mm/ { n[fn]++ }
      END { for (f in n) print n[f], f }' | sort -rn | head -25 >&2
    bad=1
  fi
done
exit "$bad"
