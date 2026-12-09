#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Build and package upstream liuguang (https://github.com/suluoMISS/liuguang, main branch)
# for Calico's liuguang plugin (daemon + CLI: -Dgui=false -Doptimize=ReleaseFast).
#
# Usage:
#   package-liuguang.sh --mode deb-tar --src <liuguang_dir> --out <dist_dir>
#   package-liuguang.sh --mode arch    --src <liuguang_dir> --out <dist_dir>
set -euo pipefail

MODE=""
SRC=""
OUT_DIR=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --mode) MODE="${2:?}"; shift 2 ;;
    --src)  SRC="${2:?}"; shift 2 ;;
    --out)  OUT_DIR="${2:?}"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

[ -n "$MODE" ] && [ -n "$SRC" ] && [ -n "$OUT_DIR" ] || {
  echo "usage: package-liuguang.sh --mode <deb-tar|arch> --src <dir> --out <dir>" >&2
  exit 1
}

SRC="$(cd "$SRC" && pwd)"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
# Portable CPU baseline: zig defaults to the build host CPU (AVX-512 on CI runners).
ZIG_CPU="${ZIG_CPU:-x86_64_v2}"
CHECK_CPU="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check-cpu-baseline.sh"

BASE_VER="$(sed -n 's/.*\.version = "\([^"]*\)".*/\1/p' "$SRC/build.zig.zon" | head -n 1)"
SHORT_SHA="$(git -C "$SRC" rev-parse --short HEAD)"
REV_COUNT="$(git -C "$SRC" rev-list --count HEAD)"
PKG_VER="${BASE_VER}+git.${SHORT_SHA}"
ARCH_VER="${BASE_VER}.r${REV_COUNT}.g${SHORT_SHA}"

echo "==> Packaging upstream liuguang main (${SHORT_SHA}, base=${BASE_VER}, mode=${MODE})"

if [ "$MODE" = "deb-tar" ]; then
  chmod -R a+rX "$SRC"
  WORK="$(mktemp -d /tmp/liuguang-pkg-XXXXXX)"
  trap 'rm -rf "$WORK"' EXIT
  STAGE="$WORK/stage"
  mkdir -p "$STAGE"

  (
    cd "$SRC"
    export LIUGUANG_WAYLAND_PROTOCOLS="${LIUGUANG_WAYLAND_PROTOCOLS:-${CALICO_WAYLAND_PROTOCOLS:?}}"
    export LIUGUANG_WLR_PROTOCOLS="${LIUGUANG_WLR_PROTOCOLS:-${CALICO_WLR_PROTOCOLS:?}}"
    export LIUGUANG_VULKAN_INCLUDE="${LIUGUANG_VULKAN_INCLUDE:-/usr/include}"
    zig build -Dgui=false -Doptimize=ReleaseFast -Dcpu="$ZIG_CPU" --prefix "$STAGE"
  )
  bash "$CHECK_CPU" "$STAGE/bin/liuguang" "$STAGE/bin/liuguangctl"

  # Stage docs, systemd units, config template matching upstream packaging
  sed 's|/usr/local/bin/liuguang|/usr/bin/liuguang|g' "$SRC/packaging/liuguang.service" \
    | install -Dm644 /dev/stdin "$STAGE/lib/systemd/system/liuguang.service"
  install -Dm644 "$SRC/packaging/liuguang-user.service" "$STAGE/lib/systemd/user/liuguang.service"
  install -Dm644 "$SRC/packaging/liuguang.sysusers" "$STAGE/lib/sysusers.d/liuguang.conf"
  install -Dm644 "$SRC/packaging/liuguang.tmpfiles" "$STAGE/lib/tmpfiles.d/liuguang.conf"
  install -d "$STAGE/lib/systemd/system-preset"
  printf 'disable liuguang.service\n' > "$STAGE/lib/systemd/system-preset/90-liuguang.preset"
  install -Dm644 "$SRC/config/example.toml" "$STAGE/etc/liuguang/config.toml"
  install -Dm644 "$SRC/LICENSE" "$STAGE/share/licenses/liuguang/LICENSE"
  install -Dm644 "$SRC/README.md" "$STAGE/share/doc/liuguang/README.md"
  for doc in "$SRC/docs/"*.md; do
    [ -f "$doc" ] && install -Dm644 "$doc" "$STAGE/share/doc/liuguang/$(basename "$doc")"
  done
  for scr in "$SRC/scripts/install.sh" "$SRC/scripts/install-user-session.sh"; do
    [ -f "$scr" ] && install -Dm755 "$scr" "$STAGE/share/doc/liuguang/$(basename "$scr")"
  done

  # Generic Linux tarball
  tar -C "$STAGE" -czf "$OUT_DIR/liuguang-${PKG_VER}-x86_64-linux.tar.gz" bin share etc lib

  # Debian/Ubuntu .deb
  DEB_ROOT="$WORK/deb"
  mkdir -p "$DEB_ROOT/DEBIAN" "$DEB_ROOT/usr" "$DEB_ROOT/etc" "$DEB_ROOT/lib"
  cp -a "$STAGE/bin" "$STAGE/share" "$DEB_ROOT/usr/"
  cp -a "$STAGE/etc/." "$DEB_ROOT/etc/"
  cp -a "$STAGE/lib/." "$DEB_ROOT/lib/"

  mkdir -p "$WORK/shlib/debian"
  cat > "$WORK/shlib/debian/control" <<'EOF'
Source: liuguang
Section: x11
Priority: optional
Maintainer: Calico contributors <noreply@github.com>

Package: liuguang
Architecture: amd64
Description: Zero-copy Wayland/DRM live wallpaper engine
EOF
  SHLIBS_DEP="$(
    cd "$WORK/shlib"
    dpkg-shlibdeps -O "$DEB_ROOT/usr/bin/liuguang" "$DEB_ROOT/usr/bin/liuguangctl" \
      | sed -n 's/^shlibs:Depends=//p'
  )"
  # liuguang dlopens libavcodec/libavformat/libavutil/libswscale/libva/libdrm/libvulkan at runtime
  DEB_DEPENDS="${SHLIBS_DEP}, libvulkan1, libva2, libdrm2, libavcodec62 | libavcodec61 | libavcodec60 | libavcodec-extra, libavformat62 | libavformat61 | libavformat60, libavutil60 | libavutil59 | libavutil58, libswscale9 | libswscale8 | libswscale7"

  cat > "$DEB_ROOT/DEBIAN/control" <<EOF
Package: liuguang
Version: ${PKG_VER}-1
Architecture: amd64
Section: x11
Priority: optional
Maintainer: Calico contributors <noreply@github.com>
Homepage: https://github.com/suluoMISS/liuguang
Installed-Size: $(du -sk --exclude="$DEB_ROOT/DEBIAN" "$DEB_ROOT" | cut -f1)
Provides: liuguangctl
Depends: ${DEB_DEPENDS}
Description: Zero-copy Wayland & DRM/KMS live wallpaper engine (upstream main ${SHORT_SHA})
 Built from https://github.com/suluoMISS/liuguang (main @ ${SHORT_SHA}) for Calico.
EOF
  printf '/etc/liuguang/config.toml\n' > "$DEB_ROOT/DEBIAN/conffiles"

  dpkg-deb --build --root-owner-group "$DEB_ROOT" \
    "$OUT_DIR/liuguang_${PKG_VER}-1_amd64.deb"

elif [ "$MODE" = "arch" ]; then
  chmod -R a+rX "$SRC"
  WORK="$(mktemp -d /tmp/liuguang-arch-XXXXXX)"
  trap 'rm -rf "$WORK"' EXIT

  if ! id -u builder >/dev/null 2>&1; then
    useradd -m -G wheel builder
    echo 'builder ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/builder
  fi

  cp -a "$SRC/packaging/arch/." "$WORK/"
  # Rewrite upstream PKGBUILD for CI container build: override pkgver & cache dir
  sed -E -i \
    -e "s|^pkgver=.*|pkgver=${ARCH_VER}|" \
    -e "s|^_srcroot=.*|_srcroot='${SRC}'|" \
    -e "s|cd \"\\\$_srcroot\"|cd '${SRC}'|" \
    "$WORK/PKGBUILD"

  # Ensure LIUGUANG_* protocol env vars are available to zig build inside PKGBUILD
  if ! grep -q "LIUGUANG_WAYLAND_PROTOCOLS" "$WORK/PKGBUILD"; then
    sed -i "s|ZIG_GLOBAL_CACHE_DIR=|LIUGUANG_WAYLAND_PROTOCOLS='${LIUGUANG_WAYLAND_PROTOCOLS:-${CALICO_WAYLAND_PROTOCOLS}}' LIUGUANG_WLR_PROTOCOLS='${LIUGUANG_WLR_PROTOCOLS:-${CALICO_WLR_PROTOCOLS}}' LIUGUANG_VULKAN_INCLUDE=/usr/include ZIG_GLOBAL_CACHE_DIR=|" "$WORK/PKGBUILD"
  fi

  sed -i "s|-Doptimize=ReleaseFast|-Doptimize=ReleaseFast -Dcpu=${ZIG_CPU}|" "$WORK/PKGBUILD"
  grep -q -- "-Dcpu=${ZIG_CPU}" "$WORK/PKGBUILD" \
    || { echo "upstream liuguang PKGBUILD has no -Doptimize=ReleaseFast to pin the CPU on" >&2; exit 1; }
  chown -R builder:builder "$WORK"
  su - builder -c "cd '$WORK' && PATH='$PATH' makepkg -f --noconfirm --nodeps"
  for f in "$WORK"/*.pkg.tar.zst; do
    mkdir -p "$WORK/chk" && tar --zstd -xf "$f" -C "$WORK/chk" usr/bin
  done
  bash "$CHECK_CPU" "$WORK"/chk/usr/bin/*
  cp -v "$WORK"/*.pkg.tar.zst "$OUT_DIR/"
else
  echo "Unknown mode: $MODE" >&2
  exit 1
fi
