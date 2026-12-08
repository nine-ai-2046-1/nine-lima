# security/runtime-privilege

## ADDED Requirements

### Requirement: Build-time-only privileged convergence

Privileged package, service, proxy, firewall, freshness, and configuration work SHALL execute only in Lima root provisioning or in an explicit NEW-VM pre-finalization bootstrap. Runtime create, start, verify, and proxy paths SHALL NOT invoke guest escalation.

#### Scenario: Provisioned policy change

- **WHEN** a finalized VM receives a proxy, direct, or template policy change
- **THEN** host tooling stops the VM and runs Lima root provisioning before declaring it ready again
- **AND** no runtime root helper, socket, capability, or setuid bridge is used

#### Scenario: Existing finalized VM Tailscale authentication

- **WHEN** interactive Tailscale login (`lima-cli tailscale login`) or a Tailscale auth key (`lima-cli tailscale auth-key` / `start-vm` / `create-vm`) is requested for an existing finalized VM
- **THEN** host tooling stops the VM, performs the action strictly inside Lima root provisioning (using a single-use 256-bit token SHA-256 handoff for auth keys), strips transient boot params from `lima.yaml` right after `limactl start`, and re-runs the runtime finalizer before Ready
- **AND** no runtime root socket, helper, `sudo` rule, or `tailscale set --operator` grant remains after Ready

### Requirement: Last-stage one-way runtime finalization

A NEW VM SHALL remain unready until verification passes and a last root-owned finalizer dynamically resolves the non-root runtime user, removes it from `sudo`/`admin`/`wheel`, strips non-root `NOPASSWD` and direct runtime-user sudoers grants, locks root, disables SSH root login, passes behavioral `sudo -n` negative self-checks as that user, and writes finalization evidence recording `runtime_user`.

#### Scenario: First creation

- **WHEN** provisioning and pre-finalizer verification pass
- **THEN** the finalizer is the last privileged operation and runs behavioral `sudo -n` negative self-checks as the resolved runtime user before recording `status=finalized`
- **AND** Ready is printed only after unprivileged post-finalization verification passes

#### Scenario: Reprovisioned finalized VM

- **WHEN** an already finalized VM is started and Lima root provision succeeds
- **THEN** the idempotent finalizer runs at the end of provisioning for the resolved runtime user
- **AND** runtime privilege remains unavailable

### Requirement: Root and sudo escalation fail after Ready

The resolved runtime user (whether `lima` or a host-derived username such as `magicfuture`) SHALL have no effective sudo grant, SHALL not belong to `sudo`, `admin`, or `wheel`, and SHALL not be able to switch to the locked root account. SSH root login SHALL be disabled.

#### Scenario: Negative privilege proof

- **WHEN** finalization evidence exists and the VM is Ready
- **THEN** `sudo -n true`, `sudo -n id`, and `sudo -n -l` fail for the active runtime user
- **AND** `runtime_user` recorded in `pre-finalizer.txt` and `runtime-finalized` matches `id -un` of the active shell
- **AND** `id`/`groups` show no administrative group
- **AND** `su` cannot enter root
- **AND** finalization evidence records locked root and disabled SSH root login

### Requirement: Runtime verification uses safe evidence

Post-finalization verification SHALL validate a root-owned SHA-256 manifest and world-readable immutable evidence for proxy policy, OS release, package freshness, unattended status, nftables, services, Tailscale state, synthetic ingress proof, and finalizer structure. It SHALL combine that with unprivileged behavior canaries.

#### Scenario: Fresh finalized VM

- **WHEN** the manifest, OS hash, evidence ownership, and current runtime behavior are valid
- **THEN** unprivileged verify-vm succeeds without guest escalation

#### Scenario: Legacy VM

- **WHEN** finalization evidence is absent
- **THEN** verify-vm reports the VM as legacy/unfinalized and fails rather than inferring readiness
