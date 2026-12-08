# config/tailscale

## ADDED Requirements

### Requirement: Tailscale is installed from a signed official repository and autostarts

The template SHALL configure the official Tailscale apt repository with a `signed-by` keyring and SHALL install `tailscale` and `tailscale-archive-keyring`. Provisioning SHALL run `systemctl enable --now tailscaled` and SHALL fail if the CLI/daemon commands are missing or the service is not active and enabled. Package and service convergence SHALL be idempotent.

#### Scenario: fresh VM

- **WHEN** a VM is created from the hardened template
- **THEN** `tailscale` and `tailscaled` resolve, the daemon is active and enabled, and generic verification passes without requiring a real auth key

#### Scenario: re-provision

- **WHEN** provisioning runs again on an installed VM
- **THEN** apt/source/service convergence succeeds without duplicate-install failure

### Requirement: tailscaled follows the explicit proxy marker

`tailscaled` SHALL receive HTTP(S)/NO_PROXY environment from a systemd drop-in derived from the existing marker. `present` writes a drop-in for that marker's port; `absent` removes it. The daemon SHALL be restarted only when drop-in content changes. No port SHALL be probed or auto-detected.

#### Scenario: marker present

- **WHEN** marker state is `present` with port 9999
- **THEN** the systemd drop-in contains proxy URL `http://127.0.0.1:9999` and the daemon has the converged environment

#### Scenario: marker absent

- **WHEN** marker state is `absent`
- **THEN** no Tailscale proxy drop-in remains and the daemon is converged to direct mode

### Requirement: create-vm and host Tailscale commands securely accept user authentication

`create-vm`, `start-vm`, and `lima-cli tailscale` (`login`, `auth-key`, `status`) SHALL validate Tailscale auth inputs before side effects. Keys (`[A-Za-z0-9._-]`, 1–4096 bytes, no whitespace/control/NUL) SHALL be redacted in errors and dry-run output. Guest `OperatorUser` SHALL remain unset.

#### Scenario: malformed key

- **WHEN** an invalid key is supplied
- **THEN** the host command fails before any side effect and never prints the value

#### Scenario: secure stdin handoff on new or finalized VM

- **WHEN** a valid-looking key is piped to `--tailscale-auth-key-stdin` or `lima-cli tailscale auth-key <vm> --stdin`
- **THEN** it crosses to the guest without appearing in `lima.yaml`, `~/lima-shared`, logs, evidence, or process argv, is written to a root-only `/run` file, is passed as `--auth-key=file:<path>`, and is zero-overwritten and removed after use
- **AND** on an existing finalized VM, the boot-time Unix socket `/run/nine-lima-ts-handoff.sock` is gated by constant-time `SHA256(token)` verification and unlinked before runtime finalization completes

#### Scenario: interactive host-controlled login on finalized VM

- **WHEN** an operator runs `lima-cli tailscale login <vm> [--no-wait]` on an existing finalized VM
- **THEN** the VM reboots through root provisioning with a bounded interactive login unit, stays finalized without runtime `sudo` or `--operator`, cleans transient boot params from `lima.yaml`, and prints a live `https://login.tailscale.com/...` `AuthURL` on the host

### Requirement: authentication failure is loud and idempotent success is observable

The guest SHALL skip `tailscale up` when `BackendState` is already `Running` and discard the supplied one-time key. Otherwise it SHALL run the auth attempt with a bounded timeout. Any auth failure, or success command not followed by `BackendState=Running`, SHALL exit non-zero and create-vm SHALL not claim authenticated success.

#### Scenario: fake invalid key

- **WHEN** a structurally valid-looking fake key is supplied to an unauthenticated node
- **THEN** the auth attempt is observable and non-zero, the key is absent from normal logs/argv/temp state, and the backend is not `Running`

#### Scenario: no key

- **WHEN** create-vm runs without an auth-key option
- **THEN** Tailscale remains installed/active and verification reports an unauthenticated/stopped backend without failing

#### Scenario: already authenticated

- **WHEN** an auth key is supplied to an already-running authenticated node
- **THEN** create-vm does not invoke `tailscale up` or consume the key, removes any transient secret, and remains successful

### Requirement: generic verification reports installation and auth state without requiring credentials

Verification SHALL read-only check the CLI, active/enabled daemon, and parse the current backend state. It SHALL require neither a tailnet account nor an auth key.

#### Scenario: unauthenticated disposable VM

- **WHEN** verification runs before any successful authentication
- **THEN** installation and daemon checks pass, an unauthenticated backend is reported, and verification exits zero

### Requirement: real-key proof is human-invoked and explicit

The change SHALL document an exact human command for a fresh real one-time key and expected checks. Agent-side completion SHALL leave the matching task unchecked and SHALL call true authenticated success deferred.

#### Scenario: later human verification

- **WHEN** a human supplies a real one-time key over stdin and the control plane accepts it
- **THEN** `tailscaled` is active/enabled, `tailscale status` shows a running node, and `tailscale ip -4` prints a `100.x.y.z` address
