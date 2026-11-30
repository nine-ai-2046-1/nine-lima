#!/usr/bin/env bash
# ====================================================================
# 驗證 hardened-ct：service 只聽 127.0.0.1、remote=false、
# 冇把 guest 端口轉去 host、tunnel unit 冇把 token 寫入 command line、
# 公開 URL 冇 Bypass（200/401 直接打到 origin 算失敗）。
# 用法: verify-vm-ct.sh [vm-name] [--verify-remote]
# ====================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-ct.sh
. "$SCRIPT_DIR/lib-ct.sh"

usage() {
  cat <<'EOF'
用法: lima-cli verify-vm-ct [vm-name] [--verify-remote]
      ./scripts/verify-vm-ct.sh [vm-name] [--verify-remote]

vm-name 預設 = 當前資料夾名。
讀 ~/.config/lima-cli/vms/<name>/，唔會 print 密碼或 token。
--verify-remote 先至會用 Service Token + service password 打 API hostname。
EOF
  exit 0
}

VM_NAME=""
VERIFY_REMOTE=0
if [ $# -ge 1 ]; then
  case "$1" in
    -h|--help) usage ;;
    -*) ;;
    *) VM_NAME="$1"; shift ;;
  esac
fi
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage ;;
    --verify-remote) VERIFY_REMOTE=1; shift ;;
    *)
      echo "❌ 未知選項: $1" >&2
      exit 1
      ;;
  esac
done

[ -n "$VM_NAME" ] || VM_NAME="$(ct_default_vm_name)"
ct_validate_vm_name "$VM_NAME" || exit 1
export PATH="$HOME/.local/bin:$PATH"

STATE="${HOME}/.config/lima-cli/vms/${VM_NAME}"
ENVF="${STATE}/state.env"
if [ ! -f "$ENVF" ]; then
  echo "❌ 冇 ${ENVF}。呢個 VM 未用 create-vm-ct 建立，或者 state 被移走。" >&2
  exit 1
fi

PORT="$(ct_state_get SERVICE_PORT "$ENVF")"
HUMAN="$(ct_state_get HUMAN_HOSTNAME "$ENVF")"
API="$(ct_state_get API_HOSTNAME "$ENVF")"
VMTYPE="$(ct_state_get VMTYPE "$ENVF")"
ct_validate_port "$PORT" || exit 1

PASS=0
FAIL=0
ok() { echo "  ✅ PASS: $1"; PASS=$((PASS + 1)); }
bad() { echo "  ❌ FAIL: $1"; FAIL=$((FAIL + 1)); }

mode_ok() {
  local f="$1" label="$2" mode
  if [ ! -f "$f" ]; then
    bad "${label} 唔存在: ${f}"
    return
  fi
  mode="$(ct_file_mode "$f" || true)"
  case "$mode" in
    600|400) ok "${label} mode ${mode}" ;;
    *) bad "${label} mode ${mode:-unknown}（要 600）: ${f}" ;;
  esac
}

echo "═══ hardened-ct state ═══"
if [ -d "$STATE" ]; then
  dmode="$(ct_file_mode "$STATE" || true)"
  case "$dmode" in
    700) ok "state dir mode ${dmode}" ;;
    *) bad "state dir mode ${dmode:-unknown}（建議 700）" ;;
  esac
else
  bad "state dir missing"
fi
mode_ok "${STATE}/opencode-service-password" "service password"
mode_ok "${STATE}/tunnel.token" "tunnel token"
mode_ok "${STATE}/access-client-secret" "access client secret"
mode_ok "${STATE}/access-client-id" "access client id"

echo "═══ instance posture ═══"
YAML="${HOME}/.lima/${VM_NAME}/lima.yaml"
MARKER="${HOME}/.lima/${VM_NAME}/nine-lima-template"
if [ ! -f "$YAML" ]; then
  bad "lima.yaml 唔存在"
