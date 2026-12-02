# Spec Delta

## Purpose

Prevent a Lima guest from initiating connections to internal and private network destinations while retaining explicitly permitted loopback, control-plane, reply, and public-egress behavior.

## ADDED Requirements

### Requirement: Private IPv4 output is blocked
The system SHALL reject guest-originated NEW or untracked output to RFC1918, IPv4 loopback on non-loopback interfaces, link-local, and benchmark/private-use ranges used for internal routing. The block SHALL apply by destination address, regardless of whether traffic uses NAT or a Tailscale subnet route, and SHALL NOT duplicate the NIN-270 CGNAT peer policy.

#### Scenario: Direct private IPv4 destination
- **WHEN** a guest process initiates a connection to a routed `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `127.0.0.0/8`, `169.254.0.0/16`, or `198.18.0.0/15` address over a non-loopback interface
- **THEN** nftables rejects the NEW or untracked output

#### Scenario: Private destination through Tailscale
- **WHEN** Tailscale exposes an RFC1918 subnet route and a guest process initiates a connection to that route
- **THEN** the destination-based private IPv4 rule rejects the connection independently of the exit interface and NIN-270 still owns `100.64.0.0/10`

### Requirement: Private IPv6 output is blocked
The system SHALL reject guest-originated NEW or untracked output to IPv6 unique-local and link-local destinations on non-loopback interfaces. It SHALL preserve loopback delivery for the guest's own services and SHALL NOT duplicate the NIN-270 Tailscale ULA peer policy.

#### Scenario: Routed unique-local or link-local IPv6 destination
- **WHEN** a guest process initiates a connection to `fc00::/7` or `fe80::/10` over a non-loopback interface
- **THEN** nftables rejects the NEW or untracked output

### Requirement: Required local services remain usable
The system SHALL preserve guest loopback traffic, the NIN-273 explicitly selected loopback proxy listener, Lima NAT gateway DNS, DHCP and IPv6 neighbor/MLD control traffic, and public outbound destinations. It SHALL not turn the NIN-270/NIN-271 output policy into an input filter.

#### Scenario: Loopback proxy reaches the public internet
- **WHEN** proxy marker state is present and a guest request uses its configured `127.0.0.1:<port>` listener for a public target
- **THEN** loopback traffic succeeds, the public target remains reachable, and the private-destination rule is not hit

#### Scenario: Lima DNS remains functional
- **WHEN** the guest resolver sends DNS to the Lima user-mode NAT gateway at `192.168.5.2`
- **THEN** TCP or UDP DNS is permitted without permitting other guest-initiated connections to that gateway

#### Scenario: Inbound reply traffic remains functional
- **WHEN** an authorized remote peer initiates an inbound connection whose outbound reply is conntrack established or related
- **THEN** the reply is accepted by the chain's default policy and the NIN-271 NEW/untracked rule does not reject it

### Requirement: Policy is persistent and observable
The system SHALL install the LAN block into the existing NIN-270 table atomically and idempotently, enable it before Tailscale authentication, and expose counters and explicit destination sets for read-only verification.

#### Scenario: Repeated application
- **WHEN** the firewall convergence service runs more than once
- **THEN** only one effective set of private, Tailscale peer, and service rules exists and unrelated nftables tables remain unchanged

#### Scenario: Unauthenticated guest
- **WHEN** Tailscale is installed but reports `NeedsLogin`
- **THEN** the policy service is active and enabled and the effective rules show private IPv4 and IPv6 rejection
