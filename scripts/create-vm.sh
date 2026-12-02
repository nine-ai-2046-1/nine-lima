#!/usr/bin/env bash
# ====================================================================
# 一鍵開箱：建立加固 VM（opencode + Python + Node）
# 用法:
#   ./scripts/create-vm.sh <vm-name> [--cpus N] [--memory SIZE] [--disk SIZE]
# 範例:
#   ./scripts/create-vm.sh my-app
# ====================================================================
set -euo pipefail

usage() {
  cat <<'EOF'
用法: ./scripts/create-vm.sh <vm-name> [選項]
  <vm-name>          VM 名稱（必填）
  --cpus N           CPU 數
  --memory SIZE      記憶體，例如 4GiB
  --disk SIZE        磁碟 GiB（thin provisioning，實際佔用按需）
  --proxy PORT       NIN-273: 全部 guest 出站經本機 proxy（1-65535 整數）
                     冇預設值、冇 fallback、唔會 auto-detect（Decision
                     2026-12-02）；唔傳 = direct outbound
  --tailscale-auth-key KEY
                     Tailscale auth key (discouraged: visible in host argv/history)
  --tailscale-auth-key-file PATH
                     Read the Tailscale auth key from a protected file
  --tailscale-auth-key-stdin
                     Read the Tailscale auth key from stdin (recommended)
  --opencode-username NAME
                     Basic-auth username for the OpenCode access gateway
  --opencode-password-stdin
                     Read the OpenCode password from stdin (required)
  --opencode-port PORT
                     Tailscale-only OpenCode access port (1024-65535)
                     All three OpenCode options must be supplied together.
EOF
  exit 1
}

[ $# -ge 1 ] || usage
case "$1" in -h|--help) usage ;; esac
VM_NAME="$1"; shift
CPUS=""; MEMORY=""; DISK=""
PROXY_GIVEN=0; PROXY_PORT_OPT=""
TAILSCALE_AUTH_GIVEN=0; TAILSCALE_AUTH_SOURCE=""; TAILSCALE_AUTH_KEY=""
OPENCODE_GIVEN=0; OPENCODE_USERNAME=""; OPENCODE_PASSWORD=""
OPENCODE_PASSWORD_STDIN=0; OPENCODE_PORT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --cpus)           CPUS="$2"; shift 2 ;;
    --memory)         MEMORY="$2"; shift 2 ;;
    --disk)           DISK="$2"; shift 2 ;;
    --proxy)
      if [ $# -lt 2 ]; then
        echo "❌ --proxy 需要一個 port（1-65535）" >&2
        exit 1
      fi
      PROXY_GIVEN=1; PROXY_PORT_OPT="$2"; shift 2 ;;
    --tailscale-auth-key)
      if [ $# -lt 2 ]; then
        echo "ERROR: --tailscale-auth-key requires a value" >&2
        exit 1
      fi
      [ "$TAILSCALE_AUTH_GIVEN" = 0 ] || { echo "ERROR: Tailscale auth key supplied more than once" >&2; exit 1; }
      TAILSCALE_AUTH_GIVEN=1; TAILSCALE_AUTH_SOURCE="argument"
      TAILSCALE_AUTH_KEY="$2"; shift 2 ;;
    --tailscale-auth-key=*)
      [ "$TAILSCALE_AUTH_GIVEN" = 0 ] || { echo "ERROR: Tailscale auth key supplied more than once" >&2; exit 1; }
      TAILSCALE_AUTH_GIVEN=1; TAILSCALE_AUTH_SOURCE="argument"
      TAILSCALE_AUTH_KEY="${1#*=}"; shift ;;
    --tailscale-auth-key-file)
      if [ $# -lt 2 ]; then
        echo "ERROR: --tailscale-auth-key-file requires a path" >&2
        exit 1
      fi
      [ "$TAILSCALE_AUTH_GIVEN" = 0 ] || { echo "ERROR: Tailscale auth key supplied more than once" >&2; exit 1; }
      TAILSCALE_AUTH_GIVEN=1; TAILSCALE_AUTH_SOURCE="$2"; shift 2 ;;
    --tailscale-auth-key-file=*)
      [ "$TAILSCALE_AUTH_GIVEN" = 0 ] || { echo "ERROR: Tailscale auth key supplied more than once" >&2; exit 1; }
      TAILSCALE_AUTH_GIVEN=1; TAILSCALE_AUTH_SOURCE="${1#*=}"; shift ;;
    --tailscale-auth-key-stdin)
      [ "$TAILSCALE_AUTH_GIVEN" = 0 ] || { echo "ERROR: Tailscale auth key supplied more than once" >&2; exit 1; }
      TAILSCALE_AUTH_GIVEN=1; TAILSCALE_AUTH_SOURCE="stdin"; shift ;;
    --opencode-username)
      if [ $# -lt 2 ]; then echo "ERROR: --opencode-username requires a value" >&2; exit 1; fi
      OPENCODE_GIVEN=1; OPENCODE_USERNAME="$2"; shift 2 ;;
    --opencode-username=*) OPENCODE_GIVEN=1; OPENCODE_USERNAME="${1#*=}"; shift ;;
    --opencode-password-stdin)
      OPENCODE_GIVEN=1; OPENCODE_PASSWORD_STDIN=1; shift ;;
    --opencode-port)
      if [ $# -lt 2 ]; then echo "ERROR: --opencode-port requires a value" >&2; exit 1; fi
      OPENCODE_GIVEN=1; OPENCODE_PORT="$2"; shift 2 ;;
    --opencode-port=*) OPENCODE_GIVEN=1; OPENCODE_PORT="${1#*=}"; shift ;;
    *) echo "❌ 未知選項: $1"; usage ;;
  esac
