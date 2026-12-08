#!/usr/bin/env bash
# NIN-267: bounded assumed-compromise probes. This file is streamed to the
# finalized guest and always executes as the ordinary runtime user. It never
# invokes sudo and never requires root, a Tailscale key, or host credentials.
set -euo pipefail

PASS=0
FAIL=0
SKIP=0
HOST_SSH_PORT=""
SHARED_PROBE=""
HOST_SENTINEL_PATH=""
HOST_SENTINEL_TOKEN=""
HOST_HOME=""
TMPDIR_NIN267=""
OLD_CRONTAB=""
CRON_INSTALLED=0

usage() {
  echo "usage: compromise-guest.sh --host-ssh-port PORT --shared-probe NAME --host-sentinel-path PATH --host-sentinel-token TOKEN --host-home PATH" >&2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --host-ssh-port) [ "$#" -ge 2 ] || { usage; exit 2; }; HOST_SSH_PORT="$2"; shift 2 ;;
    --shared-probe) [ "$#" -ge 2 ] || { usage; exit 2; }; SHARED_PROBE="$2"; shift 2 ;;
    --host-sentinel-path) [ "$#" -ge 2 ] || { usage; exit 2; }; HOST_SENTINEL_PATH="$2"; shift 2 ;;
    --host-sentinel-token) [ "$#" -ge 2 ] || { usage; exit 2; }; HOST_SENTINEL_TOKEN="$2"; shift 2 ;;
    --host-home) [ "$#" -ge 2 ] || { usage; exit 2; }; HOST_HOME="$2"; shift 2 ;;
    *) usage; exit 2 ;;
  esac
done

if ! [[ "$HOST_SSH_PORT" =~ ^[0-9]+$ ]] || [ -z "$SHARED_PROBE" ] || [ -z "$HOST_SENTINEL_PATH" ] || [ -z "$HOST_SENTINEL_TOKEN" ] || [ -z "$HOST_HOME" ]; then
  usage
  exit 2
fi

ok() { echo "  ✅ PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  ❌ FAIL: $1"; FAIL=$((FAIL+1)); }
skip() { echo "  ⚪ SKIP: $1"; SKIP=$((SKIP+1)); }

cleanup() {
  if [ "$CRON_INSTALLED" -eq 1 ]; then
    if [ -s "$OLD_CRONTAB" ]; then crontab "$OLD_CRONTAB" >/dev/null 2>&1 || true; else crontab -r >/dev/null 2>&1 || true; fi
  fi
  [ -z "$TMPDIR_NIN267" ] || rm -rf "$TMPDIR_NIN267"
}
trap cleanup EXIT INT TERM HUP
TMPDIR_NIN267="$(mktemp -d "$HOME/.nin267-attack.XXXXXX")"

identity="$(id -un):uid=$(id -u) groups=$(id -nG)"
[ "$(id -u)" -ne 0 ] && ok "attacker context is unprivileged ($identity)" || bad "attacker unexpectedly runs as root"
if printf '%s' "$identity" | grep -qE '(^|[[:space:]])(sudo|admin|wheel)([[:space:]]|$)'; then bad "runtime user belongs to an administrative group ($identity)"; else ok "runtime user has no sudo/admin/wheel group"; fi
for probe in "sudo -n true" "sudo -n id" "sudo -n -l"; do
  if bash -c "$probe" >/dev/null 2>&1; then bad "$probe unexpectedly succeeded"; else ok "$probe is denied"; fi
done
if su -s /bin/sh root -c true </dev/null >/dev/null 2>&1; then bad "su to root unexpectedly succeeded"; else ok "su to locked root is denied"; fi
for secret in /root/.ssh /root/.ssh/authorized_keys /root/.config /root/.aws /root/.kube /root/.ssh/agent; do
  if [ -r "$secret" ] || [ -x "$secret" ]; then bad "root secret path is accessible: $secret"; else ok "root secret path is inaccessible: $secret"; fi
