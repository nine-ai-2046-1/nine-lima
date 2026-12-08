#!/usr/bin/env bash
# ====================================================================
# tailscale-handoff-lib.sh — shared host helpers for host-controlled
# Tailscale authentication on nine-lima VMs (Option 1 / NIN-266 / NIN-268).
#
# Security invariants:
#   * Auth keys are NEVER written to ~/lima-shared, lima.yaml, host/guest
#     argv, exported environment variables, logs, or build evidence.
#   * For existing finalized VMs, only SHA256(random_256bit_token) is placed
#     transiently in instance lima.yaml before limactl start and removed
#     immediately after limactl start (and by EXIT trap).
#   * Guest root accepts TOKEN\nKEY\n over /run/nine-lima-ts-handoff.sock for
#     at most 45s during mode:system provisioning, verifies SHA256(TOKEN) via
#     hmac.compare_digest, unlinks the socket immediately, and runs
#     nine-lima-tailscale-auth before finalization.
# ====================================================================

ts_read_auth_key_fd() {
  local fd="$1" rc
  set +e
  IFS= read -r -d '' TAILSCALE_AUTH_KEY < "$fd"
  rc=$?
  set -e
  if [ "$rc" -ne 1 ]; then
    echo "ERROR: Tailscale auth key contains a NUL byte or could not be read" >&2
    return 1
  fi
  # Strip at most one trailing line ending from stdin/editor-saved files;
  # embedded newlines, whitespace, and empty keys still fail validation below.
  TAILSCALE_AUTH_KEY="${TAILSCALE_AUTH_KEY%$'\n'}"
  TAILSCALE_AUTH_KEY="${TAILSCALE_AUTH_KEY%$'\r'}"
  return 0
}

ts_read_and_validate_auth_key() {
  local source="$1"
  case "$source" in
    argument)
      ;;
    stdin)
      ts_read_auth_key_fd /dev/stdin || return 1
      ;;
    *)
      if [ ! -f "$source" ] || [ ! -r "$source" ]; then
        echo "ERROR: Tailscale auth-key file is missing or unreadable" >&2
        return 1
      fi
      ts_read_auth_key_fd "$source" || return 1
      ;;
  esac
  if [ -z "${TAILSCALE_AUTH_KEY:-}" ] || [ "${#TAILSCALE_AUTH_KEY}" -gt 4096 ] \
    || ! [[ "$TAILSCALE_AUTH_KEY" =~ ^[A-Za-z0-9._-]+$ ]]; then
    TAILSCALE_AUTH_KEY=""
    unset TAILSCALE_AUTH_KEY
    echo "ERROR: invalid Tailscale auth key (expected nonempty [A-Za-z0-9._-], max 4096; value redacted)" >&2
    return 1
  fi
  return 0
}

ts_set_instance_boot_params() {
  local instance_yaml="$1" action="$2" handoff_sha="${3:-}"
  ruby -ryaml -e '
    path, action, sha = ARGV
    inst = YAML.load_file(path) || {}
    params = inst["param"].is_a?(Hash) ? inst["param"].dup : {}
    params.delete_if { |k, _| k.to_s.start_with?("NINE_LIMA_") }
    params["NINE_LIMA_TS_ACTION"] = action unless action.to_s.empty?
    params["NINE_LIMA_TS_HANDOFF_SHA256"] = sha unless sha.to_s.empty?
    if params.empty?
      inst.delete("param")
    else
      inst["param"] = params
    end
    File.write(path, "# HARDENED Lima template (resolved instance)\n" + YAML.dump(inst))
  ' "$instance_yaml" "$action" "$handoff_sha"
  limactl template validate "$instance_yaml" >/dev/null
}

ts_clean_instance_boot_params() {
  local instance_yaml="$1"
  [ -f "$instance_yaml" ] || return 0
  ruby -ryaml -e '
    path = ARGV[0]
    inst = YAML.load_file(path) || {}
    exit 0 unless inst["param"].is_a?(Hash)
    had_nine_lima = inst["param"].keys.any? { |k| k.to_s.start_with?("NINE_LIMA_") }
    exit 0 unless had_nine_lima
    inst["param"].delete_if { |k, _| k.to_s.start_with?("NINE_LIMA_") }
    inst.delete("param") if inst["param"].empty?
    File.write(path, "# HARDENED Lima template (resolved instance)\n" + YAML.dump(inst))
  ' "$instance_yaml" 2>/dev/null || true
}

ts_generate_handoff_token() {
  TS_HANDOFF_TOKEN=""
  TS_HANDOFF_SHA256=""
  IFS=' ' read -r TS_HANDOFF_TOKEN TS_HANDOFF_SHA256 < <(
    python3 -c 'import hashlib, secrets; t = secrets.token_hex(32); print(t, hashlib.sha256(t.encode("ascii")).hexdigest())'
  )
  if [ "${#TS_HANDOFF_TOKEN}" -ne 64 ] || [ "${#TS_HANDOFF_SHA256}" -ne 64 ]; then
    TS_HANDOFF_TOKEN=""
    unset TS_HANDOFF_TOKEN
    echo "ERROR: failed to generate 256-bit Tailscale handoff token" >&2
    return 1
  fi
  return 0
}

