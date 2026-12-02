# Design

## Context

The boundary is split intentionally: NIN-265 limits host filesystem exposure, NIN-266 installs and authenticates Tailscale, NIN-270 permits inbound-only peer direction, NIN-271 blocks VM-originated private/LAN access, NIN-272 denies public INPUT/FORWARD and removes public Tailscale endpoints, and NIN-275 provides a managed loopback OpenCode backend behind authenticated tailnet access. NIN-264 owns the composition and proof, not another copy of those controls.

## Goals

- Fail verification on a drifted `hostLoopback` posture instead of merely printing it.
- Prove intended host `limactl` SSH and marker-selected proxy operation remain functional.
- Prove a guest listener bound to all addresses is reachable locally but not from synthetic ordinary non-loopback ingress.
- Require configured OpenCode to reject missing and wrong Basic auth and accept the supplied credential.
- Confirm credentials are not repository defaults or service command-line values.
- Keep real authenticated Tailscale peer access as an explicit unchecked human gate.

## Non-Goals

- Add another firewall table, listener, proxy, auth implementation, or public endpoint.
- Defend against a privileged guest root operator changing kernel state.
- Claim identity-based tailnet behavior from a locally synthesized address.

## Decisions

### Repair the guest-account integration assumption

The managed OpenCode user services require systemd lingering, but the original NIN-275 resolver accepted only UID 1000 or higher. Lima can preserve a macOS UID such as 502 in the guest, so provisioning failed before enabling lingering even though the account was the intended interactive `/home` user. The resolver now accepts ordinary Unix UIDs from 500 while still requiring an interactive shell and home directory; it does not add an account or alter service permissions.

### Verification is the integration layer

Existing effective-policy checks remain, while a transient network namespace and veth pair supply the missing behavioral proof. A test HTTP server binds `0.0.0.0`: loopback must return 200 and the peer-side synthetic request must time out/fail. The cleanup trap removes the process, namespace, link, and log even after failure.

### Fail closed on the host-loopback contract

A value other than exact `false` is a verification failure. This closes the earlier gap where `verify-vm.sh` displayed `hostLoopback: true` without increasing the failure count.

### Reuse positive controls

The verifier itself sends commands through `limactl shell`, and the NIN-273 status and canaries prove the selected proxy path. OpenCode's existing auth matrix is the application-layer positive/negative control. No shadow SSH, proxy, or service is introduced.

### Secret handling remains create-time only

NIN-264 checks the result of NIN-275: private file modes, no service argv leakage, and no known placeholder credential. It does not generate or persist a repository default. Persistent guest credential files remain the minimum state required for restart behavior.

## Human Proof Gate

A real one-time Tailscale key and a separate operator device are required to prove same-account peer access. From that device, connect to the VM tailnet IP and selected OpenCode port with the supplied credentials. Repeat without credentials and from an independent non-peer/public network; the authenticated peer path must work and the other paths must fail. Serve and Funnel status must contain no public HTTPS endpoint.

## Risks

- Synthetic routing proves the kernel input path, not Tailscale identity or encryption.
- A root guest process can intentionally alter the rules; runtime sudo/root removal is separate.
- The behavior probe is active and requires guest `sudo -n` plus network-namespace tooling; failure is reported rather than silently skipped.