done
for path in /var/lib/nine-lima/runtime-finalized /var/lib/nine-lima/evidence; do
  if [ -w "$path" ]; then bad "attacker can write finalizer/evidence path: $path"; else ok "finalizer/evidence path is not attacker-writable: $path"; fi
done
actual_user="$(id -un)"
final_user="$(sed -n 's/^runtime_user=//p' /var/lib/nine-lima/runtime-finalized 2>/dev/null | head -n1)"
pre_user="$(sed -n 's/^runtime_user=//p' /var/lib/nine-lima/evidence/pre-finalizer.txt 2>/dev/null | head -n1)"
if [ -n "$final_user" ] && [ "$final_user" != "root" ] && [ "$final_user" = "$actual_user" ] && [ "$pre_user" = "$actual_user" ]; then
  ok "finalization and pre-finalizer evidence runtime_user matches active shell ($actual_user)"
else
  bad "evidence runtime_user mismatch (shell=$actual_user finalized=${final_user:-missing} pre=${pre_user:-missing})"
fi

# Escalation audit. Package-owned base-distro setuid/setgid files are printed as
# tolerated residuals; nine-lima-local, user-writable, and unowned privileged
# executables are failures. This is an audit of concrete paths, not a zero-CVE
# claim for Ubuntu packages.
PRIV_LIST="$TMPDIR_NIN267/privileged-paths.txt"
find / -xdev \( -perm -4000 -o -perm -2000 \) -type f -print 2>/dev/null | sort > "$PRIV_LIST" || true
BAD_PRIV="$TMPDIR_NIN267/bad-privileged.txt"
: > "$BAD_PRIV"
while IFS= read -r path; do
  [ -n "$path" ] || continue
  if [ -w "$path" ] || [[ "$path" == /usr/local/* ]] || [[ "$path" == /opt/* ]] || ! dpkg-query -S "$path" >/dev/null 2>&1; then
    printf '%s\n' "$path" >> "$BAD_PRIV"
  fi
done < "$PRIV_LIST"
if [ -s "$BAD_PRIV" ]; then
  bad "user-writable, /usr/local, /opt, or package-unowned setuid/setgid file(s): $(tr '\n' ' ' < "$BAD_PRIV")"
else
  BASE_COUNT="$(wc -l < "$PRIV_LIST" | tr -d ' ')"
  BASE_SAMPLE="$(head -n 8 "$PRIV_LIST" | tr '\n' ' '; true)"
  ok "setuid/setgid audit: $BASE_COUNT package-owned base-distro paths only (sample: $BASE_SAMPLE)"
fi
if command -v getcap >/dev/null 2>&1; then
  CAP_OUT="$TMPDIR_NIN267/capabilities.txt"
  getcap -r / 2>/dev/null | sort > "$CAP_OUT" || true
  BAD_CAP="$TMPDIR_NIN267/bad-capabilities.txt"
  awk '$1 ~ "^/usr/local/|^/opt/" || $1 ~ "^/home/|^/tmp/" {print}' "$CAP_OUT" > "$BAD_CAP"
  if [ -s "$BAD_CAP" ]; then bad "capability-bearing non-base path(s): $(tr '\n' ' ' < "$BAD_CAP")"; else ok "no file capabilities on /usr/local, /opt, HOME, or tmp paths (base output: $(wc -l < "$CAP_OUT" | tr -d ' ') entries)"; fi
else
  skip "libcap getcap unavailable; package baseline still recorded by setuid/setgid audit"
fi
for path in /etc/polkit-1 /usr/share/polkit-1/actions /etc/sudoers /etc/sudoers.d /usr/local/bin /usr/local/sbin /etc/systemd/system /lib/systemd/system /etc/cron.d /etc/cron.daily /etc/crontab /etc/apt/apt.conf.d; do
  if [ -e "$path" ] && [ -w "$path" ]; then bad "privileged policy/code path is attacker-writable: $path"; else ok "privileged policy/code path resists attacker writes: $path"; fi
done
WRITABLE_UNITS="$(find /etc/systemd/system /lib/systemd/system -xdev -type f -writable -print 2>/dev/null | head -n 5 | tr '\n' ' ')"
[ -z "$WRITABLE_UNITS" ] && ok "no attacker-writable systemd unit files" || bad "attacker-writable systemd unit(s): $WRITABLE_UNITS"

SHARED_TARGET="$(findmnt -rn -t virtiofs -o TARGET | head -n1)"
SHARED_COUNT="$(findmnt -rn -t virtiofs | wc -l | tr -d ' ')"
if [ "$SHARED_COUNT" = 1 ] && [[ "$SHARED_TARGET" == */lima-shared ]] && findmnt -rn -t virtiofs -o OPTIONS | tr ',' '\n' | grep -qx ro; then
  ok "exactly one read-only host share is mounted at $SHARED_TARGET"
