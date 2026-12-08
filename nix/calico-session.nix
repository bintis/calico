# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Standalone Calico session stack (no COSMIC shell):
# - Hyprland 0.57.2 without XWayland (preserving consumer patches like audio-only output,
#   and ensuring Calico's IME popup motion & acrylic skip_layers patches are present)
# - ABI-matched hyprbars plugin with direct close/maximize/minimize actions
# - ABI-matched hymission plugin (Mission Control overview)
# - Calico sessions on niri, cosmic-comp 1.12.0 and umbriel 0.1.0 (calico-sessions.nix)
# - System org.freedesktop.login1 power & suspend-lock shim (seatd, no elogind)
# - Screenshot helpers (grim + slurp + hyprpicker) and Calico portal configuration
{ pkgs, lib }:

let
  baseHyprland = pkgs.hyprland.override { enableXWayland = false; };
  calicoBasePatches = [
    ../patches/hyprland/hyprland-ime-popup-motion.patch
    ../patches/hyprland/hyprland-acrylic-skip-layers.patch
  ];
  hasPatch =
    pkg: patch:
    builtins.any (p: lib.hasSuffix (baseNameOf (toString patch)) (toString p)) (
      pkg.patches or [ ]
    );
  applyMissingPatches =
    pkg: patches:
    let
      missing = builtins.filter (p: !(hasPatch pkg p)) patches;
    in
    if missing == [ ] then
      pkg
    else
      pkg.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ missing;
      });

  hyprlandBaseCalico = applyMissingPatches baseHyprland calicoBasePatches;
  hyprlandCalico = applyMissingPatches hyprlandBaseCalico [
    ../patches/hyprland/hyprland-ime-cursor-rect.patch
  ];

  hyprbarsCalico =
    (pkgs.hyprlandPlugins.override {
      hyprland = hyprlandCalico;
    }).hyprbars.overrideAttrs
      (old: {
        pname = "hyprbars-calico";
        patches = (old.patches or [ ]) ++ [
          ../patches/hyprbars/hyprbars-direct-actions.patch
        ];
        postPatch = (old.postPatch or "") + ''
          if grep -q 'file(GLOB_RECURSE SRC "\*\.cpp")' CMakeLists.txt; then
            substituteInPlace CMakeLists.txt \
              --replace-fail 'file(GLOB_RECURSE SRC "*.cpp")' \
                'set(SRC main.cpp barDeco.cpp BarPassElement.cpp)'
          fi
        '';
      });

  hymissionCalico = pkgs.callPackage ./hymission.nix {
    hyprlandPlugins = pkgs.hyprlandPlugins.override {
      hyprland = hyprlandCalico;
    };
  };

  hyprImeCursor = pkgs.callPackage ./hypr-ime-cursor.nix {
    hyprlandPlugins = pkgs.hyprlandPlugins.override {
      hyprland = hyprlandBaseCalico;
    };
  };

  fcitx5Calico = pkgs.callPackage ./fcitx5-calico.nix { };
  fcitx5CalicoGrid = pkgs.callPackage ./fcitx5-calico-grid.nix { fcitx5 = fcitx5Calico; };

  # Translucent Materia GTK theme; Calico writes its color file at runtime.
  materiaTransWal = pkgs.callPackage ./materia-dark-trans-compact-wal.nix { };

  # NeoLine icon themes: the Calico icon sets.
  neolineIcons = pkgs.callPackage ./neoline-icons.nix { };

  calicoFcitx5 = pkgs.writeShellScript "calico-fcitx5" ''
    export FCITX_NO_X11=1
    export FCITX_ADDON_DIRS="${fcitx5Calico}/lib/fcitx5:${fcitx5CalicoGrid}/lib/fcitx5''${FCITX_ADDON_DIRS:+:$FCITX_ADDON_DIRS}"
    export XDG_DATA_DIRS="${fcitx5Calico}/share:${fcitx5CalicoGrid}/share''${XDG_DATA_DIRS:+:$XDG_DATA_DIRS}"
    exec ${fcitx5Calico}/bin/fcitx5 \
      --disable=xcb,xim,classicui,virtualkeyboard,quickphrase,spell,unicode,clipboard,waylandegl,fcitx4frontend \
      "$@"
  '';

  calicoLogin1Shim = pkgs.stdenv.mkDerivation {
    pname = "calico-login1-shim";
    version = "0.1.0";
    dontUnpack = true;
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ pkgs.glib pkgs.linux-pam ];
    buildPhase = ''
      $CC -O2 -Wall -Wextra \
        $(pkg-config --cflags gio-2.0 gio-unix-2.0) \
        -o calico-login1-shim ${../src/calico-login1-shim.c} \
        $(pkg-config --libs gio-2.0 gio-unix-2.0) -lpam
    '';
    installPhase = ''
      install -Dm755 calico-login1-shim "$out/bin/calico-login1-shim"
      mkdir -p "$out/share/dbus-1/system.d"
      cat > "$out/share/dbus-1/system.d/org.freedesktop.login1.conf" <<'EOF'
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
    '';
  };

  # User and session choice of the seat launcher. The launcher runs as root:
  #   eval "$(calico-login-select pick DEFAULT_USER)"
  #   calico-login-select record "$$"
  # pick prints exported CALICO_LOGIN_{USER,UID,GID,HOME,SESSION,EXEC,LOCK}. Order:
  # a fresh <dir>/next (org.calico.Login wrote it after a PAM check: LOCK=0),
  # else the last choice, else DEFAULT_USER with the Calico session (LOCK=1).
  # record writes <dir>/current for org.calico.Login and the last choice.
  # <dir> is /run/calico/login (CALICO_LOGIN_DIR, CALICO_LOGIN_STATE: tests).
  calicoLoginSelect = pkgs.writeShellScript "calico-login-select" ''
    set -eu
    export PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.getent pkgs.gnused ]}:$PATH
    dir=''${CALICO_LOGIN_DIR:-/run/calico/login}
    state=''${CALICO_LOGIN_STATE:-/var/lib/calico/login}
    me=$(id -u)

    valid_id() {
      case "$1" in ""|.*|*[!A-Za-z0-9._-]*) return 1 ;; esac
      [ "''${#1}" -le 32 ]
    }
    field() { sed -n "s/^$1=//p" "$2" 2>/dev/null | head -n 1; }
    defs() { sed -n "s/^[[:space:]]*$1[[:space:]]\+\([0-9]\+\).*/\1/p" /etc/login.defs 2>/dev/null | tail -n 1; }

    # "uid gid home" of a regular account with a login shell.
    user_info() {
      ent=$(getent passwd "$1") || return 1
      IFS=: read -r _ _ uid gid _ home shell <<EOF
    $ent
    EOF
      min=$(defs UID_MIN); max=$(defs UID_MAX)
      [ "$uid" -ge "''${min:-1000}" ] && [ "$uid" -le "''${max:-60000}" ] || return 1
      case "$shell" in /*) ;; *) return 1 ;; esac
      case "''${shell##*/}" in nologin|false) return 1 ;; esac
      [ -x "$shell" ] || return 1
      printf '%s %s %s\n' "$uid" "$gid" "$home"
    }

    # The Exec line of a session entry (field codes removed).
    session_exec() {
      for share in "$3/.nix-profile/share" "/etc/profiles/per-user/$2/share" \
          /run/current-system/sw/share /usr/local/share /usr/share; do
        f="$share/wayland-sessions/$1.desktop"
        [ -r "$f" ] || continue
        line=$(sed -n '/^\[Desktop Entry\]/,/^\[/s/^Exec[[:space:]]*=[[:space:]]*//p' "$f" | head -n 1)
        line=$(printf '%s' "$line" | sed 's/[[:space:]]*%[fFuUdDnNickvm]//g')
        [ -n "$line" ] || return 1
        printf '%s\n' "$line"
        return 0
      done
      return 1
    }

    put() { printf "export %s='%s'\n" "$1" "$(printf '%s' "$2" | sed "s/'/'\\\\'''/g")"; }

    pick() {
      default=$1 user="" session="" lock=1
      if [ -f "$dir/next" ] && [ "$(stat -c %u "$dir/next")" = "$me" ]; then
        user=$(field user "$dir/next"); session=$(field session "$dir/next")
        t=$(field time "$dir/next"); now=$(date +%s)
        rm -f "$dir/next"
        age=$(( now - ''${t:-0} ))
        if [ "$age" -ge 0 ] && [ "$age" -le 120 ]; then lock=0; else user=""; session=""; fi
      fi
      if [ -z "$user" ] && [ -r "$state/last" ]; then
        user=$(field user "$state/last"); session=$(field session "$state/last")
      fi
      [ -n "$user" ] || user=$default
      [ -n "$session" ] || session=calico
      if ! info=$(user_info "$user"); then
        user=$default session=calico lock=1
        ent=$(getent passwd "$user")
        info=$(printf '%s\n' "$ent" | sed 's/^[^:]*:[^:]*:\([^:]*\):\([^:]*\):[^:]*:\([^:]*\):.*/\1 \2 \3/')
      fi
      set -- $info
      exec_line=""
      if [ "$session" != calico ]; then
        if ! valid_id "$session" || ! exec_line=$(session_exec "$session" "$user" "$3"); then
          session=calico exec_line="" lock=1
        fi
      fi
      if [ "$me" = 0 ]; then install -d -m 0700 -o "$1" -g "$2" "/run/user/$1"; fi
      put CALICO_LOGIN_USER "$user"
      put CALICO_LOGIN_UID "$1"
      put CALICO_LOGIN_GID "$2"
      put CALICO_LOGIN_HOME "$3"
      put CALICO_LOGIN_SESSION "$session"
      put CALICO_LOGIN_EXEC "$exec_line"
      put CALICO_LOGIN_LOCK "$lock"
    }

    record() {
      mkdir -p -m 0755 "$dir" "$state"
      printf 'user=%s\nuid=%s\nsession=%s\npid=%s\n' "$CALICO_LOGIN_USER" "$CALICO_LOGIN_UID" \
        "$CALICO_LOGIN_SESSION" "$1" > "$dir/current.tmp"
      chmod 0644 "$dir/current.tmp"
      mv -f "$dir/current.tmp" "$dir/current"
      printf 'user=%s\nsession=%s\n' "$CALICO_LOGIN_USER" "$CALICO_LOGIN_SESSION" > "$state/last.tmp"
      mv -f "$state/last.tmp" "$state/last"
    }

    case "''${1:-}" in
      pick) pick "''${2:?default user}" ;;
      record) record "''${2:?session leader pid}" ;;
      *) echo "usage: calico-login-select pick DEFAULT_USER | record PID" >&2; exit 2 ;;
    esac
  '';

  # The Calico session entry. The seat launcher starts the id "calico" with
  # its own session script; other display managers use Exec.
  calicoSessionEntry = pkgs.writeTextDir "share/wayland-sessions/calico.desktop" ''
    [Desktop Entry]
    Name=Calico (Hyprland)
    Comment=Calico desktop on Hyprland
    Exec=${hyprlandCalico}/bin/Hyprland --config ${calicoConfig}/etc/xdg/calico/hyprland.lua
    Type=Application
    DesktopNames=Calico;Hyprland
  '';

  # Region screenshot to clipboard (freezes screen via hyprpicker first so open popups stay visible).
  screenshotClipCommand = pkgs.writeShellScript "calico-screenshot-clip" ''
    picker=""
    cleanup() {
      [ -n "$picker" ] && kill "$picker" 2>/dev/null
    }
    trap cleanup EXIT

    sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock"
    if [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && [ -S "$sock" ]; then
      ${pkgs.coreutils}/bin/timeout 2 ${pkgs.socat}/bin/socat -u UNIX-CONNECT:"$sock" - \
        | ${pkgs.gnugrep}/bin/grep -m1 -q '^openlayer>>hyprpicker$' &
      waiter=$!
      ${pkgs.coreutils}/bin/sleep 0.05
      ${pkgs.hyprpicker}/bin/hyprpicker -r -z >/dev/null 2>&1 &
      picker=$!
      wait "$waiter"
    else
      ${pkgs.hyprpicker}/bin/hyprpicker -r -z >/dev/null 2>&1 &
      picker=$!
      ${pkgs.coreutils}/bin/sleep 0.3
    fi

    geometry="$(${pkgs.slurp}/bin/slurp)" || exit 0
    [ -n "$geometry" ] || exit 0
    ${pkgs.grim}/bin/grim -g "$geometry" - \
      | ${pkgs.wl-clipboard}/bin/wl-copy --type image/png
  '';

  # Region screenshot to file + clipboard (D7: Super+Print).
  screenshotRegionCommand = pkgs.writeShellScript "calico-screenshot-region" ''
    picker=""
    cleanup() {
      [ -n "$picker" ] && kill "$picker" 2>/dev/null
    }
    trap cleanup EXIT

    sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock"
    if [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && [ -S "$sock" ]; then
      ${pkgs.coreutils}/bin/timeout 2 ${pkgs.socat}/bin/socat -u UNIX-CONNECT:"$sock" - \
        | ${pkgs.gnugrep}/bin/grep -m1 -q '^openlayer>>hyprpicker$' &
      waiter=$!
      ${pkgs.coreutils}/bin/sleep 0.05
      ${pkgs.hyprpicker}/bin/hyprpicker -r -z >/dev/null 2>&1 &
      picker=$!
      wait "$waiter"
    else
      ${pkgs.hyprpicker}/bin/hyprpicker -r -z >/dev/null 2>&1 &
      picker=$!
      ${pkgs.coreutils}/bin/sleep 0.3
    fi

    geometry="$(${pkgs.slurp}/bin/slurp)" || exit 0
    [ -n "$geometry" ] || exit 0
    dir="$(${pkgs.xdg-user-dirs}/bin/xdg-user-dir PICTURES 2>/dev/null)"
    [ -n "$dir" ] && [ "$dir" != "$HOME" ] || dir="$HOME/Pictures"
    dir="$dir/Screenshots"
    ${pkgs.coreutils}/bin/mkdir -p "$dir"
    file="$dir/Screenshot_$(${pkgs.coreutils}/bin/date +%Y-%m-%d_%H-%M-%S).png"
    ${pkgs.grim}/bin/grim -g "$geometry" "$file" || exit 1
    ${pkgs.wl-clipboard}/bin/wl-copy --type image/png < "$file"
    ${pkgs.libnotify}/bin/notify-send -a "Calico" -i "$file" "Screenshot" "$file" || true
  '';

  # Full screenshot of the focused output (Print).
  screenshotFullCommand = pkgs.writeShellScript "calico-screenshot-full" ''
    output="$(${hyprlandCalico}/bin/hyprctl monitors -j 2>/dev/null \
      | ${pkgs.jq}/bin/jq -r '.[] | select(.focused) | .name' 2>/dev/null)"
    dir="$(${pkgs.xdg-user-dirs}/bin/xdg-user-dir PICTURES 2>/dev/null)"
    [ -n "$dir" ] && [ "$dir" != "$HOME" ] || dir="$HOME/Pictures"
    dir="$dir/Screenshots"
    ${pkgs.coreutils}/bin/mkdir -p "$dir"
    file="$dir/Screenshot_$(${pkgs.coreutils}/bin/date +%Y-%m-%d_%H-%M-%S).png"
    if [ -n "$output" ]; then
      ${pkgs.grim}/bin/grim -o "$output" "$file" || exit 1
    else
      ${pkgs.grim}/bin/grim "$file" || exit 1
    fi
    ${pkgs.wl-clipboard}/bin/wl-copy --type image/png < "$file"
    ${pkgs.libnotify}/bin/notify-send -a "Calico" -i "$file" "Screenshot" "$file" || true
  '';

  mkWorkspaceSwitch =
    direction:
    pkgs.writeShellScript
      "calico-workspace-switch-${lib.replaceStrings [ "+" "-" ] [ "plus" "minus" ] direction}"
      ''
        ${hyprlandCalico}/bin/hyprctl dispatch 'hl.dsp.focus({ workspace = "${direction}" })' >/dev/null
        name="$(${hyprlandCalico}/bin/hyprctl activeworkspace -j | ${pkgs.jq}/bin/jq -r '.name')"
        ${pkgs.libnotify}/bin/notify-send \
          -a "Calico" \
          -h "string:x-canonical-private-synchronous:calico-workspace-switch" \
          -t 1100 \
          "Space $name"
      '';

  calicoConfig = pkgs.runCommand "calico-config" { } ''
    mkdir -p "$out/etc/xdg/calico" "$out/etc/xdg/xdg-desktop-portal"

    sed \
      -e 's|@hyprbarsPlugin@|${hyprbarsCalico}|g' \
      -e 's|@hymissionPlugin@|${hymissionCalico}|g' \
      -e 's|@calicoShellBin@|/run/current-system/sw/bin/calico-shell|g' \
      -e 's|@screenshotFullCmd@|${screenshotFullCommand}|g' \
      -e 's|@screenshotRegionCmd@|${screenshotRegionCommand}|g' \
      -e 's|@screenshotClipCmd@|${screenshotClipCommand}|g' \
      -e 's|@workspacePrevCmd@|${mkWorkspaceSwitch "r-1"}|g' \
      -e 's|@workspaceNextCmd@|${mkWorkspaceSwitch "r+1"}|g' \
      ${../config/calico.lua} > "$out/etc/xdg/calico/hyprland.lua"

    ! grep -q '@hyprbarsPlugin@\|@hymissionPlugin@\|@calicoShellBin@\|@screenshotFullCmd@\|@screenshotRegionCmd@\|@screenshotClipCmd@\|@workspacePrevCmd@\|@workspaceNextCmd@' \
      "$out/etc/xdg/calico/hyprland.lua"

    cat > "$out/etc/xdg/xdg-desktop-portal/calico-portals.conf" <<'EOF'
    [preferred]
    default=hyprland;gtk
    org.freedesktop.impl.portal.ScreenCast=hyprland
    org.freedesktop.impl.portal.Screenshot=hyprland;gtk
    org.freedesktop.impl.portal.GlobalShortcuts=hyprland
    org.freedesktop.impl.portal.Settings=gtk
    org.freedesktop.impl.portal.FileChooser=luciole;gtk
    EOF

    cat > "$out/etc/xdg/xdg-desktop-portal/umbriel-portals.conf" <<'EOF'
    [preferred]
    default=wlr;gtk
    org.freedesktop.impl.portal.ScreenCast=wlr
    org.freedesktop.impl.portal.Screenshot=wlr;gtk
    org.freedesktop.impl.portal.Settings=gtk
    org.freedesktop.impl.portal.FileChooser=luciole;gtk
    EOF
    cp "$out/etc/xdg/xdg-desktop-portal/umbriel-portals.conf" \
      "$out/etc/xdg/xdg-desktop-portal/niri-portals.conf"

    cat > "$out/etc/xdg/xdg-desktop-portal/cosmic-portals.conf" <<'EOF'
    [preferred]
    default=cosmic;gtk
    org.freedesktop.impl.portal.Settings=gtk
    org.freedesktop.impl.portal.FileChooser=luciole;gtk
    EOF
  '';

  # calico-shell with all compositor drivers (overlay calico-shell). Without
  # the overlay, the sessions use the calico-shell of the system profile.
  calicoShell = pkgs.calico-shell or null;
  shellBin =
    if calicoShell != null then
      "${calicoShell}/bin/calico-shell"
    else
      "/run/current-system/sw/bin/calico-shell";

  # The Calico sessions on niri, COSMIC and umbriel (docs/compositors.md, "Sessions").
  calicoSessions = import ./calico-sessions.nix { inherit pkgs lib shellBin; };

  calicoSuite = pkgs.runCommand "calico-suite" { } ''
    mkdir -p "$out/bin" "$out/lib/hyprland" "$out/etc" "$out/share"
    for b in ${hyprlandCalico}/bin/*; do
      ln -s "$b" "$out/bin/$(basename "$b")"
    done
    ln -s "${calicoLogin1Shim}/bin/calico-login1-shim" "$out/bin/calico-login1-shim"
    ln -s "${calicoLoginSelect}" "$out/bin/calico-login-select"
    ln -s "${screenshotFullCommand}" "$out/bin/calico-screenshot-full"
    ln -s "${screenshotRegionCommand}" "$out/bin/calico-screenshot-region"
    ln -s "${screenshotClipCommand}" "$out/bin/calico-screenshot-clip"
    ln -s "${calicoFcitx5}" "$out/bin/calico-fcitx5"
    ln -s "${hyprbarsCalico}/lib/libhyprbars.so" "$out/lib/hyprland/libhyprbars.so"
    ln -s "${hymissionCalico}/lib/libhymission.so" "$out/lib/hyprland/libhymission.so"
    cp -rs --no-preserve=mode "${calicoConfig}/etc/." "$out/etc/"
    cp -rs --no-preserve=mode "${calicoLogin1Shim}/share/." "$out/share/"
    cp -rs --no-preserve=mode "${calicoSessionEntry}/share/." "$out/share/"
    cp -rs --no-preserve=mode "${calicoSessions.entries}/share/." "$out/share/"
    ln -s "${calicoSessions.niri}/bin/niri" "$out/bin/niri"
    ln -s "${calicoSessions.cosmicComp}/bin/cosmic-comp" "$out/bin/cosmic-comp"
    ln -s "${calicoSessions.umbriel}/bin/umbriel" "$out/bin/umbriel"
    ${lib.optionalString (calicoShell != null) ''
      ln -s "${calicoShell}/bin/calico-shell" "$out/bin/calico-shell"
      ln -s "${calicoShell}/bin/calicoctl" "$out/bin/calicoctl"
    ''}
    mkdir -p "$out/lib/fcitx5" "$out/share/fcitx5/addon"
    ln -s "${fcitx5CalicoGrid}/lib/fcitx5/libcalicogrid.so" "$out/lib/fcitx5/libcalicogrid.so"
    ln -s "${fcitx5CalicoGrid}/share/fcitx5/addon/calicogrid.conf" "$out/share/fcitx5/addon/calicogrid.conf"
    mkdir -p "$out/share/themes"
    for t in ${materiaTransWal}/share/themes/*; do
      ln -s "$t" "$out/share/themes/$(basename "$t")"
    done
    mkdir -p "$out/share/icons"
    for t in ${neolineIcons}/share/icons/*; do
      ln -s "$t" "$out/share/icons/$(basename "$t")"
    done
  '';
in
{
  inherit
    hyprlandCalico
    hyprbarsCalico
    hymissionCalico
    hyprImeCursor
    fcitx5Calico
    fcitx5CalicoGrid
    calicoFcitx5
    calicoLogin1Shim
    calicoLoginSelect
    materiaTransWal
    neolineIcons
    calicoConfig
    calicoSessions
    calicoSuite
    ;
}
