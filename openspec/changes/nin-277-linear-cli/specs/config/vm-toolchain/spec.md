# config/vm-toolchain

## ADDED Requirements

### Requirement: linear-cli is cloned from source at build time

The hardened template (`templates/hardened.yaml`) SHALL clone
`https://github.com/nine-ai-2046-1/linear-cli` to `/opt/linear-cli`
in the `mode: system` provision stage, once: a re-run with an existing
clone SHALL be a converging no-op whose origin URL is checked
fail-loud. The clone SHALL reuse the marker-derived proxy env
established earlier in the same stage — the port comes ONLY from the
marker written by `--proxy` (no auto-detect).

#### Scenario: fresh VM has the linear-cli clone

- **WHEN** a VM is created from the current template via
  `scripts/create-vm.sh <name> --proxy <port>`
- **THEN** inside the VM `/opt/linear-cli/.git` exists and `git -C
  /opt/linear-cli remote get-url origin` prints
  `https://github.com/nine-ai-2046-1/linear-cli`, with the clone
  performed during provisioning (cloud-init log evidence)

#### Scenario: the clone is git-usable by the unprivileged guest user

- **WHEN** `git -C /opt/linear-cli remote get-url origin` runs as the
  unprivileged guest user (not root)
- **THEN** it succeeds: the provision added a system-level
  `safe.directory /opt/linear-cli` exception (idempotent), safe
  because the directory is root-owned 0755 — the guest cannot write it

#### Scenario: clone failure fails provisioning loud

- **WHEN** the linear-cli clone cannot complete through the configured
  path (e.g. proxy path down, URL unreachable, non-git path occupying
  `/opt/linear-cli`, origin mismatch)
- **THEN** the system provision stage exits non-zero after bounded
  retries instead of reporting success

### Requirement: linear is built from source and installed globally

The system provision SHALL install the Linear CLI from the cloned
source: `npm ci` with the lockfile's pinned dependencies **only when
`node_modules` is absent** (a re-run SHALL NOT re-fetch),
`npm run build` (local tsc), and `ln -sfn
/opt/linear-cli/dist/bin/linear.js /usr/local/bin/linear` — a symlink,
NOT a copy, because the entry point imports its siblings relatively.
`/usr/local/bin` is on the default PATH for every account; the
self-verify SHALL be auth-independent (`linear --version`).

#### Scenario: linear is on PATH from a non-login shell

- **WHEN** inside the VM a non-login, non-interactive shell is started
  (e.g. `limactl shell <name> -- bash -c 'command -v linear'`)
- **THEN** it resolves to `/usr/local/bin/linear`, the symlink points
  into `/opt/linear-cli/dist/bin/linear.js`, and `test -x` succeeds
  on the target, as the unprivileged guest user

#### Scenario: linear reports a version without authentication

- **WHEN** `linear --version` runs inside the VM with no Linear
  credentials present anywhere
- **THEN** it prints the version and exits `0` — install and
  invocability proven without auth

### Requirement: Auth is NOT performed by this change

No provision step or verification check SHALL create, store or request
Linear credentials. The expected unauthenticated state of a freshly
built VM SHALL be provable: a command that needs the API (e.g. `linear
me --non-interactive`) fails with exit code `2` (`AUTH_REQUIRED`) and
an "authentication not found" message — NOT "command not found" (which
would mean the install failed) — while `linear auth status --json`
exits `0` reporting `authenticated: false`.

#### Scenario: fresh VM is installed but unauthenticated

- **WHEN** `linear me --non-interactive --json` runs on a freshly
  built VM (no login performed)
- **THEN** it exits `2` with an `AUTH_REQUIRED` error naming the
  missing folder auth file — proving the binary is installed and
  invocable while auth is genuinely deferred to the auth issue

#### Scenario: auth status reports unauthenticated without failing

- **WHEN** `linear auth status --json` runs on a freshly built VM
- **THEN** it exits `0` with `"authenticated": false` (the status
  probe itself needs no credentials)

### Requirement: Verification covers linear and the clone

`scripts/verify-vm.sh` §1 SHALL check `linear` (`linear --version` —
the unauthenticated smoke) and the linear-cli clone (origin URL).
Section numbering SHALL remain unchanged (0, 1, 3..7).

#### Scenario: verify passes on a built VM

- **WHEN** `scripts/verify-vm.sh <name>` runs against a VM built after
  this change with marker `present`
- **THEN** it exits `0` with `RESULT: <N> passed, 0 failed`, where N
  is the honest count including the two new `linear`/`linear-cli`
  checks (32 → 34), and each new check prints its real output (the
  version string, the clone origin URL)

### Requirement: Existing behaviour stays intact

Adding linear-cli SHALL NOT change the NIN-273 proxy machinery, the
marker/anti-leak logic, the `__NIN273_PROXY_PORT__` / portForwards
flag rendering, or any other provisioning step. Both rendered forms of
the template SHALL pass `limactl template validate`, re-running
provision on an existing VM SHALL be a converging no-op, and the
change SHALL introduce no port probing / auto-detect logic and no
outbound host beyond `github.com` plus the already-used
`registry.npmjs.org`.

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
  github.com clone plus one `npm ci` against registry.npmjs.org, both
  through that same proxy path

#### Scenario: re-provisioning converges without network for clone/deps

- **WHEN** the system provision runs again on a VM where
  `/opt/linear-cli` already exists with the expected origin and
  `node_modules` is present
- **THEN** no re-clone and no `npm ci` is attempted (converging
  no-ops), `npm run build` re-runs locally, `/usr/local/bin/linear` is
  re-pointed, and no port probing or marker guessing occurs (the
  marker file remains the only source of the proxy port)
