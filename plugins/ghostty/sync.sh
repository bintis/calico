#!/bin/sh
# Ghostty plugin: the background of Ghostty follows the shell.
#
# The shell runs this script each second (plugin.toml: interval_ms) with the
# shell appearance in CALICO_* variables (docs/plugins.md).
#
# 1. The script writes its own file, <config>/ghostty/calico-opacity, with a
#    "background" line, a "foreground" line and a "background-opacity" line.
#    The file name is from the first version of the plugin, which wrote only
#    the opacity. The name stays, because the Ghostty configuration of the
#    user has an include line for it.
# 2. The script adds one optional include line for that file to the Ghostty
#    configuration of the user. Ghostty loads an included file after the file
#    that includes it, so the values of the plugin have priority.
# 3. The script sends SIGUSR2 to the Ghostty processes of the user. Ghostty
#    then loads its configuration again.
#
# When no value changed, the script stops before step 1. That path uses only
# shell builtins (no child process).
#
# Options (plugin.toml):
#   CALICO_OPT_COLOR   "true": the background color and the text color are the
#                      colors of the shell (CALICO_THEME_BG, CALICO_THEME_FG).
#                      The input method candidate window has the same colors.
#                      "false": Ghostty uses the colors of the user.
#   CALICO_OPT_FOLLOW  "true": the background opacity follows the shell.
#                      "false": Ghostty uses the opacity of the user.
#   CALICO_OPT_SOURCE  The opacity that Ghostty follows.
#                      "panel": the opacity of the shell panels
#                      (CALICO_PANEL_OPACITY). The input method candidate
#                      window has this opacity.
#                      "slider": the opacity slider of the appearance settings
#                      (CALICO_GLASS_OPACITY).
#   CALICO_OPT_OFFSET  hundredths that are added to the opacity (-40 to 0).
#
# Test hooks (environment):
#   CALICO_GHOSTTY_SIGNAL  The command that gets the Ghostty PIDs as
#                          arguments. Default: "kill -USR2". ":" does nothing.
#   CALICO_GHOSTTY_PROC    The process directory. Default: /proc.

dir="${XDG_CONFIG_HOME:-$HOME/.config}/ghostty"
own="$dir/calico-opacity"
own_name="calico-opacity"
marker='# calico-shell plugin "ghostty": the next line loads the shell opacity. Keep both lines.'
include="config-file = ?$own_name"

# The configuration file of the user. "config" is the name in old versions.
cfg="$dir/config.ghostty"
if [ ! -e "$cfg" ] && [ ! -L "$cfg" ] && [ -e "$dir/config" ]; then
    cfg="$dir/config"
fi

# --- The lines that the file must have ("" = no line) -----------------------

# True when $1 is a color as "#rrggbb".
is_color() {
    case "$1" in
        '#'[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]) return 0 ;;
    esac
    return 1
}

want=
bg=
val=
nl='
'
if [ "${CALICO_OPT_COLOR:-true}" = "true" ]; then
    if ! is_color "${CALICO_THEME_BG:-}" || ! is_color "${CALICO_THEME_FG:-}"; then
        echo "detail=Ghostty：CALICO_THEME_BG 或 CALICO_THEME_FG 无效"
        exit 0
    fi
    bg=$CALICO_THEME_BG
    want="background = $bg${nl}foreground = $CALICO_THEME_FG"
fi
if [ "${CALICO_OPT_FOLLOW:-true}" = "true" ]; then
    # A shell without the variable of the source gives only the window opacity.
    case "${CALICO_OPT_SOURCE:-panel}" in
        slider) src=${CALICO_GLASS_OPACITY:-${CALICO_THEME_OPACITY:-}} ;;
        *) src=${CALICO_PANEL_OPACITY:-${CALICO_THEME_OPACITY:-}} ;;
    esac
    pct=
    case "$src" in
        1.00) pct=100 ;;
        0.[0-9][0-9]) pct=${src#0.}; pct=${pct#0} ;;
    esac
    if [ -z "$pct" ]; then
        echo "detail=Ghostty：外壳的不透明度无效"
        exit 0
    fi
    case "${CALICO_OPT_OFFSET:-0}" in
        0 | -[1-9] | -[1-9][0-9] | [1-9] | [1-9][0-9]) pct=$((pct + CALICO_OPT_OFFSET)) ;;
    esac
    [ "$pct" -lt 0 ] && pct=0
    [ "$pct" -gt 100 ] && pct=100
    if [ "$pct" -eq 100 ]; then
        val=1.00
    elif [ "$pct" -lt 10 ]; then
        val=0.0$pct
    else
        val=0.$pct
    fi
    want="${want:+$want$nl}background-opacity = $val"
