#!/usr/bin/env bash
# ====================================================================
# 建立 hardened-ct VM：guest 內 opencode service + cloudflared
# 用法: create-vm-ct.sh [vm-name] [flags]
# 所有 Cloudflare / Access / hostname 都係呼叫時先提供，唔會寫入 git。
# ====================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-ct.sh
. "$SCRIPT_DIR/lib-ct.sh"

usage() {
  cat <<'EOF'
用法: lima-cli create-vm-ct [vm-name] [flags]
      ./scripts/create-vm-ct.sh [vm-name] [flags]

vm-name 預設 = 當前資料夾名。所有環境相關 ID 都要喺建立時提供（flag 或互動 prompt）。
模板、repo、文件入面冇真實 Cloudflare 帳號、zone、tunnel、hostname、email、token、password。

必要（建立 / --reconfigure）:
  --domain ZONE_DOMAIN          Cloudflare zone，例如你自己嘅域名（唔好用 example.com）
  --human-hostname FQDN         人用 hostname（Access Allow + email + MFA）
  --api-hostname FQDN           API hostname（Access Service Auth only）。必須同 human 唔同
  --account-id HEX32            Cloudflare account id
  --zone-id HEX32               Cloudflare zone id
  --tunnel-name NAME            已存在嘅 named tunnel（唔好用 quick tunnel）
  --tunnel-id UUID              該 tunnel 嘅 id
  --tunnel-token-file PATH      tunnel token 檔（單行、mode 600）。優先用呢個
  --access-email EMAIL          可重複。Human Access policy 允許嘅電郵
  --access-idp NAME             你喺 Access 用嘅 IdP / MFA 標籤，例如 one-time-pin+independent-mfa
                                拒絕 bypass / public / none
  --access-client-id ID         呢個 VM 專用 Service Token client id（通常 *.access）
  --access-client-secret-file PATH
                                Service Token client secret 檔（單行、mode 600）

憑證亦可以（唔建議，會留喺 shell history）:
  --tunnel-token TOKEN
  --access-client-secret SECRET

可選:
  --service-port PORT           預設 4096，範圍 1024-32767（唔好用 49374）
  --service-password-file PATH  唔提供就喺本機產生 32+ 字元密碼，只寫入 mode 600 檔
  --rotate-service-password     同 --reconfigure 一齊用，重新產生密碼
  --cpus N  --memory SIZE  --disk SIZE
  --skip-tts-skill
  --reconfigure                 VM 已存在時重寫 guest service / tunnel
  --non-interactive             缺 flag 就失敗，唔 prompt
  --dry-run                     只顯示會做咩，唔寫 state、唔啟動 VM
  --verify-remote               額外用 Service Token + 密碼打 API hostname
  --allow-qemu                  只限 Linux。渲染 qemu instance（唔寫 hostLoopback: false）
  --apply-qemu-isolation        同 --allow-qemu 一齊必須。套用 scripts/qemu-host-isolate.sh

你要事先喺 Cloudflare 做好（CLI 唔會代你改帳號）:
  named tunnel（dashboard / remotely-managed config，唔係 quick tunnel）
  public hostname: human 同 api 都指向 http://127.0.0.1:<port>
  catch-all HTTP 404
  human Access app: Allow、只限上面嘅 email、Require MFA、Independent MFA、session 6h、冇 Bypass
  api Access app: 只有 Service Auth + 呢粒 Service Token、session 6h、冇 Allow+IdP、冇 Bypass
  DNS 由 tunnel route 指去 tunnel，唔好手寫 A record 去 origin

CLI 會做:
  vz（macOS）: hostLoopback false + 禁止把 guest 端口轉去 host
  Linux 只有明確 --allow-qemu --apply-qemu-isolation 先至建立，並立刻套 nft/cgroup
  guest 內 cloudflared（token file，唔放上 command line）
  opencode service：127.0.0.1、remote false、disabled false、本機產生嘅密碼
  兩層：Access + service password。一層都唔會當完成

密碼同 token 只寫入:
  ~/.config/lima-cli/vms/<vm-name>/   （目錄 700、檔 600）
  guest /etc/cloudflared/tunnel.token （root 600）
  以及 opencode 自己嘅 service 設定。唔會 print 出嚟。
EOF
  exit 0
}

VM_NAME=""
PORT="4096"
DOMAIN=""
HUMAN_RAW=""
API_RAW=""
ACCOUNT_ID=""
ZONE_ID=""
TUNNEL_NAME=""
TUNNEL_ID=""
TUNNEL_TOKEN_FILE=""
TUNNEL_TOKEN_INLINE=""
ACCESS_IDP=""
ACCESS_CLIENT_ID=""
ACCESS_SECRET_FILE=""
ACCESS_SECRET_INLINE=""
SERVICE_PASSWORD_FILE=""
CPUS=""
MEMORY=""
DISK=""
INSTALL_SKILL=1
DRY=0
NONINTERACTIVE=0
RECONFIGURE=0
ROTATE_PW=0
PORT_SET=0
VERIFY_REMOTE=0
ALLOW_QEMU=0
APPLY_QEMU=0
EMAILS=()
INLINE_TOKEN_TMP=""
INLINE_SECRET_TMP=""

cleanup_inline() {
  if [ -n "$INLINE_TOKEN_TMP" ]; then
    rm -f "$INLINE_TOKEN_TMP"
  fi
  if [ -n "$INLINE_SECRET_TMP" ]; then
    rm -f "$INLINE_SECRET_TMP"
  fi
  return 0
}
trap cleanup_inline EXIT

