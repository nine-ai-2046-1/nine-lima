# Proposal: nin-278-cron

## Why

NIN-278: "Ensure cron works in the VM so OpenCode can create jobs
later" — cron must be **installed, enabled, and usable without runtime
root or sudo** (ready for NIN-268, which removes runtime sudo and
root), OpenCode will create jobs per user request later (the job
creator itself is explicitly OUT of scope), and **a sample job must
actually run — proven, not inferred** (`principle-prove-it-works`).

Gap analysis against the CURRENT code (HEAD `a869aa7`), verified
rather than assumed:

- **Live probe (read-only) on the RUNNING `nin273-proof`**:
  `command -v crontab` → `/usr/bin/crontab`; `dpkg -l cron` →
  `ii cron 3.0pl1-209ubuntu1 arm64`; `systemctl is-active cron` →
  `active`; `systemctl is-enabled cron` → `enabled`. The Ubuntu cloud
  image **already ships cron installed + active + enabled**.
- **But nothing in the repo asserts it**: `grep -rn cron` across
  `templates/hardened.yaml`, `scripts/verify-vm.sh` and `guides/` →
  zero hits. It is image luck, not a template contract — a future
  base-image swap or a minimal image would silently drop it with no
  verification failing.
- **Audit F-14** (`audit-security-risk-2026-12-01.md`): root-level cron
  firing observed (`CRON: (root) CMD (cd / && run-parts …)`), with the
  explicit note "**No user-level (`lima`) cron job observed yet**" —
  mapped to NIN-278 in the findings table. The user path (the one
  OpenCode will use) has never been proven.
- **Docs**: no guides note on how to schedule jobs, and no record of
  the cron-environment nuance (cron does not read `/etc/environment`
  or `/etc/profile.d` — those reach login/PAM sessions only).

## What Changes

- **`templates/hardened.yaml`** (system stage, build time, root —
  idempotent):
  - `cron` joins the system-stage apt install list (same signed
    Ubuntu repos as everything else; no new outbound host).
  - New NIN-278 block right after the fail-fast `command -v` checks:
    `systemctl enable --now cron` + self-verify `command -v crontab`,
    `systemctl is-active cron`, `systemctl is-enabled cron` — provision
    fails loud if the daemon is not actually usable. Both operations
    are idempotent (re-run = converging no-op; provision runs every
    boot).
  - Provisioning **never touches any user crontab** — day-2 job
    management is user-level: the guest user (and OpenCode later) uses
    plain `crontab -e`/`-l`/`-r` with **no sudo**, which is exactly
    the path that must keep working after NIN-268 removes runtime
    sudo/root. Only the daemon enable is build-time (allowed).
  - The `__NIN273_PROXY_PORT__` placeholder and
    `# NIN273-PORTFORWARDS-START/END` markers are untouched — both
    render forms still pass `limactl template validate`.
- **`scripts/verify-vm.sh`** §1 gains 2 **read-only** checks:
  `check_cmd crontab` (`command -v crontab`) and `check_cmd
  cron-daemon` (`is-active` + `is-enabled` both true) — 34 → 36
  checks with marker present, honest count. verify-vm itself never
  installs a crontab (no side effects; the install/fire/remove cycle
  is the issue's live proof on the disposable VM). Section numbering
  unchanged.
- **Proxy-env-in-cron — plan-time hypothesis REFUTED by the proof
  (flagged honestly)**: the plan assumed cron jobs get a minimal
  environment (`USER/LOGNAME/HOME/PATH` + crontab assignments) and
  never see `/etc/environment`/`/etc/profile.d`, so in marker=present
  state a job's outbound HTTP would go direct. The fired-job experiment
  proved the OPPOSITE: Debian/Ubuntu cron opens a **PAM session per
  job** (`/etc/pam.d/cron` → `session required pam_env.so` reads
  `/etc/environment`), so jobs inherit the marker-driven proxy block —
  observed `proxy_vars=6`, `env_inherited=200`; with the vars stripped
  direct still works (`forced_direct=200` — egress is advisory, audit
  F-24) and an explicit `-x http://127.0.0.1:9999` also returns 200
  (`explicit_proxy=200`). `/etc/profile.d/*` remains login-shell-only.
  Scope stays: prove cron works + document the PROVEN nuance; **no
  proxy injection into cron** (no crontab edits, no cron-service env,
  no auto-detect — the inherited port comes only from the existing
  NIN-273 marker machinery, D-005), not demanded by the criteria.
- **Docs**: `dev/docs/tech.md` (system-provision bullet + last-updated
  line) and a guides note (how OpenCode/user adds jobs later, the
  no-sudo crontab path, the proven proxy-env-in-cron nuance).
- **OpenSpec**: change `nin-278-cron` (proposal/design/tasks/specs),
  `openspec validate` must pass. NOT archived.
- **Proof**: disposable VM `nin278-test` via
  `create-vm.sh --proxy 9999` (marker stays `present`/`9999`,
  `for-verify` untouched) — every acceptance criterion with exact
  commands/outputs, including an actually-firing sample job and its
  cleanup (`crontab -r`), `verify-vm.sh` green with the new RESULT
  line, both template renders validate.

## No Sibling Fixes

- Does not touch the proxy marker/relay/fixtures, `create-vm.sh`
  render seds, section numbering, isolation posture, or any other
  issue's artifacts; does not modify `for-verify`/`nin273-proof`
  (the gap probe was read-only).
- No new outbound host at build time (`cron` comes from the signed
  Ubuntu repos already used); the proof's `example.com` fetches run
  only inside the disposable VM at test time.
- Does not implement OpenCode's job creator (explicitly out of scope),
  does not inject proxy env into cron, does not auto-detect any port,
  does not create a systemd user timer / cron alternative.
- Does not archive any OpenSpec change.

## Impact

- Affected specs: ADDED delta under `specs/config/vm-toolchain/spec.md`.
- Affected code: `templates/hardened.yaml`, `scripts/verify-vm.sh`.
- Behaviour changes worth flagging: new VMs get an explicit
  `cron` package install + enabled/started daemon with a build-time
  self-verify (provision fails loud if cron is unusable);
  `verify-vm.sh` runs 2 more checks (34 → 36 with marker present —
  recorded honestly in the proof); cron jobs remain deliberately
  un-injected with proxy config (documented nuance, proven by a fired
  job).