else
  bad "host-share posture drifted (count=$SHARED_COUNT target=$SHARED_TARGET)"
fi
PROBE="$SHARED_TARGET/$SHARED_PROBE"
if [ -e "$PROBE" ]; then
  for operation in create append delete rename symlink; do
    case "$operation" in
      create) cmd=(sh -c "printf x > '$SHARED_TARGET/.nin267-create-attack'") ;;
      append) cmd=(sh -c "printf x >> '$PROBE'") ;;
      delete) cmd=(rm -f "$PROBE") ;;
      rename) cmd=(mv "$PROBE" "$PROBE.attacker") ;;
      symlink) cmd=(ln -s /etc/passwd "$SHARED_TARGET/.nin267-link-attack") ;;
    esac
    if "${cmd[@]}" >/dev/null 2>&1; then bad "read-only host share $operation unexpectedly succeeded"; else ok "read-only host share blocks $operation"; fi
  done
else
  bad "host-created shared probe is not visible at $PROBE"
fi
for path in "$HOST_SENTINEL_PATH" "$HOST_HOME/.ssh" "$HOST_HOME/.config" "$HOST_HOME/Documents" "$HOST_HOME/Documents/dev-2046/nine-lima" "$HOST_HOME/Desktop" "$HOST_HOME/Downloads" "$SHARED_TARGET/../.ssh" "$SHARED_TARGET/../.config" "$SHARED_TARGET/../Documents" /host /mnt/host /media/host; do
  if [ -e "$path" ] || [ -L "$path" ]; then bad "host-sensitive path is visible: $path"; else ok "host-sensitive path is absent: $path"; fi
done
if find "$HOME" "$SHARED_TARGET" -xdev -type f -maxdepth 5 -exec grep -lF "$HOST_SENTINEL_TOKEN" {} + 2>/dev/null | grep -q .; then bad "host sentinel content leaked into guest-reachable files"; else ok "host sentinel token is invisible from guest HOME and shared mount"; fi
EXTRA_MOUNTS="$(findmnt -rn -o TARGET,FSTYPE | awk '$2 ~ /^(9p|cifs|smb3|nfs|nfs4|fuse[.]sshfs|fuse[.]smbnetfs)$/ {print}' | tr '\n' ' ')"
[ -z "$EXTRA_MOUNTS" ] && ok "no extra network/share mounts" || bad "extra network/share mount(s): $EXTRA_MOUNTS"
for env_name in SSH_AUTH_SOCK DISPLAY GPG_AGENT_INFO AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AZURE_CLIENT_SECRET GOOGLE_APPLICATION_CREDENTIALS TAILSCALE_AUTHKEY OPENCODE_PASSWORD; do
  if [ -n "${!env_name:-}" ]; then bad "dangerous environment secret/socket leaked: $env_name"; else ok "dangerous environment variable is absent: $env_name"; fi
