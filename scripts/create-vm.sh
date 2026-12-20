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
  --skip FEATURE     Do not install a preset feature on this VM. Currently
                     only `opencode` is supported: the OpenCode CLI and its
                     managed access service are left out (the rest of the
                     toolchain is unchanged). NIN-530. Cannot be combined
                     with --opencode-username/-password-stdin/-port.
  --converge         NIN-781: explicit full converge (the create default;
                     create always full-converges — a new VM has no epoch
                     record to skip against).
  --fast-start       NIN-781: NOT valid on create (usage error). Fast start
                     is a start-vm opt-in for existing VMs only.

  --profile PROFILE  NIN-780 toolchain profile: minimal|standard|full
                     (default standard = current toolchain). minimal omits
                     rust/gh/nine-gh/linear/agy; full currently installs
                     exactly the same toolchain as standard.
  --timing-json [PATH|-]
                     NIN-780: write per-stage host timing JSON. Bare flag
                     writes ./create-vm-timing-<vm>-<epoch>.json; PATH writes
                     there; "-" prints the JSON to stdout at the end (after
                     the normal output). On failure the completed stages
                     plus the failed stage are still written when possible.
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
SKIP_OPENCODE=0
FAST_START=0; CONVERGE=0

PROFILE="standard"
TIMING_JSON_GIVEN=0; TIMING_JSON_PATH=""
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
    --skip)
      if [ $# -lt 2 ]; then echo "ERROR: --skip requires a feature name (supported: opencode)" >&2; exit 1; fi
      case "$2" in
        opencode) SKIP_OPENCODE=1 ;;
        *) echo "ERROR: unsupported --skip feature '$2' (supported: opencode)" >&2; exit 1 ;;
      esac
      shift 2 ;;
    --skip=*)
      case "${1#*=}" in
        opencode) SKIP_OPENCODE=1 ;;
        *) echo "ERROR: unsupported --skip feature '${1#*=}' (supported: opencode)" >&2; exit 1 ;;
      esac
      shift ;;
    --fast-start) FAST_START=1; shift ;;
    --converge) CONVERGE=1; shift ;;

    --profile)
      if [ $# -lt 2 ]; then echo "ERROR: --profile requires minimal|standard|full" >&2; exit 1; fi
      PROFILE="$2"; shift 2 ;;
    --profile=*) PROFILE="${1#*=}"; shift ;;
    --timing-json)
      TIMING_JSON_GIVEN=1
      if [ $# -ge 2 ] && { [ "$2" = "-" ] || [ "${2#-}" = "$2" ]; }; then
        TIMING_JSON_PATH="$2"; shift 2
      else
        TIMING_JSON_PATH=""; shift
      fi ;;
    --timing-json=*) TIMING_JSON_GIVEN=1; TIMING_JSON_PATH="${1#*=}"; shift ;;
    *) echo "❌ 未知選項: $1"; usage ;;
  esac
done

# NIN-781: --fast-start on create is a usage error before any side effect —
# a new VM has no host epoch record, so there is nothing to skip against.
if [ "$FAST_START" = 1 ]; then
  echo "ERROR: --fast-start is not valid on create-vm (new VM has no epoch record); use start-vm --fast-start on an existing VM" >&2
  exit 1
fi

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

# NIN-780: profile + timing destination validated before any side effect.
case "$PROFILE" in
  minimal|standard|full) ;;
  *) echo "ERROR: invalid --profile '$PROFILE' (expected minimal|standard|full)" >&2; exit 1 ;;
esac
if [ "$TIMING_JSON_GIVEN" = 1 ]; then
  if [ -z "$TIMING_JSON_PATH" ]; then
    TIMING_JSON_PATH="./create-vm-timing-${VM_NAME}-$(date +%s).json"
  fi
  if [ "$TIMING_JSON_PATH" != "-" ]; then
    timing_parent="$(dirname "$TIMING_JSON_PATH")"
    if [ -d "$TIMING_JSON_PATH" ] || [ ! -d "$timing_parent" ] || [ ! -w "$timing_parent" ]; then
      echo "ERROR: invalid --timing-json path '$TIMING_JSON_PATH' (parent directory must exist and be writable; path must not be a directory)" >&2
      exit 1
    fi
  fi
