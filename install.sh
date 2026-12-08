#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Automated installer, configurator, backup & restore script for calico-shell.
# Detects OS / package manager, installed software, and Wayland compositor,
# installs the matching package, configures default plugins (liuguang + hyprland
# or detected WM) and standard keybindings after backing up user configs, and
# supports full byte-for-byte rollback via --restore.

set -euo pipefail

CALICO_REPO="${CALICO_REPO:-bintis/calico}"
CALICO_RELEASE_API="${CALICO_RELEASE_API:-https://api.github.com/repos/${CALICO_REPO}/releases/latest}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
STATE_DIR="${STATE_HOME}/calico-shell/installer"
ORIG_DIR="${STATE_DIR}/original"
SNAP_ROOT="${STATE_DIR}/snapshots"
RUN_TS="$(date +%Y%m%d-%H%M%S)"
INITIAL_PATH="${PATH:-}"
TMP_DIR=""

ASSUME_YES=0
METHOD="auto"
WM_OPT="auto"
NO_BINDS=0
LOCAL_PKG=""
PREFIX="${HOME}/.local"
PREFIX_SET=0
MODE="install"
DO_RESTORE=0
DO_UNINSTALL=0

OS_ID=""
OS_ID_LIKE=""
OS_PRETTY="Linux"
DETECTED_METHOD=""
DETECTED_WMS=()
DETECTED_TERMINAL=""
DETECTED_NOTIF=""
HAS_WAYBAR=0
HAS_FCITX5=0
HAS_LIUGUANG=0
HAS_VULKAN_LOADER=0
HAS_VULKAN_ICD=0
GPU_VULKAN_HINT=""
SHELL_BIN="calico-shell"
SHELL_START_ARGS=""

log()  { printf '[calico-install] %s\n' "$*" >&2; }
warn() { printf '[calico-install] WARN: %s\n' "$*" >&2; }
die()  { printf '[calico-install] ERROR: %s\n' "$*" >&2; exit 1; }

cleanup() {
  if [ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage:
  install.sh [options]
  install.sh --status
  install.sh --restore [--uninstall] [--yes]
  install.sh --uninstall [--yes]

Options:
  -y, --yes               Non-interactive mode (accept defaults automatically)
  --method <mode>         Package method: auto | nix | arch | deb | tarball
  --wm <target>           Compositor config target: auto | hyprland | niri |
                          cosmic | umbriel | sway | none
  --no-binds              Skip writing compositor autostart & keybindings
  --pkg <path>            Install from a local .pkg.tar.zst, .deb, or .tar.* file
  --release-api <url>     Override GitHub Releases API JSON URL
                          (env: CALICO_RELEASE_API)
  --prefix <dir>          Install prefix for tarball method (default: ~/.local)
  --status                Detect OS, software, and WMs without making changes
  --restore               Restore all backed-up user configs to pre-install state
  --uninstall             Uninstall calico-shell installed by this script
  -h, --help              Show this help message
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -y|--yes) ASSUME_YES=1 ;;
      --method)
        [ "$#" -ge 2 ] || die "--method requires an argument"
        METHOD="$2"; shift ;;
      --wm)
        [ "$#" -ge 2 ] || die "--wm requires an argument"
        WM_OPT="$2"; shift ;;
      --no-binds) NO_BINDS=1 ;;
      --pkg)
        [ "$#" -ge 2 ] || die "--pkg requires a file path"
        LOCAL_PKG="$2"; shift ;;
      --release-api)
        [ "$#" -ge 2 ] || die "--release-api requires a URL"
        CALICO_RELEASE_API="$2"; shift ;;
      --prefix)
        [ "$#" -ge 2 ] || die "--prefix requires a directory"
        PREFIX="$2"; PREFIX_SET=1; shift ;;
      --status|--dry-run) MODE="status" ;;
      --restore|restore) DO_RESTORE=1 ;;
      --uninstall|uninstall) DO_UNINSTALL=1 ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown option: $1 (run with --help)" ;;
    esac
    shift
  done

  if [ "$DO_RESTORE" -eq 1 ] || [ "$DO_UNINSTALL" -eq 1 ]; then
    MODE="rollback"
  fi
}

confirm() {
  local prompt="$1"
  if [ "$ASSUME_YES" -eq 1 ]; then
    return 0
  fi
  local ans=""
  if [ -t 0 ]; then
    printf '%s [Y/n] ' "$prompt"
    read -r ans || true
  elif [ -r /dev/tty ]; then
    printf '%s [Y/n] ' "$prompt" >/dev/tty
    read -r ans </dev/tty || true
  else
    die "Non-interactive stdin without TTY; re-run with --yes (-y)."
  fi
  case "${ans:-Y}" in
    y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

run_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    die "Root privileges are required for: $* (install sudo, or use --method tarball --prefix \"\$HOME/.local\")"
  fi
}

have_cmd() {
  command -v "$1" >/dev/null 2>&1
}

fetch_text() {
  local url="$1"
  if have_cmd curl; then
    curl -fsSL "$url"
  elif have_cmd wget; then
    wget -qO- "$url"
  else
    die "Neither curl nor wget is installed."
  fi
}

download_file() {
  local url="$1"
  local dest="$2"
  if have_cmd curl; then
    curl -fL --progress-bar "$url" -o "$dest"
  elif have_cmd wget; then
    wget -O "$dest" "$url"
  else
    die "Neither curl nor wget is installed."
  fi
}

# --- Detection --------------------------------------------------------------

