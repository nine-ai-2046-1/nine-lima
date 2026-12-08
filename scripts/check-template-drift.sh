#!/usr/bin/env bash
# ====================================================================
# check-template-drift.sh — read-only three-way template drift detection
#
# Usage: ./scripts/check-template-drift.sh [vm-name]
#
# What it checks (NIN-280, audit finding F-02):
#   L1  repo `templates/hardened.yaml` == deployed
#       `~/.lima/_templates/hardened.yaml` (direct byte comparison)
#   L2  repo `templates/hardened.yaml` vs every instance
#       `~/.lima/<name>/lima.yaml` enumerated with `limactl list`
#       (field level: hostLoopback, propagateProxyEnv, vmType, mounts set,
#       and portForwards 1..65535 proto=any ignore=true with no active
#       forwards). Instances NOT built from the hardened template are SKIPped.
#
# Why field-level for L2: limactl resolves/normalizes the template into
# the instance file (`base:` expanded, indentation rewritten), so a byte
# diff would report drift even on a perfectly consistent VM.
#
# Contract:
#   * READ-ONLY — never edits a template, an instance lima.yaml or the
#     proxy marker. No VM is booted, no port is probed: marker validity
#     comes ONLY from reading `~/lima-shared/.proxy-state` (D-005).
#   * Idempotent and cheap: `limactl list` + file reads only.
#
# Exit codes: 0 = no drift, 1 = drift detected, 2 = usage/environment.
# ====================================================================
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"

usage() {
  cat <<'EOF'
Usage: ./scripts/check-template-drift.sh [vm-name]

Read-only three-way template drift check (NIN-280 / audit F-02):
  L1  repo templates/hardened.yaml  ==  ~/.lima/_templates/hardened.yaml
  L2  repo templates/hardened.yaml  ->  each instance ~/.lima/<name>/lima.yaml
      (limactl list; field level: hostLoopback, propagateProxyEnv,
      vmType, mounts, portForwards guestPortRange [1, 65535] proto=any
      ignore=true with no active forwards).

  [vm-name]   optional: check L1 + only that VM (L2), instead of all.

Read-only: no template/lima.yaml/marker is modified, no VM is booted,
no port is probed (D-005). Exit 0 = clean, 1 = drift, 2 = usage error.

Examples:
  ./scripts/check-template-drift.sh            # host-wide
  ./scripts/check-template-drift.sh wallstreet # one VM
  lima-cli check-drift [vm-name]               # via the CLI
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  "") VM_ONLY="" ;;
  -*) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
  *) VM_ONLY="$1"; shift ;;
esac
if [ $# -gt 0 ]; then
  echo "ERROR: unexpected argument: $1" >&2
  usage >&2
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
TEMPLATE_SRC="$REPO_ROOT/templates/hardened.yaml"
TEMPLATE_DST="$HOME/.lima/_templates/hardened.yaml"
MARKER="$HOME/lima-shared/.proxy-state"

DRIFT=0; CLEAN=0; SKIP=0
ok()   { printf '  ✅ %s\n' "$1"; CLEAN=$((CLEAN+1)); }
drift(){ printf '  ❌ DRIFT: %s\n' "$1"; DRIFT=$((DRIFT+1)); }
skip() { printf '  ⚪ SKIP: %s\n' "$1"; SKIP=$((SKIP+1)); }
hint() { printf '      hint: %s\n' "$1"; }

# --- environment errors (exit 2) ---
if [ ! -f "$TEMPLATE_SRC" ]; then
  echo "ERROR: repo template not found: $TEMPLATE_SRC" >&2
  exit 2
fi
if ! command -v limactl >/dev/null 2>&1; then
  echo "ERROR: limactl not found — run: $SCRIPT_DIR/install-lima.sh" >&2
  exit 2
fi

# --- marker: read-only sanity check (D-005, never probed) ---
MSTATE="missing"; MPORT=""
if [ -f "$MARKER" ]; then
  MSTATE="$(head -1 "$MARKER" | tr -d '[:space:]')"
  MPORT="$(sed -n 's/^port=//p' "$MARKER" | head -1)"
fi

echo "═══ Template drift check (NIN-280) — read-only ═══"
case "$MSTATE" in
  present)
    if ! printf '%s' "$MPORT" | grep -qE '^[1-9][0-9]{0,4}$' || [ "$MPORT" -gt 65535 ]; then
      drift "marker=present but port='$MPORT' is not a valid 1-65535 integer ($MARKER)"
      hint "re-run: lima-cli create-vm <name> --proxy <port> (writes the marker from the flag; no default, no auto-detect)"
      echo; echo "RESULT: $DRIFT drift, $CLEAN clean, $SKIP skipped"
      exit 1
    fi
    echo "marker: present port=${MPORT} (from ${MARKER})"
    ;;
  absent)
    echo "marker: absent (from ${MARKER})"
    ;;
  *)
    drift "marker missing: $MARKER — expected host proxy policy state is undefined"
    hint "run: lima-cli create-vm <name> [--proxy <port>] (the marker is written only from the --proxy flag, D-005)"
    echo; echo "RESULT: $DRIFT drift, $CLEAN clean, $SKIP skipped"
    exit 1
    ;;