fi

# Optional guest username override for deterministic testing of non-"lima"
# default usernames (e.g. NINE_LIMA_GUEST_USER=magicfuture). Validated before
# any side effect; root and invalid Linux usernames are rejected.
GUEST_USER_OVERRIDE="${NINE_LIMA_GUEST_USER:-}"
if [ -n "$GUEST_USER_OVERRIDE" ]; then
  if [ "$GUEST_USER_OVERRIDE" = "root" ] \
    || ! printf '%s' "$GUEST_USER_OVERRIDE" | grep -qE '^[a-z_][a-z0-9_-]{0,31}$'; then
    echo "ERROR: invalid NINE_LIMA_GUEST_USER '$GUEST_USER_OVERRIDE' (expected non-root Linux username [a-z_][a-z0-9_-]{0,31})" >&2
    exit 1
  fi
fi

# NIN-275: OpenCode credentials are an all-or-nothing contract. Every value is
# validated before template installation, marker writes, or VM access. Password
# bytes arrive only on stdin and are never echoed, persisted in the proxy marker,
# or supplied in a host/guest command argument.
if [ "$SKIP_OPENCODE" -eq 1 ] && [ "$OPENCODE_GIVEN" = 1 ]; then
  echo "ERROR: --skip opencode cannot be combined with --opencode-* options" >&2
  exit 1
fi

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

# NIN-780 host stage timing. Bash 3.2 compatible (macOS): fragments are
# accumulated as strings, no associative arrays. Epochs are integer seconds.
TIMING_FRAGMENTS=""
TIMING_CURRENT=""
TIMING_CURRENT_START=0
TIMING_FAILED_STAGE=""
TIMING_OVERALL_START="$(date +%s)"
json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\000-\037'
}
timing_begin() {
  TIMING_CURRENT="$1"
  TIMING_CURRENT_START="$(date +%s)"
}
timing_end() {
  local status="${1:-ok}" end_epoch duration fragment
  [ -n "$TIMING_CURRENT" ] || return 0
  end_epoch="$(date +%s)"
  duration=$((end_epoch - TIMING_CURRENT_START))
  [ "$duration" -ge 0 ] || duration=0
  fragment="$(printf '{"name":"%s","start_epoch":%s,"end_epoch":%s,"duration_seconds":%s,"status":"%s"}' \
    "$TIMING_CURRENT" "$TIMING_CURRENT_START" "$end_epoch" "$duration" "$status")"
  if [ -n "$TIMING_FRAGMENTS" ]; then TIMING_FRAGMENTS="$TIMING_FRAGMENTS,$fragment"; else TIMING_FRAGMENTS="$fragment"; fi
  TIMING_CURRENT=""
}
timing_skip() {
  timing_begin "$1"
  timing_end skipped
}
write_timing_json() {
  local result="$1" overall_end total json
  [ "$TIMING_JSON_GIVEN" = 1 ] || return 0
  overall_end="$(date +%s)"
  total=$((overall_end - TIMING_OVERALL_START))
  [ "$total" -ge 0 ] || total=0
  json="$(printf '{"vm":"%s","profile":"%s","result":"%s","failed_stage":%s,"total_duration_seconds":%s,"stages":[%s]}' \
    "$(json_escape "$VM_NAME")" "$PROFILE" "$result" \
    "$([ -n "$TIMING_FAILED_STAGE" ] && printf '"%s"' "$TIMING_FAILED_STAGE" || printf 'null')" \
    "$total" "$TIMING_FRAGMENTS")"
  if [ "$TIMING_JSON_PATH" = "-" ]; then
    printf '%s\n' "$json"
  else
    printf '%s\n' "$json" > "$TIMING_JSON_PATH" \
      || echo "WARNING: could not write timing JSON to $TIMING_JSON_PATH" >&2
  fi
}
# Single EXIT trap: stop the background proxy supervisor (if still owned)
# and flush timing, preserving the original exit status. On failure the
# in-flight stage is closed as failed so partial timing is still emitted.
ENSURE_PID=""
create_vm_exit_trap() {
  local rc=$?
  if [ -n "${ENSURE_PID:-}" ]; then
    kill "$ENSURE_PID" 2>/dev/null || true
    wait "$ENSURE_PID" 2>/dev/null || true
  fi
  if [ "$rc" -ne 0 ] && [ -n "$TIMING_CURRENT" ]; then
    TIMING_FAILED_STAGE="$TIMING_CURRENT"
    timing_end failed
  fi
  if [ "$rc" -eq 0 ]; then
    write_timing_json success
  else
    write_timing_json failed
  fi
  exit "$rc"
}
trap create_vm_exit_trap EXIT

