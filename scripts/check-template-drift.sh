#!/usr/bin/env bash
# ====================================================================
# check-template-drift.sh — read-only three-way template drift detection
#
# Usage: ./scripts/check-template-drift.sh [vm-name]
#
# What it checks (NIN-280, audit finding F-02):
#   L1  repo `templates/hardened.yaml` --render(marker port)--> deployed
#       `~/.lima/_templates/hardened.yaml`
#   L2  the expected render vs every instance `~/.lima/<name>/lima.yaml`
#       enumerated with `limactl list` (field level: hostLoopback,
#       propagateProxyEnv, vmType, mounts set, portForwards guestPort).
#       Instances NOT built from the hardened template are SKIPped.
#
# Why field-level for L2: limactl resolves/normalizes the template into
# the instance file (`base:` expanded, indentation rewritten), so a byte
# diff would report drift even on a perfectly consistent VM. The fields
# compared are the ones create-vm.sh / start-vm.sh actually write or
# that define the security posture.
#
# Contract:
#   * READ-ONLY — writes only to a mktemp file. Never edits a template,
#     an instance lima.yaml or the proxy marker. No VM is booted, no port
#     is probed: the expected port comes ONLY from the marker's `port=`
#     line (Decision 2026-12-02 / D-005 — no auto-detect).
#   * The render mirrors create-vm.sh exactly (same two sed commands),
#     so "expected deployed state" never diverges from the real writer.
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
      rendered with the marker's port (or the portForwards block removed
      when the marker is `absent`) — the same render create-vm.sh does.
  L2  expected render vs each instance ~/.lima/<name>/lima.yaml
      (limactl list; field level: hostLoopback, propagateProxyEnv,
      vmType, mounts, portForwards guestPort vs marker port).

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

# --- marker: the ONLY source of the expected port (D-005, never probed) ---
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
    echo "marker: present port=${MPORT} (from ${MARKER}) — expected render uses ${MPORT}"
    ;;
  absent)
    echo "marker: absent (from ${MARKER}) — expected render has no portForwards block"
    ;;
  *)
    drift "marker missing: $MARKER — expected template/instance state is undefined"
    hint "run: lima-cli create-vm <name> --proxy <port> (the marker is written only from the --proxy flag, D-005)"
    echo; echo "RESULT: $DRIFT drift, $CLEAN clean, $SKIP skipped"
    exit 1
    ;;
esac

# --- expected deployed state = render(repo, marker) — same seds as create-vm.sh ---
RENDERED="$(mktemp)"
trap 'rm -f "$RENDERED"' EXIT
if [ "$MSTATE" = "present" ]; then
  sed "s/__NIN273_PROXY_PORT__/${MPORT}/g" "$TEMPLATE_SRC" > "$RENDERED"
else
  sed '/^# NIN273-PORTFORWARDS-START$/,/^# NIN273-PORTFORWARDS-END$/d' \
    "$TEMPLATE_SRC" > "$RENDERED"
fi

