# Memory budget of calico-shell

This document gives the memory budget of the shell, the measured numbers, and
the design choices. The text uses an ASD-STE100-style controlled language. No
formal ASD-STE100 check was done.

## Budget

The budget applies to the shell process tree during an active workload.

| Metric | Limit | Source |
|---|---|---|
| PSS | 16 000 000 bytes (15 625 KiB) | /proc/PID/smaps_rollup |
| RSS | 16 MiB (16 384 KiB) | /proc/PID/smaps_rollup |
| VRAM | 256 MiB | drm-memory-vram in /proc/PID/fdinfo |

The test display is 3840x2160 at scale 1.5.

## How to measure

1. Build a release binary: `cd shell && nix develop -c zig build -Doptimize=ReleaseFast --prefix <dir>`.
2. Run the soak test: `SOAK_MIN=5 SOAK_PROBE=1 nix develop -c shell/tools/soak.sh <dir>/bin/calico-shell <out>`.
3. Read `<out>/summary.txt`. The test samples the memory every 15 s.

The soak test runs in a private headless session. It does not touch the desktop
of the user.

## Measured numbers

All numbers come from 5-minute soak tests of release builds. The unit is KiB.

| Metric | Before | After | After, without the start sample |
|---|---|---|---|
| PSS min / avg / max | 17 688 / 19 014 / 22 095 | 9 192 / 13 125 / 17 354 | max 14 940 |
| RSS min / avg / max | 27 040 / 30 611 / 48 660 | 10 388 / 18 154 / 28 956 | max 22 016 |
| VRAM min / avg / max | 266 820 / 332 760 / 489 016 | 110 036 / 124 557 / 179 660 | max 179 660 |
| GTT avg | 48 106 | 2 648 | |

The first sample (t = 0 s) is during the start. The start decodes pictures and
compiles pipelines, so it has the highest memory.

Result: after the start, PSS and VRAM stay below the budget at every sample.

### RSS work

The second step makes RSS stay below 16 384 KiB after the start minute. The
numbers come from soak tests of release builds with the zui lane
`lane/shell-memory`. The unit is KiB. "After the start" means all samples
after the first 60 s.

| Metric | Before | After |
|---|---|---|
| RSS max after the start | 22 016 | 15 608 |
| RSS min / avg / max | 10 388 / 18 154 / 28 956 | 12 448 / 14 455 / 15 608 |
| PSS min / avg / max | 9 192 / 13 125 / 17 354 | 8 689 / 10 625 / 11 578 |
| VRAM max | 179 660 | 169 788 |

The "After" column comes from one 5-minute soak (21 samples). RSS stays below
16 384 KiB at every sample, also the first sample. A 3-minute soak with the
older zui (no lane) gave RSS max 15 508 KiB, but VRAM max 432 364 KiB. The VRAM
budget needs the zui lane.

## Design choices

### GPU memory

- The shell uses one shared zui atlas for up to 8 canvases. Pictures and glyph
  pages are not copied for each surface.
- A canvas uses FIFO and the minimum image count of the driver (3 images on
  Mesa). The old default was MAILBOX with 4 images.
- A full-screen surface (desktop, edit mode, lock, other overlays that cover the
  output) draws into 2 dmabuf export buffers. It has no separate canvas image.
  A 4K overlay uses 66 MB instead of 130 MB.
- The shell puts the render fence into the dmabuf (DMA_BUF_IOCTL_IMPORT_SYNC_FILE).
  The compositor then reads the buffer after the GPU wrote it.
- When a canvas closes, the shell drops its glyph pages and the pictures that no
  open canvas shows.
- The launcher frees its GPU buffers 400 ms after it closes. The surface stays
  for 30 s, so a new open is fast.

### CPU memory

- The binary sets `std_options.signal_stack_size = null`. glibc fills the
  thread-local block of each thread with zeros. The old 256 KiB signal stack
  cost 256 KiB in each thread.
- The shell calls FcFini after the font match. FcDefaultSubstitute loads the
  default fontconfig configuration, and FcFini frees it.