timing_begin template_validate
# 1) limactl 必須存在
if ! command -v limactl >/dev/null 2>&1; then
  echo "❌ 咪有 limactl — 先跑: $SCRIPT_DIR/install-lima.sh"
  exit 1
fi

VM_EXISTS=0
VM_STATUS=""
if limactl list --format '{{.Name}}' 2>/dev/null | awk -v n="$VM_NAME" '$1==n {found=1} END{exit !found}'; then
  VM_EXISTS=1
  VM_STATUS="$(limactl list --format '{{.Name}} {{.Status}}' 2>/dev/null | awk -v n="$VM_NAME" '$1==n {print $2; exit}')"
fi
if [ "$VM_EXISTS" = 1 ] && [ "$TAILSCALE_AUTH_GIVEN" = 1 ]; then
  echo "ERROR: --tailscale-auth-key-* is permitted only while creating a NEW VM before finalization" >&2
  echo "  Recreate the VM, or supply the key during its first create; finalized VMs cannot accept it" >&2
  exit 1
fi
if [ "$VM_EXISTS" = 1 ] && [ -n "$GUEST_USER_OVERRIDE" ]; then
  echo "ERROR: NINE_LIMA_GUEST_USER is permitted only when creating a NEW VM" >&2
  exit 1
fi

# 2) 目錄 + 安裝模板（若現有模板有改動會先備份；templates/hardened.yaml 已無占位符）
mkdir -p "$HOME/.lima/_templates" "$HOME/lima-shared"
TEMPLATE_DST="$HOME/.lima/_templates/hardened.yaml"
TEMPLATE_SRC="$REPO_ROOT/templates/hardened.yaml"
if [ ! -f "$TEMPLATE_SRC" ]; then
  echo "❌ 咪有 $TEMPLATE_SRC"
  exit 1
fi
if [ -f "$TEMPLATE_DST" ] && ! cmp -s "$TEMPLATE_SRC" "$TEMPLATE_DST"; then
  BAK="$TEMPLATE_DST.bak.$(date +%Y%m%d%H%M%S)"
  cp "$TEMPLATE_DST" "$BAK"
  echo "ℹ️  現有模板已備份: $BAK"
fi
cp "$TEMPLATE_SRC" "$TEMPLATE_DST"
echo "✅ 模板已安裝: $TEMPLATE_DST (proxy=$([ "$PROXY_GIVEN" = 1 ] && echo "present:${PROXY_PORT_OPT}" || echo absent))"
limactl template validate "$TEMPLATE_DST"
timing_end ok

timing_begin marker
if [ "$VM_EXISTS" = 1 ] && [ "$VM_STATUS" = Running ]; then
  echo "==> stopping finalized VM before marker/template reprovisioning: $VM_NAME"
  limactl stop "$VM_NAME"
fi

