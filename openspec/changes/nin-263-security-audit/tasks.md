# Tasks: nin-263-security-audit

## 1. Evidence collection

- [x] 1.1 Read all VM-lifecycle sources on `dev/enhancement` (`bin/lima-cli`,
  `scripts/*.sh`, `templates/hardened.yaml`, `agents/lima-cli/SKILL.md`,
  `guides/`).
- [x] 1.2 Diff deployed `~/.lima/_templates/hardened.yaml` against repo
  template; record drift.
- [x] 1.3 Inspect real VM `wallstreet` (Running): `lima.yaml` posture,
  mounts, sudoers, listening ports, apt sources, unattended-upgrades,
  stored credentials, opencode service.
- [x] 1.4 Connectivity probes: guest→host loopback, guest→Mac LAN IP,
  guest→LAN neighbour, guest→internet, guest→host-forwarded ports.
- [x] 1.5 Host-side: listener bindings (`lsof`), macOS firewall state,
  pf rules presence.

## 2. Analysis

- [x] 2.1 Classify each observation into attack surface / trust boundary /
  residual risk with severity.
- [x] 2.2 Map every finding to a sibling issue (NIN-264..279) or mark GAP.
- [x] 2.3 Identify cross-issue tensions (e.g. hostLoopback needed by
  NIN-273 vs isolation goals of NIN-264/271).

## 3. Deliverable

- [x] 3.1 Write `dev/docs/audit-security-risk-2026-12-01.md` with all
  findings, severities, evidence, mappings, and residual-risk summary.
- [x] 3.2 Link the audit from `dev/docs/tech.md`; update known-gaps section.
- [x] 3.3 Re-check acceptance criteria against the written report.

## 4. Close-out

- [x] 4.1 Post `[SUCCESS]` (or `[ERROR]`) comment on NIN-263 with summary.
- [x] 4.2 Set NIN-263 to ReadyForReview.
- [ ] 4.3 Archive the OpenSpec change after reviewer acceptance.
