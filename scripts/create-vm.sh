#!/usr/bin/env bash
# ====================================================================
# 一鍵開箱：建立加固 VM（opencode + Python + Node + edge-tts + free-tts skill）
# 用法:
#   ./scripts/create-vm.sh <vm-name> [--cpus N] [--memory SIZE] [--disk SIZE]
#                            [--skip-tts-skill] [--allow-host-loopback]
#
# 安全契約：呢個 script 係唯一合法創建路徑。唔好自己寫 lima.yaml。
# ====================================================================
set -euo pipefail

usage() {
  cat <<'EOF'
用法: ./scripts/create-vm.sh <vm-name> [選項]
  <vm-name>            VM 名稱（必填）
  --cpus N             CPU 數
  --memory SIZE        記憶體，例如 4GiB / 2G（會轉做 limactl 要嘅 bytes）
  --disk SIZE          磁碟 GiB（thin provisioning，實際佔用按需）
  --skip-tts-skill     唔安裝 free-tts skill
  --allow-host-loopback  解鎖 guest → Mac 127.0.0.1（預設封鎖；解鎖有風險）
EOF
  exit 1
}

[ $# -ge 1 ] || usage
case "$1" in -h|--help) usage ;; esac
VM_NAME="$1"; shift
CPUS=""; MEMORY=""; DISK=""; INSTALL_SKILL=1; ALLOW_LOOPBACK=0
while [ $# -gt 0 ]; do
  case "$1" in
    --cpus)           CPUS="$2"; shift 2 ;;
    --memory)         MEMORY="$2"; shift 2 ;;
    --disk)           DISK="$2"; shift 2 ;;
    --skip-tts-skill) INSTALL_SKILL=0; shift ;;
    --allow-host-loopback) ALLOW_LOOPBACK=1; shift ;;
    *) echo "❌ 未知選項: $1"; usage ;;
  esac
done

# limactl --memory 收 bytes，唔收 "4GiB"。接受 GiB/MiB 或純 bytes。
to_bytes() {
  local v="$1" num unit
  case "$v" in
    *GiB|*G) unit=GiB; num="${v%GiB}"; num="${num%G}" ;;
    *MiB|*M) unit=MiB; num="${v%MiB}"; num="${num%M}" ;;
    *) unit=bytes; num="$v" ;;
  esac
  case "$num" in ''|*[!0-9]*) return 1 ;; esac
  case "$unit" in
    GiB) echo $(( num * 1024 * 1024 * 1024 )) ;;
    MiB) echo $(( num * 1024 * 1024 )) ;;
    bytes) echo "$num" ;;
  esac
}
if [ -n "$MEMORY" ]; then
  if ! MEMORY_BYTES="$(to_bytes "$MEMORY")"; then
    echo "❌ --memory 格式唔啱：$MEMORY（用 4GiB / 2G / 4294967296）"; exit 1
  fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
export PATH="$HOME/.local/bin:$PATH"

# 0) 平台檢查（fail fast，唔做半套）
if [ "$(uname -s)" != "Darwin" ]; then
  echo "❌ 只支援 macOS（Lima 用 Apple Virtualization.framework）"; exit 1
fi

# 1) limactl 必須存在
if ! command -v limactl >/dev/null 2>&1; then
  echo "❌ 未見 limactl — 先跑: $SCRIPT_DIR/install-lima.sh"
  exit 1
fi

# 2) 目錄 + 安裝模板（若現有模板有改動會先備份）
mkdir -p "$HOME/.lima/_templates" "$HOME/lima-shared"
TEMPLATE_DST="$HOME/.lima/_templates/hardened.yaml"
TEMPLATE_SRC="$REPO_ROOT/templates/hardened.yaml"
if [ ! -f "$TEMPLATE_SRC" ]; then
  echo "❌ 未見 $TEMPLATE_SRC"
  exit 1
fi
if [ -f "$TEMPLATE_DST" ] && ! cmp -s "$TEMPLATE_SRC" "$TEMPLATE_DST"; then
  BAK="$TEMPLATE_DST.bak.$(date +%Y%m%d%H%M%S)"
  cp "$TEMPLATE_DST" "$BAK"
  echo "ℹ️  現有模板已備份: $BAK"