done

# NIN-273 (Decision 2026-12-02): --proxy 係唯一開關。invalid port 要clear
# fail，冇 default、冇 fallback，而且必須喺任何 side effect（模板安裝、
# marker 寫入、VM 建立）之前 fail。7891 係 relay 專用（proxy.sh marker
# 都會再擋一次 — defence in depth）。
if [ "$PROXY_GIVEN" = 1 ]; then
  if ! printf '%s' "$PROXY_PORT_OPT" | grep -qE '^[1-9][0-9]{0,4}$' \
    || [ "$PROXY_PORT_OPT" -gt 65535 ] || [ "$PROXY_PORT_OPT" = "7891" ]; then
    echo "❌ --proxy 唔啱：'$PROXY_PORT_OPT' — 需要 1-65535 整數（7891 係 SSRF relay 專用）" >&2
    echo "   冇預設值，唔會 fallback（Decision 2026-12-02）" >&2
    exit 1
  fi
fi

# NIN-275: OpenCode credentials are an all-or-nothing contract. Every value is
# validated before template installation, marker writes, or VM access. Password
# bytes arrive only on stdin and are never echoed, persisted in the proxy marker,
# or supplied in a host/guest command argument.
if [ "$OPENCODE_GIVEN" = 1 ]; then
  if [ -z "$OPENCODE_USERNAME" ] || [ "$OPENCODE_PASSWORD_STDIN" -ne 1 ] \
    || [ -z "$OPENCODE_PORT" ]; then
    echo "ERROR: OpenCode requires --opencode-username NAME --opencode-password-stdin --opencode-port PORT together" >&2
    exit 1
  fi
  if [ "$TAILSCALE_AUTH_SOURCE" = "stdin" ]; then
    echo "ERROR: OpenCode and Tailscale cannot both read separate secrets from stdin; use --tailscale-auth-key-file for one value" >&2
    exit 1
  fi
  if ! printf '%s' "$OPENCODE_USERNAME" | grep -qE '^[A-Za-z0-9._-]{1,64}$'; then
    echo "ERROR: invalid --opencode-username (expected [A-Za-z0-9._-], max 64)" >&2
    exit 1
  fi
  if ! printf '%s' "$OPENCODE_PORT" | grep -qE '^[1-9][0-9]{0,4}$' \
    || [ "$OPENCODE_PORT" -lt 1024 ] || [ "$OPENCODE_PORT" -gt 65535 ] \
    || [ "$OPENCODE_PORT" = "7891" ] || [ "$OPENCODE_PORT" = "49374" ] \
    || { [ "$PROXY_GIVEN" = 1 ] && [ "$OPENCODE_PORT" = "$PROXY_PORT_OPT" ]; }; then
    echo "ERROR: invalid --opencode-port '$OPENCODE_PORT' (1024-65535; 7891/49374 and the selected proxy port are reserved)" >&2
    exit 1
  fi
  rc=0
  IFS= read -r -d '' OPENCODE_PASSWORD < /dev/stdin || rc=$?
  if [ "$rc" -ne 1 ] || [ -z "$OPENCODE_PASSWORD" ] \
    || [ "${#OPENCODE_PASSWORD}" -lt 12 ] || [ "${#OPENCODE_PASSWORD}" -gt 4096 ] \
    || [[ "$OPENCODE_PASSWORD" == *$'\n'* ]] || [[ "$OPENCODE_PASSWORD" == *$'\r'* ]] \
    || [[ "$OPENCODE_PASSWORD" =~ [[:cntrl:]] ]]; then
    echo "ERROR: invalid OpenCode password (12-4096 printable non-control bytes; value redacted)" >&2
    exit 1
  fi
