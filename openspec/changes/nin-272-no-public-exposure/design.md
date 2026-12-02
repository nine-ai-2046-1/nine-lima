# Design

## Context

The Lima template uses `networks: []`, `hostLoopback: false`, a random host-loopback SSH forward, and only an ignored NIN-273 proxy `portForwards` entry. Guest nftables currently owns the `nine_lima_tailscale` table but configures only OUTPUT. Tailscale is authenticated separately and can retain Serve/Funnel state.

## Goals / Non-Goals

Goals:
- Deny new ingress on ordinary guest interfaces and deny forwarded transit traffic.
- Preserve established replies, guest loopback, Lima host SSH from `192.168.5.2`, required DHCP/IPv6 control, and same-account peer ingress on `tailscale0`.
- Clear persisted Serve/Funnel configuration on daemon start and after keyed authentication.
- Keep generic verification auth-independent.

Non-goals:
- Restrict a privileged guest operator from intentionally changing root-owned firewall state.
- Guarantee real tailnet identity or external network reachability in an unauthenticated disposable VM.
- Add a Cloudflare Tunnel or any alternate public ingress mechanism.

## Decisions

### One table, three policy directions

Extend the existing atomic table instead of creating a second firewall. INPUT and FORWARD are filter base chains with `policy drop`; OUTPUT keeps the NIN-270/NIN-271 policy and an accept default. This avoids ordering ambiguity and preserves unrelated tables.

INPUT accepts only loopback, established/related traffic, infrastructure control traffic, SSH from Lima's fixed user-mode gateway, and packets whose source is the Tailscale peer ranges on `tailscale0`. This intentionally permits applications that NIN-275 may later bind for tailnet-only use.

### Reset persisted Tailscale proxy state

A root-owned reconciler handles `tailscale funnel reset` and `tailscale serve reset` whenever Tailscale is running. Its oneshot unit is tied to `tailscaled.service`, enabled at boot, and the auth helper invokes it before reporting a successful keyed login. In `NeedsLogin` state, the reconciler records that HTTPS proxy endpoints are unavailable and exits successfully. It does not reset unrelated authentication or tailnet configuration.

The reset is hard policy, not advisory. Manual enabling is nonpersistent by design because the next daemon start or keyed authentication clears it. Firewall permission on `tailscale0` remains necessary for ordinary authenticated same-account access; Serve/Funnel cannot be trusted as a distinction at the interface because proxy traffic may terminate locally on loopback.

### Lima remains NAT-only and audit-only on the host

The template remains `networks: []`. Lima SSH is the sole implicit host listener and must remain on `127.0.0.1`. Any explicit `portForwards` entry must be the sole NIN-273 `ignore: true` entry. The generic verifier inspects these files and listeners without publishing a port or requiring root on the host.

### Proof split

A disposable VM can prove kernel behavior by binding `0.0.0.0`, sending from a synthetic non-tailnet interface, and showing INPUT drop while loopback, SSH, outbound proxy, and prior NIN-270/271 behavior remain functional. A no-key VM cannot produce a real Funnel URL or authenticate a remote peer, so one human command list remains for authenticated same-account success and external non-peer failure.

## Risks and Mitigations

- Lima changes the gateway source: the SSH allow rule is narrow and verifier proof fails; update both together.
- Tailscale later changes Serve/Funnel CLI output: reset commands are authoritative and endpoint verification fails closed on an `https://` URL.
- Funnel traffic may use loopback: persisted-state reconciliation closes that path rather than trying to classify it in INPUT.
- A privileged guest operator can alter policy: runtime root removal remains a separate issue.

## Rollback

Remove the NIN-272 INPUT/FORWARD chains and Serve/Funnel reconciler/unit while retaining the original OUTPUT policy. Do not archive this change; a reviewer decides migration after acceptance.
