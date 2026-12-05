# Spec Delta

## MODIFIED Requirements

### Requirement: Host paths outside the allowlist are unavailable

The guest MUST NOT receive paths from the host home, SSH directory, project directories, or arbitrary absolute host paths through Lima configuration. Those host paths MUST NOT resolve to host data. The documented read-only `~/lima-shared` virtiofs mount remains the sole allowed host-backed path.

Verification MUST still fail when the guest can read host `$HOME/.ssh`, host `$HOME/.config`, or other host data outside the allowlist. Verification MUST NOT fail a conforming VM solely because the host process current working directory string is also the virtiofs mount parent or another path that exists in the guest without exposing host data, if and only if diagnosis has proven that this is a false fail.

#### Scenario: Sensitive host path probe
- **WHEN** the guest checks known host-home, host-project, and host-SSH path shapes
- **THEN** those host paths do not resolve to host data

#### Scenario: Direct create from an ordinary operator CWD
- **WHEN** `verify-vm` runs during a direct `create-vm` whose host CWD is a recorded operator path (including the start-script directory, and including the host home / virtiofs mount parent if that is how the operator invoked it)
- **THEN** the host-sensitive path check passes if the guest cannot read host `$HOME/.ssh`, host `$HOME/.config`, or other host data outside `~/lima-shared`
- **AND** the check still fails if those host paths resolve to host data

#### Scenario: Host sentinel is invisible
- **WHEN** the host creates a temporary sentinel outside the shared directory
- **THEN** the guest cannot locate or read that sentinel by path or by searching filesystem boundaries