else
  if { [ -f "$MARKER" ] && [ "$(tr -d '[:space:]' < "$MARKER")" = "hardened-ct" ]; } || grep -q 'hardened-ct' "$YAML"; then
    ok "instance 標記為 hardened-ct"
  else
    bad "instance 唔係 hardened-ct"
  fi
  actual="$(awk '/^vmType:/{print $2; exit}' "$YAML")"
  if [ "$actual" = "$VMTYPE" ]; then
    ok "vmType ${actual}"
  else
    bad "vmType yaml=${actual:-none} state=${VMTYPE}"
  fi
  hl="$(awk '
    /^networkOpts:/ {f=1; next}
    f && /^[^ #]/ {exit}
    f && /hostLoopback:/ {print $2; exit}
  ' "$YAML")"
  hl="${hl%\"}"
  hl="${hl#\"}"
  case "$VMTYPE" in
    vz)
      if [ "$hl" = "false" ]; then
        ok "hostLoopback: false（vz）"
      else
        bad "vz 必須 hostLoopback: false（而家: ${hl:-預設 true}）"
      fi
      ;;
    qemu)
      if [ "$hl" = "true" ]; then
        bad "qemu instance 明確打開 hostLoopback"
      else
        ok "qemu 冇把 hostLoopback 設成 true（隔離靠 host nft/cgroup）"
      fi
      if bash "$SCRIPT_DIR/qemu-host-isolate.sh" --status --vm "$VM_NAME"; then
        ok "qemu nft + cgroup isolation"
      else
        bad "qemu nft + cgroup isolation 未生效"
      fi
      ;;
    *)
      bad "未知 VMTYPE ${VMTYPE}"
      ;;
  esac
  if grep -q 'guestIPMustBeZero: false' "$YAML" && grep -q 'ignore: true' "$YAML"; then
    ok "portForwards ignore guest 127.0.0.1 同 0.0.0.0"
  else
    bad "lima.yaml 缺少 ignore + guestIPMustBeZero: false（空 portForwards 仍然會轉發）"
  fi
  if grep -E -q '^[[:space:]]+hostPort:' "$YAML"; then
    bad "lima.yaml 有 hostPort forward"
  else
    ok "冇 hostPort forward"
  fi
  if grep -E -q 'hostIP:[[:space:]]*"?0\.0\.0\.0"?' "$YAML"; then
    bad "lima.yaml 有 hostIP 0.0.0.0"
  else
    ok "冇 hostIP 0.0.0.0"
  fi
  if grep -E -q '^[[:space:]]+writable:[[:space:]]*true' "$YAML"; then
    bad "有 writable mount"
  else
    ok "mounts 全部唯讀"
  fi
  bad_mount=0
  locs="$(awk '
    /^mounts:/ {f=1; next}
    f && /^[^ #]/ {exit}
    f && /location:/ {print $2}
  ' "$YAML")"
  if [ -z "$locs" ]; then
    bad "lima.yaml 冇 mounts"
    bad_mount=1
  fi
  for loc in $locs; do
    loc="${loc%\"}"
    loc="${loc#\"}"
    case "$loc" in
      "~/lima-shared"|"~/lima-shared/"*|*"/lima-shared"|*"/lima-shared/"*) ;;
      *)
        echo "  ❌ FAIL: mount 唔係 ~/lima-shared: ${loc}"
        bad_mount=1
        FAIL=$((FAIL + 1))
        ;;
    esac
  done
  [ "$bad_mount" = 0 ] && ok "只掛載 ~/lima-shared"
fi

if ! command -v limactl >/dev/null 2>&1; then
  bad "limactl 唔存在"
  echo
  echo "RESULT: ${PASS} passed, ${FAIL} failed"
  exit 1
fi

echo "═══ guest service ═══"
GH="$(limactl shell "$VM_NAME" -- bash -c 'printf %s "$HOME"' 2>/dev/null || true)"
case "$GH" in
  /home/[A-Za-z0-9._-]*) ;;
  *)
    bad "讀唔到 guest HOME"
    GH=""
    ;;
