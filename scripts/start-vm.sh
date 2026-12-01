#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/proxy-policy.sh
source "$SCRIPT_DIR/lib/proxy-policy.sh"

LIMA_HOME="${LIMA_HOME:-$HOME/.lima}"
export PATH="$HOME/.local/bin:$PATH"

usage() {
  cat <<EOF
用法: start-vm [name] [--proxy PORT] [--cpus N] [--memory SIZE] [--disk SIZE]
  name               Lima VM 名稱。省略時用當前資料夾名
  --proxy PORT        guest 出站只走 host 127.0.0.1:PORT。PORT 必須已在聽。
                     唔會探測其他端口，亦冇預設端口。
  --cpus N           只在第一次建立 VM 時傳給 limactl
  --memory SIZE      同上，例如 4GiB
  --disk SIZE        同上，磁碟 GiB

冇 --proxy 就係直連，並清走舊嘅 proxy 設定。
再次執行會收到你這次指定嘅狀態（同一個端口、另一個端口、或者直連）。
用 start-vm 啟動。直接 limactl start 唔會改 proxy 政策，亦唔會幫你開 tunnel。
EOF
}

die() {
  echo "start-vm: $*" >&2
  exit 1
}

NAME=""
PROXY_PORT=""
CPUS=""
MEMORY=""
DISK=""
MODE="direct"

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --proxy)
      [[ $# -ge 2 ]] || die "--proxy needs a port. No default port is used."
      PROXY_PORT="$2"
      shift 2
      ;;
    --proxy=*)
      PROXY_PORT="${1#--proxy=}"
      [[ -n "$PROXY_PORT" ]] || die "--proxy needs a port. No default port is used."
      shift
      ;;
    --cpus)
      [[ $# -ge 2 ]] || die "--cpus needs a value"
      CPUS="$2"
      shift 2
      ;;
    --memory)
      [[ $# -ge 2 ]] || die "--memory needs a value"
      MEMORY="$2"
      shift 2
      ;;
    --disk)
      [[ $# -ge 2 ]] || die "--disk needs a value"
      DISK="$2"
      shift 2
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      [[ -z "$NAME" ]] || die "unexpected argument: $1"
      NAME="$1"
      shift
      ;;
  esac
done

if [[ -z "$NAME" ]]; then
  NAME="$(basename "$PWD" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9_-]+/-/g; s/^-+//; s/-+$//')"
  [[ -n "$NAME" ]] || NAME="default"
fi

if [[ -n "$PROXY_PORT" ]]; then
  validate_proxy_port "$PROXY_PORT" || exit 1
  if ! port_accepts_tcp "$PROXY_PORT"; then
    die "127.0.0.1:${PROXY_PORT} is not accepting TCP connections. Refusing to start a proxy path. No other port was tried."
  fi
  MODE="proxy"
fi

PROXY_URL=""
if [[ "$MODE" == proxy ]]; then
  PROXY_URL="$(guest_proxy_url)"
fi

command -v limactl >/dev/null 2>&1 || die "limactl is not on PATH. Run lima-cli setup first."

YAML="$LIMA_HOME/$NAME/lima.yaml"
HOST_CONF="$LIMA_HOME/nine-lima-host.conf"
APPLY_SRC="$SCRIPT_DIR/guest/apply-proxy-policy.sh"
PIDFILE="$LIMA_HOME/$NAME/nine-lima-tunnel.pid"
START_PID=""
WE_STOPPED=0

want_host_loopback() {
  if [[ -f "$HOST_CONF" ]] && grep -qx 'host_loopback_supported=false' "$HOST_CONF"; then
    printf 'true'
  else
    printf 'false'
  fi
}

record_host_loopback_unsupported() {
  mkdir -p "$LIMA_HOME"
  local tmp
  tmp="$(mktemp "$LIMA_HOME/nine-lima-host.XXXXXX")"
  printf 'host_loopback_supported=false\n' >"$tmp"
  mv -f "$tmp" "$HOST_CONF"
}

instance_status() {
  limactl list --format '{{.Name}} {{.Status}}' 2>/dev/null | awk -v n="$NAME" '$1 == n { print $2; exit }'
}

yaml_matches() {
  local hl="$1"
  [[ -f "$YAML" ]] || return 1
  local cur_hl cur_prop cur_proxy
  cur_hl="$(yaml_field "$YAML" hostLoopback || true)"
  cur_prop="$(yaml_field "$YAML" propagateProxyEnv || true)"
  cur_proxy="$(yaml_field "$YAML" http_proxy || true)"
  [[ "$cur_hl" == "$hl" ]] || return 1
  [[ "$cur_prop" == "false" ]] || return 1
  if [[ "$MODE" == proxy ]]; then
    [[ "$cur_proxy" == "$PROXY_URL" ]]
  else
    [[ -z "$cur_proxy" ]]
  fi
}

build_start_cmd() {
  local hl="$1"
  START_CMD=()
  if [[ ! -f "$YAML" ]]; then
    [[ -f "$LIMA_HOME/_templates/hardened.yaml" ]] || die "hardened template is missing. Run lima-cli setup or lima-cli create-vm first."
    START_CMD=(limactl start "template:hardened" "--name=$NAME" --yes --timeout 30m)
    [[ -n "$CPUS" ]] && START_CMD+=(--cpus "$CPUS")
    [[ -n "$MEMORY" ]] && START_CMD+=(--memory "$MEMORY")
    [[ -n "$DISK" ]] && START_CMD+=(--disk "$DISK")
  else
    START_CMD=(limactl start "$NAME" --timeout 30m)
  fi
  START_CMD+=(--set '.propagateProxyEnv = false')
  START_CMD+=(--set ".networkOpts.hostLoopback = ${hl}")
  if [[ "$MODE" == proxy ]]; then
    START_CMD+=(--set ".env.http_proxy = \"${PROXY_URL}\"")
    START_CMD+=(--set ".env.https_proxy = \"${PROXY_URL}\"")
    START_CMD+=(--set ".env.no_proxy = \"localhost,127.0.0.1,::1\"")
  else
    START_CMD+=(--set 'del(.env.http_proxy)')
    START_CMD+=(--set 'del(.env.https_proxy)')
    START_CMD+=(--set 'del(.env.HTTP_PROXY)')
    START_CMD+=(--set 'del(.env.HTTPS_PROXY)')
    START_CMD+=(--set 'del(.env.no_proxy)')
    START_CMD+=(--set 'del(.env.NO_PROXY)')
  fi
}

ssh_config_path() {
  printf '%s/%s/ssh.config' "$LIMA_HOME" "$NAME"
}

ssh_host() {
  local cfg
  cfg="$(ssh_config_path)"
  [[ -f "$cfg" ]] || return 1
  awk '$1 == "Host" { print $2; exit }' "$cfg"
}

ssh_base() {
  local host
  host="$(ssh_host)" || return 1
  SSH_CMD=(ssh -F "$(ssh_config_path)" -o BatchMode=yes -o ConnectTimeout=5 "$host")
}

ssh_ready() {
  ssh_base || return 1
  "${SSH_CMD[@]}" true >/dev/null 2>&1
}

stop_tunnel() {
  if [[ -f "$PIDFILE" ]]; then
    local old
    old="$(cat "$PIDFILE" 2>/dev/null || true)"
    if [[ -n "$old" ]]; then
      kill "$old" 2>/dev/null || true
      wait "$old" 2>/dev/null || true
    fi
    rm -f "$PIDFILE"
  fi
}

tunnel_spec() {
  printf '127.0.0.1:%s:127.0.0.1:%s' "$GUEST_PROXY_PORT" "$PROXY_PORT"
}

start_tunnel() {
  local spec pid args
  spec="$(tunnel_spec)"
  if [[ -f "$PIDFILE" ]]; then
    pid="$(cat "$PIDFILE" 2>/dev/null || true)"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      args="$(ps -p "$pid" -o args= 2>/dev/null || true)"
      if [[ "$args" == *"-R ${spec}"* ]]; then
        return 0
      fi
    fi
    stop_tunnel
  fi
  ssh_base || die "SSH config for ${NAME} is not ready, so the proxy tunnel cannot start."
  mkdir -p "$(dirname "$PIDFILE")"
  ssh -F "$(ssh_config_path)" \
    -o BatchMode=yes \
    -o ExitOnForwardFailure=yes \
    -o ServerAliveInterval=30 \
    -o ServerAliveCountMax=3 \
    -N \
    -R "$spec" \
    "$(ssh_host)" &
  pid=$!
  echo "$pid" >"$PIDFILE"
  sleep 0.2
  if ! kill -0 "$pid" 2>/dev/null; then
    wait "$pid" || true
    rm -f "$PIDFILE"
    die "reverse forward ${spec} failed. The VM was not left on the direct network."
  fi
}

apply_guest() {
  ssh_base || die "SSH to ${NAME} is not ready, so proxy policy was not applied."
  "${SSH_CMD[@]}" "sudo tee /usr/local/sbin/nine-lima-apply-proxy >/dev/null && sudo chmod 755 /usr/local/sbin/nine-lima-apply-proxy" \
    <"$APPLY_SRC"
  "${SSH_CMD[@]}" "sudo env NINE_LIMA_MODE=${MODE} NINE_LIMA_PROXY_URL=${PROXY_URL} NINE_LIMA_GUEST_PORT=${GUEST_PROXY_PORT} /usr/local/sbin/nine-lima-apply-proxy /"
}

write_policy_file() {
  local dir="$LIMA_HOME/$NAME" tmp
  mkdir -p "$dir"
  tmp="$(mktemp "$dir/nine-lima-proxy.XXXXXX")"
  if [[ "$MODE" == proxy ]]; then
    cat >"$tmp" <<EOF
mode=proxy
host_port=${PROXY_PORT}
guest_port=${GUEST_PROXY_PORT}
proxy_url=${PROXY_URL}
EOF
  else
    printf 'mode=direct\n' >"$tmp"
  fi
  mv -f "$tmp" "$dir/nine-lima-proxy.conf"
}

abort_boot() {
  if [[ -n "$START_PID" ]] && kill -0 "$START_PID" 2>/dev/null; then
    kill "$START_PID" 2>/dev/null || true
    wait "$START_PID" 2>/dev/null || true
  fi
  START_PID=""
  stop_tunnel
  if [[ "$WE_STOPPED" == 1 || -f "$YAML" ]]; then
    limactl stop "$NAME" >/dev/null 2>&1 || true
  fi
  die "$*"
}

wait_ssh_or_exit() {
  if [[ "${BASH_SUBSHELL:-0}" -ne 0 ]]; then
    echo "start-vm: wait_ssh_or_exit cannot run in a subshell" >&2
    exit 1
  fi
  local pid="$1" log="$2" i status
  OUTCOME="failed"
  for i in $(seq 1 360); do
    if ! kill -0 "$pid" 2>/dev/null; then
      status=0
      wait "$pid" || status=$?
      START_PID=""
      if [[ "$status" -eq 0 ]]; then
        OUTCOME="exited"
        return 0
      fi
      if [[ "$WANT_HL" == false ]] && grep -E -q 'hostLoopback: false is only supported|only supported with .*vz' "$log"; then
        OUTCOME="rejected"
        return 0
      fi
      OUTCOME="failed"
      return 0
    fi
    if ssh_ready; then
      OUTCOME="ready"
      return 0
    fi
    sleep 0.5
  done
  OUTCOME="failed"
}

launch_start() {
  local hl="$1" log="$2"
  build_start_cmd "$hl"
  "${START_CMD[@]}" >"$log" 2>&1 &
  START_PID=$!
}

boot_instance() {
  local log
  log="$(mktemp)"
  WANT_HL="$(want_host_loopback)"
  launch_start "$WANT_HL" "$log"
  wait_ssh_or_exit "$START_PID" "$log"
  if [[ "$OUTCOME" == rejected ]]; then
    echo "start-vm: this Lima rejects hostLoopback false. The guest firewall is the fence, and only the proxy tunnel is allowed out." >&2
    record_host_loopback_unsupported
    WANT_HL="true"
    launch_start "$WANT_HL" "$log"
    wait_ssh_or_exit "$START_PID" "$log"
  fi
  if [[ "$OUTCOME" == failed ]]; then
    echo "start-vm: limactl start failed" >&2
    cat "$log" >&2 || true
    rm -f "$log"
    exit 1
  fi
  rm -f "$log"
  if [[ "$MODE" == proxy ]]; then
    start_tunnel || abort_boot "proxy tunnel failed. VM was stopped. Direct network was not used as a fallback."
    apply_guest || abort_boot "guest proxy policy failed. VM was stopped. Direct network was not used as a fallback."
  fi
  if [[ -n "$START_PID" ]] && kill -0 "$START_PID" 2>/dev/null; then
    if ! wait "$START_PID"; then
      abort_boot "limactl start failed after the proxy path was applied."
    fi
    START_PID=""
  fi
  if [[ "$MODE" == direct ]]; then
    stop_tunnel
    apply_guest
  fi
}

WANT_HL="$(want_host_loopback)"
STATUS="$(instance_status || true)"

if [[ "$STATUS" == Running && -f "$YAML" ]] && yaml_matches "$WANT_HL"; then
  if [[ "$MODE" == proxy ]]; then
    start_tunnel
  else
    stop_tunnel
  fi
  apply_guest
  write_policy_file
  echo "start-vm: ${NAME} is ${MODE}"
  exit 0
fi

if [[ "$STATUS" == Running ]]; then
  limactl stop "$NAME"
  WE_STOPPED=1
fi

boot_instance
write_policy_file
echo "start-vm: ${NAME} is ${MODE}"
