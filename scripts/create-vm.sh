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
  [ -n "$MEMORY" ] && CMD+=(--memory "$MEMORY")
  [ -n "$DISK" ]   && CMD+=(--disk "$DISK")
  "${CMD[@]}"
fi

# 4) free-tts skill（預設安裝；喺 VM 內下載，出站經 host 代理）
if [ "$INSTALL_SKILL" = 1 ]; then
  echo "==> 安裝 free-tts skill"
  SKILL_URL="https://raw.githubusercontent.com/OpenMinis/MinisSkills/main/free-tts/SKILL.md"
  limactl shell "$VM_NAME" -- bash -c 'mkdir -p ~/.config/opencode/skills/free-tts'
  if ! limactl shell "$VM_NAME" -- bash -c "curl -fsSL --max-time 60 '$SKILL_URL' -o ~/.config/opencode/skills/free-tts/SKILL.md || (unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY; curl -fsSL --max-time 60 '$SKILL_URL' -o ~/.config/opencode/skills/free-tts/SKILL.md)"; then
    echo "❌ 下載 free-tts skill 失敗（網絡問題？）"
    echo "   可以之後手動重跑，或者加 --skip-tts-skill 跳過"
    exit 1
  fi
  limactl shell "$VM_NAME" -- bash -c 'head -3 ~/.config/opencode/skills/free-tts/SKILL.md'
fi

# 5) 驗證
"$SCRIPT_DIR/verify-vm.sh" "$VM_NAME"

printf '\n🎉 開箱完成！\n'
printf '   進入 VM: export PATH="$HOME/.local/bin:$PATH" && limactl shell %s\n' "$VM_NAME"
printf '   內用工具: node -v / python3 --version / pip3 -V / opencode --version / edge-tts --version\n'
