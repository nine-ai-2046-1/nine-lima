# nine-lima — User Guide

Task-oriented. Every command below has been run on macOS with Lima 2.3.0.

## Prerequisites

- macOS on Apple Silicon or Intel, no administrator password needed.
- ~6 GB free disk for the Ubuntu image and a working VM (thin provisioned).
- Working outbound HTTPS. If your network forces a proxy, read "Widening the boundary" first.
- Terminal with `$HOME/.local/bin` on `PATH`:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

## Install Lima without admin

```bash
git clone https://github.com/nine-ai-2046-1/nine-lima.git
cd nine-lima
./scripts/install-lima.sh
```

- Downloads `lima-2.3.0-Darwin-<arch>.tar.gz`, checks it against a hardcoded SHA256 for your
  architecture, cross-checks the official `SHA256SUMS`, then extracts to
  `~/.local/lima-2.3.0/` and links `limactl` / `lima` into `~/.local/bin`.
- A digest mismatch stops the script. Do not work around it.
- Already installed? The script is idempotent; re-running is safe.

## Create a VM

```bash
./scripts/create-vm.sh <vm-name>
```

That single command installs the hardened template, starts the VM, adds the `free-tts` skill
(pinned commit + SHA256), records a provenance marker, then runs verification.

Options:

| Option | Meaning |
|---|---|
| `--cpus N` | vCPU count |
| `--memory SIZE` | e.g. `4GiB`, `8GiB` |
| `--disk SIZE` | disk capacity in GiB (thin provisioned) |
| `--skip-tts-skill` | skip the free-tts skill download |
| `--allow-host-loopback` | unlock guest → Mac `127.0.0.1` (see below; prints a warning) |
| `-h`, `--help` | usage |

Examples:

```bash
./scripts/create-vm.sh work                       # defaults
./scripts/create-vm.sh builder --cpus 4 --memory 8GiB --disk 60
./scripts/create-vm.sh offline --skip-tts-skill   # no third-party download
```

An existing VM with the same name is started, not rebuilt. To change CPU/RAM/disk you must
delete and recreate (destroys the VM disk).

## Enter the VM and work

```bash
export PATH="$HOME/.local/bin:$PATH"
limactl shell <vm-name>        # interactive Ubuntu shell
limactl shell <vm-name> -- node -v     # one-shot command from macOS
```

- `~` inside the VM is the VM's own virtual disk, **not** your Mac home directory.
- Preinstalled: `node`, `npm`, `npx`, `python3`, `pip3`, `git`, `opencode`, `edge-tts`.
- Set an alias if you like: `echo "alias vm='limactl shell work'" >> ~/.zshrc`.

## Move files in and out

| Direction | Method |
|---|---|
| Mac → VM | put files in `~/lima-shared/` (read-only inside), then `cp -r /Users/<mac-user>/lima-shared/proj ~/proj` in the guest |
| Mac → VM (one-off) | `limactl copy ./file.txt <vm>:~/file.txt` |
| VM → Mac | no writable share by default; print to stdout or request the `out/` unlock |
| Direct | `git clone` inside the VM (outbound network works) |

`~/.ssh`, `~/Documents`, `~/Desktop` and every other host path are invisible to the guest by
design.

## Verify the security boundary

```bash
./scripts/verify-vm.sh <vm-name>
```

- Prints one line per check ID (`V5-host-loopback`, `S2-shared-ro`, `T6-opencode`, …) and ends
  with `RESULT: N passed, M failed, K warned`.
- Exit code is non-zero when anything failed.
- The command you can trust is the one you ran; a summary written by an agent is not evidence.

## Widening the boundary (unlocks)

Everything below requires an explicit "yes" from you, and re-verification afterwards.

| Unlock | How | What it exposes |
|---|---|---|
| Writable output folder | add one mount `~/lima-shared/out` with `writable: true` | guest can modify that folder only |
| Reach Mac loopback | `./scripts/create-vm.sh <vm> --allow-host-loopback` | any guest process can reach every `127.0.0.1` service on the Mac |
| Extra read-only code dir | one additional mount, `writable: false` | guest can read that directory |
| Rootless containers | template `containerd.user: true`, `system: false` | container runtime inside the guest |
| More resources | `--cpus`, `--memory`, `--disk` | RAM / disk on the Mac |

Never acceptable: mounting the whole home directory writable, bridged networking, rootful
containerd, `forwardAgent: true`, or `vmType: qemu`.

## Stop, restart, delete

```bash
limactl stop <vm-name>      # frees RAM
limactl start <vm-name>     # resume
limactl delete <vm-name>    # destroys the virtual disk and all data inside
```

`limactl delete` is irreversible. Back up anything you produced inside the VM first (copy it to
`~/lima-shared/out` if that unlock exists, or `limactl copy` it out).

## Quick troubleshooting

| Symptom | Fix |
|---|---|
| `limactl: command not found` | `export PATH="$HOME/.local/bin:$PATH"` |
| `Hash 唔一致` during install | stop; the download is not the pinned release |
| VM stuck in `PROVISIONING` | `tail -200 ~/.lima/<vm>/serial.log`; retry needs approval |
| `N1-outbound-https` FAIL | network blocks direct egress; discuss the loopback unlock |
| `S2-shared-ro` FAIL | the read-only mount was changed — rebuild the VM |
| Need different CPU/RAM later | delete + recreate; no in-place edit |

Fuller matrix: `skills/nine-lima/references/troubleshooting.md`.
