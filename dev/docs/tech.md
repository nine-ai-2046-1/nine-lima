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
| `bin/lima-cli` | Unified CLI entry: `setup`, `create-vm`, `verify-vm`, `proxy` |
| `scripts/install-lima.sh` | Installs Lima to `~/.local` without Admin; pinned SHA256 verification |
| `scripts/create-vm.sh` | Installs template, creates/starts VM, converges proxy (ensure + guest converge + sync-env), optional free-tts skill, runs verification |
| `scripts/proxy.sh` | NIN-273 host helper: `detect` marker / `ensure` relay+tunnel / `sync-env` env carriers / `status` / `stop` |
| `scripts/proxy-relay.py` | SSRF fence between guest tunnel and Clash (public targets only) |
| `scripts/dev-proxy-fixture.py` | TEST-ONLY Clash stand-in for hosts without real Clash (proof/review reruns) |
| `scripts/verify-vm.sh` | Verification: toolchain, outbound net, read-only mounts, network posture, NIN-273 proxy narrow path + isolation canaries |
| `scripts/build-and-deploy.sh` | Deploys CLI/template/guides/skills to their usage locations |
| `templates/hardened.yaml` | The hardened Lima template (see below) |
| `agents/lima-cli/SKILL.md` | Master copy of the coding-agent skill |
| `guides/` | User guides (deployed to `~/lima-shared/nine-lima/guides/`) |

## Template security posture (`templates/hardened.yaml`)

Current settings as of this writing:

- `vmType: vz` — Apple Virtualization.framework (avoids QEMU CVEs).
- `networks: []` — no bridged/vmnet networks; NAT-only outbound.
- `hostLoopback: false` — guest CANNOT reach Mac loopback/LAN/gateway;
  the Clash proxy is reached instead through a **narrow ssh -R path**
  (NIN-273): guest `127.0.0.1:<port>` (loopback-only listener) → dedicated
  `ssh -R` → host filtering relay `127.0.0.1:7891` (SSRF fence: public
  targets only) → Clash `127.0.0.1:<port>`. `<port>` comes ONLY from
  `create-vm --proxy <port>` (1-65535, no default, **no auto-detect** —
  Decision 2026-12-02); without the flag the marker is `absent` (direct).
  `propagateProxyEnv: false`,
  `portForwards: [{guestPort:<port>, ignore:true}]` (rendered per flag;
  block removed when absent). Host helper:
  `scripts/proxy.sh` (`marker|ensure|sync-env|status|stop`) +
  `scripts/proxy-relay.py`; guest converge tool:
  `/usr/local/sbin/nine-lima-proxy-converge` (marker-driven, anti-leak).
  See guides/05 and design.md of `nin-273-clash-proxy-narrow-path`.
- `mounts: ~/lima-shared` — single mount, **read-only**.
- SSH: random local port bound to 127.0.0.1, no agent forwarding, no X11,
  does not load host `~/.ssh` public keys.
- `containerd` disabled (user and system).
- `upgradePackages: false` — apt upgrade moved into the system provision
  stage, AFTER proxy converge (no direct-first window).
- Provisioning (system): converge proxy config FIRST, then install nodejs,
  npm, python3, pip, venv, git, curl, ca-certificates, unzip from official
  Ubuntu signed repos only; **single path** — proxy when marker=present
  (retry only, no direct fallback, loud failure), direct when absent.
- Provisioning (user): installs `@opencode/cli` globally via npm (no version
  pin), creates `free-tts` venv + `edge-tts` symlink, self-verifies;
  proxy env passed explicitly (`sudo env http_proxy=…`) when present.

## Known gaps (post-audit, NIN-263)

Confirmed by the [security audit](audit-security-risk-2026-12-01.md):

- **F-04 (High)**: guest can reach LAN neighbours via NAT (NIN-271).
- **F-05 (High)**: `hostLoopback: true` opens guest→Mac-loopback,
  guest→Mac-LAN-IP, and guest→guest lateral paths — **resolved by
  NIN-273**: new template sets `hostLoopback: false` and reaches Clash via
  the narrow relay path (canary A proves gateway path 000, canary C proves
  LAN refused). Old-template VMs (e.g. `wallstreet`) keep the open paths
  until recreated (NIN-280).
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