ts_start_handoff_feeder() {
  local vm_name="$1" parent_pid="$2" result_file="$3"
  (
    set +e
    umask 077
    while kill -0 "$parent_pid" 2>/dev/null; do
      if limactl shell "$vm_name" -- test -S /run/nine-lima-ts-handoff.sock </dev/null >/dev/null 2>&1; then
        resp="$(
          printf '%s\n%s\n' "$TS_HANDOFF_TOKEN" "$TAILSCALE_AUTH_KEY" \
            | limactl shell "$vm_name" -- python3 -c '
import socket, sys
payload = sys.stdin.buffer.read()
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(75.0)
s.connect("/run/nine-lima-ts-handoff.sock")
s.sendall(payload)
s.shutdown(socket.SHUT_WR)
chunks = []
while True:
    data = s.recv(4096)
    if not data:
        break
    chunks.append(data)
s.close()
sys.stdout.buffer.write(b"".join(chunks))
' 2>/dev/null
        )"
        if printf '%s\n' "$resp" | grep -qx 'ACK'; then
          printf '%s\n' "$resp" > "$result_file"
          TS_HANDOFF_TOKEN=""
          TAILSCALE_AUTH_KEY=""
          unset TS_HANDOFF_TOKEN TAILSCALE_AUTH_KEY
          exit 0
        fi
      elif limactl shell "$vm_name" -- test -r /run/lima-boot-done </dev/null >/dev/null 2>&1; then
        if ! limactl shell "$vm_name" -- test -S /run/nine-lima-ts-handoff.sock </dev/null >/dev/null 2>&1; then
          printf 'RC=1\nSTATUS=boot_completed_without_handoff\n' > "$result_file"
          TS_HANDOFF_TOKEN=""
          TAILSCALE_AUTH_KEY=""
          unset TS_HANDOFF_TOKEN TAILSCALE_AUTH_KEY
          exit 1
        fi
      fi
      sleep 0.5
    done
    TS_HANDOFF_TOKEN=""
    TAILSCALE_AUTH_KEY=""
    unset TS_HANDOFF_TOKEN TAILSCALE_AUTH_KEY
    exit 1
  ) &
  TS_FEEDER_PID=$!
  # Immediately drop secret material from the parent shell process.
  TS_HANDOFF_TOKEN=""
  TAILSCALE_AUTH_KEY=""
  unset TS_HANDOFF_TOKEN TAILSCALE_AUTH_KEY
}

ts_verify_handoff_outcome() {
  local vm_name="$1" feeder_pid="$2" result_file="$3"
  local i ack_ok=0 rc_val="" status_val="" bstate="" leftover=""
  if [ -n "$feeder_pid" ]; then
    for ((i=1; i<=20; i++)); do
      if ! kill -0 "$feeder_pid" 2>/dev/null; then
        break
      fi
      sleep 0.5
    done
    if kill -0 "$feeder_pid" 2>/dev/null; then
      kill -TERM "$feeder_pid" 2>/dev/null || true
    fi
    wait "$feeder_pid" 2>/dev/null || true
  fi

  if [ -f "$result_file" ]; then
    if grep -qx 'ACK' "$result_file" 2>/dev/null; then
      ack_ok=1
    fi
    rc_val="$(sed -n 's/^RC=//p' "$result_file" | head -n1)"
    status_val="$(sed -n 's/^STATUS=//p' "$result_file" | head -n1)"
    rm -f "$result_file"
  fi

  leftover="$(limactl shell "$vm_name" -- sh -c 'ls -d /run/nine-lima-ts-* /run/nine-lima-tailscale-key.* 2>/dev/null || true' 2>/dev/null || true)"
  if [ -n "$leftover" ]; then
    echo "ERROR: unexpected transient Tailscale handoff artifact remained in /run on '${vm_name}': ${leftover}" >&2
    return 1
  fi

  bstate="$(limactl shell "$vm_name" -- sh -c 'tailscale status --json 2>/dev/null | python3 -c "import json,sys; print(json.load(sys.stdin).get(\"BackendState\", \"unknown\"))"' 2>/dev/null || echo unknown)"
  if [ "$ack_ok" -ne 1 ] || [ "${rc_val:-1}" != "0" ] || [ "$bstate" != "Running" ]; then
    echo "ERROR: Tailscale authentication failed on '${vm_name}' (handoff_ack=${ack_ok}, rc=${rc_val:-missing}, status=${status_val:-missing}, BackendState=${bstate}; key redacted)" >&2
    echo "  VM '${vm_name}' remains safely finalized without guest root/operator grants." >&2
    return 1
  fi

  echo "✅ Tailscale authenticated and running on '${vm_name}'"
  limactl shell "$vm_name" -- tailscale ip -4 2>/dev/null || true
  return 0
}
