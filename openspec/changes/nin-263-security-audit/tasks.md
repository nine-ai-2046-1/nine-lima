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

## 4. Close-out (initial cycle)

- [x] 4.1 Post `[SUCCESS]` (or `[ERROR]`) comment on NIN-263 with summary.
- [x] 4.2 Set NIN-263 to ReadyForReview.
- [ ] 4.3 Archive the OpenSpec change after reviewer acceptance.

## 5. Rework (2026-12-02) — refresh to current branch + NIN-273 extension

- [x] 5.1 Read all NIN-263 comments including the 2026-12-01 "要改（minor）"
  review; record its required doc follow-ups (residual-risk wording, F-16
  mapping correction) as rework scope.
- [x] 5.2 Re-verify every `file:line` claim of F-01..F-18 against HEAD
  `2633048`; record drift inline per finding (line moves, `upgradePackages:
  false`, deployed template now flag-rendered, guides updated).
- [x] 5.3 Re-prove key findings live: F-04 (LAN ping on new-template VM),
  F-08/F-09/F-10 (fresh on `nin273-proof`), F-05 closure (verify canaries
  A/B/C, 27/0 run).
- [x] 5.4 Audit the NIN-273 machinery as attack surface (marker trust,
  SSRF fence bypass attempts, loopback binds, port-squatting, pid-file
  kills, sync-env carriers, fixture/tests hygiene) → Area E findings
  F-19..F-26 with severities and proposed dispositions.
- [x] 5.5 Run live SSRF-fence probes against `127.0.0.1:7891`
  (13 hostile classes rejected, public allowed, pipelining checked) —
  Appendix B.1.
- [x] 5.6 Confirm dispositions: NIN-279/NIN-280 exist, D-001..D-005
  present; **no new issues created** — new gaps recorded in the audit with
  proposed dispositions and reported to the owner.
  *(Update 2026-12-02: the F-01 + F-13 dispositions folded into NIN-279
  were implemented by NIN-279 — free-tts/edge-tts install, skill download
  and verify checks removed; see change `nin-279-remove-free-tts`.)*
- [x] 5.7 Apply the reviewer's minor follow-up: residual-risk items 1-2,
  F-16 mapping (→ NIN-273 + NIN-264), mapping table, gap table, and
  `decisions.md` D-003 item 3.
- [x] 5.8 Keep `dev/docs/tech.md` links/known-gaps coherent with the
  refreshed audit (26 findings).
- [x] 5.9 Shared-state safety: marker left `present`/`port=9999`,
  fixtures 7890/9999 alive, `for-verify` untouched (status rc=0).
- [x] 5.10 `openspec validate nin-263-security-audit` passes; post
  `[SUCCESS]` with exact commands; status → ReadyForReview; commit + push.
- [ ] 5.11 Archive the OpenSpec change after reviewer acceptance (never
  before).
