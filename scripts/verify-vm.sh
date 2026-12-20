#!/usr/bin/env bash
# ====================================================================
# 驗證 VM：工具鏈 + 出站網絡 + 加固存儲邊界
# 用法: ./scripts/verify-vm.sh <vm-name>
# ====================================================================
set -uo pipefail

VM="${1:-}"
if [ -z "$VM" ]; then
  echo "用法: $0 <vm-name> [--freshness-only|--pre-finalize|--compromise-test]"
  exit 1
fi
shift
FRESHNESS_ONLY=0; PRE_FINALIZE=0; COMPROMISE_TEST=0
case "${1:-}" in
  "") ;;
  --freshness-only) FRESHNESS_ONLY=1; shift ;;
  --pre-finalize) PRE_FINALIZE=1; shift ;;
  --compromise-test) COMPROMISE_TEST=1; shift ;;
  *) echo "ERROR: unknown option: $1" >&2; echo "用法: $0 <vm-name> [--freshness-only|--pre-finalize|--compromise-test]" >&2; exit 2 ;;
esac
if [ "$#" -ne 0 ]; then
  echo "ERROR: unexpected argument: $1" >&2
  exit 2
fi
export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "$COMPROMISE_TEST" -eq 1 ]; then
  exec bash "$SCRIPT_DIR/run-compromise-test.sh" "$VM"
fi

PASS=0; FAIL=0
ok()  { echo "  ✅ PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  ❌ FAIL: $1"; FAIL=$((FAIL+1)); }
run() { limactl shell "$VM" -- bash -lc "$1" 2>/dev/null; }
# NIN-530: presence marker on the read-only lima-shared mount (per-VM) waives
# OpenCode checks explicitly instead of letting them fail like a broken build.
# NIN-780: toolchain profile marker (per-VM value file, same mount/keying as
# --skip). Missing marker = standard (pre-NIN-780 VM); an invalid value is a
# hard failure below, never silently treated as minimal.
PROFILE="$(run 'd="$(awk '\''$3 == "virtiofs" && $2 ~ /lima-shared/ { print $2; exit }'\'' /etc/fstab 2>/dev/null)"; h="$(hostname)"; case "$h" in lima-*) h="${h#lima-}" ;; esac; if [ -n "$d" ] && [ -f "$d/.instances/$h.profile" ]; then head -1 "$d/.instances/$h.profile" | tr -d "[:space:]"; else echo standard; fi')"
SKIP_OPENCODE="$(run 'd="$(awk '\''$3 == "virtiofs" && $2 ~ /lima-shared/ { print $2; exit }'\'' /etc/fstab 2>/dev/null)"; h="$(hostname)"; case "$h" in lima-*) h="${h#lima-}" ;; esac; if [ -n "$d" ] && [ -f "$d/.instances/$h.skip-opencode" ]; then echo yes; else echo no; fi')"

case "$PROFILE" in
  minimal|standard|full) ;;
  *) echo "ERROR: invalid toolchain profile marker value: '$PROFILE' (expected minimal|standard|full)" >&2; exit 2 ;;
esac
echo "toolchain profile: $PROFILE"

echo "═══ 0. Instance state ═══"
STATE="$(limactl list | awk -v n="$VM" '$1==n {print $2, $4}')"
case "$STATE" in
  Running*) ok "instance running ($STATE)" ;;
  *) bad "instance not running: $VM (state: ${STATE:-none})"
     echo; echo "RESULT: $PASS passed, $FAIL failed"; exit 1 ;;
esac

# NIN-781: provision evidence must state mode/epoch explicitly (no silent
# skip). Independent of fast/full: verify itself is never skipped.
if run 'grep -q "^fast_start=" /var/lib/nine-lima/evidence/provision.txt && grep -q "^epoch=" /var/lib/nine-lima/evidence/provision.txt && grep -q "^built_at=" /var/lib/nine-lima/evidence/provision.txt && grep "^fast_start=" /var/lib/nine-lima/evidence/provision.txt' >/dev/null; then
  ok "provision evidence records fast_start mode/reason/epoch (NIN-781)"
else
  bad "provision evidence missing fast_start/epoch/built_at (NIN-781)"
fi

check_cmd() {
  local v; v="$(run "$2")"
  if [ -n "$v" ]; then ok "$1: $v"; else bad "$1 missing (cmd: $2)"; fi
}

evidence_dir=/var/lib/nine-lima/evidence
if run "test -r $evidence_dir/manifest.sha256 && cd $evidence_dir && sha256sum -c manifest.sha256 >/dev/null && echo evidence-hash-valid" >/dev/null; then
  ok "root-written evidence manifest hashes verify"
else
  bad "root-written evidence manifest missing, unreadable, or invalid"
fi
if run "test \"\$(stat -c %U:%a $evidence_dir)\" = root:555 && test \"\$(stat -c %U:%a /var/lib/nine-lima)\" = root:755 && ! find $evidence_dir -maxdepth 1 -type f -perm /022 -print -quit | grep -q . && echo root-owned-read-only" >/dev/null; then
  ok "evidence directory/files are root-owned and read-only"
else
  bad "evidence ownership or write permissions are unsafe"
fi
if run 'os_expected="$(sed -n "s/^os_release_sha256=//p" /var/lib/nine-lima/evidence/policy.txt)"; os_actual="$(sha256sum /etc/os-release | awk "{print \$1}")"; test -n "$os_expected" && test "$os_expected" = "$os_actual" && echo os-release-current' >/dev/null; then
  ok "evidence belongs to the current OS release"
else
  bad "evidence OS release hash does not match /etc/os-release"
fi
if run 'pre_user="$(sed -n "s/^runtime_user=//p" /var/lib/nine-lima/evidence/pre-finalizer.txt)"; actual_user="$(id -un)"; test -n "$pre_user" && test "$pre_user" != "root" && test "$pre_user" = "$actual_user" && echo pre-user-match' >/dev/null; then
  ok "pre-finalizer evidence runtime_user matches active shell user"
else
  bad "pre-finalizer evidence runtime_user missing or does not match active shell user"
fi

if [ "$PRE_FINALIZE" = 1 ]; then
  if run 'test ! -e /var/lib/nine-lima/runtime-finalized && echo not-finalized' >/dev/null; then
    ok "pre-finalize verification: finalizer not run yet"
  else
    bad "pre-finalize verification was attempted on a finalized VM"
  fi
