#!/usr/bin/env bash
# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Lock screen check of calico-shell in a private, headless Hyprland session
# (tools/harness.sh): lock, wrong password (shake), Esc, right password,
# unlock; a crash while locked (the next shell takes the lock again); the
# idle lock and the idle screen-off; --lock-on-start (D24). The password
# check uses the test-only variable CALICO_TEST_LOCK_PASSWORD (no PAM, no real
# password).
# Usage: shell/tools/lock-check.sh <calico-shell binary> <output directory>
# Results: <output>/results.txt, <output>/shots/*.png, <output>/shell-*.log
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../tools/harness.sh"

status() { "$BIN" lock status; }
state_is() { status | grep -q "state=$1 "; }
field_is() { status | grep -q "field=$1 "; }
message_is() { status | grep -q "message=$1 "; }

start_shell() {
  local log=$1
  shift
  CALICO_TEST_LOCK_PASSWORD=calico-test-pw spawn "$BIN" --trace "$OUT/trace-$log.txt" --exit-after 300000 "$@" >"$OUT/shell-$log.log" 2>&1
  SHELL_PID=$!
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; cat "$OUT/shell-$log.log"; return 1; }
  sleep 2
}

stop_shell() {
  "$BIN" quit >/dev/null 2>&1
  wait "$SHELL_PID" 2>/dev/null
  rm -f "$RUN/calico-shell.sock"
}

