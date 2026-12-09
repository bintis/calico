#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Build Arch Linux .pkg.tar.zst packages inside an archlinux:latest container:
#   - calico-shell (main shell + calicoctl + bundled liuguang plugin + drivers)
#   - calico-fcitx5-grid
#   - calico-hypr-ime-cursor
#   - calico-login1-shim
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

VERSION="${VERSION:-$(sed -n 's/.*\.version = "\([^"]*\)".*/\1/p' shell/build.zig.zon | head -n 1)}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
# Portable CPU baseline: zig defaults to the build host CPU (AVX-512 on CI runners).
ZIG_CPU="${ZIG_CPU:-x86_64_v2}"
mkdir -p "$OUT_DIR"

WORK="$(mktemp -d /tmp/calico-arch-XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
# mktemp makes it 0700 root: the non-root makepkg user must be able to enter it.
chmod 755 "$WORK"

# Ensure non-root builder user exists for makepkg
if ! id -u builder >/dev/null 2>&1; then
  useradd -m -G wheel builder
  echo 'builder ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/builder
fi

build_pkg() {
  local name="$1"
  local pkgdir="$WORK/$name"
  chown -R builder:builder "$pkgdir"
  su - builder -c "cd '$pkgdir' && PATH='$PATH' makepkg -f --noconfirm"
  cp -v "$pkgdir"/*.pkg.tar.zst "$OUT_DIR/"
}

# 1. calico-shell
mkdir -p "$WORK/calico-shell"
cat > "$WORK/calico-shell/PKGBUILD" <<EOF
# Maintainer: Calico contributors <noreply@github.com>
pkgname=calico-shell
pkgver=${VERSION}
pkgrel=1
pkgdesc='Lightweight frosted-glass pure-Wayland desktop shell on Zig + Vulkan'
arch=('x86_64')
url='https://github.com/bintis/calico'
license=('LicenseRef-Calico')
options=('!debug' '!lto')
depends=(
  'wayland'
  'vulkan-icd-loader'
  'freetype2'
  'harfbuzz'
  'fontconfig'
  'libxkbcommon'
  'libpng'
  'libjpeg-turbo'
  'libwebp'
  'pam'
)
optdepends=(
  'liuguang: live dynamic video wallpaper backend'
  'fcitx5: Kimpanel IME candidate popup support'
  'calico-fcitx5-grid: Tab 3x3/5x9 nine-grid IME candidate layout'
  'calico-hypr-ime-cursor: exact native Wayland text-input-v3 caret tracking on stock Hyprland'
)

build() {
  cd '${ROOT}/shell'
  export ZIG_GLOBAL_CACHE_DIR="\$srcdir/zig-global"
  export CALICO_WAYLAND_PROTOCOLS="${CALICO_WAYLAND_PROTOCOLS}"
  export CALICO_WLR_PROTOCOLS="${CALICO_WLR_PROTOCOLS}"
  export CALICO_HYPRLAND_PROTOCOLS="${CALICO_HYPRLAND_PROTOCOLS}"
  export CALICO_COSMIC_PROTOCOLS="${CALICO_COSMIC_PROTOCOLS}"
  # Static plutovg/plutosvg from build-plutosvg.sh (AUR-only on Arch).
  export PKG_CONFIG_PATH="/usr/local/lib/pkgconfig"
  zig build \
    --cache-dir "\$srcdir/zig-cache" \
    --prefix "\$srcdir/out" \
    -Dlint=false \
    -Doptimize=ReleaseFast \
    -Dcpu=${ZIG_CPU}
  bash "${ROOT}/.github/scripts/check-cpu-baseline.sh" "\$srcdir/out/bin/calico-shell" "\$srcdir/out/bin/calicoctl"
  if readelf -d "\$srcdir/out/bin/calico-shell" | grep -q 'libpluto'; then
    echo "calico-shell links plutosvg/plutovg dynamically; users cannot install that from the Arch repos" >&2
    return 1
  fi
}

package() {
  install -Dm755 "\$srcdir/out/bin/calico-shell" "\$pkgdir/usr/bin/calico-shell"
  install -Dm755 "\$srcdir/out/bin/calicoctl" "\$pkgdir/usr/bin/calicoctl"
  install -Dm644 "${ROOT}/shell/data/com.calico.Settings.desktop" \
    "\$pkgdir/usr/share/applications/com.calico.Settings.desktop"
  install -Dm644 "${ROOT}/shell/data/calico-shell.svg" \
    "\$pkgdir/usr/share/icons/hicolor/scalable/apps/calico-shell.svg"
  install -Dm644 "${ROOT}/shell/data/calico-shell.svg" \
    "\$pkgdir/usr/share/pixmaps/calico-shell.svg"

  mkdir -p "\$pkgdir/usr/share/calico-shell/plugins"
  cp -a "\$srcdir/out/share/calico-shell/plugins/"* "\$pkgdir/usr/share/calico-shell/plugins/"
  cp -a "${ROOT}/plugins/liuguang" "\$pkgdir/usr/share/calico-shell/plugins/liuguang"
  chmod 755 "\$pkgdir/usr/share/calico-shell/plugins/liuguang/"*.sh

  install -Dm644 -t "\$pkgdir/usr/share/calico-shell/tray-icons" "${ROOT}/icons/tray/"*.svg
  install -Dm644 "${ROOT}/LICENSE" "\$pkgdir/usr/share/licenses/\$pkgname/LICENSE"
  install -Dm644 "${ROOT}/LICENSE-MIT" "\$pkgdir/usr/share/licenses/\$pkgname/LICENSE-MIT"
  install -Dm644 "${ROOT}/LICENSE-APACHE" "\$pkgdir/usr/share/licenses/\$pkgname/LICENSE-APACHE"
}
EOF
build_pkg "calico-shell"

# 2. calico-fcitx5-grid
mkdir -p "$WORK/calico-fcitx5-grid"
cat > "$WORK/calico-fcitx5-grid/PKGBUILD" <<EOF
# Maintainer: Calico contributors <noreply@github.com>
pkgname=calico-fcitx5-grid
pkgver=${VERSION}
pkgrel=1
pkgdesc='Fcitx5 addon routing Tab/grid keys to Calico Kimpanel'
arch=('x86_64')
url='https://github.com/bintis/calico'
license=('LicenseRef-Calico')
options=('!debug')
depends=('fcitx5')

build() {
  cmake -S '${ROOT}/addons/fcitx5-calico-grid' -B "\$srcdir/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr
  cmake --build "\$srcdir/build"
}

package() {
  DESTDIR="\$pkgdir" cmake --install "\$srcdir/build"
  install -Dm644 "${ROOT}/LICENSE" "\$pkgdir/usr/share/licenses/\$pkgname/LICENSE"
}
EOF
build_pkg "calico-fcitx5-grid"

# 3. calico-hypr-ime-cursor
mkdir -p "$WORK/calico-hypr-ime-cursor"
cat > "$WORK/calico-hypr-ime-cursor/PKGBUILD" <<EOF
# Maintainer: Calico contributors <noreply@github.com>
pkgname=calico-hypr-ime-cursor
pkgver=${VERSION}
pkgrel=1
pkgdesc='Hyprland plugin exporting native Wayland IME cursor coordinates over IPC'
arch=('x86_64')
url='https://github.com/bintis/calico'
license=('LicenseRef-Calico')
options=('!debug')
depends=('hyprland' 'wayland')

build() {
  cmake -S '${ROOT}/addons/hypr-ime-cursor' -B "\$srcdir/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr
  cmake --build "\$srcdir/build"
}

package() {
  DESTDIR="\$pkgdir" cmake --install "\$srcdir/build"
  install -Dm644 "${ROOT}/LICENSE" "\$pkgdir/usr/share/licenses/\$pkgname/LICENSE"
}
EOF
build_pkg "calico-hypr-ime-cursor" || echo "WARN: calico-hypr-ime-cursor failed against current Arch hyprland headers; continuing."

# 4. calico-login1-shim
mkdir -p "$WORK/calico-login1-shim"
cat > "$WORK/calico-login1-shim/PKGBUILD" <<EOF
# Maintainer: Calico contributors <noreply@github.com>
pkgname=calico-login1-shim
pkgver=${VERSION}
pkgrel=1
pkgdesc='Minimal org.freedesktop.login1 D-Bus shim for Calico on seatd/runit'
arch=('x86_64')
url='https://github.com/bintis/calico'
license=('LicenseRef-Calico')
options=('!debug')
depends=('glib2' 'pam')

build() {
  cc -O2 -Wall -Wextra \
    \$(pkg-config --cflags gio-2.0 gio-unix-2.0) \
    -o "\$srcdir/calico-login1-shim" \
    '${ROOT}/src/calico-login1-shim.c' \
    \$(pkg-config --libs gio-2.0 gio-unix-2.0) -lpam
}

package() {
  install -Dm755 "\$srcdir/calico-login1-shim" "\$pkgdir/usr/bin/calico-login1-shim"
  mkdir -p "\$pkgdir/usr/share/dbus-1/system.d"
  # Own file name: systemd ships org.freedesktop.login1.conf, and dbus reads every
  # system.d/*.conf, so a same-named file would conflict with (or replace) logind's policy.
  cat > "\$pkgdir/usr/share/dbus-1/system.d/org.calico.login1-shim.conf" <<'DBUS_EOF'
<!DOCTYPE busconfig PUBLIC
 "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <policy user="root">
    <allow own="org.freedesktop.login1"/>
    <allow own="org.calico.Login"/>
    <allow send_destination="org.freedesktop.login1"/>
    <allow receive_sender="org.freedesktop.login1"/>
  </policy>
  <policy context="default">
    <allow send_destination="org.freedesktop.login1"/>
    <allow receive_sender="org.freedesktop.login1"/>
    <allow send_destination="org.calico.Login"/>
    <allow receive_sender="org.calico.Login"/>
  </policy>
</busconfig>
DBUS_EOF
  install -Dm644 "${ROOT}/LICENSE" "\$pkgdir/usr/share/licenses/\$pkgname/LICENSE"
}
EOF
build_pkg "calico-login1-shim"

ls -lh "$OUT_DIR"
