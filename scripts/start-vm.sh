#!/usr/bin/env bash
# ====================================================================
# start-vm — provision-aware lifecycle for an existing nine-lima VM
# Runtime guest operations are unprivileged. Policy changes and host-controlled
# Tailscale login/auth-key handoffs are applied by stopping, updating the host
# marker/instance config, and rerunning Lima's root provision stages before
# re-finalization. The script never grants --operator or runtime sudo in guest.
# ====================================================================
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"

usage() {
  cat <<'EOF'
Usage: ./scripts/start-vm.sh <vm-name> [--proxy PORT] [Tailscale options]

  <vm-name>     Name of an existing Lima VM (required; Suggest: lima-cli create-vm <vm-name>).
  --proxy PORT  Use the host proxy on PORT (1-65535; 7891 reserved).
                No default or auto-detection. Omit for direct outbound.
  --tailscale-auth-key-stdin
                Read a Tailscale auth key from stdin and authenticate during
                root boot provisioning via one-shot 256-bit token handoff.
  --tailscale-auth-key-file PATH
                Read a Tailscale auth key from a protected host file.
  --tailscale-auth-key KEY
                Supply a Tailscale auth key directly (discouraged: visible in host argv).
  -h, --help    Show this help.

Policy/template convergence and Tailscale boot authentication always use
stop -> limactl start -> root provision -> runtime finalizer. The script never
escalates inside a running finalized guest.
EOF
}

case "${1:-}" in -h|--help) usage; exit 0 ;; esac
[ $# -ge 1 ] || { usage >&2; exit 1; }
VM_NAME="$1"; shift
case "$VM_NAME" in
  -*) echo "ERROR: first argument must be the VM name, got '$VM_NAME'" >&2; exit 1 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/tailscale-handoff-lib.sh
. "$SCRIPT_DIR/tailscale-handoff-lib.sh"

PROXY_GIVEN=0; PROXY_PORT_OPT=""
TAILSCALE_AUTH_GIVEN=0; TAILSCALE_AUTH_SOURCE=""; TAILSCALE_AUTH_KEY=""
TS_LOGIN_BOOT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --proxy)
      [ $# -ge 2 ] || { echo "ERROR: --proxy requires a port" >&2; exit 1; }
      PROXY_GIVEN=1; PROXY_PORT_OPT="$2"; shift 2 ;;
    --tailscale-auth-key)
      [ $# -ge 2 ] || { echo "ERROR: --tailscale-auth-key requires a value" >&2; exit 1; }
      [ "$TAILSCALE_AUTH_GIVEN" = 0 ] || { echo "ERROR: Tailscale auth key supplied more than once" >&2; exit 1; }
      TAILSCALE_AUTH_GIVEN=1; TAILSCALE_AUTH_SOURCE="argument"
      TAILSCALE_AUTH_KEY="$2"; shift 2 ;;
    --tailscale-auth-key=*)
      [ "$TAILSCALE_AUTH_GIVEN" = 0 ] || { echo "ERROR: Tailscale auth key supplied more than once" >&2; exit 1; }
      TAILSCALE_AUTH_GIVEN=1; TAILSCALE_AUTH_SOURCE="argument"
      TAILSCALE_AUTH_KEY="${1#*=}"; shift ;;
    --tailscale-auth-key-file)
      [ $# -ge 2 ] || { echo "ERROR: --tailscale-auth-key-file requires a path" >&2; exit 1; }
      [ "$TAILSCALE_AUTH_GIVEN" = 0 ] || { echo "ERROR: Tailscale auth key supplied more than once" >&2; exit 1; }
      TAILSCALE_AUTH_GIVEN=1; TAILSCALE_AUTH_SOURCE="$2"; shift 2 ;;
    --tailscale-auth-key-file=*)
      [ "$TAILSCALE_AUTH_GIVEN" = 0 ] || { echo "ERROR: Tailscale auth key supplied more than once" >&2; exit 1; }
      TAILSCALE_AUTH_GIVEN=1; TAILSCALE_AUTH_SOURCE="${1#*=}"; shift ;;
    --tailscale-auth-key-stdin)
      [ "$TAILSCALE_AUTH_GIVEN" = 0 ] || { echo "ERROR: Tailscale auth key supplied more than once" >&2; exit 1; }
      TAILSCALE_AUTH_GIVEN=1; TAILSCALE_AUTH_SOURCE="stdin"; shift ;;
    --tailscale-login-boot)
      TS_LOGIN_BOOT=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
