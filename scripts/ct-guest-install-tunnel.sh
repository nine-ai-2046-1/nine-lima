#!/bin/bash
# Inside the guest. Args: TOKEN_FILE UNIT_FILE INGRESS_FILE UP_FILE
# Installs cloudflared's systemd unit. The token is moved to a root-only file
# and is not placed on the command line.
set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH}"

TOKEN_SRC="${1:-}"
UNIT_SRC="${2:-}"
INGRESS_SRC="${3:-}"
UP_SRC="${4:-}"

for f in "$TOKEN_SRC" "$UNIT_SRC" "$INGRESS_SRC" "$UP_SRC"; do
  if [ ! -f "$f" ]; then
    echo "ct-guest-install-tunnel: missing $f" >&2
    exit 1
  fi
done

chmod 600 "$TOKEN_SRC" || true
sudo install -d -m 700 /etc/cloudflared
sudo install -m 600 -o root -g root "$TOKEN_SRC" /etc/cloudflared/tunnel.token
rm -f "$TOKEN_SRC"

sudo install -m 644 "$UNIT_SRC" /etc/systemd/system/cloudflared-nine-lima.service
rm -f "$UNIT_SRC"

if grep -E -q -- '--token[[:space:]]|TUNNEL_TOKEN=' /etc/systemd/system/cloudflared-nine-lima.service; then
  echo "ct-guest-install-tunnel: unit file would expose the tunnel token" >&2
  exit 1
fi
if ! grep -q -- '--token-file /etc/cloudflared/tunnel.token' /etc/systemd/system/cloudflared-nine-lima.service; then
  echo "ct-guest-install-tunnel: unit is not using the token file" >&2
  exit 1
fi

mkdir -p "${HOME}/.cloudflared" "${HOME}/.local/bin"
install -m 644 "$INGRESS_SRC" "${HOME}/.cloudflared/expected-ingress.yml"
rm -f "$INGRESS_SRC"
install -m 755 "$UP_SRC" "${HOME}/.local/bin/nine-lima-ct-up"
rm -f "$UP_SRC"

sudo systemctl daemon-reload
sudo systemctl enable --now cloudflared-nine-lima.service

active=""
i=0
while [ "$i" -lt 10 ]; do
  active="$(systemctl is-active cloudflared-nine-lima 2>/dev/null || true)"
  if [ "$active" = "active" ]; then
    break
  fi
  i=$((i + 1))
  sleep 1
done
if [ "$active" != "active" ]; then
  echo "ct-guest-install-tunnel: cloudflared did not become active (${active:-unknown})" >&2
  sudo journalctl -u cloudflared-nine-lima -n 20 --no-pager 2>/dev/null | awk 'length($0) < 240 && $0 !~ /eyJ/' >&2 || true
  exit 1
fi
echo "cloudflared-nine-lima is active"