detect_os() {
  local os_name arch
  os_name="$(uname -s)"
  arch="$(uname -m)"
  [ "$os_name" = "Linux" ] || die "calico-shell only supports Linux (detected: $os_name)."
  case "$arch" in
    x86_64|amd64) ;;
    *) die "Prebuilt calico-shell packages currently target x86_64 (detected: $arch)." ;;
  esac

  if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_ID="${ID:-}"
    OS_ID_LIKE="${ID_LIKE:-}"
    OS_PRETTY="${PRETTY_NAME:-${NAME:-Linux}}"
  fi

  if [ -n "$LOCAL_PKG" ]; then
    case "$LOCAL_PKG" in
      *.pkg.tar.*) DETECTED_METHOD="arch" ;;
      *.deb) DETECTED_METHOD="deb" ;;
      *.tar.*) DETECTED_METHOD="tarball" ;;
      *) die "Cannot infer package type from --pkg '$LOCAL_PKG'; pass --method arch|deb|tarball." ;;
    esac
  fi

  if [ "$METHOD" != "auto" ]; then
    case "$METHOD" in
      nix|arch|deb|tarball) DETECTED_METHOD="$METHOD" ;;
      *) die "Unsupported --method '$METHOD' (use auto, nix, arch, deb, or tarball)." ;;
    esac
    return
  fi

  [ -n "$DETECTED_METHOD" ] && return

  local id_all=" ${OS_ID} ${OS_ID_LIKE} "
  if [ "$OS_ID" = "nixos" ] && have_cmd nix; then
    DETECTED_METHOD="nix"
  elif [[ "$id_all" == *" arch "* || "$id_all" == *" cachyos "* || "$id_all" == *" endeavouros "* || "$id_all" == *" manjaro "* ]] && have_cmd pacman; then
    DETECTED_METHOD="arch"
  elif [[ "$id_all" == *" ubuntu "* || "$id_all" == *" debian "* ]] && have_cmd apt-get; then
    DETECTED_METHOD="deb"
  elif have_cmd pacman; then
    DETECTED_METHOD="arch"
  elif have_cmd apt-get; then
    DETECTED_METHOD="deb"
  else
    DETECTED_METHOD="tarball"
  fi
}

detect_vulkan() {
  if [ -e /usr/lib/libvulkan.so.1 ] || [ -e /usr/lib64/libvulkan.so.1 ] || \
     compgen -G "/usr/lib/*/libvulkan.so.1" >/dev/null 2>&1 || \
     (have_cmd ldconfig && ldconfig -p 2>/dev/null | grep -q 'libvulkan\.so\.1'); then
    HAS_VULKAN_LOADER=1
  fi
  if compgen -G "/usr/share/vulkan/icd.d/*.json" >/dev/null 2>&1 || \
     compgen -G "/etc/vulkan/icd.d/*.json" >/dev/null 2>&1 || \
     [ -d /run/opengl-driver/share/vulkan/icd.d ]; then
    HAS_VULKAN_ICD=1
  fi

  local vf vendor=""
  for vf in /sys/class/drm/card*/device/vendor; do
    [ -r "$vf" ] || continue
    vendor="$(cat "$vf" 2>/dev/null || true)"
    case "$vendor" in
      0x1002) GPU_VULKAN_HINT="vulkan-radeon (Arch) / mesa-vulkan-drivers (Ubuntu/Debian)" ; break ;;
      0x8086) GPU_VULKAN_HINT="vulkan-intel (Arch) / mesa-vulkan-drivers (Ubuntu/Debian)" ; break ;;
      0x10de) GPU_VULKAN_HINT="nvidia-utils (Arch) / nvidia-driver (Ubuntu/Debian)" ; break ;;
    esac
  done
}

detect_software() {
  local extra_path="$HOME/.local/bin:$HOME/.nix-profile/bin:/etc/profiles/per-user/${USER:-}/bin"
  export PATH="$PATH:$extra_path"

  local t
  for t in ghostty kitty foot alacritty wezterm konsole gnome-terminal; do
    if have_cmd "$t"; then
      DETECTED_TERMINAL="$t"
      break
    fi
  done

  local nd
  for nd in mako dunst swaync; do
    if have_cmd "$nd" || (have_cmd pgrep && pgrep -x "$nd" >/dev/null 2>&1); then
      DETECTED_NOTIF="$nd"
      SHELL_START_ARGS="--replace-notifications"
      break
    fi
  done

  have_cmd waybar && HAS_WAYBAR=1 || true
  have_cmd fcitx5 && HAS_FCITX5=1 || true
  (have_cmd liuguang || have_cmd liuguangctl) && HAS_LIUGUANG=1 || true
  detect_vulkan
}

add_wm() {
  local w="$1" existing
  for existing in "${DETECTED_WMS[@]:-}"; do
    [ "$existing" = "$w" ] && return 0
  done
  DETECTED_WMS+=("$w")
}

