#!/usr/bin/env bash
# NIN-392 SSRF relay identity.
#
# proxy.sh status used to call `nc -z 127.0.0.1 7891`. On the 2026-12-05
# direct vm-1 run the marker was absent, nine-lima's pidfile was absent,
# and MuCloud owned 127.0.0.1:7891. status still reported the SSRF relay up.
# This test keeps that port-only check as a fixture, then runs proxy.sh
# against stubs. It does not open a socket, signal a real process, or use
# a credential.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROXY="$ROOT/scripts/proxy.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; }

[ -f "$PROXY" ] || fail "missing $PROXY"

HOME_DIR="$WORK/home"
PROCS="$WORK/procs"
BIN="$WORK/bin"
KILL_LOG="$WORK/kill.log"
NC_RC_FILE="$WORK/nc-rc"
mkdir -p "$BIN" "$PROCS" "$HOME_DIR"
export HOME="$HOME_DIR"
export NIN392_PROCS="$PROCS"
export NIN392_KILL_LOG="$KILL_LOG"
export NIN392_NC_RC_FILE="$NC_RC_FILE"
printf '0\n' > "$NC_RC_FILE"

cat > "$BIN/nc" << 'EOF'
#!/bin/sh
rc=$(cat "$NIN392_NC_RC_FILE" 2>/dev/null || echo 0)
exit "$rc"
EOF

cat > "$BIN/ps" << 'EOF'
#!/bin/sh
pid=""
prev=""
for a in "$@"; do
  if [ "$prev" = "-p" ]; then pid="$a"; fi
  prev="$a"
done
[ -n "$pid" ] && [ -f "$NIN392_PROCS/$pid" ] || exit 1
cat "$NIN392_PROCS/$pid"
exit 0
EOF

cat > "$BIN/kill" << 'EOF'
#!/bin/sh
if [ "${1:-}" = "-0" ]; then
  printf 'check %s\n' "$2" >> "$NIN392_KILL_LOG"
  [ -f "$NIN392_PROCS/$2" ]
  exit $?
fi
pid="${1:-}"
printf 'term %s\n' "$pid" >> "$NIN392_KILL_LOG"
rm -f "$NIN392_PROCS/$pid"
exit 0
EOF

cat > "$BIN/pgrep" << 'EOF'
#!/bin/sh
pattern=""
prev=""
for a in "$@"; do
  if [ "$prev" = "-f" ]; then pattern="$a"; fi
  prev="$a"
