#!/bin/sh
# Applet state and menu of the 流光 plugin (one key=value per line).
for d in "$HOME/.local/bin" "$HOME/.nix-profile/bin" "/etc/profiles/per-user/${USER:-$(id -un 2>/dev/null)}/bin"; do
    [ -d "$d" ] && case ":$PATH:" in *":$d:"*) ;; *) PATH="$d:$PATH" ;; esac
done
export PATH
if out=$(liuguangctl status 2>/dev/null); then
  case "$out" in
    *paused*|*暂停*) echo "badge=Ⅱ"; echo "detail=流光：已暂停" ;;
    *) echo "detail=流光：正在播放" ;;
  esac
  echo "menu=下一张|liuguangctl next"
  echo "menu=暂停|liuguangctl pause"
  echo "menu=继续|liuguangctl resume"
  echo "menu=只放当前这一张|liuguangctl pin"
else
  echo "detail=流光：未运行"
fi
echo "menu=打开流光|liuguang-gui"