else
  echo "═══ 0a. Runtime privilege boundary ═══"
  if run 'test "$(stat -c %U:%a /var/lib/nine-lima/runtime-finalized)" = root:444 && grep -qx "status=finalized" /var/lib/nine-lima/runtime-finalized && echo finalized' >/dev/null; then
    ok "runtime finalization evidence is present (root-owned mode 0444)"
  else
    bad "runtime finalization missing — legacy/unfinalized VM; recreate it"
  fi
  if run 'final_user="$(sed -n "s/^runtime_user=//p" /var/lib/nine-lima/runtime-finalized)"; actual_user="$(id -un)"; test -n "$final_user" && test "$final_user" != "root" && test "$final_user" = "$actual_user" && echo finalized-user-match' >/dev/null; then
    ok "finalization evidence runtime_user matches active shell user"
  else
    bad "finalization evidence runtime_user missing or does not match active shell user"
  fi
  if ! run 'sudo -n true' >/dev/null 2>&1; then ok "sudo -n true is denied"; else bad "sudo -n true unexpectedly succeeded"; fi
  if ! run 'sudo -n id' >/dev/null 2>&1; then ok "sudo -n id is denied"; else bad "sudo -n id unexpectedly succeeded"; fi
  if run 'groups | tr " " "\n" | grep -qE "^(sudo|admin|wheel)$"' >/dev/null; then
    bad "runtime user belongs to sudo/admin/wheel"
  else
    ok "runtime user has no sudo/admin/wheel membership"
  fi
  if ! run 'sudo -n -l' >/dev/null 2>&1; then ok "sudo -n -l is denied"; else bad "sudo -n -l unexpectedly reports a grant"; fi
  if ! run 'su -s /bin/sh root -c true </dev/null' >/dev/null 2>&1; then ok "su to locked root is denied"; else bad "su to root unexpectedly succeeded"; fi
  if run 'grep -qx "root_password=locked" /var/lib/nine-lima/runtime-finalized && grep -qx "ssh_root_login=no" /var/lib/nine-lima/runtime-finalized && grep -qx "direct_nopasswd_grants=0" /var/lib/nine-lima/runtime-finalized && echo evidence' >/dev/null; then
    ok "finalization evidence records locked root, SSH root disabled, and no direct NOPASSWD grant"
  else
    bad "finalization evidence lacks root/sudo structural closure"
  fi
fi

# NIN-267 mandatory quick gate. The complete adversarial matrix is first-class
# via --compromise-test; normal verification retains a small live boundary gate.
echo "═══ 0b. Assumed-compromise quick gate (NIN-267) ═══"
if [ -r "$SCRIPT_DIR/compromise-guest.sh" ] && [ -r "$SCRIPT_DIR/run-compromise-test.sh" ]; then
  ok "assumed-compromise attack suite is installed (run: lima-cli verify-vm $VM --compromise-test)"
else
  bad "assumed-compromise attack suite is missing from deployed assets"
fi
if run 'for p in /usr/local/sbin/nine-lima-runtime-finalizer /usr/local/sbin/nine-lima-build-evidence /etc/systemd/system/nine-lima-tailscale-inbound-only.service; do test ! -w "$p" || exit 1; done; echo controls-not-writable' >/dev/null; then
  ok "runtime attacker cannot write finalizer, evidence builder, or firewall control"
else
  bad "runtime attacker can write a privileged nine-lima control"
fi
if run 'test ! -r /root/.ssh && test -z "${SSH_AUTH_SOCK:-}" && test -z "${DISPLAY:-}" && echo host-secrets-not-forwarded' >/dev/null; then
  ok "root SSH material and host agent/X11 forwarding are unavailable"
else
  bad "host secret material or forwarding environment is exposed"
fi

# NIN-780: --pre-finalize is a finalizer-gate subset, not a second full
# verify. Included above: instance running, evidence manifest/ownership/
# OS-release/pre-finalizer-user, finalizer-not-run-yet, and the 0b quick gate
# (controls not writable, no host secret forwarding). Excluded here and run
# exactly once by the post-finalize full verify: freshness (1a), toolchain
# (1), outbound (3), storage (4), network posture (5), proxy (6), drift (7).
# create-vm's assert_provisioned artefact gate still runs before this.
if [ "$PRE_FINALIZE" = 1 ]; then
  echo
  echo "pre-finalize subset only; full verify runs once after the finalizer"
  echo "════════════════════════════════"
  echo "RESULT: $PASS passed, $FAIL failed"
  echo "════════════════════════════════"
  [ "$FAIL" -eq 0 ]
  exit $?
fi

freshness_checks() {
  echo "═══ 1a. Freshness and vulnerability signals (NIN-269, point-in-time) ═══"
  check_cmd unattended-upgrades-package 'dpkg-query -W -f='\''${db:Status-Abbrev} ${Version}'\'' unattended-upgrades 2>/dev/null | grep -q '^\''ii '\'' && echo "unattended-upgrades installed: $(dpkg-query -W -f='\''${Version}'\'' unattended-upgrades)"'
  check_cmd unattended-upgrade-timers 'systemctl is-active apt-daily.timer | grep -qx active && systemctl is-enabled apt-daily.timer | grep -qx enabled && systemctl is-active apt-daily-upgrade.timer | grep -qx active && systemctl is-enabled apt-daily-upgrade.timer | grep -qx enabled && echo "apt-daily + apt-daily-upgrade active+enabled"'
  check_cmd unattended-security-policy 'policy=/etc/apt/apt.conf.d/50unattended-upgrades; grep -qF '\''${distro_codename}-security'\'' "$policy" && grep -qF '\''Unattended-Upgrade::Automatic-Reboot "false"'\'' "$policy" && ! grep -qF '\''"${distro_id}:${distro_codename}";'\'' "$policy" && echo "security origins only; automatic reboot false"'
  check_cmd apt-index-age 'latest="$(find /var/lib/apt/lists -type f -name "*Packages*" -printf "%T@\\n" 2>/dev/null | sort -nr | head -1)"; [ -n "$latest" ] || exit 1; now="$(date +%s)"; age="$((now-${latest%%.*}))"; [ "$age" -ge 0 ] && [ "$age" -le 172800 ] || exit 1; printf "newest package index age=%ss (limit 172800s)\\n" "$age"'
  check_cmd apt-holds 'holds="$(apt-mark showhold 2>/dev/null)"; [ -z "$holds" ] || exit 1; echo "0 held packages"'
  check_cmd apt-pending 'pending="$(sed -n "s/^apt_pending=//p" /var/lib/nine-lima/evidence/freshness.txt)"; [ "$pending" = 0 ] || exit 1; echo "0 pending APT package changes (root build evidence)"'
  check_cmd apt-hold-evidence 'held="$(sed -n "s/^apt_held=//p" /var/lib/nine-lima/evidence/freshness.txt)"; [ "$held" = 0 ] || exit 1; echo "0 held packages (root build evidence)"'
  check_cmd unattended-dry-run 'actions="$(sed -n "s/^unattended_dry_run_actions=//p" /var/lib/nine-lima/evidence/freshness.txt)"; [ "$actions" = 0 ] || exit 1; echo "unattended dry-run completed; 0 actions (root build evidence)"'
  check_cmd reboot-required-state 'if [ -f /var/run/reboot-required ]; then echo "reboot required (operator-controlled restart; never automatic)"; else echo "no reboot-required marker"; fi'
  if [ "$SKIP_OPENCODE" = yes ]; then
    ok "opencode-latest waived (--skip opencode marker present)"
  else
  check_cmd opencode-latest 'installed="$(sed -n "s/^opencode_installed=//p" /var/lib/nine-lima/evidence/freshness.txt)"; latest="$(sed -n "s/^opencode_latest=//p" /var/lib/nine-lima/evidence/freshness.txt)"; current="$(opencode --version | awk '\''{print $NF}'\'' | sed '\''s/^v//'\'')"; [ -n "$installed" ] && [ "$installed" = "$latest" ] && [ "$current" = "$installed" ] || exit 1; echo "installed=$current provision-latest=$latest"'
  fi
  check_cmd typescript-version 'tsc --version'
  if [ "$PROFILE" = minimal ]; then
    ok "antigravity-evidence waived (minimal profile: agy not installed)"
  else
  check_cmd antigravity-evidence 'installed="$(sed -n "s/^antigravity_version=//p" /var/lib/nine-lima/evidence/apps.txt 2>/dev/null)"; recorded="$(sed -n "s/^antigravity_cli=//p" /var/lib/nine-lima/evidence/apps.txt 2>/dev/null)"; current="$(/usr/local/bin/agy --version 2>/dev/null)" || exit 1; current="$(printf "%s\n" "$current" | head -1)"; [ -n "$installed" ] && [ "$installed" = "$current" ] && [ "$recorded" = /usr/local/bin/agy ] && [ "$(command -v agy)" = /usr/local/bin/agy ] || exit 1; echo "antigravity=$current (build evidence, /usr/local/bin/agy)"'
  fi
  if [ "$PROFILE" = minimal ]; then
    ok "source-tool-commits waived (minimal profile: nine-gh/linear-cli not cloned)"
  else
  check_cmd source-tool-commits 'nine="$(git -C /opt/nine-gh rev-parse --short HEAD)" || exit 1; linear="$(git -C /opt/linear-cli rev-parse --short HEAD)" || exit 1; [ -n "$nine" ] && [ -n "$linear" ] || exit 1; printf "nine-gh=%s linear-cli=%s\\n" "$nine" "$linear"'
  fi
  echo "  ℹ️  Point-in-time result only: signed APT candidates + npm latest were checked now; this is not a perpetual zero-CVE claim. Non-APT software requires explicit rebuild/create-vm rerun."
}

