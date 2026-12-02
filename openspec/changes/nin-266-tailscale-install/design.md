# Design: nin-266-tailscale-install

## Install and autostart

Use Tailscale's supported `pkgs.tailscale.com/stable/ubuntu/<suite>.noarmor.gpg` keyring plus a suite-specific `signed-by` apt source. This follows the official installer semantics without executing mutable shell. The key is fetched only when the expected key/source is absent, over TLS; apt verifies repository metadata and package payloads with it. `apt-get install tailscale tailscale-archive-keyring`, `systemctl enable --now tailscaled`, command checks, and `is-active`/`is-enabled` are idempotent and fail loud.

## Daemon proxy environment

The `tailscale` CLI talks to a local daemon, while `tailscaled` performs control-plane traffic. `/etc/environment` and login proxy variables do not configure a system service. The existing marker-driven converge therefore writes or removes `/etc/systemd/system/tailscaled.service.d/99-nine-lima-proxy.conf`, daemon-reloads, and restarts only on content change. The port still comes only from `--proxy`; direct mode removes the drop-in. This enables Tailscale itself to follow the existing egress path without implementing sibling access policies.

## Secret input and handoff

Supported host inputs are:

- `--tailscale-auth-key-stdin` (recommended): reads stdin with no key in argv/history.
- `--tailscale-auth-key-file PATH`: reads a protected host file; the user removes it afterward.
- `--tailscale-auth-key KEY` / `=KEY`: compatibility convenience, explicitly documented as exposing the host argv/history to local processes and shell history.

Input is validated before template installation, marker writes, VM start, or any other side effect. The conservative contract is nonempty, at most 4096 ASCII characters from `[A-Za-z0-9._-]`, with no NUL/newline/control/whitespace. Errors never echo the key.

After VM creation/convergence, the host writes the key only to the stdin pipe of `limactl shell`. The guest helper is root-owned mode `0700`, writes mode `0600` data under `/run`, passes only `file:<path>` to `tailscale up --auth-key`, then zero-overwrites and removes the file in an exit trap. Thus the secret is not in host/guest command arguments, logs, repo, image content, or the global marker. The Tailscale process receives a path, not the value.

## Observable auth and idempotency

The helper first reads and validates the file, then checks `tailscale status --json`. `BackendState=Running` means the node is already authenticated: it discards the newly supplied key and returns success without a second `tailscale up`. Otherwise it runs `tailscale up --auth-key=file:... --timeout=60s`; any error exits non-zero and `create-vm` never prints success. A successful command must also produce `BackendState=Running`, or the helper still fails.

No key means install/service/autostart only and an unauthenticated backend is accepted. Generic verification reports backend state rather than requiring one account state. A supplied but invalid/revoked-looking key is attempted and fails loudly unless the node is already authenticated.

## Proof

1. Static: changed shell syntax; both exact template renders validate; malformed values fail while marker/template/VM inventory remain byte-identical; no source or output contains a fake key.
2. Real disposable VM with `--proxy 9999`: Tailscale command/package/service/drop-in present, backend observable, generic verify green, and no-key rerun is a converging no-op.
3. Fake structurally plausible key over stdin: reaches the auth attempt, exits non-zero, remains unauthenticated, does not appear in logs/argv/temp files, and a repeated attempt remains loud.
4. Cleanup and shared-state restoration.
5. Human gate (deferred): invoke create-vm with a fresh one-time key over stdin, then inspect service, `tailscale status`, and `tailscale ip -4`. This is not run by the agent.

## Boundary

No route advertisement, policy enforcement, LAN rules, public exposure, Tailscale SSH, Serve, or Funnel is configured. Those behaviors belong to sibling policy issues.