if [ $# -ge 1 ]; then
  case "$1" in
    -h|--help) usage ;;
  esac
fi
if [ $# -ge 1 ]; then
  case "$1" in
    -*) ;;
    *) VM_NAME="$1"; shift ;;
  esac
fi

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage ;;
    --domain) [ $# -ge 2 ] || ct_die "❌ --domain 需要參數"; DOMAIN="$2"; shift 2 ;;
    --human-hostname) [ $# -ge 2 ] || ct_die "❌ --human-hostname 需要參數"; HUMAN_RAW="$2"; shift 2 ;;
    --api-hostname) [ $# -ge 2 ] || ct_die "❌ --api-hostname 需要參數"; API_RAW="$2"; shift 2 ;;
    --account-id) [ $# -ge 2 ] || ct_die "❌ --account-id 需要參數"; ACCOUNT_ID="$2"; shift 2 ;;
    --zone-id) [ $# -ge 2 ] || ct_die "❌ --zone-id 需要參數"; ZONE_ID="$2"; shift 2 ;;
    --tunnel-name) [ $# -ge 2 ] || ct_die "❌ --tunnel-name 需要參數"; TUNNEL_NAME="$2"; shift 2 ;;
    --tunnel-id) [ $# -ge 2 ] || ct_die "❌ --tunnel-id 需要參數"; TUNNEL_ID="$2"; shift 2 ;;
    --tunnel-token-file) [ $# -ge 2 ] || ct_die "❌ --tunnel-token-file 需要參數"; TUNNEL_TOKEN_FILE="$2"; shift 2 ;;
    --tunnel-token) [ $# -ge 2 ] || ct_die "❌ --tunnel-token 需要參數"; TUNNEL_TOKEN_INLINE="$2"; shift 2 ;;
    --access-email) [ $# -ge 2 ] || ct_die "❌ --access-email 需要參數"; EMAILS+=("$2"); shift 2 ;;
    --access-idp) [ $# -ge 2 ] || ct_die "❌ --access-idp 需要參數"; ACCESS_IDP="$2"; shift 2 ;;
    --access-client-id) [ $# -ge 2 ] || ct_die "❌ --access-client-id 需要參數"; ACCESS_CLIENT_ID="$2"; shift 2 ;;
    --access-client-secret-file) [ $# -ge 2 ] || ct_die "❌ --access-client-secret-file 需要參數"; ACCESS_SECRET_FILE="$2"; shift 2 ;;
    --access-client-secret) [ $# -ge 2 ] || ct_die "❌ --access-client-secret 需要參數"; ACCESS_SECRET_INLINE="$2"; shift 2 ;;
    --service-port) [ $# -ge 2 ] || ct_die "❌ --service-port 需要參數"; PORT="$2"; PORT_SET=1; shift 2 ;;
    --service-password-file) [ $# -ge 2 ] || ct_die "❌ --service-password-file 需要參數"; SERVICE_PASSWORD_FILE="$2"; shift 2 ;;
    --cpus) [ $# -ge 2 ] || ct_die "❌ --cpus 需要參數"; CPUS="$2"; shift 2 ;;
    --memory) [ $# -ge 2 ] || ct_die "❌ --memory 需要參數"; MEMORY="$2"; shift 2 ;;
    --disk) [ $# -ge 2 ] || ct_die "❌ --disk 需要參數"; DISK="$2"; shift 2 ;;
    --skip-tts-skill) INSTALL_SKILL=0; shift ;;
    --dry-run) DRY=1; shift ;;
    --non-interactive) NONINTERACTIVE=1; shift ;;
    --reconfigure) RECONFIGURE=1; shift ;;
    --rotate-service-password) ROTATE_PW=1; shift ;;
    --verify-remote) VERIFY_REMOTE=1; shift ;;
    --allow-qemu) ALLOW_QEMU=1; shift ;;
    --apply-qemu-isolation) APPLY_QEMU=1; shift ;;
    *)
      echo "❌ 未知選項: $1" >&2
      exit 1
      ;;
  esac
done

[ -n "$VM_NAME" ] || VM_NAME="$(ct_default_vm_name)"
ct_validate_vm_name "$VM_NAME" || exit 1
export PATH="$HOME/.local/bin:$PATH"

expand_path() {
  case "$1" in
    "~/"*) printf '%s' "$HOME/${1#~/}" ;;
    "~") printf '%s' "$HOME" ;;
    *) printf '%s' "$1" ;;
  esac
}

if [ -n "$TUNNEL_TOKEN_INLINE" ] && [ -n "$TUNNEL_TOKEN_FILE" ]; then
  ct_die "❌ --tunnel-token 同 --tunnel-token-file 只可以揀一個"
fi
if [ -n "$ACCESS_SECRET_INLINE" ] && [ -n "$ACCESS_SECRET_FILE" ]; then
  ct_die "❌ --access-client-secret 同 --access-client-secret-file 只可以揀一個"
fi
if [ -n "$TUNNEL_TOKEN_INLINE" ]; then
  echo "⚠️  --tunnel-token 會留喺 shell history。之後改用 --tunnel-token-file，並清呢條 history。" >&2
  INLINE_TOKEN_TMP="$(mktemp)"
  chmod 600 "$INLINE_TOKEN_TMP"
  printf '%s' "$TUNNEL_TOKEN_INLINE" > "$INLINE_TOKEN_TMP"
  TUNNEL_TOKEN_INLINE=""
  TUNNEL_TOKEN_FILE="$INLINE_TOKEN_TMP"
