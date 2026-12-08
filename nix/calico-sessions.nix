# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Calico sessions on niri, COSMIC (cosmic-comp) and umbriel
# (docs/compositors.md, "Sessions").
# Each session has one desktop entry in share/wayland-sessions and one start
# script. The seat launcher runs the start script as the session user. The
# start script sets the desktop names and starts the compositor. The
# compositor starts calico-shell through calico-shell-session. The session
# ends when the compositor exits.
{
  pkgs,
  lib,
  # The calico-shell program of the sessions.
  shellBin,
}:
let
  niri = pkgs.niri;
  # cosmic-comp 1.12.0, also when the nixpkgs of the consumer has an older one.
  cosmicComp =
    if lib.versionOlder pkgs.cosmic-comp.version "1.12.0" then
      pkgs.callPackage ./cosmic-comp.nix { }
    else
      pkgs.cosmic-comp;
  umbriel = pkgs.callPackage ./umbriel.nix { };

  # calico-shell for the length of the session. The compositor starts this
  # script. The seat launcher sets CALICO_LOGIN_LOCK=1 when the session must
  # start locked. The shell locks only at its first start in a session
  # (marker session-started), so a restart after a crash does not lock again.
  # A crash restarts the shell after 1 s. After 5 crashes in 120 s the script
  # stops. A crash while the screen is locked does not count: the lock screen
  # must come back. On cosmic-comp, the end of this script ends the session.
  shellSession = pkgs.writeShellScript "calico-shell-session" ''
    ${pkgs.dbus}/bin/dbus-update-activation-environment --systemd WAYLAND_DISPLAY \
      XDG_CURRENT_DESKTOP XDG_SESSION_DESKTOP XDG_SESSION_TYPE \
      XCURSOR_THEME XCURSOR_SIZE GDK_BACKEND QT_QPA_PLATFORM ELECTRON_OZONE_PLATFORM_HINT \
      QT_IM_MODULES XMODIFIERS FCITX_NO_X11 \
      ${"$"}{NIRI_SOCKET:+NIRI_SOCKET} ${"$"}{UMBRIEL_SOCKET:+UMBRIEL_SOCKET} >/dev/null 2>&1 || true
    # Start fcitx5 when present in PATH so standalone niri/COSMIC/umbriel sessions
    # have a Wayland zwp_input_method_v2 provider even without systemd autostart.
    if command -v fcitx5 >/dev/null 2>&1 && ! ${pkgs.procps}/bin/pgrep -u "$(${pkgs.coreutils}/bin/id -u)" -x fcitx5 >/dev/null 2>&1; then
      fcitx5 -d >/dev/null 2>&1 &
    fi
    lock=""
    [ "${"$"}{CALICO_LOGIN_LOCK:-0}" = 1 ] && lock=--lock-on-start
    sock="${"$"}{XDG_RUNTIME_DIR:-}/${"$"}{WAYLAND_DISPLAY:-}"
    crashes=""
    while :; do
      ${shellBin} run $lock
      code=$?
      [ "$code" -eq 0 ] && exit 0
      # The compositor is gone: the session ends.
      [ -S "$sock" ] || exit "$code"
      if [ ! -e "$XDG_RUNTIME_DIR/calico-shell/locked" ]; then
        now=$(${pkgs.coreutils}/bin/date +%s)
        keep=""
        for t in $crashes; do
          [ "$t" -ge $((now - 120)) ] && keep="$keep $t"
        done
        crashes="$keep $now"
        set -- $crashes
        if [ "$#" -ge 5 ]; then
          echo "calico-shell-session: calico-shell crashed 5 times in 120 s; stop" >&2
          exit "$code"
        fi
      fi
      ${pkgs.coreutils}/bin/sleep 1
    done
  '';

  # The start script of one session.
  mkStart =
    {
      id,
      desktop,
      run,
    }:
    pkgs.writeShellScript "calico-${id}-session" ''
      # The driver of calico-shell follows the compositor (detect() in
      # shell/src/compositor/api.zig): remove the variables of other compositors.
      unset HYPRLAND_INSTANCE_SIGNATURE NIRI_SOCKET UMBRIEL_SOCKET SWAYSOCK
      export XDG_CURRENT_DESKTOP="${desktop}:Calico" XDG_SESSION_DESKTOP=${desktop}
      export XDG_SESSION_TYPE=wayland DESKTOP_SESSION=calico-${id}
      export GDK_BACKEND=wayland,x11 QT_QPA_PLATFORM="wayland;xcb"
      export QT_IM_MODULES="wayland;fcitx;ibus" XMODIFIERS=@im=fcitx
      export SDL_VIDEODRIVER=wayland CLUTTER_BACKEND=wayland
      export ELECTRON_OZONE_PLATFORM_HINT=auto MOZ_ENABLE_WAYLAND=1
      export XCURSOR_THEME="''${XCURSOR_THEME:-Bibata-Modern-Ice}"
      export XCURSOR_SIZE="''${XCURSOR_SIZE:-32}"
      for d in "$HOME/.local/bin" "$HOME/.nix-profile/bin" "/etc/profiles/per-user/''${USER:-$(${pkgs.coreutils}/bin/id -un 2>/dev/null)}/bin"; do
        [ -d "$d" ] && case ":$PATH:" in *":$d:"*) ;; *) PATH="$d:$PATH" ;; esac
      done
      export PATH
      [ -d /tmp/.X11-unix ] || ${pkgs.coreutils}/bin/mkdir -m 1777 -p /tmp/.X11-unix 2>/dev/null || true
      # A new session: calico-shell can lock again at its first start.
      rm -f "${"$"}{XDG_RUNTIME_DIR:-/nonexistent}/calico-shell/session-started" \
        "${"$"}{XDG_RUNTIME_DIR:-/nonexistent}/calico-shell/locked"
      ${run}
    '';

  # niri: the default configuration of niri without its programs at start
  # (waybar), then the Calico binds of plugins/niri/calico.kdl. niri -c reads
  # only the session file, so the user file ~/.config/niri/config.kdl is not used.
  niriDefault = pkgs.runCommand "calico-niri-default.kdl" { } ''
    sed \
      -e '/^[[:space:]]*spawn-at-startup/d' \
      -e '/^[[:space:]]*spawn-sh-at-startup/d' \
      -e 's|//[[:space:]]*skip-at-startup|skip-at-startup|' \
      -e 's|^[[:space:]]*//[[:space:]]*prefer-no-csd|prefer-no-csd|' \
      -e 's|spawn "alacritty"|spawn "ghostty"|' \
      -e 's|spawn "fuzzel"|spawn "${shellBin}" "launcher" "toggle"|' \
      -e 's|spawn "swaylock"|spawn "${shellBin}" "lock"|' \
      ${niri.src}/resources/default-config.kdl >$out
  '';
  niriCalico = pkgs.runCommand "calico-niri-binds.kdl" { } ''
    sed -e '/^[[:space:]]*spawn-at-startup/d' -e 's|spawn "calico-shell"|spawn "${shellBin}"|' \
      ${../plugins/niri/calico.kdl} >$out
  '';
  niriConfig = pkgs.writeText "calico-niri.kdl" ''
    // Calico session on niri. niri reads only this file (niri -c).
    include "${niriDefault}"
    include "${niriCalico}"
    spawn-at-startup "${shellSession}"
    binds {
        Mod+Return { spawn "ghostty"; }
        Mod+E { spawn "luciole"; }
        Alt+Shift+Tab { spawn "${shellBin}" "switcher" "prev"; }
        Mod+Shift+Escape { quit skip-confirmation=true; }
    }
    // Settings of the user for the Calico niri session.
    include optional=true "~/.config/niri/calico.kdl"
    // The appearance settings that calico-shell writes. Keep this line last.
    include optional=true "~/.config/calico-shell/appearance.kdl"
  '';

  # cosmic-comp: system shortcuts seeded when the user has no file yet.
  cosmicActions = pkgs.runCommand "calico-cosmic-system-actions" { } ''
    sed 's|"calico-shell |"'"${shellBin}"' |g' ${../plugins/cosmic/system_actions.ron} >$out
  '';

  # umbriel: the packaged configuration, then calico-shell commands in place
  # of its Noctalia commands. The tables merge by key.
  umbrielBinds = pkgs.writeText "calico-umbriel-binds.toml" ''
    [keybinds]
    "Mod+Return" = { action = "spawn ghostty", repeat = false }
    "Mod+E" = { action = "spawn luciole", repeat = false }
    "Mod+Comma" = { action = "spawn ${shellBin} settings", repeat = false }
    "Mod" = "spawn ${shellBin} launcher toggle"
    "Mod+Slash" = { action = "spawn ${shellBin} launcher toggle", repeat = false }
    "Mod+V" = { action = "spawn ${shellBin} clipboard toggle", repeat = false }
    "Alt+Tab" = { action = "spawn ${shellBin} switcher next", repeat = false }
    "Alt+Shift+Tab" = { action = "spawn ${shellBin} switcher prev", repeat = false }
    "Mod+Alt+L" = { action = "spawn ${shellBin} lock", repeat = false }
    "XF86AudioRaiseVolume" = { action = "spawn ${shellBin} volume up", allow_when_locked = true }
    "XF86AudioLowerVolume" = { action = "spawn ${shellBin} volume down", allow_when_locked = true }
    "XF86AudioMute" = { action = "spawn ${shellBin} volume mute", allow_when_locked = true, repeat = false }
    "XF86AudioPlay" = { action = "spawn playerctl play-pause", allow_when_locked = true, repeat = false }
    "XF86AudioNext" = { action = "spawn playerctl next", allow_when_locked = true }
    "XF86AudioPrev" = { action = "spawn playerctl previous", allow_when_locked = true }
    "XF86MonBrightnessUp" = { action = "spawn brightnessctl set +5%", allow_when_locked = true }
    "XF86MonBrightnessDown" = { action = "spawn brightnessctl set 5%-", allow_when_locked = true }
  '';
  umbrielConfig = pkgs.writeText "calico-umbriel.toml" ''
    # Calico session on umbriel. umbriel reads only this file (umbriel -c).
    # This file is applied last, so its autostart replaces the others.
    [general]
    autostart = ["${shellSession}"]
    show_cheatsheet = false

    [[window_rule]]
    match.app_id = "^calico\\.drop\\."
    default_floating = true

    [[layer_rule]]
    match.namespace = "^calico-(bar|dock|popup|menu|notifications|osd|launcher|clipboard|ime|switcher)$"
    blur = true
    blur_ignore_alpha = 0.12

    [[layer_rule]]
    match.namespace = "^calico-(dock|popup|menu|notifications|osd|launcher|clipboard|ime|switcher)$"
    blur_optimized = false

    [include]
    files = ["${umbriel}/share/umbriel/config.toml", "${umbrielBinds}"]

    # Settings of the user, and the window rules that calico-shell writes.
    [include.optional]
    files = ["~/.config/umbriel/calico.toml", "~/.config/calico-shell/window-rules.umbriel.toml"]
  '';

  sessions = {
    niri = {
      name = "Calico (niri)";
      desktop = "niri";
      start = mkStart {
        id = "niri";
        desktop = "niri";
        run = ''
          export RADV_DEBUG="''${RADV_DEBUG:+''${RADV_DEBUG},}nodcc"
          ${lib.optionalString (pkgs ? xwayland-satellite) ''
            export PATH="${pkgs.xwayland-satellite}/bin:$PATH"
          ''}
          exec ${niri}/bin/niri -c ${niriConfig}
        '';
      };
    };
    cosmic = {
      name = "Calico (COSMIC)";
      desktop = "COSMIC";
      # cosmic-comp runs its argument and stops when that program ends.
      start = mkStart {
        id = "cosmic";
        desktop = "COSMIC";
        run = ''
          export RADV_DEBUG="''${RADV_DEBUG:+''${RADV_DEBUG},}nodcc"
          ${lib.optionalString (pkgs ? xwayland) ''
            export PATH="${pkgs.xwayland}/bin:$PATH"
          ''}
          actions="''${XDG_CONFIG_HOME:-$HOME/.config}/cosmic/com.system76.CosmicSettings.Shortcuts/v1/system_actions"
          if [ ! -e "$actions" ]; then
            ${pkgs.coreutils}/bin/mkdir -p "$(${pkgs.coreutils}/bin/dirname "$actions")"
            ${pkgs.coreutils}/bin/cp "${cosmicActions}" "$actions"
            ${pkgs.coreutils}/bin/chmod 0644 "$actions"
          fi
          exec ${cosmicComp}/bin/cosmic-comp ${shellSession}
        '';
      };
    };
    umbriel = {
      name = "Calico (umbriel)";
      desktop = "umbriel";
      start = mkStart {
        id = "umbriel";
        desktop = "umbriel";
        run = "exec ${umbriel}/bin/umbriel -c ${umbrielConfig}";
      };
    };
  };

  # share/wayland-sessions/calico-<id>.desktop for each session.
  entries = pkgs.runCommand "calico-session-entries" { } (
    ''
      mkdir -p $out/share/wayland-sessions
    ''
    + lib.concatStrings (
      lib.mapAttrsToList (id: s: ''
        cat >$out/share/wayland-sessions/calico-${id}.desktop <<'EOF'
        [Desktop Entry]
        Name=${s.name}
        Comment=Calico desktop on ${id}
        Exec=${s.start}
        Type=Application
        DesktopNames=${s.desktop};Calico
        EOF
      '') sessions
    )
  );
in
{
  inherit
    niri
    cosmicComp
    umbriel
    shellSession
    niriConfig
    umbrielConfig
    entries
    ;
  starts = lib.mapAttrs (_: s: s.start) sessions;
}
