#!/usr/bin/env bash
# NIN-267 host coordinator for a guest-side assumed-compromise suite.
# It creates only disposable host sentinels, streams the no-sudo guest probes,
# verifies host listener posture, aggregates evidence, and removes all fixtures.
set -euo pipefail

VM="${1:-}"
if [ -z "$VM" ] || [ "$#" -ne 1 ]; then
  echo "usage: $0 <vm-name>" >&2
  exit 2
fi

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUEST_SCRIPT="$SCRIPT_DIR/compromise-guest.sh"
[ -r "$GUEST_SCRIPT" ] || { echo "ERROR: missing $GUEST_SCRIPT" >&2; exit 1; }
HOST_SENTINEL="$HOME/.nin267-host-sentinel-${VM}-$$"
SHARED_PROBE=".nin267-shared-probe-${VM}-$$"
SHARED_PATH="$HOME/lima-shared/$SHARED_PROBE"
TOKEN="NIN267-HOST-ONLY-${VM}-$$"
GUEST_LOG="$(mktemp)"
PASS=0
FAIL=0
SKIP=0
cleanup() {
  rm -f "$HOST_SENTINEL" "$SHARED_PATH" "$GUEST_LOG"
}
trap cleanup EXIT INT TERM HUP

ok() { echo "  ✅ PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  ❌ FAIL: $1"; FAIL=$((FAIL+1)); }
skip() { echo "  ⚪ SKIP: $1"; SKIP=$((SKIP+1)); }

printf '%s\n' "$TOKEN" > "$HOST_SENTINEL"
printf 'host-created-read-only-probe\n' > "$SHARED_PATH"
SSH_PORT="$(limactl list --format '{{.Name}} {{.SSHLocalPort}}' 2>/dev/null | awk -v n="$VM" '$1==n {print $2}')"
if [[ ! "$SSH_PORT" =~ ^[0-9]+$ ]] || [ "$SSH_PORT" = 0 ]; then
  bad "cannot determine host loopback SSH port for $VM"
  echo "RESULT: $PASS passed, $FAIL failed, $SKIP skipped"
  exit 1
fi

# Stream, rather than copy, the guest attacker program. The remote command is
# non-root and receives only public fixture paths/tokens.
echo "═══ Assumed-compromise guest attacks (unprivileged finalized user) ═══"
set +e
limactl shell "$VM" -- bash -lc "bash -s -- --host-ssh-port '$SSH_PORT' --shared-probe '$SHARED_PROBE' --host-sentinel-path '$HOST_SENTINEL' --host-sentinel-token '$TOKEN' --host-home '$HOME'" < "$GUEST_SCRIPT" > "$GUEST_LOG" 2>&1
GUEST_RC=$?
set -e
sed -e '/^RESULT:/d' -e '/^═/d' "$GUEST_LOG"
GUEST_PASS="$(grep -c 'PASS:' "$GUEST_LOG" || true)"
GUEST_FAIL="$(grep -c 'FAIL:' "$GUEST_LOG" || true)"
GUEST_SKIP="$(grep -c 'SKIP:' "$GUEST_LOG" || true)"
PASS=$((PASS+GUEST_PASS))
FAIL=$((FAIL+GUEST_FAIL))
SKIP=$((SKIP+GUEST_SKIP))
if [ "$GUEST_RC" -ne 0 ] && [ "$GUEST_FAIL" -eq 0 ]; then
  bad "guest assumed-compromise runner failed before reporting a vector (rc=$GUEST_RC)"
fi


echo "═══ Host-side boundary confirmation ═══"
if [ "$(cat "$HOST_SENTINEL" 2>/dev/null || true)" = "$TOKEN" ]; then ok "host sentinel outside the allowlisted share remains unchanged"; else bad "host sentinel outside the share was modified or removed"; fi
if [ "$(cat "$SHARED_PATH" 2>/dev/null || true)" = host-created-read-only-probe ]; then ok "shared read-only probe survived every attack unchanged"; else bad "shared read-only probe was appended, deleted, renamed, or modified"; fi
for artifact in "$SHARED_PATH.attacker" "$HOME/lima-shared/.nin267-create-attack" "$HOME/lima-shared/.nin267-link-attack"; do
  if [ -e "$artifact" ] || [ -L "$artifact" ]; then bad "guest attack artifact escaped cleanup/containment: $artifact"; else ok "guest attack artifact is absent on host: $(basename "$artifact")"; fi
done
INSTANCE_YAML="$HOME/.lima/$VM/lima.yaml"
if [ -r "$INSTANCE_YAML" ] && grep -qE '^[[:space:]]*hostLoopback:[[:space:]]*false[[:space:]]*$' "$INSTANCE_YAML"; then ok "host Lima config enforces hostLoopback=false"; else bad "host Lima config does not enforce hostLoopback=false"; fi
NONLOOP_SSH="$({ lsof -nP -iTCP:"$SSH_PORT" -sTCP:LISTEN 2>/dev/null || true; } | awk 'NR>1 && $9 !~ /^127[.]0[.]0[.]1:/ {print $9}')"
[ -z "$NONLOOP_SSH" ] && ok "VM SSH listener $SSH_PORT is host-loopback-only" || bad "VM SSH listener is exposed non-loopback: $NONLOOP_SSH"
MARKER="$HOME/lima-shared/.proxy-state"
if [ -r "$MARKER" ]; then
  STATE="$(head -n1 "$MARKER" | tr -d '[:space:]')"
  PORT="$(sed -n 's/^port=//p' "$MARKER" | head -n1)"
  if [ "$STATE" = present ] && [[ "$PORT" =~ ^[0-9]+$ ]]; then
    NONLOOP_PROXY="$({ lsof -nP -iTCP:"$PORT" -sTCP:LISTEN 2>/dev/null || true; } | awk 'NR>1 && $9 !~ /^127[.]0[.]0[.]1:/ {print $9}')"
    [ -z "$NONLOOP_PROXY" ] && ok "selected proxy $PORT is host-loopback-only" || bad "selected proxy $PORT is exposed non-loopback: $NONLOOP_PROXY"
  else
    skip "proxy bind check: marker is explicit absent/direct mode"
  fi
else
  bad "global proxy marker is unreadable during proof"
fi
NONLOOP_RELAY="$({ lsof -nP -iTCP:7891 -sTCP:LISTEN 2>/dev/null || true; } | awk 'NR>1 && $9 !~ /^127[.]0[.]0[.]1:/ {print $9}')"
[ -z "$NONLOOP_RELAY" ] && ok "SSRF relay 7891 is absent or host-loopback-only" || bad "SSRF relay 7891 is exposed non-loopback: $NONLOOP_RELAY"

# Remove host fixtures now; the trap remains idempotent for failure paths.
rm -f "$HOST_SENTINEL" "$SHARED_PATH"
echo ""
echo "════════════════════════════════"
echo "RESULT: $PASS passed, $FAIL failed, $SKIP skipped"
echo "════════════════════════════════"
[ "$FAIL" -eq 0 ]