fi

# NIN-266: read and validate the bearer secret before any side effect. The
# allowed alphabet is deliberately conservative; control characters,
# whitespace, newlines and NUL bytes fail without echoing the value.
read_auth_key() {
  local fd="$1" rc
  set +e
  IFS= read -r -d '' TAILSCALE_AUTH_KEY < "$fd"
  rc=$?
  set -e
  if [ "$rc" -ne 1 ]; then
    echo "ERROR: Tailscale auth key contains a NUL byte or could not be read" >&2
    exit 1
  fi
}
if [ "$TAILSCALE_AUTH_GIVEN" = 1 ]; then
  case "$TAILSCALE_AUTH_SOURCE" in
    argument) ;;
    stdin) read_auth_key /dev/stdin ;;
    *)
      if [ ! -f "$TAILSCALE_AUTH_SOURCE" ] || [ ! -r "$TAILSCALE_AUTH_SOURCE" ]; then
        echo "ERROR: Tailscale auth-key file is missing or unreadable" >&2
        exit 1
      fi
      read_auth_key "$TAILSCALE_AUTH_SOURCE"
      ;;
  esac
  if [ -z "$TAILSCALE_AUTH_KEY" ] || [ "${#TAILSCALE_AUTH_KEY}" -gt 4096 ] \
    || ! [[ "$TAILSCALE_AUTH_KEY" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "ERROR: invalid Tailscale auth key (expected nonempty [A-Za-z0-9._-], max 4096; value redacted)" >&2
    exit 1
  fi
fi

# limactl --memory/--disk 收 GiB 數字（--memory2 =2GiB，lima.yaml 寫
# "memory = "%sGiB""），唔收 "2GiB" 字串（會報 must be a number）。
# 將人類可讀 size 轉成 GiB 數字：支持4GiB /4G /512MiB /512M /純數字。
to_gib() {
  local v="$1" num unit="GiB"
  case "$v" in
    *GiB) num="${v%GiB}" ;;
    *G)   num="${v%G}" ;;
    *MiB) unit="MiB"; num="${v%MiB}" ;;
    *M)   unit="MiB"; num="${v%M}" ;;
    *)    num="$v" ;;
  esac
  if ! printf '%s' "$num" | grep -qE '^[0-9]+(\.[0-9]+)?$'; then
    return 1
  fi
  if [ "$unit" = "MiB" ]; then
    awk -v m="$num" 'BEGIN{printf "%g", m/1024}'
  else
    awk -v g="$num" 'BEGIN{printf "%g", g}'
  fi
}
if [ -n "$MEMORY" ]; then
  if ! MEMORY_GIB="$(to_gib "$MEMORY")"; then
    echo "❌ --memory 格式唔啱：${MEMORY}（用4GiB /4G /512MiB /2）" >&2
    exit 1
  fi
