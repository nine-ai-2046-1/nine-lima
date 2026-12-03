#!/usr/bin/env bash
# ====================================================================
# start-vm — provision-aware lifecycle for an existing nine-lima VM
# Runtime guest operations are unprivileged. Policy changes are applied by
# stopping, updating the host marker/instance port, and rerunning Lima's root
# provision stages. A finalized VM is re-finalized by provisioning itself.
# ====================================================================
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"

usage() {
  cat <<'EOF'
Usage: ./scripts/start-vm.sh <vm-name> [--proxy PORT]

  <vm-name>     Name of an existing Lima VM (required).
  --proxy PORT  Use the host proxy on PORT (1-65535; 7891 reserved).
                No default or auto-detection. Omit for direct outbound.
  -h, --help    Show this help.

Policy/template convergence always uses stop -> limactl start -> root
provision. The script never escalates inside a running guest.
EOF
}

case "${1:-}" in -h|--help) usage; exit 0 ;; esac
[ $# -ge 1 ] || { usage >&2; exit 1; }
VM_NAME="$1"; shift
case "$VM_NAME" in
  -*) echo "ERROR: first argument must be the VM name, got '$VM_NAME'" >&2; exit 1 ;;
esac

PROXY_GIVEN=0; PROXY_PORT_OPT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --proxy)
      [ $# -ge 2 ] || { echo "ERROR: --proxy requires a port" >&2; exit 1; }
      PROXY_GIVEN=1; PROXY_PORT_OPT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
done
if [ "$PROXY_GIVEN" = 1 ]; then
  if ! printf '%s' "$PROXY_PORT_OPT" | grep -qE '^[1-9][0-9]{0,4}$' \
    || [ "$PROXY_PORT_OPT" -gt 65535 ] || [ "$PROXY_PORT_OPT" = 7891 ]; then
    echo "ERROR: invalid --proxy '$PROXY_PORT_OPT' (expected 1-65535; 7891 is reserved)" >&2
    exit 1
  fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROXY_SH="$SCRIPT_DIR/proxy.sh"
[ -f "$PROXY_SH" ] || { echo "ERROR: missing $PROXY_SH" >&2; exit 1; }
command -v limactl >/dev/null 2>&1 || { echo "ERROR: limactl not found" >&2; exit 1; }

if ! limactl list --format '{{.Name}}' 2>/dev/null \
  | awk -v n="$VM_NAME" '$1==n {found=1} END{exit !found}'; then
  echo "ERROR: VM '$VM_NAME' does not exist; create it first" >&2
  exit 1
fi

STATUS="$(limactl list --format '{{.Name}} {{.Status}}' 2>/dev/null | awk -v n="$VM_NAME" '$1==n {print $2; exit}')"
if [ "$STATUS" = Running ]; then
  if ! limactl shell "$VM_NAME" -- sh -c 'test -r /var/lib/nine-lima/runtime-finalized || test -r /var/lib/nine-lima/runtime-finalization-requested' >/dev/null 2>&1; then
    echo "ERROR: '$VM_NAME' is a legacy unfinalized VM; runtime root convergence is forbidden" >&2
    echo "  recreate it with lima-cli create-vm so NIN-268 finalization can run before Ready" >&2
    exit 1
  fi
  echo "==> stopping finalized VM before policy reprovisioning: $VM_NAME"
  limactl stop "$VM_NAME"
fi

if [ "$PROXY_GIVEN" = 1 ]; then
  bash "$PROXY_SH" marker present "$PROXY_PORT_OPT"
else
  bash "$PROXY_SH" marker absent
fi

INSTANCE_YAML="$HOME/.lima/$VM_NAME/lima.yaml"
[ -f "$INSTANCE_YAML" ] || { echo "ERROR: missing instance config $INSTANCE_YAML" >&2; exit 1; }
# Lima resolves the provision list into the instance on first creation. Apply
# the selected policy render to that existing instance before start so future
# template fixes actually run in root provisioning, rather than only changing
# the reusable deployed template.
RENDERED="$(mktemp)"
trap 'rm -f "$RENDERED"' EXIT
if [ "$PROXY_GIVEN" = 1 ]; then
  sed "s/__NIN273_PROXY_PORT__/${PROXY_PORT_OPT}/g" \
    "$SCRIPT_DIR/../templates/hardened.yaml" > "$RENDERED"
else
  sed '/^# NIN273-PORTFORWARDS-START$/,/^# NIN273-PORTFORWARDS-END$/d' \
    "$SCRIPT_DIR/../templates/hardened.yaml" > "$RENDERED"
fi
TEMPLATE_DST="$HOME/.lima/_templates/hardened.yaml"
mkdir -p "$(dirname "$TEMPLATE_DST")"
cp "$RENDERED" "$TEMPLATE_DST"
ruby -ryaml -e '
  instance_path, template_path = ARGV
  instance = YAML.load_file(instance_path)
  template = YAML.load_file(template_path)
  instance["provision"] = template["provision"]
  File.write(instance_path, "# HARDENED Lima template (resolved instance)\n" + YAML.dump(instance))
' "$INSTANCE_YAML" "$RENDERED"
rm -f "$RENDERED"
trap - EXIT

if [ "$PROXY_GIVEN" = 1 ]; then
  if grep -q '^portForwards:' "$INSTANCE_YAML"; then
    awk -v p="$PROXY_PORT_OPT" '
      /^portForwards:$/ { print; inf=1; next }
      inf && /guestPort:/ { sub(/guestPort: [0-9]+/, "guestPort: " p); print; inf=0; next }
      { print }
    ' "$INSTANCE_YAML" > "$INSTANCE_YAML.tmp"
    mv "$INSTANCE_YAML.tmp" "$INSTANCE_YAML"
  else
    printf '\nportForwards:\n  - guestPort: %s\n    ignore: true\n' \
      "$PROXY_PORT_OPT" >> "$INSTANCE_YAML"
  fi
else
  if grep -q '^portForwards:' "$INSTANCE_YAML"; then
    awk '
      /^portForwards:$/ { inf=1; next }
      inf && /guestPort:/ { next }
      inf && /^[[:space:]]*ignore:/ { inf=0; next }
      { print }
    ' "$INSTANCE_YAML" > "$INSTANCE_YAML.tmp"
    mv "$INSTANCE_YAML.tmp" "$INSTANCE_YAML"
  fi
fi
limactl template validate "$INSTANCE_YAML"

echo "==> proxy supervisor: waiting for the provision-time tunnel"
bash "$PROXY_SH" ensure --wait "$VM_NAME" &
ENSURE_PID=$!
trap 'kill "$ENSURE_PID" 2>/dev/null || true; wait "$ENSURE_PID" 2>/dev/null || true' EXIT

wait_for_provision_completion() {
  local vm="$1" tries=240
  for ((i=1; i<=tries; i++)); do
    if limactl shell "$vm" -- test -r /run/lima-boot-done >/dev/null 2>&1; then
      echo "==> provisioning completed: /run/lima-boot-done present"
      return 0
    fi
    if ! limactl list --format '{{.Name}} {{.Status}}' 2>/dev/null \
      | awk -v n="$vm" '$1==n && $2=="Running" {found=1} END{exit !found}'; then
      echo "ERROR: VM stopped while waiting for provisioning completion" >&2
      return 1
    fi
    [ "$i" -eq "$tries" ] || sleep 10
  done
  echo "ERROR: provisioning did not create /run/lima-boot-done within $((tries * 10))s" >&2
  return 1
}

echo "==> limactl start $VM_NAME (root provisioning + finalizer)"
START_RC=0
limactl start "$VM_NAME" --timeout 30m || START_RC=$?
if [ "$START_RC" -ne 0 ]; then
  echo "==> Lima's 10-minute monitor timed out; awaiting actual provisioning completion"
  wait_for_provision_completion "$VM_NAME"
fi

if kill -0 "$ENSURE_PID" 2>/dev/null; then
  kill -TERM "$ENSURE_PID" 2>/dev/null || true
  wait "$ENSURE_PID" 2>/dev/null || true
elif ! wait "$ENSURE_PID"; then
  echo "ERROR: proxy supervisor failed while provisioning" >&2
  exit 1
fi
trap - EXIT
bash "$PROXY_SH" ensure "$VM_NAME"

if ! limactl shell "$VM_NAME" -- test -r /var/lib/nine-lima/runtime-finalized >/dev/null 2>&1; then
  echo "ERROR: provisioning completed but runtime finalization evidence is missing" >&2
  echo "  this is a legacy unfinalized image; recreate it with create-vm" >&2
  exit 1
fi

# Reboot/provisioning replaced both stale ControlMaster and user-manager state.
# sync-env is now a user-side assertion/converger and cannot request privilege.
bash "$PROXY_SH" sync-env "$VM_NAME"
"$SCRIPT_DIR/verify-vm.sh" "$VM_NAME"

if [ "$PROXY_GIVEN" = 1 ]; then
  printf '\n✅ VM started and finalized: %s (proxy port=%s)\n' "$VM_NAME" "$PROXY_PORT_OPT"
else
  printf '\n✅ VM started and finalized: %s (direct outbound)\n' "$VM_NAME"
fi
