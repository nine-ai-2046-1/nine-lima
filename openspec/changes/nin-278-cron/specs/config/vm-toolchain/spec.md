# config/vm-toolchain

## ADDED Requirements

### Requirement: cron is installed and enabled at build time

The hardened template SHALL include `cron` in the `mode: system` apt
install list (signed Ubuntu repos, no new outbound host) and run
`systemctl enable --now cron` followed by a fail-loud self-verify
(`command -v crontab`, `systemctl is-active cron`,
`systemctl is-enabled cron`) — any failure exits the provision stage
non-zero. Both operations SHALL be idempotent: cron becomes a template
contract rather than a base-image accident.

#### Scenario: fresh VM has cron installed, active and enabled

- **WHEN** a VM is created from the current template via
  `scripts/create-vm.sh <name> --proxy <port>`
- **THEN** inside the VM `command -v crontab` resolves,
  `dpkg -l cron` shows the package installed, `systemctl is-active
  cron` prints `active`, and `systemctl is-enabled cron` prints
  `enabled`

#### Scenario: provisioning fails loud if cron is unusable

- **WHEN** the system provision runs on an image where cron cannot be
  installed or the daemon cannot be started/enabled
- **THEN** the stage exits non-zero (the self-verify commands fail
  under `set -e`) instead of reporting success

#### Scenario: re-provision converges without change

- **WHEN** the system provision runs again on a VM where cron is
  already installed, enabled and running
- **THEN** `apt-get install cron` and `systemctl enable --now cron`
  are no-ops (idempotent), the self-verify passes, and no user crontab
  is created, modified or removed by provisioning

### Requirement: user-level crontab works without sudo/root

With the cron daemon running (build-time contract above), the
unprivileged guest user SHALL list, install and remove their OWN
crontab with plain `crontab` (`-l`/`-e`/`-r`) and their jobs SHALL
actually execute — all without runtime sudo or root, so the path
survives NIN-268's removal of runtime sudo and root. Provisioning
SHALL NOT create, edit or remove any user crontab; OpenCode's job
creator (out of scope here) will drive exactly this path later.

#### Scenario: guest user installs a sample job and it actually fires

- **WHEN** as the unprivileged guest user (no sudo) `crontab -l`
  reports no crontab, a sample job such as `* * * * * date >> /tmp/…`
  is installed with `crontab -`, and the clock crosses the next minute
- **THEN** the job's output appears in the target file (proving
  execution, not just installation), `crontab -l` lists the job while
  installed, and after `crontab -r` `crontab -l` reports no crontab
  again (removal proven) — the whole cycle needs zero sudo/root

#### Scenario: cron job management is read-only in verification

- **WHEN** `scripts/verify-vm.sh <name>` runs
- **THEN** its cron checks are read-only (`command -v crontab`, daemon
  active + enabled) and it never installs, edits or removes a crontab

### Requirement: cron job proxy env is inherited via PAM, never injected or auto-detected

Cron SHALL NOT source login-shell files (`/etc/profile.d/*`) for
jobs, while Debian/Ubuntu cron's per-job PAM session
(`/etc/pam.d/cron` → `pam_env.so`) SHALL apply `/etc/environment` —
so the NIN-273 marker block reaches jobs when present and is gone
when converge removes it. The template SHALL NOT inject proxy config
into cron (no crontab edits, no service env) nor auto-detect any
port: the inherited port comes only from the `--proxy` marker. A job
MAY pin the proxy itself.

#### Scenario: fired job inherits the marker-driven proxy env

- **WHEN** a cron job fires on a VM with marker `present` and inspects
  its own environment plus its outbound HTTP
- **THEN** the six NIN-273 proxy vars are present with the marker's
  port (e.g. `http_proxy=http://127.0.0.1:9999`) and the request
  succeeds through that proxy — inherited via cron's per-job PAM
  session reading `/etc/environment`, not injected by the template
  (proven: `proxy_vars=6`, `env_inherited=200`)

#### Scenario: fired job may go direct or pin the proxy explicitly

- **WHEN** a fired job strips the inherited proxy vars, or passes an
  explicit `-x http://127.0.0.1:9999`
- **THEN** both variants succeed (proven: `forced_direct=200`,
  `explicit_proxy=200`) — egress from cron is advisory (audit F-24)
  and explicit per-job pinning is the supported override pattern

#### Scenario: no injection and no auto-detect for cron

- **WHEN** the template's cron block and provisioning are inspected
- **THEN** no crontab is created/edited/removed, no proxy env is set
  for the cron service, and no port is probed or derived for cron —
  the only proxy values a job can see come from the existing
  marker-driven block in `/etc/environment`

### Requirement: Verification covers cron

`scripts/verify-vm.sh` §1 SHALL check cron: `command -v crontab` and
a combined daemon check (`systemctl is-active cron` reports `active`
AND `systemctl is-enabled cron` reports `enabled`). Section numbering
SHALL remain unchanged (0, 1, 3..7) and the check count SHALL be
recorded honestly (34 → 36 with marker present).

#### Scenario: verify passes on a built VM with the new checks

- **WHEN** `scripts/verify-vm.sh <name>` runs against a VM built after
  this change with marker `present`
- **THEN** it exits `0` with `RESULT: <N> passed, 0 failed` where N
  includes the two new cron checks (34 → 36), each printing its real
  output (`/usr/bin/crontab`, `cron active+enabled`)

### Requirement: Existing behaviour stays intact

Adding the cron contract SHALL NOT change the NIN-273 proxy machinery,
marker/anti-leak logic, `__NIN273_PROXY_PORT__` / portForwards
rendering, or any other provisioning step. Both rendered template
forms SHALL pass `limactl template validate`, re-provision SHALL be a
converging no-op, and the change SHALL introduce no port probing /
auto-detect, no proxy injection into cron, and no new outbound host at
build time.

#### Scenario: both render forms validate

- **WHEN** the template is rendered with `create-vm.sh`'s exact sed
  commands — `s/__NIN273_PROXY_PORT__/9999/g` (present) and deletion of
  the `# NIN273-PORTFORWARDS-START`…`END` block (absent)
- **THEN** `limactl template validate` exits `0` for each render

#### Scenario: proxy path unaffected

- **WHEN** a fresh VM built from the edited template is verified
- **THEN** `verify-vm.sh` §3 outbound, the NIN-273 §6 checks and the
  isolation canaries all still pass, and the only build-time package
  additions flow through the existing signed-repo apt path

#### Scenario: no auto-detect introduced

- **WHEN** the NIN-278 additions are grepped for port probing or state
  decisions derived from probing
- **THEN** none exist: the block only installs/enables/asserts the
  daemon, and any proxy port mentioned anywhere comes solely from an
  explicit value (marker / user-provided), never from a probe
