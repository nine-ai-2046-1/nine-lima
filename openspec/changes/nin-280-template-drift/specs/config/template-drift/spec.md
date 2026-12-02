# config/template-drift

## ADDED Requirements

### Requirement: Three-way template drift is detected read-only

The system SHALL detect drift between (1) the repo template
`templates/hardened.yaml`, (2) the deployed template
`~/.lima/_templates/hardened.yaml`, and (3) each instance's
`~/.lima/<name>/lima.yaml`, using a read-only check: no template, instance
file, or marker may be modified, no VM started/stopped/shelled into, and no
network connection or port probe made. It SHALL run from `limactl list` and
file reads alone (no VM boot) and SHALL be idempotent.

#### Scenario: clean host passes with no new noise

- **WHEN** the deployed template equals the repo template rendered with
  the marker's port, and every hardened-template instance matches that
  render
- **THEN** the check exits `0` and prints one `clean` line per layer and
  per instance
- **AND** instances not built from the hardened template (no
  `HARDENED Lima template` header, e.g. `default`) are reported as
  `SKIP`, not as drift

#### Scenario: deployed template differs from the expected render

- **WHEN** `~/.lima/_templates/hardened.yaml` differs byte-wise from
  `render(repo templates/hardened.yaml, marker port)`
- **THEN** the check exits `1`, names the deployed file, and prints a
  diff summary plus a re-render hint
- **AND** re-running after the file is restored byte-exactly returns
  exit `0`

#### Scenario: instance lima.yaml differs from the expected render

- **WHEN** an instance's `lima.yaml` disagrees with the expected render
  (posture field, mounts set, or `portForwards`)
- **THEN** the check exits `1` and reports the drift **per VM** with the
  field name, the expected value, and the actual value

#### Scenario: stale pre-NIN-273 instance

- **WHEN** a hardened-template instance carries an old posture (e.g.
  `wallstreet` with `hostLoopback: true`, `propagateProxyEnv` unset, an
  extra writable `~/lima-shared/out` mount, and no `portForwards` ignore
  while the marker is `present`)
- **THEN** the check exits `1` and classifies it as stale-template drift
  with a **recreate** hint (`lima-cli create-vm <name> --proxy <port>`)
- **AND** it never suggests, performs, or performs by implication an
  in-place rewrite of that instance's `lima.yaml`

### Requirement: Expected state is derived from the real writers, port only from the marker

The expected deployed state SHALL be produced with the same rendering
logic `create-vm.sh` uses: `present` + `port=<N>` → substitute
`__NIN273_PROXY_PORT__` with `<N>`; `absent` → delete the
`# NIN273-PORTFORWARDS-START` … `# NIN273-PORTFORWARDS-END` block. The
expected instance `portForwards` SHALL follow the `create-vm.sh` /
`start-vm.sh` patch semantics. The port MUST come only from the marker's
`port=` line — never probed, scanned, defaulted, or auto-detected (D-005).

#### Scenario: marker absent — expected state is the block-removed render

- **WHEN** the marker reads `absent`
- **THEN** the expected deployed template is the repo template with the
  `portForwards` block deleted, and an instance that still carries a
  `portForwards` block is reported as a stale proxy-era leftover

#### Scenario: marker missing or port invalid

- **WHEN** the marker file is missing, or reads `present` with a port
  that is not an integer 1–65535
- **THEN** the check exits `1`, reports the marker as unusable (state
  undefined), and hints at `lima-cli create-vm <name> --proxy <port>`
- **AND** no port value is guessed anywhere

#### Scenario: marker present — instance portForwards must match

- **WHEN** the marker reads `present` with `port=<N>`
- **THEN** an instance whose `portForwards` block lacks `guestPort: <N>`
  with `ignore: true` (or has no block at all) is reported as drift with a
  `start-vm --proxy <N>` re-patch hint

#### Scenario: no probe code

- **WHEN** the detector script is searched for `nc`, `ncat`, `curl`,
  `lsof`, `ping`, `socat`, or `/dev/tcp`
- **THEN** no matches exist outside prose comments

### Requirement: Per-operation behaviour — report and fail, never silent overwrite

`lima-cli check-drift` and `verify-vm.sh` SHALL report drift and exit
non-zero when it exists; `verify-vm.sh` SHALL run the check for the VM it
verifies so `create-vm`'s final verification fails loud. NO operation SHALL
silently overwrite configuration it does not already own — posture fields,
mounts and other instance settings are reported only, with the operator
choosing the remediation.

#### Scenario: verify-vm reports the drift for the VM under verification

- **WHEN** `verify-vm.sh <name>` runs while the deployed template or that
  instance's `lima.yaml` has drifted
- **THEN** the drift section reports `FAIL` with the layer, the file, and
  the difference, and the script exits non-zero

#### Scenario: verification stays green on a clean machine

- **WHEN** `verify-vm.sh <name>` runs on a clean host
- **THEN** the drift section reports `PASS` and no additional failures are
  introduced by the new check

#### Scenario: create-vm and start-vm behaviour unchanged

- **WHEN** `create-vm.sh` or `start-vm.sh` runs on a host that has drift
- **THEN** neither fails fast because of the drift, neither gains a new
  write, and remediation of posture/mount drift stays with the operator

#### Scenario: create-vm keeps working on a clean machine

- **WHEN** `create-vm.sh <name> --proxy <port>` runs on a host with no
  drift
- **THEN** the new check introduces no failure: the just-rendered
  deployed template and the just-patched instance both satisfy it

### Requirement: Stable CLI surface with gate-able exit codes

The check SHALL be exposed as `lima-cli check-drift [vm-name]` (no
argument = host-wide; a VM name = repo/deployed layers plus that VM only)
and as `scripts/check-template-drift.sh [vm-name]`. Exit codes SHALL be
`0` = no drift, `1` = drift, `2` = usage or environment error, so the
command can gate CI and other scripts.

#### Scenario: unknown option and missing VM

- **WHEN** an unknown option is passed, or a VM name with no
  `lima.yaml` is given
- **THEN** the command exits `2` with a clear message and performs no
  write of any kind

#### Scenario: scoped run of a single VM

- **WHEN** `lima-cli check-drift wallstreet` runs
- **THEN** the repo → deployed layer is checked and only `wallstreet`'s
  instance file is compared, exiting `1` when it drifted and `0` when it
  is consistent