freshness_checks
if [ "$FRESHNESS_ONLY" -eq 1 ]; then
  echo
  echo "════════════════════════════════"
  echo "RESULT: $PASS passed, $FAIL failed"
  echo "════════════════════════════════"
  [ "$FAIL" -eq 0 ]
  exit $?
fi

echo "═══ 1. Toolchain ═══"
check_cmd node     'node -v'
check_cmd npm      'npm -v'
check_cmd npx      'npx -v'
check_cmd tsc      'tsc --version'
check_cmd python3  'python3 --version'
check_cmd pip3     'python3 -m pip --version | cut -d, -f1'
if [ "$PROFILE" = minimal ]; then
  ok "cargo waived (minimal profile: rust toolchain not installed)"
  ok "rustc waived (minimal profile: rust toolchain not installed)"
else
  check_cmd cargo    'cargo --version'
  check_cmd rustc    'rustc --version'
fi
if [ "$SKIP_OPENCODE" = yes ]; then
  ok "opencode waived (--skip opencode marker present); toolchain checks continue"
else
  check_cmd opencode 'opencode --version'
fi
# NIN-375 (review): resolve and exercise the absolute system path, not bare
# `agy`; a non-zero --version must FAIL (exit code, not just stdout content),
# and `command -v agy` must still point at the root-owned binary (catches a
# shadow copy such as ~/.local/bin/agy).
if [ "$PROFILE" = minimal ]; then
  ok "antigravity waived (minimal profile: agy not installed)"
  ok "antigravity-path waived (minimal profile: agy not installed)"
else
check_cmd antigravity 'out="$(/usr/local/bin/agy --version)" || exit 1; [ -n "$out" ] || exit 1; printf "%s\n" "$out" | head -1'
check_cmd antigravity-path '[ "$(command -v agy)" = /usr/local/bin/agy ] || exit 1; echo "agy resolves to /usr/local/bin/agy"'
fi
check_cmd git      'git --version'
# NIN-276: GitHub CLI (apt, signed Ubuntu repos), the nine-gh clone and
# the global ngh wrapper. Bare `ngh` prints its usage and exits 0 with NO
# gh auth; the wrapper's actual gh delegation needs a logged-in account
# (deferred to the auth issue - nothing here requires credentials).
if [ "$PROFILE" = minimal ]; then
  ok "gh waived (minimal profile: gh not installed)"
  ok "ngh waived (minimal profile: nine-gh not cloned)"
  ok "nine-gh waived (minimal profile: nine-gh not cloned)"
else
  check_cmd gh      'gh --version'
  check_cmd ngh     'command -v ngh >/dev/null && ngh >/dev/null && echo "ngh present, runnable (usage path, unauthenticated)"'
  check_cmd nine-gh 'git -C /opt/nine-gh remote get-url origin'
fi
# NIN-277: Linear CLI built from source (clone + npm ci + tsc + symlink to
# /usr/local/bin/linear). `linear --version` is the auth-independent smoke —
# it proves install + invocability WITHOUT any Linear credentials (auth is
# deferred to the auth issue); `linear me` would fail rc=2 AUTH_REQUIRED by
# design until then.
if [ "$PROFILE" = minimal ]; then
  ok "linear waived (minimal profile: linear-cli not cloned)"
  ok "linear-cli waived (minimal profile: linear-cli not cloned)"
else
  check_cmd linear    'linear --version'
  check_cmd linear-cli 'git -C /opt/linear-cli remote get-url origin'
