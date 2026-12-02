# Spec Delta

## Purpose

Define the build-time OpenCode installation contract for every newly provisioned hardened VM.

## ADDED Requirements

### Requirement: Latest OpenCode package is installed
The system SHALL install the official `@opencode/cli` npm package without selecting or pinning a version.

#### Scenario: New VM build
- **WHEN** the hardened template provisions a VM
- **THEN** npm resolves `@opencode/cli` using its normal latest package selection

### Requirement: Installation fails when OpenCode is unusable or stale
The system SHALL fail provisioning when the installed OpenCode version cannot be reported or does not equal npm's current latest version.

#### Scenario: Broken or stale global install
- **WHEN** npm completes but `opencode --version` fails, returns no version, or differs from the npm `latest` dist-tag
- **THEN** provisioning exits nonzero and the VM is not reported as ready

### Requirement: Package updates are not pinned
The template SHALL NOT contain an OpenCode version literal in its global installation command.

#### Scenario: Static review
- **WHEN** the template is inspected for package version selection
- **THEN** `@opencode/cli` has no version suffix or alternate frozen package source