# --- helpers -------------------------------------------------------
val_of() { # $1=file $2=key  -> first value of "<key>:" at line start (comments excluded by pattern)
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

pf_ports() { # $1=file -> every guestPort value inside the portForwards block
  awk '
    /^portForwards:/ { inf=1; next }
    inf && /^[A-Za-z]/ { inf=0 }
    inf && /guestPort:/ { for (i = 1; i <= NF; i++) if ($i == "guestPort:") print $(i+1) }
  ' "$1"
}

pf_ignores() { # $1=file -> every ignore value inside the portForwards block
  awk '
    /^portForwards:/ { inf=1; next }
    inf && /^[A-Za-z]/ { inf=0 }
    inf && /ignore:/ { for (i = 1; i <= NF; i++) if ($i == "ignore:") print $(i+1) }
  ' "$1"
}

# ====================================================================
# L1 — repo template vs deployed template
# ====================================================================
echo "[L1] repo template -> deployed template"
if [ ! -f "$TEMPLATE_DST" ]; then
  drift "deployed template missing: ${TEMPLATE_DST}"
  hint "run: lima-cli create-vm <name> --proxy ${MPORT:-<port>} (installs the rendered template)"
elif cmp -s "$RENDERED" "$TEMPLATE_DST"; then
  if [ "$MSTATE" = "present" ]; then
    ok "deployed == render(repo, marker port=${MPORT}) — ${TEMPLATE_DST}"
  else
    ok "deployed == render(repo, marker=absent, portForwards block removed) — ${TEMPLATE_DST}"
  fi
else
  if [ "$MSTATE" = "present" ]; then
    drift "deployed differs from render(repo, marker port=${MPORT}) — ${TEMPLATE_DST}"
  else
    drift "deployed differs from render(repo, marker=absent) — ${TEMPLATE_DST}"
  fi
  # diff exits 1 when files differ — keep going (|| true) so the summary
  # and hints still print; the drift counter decides the final exit code.
  DIFF_LINES="$(diff "$RENDERED" "$TEMPLATE_DST" | wc -l | tr -d ' ' || true)"
  printf '      diff: %s line(s) differ (expected vs deployed)\n' "$DIFF_LINES"
  diff -u "$RENDERED" "$TEMPLATE_DST" | sed -n '3,22p' | sed 's/^/      /' || true
  hint "re-render the deployed template (create-vm/start-vm do this on every run):"
  if [ "$MSTATE" = "present" ]; then
    hint "sed 's/__NIN273_PROXY_PORT__/${MPORT}/g' templates/hardened.yaml > ${TEMPLATE_DST}"
  else
    hint "sed '/^# NIN273-PORTFORWARDS-START\$/,/^# NIN273-PORTFORWARDS-END\$/d' templates/hardened.yaml > ${TEMPLATE_DST}"
  fi
fi

# ====================================================================
# L2 — expected render vs each instance lima.yaml
# ====================================================================
echo "[L2] expected render -> instance lima.yaml"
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

# expected field values come from the rendered repo template
EXP_HL="$(val_of "$RENDERED" hostLoopback)"
EXP_PPE="$(val_of "$RENDERED" propagateProxyEnv)"
EXP_VT="$(val_of "$RENDERED" vmType)"
EXP_MOUNTS="$(mounts_of "$RENDERED")"

# shellcheck disable=SC2086
for name in $NAMES; do
  IY="$HOME/.lima/$name/lima.yaml"
  if [ ! -f "$IY" ]; then
    drift "$name: limactl lists it but $IY is missing"
    hint "re-create the instance: lima-cli create-vm ${name} --proxy ${MPORT:-<port>}"
    continue
  fi
  # not built from the hardened template -> out of scope, not drift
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
  if [ -n "$EXP_HL" ]; then
    if [ "$ACT_HL" != "$EXP_HL" ]; then
      if [ -z "$ACT_HL" ]; then
        drift "$name: hostLoopback unset (Lima builtin default applies) != ${EXP_HL} (template)"
      else
        drift "$name: hostLoopback: ${ACT_HL} != ${EXP_HL} (template)"
      fi
      hint "stale-template instance (predates the NIN-273 posture) — recreate: lima-cli create-vm ${name} --proxy ${MPORT:-<port>} (never hand-edit a running VM's lima.yaml)"
    fi
  fi
  if [ -n "$EXP_PPE" ] && [ "$ACT_PPE" != "$EXP_PPE" ]; then
    if [ -z "$ACT_PPE" ]; then
      drift "$name: propagateProxyEnv unset (Lima builtin default applies) != ${EXP_PPE} (template)"
    else
      drift "$name: propagateProxyEnv: ${ACT_PPE} != ${EXP_PPE} (template)"
    fi
    hint "posture drift — recreate: lima-cli create-vm ${name} --proxy ${MPORT:-<port>}"
  fi
  if [ -n "$EXP_VT" ] && [ "$ACT_VT" != "$EXP_VT" ]; then
    if [ -z "$ACT_VT" ]; then
      drift "$name: vmType unset (Lima builtin default applies) != ${EXP_VT} (template)"
    else
      drift "$name: vmType: ${ACT_VT} != ${EXP_VT} (template)"
    fi
    hint "posture drift — recreate: lima-cli create-vm ${name} --proxy ${MPORT:-<port>}"
  fi

  # -- mounts set ----------------------------------------------------
  if [ "$ACT_MOUNTS" != "$EXP_MOUNTS" ]; then
    drift "$name: mounts differ from the template (location + writable)"
    printf '      expected: %s\n' "$(printf '%s' "$EXP_MOUNTS" | paste -sd ';' -)"
    printf '      actual:   %s\n' "$(printf '%s' "$ACT_MOUNTS" | paste -sd ';' -)"
    hint "extra/removed mount vs the template — drop it, or accept it as a documented unlock (guides/05); recreate to return to the template posture"
  fi

  # -- portForwards vs the marker port (create-vm/start-vm patch semantics) --
  if [ "$MSTATE" = "present" ]; then
    PFS="$(pf_ports "$IY")"
    PFI="$(pf_ignores "$IY")"
    if ! printf '%s\n' "$PFS" | grep -qx "$MPORT"; then
      drift "$name: portForwards guestPort mismatch — expected guestPort: ${MPORT} + ignore: true (marker=present), found: $(printf '%s' "${PFS:-none}" | paste -sd ',' -)"
      hint "re-run: lima-cli start-vm ${name} --proxy ${MPORT} (re-patches the instance portForwards; the instance file is resolved at creation)"
    elif ! printf '%s\n' "$PFI" | grep -qx "true"; then
      drift "$name: portForwards entry for guestPort ${MPORT} lacks ignore: true — Lima would auto-forward the guest listener onto the host proxy port"
      hint "re-run: lima-cli start-vm ${name} --proxy ${MPORT} (re-patches the instance portForwards)"
    fi
  else
    if grep -q '^portForwards:' "$IY"; then
      drift "$name: stale portForwards block (marker=absent — direct outbound, no listener to protect)"
      hint "re-run: lima-cli start-vm ${name} (removes the block when the marker is absent)"
    fi
  fi

  if [ "$DRIFT" -eq "$BEFORE" ]; then
    ok "$name: consistent — hostLoopback/propagateProxyEnv/vmType/mounts/portForwards match the rendered template (marker ${MSTATE}${MPORT:+ port=${MPORT}})"
  fi
done

echo
if [ "$DRIFT" -gt 0 ]; then
  echo "RESULT: $DRIFT drift, $CLEAN clean, $SKIP skipped — EXIT 1 (drift detected)"
  exit 1
fi
echo "RESULT: $DRIFT drift, $CLEAN clean, $SKIP skipped — EXIT 0 (no drift)"
exit 0
