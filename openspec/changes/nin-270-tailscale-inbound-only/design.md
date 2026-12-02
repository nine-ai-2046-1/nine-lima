# Design: nin-270-tailscale-inbound-only

## Firewall model

Use a dedicated nftables inet table named `nine_lima_tailscale` with a base `output` chain and default `accept`. Destination-address matches make the policy independent of the physical `tailscale0` interface. This matters because both an outbound initiation and a reply can traverse that interface.

The ordering is:

1. Accept device-local Quad100 IPv4 `100.100.100.100` and IPv6 `fd7a:115c:a1e0::53` traffic.
2. Accept `ct state established,related` traffic whose destination is in a Tailscale peer range.
3. Reject all remaining traffic to the peer ranges.

The peer ranges are Tailscale's documented device-address allocations: `100.64.0.0/10` (with only the explicitly exempt local Quad100 address) and `fd7a:115c:a1e0::/48`, from Tailscale's reserved-address reference at <https://tailscale.com/docs/reference/reserved-ip-addresses> (validated by that page on 2026-01-12). The broad post-accept reject covers `new`, `invalid`, and untracked output so policy does not depend on a successful `NEW` classification. Public control-plane HTTPS/DERP traffic has public destinations and is outside these matches. Normal public internet, loopback, and unrelated private ranges are not matched; LAN blocking is deliberately left to NIN-271.

## Conntrack semantics

A new flow from another tailnet device enters the VM through Tailscale and the guest input path. The reply leaves the guest with an established conntrack state and matches the first peer-destination rule. A flow first initiated by a process in the VM is new output to a peer range and reaches the reject rule. The Tailscale ACL still determines whether a remote device is authorized to reach the VM; this firewall supplies the local directional invariant after that admission.

## Installation and persistence

Provisioning installs `nftables`, writes a root-owned `/usr/local/sbin/nine-lima-tailscale-inbound-only` script, and writes `nine-lima-tailscale-inbound-only.service`. The script batches a `flush table` when the dedicated table exists, then atomically recreates only that table. It never flushes unrelated tables/rulesets. The oneshot service is enabled and started during provisioning, is ordered before `tailscaled.service` on boot, and remains active after successful execution.

The script prints the effective chain and uses counters on each match so runtime evidence is inspectable with `nft list chain inet nine_lima_tailscale output`. Generic verification is read-only and checks the tool, active/enabled unit, and the IPv4/IPv6 established and reject rule expressions. It accepts Tailscale `NeedsLogin` as a valid pre-auth state.

## Proof strategy

1. Validate the exact present/absent template renders and all changed shell syntax.
2. On a fresh no-key VM, inspect the active enabled unit and nftables chain before authentication.
3. If guest capabilities allow, create a veth pair and network namespace with synthetic Tailscale IPv4/IPv6 addresses. Show a VM-originated connection to a synthetic peer is rejected, then show a peer-originated connection to a guest listener succeeds through conntracked output replies. If namespace setup is unavailable, retain static rule inspection and state the capability limitation honestly.
4. Show localhost and normal internet continue to work, then clean up the disposable VM.
5. Leave exactly one human item for a real authenticated same-account peer. That test alone proves Tailscale encryption/control-plane transport; this agent must not request or fabricate a key.

## Boundary

No input rules, LAN blocks, host/LAN loopback policy, public forwarding, ACL grants, Tailscale SSH, Serve, or Funnel are added. The NIN-273 proxy configuration remains independent: this policy still blocks peer CIDRs if proxy variables are intentionally unset, while ordinary public direct/advisory egress is unchanged.
