#!/bin/sh
# Write the plugin options to the 流光 configuration and reload the daemon.
for d in "$HOME/.local/bin" "$HOME/.nix-profile/bin" "/etc/profiles/per-user/${USER:-$(id -un 2>/dev/null)}/bin"; do
    [ -d "$d" ] && case ":$PATH:" in *":$d:"*) ;; *) PATH="$d:$PATH" ;; esac
done
export PATH
cfg=${XDG_CONFIG_HOME:-$HOME/.config}/liuguang/config.toml
[ -f "$cfg" ] || exit 0

# set_key SECTION KEY VALUE: replace KEY in [SECTION] (VALUE is TOML text).
set_key() {
  tmp="$cfg.calico-tmp"
  awk -v sec="[$1]" -v key="$2" -v val="$3" '
    /^\[/ { insec = ($0 == sec) }
    insec && $0 ~ "^" key "[ ]*=" { print key " = " val; next }
    { print }
  ' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
}

set_key slideshow enabled "$CALICO_OPT_SLIDESHOW"
set_key slideshow interval_seconds "$CALICO_OPT_INTERVAL"
if [ "$CALICO_OPT_EFFECT" = "none" ]; then
  set_key transition enabled false
else
  set_key transition enabled true
  set_key transition effect "\"$CALICO_OPT_EFFECT\""
fi
set_key media video_fps_limit "$CALICO_OPT_FPS"
set_key performance pause_on_fullscreen "$CALICO_OPT_PAUSE_FULLSCREEN"
set_key media mute "$CALICO_OPT_MUTE"
liuguangctl reload >/dev/null 2>&1 || true