esac

if [ -n "$GH" ]; then
  GDIR="${GH}/.config/nine-lima-ct"
  limactl shell "$VM_NAME" -- bash -c "mkdir -p '$GDIR' && chmod 700 '$GDIR'" >/dev/null
  limactl copy "${STATE}/opencode-service-password" "${VM_NAME}:${GDIR}/verify.password" >/dev/null
  limactl shell "$VM_NAME" -- bash -c "chmod 600 '$GDIR/verify.password'" >/dev/null
  limactl copy "$SCRIPT_DIR/ct-guest-verify.sh" "${VM_NAME}:${GDIR}/verify.sh" >/dev/null
  guest_out="$(limactl shell "$VM_NAME" -- bash "$GDIR/verify.sh" "$PORT" "$GDIR/verify.password" 2>/dev/null || true)"
  limactl shell "$VM_NAME" -- bash -c "rm -f '$GDIR/verify.password'" >/dev/null || true

  get_kv() {
    printf '%s\n' "$guest_out" | awk -F= -v k="$1" '$1==k {print substr($0, index($0, "=")+1); exit}'
  }
  ver_ok="$(get_kv VERSION_OK)"
  hostname="$(get_kv HOSTNAME)"
  port_seen="$(get_kv PORT_SEEN)"
  remote="$(get_kv REMOTE)"
  disabled="$(get_kv DISABLED)"
  unauth="$(get_kv UNAUTH)"
  auth="$(get_kv AUTH)"
  unit_ok="$(get_kv UNIT_OK)"
  token_mode="$(get_kv TOKEN_MODE)"
  token_owner="$(get_kv TOKEN_OWNER)"
  cf_active="$(get_kv CLOUDFLARED)"

  if [ "$ver_ok" = 1 ]; then
    ok "opencode 2.4.2"
  else
    bad "opencode 唔係 2.4.2（${ver_ok:-missing}）"
  fi
  case "$hostname" in
    127.0.0.1)
      ok "hostname 127.0.0.1"
      ;;
    *0.0.0.0*)
      bad "hostname 含 0.0.0.0"
      ;;
    *)
      bad "hostname 唔係 127.0.0.1（${hostname:-empty}）"
      ;;
  esac
  digits="$(printf '%s' "$port_seen" | tr -cd '0-9')"
  if [ "$digits" = "$PORT" ]; then
    ok "port ${PORT}"
  else
    bad "port 唔係 ${PORT}（${port_seen:-empty}）"
  fi
  case "$remote" in
    *true*) bad "remote=true（OpenTunnel 必須關閉）" ;;
    *false*) ok "remote=false" ;;
    *) bad "remote 讀唔到（${remote:-empty}）" ;;
  esac
  case "$disabled" in
    *true*) bad "disabled=true（pairing 會壞）" ;;
    *false*) ok "disabled=false" ;;
    *) echo "  ⚠️  WARN: disabled 讀唔到（${disabled:-empty}）" ;;
  esac
  if [ "$unauth" = "401" ]; then
    ok "guest 127.0.0.1 冇 auth = 401"
  else
    bad "guest 未授權回應 ${unauth:-none}（預期 401）"
  fi
  if [ "$auth" = "200" ]; then
    ok "guest Basic Auth = 200"
  else
    bad "guest Basic Auth 回應 ${auth:-none}（預期 200）"
  fi
  listen_bad=0
  listen_ok=0
  while IFS= read -r line; do
    case "$line" in
      LISTEN=*)
        addr="${line#LISTEN=}"
        case "$addr" in
          ss-missing)
            listen_bad=1
            ;;
          127.0.0.1:"$PORT"|\[::1\]:"$PORT"|\[::ffff:127.0.0.1\]:"$PORT")
            listen_ok=1
            ;;
          "") ;;
          *)
            listen_bad=1
            ;;
        esac
        ;;
    esac
  done <<EOF
