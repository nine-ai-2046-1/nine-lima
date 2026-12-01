#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="$REPO/scripts/tests/bin"
CLI="$REPO/bin/lima-cli"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert() {
  local label="$1"
  shift
  if "$@"; then
    echo "PASS: $label"
  else
    fail "$label"
  fi
}

new_home() {
  HOME="$(mktemp -d)"
  export HOME
  export LIMA_HOME="$HOME/.lima"
  export FAKE_GUEST_ROOT="$HOME/guest"
  export FAKE_LOG="$HOME/fake.log"
  mkdir -p "$FAKE_GUEST_ROOT" "$LIMA_HOME/_templates"
  cp "$REPO/templates/hardened.yaml" "$LIMA_HOME/_templates/hardened.yaml"
  : >"$FAKE_LOG"
  export PATH="$BIN:$PATH"
  unset FAKE_LIMA_HOLD_START FAKE_LIMA_REJECT_HOST_LOOPBACK || true
}

listen_ports() {
  python3 - "$@" <<'PY' &
import socket, sys, os, threading
ports = [int(p) for p in sys.argv[1:]]
listeners = []
for port in ports:
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", port))
    s.listen(50)
    listeners.append(s)
    with open(os.environ["LISTEN_DIR"] + f"/{port}.up", "w") as fh:
        fh.write("1\n")

def serve(sock, port):
    while True:
        conn, _ = sock.accept()
        conn.recv(128)
        conn.close()
        with open(os.environ["LISTEN_DIR"] + f"/{port}.hits", "a") as fh:
            fh.write("1\n")

for sock, port in zip(listeners, ports):
    threading.Thread(target=serve, args=(sock, port), daemon=True).start()
threading.Event().wait()
PY
}

hits() {
  local port="$1"
  local file="$LISTEN_DIR/$port.hits"
  if [[ -f "$file" ]]; then
    wc -l <"$file" | tr -d ' '
  else
    echo 0
  fi
}

wait_up() {
  local port="$1" i
  for i in $(seq 1 50); do
    [[ -f "$LISTEN_DIR/$port.up" ]] && return 0
    sleep 0.05
  done
  fail "listener $port did not start"
}

echo "=== help ==="
help_out="$("$CLI" help)"
assert "help names start-vm" grep -q 'start-vm' <<<"$help_out"
assert "help names --proxy" grep -q -- '--proxy' <<<"$help_out"
"$REPO/bin/start-vm" --help >/dev/null

echo "=== invalid proxy does not start limactl ==="
new_home
set +e
bad_out="$("$CLI" start-vm demo --proxy abc 2>&1)"
bad_status=$?
set -e
assert "non-numeric proxy fails" test "$bad_status" -ne 0
assert "non-numeric error names no default" grep -q 'No default port' <<<"$bad_out"
assert "non-numeric does not call limactl" test ! -s "$FAKE_LOG"
set +e
bad_out="$("$CLI" start-vm demo --proxy 0 2>&1)"
bad_status=$?
set -e
assert "port 0 fails" test "$bad_status" -ne 0
set +e
bad_out="$("$CLI" start-vm demo --proxy 65536 2>&1)"
bad_status=$?
set -e
assert "port 65536 fails" test "$bad_status" -ne 0
assert "no instance yaml after bad ports" test ! -f "$LIMA_HOME/demo/lima.yaml"

echo "=== closed port does not start and does not guess ==="
new_home
set +e
bad_out="$("$CLI" start-vm demo --proxy 59991 2>&1)"
bad_status=$?
set -e
assert "closed port fails" test "$bad_status" -ne 0
assert "closed port says it was not tried elsewhere" grep -q 'No other port was tried' <<<"$bad_out"
assert "closed port does not call limactl" test ! -s "$FAKE_LOG"