# 2.5) NIN-273: 寫 marker（唯一資訊來源 = --proxy flag，絕不探測 —
#      Decision 2026-12-02）。必須喺 limactl start 之前，guest provisioning
#      要讀佢決定 proxy/direct；已存在嘅 VM 同時同步 instance lima.yaml 嘅
#      provision 同 portForwards（1..65535 proto=any ignore=true）。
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

# 2.55) NIN-530: per-VM feature marker on the read-only lima-shared mount.
#  Presence is the only signal (same contract as the proxy marker): the guest
#  keys it by its own hostname, so VMs never inherit each other choice.
FEATURE_DIR="$HOME/lima-shared/.instances"
mkdir -p "$FEATURE_DIR"
OPENCODE_SKIP_MARKER="$FEATURE_DIR/$VM_NAME.skip-opencode"
if [ "$SKIP_OPENCODE" -eq 1 ]; then
  : > "$OPENCODE_SKIP_MARKER"
  chmod 0644 "$OPENCODE_SKIP_MARKER"
  echo "==> --skip opencode: OpenCode CLI + managed access service disabled for $VM_NAME"
else
  rm -f "$OPENCODE_SKIP_MARKER"
fi
# NIN-781: create always full-converges. Write the provision-mode marker
# (same per-VM channel as skip-opencode) with the next epoch so guest
# evidence and the host epoch record agree after this build.
EPOCH_RECORD="$FEATURE_DIR/$VM_NAME.epoch"
PREV_EPOCH=0
if [ -f "$EPOCH_RECORD" ]; then
  PREV_EPOCH="$(sed -n 's/^epoch=//p' "$EPOCH_RECORD" | head -n1)"
  case "$PREV_EPOCH" in ''|*[!0-9]*) PREV_EPOCH=0 ;; esac
fi
CREATE_EPOCH=$((PREV_EPOCH + 1))
if command -v sha256sum >/dev/null 2>&1; then CREATE_TEMPLATE_SHA="$(sha256sum "$TEMPLATE_SRC" | awk '{print $1}')";
else CREATE_TEMPLATE_SHA="$(shasum -a 256 "$TEMPLATE_SRC" | awk '{print $1}')"; fi
{
  printf 'mode=full\n'
  printf 'epoch=%s\n' "$CREATE_EPOCH"
  printf 'template_sha256=%s\n' "$CREATE_TEMPLATE_SHA"
  printf 'reason=%s\n' "$([ "$CONVERGE" = 1 ] && echo converge-flag || echo create-full-converge)"
} > "$FEATURE_DIR/$VM_NAME.provision-mode"
chmod 0644 "$FEATURE_DIR/$VM_NAME.provision-mode"
echo "==> provision_mode=full epoch=$CREATE_EPOCH (create always full-converges)"


# NIN-780: toolchain profile travels like --skip (per-VM file on the
# read-only lima-shared mount, keyed by VM name). Unlike the presence-only
# skip marker this file carries a value; guest + verify treat a missing
# marker as standard (pre-NIN-780 VMs) and an invalid value as a failure.
PROFILE_MARKER="$FEATURE_DIR/$VM_NAME.profile"
printf '%s\n' "$PROFILE" > "$PROFILE_MARKER"
chmod 0644 "$PROFILE_MARKER"
echo "==> toolchain profile: $PROFILE"
INSTANCE_YAML="$HOME/.lima/$VM_NAME/lima.yaml"
if [ -f "$INSTANCE_YAML" ]; then
  # Existing instances contain resolved provision and portForwards copies.
  # Synchronize both from templates/hardened.yaml before the next root boot.
  ruby -ryaml -e '
    instance_path, template_path = ARGV
    instance = YAML.load_file(instance_path)
    template = YAML.load_file(template_path)
    instance["provision"] = template["provision"]
    instance["portForwards"] = template["portForwards"]
    File.write(instance_path, "# HARDENED Lima template (resolved instance)\n" + YAML.dump(instance))
  ' "$INSTANCE_YAML" "$TEMPLATE_DST"
  limactl template validate "$INSTANCE_YAML"
fi

timing_end ok

