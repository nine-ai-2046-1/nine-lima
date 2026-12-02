# Design

## Context

NIN-270 owns the `inet nine_lima_tailscale` output table and blocks locally initiated traffic to Tailscale peer CIDRs while allowing established replies. NIN-273 keeps `hostLoopback: false`, reaches its proxy through guest loopback, and relies on a Lima user-mode NAT gateway (`192.168.5.2`) for the system resolver. See `proposal.md` and the delta spec for scope and behavior.

## Goals / Non-Goals

**Goals:**
- Extend the existing table with destination sets for private/internal IPv4 and IPv6.
- Apply to every non-loopback output path, including authenticated Tailscale subnet routes.
- Preserve established replies, guest loopback, necessary DNS/control traffic, public egress, and NIN-270 Quad100 handling.
- Prove behavior with routed synthetic private endpoints in a disposable VM.

**Non-Goals:**
- Rework or duplicate NIN-270's `100.64.0.0/10` and `fd7a:115c:a1e0::/48` rules.
- Restrict public inbound ports, Tailscale Serve/Funnel, or host-side forwarding; that is NIN-272.
- Enforce proxy-only egress for public destinations or implement a broader default-deny guest firewall; F-24/NIN-264 remains separate.

## Decisions

### Extend the NIN-270 table and keep destination-based matching

The existing installer already atomically flushes and recreates one dedicated table, preserves unrelated tables, runs at boot before `tailscaled`, and supports idempotence. Add named interval sets and rules to this table instead of introducing another base chain whose ordering could conflict. Destination matching covers user-mode NAT and any Tailscale route without trusting interface names.

The rule set separates NIN-270 peer ranges from NIN-271 private/LAN ranges. `100.64.0.0/10` and the Tailscale IPv6 ULA allocation remain in the NIN-270 rules; only `fc00::/7` is added by NIN-271, with a narrow exclusion of the NIN-270 `fd7a:115c:a1e0::/48` before the private reject. This keeps the Quad100 and peer semantics unchanged.

Alternatives rejected: interface-only rules miss subnet routes and user-mode NAT; a second table creates competing policies; broad default reject would exceed this issue and break required public egress.

### Reject NEW/untracked output, not established replies

LAN rules match `ct state new,untracked` and reject with `icmpx port-unreachable`. Established/related replies are then accepted by the output chain's default accept policy. This permits authorized inbound connections from a same-account peer while preventing the VM from initiating private sessions. NIN-270 intentionally retains its broader peer reject for malformed packets and is not changed.

### Preserve guest loopback and Lima DNS narrowly

LAN rejection applies only when `oifname != "lo"`, so guest-local services, including the NIN-273 listener at `127.0.0.1:<proxy-port>`, remain usable. A rule immediately before the private set permits only TCP/UDP destination port 53 to Lima's fixed user-mode gateway `192.168.5.2`; no arbitrary gateway-port access is opened. DHCP uses broadcast traffic outside the sets. Explicit IPv6 neighbor-discovery and MLD ICMPv6 types are accepted before the link-local/private reject, because some are link-local control packets with no application-service access. No broad `192.168.5.0/24` accept is added.

### Use synthetic routed endpoints for kernel proof

Generic verification remains read-only: it checks service state, set membership, and rules. Kernel proof creates a temporary veth pair/network namespace with private endpoints. Traffic leaves through the veth non-loopback interface, so unlike an address assigned to `lo`, it exercises the LAN reject in the output path. IPv4 and IPv6 cases are cleaned by traps. Public egress and the loopback proxy are checked separately.

### Human proof for an authenticated subnet route

A no-key VM cannot prove actual Tailscale route advertisement. Operator steps will first confirm a real same-account peer/service is reachable by that peer, then verify the authenticated VM cannot connect to a `10/8`, `172.16/12`, or `192.168/16` LAN address exposed through Tailscale, while peer-to-VM inbound remains functional. This evidence is a named deferred gate, not claimed by automated proof.

## Risks / Trade-offs

- [The Lima DNS gateway changes from `192.168.5.2`] → Keep the exception test and template posture explicit; fail or update the policy if Lima changes its user-mode NAT contract.
- [A Tailscale route falls inside the NIN-270 ULA allocation] → NIN-270's existing peer rule runs first and remains authoritative; the NIN-271 ULA reject covers the remainder of `fc00::/7`.
- [Blocking link-local may affect a future control protocol] → Permit only demonstrated infrastructure exceptions; test public outbound, proxy, resolver, DHCP boot, and SSH/conntrack behavior.
- [A privileged guest user can remove its firewall (F-08)] → This issue supplies the policy for an uncompromised/current guest; runtime sudo/root removal remains separately assigned.
- [Real Tailscale subnet routes require credentials] → Document a repeatable human gate and do not claim it from synthetic routing proof.

## Migration Plan

Template reprovisioning overwrites the root-owned script and service, atomically recreates the existing table, and enables the service. Applying twice must produce no duplicate rules. Existing VMs receive the policy only after they are recreated/reprovisioned from the new template; no attempt is made to mutate running human VMs.

Rollback removes the NIN-271 sets/rules from the existing script while restoring the prior NIN-270-only table definition; the service remains the single convergence agent.
