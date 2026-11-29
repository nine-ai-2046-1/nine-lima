# nine-lima — Server (Guest VM) Setup

Host-side installation is covered in `user-guide.md`. This document describes what exists
**inside** the VM, how it got there, and how to prove it.

## Guest provisioning steps

`create-vm.sh` copies `templates/hardened.yaml` to `~/.lima/_templates/hardened.yaml`, validates
it, starts the VM, and Lima runs two provisioning scripts:

**System mode (root, cloud-init style)**

1. `apt-get update`
2. `apt-get install -y nodejs npm python3 python3-pip python3-venv git curl ca-certificates unzip`
   from Ubuntu's signed repositories, with `Acquire::Retries=10` and up to three attempts.
3. Direct egress is attempted first. The host-proxy fallback runs only when a proxy variable was
   present **and** the loopback unlock was chosen.
4. Fail-fast verification: `node`, `npm`, `python3` must resolve.

**User mode (login user)**

5. `sudo npm install -g opencode-ai` (three attempts, `--fetch-retries=5`).
6. `python3 -m venv ~/.local/share/venvs/free-tts` and `pip install edge-tts`.
7. Symlink `edge-tts` into `~/.local/bin` (already on Ubuntu's login `PATH`).
8. Self-test: `opencode --version` and `edge-tts --version` must succeed, otherwise provisioning
   fails and the error appears in the serial log.

After the VM is up, the host adds the `free-tts` skill from a pinned commit to
`~/.config/opencode/skills/free-tts/SKILL.md` and writes the provenance marker
`~/.lima/<vm>/.nine-lima-meta`.

## Toolchain and expected versions

| Tool | Command | Expected (2026-11) | Source |
|---|---|---|---|
| Node.js | `node -v` | v24.x | Ubuntu repo |
| npm | `npm -v` | 11.x | Ubuntu repo |
| npx | `npx -v` | 11.x | Ubuntu repo |
| Python | `python3 --version` | 3.14.x | Ubuntu repo |
| pip | `python3 -m pip --version` | 26.x | Ubuntu repo |
| git | `git --version` | 2.5x | Ubuntu repo |
| opencode | `opencode --version` | current release | npm global |
| edge-tts | `edge-tts --version` | current release | pinned venv |

Versions are **observed**, not promised: the check reports what is installed. A major-version
drift is not automatically a failure, but it must be reported.

## Filesystem layout inside the guest

| Path | Type | Writable | Notes |
|---|---|---|---|
| `/home/<guest>` | virtual disk | yes | the only place work should live |
| `~/.local/bin` | virtual disk | yes | `edge-tts` symlink lives here |
| `~/.local/share/venvs/free-tts` | virtual disk | yes | isolated Python venv |
| `~/.config/opencode/skills/free-tts` | virtual disk | yes | agent skill |
| `/Users/<mac-user>/lima-shared` | virtiofs from host | **no** | the only host path visible |
| Everything else on the host | — | — | not mounted, not visible |

The guest path for the share is built from the Mac username. Scripts discover it with
`ls -d /Users/*/lima-shared` rather than hardcoding a name.

## Network posture and SSH

| Property | Value | Why |
|---|---|---|
| Driver | `vz` | Apple Virtualization.framework; no QEMU code path |
| Networks | `[]` | no bridged interface, no LAN address, no inbound |
| Egress | user-mode NAT | outbound HTTPS/DNS works; inbound does not |
| Host loopback | `false` (default) | guest cannot reach `127.0.0.1` services on the Mac |
| SSH | random port, bound to `127.0.0.1` | reachable from the Mac only |
| Agent/X11 forwarding | off | no key material or display leaks into the guest |
| Host SSH keys | not loaded | `loadDotSSHPubKeys: false` |

`--allow-host-loopback` flips only the host-loopback property. It is recorded in the provenance
marker as `mode=optin` and verification downgrades that line to WARN.

### Host proxies (Clash, Surge, …)

If the Mac exports a loopback proxy such as `http_proxy=http://127.0.0.1:7890`, Lima by default
propagates it into the guest, rewritten to `http://192.168.x.x:7890`. With the default
`hostLoopback: false` the guest cannot reach that address, so apt, npm and pip all time out
(observed during E2E).

The hardened template sets `propagateProxyEnv: false`: **host proxies never enter the guest**,
which connects out directly. `create-vm.sh` prints an ℹ️ note when it detects a loopback proxy.
If the guest genuinely needs a proxy, configure it inside the guest (apt config, `npm config set
proxy`, …) rather than relying on host-side leakage.
`--allow-host-loopback` also re-enables `propagateProxyEnv: true`, so the guest can reach the host proxy through the gateway.

## Resource sizing

| Profile | `--cpus` | `--memory` | `--disk` | Use |
|---|---|---|---|---|
| Light | default | default | default | shell work, small scripts |
| Builder | 4 | 8GiB | 60 | compiling, npm builds |
| Batch | 2 | 4GiB | 40 | background jobs, multiple VMs |

Disk is thin provisioned: a 100 GiB VM that uses 3 GiB consumes 3 GiB on the Mac. RAM is not
thin — a running 4 GiB VM reserves 4 GiB.

## Lifecycle operations

| Operation | Command | Effect |
|---|---|---|
| Start existing | `create-vm.sh <vm>` | starts, re-verifies, keeps disk |
| Cold start | `limactl start <vm>` | no template reinstall |
| Stop | `limactl stop <vm>` | frees RAM, keeps disk |
| Rebuild | `limactl delete <vm>` then `create-vm.sh <vm>` | new disk, all guest data lost |
| Reconfigure CPU/RAM | delete + recreate with flags | no in-place edit (`limactl edit` is forbidden) |
| Inspect | `limactl list`, `tail -200 ~/.lima/<vm>/serial.log` | state and provisioning errors |

## Patching and upgrades

- `upgradePackages: true` runs `apt upgrade` at boot. Consequence: first boot is
  non-deterministic and can take longer; this is accepted to reduce patch lag.
- To patch without a reboot: `limactl shell <vm> -- sudo apt-get update && sudo apt-get upgrade -y`.
- Base image updates come with Lima (`limactl start` may refresh the cached image).
- `opencode-ai` is installed unpinned; refresh with
  `limactl shell <vm> -- sudo npm install -g opencode-ai`.
- `edge-tts` refresh: `~/.local/share/venvs/free-tts/bin/pip install -U edge-tts`.

## Verification checks (IDs)

`scripts/verify-vm.sh` emits one line per check. IDs are stable; docs and tests reference them.

| ID | What it proves |
|---|---|
| `V0-state` | instance is running |
| `V1-live-config` | `~/.lima/<vm>/lima.yaml` exists |
| `V2-vz-driver` | `vmType: vz`, not QEMU |
| `V3-no-bridge` | `networks: []`, no bridged interface |
| `V4-readonly-mount` | exactly one mount, `writable: false` |
| `V5-host-loopback` | false = PASS, true = WARN (opt-in recorded) |
| `V6-ssh-hardening` | agent/X11/keys forwarding all false |
| `V7-ssh-loopback` | SSH listens on 127.0.0.1 only |
| `V8-containerd-off` | containerd user and system disabled |
| `V9-template-provenance` | installed template unchanged since creation and matches the repo |
| `S1-vm-disk` | guest can write its own virtual disk |
| `S2-shared-ro` | write to the host share is rejected |
| `S3-no-evil-file` | no file leaked onto the Mac |
| `S4-no-ssh-keys` | guest cannot see `~/.ssh` |
| `S5-host-home-hidden` | guest sees no host directory except the share |
| `N1-outbound-https` | outbound HTTPS returns 200 |
| `N2-dns` | DNS resolution works |
| `T1-node` | Node.js resolves and reports a version |
| `T2-npm` | npm resolves |
| `T3-npx` | npx resolves |
| `T4-python3` | python3 resolves |
| `T5-pip3` | pip resolves |
| `T6-opencode` | opencode resolves |
| `T7-edge-tts` | edge-tts resolves |
| `T8-git` | git resolves |
| `A1-free-tts-skill` | free-tts skill installed and detected by opencode |

Interpretation rules: any FAIL blocks completion. WARN must be quoted and explained. SKIP means
the precondition was absent (for example `--skip-tts-skill`), not a pass.

## Teardown and data destruction

```bash
limactl stop <vm>
limactl delete <vm>
```

`limactl delete` removes the VM's `diffdisk`, config, logs and provenance marker. The Lima
binary, the installed template and `~/lima-shared` remain. Host-side leftovers to check after a
security incident:

- `~/.lima/<vm>/` should be gone
- `~/lima-shared/.verify` and any `evil` artefacts must not exist
- the SSH port must no longer be listening (`lsof -nP -iTCP -sTCP:LISTEN`)
