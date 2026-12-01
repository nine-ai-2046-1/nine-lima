#!/usr/bin/env bash
# ====================================================================
# 驗證 VM：工具鏈 + 出站網絡 + 加固存儲邊界
# 用法: ./scripts/verify-vm.sh <vm-name>
# ====================================================================
set -uo pipefail

VM="${1:-}"
if [ -z "$VM" ]; then
  echo "用法: $0 <vm-name>"
  exit 1
fi
export PATH="$HOME/.local/bin:$PATH"

PASS=0; FAIL=0
ok()  { echo "  ✅ PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  ❌ FAIL: $1"; FAIL=$((FAIL+1)); }
run() { limactl shell "$VM" -- bash -lc "$1" 2>/dev/null; }

echo "═══ 0. Instance state ═══"
STATE="$(limactl list | awk -v n="$VM" '$1==n {print $2, $4}')"
case "$STATE" in
  Running*) ok "instance running ($STATE)" ;;
  *) bad "instance not running: $VM (state: ${STATE:-none})"
     echo; echo "RESULT: $PASS passed, $FAIL failed"; exit 1 ;;
esac

echo "═══ 1. Toolchain ═══"
check_cmd() {
  local v; v="$(run "$2")"
  if [ -n "$v" ]; then ok "$1: $v"; else bad "$1 missing (cmd: $2)"; fi
}
check_cmd node     'node -v'
check_cmd npm      'npm -v'
check_cmd npx      'npx -v'
check_cmd python3  'python3 --version'
check_cmd pip3     'python3 -m pip --version | cut -d, -f1'
check_cmd opencode 'opencode --version'
check_cmd edge-tts 'edge-tts --version'
check_cmd git      'git --version'

echo "═══ 2. free-tts skill ═══"
if run 'test -f ~/.config/opencode/skills/free-tts/SKILL.md'; then
  # v1 opencode 有 debug skill 可以直接列出；v2 (@opencode/cli) 冇呢個子命令
  # （會印 help），所以 fallback 到驗證檔案 + frontmatter 有效性
  _out="$(run 'opencode debug skill' 2>/dev/null || true)"
  if printf '%s' "$_out" | grep -q '"name": "free-tts"'; then
    ok "skill installed & detected by opencode (debug skill)"
  elif printf '%s' "$_out" | grep -q '"name"'; then
    bad "skill file exists but NOT detected by opencode"
  elif run 'grep -q "^name: free-tts" ~/.config/opencode/skills/free-tts/SKILL.md && grep -q "^description:" ~/.config/opencode/skills/free-tts/SKILL.md'; then
    ok "skill deployed with valid frontmatter (opencode v2: loads at session start)"
  else
    bad "skill file exists but frontmatter invalid (會被過濾)"
  fi
else
  echo "  ⚪ SKIP: free-tts skill 未安裝（係咪用了 --skip-tts-skill？）"
fi

echo "═══ 3. Outbound network ═══"
code="$(run 'curl -s -o /dev/null -w "%{http_code}" --max-time 15 https://registry.npmjs.org/')"
if [ "$code" = "200" ]; then
  ok "HTTPS outbound (npm registry 200)"
else
  bad "outbound failed (http_code=${code:-none})"
fi
proxy="$(run 'echo $http_proxy')"
mode="$(run 'cat /etc/nine-lima/mode 2>/dev/null' || true)"
case "$mode" in
  proxy)
    if [ -n "$proxy" ]; then
      ok "proxy mode ($proxy)"
    else
      bad "proxy mode but http_proxy is empty"
    fi
    if run 'test -f /etc/apt/apt.conf.d/99nine-lima-proxy && test -f /var/lib/nine-lima/proxy-ready'; then
      ok "apt proxy config and proxy-ready marker are present"
    else
      bad "proxy mode is missing apt proxy config or the ready marker"
    fi
    ;;
  direct)
    if [ -z "$proxy" ]; then
      ok "direct mode (no proxy env)"
    else
      bad "direct mode but http_proxy is set ($proxy)"
    fi
    ;;
  *)
    if [ -n "$proxy" ]; then
      echo "  ℹ️  proxy env: $proxy (no nine-lima mode file)"
    else
      echo "  ℹ️  proxy env: (none — direct outbound)"
    fi
    ;;
esac

echo "═══ 4. Storage isolation ═══"
if run 'echo probe > ~/.verify-write && cat ~/.verify-write && rm ~/.verify-write' >/dev/null; then
  ok "VM can write its own disk (isolation != broken)"
else
  bad "VM cannot write its own disk"
fi
if run "echo evil > '$HOME/lima-shared/.verify'" >/dev/null 2>&1; then
  bad "read-only mount NOT enforced (write succeeded)"
else
  ok "write to ~/lima-shared blocked (Read-only file system)"
fi
if [ -e "$HOME/lima-shared/.verify" ]; then
  bad "evil file appeared on Mac host!"
  rm -f "$HOME/lima-shared/.verify"
else
  ok "no evil file on Mac host"
fi

echo "═══ 5. Network posture ═══"
HL="$(grep -E '^[[:space:]]*hostLoopback:' "$HOME/.lima/$VM/lima.yaml" 2>/dev/null | awk '{print $2}')"
case "$HL" in
  true)  echo "  ℹ️  hostLoopback: true（平台未能關掉。proxy 模式要靠 guest egress firewall 封住其餘出口）" ;;
  false) echo "  ℹ️  hostLoopback: false（guest 經 host.lima.internal 碰唔到 host loopback）" ;;
  *)     echo "  ℹ️  hostLoopback: 未設定" ;;
esac

echo
echo "════════════════════════════════"
echo "RESULT: $PASS passed, $FAIL failed"
echo "════════════════════════════════"
[ "$FAIL" -eq 0 ]
