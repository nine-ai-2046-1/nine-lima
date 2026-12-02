# network/tailscale-inbound-only

## ADDED Requirements

### Requirement: Tailscale peer access is inbound-only

The guest SHALL accept locally originated packets that are conntrack `established,related` replies to inbound Tailscale peer connections and SHALL reject other locally originated packets to Tailscale peer address ranges. The policy SHALL apply by destination address so it covers the same Tailscale interface used in both directions.

#### Scenario: remote peer starts a permitted connection

- **WHEN** a same-account peer initiates an allowed connection to a VM service
- **THEN** the packet enters through the existing inbound path and the VM's reply is accepted as established/related output

#### Scenario: VM starts a peer connection

- **WHEN** a process in the VM initiates a new connection to a Tailscale IPv4 or IPv6 peer address
- **THEN** nftables rejects that peer-destined output

### Requirement: both Tailscale address families are covered

The policy SHALL protect IPv4 device addresses in `100.64.0.0/10` and IPv6 device addresses in `fd7a:115c:a1e0::/48`. It SHALL exempt only the documented device-local Quad100 endpoints `100.100.100.100` and `fd7a:115c:a1e0::53` from the broad peer-range reject.

#### Scenario: IPv4 peer attempt

- **WHEN** output is destined for a Tailscale device address in `100.64.0.0/10`
- **THEN** an established reply is accepted and other peer output is rejected

#### Scenario: IPv6 peer attempt

- **WHEN** output is destined for a Tailscale device address in `fd7a:115c:a1e0::/48`
- **THEN** an established reply is accepted and other peer output is rejected

#### Scenario: local Quad100 service

- **WHEN** the guest accesses a device-local Quad100 endpoint
- **THEN** the explicit local-service rule allows it

### Requirement: the policy is installed and persistent before authentication

Provisioning SHALL install nftables, apply a dedicated idempotent table, and enable a systemd oneshot unit for every boot. The policy SHALL be active when Tailscale is unauthenticated and SHALL NOT flush unrelated tables.

#### Scenario: fresh no-key VM

- **WHEN** the VM is created without a Tailscale auth key
- **THEN** the policy service is active/enabled and effective rules exist even though the Tailscale backend reports NeedsLogin

#### Scenario: repeated provision or boot

- **WHEN** the policy script is rerun or the VM boots
- **THEN** the dedicated table is converged without duplicate-rule failure and unrelated nftables tables are preserved

### Requirement: generic verification is auth-independent and read-only

Generic VM verification SHALL check the nftables command, active/enabled policy unit, and effective established/reject rules for IPv4 and IPv6. It SHALL NOT mutate firewall state and SHALL NOT require a Tailscale account.

#### Scenario: unauthenticated verification

- **WHEN** `verify-vm.sh` runs on a no-key VM
- **THEN** firewall checks pass and the reported Tailscale auth state remains informational

### Requirement: existing network boundaries remain independent

The inbound-only rule SHALL NOT implement NIN-271 LAN blocking or NIN-272 public-port exposure policy. Public internet and loopback traffic SHALL remain unaffected by this table, and peer blocking SHALL remain in force if marker-driven proxy variables are intentionally unset.

#### Scenario: normal public connection

- **WHEN** a guest connects to a normal public internet address outside the Tailscale ranges
- **THEN** this table does not reject that connection

#### Scenario: proxy intentionally absent

- **WHEN** proxy environment configuration is not used
- **THEN** this dedicated output policy still rejects fresh Tailscale peer destinations

### Requirement: real authenticated peer proof is explicit and human-invoked

The change SHALL document commands for an authorized same-account peer to reach the VM and for the VM to fail reaching that peer. Agent completion SHALL leave exactly one corresponding unchecked task because a real account key and remote peer are unavailable.

#### Scenario: human peer proof

- **WHEN** a human authenticates with a real key and tests from another same-account device
- **THEN** the peer can reach an explicitly started VM service and an attempt from the VM to the peer fails with a local policy rejection or unreachable result
