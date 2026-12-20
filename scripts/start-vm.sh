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
Usage: ./scripts/start-vm.sh <vm-name> [--proxy PORT] [--fast-start|--converge]

  <vm-name>     Name of an existing Lima VM (required).
  --proxy PORT  Use the host proxy on PORT (1-65535; 7891 reserved).
                No default or auto-detection. Omit for direct outbound.
  --fast-start  NIN-781 opt-in: skip full converge ONLY when all four host
                epoch evidences match (template sha256, provision epoch,
                toolchain lockfile/npm-global hashes, previous health
                ok=true). Any miss falls back to full converge, loudly.
                After a skip, nine-lima-health --json must pass before
                ready; health failure triggers ONE full converge.
  --converge    Force full converge (also the default with no flag).
  -h, --help    Show this help.

Default (no flag) is full converge on every boot, unchanged. Policy/template
convergence always uses stop -> limactl start -> root provision. The script
never escalates inside a running guest.
EOF
}

case "${1:-}" in -h|--help) usage; exit 0 ;; esac
[ $# -ge 1 ] || { usage >&2; exit 1; }
VM_NAME="$1"; shift
case "$VM_NAME" in
  -*) echo "ERROR: first argument must be the VM name, got '$VM_NAME'" >&2; exit 1 ;;
esac

PROXY_GIVEN=0; PROXY_PORT_OPT=""
FAST_START=0; CONVERGE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --proxy)
      [ $# -ge 2 ] || { echo "ERROR: --proxy requires a port" >&2; exit 1; }
      PROXY_GIVEN=1; PROXY_PORT_OPT="$2"; shift 2 ;;
    --fast-start) FAST_START=1; shift ;;
    --converge) CONVERGE=1; shift ;;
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

if [ "$FAST_START" = 1 ] && [ "$CONVERGE" = 1 ]; then
  echo "ERROR: --fast-start and --converge are mutually exclusive" >&2; exit 1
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

# --- NIN-781 host-anchored provision epoch record ---------------------------
# The host owns the authoritative record; the guest manifest/evidence is only
# a claim. Record lives beside the per-VM markers on the read-only
# lima-shared mount (same convention as .skip-opencode, D-014): the guest can
# read it but cannot write it. A future clone tool (S3, not in this card)
# carries the gate to a clone by writing a NEW record for the clone name with
# base_vm=<source>; a copied record whose vm_name does not match this VM is
# NOT host binding and falls back to full converge.
INSTANCE_DIR="$HOME/lima-shared/.instances"
EPOCH_RECORD="$INSTANCE_DIR/$VM_NAME.epoch"
MODE_MARKER="$INSTANCE_DIR/$VM_NAME.provision-mode"
TEMPLATE_SRC="$SCRIPT_DIR/../templates/hardened.yaml"
[ -f "$TEMPLATE_SRC" ] || { echo "ERROR: missing template $TEMPLATE_SRC" >&2; exit 1; }

sha256_of() { # file -> hex (portable: macOS shasum / Linux sha256sum)
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}';
  else shasum -a 256 "$1" | awk '{print $1}'; fi
}
record_get() { # key -> value or empty
  [ -f "$EPOCH_RECORD" ] || return 0
  sed -n "s/^$1=//p" "$EPOCH_RECORD" | head -n1
}
guest_claim() { # key -> value from guest evidence provision.txt (claim only)
  limactl shell "$VM_NAME" -- sh -c "sed -n 's/^$1=//p' /var/lib/nine-lima/evidence/provision.txt 2>/dev/null | head -n1" 2>/dev/null || true
}
guest_lockfile_sha() {
  limactl shell "$VM_NAME" -- sh -c 'sha256sum /opt/linear-cli/package-lock.json 2>/dev/null | awk "{print \$1}"' 2>/dev/null || true
}
guest_npm_global_sha() {
  limactl shell "$VM_NAME" -- sh -c 'npm ls -g --depth=0 --json 2>/dev/null | sha256sum | awk "{print \$1}"' 2>/dev/null || true
}