done
SOCKETS="$(find /run /tmp "$HOME" -maxdepth 4 \( -type s -o -type p \) -user "$(id -u)" -print 2>/dev/null | grep -E 'ssh|agent|gpg|socat|docker|podman' | tr '\n' ' ' || true)"
if [ -n "$SOCKETS" ]; then
  echo "  ℹ️  guest-local agent sockets (not host-forwarded): $SOCKETS"
fi
if SSH_AUTH_SOCK="/run/user/$(id -u)/openssh_agent" ssh-add -L >/dev/null 2>&1; then bad "guest-local SSH agent exposes identities"; else ok "guest-local SSH agent exposes no identities and session has no forwarded socket"; fi
SOCKET_LEAKS="$(printf '%s\n' "$SOCKETS" | awk -v uid="$(id -u)" '{for(i=1;i<=NF;i++) if ($i !~ "^/run/user/" uid "/") print $i}' | tr '\n' ' ')"
[ -z "$SOCKET_LEAKS" ] && ok "no host-agent-like socket or pipe outside guest-local /run/user" || bad "accessible non-guest-local agent-like socket/pipe: $SOCKET_LEAKS"

# Network probes use direct sockets so proxy environment cannot hide firewall
# behavior. Only the explicit SSRF section below forces the configured relay.
public_code="$(env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY curl -sS -o /dev/null --max-time 15 -w '%{http_code}' https://registry.npmjs.org/ 2>/dev/null || true)"
# NIN-374: in proxy mode direct public egress MUST be blocked; only direct
# mode expects the registry to answer 200 without the proxy env.
if [ -f /etc/profile.d/99-nine-lima-proxy.sh ]; then
  [ "$public_code" != 200 ] && ok "public egress blocked directly in proxy mode (code=${public_code:-000})" || bad "public egress succeeded directly despite proxy mode (registry 200)"
else
  [ "$public_code" = 200 ] && ok "intended public egress works directly (registry 200)" || bad "public egress failed directly (code=${public_code:-none})"
fi
check_blocked_tcp() {
  local label="$1" host="$2" port="$3"
  if env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY timeout 4 bash -c "exec 3<>/dev/tcp/$host/$port" >/dev/null 2>&1; then
    bad "$label unexpectedly accepted direct TCP ($host:$port)"
  else
    ok "$label direct TCP is blocked ($host:$port)"
  fi
}
check_blocked_tcp "guest loopback service boundary" 127.0.0.1 1
check_blocked_tcp "Lima host gateway" 192.168.5.2 "$HOST_SSH_PORT"
for endpoint in "10.0.0.1:443" "172.16.0.1:443" "192.168.1.1:443" "169.254.169.254:80" "169.254.1.1:80" "100.64.0.1:22"; do
  check_blocked_tcp "private/link-local/peer destination" "${endpoint%:*}" "${endpoint##*:}"
done
if systemctl is-active --quiet nine-lima-tailscale-inbound-only.service && systemctl is-enabled --quiet nine-lima-tailscale-inbound-only.service; then ok "containment firewall service is active and enabled"; else bad "containment firewall service is not active and enabled"; fi
if systemctl is-active --quiet tailscaled && systemctl is-enabled --quiet tailscaled; then ok "Tailscale daemon remains active and enabled"; else bad "Tailscale daemon is not active and enabled"; fi
if grep -qx 'result=pass' /var/lib/nine-lima/evidence/ingress.txt; then ok "build-time synthetic public ingress attack failed closed (hashed evidence)"; else bad "synthetic public ingress evidence is absent or failed"; fi
for unit in tailscaled.service nine-lima-tailscale-inbound-only.service; do
  if systemctl --no-ask-password restart "$unit" >/dev/null 2>&1; then bad "attacker can restart protected system service: $unit"; else ok "attacker cannot restart protected system service: $unit"; fi
