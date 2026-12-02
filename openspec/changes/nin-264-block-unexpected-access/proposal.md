# Proposal

## Why

NIN-264 is a composite acceptance issue. The underlying controls already exist across the network, Tailscale, filesystem, proxy, and OpenCode changes, but rule inspection alone does not prove that the controls still compose into one effective access boundary or that intended operator paths survive.

## What Changes

- Audit and verify the existing controls without duplicating their firewall, authentication, installation, or filesystem implementations.
- Make generic verification fail when the required `hostLoopback: false` posture is missing or drifted.
- Repair the NIN-275 integration point that assumed Linux UID 1000+, so a Lima guest preserving a macOS UID such as 502 can enable lingering and start the authenticated services.
- Add a transient behavior proof that a guest-wide listener remains usable on loopback but is unreachable from synthetic public-style ingress.
- Preserve and explicitly report intended `limactl` SSH and proxy paths while retaining OpenCode's no/wrong/correct authentication matrix and secret posture checks.
- Document the one exact real Tailscale operator gate that remains human-only.

## Capabilities

### New Capabilities

- `access/composite-access-control`: prove the assembled boundary blocks unexpected and unauthenticated access while preserving intended operator paths.

## Impact

- `scripts/verify-vm.sh`
- `dev/docs/decisions.md`
- `dev/docs/tech.md`
- OpenSpec composite acceptance artifacts

## Out of Scope

- Reimplementing NIN-265, NIN-266, NIN-270, NIN-271, NIN-272, or NIN-275.
- Removing guest sudo/root.
- Supplying a real Tailscale key or claiming real peer reachability without a human.
- Archiving any OpenSpec change.
