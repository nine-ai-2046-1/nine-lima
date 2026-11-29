#!/usr/bin/env bash
# ====================================================================
# 安裝 nine-lima agent skill 到常見 coding agent 嘅 skill 目錄
# 用法:
#   ./scripts/install-skill.sh                 # 安裝到全部已存在嘅 target
#   ./scripts/install-skill.sh --target opencode
#   ./scripts/install-skill.sh --link          # 用 symlink（repo 更新即時生效）
#   ./scripts/install-skill.sh --list
# ====================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
SRC="$REPO_ROOT/skills/nine-lima"

MODE="copy"
TARGETS=""
ALL=0

usage() {
  cat <<'EOF'
用法: ./scripts/install-skill.sh [--link] [--target NAME]... [--all] [--list]
  --link            用 symlink 而唔係 copy（開發時推薦）
  --target NAME     opencode | claude | cursor | project-opencode | project-claude | project-cursor
  --all             安裝到全部支援 target（預設只裝已存在父目錄嘅 target）
  --list            印出 target 對應路徑，唔安裝
EOF
  exit 1
}

[ $# -gt 0 ] || ALL=1
while [ $# -gt 0 ]; do
  case "$1" in
    --link) MODE="link"; shift ;;
    --all) ALL=1; shift ;;
    --list) ALL=2; shift ;;
    --target) TARGETS="$TARGETS $2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "❌ 未知選項: $1"; usage ;;
  esac
done

target_path() {
  case "$1" in
    opencode)         echo "$HOME/.config/opencode/skills/nine-lima" ;;
    claude)           echo "$HOME/.claude/skills/nine-lima" ;;
    cursor)           echo "$HOME/.cursor/skills/nine-lima" ;;
    project-opencode) echo "$PWD/.opencode/skills/nine-lima" ;;
    project-claude)   echo "$PWD/.claude/skills/nine-lima" ;;
    project-cursor)   echo "$PWD/.cursor/skills/nine-lima" ;;
    *) echo "" ;;
  esac
}

install_one() {
  local name="$1" dest="$2" parent
  parent="$(dirname "$(dirname "$dest")")"
  mkdir -p "$parent"
  rm -rf "$dest"
  if [ "$MODE" = "link" ]; then
    ln -s "$SRC" "$dest"
    echo "✅ $name → symlink $dest"
  else
    cp -R "$SRC" "$dest"
    echo "✅ $name → copy $dest"
  fi
}

if [ ! -f "$SRC/SKILL.md" ]; then
  echo "❌ 未見 $SRC/SKILL.md"; exit 1
fi

if [ "$ALL" = 2 ]; then
  for t in opencode claude cursor project-opencode project-claude project-cursor; do
    printf '%-18s %s\n' "$t" "$(target_path "$t")"
  done
  exit 0
fi

if [ -n "$TARGETS" ]; then
  for t in $TARGETS; do
    p="$(target_path "$t")"
    [ -n "$p" ] || { echo "❌ 未知 target: $t"; exit 1; }
    install_one "$t" "$p"
  done
  exit 0
fi

# 預設：只裝父目錄已經存在嘅全域 target（唔會無啦啦建立一堆空目錄）
INSTALLED=0
for t in opencode claude cursor; do
  p="$(target_path "$t")"
  root="$(dirname "$(dirname "$p")")"
  if [ -d "$root" ]; then
    install_one "$t" "$p"
    INSTALLED=$((INSTALLED+1))
  fi
done
if [ "$INSTALLED" = 0 ]; then
  echo "ℹ️  未偵測到已存在嘅 agent skill 目錄。用 --target 指定，或 --list 睇路徑。"
fi
echo
echo "提示：重新開 agent session 先會載入新 skill。"
