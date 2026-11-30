#!/bin/bash
# Inside the guest. Args: PORT PASSWORD_FILE
# Reads the password file, deletes it, configures `opencode service`, starts it.
# Does not print the password. Does not run `service get env`.
set -euo pipefail
export PATH="${HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin:${PATH}"

PORT="${1:-}"
PW_FILE="${2:-}"

case "$PORT" in
  ''|*[!0-9]*)
    echo "ct-guest-configure: bad port" >&2
    exit 1
    ;;
esac
if [ "$PORT" -lt 1024 ] || [ "$PORT" -gt 32767 ]; then
  echo "ct-guest-configure: port out of range" >&2
  exit 1
fi
if [ ! -f "$PW_FILE" ]; then
  echo "ct-guest-configure: password file missing" >&2
  exit 1
fi

cleanup() {
  rm -f "$PW_FILE"
}
trap cleanup EXIT

pw="$(tr -d '\r\n' < "$PW_FILE")"
rm -f "$PW_FILE"
if [ "${#pw}" -lt 32 ]; then
  echo "ct-guest-configure: password too short" >&2
  exit 1
fi

opencode service set hostname 127.0.0.1
opencode service set port "$PORT"
opencode service set remote false
opencode service set disabled false
opencode service set env NO_PROXY "localhost,127.0.0.1,::1"
opencode service set password "$pw"
unset pw

opencode service start

host_out="$(opencode service get hostname 2>/dev/null || true)"
printf '%s\n' "$host_out" | grep -q '127.0.0.1'
if printf '%s\n' "$host_out" | grep -q '0.0.0.0'; then
  echo "ct-guest-configure: hostname is 0.0.0.0" >&2
  exit 1
fi
remote_out="$(opencode service get remote 2>/dev/null || true)"
if printf '%s\n' "$remote_out" | grep -qi 'true'; then
  echo "ct-guest-configure: remote is true" >&2
  exit 1
fi
printf '%s\n' "$remote_out" | grep -qi 'false'

code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "http://127.0.0.1:${PORT}/api/info" || true)"
if [ "$code" != "401" ]; then
  echo "ct-guest-configure: expected 401 without auth, got ${code:-none}" >&2
  exit 1
fi

echo "opencode service listening on 127.0.0.1:${PORT} (401 without auth)"
