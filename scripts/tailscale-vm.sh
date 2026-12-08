#!/usr/bin/env bash
# ====================================================================
# tailscale-vm.sh — Host-controlled Tailscale workflow for nine-lima VMs
#
# Implements Option 1 (NIN-266 / NIN-268 / NIN-272):
#   * NO `tailscale set --operator` and NO runtime `sudo` inside the guest.
#   * `status`   — unprivileged read-only Tailscale status + IPv4 inspection.
#   * `login`    — reboots an existing finalized VM with a one-shot non-secret
#                  boot request, reads AuthURL from tailscaled, prints the
#                  https://login.tailscale.com/... URL on the Mac host, and
#                  (unless --no-wait) polls until BackendState=Running.
#   * `auth-key` — reboots an existing finalized VM with a one-shot 256-bit
#                  token-gated root socket handoff (--stdin or --file PATH).
# ====================================================================
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/tailscale-handoff-lib.sh
. "$SCRIPT_DIR/tailscale-handoff-lib.sh"

usage() {
  cat <<'EOF'
Usage:
  lima-cli tailscale status [vm-name]
  lima-cli tailscale login [vm-name] [--proxy PORT] [--no-wait]
  lima-cli tailscale auth-key [vm-name] (--stdin | --file PATH) [--proxy PORT]

Subcommands:
  status    Run unprivileged `tailscale status` and `tailscale ip -4` inside a
            running VM.
  login     Reboot an existing finalized VM with a bounded root-provisioned
            interactive login session, print the `https://login.tailscale.com/...`
            AuthURL on the host, and wait for Running (unless --no-wait).
  auth-key  Reboot an existing finalized VM and deliver a Tailscale auth key
            securely via a single-use 256-bit token handoff during root boot
            provisioning (never written to disk, lima.yaml, argv, or logs).

Options:
  --proxy PORT   Use host proxy on PORT (1-65535; 7891 reserved; no default,
                 no auto-detect — D-005). Omit for direct outbound.
  --no-wait      (`login` only) Print the live AuthURL and return immediately
                 while the bounded 10-minute login session remains open.
  --stdin        (`auth-key` only) Read the Tailscale auth key from stdin.
  --file PATH    (`auth-key` only) Read the Tailscale auth key from PATH.
  -h, --help     Show this help.

Note for coding agents: inside finalized VMs, `tailscale up/down/set/funnel/serve`
are intentionally root-locked (no runtime sudo and no `--operator` grant). Always
manage Tailscale login/auth-key from the Mac host via `lima-cli tailscale ...`.
EOF
}

case "${1:-}" in
  ""|-h|--help|help)
    usage
    exit 0
    ;;
esac

SUBCMD="$1"; shift
case "$SUBCMD" in
  status|login|auth-key) ;;
  *)
    echo "ERROR: unknown tailscale subcommand: '$SUBCMD' (expected: login|auth-key|status)" >&2
    usage >&2
    exit 1
    ;;
esac

case "${1:-}" in
  -h|--help)
    usage
    exit 0
    ;;
esac

[ $# -ge 1 ] || { echo "ERROR: missing VM name for 'tailscale $SUBCMD'" >&2; usage >&2; exit 1; }
VM_NAME="$1"; shift
case "$VM_NAME" in
  -*)
    echo "ERROR: expected VM name before options, got '$VM_NAME'" >&2
    usage >&2
    exit 1
    ;;
esac

validate_proxy_port() {
  local port="$1"
  if ! printf '%s' "$port" | grep -qE '^[1-9][0-9]{0,4}$' \
    || [ "$port" -gt 65535 ] || [ "$port" = "7891" ]; then
    echo "ERROR: invalid --proxy '$port' (expected 1-65535; 7891 is reserved; no default or auto-detect)" >&2
    return 1
  fi
  return 0
}

require_existing_vm() {
  local vm="$1"
  command -v limactl >/dev/null 2>&1 || { echo "ERROR: limactl not found" >&2; return 1; }
  if ! limactl list --format '{{.Name}}' 2>/dev/null \
    | awk -v n="$vm" '$1==n {found=1} END{exit !found}'; then
    echo "ERROR: VM '$vm' does not exist; create it first with: lima-cli create-vm $vm" >&2
    return 1
  fi
  return 0
}

