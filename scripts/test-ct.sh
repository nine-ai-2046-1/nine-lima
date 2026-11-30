#!/usr/bin/env bash
# Local checks for hardened-ct / create-vm-ct. No VM is started.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib-ct.sh
. "$ROOT/scripts/lib-ct.sh"

PASS=0
FAIL=0
ok() { echo "ok: $1"; PASS=$((PASS + 1)); }
bad() { echo "FAIL: $1" >&2; FAIL=$((FAIL + 1)); }

LAST_OUT=""
expect_fail() {
  local name="$1"
  shift
  set +e
  LAST_OUT="$("$@" 2>&1)"
  local rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    bad "$name (exit 0)"
    printf '%s\n' "$LAST_OUT" | head -n 30 >&2
  else
    ok "$name"
  fi
}

echo "== bash -n =="
for f in "$ROOT"/scripts/*.sh "$ROOT"/bin/lima-cli; do
  bash -n "$f"
done
ok "bash -n"

echo "== help =="
"$ROOT/bin/lima-cli" help >/dev/null
"$ROOT/scripts/create-vm-ct.sh" --help >/dev/null
"$ROOT/scripts/verify-vm-ct.sh" --help >/dev/null
"$ROOT/bin/lima-cli" create-vm-ct --help >/dev/null
ok "help exits 0"

help_text="$("$ROOT/bin/lima-cli" help)"
ct_help="$("$ROOT/scripts/create-vm-ct.sh" --help)"
for flag in --domain --human-hostname --api-hostname --account-id --zone-id --tunnel-name --tunnel-id --tunnel-token-file --access-email --access-idp --access-client-id --access-client-secret-file --allow-qemu --apply-qemu-isolation; do
  printf '%s\n' "$help_text" | grep -q -- "$flag" || { bad "lima-cli help missing $flag"; continue; }
  printf '%s\n' "$ct_help" | grep -q -- "$flag" || { bad "create-vm-ct help missing $flag"; continue; }
  ok "help has $flag"
done

echo "== validators =="
ct_validate_port 4096 && ok "port 4096" || bad "port 4096"
ct_validate_port 80 && bad "port 80 should fail" || ok "port 80 rejected"
ct_validate_port 49374 && bad "port 49374 should fail" || ok "port 49374 rejected"
ct_validate_idp "one-time-pin+independent-mfa" && ok "idp accepted" || bad "idp accepted"
ct_validate_idp "bypass" && bad "bypass should fail" || ok "bypass rejected"
ct_identity_is_example domain example.com && ok "example.com is placeholder" || bad "example.com"
ct_identity_is_example domain cloud.example && bad "cloud.example flagged" || ok "cloud.example not placeholder"

echo "== qemu render =="
rendered="$(mktemp)"
ct_render_qemu_yaml "$ROOT/templates/hardened-ct.yaml" "$rendered"
grep -q '^vmType: qemu$' "$rendered" && ok "qemu vmType" || bad "qemu vmType"
if grep -E -q '^[[:space:]]*hostLoopback:' "$rendered"; then
  bad "qemu yaml still has hostLoopback"
else
  ok "qemu yaml omits hostLoopback"
fi
grep -q 'guestIPMustBeZero: false' "$rendered" && ok "qemu keeps port ignore" || bad "qemu port ignore"
grep -q 'propagateProxyEnv: false' "$rendered" && ok "qemu keeps propagateProxyEnv" || bad "propagateProxyEnv"
grep -q 'location: "~/lima-shared"' "$rendered" && ok "qemu keeps mount" || bad "qemu mount"
rm -f "$rendered"

grep -q '^vmType: vz$' "$ROOT/templates/hardened-ct.yaml" && ok "ct template stays vz" || bad "ct template vmType"
grep -q 'hostLoopback: false' "$ROOT/templates/hardened-ct.yaml" && ok "ct template hostLoopback false" || bad "ct hostLoopback"
grep -q '^vmType: vz$' "$ROOT/templates/hardened.yaml" && ok "hardened stays vz" || bad "hardened vmType"
grep -q 'hostLoopback: true' "$ROOT/templates/hardened.yaml" && ok "hardened hostLoopback true" || bad "hardened hostLoopback"
if grep -E -q -- '--token[[:space:]]|TUNNEL_TOKEN=' "$ROOT/templates/cloudflared-nine-lima.service"; then
  bad "systemd unit embeds a token argument"
else
  ok "systemd unit has no token argument"
fi
grep -q -- '--token-file /etc/cloudflared/tunnel.token' "$ROOT/templates/cloudflared-nine-lima.service" && ok "systemd unit uses token-file" || bad "systemd unit token-file"

echo "== nft rules =="
rules="$("$ROOT/scripts/qemu-host-isolate.sh" --print-rules)"
for cidr in "127.0.0.0/8" "172.17.0.0/16" "172.30.0.0/24" "::1" "fe80::/10"; do
  printf '%s\n' "$rules" | grep -q -- "$cidr" && ok "rule $cidr" || bad "rule $cidr"
done
printf '%s\n' "$rules" | grep -q 'established,related' && ok "rule established" || bad "rule established"
printf '%s\n' "$rules" | grep -q 'dport 53' && ok "rule dns" || bad "rule dns"
if grep -q 'chmod' "$ROOT/scripts/qemu-host-isolate.sh"; then
  bad "isolate script contains chmod"
else
  ok "isolate script does not chmod"
fi

echo "== repo has no tunnel jwt =="
if grep -R -E -n 'eyJ[A-Za-z0-9_-]{20,}' --exclude-dir=.git "$ROOT" >/tmp/ct-eyj.txt; then
  bad "found eyJ token-like string"
  cat /tmp/ct-eyj.txt >&2
else
  ok "no eyJ token-like string"
fi
rm -f /tmp/ct-eyj.txt

echo "== CLI rejection =="
tmp="$(mktemp -d)"
token="$tmp/tunnel.token"
secret="$tmp/access.secret"
# Long single-line stand-ins. Not a real credential.
python3 - <<PY
from pathlib import Path
Path("$token").write_text("SENTINELTOKENVALUE_DO_NOT_LEAK_" + ("a"*48))
Path("$secret").write_text("SENTINELSECRET_DO_NOT_LEAK_" + ("b"*48))
PY
chmod 600 "$token" "$secret"

common=(
  "$ROOT/scripts/create-vm-ct.sh" ct-test --non-interactive
  --domain example.com
  --human-hostname opencode-my-vm.example.com
  --api-hostname opencode-my-vm-api.example.com
  --account-id 00000000000000000000000000000000
  --zone-id 00000000000000000000000000000000
  --tunnel-name opencode-my-vm
  --tunnel-id 00000000-0000-4000-8000-000000000000
  --tunnel-token-file "$token"
  --access-email operator@example.com
  --access-idp one-time-pin+independent-mfa
  --access-client-id 00000000000000000000000000000000.access
  --access-client-secret-file "$secret"
)

expect_fail "missing flags" "$ROOT/scripts/create-vm-ct.sh" ct-test --non-interactive
printf '%s\n' "$LAST_OUT" | grep -q '缺少必要參數' && ok "missing flags message" || bad "missing flags message"

expect_fail "placeholder ids refused" "${common[@]}"
printf '%s\n' "$LAST_OUT" | grep -q '示意' && ok "placeholder message" || bad "placeholder message"
if printf '%s\n' "$LAST_OUT" | grep -q 'SENTINELTOKENVALUE_DO_NOT_LEAK_'; then
  bad "placeholder run leaked token"
else
  ok "placeholder run did not leak token"
fi
if [ -d "${HOME}/.config/lima-cli/vms/ct-test" ]; then
  bad "placeholder run wrote state"
else
  ok "placeholder run wrote no state"
fi

expect_fail "bypass idp" "$ROOT/scripts/create-vm-ct.sh" ct-test --non-interactive \
  --domain example.com --human-hostname a.example.com --api-hostname b.example.com \
  --account-id 00000000000000000000000000000000 --zone-id 00000000000000000000000000000000 \
  --tunnel-name t --tunnel-id 00000000-0000-4000-8000-000000000000 \
  --tunnel-token-file "$token" --access-email operator@example.com --access-idp bypass \
  --access-client-id 00000000000000000000000000000000.access --access-client-secret-file "$secret"
printf '%s\n' "$LAST_OUT" | grep -qi 'bypass' && ok "bypass message" || bad "bypass message"

expect_fail "bad port" "$ROOT/scripts/create-vm-ct.sh" ct-test --non-interactive \
  --domain example.com --human-hostname a.example.com --api-hostname b.example.com \
  --account-id 00000000000000000000000000000000 --zone-id 00000000000000000000000000000000 \
  --tunnel-name t --tunnel-id 00000000-0000-4000-8000-000000000000 \
  --tunnel-token-file "$token" --access-email operator@example.com \
  --access-idp one-time-pin+independent-mfa \
  --access-client-id 00000000000000000000000000000000.access \
  --access-client-secret-file "$secret" --service-port 80
printf '%s\n' "$LAST_OUT" | grep -q 'service-port' && ok "bad port message" || bad "bad port message"

expect_fail "hostname outside zone" "$ROOT/scripts/create-vm-ct.sh" ct-test --non-interactive \
  --domain example.com --human-hostname opencode.other.test --api-hostname api.other.test \
  --account-id 0123456789abcdef0123456789abcdef --zone-id fedcba9876543210fedcba9876543210 \
  --tunnel-name t --tunnel-id 11111111-2222-4333-8444-555555555555 \
  --tunnel-token-file /no/such/token --access-email person@cloud.example \
  --access-idp one-time-pin+independent-mfa \
  --access-client-id abcdef0123456789abcdef0123456789.access \
  --access-client-secret-file /no/such/secret
printf '%s\n' "$LAST_OUT" | grep -q '唔屬於 zone' && ok "zone mismatch message" || bad "zone mismatch message"

dry="$("${common[@]}" --dry-run 2>&1)"
printf '%s\n' "$dry" | grep -q 'DRY RUN' && ok "dry-run banner" || bad "dry-run banner"
printf '%s\n' "$dry" | grep -q 'vmType:         vz' && ok "dry-run vz" || bad "dry-run vz"
if printf '%s\n' "$dry" | grep -q 'SENTINELTOKENVALUE_DO_NOT_LEAK_\|SENTINELSECRET_DO_NOT_LEAK_'; then
  bad "dry-run leaked secret"
else
  ok "dry-run did not leak secret"
fi
if [ "$(uname -s)" != "Darwin" ]; then
  printf '%s\n' "$dry" | grep -q 'allow-qemu' && ok "dry-run warns non-mac" || bad "dry-run warns non-mac"
fi

expect_fail "qemu without isolation" "${common[@]}" --dry-run --allow-qemu
printf '%s\n' "$LAST_OUT" | grep -q 'apply-qemu-isolation' && ok "qemu requires isolation flag" || bad "qemu requires isolation flag"
if printf '%s\n' "$LAST_OUT" | grep -q 'SENTINELTOKENVALUE_DO_NOT_LEAK_'; then
  bad "qemu flag run leaked token"
else
  ok "qemu flag run did not leak token"
fi

inline="$("$ROOT/scripts/create-vm-ct.sh" ct-test --dry-run --non-interactive \
  --domain example.com \
  --human-hostname opencode-my-vm.example.com \
  --api-hostname opencode-my-vm-api.example.com \
  --account-id 00000000000000000000000000000000 \
  --zone-id 00000000000000000000000000000000 \
  --tunnel-name opencode-my-vm \
  --tunnel-id 00000000-0000-4000-8000-000000000000 \
  --tunnel-token SENTINELTOKENVALUE_DO_NOT_LEAK_INLINE_aaaaaaaaaaaaaaaaaaaaaaaa \
  --access-email operator@example.com \
  --access-idp one-time-pin+independent-mfa \
  --access-client-id 00000000000000000000000000000000.access \
  --access-client-secret-file "$secret" 2>&1)"
printf '%s\n' "$inline" | grep -q 'shell history' && ok "inline token warns history" || bad "inline token warns history"
if printf '%s\n' "$inline" | grep -q 'SENTINELTOKENVALUE_DO_NOT_LEAK_INLINE_'; then
  bad "inline token echoed"
else
  ok "inline token not echoed"
fi

addr='[::1]:4096'
PORT=4096
case "$addr" in
  127.0.0.1:"$PORT"|\[::1\]:"$PORT"|\[::ffff:127.0.0.1\]:"$PORT") ok "ipv6 loopback pattern" ;;
  *) bad "ipv6 loopback pattern" ;;
esac

rm -rf "$tmp"
echo
echo "RESULT: ${PASS} passed, ${FAIL} failed"
[ "$FAIL" -eq 0 ]