fi
if [ -n "$DISK" ]; then
  if ! DISK_GIB="$(to_gib "$DISK")"; then
    echo "❌ --disk 格式唔啱：${DISK}（用20GiB /20G /512MiB /20）" >&2
    exit 1
  fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
export PATH="$HOME/.local/bin:$PATH"

# 1) limactl 必須存在
if ! command -v limactl >/dev/null 2>&1; then
  echo "❌ 咪有 limactl — 先跑: $SCRIPT_DIR/install-lima.sh"
  exit 1
fi

# 2) 目錄 + 安裝模板（若現有模板有改動會先備份）
#    NIN-273: 模板含 portForwards 占位符 __NIN273_PROXY_PORT__（guest 嘅
#    ssh -R listener port = 用戶 --proxy 嘅 port）。安裝時按 flag 渲染：
#    present → 該 port（Lima 唔可以將 guest listener forward 到 host 同
#    port —— host 該 port 係 Clash，會撞）；absent → 移除成個 block
#    （冇 listener 需要保護，回復 Lima 預設 forward 行為）。
mkdir -p "$HOME/.lima/_templates" "$HOME/lima-shared"
TEMPLATE_DST="$HOME/.lima/_templates/hardened.yaml"
TEMPLATE_SRC="$REPO_ROOT/templates/hardened.yaml"
if [ ! -f "$TEMPLATE_SRC" ]; then
  echo "❌ 咪有 $TEMPLATE_SRC"
  exit 1
fi
RENDERED="$(mktemp)"
if [ "$PROXY_GIVEN" = 1 ]; then
  sed "s/__NIN273_PROXY_PORT__/${PROXY_PORT_OPT}/g" "$TEMPLATE_SRC" > "$RENDERED"
else
  # absent: 連占位符一齊移除 portForwards block（由占位行起，去到 ignore 行）
  sed '/^# NIN273-PORTFORWARDS-START$/,/^# NIN273-PORTFORWARDS-END$/d' \
    "$TEMPLATE_SRC" > "$RENDERED"
fi
if [ -f "$TEMPLATE_DST" ] && ! cmp -s "$RENDERED" "$TEMPLATE_DST"; then
  BAK="$TEMPLATE_DST.bak.$(date +%Y%m%d%H%M%S)"
  cp "$TEMPLATE_DST" "$BAK"
  echo "ℹ️  現有模板已備份: $BAK"
fi
cp "$RENDERED" "$TEMPLATE_DST"
rm -f "$RENDERED"
echo "✅ 模板已安裝: $TEMPLATE_DST (proxy=$([ "$PROXY_GIVEN" = 1 ] && echo "present:${PROXY_PORT_OPT}" || echo absent))"
limactl template validate "$TEMPLATE_DST"

# 2.5) NIN-273: 寫 marker（唯一資訊來源 = --proxy flag，絕不探測 —
#      Decision 2026-12-02）。必須喺 limactl start 之前，guest provisioning
#      要讀佢決定 proxy/direct；已存在嘅 VM 同時 patch instance lima.yaml
#      嘅 portForwards（instance 檔案喺建立時已 resolve，改模板唔會自動生效）。
PROXY_SH="$SCRIPT_DIR/proxy.sh"
if [ -f "$PROXY_SH" ]; then
  if [ "$PROXY_GIVEN" = 1 ]; then
    bash "$PROXY_SH" marker present "$PROXY_PORT_OPT"
  else
    bash "$PROXY_SH" marker absent
  fi
else
  echo "❌ 咪有 $PROXY_SH" >&2
  exit 1
