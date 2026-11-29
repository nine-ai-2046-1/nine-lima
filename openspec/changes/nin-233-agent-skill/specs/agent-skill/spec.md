# Delta Spec: agent-skill

Capability: a coding agent can provision and verify the hardened VM without inventing its own
Lima configuration.

## ADDED Requirements

### Requirement: Skill is vendored and discoverable

The repository SHALL contain `skills/nine-lima/SKILL.md` with YAML frontmatter declaring
`name: nine-lima` and a description that names the trigger conditions (create / manage / verify
a hardened Lima VM on macOS).

#### Scenario: Agent opens the skill

- **WHEN** an agent reads `skills/nine-lima/SKILL.md`
- **THEN** it finds the supported platform, the fixed command order, and the proof contract
  without following any external link

### Requirement: Scripts are mandatory

The skill MUST instruct the agent to run `scripts/create-vm.sh <vm-name>` for creation and
MUST NOT permit the agent to author, fork, or hand-edit a Lima YAML.

#### Scenario: Agent wants a custom VM

- **WHEN** the user asks for a VM with more CPU or memory
- **THEN** the agent uses `create-vm.sh --cpus/--memory` and does not write YAML

#### Scenario: Agent cannot run the script

- **WHEN** `limactl` or the scripts are missing
- **THEN** the agent stops, runs `install-lima.sh` if Lima is the only gap, and otherwise
  reports the blocker instead of substituting `limactl start template:ubuntu`

### Requirement: Proof before completion

The skill MUST require `scripts/verify-vm.sh <vm-name>` to end with `0 failed` and MUST
require the agent to paste the raw result summary.

#### Scenario: Verification fails

- **WHEN** `verify-vm.sh` reports one or more failures
- **THEN** the agent reports the failing check names and does not describe the VM as ready

### Requirement: Unlocks are human-approved

The skill MUST refuse to widen the boundary (writable host mount, host loopback, bridged
network, rootful container engine, extra mounts) unless the request matches a documented
unlock in `references/unlock-policy.md` and the human explicitly approves it.

#### Scenario: User asks for a writable home mount

- **WHEN** a user asks to mount the whole home directory read-write
- **THEN** the agent refuses, offers `~/lima-shared/out` instead, and records the refusal

### Requirement: No secrets handling

The skill MUST NOT ask for, print, or store tokens, keys, or credentials, and MUST NOT
suggest disabling verification or firewall features.

### Requirement: Installable adapters

`scripts/install-skill.sh` SHALL install the skill into at least opencode
(`~/.config/opencode/skills/nine-lima`), Claude (`.claude/skills/nine-lima`) and Cursor
(`.cursor/skills/nine-lima`) targets, and SHALL be idempotent.

#### Scenario: Re-run install

- **WHEN** the skill is already installed
- **THEN** the second run replaces the link/copy without error

### Requirement: Platform honesty

The skill MUST state that only macOS hosts (arm64/x86_64) are supported and MUST fail fast on
other platforms rather than attempting a partial setup.
