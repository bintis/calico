#!/bin/sh
# Wallpaper provider commands of the 流光 (liuguang) plugin.
# The shell runs "./wallpaper.sh <verb> [media]" (see docs/plugins.md).
#   start   start the daemon (the shell waits for the control socket)
#   stop    stop the daemon so its bottom layer unmaps
#   apply   show the media file in $2
#   resume  show the last media again
#   media   print the media path from the daemon state file
for d in "$HOME/.local/bin" "$HOME/.nix-profile/bin" "/etc/profiles/per-user/${USER:-$(id -un 2>/dev/null)}/bin"; do
    [ -d "$d" ] && case ":$PATH:" in *":$d:"*) ;; *) PATH="$d:$PATH" ;; esac
done
export PATH
run_dir=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/liuguang
state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/liuguang
sock=$run_dir/control.sock

# List the daemon processes of this user. Match the base name of argv[0]
# ("liuguang" or the Nix wrapper ".liuguang-wrapped"), not liuguangctl.
pids() {
    pgrep -u "$(id -u)" -f '^([^ ]*/)?\.?liuguang(-wrapped)?( |$)' 2>/dev/null
}

ensure_running() {
    if [ -n "$(pids)" ] && liuguangctl --persona user status >/dev/null 2>&1; then
        return 0
    fi
    if [ -z "$(pids)" ]; then
        rm -f "$sock"
    else
        sleep 0.1
        if [ -S "$sock" ] && liuguangctl --persona user status >/dev/null 2>&1; then
            return 0
        fi
        for p in $(pids); do kill -TERM "$p" 2>/dev/null; done
        rm -f "$sock"
    fi
    setsid -f liuguang --backend wayland --persona user >/dev/null 2>&1 </dev/null
    i=0
    while [ "$i" -lt 15 ]; do
        if [ -S "$sock" ] && liuguangctl --persona user status >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.1
        i=$((i + 1))
    done
    return 1
}

case "$1" in
start)
    # Remove a stale socket of a crashed daemon before the start.
    [ -n "$(pids)" ] || rm -f "$sock"
    setsid -f liuguang --backend wayland --persona user >/dev/null 2>&1 </dev/null
    ;;
stop)
    for p in $(pids); do kill -TERM "$p" 2>/dev/null; done
    rm -f "$sock"
    ;;
apply)
    [ -n "$2" ] || exit 0
    ensure_running || exit 1
    # Set and resume in order, so a paused daemon does not stay on the old frame.
    liuguangctl --persona user set --fit cover --pin "$2" &&
        liuguangctl --persona user resume
    ;;
resume)
    ensure_running || exit 1
    liuguangctl --persona user resume
    ;;
media)
    f=$state_dir/state.json
    [ -f "$f" ] || exit 0
    if command -v jq >/dev/null 2>&1; then
        jq -r '.media // empty' "$f"
    else
        sed -n 's/.*"media"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$f" | head -n 1
    fi
    ;;
esac
