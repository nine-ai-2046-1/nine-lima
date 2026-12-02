# access/composite-access-control

## ADDED Requirements

### Requirement: the intended access posture is fail-closed

The verifier SHALL require the hardened instance to declare `hostLoopback: false` and SHALL fail on missing or different values.

#### Scenario: isolated host-loopback posture

- **WHEN** the instance is verified
- **THEN** exact `hostLoopback: false` is required
- **AND THEN** a host command through `limactl shell` still succeeds

### Requirement: unexpected non-loopback ingress is behaviorally denied

The system SHALL deny a fresh connection from an ordinary synthetic non-loopback interface to a guest listener bound to all addresses, while the same listener remains reachable over guest loopback.

#### Scenario: wildcard listener public-style probe

- **WHEN** a transient HTTP listener binds `0.0.0.0`
- **AND** a peer in a transient network namespace attempts to connect through a non-loopback interface
- **THEN** the peer connection fails or times out
- **AND THEN** a guest-loopback request succeeds
- **AND THEN** the probe listener, interface, namespace, route, and log are removed

### Requirement: intended operator paths remain available

The access boundary SHALL preserve host-managed Lima SSH and the explicitly selected proxy path.

#### Scenario: positive operator controls

- **WHEN** generic verification runs on a running VM created with the selected proxy
- **THEN** a host `limactl shell` command succeeds
- **AND THEN** host relay, reverse tunnel, guest listener, and data-probe status are functional

### Requirement: configured application access requires supplied credentials

A configured OpenCode access gateway SHALL reject missing and incorrect Basic authentication, accept the caller-supplied username and password, and shall not expose a backend listener to an unexpected interface.

#### Scenario: authentication matrix

- **WHEN** clients send no credential, a wrong credential, and the configured credential
- **THEN** the first two requests receive 401
- **AND THEN** the configured request succeeds

### Requirement: intended managed access survives Lima user-identity mapping

Provisioning SHALL identify the interactive Lima home account without assuming the Linux UID 1000+ convention, so systemd lingering and authenticated OpenCode services can start when Lima preserves a lower macOS UID.

#### Scenario: lower preserved UID

- **WHEN** the interactive guest account has a normal home directory, shell, and UID 502
- **THEN** provisioning enables its systemd lingering state
- **AND THEN** the configured managed OpenCode services can become active

### Requirement: no default or repository credential is introduced

The access implementation SHALL not contain a fixed default authentication secret. Supplied secrets SHALL have private guest file permissions and SHALL not appear in service command arguments.

#### Scenario: generated disposable credential

- **WHEN** a caller supplies a non-placeholder secret at create time
- **THEN** verification finds no known placeholder value
- **AND THEN** service command lines omit the secret
- **AND THEN** persistent private configuration remains mode 0600

### Requirement: real tailnet identity remains a human gate

Automated verification SHALL NOT claim real authenticated peer reachability or public Internet exclusion from a synthetic interface alone.

#### Scenario: no real key

- **WHEN** the disposable VM has no Tailscale auth key
- **THEN** local, synthetic, SSH, proxy, and OpenCode behavior proofs run
- **AND THEN** the same-account authenticated peer and independent public-negative checks remain explicitly unchecked for a human
