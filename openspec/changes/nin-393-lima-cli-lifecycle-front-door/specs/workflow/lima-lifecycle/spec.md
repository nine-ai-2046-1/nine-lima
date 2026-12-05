# workflow/lima-lifecycle

## ADDED Requirements

### Requirement: lima-cli front door for everyday limactl verbs

After nine-lima onboard setup / install, `lima-cli` SHALL accept
`start`, `stop`, `shell`, and `list` as the first argument and MUST
`exec limactl <verb> …` with the remaining arguments. It SHOULD also
accept `restart`, `delete`, `remove`, and `rm` the same way. Further
limactl subcommands MAY be forwarded only if they appear in
`limactl --help` and do not collide with reserved lima-cli names.
The user MUST NOT need to type `limactl` for those operations when
using `lima-cli`.

Reserved lima-cli subcommands MUST keep their current meaning and MUST
NOT be forwarded to limactl: `setup`, `create-vm`, `start-vm`,
`verify-vm`, `check-drift`, `proxy`, `version`, `help`.

#### Scenario: lima-cli stop passes through to limactl stop

- **WHEN** the user runs `lima-cli stop some-vm`
- **THEN** the process invokes `limactl stop some-vm`
- **AND** the command does not print `未知指令`

#### Scenario: lima-cli list passes through to limactl list

- **WHEN** the user runs `lima-cli list`
- **THEN** the process invokes `limactl list`

#### Scenario: lima-cli start is thin limactl start only

- **WHEN** the user runs `lima-cli start some-vm`
- **THEN** the process invokes `limactl start some-vm`
- **AND** the process does not run `scripts/start-vm.sh` or the
  marker / ensure / converge / sync-env sequence

#### Scenario: reserved commands are unchanged

- **WHEN** the user runs `lima-cli start-vm`, `create-vm`, `setup`,
  `verify-vm`, `check-drift`, `proxy`, `version`, or `help`
- **THEN** lima-cli uses its existing implementation for that command
- **AND** it does not `exec limactl` with that reserved name

### Requirement: Official lima stays untouched under the default option

Unless the user explicitly chooses to also wrap PATH `lima`, install
and setup MUST NOT replace `~/.local/bin/lima` and MUST NOT overwrite
or delete `~/.local/lima-*/bin/lima`.

#### Scenario: official lima file is unchanged after setup

- **WHEN** nine-lima setup/deploy installs the updated lima-cli
- **THEN** `~/.local/bin/lima` still points at official lima (or is
  otherwise left as it was)
- **AND** the official file under `~/.local/lima-*/bin/lima` is
  content-unchanged

### Requirement: Onboard setup ships the front door

`lima-cli setup` and the install path MUST deploy the dispatcher as
part of normal onboard, so a new user can run `lima-cli stop` /
`start` / `shell` / `list` without an extra manual step. Help text
MUST document those forms and MUST state that `lima-cli start` is
not `lima-cli start-vm`.

#### Scenario: help after setup lists the short forms

- **WHEN** the user runs `lima-cli help` after setup
- **THEN** the text documents `lima-cli start|stop|shell|list`
- **AND** it states that nine-lima policy start remains
  `lima-cli start-vm`

### Requirement: Remove is not easy to fire by accident

For `lima-cli remove`, `rm`, and `delete`, lima-cli SHALL require at
least one explicit INSTANCE argument. If none is given, it MUST print
usage and exit non-zero without calling `limactl`. It MUST NOT default
the destroy target (or these thin verbs) from the current folder name.
It MUST NOT add `-y` or `--tty=false` on its own. Prove units MUST NOT
delete `vm-1`.

#### Scenario: remove without a name refuses

- **WHEN** the user runs `lima-cli remove` with no instance argument
- **THEN** the command exits non-zero with a usage error
- **AND** `limactl list` is unchanged

#### Scenario: prove plan never deletes vm-1

- **WHEN** automated proof for remove/delete runs
- **THEN** it uses a disposable name, an absent name, or help/dry only
- **AND** `vm-1` is not deleted
