# Spec Delta: config/vm-freshness

## ADDED Requirements

### Requirement: New builds converge signed APT packages
The template SHALL refresh configured signed APT metadata after proxy convergence and SHALL full-upgrade installed packages to current candidates before reporting the VM ready.

#### Scenario: Current build
- **WHEN** provisioning runs on a newly created VM
- **THEN** APT completes without fallback to an unconfigured network path, package holds are rejected, and a following full-upgrade simulation reports no pending package changes

### Requirement: Security updates continue unattended without automatic reboot
The VM SHALL enable `unattended-upgrades` for Ubuntu security/ESM security origins with daily APT timers, while automatic reboot remains disabled.

#### Scenario: Ongoing security maintenance
- **WHEN** a security pocket publishes an update after build
- **THEN** unattended-upgrades is eligible to install it and records the normal APT result without automatically restarting the VM

### Requirement: Freshness verification is point-in-time and non-destructive
The verifier SHALL report rather than modify package freshness and SHALL distinguish no current candidate from a promise that no future vulnerability can exist.

#### Scenario: Explicit freshness check
- **WHEN** an operator runs `lima-cli verify-vm <vm> --freshness-only`
- **THEN** the command checks APT index age, holds, simulated pending all/security changes, unattended policy/timers/dry run, reboot-required state, OpenCode's npm `latest` match, and tool versions without upgrading the live VM

### Requirement: Non-APT freshness requires explicit rebuild
Global npm and cloned-source software SHALL NOT be silently mutated by an unattended VM job; an operator SHALL rebuild/re-provision the VM from the current branch to receive current build-time releases.

#### Scenario: OpenCode becomes newer after build
- **WHEN** npm publishes a newer OpenCode after VM creation
- **THEN** freshness verification reports the mismatch until the operator explicitly runs the supported recreate/re-provision path; the verifier does not auto-upgrade the package