read_guest_ts_state_and_url() {
  local vm="$1"
  limactl shell "$vm" -- python3 -c '
import json, subprocess, sys
p = subprocess.run(["tailscale", "status", "--json"], capture_output=True, text=True)
if p.returncode != 0 and not p.stdout.strip():
    sys.exit(1)
d = json.loads(p.stdout or "{}")
print(d.get("BackendState", "unknown"))
print(d.get("AuthURL", "") or "")
' 2>/dev/null
}

case "$SUBCMD" in
  status)
    if [ $# -gt 0 ]; then
      echo "ERROR: unexpected option for 'tailscale status': $1" >&2
      usage >&2
      exit 1
    fi
    require_existing_vm "$VM_NAME" || exit 1
    VM_STATUS="$(limactl list --format '{{.Name}} {{.Status}}' 2>/dev/null | awk -v n="$VM_NAME" '$1==n {print $2; exit}')"
    if [ "$VM_STATUS" != "Running" ]; then
      echo "ERROR: VM '$VM_NAME' is not running (status=${VM_STATUS:-unknown}); start it with: lima-cli start-vm $VM_NAME" >&2
      exit 1
    fi
    TS_INFO="$(read_guest_ts_state_and_url "$VM_NAME")" || {
      echo "ERROR: failed to query tailscaled status inside '$VM_NAME'" >&2
      exit 1
    }
    BSTATE="$(printf '%s\n' "$TS_INFO" | sed -n '1p')"
    AUTH_URL="$(printf '%s\n' "$TS_INFO" | sed -n '2p')"
    echo "VM:           $VM_NAME"
    echo "BackendState: $BSTATE"
    [ -z "$AUTH_URL" ] || echo "AuthURL:      $AUTH_URL"
    echo "--- tailscale status ---"
    limactl shell "$VM_NAME" -- tailscale status || true
    echo "--- tailscale ip -4 ---"
    limactl shell "$VM_NAME" -- tailscale ip -4 || true
    ;;

  login)
    PROXY_GIVEN=0; PROXY_PORT_OPT=""
    NO_WAIT=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --proxy)
          [ $# -ge 2 ] || { echo "ERROR: --proxy requires a port" >&2; exit 1; }
          PROXY_GIVEN=1; PROXY_PORT_OPT="$2"; shift 2 ;;
        --no-wait)
          NO_WAIT=1; shift ;;
        -h|--help)
          usage; exit 0 ;;
        *)
          echo "ERROR: unknown option for 'tailscale login': $1" >&2
          usage >&2
          exit 1 ;;
      esac
    done
    if [ "$PROXY_GIVEN" = 1 ]; then
      validate_proxy_port "$PROXY_PORT_OPT" || exit 1
    fi
    require_existing_vm "$VM_NAME" || exit 1

    START_ARGS=("$VM_NAME" --tailscale-login-boot)
    [ "$PROXY_GIVEN" = 1 ] && START_ARGS+=(--proxy "$PROXY_PORT_OPT")
    bash "$SCRIPT_DIR/start-vm.sh" "${START_ARGS[@]}"

    BSTATE="unknown"
    AUTH_URL=""
    for ((i=1; i<=15; i++)); do
      if TS_INFO="$(read_guest_ts_state_and_url "$VM_NAME")"; then
        BSTATE="$(printf '%s\n' "$TS_INFO" | sed -n '1p')"
        AUTH_URL="$(printf '%s\n' "$TS_INFO" | sed -n '2p')"
        if [ "$BSTATE" = "Running" ] || [[ "$AUTH_URL" == https://* ]]; then
          break
        fi
      fi
      [ "$i" -eq 15 ] || sleep 1
    done

    if [ "$BSTATE" = "Running" ]; then
      echo "✅ Tailscale is already authenticated and running on '$VM_NAME'"
      limactl shell "$VM_NAME" -- tailscale ip -4 || true
      exit 0
    fi

    if [[ "$AUTH_URL" != https://* ]]; then
      echo "ERROR: tailscaled on '$VM_NAME' did not return a live AuthURL (BackendState=${BSTATE})" >&2
      exit 1
    fi

    echo
    echo "════════════════════════════════════════════════════════════════"
    echo "Tailscale Interactive Login URL for VM '$VM_NAME':"
    echo "  $AUTH_URL"
    echo "════════════════════════════════════════════════════════════════"

    if [ "$NO_WAIT" = 1 ]; then
      echo "ℹ️  --no-wait set: open the URL above within 10 minutes to authenticate '$VM_NAME'."
      echo "   Check status afterwards with: lima-cli tailscale status $VM_NAME"
      exit 0
    fi

    echo "==> Waiting up to 10 minutes for Tailscale authentication to reach Running..."
    for ((i=1; i<=300; i++)); do
      if TS_INFO="$(read_guest_ts_state_and_url "$VM_NAME")"; then
        BSTATE="$(printf '%s\n' "$TS_INFO" | sed -n '1p')"
        if [ "$BSTATE" = "Running" ]; then
          # Allow the transient root unit to complete its post-login Serve/Funnel reset.
          for ((j=1; j<=10; j++)); do
            if ! limactl shell "$VM_NAME" -- systemctl is-active --quiet nine-lima-tailscale-login.service >/dev/null 2>&1; then
              break
            fi
            sleep 0.5
          done
          if limactl shell "$VM_NAME" -- sh -c 'f="$(tailscale funnel status 2>&1 || true)"; s="$(tailscale serve status 2>&1 || true)"; printf "%s\n%s\n" "$f" "$s" | grep -qE "https://"' >/dev/null 2>&1; then
            echo "ERROR: public Tailscale Serve/Funnel endpoint detected on '$VM_NAME'" >&2
            exit 1
          fi
          echo "✅ Tailscale authenticated and running on '$VM_NAME'"
          limactl shell "$VM_NAME" -- tailscale ip -4 || true
          exit 0
        fi
      fi
      sleep 2
    done

    echo "ERROR: timed out waiting for Tailscale interactive login on '$VM_NAME' (BackendState=${BSTATE})" >&2
    exit 1
    ;;

  auth-key)
    PROXY_GIVEN=0; PROXY_PORT_OPT=""
    KEY_GIVEN=0; KEY_SOURCE=""; TAILSCALE_AUTH_KEY=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --stdin)
          [ "$KEY_GIVEN" = 0 ] || { echo "ERROR: specify only one of --stdin or --file" >&2; exit 1; }
          KEY_GIVEN=1; KEY_SOURCE="stdin"; shift ;;
        --file)
          [ $# -ge 2 ] || { echo "ERROR: --file requires a path" >&2; exit 1; }
          [ "$KEY_GIVEN" = 0 ] || { echo "ERROR: specify only one of --stdin or --file" >&2; exit 1; }
          KEY_GIVEN=1; KEY_SOURCE="$2"; shift 2 ;;
        --file=*)
          [ "$KEY_GIVEN" = 0 ] || { echo "ERROR: specify only one of --stdin or --file" >&2; exit 1; }
          KEY_GIVEN=1; KEY_SOURCE="${1#*=}"; shift ;;
        --proxy)
          [ $# -ge 2 ] || { echo "ERROR: --proxy requires a port" >&2; exit 1; }
          PROXY_GIVEN=1; PROXY_PORT_OPT="$2"; shift 2 ;;
        -h|--help)
          usage; exit 0 ;;
        *)
          echo "ERROR: unknown option for 'tailscale auth-key': $1" >&2
          usage >&2
          exit 1 ;;
      esac
    done
    if [ "$KEY_GIVEN" -ne 1 ]; then
      echo "ERROR: 'tailscale auth-key' requires --stdin or --file PATH" >&2
      usage >&2
      exit 1
    fi
    if [ "$PROXY_GIVEN" = 1 ]; then
      validate_proxy_port "$PROXY_PORT_OPT" || exit 1
    fi
    require_existing_vm "$VM_NAME" || exit 1
    ts_read_and_validate_auth_key "$KEY_SOURCE" || exit 1

    START_ARGS=("$VM_NAME" --tailscale-auth-key-stdin)
    [ "$PROXY_GIVEN" = 1 ] && START_ARGS+=(--proxy "$PROXY_PORT_OPT")
    rc=0
    printf '%s' "$TAILSCALE_AUTH_KEY" | bash "$SCRIPT_DIR/start-vm.sh" "${START_ARGS[@]}" || rc=$?
    TAILSCALE_AUTH_KEY=""
    unset TAILSCALE_AUTH_KEY
    exit "$rc"
    ;;
esac