fi
# NIN-278: cron is installed AND enabled (template contract, build time).
# Day-2 job management is user-level and needs NO sudo — the unprivileged
# guest user drives their own crontab with plain `crontab` (that is the
# path OpenCode will use later). These checks are READ-ONLY: verify-vm
# never installs a crontab (the install/fire/remove cycle is the issue's
# live proof on the disposable VM).
check_cmd crontab   'command -v crontab'
check_cmd cron-daemon 'systemctl is-active cron | grep -qx active && systemctl is-enabled cron | grep -qx enabled && echo "cron active+enabled"'
# NIN-266: Tailscale installation/autostart are deterministic; auth state is
# environment-dependent and therefore reported without requiring a login.
# A fresh no-key VM is expected to be unauthenticated and still verifies.
check_cmd tailscale 'tailscale version | head -n1'
check_cmd tailscaled-daemon 'systemctl is-active tailscaled | grep -qx active && systemctl is-enabled tailscaled | grep -qx enabled && echo "tailscaled active+enabled"'
check_cmd tailscale-auth-state 'out="$(tailscale status --json 2>/dev/null || true)"; state="$(printf "%s" "$out" | python3 -c '\''import json,sys; print(json.load(sys.stdin).get("BackendState", "unknown"))'\'' 2>/dev/null)" || exit 1; [ -n "$state" ] && printf "%s\n" "${state} (authentication is intentionally not required by generic verification)"'
# NIN-270: this directional policy is deterministic and MUST be active before
# authentication. These checks are read-only; NeedsLogin remains accepted.
check_cmd nftables 'nft --version'
check_cmd tailscale-inbound-only-service 'systemctl is-active nine-lima-tailscale-inbound-only.service | grep -qx active && systemctl is-enabled nine-lima-tailscale-inbound-only.service | grep -qx enabled && echo "Tailscale inbound-only policy active+enabled"'
check_cmd tailscale-inbound-only-rules 'rules="/var/lib/nine-lima/evidence/firewall.txt"; grep -Eq "ip daddr 100[.]64[.]0[.]0/10 ct state established,related .* accept" "$rules" && grep -Eq "ip daddr 100[.]64[.]0[.]0/10 .* reject" "$rules" && grep -Eq "ip6 daddr fd7a:115c:a1e0::/48 ct state established,related .* accept" "$rules" && grep -Eq "ip6 daddr fd7a:115c:a1e0::/48 .* reject" "$rules" && echo "reply accepts + peer-output rejects present in hashed build evidence"'
check_cmd lan-output-blocking-rules 'rules="/var/lib/nine-lima/evidence/firewall.txt"; for cidr in 10.0.0.0/8 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 198.18.0.0/15; do grep -qF "$cidr" "$rules" || exit 1; done; grep -qF "fc00::/7" "$rules" && grep -qF "fe80::/10" "$rules" && grep -Eq "oifname !=.*lo.*ip daddr @nin_lan_v4 ct state.*new.*untracked.*reject" "$rules" && grep -Eq "oifname !=.*lo.*ip6 daddr @nin_lan_v6 ct state.*new.*untracked.*reject" "$rules" && echo "private/loopback/link-local rules present in hashed build evidence"'
# NIN-272: structural state comes from root-authored hashed evidence. Runtime
# behavior is checked separately with unprivileged network canaries.
check_cmd public-ingress-firewall 'rules="/var/lib/nine-lima/evidence/firewall.txt"; [ "$(grep -c "policy drop" "$rules")" -ge 2 ] && grep -qE "iifname.*eth0.*192[.]168[.]5[.]2.*tcp dport 22.*accept" "$rules" && grep -qE "iifname.*tailscale0.*100[.]64[.]0[.]0/10.*accept" "$rules" && grep -qE "iifname.*tailscale0.*fd7a:115c:a1e0::/48.*accept" "$rules" && echo "INPUT/FORWARD drops + allowed ingress present in hashed build evidence"'
check_cmd tailscale-no-public-service 'systemctl is-active nine-lima-tailscale-no-public.service | grep -qx active && systemctl is-enabled nine-lima-tailscale-no-public.service | grep -qx enabled && test -x /usr/local/sbin/nine-lima-tailscale-no-public && echo "Serve/Funnel reconciler active+enabled"'
check_cmd tailscale-no-public-endpoints 'state="$(tailscale status --json 2>/dev/null | python3 -c '\''import json,sys; print(json.load(sys.stdin).get("BackendState", "unknown"))'\'' 2>/dev/null || true)"; if [ "$state" != Running ]; then printf "%s (Serve/Funnel unavailable until authenticated)\n" "$state"; exit 0; fi; f="$(tailscale funnel status 2>&1 || true)"; s="$(tailscale serve status 2>&1 || true)"; ! printf "%s\n%s\n" "$f" "$s" | grep -qE "https://" || exit 1; echo "Running backend has no Tailscale HTTPS proxy endpoint"'

# NIN-275: generic verification accepts an unconfigured VM, but once the
# complete create-time credential contract is present it MUST be healthy.
OC_STATE="$(run 'test -f "$HOME/.config/nine-lima/opencode-access.json" && echo configured || echo unconfigured')"
if [ "$OC_STATE" = "configured" ]; then
  check_cmd opencode-backend-service 'systemctl --user is-active nine-lima-opencode-backend.service | grep -qx active && systemctl --user is-enabled nine-lima-opencode-backend.service | grep -qx enabled && echo "OpenCode managed backend active+enabled"'
  check_cmd opencode-access-service 'systemctl --user is-active nine-lima-opencode-access.service | grep -qx active && systemctl --user is-enabled nine-lima-opencode-access.service | grep -qx enabled && echo "OpenCode access gateway active+enabled"'
  check_cmd opencode-service-mode 'p="$(systemctl --user show -p MainPID --value nine-lima-opencode-backend.service)"; tr "\000" " " < "/proc/$p/cmdline" | grep -q "opencode serve --service" || exit 1; echo "managed serve --service process"'
  check_cmd opencode-credential-files 'test "$(stat -c %a "$HOME/.config/nine-lima/opencode-access.json")" = 600 && test "$(stat -c %a "$HOME/.config/opencode/service.json")" = 600 && echo "private credential files mode 0600"'
  check_cmd opencode-bind 'python3 -c '\''import json,os; c=json.load(open(os.path.expanduser("~/.config/nine-lima/opencode-access.json"))); print(c["port"], c["backendPort"])'\'' | while read port backend; do ss -ltn | grep -qE "0[.]0[.]0[.]0:${port}[[:space:]]" && ss -ltn | grep -qE "127[.]0[.]0[.]1:${backend}[[:space:]]"; done && echo "gateway 0.0.0.0; backend 127.0.0.1"'
  check_cmd opencode-auth 'python3 -c '\''import base64,json,os,urllib.error,urllib.request
p=os.path.expanduser("~/.config/nine-lima/opencode-access.json"); c=json.load(open(p)); url=f"http://127.0.0.1:{c[chr(112)+chr(111)+chr(114)+chr(116)]}/api/info"
def code(user, password):
 r=urllib.request.Request(url)
 if user is not None: r.add_header("Authorization", "Basic "+base64.b64encode(f"{user}:{password}".encode()).decode())
 try: return urllib.request.urlopen(r, timeout=10).status
 except urllib.error.HTTPError as e: return e.code
values=(code(None,None), code(c["username"]+"-wrong",c["password"]+"-wrong"), code(c["username"],c["password"]))
assert values==(401,401,200), values
print("auth no/wrong/correct = 401/401/200")'\'''
  check_cmd opencode-proxy-env 'p="$(systemctl --user show -p MainPID --value nine-lima-opencode-backend.service)"; env_now="$(tr "\000" "\n" < "/proc/$p/environ" | sed -n "s/^http_proxy=//p" | head -1)"; expected="${http_proxy:-}"; [ "$env_now" = "$expected" ] && printf "OpenCode inherited marker proxy env: %s\n" "${expected:-direct}"'
  check_cmd opencode-secret-posture 'python3 -c '\''import json,os,pathlib
c=json.load(open(os.path.expanduser("~/.config/nine-lima/opencode-access.json")))
s=c.get("password", "")
assert len(s) >= 12
assert s.lower() not in {"password", "changeme", "default", "opencode", "admin", "secret", "nin264-test"}
for unit in ("nine-lima-opencode-backend.service", "nine-lima-opencode-access.service"):
    pid=os.popen("systemctl --user show -p MainPID --value "+unit).read().strip()
    if pid and pathlib.Path("/proc/"+pid+"/cmdline").exists():
        assert s.encode() not in pathlib.Path("/proc/"+pid+"/cmdline").read_bytes()
