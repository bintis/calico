#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Build wayland-scanner (only the scanner, no libraries) into /usr/local on
# Ubuntu 24.04, whose 1.22 scanner rejects attributes of current protocol XML
# (deprecated-since, frozen). zig build fails a scanner step on any stderr.
set -euo pipefail

VER="${WAYLAND_SCANNER_VERSION:-1.26.0}"
WORK="$(mktemp -d /tmp/wayland-scanner-XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

curl -fsSL "https://gitlab.freedesktop.org/wayland/wayland/-/releases/${VER}/downloads/wayland-${VER}.tar.xz" \
  | tar -xJ -C "$WORK"
meson setup "$WORK/build" "$WORK/wayland-${VER}" \
  --prefix=/usr/local \
  --buildtype=release \
  -Dlibraries=false \
  -Dscanner=true \
  -Dtests=false \
  -Ddocumentation=false \
  -Ddtd_validation=false
ninja -C "$WORK/build"
sudo ninja -C "$WORK/build" install

hash -r
command -v wayland-scanner
wayland-scanner --version