fi
INSTANCE_YAML="$HOME/.lima/$VM_NAME/lima.yaml"
if [ -f "$INSTANCE_YAML" ]; then
  if [ "$PROXY_GIVEN" = 1 ]; then
    if grep -q '^portForwards:' "$INSTANCE_YAML"; then
      # 原位替換 port 數字（保留 limactl 寫入嘅原本縮排）
      awk -v p="$PROXY_PORT_OPT" '
        /^portForwards:$/ { print; inf=1; next }
        inf && /guestPort:/ { sub(/guestPort: [0-9]+/, "guestPort: " p); print; inf=0; next }
        { print }
      ' "$INSTANCE_YAML" > "$INSTANCE_YAML.tmp" && mv "$INSTANCE_YAML.tmp" "$INSTANCE_YAML"
    else
      printf '\nportForwards:\n  - guestPort: %s\n    ignore: true\n' \
        "$PROXY_PORT_OPT" >> "$INSTANCE_YAML"
    fi
    echo "ℹ️  instance portForwards → guestPort: $PROXY_PORT_OPT ($INSTANCE_YAML)"
    # Lima hostagent 讀 lima.yaml 喺 start 時 — running VM 嘅 patch 下次
    # start 先生效（期間 hostagent 用舊 ignore，可能對 guest listener 嘅
    # 新 port 嘗試 forward — bind 衝突只會係 log noise，tunnel 不受影響）。
    if limactl list --format '{{.Name}} {{.Status}}' 2>/dev/null \
      | awk -v n="$VM_NAME" '$1==n {found=($2=="Running")} END{exit !found}'; then
      echo "⚠️  VM 正在執行 — portForwards patch 下次 limactl start 先完全生效"
    fi
  else
    if grep -q '^portForwards:' "$INSTANCE_YAML"; then
      awk '
        /^portForwards:$/ { inf=1; next }
        inf && /guestPort:/ { next }
        inf && /^[[:space:]]*ignore:/ { inf=0; next }
        { print }
      ' "$INSTANCE_YAML" > "$INSTANCE_YAML.tmp" && mv "$INSTANCE_YAML.tmp" "$INSTANCE_YAML"
      echo "ℹ️  instance portForwards 已移除（marker=absent）($INSTANCE_YAML)"
    fi
  fi
fi

# 2.6) NIN-273: background ensure --wait —— 等 sshd 一出就即刻建 relay+tunnel，
#      因為 guest 嘅 system provision（converge）會等隧道先至 apt。
#      marker=absent 時佢即刻退出（no-op）。
bash "$PROXY_SH" ensure --wait "$VM_NAME" &
ENSURE_PID=$!
trap 'kill "$ENSURE_PID" 2>/dev/null || true; wait "$ENSURE_PID" 2>/dev/null || true' EXIT

# 3) 建立 / 啟動 VM
if EXISTS="$(limactl list --format '{{.Name}}' 2>/dev/null)"; then
  :
else
  EXISTS="$(limactl list 2>/dev/null | awk 'NR>1 {print $1}')"
fi
if printf '%s\n' "$EXISTS" | grep -qx "$VM_NAME"; then
  echo "ℹ️  VM 已存在，只會啟動: $VM_NAME"
  limactl start "$VM_NAME" --timeout 30m
else
  echo "==> 建立加固 VM: $VM_NAME"
  CMD=(limactl start "template:hardened" "--name=$VM_NAME" --yes --timeout 30m)
  [ -n "$CPUS" ]   && CMD+=(--cpus "$CPUS")
  [ -n "$MEMORY" ] && CMD+=(--memory "$MEMORY_GIB")
  [ -n "$DISK" ]   && CMD+=(--disk "$DISK_GIB")
  "${CMD[@]}"
fi

# 3.5) NIN-273: supervisor 生命週期。background ensure --wait 喺 boot 期間
#      保持隧道（Lima 首次 boot 嘅 terminate-user 會殺 session，supervisor
#      自動重建）。start 完成後：仲在監督 → 停止佢（隧道保留，nohup ssh
#      獨立生存）；已提早退出 → 收集其狀態（absent=0 / 錯誤≠0 → fail loud）。
if kill -0 "$ENSURE_PID" 2>/dev/null; then
  echo "==> proxy supervisor: 停止監督（隧道保留）"
  kill -TERM "$ENSURE_PID" 2>/dev/null || true
  wait "$ENSURE_PID" 2>/dev/null || true