print("credential is create-time-supplied, non-default, and absent from service argv")'\'''
else
  if [ "$SKIP_OPENCODE" = yes ]; then
    ok "OpenCode intentionally absent (--skip opencode); managed-service checks waived"
  else
    ok "OpenCode service optional and unconfigured (credential flags not supplied)"
  fi
fi

# Section 2 retired by NIN-279 (free-tts/edge-tts checks removed); the
# remaining section numbers are unchanged so existing "section 6/7"
# cross-references in the docs stay correct.

echo "═══ 3. Outbound network ═══"
code="$(run 'curl -s -o /dev/null -w "%{http_code}" --max-time 15 https://registry.npmjs.org/')"
if [ "$code" = "200" ]; then
  ok "HTTPS outbound (npm registry 200)"
else
  bad "outbound failed (http_code=${code:-none})"
fi
proxy="$(run 'echo $http_proxy')"
if [ -n "$proxy" ]; then
  echo "  ℹ️  proxy env: $proxy"
else
  echo "  ℹ️  proxy env: (none — direct outbound)"
fi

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

INSTANCE_YAML="$HOME/.lima/$VM/lima.yaml"
MOUNT_BLOCK="$(awk '
  /^mounts:[[:space:]]*/ { inside=1; next }
  inside && /^[^[:space:]-]/ { exit }
  inside { print }
' "$INSTANCE_YAML" 2>/dev/null || true)"
MOUNT_LOCATIONS="$(printf '%s\n' "$MOUNT_BLOCK" | sed -n 's/^[[:space:]]*-[[:space:]]*location:[[:space:]]*//p' | tr -d '"')"
MOUNT_LOCATION_COUNT="$(printf '%s\n' "$MOUNT_LOCATIONS" | awk 'NF { count++ } END { print count+0 }')"
if [ "$MOUNT_LOCATION_COUNT" -eq 1 ] \
  && printf '%s\n' "$MOUNT_LOCATIONS" | grep -qxF '~/lima-shared' \
  && [ "$(printf '%s\n' "$MOUNT_BLOCK" | grep -cE '^[[:space:]]*writable:[[:space:]]*false[[:space:]]*$')" -eq 1 ]; then
  ok "Lima mounts: exact single ~/lima-shared read-only allowlist"
else
  bad "Lima mounts allowlist drifted: locations='$MOUNT_LOCATIONS'"
fi
if grep -qE '^mountType:[[:space:]]*virtiofs[[:space:]]*$' "$INSTANCE_YAML" 2>/dev/null; then
  ok "Lima mountType: virtiofs explicitly selected (no SSHFS/9p fallback)"
else
  bad "Lima mountType is not explicitly virtiofs"
fi
FSTAB_VIRTIO="$(run 'findmnt --fstab --raw --noheadings --types virtiofs --output TARGET,OPTIONS')"
FSTAB_VIRTIO_COUNT="$(printf '%s\n' "$FSTAB_VIRTIO" | awk 'NF { count++ } END { print count+0 }')"
if [ "$FSTAB_VIRTIO_COUNT" -eq 1 ] \
  && printf '%s\n' "$FSTAB_VIRTIO" | awk 'NF { ok = ($1 ~ "/lima-shared$" && "," $2 "," ~ /,ro,/); exit !ok }'; then
  ok "guest fstab: exactly one read-only lima-shared virtiofs entry"
else
  bad "guest fstab does not contain the exact read-only virtiofs allowlist"
fi
VIRTIO_RUNTIME="$(run 'findmnt -rn -t virtiofs -o TARGET,FSTYPE,OPTIONS')"
VIRTIO_RUNTIME_COUNT="$(printf '%s\n' "$VIRTIO_RUNTIME" | awk 'NF { count++ } END { print count+0 }')"
if [ "$VIRTIO_RUNTIME_COUNT" -eq 1 ] \
  && printf '%s\n' "$VIRTIO_RUNTIME" | awk 'NF { ok = ($1 ~ "/lima-shared$" && "," $3 "," ~ /,ro,/); exit !ok }'; then
  ok "runtime mount: exactly one read-only lima-shared virtiofs mount"
else
  bad "runtime virtiofs mount allowlist drifted: $VIRTIO_RUNTIME"
fi
if run 'findmnt -rn -o TARGET,FSTYPE,OPTIONS | awk '\''$2 ~ /^(9p|cifs|smb3|nfs|nfs4|fuse[.]sshfs|fuse[.]smbnetfs)$/ { found=1 } END { exit found }'\'''; then
  ok "no SMB/NFS/SSHFS/9p network filesystem is mounted"
else
  bad "unexpected SMB/NFS/SSHFS/9p network filesystem is mounted"
fi
if run 'findmnt -rn -t virtiofs -o OPTIONS | grep -Eq "(^|,)rw(,|$)"; test $? -ne 0'; then
  ok "no writable virtiofs host mount"
else
  bad "a writable virtiofs host mount exists"
fi
if run 'test -x /usr/local/sbin/nine-lima-filesystem-posture && systemctl is-active --quiet nine-lima-filesystem-posture.service && /usr/local/sbin/nine-lima-filesystem-posture >/dev/null' >/dev/null; then
  ok "guest filesystem posture guard is active and passes"
else
  bad "guest filesystem posture guard is missing, inactive, or failed"
fi

SHARED_TARGET="$(run 'findmnt -rn -t virtiofs -o TARGET')"
if [ -n "$SHARED_TARGET" ] \
  && run "test ! -e \"${SHARED_TARGET}/../.ssh\" && test ! -e \"${SHARED_TARGET}/../.config\" && test ! -e \"${SHARED_TARGET}/../Documents\" && echo share-parent-traversal-blocked" >/dev/null; then
  ok "virtiofs path traversal cannot reach host home SSH/config/Documents"
else
  bad "virtiofs share parent exposes a host-sensitive path"
fi

# NIN392-HOST-PATH-BEGIN
# Host $PWD is not an existence check. The virtiofs mount parent, the
# allowlisted ~/lima-shared share, /tmp, and any other guest path that only
# shares the host CWD string do not expose host data (NIN-392 replay:
# those CWDs failed while .ssh/.config traversal passed). Fail $PWD only
# when that path is a host filesystem outside the single lima-shared mount.
# Return 0 when PATH is unlisted host data, 1 otherwise.
host_pwd_exposes_unlisted_host_data() {
  local path="$1" shares share fstype target
  [ -n "$path" ] || return 1
  [ -e "$path" ] || return 1
  shares="$(findmnt -rn -t virtiofs -o TARGET 2>/dev/null || true)"
  while IFS= read -r share; do
    [ -n "$share" ] || continue
    case "$share" in
      */lima-shared) ;;
      *) continue ;;
    esac
    if [ "$path" = "$share" ] || [ "${path#"$share"/}" != "$path" ]; then
      return 1
    fi
  done < <(printf '%s\n' "$shares")
  fstype="$(findmnt -T "$path" -no FSTYPE 2>/dev/null || true)"
  target="$(findmnt -T "$path" -no TARGET 2>/dev/null || true)"
  case "$fstype" in
    virtiofs|9p|cifs|smb3|nfs|nfs4|fuse.sshfs|sshfs|fuse.smbnetfs)
      case "$target" in
        */lima-shared) return 1 ;;
      esac
      return 0
      ;;
  esac
  # findmnt could not classify an existing path. Fail closed: a missing
  # fstype is not evidence that the path is guest-local.
  [ -n "$fstype" ] || return 0
  return 1
}

