# Proposal: nin-266-tailscale-install

## Why

NIN-266 requires Tailscale to be installed, started automatically, and authenticated from a key supplied through `create-vm`. The current template, verification, and guides contain no Tailscale contract. The three access-policy requirements are separate sibling issues and remain outside this change.

The Ubuntu guest can advertise version 26.10 with suite `stonking`; Tailscale's official package endpoint supports `stonking`. The mutable `tailscale.com/install.sh | sh` pattern is rejected. The template will bootstrap the official signed apt repository, install `tailscale` and `tailscale-archive-keyring`, and enable `tailscaled`.

## What Changes

- `templates/hardened.yaml`:
  - Adds Tailscale's signed official apt source and idempotent package install.
  - Enables and starts `tailscaled`, then fails loud if the command/service is unusable.
  - Converges a systemd drop-in from the existing marker-driven proxy so `tailscaled` reaches the control plane through the explicitly selected `--proxy` path; no port is auto-detected.
  - Adds a root-only helper accepting an auth key on stdin and using Tailscale's `--auth-key=file:<root-only-run-file>` support. The key is wiped and removed on exit.
- `scripts/create-vm.sh` and `bin/lima-cli`:
  - Add `--tailscale-auth-key`, `--tailscale-auth-key-file`, and recommended `--tailscale-auth-key-stdin`.
  - Validate before side effects, redact all normal errors/output, avoid putting the key in guest command arguments or logs, and fail non-zero if auth does not reach `BackendState=Running`.
  - Do not retry authentication on an already-running node; discard the supplied one-time key without `tailscale up`.
- `scripts/verify-vm.sh`: read-only checks for command availability, active/enabled daemon, and observable backend state. Generic verification does not require authentication.
- User and technical documentation describes install/autostart, secure invocation, failure behavior, proxy convergence, and exact human verification.

## Proof Boundary

A real account key is intentionally unavailable in this cycle. The implementation will prove malformed pre-side-effect rejection, controlled/fake-key reach to `tailscale up`, loud non-zero failure, no secret leakage, unauthenticated idempotent behavior, install/autostart, and proxy daemon configuration on a disposable VM.

**Real Tailscale authenticated success is deferred to human-invoked verification.** It remains the sole unchecked task in `tasks.md`; it is not represented as complete or blocked work.

## Out of Scope

- Directional access isolation, LAN blocking, or public-exposure policy (NIN-270/271/272 siblings).
- Advertising routes, exit-node use, Tailscale SSH, Funnel, or Serve.
- Changing the NIN-273 marker, relay, proxy selection, or access-control posture.
