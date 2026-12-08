#!/bin/sh
# Starts Looking Glass, or shows its workspace when it runs already.
# The shell moves the Looking Glass window to the reserved workspace
# (plugin.toml, workspace.* keys). This script does not place the window.
ws=${CALICO_OPT_WORKSPACE:-9}
if ! pgrep -f looking-glass-client >/dev/null 2>&1; then
  command -v looking-glass-client >/dev/null 2>&1 || exit 0
  if [ "${CALICO_OPT_FULLSCREEN:-true}" = "true" ]; then
    looking-glass-client -F >/dev/null 2>&1 &
  else
    looking-glass-client >/dev/null 2>&1 &
  fi
fi
case "$ws" in
  [1-9] | 1[0-6]) hyprctl dispatch "hl.dsp.focus({ workspace = $ws })" >/dev/null 2>&1 ;;
esac
exit 0
