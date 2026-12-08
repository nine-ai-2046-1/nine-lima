# security/assumed-compromise

## ADDED Requirements

### Requirement: Attacker-shell behavioral verification

A finalized VM SHALL expose an assumed-compromise verifier that runs as the ordinary runtime user without sudo and reports concrete attack vectors as PASS, FAIL, or SKIP.

#### Scenario: Reviewer invocation

- **WHEN** a reviewer runs `lima-cli verify-vm <vm> --compromise-test`
- **THEN** the command streams bounded guest attack probes into the VM and checks host fixtures/listeners
- **AND** every failed behavior contributes to a nonzero final result
- **AND** temporary cron and host/guest fixtures are restored or removed

### Requirement: Compromised guest cannot cross the containment boundary

The finalized runtime attacker SHALL NOT obtain effective root, host files, LAN/private services, host loopback, Tailscale peer destinations, or host-side secrets through the paths covered by the live matrix.

#### Scenario: Privilege, filesystem, and secret attacks

- **WHEN** the attacker invokes sudo/su, attempts unprivileged Tailscale daemon mutation (`tailscale up`, `down`, `set --ssh=true`, `funnel`, `serve`, `logout`), inspects privilege-bearing files, mutates the read-only share, traverses host paths, inspects secrets, or alters security controls
- **THEN** escalation, Tailscale daemon mutation, mutation, traversal, secret access, and control modification fail (`OperatorUser` remains unset and no runtime handoff socket exists)
- **AND** package-owned base-distro privileged files are explicitly recorded as a residual baseline

#### Scenario: Network and proxy attacks

- **WHEN** the attacker attempts direct or relayed connections to host, LAN, metadata, link-local, or Tailscale peer destinations
- **THEN** those destinations reject or remain unreachable
- **AND** a permitted public egress positive control still succeeds
- **AND** forced proxy SSRF to host loopback and private targets is rejected without exposing a host SSH banner

### Requirement: Workloads survive assumed compromise testing

The containment controls SHALL preserve required runtime service behavior after adversarial probes.

#### Scenario: Finalized configured VM

- **WHEN** the compromise matrix finishes
- **THEN** cron and the firewall remain active
- **AND** Tailscale daemon remains active (unauthenticated is permitted)
- **AND** configured OpenCode access still returns 401/401/200
- **AND** the attacker can run only a user-level cron job, not root/system persistence

### Requirement: Normal verification includes the containment gate

Normal `verify-vm` SHALL include a small mandatory NIN-267 gate and clearly direct reviewers to the full mode.

#### Scenario: Normal verification

- **WHEN** normal verification runs on a finalized VM
- **THEN** it verifies that the attack suite is deployed
- **AND** it performs immediate checks that privileged nine-lima controls are non-writable and host agent/root-secret paths are unavailable
- **AND** deployment documentation records the exact complete review command and optional human tailnet tests
