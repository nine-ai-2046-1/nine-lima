# Tasks: nin-280-template-drift

## 1. Detector (`scripts/check-template-drift.sh`)

- [x] 1.1 Read-only script (`set -euo pipefail`, English comments, `mktemp`
  + `EXIT` trap as the only write): marker parsing (`present` + `port=…` |
  `absent` | missing/invalid), L1 byte compare, L2 field compare,
  per-layer/per-VM output with `✅/❌/⚪` markers, diff summary, remediation
  hints, exit codes 0/1/2.
- [x] 1.2 L1 expected render mirrors `create-vm.sh:117-124` exactly
  (placeholder substitution when `present`, `# NIN273-PORTFORWARDS-START…END`
  block deletion when `absent`) — no divergent rendering.
- [x] 1.3 L2 field checks derived from the same render (no hand-maintained
  expectation list): `hostLoopback`, `propagateProxyEnv`, `vmType`, mounts
  set (`location`+`writable`), `portForwards` per the marker using the
  `create-vm.sh`/`start-vm.sh` patch semantics; anchored awk keys so
  template comments cannot false-match.
- [x] 1.4 Instance enumeration via `limactl list --format '{{.Name}}'`
  (covers Stopped VMs); non-hardened-template instances (`default`,
  `unit-coverage-assessment`) → `SKIP`, not drift; stale-template instances
  → drift + recreate hint.
- [x] 1.5 Port source only from the marker's `port=` line (D-005): invalid
  or missing marker → reported drift with hint, never a guess; no probe
  code anywhere (`nc`/`ncat`/`curl`/`lsof`/`ping`/`socat`/`/dev/tcp` grep
  proof).

## 2. Wiring

- [x] 2.1 `bin/lima-cli`: `check-drift` subcommand (args pass through:
  no arg = host-wide, a VM name = L1 + that VM) + usage block + example.
- [x] 2.2 `scripts/verify-vm.sh` section 7: runs the detector scoped to
  `$VM`, reports `PASS`/`FAIL` into the existing counters so
  `create-vm`'s final verification fails loud on drift.
- [x] 2.3 Documented behaviour choice: `check-drift`/`verify-vm` report +
  fail; `create-vm`/`start-vm` unchanged (they are the writers of the
  layers they own); posture/mounts never auto-overwritten — operator
  decides (recreate).

## 3. Documentation

- [x] 3.1 `dev/docs/tech.md`: CLI row, component row for
  `scripts/check-template-drift.sh`, `verify-vm` row + F-02 known-gap line
  updated to "detection implemented, residual = wallstreet recreate".
- [x] 3.2 `guides/toc.md` (file table + lima-cli example),
  `agents/lima-cli/SKILL.md` (command row), `lima-cli help`.
- [x] 3.3 `dev/docs/audit-security-risk-2026-12-01.md` F-02 rework status +
  mapping/disposition rows; `dev/docs/decisions.md` D-003 item 2.

## 4. OpenSpec

- [x] 4.1 Change `nin-280-template-drift`: proposal.md, design.md,
  tasks.md, `specs/config/template-drift/spec.md` (ADDED delta),
  `.openspec.yaml`, README.md.
- [x] 4.2 `openspec validate nin-280-template-drift` passes. NOT archived
  (archival only after reviewer acceptance).

## 5. Static proof

- [x] 5.1 `bash -n` on `scripts/check-template-drift.sh`,
  `scripts/verify-vm.sh`, `bin/lima-cli`.
- [x] 5.2 No-auto-detect grep proof (no socket/probe code) and
  marker-only port source (`sed -n 's/^port=//p'`).
- [x] 5.3 Usage/error paths: `--help` → 0; unknown option and missing VM →
  2, with no write performed.

## 6. Live proof on the real host (acceptance)

- [x] 6.1 **Clean case:** `check-template-drift.sh for-verify` and
  `… nin273-proof` → exit 0 (deployed == render(repo, marker port 9999));
  synthetic clean host (fake `HOME`) → exit 0; `verify-vm nin273-proof`
  → 28 passed / 0 failed, section 7 PASS.
- [x] 6.2 **Drift case (deployed layer):** appended one comment line to
  `~/.lima/_templates/hardened.yaml` → exit 1 naming the file with a diff
  summary + re-render hint; restored from backup (md5 before/after
  identical) → exit 0. Same perturbation while running `verify-vm` →
  section 7 FAIL + overall exit 1 (27/1), restore → PASS (28/0).
- [x] 6.3 **Instance layer:** `check-template-drift.sh wallstreet`
  (Stopped, read-only) → exit 1 with four findings (hostLoopback true,
  propagateProxyEnv unset, extra writable `~/lima-shared/out` mount,
  missing `portForwards` guestPort 9999) + recreate hints; isolated
  fake-`HOME` instance perturbation reproduces each finding without
  touching any real VM.
- [x] 6.4 **Read-only / shared state:** marker still
  `present` + `port=9999` (+ same `updated=` timestamp), deployed md5
  `c1bdb21678d19fc369ce5be6cfcac340` before and after, `for-verify`
  untouched (read-only checks only), fixtures `nc 9999 && nc 7890` OK.

## 7. Close-out

- [x] 7.1 Conventional commit + push to `origin dev/enhancement`.
- [x] 7.2 Post `[SUCCESS]` with per-acceptance-criterion evidence; set
  status ReadyForReview. OpenSpec change NOT archived (awaiting reviewer).
