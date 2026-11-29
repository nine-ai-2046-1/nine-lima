# Delta Spec: documentation

Capability: a human (operator or developer) and an agent can find the same answer in either
language without the two versions drifting.

## ADDED Requirements

### Requirement: Four document types, two languages

`docs/en/` and `docs/zh-hk/` SHALL each contain exactly:
`functional.md`, `user-guide.md`, `developer-guide.md`, `server-setup.md`.

#### Scenario: Parity check

- **WHEN** `tests/self-verify.sh` runs
- **THEN** it fails if the two directories differ in file set, or if an English document is
  missing a `##` heading present in its Cantonese counterpart

### Requirement: Each document type has one job

- `functional.md`: what the system does, capabilities, architecture, security model, limits.
- `user-guide.md`: task-oriented commands — install, create, enter, transfer, verify, unlock
  basics, teardown, FAQ.
- `developer-guide.md`: repo layout, script contracts, template change policy, tests, spec flow,
  release checklist.
- `server-setup.md`: guest-side setup — provisioning steps, versions, paths, network posture,
  SSH, resources, lifecycle, upgrade, verification, teardown.

#### Scenario: Duplicated overlap

- **WHEN** a command is documented in two types
- **THEN** one type owns the procedure and the other links to it; the owner is recorded in
  `developer-guide.md`

### Requirement: Commands match the scripts

Every documented flag SHALL exist in the corresponding script's `usage()` output, and every
check name quoted in the docs SHALL exist in `verify-vm.sh`.

#### Scenario: Flag renamed

- **WHEN** a script flag or check id is renamed
- **THEN** `tests/self-verify.sh` fails until the docs are updated

### Requirement: No host identifiers

Documentation MUST NOT contain a real macOS username, a LAN IP, a live SSH port, or an
absolute host home path.

#### Scenario: Public repo scan

- **WHEN** `tests/self-verify.sh` scans the tree
- **THEN** patterns such as `/Users/<word>`, RFC1918 addresses outside RFC5737 examples,
  and the retired identifiers abort the run

### Requirement: Legacy guides retired

The legacy guide directory SHALL be removed once its content is folded into `docs/`; no orphan
links remain.

#### Scenario: Stale link

- **WHEN** any file still links to the legacy guide directory
- **THEN** the parity/link check fails