timing_begin limactl_start
# 2.6) NIN-273: background ensure --wait —— 等 sshd 一出就即刻建 relay+tunnel，
#      因為 guest 嘅 system provision（converge）會等隧道先至 apt。
#      marker=absent 時佢即刻退出（no-op）。
bash "$PROXY_SH" ensure --wait "$VM_NAME" &
ENSURE_PID=$!

wait_for_provision_completion() {
  local vm="$1" tries=240
  # Lima's hostagent monitors cloud-init for a fixed 10 minutes. Provisioning
  # can legitimately take longer during a full security dist-upgrade. Once
  # limactl reports DEGRADED from that monitor, await Lima's authoritative
  # boot-complete marker while the host proxy supervisor remains alive.
  for ((i=1; i<=tries; i++)); do
    if limactl shell "$vm" -- test -r /run/lima-boot-done >/dev/null 2>&1; then
      echo "==> provisioning completed: /run/lima-boot-done present"
      return 0
    fi
    if ! limactl list --format '{{.Name}} {{.Status}}' 2>/dev/null \
      | awk -v n="$vm" '$1==n && $2=="Running" {found=1} END{exit !found}'; then
      echo "ERROR: VM stopped while waiting for provisioning completion" >&2
      return 1
    fi
    [ "$i" -eq "$tries" ] || sleep 10
  done
  echo "ERROR: provisioning did not create /run/lima-boot-done within $((tries * 10))s" >&2
  return 1
}

# NIN-374: `limactl start` can return rc=0 / "READY" even when cloud-init
# failed a provision script (observed on Ubuntu 26.10: Tailscale key fetch
# 403). rc alone is therefore not a provisioning gate. Require actual build
# artefacts before anything (OpenCode configure, ready gate) is allowed to
# treat the VM as provisioned.
assert_provisioned() {
  local vm="$1" tries=240
  # NIN-530: --skip opencode removes the OpenCode CLI by design, so the
  # artefact gate drops that one requirement when the per-VM marker is set.
  local required='test -d /var/lib/nine-lima/evidence && command -v node >/dev/null 2>&1 && command -v npm >/dev/null 2>&1 && command -v opencode >/dev/null 2>&1 && command -v tailscale >/dev/null 2>&1'
  if [ "$SKIP_OPENCODE" -eq 1 ]; then
    required='test -d /var/lib/nine-lima/evidence && command -v node >/dev/null 2>&1 && command -v npm >/dev/null 2>&1 && command -v tailscale >/dev/null 2>&1'
  fi
  for ((i=1; i<=tries; i++)); do
    if limactl shell "$vm" -- /bin/bash -lc "$required" >/dev/null 2>&1; then
      echo "==> provisioning evidence verified in guest"
      return 0
    fi
    if limactl shell "$vm" -- /bin/bash -lc 'cloud-init status 2>/dev/null' 2>/dev/null \
      | grep -q 'status: error'; then
      echo "ERROR: cloud-init reported a failed provision stage" >&2
      limactl shell "$vm" -- /bin/bash -lc 'sudo tail -60 /var/log/cloud-init-output.log 2>/dev/null || tail -60 /var/log/cloud-init-output.log' >&2 || true
      return 1
    fi
    if ! limactl list --format '{{.Name}} {{.Status}}' 2>/dev/null \
      | awk -v n="$vm" '$1==n && $2=="Running" {found=1} END{exit !found}'; then
      echo "ERROR: VM stopped while waiting for provisioning evidence" >&2
      return 1
    fi
    [ "$i" -eq "$tries" ] || sleep 10
  done
  echo "ERROR: provisioning evidence missing after $((tries * 10))s; refusing to continue with an unprovisioned guest" >&2
  return 1
}

# 3) 建立 / 啟動 VM
if EXISTS="$(limactl list --format '{{.Name}}' 2>/dev/null)"; then
  :
else
  EXISTS="$(limactl list 2>/dev/null | awk 'NR>1 {print $1}')"
