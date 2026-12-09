#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Build and package calico-shell, official plugins, and addons (Ubuntu/Debian + generic Linux).
# Expects zui in shell/deps/zui and CALICO_*_PROTOCOLS in environment.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

VERSION="${VERSION:-$(sed -n 's/.*\.version = "\([^"]*\)".*/\1/p' shell/build.zig.zon | head -n 1)}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
# Portable CPU baseline: zig defaults to the build host CPU (AVX-512 on CI runners).
ZIG_CPU="${ZIG_CPU:-x86_64_v2}"
CC_CPU="${CC_CPU:-x86-64-v2}"
mkdir -p "$OUT_DIR"

WORK="$(mktemp -d /tmp/calico-pkg-XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

STAGE="$WORK/stage"
mkdir -p "$STAGE"

echo "==> Building calico-shell & calicoctl (${VERSION})"
(
  cd "$ROOT/shell"
  # A cache directory of its own: the earlier "zig build test" step compiles
  # for the build host CPU, and the packaged binary must not reuse any object
  # of that step (x86-64-v2 baseline for the released packages).
  PKG_CONFIG_PATH="/usr/local/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}" \
    zig build -Dlint=false -Doptimize=ReleaseFast -Dcpu="$ZIG_CPU" \
      --cache-dir "$WORK/zig-cache" --prefix "$STAGE"
)
bash "$ROOT/.github/scripts/check-cpu-baseline.sh" "$STAGE/bin/calico-shell" "$STAGE/bin/calicoctl"
# plutosvg and TurboJPEG 3 are static (/usr/local): Ubuntu has none / only 2.x.
if readelf -d "$STAGE/bin/calico-shell" | grep -E "NEEDED.*(libpluto|libturbojpeg)"; then
  echo "::error::calico-shell links plutosvg or turbojpeg dynamically" >&2
  exit 1
fi

install -Dm644 "$ROOT/shell/data/com.calico.Settings.desktop" \
  "$STAGE/share/applications/com.calico.Settings.desktop"
install -Dm644 "$ROOT/shell/data/calico-shell.svg" \
  "$STAGE/share/icons/hicolor/scalable/apps/calico-shell.svg"
install -Dm644 "$ROOT/shell/data/calico-shell.svg" \
  "$STAGE/share/pixmaps/calico-shell.svg"

# Bundle default plugin: liuguang (other optional plugins are packaged separately)
mkdir -p "$STAGE/share/calico-shell/plugins"
cp -a "$ROOT/plugins/liuguang" "$STAGE/share/calico-shell/plugins/liuguang"
chmod 755 "$STAGE/share/calico-shell/plugins/liuguang/"*.sh

# Tray icon overrides
install -Dm644 -t "$STAGE/share/calico-shell/tray-icons" "$ROOT/icons/tray/"*.svg

# Licenses
install -Dm644 "$ROOT/LICENSE" "$STAGE/share/licenses/calico-shell/LICENSE"
install -Dm644 "$ROOT/LICENSE-MIT" "$STAGE/share/licenses/calico-shell/LICENSE-MIT"
install -Dm644 "$ROOT/LICENSE-APACHE" "$STAGE/share/licenses/calico-shell/LICENSE-APACHE"

echo "==> Creating generic Linux archive"
tar -C "$STAGE" -czf "$OUT_DIR/calico-shell-${VERSION}-x86_64-linux.tar.gz" bin share

echo "==> Creating Debian/Ubuntu .deb package"
DEB_ROOT="$WORK/deb-calico-shell"
mkdir -p "$DEB_ROOT/DEBIAN" "$DEB_ROOT/usr"
cp -a "$STAGE/bin" "$STAGE/share" "$DEB_ROOT/usr/"

# Compute exact shared-library dependencies via dpkg-shlibdeps
mkdir -p "$WORK/shlib/debian"
cat > "$WORK/shlib/debian/control" <<'EOF'
Source: calico-shell
Section: x11
Priority: optional
Maintainer: Calico contributors <noreply@github.com>

Package: calico-shell
Architecture: amd64
Description: Lightweight frosted-glass Wayland desktop shell
EOF
SHLIBS_DEP="$(
  cd "$WORK/shlib"
  dpkg-shlibdeps -O "$DEB_ROOT/usr/bin/calico-shell" "$DEB_ROOT/usr/bin/calicoctl" \
    | sed -n 's/^shlibs:Depends=//p'
)"
# Add dlopen'd libvulkan1 and optional fcitx5/liuguang suggestions
DEB_DEPENDS="${SHLIBS_DEP}, libvulkan1"
INSTALLED_KB="$(du -sk "$DEB_ROOT/usr" | cut -f1)"

cat > "$DEB_ROOT/DEBIAN/control" <<EOF
Package: calico-shell
Version: ${VERSION}-1
Architecture: amd64
Section: x11
Priority: optional
Maintainer: Calico contributors <noreply@github.com>
Homepage: https://github.com/bintis/calico
Installed-Size: ${INSTALLED_KB}
Depends: ${DEB_DEPENDS}
Recommends: vulkan-icd-loader | mesa-vulkan-drivers
Suggests: liuguang, fcitx5
Description: Lightweight frosted-glass pure-Wayland desktop shell
 Single-process Zig + Vulkan desktop shell providing bar, dock, desktop icons
 and widgets, app launcher, control center, 3D window switcher, lock screen,
 notifications, OSD, clipboard history, system tray, and Fcitx5 Kimpanel IME.
EOF

dpkg-deb --build --root-owner-group "$DEB_ROOT" \
  "$OUT_DIR/calico-shell_${VERSION}-1_amd64.deb"

echo "==> Packaging optional official plugins"
PLUG_WORK="$WORK/plugins"
mkdir -p "$PLUG_WORK"
for pid in ghostty looking-glass qqtui; do
  cp -a "$ROOT/plugins/$pid" "$PLUG_WORK/$pid"
  find "$PLUG_WORK/$pid" -name '*.sh' -exec chmod 755 {} +
  tar -C "$PLUG_WORK" -czf "$OUT_DIR/calico-plugin-${pid}-${VERSION}.tar.gz" "$pid"
done
tar -C "$PLUG_WORK" -czf "$OUT_DIR/calico-plugins-optional-${VERSION}.tar.gz" \
  ghostty looking-glass qqtui

echo "==> Building addons (fcitx5-calico-grid) & calico-login1-shim"
ADDON_STAGE="$WORK/addons-stage"
mkdir -p "$ADDON_STAGE/bin" "$ADDON_STAGE/share/dbus-1/system.d"

cmake -S "$ROOT/addons/fcitx5-calico-grid" -B "$WORK/build-fcitx5" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_CXX_FLAGS="-march=${CC_CPU}" \
  -DCMAKE_INSTALL_PREFIX=/usr
cmake --build "$WORK/build-fcitx5"
DESTDIR="$ADDON_STAGE" cmake --install "$WORK/build-fcitx5"

# Move /usr/* under ADDON_STAGE/ for clean tarball layout if cmake installed to /usr
if [ -d "$ADDON_STAGE/usr" ]; then
  cp -a "$ADDON_STAGE/usr/." "$ADDON_STAGE/"
  rm -rf "${ADDON_STAGE:?}/usr"
fi

# Build calico-login1-shim
cc -O2 -march="${CC_CPU}" -Wall -Wextra \
  $(pkg-config --cflags gio-2.0 gio-unix-2.0) \
  -o "$ADDON_STAGE/bin/calico-login1-shim" \
  "$ROOT/src/calico-login1-shim.c" \
  $(pkg-config --libs gio-2.0 gio-unix-2.0) -lpam
strip --strip-unneeded "$ADDON_STAGE/bin/calico-login1-shim"

# Own file name: systemd ships org.freedesktop.login1.conf, and dbus reads every
# system.d/*.conf, so a same-named file would conflict with (or replace) logind's policy.
cat > "$ADDON_STAGE/share/dbus-1/system.d/org.calico.login1-shim.conf" <<'EOF'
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
EOF

tar -C "$ADDON_STAGE" -czf "$OUT_DIR/calico-addons-${VERSION}-x86_64-linux.tar.gz" .

# Build .deb for fcitx5-calico-grid
DEB_GRID="$WORK/deb-grid"
mkdir -p "$DEB_GRID/DEBIAN" "$DEB_GRID/usr"
if [ -d "$ADDON_STAGE/lib" ]; then
  cp -a "$ADDON_STAGE/lib" "$DEB_GRID/usr/"
fi
if [ -d "$ADDON_STAGE/share/fcitx5" ]; then
  mkdir -p "$DEB_GRID/usr/share"
  cp -a "$ADDON_STAGE/share/fcitx5" "$DEB_GRID/usr/share/"
fi
GRID_SHLIBS="$(
  cd "$WORK/shlib"
  find "$DEB_GRID/usr" -name '*.so*' -print0 | xargs -0 dpkg-shlibdeps -O \
    | sed -n 's/^shlibs:Depends=//p'
)"
cat > "$DEB_GRID/DEBIAN/control" <<EOF
Package: calico-fcitx5-grid
Version: ${VERSION}-1
Architecture: amd64
Section: utils
Priority: optional
Maintainer: Calico contributors <noreply@github.com>
Homepage: https://github.com/bintis/calico
Installed-Size: $(du -sk "$DEB_GRID/usr" | cut -f1)
Depends: ${GRID_SHLIBS:-fcitx5}
Description: Fcitx5 addon routing Tab/grid keys to Calico Kimpanel
EOF
dpkg-deb --build --root-owner-group "$DEB_GRID" \
  "$OUT_DIR/calico-fcitx5-grid_${VERSION}-1_amd64.deb"

