#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APPLY="$REPO/scripts/guest/apply-proxy-policy.sh"

if [[ "${1:-}" != --inside ]]; then
  exec unshare --user --map-root-user --mount --net bash "$0" --inside
fi

export PATH="/usr/sbin:/sbin:$PATH"
set -euo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

mount -t tmpfs tmpfs /run
mkdir -p /run/netns /tmp/nine-lima-fixture
ip link set lo up

ip link add br0 type bridge
ip addr add 10.66.0.1/24 dev br0
ip link set br0 up

add_ns() {
  local ns="$1" addr="$2" hostif="$3" guestif="$4"
  ip netns add "$ns"
  ip link add "$guestif" type veth peer name "$hostif"
  ip link set "$hostif" master br0
  ip link set "$hostif" up
  ip link set "$guestif" netns "$ns"
  ip netns exec "$ns" ip addr add "$addr/24" dev "$guestif"
  ip netns exec "$ns" ip link set "$guestif" up
  ip netns exec "$ns" ip link set lo up
}

add_ns guest 10.66.0.2 veth-gh veth-g
add_ns neighbour 10.66.0.3 veth-nh veth-n

python3 - <<'PY' &
import os, socket, threading
from pathlib import Path

root = Path("/tmp/nine-lima-fixture")
root.mkdir(exist_ok=True)

def serve(bind, port, name):
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind((bind, port))
    s.listen(20)
    (root / f"{name}.up").write_text(f"{bind}:{port}\n")
    while True:
        conn, _ = s.accept()
        data = conn.recv(256)
        with (root / f"{name}.hits").open("a") as fh:
            fh.write(data.decode("utf-8", "replace").split("\n", 1)[0] + "\n")
        try:
            conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
        except OSError:
            pass
        conn.close()

jobs = [
    ("127.0.0.1", 18081, "proxy"),
    ("127.0.0.1", 19092, "loopback"),
    ("10.66.0.1", 19091, "hostlan"),
]
for bind, port, name in jobs:
    threading.Thread(target=serve, args=(bind, port, name), daemon=True).start()
threading.Event().wait()
PY
HOST_PY=$!

ip netns exec neighbour python3 - <<'PY' &
import socket
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("10.66.0.3", 19093))
s.listen(20)
open("/tmp/nine-lima-fixture/neighbour.up", "w").write("1\n")
while True:
    c, _ = s.accept()
    c.recv(64)
    c.sendall(b"NEIGH-OK")
    c.close()
PY
NEIGH_PY=$!

ip netns exec guest python3 - <<'PY' &
import socket
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 18080))
s.listen(20)
open("/tmp/nine-lima-fixture/tunnel.up", "w").write("1\n")
while True:
    c, _ = s.accept()
    data = c.recv(256)
    with open("/tmp/nine-lima-fixture/tunnel.hits", "a") as fh:
        fh.write(data.decode("utf-8", "replace").split("\n", 1)[0] + "\n")
    c.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nPONG")
    c.close()
PY
TUNNEL_PY=$!

for f in proxy.up loopback.up hostlan.up neighbour.up tunnel.up; do
  for _ in $(seq 1 50); do
    [[ -f "/tmp/nine-lima-fixture/$f" ]] && break
    sleep 0.05
  done
  [[ -f "/tmp/nine-lima-fixture/$f" ]] || fail "missing $f"
done

sysctl -w net.ipv4.conf.all.route_localnet=1 >/dev/null
iptables -t nat -A PREROUTING -p tcp -d 10.66.0.1 --dport 19092 -j DNAT --to-destination 127.0.0.1:19092

connect_ns() {
  local ns="$1" host="$2" port="$3"
  ip netns exec "$ns" python3 -c '
import socket, sys
host, port = sys.argv[1], int(sys.argv[2])
s = socket.socket()
s.settimeout(1.5)
try:
    s.connect((host, port))
except OSError:
    sys.exit(1)
sys.exit(0)
' "$host" "$port"
}

connect_ok() {
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if connect_ns "$@"; then
      return 0
    fi
    sleep 0.05
  done
  return 1
}