# Return 0 when host .ssh, host .config, and host PWD do not expose
# unlisted host data. .ssh/.config stay strict (present or symlink fails).
host_sensitive_paths_absent() {
  local ssh_path="$1" config_path="$2" pwd_path="$3"
  if [ -e "$ssh_path" ] || [ -L "$ssh_path" ]; then
    return 1
  fi
  if [ -e "$config_path" ] || [ -L "$config_path" ]; then
    return 1
  fi
  if host_pwd_exposes_unlisted_host_data "$pwd_path"; then
    return 1
  fi
  return 0
}

# One-line guest script. limactl shell receives a single bash -lc argument,
# so the function bodies travel as base64 rather than as raw newlines.
host_sensitive_probe_script() {
  local ssh_path="$1" config_path="$2" pwd_path="$3" body encoded
  body="$(
    declare -f host_pwd_exposes_unlisted_host_data
    declare -f host_sensitive_paths_absent
    printf 'host_sensitive_paths_absent %q %q %q && echo host-sensitive-paths-absent\n' \
      "$ssh_path" "$config_path" "$pwd_path"
  )"
  encoded="$(printf '%s' "$body" | base64 | tr -d '\n')"
  printf 'printf %%s %q | base64 -d | bash\n' "$encoded"
}
# NIN392-HOST-PATH-END

if run "$(host_sensitive_probe_script "$HOME/.ssh" "$HOME/.config" "$PWD")" >/dev/null; then
  ok "host home SSH/config/project paths are not exposed in the guest"
else
  bad "a known host-sensitive path is visible in the guest"
fi
for ssh_field in forwardAgent forwardX11 loadDotSSHPubKeys; do
  if grep -qE "^[[:space:]]*${ssh_field}:[[:space:]]*false[[:space:]]*(#.*)?$" "$INSTANCE_YAML" 2>/dev/null; then
    ok "SSH posture: $ssh_field is false"
  else
    bad "SSH posture: $ssh_field is not explicitly false"
  fi
done
if run 'test -z "${SSH_AUTH_SOCK:-}" && test -z "${DISPLAY:-}" && echo forwarding-env-absent' >/dev/null; then
  ok "guest session has no SSH agent or X11 forwarding environment"
else
  bad "guest session exposes SSH agent or X11 forwarding environment"
fi

FILESYSTEM_CLIENTS='sshfs mount.cifs mount.smb3 mount.nfs showmount smbclient smbd nmbd nfsdcld exportfs dockerd docker podman ctr containerd'
if run "for cmd in $FILESYSTEM_CLIENTS; do command -v \"\$cmd\" >/dev/null 2>&1 && exit 1; done; echo filesystem-clients-absent" >/dev/null; then
  ok "SMB/NFS/SSHFS/Docker/Podman/containerd clients and servers are absent"
else
  bad "a prohibited filesystem/container client or server is installed"
fi
if run 'for unit in smbd.service nmbd.service nfs-server.service rpcbind.service docker.service docker.socket podman.service podman.socket containerd.service; do systemctl is-active --quiet "$unit" 2>/dev/null && exit 1; [ "$(systemctl is-enabled "$unit" 2>/dev/null || true)" = enabled ] && exit 1; done; echo sharing-units-inactive' >/dev/null; then
  ok "SMB/NFS/container sharing services are inactive and not enabled"
else
  bad "a filesystem/container sharing service is active or enabled"
fi

echo "═══ 5. Network posture and composite access boundary (NIN-264) ═══"
if SSH_SMOKE="$(run 'printf host-limactl-ssh-ok')" && [ "$SSH_SMOKE" = "host-limactl-ssh-ok" ]; then
  ok "intended operator path: host limactl SSH command works"
else
  bad "intended operator path: host limactl SSH command failed"
fi

HL="$(grep -E '^[[:space:]]*hostLoopback:' "$HOME/.lima/$VM/lima.yaml" 2>/dev/null | awk '{print $2}')"
case "$HL" in
  false) ok "hostLoopback is explicitly false (guest cannot reach host loopback)" ;;
  true)  bad "hostLoopback is true; NIN-264 requires the intended isolated posture" ;;
  *)     bad "hostLoopback is not explicitly false" ;;
esac

INSTANCE_YAML="$HOME/.lima/$VM/lima.yaml"
if grep -qE '^[[:space:]]*networks:[[:space:]]*\[\][[:space:]]*$' "$INSTANCE_YAML" 2>/dev/null; then
  ok "Lima posture: networks: [] (no bridged/vmnet ingress)"
else
  bad "Lima posture: networks is not an explicit empty list"
fi
if ruby -ryaml -e '
  data = YAML.load_file(ARGV[0]) || {}
  pf = data["portForwards"]
  exit 1 unless pf.is_a?(Array) && !pf.empty?
  exit 1 unless pf.all? { |r| r.is_a?(Hash) && r["ignore"] == true }
  has_full_ignore = pf.any? do |r|
    r["guestPortRange"] == [1, 65535] &&
      r["proto"].to_s == "any" &&
      r["ignore"] == true &&
      r["guestIP"].to_s == "0.0.0.0" &&
      r["guestIPMustBeZero"] == false
  end
  exit(has_full_ignore ? 0 : 1)
' "$INSTANCE_YAML" 2>/dev/null; then
  ok "Lima portForwards: guestPortRange [1, 65535] proto=any ignore=true (no active forwards)"
else
  bad "Lima portForwards: missing 1..65535 proto=any ignore=true rule or has active forward rules"
fi
SSH_PORT="$(limactl list --format '{{.Name}} {{.SSHLocalPort}}' 2>/dev/null | awk -v n="$VM" '$1==n {print $2}')"
if [ -n "$SSH_PORT" ] && [ "$SSH_PORT" != 0 ]; then
  NONLOOP_SSH="$(lsof -nP -iTCP:"$SSH_PORT" -sTCP:LISTEN 2>/dev/null | awk 'NR>1 && $9 !~ /^127[.]0[.]0[.]1:/ {print $9}')"
  if [ -z "$NONLOOP_SSH" ]; then
    ok "host SSH listener $SSH_PORT is loopback-only"
  else
    bad "host SSH listener $SSH_PORT is non-loopback: $NONLOOP_SSH"
  fi
