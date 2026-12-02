# Proposal

## Why

OpenCode is installed in the hardened VM but is not started, configured, or verified as a persistent service. This leaves the application access and credential contract incomplete and makes it impossible to prove tailnet-only reachability while retaining outbound MCP/API access through the selected proxy path.

## What Changes

- Continue installing `@opencode/cli` from npm without a version pin and fail provisioning when the installed CLI version cannot be reported.
- Add create-time OpenCode credential flags, with a secure-stdin password handoff and fail-before-side-effect validation of port, username, and password.
- Run OpenCode in managed background service mode under systemd user services so it starts at boot and restarts after failure.
- Keep OpenCode's managed listener loopback-only. Add a small guest-side authenticated access gateway on the user-supplied port because current OpenCode Basic authentication fixes the username to `opencode`; the gateway enforces the user-supplied username and forwards using OpenCode's internal credential.
- Bind the authenticated gateway to all guest addresses only so the NIN-272 nftables policy can permit same-account `tailscale0` ingress while dropping ordinary non-tailnet ingress. Do not add Lima port forwarding, Tailscale Serve, Funnel, or another public tunnel.
- Make the service inherit marker-derived proxy environment and restart idempotently after `proxy.sh sync-env` updates the user manager.
- Extend generic verification and document the real authenticated tailnet test as a human-only gate.

## Capabilities

### New Capabilities
- `config/opencode-installation`: latest unpinned OpenCode installation and fail-loud version proof.
- `service/opencode-service`: persistent managed OpenCode service, user credentials, tailnet-only gateway, proxy inheritance, and restart behavior.

### Modified Capabilities

- None. The repository has no main specifications yet; networking policy deltas for NIN-270/271/272 remain owned by their existing OpenSpec changes.

## Impact

- `templates/hardened.yaml`
- `scripts/create-vm.sh`
- `scripts/start-vm.sh`
- `scripts/proxy.sh`
- `scripts/verify-vm.sh`
- `bin/lima-cli`
- `guides/` and `dev/docs/`
- OpenSpec change `nin-275-opencode-service`
