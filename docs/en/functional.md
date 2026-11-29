# nine-lima — Functional Description

## What this is

nine-lima turns a stock macOS machine into a provider of **hardened, disposable Ubuntu VMs**
without administrator rights. It packages four things that normally drift apart: a Lima
template, the scripts that install and verify it, the documentation that explains the boundary,
and an agent skill that stops coding agents from improvising their own configuration.

The output is one VM you can `limactl shell` into, with Node, Python, git, opencode and edge-tts
ready, a single read-only window onto the host, and outbound-only networking.

## Capabilities

| Capability | Detail |
|---|---|
| Admin-free install | Lima tarball extracted to `~/.local`, no `/Applications`, no privileged helper |
| One-command provisioning | `create-vm.sh <name>` installs the template, starts the VM, adds the free-tts skill, verifies |
| Hardened by default | `vz` driver, no bridged network, host loopback off, one read-only mount, SSH on 127.0.0.1 |
| Toolchain included | Node/npm/npx, Python 3 + pip + venv, git, curl, unzip, opencode, edge-tts |
| Provable boundary | `verify-vm.sh` emits PASS/FAIL/WARN per check ID; creation records provenance |
| Agent contract | `skills/nine-lima` forces the scripts and forbids hand-authored YAML |
| Human + agent docs | Four document types in English and Cantonese with identical structure |
| Multi-VM | Independent names, disks, SSH ports and resource allocations |

## Architecture

```
macOS host (no admin)
├─ ~/.local/lima-<version>/        Lima binaries (pinned tarball)
├─ ~/.local/bin/limactl            symlink on PATH
├─ ~/.lima/_templates/hardened.yaml  installed copy of the repo template
├─ ~/lima-shared/                  the only host directory visible to guests (read-only)
└─ ~/.lima/<vm>/                   per-VM config, disk, serial log, provenance marker
        │
        └─ VM (Ubuntu, Apple Virtualization.framework, user-mode NAT)
             ├─ /home/<guest>       writable virtual disk
             ├─ /Users/<mac-user>/lima-shared   read-only virtiofs mount
             └─ outbound HTTPS only; no inbound; no LAN route
```

The repository is the single source of truth: `templates/hardened.yaml` is copied to
`~/.lima/_templates/` on every `create-vm.sh` run, backing up any local edit first. A VM built
any other way fails `verify-vm.sh` (`V9-template-provenance`), which is the point.

## Security model

| Boundary | Mechanism | Fails loudly at |
|---|---|---|
| Host filesystem | one mount, `writable: false` | `S2-shared-ro`, `S5-host-home-hidden` |
| Host loopback services | `hostLoopback: false` | `V5-host-loopback` |
| LAN / inbound | `networks: []`, SSH bound to 127.0.0.1 | `V3-no-bridge`, `V7-ssh-loopback` |
| SSH agent / keys | `forwardAgent: false`, `loadDotSSHPubKeys: false` | `V6-ssh-hardening`, `S4-no-ssh-keys` |
| Container attack surface | `containerd.user/system: false` | `V8-containerd-off` |
| Hypervisor CVE path | `vmType: vz` (no QEMU) | `V2-vz-driver` |
| Supply chain | pinned Lima tarball per arch, pinned free-tts commit + SHA256 | install/create abort |
| Config tampering | provenance marker + live config assertions | `V9-template-provenance` |

The threat model assumes the guest is **already compromised**. The design goal is that a
compromised guest can destroy only its own virtual disk.

## Component map

| Path | Responsibility |
|---|---|
| `templates/hardened.yaml` | The entire VM definition and provisioning |
| `scripts/install-lima.sh` | Admin-free Lima install with hardcoded digests |
| `scripts/create-vm.sh` | Template install, VM start, skill install, provenance, verify |
| `scripts/verify-vm.sh` | Runtime proof: posture, isolation, network, toolchain |
| `scripts/install-skill.sh` | Install the agent skill into opencode / Claude / Cursor |
| `skills/nine-lima/` | Agent contract: hard rules, workflow, unlocks, troubleshooting |
| `tests/self-verify.sh` | Static guards: syntax, invariants, doc parity, PII, secrets |
| `docs/{en,zh-hk}/` | Functional, user, developer, server-setup documents |
| `openspec/` | Proposal, design, tasks, delta specs |
| `security/` | Audit report, threat model, release gate |

## Boundaries and non-goals

- **macOS only.** Linux hosts cannot use `vz`; the scripts refuse to run.
- **No Docker by default.** Rootless containerd is a documented unlock, not a default.
- **No writable host share by default.** A single `~/lima-shared/out` writable mount is an
  approved unlock.
- **No secrets management.** The VM holds no credentials; tokens belong to your agent tooling.
- **Not a CI runner.** No self-hosted macOS runner is shipped; the E2E step is manual and its
  transcript is the evidence.

## Verification model

| Layer | Command | Proves |
|---|---|---|
| Static | `tests/self-verify.sh` | The contract, template, docs and repo hygiene are intact |
| Provisioning | `limactl template validate` | Template is structurally valid |
| Runtime | `verify-vm.sh` | The live VM actually enforces the boundary |
| Human | pull-request checklist | Someone read the above |

A claim of "done" without the runtime layer is not accepted by the skill, the docs, or the
review checklist.
