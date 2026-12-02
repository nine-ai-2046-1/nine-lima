# Proposal: nin-291-start-vm

## Why

`limactl` is long and hard to remember (NIN-291 context). Users need a short
command to start a Lima VM and an explicit way to say whether that VM's
traffic should go through a host proxy (for example Clash) — with no
auto-detection (Decision 2026-12-02, D-005). NIN-273 already built the
narrow guest→host proxy path; this change adds the user-facing **start**
command that drives it, so the user never types `limactl`.

## What Changes

- **New `start-vm` command** — `lima-cli start-vm <name> [--proxy PORT]`,
  backed by a new `scripts/start-vm.sh` (same dispatch pattern as
  `setup`/`create-vm`/`verify-vm`/`proxy`). It wraps the equivalent
  `limactl start <name>` flow plus the nine-lima start steps, in the order
  proven by create-vm: marker write (from the flag only) → background
  `proxy.sh ensure --wait` (relay + `ssh -R` tunnel supervisor, or teardown
  when absent) → `limactl start` → supervisor lifecycle → foreground
  `ensure` → guest converge re-run (writes/clears apt + profile.d +
  `/etc/environment` proxy config per the marker) → `proxy.sh sync-env`
  (ControlMaster + systemd user-manager env carriers).
- **Optional `--proxy <port>`** — validated exactly like create-vm:
  integer 1–65535, port 7891 reserved for the SSRF relay, no default, no
  fallback, no auto-detect (D-005), and validated BEFORE any side effect
  (marker write, instance `lima.yaml` patch, `limactl start`) so an invalid
  port can never half-configure the path. Present → marker `present` +
  `port=<N>` + the NIN-273 narrow path for that port. Absent → marker
  `absent` + direct network, and converge clears any stale guest proxy
  config while tunnel + relay are torn down.
- **Existing VMs only** — if the named VM does not exist, start-vm fails
  with a clear error pointing at `create-vm <name>` (start ≠ create; the
  user still never types `limactl`). No creation, no resource flags, no
  skill install, no verification — those stay in create-vm.
- **Idempotent** — repeated starts, and transitions proxy↔direct, converge
  to the intended state (marker, ensure, converge and sync-env are all
  idempotent; the instance `lima.yaml` portForwards patch is re-applied
  from the flag each run).
- **Help + docs** — `lima-cli help` usage/examples, script `--help`, and
  project docs (`guides/02`, `guides/04`, `guides/05`, `guides/toc.md`,
  `agents/lima-cli/SKILL.md`, `dev/docs/tech.md`) make start-vm the
  documented way to start these VMs (issue Decision #4).

## No Sibling Fixes

- Does NOT implement Cloudflare Tunnel (explicitly out of scope).
- Does NOT weaken isolation: `hostLoopback: false`, the SSRF-fenced relay
  and the dedicated `ssh -R` tunnel are reused untouched — start-vm
  composes existing machinery (`proxy.sh`, the guest converge tool)
  instead of duplicating it.
- Does not stop or delete VMs, and does not create VMs.

## Impact

- Affected specs: ADDED delta under `specs/workflow/vm-start/spec.md`.
- Affected code: new `scripts/start-vm.sh`; `bin/lima-cli` (subcommand +
  usage); docs listed above. `scripts/proxy.sh`,
  `scripts/create-vm.sh` and `templates/hardened.yaml` are unchanged.
- Behavior change worth flagging: starting a VM whose marker flips to
  `absent` tears down the host-wide relay (shared by design — one relay
  per host, D-004), which is the same behavior create-vm already has when
  run without `--proxy`.