fi
if [ -n "$ACCESS_SECRET_INLINE" ]; then
  echo "⚠️  --access-client-secret 會留喺 shell history。之後改用 --access-client-secret-file。" >&2
  INLINE_SECRET_TMP="$(mktemp)"
  chmod 600 "$INLINE_SECRET_TMP"
  printf '%s' "$ACCESS_SECRET_INLINE" > "$INLINE_SECRET_TMP"
  ACCESS_SECRET_INLINE=""
  ACCESS_SECRET_FILE="$INLINE_SECRET_TMP"
fi

[ -n "$TUNNEL_TOKEN_FILE" ] && TUNNEL_TOKEN_FILE="$(expand_path "$TUNNEL_TOKEN_FILE")"
[ -n "$ACCESS_SECRET_FILE" ] && ACCESS_SECRET_FILE="$(expand_path "$ACCESS_SECRET_FILE")"
[ -n "$SERVICE_PASSWORD_FILE" ] && SERVICE_PASSWORD_FILE="$(expand_path "$SERVICE_PASSWORD_FILE")"

STATE="${HOME}/.config/lima-cli/vms/${VM_NAME}"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
TEMPLATE_SRC="${REPO_ROOT}/templates/hardened-ct.yaml"

vm_names() {
  if command -v limactl >/dev/null 2>&1; then
    if limactl list --format '{{.Name}}' 2>/dev/null; then
      return 0
    fi
    limactl list 2>/dev/null | awk 'NR>1 {print $1}'
  fi
}

vm_exists() {
  vm_names | grep -qx "$VM_NAME"
}

vm_is_ct() {
  local yaml="${HOME}/.lima/${VM_NAME}/lima.yaml"
  local marker="${HOME}/.lima/${VM_NAME}/nine-lima-template"
  if [ -f "$marker" ] && [ "$(tr -d '[:space:]' < "$marker")" = "hardened-ct" ]; then
    return 0
  fi
  if [ -f "$yaml" ] && grep -q 'hardened-ct' "$yaml"; then
    return 0
  fi
  return 1
}

if command -v limactl >/dev/null 2>&1 && vm_exists && ! vm_is_ct; then
  ct_die "❌ VM ${VM_NAME} 已存在，但唔係 hardened-ct。唔會改佢、唔會停佢。"
fi

load_state_defaults() {
  local envf="${STATE}/state.env"
  [ -f "$envf" ] || return 0
  [ -n "$DOMAIN" ] || DOMAIN="$(ct_state_get DOMAIN "$envf" || true)"
  [ -n "$HUMAN_RAW" ] || HUMAN_RAW="$(ct_state_get HUMAN_HOSTNAME "$envf" || true)"
  [ -n "$API_RAW" ] || API_RAW="$(ct_state_get API_HOSTNAME "$envf" || true)"
  [ -n "$ACCOUNT_ID" ] || ACCOUNT_ID="$(ct_state_get ACCOUNT_ID "$envf" || true)"
  [ -n "$ZONE_ID" ] || ZONE_ID="$(ct_state_get ZONE_ID "$envf" || true)"
  [ -n "$TUNNEL_NAME" ] || TUNNEL_NAME="$(ct_state_get TUNNEL_NAME "$envf" || true)"
  [ -n "$TUNNEL_ID" ] || TUNNEL_ID="$(ct_state_get TUNNEL_ID "$envf" || true)"
  [ -n "$ACCESS_IDP" ] || ACCESS_IDP="$(ct_state_get ACCESS_IDP "$envf" || true)"
  if [ "$PORT_SET" != 1 ]; then
    local saved
    saved="$(ct_state_get SERVICE_PORT "$envf" || true)"
    [ -n "$saved" ] && PORT="$saved"
  fi
  if [ "${#EMAILS[@]}" -eq 0 ] && [ -f "${STATE}/access-emails.txt" ]; then
    local line
    while IFS= read -r line; do
      line="$(ct_trim "$line")"
      [ -n "$line" ] && EMAILS+=("$line")
    done < "${STATE}/access-emails.txt"
  fi
  [ -n "$TUNNEL_TOKEN_FILE" ] || TUNNEL_TOKEN_FILE="${STATE}/tunnel.token"
  [ -n "$ACCESS_SECRET_FILE" ] || ACCESS_SECRET_FILE="${STATE}/access-client-secret"
  if [ -z "$ACCESS_CLIENT_ID" ] && [ -f "${STATE}/access-client-id" ]; then
    ACCESS_CLIENT_ID="$(tr -d '\r\n' < "${STATE}/access-client-id")"
  fi
  if [ -z "$SERVICE_PASSWORD_FILE" ] && [ "$ROTATE_PW" != 1 ] && [ -f "${STATE}/opencode-service-password" ]; then
    SERVICE_PASSWORD_FILE="${STATE}/opencode-service-password"
  fi
}

EXISTING=0
if command -v limactl >/dev/null 2>&1 && vm_exists && vm_is_ct; then
  EXISTING=1
fi
if [ "$EXISTING" = 1 ] || [ "$RECONFIGURE" = 1 ]; then
  load_state_defaults
fi

can_prompt() {
  [ "$NONINTERACTIVE" != 1 ] && [ -t 0 ]
}

