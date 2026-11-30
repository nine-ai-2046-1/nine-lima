#!/usr/bin/env bash
# ====================================================================
# qemu-host-isolate.sh — Linux/qemu 上嘅 hostLoopback:false 替代
#
# Lima 2.3 只喺 vmType:vz 接受 networkOpts.hostLoopback: false。
# qemu 設 false 會令 limactl start 失敗；預設 true 時 guest 可以經
# host.lima.internal 摸到 host 127.0.0.1（實測包括 Docker 2375、桌面端口）。
#
# 呢個 helper 把該 VM 嘅 qemu process 放進 cgroup，再用 nft 擋佢主動連去：
#   127.0.0.0/8、172.17.0.0/16、172.30.0.0/24、::1、fe80::/10
# 例外：established/related、DNS 53、以及偵測到嘅 Lima hostagent listen port
# （只限目的地 127.0.0.0/8，等 limactl SSH / hostagent DNS 繼續工作）。
#
# macOS / vz 唔好用呢個 helper。vz 模板本身已經 hostLoopback: false。
# 呢個 script 唔會改 /dev/kvm 嘅權限，亦唔接受任何 device path。
#
# 用法:
#   qemu-host-isolate.sh --vm NAME            套用（需要 root）
#   qemu-host-isolate.sh --vm NAME --dry-run  只顯示會做咩
#   qemu-host-isolate.sh --vm NAME --remove   刪 nft table（唔 stop VM）
#   qemu-host-isolate.sh --vm NAME --status   檢查，0=隔離中
#   qemu-host-isolate.sh --print-rules        印 nft 規則（測試用，唔使 root）
# ====================================================================
set -euo pipefail

CGROUP_NAME="lima-ct-isolate"
CGROUP_PATH="/sys/fs/cgroup/${CGROUP_NAME}"
TABLE="lima_ct_isolate"

usage() {
  cat <<'EOF'
用法: qemu-host-isolate.sh --vm NAME [--dry-run|--remove|--status]
      qemu-host-isolate.sh --print-rules

Linux/qemu 專用。macOS vz 請用 hardened-ct 模板嘅 hostLoopback: false。
EOF
  exit 2
}

VM=""
MODE="apply"
while [ $# -gt 0 ]; do
  case "$1" in
    *"/dev/kvm"*)
      echo "❌ 拒絕涉及 /dev/kvm 嘅參數" >&2
      exit 1
      ;;
    --vm)
      VM="${2:-}"
      case "$VM" in
        *"/dev/kvm"*)
          echo "❌ 拒絕涉及 /dev/kvm 嘅參數" >&2
          exit 1
          ;;
      esac
      shift 2
      ;;
    --dry-run) MODE="dry"; shift ;;
    --remove) MODE="remove"; shift ;;
    --status) MODE="status"; shift ;;
    --print-rules) MODE="print"; shift ;;
    -h|--help) usage ;;
    *)
      echo "❌ 未知選項: $1" >&2
      usage
      ;;
  esac
done

find_pids() {
  local needle="$1" pid args
  ps ax -o pid= -o args= 2>/dev/null | while read -r pid args; do
    case "$args" in
      *"$needle"*)
        case "$args" in
          *"/.lima/${VM}/"*)
            printf '%s\n' "$pid"
            ;;
        esac
        ;;
    esac
  done
}

hostagent_ports() {
  local pid
  for pid in $(find_pids "hostagent"); do
    if command -v ss >/dev/null 2>&1; then
      ss -H -lntu 2>/dev/null | grep -F "pid=${pid}," | awk '{print $4}' | awk -F: '{print $NF}' | grep -E '^[0-9]+$' || true
    fi
  done | awk 'NF && !seen[$0]++ {print}'
}

emit_rules() {
  local ports="$1" p
  cat <<EOF
table inet ${TABLE} {
  chain output {
    type filter hook output priority 0; policy accept;
    socket cgroupv2 level 1 "${CGROUP_NAME}" ct state established,related accept
    socket cgroupv2 level 1 "${CGROUP_NAME}" tcp dport 53 accept
    socket cgroupv2 level 1 "${CGROUP_NAME}" udp dport 53 accept
EOF
  for p in $ports; do
    case "$p" in
      ''|*[!0-9]*) continue ;;
    esac
    cat <<EOF
    socket cgroupv2 level 1 "${CGROUP_NAME}" ip daddr 127.0.0.0/8 tcp dport ${p} accept
    socket cgroupv2 level 1 "${CGROUP_NAME}" ip daddr 127.0.0.0/8 udp dport ${p} accept
EOF
  done
  cat <<EOF
    socket cgroupv2 level 1 "${CGROUP_NAME}" ip daddr 127.0.0.0/8 drop
    socket cgroupv2 level 1 "${CGROUP_NAME}" ip daddr 172.17.0.0/16 drop
    socket cgroupv2 level 1 "${CGROUP_NAME}" ip daddr 172.30.0.0/24 drop
    socket cgroupv2 level 1 "${CGROUP_NAME}" ip6 daddr ::1 drop
    socket cgroupv2 level 1 "${CGROUP_NAME}" ip6 daddr fe80::/10 drop
  }
}
EOF
}

