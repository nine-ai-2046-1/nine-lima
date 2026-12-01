# nine-lima — Technical Overview

Last updated: 2026-12-01 (NIN-263 audit completed)

## Security audit

The full security and risk audit for this branch lives in
[audit-security-risk-2026-12-01.md](audit-security-risk-2026-12-01.md)
(18 findings, severities, evidence, issue mapping, residual risk). Read it
before changing network posture, provisioning, or the template.

## What this project is

`nine-lima` provisions hardened Lima VMs on macOS for coding agents
(primarily OpenCode). One command creates a VM with a locked-down template,
installs the toolchain, and verifies the result.

## Components

| Path | Role |
|---|---|
| `bin/lima-cli` | Unified CLI entry: `setup`, `create-vm`, `verify-vm` |
| `scripts/install-lima.sh` | Installs Lima to `~/.local` without Admin; pinned SHA256 verification |
| `scripts/create-vm.sh` | Installs template, creates/starts VM, optional free-tts skill, runs verification |
| `scripts/verify-vm.sh` | 14-point verification: toolchain, outbound net, read-only mounts, network posture |
| `scripts/build-and-deploy.sh` | Deploys CLI/template/guides/skills to their usage locations |
| `templates/hardened.yaml` | The hardened Lima template (see below) |
| `agents/lima-cli/SKILL.md` | Master copy of the coding-agent skill |
| `guides/` | User guides (deployed to `~/lima-shared/nine-lima/guides/`) |

## Template security posture (`templates/hardened.yaml`)

Current settings as of this writing:

- `vmType: vz` — Apple Virtualization.framework (avoids QEMU CVEs).
- `networks: []` — no bridged/vmnet networks; NAT-only outbound.
- `hostLoopback: true` — guest CAN reach Mac loopback services (e.g. Clash
  proxy on 127.0.0.1:7890). This is an intentional unlock; see guides/05.
- `mounts: ~/lima-shared` — single mount, **read-only**.
- SSH: random local port bound to 127.0.0.1, no agent forwarding, no X11,
  does not load host `~/.ssh` public keys.
- `containerd` disabled (user and system).
- `upgradePackages: true` — apt upgrade on boot.
- Provisioning (system): installs nodejs, npm, python3, pip, venv, git,
  curl, ca-certificates, unzip from official Ubuntu signed repos only;
  apt direct-first with host-proxy fallback.
- Provisioning (user): installs `@opencode/cli` globally via npm (no version
  pin), creates `free-tts` venv + `edge-tts` symlink, self-verifies.

## Known gaps (post-audit, NIN-263)

Confirmed by the [security audit](audit-security-risk-2026-12-01.md):

- **F-04 (High)**: guest can reach LAN neighbours via NAT (NIN-271).
- **F-05 (High)**: `hostLoopback: true` opens guest→Mac-loopback,
  guest→Mac-LAN-IP, and guest→guest lateral paths; required by the Clash
  proxy (NIN-273), conflicts with isolation goals (NIN-264/267).
- **F-08 (High)**: passwordless `sudo` for the guest user (NIN-268).
- **F-11 (High)**: `opencode serve` reachable from host and every guest,
  password-only auth (NIN-275).
- **F-01 (High)**: `create-vm.sh` downloads the free-tts skill from a
  mutable third-party URL with no SHA256 pin (NIN-279 + GAP).
- **F-02/F-16 (Medium)**: template/deployed/instance three-way drift and
  guides contradicting actual posture (**GAP** — no issue owns these).
- **F-06 (Medium)**: no guest firewall (NIN-264). **F-12 (Medium)**:
  root-run unpinned npm/pip installs (NIN-268/275/279).
- **F-09 (Low)**: patches flow but no CVE assurance (NIN-269).
- **F-18 (Low)**: no monitoring/detection (**GAP**).
- `free-tts` still defined in the repo template (NIN-279 — must also fix
  `verify-vm.sh`, which checks for it).
- No Tailscale yet (NIN-266); `ngh`/`linear` CLI missing in guest
  (NIN-276/277).

## Evidence / test VMs

Lima is installed on this host (`~/.local/bin/limactl`). Existing VMs:
`default`, `kong-hybrid-dp`, `oc1`, `oc2`, `unit-coverage-assessment`,
`wallstreet` (Running). Which of these were built from `hardened.yaml` is
to be confirmed during NIN-263.
