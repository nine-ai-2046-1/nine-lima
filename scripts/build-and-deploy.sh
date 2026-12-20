#!/usr/bin/env bash
# ====================================================================
# build-and-deploy — 部署最新 scripts / template / guides / skills 到使用位置
# 用法: build-and-deploy.sh [--check]
#   --check  dry-run：只顯示會改咩，唔寫任何嘢
#
# Phase 1: mirror repo → ~/.local/share/lima-cli（部署家）
# Phase 2: deploy → live locations（~/.local/bin、~/.lima/_templates、
#          ~/lima-shared、opencode/cursor/copilot/agents skills）
# Phase 3: 驗證
# ====================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SRC_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SHARE="$HOME/.local/share/lima-cli"
DRY=0
[ "${1:-}" = "--check" ] && DRY=1

[ -d "$SRC_ROOT/templates" ] || { echo "❌ 唔見 templates/ 喺 $SRC_ROOT"; exit 1; }

INSTALLED=0
UPTODATE=0

# --- atomic put（tmp+mv，避免覆蓋緊執行中嘅 script）---
put() { # src dst [mode]
  local src="$1" dst="$2" mode="${3:-}"
  if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
    UPTODATE=$((UPTODATE+1))
    return 0
  fi
  if [ "$DRY" = 1 ]; then
    echo "  [更新] $dst"
    INSTALLED=$((INSTALLED+1))
    return 0
  fi
  mkdir -p "$(dirname "$dst")"
  local tmp
  tmp="$(mktemp "$dst.tmp.XXXXXX")"
  cp "$src" "$tmp"
  [ -n "$mode" ] && chmod "$mode" "$tmp"
  mv -f "$tmp" "$dst"
  echo "  ✅ $dst"
  INSTALLED=$((INSTALLED+1))
}

put_gen() { # dst <generator stdin 由 function 提供> — 用法: put_gen dst gen_cmd...
  local dst="$1"; shift
  local tmp
  tmp="$(mktemp)"
  "$@" > "$tmp"
  if [ -f "$dst" ] && cmp -s "$tmp" "$dst"; then
    rm -f "$tmp"
    UPTODATE=$((UPTODATE+1))
    return 0
  fi
  if [ "$DRY" = 1 ]; then
    echo "  [更新] $dst"
    rm -f "$tmp"
    INSTALLED=$((INSTALLED+1))
    return 0
  fi
  mkdir -p "$(dirname "$dst")"
  mv -f "$tmp" "$dst"
  echo "  ✅ $dst"
  INSTALLED=$((INSTALLED+1))
}

