#!/usr/bin/env bash
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo "source scripts/lib/proxy-policy.sh" >&2
  exit 1
fi

GUEST_PROXY_PORT=18080

validate_proxy_port() {
  local port="$1"
  if [[ ! "$port" =~ ^[0-9]+$ ]]; then
    echo "start-vm: --proxy needs a TCP port from 1 to 65535 (got '${port}'). No default port is used." >&2
    return 1
  fi
  if [[ "$port" -lt 1 || "$port" -gt 65535 ]]; then
    echo "start-vm: --proxy port ${port} is outside 1-65535. No default port is used." >&2
    return 1
  fi
}

guest_proxy_url() {
  printf 'http://127.0.0.1:%s' "$GUEST_PROXY_PORT"
}

port_accepts_tcp() {
  local port="$1"
  local pid i
  (echo >/dev/tcp/127.0.0.1/"$port") >/dev/null 2>&1 &
  pid=$!
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid" || return 1
      return 0
    fi
    sleep 0.1
  done
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  return 1
}

yaml_field() {
  local file="$1" key="$2"
  awk -v k="$key" '$1 == k ":" { print $2; exit }' "$file"
}
