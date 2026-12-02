# Proposal: nin-271-lan-block

## Why

The Lima template prevents direct access to host loopback and avoids bridged networking, but a guest process can still initiate traffic to private/LAN destinations through user-mode NAT or an authenticated Tailscale subnet route. NIN-270 only protects Tailscale peer CIDRs, leaving the NIN-271 requirement incomplete.

## What Changes

- Extend the existing guest nftables policy with IPv4 and IPv6 private/LAN destination sets.
- Reject locally originated NEW/untracked traffic to those destinations while preserving conntracked replies and guest-local loopback services.
- Preserve the NIN-270 Tailscale peer policy and Quad100 exceptions, the NIN-273 loopback proxy path, DHCP/IPv6 control traffic, and ordinary public internet egress.
- Add read-only verification, real-VM synthetic destination proof, operator documentation, and a deferred authenticated Tailscale subnet-route canary.
- Keep public port-exposure enforcement in NIN-272 and add no input/firewall policy for it.

## Capabilities

### New Capabilities

- `network/lan-output-blocking`: Enforce destination-based outbound blocking for private and internal network ranges without breaking permitted loopback or public paths.

### Modified Capabilities

None.

## Impact

Affected systems are the hardened Lima YAML provisioner, its existing dedicated NIN-270 nftables script and service, `scripts/verify-vm.sh`, security/operator documentation, and disposable-VM verification. The policy remains guest-local, active before Tailscale authentication, and does not introduce a second firewall table or dependencies.