mirror_dir() { # flat dir: bin scripts templates
  local d="$1" f
  [ -d "$SRC_ROOT/$d" ] || return 0
  for f in "$SRC_ROOT/$d"/*; do
    [ -f "$f" ] || continue
    local mode=""
    [ -x "$f" ] && mode=755
    put "$f" "$SHARE/$d/$(basename "$f")" "$mode"
  done
}

mirror_tree() { # recursive: agents guides
  local d="$1" f rel
  [ -d "$SRC_ROOT/$d" ] || return 0
  while IFS= read -r f; do
    rel="${f#"$SRC_ROOT/$d"/}"
    local mode=""
    [ -x "$f" ] && mode=755
    put "$f" "$SHARE/$d/$rel" "$mode"
  done < <(find "$SRC_ROOT/$d" -type f)
}

gen_copilot_prompt() {
  printf -- '---\ndescription: Create and manage hardened Lima VMs with lima-cli (nine-lima one-shot bootstrap)\n---\n\n'
  # 剝走 SKILL.md 自己嘅 frontmatter，只留 body
  awk 'f==0 && /^---[[:space:]]*$/{f=1; next} f==1 && /^---[[:space:]]*$/{f=2; next} f!=1{print}' \
    "$SKILL_SRC"
}

echo "═══ Phase 1: mirror → $SHARE ═══"
if [ "$SRC_ROOT" != "$SHARE" ]; then
  for d in bin scripts templates; do mirror_dir "$d"; done
  for d in agents guides; do mirror_tree "$d"; done
else
  echo "  (由部署家執行 — 跳過 mirror)"
fi

echo "═══ Phase 2: deploy → live locations ═══"

# 2.1 CLI. NIN-393: this copy is the limactl front door. Do not install or
# replace ~/.local/bin/lima or ~/.local/lima-*/bin/lima (official Lima).
put "$SRC_ROOT/bin/lima-cli" "$HOME/.local/bin/lima-cli" 755

# 2.2 模板（有改動先備份現有；templates/hardened.yaml 現已無占位符，可直接部署及驗證）
TPL_DST="$HOME/.lima/_templates/hardened.yaml"
TPL_SRC="$SRC_ROOT/templates/hardened.yaml"
if [ -f "$TPL_DST" ] && ! cmp -s "$TPL_SRC" "$TPL_DST"; then
  if [ "$DRY" = 1 ]; then
    echo "  [更新+備份] $TPL_DST"
  else
    BAK="$TPL_DST.bak.$(date +%Y%m%d%H%M%S)"
    cp "$TPL_DST" "$BAK"
    echo "  📦 舊模板已備份: $BAK"
  fi
fi
put "$TPL_SRC" "$TPL_DST"

# 2.3 guides → ~/lima-shared/nine-lima/guides（Mac 同 VM 都可見，VM 內唯讀）
if [ -d "$SRC_ROOT/guides" ]; then
  for f in "$SRC_ROOT/guides"/*; do
    [ -f "$f" ] || continue
    put "$f" "$HOME/lima-shared/nine-lima/guides/$(basename "$f")"
  done
fi

# 2.4 skills → 各 agent
SKILL_SRC="$SRC_ROOT/agents/lima-cli/SKILL.md"
if [ -f "$SKILL_SRC" ]; then
  put "$SKILL_SRC" "$HOME/.config/opencode/skills/lima-cli/SKILL.md"
  put "$SKILL_SRC" "$HOME/.cursor/skills/lima-cli/SKILL.md"
  put "$SKILL_SRC" "$HOME/.agents/skills/lima-cli/SKILL.md"
  put "$SKILL_SRC" "$HOME/.claude/skills/lima-cli/SKILL.md"
  # NIN-783: machine contract travels with the skill
  CONTRACT_SRC="$SRC_ROOT/agents/lima-cli/contract.json"
  if [ -f "$CONTRACT_SRC" ]; then
    put "$CONTRACT_SRC" "$HOME/.config/opencode/skills/lima-cli/contract.json"
    put "$CONTRACT_SRC" "$HOME/.cursor/skills/lima-cli/contract.json"
    put "$CONTRACT_SRC" "$HOME/.agents/skills/lima-cli/contract.json"
    put "$CONTRACT_SRC" "$HOME/.claude/skills/lima-cli/contract.json"
  fi
  # OpenCode command（令 /lima-cli 出現喺 web/TUI 嘅 / 選單）
  if [ -f "$SRC_ROOT/agents/lima-cli/opencode-command.md" ]; then
    put "$SRC_ROOT/agents/lima-cli/opencode-command.md" "$HOME/.config/opencode/command/lima-cli.md"
  fi
  # Copilot in VSCode：prompt file（filename = slash 名 /lima-cli）
  put_gen "$HOME/Library/Application Support/Code/User/prompts/lima-cli.prompt.md" gen_copilot_prompt
  if [ -d "$HOME/Library/Application Support/Code - Insiders" ]; then
    put_gen "$HOME/Library/Application Support/Code - Insiders/User/prompts/lima-cli.prompt.md" gen_copilot_prompt
  fi
else
  echo "  ⚠️  $SKILL_SRC 唔存在，跳過 skill 部署"
fi

# 2.5 Rust orchestration layer (NIN-783 batch 1). Deployed as lima-cli-rs;
# the bash front door (bin/lima-cli) delegates new v2 verbs to it and keeps
# existing verb semantics. No cargo = warn + skip, never fail the deploy.
if [ -f "$SRC_ROOT/crates/lima-cli/Cargo.toml" ]; then
  if command -v cargo >/dev/null 2>&1; then
    if [ "$DRY" = 1 ]; then
      echo "  [更新] $HOME/.local/bin/lima-cli-rs (cargo build --release)"
      INSTALLED=$((INSTALLED+1))
    elif cargo build --release --manifest-path "$SRC_ROOT/crates/lima-cli/Cargo.toml" >/dev/null 2>&1; then
      put "$SRC_ROOT/crates/lima-cli/target/release/lima-cli" "$SHARE/bin/lima-cli-rs" 755
      put "$SRC_ROOT/crates/lima-cli/target/release/lima-cli" "$HOME/.local/bin/lima-cli-rs" 755
    else
      echo "  ⚠️  cargo build 失敗，lima-cli-rs 未更新（v2 verb 會報未部署）"
    fi
  else
    echo "  ⚠️  cargo 未安裝，跳過 lima-cli-rs（v2 verb 需 Rust toolchain 先部署到）"
  fi
fi

echo "═══ Phase 3: 驗證 ═══"
export PATH="$HOME/.local/bin:$PATH"
CHECKS_OK=1
if [ -x "$HOME/.local/bin/lima-cli" ]; then
  echo "  ✅ lima-cli → $("$HOME/.local/bin/lima-cli" version | head -1)"
elif [ "$DRY" = 1 ]; then
  echo "  ℹ️  ~/.local/bin/lima-cli 未安裝（deploy 時會裝）"
else
  echo "  ❌ ~/.local/bin/lima-cli 唔存在"
  CHECKS_OK=0
fi
if [ -f "$TPL_DST" ]; then
  echo "  ✅ template → $TPL_DST"
elif [ "$DRY" = 1 ]; then
  echo "  ℹ️  template 未安裝（deploy 時會裝）"
else
  echo "  ❌ template 唔存在"
  CHECKS_OK=0
fi
if command -v opencode >/dev/null 2>&1; then
  if opencode debug skill 2>/dev/null | grep -q '"name": "lima-cli"'; then
    echo "  ✅ opencode 偵測到 lima-cli skill（/lima-cli 可用）"
  elif [ -f "$HOME/.config/opencode/skills/lima-cli/SKILL.md" ]; then
    # 新版 opencode (v2.x) 冇 debug skill 子命令 — 驗證檔案位置即可
    echo "  ✅ opencode skill 檔案已部署（session 啟動時偵測，/lima-cli 可用）"
  elif [ "$DRY" = 1 ]; then
    echo "  ℹ️  opencode skill 未部署（deploy 後生效）"
  else
    echo "  ⚠️  opencode skill 檔案缺失 — 檢查 ~/.config/opencode/skills/lima-cli/"
  fi
else
  echo "  ⚪ opencode 未安裝，跳過 skill 偵測"
fi
[ -f "$HOME/.cursor/skills/lima-cli/SKILL.md" ] && echo "  ✅ cursor skill → ~/.cursor/skills/lima-cli/"
[ -f "$HOME/Library/Application Support/Code/User/prompts/lima-cli.prompt.md" ] && echo "  ✅ copilot prompt → VSCode User/prompts/（/lima-cli）"

echo
echo "════════════════════════════════"
if [ "$DRY" = 1 ]; then
  echo "DRY RUN: $INSTALLED 個檔案會更新, $UPTODATE 個已最新"
else
  echo "部署完成: $INSTALLED 個檔案更新, $UPTODATE 個已最新"
fi
echo "════════════════════════════════"
case ":$PATH:" in
  *":$HOME/.local/bin:"*) : ;;
  *) echo "⚠️  ~/.local/bin 唔喺 PATH: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
esac
[ "$CHECKS_OK" = 1 ]