detect_wms() {
  DETECTED_WMS=()
  if [ "$WM_OPT" != "auto" ]; then
    case "$WM_OPT" in
      none) return 0 ;;
      hyprland|niri|cosmic|umbriel|sway) add_wm "$WM_OPT"; return 0 ;;
      *) die "Unsupported --wm '$WM_OPT' (use auto, hyprland, niri, cosmic, umbriel, sway, or none)." ;;
    esac
  fi

  # 1) Active session environment variables first
  [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && add_wm "hyprland"
  [ -n "${NIRI_SOCKET:-}" ] && add_wm "niri"
  [ -n "${UMBRIEL_SOCKET:-}" ] && add_wm "umbriel"
  local desktop="${XDG_CURRENT_DESKTOP:-}:${XDG_SESSION_DESKTOP:-}:${DESKTOP_SESSION:-}"
  case "$desktop" in
    *Hyprland*|*hyprland*) add_wm "hyprland" ;;
  esac
  case "$desktop" in
    *niri*|*Niri*) add_wm "niri" ;;
  esac
  case "$desktop" in
    *COSMIC*|*cosmic*) add_wm "cosmic" ;;
  esac
  case "$desktop" in
    *umbriel*|*Umbriel*) add_wm "umbriel" ;;
  esac
  case "$desktop" in
    *sway*|*Sway*) add_wm "sway" ;;
  esac

  # 2) Installed compositor binaries or user config folders
  if have_cmd Hyprland || have_cmd hyprctl || [ -d "${CONFIG_HOME}/hypr" ]; then
    add_wm "hyprland"
  fi
  if have_cmd niri || [ -d "${CONFIG_HOME}/niri" ]; then
    add_wm "niri"
  fi
  if have_cmd cosmic-comp || [ -d "${CONFIG_HOME}/cosmic" ]; then
    add_wm "cosmic"
  fi
  if have_cmd umbriel || [ -d "${CONFIG_HOME}/umbriel" ]; then
    add_wm "umbriel"
  fi
  if have_cmd sway || [ -d "${CONFIG_HOME}/sway" ]; then
    add_wm "sway"
  fi
}

print_summary() {
  local wms_str="none detected"
  if [ "${#DETECTED_WMS[@]}" -gt 0 ]; then
    wms_str="${DETECTED_WMS[*]}"
  fi
  cat <<EOF
============================================================
Calico Shell Installer - Environment Summary
============================================================
  OS                : ${OS_PRETTY} (id=${OS_ID:-unknown})
  Install method    : ${DETECTED_METHOD}$([ "$DETECTED_METHOD" = "tarball" ] && printf ' (prefix=%s)' "$PREFIX")
  Detected WM(s)    : ${wms_str}
  Default plugins   : liuguang, hyprland$([ "${#DETECTED_WMS[@]}" -gt 0 ] && printf ' (+ active WM drivers)')
  Detected terminal : ${DETECTED_TERMINAL:-none}
  Notification pkg  : ${DETECTED_NOTIF:-none}$([ -n "$SHELL_START_ARGS" ] && printf ' (will pass %s)' "$SHELL_START_ARGS")
  Existing waybar   : $([ "$HAS_WAYBAR" -eq 1 ] && echo "yes" || echo "no")
  Fcitx5 IME        : $([ "$HAS_FCITX5" -eq 1 ] && echo "installed" || echo "not found")
  Liuguang backend  : $([ "$HAS_LIUGUANG" -eq 1 ] && echo "installed" || echo "not found (optional for live video wallpaper)")
  Vulkan loader/ICD : loader=$([ "$HAS_VULKAN_LOADER" -eq 1 ] && echo "ok" || echo "missing"), icd=$([ "$HAS_VULKAN_ICD" -eq 1 ] && echo "ok" || echo "missing")
  Backup directory  : ${ORIG_DIR}
============================================================
EOF
  if [ "$HAS_VULKAN_ICD" -eq 0 ] && [ -n "$GPU_VULKAN_HINT" ]; then
    warn "No Vulkan GPU ICD detected yet. Recommended package: ${GPU_VULKAN_HINT}"
  fi
}

# --- Golden Backup & Restore ------------------------------------------------

init_backup_dirs() {
  mkdir -p "${ORIG_DIR}/files" "${SNAP_ROOT}/${RUN_TS}"
  touch "${ORIG_DIR}/manifest.tsv"
}

manifest_has_path() {
  local target="$1"
  [ -f "${ORIG_DIR}/manifest.tsv" ] || return 1
  awk -F'\t' -v p="$target" '$3 == p { found = 1; exit } END { exit !found }' "${ORIG_DIR}/manifest.tsv"
}

backup_before_edit() {
  local target="$1"
  init_backup_dirs

  # Always keep a per-run snapshot of pre-edit files
  if [ -e "$target" ] || [ -L "$target" ]; then
    local snap_rel="${target#/}"
    mkdir -p "${SNAP_ROOT}/${RUN_TS}/$(dirname "$snap_rel")"
    cp -a "$target" "${SNAP_ROOT}/${RUN_TS}/${snap_rel}"
  fi

  # Preserve the untouched golden pre-Calico state only once per file
  if manifest_has_path "$target"; then
    return 0
  fi

  local count slot
  count="$(wc -l < "${ORIG_DIR}/manifest.tsv" | tr -d ' ')"
  slot="$(printf 'f%04d' "$((count + 1))")"
  if [ -e "$target" ] || [ -L "$target" ]; then
    cp -a "$target" "${ORIG_DIR}/files/${slot}"
    printf 'EXISTED\t%s\t%s\n' "$slot" "$target" >> "${ORIG_DIR}/manifest.tsv"
    log "Backed up existing file: ${target}"
  else
    printf 'CREATED\t%s\t%s\n' "$slot" "$target" >> "${ORIG_DIR}/manifest.tsv"
    log "Recorded new file for clean restore: ${target}"
  fi
}

# Atomically insert or replace a managed section delimited by start/end markers.
upsert_managed_block() {
  local file="$1"
  local start_mark="$2"
  local end_mark="$3"
  local body="$4"

  backup_before_edit "$file"
  mkdir -p "$(dirname "$file")"

  local tmp
  tmp="$(mktemp "$(dirname "$file")/.calico-edit-XXXXXX")"

  if [ -f "$file" ] && grep -Fqx "$start_mark" "$file" && grep -Fqx "$end_mark" "$file"; then
    SM="$start_mark" EM="$end_mark" BLOCK_BODY="$body" awk '
      BEGIN {
        sm = ENVIRON["SM"]
        em = ENVIRON["EM"]
        block = ENVIRON["BLOCK_BODY"]
      }
      $0 == sm {
        print sm
        print block
        print em
        in_block = 1
        next
      }
      in_block && $0 == em {
        in_block = 0
        next
      }
      !in_block { print }
    ' "$file" > "$tmp"
  else
    if [ -f "$file" ] && [ -s "$file" ]; then
      cat "$file" > "$tmp"
      # Ensure file ends with newline before appending
      [ -z "$(tail -c 1 "$file" | tr -d '\n')" ] || printf '\n' >> "$tmp"
      printf '\n' >> "$tmp"
    fi
    printf '%s\n%s\n%s\n' "$start_mark" "$body" "$end_mark" >> "$tmp"
  fi

  mv -f "$tmp" "$file"
}

