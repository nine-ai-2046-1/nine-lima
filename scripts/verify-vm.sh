#!/usr/bin/env bash
# ====================================================================
# 驗證 VM：加固邊界 + 工具鏈 + 出站網絡
# 用法: ./scripts/verify-vm.sh <vm-name>
#
# 每個檢查有固定 ID（docs 引用同一個 ID，改名要同步改 docs）。
# 結果：PASS / FAIL / WARN（WARN 唔算失敗，但唔會當 PASS 印）。
# ====================================================================
set -uo pipefail

VM="${1:-}"
if [ -z "$VM" ]; then
  echo "用法: $0 <vm-name>"
  exit 1
fi
export PATH="$HOME/.local/bin:$PATH"

PASS=0; FAIL=0; WARN=0
ok()   { echo "  ✅ PASS [$1]: $2"; PASS=$((PASS+1)); }
bad()  { echo "  ❌ FAIL [$1]: $2"; FAIL=$((FAIL+1)); }
warn() { echo "  ⚠️  WARN [$1]: $2"; WARN=$((WARN+1)); }
run()  { limactl shell "$VM" -- bash -lc "$1" 2>/dev/null; }
cfg()  { grep -E "$1" "$HOME/.lima/$VM/lima.yaml" 2>/dev/null; }

echo "═══ 0. Instance state ═══"
STATE="$(limactl list 2>/dev/null | awk -v n="$VM" '$1==n {print $2, $4}')"
case "$STATE" in
  Running*) ok "V0-state" "instance running ($STATE)" ;;
  *) bad "V0-state" "instance not running: $VM (state: ${STATE:-none})"
     echo; echo "RESULT: $PASS passed, $FAIL failed, $WARN warned"; exit 1 ;;
esac

echo "═══ 1. Config posture (live lima.yaml) ═══"
if [ ! -f "$HOME/.lima/$VM/lima.yaml" ]; then
  bad "V1-live-config" "missing ~/.lima/$VM/lima.yaml"
else
  ok "V1-live-config" "live config present"
fi

# V2: vmType vz + no bridged networks
if [ "$(cfg '^vmType:' | awk '{print $2}')" = "vz" ]; then
  ok "V2-vz-driver" "vmType=vz (no QEMU path)"
else
  bad "V2-vz-driver" "vmType is not vz"
fi
if [ "$(cfg '^networks:' | awk '{print $2}')" = "[]" ]; then
  ok "V3-no-bridge" "networks=[] (NAT only, no bridged interface)"
else
  bad "V3-no-bridge" "networks not empty (bridged network possible)"
fi

# V4: exactly one mount and it is read-only
MOUNT_COUNT="$(awk '/^mounts:/{m=1;next} m&&/^[^ -]/{m=0} m&&/^[[:space:]]*- location:/{c++} END{print c+0}' "$HOME/.lima/$VM/lima.yaml" 2>/dev/null)"
WRITABLE_ON="$(cfg '^[[:space:]]*writable:' | awk '{print $2}' | sort -u | tr '\n' ' ')"
if [ "$MOUNT_COUNT" = "1" ] && [ "$WRITABLE_ON" = "false " ]; then
  ok "V4-readonly-mount" "1 mount, writable=false"
else
  bad "V4-readonly-mount" "mounts=$MOUNT_COUNT writable=[$WRITABLE_ON]（應為 1 個唯讀掛載）"
fi

# V5: host loopback posture
HL="$(cfg '^[[:space:]]*hostLoopback:' | awk '{print $2}')"
case "$HL" in
  false) ok "V5-host-loopback" "hostLoopback=false（guest 掂唔到 Mac 127.0.0.1）" ;;
  true)  warn "V5-host-loopback" "hostLoopback=true（已解鎖：guest 可探測 Mac 所有 loopback 服務）" ;;
  *)     bad "V5-host-loopback" "hostLoopback 未設定（default 可能係 true）" ;;
