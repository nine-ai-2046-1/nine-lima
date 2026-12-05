#!/usr/bin/env bash
# Stdin contract for create-vm.sh's new_vm_pre_finalize_sudo.
#
# Real limactl shell forwards its stdin into the guest even for a remote
# command that never reads it. A finalized-state probe in front of a piped
# secret therefore drains the pipe, and the payload command sees EOF.
# This test stubs that draining client. It does not start Lima, open a
# network connection, or use a real credential.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/scripts/create-vm.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; }

[ -f "$SRC" ] || fail "missing $SRC"

extracted="$(awk '
  /^new_vm_pre_finalize_sudo\(\) \{/ { collecting = 1 }
  collecting {
    print
    depth += gsub(/\{/, "{")
    depth -= gsub(/\}/, "}")
    if (depth == 0) exit
  }
' "$SRC")"
[ -n "$extracted" ] || fail "new_vm_pre_finalize_sudo was not found in create-vm.sh"
# shellcheck disable=SC1090
eval "$extracted"
declare -F new_vm_pre_finalize_sudo >/dev/null || fail "failed to load new_vm_pre_finalize_sudo"

# Inert payload. Not a Tailscale key.
SECRET_FILE="$WORK/secret"
printf 'placeholder%.0s' {1..500} > "$SECRET_FILE"
SECRET_BYTES="$(wc -c < "$SECRET_FILE" | tr -d ' ')"
[ "$SECRET_BYTES" -gt 4096 ] || fail "fixture payload unexpectedly short"

VM_NAME="vm-stdin-contract"
VM_EXISTS=0
PROBE_RC=1
PAYLOAD_RC=0
REC="$WORK/calls"

reset_calls() {
  PROBE_RC=1
  PAYLOAD_RC=0
  rm -rf "$REC"
  mkdir -p "$REC"
}

# Drains stdin completely, the way limactl shell does. Call ids come from
# mkdir so a probe running in a subshell cannot collide with the payload.
limactl() {
  local n=1 dir
  while ! mkdir "$REC/$n" 2>/dev/null; do
    n=$((n + 1))
  done
  dir="$REC/$n"
  printf '%s\n' "$@" > "$dir/args"
  cat > "$dir/stdin"
  if [ "${1:-}" = "shell" ] && [ "${4:-}" = "test" ]; then
    return "$PROBE_RC"
  fi
  return "$PAYLOAD_RC"
}

call_count() {
  find "$REC" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' '
}

stdin_bytes() {
  wc -c < "$REC/$1/stdin" | tr -d ' '
}

assert_probe_saw_nothing() {
  [ "$(stdin_bytes 1)" -eq 0 ] || fail "$1: probe consumed stdin ($(stdin_bytes 1) bytes)"
  grep -qx 'test' "$REC/1/args" || fail "$1: first limactl was not the finalized probe"
  grep -qx '/var/lib/nine-lima/runtime-finalized' "$REC/1/args" || fail "$1: probe path missing"
}

assert_payload_saw_secret() {
  [ "$(call_count)" -eq 2 ] || fail "$1: expected 2 limactl calls, got $(call_count)"
  cmp -s "$SECRET_FILE" "$REC/2/stdin" || fail "$1: payload stdin has $(stdin_bytes 2) bytes, want $SECRET_BYTES"
  grep -qx 'sudo' "$REC/2/args" || fail "$1: payload was not sudo"
  grep -qx -- '-n' "$REC/2/args" || fail "$1: payload sudo was not -n"
}

assert_stderr_has_no_secret() {
  if grep -q 'placeholder' "$1"; then
    fail "stderr contained the piped payload"
  fi
}

# The fixture must reproduce the bug. A probe that inherits the pipe
# leaves the payload with an empty stdin. If this ever stops failing,
# the assertions below no longer prove the wrapper.
buggy_pre_finalize_sudo() {
  [ "$VM_EXISTS" = 0 ] || return 1
  if limactl shell "$VM_NAME" -- test -e /var/lib/nine-lima/runtime-finalized >/dev/null 2>&1; then
    return 1
  fi
  limactl shell "$VM_NAME" -- sudo -n "$@"
}

reset_calls
cat "$SECRET_FILE" | buggy_pre_finalize_sudo /bin/true
[ "$(call_count)" -eq 2 ] || fail "harness: expected probe and payload"
[ "$(stdin_bytes 1)" -eq "$SECRET_BYTES" ] || fail "harness: probe did not drain the pipe"
[ "$(stdin_bytes 2)" -eq 0 ] || fail "harness: payload should see EOF after an undirected probe"
pass "fixture drains stdin on an unredirected probe"

reset_calls
stderr="$WORK/success.err"
if ! cat "$SECRET_FILE" \
  | new_vm_pre_finalize_sudo /bin/bash -lc 'exec /usr/local/sbin/nine-lima-tailscale-auth' \
  2>"$stderr"; then
  fail "piped payload should reach the helper and return success"
fi
assert_probe_saw_nothing "success"
assert_payload_saw_secret "success"
grep -qx '/bin/bash' "$REC/2/args" || fail "success: payload command missing"
grep -F -qx 'exec /usr/local/sbin/nine-lima-tailscale-auth' "$REC/2/args" \
  || fail "success: auth helper argv missing"
assert_stderr_has_no_secret "$stderr"
pass "piped secret bypasses the finalized probe and reaches the payload"

reset_calls
PAYLOAD_RC=9
stderr="$WORK/payload-fail.err"
if cat "$SECRET_FILE" \
  | new_vm_pre_finalize_sudo /bin/bash -lc 'exec /usr/local/sbin/nine-lima-tailscale-auth' \
  2>"$stderr"; then
  fail "payload failure must surface to the caller"
fi
assert_probe_saw_nothing "payload-fail"
assert_payload_saw_secret "payload-fail"
assert_stderr_has_no_secret "$stderr"
pass "payload non-zero status still receives the full stdin"

reset_calls
VM_EXISTS=1
stderr="$WORK/existing.err"
if cat "$SECRET_FILE" \
  | new_vm_pre_finalize_sudo /bin/bash -lc 'exec /usr/local/sbin/nine-lima-tailscale-auth' \
  2>"$stderr"; then
  fail "existing VM must reject privileged bootstrap"
fi
[ "$(call_count)" -eq 0 ] || fail "existing VM rejection invoked limactl"
grep -q 'privileged bootstrap rejected for an existing VM' "$stderr" \
  || fail "existing VM rejection did not explain itself"
assert_stderr_has_no_secret "$stderr"
VM_EXISTS=0
pass "existing VM returns before any limactl reads stdin"

reset_calls
PROBE_RC=0
stderr="$WORK/finalized.err"
if cat "$SECRET_FILE" \
  | new_vm_pre_finalize_sudo /bin/bash -lc 'exec /usr/local/sbin/nine-lima-tailscale-auth' \
  2>"$stderr"; then
  fail "finalized VM must reject privileged bootstrap"
fi
[ "$(call_count)" -eq 1 ] || fail "finalized rejection should probe once and not run the payload (calls=$(call_count))"
assert_probe_saw_nothing "finalized"
grep -q 'privileged bootstrap rejected because this VM is finalized' "$stderr" \
  || fail "finalized rejection did not explain itself"
assert_stderr_has_no_secret "$stderr"
pass "finalized probe does not consume the pipe and does not run the payload"

reset_calls
stderr="$WORK/direct.err"
if ! new_vm_pre_finalize_sudo /usr/local/sbin/nine-lima-build-evidence </dev/null 2>"$stderr"; then
  fail "direct non-secret call should still run the payload"
fi
assert_probe_saw_nothing "direct"
[ "$(call_count)" -eq 2 ] || fail "direct: expected 2 limactl calls, got $(call_count)"
[ "$(stdin_bytes 2)" -eq 0 ] || fail "direct: payload stdin should be empty"
grep -qx '/usr/local/sbin/nine-lima-build-evidence' "$REC/2/args" \
  || fail "direct: evidence command was not the payload"
grep -qx 'sudo' "$REC/2/args" || fail "direct: payload was not sudo"
assert_stderr_has_no_secret "$stderr"
pass "direct callers still probe then sudo, with an empty stdin"

printf 'all pre-finalize stdin contract checks passed\n'