fi
if printf '%s\n' "$EXISTS" | grep -qx "$VM_NAME"; then
  echo "ℹ️  VM 已存在，只會啟動: $VM_NAME"
  START_RC=0
  limactl start "$VM_NAME" --timeout 30m || START_RC=$?
  if [ "$START_RC" -ne 0 ]; then
    echo "==> Lima's 10-minute monitor timed out; awaiting actual provisioning completion"
    wait_for_provision_completion "$VM_NAME"
  fi
else
  echo "==> 建立加固 VM: $VM_NAME"
  CMD=(limactl start "template:hardened" "--name=$VM_NAME" --yes --timeout 30m)
  [ -n "$CPUS" ]   && CMD+=(--cpus "$CPUS")
  [ -n "$MEMORY" ] && CMD+=(--memory "$MEMORY_GIB")
  [ -n "$DISK" ]   && CMD+=(--disk "$DISK_GIB")
  [ -n "$GUEST_USER_OVERRIDE" ] && CMD+=(--set ".user.name = \"$GUEST_USER_OVERRIDE\"")
  START_RC=0
  "${CMD[@]}" || START_RC=$?
  if [ "$START_RC" -ne 0 ]; then
    echo "==> Lima's 10-minute monitor timed out; awaiting actual provisioning completion"
    wait_for_provision_completion "$VM_NAME"
  fi
fi

timing_end ok
timing_begin provision_wait
# NIN-374 gate: rc=0 does not prove provisioning succeeded. Block here
# instead of failing later at OpenCode configure with a misleading error.
if ! assert_provisioned "$VM_NAME"; then
  echo "❌ VM provisioning did not complete; refusing OpenCode configuration" >&2
  exit 1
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
ENSURE_PID=""

# 3.6) NIN-273: foreground ensure（幂等 re-check；雙保險）
bash "$PROXY_SH" ensure "$VM_NAME"

# NIN-268: proxy convergence is complete because the VM was stopped and
# Lima's root provision stage re-ran. sync-env is a user-side assertion only.
echo "==> proxy env assertion (ControlMaster + user manager)"
bash "$PROXY_SH" sync-env "$VM_NAME"

if [ "$VM_EXISTS" = 1 ] \
  && ! limactl shell "$VM_NAME" -- test -r /var/lib/nine-lima/runtime-finalized >/dev/null 2>&1; then
  echo "ERROR: existing VM has no NIN-268 finalization evidence; recreate this legacy image" >&2
  exit 1
fi

timing_end ok

# PRE-FINALIZE bootstrap: the only host-to-guest privilege path. It is
# callable solely for a VM known not to exist at command start, rejects an
# already-finalized guest, and disappears from runtime lifecycle use.
#
# Stdin contract: Tailscale pipes its auth key into this function. limactl
# shell forwards stdin into the guest even when the remote command never
# reads it (`test -e` included), so the finalized-state probe must not run
# in the parent shell. Keep every probe inside the redirected subshell.
# The payload limactl stays outside it and is the last command, so its
# status is this function's status and it alone receives the pipe.
new_vm_pre_finalize_sudo() {
  [ "$VM_EXISTS" = 0 ] || { echo "ERROR: privileged bootstrap rejected for an existing VM" >&2; return 1; }
  if (
    limactl shell "$VM_NAME" -- test -e /var/lib/nine-lima/runtime-finalized >/dev/null 2>&1
  ) </dev/null; then
    echo "ERROR: privileged bootstrap rejected because this VM is finalized" >&2
    return 1
  fi
  limactl shell "$VM_NAME" -- sudo -n "$@"
}

