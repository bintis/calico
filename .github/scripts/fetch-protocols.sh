#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Fetch upstream Wayland protocol XML trees needed to build calico-shell and liuguang.
# Usage: fetch-protocols.sh <dest_dir> [env_file]
set -euo pipefail

DEST="${1:?usage: fetch-protocols.sh <dest_dir> [env_file]}"
ENV_FILE="${2:-}"

mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd)"

clone_shallow() {
  local url="$1"
  local dir="$2"
  if [ -d "$dir/.git" ]; then
    return 0
  fi
  rm -rf "$dir"
  git clone --depth 1 "$url" "$dir"
}

clone_shallow "https://gitlab.freedesktop.org/wayland/wayland-protocols.git" "$DEST/wayland-protocols"
clone_shallow "https://gitlab.freedesktop.org/wlroots/wlr-protocols.git" "$DEST/wlr-protocols"
clone_shallow "https://github.com/hyprwm/hyprland-protocols.git" "$DEST/hyprland-protocols"
clone_shallow "https://github.com/pop-os/cosmic-protocols.git" "$DEST/cosmic-protocols"

cat <<EOF
CALICO_WAYLAND_PROTOCOLS=$DEST/wayland-protocols
CALICO_WLR_PROTOCOLS=$DEST/wlr-protocols
CALICO_HYPRLAND_PROTOCOLS=$DEST/hyprland-protocols
CALICO_COSMIC_PROTOCOLS=$DEST/cosmic-protocols
LIUGUANG_WAYLAND_PROTOCOLS=$DEST/wayland-protocols
LIUGUANG_WLR_PROTOCOLS=$DEST/wlr-protocols
EOF

if [ -n "$ENV_FILE" ]; then
  cat >> "$ENV_FILE" <<EOF
CALICO_WAYLAND_PROTOCOLS=$DEST/wayland-protocols
CALICO_WLR_PROTOCOLS=$DEST/wlr-protocols
CALICO_HYPRLAND_PROTOCOLS=$DEST/hyprland-protocols
CALICO_COSMIC_PROTOCOLS=$DEST/cosmic-protocols
LIUGUANG_WAYLAND_PROTOCOLS=$DEST/wayland-protocols
LIUGUANG_WLR_PROTOCOLS=$DEST/wlr-protocols
EOF
fi