prompt_into() {
  # $1 var name, $2 message, $3 secret=1
  local __var="$1" __msg="$2" __secret="${3:-0}" __ans
  if [ "$__secret" = 1 ]; then
    printf '%s: ' "$__msg" >&2
    IFS= read -rs __ans || ct_die "❌ prompt 被中斷"
    printf '\n' >&2
  else
    printf '%s: ' "$__msg" >&2
    IFS= read -r __ans || ct_die "❌ prompt 被中斷"
  fi
  printf -v "$__var" '%s' "$__ans"
}

NEED_INPUTS=0
if [ "$EXISTING" != 1 ] || [ "$RECONFIGURE" = 1 ]; then
  NEED_INPUTS=1
fi

if [ "$NEED_INPUTS" = 1 ]; then
  if [ -z "$DOMAIN" ] && can_prompt; then prompt_into DOMAIN "--domain（Cloudflare zone）"; fi
  if [ -z "$HUMAN_RAW" ] && can_prompt; then prompt_into HUMAN_RAW "--human-hostname"; fi
  if [ -z "$API_RAW" ] && can_prompt; then prompt_into API_RAW "--api-hostname"; fi
  if [ -z "$ACCOUNT_ID" ] && can_prompt; then prompt_into ACCOUNT_ID "--account-id（32 hex）"; fi
  if [ -z "$ZONE_ID" ] && can_prompt; then prompt_into ZONE_ID "--zone-id（32 hex）"; fi
  if [ -z "$TUNNEL_NAME" ] && can_prompt; then prompt_into TUNNEL_NAME "--tunnel-name"; fi
  if [ -z "$TUNNEL_ID" ] && can_prompt; then prompt_into TUNNEL_ID "--tunnel-id（UUID）"; fi
  if [ -z "$ACCESS_IDP" ] && can_prompt; then prompt_into ACCESS_IDP "--access-idp（例如 one-time-pin+independent-mfa）"; fi
  if [ -z "$ACCESS_CLIENT_ID" ] && can_prompt; then prompt_into ACCESS_CLIENT_ID "--access-client-id"; fi
  if [ "${#EMAILS[@]}" -eq 0 ] && can_prompt; then
    prompt_into EMAIL_LINE "--access-email（多個用逗號）"
    old_ifs="$IFS"
    IFS=','
    # shellcheck disable=SC2086
    for e in $EMAIL_LINE; do
      e="$(ct_trim "$e")"
      [ -n "$e" ] && EMAILS+=("$e")
    done
    IFS="$old_ifs"
    unset EMAIL_LINE
  fi
  if [ -z "$TUNNEL_TOKEN_FILE" ] && can_prompt; then
    prompt_into TUNNEL_TOKEN_PASTE "tunnel token（唔顯示；建議改用 --tunnel-token-file）" 1
    INLINE_TOKEN_TMP="$(mktemp)"
    chmod 600 "$INLINE_TOKEN_TMP"
    printf '%s' "$TUNNEL_TOKEN_PASTE" > "$INLINE_TOKEN_TMP"
    TUNNEL_TOKEN_PASTE=""
    TUNNEL_TOKEN_FILE="$INLINE_TOKEN_TMP"
  fi
  if [ -z "$ACCESS_SECRET_FILE" ] && can_prompt; then
    prompt_into ACCESS_SECRET_PASTE "Access client secret（唔顯示）" 1
    INLINE_SECRET_TMP="$(mktemp)"
    chmod 600 "$INLINE_SECRET_TMP"
    printf '%s' "$ACCESS_SECRET_PASTE" > "$INLINE_SECRET_TMP"
    ACCESS_SECRET_PASTE=""
    ACCESS_SECRET_FILE="$INLINE_SECRET_TMP"
  fi
fi