esac

# --- helpers -------------------------------------------------------
val_of() { # $1=file $2=key -> first value of "<key>:" at line start (comments excluded)
  awk -v k="$2" '$0 ~ ("^[[:space:]]*" k ":") { print $2; exit }' "$1"
}

mounts_of() { # $1=file -> one "location writable=<bool>" line per mount entry
  awk '
    /^mounts:/ {
      if ($0 ~ /null/) { print "(null)"; exit }
      f=1; next
    }
    f && /^[A-Za-z]/ { f=0 }
    f && /location:/ { s=$0; sub(/.*location:[[:space:]]*/, "", s); gsub(/"/, "", s); loc=s; next }
    f && /writable:/ {
      s=$0; sub(/.*writable:[[:space:]]*/, "", s); sub(/[[:space:]].*/, "", s)
      if (loc != "") { print loc " writable=" s; loc="" }
    }
  ' "$1"
}

check_pf_valid() { # $1=file -> exit 0 iff portForwards has 1..65535 proto=any ignore=true and no active forwards
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0]) || {}
    pf = data["portForwards"]
    if !pf.is_a?(Array) || pf.empty?
      puts "none"
      exit 1
    end
    active = pf.reject { |r| r.is_a?(Hash) && r["ignore"] == true }
    if !active.empty?
      puts "active=#{active.inspect}"
      exit 1
    end
    has_full = pf.any? do |r|
      r["guestPortRange"] == [1, 65535] &&
        r["proto"].to_s == "any" &&
        r["ignore"] == true &&
        r["guestIP"].to_s == "0.0.0.0" &&
        r["guestIPMustBeZero"] == false
    end
    if !has_full
      puts pf.inspect
      exit 1
    end
    puts "ok"
  ' "$1" 2>/dev/null
}

# ====================================================================
# L1 — repo template vs deployed template
# ====================================================================
echo "[L1] repo template -> deployed template"
if [ ! -f "$TEMPLATE_DST" ]; then
  drift "deployed template missing: ${TEMPLATE_DST}"
  hint "run: bash scripts/build-and-deploy.sh (or lima-cli setup)"
elif cmp -s "$TEMPLATE_SRC" "$TEMPLATE_DST"; then
  ok "deployed == repo template — ${TEMPLATE_DST}"
else
  drift "deployed differs from repo template — ${TEMPLATE_DST}"
  DIFF_LINES="$(diff "$TEMPLATE_SRC" "$TEMPLATE_DST" | wc -l | tr -d ' ' || true)"
  printf '      diff: %s line(s) differ (repo vs deployed)\n' "$DIFF_LINES"
  diff -u "$TEMPLATE_SRC" "$TEMPLATE_DST" | sed -n '3,22p' | sed 's/^/      /' || true
  hint "redeploy template: bash scripts/build-and-deploy.sh"
fi

# ====================================================================
# L2 — expected template vs each instance lima.yaml
# ====================================================================
echo "[L2] expected template -> instance lima.yaml"
if [ -n "$VM_ONLY" ]; then
  NAMES="$VM_ONLY"
  if [ ! -f "$HOME/.lima/${VM_ONLY}/lima.yaml" ]; then
    echo "ERROR: no instance lima.yaml for '${VM_ONLY}' ($HOME/.lima/${VM_ONLY}/lima.yaml)" >&2
    exit 2
  fi
else
  NAMES="$(limactl list --format '{{.Name}}' 2>/dev/null || true)"
  if [ -z "$NAMES" ]; then
    echo "  ⚪ SKIP: no Lima instances found (limactl list empty)"
    NAMES=""
  fi
fi

EXP_HL="$(val_of "$TEMPLATE_SRC" hostLoopback)"
EXP_PPE="$(val_of "$TEMPLATE_SRC" propagateProxyEnv)"
EXP_VT="$(val_of "$TEMPLATE_SRC" vmType)"
EXP_MOUNTS="$(mounts_of "$TEMPLATE_SRC")"

