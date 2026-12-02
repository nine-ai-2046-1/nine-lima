# Proposal: nin-273-clash-proxy-narrow-path

## Why

Some hosts run Clash on `127.0.0.1:7890` and need all VM outbound traffic
through it; other hosts have no Clash and must use direct network. The
current template solves this with `networkOpts.hostLoopback: true`, which
lets the guest reach **every** host loopback port, the host's LAN-facing
services, and other guests' forwarded ports — the largest lateral-movement
surface found by the NIN-263 audit (F-05, High). The Decision recorded in
NIN-273 (2026-12-01) forbids keeping full `hostLoopback: true` as the
standing design and forbids exposing Clash on `0.0.0.0` or the LAN.

## What Changes

- **Template posture**: `networkOpts.hostLoopback: false` (kills the three
  F-05 lateral paths), `propagateProxyEnv: false` (host env proxies would
  otherwise be rewritten to the now-unreachable gateway address), and an
  explicit `portForwards` ignore for the guest tunnel listener port
  (prevents Lima's guest→host auto-forward from colliding with the host's
  proxy port). The ignore entry is **rendered per invocation** from the
  `--proxy` flag (`__NIN273_PROXY_PORT__` placeholder; no flag → block
  removed) — Decision 2026-12-02: no hardcoded port.
- **Narrow path**: an SSH remote forward (`ssh -R 127.0.0.1:<port>:
  127.0.0.1:7891`) over Lima's existing SSH channel, held by a detached
  host-side helper, landing on a **filtering relay** (`proxy-relay.py`,
  loopback-only) that forwards to Clash. The relay was added during apply:
  an HTTP proxy lets the client pick the connect target, so without a
  filter a compromised guest could pivot through Clash back into host
  loopback/LAN — reopening what `hostLoopback: false` closes. The guest
  gets a listener on its own loopback only; the host side adds exactly one
  loopback-only listener (the relay) and one outbound SSH connection; no
  LAN exposure; no gateway path.
- **Explicit port only — no auto-detect** (Decision 2026-12-02): the
  host-side `proxy.sh` never probes for a proxy. `create-vm/start-vm
  --proxy <port>` (1–65535, no default, invalid → clear failure) writes a
  marker into the read-only
  shared mount (`~/lima-shared/.proxy-state`, `present` + `port=<N>` or
  `absent`), and ensures (idempotently)
  the reverse tunnel when present. With `--wait` it also **supervises**
  through boot — Lima's first-boot `loginctl terminate-user` kills SSH
  sessions (observed killing the tunnel ~11s in), so the supervisor
  re-establishes until create-vm takes over. Guest provisioning reads the
  marker and either persists proxy configuration (apt, profile.d,
  /etc/environment, npm/pip via env) with **no direct-first or unset
  fallback**, or removes all proxy configuration and uses direct network.
  Lima's default dependency-apt and cloud-init's package upgrade — both of
  which would run *before* that config exists on first boot — are disabled
  (`skipDefaultDependencyResolution`, `upgradePackages: false`); the apt
  work moves into system provision, after convergence.
- **Anti-leak**: when the marker says present, the guest NEVER falls back
  to direct — a dead tunnel/proxy fails loudly instead of leaking.
- **Verification**: `verify-vm.sh` gains a proxy section proving both
  paths and the isolation fences.

## No Sibling Fixes

Does not implement NIN-264 (guest firewall), NIN-267 (containment),
NIN-271 (LAN blocking), or NIN-275 (opencode service credentials). The
hostLoopback flip is in-scope here because the Decision explicitly
requires replacing it with the narrow path.

## Impact

- Affected specs: ADDED delta under `specs/network/proxy/spec.md`.
- Affected code: `templates/hardened.yaml`, `scripts/create-vm.sh`,
  `scripts/verify-vm.sh`, new `scripts/proxy.sh`, `bin/lima-cli`,
  `guides/02`, `guides/05`, `dev/docs/*`.
- Behavior change worth flagging: with `hostLoopback: false`, the
  documented VM↔VM unlock via `host.lima.internal` (guides/05) stops
  working — isolation wins per Decision 5. Docs will be updated to match.