if [ "$NEED_INPUTS" = 1 ]; then
  missing=""
  [ -n "$DOMAIN" ] || missing="${missing} --domain"
  [ -n "$HUMAN_RAW" ] || missing="${missing} --human-hostname"
  [ -n "$API_RAW" ] || missing="${missing} --api-hostname"
  [ -n "$ACCOUNT_ID" ] || missing="${missing} --account-id"
  [ -n "$ZONE_ID" ] || missing="${missing} --zone-id"
  [ -n "$TUNNEL_NAME" ] || missing="${missing} --tunnel-name"
  [ -n "$TUNNEL_ID" ] || missing="${missing} --tunnel-id"
  [ -n "$TUNNEL_TOKEN_FILE" ] || missing="${missing} --tunnel-token-file"
  [ -n "$ACCESS_IDP" ] || missing="${missing} --access-idp"
  [ -n "$ACCESS_CLIENT_ID" ] || missing="${missing} --access-client-id"
  [ -n "$ACCESS_SECRET_FILE" ] || missing="${missing} --access-client-secret-file"
  [ "${#EMAILS[@]}" -gt 0 ] || missing="${missing} --access-email"
  if [ -n "$missing" ]; then
    echo "❌ 缺少必要參數:${missing}" >&2
    echo "   非互動模式要一次過畀齊。lima-cli create-vm-ct --help" >&2
    exit 1
  fi

  DOMAIN="$(ct_normalize_hostname "$DOMAIN")" || exit 1
  HUMAN="$(ct_normalize_hostname "$HUMAN_RAW")" || exit 1
  API="$(ct_normalize_hostname "$API_RAW")" || exit 1
  ACCESS_IDP="$(ct_trim "$ACCESS_IDP")"
  ct_validate_hostname "$DOMAIN" "--domain" || exit 1
  ct_validate_hostname "$HUMAN" "--human-hostname" || exit 1
  ct_validate_hostname "$API" "--api-hostname" || exit 1
  ct_hostname_under_domain "$HUMAN" "$DOMAIN" || exit 1
  ct_hostname_under_domain "$API" "$DOMAIN" || exit 1
  if [ "$HUMAN" = "$API" ]; then
    ct_die "❌ --human-hostname 同 --api-hostname 必須係兩個唔同嘅 hostname"
  fi
  ct_validate_hex32 "--account-id" "$ACCOUNT_ID" || exit 1
  ct_validate_hex32 "--zone-id" "$ZONE_ID" || exit 1
  ct_validate_tunnel_name "$TUNNEL_NAME" || exit 1
  ct_validate_uuid "--tunnel-id" "$TUNNEL_ID" || exit 1
  ct_validate_idp "$ACCESS_IDP" || exit 1
  ct_validate_client_id "$ACCESS_CLIENT_ID" || exit 1
  ct_validate_port "$PORT" || exit 1
  ct_validate_secret_file "$TUNNEL_TOKEN_FILE" 40 "tunnel token" || exit 1
  ct_validate_secret_file "$ACCESS_SECRET_FILE" 20 "access client secret" || exit 1
  if [ -n "$SERVICE_PASSWORD_FILE" ]; then
    ct_validate_password_file "$SERVICE_PASSWORD_FILE" || exit 1
  fi
  i=0
  while [ "$i" -lt "${#EMAILS[@]}" ]; do
    EMAILS[$i]="$(ct_trim "${EMAILS[$i]}")"
    ct_validate_email "${EMAILS[$i]}" || exit 1
    i=$((i + 1))
  done

  warn_example() {
    local kind="$1" value="$2" flag="$3"
    if ct_identity_is_example "$kind" "$value"; then
      if [ "$DRY" = 1 ]; then
        echo "⚠️  ${flag} 係文件示意值，dry-run 先至接受: ${value}" >&2
      else
        echo "❌ ${flag} 仍然係文件示意值。換成你自己嘅 Cloudflare 值。" >&2
        exit 1
      fi
    fi
  }
  warn_example domain "$DOMAIN" "--domain"
  warn_example hostname "$HUMAN" "--human-hostname"
  warn_example hostname "$API" "--api-hostname"
  warn_example account "$ACCOUNT_ID" "--account-id"
  warn_example zone "$ZONE_ID" "--zone-id"
  warn_example tunnel "$TUNNEL_ID" "--tunnel-id"
  warn_example client-id "$ACCESS_CLIENT_ID" "--access-client-id"
  i=0
  while [ "$i" -lt "${#EMAILS[@]}" ]; do
    warn_example email "${EMAILS[$i]}" "--access-email"
    i=$((i + 1))
  done

  mode="$(ct_file_mode "$TUNNEL_TOKEN_FILE" || true)"
  case "$mode" in
    600|400) ;;
    "") ;;
    *) echo "⚠️  tunnel token 檔權限係 ${mode}，建議 chmod 600（複製入 state 時會收成 600）" >&2 ;;
  esac
fi

if [ "$ALLOW_QEMU" = 1 ] && [ "$APPLY_QEMU" != 1 ]; then
  ct_die "❌ --allow-qemu 必須同時加 --apply-qemu-isolation。冇 host nft/cgroup 就唔會建立 qemu VM。"
fi
if [ "$APPLY_QEMU" = 1 ] && [ "$ALLOW_QEMU" != 1 ] && [ "$EXISTING" != 1 ]; then
  ct_die "❌ --apply-qemu-isolation 要同 --allow-qemu 一齊用"
fi

choose_vmtype() {
  case "$(uname -s)" in
    Darwin)
      if [ "$ALLOW_QEMU" = 1 ] || [ "$APPLY_QEMU" = 1 ]; then
        ct_die "❌ macOS 用預設 vz + hostLoopback: false。--allow-qemu 只供 Linux。"
      fi
      printf '%s' vz
      ;;
    Linux)
      if [ "$ALLOW_QEMU" != 1 ]; then
        echo "❌ 而家係 Linux。hardened-ct 模板係 vmType: vz + hostLoopback: false。" >&2
        echo "   Lima 2.3 喺 qemu 寫 hostLoopback: false 會啟動失敗；省略就等於隔離洞。" >&2
        echo "   要明確加 --allow-qemu --apply-qemu-isolation（見 guides/06）。" >&2
        echo "   唔會靜默建立一個摸到 host loopback 嘅 VM。" >&2
        exit 1
      fi
      printf '%s' qemu
      ;;
    *)
      echo "❌ 未支援嘅 OS: $(uname -s)。macOS 用 vz；Linux 先至用 --allow-qemu。" >&2
      exit 1
      ;;
  esac
}