# Health consumption only (NIN-783 owns nine-lima-health itself; no prototype
# here). NINE_LIMA_HEALTH_CMD is the test/stub injection point: when set it is
# run with the VM name as $1 and must print the health JSON on stdout.
HEALTH_JSON=""; HEALTH_OK="unknown"; HEALTH_FRESHNESS_AGE="unknown"; HEALTH_STATE="unavailable"
run_health() {
  local rc=0
  if [ -n "${NINE_LIMA_HEALTH_CMD:-}" ]; then
    HEALTH_JSON="$(bash -c "$NINE_LIMA_HEALTH_CMD" nine-lima-health "$VM_NAME" 2>/dev/null)" || rc=$?
  else
    HEALTH_JSON="$(limactl shell "$VM_NAME" -- nine-lima-health --json 2>/dev/null)" || rc=$?
  fi
  HEALTH_OK="unknown"; HEALTH_FRESHNESS_AGE="unknown"
  if [ "$rc" -eq 127 ] || [ -z "$HEALTH_JSON" ]; then
    HEALTH_STATE="unavailable"; return 1
  fi
  local parsed
  parsed="$(printf '%s' "$HEALTH_JSON" | python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
    print(str(d.get("ok","unknown")).lower(), d.get("freshness_age","unknown"))
except Exception:
    print("unknown unknown")' 2>/dev/null || echo "unknown unknown")"
  HEALTH_OK="${parsed%% *}"; HEALTH_FRESHNESS_AGE="${parsed#* }"
  if [ "$HEALTH_OK" = "true" ]; then HEALTH_STATE="ok"; return 0; fi
  HEALTH_STATE="failed"; return 1
}

# Four-evidence gate. Sets GATE_REASONS (comma list; empty = skip allowed).
# Live guest values are queried only while the VM is already running; for a
# stopped VM the comparison is against the guest claim captured into the host
# record after the last full converge. Unknown never matches.
GATE_REASONS=""
gate_add() { GATE_REASONS="${GATE_REASONS:+$GATE_REASONS,}$1"; }
evaluate_fast_gate() {
  GATE_REASONS=""
  local cur_template_sha rec_template_sha rec_epoch guest_epoch
  local rec_lock cur_lock rec_npm cur_npm
  cur_template_sha="$(sha256_of "$TEMPLATE_SRC")"
  if [ ! -f "$EPOCH_RECORD" ]; then gate_add "no-epoch-record"; return; fi
  if [ "$(record_get vm_name)" != "$VM_NAME" ]; then gate_add "record-vm-mismatch"; fi
  rec_template_sha="$(record_get template_sha256)"
  [ -n "$rec_template_sha" ] && [ "$rec_template_sha" = "$cur_template_sha" ] \
    || gate_add "template-sha-mismatch"
  rec_epoch="$(record_get epoch)"
  if [ "$STATUS" = Running ]; then guest_epoch="$(guest_claim epoch)"; else guest_epoch="$(record_get guest_epoch)"; fi
  [ -n "$rec_epoch" ] && [ "$rec_epoch" = "$guest_epoch" ] || gate_add "epoch-mismatch"
  rec_lock="$(record_get lockfile_sha256)"; rec_npm="$(record_get npm_global_sha256)"
  if [ "$STATUS" = Running ]; then
    cur_lock="$(guest_lockfile_sha)"; cur_npm="$(guest_npm_global_sha)"
  else
    cur_lock="$(record_get guest_lockfile_sha256)"; cur_npm="$(record_get guest_npm_global_sha256)"
  fi
  { [ -n "$rec_lock" ] && [ "$rec_lock" != unknown ] && [ "$rec_lock" = "$cur_lock" ] \
    && [ -n "$rec_npm" ] && [ "$rec_npm" != unknown ] && [ "$rec_npm" = "$cur_npm" ]; } \
    || gate_add "toolchain-hash-mismatch"
  [ "$(record_get last_health_ok)" = "true" ] || gate_add "previous-health-not-ok"
}

write_mode_marker() { # mode epoch reason
  mkdir -p "$INSTANCE_DIR"
  {
    printf 'mode=%s\n' "$1"
    printf 'epoch=%s\n' "$2"
    printf 'template_sha256=%s\n' "$(sha256_of "$TEMPLATE_SRC")"
    printf 'reason=%s\n' "$3"
  } > "$MODE_MARKER"
  chmod 0644 "$MODE_MARKER"
}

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

