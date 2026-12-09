#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Build and install static plutovg + plutosvg into /usr/local on Ubuntu
# (libplutosvg-dev is absent from the Ubuntu apt repositories, and static
# linking ensures generated .deb / .tar.gz artifacts have no missing .so dep).
set -euo pipefail

CC_CPU="${CC_CPU:-x86-64-v2}"
WORK="$(mktemp -d /tmp/plutosvg-build-XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

git clone --depth 1 --branch v1.3.2 https://github.com/sammycage/plutovg.git "$WORK/plutovg" \
  || git clone --depth 1 https://github.com/sammycage/plutovg.git "$WORK/plutovg"
cmake -S "$WORK/plutovg" -B "$WORK/plutovg/build" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_FLAGS="-march=${CC_CPU}" \
  -DCMAKE_INSTALL_PREFIX=/usr/local \
  -DCMAKE_INSTALL_LIBDIR=lib \
  -DBUILD_SHARED_LIBS=OFF \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
cmake --build "$WORK/plutovg/build"
sudo cmake --install "$WORK/plutovg/build"

git clone --depth 1 --branch v0.0.7 https://github.com/sammycage/plutosvg.git "$WORK/plutosvg" \
  || git clone --depth 1 https://github.com/sammycage/plutosvg.git "$WORK/plutosvg"
PKG_CONFIG_PATH="/usr/local/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}" \
cmake -S "$WORK/plutosvg" -B "$WORK/plutosvg/build" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_FLAGS="-march=${CC_CPU}" \
  -DCMAKE_INSTALL_PREFIX=/usr/local \
  -DCMAKE_INSTALL_LIBDIR=lib \
  -DBUILD_SHARED_LIBS=OFF \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DPLUTOSVG_ENABLE_FREETYPE=ON
cmake --build "$WORK/plutosvg/build"
sudo cmake --install "$WORK/plutosvg/build"

sudo ldconfig
PKG_CONFIG_PATH="/usr/local/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}" \
  pkg-config --cflags --libs plutosvg
