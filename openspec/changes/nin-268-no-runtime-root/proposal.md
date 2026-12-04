# Proposal: nin-268-no-runtime-root

## Why

The running guest user (Lima's resolved runtime user — e.g. the host username on lowercase-username Macs or `lima` when falling back) receives Ubuntu/Lima passwordless administrative access, and several day-2 host commands previously invoked guest escalation. Removing authorization without migrating those callers or without resolving the actual runtime user dynamically would either break services, leave non-`lima` default accounts privileged, or require a dangerous runtime root helper.

## What changes

- Keep package, service, firewall, proxy, and freshness convergence in Lima's root provisioning stage, and purge any Lima-injected host System Proxy lines (`192.168.5.2:*`) outside `#NIN273-PROXY-START..END` from `/etc/environment` on every boot.
- Dynamically resolve the non-root runtime user via `/usr/local/sbin/nine-lima-runtime-user` (`LIMA_CIDATA_USER` from `/mnt/lima-cidata/cidata.env` first, falling back to interactive non-root `getent passwd` discovery).
- Refresh root-owned, read-only evidence for freshness, nftables structure, service state, proxy policy, finalizer preconditions (`runtime_user`), and a privileged synthetic-ingress canary before runtime lockdown.
- Add a last `nine-lima-runtime-finalizer` that removes the resolved runtime user from administrative groups, strips all non-root `NOPASSWD` and runtime-user sudoers rules, locks root, disables SSH root login, executes behavioral negative `sudo -n` self-checks as the runtime user before succeeding, and writes `runtime_user=<user>` into an immutable evidence marker.
- Make create-time Tailscale authentication and final privileged verification an explicit NEW-VM-only pre-finalize bootstrap.
- Move runtime policy changes to stop/restart so root provisioning converges them; running guests never use a root helper.
- Make `verify-vm` and `compromise-guest.sh` verify that `runtime_user` in both `pre-finalizer.txt` and `runtime-finalized` matches `id -un` of the active shell, consume hashed build evidence and unprivileged canaries, and report legacy unfinalized VMs as failures.

## Impact

- A ready VM has no usable administrative path for the resolved runtime user (whether `lima` or a host-derived username such as `magicfuture`) or OpenCode workloads.
- Existing finalized VMs can be restarted through provisioning while preserving the privilege lock.
- Existing legacy VMs without finalization evidence are identified as unfinalized and must be recreated.
- Tailscale keys can be supplied only on first creation. Later policy must use a fresh VM or the documented first-create key path.

## Scope boundaries

No runtime root socket, helper service, setuid binary, polkit rule, privileged systemd unit, or capability is introduced. Human-proven authenticated tailnet proof remains outside this change; unauthenticated daemon behavior is sufficient for generic VM proof.