if [ "$MODE" = "print" ]; then
  emit_rules ""
  exit 0
fi

if [ -z "$VM" ]; then
  echo "❌ 要 --vm NAME" >&2
  usage
fi
case "$VM" in
  *[!A-Za-z0-9_-]*|"")
    echo "❌ 非法 VM 名稱" >&2
    exit 1
    ;;
esac

if [ "$(uname -s)" != "Linux" ]; then
  echo "❌ qemu-host-isolate 只可以喺 Linux 跑。macOS 用 vz + hostLoopback: false。" >&2
  exit 1
fi

qemu_pids="$(find_pids "qemu-system" | awk 'NF && !seen[$0]++ {print}')"
ports="$(hostagent_ports || true)"

if [ "$MODE" = "dry" ]; then
  echo "DRY RUN — qemu host isolation for ${VM}"
  echo "cgroup: ${CGROUP_PATH}"
  echo "table: ${TABLE}"
  if [ -n "$qemu_pids" ]; then
    echo "qemu pid:"
    printf '%s\n' "$qemu_pids" | sed 's/^/  /'
  else
    echo "qemu pid: (未搵到 — VM 未運行？)"
  fi
  echo "hostagent ports allowed on 127.0.0.0/8: ${ports:-（只得 DNS 53）}"
  echo "--- nft ---"
  emit_rules "$ports"
  exit 0
fi

reexec_root() {
  if [ "$(id -u)" -eq 0 ]; then
    return 0
  fi
  if ! command -v sudo >/dev/null 2>&1; then
    echo "❌ 要 root 先至可以改 nft / cgroup" >&2
    exit 1
  fi
  case "$MODE" in
    status) exec sudo -n -E -- "$0" --vm "$VM" --status ;;
    remove) exec sudo -E -- "$0" --vm "$VM" --remove ;;
    *) exec sudo -E -- "$0" --vm "$VM" ;;
  esac
}

status_ok() {
  local ok=1 pid
  if [ -z "$qemu_pids" ]; then
    echo "❌ 搵唔到 ${VM} 嘅 qemu-system process" >&2
    return 1
  fi
  if ! nft list table inet "$TABLE" >/dev/null 2>&1; then
    echo "❌ nft table ${TABLE} 唔存在" >&2
    ok=0
  fi
  if [ ! -r "${CGROUP_PATH}/cgroup.procs" ]; then
    echo "❌ 讀唔到 ${CGROUP_PATH}/cgroup.procs" >&2
    return 1
  fi
  for pid in $qemu_pids; do
    if ! grep -qx "$pid" "${CGROUP_PATH}/cgroup.procs"; then
      echo "❌ qemu pid ${pid} 唔喺 ${CGROUP_NAME}" >&2
      ok=0
    fi
  done
  [ "$ok" -eq 1 ]
}

if [ "$MODE" = "status" ]; then
  if [ "$(id -u)" -ne 0 ]; then
    if status_ok; then
      echo "✅ qemu isolation: ${VM}（nft ${TABLE} + cgroup ${CGROUP_NAME}）"
      exit 0
    fi
    reexec_root
  fi
  if status_ok; then
    echo "✅ qemu isolation: ${VM}（nft ${TABLE} + cgroup ${CGROUP_NAME}）"
    exit 0
  fi
  exit 1
fi

reexec_root

if [ ! -f /sys/fs/cgroup/cgroup.controllers ]; then
  echo "❌ 需要 cgroup v2（/sys/fs/cgroup/cgroup.controllers）" >&2
  exit 1
fi
if ! command -v nft >/dev/null 2>&1; then
  echo "❌ 未安裝 nftables（nft）" >&2
  exit 1
fi

if [ "$MODE" = "remove" ]; then
  nft delete table inet "$TABLE" 2>/dev/null || true
  echo "✅ 已刪除 nft table ${TABLE}（冇 stop VM，qemu 可能仍留喺 cgroup）"
  exit 0
fi

if [ -z "$qemu_pids" ]; then
  echo "❌ VM ${VM} 嘅 qemu 未運行，唔會套用半套隔離" >&2
  exit 1
fi

mkdir -p "$CGROUP_PATH"
for pid in $qemu_pids; do
  if ! printf '%s\n' "$pid" > "${CGROUP_PATH}/cgroup.procs"; then
    echo "❌ 搬唔到 qemu pid ${pid} 入 ${CGROUP_PATH}" >&2
    exit 1
  fi
done

rules="$(mktemp)"
emit_rules "$ports" > "$rules"
nft delete table inet "$TABLE" 2>/dev/null || true
if ! nft -f "$rules"; then
  rm -f "$rules"
  echo "❌ nft 套用失敗。VM 可能仍然摸到 host loopback。" >&2
  exit 1
fi
rm -f "$rules"

if ! status_ok; then
  echo "❌ 隔離套用後檢查失敗" >&2
  exit 1
fi
echo "✅ 已套用 qemu host isolation: ${VM}"
echo "   撤銷（唔會 stop VM）: $0 --vm ${VM} --remove"