# One boot through the existing root-provision path. $1=mode $2=epoch $3=reason
boot_once() {
  local mode="$1" epoch="$2" reason="$3"
  local status
  status="$(limactl list --format '{{.Name}} {{.Status}}' 2>/dev/null | awk -v n="$VM_NAME" '$1==n {print $2; exit}')"
  if [ "$status" = Running ]; then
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
  write_mode_marker "$mode" "$epoch" "$reason"
  echo "==> provision_mode=$mode epoch=$epoch reason=$reason"

  local instance_yaml="$HOME/.lima/$VM_NAME/lima.yaml"
  [ -f "$instance_yaml" ] || { echo "ERROR: missing instance config $instance_yaml" >&2; exit 1; }
  local template_dst="$HOME/.lima/_templates/hardened.yaml"
  mkdir -p "$(dirname "$template_dst")"
  if [ -f "$template_dst" ] && ! cmp -s "$TEMPLATE_SRC" "$template_dst"; then
    cp "$template_dst" "$template_dst.bak.$(date +%Y%m%d%H%M%S)"
  fi
  cp "$TEMPLATE_SRC" "$template_dst"
  limactl template validate "$template_dst"
  ruby -ryaml -e '
    instance_path, template_path = ARGV
    instance = YAML.load_file(instance_path)
    template = YAML.load_file(template_path)
    instance["provision"] = template["provision"]
    instance["portForwards"] = template["portForwards"]
    File.write(instance_path, "# HARDENED Lima template (resolved instance)\n" + YAML.dump(instance))
  ' "$instance_yaml" "$TEMPLATE_SRC"
  limactl template validate "$instance_yaml"

  echo "==> proxy supervisor: waiting for the provision-time tunnel"
  bash "$PROXY_SH" ensure --wait "$VM_NAME" &
  local ensure_pid=$!
  trap 'kill "$ensure_pid" 2>/dev/null || true; wait "$ensure_pid" 2>/dev/null || true' EXIT

  echo "==> limactl start $VM_NAME (root provisioning + finalizer, mode=$mode)"
  local start_rc=0
  limactl start "$VM_NAME" --timeout 30m || start_rc=$?
  if [ "$start_rc" -ne 0 ]; then
    echo "==> Lima's 10-minute monitor timed out; awaiting actual provisioning completion"
    wait_for_provision_completion "$VM_NAME"
  fi

  if kill -0 "$ensure_pid" 2>/dev/null; then
    kill -TERM "$ensure_pid" 2>/dev/null || true
    wait "$ensure_pid" 2>/dev/null || true
  elif ! wait "$ensure_pid"; then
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
  bash "$PROXY_SH" sync-env "$VM_NAME"
}

# Security posture is never skipped (NIN-781): nftables table, finalized
# marker and no non-root NOPASSWD sudoers grants, checked read-only in guest.
check_security_posture() {
  limactl shell "$VM_NAME" -- sh -c '
    nft list table inet nine_lima_tailscale >/dev/null 2>&1 &&
    test -r /var/lib/nine-lima/runtime-finalized &&
    ! grep -Rhs "NOPASSWD" /etc/sudoers /etc/sudoers.d 2>/dev/null | grep -qv "^root" &&
    echo posture-ok' >/dev/null 2>&1
}