done

if [ "$TS_LOGIN_BOOT" = 1 ] && [ "$TAILSCALE_AUTH_GIVEN" = 1 ]; then
  TAILSCALE_AUTH_KEY=""
  unset TAILSCALE_AUTH_KEY
  echo "ERROR: cannot combine interactive Tailscale login boot with --tailscale-auth-key*" >&2
  exit 1
fi

if [ "$PROXY_GIVEN" = 1 ]; then
  if ! printf '%s' "$PROXY_PORT_OPT" | grep -qE '^[1-9][0-9]{0,4}$' \
    || [ "$PROXY_PORT_OPT" -gt 65535 ] || [ "$PROXY_PORT_OPT" = 7891 ]; then
    TAILSCALE_AUTH_KEY=""
    unset TAILSCALE_AUTH_KEY
    echo "ERROR: invalid --proxy '$PROXY_PORT_OPT' (expected 1-65535; 7891 is reserved)" >&2
    exit 1
  fi
fi

if [ "$TAILSCALE_AUTH_GIVEN" = 1 ]; then
  ts_read_and_validate_auth_key "$TAILSCALE_AUTH_SOURCE" || exit 1
fi

PROXY_SH="$SCRIPT_DIR/proxy.sh"
[ -f "$PROXY_SH" ] || { TAILSCALE_AUTH_KEY=""; unset TAILSCALE_AUTH_KEY; echo "ERROR: missing $PROXY_SH" >&2; exit 1; }
command -v limactl >/dev/null 2>&1 || { TAILSCALE_AUTH_KEY=""; unset TAILSCALE_AUTH_KEY; echo "ERROR: limactl not found" >&2; exit 1; }

if ! limactl list --format '{{.Name}}' 2>/dev/null \
  | awk -v n="$VM_NAME" '$1==n {found=1} END{exit !found}'; then
  TAILSCALE_AUTH_KEY=""
  unset TAILSCALE_AUTH_KEY
  echo "ERROR: VM '$VM_NAME' does not exist; create it first with: lima-cli create-vm $VM_NAME [--proxy <port>]" >&2
  exit 1
fi

STATUS="$(limactl list --format '{{.Name}} {{.Status}}' 2>/dev/null | awk -v n="$VM_NAME" '$1==n {print $2; exit}')"
if [ "$STATUS" = Running ]; then
  if ! limactl shell "$VM_NAME" -- sh -c 'test -r /var/lib/nine-lima/runtime-finalized || test -r /var/lib/nine-lima/runtime-finalization-requested' >/dev/null 2>&1; then
    TAILSCALE_AUTH_KEY=""
    unset TAILSCALE_AUTH_KEY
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
[ -f "$INSTANCE_YAML" ] || { TAILSCALE_AUTH_KEY=""; unset TAILSCALE_AUTH_KEY; echo "ERROR: missing instance config $INSTANCE_YAML" >&2; exit 1; }
TEMPLATE_SRC="$SCRIPT_DIR/../templates/hardened.yaml"
[ -f "$TEMPLATE_SRC" ] || { TAILSCALE_AUTH_KEY=""; unset TAILSCALE_AUTH_KEY; echo "ERROR: missing template $TEMPLATE_SRC" >&2; exit 1; }
# Lima resolves the provision and portForwards lists into the instance on first
# creation. Synchronize both from templates/hardened.yaml before start so
# template hardening and full 1..65535 port-forwarding suppression take effect.
TEMPLATE_DST="$HOME/.lima/_templates/hardened.yaml"
mkdir -p "$(dirname "$TEMPLATE_DST")"
if [ -f "$TEMPLATE_DST" ] && ! cmp -s "$TEMPLATE_SRC" "$TEMPLATE_DST"; then
  cp "$TEMPLATE_DST" "$TEMPLATE_DST.bak.$(date +%Y%m%d%H%M%S)"