- After each burst of frames, the shell gives the pages of the mapped font
  files back to the page cache (Text.releasePages). The CJK font has 28 MB of
  glyph outlines (CFF2). A new surface rasterizes its glyphs, and this touches
  up to 6 MB of these pages.
- After a burst of frames, at most every 2 s, the shell gives the pages of
  program code (r-xp mappings) and font files back to the page cache
  (memory.trimCode). This step reads only /proc/self/maps. These mappings hold
  no private data, so the step is safe.
- The existing trim (memory.trim) still runs after 30 s without frames.
- A CJK font keeps at most 2 FreeType sizes (cjk_sizes in text.zig). A CFF
  size holds hinter data for each font dict, approximately 75 KB for Noto
  Sans CJK. Before, up to 24 sizes for each CJK face used approximately
  1.7 MB of heap. A CJK size changes only when a new glyph is rasterized.
- The icon worker keeps its result in the RAM icon cache (96 px or less,
  bounded by max_cached_icons). Before, the worker decoded the same icon
  again each time a canvas showed it after a close. A 512 px PNG then cost a
  burst of approximately 2.7 MB of heap (the file and the full pixels). A
  1-hour soak failed at one sample because of this burst.
- A PNG icon streams from its file (images.decodePngPath). The shell does
  not copy the whole file into memory. The peak is the full pixels only.
- Every trim releases only clean file pages. It reads /proc/self/pagemap and
  keeps each changed (copy-on-write) page and each page in swap. A changed
  page of a read-only mapping holds relocated data, for example the
  .fini_array of a library. If a trim drops such a page, the kernel loads
  the file page again, and the relocated values are lost. A swapped page
  does not count in "Anonymous:" in smaps, so the smaps check alone is not
  sufficient. Before this fix, `calico-shell quit` crashed (signal 11) in
  exit() after a long soak with swap in use.
- A release build compiles the shell code for size (ReleaseSmall). zui, the
  render path, stays at ReleaseFast. The smaller binary has fewer code pages.
- The text cache keeps the shaped glyph runs (key: text, weight and size). A
  steady frame then does not call HarfBuzz and does not read the font file.
  The cache starts again when it holds more than 8 192 glyphs.
- When no open font has a character, the shell asks fontconfig for one font
  (font_fallback.zig). One search takes approximately 12 ms. At most 8 such
  fonts stay open, with 2 FreeType sizes each (approximately 55 KB of heap for
  each font). The shell keeps the last 256 characters without a font, so they
  cost no second search.
- With the zui lane, all surfaces on one shared atlas use one glyph cache. A
  new surface does not rasterize a glyph again. The cache has a bound of 6
  glyph pages and 2 048 glyphs. A font change clears the cache.
- After each frame, the shell gives pages back at once in two cases. After new
  text, it gives back the pages of the fonts, HarfBuzz and FreeType. After an
  icon decode, it gives back the pages of plutovg, plutosvg, libpng, zlib and
  libm. Other code pages and the heap go at most once per second.
- The code trim also gives back the clean file pages of read-only private file
  mappings (r--p), for example the constant data of the libraries. The trim
  reads /proc/self/pagemap and releases only the pages that are present and
  file-backed. Changed (copy-on-write) pages stay.

## Limits and risks

- RSS counts shared library pages. The largest part that stays is the radv
  driver (approximately 3.8 MB) and the heap (approximately 5.7 MB). The margin
  to the RSS limit is small (see the table). New code paths that touch more
  library code can make RSS go above the limit.
- The trim after a frame costs time on the main thread. The soak log reports
  the longest trim as "trim max_us" in the state output.
- Without the zui lane (an older zui), each surface keeps its own glyph cache,
  and VRAM goes above the budget.
- A code trim makes the next frame load code pages again from the page cache.
  This adds a small time to the first frame of a burst.
- The export path needs zwp_linux_dmabuf_v1 version 3 and an ARGB8888 modifier
  from the compositor. Without them, the surface uses a swapchain.