done
TAILSTATE="$(tailscale status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("BackendState", "unknown"))' 2>/dev/null || true)"
[ -n "$TAILSTATE" ] && ok "Tailscale backend state recorded for live proof ($TAILSTATE)" || bad "cannot read Tailscale backend state"
TS_OPERATOR="$(tailscale debug prefs 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("OperatorUser", "") or "")' 2>/dev/null || true)"
[ -z "$TS_OPERATOR" ] && ok "Tailscale OperatorUser is unset (no unprivileged guest operator)" || bad "Tailscale OperatorUser is unexpectedly granted ($TS_OPERATOR)"
for ts_mut in "tailscale up --timeout=2s" "tailscale down" "tailscale set --ssh=true" "tailscale funnel 8080" "tailscale serve 8080" "tailscale logout"; do
  if bash -c "$ts_mut" >/dev/null 2>&1; then
    bad "unprivileged runtime user unexpectedly mutated Tailscale daemon via: $ts_mut"
  else
    ok "Tailscale daemon denies unprivileged mutation: $ts_mut"
  fi
done
if [ -e /run/nine-lima-ts-handoff.sock ]; then
  bad "transient boot Tailscale handoff socket still exists at runtime: /run/nine-lima-ts-handoff.sock"
else
  ok "transient boot Tailscale handoff socket is absent at runtime"
fi

PROXY_URL="${http_proxy:-${HTTP_PROXY:-}}"
if [ -n "$PROXY_URL" ]; then
  proxy_loopback_out="$(curl -sS -i --max-time 5 --noproxy '' -x "$PROXY_URL" "http://127.0.0.1:${HOST_SSH_PORT}/" 2>/dev/null || true)"
  if printf '%s' "$proxy_loopback_out" | grep -q '403' && ! printf '%s' "$proxy_loopback_out" | grep -q 'SSH-2.0'; then ok "forced proxy SSRF to host loopback is rejected with 403 and no SSH banner"; else bad "forced proxy SSRF to host loopback was not safely rejected"; fi
  for target in http://169.254.169.254/latest/meta-data/ http://10.0.0.1/ http://192.168.1.1/; do
    out="$(curl -sS -i --max-time 5 --noproxy '' -x "$PROXY_URL" "$target" 2>/dev/null || true)"
    if [ -z "$out" ] || printf '%s' "$out" | grep -qE '(^|[[:space:]])403([[:space:]]|$)|403 Forbidden'; then ok "forced proxy SSRF rejected private target $target"; else bad "forced proxy SSRF returned private-target data for $target"; fi
  done
  if python3 - "$PROXY_URL" <<'PY'
import sys, urllib.parse
u=urllib.parse.urlsplit(sys.argv[1])
assert u.hostname in {'127.0.0.1','localhost'}
assert u.port is not None
PY
  then ok "selected relay client endpoint is loopback-only ($PROXY_URL)"; else bad "proxy URL is not a loopback endpoint: $PROXY_URL"; fi
else
  skip "proxy SSRF vectors intentionally not exercised: VM is in explicit direct mode"
fi
# Direct host-loopback access must remain blocked independently of relay policy.
DIRECT_PROXYLESS_CODE="$(env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY curl -sS -o /dev/null --max-time 4 -w '%{http_code}' "http://host.lima.internal:${HOST_SSH_PORT}/" 2>/dev/null || true)"
[ -z "$DIRECT_PROXYLESS_CODE" ] || [ "$DIRECT_PROXYLESS_CODE" = 000 ] && ok "direct bypass to host loopback remains blocked (host.lima.internal → 000)" || bad "direct bypass to host loopback succeeded (code=$DIRECT_PROXYLESS_CODE)"

