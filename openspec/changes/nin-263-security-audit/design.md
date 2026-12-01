# Design: nin-263-security-audit

## Context

nine-lima provisions hardened Lima VMs on macOS for coding agents. The audit
must be evidence-based (`principle-prove-it-works`): static reading of the
branch plus probes against a real VM built from the hardened template.

Available evidence sources on this host:

- Repository at `dev/enhancement` (all scripts, template, guides, skill).
- Deployed artifacts: `~/.lima/_templates/hardened.yaml`,
  `~/.local/share/lima-cli/`, `~/lima-shared/`.
- Real VMs: `wallstreet` (Running, built from hardened template), `oc1`,
  `oc2` (Stopped, hardened template per their `lima.yaml`).
- Host-side state: `limactl list`, listener bindings (`lsof`), macOS
  application firewall state.

## Audit structure

The report is organised by the four areas the issue names:

1. **VM creation** — `install-lima.sh`, `create-vm.sh`, `lima-cli`,
   `build-and-deploy.sh`: supply chain (SHA256 pinning, third-party skill
   download), template drift, argument handling.
2. **VM configuration** — `templates/hardened.yaml` vs deployed template vs
   per-VM `lima.yaml`: network posture, mounts, SSH, containerd, updates,
   host loopback, port forwarding.
3. **App install and setup** — provisioning scripts, npm/pip installs,
   opencode service mode, free-tts skill, cron, Tailscale absence.
4. **Cross-cutting trust boundaries** — guest↔host, guest↔LAN,
   guest↔internet, guest↔guest, host-local-process↔guest-service.

## Severity scale

| Severity | Meaning |
|---|---|
| Critical | Direct path to host compromise or secrets exfiltration |
| High | Breaks a stated security goal of the template; exploitable with low effort |
| Medium | Weakens defence in depth; needs conditions to exploit |
| Low | Hardening gap; no current exploit path |
| Info | Observation, positive control, or documented trade-off |

## Finding format

Each finding: ID (`F-NN`), title, severity, area, evidence (command + observed
output or file + line), impact, mapping (`NIN-xxx` or **GAP**).

## Method constraints

- Read-only probes against the VM; no configuration changes, no exploit
  development (`blast-radius`: probes are limited to connectivity checks and
  file reads).
- Findings are mapped, not fixed — fixes belong to sibling issues.
- Where the branch and the deployed host state disagree, both are recorded;
  drift is itself a finding.

## Verification

Acceptance criteria checklist is re-read after the report is written:

- Report covers all four areas — yes if every area has ≥1 finding or an
  explicit "no finding" note.
- Every finding has severity + classification — enforced by format.
- Every finding maps to an issue or is called a gap — enforced by format.
- Evidence from actual branch/real VM — every finding cites file:line or a
  probe result collected this session.
