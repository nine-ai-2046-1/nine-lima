# Design

## Context

OpenCode v2's managed service supports `hostname`, `port`, `password`, and service environment configuration, but its HTTP Basic username is fixed to `opencode`. The VM already has NIN-272 default-drop guest ingress that permits `tailscale0` peer CIDRs, plus NIN-273's marker-derived proxy environment. Password material must arrive securely at create time, while service restarts require persistent private state.

## Goals / Non-Goals

**Goals:**
- Use the managed OpenCode service, not a standalone server mode.
- Add user-selected external credentials and port with a secure stdin password handoff.
- Keep OpenCode itself loopback-only and put an authenticated guest gateway in front to support the selected Basic username.
- Rely on the existing nftables table for tailnet-only ingress.
- Preserve marker-selected outbound proxy behavior across starts and restarts.

**Non-Goals:**
- Change OpenCode's upstream Basic-auth username contract.
- Add Lima port forwarding, Serve/Funnel, OpenTunnel, Cloudflare Tunnel, or another public endpoint.
- Provide a real Tailscale-authenticated proof without a human-supplied key.

## Decisions

### Managed service under systemd --user
A user unit runs `opencode serve --service`, so OpenCode uses its managed registration, config, database, API, and authentication flow. This is foreground-capable for systemd and can be tracked, enabled, and restarted. A separate `nine-lima-opencode-access.service` runs the credential gateway. Both are installed as root-owned unit definitions but configured and started in the guest user context, allowing future runtime administration without root. Alternatives such as a detached `opencode service start` oneshot were rejected because systemd would not own the process lifetime.

### Loopback backend plus authenticated gateway
OpenCode retains a fixed loopback backend address and internal `opencode` password. A Node HTTP/WebSocket reverse proxy listens on the caller's port, binds `0.0.0.0`, requires the supplied external username/password, and replaces credentials only for the loopback hop. This resolves the mismatch between the issue's user-supplied username and current OpenCode's fixed Basic username without changing OpenCode. Binding loopback alone would fail real tailnet access; binding OpenCode directly to `0.0.0.0` would not support a configurable username.

### Private persistent credential file
A guest helper reads the password from stdin, creates a mode-0600 JSON credential file under the user's config directory, and uses `opencode service set` for the managed password. The service processes read the file at startup. No host marker, log, command argument, repository template, or provisioning output contains the password. This is the minimum persistence needed for unattended restarts; ephemeral-only credentials would not survive boot.

### Existing firewall is the network authority
The gateway can bind `0.0.0.0` because NIN-272's INPUT policy drops new traffic except loopback, Lima SSH, required controls, and Tailscale peer CIDRs on `tailscale0`. No application-specific public forwarding is needed. Synthetic proof uses a dummy non-tailnet interface address and listener counters to verify the default-drop path locally.

### Proxy inheritance and restart
A service-specific restart is performed after `proxy.sh sync-env` converges the systemd user manager environment. `sync-env` must not decide or probe proxy state; it keeps marker authority in NIN-273. The user service inherits the resulting environment, and restart verification proves outbound HTTPS causes a proxy fixture log delta. Direct mode remains inherited with no proxy variables.

## Risks / Trade-offs

- [OpenCode changes Basic username behavior] → Keep the external gateway isolated behind a loopback-only backend and update it if upstream adds configurable auth; current tests pin expected behavior.
- [Gateway becomes a streaming/WebSocket boundary] → Proxy requests and upgraded sockets with Node built-ins, and test health/API paths without buffering the full response.
- [Credential file is readable by the guest user] → Mode 0600, no logs/argv/template persistence, and runtime sudo removal remains a separate NIN-268 defense-in-depth issue.
- [Wildcard bind appears risky in static review] → Effective nftables rules, absence of host forwarding, and synthetic interface denial are mandatory proofs.

## Migration Plan

1. Deploy the template and helper/unit files; latest OpenCode install and version self-check continue as before.
2. Existing VMs without the OpenCode flags remain unconfigured and are not broken. Re-running create-vm with the complete flag set configures and starts the services idempotently.
3. Rollback stops/disables the two user units and removes their private credential/config files; it does not alter NIN-272 firewall or NIN-273 proxy machinery.