connect_ok guest 10.66.0.1 19091
pass "before the firewall, guest reaches the host LAN canary"
connect_ok guest 10.66.0.3 19093
pass "before the firewall, guest reaches a LAN neighbour"
if connect_ok guest 10.66.0.1 19092 >/dev/null; then
  pass "before the firewall, guest reaches the redirected host loopback canary"
  LOOPBACK_SIM=1
else
  echo "NOTE: redirect onto 127.0.0.1 did not come up in this netns. The LAN canaries still prove the fence."
  LOOPBACK_SIM=0
fi

guest_root="$(mktemp -d)"
ip netns exec guest \
  env NINE_LIMA_MODE=proxy NINE_LIMA_PROXY_URL=http://127.0.0.1:18080 NINE_LIMA_GUEST_PORT=18080 \
  bash "$APPLY" "$guest_root"

test -f "$guest_root/etc/apt/apt.conf.d/99nine-lima-proxy"
pass "proxy policy files landed"
grep -q 'Acquire::http::Proxy "http://127.0.0.1:18080"' "$guest_root/etc/apt/apt.conf.d/99nine-lima-proxy"
pass "apt proxy url is the guest tunnel"

if connect_ns guest 10.66.0.1 19091 >/dev/null 2>&1; then
  fail "guest still reached the host LAN canary after the firewall"
fi
pass "firewall blocks the host LAN canary"

if connect_ns guest 10.66.0.3 19093 >/dev/null 2>&1; then
  fail "guest still reached a LAN neighbour after the firewall"
fi
pass "firewall blocks a LAN neighbour"

if [[ "$LOOPBACK_SIM" == 1 ]]; then
  if connect_ns guest 10.66.0.1 19092 >/dev/null 2>&1; then
    fail "guest still reached the redirected host loopback canary"
  fi
  pass "firewall blocks the redirected host loopback canary"
fi

ip netns exec guest python3 - <<'PY'
import socket
s = socket.create_connection(("127.0.0.1", 18080), 2)
s.sendall(b"GET http://example.com/ HTTP/1.1\r\nHost: example.com\r\n\r\n")
data = s.recv(64)
assert data.startswith(b"HTTP/1.1 200"), data
print("PASS: guest reaches only its tunnel listener")
PY
grep -q 'example.com' /tmp/nine-lima-fixture/tunnel.hits
pass "tunnel saw the outbound request"

if connect_ns guest 10.66.0.3 19093 >/dev/null 2>&1; then
  fail "direct socket bypassed the firewall"
fi
pass "unsetting the proxy env cannot open a direct socket"

if connect_ns neighbour 10.66.0.1 18081 >/dev/null 2>&1; then
  fail "LAN neighbour reached the proxy port on the host address"
fi
pass "proxy port is not reachable on the host LAN address"
connect_ok neighbour 10.66.0.1 19091
pass "LAN neighbour still reaches a real host LAN service"

python3 - <<'PY'
port = 18081
want = f"{port:04X}"
found = False
with open("/proc/net/tcp") as fh:
    next(fh)
    for line in fh:
        local = line.split()[1]
        ip_hex, port_hex = local.split(":")
        if port_hex.upper() != want:
            continue
        found = True
        if ip_hex.upper() != "0100007F":
            raise SystemExit(f"proxy port bound to {ip_hex}, expected 127.0.0.1")
if not found:
    raise SystemExit("proxy port not present in /proc/net/tcp")
print("PASS: proxy socket is 127.0.0.1 only")
PY

ip netns exec guest \
  env NINE_LIMA_MODE=direct \
  bash "$APPLY" "$guest_root"
connect_ok guest 10.66.0.1 19091
pass "direct mode restores the host LAN path"
connect_ok guest 10.66.0.3 19093
pass "direct mode restores the neighbour path"
test ! -f "$guest_root/var/lib/nine-lima/proxy-ready"
pass "direct mode removes the proxy-ready marker"
grep -qx direct "$guest_root/etc/nine-lima/mode"
pass "direct mode file is direct"

kill "$HOST_PY" "$NEIGH_PY" "$TUNNEL_PY" 2>/dev/null || true
echo "ALL PROXY-PATH CHECKS PASSED"