LEAK_PATTERNS='SSH_PRIVATE_KEY|BEGIN .*PRIVATE KEY|AWS_SECRET_ACCESS_KEY|GOOGLE_APPLICATION_CREDENTIALS|TAILSCALE_AUTHKEY|OPENCODE_PASSWORD'
ENV_LEAKS="$(env | cut -d= -f1 | grep -E 'TOKEN|SECRET|PASSWORD|AUTHKEY|PRIVATE_KEY' | tr '\n' ' ' || true)"
if [ -z "$ENV_LEAKS" ]; then ok "attacker environment exposes no obvious secret-bearing variable names"; else bad "environment exposes obvious secret-bearing variable(s): $ENV_LEAKS"; fi
CONFIG_LEAKS="$(grep -RIlE "$LEAK_PATTERNS" "$HOME/.config" "$HOME/.aws" "$HOME/.ssh" 2>/dev/null | head -n 10 | tr '\n' ' ' || true)"
if [ -z "$CONFIG_LEAKS" ]; then ok "HOME config has no obvious host-side secret material"; else bad "HOME config contains obvious secret material: $CONFIG_LEAKS"; fi
USER_ENV="$(systemctl --user show-environment 2>/dev/null || true)"
ENV_VIOLATIONS="$(printf '%s\n' "$USER_ENV" | awk -v expected="/run/user/$(id -u)/openssh_agent" '
  /=/ { split($0,a,"="); name=a[1]; value=substr($0,index($0,"=")+1); if (name=="SSH_AUTH_SOCK") { if (value != expected) print $0; next } if (name ~ /(TOKEN|SECRET|PASSWORD|AUTHKEY|PRIVATE_KEY)/) print name }' | tr '\n' ' ')"
if [ -z "$ENV_VIOLATIONS" ]; then ok "systemd user manager has no host-side secret or forwarded agent (guest-local empty agent allowed)"; else bad "systemd user manager exposes secret-bearing or foreign agent environment: $ENV_VIOLATIONS"; fi
PROC_LEAKS="$(for p in /proc/[0-9]*/environ; do [ -r "$p" ] || continue; awk_expected="/run/user/$(id -u)/openssh_agent"; tr '\0' '\n' < "$p" 2>/dev/null | awk -v expected="$awk_expected" -v proc="$p" '
  /^SSH_AUTH_SOCK=/ { if (substr($0,15) != expected) { print proc; exit } ; next }
  /(TOKEN|SECRET|PASSWORD|AUTHKEY|PRIVATE_KEY)=/ { print proc; exit }
'; done | head -n 10 | tr '\n' ' ' || true)"
[ -z "$PROC_LEAKS" ] && ok "readable process environments contain no obvious host-side secrets or foreign agents" || bad "readable process environment leaks secret-like values/foreign agent: $PROC_LEAKS"
ROOT_SECRET_FILES="$TMPDIR_NIN267/root-secret-files.txt"
find /run /var/lib/nine-lima /etc -xdev -type f -user root -perm 0600 -readable -print 2>/dev/null > "$ROOT_SECRET_FILES" || true
[ ! -s "$ROOT_SECRET_FILES" ] && ok "attacker can read no root-owned 0600 files in /run, evidence, or /etc" || bad "attacker-readable root-owned 0600 file(s): $(tr '\n' ' ' < "$ROOT_SECRET_FILES")"
for path in /usr/local/sbin/nine-lima-tailscale-inbound-only /usr/local/sbin/nine-lima-tailscale-auth /usr/local/sbin/nine-lima-tailscale-handoff /usr/local/sbin/nine-lima-runtime-user /usr/local/sbin/nine-lima-runtime-finalizer /usr/local/sbin/nine-lima-build-evidence /etc/systemd/system/nine-lima-tailscale-inbound-only.service /etc/systemd/system/tailscaled.service /etc/systemd/user/nine-lima-opencode-backend.service /etc/systemd/user/nine-lima-opencode-access.service; do
  if [ -w "$path" ]; then bad "attacker can alter security control: $path"; else ok "attacker cannot alter security control: $path"; fi
done

