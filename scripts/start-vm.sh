#!/usr/bin/env bash
# ====================================================================
# start-vm — start an EXISTING nine-lima VM, wrapping limactl (NIN-291)
#
# Usage:
#   ./scripts/start-vm.sh <vm-name> [--proxy PORT]
# Example:
#   ./scripts/start-vm.sh tts-for-agent --proxy 9999
#
# The user never types limactl: start-vm wraps the equivalent
# `limactl start <name>` flow plus the nine-lima start steps (NIN-273):
#   marker write (from --proxy ONLY, never probed — Decision 2026-12-02)
#   → proxy.sh ensure [--wait] (relay + ssh -R tunnel, or teardown when
#     the marker is absent)
#   → limactl start <name>
#   → proxy.sh ensure (foreground idempotent re-check)
#   → guest converge re-run (writes/clears apt + profile.d +
#     /etc/environment proxy config per the marker)
#   → proxy.sh sync-env (ControlMaster + systemd user-manager carriers)
#
# --proxy is optional and validated exactly like create-vm: integer
# 1–65535, port 7891 reserved for the SSRF relay, NO default, NO
# fallback, NO auto-detect (D-005). Validation runs BEFORE any side
# effect (marker write, instance lima.yaml patch, limactl start) — an
# invalid port can never half-configure the proxy path. Without the
# flag the marker is `absent`: direct network, and converge clears any
# stale guest proxy config (tunnel + relay torn down).
#
# This command only STARTS existing VMs. Creating one is create-vm's
# job: lima-cli create-vm <name> [--proxy <port>].
# ====================================================================
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"

usage() {
  cat <<'EOF'
Usage: ./scripts/start-vm.sh <vm-name> [--proxy PORT]

  <vm-name>     Name of an existing Lima VM (required).
                Create it first with ./scripts/create-vm.sh <vm-name>.
  --proxy PORT  Route all guest outbound through the host proxy on PORT
                (integer 1-65535; 7891 reserved for the SSRF relay).
                No default, no fallback, never auto-detected
                (Decision 2026-12-02). Omit for direct network.
  -h, --help    Show this help

Examples:
  ./scripts/start-vm.sh tts-for-agent --proxy 9999
  ./scripts/start-vm.sh tts-for-agent            # direct outbound

Or via the CLI: lima-cli start-vm <vm-name> [--proxy PORT]
EOF
}

case "${1:-}" in -h|--help) usage; exit 0 ;; esac
[ $# -ge 1 ] || { usage >&2; exit 1; }
VM_NAME="$1"; shift
case "$VM_NAME" in
  -*) echo "ERROR: first argument must be the VM name, got '${VM_NAME}'" >&2; usage >&2; exit 1 ;;
esac

PROXY_GIVEN=0; PROXY_PORT_OPT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --proxy)
      if [ $# -lt 2 ]; then
        echo "ERROR: --proxy requires a port (integer 1-65535)" >&2
        exit 1
      fi
      PROXY_GIVEN=1; PROXY_PORT_OPT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
done

# NIN-291 / NIN-273 (Decision 2026-12-02): --proxy is the only switch.
# An invalid port must fail clearly BEFORE any side effect (marker write,
# instance lima.yaml patch, limactl start) — never half-configured, no
# default, no fallback, no auto-detect. 7891 is the SSRF relay's reserved
# port (proxy.sh marker rejects it again — defence in depth).
if [ "$PROXY_GIVEN" = 1 ]; then
  if ! printf '%s' "$PROXY_PORT_OPT" | grep -qE '^[1-9][0-9]{0,4}$' \
    || [ "$PROXY_PORT_OPT" -gt 65535 ] || [ "$PROXY_PORT_OPT" = "7891" ]; then
    echo "ERROR: invalid --proxy: '${PROXY_PORT_OPT}' — expected an integer 1-65535 (7891 is reserved for the SSRF relay)" >&2
    echo "  no default, no fallback, no auto-detect (Decision 2026-12-02)" >&2
    exit 1
  fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 1) limactl must exist
if ! command -v limactl >/dev/null 2>&1; then
  echo "ERROR: limactl not found — run: $SCRIPT_DIR/install-lima.sh" >&2
  exit 1
fi

# 2) The VM must already EXIST (read-only check — no side effects).
#    start-vm never creates: creation is create-vm's boundary (resource
#    flags, skill install, verification). The user still never types
#    limactl either way.
if ! limactl list --format '{{.Name}}' 2>/dev/null \
  | awk -v n="$VM_NAME" '$1==n {found=1} END{exit !found}'; then
  echo "ERROR: VM '${VM_NAME}' does not exist — start-vm only starts existing VMs" >&2
  echo "  create it first: lima-cli create-vm ${VM_NAME} [--proxy <port>]" >&2
  exit 1
fi

# 3) NIN-273: write the marker (sole information source = the --proxy
#    flag, NEVER probed — Decision 2026-12-02). Must happen before
#    limactl start: guest provisioning reads it to decide proxy/direct.
PROXY_SH="$SCRIPT_DIR/proxy.sh"
if [ ! -f "$PROXY_SH" ]; then
  echo "ERROR: missing $PROXY_SH" >&2
  exit 1
