# Delta Spec: security

Capability: the default VM is safe by construction, its boundaries are provable, and the public
repository leaks nothing about its operator.

## ADDED Requirements

### Requirement: Default deny network

`templates/hardened.yaml` MUST keep `networks: []`, `vmType: vz`, and `hostLoopback: false`.
Host loopback MAY be enabled only through `create-vm.sh --allow-host-loopback`, which SHALL
print a warning naming the exposed surface.

#### Scenario: Opt-in recorded

- **WHEN** the opt-in is used
- **THEN** `verify-vm.sh` reports the live posture as a warning line, not a silent pass

### Requirement: Single read-only mount

The template MUST mount exactly one host path (`~/lima-shared`) with `writable: false`.
Any additional mount or writable path is an unlock and MUST be documented and approved.

#### Scenario: Guest write attempt

- **WHEN** the guest writes into `~/lima-shared`
- **THEN** the write fails with a read-only filesystem error and no file appears on the host

### Requirement: Pinned third-party artifacts

`install-lima.sh` MUST verify the Lima tarball against a hardcoded SHA256 for the selected
architecture. `create-vm.sh` MUST fetch the free-tts skill from a pinned commit and verify
its SHA256, aborting on mismatch.

#### Scenario: Tampered download

- **WHEN** the downloaded bytes differ from the pinned digest
- **THEN** the script exits non-zero before executing or installing anything from it

### Requirement: No secrets or credentials in the repo

The tree, git history, and CI MUST contain no tokens, keys, passwords, private keys, or
`.env` files. Secret scanning SHALL be part of the release gate.

### Requirement: Tamper-evident VM

`verify-vm.sh` SHALL compare the live `~/.lima/<vm>/lima.yaml` SHA256 against
`templates/hardened.yaml` and fail on drift.

#### Scenario: Agent edited the VM config

- **WHEN** the VM YAML no longer matches the repo template
- **THEN** verification fails with the drift check name

### Requirement: Audit and public-release gate

A security audit report SHALL exist in `security/` in English and Cantonese, containing a
threat model, a challenge section (attacker's view), findings with severity and remediation,
residual risk, and a public-release checklist.

#### Scenario: Red item at release

- **WHEN** any checklist item is red
- **THEN** the release is blocked until it has an owner and a date
