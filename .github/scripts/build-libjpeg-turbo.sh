#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Build and install static libjpeg-turbo 3 (TurboJPEG 3 API, tj3*) into
# /usr/local on Ubuntu, whose libturbojpeg0-dev is 2.1.5 (no tj3Init).
# Static, so the .deb / .tar.gz does not depend on the distro's 2.x library.
set -euo pipefail

VER="${LIBJPEG_TURBO_VERSION:-3.2.1}"
CC_CPU="${CC_CPU:-x86-64-v2}"
WORK="$(mktemp -d /tmp/libjpeg-turbo-XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

git clone --quiet --depth 1 --branch "$VER" https://github.com/libjpeg-turbo/libjpeg-turbo.git "$WORK/src"
cmake -S "$WORK/src" -B "$WORK/build" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_FLAGS="-march=${CC_CPU}" \
  -DCMAKE_INSTALL_PREFIX=/usr/local \
  -DCMAKE_INSTALL_LIBDIR=lib \
  -DENABLE_SHARED=OFF \
  -DENABLE_STATIC=ON \
  -DWITH_TURBOJPEG=ON \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
cmake --build "$WORK/build"
sudo cmake --install "$WORK/build"

PKG_CONFIG_PATH="/usr/local/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}" \
  pkg-config --modversion --cflags --libs libturbojpeg