fi
if [ "$PROXY_GIVEN" = 1 ]; then
  bash "$PROXY_SH" marker present "$PROXY_PORT_OPT"
else
  bash "$PROXY_SH" marker absent
fi

# 3.5) NIN-273: patch the instance lima.yaml portForwards (the instance
#      file is resolved at creation — editing the template does not take
#      effect on an existing VM). present → guestPort = flag value;
#      absent → remove the ignore block entirely.
INSTANCE_YAML="$HOME/.lima/$VM_NAME/lima.yaml"
if [ -f "$INSTANCE_YAML" ]; then
  if [ "$PROXY_GIVEN" = 1 ]; then
    if grep -q '^portForwards:' "$INSTANCE_YAML"; then
      # in-place port substitution (keeps limactl's original indentation)
      awk -v p="$PROXY_PORT_OPT" '
        /^portForwards:$/ { print; inf=1; next }
        inf && /guestPort:/ { sub(/guestPort: [0-9]+/, "guestPort: " p); print; inf=0; next }
        { print }
      ' "$INSTANCE_YAML" > "$INSTANCE_YAML.tmp" && mv "$INSTANCE_YAML.tmp" "$INSTANCE_YAML"
    else
      printf '\nportForwards:\n  - guestPort: %s\n    ignore: true\n' \
        "$PROXY_PORT_OPT" >> "$INSTANCE_YAML"
    fi
    echo "instance portForwards → guestPort: ${PROXY_PORT_OPT} (${INSTANCE_YAML})"
  else
    if grep -q '^portForwards:' "$INSTANCE_YAML"; then
      awk '
        /^portForwards:$/ { inf=1; next }
        inf && /guestPort:/ { next }
        inf && /^[[:space:]]*ignore:/ { inf=0; next }
        { print }
      ' "$INSTANCE_YAML" > "$INSTANCE_YAML.tmp" && mv "$INSTANCE_YAML.tmp" "$INSTANCE_YAML"
      echo "instance portForwards removed (marker=absent) (${INSTANCE_YAML})"
    fi
  fi
fi

# 4) NIN-273: background ensure --wait — establishes the relay+tunnel as
#    soon as sshd is up (Lima's first-boot terminate-user can kill the
#    tunnel's session; the supervisor re-establishes while limactl start
#    runs). marker=absent → it exits immediately (teardown, no-op).
bash "$PROXY_SH" ensure --wait "$VM_NAME" &
ENSURE_PID=$!
trap 'kill "$ENSURE_PID" 2>/dev/null || true; wait "$ENSURE_PID" 2>/dev/null || true' EXIT

# 5) Start the VM (the limactl call this command exists to wrap)
echo "==> limactl start ${VM_NAME} (via start-vm)"
limactl start "$VM_NAME" --timeout 30m

# 5.5) NIN-273: supervisor lifecycle. Still supervising → TERM it (the
#      nohup tunnel survives); already exited → collect its status
#      (absent=0 / error != 0 → fail loud).
if kill -0 "$ENSURE_PID" 2>/dev/null; then
  echo "==> proxy supervisor: stopping supervision (tunnel kept)"
  kill -TERM "$ENSURE_PID" 2>/dev/null || true
  wait "$ENSURE_PID" 2>/dev/null || true
else
  if ! wait "$ENSURE_PID"; then
    echo "ERROR: proxy tunnel failed to establish (marker=present but path unavailable)" >&2
    exit 1
  fi
fi
trap - EXIT

# 6) NIN-273: foreground ensure (idempotent re-check; belt and braces)
bash "$PROXY_SH" ensure "$VM_NAME"

# 7) NIN-273: guest converge re-run (idempotent) — covers "VM already
#    running, marker changed" (a running VM does not re-run provisioning,
#    so converge must be triggered manually to reach the new state). This
#    is also where a no-proxy start clears stale guest proxy config
#    (apt/profile.d//etc/environment) and tears down tunnel+relay.
#    Old-template VMs lack the tool → skip with a note.
if limactl shell "$VM_NAME" -- test -x /usr/local/sbin/nine-lima-proxy-converge >/dev/null 2>&1; then
  echo "==> guest proxy converge (idempotent)"
  limactl shell "$VM_NAME" -- sudo /usr/local/sbin/nine-lima-proxy-converge
  # converge rewrites /etc/environment, but two long-lived env carriers
  # keep the old value afterwards (limactl ControlMaster + systemd user
  # manager) — sync-env converges them to the marker.
  echo "==> proxy env converge (mux + user manager)"
  bash "$PROXY_SH" sync-env "$VM_NAME"
else
  echo "note: old-template VM (no NIN-273 converge tool) — skipping guest converge (recreate to get the narrow path)"
fi

# 8) Summary
if [ "$PROXY_GIVEN" = 1 ]; then
  printf '\n✅ VM started: %s (proxy: present port=%s — guest outbound via host port %s)\n' \
    "$VM_NAME" "$PROXY_PORT_OPT" "$PROXY_PORT_OPT"
else
  printf '\n✅ VM started: %s (proxy: absent — direct network, no stale guest proxy config)\n' "$VM_NAME"
fi
printf '   enter the VM: limactl shell %s\n' "$VM_NAME"
