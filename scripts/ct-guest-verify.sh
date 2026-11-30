#!/bin/bash
# Inside the guest. Prints KEY=value lines only. Never prints secrets.
# Args: PORT PASSWORD_FILE
set -euo pipefail
export PATH="${HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin:${PATH}"

PORT="${1:-}"
PW_FILE="${2:-}"

case "$PORT" in
  ''|*[!0-9]*)
    echo "VERIFY_ERROR=bad-port"
    exit 1
    ;;
esac

ver="$(opencode --version 2>&1 || true)"
if printf '%s\n' "$ver" | grep -Eq '(^|[^0-9])2\.4\.2([^0-9]|$)'; then
  echo "VERSION_OK=1"
else
  echo "VERSION_OK=0"
  echo "VERSION_SEEN=$(printf '%s' "$ver" | tr '\n' ' ' | cut -c1-80)"
fi

host_out="$(opencode service get hostname 2>/dev/null | tail -n 1 | tr -d '[:space:]' || true)"
echo "HOSTNAME=${host_out}"
port_out="$(opencode service get port 2>/dev/null | tail -n 1 | tr -d '[:space:]' || true)"
echo "PORT_SEEN=${port_out}"
remote_out="$(opencode service get remote 2>/dev/null | tail -n 1 | tr -d '[:space:]' || true)"
echo "REMOTE=${remote_out}"
disabled_out="$(opencode service get disabled 2>/dev/null | tail -n 1 | tr -d '[:space:]' || true)"
echo "DISABLED=${disabled_out}"

if command -v ss >/dev/null 2>&1; then
  ss -H -lnt 2>/dev/null | awk -v p="${PORT}" '{
      n = split($4, a, ":")
      if (a[n] == p) print $4
    }' | while read -r addr; do
    echo "LISTEN=${addr}"
  done
else
  echo "LISTEN=ss-missing"
fi

code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "http://127.0.0.1:${PORT}/api/info" || true)"
echo "UNAUTH=${code:-000}"

if [ -n "$PW_FILE" ] && [ -f "$PW_FILE" ]; then
  chmod 600 "$PW_FILE" || true
  cfg="$(mktemp)"
  chmod 600 "$cfg"
  pw="$(tr -d '\r\n' < "$PW_FILE")"
  rm -f "$PW_FILE"
  {
    printf 'silent\n'
    printf 'max-time = 15\n'
    printf 'output = "/dev/null"\n'
    printf 'write-out = "%%{http_code}"\n'
    printf 'user = "opencode:%s"\n' "$pw"
    printf 'url = "http://127.0.0.1:%s/api/info"\n' "$PORT"
  } > "$cfg"
  unset pw
  auth="$(curl --config "$cfg" || true)"
  rm -f "$cfg"
  echo "AUTH=${auth:-000}"
else
  echo "AUTH=skip"
fi

unit="/etc/systemd/system/cloudflared-nine-lima.service"
if [ -f "$unit" ] \
  && grep -q -- '--token-file /etc/cloudflared/tunnel.token' "$unit" \
  && ! grep -E -q -- '--token[[:space:]]|TUNNEL_TOKEN=' "$unit"; then
  echo "UNIT_OK=1"
else
  echo "UNIT_OK=0"
fi

if [ -f /etc/cloudflared/tunnel.token ]; then
  echo "TOKEN_MODE=$(stat -c '%a' /etc/cloudflared/tunnel.token 2>/dev/null || echo missing)"
  echo "TOKEN_OWNER=$(stat -c '%U' /etc/cloudflared/tunnel.token 2>/dev/null || echo missing)"
else
  echo "TOKEN_MODE=missing"
  echo "TOKEN_OWNER=missing"
fi

echo "CLOUDFLARED=$(systemctl is-active cloudflared-nine-lima 2>/dev/null || true)"
