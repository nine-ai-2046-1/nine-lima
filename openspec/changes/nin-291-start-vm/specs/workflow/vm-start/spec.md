# workflow/vm-start

## ADDED Requirements

### Requirement: `start-vm` starts an existing named VM without the user invoking limactl

The system SHALL provide a user-facing command
`lima-cli start-vm <name> [--proxy PORT]` that performs the equivalent of
`limactl start <name>` plus the nine-lima start steps (marker write →
`proxy.sh ensure` → guest converge re-run → `proxy.sh sync-env`), so the
user never types or remembers `limactl`. If the named VM does not exist,
the command SHALL fail with a clear error pointing at `create-vm <name>`
and MUST NOT create a VM (start ≠ create).

#### Scenario: existing stopped VM starts via start-vm

- **WHEN** a Lima VM `<name>` exists in stopped state and
  `lima-cli start-vm <name>` runs
- **THEN** the VM transitions to Running without any `limactl` invocation
  by the user
- **AND** the nine-lima start steps run in order (marker → ensure →
  converge → sync-env)

#### Scenario: missing VM fails with a create hint, no side effects

- **WHEN** `lima-cli start-vm no-such-vm --proxy 9999` runs for a VM that
  does not exist
- **THEN** the command exits non-zero with an error naming the missing VM
  and suggesting `lima-cli create-vm no-such-vm [--proxy <port>]`
- **AND** no marker is written, no instance file is patched, and no VM is
  created

#### Scenario: command is documented

- **WHEN** a user runs `lima-cli help` or `./scripts/start-vm.sh --help`
- **THEN** the output documents `start-vm <name> [--proxy PORT]`, the
  flag's contract (1–65535, 7891 reserved, no default, no auto-detect)
  and that omitting it means direct network
- **AND** the project guides describe `start-vm` as the way to start
  these VMs

### Requirement: `--proxy` is optional, validated before any side effect, and never auto-detected

The system SHALL accept an optional `--proxy <port>` on `start-vm`,
validated exactly like `create-vm`: an integer 1–65535, port 7891
reserved for the SSRF relay, NO default, NO fallback and NO
auto-detection of any port. Invalid values SHALL fail with a clear error
BEFORE any side effect, so the proxy path is never half-configured. When
present, the system SHALL apply the NIN-273 narrow path for that port;
when absent, it SHALL start with direct network and clear any stale guest
proxy config.

#### Scenario: `--proxy 9999` — narrow path for that port

- **WHEN** `lima-cli start-vm <name> --proxy 9999` runs and a host
  listener exists on `127.0.0.1:9999`
- **THEN** the marker records `present` with `port=9999` before
  `limactl start`
- **AND** the tunnel + relay path is functional (`proxy.sh status <name>`
  exits 0), the guest's `http_proxy` is `http://127.0.0.1:9999`, and guest
  outbound requests reach the internet through the host port

#### Scenario: no flag — direct network with stale config cleared

- **WHEN** `lima-cli start-vm <name>` runs without `--proxy` for a VM
  previously started with a proxy port
- **THEN** the marker records `absent`, the tunnel and relay are torn
  down, and the guest converge removes the apt proxy file, the
  profile.d script and the `/etc/environment` proxy block, leaving
  `http_proxy` empty
- **AND** guest outbound works directly (no stale proxy env)

#### Scenario: invalid values fail before any side effect

- **WHEN** `start-vm <name>` is run with `--proxy abc`, `--proxy 0`,
  `--proxy 65536`, `--proxy 7891` or `--proxy` with no value
- **THEN** each run exits non-zero with an error naming the bad value (or
  the missing value)
- **AND** the marker file, `limactl list` output, the template and the
  instance `lima.yaml` are byte-identical to their state before the run

#### Scenario: no probe decides the state

- **WHEN** any `start-vm` invocation runs, with or without `--proxy`,
  while a proxy listener (for example Clash on 7890, or a fixture on
  9999) is listening on the host
- **THEN** the script itself makes no connection to any port to decide
  which mode to use — the flag alone decides present vs absent
- **AND** no default port is applied when the flag is omitted

### Requirement: `start-vm` is idempotent across repeated starts and proxy↔direct transitions

Running `start-vm` again with the same or a different proxy setting SHALL
converge to the intended state without duplicates or residue: repeated
present runs keep exactly one tunnel and one relay (no duplicate
processes), repeated absent runs stay absent, and transitions
present→absent→present each produce the fully intended state (marker,
instance portForwards, guest config, session/user-manager env, tunnel and
relay).

#### Scenario: same command twice — no-op second run

- **WHEN** `start-vm <name> --proxy 9999` runs twice in a row
- **THEN** the second run reports the tunnel already functional and leaves
  exactly one `ssh -R` tunnel process for the VM and one relay process
- **AND** the marker still reads `present` with `port=9999`

#### Scenario: proxy → direct → proxy round trip

- **WHEN** `start-vm <name> --proxy 9999`, then `start-vm <name>`, then
  `start-vm <name> --proxy 9999` run in sequence
- **THEN** each state is complete when its run ends: proxy with guest env
  set and outbound through the fixture; then direct with all guest proxy
  config removed and outbound working; then proxy again with the tunnel,
  guest env and outbound path restored
- **AND** the final marker reads `present` with `port=9999`
