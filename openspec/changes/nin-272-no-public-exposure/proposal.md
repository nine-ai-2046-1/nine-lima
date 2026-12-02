# Proposal

## Why

NIN-270 permits same-account Tailscale peers to initiate connections, while NIN-271 prevents the VM from initiating private/LAN connections. Neither policy prevents services bound in the guest from receiving fresh traffic through Lima networking or other non-Tailscale interfaces. Tailscale Serve and Funnel can also persist public proxy configuration across boots, so package defaults alone are insufficient.

The VM must expose no public port by default while retaining Lima's host-only SSH path, loopback proxy/tunnelling, established replies, and intended same-account Tailscale ingress.

## What Changes

- Extend the existing `inet nine_lima_tailscale` table with INPUT default drop and FORWARD default drop base chains.
- Permit loopback, established traffic, limited boot/control traffic, Lima gateway-to-guest SSH, and same-account Tailscale sources on `tailscale0`.
- Add a Tailscale Serve/Funnel reconciler that runs with `tailscaled` at boot and immediately after keyed authentication, clearing persisted public endpoint configuration.
- Audit Lima network mode, port-forward configuration, host loopback SSH binding, effective firewall chains, policy service state, and Tailscale endpoint status in `verify-vm.sh`.
- Document the reset behavior and leave authenticated external-Internet reachability as an explicit human verification gate.

## Capabilities

### New Capabilities

- `network/public-ingress-denial`: default-deny guest ingress and forwarding without breaking host SSH or approved Tailscale peer ingress.
- `network/tailscale-public-endpoints`: prevent persisted Tailscale Serve/Funnel public endpoints from becoming active during boot or keyed authentication.

## Impact

- `templates/hardened.yaml`
- `scripts/verify-vm.sh`
- `dev/docs/decisions.md`
- `dev/docs/tech.md`
- `guides/01-why-lima-and-security.md`
- OpenSpec verification tasks

## Out of Scope

- VM-initiated tailnet and LAN egress policy (NIN-270/NIN-271).
- OpenCode service binding and credentials (NIN-275).
- Runtime removal of guest sudo/root.
- Cloudflare Tunnel integration; none is installed or documented.
