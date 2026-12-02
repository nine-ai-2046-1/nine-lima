# config/vm-toolchain

## ADDED Requirements

### Requirement: Python and Node.js (JS/TS) are installed at build time

The hardened template (`templates/hardened.yaml`) SHALL install, during
provisioning (build time), Python (`python3`, `pip`, `venv`) and
Node.js with JavaScript AND TypeScript support (`node`, `npm`, `npx`,
global `tsc`). All installs SHALL happen in the provision stages
(`mode: system` / `mode: user`); using the tools at runtime SHALL NOT
require sudo or root. This holds for BOTH render forms of the template
(marker `present` with a port, marker `absent` with the `portForwards`
block deleted).

#### Scenario: fresh VM ships Python and Node.js/TypeScript

- **WHEN** a VM is created from the current template via
  `scripts/create-vm.sh <name> --proxy <port>`
- **THEN** inside the VM `python3 --version`, `node -v`, `npm -v`,
  `npx --version` and `tsc --version` all produce output, each as the
  unprivileged guest user (`lima`, uid 502 on the current image —
  non-root) with no sudo

#### Scenario: TypeScript support exists at install time

- **WHEN** the template's user provision is inspected and the built VM
  is checked
- **THEN** `typescript` is part of the build-time `npm install -g`
  line (same `registry.npmjs.org` host as `@opencode/cli`) and `tsc` is
  on PATH without any on-demand fetch

### Requirement: Rust toolchain is installed at build time

The hardened template SHALL install the Rust toolchain (`rustc`,
`cargo`, `rustfmt`, `cargo-clippy`) from the official signed Ubuntu
repos in the system provision stage — no `rustup`, no
`static.rust-lang.org`, no new outbound host — on PATH for every user
with no runtime sudo.

#### Scenario: Rust comes from the signed Ubuntu repos, not rustup

- **WHEN** the template's system provision package list is inspected
- **THEN** it contains `rustc cargo rustfmt rust-clippy` from the
  official signed Ubuntu repos, and contains no `rustup`, no
  `static.rust-lang.org` and no other new outbound host

### Requirement: Verification covers the installed toolchains

`scripts/verify-vm.sh` §1 SHALL check every installed toolchain:
`node`, `npm`, `npx`, `tsc`, `python3`, `pip3`, `cargo`, `rustc`,
`opencode`, `git`. Section numbering SHALL remain unchanged (0, 1,
3..7).

#### Scenario: verify passes on a built VM

- **WHEN** `scripts/verify-vm.sh <name>` runs against a VM built after
  this change with marker `present`
- **THEN** it exits `0` with `RESULT: <N> passed, 0 failed`, where N is
  the honest count including the three new `tsc`/`cargo`/`rustc` checks
  (26 → 29), and each new check prints its real version string

#### Scenario: install failure fails provisioning loud

- **WHEN** any required toolchain binary is missing after the package
  installs (e.g. `cargo` or `tsc`)
- **THEN** the provision stage fails (`command -v` fail-fast /
  `tsc --version` self-verify) instead of reporting success

### Requirement: Existing behaviour stays intact

Adding the toolchains SHALL NOT change the NIN-273 proxy machinery, the
marker/anti-leak logic, the `__NIN273_PROXY_PORT__` / portForwards flag
rendering, the opencode install, or any other provisioning step. Both
rendered forms of the template SHALL pass `limactl template validate`,
and re-running provision on an existing VM SHALL be a converging no-op
(apt and `npm -g` are idempotent).

#### Scenario: both render forms validate

- **WHEN** the template is rendered with `create-vm.sh`'s exact sed
  commands — `s/__NIN273_PROXY_PORT__/9999/g` (present) and deletion of
  the `# NIN273-PORTFORWARDS-START`…`END` block (absent)
- **THEN** `limactl template validate` exits `0` for each render

#### Scenario: proxy path unaffected

- **WHEN** a fresh VM built from the edited template is verified
- **THEN** `verify-vm.sh` §3 outbound (HTTP 200 via the configured
  proxy), the NIN-273 §6 checks and the isolation canaries all still
  pass, with no new outbound host in the provisioning scripts