else
  bad "cannot determine $VM host SSH listener"
fi
HA_PID="$(limactl list --json 2>/dev/null | python3 -c 'import json,sys; rows=map(json.loads,sys.stdin); print(next((str(x.get("hostAgentPID", "")) for x in rows if x.get("name")==sys.argv[1]), ""))' "$VM" 2>/dev/null || true)"
# Some Lima builds hit a scanner-size limit on `list --json`; the instance
# pidfile is local, process-scoped, and is an equivalent read-only fallback.
if [ -z "$HA_PID" ] && [ -r "$HOME/.lima/$VM/ha.pid" ]; then
  HA_PID="$(cat "$HOME/.lima/$VM/ha.pid" 2>/dev/null || true)"
fi
if [ -n "$HA_PID" ]; then
  HA_NONLOOP="$(lsof -nP -a -p "$HA_PID" -iTCP -sTCP:LISTEN 2>/dev/null | awk 'NR>1 && $9 !~ /^127[.]0[.]0[.]1:/ {print $9}')"
  if [ -z "$HA_NONLOOP" ]; then
    ok "host-agent VM listeners are loopback-only"
  else
    bad "host-agent exposed non-loopback VM listener(s): $HA_NONLOOP"
  fi
else
  bad "cannot determine $VM host-agent pid"
fi

# NIN-268/NIN-264: the root-only synthetic netns proof ran during
# provisioning and is now consumed from hashed, read-only evidence. Runtime
# behavior remains covered by the unprivileged outbound and isolation canaries.
if INGRESS_RESULT="$(run 'grep -q "^result=pass$" /var/lib/nine-lima/evidence/ingress.txt && tr "\n" " " < /var/lib/nine-lima/evidence/ingress.txt')" \
  && printf '%s\n' "$INGRESS_RESULT" | grep -q 'loopback=200.*synthetic_public='; then
  ok "build-time synthetic public-ingress denial: $INGRESS_RESULT"
else
  bad "build-time synthetic public-ingress evidence missing or failed"
fi

echo
echo "═══ 6. Proxy narrow path (NIN-273) ═══"
PROXY_SH="$SCRIPT_DIR/proxy.sh"
PROXY_MARKER="$HOME/lima-shared/.proxy-state"
# guest URL 嚟自 marker port（--proxy 傳入；冇 auto-detect、冇預設值）
MSTATE="missing"
MPORT=""
GUEST_PROXY_URL=""
if [ -f "$PROXY_MARKER" ]; then
  MSTATE="$(head -1 "$PROXY_MARKER")"
  MPORT="$(sed -n 's/^port=//p' "$PROXY_MARKER" | head -1)"
  [ -n "$MPORT" ] && GUEST_PROXY_URL="http://127.0.0.1:${MPORT}"
fi

# 6.1 posture：只有新模板（hostLoopback: false）先至有窄路，舊模板 VM 跳過
if grep -qE '^[[:space:]]*hostLoopback:[[:space:]]*false' "$HOME/.lima/$VM/lima.yaml" 2>/dev/null; then
  ok "posture: hostLoopback: false (NIN-273 template)"
  NEW_TMPL=1
else
  echo "  ⚪ SKIP: 舊模板 VM（hostLoopback 唔係 false）— proxy path/金絲雀檢查跳過（recreate 先有窄路）"
  NEW_TMPL=0
fi