lock_main() {
  # The COSMIC wallpaper entry (private XDG_CONFIG_HOME).
  local wall=/run/current-system/sw/share/backgrounds/cosmic/round_moons_nasa.jpg
  mkdir -p "$OUT/config/cosmic/com.system76.CosmicBackground/v1"
  printf '(\n    output: "all",\n    source: Path("%s"),\n)\n' "$wall" >"$OUT/config/cosmic/com.system76.CosmicBackground/v1/all"
  session_start || return 1
  spawn cosmic-term >"$OUT/term.log" 2>&1
  sleep 1.5
  start_shell main --lock-after 0 || return 1
  shot 01-desktop

  # Lock and wait for "locked".
  check "lock --wait answers ok locked" sh -c '"$BIN" lock --wait | grep -q "ok locked"'
  sleep 0.12; shot 02-lock-anim
  sleep 1.2; shot 03-locked
  status | tee -a "$OUT/status.txt"
  check "state locked" state_is locked
  check "idle stage after lock" sh -c '"$BIN" lock status | grep -q "stage=idle"'
  check "no user or session choice without the launcher" sh -c '"$BIN" lock status | grep -q "switch=false"'

  # Wrong password: checking state, shake, message.
  typetext "wrong-pass"; sleep 0.3; shot 04-typed
  check "field filled" field_is filled
  check "password stage after a key" sh -c '"$BIN" lock status | grep -q "stage=auth"'
  key Return; sleep 0.1; shot 05-checking
  sleep 0.32; shot 06-shake
  sleep 1.0; shot 07-wrong
  check "message wrong" message_is wrong
  check "field empty after a wrong password" field_is empty
  check "still locked after a wrong password" state_is locked

  # Caps Lock hint (the virtual keyboard may not set locked modifiers).
  key Caps_Lock; sleep 0.4; shot 08-caps
  status | tee -a "$OUT/status.txt"
  key Caps_Lock; sleep 0.3

  # Esc clears the field.
  typetext "abc"; sleep 0.2
  key Escape; sleep 0.2
  check "Esc clears the field" field_is empty

  # Right password: unlock.
  typetext "calico-test-pw"; sleep 0.2
  key Return; sleep 1.0; shot 09-unlocked
  check "unlocked with the right password" state_is unlocked
  check "no lock surfaces after unlock" sh -c '"$BIN" lock status | grep -q "screens=0 "'
  check "no key trace lines while locked" sh -c 'grep -q "name=lock locking" "$OUT/trace-main.txt" && ! awk "/name=lock locking/{l=1} /name=lock unlocked/{l=0} l && /name=key /" "$OUT/trace-main.txt" | grep -q .'
  check "the password is not in the logs" sh -c '! grep -rq "calico-test-pw\|wrong-pass" "$OUT"/trace-main.txt "$OUT"/shell-main.log'

  # Lock again and crash the shell: the compositor stays locked and the
  # next shell takes the lock again (marker + allow_session_lock_restore).
  "$BIN" lock --wait >/dev/null
  check "locked again" state_is locked
  kill -9 "$SHELL_PID"; wait "$SHELL_PID" 2>/dev/null
  rm -f "$RUN/calico-shell.sock"
  sleep 0.5; shot 10-crashed
  start_shell restore --lock-after 0 || return 1
  sleep 1; shot 11-restored
  status | tee -a "$OUT/status.txt"
  check "the new shell takes the lock again" state_is locked
  typetext "calico-test-pw"; key Return; sleep 1.0
  check "unlock after restore" state_is unlocked
  stop_shell

  # Idle lock after 0.08 min (4.8 s); screen-off 0.05 min (3 s) later.
  start_shell idle --lock-after 0.08 --screen-off-after 0.05 || return 1
  check "not locked before the timeout" state_is unlocked
  sleep 6
  status | tee -a "$OUT/status.txt"
  check "idle lock" state_is locked
  shot 12-idle-locked
  sleep 3.5
  status | tee -a "$OUT/status.txt"
  check "outputs off after the screen-off timeout" sh -c '"$BIN" lock status | grep -q "outputs_off=true"'
  move 400 300; sleep 0.8
  check "outputs on after input" sh -c '"$BIN" lock status | grep -q "outputs_off=false"'
  typetext "calico-test-pw"; key Return; sleep 1.0
  check "unlock after idle lock" state_is unlocked
  mem_sample "$SHELL_PID" end
  stop_shell

  # --lock-on-start (D24): only at the first start in a session (marker
  # $XDG_RUNTIME_DIR/calico-shell/session-started).
  rm -f "$RUN/calico-shell/session-started"
  start_shell start --lock-after 0 --lock-on-start || return 1
  sleep 1
  check "lock on start" state_is locked
  shot 13-lock-on-start
  typetext "calico-test-pw"; key Return; sleep 1.0
  check "unlock after lock on start" state_is unlocked
  stop_shell
  start_shell start2 --lock-after 0 --lock-on-start || return 1
  check "no second lock on start in the same session" state_is unlocked
  stop_shell

  # User and session choice (design 15). The test launcher state is
  # CALICO_TEST_LOGIN_DIR/current; a test session entry comes from
  # XDG_DATA_DIRS. In test mode the handoff writes <dir>/next instead of
  # calling the root login service.
  local ldir="$OUT/login"
  mkdir -p "$ldir" "$OUT/share/wayland-sessions"
  rm -f "$ldir/next"
  printf 'user=%s\nuid=%s\nsession=calico\npid=1\n' "$(id -un)" "$(id -u)" >"$ldir/current"
  printf '[Desktop Entry]\nName=Calico Test Session\nExec=true\n' \
    >"$OUT/share/wayland-sessions/calico-test.desktop"
  local old_dirs=${XDG_DATA_DIRS:-/usr/share}
  export CALICO_TEST_LOGIN_DIR="$ldir" XDG_DATA_DIRS="$OUT/share:$old_dirs"
  start_shell login --lock-after 0 || return 1
  export XDG_DATA_DIRS="$old_dirs"
  unset CALICO_TEST_LOGIN_DIR
  check "login: lock" sh -c '"$BIN" lock --wait | grep -q "ok locked"'
  key Escape; sleep 0.5
  status | tee -a "$OUT/status.txt"
  check "login: the choice shows with the launcher state" sh -c '"$BIN" lock status | grep -q "switch=true"'
  check "login: the running session is the default" sh -c '"$BIN" lock status | grep -q "session=calico "'
  check "login: unknown session refused" sh -c '! "$BIN" lock session nosuch >/dev/null 2>&1'
  check "login: pick the test session" sh -c '"$BIN" lock session calico-test | grep -q "^ok"'
  sleep 0.4; shot 15-login-session
  typetext "wrong-pass"; key Return; sleep 1.0
  check "login: wrong password refused" message_is wrong
  check "login: no handoff after a wrong password" test ! -e "$ldir/next"
  typetext "calico-test-pw"; key Return; sleep 1.0
  status | tee -a "$OUT/status.txt"
  check "login: handoff sent" sh -c '"$BIN" lock status | grep -q "handoff=true"'
  check "login: this session stays locked" state_is locked
  check "login: the choice is recorded" grep -q "^session=calico-test$" "$ldir/next"
  shot 16-login-starting
  "$BIN" lock test-unlock calico-test-pw >/dev/null
  check "login: unlock after the handoff check" state_is unlocked
  # The next lock starts with the running session again: the password unlocks.
  check "login: lock again" sh -c '"$BIN" lock --wait | grep -q "ok locked"'
  check "login: choice reset to the running session" sh -c '"$BIN" lock status | grep -q "session=calico "'
  typetext "calico-test-pw"; key Return; sleep 1.0
  check "login: same session unlocks" state_is unlocked
  stop_shell

  # Without the test password the shell uses PAM. When no password check
  # can succeed (no setuid /run/wrappers/bin/unix_chkpwd and no readable
  # /etc/shadow), the shell must refuse to lock (no lock-out). When PAM can
  # check, one clearly wrong password goes through the PAM worker (never a
  # real password); the private session stays locked at the end.
  spawn "$BIN" --lock-after 0 >"$OUT/shell-pam.log" 2>&1
  SHELL_PID=$!
  wait_for 50 test -S "$RUN/calico-shell.sock" || { echo "abort: no shell socket"; return 1; }
  sleep 2
  status | tee -a "$OUT/status.txt"
  if status | grep -q "auth=none "; then
    check "lock refused without a working password check" sh -c '! "$BIN" lock >/dev/null'
    check "still unlocked" state_is unlocked
  else
    check "PAM: lock" sh -c '"$BIN" lock --wait | grep -q "ok locked"'
    typetext "calico-not-a-password"; key Return; sleep 0.2
    check "PAM: checking in the worker thread" sh -c '"$BIN" lock status | grep -q "checking=true"'
    wait_for 40 message_is wrong
    status | tee -a "$OUT/status.txt"
    check "PAM: wrong password refused" message_is wrong
    check "PAM: still locked" state_is locked
    shot 14-pam-wrong
  fi
  stop_shell
  cat "$OUT/results.txt"
}

[ "${HARNESS_INNER:-}" = 1 ] && return 0
export CALICO_TEST_RUN_NAME=${CALICO_TEST_RUN_NAME:-rlk} CALICO_TEST_MODE=${CALICO_TEST_MODE:-3840x2160@60} CALICO_TEST_SCALE=${CALICO_TEST_SCALE:-2}
harness_base_init "$1" "$2" || exit 1
cat >>"$OUT/hyprland.lua" <<'EOF'
hl.config({ misc = { disable_watchdog_warning = true, allow_session_lock_restore = true } })
EOF
harness_exec "${CALICO_TEST_TIMEOUT:-240}" lock_main 2>&1 | tee "$OUT/run.log"