done
[ -n "$pattern" ] || exit 1
found=1
for f in "$NIN392_PROCS"/*; do
  [ -f "$f" ] || continue
  if grep -E -q "$pattern" "$f"; then
    basename "$f"
    found=0
  fi
done
exit "$found"
EOF

cat > "$BIN/lsof" << 'EOF'
#!/bin/sh
# Foreign listener only. Our relay is never the process that owns 7891
# in this harness, so a port-based "bound" check must not succeed.
printf '%s\n' 'COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME'
printf '%s\n' 'MuCloudCore 913 user 11u IPv4 0x0 0t0 TCP 127.0.0.1:7891 (LISTEN)'
EOF

cat > "$BIN/python3" << 'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "${NIN392_PYTHON_LOG:?}"
exit 0
EOF

chmod +x "$BIN/nc" "$BIN/ps" "$BIN/kill" "$BIN/pgrep" "$BIN/lsof" "$BIN/python3"

export PATH="$BIN:/usr/bin:/bin"
export NIN392_PYTHON_LOG="$WORK/python.log"
: > "$NIN392_PYTHON_LOG"

# The pre-fix relay_up. The nc stub stays "port open" for the whole file,
# so this fixture must keep returning success. If it stops failing open,
# a later production pass no longer proves we ignored the foreign listener.
buggy_relay_up() {
  nc -z -w1 127.0.0.1 7891 >/dev/null 2>&1
}

reset_state() {
  rm -rf "$HOME_DIR" "$PROCS"
  mkdir -p "$HOME_DIR/lima-shared" "$HOME_DIR/.lima" "$PROCS"
  : > "$KILL_LOG"
  : > "$NIN392_PYTHON_LOG"
}

write_absent() {
  printf 'absent\nupdated=2026-12-05T06:18:00Z\n' > "$HOME_DIR/lima-shared/.proxy-state"
}

write_present() {
  printf 'present\nport=9999\nupdated=2026-12-05T06:18:00Z\n' > "$HOME_DIR/lima-shared/.proxy-state"
}

add_proc() {
  local pid="$1" cmd="$2"
  printf '%s\n' "$cmd" > "$PROCS/$pid"
}

run_proxy() {
  local rc=0
  PROXY_OUT="$(bash "$PROXY" "$@" 2>&1)" || rc=$?
  PROXY_RC="$rc"
}

assert_no_term() {
  local pid="$1" label="$2"
  if grep -qx "term $pid" "$KILL_LOG"; then
    fail "$label: terminated foreign or unexpected pid $pid"
  fi
}

assert_term() {
  local pid="$1" label="$2"
  grep -qx "term $pid" "$KILL_LOG" || fail "$label: did not terminate our pid $pid (log: $(tr '\n' ' ' < "$KILL_LOG"))"
}

RELAY_CMD="python3 $ROOT/scripts/proxy-relay.py 7891 9999"
TUNNEL_CMD="ssh -N -R 127.0.0.1:9999:127.0.0.1:7891 lima-vm-1"
MUCLOUD_CMD="/Applications/MuCloud.app/Contents/MacOS/MuCloudCore"

reset_state
write_absent
if ! buggy_relay_up; then
  fail "fixture: port-only relay_up did not see the open 7891 stub"
fi
pass "fixture: nc -z reports 7891 up with no nine-lima relay"

# Proven false positive: marker absent, no pidfile, foreign 7891, status OK.
reset_state
write_absent
add_proc 913 "$MUCLOUD_CMD"
run_proxy status vm-1
[ "$PROXY_RC" -eq 0 ] || fail "foreign 7891: status exited $PROXY_RC: $PROXY_OUT"
printf '%s\n' "$PROXY_OUT" | grep -q 'relay 127.0.0.1:7891 (SSRF fence): no' \
  || fail "foreign 7891: status did not report relay down: $PROXY_OUT"
printf '%s\n' "$PROXY_OUT" | grep -q '  OK' \
  || fail "foreign 7891: status did not report OK: $PROXY_OUT"
assert_no_term 913 "foreign 7891 status"
if grep -q '^term ' "$KILL_LOG"; then
  fail "foreign 7891 status: status terminated a process: $(cat "$KILL_LOG")"
fi
pass "marker=absent ignores a foreign 127.0.0.1:7891 listener"

# Stale pidfile recycled onto the foreign listener must not count or be killed.
reset_state
write_absent
add_proc 913 "$MUCLOUD_CMD"
printf '913\n' > "$HOME_DIR/.lima/nine-lima-proxy-relay.pid"
run_proxy status vm-1
[ "$PROXY_RC" -eq 0 ] || fail "stale pidfile: status exited $PROXY_RC: $PROXY_OUT"
printf '%s\n' "$PROXY_OUT" | grep -q 'relay 127.0.0.1:7891 (SSRF fence): no' \
  || fail "stale pidfile: relay reported up: $PROXY_OUT"
assert_no_term 913 "stale pidfile status"
pass "a pidfile that names the foreign listener is not our relay"

# Our relay via pidfile still fails the direct path, even if nc says closed.
printf '1\n' > "$NC_RC_FILE"
reset_state
write_absent
add_proc 4242 "$RELAY_CMD"
printf '4242\n' > "$HOME_DIR/.lima/nine-lima-proxy-relay.pid"
run_proxy status vm-1
[ "$PROXY_RC" -ne 0 ] || fail "own pidfile relay: status passed: $PROXY_OUT"
printf '%s\n' "$PROXY_OUT" | grep -q 'relay 127.0.0.1:7891 (SSRF fence): yes' \
  || fail "own pidfile relay: relay not reported up: $PROXY_OUT"
printf '%s\n' "$PROXY_OUT" | grep -q 'marker=absent' \
  || fail "own pidfile relay: missing absent warning: $PROXY_OUT"
assert_no_term 4242 "own pidfile status"
pass "our relay pidfile fails marker=absent even when TCP 7891 is closed"

# Cmdline identity without a pidfile (stray proxy-relay.py).
printf '0\n' > "$NC_RC_FILE"
reset_state
write_absent
add_proc 4242 "$RELAY_CMD"
run_proxy status vm-1
[ "$PROXY_RC" -ne 0 ] || fail "cmdline relay: status passed: $PROXY_OUT"
printf '%s\n' "$PROXY_OUT" | grep -q 'relay 127.0.0.1:7891 (SSRF fence): yes' \
  || fail "cmdline relay: relay not reported up: $PROXY_OUT"
pass "cmdline identity without a pidfile still fails marker=absent"

# Our tunnel remains a failure while the foreign port is open.
reset_state
write_absent
add_proc 913 "$MUCLOUD_CMD"
add_proc 5555 "$TUNNEL_CMD"
mkdir -p "$HOME_DIR/.lima/vm-1"
printf '5555\n' > "$HOME_DIR/.lima/vm-1/nine-lima-proxy.pid"
run_proxy status vm-1
[ "$PROXY_RC" -ne 0 ] || fail "own tunnel: status passed: $PROXY_OUT"
printf '%s\n' "$PROXY_OUT" | grep -q 'tunnel pid alive:    yes' \
  || fail "own tunnel: tunnel not reported: $PROXY_OUT"
printf '%s\n' "$PROXY_OUT" | grep -q 'relay 127.0.0.1:7891 (SSRF fence): no' \
  || fail "own tunnel: foreign port counted as relay: $PROXY_OUT"
assert_no_term 913 "own tunnel status"
pass "our tunnel still fails marker=absent; the foreign listener does not"

# ensure/stop on absent tears our relay and tunnel down and does not signal MuCloud.
reset_state
write_absent
add_proc 913 "$MUCLOUD_CMD"
add_proc 4242 "$RELAY_CMD"
add_proc 5555 "$TUNNEL_CMD"
printf '4242\n' > "$HOME_DIR/.lima/nine-lima-proxy-relay.pid"
mkdir -p "$HOME_DIR/.lima/vm-1"
printf '5555\n' > "$HOME_DIR/.lima/vm-1/nine-lima-proxy.pid"
run_proxy ensure vm-1
[ "$PROXY_RC" -eq 0 ] || fail "ensure absent: exited $PROXY_RC: $PROXY_OUT"
printf '%s\n' "$PROXY_OUT" | grep -q 'marker=absent → no tunnel, no relay' \
  || fail "ensure absent: missing direct-network line: $PROXY_OUT"
assert_term 4242 "ensure absent relay"
assert_term 5555 "ensure absent tunnel"
assert_no_term 913 "ensure absent"
[ -f "$PROCS/913" ] || fail "ensure absent: foreign proc disappeared"
[ ! -f "$PROCS/4242" ] || fail "ensure absent: our relay proc still present"
[ ! -f "$HOME_DIR/.lima/nine-lima-proxy-relay.pid" ] || fail "ensure absent: pidfile remains"
pass "ensure marker=absent stops our relay and tunnel and leaves the foreign listener"

# No pidfile, only the foreign listener: ensure must not hunt by port.
reset_state
write_absent
add_proc 913 "$MUCLOUD_CMD"
run_proxy ensure vm-1
[ "$PROXY_RC" -eq 0 ] || fail "ensure foreign-only: exited $PROXY_RC: $PROXY_OUT"
assert_no_term 913 "ensure foreign-only"
[ -f "$PROCS/913" ] || fail "ensure foreign-only: MuCloud proc was removed"
if grep -q '^term ' "$KILL_LOG"; then
  fail "ensure foreign-only: terminated something: $(cat "$KILL_LOG")"
fi
pass "ensure with no lima-cli relay does not terminate the foreign 7891 listener"

# marker=present must not treat the foreign port as our already-running relay
# and must not kill it when the pidfile was recycled onto that process.
reset_state
write_present
add_proc 913 "$MUCLOUD_CMD"
printf '913\n' > "$HOME_DIR/.lima/nine-lima-proxy-relay.pid"
run_proxy ensure vm-1
[ "$PROXY_RC" -ne 0 ] || fail "present+foreign: ensure accepted the foreign listener: $PROXY_OUT"
assert_no_term 913 "present+foreign"
[ -f "$PROCS/913" ] || fail "present+foreign: MuCloud proc was removed"
printf '%s\n' "$PROXY_OUT" | grep -q 'failed to start' \
  || fail "present+foreign: expected bind failure, got: $PROXY_OUT"
pass "marker=present does not adopt or kill a foreign 7891 listener"

printf 'all proxy relay identity checks passed\n'