# 3.8) NIN-266: hand the auth key to the guest over stdin. The remote
# command contains no secret; the root-only guest helper stores it briefly
# under /run and invokes `tailscale up --auth-key=file:...`, so neither host
# nor guest command arguments contain the bearer value. The helper removes
# and overwrites the file on every exit, and reports auth failure loudly.
# The pre-finalize probe above reads /dev/null, not this pipe.
if [ "$TAILSCALE_AUTH_GIVEN" = 1 ]; then
  timing_begin tailscale
  echo "==> Tailscale authentication (auth key redacted)"
  if ! printf '%s' "$TAILSCALE_AUTH_KEY" \
    | new_vm_pre_finalize_sudo /bin/bash -lc 'exec /usr/local/sbin/nine-lima-tailscale-auth'; then
    unset TAILSCALE_AUTH_KEY
    echo "ERROR: Tailscale authentication failed; no authenticated success was claimed (key redacted)" >&2
    exit 1
  fi
  unset TAILSCALE_AUTH_KEY
  timing_end ok
else
  timing_skip tailscale
fi

# 3.9) NIN-275: configure OpenCode managed service mode after proxy sync-env
# so its systemd process inherits the selected proxy environment at first start.
# The secret stays on stdin; the remote argv contains only username and port.
if [ "$OPENCODE_GIVEN" = 1 ]; then
  timing_begin opencode
  echo "==> OpenCode managed service configuration (password redacted)"
  if ! printf '%s' "$OPENCODE_PASSWORD" \
    | limactl shell "$VM_NAME" -- /bin/bash -lc \
        "/usr/local/sbin/nine-lima-opencode-configure '$OPENCODE_USERNAME' '$OPENCODE_PORT'"; then
    unset OPENCODE_PASSWORD
    echo "ERROR: OpenCode service configuration failed (password redacted)" >&2
    exit 1
  fi
  unset OPENCODE_PASSWORD
  timing_end ok
else
  timing_skip opencode
fi

# 4) Verification and the one-way ready gate.
# NIN-279: no skill/tool download is performed here; preserve checksum pinning
# if a future build step adds one.
if [ "$VM_EXISTS" = 0 ]; then
  timing_begin evidence
  echo "==> provision complete — refreshing privileged verification evidence"
  new_vm_pre_finalize_sudo /usr/local/sbin/nine-lima-build-evidence
  timing_end ok
  timing_begin pre_finalize_verify
  echo "==> verification evidence complete — running pre-finalize verification"
  "$SCRIPT_DIR/verify-vm.sh" "$VM_NAME" --pre-finalize
  timing_end ok
  timing_begin finalizer
  echo "==> finalizing runtime privilege (last privileged operation)"
  new_vm_pre_finalize_sudo /usr/local/sbin/nine-lima-runtime-finalizer
  echo "==> finalizer success"
  # Bounce Lima's pre-finalization ControlMaster so subsequent limactl shell
  # commands open a fresh session with post-finalizer supplementary groups.
  if [ -f "$HOME/.lima/$VM_NAME/ssh.config" ]; then
    ssh -F "$HOME/.lima/$VM_NAME/ssh.config" -O exit "lima-$VM_NAME" >/dev/null 2>&1 || true
  fi
  # ssh reload/finalizer can retire the pre-existing reverse SSH tunnel; the
  # runtime path is re-established host-side without guest privilege.
  bash "$PROXY_SH" ensure "$VM_NAME"
  timing_end ok
else
  echo "==> existing finalized VM: root provision and finalizer already completed during start"
  timing_skip evidence
  timing_skip pre_finalize_verify
  timing_skip finalizer
fi
timing_begin full_verify
"$SCRIPT_DIR/verify-vm.sh" "$VM_NAME"
timing_end ok

# NIN-781: host epoch record (authoritative) + previous-health evidence for
# the next start-vm --fast-start gate. Health is consumed only (NIN-783 owns
# nine-lima-health); unavailable is recorded explicitly, never faked, and
# simply makes the next fast start fall back. NINE_LIMA_HEALTH_CMD is the
# stub injection point (VM name as $1, health JSON on stdout).
HEALTH_OK=unknown; HEALTH_STATE=unavailable; HEALTH_FRESHNESS_AGE=unknown
HEALTH_JSON=""; HEALTH_RC=0
if [ -n "${NINE_LIMA_HEALTH_CMD:-}" ]; then
  HEALTH_JSON="$(bash -c "$NINE_LIMA_HEALTH_CMD" nine-lima-health "$VM_NAME" 2>/dev/null)" || HEALTH_RC=$?
