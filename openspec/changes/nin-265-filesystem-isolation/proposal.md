# Proposal: nin-265-filesystem-isolation

## Why

The hardened template already declares one read-only virtiofs mount, but verification only attempts a host-side write and does not prove the live mount allowlist, absence of writable host mounts, invisibility of host paths, SSH/X11 forwarding posture, or filesystem-client attack surface. Audit evidence also shows older VMs can retain writable mounts, so this issue must turn the intended boundary into enforceable template and verifier contracts.

## What Changes

- Enforce exactly one Lima mount: host `~/lima-shared`, read-only, mounted through virtiofs.
- Add a guest-side boot-time filesystem posture guard and package allowlist for accidental network filesystem clients/servers and guest Docker mount exposure.
- Strengthen `verify-vm.sh` with read-only checks of Lima YAML, runtime mount tables, fstab, writable host-backed mounts, SSH agent/X11 forwarding, host-path invisibility, and prohibited filesystem tooling/services.
- Add disposable-VM negative evidence for host reads/writes, LAN filesystem paths, and a host sentinel.
- Document the explicit residual: a guest root can alter guest policy until NIN-268; ordinary guest-user controls do not depend on sudo for runtime use.

## Capabilities

### New Capabilities

- `filesystem/host-lan-isolation`: Keep the host and LAN filesystems unavailable from the guest and verify the single read-only host-backed mount contract.

### Modified Capabilities

None.

## Impact

Affected systems are `templates/hardened.yaml`, `scripts/verify-vm.sh`, filesystem/security documentation, and disposable VM proof. This change does not modify NIN-270/NIN-271 network policy, remove runtime sudo/root, or rewrite existing human VMs.
