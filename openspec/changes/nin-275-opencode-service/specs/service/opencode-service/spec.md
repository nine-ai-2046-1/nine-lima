# Spec Delta

## Purpose

Define the persistent, authenticated, tailnet-restricted OpenCode access contract and its outbound proxy behavior.

## ADDED Requirements

### Requirement: Credentials are supplied at create time
The create command SHALL accept an OpenCode username, port, and password supplied by the caller, with password input supported over stdin.

#### Scenario: Valid secure handoff
- **WHEN** the caller supplies a valid username and port with the password over stdin
- **THEN** configuration uses those values without printing the password or placing it in command output

### Requirement: Invalid input has no side effects
The create command SHALL validate all OpenCode credential inputs before writing markers, installing templates, patching instances, or starting a VM.

#### Scenario: Invalid port or credentials
- **WHEN** a supplied OpenCode value is empty, malformed, out of range, or conflicts with an existing option
- **THEN** the command fails before changing host, marker, template, or VM state

### Requirement: OpenCode runs in managed service mode
The system SHALL start the managed OpenCode background service under the guest user's systemd manager and SHALL enable it for subsequent boots.

#### Scenario: Boot and failure recovery
- **WHEN** the VM boots with configured OpenCode credentials
- **THEN** the OpenCode backend and authenticated access services are active and enabled, and systemd can restart them after failure

### Requirement: Access requires the supplied credentials
The external OpenCode endpoint SHALL reject missing or incorrect Basic authentication and accept the supplied username and password.

#### Scenario: Authentication matrix
- **WHEN** a client sends no credentials, wrong credentials, and the configured credentials
- **THEN** the first two attempts are rejected and the final attempt succeeds

### Requirement: Public interfaces cannot reach OpenCode
The OpenCode access port SHALL be reachable through approved Tailscale peer ingress while fresh ingress on non-Tailscale interfaces is dropped.

#### Scenario: Synthetic non-tailnet ingress
- **WHEN** a local synthetic client sends a packet through an ordinary non-loopback guest interface
- **THEN** nftables rejects or drops that connection even though the gateway is bound to a guest-wide address

### Requirement: OpenCode does not expose Lima host forwarding or Tailscale public endpoints
The system SHALL NOT add an OpenCode Lima port forward or enable Tailscale Serve, Funnel, or OpenTunnel remote mode.

#### Scenario: Static and runtime posture audit
- **WHEN** the rendered template and Tailscale endpoint state are inspected
- **THEN** no active Lima/OpenCode forwarding or public Tailscale/OpenCode tunnel is present

### Requirement: Service preserves the selected outbound proxy
The OpenCode process SHALL inherit the proxy environment selected by the shared marker through the systemd user manager.

#### Scenario: Proxy environment change and service restart
- **WHEN** proxy synchronization completes and the managed OpenCode service is restarted
- **THEN** outbound HTTPS uses the marker-derived loopback proxy and proxy logging shows a request delta

### Requirement: Real tailnet reachability is a human proof gate
Automated proof SHALL NOT claim authenticated same-account remote reachability when no real Tailscale key is available.

#### Scenario: Unauthenticated disposable VM
- **WHEN** no Tailscale key is supplied
- **THEN** local, synthetic, restart, and outbound proofs run, and an exact peer-device command remains documented for human execution