esac

# V6: SSH hardening
SSH_FLAGS="$(awk '/^ssh:/{s=1;next} s&&/^[^ -]/{s=0} s{print}' "$HOME/.lima/$VM/lima.yaml" 2>/dev/null | tr -d ' ' | tr '\n' ';')"
SSH_OK=1
for kv in "forwardAgent:false" "forwardX11:false" "loadDotSSHPubKeys:false"; do
  case "$SSH_FLAGS" in *"$kv"*) : ;; *) SSH_OK=0 ;; esac
done
if [ "$SSH_OK" = 1 ]; then
  ok "V6-ssh-hardening" "forwardAgent/forwardX11/loadDotSSHPubKeys all false"
else
  bad "V6-ssh-hardening" "SSH 加固設定不齊: $SSH_FLAGS"
fi

# V7: SSH listens on 127.0.0.1 only
PORT="$(cfg '^[[:space:]]*localPort:' | awk '{print $2}')"
if [ -n "${PORT:-}" ] && [ "$PORT" != "0" ] && command -v lsof >/dev/null 2>&1; then
  BIND="$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN 2>/dev/null | awk 'NR>1{print $9}' | sort -u | tr '\n' ' ')"
  case "$BIND" in
    *"127.0.0.1:$PORT"*) ok "V7-ssh-loopback" "SSH 只綁 127.0.0.1:$PORT" ;;
    *) bad "V7-ssh-loopback" "SSH bind=$BIND（應只綁 127.0.0.1）" ;;
  esac
else
  echo "  ⚪ SKIP [V7-ssh-loopback]: localPort=$PORT 或 lsof 不可用"
fi

# V8: containerd disabled
CT="$(awk '/^containerd:/{c=1;next} c&&/^[^ -]/{c=0} c{print}' "$HOME/.lima/$VM/lima.yaml" 2>/dev/null | tr -d ' ' | tr '\n' ';')"
case "$CT" in
  "user:false;system:false;"*) ok "V8-containerd-off" "containerd user/system 都 false" ;;
  *) bad "V8-containerd-off" "containerd 未完全關閉: $CT" ;;
esac

# V9: template provenance (no post-hoc edits by the agent)
META="$HOME/.lima/$VM/.nine-lima-meta"
REPO_SHA="$(shasum -a 256 "$(dirname "$(dirname "$0")")/templates/hardened.yaml" 2>/dev/null | awk '{print $1}')"
INSTALLED="$HOME/.lima/_templates/hardened.yaml"
if [ -f "$META" ] && [ -f "$INSTALLED" ]; then
  META_SHA="$(awk -F= '$1=="installed_template_sha"{print $2}' "$META")"
  LIVE_SHA="$(shasum -a 256 "$INSTALLED" | awk '{print $1}')"
  if [ "$META_SHA" != "$LIVE_SHA" ]; then
    bad "V9-template-provenance" "installed template 喺建立 VM 之後被改過"
  elif [ "$META_SHA" = "$REPO_SHA" ]; then
    ok "V9-template-provenance" "installed template == repo template（sha ${REPO_SHA:0:12}…）"
  elif grep -qx 'mode=optin' "$META"; then
    warn "V9-template-provenance" "installed template 係 --allow-host-loopback 變體（已記錄）"
  else
    bad "V9-template-provenance" "installed template 同 repo 唔一致，且無 opt-in 記錄"
  fi
else
  warn "V9-template-provenance" "缺 $META（非 create-vm.sh 建立？）"
fi

echo "═══ 2. Storage boundary ═══"
if run 'echo probe > ~/.verify-write && cat ~/.verify-write && rm ~/.verify-write' >/dev/null; then
  ok "S1-vm-disk" "VM 可以寫自己虛擬磁碟（隔離 ≠ 壞掉）"
else
  bad "S1-vm-disk" "VM 寫唔到自己磁碟"
