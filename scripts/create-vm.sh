#!/usr/bin/env bash
# ====================================================================
# 一鍵開箱：建立加固 VM（opencode + Python + Node + edge-tts + free-tts skill）
# 用法:
#   ./scripts/create-vm.sh <vm-name> [--cpus N] [--memory SIZE] [--disk SIZE] [--skip-tts-skill]
# 範例:
#   ./scripts/create-vm.sh tts-for-agent
# ====================================================================
set -euo pipefail

usage() {
  cat <<'EOF'
用法: ./scripts/create-vm.sh <vm-name> [選項]
  <vm-name>          VM 名稱（必填）
  --cpus N           CPU 數
  --memory SIZE      記憶體，例如 4GiB
  --disk SIZE        磁碟 GiB（thin provisioning，實際佔用按需）
  --skip-tts-skill   唔安裝 free-tts skill
EOF
  exit 1
}

[ $# -ge 1 ] || usage
case "$1" in -h|--help) usage ;; esac
VM_NAME="$1"; shift
CPUS=""; MEMORY=""; DISK=""; INSTALL_SKILL=1
while [ $# -gt 0 ]; do
  case "$1" in
    --cpus)           CPUS="$2"; shift 2 ;;
    --memory)         MEMORY="$2"; shift 2 ;;
    --disk)           DISK="$2"; shift 2 ;;
    --skip-tts-skill) INSTALL_SKILL=0; shift ;;
    *) echo "❌ 未知選項: $1"; usage ;;
  esac
done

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
    echo "❌ --memory 格式唔啱：$MEMORY（用4GiB /4G /512MiB /2）" >&2
    exit 1
  fi
fi
if [ -n "$DISK" ]; then
  if ! DISK_GIB="$(to_gib "$DISK")"; then
    echo "❌ --disk 格式唔啱：$DISK（用20GiB /20G /512MiB /20）" >&2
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
echo "✅ 模板已安裝: $TEMPLATE_DST"
limactl template validate "$TEMPLATE_DST"

# 2.5) NIN-273: detect Clash → 寫 marker（必須喺 limactl start 之前，
#      guest provisioning 要讀佢決定 proxy/direct）
PROXY_SH="$SCRIPT_DIR/proxy.sh"
if [ -f "$PROXY_SH" ]; then
  bash "$PROXY_SH" detect
else
  echo "❌ 咪有 $PROXY_SH" >&2
  exit 1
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
  # 必須喺 skill download 之前跑（skill download 用 limactl shell）。
  echo "==> proxy env 收斂（mux + user manager）"
  bash "$PROXY_SH" sync-env "$VM_NAME"
else
  echo "ℹ️  舊模板 VM（冇 NIN-273 converge 工具）— 跳過 guest 收斂（recreate 先有窄路）"
fi

# 4) free-tts skill（預設安裝；喺 VM 內下載）
#    NIN-273：唔再有 unset-proxy fallback —— marker=present 時 curl 經
#    /etc/environment 嘅 proxy env 出站；斷就大聲 fail（Decision 1）。
if [ "$INSTALL_SKILL" = 1 ]; then
  echo "==> 安裝 free-tts skill"
  SKILL_URL="https://raw.githubusercontent.com/OpenMinis/MinisSkills/main/free-tts/SKILL.md"
  limactl shell "$VM_NAME" -- bash -c 'mkdir -p ~/.config/opencode/skills/free-tts'
  dl_ok=0
  for i in 1 2 3; do
    if limactl shell "$VM_NAME" -- bash -c "curl -fsSL --max-time 60 '$SKILL_URL' -o ~/.config/opencode/skills/free-tts/SKILL.md"; then
      dl_ok=1; break
    fi
    echo "skill download attempt $i failed, retrying in 10s..."
    sleep 10
  done
  if [ "$dl_ok" != 1 ]; then
    echo "❌ 下載 free-tts skill 失敗（網絡問題？proxy 斷？）" >&2
    echo "   可以之後手動重跑，或者加 --skip-tts-skill 跳過" >&2
    exit 1
  fi
  limactl shell "$VM_NAME" -- bash -c 'head -3 ~/.config/opencode/skills/free-tts/SKILL.md'
fi

# 5) 驗證
"$SCRIPT_DIR/verify-vm.sh" "$VM_NAME"

printf '\n🎉 開箱完成！\n'
printf '   進入 VM: export PATH="$HOME/.local/bin:$PATH" && limactl shell %s\n' "$VM_NAME"
printf '   內用工具: node -v / python3 --version / pip3 -V / opencode --version / edge-tts --version\n'