if [ "$DRY" = 1 ] && [ "$NEED_INPUTS" = 1 ]; then
  if [ "$ALLOW_QEMU" = 1 ]; then
    VMTYPE="qemu"
  else
    VMTYPE="vz"
    if [ "$(uname -s)" != "Darwin" ]; then
      echo "⚠️  而家唔係 macOS。真正建立要嘛喺 Mac 跑，要嘛加 --allow-qemu --apply-qemu-isolation。" >&2
    fi
  fi
  token_mode="$(ct_file_mode "$TUNNEL_TOKEN_FILE" || true)"
  echo "DRY RUN — 會建立 hardened-ct VM:"
  echo "  vm name:        ${VM_NAME}"
  echo "  cwd:            ${PWD}"
  echo "  template:       ${TEMPLATE_SRC}"
  echo "  vmType:         ${VMTYPE}"
  echo "  service:        127.0.0.1:${PORT} remote=false"
  echo "  human hostname: ${HUMAN}"
  echo "  api hostname:   ${API}"
  echo "  domain:         ${DOMAIN}"
  echo "  account id:     ${ACCOUNT_ID}"
  echo "  zone id:        ${ZONE_ID}"
  echo "  tunnel name:    ${TUNNEL_NAME}"
  echo "  tunnel id:      ${TUNNEL_ID}"
  echo "  tunnel token:   file ${TUNNEL_TOKEN_FILE} (mode ${token_mode:-unknown}, contents not shown)"
  echo "  access idp:     ${ACCESS_IDP}"
  echo "  access emails:  ${EMAILS[*]}"
  echo "  access client:  provided (not shown)"
  if [ -n "$SERVICE_PASSWORD_FILE" ]; then
    echo "  service password: file provided (not shown)"
  else
    echo "  service password: will generate locally (not shown)"
  fi
  echo "  state dir:      ${STATE} (not written in dry-run)"
  echo "  port forwards:  ignore all guest ports except Lima SSH"
  echo "  cloudflared:    inside guest, token-file, catch-all 404 expected in dashboard"
  exit 0
fi

if [ "$DRY" = 1 ] && [ "$EXISTING" = 1 ] && [ "$RECONFIGURE" != 1 ]; then
  echo "DRY RUN — VM ${VM_NAME} 已存在（hardened-ct），會啟動並跑 verify-vm-ct。唔會重寫 token。"
  exit 0
fi

if ! command -v limactl >/dev/null 2>&1; then
  ct_die "❌ 咪有 limactl — 先跑: lima-cli setup 或 ${REPO_ROOT}/scripts/install-lima.sh"
fi

if [ "$EXISTING" = 1 ] && [ "$RECONFIGURE" != 1 ]; then
  echo "ℹ️  VM 已存在，只會啟動: ${VM_NAME}"
  limactl start "$VM_NAME" --timeout 30m
  actual="$(awk '/^vmType:/{print $2; exit}' "${HOME}/.lima/${VM_NAME}/lima.yaml" 2>/dev/null || true)"
  if [ "$actual" = "qemu" ]; then
    bash "$SCRIPT_DIR/qemu-host-isolate.sh" --vm "$VM_NAME"
  fi
  verify_args=("$VM_NAME")
  [ "$VERIFY_REMOTE" = 1 ] && verify_args+=(--verify-remote)
  bash "$SCRIPT_DIR/verify-vm.sh" "$VM_NAME"
  exec bash "$SCRIPT_DIR/verify-vm-ct.sh" "${verify_args[@]}"
fi

if [ ! -f "$TEMPLATE_SRC" ]; then
  ct_die "❌ 咪有 ${TEMPLATE_SRC}"
fi

if [ "$ROTATE_PW" = 1 ] && [ -n "$SERVICE_PASSWORD_FILE" ]; then
  ct_die "❌ --rotate-service-password 同 --service-password-file 只可以揀一個"
fi

if [ "$EXISTING" = 1 ]; then
  VMTYPE="$(awk '/^vmType:/{print $2; exit}' "${HOME}/.lima/${VM_NAME}/lima.yaml" 2>/dev/null || true)"
  case "$VMTYPE" in
    vz|qemu) ;;
    *) ct_die "❌ 讀唔到 ${VM_NAME} 嘅 vmType" ;;
  esac
else
  VMTYPE="$(choose_vmtype)" || exit 1
fi

if [ -d "$STATE" ] && [ "$EXISTING" != 1 ] && [ "$RECONFIGURE" != 1 ]; then
  ct_die "❌ 已有本機 state ${STATE} 但 VM 未存在。移走個目錄先至再建立，避免靜默重用舊 token。"
fi

# Reconfigure of a VM that does not exist yet is just a create, but the flag
# is easy to misuse. Require the instance.
if [ "$RECONFIGURE" = 1 ] && [ "$EXISTING" != 1 ]; then
  ct_die "❌ ${VM_NAME} 未存在，唔使 --reconfigure。直接 create-vm-ct。"
fi

install_template() {
  mkdir -p "${HOME}/.lima/_templates" "${HOME}/lima-shared"
  local dst="${HOME}/.lima/_templates/hardened-ct.yaml"
  if [ -f "$dst" ] && ! cmp -s "$TEMPLATE_SRC" "$dst"; then
    local bak="${dst}.bak.$(date +%Y%m%d%H%M%S)"
    cp "$dst" "$bak"
    echo "ℹ️  現有模板已備份: ${bak}"
  fi
  cp "$TEMPLATE_SRC" "$dst"
  echo "✅ 模板已安裝: ${dst}"
  limactl template validate "$dst"
}

