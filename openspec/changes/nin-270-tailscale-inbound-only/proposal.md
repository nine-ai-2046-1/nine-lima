# Proposal: nin-270-tailscale-inbound-only

## Why

NIN-270 requires directional Tailscale access: a same-account device may initiate a connection to the VM, but the VM must not initiate a connection to another Tailscale device. Installing or authenticating Tailscale does not enforce that direction by itself.

## What changes

- Install nftables and enforce an `output` policy in a dedicated, idempotently recreated `nine_lima_tailscale` table.
- Accept conntrack `established,related` output to Tailscale peer address ranges so replies to inbound sessions continue to work.
- Reject other locally originated output to Tailscale IPv4 peers in `100.64.0.0/10` and IPv6 peers in `fd7a:115c:a1e0::/48`.
- Exempt only the documented device-local Quad100 addresses `100.100.100.100` and `fd7a:115c:a1e0::53`; normal public internet and loopback remain outside this table's matches.
- Install an enabled boot service and extend read-only generic verification to check nftables, service state, and effective IPv4/IPv6 rules without requiring authentication.
- Document a human real-key same-account peer test. The agent proves the auth-independent rule and controlled synthetic direction behavior; true peer behavior remains one explicit unchecked human task.

## Scope boundaries

- NIN-271 owns LAN/internal-network blocking. This change does not broaden or claim that policy.
- NIN-272 owns public port exposure. This change does not implement Funnel, Serve, public forwarding, or input policy.
- The NIN-273 proxy is advisory. If a guest intentionally removes proxy variables, normal public internet remains direct; only peer-destination output is blocked here.

## Success

A real disposable VM has an active policy before Tailscale authentication, a controlled synthetic test rejects newly originated peer-range connections while accepting an inbound-initiated session and its reply, normal internet still works, and generic verification is green. Real same-account peer proof is deferred to the documented human command because no real auth key is available.