fi

# --- The lines that the file has now ----------------------------------------

cur=
if [ -f "$own" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            '#'* | '') ;;
            *) cur="${cur:+$cur$nl}$line" ;;
        esac
    done < "$own"
fi

# True when the configuration of the user has an include line for the file.
has_include() {
    [ -r "$cfg" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        line=${line#"${line%%[! 	]*}"}
        case "$line" in
            config-file*"$own_name"*) return 0 ;;
        esac
    done < "$cfg"
    return 1
}

# Write the file of the plugin. A rename in the same directory is atomic.
write_own() {
    mkdir -p "$dir" || return 1
    tmp="$own.tmp.$$"
    {
        echo '# The calico-shell plugin "ghostty" writes this file. Do not edit it.'
        echo '# The plugin replaces the file when the appearance of the shell changes.'
        if [ -n "$want" ]; then echo "$want"; fi
    } > "$tmp" && mv -f "$tmp" "$own" && return 0
    rm -f "$tmp"
    return 1
}

# Add the include line at the end of the configuration of the user. All other
# content stays. The script does not replace a symbolic link (for example a
# file that Home Manager owns): the user must add the line.
add_include() {
    if [ -L "$cfg" ]; then return 1; fi
    tmp="$cfg.calico-tmp.$$"
    if [ -e "$cfg" ]; then
        [ -w "$cfg" ] || return 1
        cp -p "$cfg" "$tmp" || return 1
        if [ -s "$cfg" ]; then
            # Complete the last line when it has no newline. Then add an empty line.
            if [ -n "$(tail -c 1 "$cfg")" ]; then echo >> "$tmp"; fi
            echo >> "$tmp"
        fi
    else
        : > "$tmp" || return 1
    fi
    printf '%s\n%s\n' "$marker" "$include" >> "$tmp" && mv -f "$tmp" "$cfg" && return 0
    rm -f "$tmp"
    return 1
}

# True when the process in directory $1 is a process of this user that has a
# handler for SIGUSR2. Without a handler (an old Ghostty version), SIGUSR2
# ends the process. SIGUSR2 is signal 12 (x86 and ARM Linux): bit 0x800 of
# SigCgt.
catches_usr2() {
    [ -r "$1/status" ] || return 1
    p_uid=
    p_cgt=
    while read -r key value _; do
        case "$key" in
            Uid:) p_uid=$value ;;
            SigCgt:) p_cgt=$value ;;
        esac
    done < "$1/status"
    [ "$p_uid" = "$uid" ] && [ -n "$p_cgt" ] || return 1
    p_cgt=${p_cgt#"${p_cgt%???}"}
    case "$p_cgt" in *[!0-9a-fA-F]* | "") return 1 ;; esac
    [ $((0x$p_cgt & 0x800)) -ne 0 ]
}

# Ask each running Ghostty to load its configuration again.
# ".ghostty-wrappe" is the process name of the Nix package (15 characters).
reload() {
    proc=${CALICO_GHOSTTY_PROC:-/proc}
    uid=$(id -u)
    pids=
    for d in "$proc"/[0-9]*; do
        [ -r "$d/comm" ] || continue
        comm=
        read -r comm < "$d/comm" || continue
        case "$comm" in
            ghostty | .ghostty-wrappe) ;;
            *) continue ;;
        esac
        catches_usr2 "$d" || continue
        pids="$pids ${d##*/}"
    done
    [ -n "$pids" ] || return 0
    # shellcheck disable=SC2086  # A command with arguments, and a PID list.
    ${CALICO_GHOSTTY_SIGNAL:-kill -USR2} $pids 2>/dev/null
}

# --- Apply --------------------------------------------------------------------

changed=0
hint=
if [ "$cur" != "$want" ]; then
    if write_own; then changed=1; else hint="无法写入 $own"; fi
fi
if [ -n "$want" ] && ! has_include; then
    if add_include; then
        changed=1
    else
        hint="请在 $cfg 中添加：config-file = ?$own"
    fi
fi
if [ "$changed" -eq 1 ]; then reload; fi

# Applet output (the shell shows it only when the user gives the plugin a zone).
if [ -n "$hint" ]; then
    echo "detail=Ghostty：$hint"
elif [ -n "$bg" ] && [ -n "$val" ]; then
    echo "detail=Ghostty 背景 $bg · 不透明度 $val"
elif [ -n "$bg" ]; then
    echo "detail=Ghostty 背景 $bg"
elif [ -n "$val" ]; then
    echo "detail=Ghostty 背景不透明度 $val"
else
    echo "detail=Ghostty：未跟随外壳"
fi