write_state() {
  umask 077
  mkdir -p "$STATE"
  chmod 700 "$STATE"
  local tmp
  tmp="$(mktemp "${STATE}/state.env.tmp.XXXXXX")"
  {
    printf "VM_NAME='%s'\n" "$VM_NAME"
    printf "SERVICE_PORT='%s'\n" "$PORT"
    printf "DOMAIN='%s'\n" "$DOMAIN"
    printf "HUMAN_HOSTNAME='%s'\n" "$HUMAN"
    printf "API_HOSTNAME='%s'\n" "$API"
    printf "ACCOUNT_ID='%s'\n" "$ACCOUNT_ID"
    printf "ZONE_ID='%s'\n" "$ZONE_ID"
    printf "TUNNEL_NAME='%s'\n" "$TUNNEL_NAME"
    printf "TUNNEL_ID='%s'\n" "$TUNNEL_ID"
    printf "ACCESS_IDP='%s'\n" "$ACCESS_IDP"
    printf "VMTYPE='%s'\n" "$VMTYPE"
    printf "CREATED_AT='%s'\n" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } > "$tmp"
  chmod 600 "$tmp"
  mv -f "$tmp" "${STATE}/state.env"
  local i
  : > "${STATE}/access-emails.txt"
  i=0
  while [ "$i" -lt "${#EMAILS[@]}" ]; do
    printf '%s\n' "${EMAILS[$i]}" >> "${STATE}/access-emails.txt"
    i=$((i + 1))
  done
  chmod 600 "${STATE}/access-emails.txt"
  install_secret() {
    local src="$1" dest="$2" t
    t="$(mktemp "${STATE}/.secret.XXXXXX")"
    cp "$src" "$t"
    chmod 600 "$t"
    mv -f "$t" "$dest"
  }
  install_secret "$TUNNEL_TOKEN_FILE" "${STATE}/tunnel.token"
  install_secret "$ACCESS_SECRET_FILE" "${STATE}/access-client-secret"
  printf '%s\n' "$ACCESS_CLIENT_ID" > "${STATE}/access-client-id"
  chmod 600 "${STATE}/access-client-id"
  if [ "$ROTATE_PW" = 1 ] || [ -z "$SERVICE_PASSWORD_FILE" ]; then
    if ! command -v openssl >/dev/null 2>&1; then
      ct_die "❌ 需要 openssl 先至可以產生 service password"
    fi
    openssl rand -base64 32 | tr -d '\n' > "${STATE}/opencode-service-password"
    chmod 600 "${STATE}/opencode-service-password"
  elif [ "$SERVICE_PASSWORD_FILE" != "${STATE}/opencode-service-password" ]; then
    install_secret "$SERVICE_PASSWORD_FILE" "${STATE}/opencode-service-password"
  fi
  ct_validate_password_file "${STATE}/opencode-service-password" || exit 1
  # Copies are in the state dir. Drop the argv/prompt temps so they are not left behind.
  if [ -n "$INLINE_TOKEN_TMP" ]; then
    rm -f "$INLINE_TOKEN_TMP"
    INLINE_TOKEN_TMP=""
  fi
  if [ -n "$INLINE_SECRET_TMP" ]; then
    rm -f "$INLINE_SECRET_TMP"
    INLINE_SECRET_TMP=""
  fi
  cat > "${STATE}/access-checklist.txt" <<EOF
hardened-ct ${VM_NAME}
human: https://${HUMAN}
api:   https://${API}
service: http://127.0.0.1:${PORT} inside the guest only
idp declared at create time: ${ACCESS_IDP}

Dashboard (CLI does not call the Cloudflare API):
- Named tunnel ${TUNNEL_NAME} (${TUNNEL_ID}), remotely managed. No quick tunnel.
- Public hostnames both -> http://127.0.0.1:${PORT}
- Catch-all HTTP 404
- Human Access: Allow, only the emails in access-emails.txt, Require MFA, Independent MFA, session 6h, no Bypass, no Service Auth as the only policy
- API Access: Service Auth only, this VM's Service Token, session 6h, no Allow+IdP, no Bypass
- DNS via the tunnel, not an A record to an origin IP

Local secrets (do not commit, do not paste into chat):
- ${STATE}/opencode-service-password
- ${STATE}/tunnel.token
- ${STATE}/access-client-secret
- ${STATE}/access-client-id
EOF
  chmod 600 "${STATE}/access-checklist.txt"
  # nested function leaks; unset name by redefining nothing
  unset -f install_secret
}

write_ingress_file() {
  cat > "${STATE}/expected-ingress.yml" <<EOF
# NOT loaded by cloudflared. The named tunnel uses Cloudflare-managed config.
# Dashboard public hostnames must match. Catch-all is 404. No Bypass.
ingress:
  - hostname: ${HUMAN}
    service: http://127.0.0.1:${PORT}
  - hostname: ${API}
    service: http://127.0.0.1:${PORT}
  - service: http_status:404
EOF
  chmod 600 "${STATE}/expected-ingress.yml"
}

install_template
write_state
write_ingress_file

CREATED_THIS_RUN=0
if vm_exists; then
  echo "ℹ️  VM 已存在，只會啟動然後重新設定: ${VM_NAME}"
  limactl start "$VM_NAME" --timeout 30m
else
  echo "==> 建立 hardened-ct VM: ${VM_NAME} (${VMTYPE})"
  if [ "$VMTYPE" = "qemu" ]; then
    rendered="$(mktemp)"
    ct_render_qemu_yaml "$TEMPLATE_SRC" "$rendered"
    limactl template validate "$rendered"
    CMD=(limactl start "$rendered" "--name=${VM_NAME}" --yes --timeout 30m)
  else
    CMD=(limactl start "template:hardened-ct" "--name=${VM_NAME}" --yes --timeout 30m)
  fi
  [ -n "$CPUS" ] && CMD+=(--cpus "$CPUS")
  [ -n "$MEMORY" ] && CMD+=(--memory "$MEMORY")
  [ -n "$DISK" ] && CMD+=(--disk "$DISK")
  "${CMD[@]}"
  CREATED_THIS_RUN=1
  if [ "$VMTYPE" = "qemu" ]; then
    rm -f "$rendered"
  fi
