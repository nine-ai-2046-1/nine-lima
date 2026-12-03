# network/proxy

## ADDED Requirements

### Requirement: Proxy port comes only from `--proxy`, never auto-detected

The system SHALL use a host proxy port if and only if the user explicitly
specified one via `create-vm --proxy <port>` / `start-vm --proxy <port>`
(integer 1–65535; port 7891 reserved for the internal SSRF relay). The
system MUST NOT probe or scan for a proxy on `7890` or any other port, MUST
NOT apply a default port, and MUST NOT fall back to a guessed port. Invalid
values (non-integer, 0, >65535, 7891) SHALL fail with a clear error and no
side effects.

#### Scenario: `--proxy` given — marker carries the port

- **WHEN** `lima-cli create-vm <name> --proxy 9999` runs
- **THEN** the marker `~/lima-shared/.proxy-state` records
  `present` with `port=9999` before `limactl start`
- **AND** every downstream consumer (relay upstream, `ssh -R` guest
  listener, tunnel data probe, guest `PROXY_URL`, sync-env expectation,
  verify checks) uses `9999` — no occurrence of a hardcoded `7890`

#### Scenario: `start-vm` given — same marker contract, shared machinery

- **WHEN** `lima-cli start-vm <name> --proxy 9999` runs for an existing
  VM
- **THEN** the marker records `present` with `port=9999` before
  `limactl start`, and the running guest converges idempotently to
  `http://127.0.0.1:9999` (apt/profile/environment rewritten in place,
  no duplicate entries)
- **AND** every downstream consumer uses `9999` exactly as for
  `create-vm --proxy` — one shared marker mechanism, no second
  implementation

#### Scenario: flag absent — direct, even with a proxy listening

- **WHEN** `lima-cli create-vm <name>` runs without `--proxy` while a
  proxy fixture/listener is up on any host port
- **THEN** the marker records `absent`, the guest converges to direct
  outbound, and no connection is made to the listening proxy as part of
  detection (zero probe traffic)

#### Scenario: invalid port fails clearly

- **WHEN** `--proxy abc`, `--proxy 0`, `--proxy 65536` or `--proxy 7891`
  is passed
- **THEN** create-vm exits non-zero with an error naming the bad value and
  performs no VM creation, marker write, or template installation

### Requirement: Narrow guest-to-host proxy path when a port is specified

When `--proxy <port>` is given at VM create or start time, the system
SHALL establish exactly one narrow path that lets the guest reach that
single host port, implemented without enabling
`networkOpts.hostLoopback` and without binding any new host listener on a
non-loopback address.

#### Scenario: proxy specified — tunnel established on create/start

- **WHEN** the host listens on `127.0.0.1:<port>` and `lima-cli create-vm
  <name> --proxy <port>` runs for a new or existing VM
- **THEN** the guest can reach `http://127.0.0.1:<port>` (its own loopback)
  and the request is served by the host's proxy listener
- **AND** `networkOpts.hostLoopback` remains `false` in the effective VM
  configuration
- **AND** no host process listens on any address other than `127.0.0.1`
  as a result of this feature

#### Scenario: Tunnel uses only loopback binds at both ends

- **WHEN** the narrow path is established
- **THEN** the guest-side listener for port `<port>` is bound to
  `127.0.0.1` only (verified with `ss -tln` in the guest)
- **AND** the host side initiates an outbound connection to
  `127.0.0.1:<port>` rather than listening on `0.0.0.0`, a LAN address, or
  the gateway address
- **AND** Lima's `portForwards` suppresses auto-forwarding across
  `guestPortRange: [1, 65535]` (`proto: any`, `ignore: true`) so the
  guest listener is never auto-forwarded onto the host's proxy port and
  multiple VMs do not collide on host TCP/UDP ports

### Requirement: All guest outbound uses the proxy when a port is specified

When the marker is `present` (i.e. `--proxy <port>` was given), ALL guest
outbound traffic that supports proxy configuration (apt, npm, pip, curl,
skill/tool downloads, MCP and API calls from shells) SHALL use
`http://127.0.0.1:<port>`. The system MUST NOT try direct connectivity
first, MUST NOT unset the proxy as a fallback, and MUST fail loudly if the
proxy path is unavailable.

#### Scenario: apt uses proxy only — no direct fallback

- **WHEN** the marker is `present` with `port=<port>` and the guest runs
  `apt-get update`
