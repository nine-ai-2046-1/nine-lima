# config/vm-toolchain

## ADDED Requirements

### Requirement: git and gh CLIs are installed at build time

The hardened template (`templates/hardened.yaml`) SHALL install the git
CLI and the GitHub CLI (`gh`) in the `mode: system` provision stage
from the official signed Ubuntu repos (the same `apt_install()` used
for the rest of the toolchain) — no new outbound host for `gh` (no
`packages.github.com`, no keyring download), no runtime sudo. This
holds for BOTH render forms of the template (marker `present` with a
port, marker `absent` with the `portForwards` block deleted).

#### Scenario: fresh VM ships git and gh

- **WHEN** a VM is created from the current template via
  `scripts/create-vm.sh <name> --proxy <port>`
- **THEN** inside the VM `git --version` and `gh --version` both
  produce output, with `gh --version` working WITHOUT any gh
  authentication

#### Scenario: gh comes from the signed Ubuntu repos

- **WHEN** the template's system provision package list is inspected
- **THEN** it contains `gh` alongside `git`, and contains no
  `packages.github.com` / `cli.github.com` reference and no other new
  outbound host beyond the issue-mandated nine-gh clone URL

### Requirement: nine-gh is cloned at build time

The system provision SHALL clone `https://github.com/nine-ai-2046-1/nine-gh`
to `/opt/nine-gh` at build time, once: a re-run with an existing clone
is a converging no-op whose origin URL is checked fail-loud. The clone
SHALL use marker-derived proxy env only (the port comes ONLY from the
marker written by `--proxy` — no auto-detect, no default) and direct
outbound when the marker is `absent`; any clone failure SHALL fail
provisioning loud, never hang on a credential prompt.

#### Scenario: fresh VM has the nine-gh clone

- **WHEN** a VM is created from the current template via
  `scripts/create-vm.sh <name> --proxy <port>`
- **THEN** inside the VM `/opt/nine-gh/.git` exists, `git -C
  /opt/nine-gh remote get-url origin` prints
  `https://github.com/nine-ai-2046-1/nine-gh`, and the working tree
  contains the `ngh` script

#### Scenario: the clone is git-usable by the unprivileged guest user

- **WHEN** `git -C /opt/nine-gh remote get-url origin` runs as the
  unprivileged guest user (not root)
- **THEN** it succeeds: the provision added a system-level
  `safe.directory /opt/nine-gh` exception (idempotent), which is safe
  here because the directory is root-owned 0755 — the guest cannot
  write it, so the user-writable-repo threat git's ownership guard
  exists for cannot apply to this path

#### Scenario: clone failure fails provisioning loud

- **WHEN** the nine-gh clone cannot complete through the configured
  path (e.g. proxy path down, URL unreachable, non-git path occupying
  `/opt/nine-gh`, origin mismatch)
- **THEN** the system provision stage exits non-zero after bounded
  retries instead of reporting success, and never hangs on a
  credential prompt (`GIT_TERMINAL_PROMPT=0`)

### Requirement: ngh is executable globally

The provision SHALL install the `ngh` wrapper mode `0755` to
`/usr/local/bin/ngh`, which is on the default PATH for every account
(guest user and root) with no shell-profile edits and no runtime sudo;
the copy SHALL be re-converged from the clone on each provision run.

#### Scenario: ngh is on PATH from a non-login shell

- **WHEN** inside the VM a non-login, non-interactive shell is started
  (e.g. `limactl shell <name> -- bash -c 'command -v ngh'`)
- **THEN** `command -v ngh` resolves to `/usr/local/bin/ngh` and `test
  -x /usr/local/bin/ngh` succeeds, as the unprivileged guest user

#### Scenario: a basic unauthenticated ngh invocation works

- **WHEN** `ngh` is invoked with no arguments inside the VM (no gh
  login present)
- **THEN** it prints its usage text and exits `0` — the auth-independent
  wrapper path. The wrapper's actual gh delegation (`ngh <gh-args>`,
  `ngh auth whoami`) requires a logged-in `gh` account and SHALL be
  verified by the auth issue, not this one (no credentials exist here)

### Requirement: Verification covers git, gh and ngh

`scripts/verify-vm.sh` §1 SHALL check `git` (pre-existing), plus `gh`
(`gh --version`), `ngh` (present, runnable via its unauthenticated
usage path) and the nine-gh clone (origin URL). Section numbering
SHALL remain unchanged (0, 1, 3..7).

#### Scenario: verify passes on a built VM

- **WHEN** `scripts/verify-vm.sh <name>` runs against a VM built after
  this change with marker `present`
- **THEN** it exits `0` with `RESULT: <N> passed, 0 failed`, where N is
  the honest count including the three new `gh`/`ngh`/`nine-gh` checks
  (29 → 32), and each new check prints its real output (`gh --version`
  string, the `ngh` runnability confirmation, the clone origin URL)

### Requirement: Existing behaviour stays intact

Adding gh and the nine-gh clone SHALL NOT change the NIN-273 proxy
machinery, the marker/anti-leak logic, the `__NIN273_PROXY_PORT__` /
portForwards flag rendering, or any other provisioning step. Both
rendered forms of the template SHALL pass `limactl template validate`,
re-running provision on an existing VM SHALL be a converging no-op
(clone skipped, binary re-copied), and the change SHALL introduce no
port probing / auto-detect logic.

#### Scenario: both render forms validate

- **WHEN** the template is rendered with `create-vm.sh`'s exact sed
  commands — `s/__NIN273_PROXY_PORT__/9999/g` (present) and deletion of
  the `# NIN273-PORTFORWARDS-START`…`END` block (absent)
- **THEN** `limactl template validate` exits `0` for each render

#### Scenario: proxy path unaffected

- **WHEN** a fresh VM built from the edited template is verified
- **THEN** `verify-vm.sh` §3 outbound (HTTP 200 via the configured
  proxy), the NIN-273 §6 checks and the isolation canaries all still
  pass, and the only new outbound traffic is the single build-time
  github.com clone through that same proxy path

#### Scenario: re-provisioning converges without network for the clone

- **WHEN** the system provision runs again on a VM where `/opt/nine-gh`
  already exists with the expected origin
- **THEN** no re-clone/fetch is attempted (converging no-op),
  `/usr/local/bin/ngh` is re-installed from the clone, and no port
  probing or marker guessing occurs (the marker file remains the only
  source of the proxy port)