echo "=== proxy path, decoy not contacted ==="
new_home
export LISTEN_DIR="$HOME/listen"
mkdir -p "$LISTEN_DIR"
listen_ports 59981 7890
LISTEN_PID=$!
wait_up 59981
wait_up 7890
"$CLI" start-vm demo --proxy 59981
assert "guest mode is proxy" grep -qx proxy "$FAKE_GUEST_ROOT/etc/nine-lima/mode"
assert "apt proxy is the guest tunnel" grep -q 'http://127.0.0.1:18080' "$FAKE_GUEST_ROOT/etc/apt/apt.conf.d/99nine-lima-proxy"
assert "apt config does not name the host port" bash -c '! grep -q 59981 "$FAKE_GUEST_ROOT/etc/apt/apt.conf.d/99nine-lima-proxy"'
assert "npmrc points at the tunnel" grep -q 'https-proxy=http://127.0.0.1:18080' "$FAKE_GUEST_ROOT/etc/npmrc"
assert "profile exports the tunnel" grep -q "export https_proxy='http://127.0.0.1:18080'" "$FAKE_GUEST_ROOT/etc/profile.d/nine-lima-proxy.sh"
assert "ready marker exists" test -f "$FAKE_GUEST_ROOT/var/lib/nine-lima/proxy-ready"
assert "tunnel binds guest loopback only" grep -q -- '-R 127.0.0.1:18080:127.0.0.1:59981' "$FAKE_GUEST_ROOT/tunnel.cmd"
assert "tunnel is not 0.0.0.0" bash -c '! grep -q 0.0.0.0 "$FAKE_GUEST_ROOT/tunnel.cmd"'
assert "yaml hostLoopback is false" grep -q 'hostLoopback: false' "$LIMA_HOME/demo/lima.yaml"
assert "yaml does not propagate host proxy env" grep -q 'propagateProxyEnv: false' "$LIMA_HOME/demo/lima.yaml"
assert "yaml http_proxy is the guest tunnel" grep -q 'http_proxy: http://127.0.0.1:18080' "$LIMA_HOME/demo/lima.yaml"
assert "decoy 7890 received nothing" test "$(hits 7890)" -eq 0
assert "chosen port was checked" test "$(hits 59981)" -ge 1

echo "=== second start keeps one tunnel ==="
before="$(grep -c ' -N ' "$FAKE_LOG" || true)"
"$CLI" start-vm demo --proxy 59981
after="$(grep -c ' -N ' "$FAKE_LOG" || true)"
assert "second start does not open another tunnel" test "$before" -eq "$after"
assert "mode still proxy" grep -qx proxy "$FAKE_GUEST_ROOT/etc/nine-lima/mode"

echo "=== direct clears proxy ==="
"$CLI" start-vm demo
assert "mode is direct" grep -qx direct "$FAKE_GUEST_ROOT/etc/nine-lima/mode"
assert "apt proxy file is gone" test ! -f "$FAKE_GUEST_ROOT/etc/apt/apt.conf.d/99nine-lima-proxy"
assert "owned npmrc is gone" test ! -f "$FAKE_GUEST_ROOT/etc/npmrc"
assert "ready marker is gone" test ! -f "$FAKE_GUEST_ROOT/var/lib/nine-lima/proxy-ready"
assert "profile clears proxy variables" grep -q 'unset http_proxy' "$FAKE_GUEST_ROOT/etc/profile.d/nine-lima-proxy.sh"
assert "yaml has no http_proxy" bash -c '! grep -q "^[[:space:]]*http_proxy:" "$LIMA_HOME/demo/lima.yaml"'
if [[ -f "$LIMA_HOME/demo/nine-lima-tunnel.pid" ]]; then
  pid="$(cat "$LIMA_HOME/demo/nine-lima-tunnel.pid")"
  assert "tunnel process is gone" bash -c "! kill -0 '$pid' 2>/dev/null"
fi
kill "$LISTEN_PID" 2>/dev/null || true
wait "$LISTEN_PID" 2>/dev/null || true

echo "=== direct then a different proxy port ==="
new_home
export LISTEN_DIR="$HOME/listen"
mkdir -p "$LISTEN_DIR"
listen_ports 59982 59983
LISTEN_PID=$!
wait_up 59982
wait_up 59983
"$CLI" start-vm demo
assert "direct leaves no tunnel command" test ! -f "$FAKE_GUEST_ROOT/tunnel.cmd"
"$CLI" start-vm demo --proxy 59982
assert "first port is forwarded" grep -q '127.0.0.1:59982' "$FAKE_GUEST_ROOT/tunnel.cmd"
"$CLI" start-vm demo --proxy 59983
assert "tunnel moved to the new port" grep -q '127.0.0.1:59983' "$FAKE_GUEST_ROOT/tunnel.cmd"
assert "guest url stays on 18080" grep -q 'http://127.0.0.1:18080' "$FAKE_GUEST_ROOT/etc/apt/apt.conf.d/99nine-lima-proxy"
assert "decoy sibling port was not the one checked first" test "$(hits 59982)" -ge 1
kill "$LISTEN_PID" 2>/dev/null || true
wait "$LISTEN_PID" 2>/dev/null || true