fi
SHARED_GUEST="$(run 'ls -d /Users/*/lima-shared 2>/dev/null | head -1')"
if [ -n "$SHARED_GUEST" ]; then
  if run "echo evil > '$SHARED_GUEST/.verify'" >/dev/null 2>&1; then
    bad "S2-shared-ro" "唯讀掛載失效（寫入成功）"
  else
    ok "S2-shared-ro" "寫入 $SHARED_GUEST 被拒（Read-only file system）"
  fi
else
  bad "S2-shared-ro" "guest 內找不到 ~/lima-shared 掛載"
fi
if [ -e "$HOME/lima-shared/.verify" ]; then
  bad "S3-no-evil-file" "Mac 主機出現 evil file！"
  rm -f "$HOME/lima-shared/.verify"
else
  ok "S3-no-evil-file" "Mac 主機無 evil file"
fi

echo "═══ 3. Sensitive host paths invisible ═══"
if run 'test -e ~/.ssh' && [ -n "$(run 'ls -A ~/.ssh 2>/dev/null')" ]; then
  bad "S4-no-ssh-keys" "guest 見到 ~/.ssh（唔應該）"
else
  ok "S4-no-ssh-keys" "guest 無 ~/.ssh key"
fi
MAC_HOME_VISIBLE="$(run 'ls -d /Users/* 2>/dev/null | grep -v "/lima-shared$" | head -3')"
if [ -z "$MAC_HOME_VISIBLE" ]; then
  ok "S5-host-home-hidden" "Mac home 未掛載（guest 只見到 lima-shared）"
else
  bad "S5-host-home-hidden" "guest 見到唔應該見嘅 host 路徑: $MAC_HOME_VISIBLE"
fi

echo "═══ 4. Outbound network ═══"
code="$(run 'curl -s -o /dev/null -w "%{http_code}" --max-time 15 https://registry.npmjs.org/')"
if [ "$code" = "200" ]; then
  ok "N1-outbound-https" "HTTPS 出站正常（npm registry 200）"
else
  bad "N1-outbound-https" "出站失敗（http_code=${code:-none}）"
fi
if run 'getent hosts registry.npmjs.org >/dev/null 2>&1 || nslookup registry.npmjs.org >/dev/null 2>&1'; then
  ok "N2-dns" "DNS 解析正常"
else
  warn "N2-dns" "DNS 解析檢查做唔到（工具缺失？）"
fi

echo "═══ 5. Toolchain ═══"
check_cmd() {
  local v; v="$(run "$2")"
  if [ -n "$v" ]; then ok "$1" "$v"; else bad "$1" "missing (cmd: $2)"; fi
}
check_cmd "T1-node"     'node -v'
check_cmd "T2-npm"      'npm -v'
check_cmd "T3-npx"      'npx -v'
check_cmd "T4-python3"  'python3 --version'
check_cmd "T5-pip3"     'python3 -m pip --version | cut -d, -f1'
check_cmd "T6-opencode" 'opencode --version'
check_cmd "T7-edge-tts" 'edge-tts --version'
check_cmd "T8-git"      'git --version'

echo "═══ 6. Agent assets ═══"
if run 'test -f ~/.config/opencode/skills/free-tts/SKILL.md'; then
  if run 'opencode debug skill' | grep -q '"name": "free-tts"'; then
    ok "A1-free-tts-skill" "free-tts skill 已安裝且被 opencode 偵測到"
  else
    bad "A1-free-tts-skill" "skill 檔案存在但 opencode 偵測唔到"
  fi
else
  echo "  ⚪ SKIP [A1-free-tts-skill]: 未安裝（--skip-tts-skill？）"
fi

echo
echo "════════════════════════════════"
echo "RESULT: $PASS passed, $FAIL failed, $WARN warned"
echo "════════════════════════════════"
[ "$FAIL" -eq 0 ]
