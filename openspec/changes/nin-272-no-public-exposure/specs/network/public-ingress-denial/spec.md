# network/public-ingress-denial

## ADDED Requirements

### Requirement: public ingress is denied by default

The guest SHALL reject new INPUT connections on non-loopback interfaces unless they match an explicitly documented trusted path, and SHALL drop forwarded transit traffic.

#### Scenario: service binds every address

- **WHEN** a service listens on `0.0.0.0` in the guest
- **THEN** a connection arriving on an ordinary public/NAT interface is dropped
- **AND THEN** the same service remains reachable through guest loopback

#### Scenario: forwarded transit traffic

- **WHEN** a packet requires guest forwarding rather than local delivery
- **THEN** the FORWARD policy drops it

### Requirement: intended ingress remains available

The firewall SHALL preserve established/related replies, Lima host SSH from its gateway, required infrastructure control traffic, and new same-account Tailscale peer ingress.

#### Scenario: host-managed SSH

- **WHEN** the Mac initiates SSH through Lima's host-loopback listener
- **THEN** the guest accepts the forwarded new SSH connection from `192.168.5.2`

#### Scenario: same-account tailnet peer

- **WHEN** an authenticated same-account peer initiates a permitted connection on `tailscale0`
- **THEN** the INPUT policy accepts Tailscale IPv4 or IPv6 peer source traffic

### Requirement: Lima does not publish VM services

The hardened Lima configuration SHALL use no bridged network, SHALL not contain active explicit application port forwards, and SHALL bind implicit SSH forwarding only to host loopback. Only ignored port-forward rules (specifically `guestPortRange: [1, 65535]`, `proto: any`, `ignore: true`) MAY appear in `portForwards`.

#### Scenario: host listener audit

- **WHEN** the instance is running
- **THEN** Lima SSH is listening on `127.0.0.1`
- **AND THEN** no non-ignored guest application port is configured for forwarding
