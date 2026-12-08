#!/bin/sh
# Applet state and menu of the Looking Glass plugin (one key=value per line).
ws=${CALICO_OPT_WORKSPACE:-9}
if pgrep -f looking-glass-client >/dev/null 2>&1; then
  echo "badge=●"
  echo "detail=Looking Glass：正在运行（工作区 $ws）"
  echo "menu=显示 Looking Glass|./open.sh"
  echo "menu=关闭 Looking Glass|pkill -f looking-glass-client"
else
  echo "detail=Looking Glass：未运行"
  echo "menu=打开 Looking Glass|./open.sh"
fi