$guest_out
EOF
  if [ "$listen_bad" = 1 ]; then
    bad "listener 唔係只綁 127.0.0.1:${PORT}"
  elif [ "$listen_ok" = 1 ]; then
    ok "listener 只係 127.0.0.1:${PORT}"
  else
    bad "搵唔到 127.0.0.1:${PORT} listener"
  fi
  if [ "$unit_ok" = 1 ]; then
    ok "cloudflared unit 用 token-file，command line 冇 token"
  else
    bad "cloudflared unit 唔安全或者唔存在"
  fi
  case "$token_mode" in
    600|400) ok "guest tunnel token mode ${token_mode} owner ${token_owner}" ;;
    *) bad "guest tunnel token mode ${token_mode:-missing}" ;;
  esac
  if [ "$token_owner" != "root" ] && [ "$token_owner" != "missing" ]; then
    bad "guest tunnel token owner 唔係 root（${token_owner}）"
  fi
  if [ "$cf_active" = "active" ]; then
    ok "cloudflared-nine-lima active"
  else
    bad "cloudflared-nine-lima 狀態 ${cf_active:-unknown}"
  fi
fi

echo "═══ public edge（冇帶憑證）═══"
public_code() {
  curl -s -o /dev/null -w '%{http_code}' --max-time 20 --max-redirs 0 "$1" || true
}
check_public() {
  local url="$1" label="$2" code
  code="$(public_code "$url")"
  case "$code" in
    301|302|303|307|308|403)
      ok "${label} 未授權 = ${code}（Access 擋喺前面）"
      ;;
    200|401)
      bad "${label} 未授權 = ${code}。請求打到 origin，Access 未套用或者係 Bypass"
      ;;
    000|"")
      echo "  ⚠️  WARN: ${label} 連唔到。DNS / tunnel 可能未就緒，之後再跑 verify-vm-ct。"
      ;;
    *)
      echo "  ⚠️  WARN: ${label} 回應 ${code}。go-live 前要見到 302/403，而唔係 200/401。"
      ;;
  esac
}
check_public "https://${HUMAN}/" "human ${HUMAN}"
check_public "https://${API}/api/info" "api ${API}"

if [ "$VERIFY_REMOTE" = 1 ]; then
  echo "═══ API with Service Token（--verify-remote）═══"
  cfg="$(mktemp)"
  chmod 600 "$cfg"
  pw="$(tr -d '\r\n' < "${STATE}/opencode-service-password")"
  cid="$(tr -d '\r\n' < "${STATE}/access-client-id")"
  sec="$(tr -d '\r\n' < "${STATE}/access-client-secret")"
  {
    printf 'silent\n'
    printf 'max-redirs = 0\n'
    printf 'max-time = 25\n'
    printf 'output = "/dev/null"\n'
    printf 'write-out = "%%{http_code}"\n'
    printf 'header = "CF-Access-Client-Id: %s"\n' "$cid"
    printf 'header = "CF-Access-Client-Secret: %s"\n' "$sec"
    printf 'url = "https://%s/api/info"\n' "$API"
  } > "$cfg"
  no_basic="$(curl --config "$cfg" || true)"
  {
    printf 'user = "opencode:%s"\n' "$pw"
  } >> "$cfg"
  with_basic="$(curl --config "$cfg" || true)"
  rm -f "$cfg"
  unset pw sec cid
  if [ "$no_basic" = "401" ]; then
    ok "API 有 Service Token、冇 Basic Auth = 401"
  else
    bad "API 有 Service Token、冇 Basic Auth = ${no_basic:-000}（預期 401）"
  fi
  if [ "$with_basic" = "200" ]; then
    ok "API Service Token + Basic Auth = 200"
  else
    bad "API Service Token + Basic Auth = ${with_basic:-000}（預期 200）"
  fi
fi

echo
echo "════════════════════════════════"
echo "RESULT: ${PASS} passed, ${FAIL} failed"
echo "════════════════════════════════"
[ "$FAIL" -eq 0 ]
