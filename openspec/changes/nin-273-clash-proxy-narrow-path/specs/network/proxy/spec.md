# network/proxy

## ADDED Requirements

### Requirement: Narrow guest-to-host proxy path when Clash is present

When the host has a Clash proxy listening on `127.0.0.1:7890` at VM create
or start time, the system SHALL establish exactly one narrow path that lets
the guest reach that single host port, implemented without enabling
`networkOpts.hostLoopback` and without binding any new host listener on a
non-loopback address.

#### Scenario: Clash present — tunnel established on create/start

- **WHEN** the host listens on `127.0.0.1:7890` and `lima-cli create-vm`
  runs for a new or existing VM
- **THEN** the guest can reach `http://127.0.0.1:7890` (its own loopback)
  and the request is served by the host's Clash listener
- **AND** `networkOpts.hostLoopback` remains `false` in the effective VM
  configuration
- **AND** no host process listens on any address other than `127.0.0.1`
  as a result of this feature

#### Scenario: Tunnel uses only loopback binds at both ends

- **WHEN** the narrow path is established
- **THEN** the guest-side listener for port 7890 is bound to `127.0.0.1`
  only (verified with `ss -tln` in the guest)
- **AND** the host side initiates an outbound connection to
  `127.0.0.1:7890` rather than listening on `0.0.0.0`, a LAN address, or
  the gateway address

### Requirement: All guest outbound uses the proxy when Clash is present

When the proxy marker reports Clash present, ALL guest outbound traffic
that supports proxy configuration (apt, npm, pip, curl, skill/tool
downloads, MCP and API calls from shells) SHALL use
`http://127.0.0.1:7890`. The system MUST NOT try direct connectivity
first, MUST NOT unset the proxy as a fallback, and MUST fail loudly if the
proxy path is unavailable.

#### Scenario: apt uses proxy only — no direct fallback

- **WHEN** the marker is `present` and the guest runs `apt-get update`
- **THEN** apt requests are configured with
  `Acquire::http::Proxy "http://127.0.0.1:7890"`
- **AND** when the host proxy listener is stopped, the apt request fails
  with a proxy error instead of succeeding via a direct connection

#### Scenario: Shell environment persists proxy settings

- **WHEN** the marker is `present` and provisioning completes
- **THEN** new login shells have `http_proxy`, `https_proxy`, `HTTP_PROXY`,
  `HTTPS_PROXY` set to `http://127.0.0.1:7890` and `no_proxy` covering
  localhost addresses
- **AND** `curl` in a fresh shell routes through the proxy without extra
  flags

### Requirement: Direct network when Clash is absent

When the proxy marker reports Clash absent, the guest SHALL use direct
network for all outbound traffic and MUST NOT retain any stale proxy
configuration from a previous state.

#### Scenario: No Clash — clean direct state

- **WHEN** the host has no listener on `127.0.0.1:7890` at create/start
  time and provisioning completes
- **THEN** `curl` from the guest reaches the internet directly (HTTP 200)
- **AND** no apt proxy configuration file exists in `/etc/apt/apt.conf.d`
- **AND** no proxy environment variables are set in new login shells

#### Scenario: State transition present → absent removes configuration

- **WHEN** a VM previously provisioned with the marker `present` is
  restarted while the host has no Clash listener
- **THEN** boot-time provisioning removes the apt proxy file and shell
  proxy environment before outbound use

### Requirement: Isolation fences hold with the narrow path active

Establishing and using the narrow path MUST NOT give the guest access to
any other host loopback port, host LAN-facing services, LAN neighbours, or
other guests' forwarded services.

#### Scenario: Other host loopback ports unreachable

- **WHEN** the narrow path is active (guest can reach its own
  `127.0.0.1:7890`) and the guest attempts to connect to
  `host.lima.internal:<arbitrary-other-port>` where a host canary listens
  on `127.0.0.1:<port>`
- **THEN** the connection fails (no response, timeout or refused)

#### Scenario: Gateway path fully closed

- **WHEN** the narrow path is active and `networkOpts.hostLoopback` is
  `false`
- **THEN** the guest cannot reach any service through
  `host.lima.internal` (192.168.5.2), including port 7890 itself — the
  proxy is reachable only via the guest's own loopback listener

#### Scenario: Not exposed to the LAN

- **WHEN** the narrow path is active
- **THEN** connecting to the proxy from a LAN address (host LAN IP or a
  LAN neighbour) does not reach the proxy listener
- **AND** `lsof` on the host shows no new listening socket bound to a
  non-loopback address

### Requirement: Detection and application are idempotent across create and start

Proxy detection, marker writing, tunnel establishment, and guest
configuration SHALL be idempotent: repeated runs converge to the same
state without duplicate listeners, duplicate tunnels, or duplicate
configuration entries.

#### Scenario: ensure run twice

- **WHEN** `proxy.sh ensure <vm>` runs while the tunnel is already
  functional
- **THEN** it performs no duplicate forward and reports the existing state

#### Scenario: create-vm run on an existing VM

- **WHEN** `lima-cli create-vm <name>` runs a second time for the same VM
  with unchanged host Clash state
- **THEN** provisioning converges to the same guest configuration with no
  duplicate apt files, environment entries, or tunnels