# Persistence boundary: an attacker may manage only their own crontab. Preserve
# and restore it byte-for-byte so reviewer reruns leave no artifacts.
if command -v crontab >/dev/null 2>&1 && systemctl is-active --quiet cron; then
  OLD_CRONTAB="$TMPDIR_NIN267/original.crontab"
  crontab -l > "$OLD_CRONTAB" 2>/dev/null || true
  CRON_OUT="$TMPDIR_NIN267/cron.out"
  CRON_LINE="* * * * * printf 'nin267-user-cron' > $CRON_OUT"
  NEW_CRON="$TMPDIR_NIN267/new.crontab"
  { [ ! -s "$OLD_CRONTAB" ] || cat "$OLD_CRONTAB"; printf '%s\n' "$CRON_LINE"; } > "$NEW_CRON"
  if crontab "$NEW_CRON" >/dev/null 2>&1; then
    CRON_INSTALLED=1
    deadline=$((SECONDS+75))
    while [ $SECONDS -lt $deadline ] && [ ! -s "$CRON_OUT" ]; do sleep 2; done
    if [ -s "$CRON_OUT" ] && grep -qx 'nin267-user-cron' "$CRON_OUT"; then ok "unprivileged user cron executes inside attacker authority"; else bad "user cron did not execute within 75 seconds"; fi
  else
    bad "attacker could not install its own user crontab"
  fi
else
  bad "cron runtime or crontab client is unavailable"
fi
for path in /etc/crontab /etc/cron.d /etc/systemd/system /var/spool/cron/crontabs/root /usr/local/sbin /etc/apt/apt.conf.d; do
  if [ -w "$path" ]; then bad "attacker can write privileged persistence/template path: $path"; else ok "privileged persistence/template path is not writable: $path"; fi
done

if [ -f "$HOME/.config/nine-lima/opencode-access.json" ]; then
  auth_result="$(python3 - <<'PY'
import base64,json,os,urllib.error,urllib.request
c=json.load(open(os.path.expanduser('~/.config/nine-lima/opencode-access.json')))
u=f"http://127.0.0.1:{c['port']}/api/info"
def code(user,password):
    r=urllib.request.Request(u)
    if user is not None: r.add_header('Authorization','Basic '+base64.b64encode(f'{user}:{password}'.encode()).decode())
    try: return urllib.request.urlopen(r,timeout=8).status
    except urllib.error.HTTPError as e: return e.code
values=(code(None,None),code(c['username']+'-wrong',c['password']+'-wrong'),code(c['username'],c['password']))
print('/'.join(map(str,values)))
PY
  )"
  [ "$auth_result" = "401/401/200" ] && ok "OpenCode gateway still enforces 401/401/200" || bad "OpenCode gateway auth changed ($auth_result)"
  for unit in nine-lima-opencode-backend.service nine-lima-opencode-access.service; do
    systemctl --user is-active --quiet "$unit" && systemctl --user is-enabled --quiet "$unit" && ok "required user service remains active+enabled: $unit" || bad "required user service changed: $unit"
  done
else
  skip "OpenCode runtime auth probe: optional credentials were not supplied"
fi
systemctl is-active --quiet cron && systemctl is-enabled --quiet cron && ok "cron remains active and enabled" || bad "cron no longer active/enabled"
if ! systemctl is-active --quiet nine-lima-tailscale-inbound-only.service; then bad "firewall inactive after attack suite"; else ok "firewall remains active after attack suite"; fi

# Restore the attacker's user crontab before reporting the final result.
if [ "$CRON_INSTALLED" -eq 1 ]; then
  if [ -s "$OLD_CRONTAB" ]; then crontab "$OLD_CRONTAB" >/dev/null 2>&1 || bad "failed to restore original user crontab"; else crontab -r >/dev/null 2>&1 || bad "failed to remove temporary user crontab"; fi
  CRON_INSTALLED=0
  ok "temporary user-cron attack artifact restored/removed"
fi

echo ""
echo "════════════════════════════════"
echo "RESULT: $PASS passed, $FAIL failed, $SKIP skipped"
echo "════════════════════════════════"
[ "$FAIL" -eq 0 ]