# shellcheck disable=SC2086
for name in $NAMES; do
  IY="$HOME/.lima/$name/lima.yaml"
  if [ ! -f "$IY" ]; then
    drift "$name: limactl lists it but $IY is missing"
    hint "re-create the instance: lima-cli create-vm ${name}${MPORT:+ --proxy ${MPORT}}"
    continue
  fi
  if ! grep -q 'HARDENED Lima template' "$IY"; then
    skip "$name: not built from the hardened template (no template header) — $(head -1 "$IY" | cut -c1-60)"
    continue
  fi

  BEFORE="$DRIFT"
  ACT_HL="$(val_of "$IY" hostLoopback)"
  ACT_PPE="$(val_of "$IY" propagateProxyEnv)"
  ACT_VT="$(val_of "$IY" vmType)"
  ACT_MOUNTS="$(mounts_of "$IY")"

  # -- posture fields ------------------------------------------------
  if [ -n "$EXP_HL" ] && [ "$ACT_HL" != "$EXP_HL" ]; then
    if [ -z "$ACT_HL" ]; then
      drift "$name: hostLoopback unset (Lima builtin default applies) != ${EXP_HL} (template)"
    else
      drift "$name: hostLoopback: ${ACT_HL} != ${EXP_HL} (template)"
    fi
    hint "stale-template instance (predates the NIN-273 posture) — recreate: lima-cli create-vm ${name}${MPORT:+ --proxy ${MPORT}} (never hand-edit a running VM's lima.yaml)"
  fi
  if [ -n "$EXP_PPE" ] && [ "$ACT_PPE" != "$EXP_PPE" ]; then
    if [ -z "$ACT_PPE" ]; then
      drift "$name: propagateProxyEnv unset (Lima builtin default applies) != ${EXP_PPE} (template)"
    else
      drift "$name: propagateProxyEnv: ${ACT_PPE} != ${EXP_PPE} (template)"
    fi
    hint "posture drift — recreate: lima-cli create-vm ${name}${MPORT:+ --proxy ${MPORT}}"
  fi
  if [ -n "$EXP_VT" ] && [ "$ACT_VT" != "$EXP_VT" ]; then
    if [ -z "$ACT_VT" ]; then
      drift "$name: vmType unset (Lima builtin default applies) != ${EXP_VT} (template)"
    else
      drift "$name: vmType: ${ACT_VT} != ${EXP_VT} (template)"
    fi
    hint "posture drift — recreate: lima-cli create-vm ${name}${MPORT:+ --proxy ${MPORT}}"
  fi

  # -- mounts set ----------------------------------------------------
  if [ "$ACT_MOUNTS" != "$EXP_MOUNTS" ]; then
    drift "$name: mounts differ from the template (location + writable)"
    printf '      expected: %s\n' "$(printf '%s' "$EXP_MOUNTS" | paste -sd ';' -)"
    printf '      actual:   %s\n' "$(printf '%s' "$ACT_MOUNTS" | paste -sd ';' -)"
    hint "extra/removed mount vs the template — drop it, or accept it as a documented unlock (guides/05); recreate to return to the template posture"
  fi

  # -- portForwards: require 1..65535 proto=any ignore=true & no active forwards --
  PF_DESC=""
  if ! PF_DESC="$(check_pf_valid "$IY")"; then
    drift "$name: portForwards mismatch — expected guestPortRange [1, 65535] + proto: any + ignore: true with no active forwards, found: ${PF_DESC:-invalid}"
    hint "re-run: lima-cli start-vm ${name}${MPORT:+ --proxy ${MPORT}} (synchronizes instance portForwards + provision)"
  fi

  # -- param: ensure no transient NINE_LIMA_* boot params remain in lima.yaml --
  LEFTOVER_PARAMS="$(ruby -ryaml -e '
    d = YAML.load_file(ARGV[0]) || {}
    p = d["param"]
    if p.is_a?(Hash)
      ks = p.keys.select { |k| k.to_s.start_with?("NINE_LIMA_") }
      puts ks.join(",") unless ks.empty?
    end
  ' "$IY" 2>/dev/null || true)"
  if [ -n "$LEFTOVER_PARAMS" ]; then
    drift "$name: transient boot param(s) still present in lima.yaml: ${LEFTOVER_PARAMS}"
    hint "re-run: lima-cli start-vm ${name}${MPORT:+ --proxy ${MPORT}} (cleans transient boot params)"
  fi

  if [ "$DRIFT" -eq "$BEFORE" ]; then
    ok "$name: consistent — hostLoopback/propagateProxyEnv/vmType/mounts/portForwards match template"
  fi
done

echo
if [ "$DRIFT" -gt 0 ]; then
  echo "RESULT: $DRIFT drift, $CLEAN clean, $SKIP skipped — EXIT 1 (drift detected)"
  exit 1
fi
echo "RESULT: $DRIFT drift, $CLEAN clean, $SKIP skipped — EXIT 0 (no drift)"
exit 0
