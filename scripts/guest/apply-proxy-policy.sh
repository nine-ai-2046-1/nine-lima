#!/usr/bin/env bash
set -euo pipefail

ROOT="${1:-/}"
MODE="${NINE_LIMA_MODE:-}"
URL="${NINE_LIMA_PROXY_URL:-}"
PORT="${NINE_LIMA_GUEST_PORT:-18080}"
NO_PROXY_LIST="localhost,127.0.0.1,::1"

if [[ "$MODE" != proxy && "$MODE" != direct ]]; then
  echo "nine-lima-apply-proxy: NINE_LIMA_MODE must be proxy or direct" >&2
  exit 1
fi
if [[ "$MODE" == proxy && -z "$URL" ]]; then
  echo "nine-lima-apply-proxy: proxy mode needs NINE_LIMA_PROXY_URL" >&2
  exit 1
fi
if [[ "$ROOT" == / && "${NINE_LIMA_SKIP_FIREWALL:-}" == 1 ]]; then
  echo "nine-lima-apply-proxy: refusing to skip the egress firewall on /" >&2
  exit 1
fi

write_file() {
  local path="$1"
  local body="$2"
  mkdir -p "$(dirname "$path")"
  local tmp
  tmp="$(mktemp "${path}.tmp.XXXXXX")"
  printf '%s\n' "$body" >"$tmp"
  if [[ -f "$path" ]] && cmp -s "$tmp" "$path"; then
    rm -f "$tmp"
    return 0
  fi
  mv -f "$tmp" "$path"
}

remove_file() {
  rm -f "$1"
}

chain_apply() {
  local bin="$1"
  "$bin" -N NINE_LIMA_EGRESS 2>/dev/null || true
  "$bin" -F NINE_LIMA_EGRESS
  "$bin" -A NINE_LIMA_EGRESS -o lo -j ACCEPT
  "$bin" -A NINE_LIMA_EGRESS -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  "$bin" -A NINE_LIMA_EGRESS -j REJECT
  while "$bin" -D OUTPUT -j NINE_LIMA_EGRESS 2>/dev/null; do
    :
  done
  "$bin" -I OUTPUT 1 -j NINE_LIMA_EGRESS
}

chain_remove() {
  local bin="$1"
  while "$bin" -D OUTPUT -j NINE_LIMA_EGRESS 2>/dev/null; do
    :
  done
  "$bin" -F NINE_LIMA_EGRESS 2>/dev/null || true
  "$bin" -X NINE_LIMA_EGRESS 2>/dev/null || true
}

install_firewall() {
  if ! command -v iptables >/dev/null 2>&1; then
    echo "nine-lima-apply-proxy: iptables is missing; proxy mode will not use the direct network" >&2
    return 1
  fi
  chain_apply iptables
  if [[ -e /proc/net/if_inet6 ]]; then
    if ! command -v ip6tables >/dev/null 2>&1; then
      echo "nine-lima-apply-proxy: ip6tables is missing; refusing to leave IPv6 egress open" >&2
      return 1
    fi
    chain_apply ip6tables
  fi
}

remove_firewall() {
  if command -v iptables >/dev/null 2>&1; then
    chain_remove iptables
  fi
  if command -v ip6tables >/dev/null 2>&1; then
    chain_remove ip6tables
  fi
}

ensure_git_include() {
  local gitcfg="$ROOT/etc/gitconfig"
  local include='path = /etc/nine-lima/git-proxy.config'
  mkdir -p "$ROOT/etc"
  touch "$gitcfg"
  if grep -qxF "$include" "$gitcfg"; then
    return 0
  fi
  if ! grep -q '^\[include\]' "$gitcfg"; then
    printf '\n[include]\n\t%s\n' "$include" >>"$gitcfg"
  else
    printf '\t%s\n' "$include" >>"$gitcfg"
  fi
}

drop_git_include() {
  local gitcfg="$ROOT/etc/gitconfig"
  [[ -f "$gitcfg" ]] || return 0
  grep -vxF $'\tpath = /etc/nine-lima/git-proxy.config' "$gitcfg" | grep -vxF 'path = /etc/nine-lima/git-proxy.config' >"${gitcfg}.tmp" || true
  mv -f "${gitcfg}.tmp" "$gitcfg"
}

if [[ "$MODE" == proxy ]]; then
  write_file "$ROOT/etc/nine-lima/mode" "proxy"
  write_file "$ROOT/etc/nine-lima/proxy-url" "$URL"
  write_file "$ROOT/etc/profile.d/nine-lima-proxy.sh" "$(cat <<EOF
export http_proxy='$URL'
export https_proxy='$URL'
export HTTP_PROXY='$URL'
export HTTPS_PROXY='$URL'
export no_proxy='$NO_PROXY_LIST'
export NO_PROXY='$NO_PROXY_LIST'
EOF
)"
  write_file "$ROOT/etc/apt/apt.conf.d/99nine-lima-proxy" "$(cat <<EOF
Acquire::http::Proxy "$URL";
Acquire::https::Proxy "$URL";
EOF
)"
  write_file "$ROOT/etc/npmrc" "$(cat <<EOF
proxy=$URL
https-proxy=$URL
noproxy=$NO_PROXY_LIST
EOF
)"
  write_file "$ROOT/etc/nine-lima/owns-npmrc" "owns"
  write_file "$ROOT/etc/nine-lima/git-proxy.config" "$(cat <<EOF
[http]
	proxy = $URL
[https]
	proxy = $URL
EOF
)"
  ensure_git_include
  write_file "$ROOT/etc/systemd/system.conf.d/99-nine-lima-proxy.conf" "$(cat <<EOF
[Manager]
DefaultEnvironment="http_proxy=$URL"
DefaultEnvironment="https_proxy=$URL"
DefaultEnvironment="HTTP_PROXY=$URL"
DefaultEnvironment="HTTPS_PROXY=$URL"
DefaultEnvironment="no_proxy=$NO_PROXY_LIST"
DefaultEnvironment="NO_PROXY=$NO_PROXY_LIST"
EOF
)"
  if [[ "$(id -u)" -eq 0 ]]; then
    install_firewall
  elif [[ "${NINE_LIMA_SKIP_FIREWALL:-}" != 1 ]]; then
    echo "nine-lima-apply-proxy: proxy mode needs root to install the egress firewall" >&2
    exit 1
  fi
  write_file "$ROOT/var/lib/nine-lima/proxy-ready" "guest_port=$PORT"
else
  write_file "$ROOT/etc/nine-lima/mode" "direct"
  remove_file "$ROOT/etc/nine-lima/proxy-url"
  write_file "$ROOT/etc/profile.d/nine-lima-proxy.sh" "$(cat <<'EOF'
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY ftp_proxy FTP_PROXY || true
EOF
)"
  remove_file "$ROOT/etc/apt/apt.conf.d/99nine-lima-proxy"
  if [[ -f "$ROOT/etc/nine-lima/owns-npmrc" ]]; then
    remove_file "$ROOT/etc/npmrc"
    remove_file "$ROOT/etc/nine-lima/owns-npmrc"
  fi
  remove_file "$ROOT/etc/nine-lima/git-proxy.config"
  drop_git_include
  remove_file "$ROOT/etc/systemd/system.conf.d/99-nine-lima-proxy.conf"
  remove_file "$ROOT/var/lib/nine-lima/proxy-ready"
  if [[ "$(id -u)" -eq 0 ]]; then
    remove_firewall
  fi
fi
