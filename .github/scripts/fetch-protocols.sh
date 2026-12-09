#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Fetch the Wayland protocol XML trees needed to build calico-shell and liuguang.
# The revisions match the nixpkgs pins of the flake (local and Nix builds), so
# CI does not pick up a protocol HEAD whose XML the wayland-scanner rejects.
# Usage: fetch-protocols.sh <dest_dir> [env_file]
set -euo pipefail

DEST="${1:?usage: fetch-protocols.sh <dest_dir> [env_file]}"
ENV_FILE="${2:-}"

WAYLAND_PROTOCOLS_REV="${WAYLAND_PROTOCOLS_REV:-1.50}"
WLR_PROTOCOLS_REV="${WLR_PROTOCOLS_REV:-4264185db3b7e961e7f157e1cc4fd0ab75137568}"
HYPRLAND_PROTOCOLS_REV="${HYPRLAND_PROTOCOLS_REV:-v0.8.0}"
COSMIC_PROTOCOLS_REV="${COSMIC_PROTOCOLS_REV:-815b2c5df84a4a82eb8fb505343f8ebde6aefc38}"

mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd)"

# Clone url into dir at rev (a tag or a commit).
clone_at() {
  local url="$1" dir="$2" rev="$3"
  if [ ! -d "$dir/.git" ]; then
    rm -rf "$dir"
    git clone --quiet --filter=blob:none "$url" "$dir"
  fi
  git -C "$dir" checkout --quiet --detach "$rev"
  echo "$(basename "$dir") @ $(git -C "$dir" rev-parse --short HEAD) (${rev})" >&2
}

clone_at "https://gitlab.freedesktop.org/wayland/wayland-protocols.git" "$DEST/wayland-protocols" "$WAYLAND_PROTOCOLS_REV"
clone_at "https://gitlab.freedesktop.org/wlroots/wlr-protocols.git" "$DEST/wlr-protocols" "$WLR_PROTOCOLS_REV"
clone_at "https://github.com/hyprwm/hyprland-protocols.git" "$DEST/hyprland-protocols" "$HYPRLAND_PROTOCOLS_REV"
clone_at "https://github.com/pop-os/cosmic-protocols.git" "$DEST/cosmic-protocols" "$COSMIC_PROTOCOLS_REV"

VARS="CALICO_WAYLAND_PROTOCOLS=$DEST/wayland-protocols
CALICO_WLR_PROTOCOLS=$DEST/wlr-protocols
CALICO_HYPRLAND_PROTOCOLS=$DEST/hyprland-protocols
CALICO_COSMIC_PROTOCOLS=$DEST/cosmic-protocols
LIUGUANG_WAYLAND_PROTOCOLS=$DEST/wayland-protocols
LIUGUANG_WLR_PROTOCOLS=$DEST/wlr-protocols"

printf '%s\n' "$VARS"
if [ -n "$ENV_FILE" ]; then
  printf '%s\n' "$VARS" >> "$ENV_FILE"
fi