echo "=== provision waits for the proxy marker ==="
new_home
export LISTEN_DIR="$HOME/listen"
mkdir -p "$LISTEN_DIR"
listen_ports 59984
LISTEN_PID=$!
wait_up 59984
export FAKE_LIMA_HOLD_START=1
timeout 20 "$CLI" start-vm demo --proxy 59984
unset FAKE_LIMA_HOLD_START
assert "hold released" grep -q hold-released "$FAKE_LOG"
python3 - "$FAKE_LOG" <<'PY'
import sys
text = open(sys.argv[1]).read().splitlines()
def idx(pred):
    for i, line in enumerate(text):
        if pred(line):
            return i
    return -1
tunnel = idx(lambda s: " -N " in s and "59984" in s)
apply = idx(lambda s: "NINE_LIMA_MODE=proxy" in s)
hold = idx(lambda s: s.startswith("hold-released") or s.endswith("hold-released"))
assert tunnel != -1 and apply != -1 and hold != -1, (tunnel, apply, hold)
assert tunnel < apply < hold, (tunnel, apply, hold)
print("PASS: tunnel then guest policy then provision release")
PY
kill "$LISTEN_PID" 2>/dev/null || true
wait "$LISTEN_PID" 2>/dev/null || true

echo "=== qemu rejection keeps a fenced proxy and does not flap ==="
new_home
export LISTEN_DIR="$HOME/listen"
mkdir -p "$LISTEN_DIR"
listen_ports 59985
LISTEN_PID=$!
wait_up 59985
export FAKE_LIMA_REJECT_HOST_LOOPBACK=1
"$CLI" start-vm demo --proxy 59985
assert "platform recorded" grep -qx 'host_loopback_supported=false' "$LIMA_HOME/nine-lima-host.conf"
assert "yaml had to stay true" grep -q 'hostLoopback: true' "$LIMA_HOME/demo/lima.yaml"
assert "guest still proxy" grep -qx proxy "$FAKE_GUEST_ROOT/etc/nine-lima/mode"
: >"$FAKE_LOG"
"$CLI" start-vm demo --proxy 59985
assert "second start does not ask for hostLoopback false" bash -c '! grep -q "hostLoopback = false" "$FAKE_LOG"'
unset FAKE_LIMA_REJECT_HOST_LOOPBACK
kill "$LISTEN_PID" 2>/dev/null || true
wait "$LISTEN_PID" 2>/dev/null || true

echo "=== create-vm delegates and does not unset the proxy ==="
new_home
export LISTEN_DIR="$HOME/listen"
mkdir -p "$LISTEN_DIR"
listen_ports 59986
LISTEN_PID=$!
wait_up 59986
"$CLI" create-vm boxed --skip-tts-skill --proxy 59986
assert "create-vm left proxy mode" grep -qx proxy "$FAKE_GUEST_ROOT/etc/nine-lima/mode"
if grep -q 'unset http_proxy' "$REPO/scripts/create-vm.sh"; then
  fail "create-vm still unsets http_proxy"
fi
echo "PASS: create-vm script has no unset fallback"
kill "$LISTEN_PID" 2>/dev/null || true
wait "$LISTEN_PID" 2>/dev/null || true

echo "=== no withdrawn auto-detect in the shipped paths ==="
if grep -R -n -E '7890|falling back to host proxy|unset http_proxy' \
  "$REPO/templates" "$REPO/scripts/create-vm.sh" "$REPO/scripts/start-vm.sh" "$REPO/bin" \
  --exclude-dir=tests; then
  fail "auto-detect or direct-first fallback is still in the shipped paths"
fi
echo "PASS: shipped paths have no 7890 probe and no direct-first fallback"

echo "ALL START-VM CHECKS PASSED"