fi
cp "$TEMPLATE_SRC" "$TEMPLATE_DST"
limactl template validate "$TEMPLATE_DST"
ruby -ryaml -e '
  instance_path, template_path = ARGV
  instance = YAML.load_file(instance_path)
  template = YAML.load_file(template_path)
  instance["provision"] = template["provision"]
  instance["portForwards"] = template["portForwards"]
  if instance["param"].is_a?(Hash)
    instance["param"].delete_if { |k, _| k.to_s.start_with?("NINE_LIMA_") }
    instance.delete("param") if instance["param"].empty?
  end
  File.write(instance_path, "# HARDENED Lima template (resolved instance)\n" + YAML.dump(instance))
' "$INSTANCE_YAML" "$TEMPLATE_SRC"
limactl template validate "$INSTANCE_YAML"

ENSURE_PID=""
TS_FEEDER_PID=""
TS_HOST_TMPDIR=""
TS_RESULT_FILE=""
cleanup_start_vm() {
  if [ -n "$ENSURE_PID" ] && kill -0 "$ENSURE_PID" 2>/dev/null; then
    kill -TERM "$ENSURE_PID" 2>/dev/null || true
    wait "$ENSURE_PID" 2>/dev/null || true
  fi
  if [ -n "$TS_FEEDER_PID" ] && kill -0 "$TS_FEEDER_PID" 2>/dev/null; then
    kill -TERM "$TS_FEEDER_PID" 2>/dev/null || true
    wait "$TS_FEEDER_PID" 2>/dev/null || true
  fi
  ts_clean_instance_boot_params "$INSTANCE_YAML"
  if [ -n "$TS_HOST_TMPDIR" ] && [ -d "$TS_HOST_TMPDIR" ]; then
    rm -rf "$TS_HOST_TMPDIR"
  fi
}
trap cleanup_start_vm EXIT INT TERM HUP

if [ "$TS_LOGIN_BOOT" = 1 ]; then
  echo "==> configuring one-shot Tailscale interactive login boot request"
  ts_set_instance_boot_params "$INSTANCE_YAML" "login" ""
elif [ "$TAILSCALE_AUTH_GIVEN" = 1 ]; then
  echo "==> configuring one-shot 256-bit token-gated Tailscale auth-key handoff (key redacted)"
  ts_generate_handoff_token
  ts_set_instance_boot_params "$INSTANCE_YAML" "auth-key" "$TS_HANDOFF_SHA256"
  umask 077
  TS_HOST_TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/nine-lima-ts.XXXXXX")"
  TS_RESULT_FILE="$TS_HOST_TMPDIR/result"
  ts_start_handoff_feeder "$VM_NAME" "$$" "$TS_RESULT_FILE"
fi

echo "==> proxy supervisor: waiting for the provision-time tunnel"
bash "$PROXY_SH" ensure --wait "$VM_NAME" &
ENSURE_PID=$!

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

# Immediately remove any transient one-shot Tailscale boot params from lima.yaml
# before running post-boot drift/verification checks.
ts_clean_instance_boot_params "$INSTANCE_YAML"

if kill -0 "$ENSURE_PID" 2>/dev/null; then
  kill -TERM "$ENSURE_PID" 2>/dev/null || true
  wait "$ENSURE_PID" 2>/dev/null || true
elif ! wait "$ENSURE_PID"; then
  echo "ERROR: proxy supervisor failed while provisioning" >&2
  exit 1
fi
ENSURE_PID=""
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

if [ "$TAILSCALE_AUTH_GIVEN" = 1 ]; then
  ts_verify_handoff_outcome "$VM_NAME" "$TS_FEEDER_PID" "$TS_RESULT_FILE"
  TS_FEEDER_PID=""
fi

if [ "$PROXY_GIVEN" = 1 ]; then
  printf '\n✅ VM started and finalized: %s (proxy port=%s)\n' "$VM_NAME" "$PROXY_PORT_OPT"
else
  printf '\n✅ VM started and finalized: %s (direct outbound)\n' "$VM_NAME"
fi