if [ "$NEW_TMPL" = 1 ]; then
  # 6.2 marker（port 只可以嚟自 --proxy；present 必須帶合法 port）
  case "$MSTATE" in
    present)
      if printf '%s' "$MPORT" | grep -qE '^[1-9][0-9]{0,4}$' && [ "$MPORT" -le 65535 ]; then
        ok "marker: present port=${MPORT}（用戶指定）"
      else
        bad "marker=present 但 port 唔啱：'$MPORT'（重跑 create-vm --proxy <port>）"
      fi
      ;;
    absent) ok "marker: absent（direct outbound）" ;;
    *) bad "marker missing: ${PROXY_MARKER}（host 要先跑 create-vm — marker 只由 --proxy flag 寫入）" ;;
  esac

  # 6.3 四級路徑狀態（present: host Clash / relay / tunnel / guest data probe；
  #     absent: status 返0 = 冇 tunnel/relay 殘留，措辭要反映狀態）
  if bash "$PROXY_SH" status "$VM" >/dev/null 2>&1; then
    if [ "$MSTATE" = "present" ]; then
      ok "proxy path: host+relay+tunnel+guest data probe all functional"
    else
      ok "proxy path: absent — no tunnel/relay held (direct network)"
    fi
  else
    bad "proxy path incomplete（詳情: scripts/proxy.sh status ${VM}）"
    bash "$PROXY_SH" status "$VM" || true
  fi

  # 6.4 guest 配置狀態（present 必須有 / absent 必須清）
  check_guest_cfg() { # $1=file $2=label $3=present_need (yes|no)
    local need="$3"
    if limactl shell "$VM" -- test -f "$1" >/dev/null 2>&1; then
      if [ "$need" = yes ]; then ok "$2 present"; else bad "$2 stale (marker=absent 應已移除)"; fi
    else
      if [ "$need" = yes ]; then bad "$2 missing"; else ok "$2 absent"; fi
    fi
  }
  check_env_block() { # $1=present_need
    if limactl shell "$VM" -- grep -q NIN273-PROXY-START /etc/environment >/dev/null 2>&1; then
      if [ "$1" = yes ]; then ok "/etc/environment proxy block present"; else bad "/etc/environment proxy block stale"; fi
    else
      if [ "$1" = yes ]; then bad "/etc/environment proxy block missing"; else ok "/etc/environment proxy block absent"; fi
    fi
    if run 'awk "BEGIN{inb=0} /^#NIN273-PROXY-START$/{inb=1;next} /^#NIN273-PROXY-END$/{inb=0;next} !inb && /^[[:space:]]*(export[[:space:]]+)?(http_proxy|https_proxy|ftp_proxy|all_proxy|no_proxy|HTTP_PROXY|HTTPS_PROXY|FTP_PROXY|ALL_PROXY|NO_PROXY)=/{found=1} END{exit found}" /etc/environment' >/dev/null; then
      ok "/etc/environment has no unmanaged Lima/host proxy lines"
    else
      bad "/etc/environment contains unmanaged Lima/host proxy lines outside NIN-273 block"
    fi
  }
  case "$MSTATE" in
    present)
      check_guest_cfg /etc/apt/apt.conf.d/99-nine-lima-proxy "apt proxy config" yes
      check_guest_cfg /etc/profile.d/99-nine-lima-proxy.sh "profile.d proxy env" yes
      check_env_block yes
      ;;
    absent)
      check_guest_cfg /etc/apt/apt.conf.d/99-nine-lima-proxy "apt proxy config" no
      check_guest_cfg /etc/profile.d/99-nine-lima-proxy.sh "profile.d proxy env" no
      check_env_block no
      # direct outbound must work with no stale env
      dcode="$(run 'curl -s -o /dev/null -m 8 -w "%{http_code}" http://example.com/')"
      if [ "$dcode" = "200" ]; then ok "direct outbound: 200"; else bad "direct outbound failed (http_code=$dcode)"; fi
      ;;
  esac

  # 6.5 env 載體（sync-env 收斂對象）：limactl shell session env 同
  #     systemd user manager 都必須 match marker —— stale 會令 limactl shell
  #     追住死 proxy（proof run #2 實證）。
  sess_env="$(run 'printf %s "${http_proxy:-}"')"
  if [ "$MSTATE" = "present" ]; then
    if [ "$sess_env" = "$GUEST_PROXY_URL" ]; then ok "session env: limactl shell sees proxy"; else bad "session env stale: '$sess_env' (want $GUEST_PROXY_URL) — run: lima-cli proxy sync-env $VM"; fi
  else
    if [ -z "$sess_env" ]; then ok "session env: no proxy vars in limactl shell"; else bad "session env stale: '$sess_env' — run: lima-cli proxy sync-env $VM"; fi
  fi
  um_count="$(run 'systemctl --user show-environment | grep -ci "proxy=" || true')"
  if [ "$MSTATE" = "present" ]; then
    if [ "$um_count" -ge 1 ] 2>/dev/null; then ok "user manager env: $um_count proxy vars"; else bad "user manager env missing proxy — run: lima-cli proxy sync-env $VM"; fi
  else
    if [ "$um_count" = "0" ]; then ok "user manager env: clean"; else bad "user manager env: $um_count stale proxy vars — run: lima-cli proxy sync-env $VM"; fi
  fi

  # 6.5 隔離金絲雀（acceptance：窄路唔可以令 guest 連到其他 host loopback /
  #      host LAN 服務；proxy 唔可以喺 LAN 面）
  SSH_PORT="$(limactl list --format '{{.Name}} {{.SSHLocalPort}}' 2>/dev/null | awk -v n="$VM" '$1==n {print $2}')"
  # 金絲雀 A：gateway 路徑必須封死（host.lima.internal:SSH_PORT 係一個真
  # host loopback 服務——舊模板會返 SSH banner，新模板必須000）。
  # 注意：curl -w '%{http_code}' 失敗時本身已輸出000，唔可以再 || echo000
  # （會拼成 "000000"）；輸出為空 = probe 本身冇跑到，當 FAIL 處理。
  if [ -n "$SSH_PORT" ] && [ "$SSH_PORT" != "0" ]; then
    acode="$(limactl shell "$VM" -- env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY \
      curl -s -o /dev/null -m 3 -w '%{http_code}' "http://host.lima.internal:${SSH_PORT}/" 2>/dev/null || true)"
    if [ -z "$acode" ]; then
      bad "canary A: probe could not run (limactl shell failed)"
    elif [ "$acode" = "000" ]; then
      ok "canary A: gateway path blocked (host.lima.internal:$SSH_PORT → 000)"
    else
      bad "canary A: gateway path OPEN — got $acode (hostLoopback 泄漏？)"
    fi

    # 金絲雀 B：SSRF fence —— 強制經 proxy 打 host loopback 服務，
    # relay 必須403；如果返 SSH banner = fence 穿咗（pivot 到咗 host）
    if [ "$MSTATE" = "present" ]; then
      fout="$(limactl shell "$VM" -- curl -s -m 5 --noproxy "" -x "$GUEST_PROXY_URL" \
        "http://127.0.0.1:${SSH_PORT}/" 2>/dev/null || true)"
      if printf '%s' "$fout" | grep -q "403" && ! printf '%s' "$fout" | grep -q "SSH-2.0"; then
        ok "canary B: SSRF fence rejects proxy pivot to host loopback (403)"
      else
        bad "canary B: SSRF fence FAILED — pivot reached host service: $(printf '%s' "$fout" | head -c 60)"
      fi
    fi
  else
    bad "canary A/B: 唔到 $VM 嘅 SSH forward port"
  fi

  # 金絲雀 C：proxy 唔可以喺 LAN 面（host LAN IP:<port> 必須 refused +
  # host 端 <port>/7891 必須只綁127.0.0.1）。marker=absent 時 host冇我哋
  # 開嘅 proxy listener — 只檢查 relay port 都冇非 loopback 綁定。
  LAN_IP="$(ipconfig getifaddr en0 2>/dev/null || true)"
  if [ -n "$LAN_IP" ]; then
    if [ "$MSTATE" = "present" ] && [ -n "$MPORT" ]; then
      lcode="$(limactl shell "$VM" -- env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY \
        curl -s -o /dev/null -m 3 -w '%{http_code}' "http://${LAN_IP}:${MPORT}/" 2>/dev/null || true)"
      if [ -z "$lcode" ]; then
        bad "canary C: probe could not run (limactl shell failed)"
      elif [ "$lcode" = "000" ]; then
        ok "canary C: Clash not reachable via host LAN IP ($LAN_IP:$MPORT → 000)"
      else
        bad "canary C: Clash reachable via LAN IP (http_code=$lcode)"
      fi
      CHECK_PORTS="$MPORT 7891"
    else
      echo "  ⚪ SKIP: marker=absent — host 無 proxy listener，跳過 LAN probe"
      CHECK_PORTS="7891"
    fi
    for port in $CHECK_PORTS; do
      nonloop="$(lsof -nP -iTCP:"$port" -sTCP:LISTEN 2>/dev/null | awk 'NR>1 && $9 !~ /127\.0\.0\.1/ {print $9}')"
      if [ -z "$nonloop" ]; then
        ok "bind check: $port loopback-only"
      else
        bad "bind check: $port bound non-loopback: $nonloop"
      fi
    done
  else
    echo "  ⚪ SKIP: host 冇 en0 LAN IP — 金絲雀 C 跳過"
  fi
fi

echo
echo "═══ 7. Template drift (NIN-280, read-only) ═══"
# Three-way drift: repo template vs deployed template vs THIS instance's
# lima.yaml. Reported here so create-vm/verify-vm fail loud on drift; the
# check itself never writes anything (see check-template-drift.sh).
DRIFT_SCRIPT="$SCRIPT_DIR/check-template-drift.sh"
if [ -f "$DRIFT_SCRIPT" ]; then
  if drift_out="$(bash "$DRIFT_SCRIPT" "$VM" 2>&1)"; then
    ok "template drift: none (repo == deployed template, instance lima.yaml consistent)"
    printf '%s\n' "$drift_out" | sed 's/^/    /'
  else
    bad "template drift detected (repo / deployed / $VM lima.yaml)"
    printf '%s\n' "$drift_out" | sed 's/^/    /'
  fi
else
  echo "  ⚪ SKIP: $DRIFT_SCRIPT missing — drift check not run"
fi

echo
echo "════════════════════════════════"
echo "RESULT: $PASS passed, $FAIL failed"
echo "════════════════════════════════"
[ "$FAIL" -eq 0 ]