save_installer_metadata() {
  mkdir -p "$STATE_DIR"
  cat > "${STATE_DIR}/install-meta.env" <<EOF
INSTALL_METHOD='${DETECTED_METHOD}'
INSTALL_PREFIX='${PREFIX}'
SHELL_BIN='${SHELL_BIN}'
EOF
  if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ] && [ -r "${BASH_SOURCE[0]}" ]; then
    if [ "$(readlink -f "${BASH_SOURCE[0]}")" != "$(readlink -f "${STATE_DIR}/install.sh" 2>/dev/null || echo "")" ]; then
      cp -f "${BASH_SOURCE[0]}" "${STATE_DIR}/install.sh"
      chmod 0755 "${STATE_DIR}/install.sh"
    fi
  fi
}

# --- Package Download & Install ---------------------------------------------

resolve_release_asset() {
  local pattern="$1"
  local fallback="$2"
  local json urls url

  log "Querying release metadata: ${CALICO_RELEASE_API}"
  if ! json="$(fetch_text "$CALICO_RELEASE_API" 2>/dev/null)"; then
    return 1
  fi

  urls="$(printf '%s\n' "$json" | grep -Eo '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]+"' | sed -E 's/^"browser_download_url"[[:space:]]*:[[:space:]]*"([^"]+)"$/\1/')"
  [ -n "$urls" ] || return 1

  url="$(printf '%s\n' "$urls" | grep -E "$pattern" | head -n 1 || true)"
  if [ -z "$url" ] && [ -n "$fallback" ]; then
    url="$(printf '%s\n' "$urls" | grep -E "$fallback" | head -n 1 || true)"
  fi
  [ -n "$url" ] || return 1
  printf '%s\n' "$url"
}

install_pkg_nix() {
  local nix_conf="${CONFIG_HOME}/nix/nix.conf"
  if ! grep -Eq 'experimental-features.*flakes' "$nix_conf" /etc/nix/nix.conf 2>/dev/null; then
    upsert_managed_block "$nix_conf" \
      "# >>> calico-shell managed start >>>" \
      "# <<< calico-shell managed end <<<" \
      "experimental-features = nix-command flakes"
  fi
  log "Installing calico-shell via Nix flake (github:${CALICO_REPO}#calico-shell)..."
  if nix profile add "github:${CALICO_REPO}#calico-shell" 2>/dev/null; then
    :
  else
    nix profile install "github:${CALICO_REPO}#calico-shell"
  fi
  SHELL_BIN="calico-shell"
}

install_pkg_arch() {
  local pkg_path="$LOCAL_PKG"
  if [ -z "$pkg_path" ]; then
    local url
    if ! url="$(resolve_release_asset 'calico-shell.*\.pkg\.tar\.zst$' '\.pkg\.tar\.')"; then
      if have_cmd nix; then
        warn "No Arch .pkg.tar.zst asset found at ${CALICO_RELEASE_API}; falling back to Nix Flake."
        DETECTED_METHOD="nix"
        install_pkg_nix
        return 0
      fi
      die "No Arch .pkg.tar.zst asset found at ${CALICO_RELEASE_API}. Wait for a published release, or pass --pkg <local-package>."
    fi
    TMP_DIR="$(mktemp -d /tmp/calico-install-XXXXXX)"
    pkg_path="${TMP_DIR}/$(basename "$url")"
    log "Downloading Arch package: ${url}"
    download_file "$url" "$pkg_path"
  fi

  log "Installing Arch package via pacman -U: ${pkg_path}"
  if [ "$ASSUME_YES" -eq 1 ]; then
    run_root pacman -U --noconfirm "$pkg_path"
  else
    run_root pacman -U "$pkg_path"
  fi
  SHELL_BIN="calico-shell"
}

install_pkg_deb() {
  local deb_path="$LOCAL_PKG"
  TMP_DIR="$(mktemp -d /tmp/calico-install-XXXXXX)"
  chmod 0755 "$TMP_DIR"

  if [ -z "$deb_path" ]; then
    local url
    if ! url="$(resolve_release_asset 'calico-shell.*amd64\.deb$' '\.deb$')"; then
      if have_cmd nix; then
        warn "No .deb asset found at ${CALICO_RELEASE_API}; falling back to Nix Flake."
        DETECTED_METHOD="nix"
        install_pkg_nix
        return 0
      fi
      die "No .deb asset found at ${CALICO_RELEASE_API}. Wait for a published release, or pass --pkg <local.deb>."
    fi
    deb_path="${TMP_DIR}/$(basename "$url")"
    log "Downloading Debian/Ubuntu package: ${url}"
    download_file "$url" "$deb_path"
  else
    # Copy into world-readable /tmp dir so apt's _apt sandbox user can read it cleanly
    local copied="${TMP_DIR}/$(basename "$deb_path")"
    cp -f "$deb_path" "$copied"
    deb_path="$copied"
  fi
  chmod 0644 "$deb_path"

  log "Installing .deb package via apt-get: ${deb_path}"
  run_root env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 update \
    || warn "apt-get update failed; attempting local .deb install with existing package cache..."
  if [ "$ASSUME_YES" -eq 1 ]; then
    run_root env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 install -y --reinstall "$deb_path"
  else
    run_root apt-get -o DPkg::Lock::Timeout=120 install --reinstall "$deb_path"
  fi
  SHELL_BIN="calico-shell"
}

