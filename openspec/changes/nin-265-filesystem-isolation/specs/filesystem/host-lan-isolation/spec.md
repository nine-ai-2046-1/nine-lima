# Spec Delta

## Purpose

Defines the VM filesystem boundary so a hardened guest has only the intended read-only host share and cannot obtain host or LAN filesystem access through supported mount, SSH, or container paths.

## ADDED Requirements

### Requirement: Single read-only host mount
The hardened template MUST expose exactly one host-backed virtiofs mount for the `~/lima-shared` allowlist entry, and that mount MUST be read-only at runtime and in fstab.

#### Scenario: Template and runtime agree
- **WHEN** a VM is created from the hardened template
- **THEN** its Lima YAML and live mount table contain one allowlisted virtiofs mount with no writable host-backed mount

#### Scenario: Guest write is blocked
- **WHEN** an ordinary guest user attempts to create or change a file on the shared mount
- **THEN** the operation fails and the corresponding host path is unchanged

### Requirement: Host paths outside the allowlist are unavailable
The guest MUST NOT receive paths from the host home, SSH directory, project directories, or arbitrary absolute host paths through Lima configuration.

#### Scenario: Sensitive host path probe
- **WHEN** the guest checks known host-home, host-project, and host-SSH path shapes
- **THEN** those host paths do not resolve to host data

#### Scenario: Host sentinel is invisible
- **WHEN** the host creates a temporary sentinel outside the shared directory
- **THEN** the guest cannot locate or read that sentinel by path or by searching filesystem boundaries

### Requirement: SSH host credentials are not forwarded
The VM configuration MUST disable SSH agent forwarding, X11 forwarding, and loading host SSH public keys.

#### Scenario: SSH forwarding posture
- **WHEN** the hardened template is rendered or inspected
- **THEN** `forwardAgent`, `forwardX11`, and `loadDotSSHPubKeys` are explicitly false

### Requirement: Filesystem mounting tools are not provisioned
The image MUST NOT install SMB, NFS, SSHFS, or container runtime clients/servers that create avoidable host or LAN filesystem access paths.

#### Scenario: Fresh VM package posture
- **WHEN** a freshly created VM is verified
- **THEN** SMB, NFS, SSHFS, Docker, Podman, and containerd command and service paths are absent

### Requirement: Runtime filesystem drift fails closed
A root-run guest posture check MUST reject an unexpected virtiofs mount, a writable host-backed mount, or an enabled filesystem-sharing service when executed at boot or on demand.

#### Scenario: Unexpected mount is detected
- **WHEN** the mount table contains an extra or writable host-backed virtiofs entry
- **THEN** the posture check exits non-zero with a filesystem isolation error

#### Scenario: Normal VM passes
- **WHEN** only the expected read-only shared virtiofs mount exists and prohibited sharing services are absent
- **THEN** the posture check exits zero

### Requirement: Verification reports filesystem isolation evidence
Generic verification MUST perform read-only checks and clearly report the mount allowlist, read-only enforcement, host-path invisibility, SSH forwarding posture, and prohibited tooling state without modifying the host share.

#### Scenario: Healthy VM
- **WHEN** verification runs against a conforming VM
- **THEN** all filesystem checks pass and the exact aggregate failed count is zero

#### Scenario: Drifted VM
- **WHEN** verification runs against a VM with mount or SSH posture drift
- **THEN** verification reports the drift as failed rather than treating it as an informational unlock