# Build .deb for calico-login1-shim
DEB_SHIM="$WORK/deb-shim"
mkdir -p "$DEB_SHIM/DEBIAN" "$DEB_SHIM/usr/bin" "$DEB_SHIM/usr/share/dbus-1/system.d"
cp -a "$ADDON_STAGE/bin/calico-login1-shim" "$DEB_SHIM/usr/bin/"
cp -a "$ADDON_STAGE/share/dbus-1/system.d/org.calico.login1-shim.conf" "$DEB_SHIM/usr/share/dbus-1/system.d/"
SHIM_SHLIBS="$(
  cd "$WORK/shlib"
  dpkg-shlibdeps -O "$DEB_SHIM/usr/bin/calico-login1-shim" \
    | sed -n 's/^shlibs:Depends=//p'
)"
cat > "$DEB_SHIM/DEBIAN/control" <<EOF
Package: calico-login1-shim
Version: ${VERSION}-1
Architecture: amd64
Section: admin
Priority: optional
Maintainer: Calico contributors <noreply@github.com>
Homepage: https://github.com/bintis/calico
Installed-Size: $(du -sk "$DEB_SHIM/usr" | cut -f1)
Depends: ${SHIM_SHLIBS}
Description: Minimal org.freedesktop.login1 D-Bus shim for Calico on seatd/runit
EOF
dpkg-deb --build --root-owner-group "$DEB_SHIM" \
  "$OUT_DIR/calico-login1-shim_${VERSION}-1_amd64.deb"

ls -lh "$OUT_DIR"