ensure_path_in_shell_rc() {
  local bin_dir="${PREFIX}/bin"
  if [[ ":${INITIAL_PATH}:" == *":${bin_dir}:"* ]]; then
    return 0
  fi
  local rc_file="${HOME}/.bashrc"
  if [ -n "${ZSH_VERSION:-}" ] || [[ "${SHELL:-}" == */zsh ]]; then
    rc_file="${HOME}/.zshrc"
  fi
  upsert_managed_block "$rc_file" \
    "# >>> calico-shell managed start >>>" \
    "# <<< calico-shell managed end <<<" \
    "export PATH=\"${bin_dir}:\$PATH\""
  export PATH="${bin_dir}:$PATH"
  log "Added ${bin_dir} to PATH in ${rc_file}"
}

install_pkg_tarball() {
  local tar_path="$LOCAL_PKG"
  TMP_DIR="$(mktemp -d /tmp/calico-install-XXXXXX)"

  if [ -z "$tar_path" ]; then
    local url
    if ! url="$(resolve_release_asset 'calico-shell.*linux.*\.tar\.(zst|gz|xz)$' '\.tar\.(zst|gz|xz)$')"; then
      if have_cmd nix; then
        warn "No generic Linux tarball found at ${CALICO_RELEASE_API}; falling back to Nix Flake."
        DETECTED_METHOD="nix"
        install_pkg_nix
        return 0
      fi
      die "No generic Linux binary tarball found at ${CALICO_RELEASE_API}. Pass --pkg <archive.tar.*> or use Nix Flake."
    fi
    tar_path="${TMP_DIR}/$(basename "$url")"
    log "Downloading Linux binary archive: ${url}"
    download_file "$url" "$tar_path"
  fi

  local unpack="${TMP_DIR}/unpack"
  mkdir -p "$unpack"
  tar -xf "$tar_path" -C "$unpack"

  local src_root=""
  if [ -d "${unpack}/bin" ] && [ -d "${unpack}/share" ]; then
    src_root="$unpack"
  else
    local candidate
    for candidate in "${unpack}"/*; do
      if [ -d "${candidate}/bin" ] && [ -d "${candidate}/share" ]; then
        src_root="$candidate"
        break
      fi
    done
  fi
  [ -n "$src_root" ] || die "Archive does not contain expected bin/ and share/ directories."

  # Record relative file list for clean --uninstall
  mkdir -p "$STATE_DIR"
  (cd "$src_root" && find bin share -type f -o -type l | sort) > "${STATE_DIR}/installed-tarball-files.txt"

  log "Installing binaries and bundled plugins into ${PREFIX}..."
  if [ -w "$PREFIX" ] || ([ ! -e "$PREFIX" ] && [ -w "$(dirname "$PREFIX")" ]); then
    mkdir -p "$PREFIX"
    cp -r "${src_root}/bin" "${src_root}/share" "${PREFIX}/"
  else
    run_root mkdir -p "$PREFIX"
    run_root cp -r "${src_root}/bin" "${src_root}/share" "${PREFIX}/"
  fi

  if [ "$PREFIX" = "/usr" ] || [ "$PREFIX" = "/usr/local" ]; then
    SHELL_BIN="${PREFIX}/bin/calico-shell"
  else
    SHELL_BIN="${PREFIX}/bin/calico-shell"
    ensure_path_in_shell_rc
  fi
}

install_package() {
  case "$DETECTED_METHOD" in
    nix)     install_pkg_nix ;;
    arch)    install_pkg_arch ;;
    deb)     install_pkg_deb ;;
    tarball) install_pkg_tarball ;;
    *)       die "Unhandled install method: ${DETECTED_METHOD}" ;;
  esac
}

# --- Default Plugins & Standard Keybindings ---------------------------------

write_plugin_state() {
  local id="$1"
  local enabled="$2"
  local f="${CONFIG_HOME}/calico-shell/plugin-state/${id}.toml"
  backup_before_edit "$f"
  mkdir -p "$(dirname "$f")"
  if [ -f "$f" ] && grep -q '^enabled[[:space:]]*=' "$f"; then
    local tmp
    tmp="$(mktemp "$(dirname "$f")/.calico-plug-XXXXXX")"
    sed -E "s|^enabled[[:space:]]*=.*|enabled = ${enabled}|" "$f" > "$tmp"
    mv -f "$tmp" "$f"
  else
    printf 'enabled = %s\n' "$enabled" >> "$f"
  fi
}

configure_default_plugins() {
  log "Configuring default plugins: liuguang + hyprland (plus detected compositor drivers)..."
  write_plugin_state "liuguang" "true"
  write_plugin_state "hyprland" "true"
  local w
  for w in "${DETECTED_WMS[@]:-}"; do
    case "$w" in
      niri|cosmic|umbriel) write_plugin_state "$w" "true" ;;
    esac
  done
}

configure_hyprland() {
  local start_cmd="${SHELL_BIN}${SHELL_START_ARGS:+ ${SHELL_START_ARGS}}"
  local lua_cfg="${CONFIG_HOME}/hypr/hyprland.lua"
  local ini_cfg="${CONFIG_HOME}/hypr/hyprland.conf"

  if [ -f "$lua_cfg" ]; then
    log "Configuring Hyprland Lua config: ${lua_cfg}"
    local lua_block
    lua_block="$(cat <<EOF
-- Autostart and standard default keybindings for calico-shell
hl.exec_once("${start_cmd}")
hl.bind("SUPER + R",            hl.dsp.exec_cmd("${SHELL_BIN} launcher toggle"))
hl.bind("SUPER + slash",        hl.dsp.exec_cmd("${SHELL_BIN} launcher toggle"))
hl.bind("ALT + Tab",            hl.dsp.exec_cmd("${SHELL_BIN} switcher next"))
hl.bind("ALT + SHIFT + Tab",    hl.dsp.exec_cmd("${SHELL_BIN} switcher prev"))
hl.bind("SUPER + V",            hl.dsp.exec_cmd("${SHELL_BIN} clipboard toggle"))
hl.bind("SUPER + comma",        hl.dsp.exec_cmd("${SHELL_BIN} settings"))
hl.bind("SUPER + L",            hl.dsp.exec_cmd("${SHELL_BIN} lock"))
hl.bind("SUPER + M",            hl.dsp.exec_cmd("${SHELL_BIN} minimize"))
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("${SHELL_BIN} volume up"),   { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("${SHELL_BIN} volume down"), { locked = true, repeating = true })
hl.bind("XF86AudioMute",        hl.dsp.exec_cmd("${SHELL_BIN} volume mute"), { locked = true })
pcall(dofile, (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/calico-shell/hyprland.lua")
pcall(dofile, (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/calico-shell/binds.lua")
EOF
)"
    upsert_managed_block "$lua_cfg" \
      "-- >>> calico-shell managed start >>>" \
      "-- <<< calico-shell managed end <<<" \
      "$lua_block"
    return 0
  fi

  log "Configuring Hyprland config: ${ini_cfg}"
  backup_before_edit "$ini_cfg"
  if [ -f "$ini_cfg" ] && grep -Eq '^[[:space:]]*exec-once[[:space:]]*=[[:space:]]*waybar([[:space:]]|$)' "$ini_cfg"; then
    local tmp
    tmp="$(mktemp "$(dirname "$ini_cfg")/.calico-sed-XXXXXX")"
    sed -E 's|^([[:space:]]*exec-once[[:space:]]*=[[:space:]]*waybar([[:space:]].*)?)$|# [disabled-by-calico-shell] \1|' "$ini_cfg" > "$tmp"
    mv -f "$tmp" "$ini_cfg"
    log "Disabled conflicting waybar autostart in ${ini_cfg} (restorable via --restore)."
  fi

  local ini_block
  ini_block="$(cat <<EOF
# Autostart and standard default keybindings for calico-shell
exec-once = ${start_cmd}

bind = SUPER, R, exec, ${SHELL_BIN} launcher toggle
bind = SUPER, slash, exec, ${SHELL_BIN} launcher toggle
bind = ALT, Tab, exec, ${SHELL_BIN} switcher next
bind = ALT SHIFT, Tab, exec, ${SHELL_BIN} switcher prev
bind = SUPER, V, exec, ${SHELL_BIN} clipboard toggle
bind = SUPER, comma, exec, ${SHELL_BIN} settings
bind = SUPER, L, exec, ${SHELL_BIN} lock
bind = SUPER, M, exec, ${SHELL_BIN} minimize
bindel = , XF86AudioRaiseVolume, exec, ${SHELL_BIN} volume up
bindel = , XF86AudioLowerVolume, exec, ${SHELL_BIN} volume down
bindl = , XF86AudioMute, exec, ${SHELL_BIN} volume mute
EOF
)"
  upsert_managed_block "$ini_cfg" \
    "# >>> calico-shell managed start >>>" \
    "# <<< calico-shell managed end <<<" \
    "$ini_block"
}

configure_niri() {
  local niri_cfg="${CONFIG_HOME}/niri/config.kdl"
  local niri_inc="${CONFIG_HOME}/calico-shell/niri-calico.kdl"

  log "Configuring niri config: ${niri_cfg}"
  backup_before_edit "$niri_inc"
  mkdir -p "$(dirname "$niri_inc")"

  local startup_line
  if [ -n "$SHELL_START_ARGS" ]; then
    startup_line="spawn-at-startup \"${SHELL_BIN}\" \"${SHELL_START_ARGS}\""
  else
    startup_line="spawn-at-startup \"${SHELL_BIN}\""
  fi

  cat > "$niri_inc" <<EOF
// Standard default calico-shell autostart and keybindings for niri.
${startup_line}

binds {
    Mod+R { spawn "${SHELL_BIN}" "launcher" "toggle"; }
    Mod+Slash { spawn "${SHELL_BIN}" "launcher" "toggle"; }
    Alt+Tab { spawn "${SHELL_BIN}" "switcher" "next"; }
    Alt+Shift+Tab { spawn "${SHELL_BIN}" "switcher" "prev"; }
    Mod+V { spawn "${SHELL_BIN}" "clipboard" "toggle"; }
    Mod+Comma { spawn "${SHELL_BIN}" "settings"; }
    Mod+L { spawn "${SHELL_BIN}" "lock"; }
    XF86AudioRaiseVolume allow-when-locked=true { spawn "${SHELL_BIN}" "volume" "up"; }
    XF86AudioLowerVolume allow-when-locked=true { spawn "${SHELL_BIN}" "volume" "down"; }
    XF86AudioMute allow-when-locked=true { spawn "${SHELL_BIN}" "volume" "mute"; }
}

layer-rule {
    match namespace="^calico-notifications$"
    block-out-from "screencast"
}
EOF

  backup_before_edit "$niri_cfg"
  if [ -f "$niri_cfg" ] && grep -Eq '^[[:space:]]*spawn-at-startup[[:space:]]+"waybar"' "$niri_cfg"; then
    local tmp
    tmp="$(mktemp "$(dirname "$niri_cfg")/.calico-sed-XXXXXX")"
    sed -E 's|^([[:space:]]*spawn-at-startup[[:space:]]+"waybar".*)$|// [disabled-by-calico-shell] \1|' "$niri_cfg" > "$tmp"
    mv -f "$tmp" "$niri_cfg"
    log "Disabled conflicting waybar autostart in ${niri_cfg} (restorable via --restore)."
  fi

  local kdl_block
  kdl_block="$(cat <<EOF
include "${niri_inc}"
include optional=true "${CONFIG_HOME}/calico-shell/appearance.kdl"
EOF
)"
  upsert_managed_block "$niri_cfg" \
    "// >>> calico-shell managed start >>>" \
    "// <<< calico-shell managed end <<<" \
    "$kdl_block"
}

configure_umbriel() {
  local umb_cfg="${CONFIG_HOME}/umbriel/config.toml"
  local start_cmd="${SHELL_BIN}${SHELL_START_ARGS:+ ${SHELL_START_ARGS}}"

  log "Configuring umbriel config: ${umb_cfg}"
  local toml_block
  toml_block="$(cat <<EOF
# Standard default calico-shell autostart and keybindings for umbriel
[general]
autostart = ["${start_cmd}"]

[keybinds]
"Mod+R" = { action = "spawn ${SHELL_BIN} launcher toggle", repeat = false }
"Mod+Slash" = { action = "spawn ${SHELL_BIN} launcher toggle", repeat = false }
"Alt+Tab" = { action = "spawn ${SHELL_BIN} switcher next", repeat = false }
"Alt+Shift+Tab" = { action = "spawn ${SHELL_BIN} switcher prev", repeat = false }
"Mod+V" = { action = "spawn ${SHELL_BIN} clipboard toggle", repeat = false }
"Mod+Comma" = { action = "spawn ${SHELL_BIN} settings", repeat = false }
"Mod+L" = { action = "spawn ${SHELL_BIN} lock", repeat = false }
"XF86AudioRaiseVolume" = { action = "spawn ${SHELL_BIN} volume up", allow_when_locked = true }
"XF86AudioLowerVolume" = { action = "spawn ${SHELL_BIN} volume down", allow_when_locked = true }
"XF86AudioMute" = { action = "spawn ${SHELL_BIN} volume mute", allow_when_locked = true, repeat = false }
EOF
)"
  upsert_managed_block "$umb_cfg" \
    "# >>> calico-shell managed start >>>" \
    "# <<< calico-shell managed end <<<" \
    "$toml_block"
}

configure_cosmic() {
  local actions="${CONFIG_HOME}/cosmic/com.system76.CosmicSettings.Shortcuts/v1/system_actions"
  log "Configuring COSMIC shortcut actions: ${actions}"
  backup_before_edit "$actions"
  mkdir -p "$(dirname "$actions")"
  cat > "$actions" <<EOF
{
    AppLibrary: "${SHELL_BIN} launcher toggle",
    Launcher: "${SHELL_BIN} launcher toggle",
    LockScreen: "${SHELL_BIN} lock",
    LogOut: "${SHELL_BIN} power logout",
    VolumeLower: "${SHELL_BIN} volume down",
    VolumeRaise: "${SHELL_BIN} volume up",
    VolumeMute: "${SHELL_BIN} volume mute",
}
EOF
}

configure_sway() {
  local sway_cfg="${CONFIG_HOME}/sway/config"
  local start_cmd="${SHELL_BIN}${SHELL_START_ARGS:+ ${SHELL_START_ARGS}}"

  log "Configuring Sway config: ${sway_cfg}"
  local sway_block
  sway_block="$(cat <<EOF
# Autostart and standard default keybindings for calico-shell
exec ${start_cmd}
bindsym Mod4+r exec ${SHELL_BIN} launcher toggle
bindsym Mod4+slash exec ${SHELL_BIN} launcher toggle
bindsym Mod4+v exec ${SHELL_BIN} clipboard toggle
bindsym Mod4+comma exec ${SHELL_BIN} settings
bindsym Mod4+l exec ${SHELL_BIN} lock
bindsym --locked XF86AudioRaiseVolume exec ${SHELL_BIN} volume up
bindsym --locked XF86AudioLowerVolume exec ${SHELL_BIN} volume down
bindsym --locked XF86AudioMute exec ${SHELL_BIN} volume mute
EOF
)"
  upsert_managed_block "$sway_cfg" \
    "# >>> calico-shell managed start >>>" \
    "# <<< calico-shell managed end <<<" \
    "$sway_block"
}

configure_wms() {
  if [ "$NO_BINDS" -eq 1 ]; then
    log "Skipping compositor keybinding configuration (--no-binds)."
    return 0
  fi
  if [ "${#DETECTED_WMS[@]}" -eq 0 ]; then
    warn "No supported Wayland compositor detected; skipping keybindings. Re-run with --wm hyprland|niri|cosmic|umbriel|sway later."
    return 0
  fi
  local w
  for w in "${DETECTED_WMS[@]}"; do
    case "$w" in
      hyprland) configure_hyprland ;;
      niri)     configure_niri ;;
      umbriel)  configure_umbriel ;;
      cosmic)   configure_cosmic ;;
      sway)     configure_sway ;;
    esac
  done
}

# --- Restore & Uninstall ----------------------------------------------------

do_restore() {
  local manifest="${ORIG_DIR}/manifest.tsv"
  if [ ! -f "$manifest" ]; then
    warn "No installer backup manifest found at ${manifest}; nothing to restore."
    return 0
  fi

  log "Restoring user configurations from ${ORIG_DIR}..."
  local entries=() line
  while IFS= read -r line; do
    [ -n "$line" ] && entries+=("$line")
  done < "$manifest"

  local i kind slot target
  for (( i = ${#entries[@]} - 1; i >= 0; i-- )); do
    IFS=$'\t' read -r kind slot target <<< "${entries[$i]}"
    case "$kind" in
      EXISTED)
        if [ -e "${ORIG_DIR}/files/${slot}" ] || [ -L "${ORIG_DIR}/files/${slot}" ]; then
          mkdir -p "$(dirname "$target")"
          cp -a "${ORIG_DIR}/files/${slot}" "$target"
          log "Restored original file: ${target}"
        else
          warn "Missing backup payload for ${target} (${slot})"
        fi
        ;;
      CREATED)
        if [ -e "$target" ] || [ -L "$target" ]; then
          rm -f "$target"
          log "Removed file created by installer: ${target}"
        fi
        ;;
    esac
  done

  # Clean empty directories that may have been created solely for Calico
  rmdir "${CONFIG_HOME}/calico-shell/plugin-state" 2>/dev/null || true
  rmdir "${CONFIG_HOME}/calico-shell" 2>/dev/null || true

  mv -f "$ORIG_DIR" "${STATE_DIR}/restored-${RUN_TS}-$$"
  log "Restore complete. Previous backup archived to ${STATE_DIR}/restored-${RUN_TS}-$$"
}

do_uninstall() {
  local m="" p="${PREFIX}"
  if [ -f "${STATE_DIR}/install-meta.env" ]; then
    # shellcheck disable=SC1091
    . "${STATE_DIR}/install-meta.env"
    m="${INSTALL_METHOD:-}"
    p="${INSTALL_PREFIX:-$PREFIX}"
  fi

  if [ -z "$m" ]; then
    if have_cmd pacman && pacman -Q calico-shell >/dev/null 2>&1; then
      m="arch"
    elif have_cmd dpkg && dpkg -s calico-shell >/dev/null 2>&1; then
      m="deb"
    elif [ -f "${STATE_DIR}/installed-tarball-files.txt" ] || [ -x "${p}/bin/calico-shell" ]; then
      m="tarball"
    elif have_cmd nix && nix profile list 2>/dev/null | grep -q calico-shell; then
      m="nix"
    fi
  fi

  case "$m" in
    arch)
      log "Uninstalling calico-shell via pacman -R..."
      if [ "$ASSUME_YES" -eq 1 ]; then
        run_root pacman -R --noconfirm calico-shell
      else
        run_root pacman -R calico-shell
      fi
      ;;
    deb)
      log "Uninstalling calico-shell via apt-get remove..."
      if [ "$ASSUME_YES" -eq 1 ]; then
        run_root env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 remove -y calico-shell
      else
        run_root apt-get -o DPkg::Lock::Timeout=120 remove calico-shell
      fi
      ;;
    nix)
      log "Uninstalling calico-shell from Nix profile..."
      nix profile remove calico-shell
      ;;
    tarball)
      log "Removing calico-shell files from ${p}..."
      local need_root=0
      [ -w "$p" ] || need_root=1
      if [ -f "${STATE_DIR}/installed-tarball-files.txt" ]; then
        local rel
        while IFS= read -r rel; do
          [ -n "$rel" ] || continue
          if [ "$need_root" -eq 1 ]; then
            run_root rm -f "${p}/${rel}"
          else
            rm -f "${p}/${rel}"
          fi
        done < "${STATE_DIR}/installed-tarball-files.txt"
        rm -f "${STATE_DIR}/installed-tarball-files.txt"
      else
        local f
        for f in bin/calico-shell bin/calicoctl \
                 share/applications/com.calico.Settings.desktop \
                 share/icons/hicolor/scalable/apps/calico-shell.svg \
                 share/pixmaps/calico-shell.svg; do
          if [ "$need_root" -eq 1 ]; then
            run_root rm -f "${p}/${f}"
          else
            rm -f "${p}/${f}"
          fi
        done
      fi
      if [ "$need_root" -eq 1 ]; then
        run_root rm -rf "${p}/share/calico-shell"
      else
        rm -rf "${p}/share/calico-shell"
      fi
      ;;
    "")
      warn "Could not determine an installed calico-shell package to uninstall."
      ;;
  esac
  rm -f "${STATE_DIR}/install-meta.env"
}

# --- Main -------------------------------------------------------------------

main() {
  parse_args "$@"

  if [ "$MODE" = "rollback" ]; then
    if [ "$DO_RESTORE" -eq 1 ]; then
      confirm "Restore all user configs backed up by calico-shell installer?" || exit 0
      do_restore
    fi
    if [ "$DO_UNINSTALL" -eq 1 ]; then
      confirm "Uninstall calico-shell package/binaries?" || exit 0
      do_uninstall
    fi
    exit 0
  fi

  detect_os
  detect_software
  detect_wms
  print_summary

  if [ "$MODE" = "status" ]; then
    exit 0
  fi

  confirm "Proceed with installing calico-shell and writing backed-up default configs?" || exit 0

  install_package
  save_installer_metadata
  configure_default_plugins
  configure_wms

  cat <<EOF

Done! calico-shell has been installed and configured.
  - Default plugins enabled : liuguang, hyprland
  - Open settings           : ${SHELL_BIN} settings
  - Restore original configs: ${STATE_DIR}/install.sh --restore
  - Full rollback+uninstall : ${STATE_DIR}/install.sh --restore --uninstall
EOF
}

main "$@"