fi
cp "$TEMPLATE_SRC" "$TEMPLATE_DST"

if [ "$ALLOW_LOOPBACK" = 1 ]; then
  echo "⚠️  --allow-host-loopback：VM 內任何程式都可以探測／使用 Mac 127.0.0.1 上嘅"
  echo "    所有服務（包括本機代理、本地 DB、內部 API）。只喺必要時使用。"
  # 只改 networkOpts 底下嗰行，避免誤中註解
  awk '
    /^networkOpts:/{inblock=1}
    inblock && /^  hostLoopback: false/{print "  hostLoopback: true"; inblock=0; next}
    {print}
  ' "$TEMPLATE_SRC" > "$TEMPLATE_DST"
  if ! grep -qx '  hostLoopback: true' "$TEMPLATE_DST"; then
    echo "❌ 解鎖失敗：pin 唔到 hostLoopback 設定"; exit 1
  fi
fi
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
  [ -n "$MEMORY" ] && CMD+=(--memory "$MEMORY_BYTES")
  [ -n "$DISK" ]   && CMD+=(--disk "$DISK")
  "${CMD[@]}"
fi

# 3b) 記錄 provenance（verify-vm.sh 用嚟偵測事後改模板）
mkdir -p "$HOME/.lima/$VM_NAME"
{
  echo "installed_template_sha=$(shasum -a 256 "$TEMPLATE_DST" | awk '{print $1}')"
  if [ "$ALLOW_LOOPBACK" = 1 ]; then echo "mode=optin"; else echo "mode=default"; fi
  echo "created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$HOME/.lima/$VM_NAME/.nine-lima-meta"

# 4) free-tts skill（pin commit + SHA256，fail closed）
if [ "$INSTALL_SKILL" = 1 ]; then
  echo "==> 安裝 free-tts skill（pinned）"
  TTS_SKILL_COMMIT="70280f94976b11d61e1914b09bc3047790642165"
  TTS_SKILL_SHA256="30f691f096deca5acd18917fc32a02a1ef04674aa1aa0be1638635a3424364bb"
  TTS_SKILL_URL="https://raw.githubusercontent.com/OpenMinis/MinisSkills/${TTS_SKILL_COMMIT}/free-tts/SKILL.md"
  TMP_SKILL="$(mktemp)"
  trap 'rm -f "$TMP_SKILL"' EXIT
  if ! curl -fsSL --max-time 60 "$TTS_SKILL_URL" -o "$TMP_SKILL"; then
    echo "❌ 下載 free-tts skill 失敗（網絡問題？）"
    echo "   可加 --skip-tts-skill 跳過，或修好網絡再跑。"
    exit 1
  fi
  ACTUAL_SHA="$(shasum -a 256 "$TMP_SKILL" | awk '{print $1}')"
  if [ "$ACTUAL_SHA" != "$TTS_SKILL_SHA256" ]; then
    echo "❌ free-tts skill SHA256 唔一致（可能被改動）"
    echo "   expected=$TTS_SKILL_SHA256 actual=$ACTUAL_SHA"
    exit 1
  fi
  limactl shell "$VM_NAME" -- bash -c 'mkdir -p ~/.config/opencode/skills/free-tts'
  limactl copy "$TMP_SKILL" "$VM_NAME:~/.config/opencode/skills/free-tts/SKILL.md"
  limactl shell "$VM_NAME" -- bash -c 'head -3 ~/.config/opencode/skills/free-tts/SKILL.md'
fi

# 5) 驗證（唔 PASS 唔算完成）
"$SCRIPT_DIR/verify-vm.sh" "$VM_NAME"

printf '\n🎉 開箱完成！\n'
printf '   進入 VM: export PATH="$HOME/.local/bin:$PATH" && limactl shell %s\n' "$VM_NAME"
printf '   內用工具: node -v / python3 --version / pip3 -V / opencode --version / edge-tts --version\n'
