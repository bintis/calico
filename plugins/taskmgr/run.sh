#!/bin/sh
# Start the task manager window. The shell does it, so that it can raise an
# open window. Without its answer the installed binary comes first; the build
# tree binary is the fallback for development. One instance per session: the
# binary prints a message and exits when the window is already open.
if calicoctl taskmgr open >/dev/null 2>&1; then
    exit 0
fi
if command -v calico-taskmgr >/dev/null 2>&1; then
    exec calico-taskmgr
fi
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
for cand in \
    "$here/../../shell/zig-out/bin/calico-taskmgr" \
    "$CALICO_TASKMGR"
do
    if [ -n "$cand" ] && [ -x "$cand" ]; then
        exec "$cand"
    fi
done
echo "taskmgr: calico-taskmgr not found" >&2
exit 1