fi

printf '%s\n' 'hardened-ct' > "${HOME}/.lima/${VM_NAME}/nine-lima-template"

if [ "$VMTYPE" = "qemu" ] || [ "$(awk '/^vmType:/{print $2; exit}' "${HOME}/.lima/${VM_NAME}/lima.yaml")" = "qemu" ]; then
  if ! bash "$SCRIPT_DIR/qemu-host-isolate.sh" --vm "$VM_NAME"; then
    if [ "$CREATED_THIS_RUN" = 1 ]; then
      limactl stop "$VM_NAME" || true
      echo "❌ 隔離未生效，已停止剛建立嘅 VM ${VM_NAME}。磁碟未刪。確認後先 limactl delete。" >&2
    else
      echo "❌ qemu 隔離未生效。冇停止已存在嘅 VM。" >&2
    fi
    exit 1
  fi
fi

GH="$(limactl shell "$VM_NAME" -- bash -c 'printf %s "$HOME"')"
case "$GH" in
  /home/[A-Za-z0-9._-]*) ;;
  *) ct_die "❌ guest HOME 唔係預期路徑，停止寫入憑證" ;;
esac
GDIR="${GH}/.config/nine-lima-ct"
limactl shell "$VM_NAME" -- bash -lc "mkdir -p '$GDIR' && chmod 700 '$GDIR'"

if ! limactl shell "$VM_NAME" -- bash -lc 'command -v opencode && command -v cloudflared'; then
  echo "❌ guest 未裝好 opencode 或 cloudflared。睇 cloud-init log:" >&2
  echo "   limactl shell ${VM_NAME} -- sudo tail -50 /var/log/cloud-init-output.log" >&2
  exit 1
fi

copy_in() {
  limactl copy "$1" "${VM_NAME}:$2"
  limactl shell "$VM_NAME" -- bash -lc "chmod '$3' '$2'"
}

copy_in "${STATE}/opencode-service-password" "${GDIR}/service.password" 600
copy_in "$SCRIPT_DIR/ct-guest-configure.sh" "${GDIR}/configure.sh" 700
limactl shell "$VM_NAME" -- bash -lc "bash '$GDIR/configure.sh' '$PORT' '$GDIR/service.password'"

copy_in "${STATE}/tunnel.token" "${GDIR}/tunnel.token" 600
copy_in "$SCRIPT_DIR/../templates/cloudflared-nine-lima.service" "${GDIR}/cloudflared.service" 644
copy_in "${STATE}/expected-ingress.yml" "${GDIR}/expected-ingress.yml" 600
copy_in "$SCRIPT_DIR/ct-guest-up.sh" "${GDIR}/nine-lima-ct-up" 755
copy_in "$SCRIPT_DIR/ct-guest-install-tunnel.sh" "${GDIR}/install-tunnel.sh" 700
limactl shell "$VM_NAME" -- bash -lc "bash '$GDIR/install-tunnel.sh' '$GDIR/tunnel.token' '$GDIR/cloudflared.service' '$GDIR/expected-ingress.yml' '$GDIR/nine-lima-ct-up'"

if [ "$INSTALL_SKILL" = 1 ] && [ "$CREATED_THIS_RUN" = 1 ]; then
  echo "==> 安裝 free-tts skill"
  SKILL_URL="https://raw.githubusercontent.com/OpenMinis/MinisSkills/main/free-tts/SKILL.md"
  limactl shell "$VM_NAME" -- bash -c 'mkdir -p ~/.config/opencode/skills/free-tts'
  if ! limactl shell "$VM_NAME" -- bash -c "curl -fsSL --max-time 60 '$SKILL_URL' -o ~/.config/opencode/skills/free-tts/SKILL.md || (unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY; curl -fsSL --max-time 60 '$SKILL_URL' -o ~/.config/opencode/skills/free-tts/SKILL.md)"; then
    echo "❌ 下載 free-tts skill 失敗（網絡問題？）" >&2
    echo "   可以之後手動重跑，或者加 --skip-tts-skill 跳過" >&2
    exit 1
  fi
fi

verify_args=("$VM_NAME")
[ "$VERIFY_REMOTE" = 1 ] && verify_args+=(--verify-remote)
bash "$SCRIPT_DIR/verify-vm.sh" "$VM_NAME"
bash "$SCRIPT_DIR/verify-vm-ct.sh" "${verify_args[@]}"

printf '\n🎉 hardened-ct 開箱完成\n'
printf '   VM: %s\n' "$VM_NAME"
printf '   human: https://%s\n' "$HUMAN"
printf '   api:   https://%s\n' "$API"
printf '   service（只喺 guest）: 127.0.0.1:%s\n' "$PORT"
printf '   密碼同 token 路徑（內容冇印出）: %s\n' "$STATE"
printf '   checklist: %s/access-checklist.txt\n' "$STATE"
printf '   進入: limactl shell %s\n' "$VM_NAME"
printf '   重啟 guest 之後: limactl shell %s -- nine-lima-ct-up\n' "$VM_NAME"
printf '   opencode service 唔會自動開機。cloudflared unit 會。\n'
