# Design

## Context

The template uses Lima on Apple Virtualization.framework and declares one `~/lima-shared` mount with `writable: false`. The existing verifier tests a write from the guest and removal on the host, while NIN-280 independently detects YAML mount-set drift. This design adds live guest-side controls and evidence without changing network policy or existing human VMs.

## Goals / Non-Goals

**Goals:**
- Make the exact mount allowlist observable in Lima YAML, fstab, and the runtime mount table.
- Detect host-backed and network-filesystem drift as an error at boot and during generic verification.
- Keep SMB/NFS/SSHFS/container sharing tools and services unavailable in the default image.
- Prove ordinary-user negative behavior with a disposable VM and host sentinel outside the share.

**Non-Goals:**
- Prevent a guest with root/CAP_SYS_ADMIN from remounting, loading modules, unmasking services, or installing arbitrary clients. NIN-268 owns runtime sudo/root removal.
- Change hostLoopback, nftables, Tailscale, proxy, or LAN egress behavior owned by NIN-270/271/273.
- Secure an old VM merely because the repo template changed; those VMs must be recreated or remediated explicitly.

## Decisions

### Treat `~/lima-shared` as an exact template allowlist

The only accepted mount entry is the existing location with `writable: false`. Verification reads the normalized instance YAML and requires exactly one entry; runtime verification independently requires one virtiofs mount whose target ends in `/lima-shared` and whose options contain `ro`. This avoids trusting either configuration or runtime state alone. NIN-280 remains the drift comparer; this change checks the security invariant directly.

### Add an idempotent guest posture guard

A root-owned script in the template checks:
- exactly one virtiofs entry in fstab and one at runtime;
- the target ends in `/lima-shared`;
- the options include `ro`;
- no other network/filesystem-sharing mount type is present;
- prohibited sharing/container units are not active or enabled.

A oneshot systemd unit runs it every boot, after local filesystems and mounts are available. Provisioning also runs it synchronously. The script is a detector and fail-closed boot assertion, not a kernel sandbox; guest root can remove it.

### Mask unused sharing services

The template masks common SMB, NFS, Docker, Podman, and containerd units at build time, while leaving Lima's virtiofs behavior untouched. This blocks accidental service activation and package post-install startup. It does not claim to prevent a root user from unmasking a unit or installing and directly running a client, which is reserved for NIN-268.

### Verify without side effects or host-share writes

Generic verification reads host YAML and guest state only. A controlled write probe is attempted only under a temporary guest path or against the shared mount and immediately verifies no host artifact exists. The live NIN-265 proof uses a host sentinel outside the mount, checks it from the guest, removes it on the host, and never writes the user's `for-verify` workspace.

Alternatives rejected: adding a second helper filesystem on the host, permitting a writable output submount, or using an SMB/NFS test server. Those would weaken the same boundary being tested.

## Risks / Trade-offs

- [A guest root can mutate guest mounts or unmask services] → Record the residual explicitly; NIN-268 must remove runtime sudo/root before stronger compromise resistance is claimed.
- [A future Ubuntu base adds an SMB/NFS package] → Template posture checks and generic verification fail loud, forcing an explicit security decision.
- [A future Lima backend changes its virtiofs mount target] → Require the stable `/lima-shared` suffix, update the contract deliberately, and validate a fresh VM.
- [Masking service units can conflict with a future documented unlock] → Keep the list narrow and require a future spec change rather than silently relaxing the baseline.

## Migration Plan

Reprovision from the updated template to receive the root-owned posture script, unit, and masks. Existing VMs are not modified. Verification reports drift for old writable or extra mounts. Rollback removes the posture script/unit and masks while restoring the prior template; no host state is migrated.