# Persist the host record after a verified boot. Guest values are claims
# captured for the next gate comparison; unknown stays unknown.
update_epoch_record() { # epoch mode
  local epoch="$1" mode="$2"
  mkdir -p "$INSTANCE_DIR"
  local guest_epoch guest_lock guest_npm built_at base_vm
  guest_epoch="$(guest_claim epoch)"; [ -n "$guest_epoch" ] || guest_epoch="unknown"
  guest_lock="$(guest_claim lockfile_sha256)"; [ -n "$guest_lock" ] || guest_lock="unknown"
  guest_npm="$(guest_npm_global_sha)"; [ -n "$guest_npm" ] || guest_npm="unknown"
  built_at="$(guest_claim built_at)"; [ -n "$built_at" ] || built_at="unknown"
  base_vm="$(record_get base_vm)"
  {
    printf 'vm_name=%s\n' "$VM_NAME"
    [ -z "$base_vm" ] || printf 'base_vm=%s\n' "$base_vm"
    printf 'template_sha256=%s\n' "$(sha256_of "$TEMPLATE_SRC")"
    printf 'epoch=%s\n' "$epoch"
    printf 'guest_epoch=%s\n' "$guest_epoch"
    printf 'lockfile_sha256=%s\n' "$guest_lock"
    printf 'guest_lockfile_sha256=%s\n' "$guest_lock"
    printf 'npm_global_sha256=%s\n' "$guest_npm"
    printf 'guest_npm_global_sha256=%s\n' "$guest_npm"
    printf 'built_at=%s\n' "$built_at"
    printf 'last_mode=%s\n' "$mode"
    printf 'last_health_ok=%s\n' "$HEALTH_OK"
    printf 'last_health_state=%s\n' "$HEALTH_STATE"
    printf 'freshness_age=%s\n' "$HEALTH_FRESHNESS_AGE"
    printf 'recorded_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } > "$EPOCH_RECORD"
  chmod 0644 "$EPOCH_RECORD"
}

REC_EPOCH="$(record_get epoch)"
case "$REC_EPOCH" in ''|*[!0-9]*) REC_EPOCH=0 ;; esac
FULL_EPOCH=$((REC_EPOCH + 1))
MODE="full"; REASON="default"; EPOCH="$FULL_EPOCH"
if [ "$CONVERGE" = 1 ]; then REASON="converge-flag"; fi
if [ "$FAST_START" = 1 ]; then
  evaluate_fast_gate
  if [ -z "$GATE_REASONS" ]; then
    MODE="fast"; REASON="four-evidence-match"; EPOCH="$REC_EPOCH"
    echo "==> --fast-start: four evidences match (template sha, epoch=$EPOCH, toolchain hashes, previous health ok) — skipping converge"
  else
    MODE="full"; REASON="fast-start-fallback:$GATE_REASONS"; EPOCH="$FULL_EPOCH"
    echo "==> --fast-start requested but gate failed ($GATE_REASONS) — falling back to full converge" >&2
  fi
fi

boot_once "$MODE" "$EPOCH" "$REASON"

if [ "$MODE" = fast ]; then
  if ! check_security_posture; then
    echo "ERROR: security posture check failed after fast start (nftables/finalized/sudoers)" >&2
    exit 1
  fi
  echo "==> security posture ok (nftables + finalized marker + sudoers)"
  if run_health; then
    echo "==> nine-lima-health ok=true freshness_age=$HEALTH_FRESHNESS_AGE"
  else
    echo "==> nine-lima-health not ok (state=$HEALTH_STATE) after fast start — automatic full converge (once)" >&2
    MODE="full"; REASON="health-failed-after-fast-start"; EPOCH="$FULL_EPOCH"
    boot_once "$MODE" "$EPOCH" "$REASON"
    if run_health; then
      echo "==> nine-lima-health ok=true after fallback freshness_age=$HEALTH_FRESHNESS_AGE"
    else
      echo "ERROR: nine-lima-health still not ok after one full converge (state=$HEALTH_STATE); not ready, no further retry" >&2
      update_epoch_record "$EPOCH" "$MODE"
      exit 1
    fi
  fi
else
  # Full path: health is recorded as next round's evidence, never faked.
  # Unavailable health (NIN-783 not landed) is explicit and simply means the
  # next --fast-start falls back.
  if run_health; then
    echo "==> nine-lima-health ok=true freshness_age=$HEALTH_FRESHNESS_AGE"
  else
    echo "==> nine-lima-health state=$HEALTH_STATE (recorded; next --fast-start will fall back unless ok=true)"
  fi
fi

"$SCRIPT_DIR/verify-vm.sh" "$VM_NAME"
update_epoch_record "$EPOCH" "$MODE"

if [ "$PROXY_GIVEN" = 1 ]; then
  printf '\n✅ VM started and finalized: %s (proxy port=%s, mode=%s epoch=%s)\n' "$VM_NAME" "$PROXY_PORT_OPT" "$MODE" "$EPOCH"
else
  printf '\n✅ VM started and finalized: %s (direct outbound, mode=%s epoch=%s)\n' "$VM_NAME" "$MODE" "$EPOCH"
fi
