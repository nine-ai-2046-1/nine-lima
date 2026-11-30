#!/bin/bash
# Re-start the in-guest OpenCode service after a reboot.
# cloudflared is a systemd unit and is not started here unless it is down.
# This script prints status only. It does not print the service password,
# tunnel token, or `opencode service get env`.
set -euo pipefail
export PATH="${HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin:${PATH}"

opencode service start
opencode service status
echo "hostname=$(opencode service get hostname)"
echo "port=$(opencode service get port)"
echo "remote=$(opencode service get remote)"

if command -v systemctl >/dev/null 2>&1; then
  if ! systemctl is-active --quiet cloudflared-nine-lima; then
    sudo systemctl start cloudflared-nine-lima
  fi
  systemctl is-active cloudflared-nine-lima
fi
