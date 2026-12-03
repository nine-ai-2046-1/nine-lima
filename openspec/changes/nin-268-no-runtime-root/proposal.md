# Proposal: nin-268-no-runtime-root

## Why

The running `lima` guest currently receives Ubuntu/Lima passwordless administrative access, and several day-2 host commands invoke guest escalation. Removing authorization without migrating those callers would either break services or require a dangerous runtime root helper.

## What changes

- Keep package, service, firewall, proxy, and freshness convergence in Lima's root provisioning stage.
- Refresh root-owned, read-only evidence for freshness, nftables structure, service state, proxy policy, finalizer preconditions, and a privileged synthetic-ingress canary before runtime lockdown.
- Add a last `nine-lima-runtime-finalizer` that removes `lima` from administrative groups, disables its direct NOPASSWD grants, locks root, disables SSH root login, verifies closure, and writes an immutable evidence marker.
- Make create-time Tailscale authentication and final privileged verification an explicit NEW-VM-only pre-finalize bootstrap.
- Move runtime policy changes to stop/restart so root provisioning converges them; running guests never use a root helper.
- Make `verify-vm` consume hashed build evidence and unprivileged canaries, and report legacy unfinalized VMs as failures.

## Impact

- A ready VM has no usable administrative path for `lima` or OpenCode workloads.
- Existing finalized VMs can be restarted through provisioning while preserving the privilege lock.
- Existing legacy VMs without finalization evidence are identified as unfinalized and must be recreated.
- Tailscale keys can be supplied only on first creation. Later policy must use a fresh VM or the documented first-create key path.

## Scope boundaries

No runtime root socket, helper service, setuid binary, polkit rule, privileged systemd unit, or capability is introduced. Human-proven authenticated tailnet proof remains outside this change; unauthenticated daemon behavior is sufficient for generic VM proof.
