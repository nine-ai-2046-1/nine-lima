# network/tailscale-public-endpoints

## ADDED Requirements

### Requirement: persisted public endpoints are reconciled

Provisioning SHALL reset Tailscale Serve and Funnel configuration whenever the Tailscale daemon starts and immediately after keyed authentication, without clearing Tailscale login state.

#### Scenario: authenticated daemon starts

- **WHEN** `tailscaled` starts with a persisted authenticated state
- **THEN** the reconciler executes Serve reset and Funnel reset
- **AND THEN** no Tailscale HTTPS proxy endpoint remains configured

#### Scenario: unauthenticated daemon starts

- **WHEN** the Tailscale backend is not Running
- **THEN** verification accepts that public endpoints are unavailable
- **AND THEN** the reconciler fails neither installation nor generic no-key VM creation

### Requirement: endpoint state is auditable

Generic verification SHALL inspect service enablement and endpoint status without requiring authentication. An authenticated backend with an `https://` URL in Serve or Funnel status SHALL fail verification.

#### Scenario: Running backend has no public URL

- **WHEN** Serve and Funnel status expose no `https://` endpoint
- **THEN** the verifier reports that no Tailscale HTTPS proxy endpoint is active

### Requirement: same-account access is independent of public proxy state

The no-public-endpoint policy SHALL NOT block `tailscale0` peer traffic that satisfies NIN-270's same-account inbound direction policy.

#### Scenario: peer access without Serve/Funnel

- **WHEN** a same-account peer connects directly to an allowed guest service
- **THEN** access works without enabling a Serve or Funnel HTTPS endpoint