- **THEN** apt requests are configured with
  `Acquire::http::Proxy "http://127.0.0.1:<port>"`
- **AND** when the host proxy listener is stopped, the apt request fails
  with a proxy error instead of succeeding via a direct connection

#### Scenario: Shell environment persists proxy settings

- **WHEN** the marker is `present` and provisioning completes
- **THEN** new login shells have `http_proxy`, `https_proxy`, `HTTP_PROXY`,
  `HTTPS_PROXY` set to `http://127.0.0.1:<port>` and `no_proxy` covering
  localhost addresses
- **AND** `curl` in a fresh shell routes through the proxy without extra
  flags

#### Scenario: present without a valid port hard-fails

- **WHEN** the marker says `present` but the `port=` line is missing or
  invalid (non-integer, 0, >65535)
- **THEN** guest converge and `proxy.sh ensure` both exit non-zero with an
  anti-leak error — never a guessed port

### Requirement: Direct network when no port is specified

When the marker reports `absent` (no `--proxy` flag), the guest SHALL use
direct network for all outbound traffic and MUST NOT retain any stale
proxy configuration from a previous state.

#### Scenario: no flag — clean direct state

- **WHEN** `create-vm` runs without `--proxy` and provisioning completes
- **THEN** `curl` from the guest reaches the internet directly (HTTP 200)
- **AND** no apt proxy configuration file exists in `/etc/apt/apt.conf.d`
- **AND** no proxy environment variables are set in new login shells

#### Scenario: `start-vm` without the flag — direct even while a proxy listens

- **WHEN** `lima-cli start-vm <name>` runs without `--proxy` while a
  proxy listener is up on any host port
- **THEN** the marker records `absent`, any held tunnel and the relay
  are torn down, stale guest proxy configuration is removed, and zero
  connections reach the listening proxy (no detection probe)

#### Scenario: State transition present → absent removes configuration

- **WHEN** a VM previously provisioned with the marker `present` is
  re-run without `--proxy` (or restarted with the marker now `absent`)
- **THEN** provisioning removes the apt proxy file and shell
  proxy environment before outbound use, tears down any held tunnel and
  relay, and sync-env clears the session/user-manager carriers

### Requirement: Isolation fences hold with the narrow path active

Establishing and using the narrow path MUST NOT give the guest access to
any other host loopback port, host LAN-facing services, LAN neighbours, or
other guests' forwarded services.

#### Scenario: Other host loopback ports unreachable

- **WHEN** the narrow path is active (guest can reach its own
  `127.0.0.1:<port>`) and the guest attempts to connect to
  `host.lima.internal:<arbitrary-other-port>` where a host canary listens
  on `127.0.0.1:<port>`
- **THEN** the connection fails (no response, timeout or refused)

#### Scenario: Gateway path fully closed

- **WHEN** the narrow path is active and `networkOpts.hostLoopback` is
  `false`
- **THEN** the guest cannot reach any service through
  `host.lima.internal` (192.168.5.2), including `<port>` itself — the
  proxy is reachable only via the guest's own loopback listener

#### Scenario: Not exposed to the LAN

- **WHEN** the narrow path is active
- **THEN** connecting to the proxy from a LAN address (host LAN IP or a
  LAN neighbour) does not reach the proxy listener
- **AND** `lsof` on the host shows no new listening socket bound to a
  non-loopback address

### Requirement: Marker application is idempotent across create and start

Marker writing, tunnel establishment, and guest configuration SHALL be
idempotent: repeated runs converge to the same state without duplicate
listeners, duplicate tunnels, or duplicate configuration entries.

#### Scenario: ensure run twice

- **WHEN** `proxy.sh ensure <vm>` runs while the tunnel is already
  functional
- **THEN** it performs no duplicate forward and reports the existing state

#### Scenario: create-vm run on an existing VM

- **WHEN** `lima-cli create-vm <name> --proxy <port>` runs a second time
  for the same VM with unchanged flag
- **THEN** provisioning converges to the same guest configuration with no
  duplicate apt files, environment entries, or tunnels

#### Scenario: start-vm run on an already-running VM

- **WHEN** `lima-cli start-vm <name> --proxy <port>` runs again for the
  same running VM with unchanged flag
- **THEN** marker, relay, tunnel, and guest configuration converge to the
  same state with no duplicates (`ensure` reports the tunnel already
  functional; converge and sync-env are no-ops)