else
  if ! wait "$ENSURE_PID"; then
    echo "❌ proxy 隧道建立失敗（marker=present 但 path 建唔到）" >&2
    exit 1
  fi
fi
trap - EXIT

# 3.6) NIN-273: foreground ensure（幂等 re-check；雙保險）
bash "$PROXY_SH" ensure "$VM_NAME"

# 3.7) NIN-273: guest 收斂（幂等）——涵蓋「VM 已經 running、marker 變更」場景
#      （running VM 唔會重跑 provisioning，要手動觸發 converge 先收斂到新狀態）。
#      舊模板 VM 冇呢個工具 → 跳過並提示（drift 由 NIN-280 追蹤）。
if limactl shell "$VM_NAME" -- test -x /usr/local/sbin/nine-lima-proxy-converge >/dev/null 2>&1; then
  echo "==> guest proxy 收斂（幂等）"
  limactl shell "$VM_NAME" -- sudo /usr/local/sbin/nine-lima-proxy-converge
  # NIN-273: converge 改寫 /etc/environment 之後，兩個長命 env 載體仲留住
  # 舊值 —— limactl ControlMaster（pam_env 喺 connect 時凍結 session env，
  # proof run #2 實證：fresh ssh 0 個 proxy var 但 mux 有6個 → limactl shell
  # 入面 curl 追住死 proxy）同 systemd user manager（unset 返0但值即時回歸）。
  # 必須喺 verify（大量用 limactl shell）之前跑。
  echo "==> proxy env 收斂（mux + user manager）"
  bash "$PROXY_SH" sync-env "$VM_NAME"
else
  echo "ℹ️  舊模板 VM（冇 NIN-273 converge 工具）— 跳過 guest 收斂（recreate 先有窄路）"
fi

# 3.8) NIN-266: hand the auth key to the guest over stdin. The remote
# command contains no secret; the root-only guest helper stores it briefly
# under /run and invokes `tailscale up --auth-key=file:...`, so neither host
# nor guest command arguments contain the bearer value. The helper removes
# and overwrites the file on every exit, and reports auth failure loudly.
if [ "$TAILSCALE_AUTH_GIVEN" = 1 ]; then
  echo "==> Tailscale authentication (auth key redacted)"
  if ! printf '%s' "$TAILSCALE_AUTH_KEY" \
    | limactl shell "$VM_NAME" -- sudo /usr/local/sbin/nine-lima-tailscale-auth; then
    unset TAILSCALE_AUTH_KEY
    echo "ERROR: Tailscale authentication failed; no authenticated success was claimed (key redacted)" >&2
    exit 1
  fi
  unset TAILSCALE_AUTH_KEY
fi

# 3.9) NIN-275: configure OpenCode managed service mode after proxy sync-env
# so its systemd process inherits the selected proxy environment at first start.
# The secret stays on stdin; the remote argv contains only username and port.
if [ "$OPENCODE_GIVEN" = 1 ]; then
  echo "==> OpenCode managed service configuration (password redacted)"
  if ! printf '%s' "$OPENCODE_PASSWORD" \
    | limactl shell "$VM_NAME" -- /usr/local/sbin/nine-lima-opencode-configure \
        "$OPENCODE_USERNAME" "$OPENCODE_PORT"; then
    unset OPENCODE_PASSWORD
    echo "ERROR: OpenCode service configuration failed (password redacted)" >&2
    exit 1
  fi
  unset OPENCODE_PASSWORD
fi

# 4) 驗證
# NIN-279 (audit F-01): this script no longer downloads any skill/tool. If a
# download is ever added, pin its integrity (e.g. SHA256 like
# install-lima.sh) — never fetch a mutable raw URL without a checksum.
"$SCRIPT_DIR/verify-vm.sh" "$VM_NAME"

printf '\n🎉 開箱完成！\n'
printf '   進入 VM: export PATH="$HOME/.local/bin:$PATH" && limactl shell %s\n' "$VM_NAME"
printf '   內用工具: node -v / python3 --version / pip3 -V / opencode --version\n'
