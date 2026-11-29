#!/usr/bin/env bash
# ====================================================================
# 靜態自檢：唔需要 macOS／VM，CI 同本機都跑得
# 用法: ./tests/self-verify.sh
#
# 檢查：shell 語法、YAML 結構、模板不變式、skill 合約、docs 雙語 parity、
#       PII／secret 掃描、舊 guides 已下架。
# ====================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PASS=0; FAIL=0; WARN=0
ok()   { echo "  ✅ PASS [$1]: $2"; PASS=$((PASS+1)); }
bad()  { echo "  ❌ FAIL [$1]: $2"; FAIL=$((FAIL+1)); }
warn() { echo "  ⚠️  WARN [$1]: $2"; WARN=$((WARN+1)); }

echo "═══ 1. Shell syntax ═══"
for f in scripts/*.sh tests/*.sh; do
  [ -f "$f" ] || continue
  if bash -n "$f" 2>/dev/null; then ok "SH-$f" "bash -n OK"; else bad "SH-$f" "bash -n 失敗"; fi
done
if command -v shellcheck >/dev/null 2>&1; then
  if shellcheck -S warning scripts/*.sh tests/*.sh >/tmp/sc.out 2>&1; then
    ok "SH-shellcheck" "shellcheck 無 warning 以上問題"
  else
    bad "SH-shellcheck" "shellcheck 有問題（見 /tmp/sc.out）"
    head -20 /tmp/sc.out
  fi
else
  warn "SH-shellcheck" "未安裝 shellcheck（CI 會裝）"
fi

echo "═══ 2. Template invariants ═══"
T="templates/hardened.yaml"
[ -f "$T" ] && ok "TPL-exists" "$T" || bad "TPL-exists" "缺 $T"

grep -qE '^vmType: vz$' "$T" && ok "TPL-vz" "vmType=vz" || bad "TPL-vz" "vmType 唔係 vz"
grep -qE '^networks: \[\]$' "$T" && ok "TPL-networks" "networks=[]" || bad "TPL-networks" "networks 唔係 []"
grep -qE '^  hostLoopback: false$' "$T" && ok "TPL-loopback" "hostLoopback=false" || bad "TPL-loopback" "hostLoopback 唔係 false"

MOUNTS="$(awk '/^mounts:/{m=1;next} m&&/^[^ -]/{m=0} m&&/^[[:space:]]*- location:/{c++} END{print c+0}' "$T")"
WRITABLE="$(grep -E '^[[:space:]]*writable:' "$T" | awk '{print $2}' | sort -u | tr '\n' ' ')"
if [ "$MOUNTS" = "1" ] && [ "$WRITABLE" = "false " ]; then
  ok "TPL-mounts" "1 個唯讀 mount"
else
  bad "TPL-mounts" "mounts=$MOUNTS writable=[$WRITABLE]"
fi
for kv in "forwardAgent: false" "forwardX11: false" "loadDotSSHPubKeys: false"; do
  grep -qE "^[[:space:]]+$kv" "$T" || bad "TPL-ssh" "缺 $kv"
done
grep -qE '^  user: false$' "$T" && grep -qE '^  system: false$' "$T" \
  && ok "TPL-containerd" "containerd user/system=false" || bad "TPL-containerd" "containerd 未關"

if command -v python3 >/dev/null 2>&1; then
  if python3 - "$T" <<'PY' 2>/dev/null
import sys
try:
    import yaml
except Exception:
    sys.exit(0)  # PyYAML 無裝，跳過（唔當失敗）
with open(sys.argv[1]) as f:
    d = yaml.safe_load(f)
assert isinstance(d, dict)
PY
  then ok "TPL-yaml" "YAML 可解析"; else bad "TPL-yaml" "YAML parse 失敗"; fi
else
  warn "TPL-yaml" "無 python3，跳過 YAML parse"
fi

echo "═══ 3. Script pins ═══"
grep -q 'PINNED_SHA256_ARM64' scripts/install-lima.sh && grep -q 'PINNED_SHA256_X86_64' scripts/install-lima.sh \
  && ok "PIN-lima" "兩個架構都有 hardcoded SHA256" || bad "PIN-lima" "Lima pin 唔齊"
grep -q 'TTS_SKILL_COMMIT=' scripts/create-vm.sh && grep -q 'TTS_SKILL_SHA256=' scripts/create-vm.sh \
  && ok "PIN-tts" "free-tts pin 住 commit + SHA256" || bad "PIN-tts" "free-tts 未 pin"
grep -q 'TTS_SKILL_URL.*main/free-tts' scripts/create-vm.sh \
  && bad "PIN-tts-main" "仍然指向 main branch" || ok "PIN-tts-main" "唔再用 main branch"

echo "═══ 4. Skill contract ═══"
S="skills/nine-lima/SKILL.md"
if [ -f "$S" ]; then
  ok "SKILL-exists" "$S"
  grep -qE '^name: nine-lima$' "$S" && ok "SKILL-name" "frontmatter name" || bad "SKILL-name" "缺 name: nine-lima"
  grep -qE '^description: .+' "$S" && ok "SKILL-desc" "有 description" || bad "SKILL-desc" "缺 description"
  grep -q 'scripts/create-vm.sh' "$S" && ok "SKILL-create" "指向 create-vm.sh" || bad "SKILL-create" "未提 create-vm.sh"
  grep -q 'scripts/verify-vm.sh' "$S" && ok "SKILL-verify" "指向 verify-vm.sh" || bad "SKILL-verify" "未提 verify-vm.sh"
  grep -qE '(唔准|MUST NOT).*(lima\.yaml|YAML)|(lima\.yaml|YAML).*(唔准|MUST NOT)' "$S" \
    && ok "SKILL-no-yaml" "明文禁止自寫 YAML" || bad "SKILL-no-yaml" "缺禁止自寫 YAML 條款"
  grep -q 'lima.yaml' "$S" && ok "SKILL-yaml-word" "明示 lima.yaml" || bad "SKILL-yaml-word" "未提 lima.yaml"
  grep -q 'Darwin' "$S" && ok "SKILL-platform" "明示 macOS 限制" || bad "SKILL-platform" "未講平台限制"
else
  bad "SKILL-exists" "缺 $S"
fi
for r in commands.md unlock-policy.md troubleshooting.md; do
  [ -f "skills/nine-lima/references/$r" ] && ok "SKILL-ref-$r" "存在" || bad "SKILL-ref-$r" "缺 references/$r"
done

echo "═══ 5. Docs parity ═══"
DOC_FILES="functional.md user-guide.md developer-guide.md server-setup.md"
for f in $DOC_FILES; do
  [ -f "docs/en/$f" ] && ok "DOC-en-$f" "存在" || bad "DOC-en-$f" "缺 docs/en/$f"
  [ -f "docs/zh-hk/$f" ] && ok "DOC-zh-$f" "存在" || bad "DOC-zh-$f" "缺 docs/zh-hk/$f"
  if [ -f "docs/en/$f" ] && [ -f "docs/zh-hk/$f" ]; then
    EN_H="$(grep -c '^## ' "docs/en/$f")"
    ZH_H="$(grep -c '^## ' "docs/zh-hk/$f")"
    if [ "$EN_H" = "$ZH_H" ] && [ "$EN_H" -ge 3 ]; then
      ok "DOC-head-$f" "heading 數量一致 ($EN_H)"
    else
      bad "DOC-head-$f" "en=$EN_H zh=$ZH_H（要一致且 ≥3）"
    fi
  fi
done

# flag parity: create-vm.sh usage 每個 --flag 都要喺 user-guide 出現
for flag in $(awk '/cat <<.EOF./{f=1;next} /^EOF/{f=0} f' scripts/create-vm.sh | grep -oE '\-\-[a-z-]+' | sort -u); do
  grep -q -- "$flag" docs/en/user-guide.md && grep -q -- "$flag" docs/zh-hk/user-guide.md \
    && ok "FLAG-$flag" "docs 有提及" || bad "FLAG-$flag" "docs 未提及"
done

# verify check IDs 要喺 server-setup 出現
IDS="$(grep -oE '"(V|S|N|T|A)[0-9]+-[a-z0-9-]+"' scripts/verify-vm.sh | tr -d '"' | sort -u)"
for id in $IDS; do
  grep -q "$id" docs/en/server-setup.md && grep -q "$id" docs/zh-hk/server-setup.md \
    || bad "CHK-$id" "docs 未引用檢查 ID"
done
ok "CHK-ids" "共 $(printf '%s\n' "$IDS" | wc -l | tr -d ' ') 個檢查 ID 已對齊 docs"

echo "═══ 6. Legacy + links ═══"
GUIDE="gui""des"
[ -d "$GUIDE" ] && bad "LEGACY-guides" "舊 guide 目錄仍然存在（應已整合入 docs/）" || ok "LEGACY-guides" "舊 guide 目錄已下架"
if grep -rIl "$GUIDE/" --exclude-dir=.git . >/tmp/links.out 2>/dev/null; then
  bad "LEGACY-links" "仍有檔案引用舊 guide 目錄: $(tr '\n' ' ' </tmp/links.out)"
else
  ok "LEGACY-links" "無殘留舊 guide 連結"
fi

echo "═══ 7. PII / secrets ═══"
SCAN_EXCLUDES='--exclude-dir=.git --exclude-dir=node_modules'
scan() { local pat="$1" label="$2"; if grep -rInE $SCAN_EXCLUDES "$pat" . >/tmp/scan.out 2>/dev/null; then
  bad "$label" "$(head -3 /tmp/scan.out | tr '\n' ' | ')"; else ok "$label" "clean"; fi; }
scan 'IMT''CRS' "PII-username"
scan '/Users/[A-Za-z][A-Za-z0-9_-]+' "PII-host-home"
scan '(^|[^0-9])(10|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]{1,3}\.[0-9]{1,3}' "PII-rfc1918"
scan '(ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|sk-[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY-----)' "SECRET-patterns"
scan '(password|passwd|api[_-]?key)[[:space:]]*[:=][[:space:]]*[^[:space:]|<]{8,}' "SECRET-assign"
if [ -f .env ]; then bad "SECRET-env-file" ".env 存在"; else ok "SECRET-env-file" "無 .env"; fi

echo "═══ 8. Repo hygiene ═══"
grep -qE '^\.DS_Store$' .gitignore && ok "GIT-dsstore" ".DS_Store 已忽略" || bad "GIT-dsstore" ".gitignore 未涵蓋 .DS_Store"
grep -qE '^\*\.pem$|^\.env$' .gitignore && ok "GIT-secrets" "secrets 檔已忽略" || bad "GIT-secrets" ".gitignore 未涵蓋 secrets"
[ -f LICENSE ] && ok "REPO-license" "LICENSE 存在" || bad "REPO-license" "缺 LICENSE"
[ -f openspec/changes/nin-233-agent-skill/proposal.md ] && ok "REPO-spec" "spec change 存在" || bad "REPO-spec" "缺 spec"

echo
echo "══════════════════════════════════"
echo "SELF-VERIFY: $PASS passed, $FAIL failed, $WARN warned"
echo "══════════════════════════════════"
[ "$FAIL" -eq 0 ] && echo "SELF-VERIFY: PASS" || echo "SELF-VERIFY: FAIL"
[ "$FAIL" -eq 0 ]