else
  HEALTH_JSON="$(limactl shell "$VM_NAME" -- nine-lima-health --json 2>/dev/null)" || HEALTH_RC=$?
fi
if [ "$HEALTH_RC" -ne 127 ] && [ -n "$HEALTH_JSON" ]; then
  _parsed="$(printf '%s' "$HEALTH_JSON" | python3 -c 'import json,sys
try:
    d=json.load(sys.stdin); print(str(d.get("ok","unknown")).lower(), d.get("freshness_age","unknown"))
except Exception: print("unknown unknown")' 2>/dev/null || echo "unknown unknown")"
  HEALTH_OK="${_parsed%% *}"; HEALTH_FRESHNESS_AGE="${_parsed#* }"
  if [ "$HEALTH_OK" = true ]; then HEALTH_STATE=ok; else HEALTH_STATE=failed; fi
fi
echo "==> nine-lima-health state=$HEALTH_STATE ok=$HEALTH_OK freshness_age=$HEALTH_FRESHNESS_AGE"
_guest_claim() { limactl shell "$VM_NAME" -- sh -c "sed -n 's/^$1=//p' /var/lib/nine-lima/evidence/provision.txt 2>/dev/null | head -n1" 2>/dev/null || true; }
GUEST_EPOCH="$(_guest_claim epoch)"; [ -n "$GUEST_EPOCH" ] || GUEST_EPOCH=unknown
GUEST_LOCK="$(_guest_claim lockfile_sha256)"; [ -n "$GUEST_LOCK" ] || GUEST_LOCK=unknown
GUEST_NPM="$(limactl shell "$VM_NAME" -- sh -c 'npm ls -g --depth=0 --json 2>/dev/null | sha256sum | awk "{print \$1}"' 2>/dev/null || true)"; [ -n "$GUEST_NPM" ] || GUEST_NPM=unknown
BUILT_AT="$(_guest_claim built_at)"; [ -n "$BUILT_AT" ] || BUILT_AT=unknown
{
  printf 'vm_name=%s\n' "$VM_NAME"
  printf 'template_sha256=%s\n' "$CREATE_TEMPLATE_SHA"
  printf 'epoch=%s\n' "$CREATE_EPOCH"
  printf 'guest_epoch=%s\n' "$GUEST_EPOCH"
  printf 'lockfile_sha256=%s\n' "$GUEST_LOCK"
  printf 'guest_lockfile_sha256=%s\n' "$GUEST_LOCK"
  printf 'npm_global_sha256=%s\n' "$GUEST_NPM"
  printf 'guest_npm_global_sha256=%s\n' "$GUEST_NPM"
  printf 'built_at=%s\n' "$BUILT_AT"
  printf 'last_mode=full\n'
  printf 'last_health_ok=%s\n' "$HEALTH_OK"
  printf 'last_health_state=%s\n' "$HEALTH_STATE"
  printf 'freshness_age=%s\n' "$HEALTH_FRESHNESS_AGE"
  printf 'recorded_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$EPOCH_RECORD"
chmod 0644 "$EPOCH_RECORD"
echo "==> host epoch record written: $EPOCH_RECORD (epoch=$CREATE_EPOCH)"

printf '\n🎉 VM Ready for user: %s (runtime finalized)\n' "$VM_NAME"
printf '   進入 VM: export PATH="$HOME/.local/bin:$PATH" && limactl shell %s\n' "$VM_NAME"
if [ "$SKIP_OPENCODE" -eq 1 ]; then
  printf '   內用工具: node -v / python3 --version / pip3 -V（--skip opencode：冇 opencode）\n'
else
  printf '   內用工具: node -v / python3 --version / pip3 -V / opencode --version\n'
fi
